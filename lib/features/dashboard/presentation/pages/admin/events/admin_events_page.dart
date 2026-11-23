import '../../../../../../core/services/atlas_service_points.dart';
import '../../../../../../core/services/atlas_event_codes.dart';
import '../../../../../../core/services/atlas_operation.dart';
import '../../../../../../core/theme/atlas_design.dart';
import '../../../../../../core/services/atlas_event_pager.dart';

import 'dart:math' as math;

import 'package:flutter/foundation.dart';
import 'package:excel_community/excel_community.dart' as xlsx;
import 'package:file_picker/file_picker.dart';
import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:flutter/material.dart';

import 'admin_event_details.dart';
import '../../../widgets/admin_page_shell.dart';

enum _EventFilter { all, ongoing, upcoming, closed }

class AdminEventsPage extends StatefulWidget {
  const AdminEventsPage({super.key, this.onCreateEvent});

  /// Supply the navigation callback for your existing create-event page.
  final VoidCallback? onCreateEvent;
  @override
  State<AdminEventsPage> createState() => _AdminEventsPageState();
}

class _AdminEventsPageState extends State<AdminEventsPage> {
  static const Color _primary = AtlasColors.primary;
  static const Color _focusBlue = AtlasColors.lightBlue;
  static const Color _muted = AtlasColors.muted;
  static const Color _green = AtlasColors.green;
  static const Color _orange = AtlasColors.amber;
  static const Color _red = AtlasColors.red;
  static const int _eventsPerPage = 5;
  final FirebaseFirestore _firestore = FirebaseFirestore.instance;
  final TextEditingController _searchController = TextEditingController();
  final FocusNode _searchFocusNode = FocusNode();
  final AtlasEventPager _pager = AtlasEventPager();
  final Map<String, Stream<AtlasEventPage>> _eventStreams = {};
  final Set<String> _expandedEventIds = <String>{};
  bool _exporting = false;
  String _searchQuery = '';
  int _currentPage = 0;
  _EventFilter _selectedFilter = _EventFilter.ongoing;
  @override
  void initState() {
    super.initState();
  }

  @override
  void dispose() {
    _searchFocusNode.dispose();
    _searchController.dispose();
    super.dispose();
  }

  void _clearSearch() {
    _searchController.clear();
    setState(() {
      _searchQuery = '';
      _currentPage = 0;
    });
    _searchFocusNode.requestFocus();
  }

  void _selectFilter(_EventFilter filter) {
    if (_selectedFilter == filter) {
      return;
    }
    FocusScope.of(context).unfocus();
    setState(() {
      _selectedFilter = filter;
      _currentPage = 0;
    });
  }

  Stream<AtlasEventPage> _eventsFor(_EventFilter filter) {
    final searching = _searchQuery.trim().isNotEmpty;
    final key = '${filter.name}:${searching ? "search" : _currentPage}';
    return _eventStreams.putIfAbsent(key, () {
      Query<Map<String, dynamic>> query = _firestore.collection('events');
      switch (filter) {
        case _EventFilter.all:
          break;
        case _EventFilter.ongoing:
          query = query.where('status', isEqualTo: 'ongoing');
          break;
        case _EventFilter.upcoming:
          query = query.where('status', isEqualTo: 'upcoming');
          break;
        case _EventFilter.closed:
          query = query.where('status', whereIn: const ['closed', 'ended']);
          break;
      }
      return _pager.watch(
        query,
        page: _currentPage,
        pageSize: _eventsPerPage,
        searching: searching,
      );
    });
  }

  void _goToPreviousPage() {
    if (_currentPage <= 0) {
      return;
    }
    setState(() {
      _currentPage--;
    });
  }

  void _goToNextPage(int totalPages) {
    if (_currentPage >= totalPages - 1) {
      return;
    }
    setState(() {
      _currentPage++;
    });
  }

  void _goToPage(int page) {
    if (_currentPage == page) {
      return;
    }
    setState(() {
      _currentPage = page;
    });
  }

  Future<void> _refreshEvents() async {
    return AtlasOperation.run(() async {
      _pager.clear();
      if (!mounted) {
        return;
      }
      setState(() {
        _eventStreams.clear();
        _currentPage = 0;
      });
    });
  }

  List<Map<String, dynamic>> _readEvents(
    AsyncSnapshot<AtlasEventPage> snapshot,
  ) {
    if (!snapshot.hasData) {
      return <Map<String, dynamic>>[];
    }
    final events = snapshot.data!.snapshot.docs.map((document) {
      return <String, dynamic>{...document.data(), '_documentId': document.id};
    }).toList();
    events.sort((first, second) {
      final firstDate = _eventSortDate(first);
      final secondDate = _eventSortDate(second);
      final dateOrder = secondDate.compareTo(firstDate);
      if (dateOrder != 0) {
        return dateOrder;
      }
      final firstStart = _readDate(first['startTime']) ?? firstDate;
      final secondStart = _readDate(second['startTime']) ?? secondDate;
      final timeOrder = secondStart.compareTo(firstStart);
      if (timeOrder != 0) {
        return timeOrder;
      }
      return '${second['_documentId']}'.compareTo('${first['_documentId']}');
    });
    return events;
  }

  DateTime _eventSortDate(Map<String, dynamic> event) {
    return _readDate(event['date']) ??
        _readDate(event['startTime']) ??
        _readDate(event['eventDate']) ??
        _readDate(event['startAt']) ??
        DateTime.fromMillisecondsSinceEpoch(0);
  }

  bool _matchesSearch(Map<String, dynamic> event) {
    final query = _searchQuery.trim().toLowerCase();
    if (query.isEmpty) {
      return true;
    }
    final searchableValues = <String>[
      _eventName(event),
      _eventLocation(event),
      _eventStatus(event),
      _attendancePhaseLabel(event),
      _eventDateLabel(event),
      _eventShortDateLabel(event),
      _eventNumericDate(event),
      _eventStartTime(event),
      _eventDescription(event),
      _pointsLabel(event),
      _radiusLabel(event),
    ].map((value) => value.toLowerCase());
    return searchableValues.any((value) => value.contains(query));
  }

  String _eventId(Map<String, dynamic> event) {
    final storedId = event['eventId']?.toString().trim();
    if (storedId != null && storedId.isNotEmpty) {
      return storedId;
    }
    return event['_documentId']?.toString().trim() ?? '';
  }

  String _eventName(Map<String, dynamic> event) {
    final value = event['eventName'] ?? event['name'] ?? event['title'];
    final result = value?.toString().trim() ?? '';
    return result.isEmpty ? 'Unnamed Event' : result;
  }

  String _eventDescription(Map<String, dynamic> event) {
    final value = event['description'] ?? event['eventDescription'];
    final result = value?.toString().trim() ?? '';
    return result.isEmpty ? 'No event description was provided.' : result;
  }

  String _eventLocation(Map<String, dynamic> event) {
    final value = event['locationName'] ?? event['location'] ?? event['venue'];
    final result = value?.toString().trim() ?? '';
    return result.isEmpty ? 'Location not provided' : result;
  }

  String _eventStatus(Map<String, dynamic> event) {
    final status = event['status']?.toString().trim() ?? '';
    return status.isEmpty ? 'Unknown' : status;
  }

  String _attendancePhase(Map<String, dynamic> event) {
    return event['attendancePhase']?.toString().trim() ?? '';
  }

  String _attendancePhaseLabel(Map<String, dynamic> event) {
    switch (_attendancePhase(event)) {
      case 'waiting':
        return 'Waiting to start';
      case 'signInOpen':
        return 'Sign-in is open';
      case 'signInClosed':
        return 'Sign-in is closed';
      case 'signOutOpen':
        return 'Sign-out is open';
      case 'finalizing':
        return 'Finalizing attendance';
      case 'closed':
        return 'Attendance closed';
      default:
        return 'Attendance unavailable';
    }
  }

  String _eventDateLabel(Map<String, dynamic> event) {
    final date =
        _readDate(event['date']) ??
        _readDate(event['startTime']) ??
        _readDate(event['eventDate']) ??
        _readDate(event['startAt']);
    if (date == null) {
      final rawValue =
          (event['date'] ?? event['eventDate'])?.toString().trim() ?? '';
      return rawValue.isEmpty ? 'Date not provided' : rawValue;
    }
    return _formatDate(date);
  }

  String _eventShortDateLabel(Map<String, dynamic> event) {
    final date =
        _readDate(event['date']) ??
        _readDate(event['startTime']) ??
        _readDate(event['eventDate']) ??
        _readDate(event['startAt']);
    if (date == null) {
      return '';
    }
    return '${_shortMonth(date.month)} '
        '${date.day}, ${date.year}';
  }

  String _eventNumericDate(Map<String, dynamic> event) {
    final date =
        _readDate(event['date']) ??
        _readDate(event['startTime']) ??
        _readDate(event['eventDate']) ??
        _readDate(event['startAt']);
    if (date == null) {
      return '';
    }
    final month = date.month.toString().padLeft(2, '0');
    final day = date.day.toString().padLeft(2, '0');
    return '${date.year}-$month-$day '
        '$month/$day/${date.year} '
        '$day/$month/${date.year}';
  }

  String _eventStartTime(Map<String, dynamic> event) {
    return _readTime(event['startTime'] ?? event['startAt'] ?? event['start']);
  }

  String _pointsLabel(Map<String, dynamic> event) {
    final points = _number(event['pointsPerSignature']);
    if (points == null) {
      return 'Not provided';
    }
    return _cleanNumber(points);
  }

  String _radiusLabel(Map<String, dynamic> event) {
    final radius = _number(event['radiusMeters']);
    if (radius == null) {
      return 'Not provided';
    }
    if (radius >= 1000) {
      return '${(radius / 1000).toStringAsFixed(2)} km';
    }
    return '${radius.round()} m';
  }

  DateTime? _readDate(Object? value) {
    if (value is Timestamp) {
      return value.toDate();
    }
    if (value is DateTime) {
      return value;
    }
    if (value is String) {
      return DateTime.tryParse(value);
    }
    return null;
  }

  double? _number(Object? value) {
    if (value is num) {
      return value.toDouble();
    }
    return double.tryParse(value?.toString() ?? '');
  }

  String _cleanNumber(double value) {
    if (value == value.roundToDouble()) {
      return value.round().toString();
    }
    return value.toStringAsFixed(1);
  }

  String _readTime(Object? value) {
    final date = _readDate(value);
    if (date != null) {
      return _formatTime(date);
    }
    final result = value?.toString().trim() ?? '';
    return result.isEmpty ? 'Not provided' : result;
  }

  String _formatDate(DateTime date) {
    const months = <String>[
      'January',
      'February',
      'March',
      'April',
      'May',
      'June',
      'July',
      'August',
      'September',
      'October',
      'November',
      'December',
    ];
    return '${months[date.month - 1]} '
        '${date.day}, ${date.year}';
  }

  String _shortMonth(int month) {
    const months = <String>[
      'Jan',
      'Feb',
      'Mar',
      'Apr',
      'May',
      'Jun',
      'Jul',
      'Aug',
      'Sep',
      'Oct',
      'Nov',
      'Dec',
    ];
    return months[month - 1];
  }

  String _formatTime(DateTime date) {
    final hour = date.hour == 0
        ? 12
        : date.hour > 12
        ? date.hour - 12
        : date.hour;
    final minute = date.minute.toString().padLeft(2, '0');
    final period = date.hour >= 12 ? 'PM' : 'AM';
    return '$hour:$minute $period';
  }

  Color _statusColor(String status) {
    switch (status.trim().toLowerCase()) {
      case 'ongoing':
        return _green;
      case 'upcoming':
        return AtlasColors.blue;
      case 'closed':
      case 'ended':
        return AtlasColors.muted;
      case 'cancelled':
      case 'canceled':
        return _red;
      default:
        return _primary;
    }
  }

  void _openEventDetails(Map<String, dynamic> event) {
    FocusScope.of(context).unfocus();
    Navigator.of(context).push(
      MaterialPageRoute<void>(
        builder: (_) =>
            AdminEventDetailsPage(event: <String, dynamic>{...event}),
      ),
    );
  }

  // Kept unchanged from the original student page for layout parity.
  // ignore: unused_element

  Widget _searchAction({
    required IconData icon,
    required String tooltip,
    required VoidCallback? onPressed,
    bool loading = false,
  }) => Tooltip(
    message: tooltip,
    child: Container(
      width: 40,
      height: 40,
      decoration: BoxDecoration(
        borderRadius: BorderRadius.circular(12),
        boxShadow: [AtlasShadows.accent(_primary)],
      ),
      child: Material(
        color: _primary,
        borderRadius: BorderRadius.circular(12),
        clipBehavior: Clip.antiAlias,
        child: InkWell(
          onTap: onPressed,
          child: Center(
            child: loading
                ? const SizedBox(
                    width: 21,
                    height: 21,
                    child: CircularProgressIndicator(
                      color: Colors.white,
                      strokeWidth: 2.3,
                    ),
                  )
                : AtlasIcon(icon, color: Colors.white, size: 20),
          ),
        ),
      ),
    ),
  );
  Future<void> _createEvent() async {
    return AtlasOperation.run(() async {
      final atlasAttempt = AtlasOperation.current;

      if (widget.onCreateEvent != null) {
        widget.onCreateEvent!();
        return;
      }

      await Navigator.of(context).pushNamed('/admin-create-event');
      atlasAttempt?.check();
    });
  }

  Future<void> _exportMessage({
    required bool error,
    required String title,
    required String message,
  }) {
    return showDialog<void>(
      context: context,
      barrierDismissible: false,
      barrierColor: Colors.black.withValues(alpha: .32),
      builder: (dialogContext) => _AtlasMessageDialog(
        icon: error
            ? AtlasIcons.error_outline_rounded
            : AtlasIcons.check_circle_outline_rounded,
        color: error ? _red : _green,
        title: title,
        message: message,
        primaryLabel: 'DONE',
        onPrimary: () => Navigator.pop(dialogContext),
      ),
    );
  }

  Future<void> _downloadAllEvents() async {
    return AtlasOperation.run(() async {
      final atlasAttempt = AtlasOperation.current;

      if (_exporting) {
        return;
      }
      // Lock before confirmation to prevent duplicate exports.
      setState(() => _exporting = true);
      DialogRoute<void>? loadingRoute;
      final navigator = Navigator.of(context, rootNavigator: true);
      try {
        final confirmed = await showDialog<bool>(
          context: context,
          barrierDismissible: false,
          barrierColor: Colors.black.withValues(alpha: .32),
          builder: (dialogContext) => _AtlasMessageDialog(
            icon: AtlasIcons.help_outline_rounded,
            color: _orange,
            title: 'Download all events?',
            message:
                'Export every event and its attendance records to one Excel file. Each event will have its own sheet.',
            secondaryLabel: 'CANCEL',
            primaryLabel: 'DOWNLOAD',
            onSecondary: () => Navigator.pop(dialogContext, false),
            onPrimary: () => Navigator.pop(dialogContext, true),
          ),
        );
        atlasAttempt?.check();
        if (confirmed != true || !mounted) {
          return;
        }
        loadingRoute = DialogRoute<void>(
          context: context,
          barrierDismissible: false,
          barrierColor: Colors.black.withValues(alpha: .32),
          builder: (_) => const PopScope(
            canPop: false,
            child: _AtlasMessageDialog(
              icon: AtlasIcons.hourglass_top_rounded,
              color: _primary,
              title: 'Please wait',
              message:
                  'ATLAS is preparing all event sheets and attendance records.',
              showProgress: true,
            ),
          ),
        );
        navigator.push<void>(loadingRoute);
        await Future<void>.delayed(Duration.zero);
        atlasAttempt?.check();
        final result = await _buildEventsWorkbook();
        atlasAttempt?.check();
        if (loadingRoute.isActive) {
          navigator.removeRoute(loadingRoute);
        }
        loadingRoute = null;
        if (!mounted) {
          return;
        }
        final path = await FilePicker.saveFile(
          dialogTitle: 'Save ATLAS events workbook',
          fileName: 'ATLAS_All_Events.xlsx',
          type: FileType.custom,
          allowedExtensions: ['xlsx'],
          bytes: result.bytes,
          mimeType:
              'application/vnd.openxmlformats-officedocument.spreadsheetml.sheet',
        );
        atlasAttempt?.check();
        if (path == null || !mounted) {
          return;
        }
        await _exportMessage(
          error: false,
          title: 'Download complete',
          message:
              '${result.events} event sheets and ${result.records} attendance records were saved successfully.',
        );
        atlasAttempt?.check();
      } catch (error, stack) {
        debugPrint('ATLAS event export failed: $error\n$stack');
        if (loadingRoute != null && loadingRoute.isActive) {
          navigator.removeRoute(loadingRoute);
        }
        loadingRoute = null;
        if (!mounted) {
          return;
        }
        final message =
            error is FirebaseException && error.code == 'permission-denied'
            ? 'Your account does not have permission to read all events, attendance records, and student profiles.'
            : error is StateError
            ? error.message.toString()
            : 'ATLAS could not save the Excel file. Check your connection and try again.';
        await _exportMessage(
          error: true,
          title: 'Something went wrong',
          message: message,
        );
        atlasAttempt?.check();
      } finally {
        if (loadingRoute != null && loadingRoute.isActive) {
          navigator.removeRoute(loadingRoute);
        }
        if (mounted) {
          setState(() => _exporting = false);
        }
      }
    });
  }

  Future<_EventsWorkbook> _buildEventsWorkbook() async {
    final atlasAttempt = AtlasOperation.current;

    final events = await AtlasOperation.wait(
      _firestore
          .collection('events')
          .get(const GetOptions(source: Source.server)),
      atlasAttempt,
    );
    atlasAttempt?.check();
    if (events.docs.isEmpty) {
      throw StateError('There are no events to export.');
    }
    // Resolve names from student profiles when attendance documents omit them.
    final students = await AtlasOperation.wait(
      _firestore
          .collection('students')
          .get(const GetOptions(source: Source.server)),
      atlasAttempt,
    );
    atlasAttempt?.check();
    final profiles = <String, Map<String, dynamic>>{};
    for (final student in students.docs) {
      final data = student.data();
      profiles[student.id] = data;
      for (final key in ['studentId', 'uid']) {
        final id = data[key]?.toString().trim() ?? '';
        if (id.isNotEmpty) {
          profiles[id] = data;
        }
      }
    }
    final book = xlsx.Excel.createExcel();
    final defaultSheet = book.getDefaultSheet();
    final usedNames = <String>{
      if (defaultSheet != null) defaultSheet.toLowerCase(),
    };
    final sortedEvents = events.docs.toList()
      ..sort(
        (a, b) => _eventName(
          a.data(),
        ).toLowerCase().compareTo(_eventName(b.data()).toLowerCase()),
      );
    int totalRecords = 0;
    for (final event in sortedEvents) {
      final data = event.data();
      final sheet = book[_uniqueSheetName(_eventName(data), usedNames)];
      final attendance = await AtlasOperation.wait(
        event.reference
            .collection('attendance')
            .get(const GetOptions(source: Source.server)),
        atlasAttempt,
      );
      atlasAttempt?.check();
      final rows = attendance.docs.map((document) {
        final record = document.data();
        final profile =
            profiles[record['studentId']?.toString()] ??
            profiles[record['uid']?.toString()] ??
            profiles[document.id] ??
            <String, dynamic>{};
        String field(String name) {
          final stored = record[name]?.toString().trim() ?? '';
          return stored.isNotEmpty
              ? stored
              : profile[name]?.toString().trim() ?? '';
        }

        return <String, dynamic>{
          'studentId': field('studentId').isNotEmpty
              ? field('studentId')
              : document.id,
          'firstName': field('firstName'), 'lastName': field('lastName'),
          'attendanceStatus': _exportStatus(record),
          // Do not substitute event pointsPerSignature for earned student points.
          'servicePoints': record['servicePoints'],
        };
      }).toList();
      rows.sort((a, b) {
        final last = a['lastName'].toString().toLowerCase().compareTo(
          b['lastName'].toString().toLowerCase(),
        );
        if (last != 0) {
          return last;
        }
        final first = a['firstName'].toString().toLowerCase().compareTo(
          b['firstName'].toString().toLowerCase(),
        );
        return first != 0
            ? first
            : a['studentId'].toString().compareTo(b['studentId'].toString());
      });
      _writeEventSheet(sheet, data, rows);
      totalRecords += rows.length;
      await Future<void>.delayed(Duration.zero);
      atlasAttempt?.check();
    }
    if (defaultSheet != null) {
      atlasAttempt?.check();
      book.delete(defaultSheet);
    }
    book.setDefaultSheet(book.tables.keys.first);
    final encoded = book.encode();
    if (encoded == null) {
      throw StateError('ATLAS could not generate the Excel file.');
    }
    return _EventsWorkbook(
      Uint8List.fromList(encoded),
      sortedEvents.length,
      totalRecords,
    );
  }

  String _uniqueSheetName(String title, Set<String> used) {
    var base = title
        .replaceAll(RegExp(r'[\[\]:*?/\\\x00-\x1F]'), ' ')
        .replaceAll(RegExp(r"^'+|'+$"), '')
        .trim();
    if (base.isEmpty) {
      base = 'Event';
    }
    if (base.toLowerCase() == 'history') {
      base = 'Event History';
    }
    if (base.length > 31) {
      base = base.substring(0, 31);
    }
    var name = base;
    int count = 2;
    while (used.contains(name.toLowerCase())) {
      final suffix = ' ($count)';
      name =
          base.substring(0, math.min(base.length, 31 - suffix.length)) + suffix;
      count++;
    }
    used.add(name.toLowerCase());
    return name;
  }

  String _exportStatus(Map<String, dynamic> record) {
    final stored = (record['attendanceStatus'] ?? record['status'] ?? '')
        .toString()
        .trim();
    final normalized = stored.toLowerCase().replaceAll(RegExp(r'[\s_-]'), '');
    switch (normalized) {
      case 'present':
        return 'Present';
      case 'absent':
        return 'Absent';
      case 'excused':
        return 'Excused';
      case 'inonly':
      case 'timeinonly':
      case 'signinonly':
        return 'In only';
      case 'outonly':
      case 'timeoutonly':
      case 'signoutonly':
        return 'Out only';
    }
    // Existing ATLAS attendance uses timeIn/timeOut timestamps.
    if (stored.isNotEmpty) {
      return stored;
    } // Preserve unknown stored statuses.
    final hasIn = record['timeIn'] != null;
    final hasOut = record['timeOut'] != null;
    if (hasIn && hasOut) {
      return 'Present';
    }
    if (hasIn) {
      return 'In only';
    }
    if (hasOut) {
      return 'Out only';
    }
    return 'Not recorded'; // No timestamps do not prove absence.
  }

  String _exportDate(Object? value, {bool dateOnly = false}) {
    if (value == null || value.toString().trim().isEmpty) {
      return 'Not recorded';
    }
    final parsed = _readDate(value);
    if (parsed == null) {
      return 'Not recorded';
    }
    final date = parsed.toLocal();
    const months = [
      'January',
      'February',
      'March',
      'April',
      'May',
      'June',
      'July',
      'August',
      'September',
      'October',
      'November',
      'December',
    ];
    final dateLabel = '${months[date.month - 1]} ${date.day}, ${date.year}';
    if (dateOnly) {
      return dateLabel;
    }
    final hour = date.hour % 12 == 0 ? 12 : date.hour % 12;
    final minute = date.minute.toString().padLeft(2, '0');
    final period = date.hour < 12 ? 'AM' : 'PM';
    return '$dateLabel $hour:$minute $period';
  }

  String _excelText(dynamic value) {
    if (value == null) {
      return '';
    }
    if (value is Timestamp || value is DateTime) {
      return _exportDate(value);
    }
    if (value is String && DateTime.tryParse(value) != null) {
      return _exportDate(value);
    }
    if (value is GeoPoint) {
      return '${value.latitude}, ${value.longitude}';
    }
    if (value is DocumentReference) {
      return value.path;
    }
    if (value is Map) {
      return value.entries
          .map((entry) => '${entry.key}: ${_excelText(entry.value)}')
          .join('; ');
    }
    if (value is Iterable) {
      return value.map(_excelText).join(', ');
    }
    return value.toString();
  }

  void _writeEventSheet(
    xlsx.Sheet sheet,
    Map<String, dynamic> event,
    List<Map<String, dynamic>> rows,
  ) {
    final blue = xlsx.ExcelColor.fromHexString('#060E4D');
    final border = xlsx.Border(
      borderStyle: xlsx.BorderStyle.Thin,
      borderColorHex: xlsx.ExcelColor.fromHexString('#E2E8F0'),
    );
    xlsx.CellStyle style({
      bool header = false,
      String? background,
      bool bold = false,
      bool centered = false,
      int size = 12,
    }) {
      return xlsx.CellStyle(
        fontFamily: 'Aptos',
        fontSize: size,
        bold: header || bold,
        fontColorHex: header ? xlsx.ExcelColor.white : blue,
        backgroundColorHex: header
            ? blue
            : xlsx.ExcelColor.fromHexString(background ?? '#FFFFFF'),
        horizontalAlign: header || centered
            ? xlsx.HorizontalAlign.Center
            : xlsx.HorizontalAlign.Left,
        verticalAlign: xlsx.VerticalAlign.Center,
        textWrapping: xlsx.TextWrapping.WrapText,
        leftBorder: border,
        rightBorder: border,
        topBorder: border,
        bottomBorder: border,
      );
    }

    void cell(
      int row,
      int col,
      xlsx.CellValue value,
      xlsx.CellStyle cellStyle,
    ) {
      sheet.updateCell(
        xlsx.CellIndex.indexByColumnRow(columnIndex: col, rowIndex: row),
        value,
        cellStyle: cellStyle,
      );
    }

    void section(int row, String title) {
      sheet.merge(
        xlsx.CellIndex.indexByColumnRow(columnIndex: 0, rowIndex: row),
        xlsx.CellIndex.indexByColumnRow(columnIndex: 5, rowIndex: row),
      );
      cell(row, 0, xlsx.TextCellValue(title), style(header: true, size: 14));
      sheet.setRowHeight(row, 30);
    }

    const widths = [24.0, 28.0, 28.0, 24.0, 23.0, 30.0];
    for (int i = 0; i < widths.length; i++) {
      sheet.setColumnWidth(i, widths[i]);
    }
    sheet.setDefaultRowHeight(26);
    section(0, _eventName(event).toUpperCase());
    section(2, 'EVENT DETAILS');
    int row = 3;
    // Counts come from the same attendance records included in this sheet.
    int countStatus(String status) =>
        rows.where((record) => record['attendanceStatus'] == status).length;
    final details = <String, dynamic>{
      'Event ID': event['eventCode'] ?? '',
      'Location': event['locationName'] ?? '',
      'Present': countStatus('Present'),
      'Absent': countStatus('Absent'),
      'In only': countStatus('In only'),
      'Out only': countStatus('Out only'),
      'Excused': countStatus('Excused'),
      'Event started at': _exportDate(event['eventStartedAt']),
      'Date': _exportDate(event['date'], dateOnly: true),
      'Event closed at': _exportDate(event['eventClosedAt']),
      'Radius (meters)': event['radiusMeters'],
      'Description': event['description'] ?? '',
      'Points per signature': event['pointsPerSignature'],
    };
    for (final entry in details.entries) {
      final text = _excelText(entry.value);
      if (text.length > 32767) {
        throw StateError('An event detail exceeds the Excel cell limit.');
      }
      cell(
        row,
        0,
        xlsx.TextCellValue(entry.key),
        style(bold: true, centered: true, background: '#EFF6FF'),
      );
      sheet.merge(
        xlsx.CellIndex.indexByColumnRow(columnIndex: 1, rowIndex: row),
        xlsx.CellIndex.indexByColumnRow(columnIndex: 5, rowIndex: row),
      );
      final rawValue = entry.value;
      final xlsx.CellValue detailValue = rawValue is num && rawValue.isFinite
          ? xlsx.DoubleCellValue(rawValue.toDouble())
          : xlsx.TextCellValue(text);
      cell(row, 1, detailValue, style());
      sheet.setRowHeight(
        row,
        math.min(300.0, math.max(28.0, (text.length / 105).ceil() * 18.0 + 10)),
      );
      row++;
    }
    row++;
    section(row++, 'ATTENDANCE RECORD — ${rows.length} students');
    const headers = [
      'studentId',
      'firstName',
      'lastName',
      'attendanceStatus',
      'Servicing points (servicePoints)',
      'Servicing time (1 point = 1 minute)',
    ];
    for (int col = 0; col < headers.length; col++) {
      cell(row, col, xlsx.TextCellValue(headers[col]), style(header: true));
    }
    sheet.setRowHeight(row++, 38);
    if (row + rows.length > 1048576) {
      throw StateError('Attendance exceeds the Excel sheet row limit.');
    }
    const statusColors = {
      'Present': '#DCFCE7',
      'Absent': '#FEE2E2',
      'Excused': '#FEF08A',
      'In only': '#E9D5FF',
      'Out only': '#DBEAFE',
    };
    for (int i = 0; i < rows.length; i++) {
      final record = rows[i];
      final fill = i.isEven ? '#FFFFFF' : '#F8FAFC';
      for (int col = 0; col < 4; col++) {
        final value = record[headers[col]]?.toString() ?? '';
        cell(
          row,
          col,
          xlsx.TextCellValue(value),
          style(
            background: col == 3 ? statusColors[value] ?? fill : fill,
            bold: col == 3,
          ),
        );
      }
      final rawPoints = record['servicePoints'];
      final points = rawPoints is num
          ? rawPoints
          : num.tryParse(rawPoints?.toString() ?? '');
      final xlsx.CellValue value = points != null && points.isFinite
          ? xlsx.DoubleCellValue(points.toDouble())
          : xlsx.TextCellValue(_excelText(rawPoints));
      cell(row, 4, value, style(background: fill));
      cell(
        row,
        5,
        xlsx.TextCellValue(AtlasServicePoints.duration(rawPoints)),
        style(background: fill),
      );
      row++;
    }
    if (rows.isEmpty) {
      sheet.merge(
        xlsx.CellIndex.indexByColumnRow(columnIndex: 0, rowIndex: row),
        xlsx.CellIndex.indexByColumnRow(columnIndex: 5, rowIndex: row),
      );
      cell(
        row,
        0,
        xlsx.TextCellValue('No attendance records for this event.'),
        style(),
      );
    }
  }

  @override
  Widget build(BuildContext context) {
    return AdminPageShell(
      title: 'EVENTS',
      currentPage: AdminPrimaryPage.events,
      child: _buildPageContent(context),
    );
  }

  Widget _buildPageContent(BuildContext context) {
    final bottomSafeArea = MediaQuery.paddingOf(context).bottom;
    return ColoredBox(
      color: Colors.transparent,
      child: StreamBuilder<AtlasEventPage>(
        stream: _eventsFor(_selectedFilter),
        builder: (context, snapshot) {
          final events = _readEvents(snapshot);
          final filteredEvents = events.where(_matchesSearch).toList();
          final searching = _searchQuery.trim().isNotEmpty;
          final totalResults = searching
              ? filteredEvents.length
              : snapshot.data?.total ?? 0;
          final totalPages = math.max(
            1,
            (totalResults / _eventsPerPage).ceil(),
          );
          final effectivePage = math.min(_currentPage, totalPages - 1);
          final startIndex = searching ? effectivePage * _eventsPerPage : 0;
          final endIndex = math.min(
            startIndex + _eventsPerPage,
            filteredEvents.length,
          );
          final visibleEvents = filteredEvents.isEmpty
              ? <Map<String, dynamic>>[]
              : filteredEvents.sublist(startIndex, endIndex);
          if (effectivePage != _currentPage) {
            WidgetsBinding.instance.addPostFrameCallback((_) {
              if (!mounted) {
                return;
              }
              setState(() {
                _currentPage = effectivePage;
              });
            });
          }
          return GestureDetector(
            behavior: HitTestBehavior.opaque,
            onTap: () {
              FocusScope.of(context).unfocus();
            },
            child: RefreshIndicator(
              color: _primary,
              onRefresh: _refreshEvents,
              child: CustomScrollView(
                physics: const AlwaysScrollableScrollPhysics(
                  parent: ClampingScrollPhysics(),
                ),
                slivers: [
                  SliverPadding(
                    padding: EdgeInsets.fromLTRB(
                      14,
                      12,
                      14,
                      bottomSafeArea + 34,
                    ),
                    sliver: SliverToBoxAdapter(
                      child: Center(
                        child: ConstrainedBox(
                          constraints: const BoxConstraints(maxWidth: 720),
                          child: _buildMainContainer(
                            snapshot: snapshot,
                            allEvents: events,
                            totalResults: totalResults,
                            filteredEvents: filteredEvents,
                            visibleEvents: visibleEvents,
                            effectivePage: effectivePage,
                            totalPages: totalPages,
                          ),
                        ),
                      ),
                    ),
                  ),
                ],
              ),
            ),
          );
        },
      ),
    );
  }

  Widget _buildMainContainer({
    required AsyncSnapshot<AtlasEventPage> snapshot,
    required List<Map<String, dynamic>> allEvents,
    required int totalResults,
    required List<Map<String, dynamic>> filteredEvents,
    required List<Map<String, dynamic>> visibleEvents,
    required int effectivePage,
    required int totalPages,
  }) {
    return Container(
      width: double.infinity,
      padding: const EdgeInsets.fromLTRB(18, 20, 18, 23),
      decoration: BoxDecoration(
        color: Colors.white,
        borderRadius: BorderRadius.circular(20),
        boxShadow: [AtlasShadows.surface],
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Expanded(
                child: Text(
                  'EVENTS',
                  style: AtlasText.outfit(
                    color: _primary,
                    fontSize: 18,
                    fontWeight: FontWeight.w800,
                    letterSpacing: 0.8,
                  ),
                ),
              ),
            ],
          ),
          const SizedBox(height: 4),
          Text(
            '${snapshot.data?.total ?? 0} ${_filterLabel(_selectedFilter).toLowerCase()} '
            'events available. Select an event to view its details.',
            style: AtlasText.poppins(
              color: _muted,
              fontSize: 11.5,
              height: 1.45,
            ),
          ),
          const SizedBox(height: 16),
          const Divider(height: 1, thickness: 1, color: AtlasColors.border),
          const SizedBox(height: 20),
          Row(
            children: [
              Expanded(child: _buildSearchField()),
              const SizedBox(width: 8),
              _searchAction(
                icon: AtlasIcons.download_rounded,
                tooltip: 'Download all events',
                loading: _exporting,
                onPressed: _exporting ? null : _downloadAllEvents,
              ),
              const SizedBox(width: 8),
              _searchAction(
                icon: AtlasIcons.add_rounded,
                tooltip: 'Create event',
                onPressed: _exporting ? null : _createEvent,
              ),
            ],
          ),
          const SizedBox(height: 14),
          _buildFilterTabs(),
          const SizedBox(height: 18),
          if (snapshot.connectionState == ConnectionState.waiting)
            _buildLoadingState()
          else if (snapshot.hasError)
            _buildErrorState(snapshot.error)
          else if (visibleEvents.isEmpty)
            _buildEmptyState()
          else ...[
            _buildResultsInformation(totalResults, effectivePage),
            const SizedBox(height: 12),
            ...visibleEvents.map(_buildEventCard),
            const SizedBox(height: 8),
            _buildPagination(
              effectivePage: effectivePage,
              totalPages: totalPages,
              totalResults: totalResults,
            ),
          ],
        ],
      ),
    );
  }

  Widget _buildSearchField() {
    return AnimatedContainer(
      duration: const Duration(milliseconds: 150),
      curve: Curves.easeOut,
      decoration: BoxDecoration(
        color: Colors.white,
        borderRadius: BorderRadius.circular(12),
        boxShadow: [AtlasShadows.focus],
      ),
      child: AtlasFieldShell(
        child: TextField(
          controller: _searchController,
          focusNode: _searchFocusNode,
          textInputAction: TextInputAction.search,
          onChanged: (value) {
            setState(() {
              _searchQuery = value;
              _currentPage = 0;
            });
          },
          style: AtlasText.poppins(
            color: AtlasColors.text,
            fontSize: 12.5,
            fontWeight: FontWeight.w500,
          ),
          decoration: InputDecoration(
            hintText: 'Search events',
            hintStyle: AtlasText.poppins(
              color: AtlasColors.muted,
              fontSize: 12.5,
            ),
            prefixIcon: const AtlasIcon(
              AtlasIcons.search_rounded,
              color: _primary,
              size: 20,
            ),
            suffixIcon: _searchQuery.isEmpty
                ? null
                : IconButton(
                    tooltip: 'Clear search',
                    onPressed: _clearSearch,
                    icon: const AtlasIcon(
                      AtlasIcons.close_rounded,
                      color: AtlasColors.muted,
                      size: 19,
                    ),
                  ),
            filled: true,
            fillColor: Colors.white,
            contentPadding: const EdgeInsets.symmetric(
              horizontal: 14,
              vertical: 13,
            ),
            border: _searchBorder(_focusBlue.withValues(alpha: 0.35)),
            enabledBorder: _searchBorder(_focusBlue.withValues(alpha: 0.35)),
            focusedBorder: OutlineInputBorder(
              borderRadius: BorderRadius.circular(12),
              borderSide: const BorderSide(
                color: AtlasColors.lightBlue,
                width: 1.6,
              ),
            ),
          ),
        ),
      ),
    );
  }

  OutlineInputBorder _searchBorder(Color color, [double width = 1]) {
    return OutlineInputBorder(
      borderRadius: BorderRadius.circular(12),
      borderSide: BorderSide(color: color, width: width),
    );
  }

  Widget _buildFilterTabs() {
    return Container(
      width: double.infinity,
      padding: const EdgeInsets.all(6),
      decoration: BoxDecoration(
        color: _focusBlue.withValues(alpha: 0.12),
        borderRadius: BorderRadius.circular(16),
      ),
      child: Row(
        children: [
          Expanded(
            child: _buildFilterChip(filter: _EventFilter.all, label: 'All'),
          ),
          Expanded(
            child: _buildFilterChip(
              filter: _EventFilter.ongoing,
              label: 'Ongoing',
            ),
          ),
          Expanded(
            child: _buildFilterChip(
              filter: _EventFilter.upcoming,
              label: 'Upcoming',
            ),
          ),
          Expanded(
            child: _buildFilterChip(
              filter: _EventFilter.closed,
              label: 'Closed',
            ),
          ),
        ],
      ),
    );
  }

  String _filterLabel(_EventFilter filter) {
    switch (filter) {
      case _EventFilter.all:
        return 'All';
      case _EventFilter.ongoing:
        return 'Ongoing';
      case _EventFilter.upcoming:
        return 'Upcoming';
      case _EventFilter.closed:
        return 'Closed';
    }
  }

  Widget _buildFilterChip({
    required _EventFilter filter,
    required String label,
  }) {
    final selected = filter == _selectedFilter;
    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 2),
      child: InkWell(
        onTap: () {
          _selectFilter(filter);
        },
        borderRadius: BorderRadius.circular(12),
        child: AnimatedContainer(
          duration: const Duration(milliseconds: 160),
          alignment: Alignment.center,
          padding: const EdgeInsets.symmetric(horizontal: 2, vertical: 9),
          decoration: BoxDecoration(
            color: selected ? Colors.white : Colors.transparent,
            borderRadius: BorderRadius.circular(12),
          ),
          child: Text(
            label,
            style: AtlasText.outfit(
              color: selected ? _primary : _muted,
              fontSize: 10.5,
              fontWeight: FontWeight.w700,
            ),
          ),
        ),
      ),
    );
  }

  Widget _buildResultsInformation(int resultCount, int effectivePage) {
    final firstResult = effectivePage * _eventsPerPage + 1;
    final finalResult = math.min(firstResult + _eventsPerPage - 1, resultCount);
    return Row(
      children: [
        const AtlasIcon(
          AtlasIcons.event_note_outlined,
          color: _primary,
          size: 16,
        ),
        const SizedBox(width: 6),
        Expanded(
          child: Text(
            'Showing $firstResult–$finalResult '
            'of $resultCount events',
            style: AtlasText.poppins(color: AtlasColors.muted, fontSize: 11.5),
          ),
        ),
      ],
    );
  }

  Widget _buildEventCard(Map<String, dynamic> event) {
    final eventId = _eventId(event);
    final eventName = _eventName(event);
    final date = _eventShortDateLabel(event);
    final dateLabel = date.isEmpty ? _eventDateLabel(event) : date;
    final location = _eventLocation(event);
    final status = _eventStatus(event);
    final startTime = _eventStartTime(event);
    final statusColor = _statusColor(status);
    final expanded = _expandedEventIds.contains(eventId);
    return Padding(
      key: ValueKey<String>('event-card-$eventId'),
      padding: const EdgeInsets.only(bottom: 12),
      child: Container(
        width: double.infinity,
        decoration: BoxDecoration(
          color: Colors.white,
          borderRadius: BorderRadius.circular(16),
          boxShadow: [AtlasShadows.accent(statusColor)],
        ),
        child: Material(
          color: Colors.transparent,
          borderRadius: BorderRadius.circular(16),
          child: InkWell(
            onTap: () => _openEventDetails(event),
            borderRadius: BorderRadius.circular(16),
            child: Padding(
              padding: const EdgeInsets.all(14),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Row(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Container(
                        width: 40,
                        height: 40,
                        alignment: Alignment.center,
                        decoration: BoxDecoration(
                          color: AtlasColors.fill(statusColor),
                          borderRadius: BorderRadius.circular(12),
                        ),
                        child: AtlasIcon(
                          AtlasIcons.calendar_month_outlined,
                          color: statusColor,
                          size: 22,
                        ),
                      ),
                      const SizedBox(width: 10),
                      Expanded(
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Text(
                              eventName,
                              maxLines: expanded ? null : 2,
                              overflow: expanded
                                  ? TextOverflow.visible
                                  : TextOverflow.ellipsis,
                              style: AtlasText.outfit(
                                color: AtlasColors.text,
                                fontSize: 16,
                                fontWeight: FontWeight.w700,
                                height: 1.25,
                              ),
                            ),
                            const SizedBox(height: 5),
                            Text(
                              AtlasEventCodes.label(event),
                              style: AtlasText.poppins(
                                color: _muted,
                                fontSize: 11,
                                height: 1.5,
                              ),
                            ),
                          ],
                        ),
                      ),
                      IconButton(
                        tooltip: expanded
                            ? 'Hide extra details'
                            : 'Show extra details',
                        color: _primary,
                        onPressed: () {
                          setState(() {
                            if (expanded) {
                              _expandedEventIds.remove(eventId);
                            } else {
                              _expandedEventIds.add(eventId);
                            }
                          });
                        },
                        icon: AtlasIcon(
                          expanded
                              ? AtlasIcons.keyboard_arrow_up_rounded
                              : AtlasIcons.keyboard_arrow_down_rounded,
                        ),
                      ),
                    ],
                  ),
                  if (expanded) ...[
                    Text(
                      '$dateLabel · $startTime',
                      style: AtlasText.poppins(color: _primary, fontSize: 12),
                    ),
                    const SizedBox(height: 12),
                    const Divider(height: 1, color: AtlasColors.border),
                    const SizedBox(height: 11),
                    _buildStatusBadge(status, statusColor),
                    const SizedBox(height: 9),
                    Row(
                      children: [
                        Expanded(
                          child: _smallDetailBox(
                            label: 'POINTS',
                            value: _pointsLabel(event),
                            icon: AtlasIcons.volunteer_activism_outlined,
                            color: AtlasColors.green,
                          ),
                        ),
                        const SizedBox(width: 9),
                        Expanded(
                          child: _smallDetailBox(
                            label: 'RADIUS',
                            value: _radiusLabel(event),
                            icon: AtlasIcons.radar_rounded,
                            color: AtlasColors.amber,
                          ),
                        ),
                      ],
                    ),
                    const SizedBox(height: 10),
                    _smallDetailBox(
                      label: 'EVENT LOCATION',
                      value: location,
                      icon: AtlasIcons.location_on_outlined,
                      color: AtlasColors.red,
                    ),
                  ],
                  const SizedBox.shrink(),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }

  Widget _buildStatusBadge(String status, Color statusColor) {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 5),
      decoration: BoxDecoration(
        color: AtlasColors.fill(statusColor),
        borderRadius: BorderRadius.circular(20),
      ),
      child: Text(
        status.toUpperCase(),
        style: AtlasText.outfit(
          color: AtlasColors.ink(statusColor),
          fontSize: 10.5,
          fontWeight: FontWeight.w800,
          letterSpacing: 0.3,
        ),
      ),
    );
  }

  Widget _smallDetailBox({
    required String label,
    required String value,
    required IconData icon,
    required Color color,
  }) {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 10),
      decoration: BoxDecoration(
        color: Colors.white,
        borderRadius: BorderRadius.circular(12),
      ),
      child: Row(
        children: [
          Container(
            width: 30,
            height: 30,
            alignment: Alignment.center,
            decoration: BoxDecoration(
              color: AtlasColors.fill(color),
              borderRadius: BorderRadius.circular(12),
            ),
            child: AtlasIcon(icon, color: color, size: 17),
          ),
          const SizedBox(width: 7),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  label,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: AtlasText.outfit(
                    color: _muted,
                    fontSize: 12,
                    fontWeight: FontWeight.w700,
                    letterSpacing: 0.25,
                  ),
                ),
                const SizedBox(height: 2),
                Text(
                  value,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: AtlasText.poppins(
                    color: AtlasColors.text,
                    fontSize: 12,
                    fontWeight: FontWeight.w600,
                  ),
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildPagination({
    required int effectivePage,
    required int totalPages,
    required int totalResults,
  }) {
    if (totalResults <= _eventsPerPage) {
      return const SizedBox.shrink();
    }
    final visiblePages = _visiblePageIndexes(effectivePage, totalPages);
    return Column(
      children: [
        const SizedBox(height: 10),
        Row(
          children: [
            _paginationArrow(
              tooltip: 'Previous page',
              icon: AtlasIcons.chevron_left_rounded,
              enabled: effectivePage > 0,
              onPressed: _goToPreviousPage,
            ),
            const SizedBox(width: 7),
            Expanded(
              child: Row(
                mainAxisAlignment: MainAxisAlignment.center,
                children: visiblePages.map((page) {
                  return Padding(
                    padding: const EdgeInsets.symmetric(horizontal: 3),
                    child: _pageButton(
                      pageIndex: page,
                      selected: page == effectivePage,
                    ),
                  );
                }).toList(),
              ),
            ),
            const SizedBox(width: 7),
            _paginationArrow(
              tooltip: 'Next page',
              icon: AtlasIcons.chevron_right_rounded,
              enabled: effectivePage < totalPages - 1,
              onPressed: () {
                _goToNextPage(totalPages);
              },
            ),
          ],
        ),
        const SizedBox(height: 9),
        Text(
          'Page ${effectivePage + 1} '
          'of $totalPages',
          style: AtlasText.poppins(color: _muted, fontSize: 11.5),
        ),
      ],
    );
  }

  List<int> _visiblePageIndexes(int currentPage, int totalPages) {
    if (totalPages <= 5) {
      return List<int>.generate(totalPages, (index) => index);
    }
    var start = currentPage - 2;
    var end = currentPage + 2;
    if (start < 0) {
      start = 0;
      end = 4;
    }
    if (end >= totalPages) {
      end = totalPages - 1;
      start = end - 4;
    }
    return List<int>.generate(end - start + 1, (index) => start + index);
  }

  Widget _pageButton({required int pageIndex, required bool selected}) {
    return InkWell(
      onTap: () {
        _goToPage(pageIndex);
      },
      borderRadius: BorderRadius.circular(8),
      child: AnimatedContainer(
        duration: const Duration(milliseconds: 160),
        width: 32,
        height: 32,
        alignment: Alignment.center,
        decoration: BoxDecoration(
          color: selected ? _primary : _focusBlue.withValues(alpha: 0.12),
          borderRadius: BorderRadius.circular(8),
        ),
        child: Text(
          '${pageIndex + 1}',
          style: AtlasText.poppins(
            color: selected ? Colors.white : _primary,
            fontSize: 11.5,
            fontWeight: FontWeight.w400,
          ),
        ),
      ),
    );
  }

  Widget _paginationArrow({
    required String tooltip,
    required IconData icon,
    required bool enabled,
    required VoidCallback onPressed,
  }) {
    return IconButton(
      tooltip: tooltip,
      onPressed: enabled ? onPressed : null,
      style: IconButton.styleFrom(
        foregroundColor: _primary,
        disabledForegroundColor: AtlasColors.border,
        backgroundColor: _focusBlue.withValues(alpha: enabled ? 0.14 : 0.05),
        minimumSize: const Size(36, 36),
        maximumSize: const Size(36, 36),
        padding: EdgeInsets.zero,
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(12)),
      ),
      icon: AtlasIcon(icon, size: 20),
    );
  }

  Widget _buildLoadingState() {
    return SizedBox(
      height: 300,
      child: Center(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            const SizedBox(
              width: 34,
              height: 34,
              child: CircularProgressIndicator(
                color: _primary,
                strokeWidth: 2.7,
              ),
            ),
            const SizedBox(height: 14),
            Text(
              'Loading events…',
              style: AtlasText.outfit(
                color: _muted,
                fontSize: 12,
                fontWeight: FontWeight.w700,
              ),
            ),
          ],
        ),
      ),
    );
  }

  Widget _buildErrorState(Object? error) {
    final permissionDenied =
        error is FirebaseException && error.code == 'permission-denied';
    return Container(
      width: double.infinity,
      padding: const EdgeInsets.symmetric(horizontal: 20, vertical: 30),
      decoration: BoxDecoration(
        color: AtlasColors.redFill,
        borderRadius: BorderRadius.circular(16),
      ),
      child: Column(
        children: [
          Container(
            width: 58,
            height: 58,
            alignment: Alignment.center,
            decoration: BoxDecoration(
              color: AtlasColors.redFill,
              borderRadius: BorderRadius.circular(16),
            ),
            child: const AtlasIcon(
              AtlasIcons.error_outline_rounded,
              color: _red,
              size: 31,
            ),
          ),
          const SizedBox(height: 13),
          Text(
            'Unable to load events',
            style: AtlasText.outfit(
              color: _primary,
              fontSize: 14,
              fontWeight: FontWeight.w700,
            ),
          ),
          const SizedBox(height: 6),
          Text(
            permissionDenied
                ? 'ATLAS does not have permission to load events. '
                      'Check and deploy the Firestore rules.'
                : 'Check your internet connection and try again.',
            textAlign: TextAlign.center,
            style: AtlasText.poppins(color: _muted, fontSize: 12, height: 1.5),
          ),
          const SizedBox(height: 14),
          TextButton.icon(
            onPressed: _refreshEvents,
            style: TextButton.styleFrom(
              foregroundColor: _primary,
              backgroundColor: _focusBlue.withValues(alpha: 0.16),
              shape: RoundedRectangleBorder(
                borderRadius: BorderRadius.circular(12),
              ),
            ),
            icon: const AtlasIcon(AtlasIcons.refresh_rounded, size: 18),
            label: Text(
              'TRY AGAIN',
              style: AtlasText.outfit(
                fontSize: 12,
                fontWeight: FontWeight.w700,
              ),
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildEmptyState() {
    final searching = _searchQuery.trim().isNotEmpty;
    return Container(
      width: double.infinity,
      padding: const EdgeInsets.symmetric(horizontal: 20, vertical: 35),
      decoration: BoxDecoration(
        color: AtlasColors.background,
        borderRadius: BorderRadius.circular(16),
      ),
      child: Column(
        children: [
          Container(
            width: 60,
            height: 60,
            alignment: Alignment.center,
            decoration: BoxDecoration(
              color: _focusBlue.withValues(alpha: 0.20),
              borderRadius: BorderRadius.circular(16),
            ),
            child: AtlasIcon(
              searching
                  ? AtlasIcons.event_busy_outlined
                  : AtlasIcons.calendar_month_outlined,
              color: _primary,
              size: 32,
            ),
          ),
          const SizedBox(height: 13),
          Text(
            searching ? 'No matching events' : 'No events available',
            textAlign: TextAlign.center,
            style: AtlasText.outfit(
              color: AtlasColors.text,
              fontSize: 14,
              fontWeight: FontWeight.w700,
            ),
          ),
          const SizedBox(height: 6),
          Text(
            searching
                ? 'Try searching with another event name, location, or date.'
                : 'There are no events available in the selected category.',
            textAlign: TextAlign.center,
            style: AtlasText.poppins(color: _muted, fontSize: 12, height: 1.5),
          ),
        ],
      ),
    );
  }
}

class _EventsWorkbook {
  const _EventsWorkbook(this.bytes, this.events, this.records);
  final Uint8List bytes;
  final int events;
  final int records;
}

class _AtlasMessageDialog extends StatelessWidget {
  const _AtlasMessageDialog({
    required this.icon,
    required this.color,
    required this.title,
    required this.message,
    this.primaryLabel,
    this.secondaryLabel,
    this.onPrimary,
    this.onSecondary,
    this.showProgress = false,
  });
  final IconData icon;
  final Color color;
  final String title;
  final String message;
  final String? primaryLabel;
  final String? secondaryLabel;
  static const Color primaryColor = AtlasColors.primary;
  final VoidCallback? onPrimary;
  final VoidCallback? onSecondary;
  final bool showProgress;
  @override
  Widget build(BuildContext context) => AtlasFeedback(
    icon: icon,
    color: color,
    title: title,
    message: message,
    primaryLabel: primaryLabel,
    secondaryLabel: secondaryLabel,
    primaryColor: primaryColor,
    onPrimary: onPrimary,
    onSecondary: onSecondary,
    showProgress: showProgress,
  );
}
