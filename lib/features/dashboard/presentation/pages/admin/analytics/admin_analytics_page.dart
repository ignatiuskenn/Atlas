import '../../../../../../core/services/atlas_service_points.dart';
import '../../../../../../core/services/atlas_operation.dart';
import '../../../../../../core/theme/atlas_design.dart';

import 'dart:math' as math;
import 'dart:typed_data';

import 'package:excel_community/excel_community.dart' as xlsx;
import 'package:file_picker/file_picker.dart';
import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:flutter/material.dart';

import 'ai_analytics_page.dart';
import '../../../widgets/admin_page_shell.dart';

class AdminAnalyticsPage extends StatefulWidget {
  const AdminAnalyticsPage({super.key});
  @override
  State<AdminAnalyticsPage> createState() => _AdminAnalyticsPageState();
}

class _AdminAnalyticsPageState extends State<AdminAnalyticsPage> {
  static const Color _primary = AtlasColors.primary;
  static const Color _focusBlue = AtlasColors.lightBlue;
  static const Color _muted = AtlasColors.muted;
  static const Color _green = AtlasColors.green;
  static const Color _red = AtlasColors.red;
  static const Color _orange = AtlasColors.amber;
  static const Color _purple = AtlasColors.purple;
  static const Color _blue = AtlasColors.blue;
  final FirebaseFirestore _firestore = FirebaseFirestore.instance;
  bool _exporting = false;
  bool _isLoading = true;
  String? _errorMessage;
  int _totalEvents = 0;
  int _totalStudents = 0;
  int _ongoingEvents = 0;
  int _upcomingEvents = 0;
  int _closedEvents = 0;
  int _present = 0;
  int _absent = 0;
  int _inOnly = 0;
  int _outOnly = 0;
  int _excused = 0;
  double get _attendanceRate {
    final total = _present + _absent + _inOnly + _outOnly + _excused;
    if (total == 0) {
      return 0;
    }
    return (_present / total) * 100;
  }

  int get _totalAttendanceRecords {
    return _present + _absent + _inOnly + _outOnly + _excused;
  }

  @override
  void initState() {
    super.initState();
    _loadAnalytics();
  }

  Future<void> _loadAnalytics() async {
    return AtlasOperation.run(() async {
      final atlasAttempt = AtlasOperation.current;

      if (!mounted) {
        return;
      }
      setState(() {
        _isLoading = true;
        _errorMessage = null;
      });
      try {
        final results = await AtlasOperation.wait(
          Future.wait([
            _firestore
                .collection('events')
                .get(const GetOptions(source: Source.serverAndCache)),
            _firestore
                .collection('students')
                .get(const GetOptions(source: Source.serverAndCache)),
          ]),
          atlasAttempt,
        );
        atlasAttempt?.check();
        final eventsSnapshot = results[0];
        final studentsSnapshot = results[1];
        var ongoing = 0;
        var upcoming = 0;
        var closed = 0;
        for (final document in eventsSnapshot.docs) {
          final data = document.data();
          final status = _eventStatus(data);
          switch (status) {
            case 'ongoing':
            case 'in':
            case 'out':
            case 'signinclosed':
            case 'sign_in_closed':
            case 'timeout':
            case 'time_out':
              ongoing++;
            case 'closed':
            case 'completed':
              closed++;
            default:
              upcoming++;
          }
        }
        var present = 0;
        var absent = 0;
        var inOnly = 0;
        var outOnly = 0;
        var excused = 0;
        for (final document in studentsSnapshot.docs) {
          final data = document.data();
          present += _integerValue(data['present']);
          absent += _integerValue(data['absent']);
          inOnly += _integerValue(data['inOnly'] ?? data['in_only']);
          outOnly += _integerValue(data['outOnly'] ?? data['out_only']);
          excused += _integerValue(data['excused']);
        }
        if (!mounted) {
          return;
        }
        setState(() {
          _totalEvents = eventsSnapshot.docs.length;
          _totalStudents = studentsSnapshot.docs.length;
          _ongoingEvents = ongoing;
          _upcomingEvents = upcoming;
          _closedEvents = closed;
          _present = present;
          _absent = absent;
          _inOnly = inOnly;
          _outOnly = outOnly;
          _excused = excused;
          _isLoading = false;
        });
      } on FirebaseException catch (error) {
        if (!mounted) {
          return;
        }
        setState(() {
          _isLoading = false;
          if (error.code == 'permission-denied') {
            _errorMessage =
                'ATLAS does not have permission to read analytics data.';
          } else {
            _errorMessage =
                error.message ?? 'Analytics data could not be loaded.';
          }
        });
      } catch (_) {
        if (!mounted) {
          return;
        }
        setState(() {
          _isLoading = false;
          _errorMessage =
              'Analytics data could not be loaded. Please try again.';
        });
      }
    });
  }

  int _integerValue(Object? value) {
    if (value is num) {
      return value.toInt();
    }
    return int.tryParse(value?.toString() ?? '') ?? 0;
  }

  String _eventStatus(Map<String, dynamic> data) {
    final value =
        data['status'] ??
        data['eventStatus'] ??
        data['phase'] ??
        data['eventPhase'];
    return value?.toString().trim().toLowerCase().replaceAll(' ', '') ??
        'upcoming';
  }

  void _openAiAnalytics() {
    Navigator.of(context)
        .push(MaterialPageRoute<void>(builder: (_) => const AiAnalyticsPage()));
  }

  @override
  Widget build(BuildContext context) {
    return AdminPageShell(
      title: 'ANALYTICS',
      currentPage: AdminPrimaryPage.analytics,
      child: _buildPageContent(context),
    );
  }

  Widget _buildPageContent(BuildContext context) {
    return ColoredBox(
      color: Colors.transparent,
      child: Stack(
        children: [
          RefreshIndicator(
            color: _primary,
            onRefresh: _loadAnalytics,
            child: ListView(
              physics: const AlwaysScrollableScrollPhysics(
                parent: ClampingScrollPhysics(),
              ),
              padding: const EdgeInsets.fromLTRB(12, 24, 12, 110),
              children: [
                Center(
                  child: ConstrainedBox(
                    constraints: const BoxConstraints(maxWidth: 720),
                    child: _buildMainContainer(),
                  ),
                ),
              ],
            ),
          ),
          Positioned(right: 18, bottom: 18, child: _buildAiButton()),
        ],
      ),
    );
  }

  Widget _buildMainContainer() {
    return Container(
      width: double.infinity,
      padding: const EdgeInsets.fromLTRB(18, 22, 18, 26),
      decoration: BoxDecoration(
        color: Colors.white,
        borderRadius: BorderRadius.circular(20),
        boxShadow: [AtlasShadows.surface],
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(
            'ANALYTICS',
            style: AtlasText.outfit(
              color: _primary,
              fontSize: 21,
              fontWeight: FontWeight.w700,
              letterSpacing: 0.9,
            ),
          ),
          const SizedBox(height: 5),
          Text(
            'Review attendance performance, event activity, and '
            'student participation.',
            style: AtlasText.poppins(
              color: _muted,
              fontSize: 11.5,
              height: 1.45,
            ),
          ),
          const SizedBox(height: 16),
          const Divider(height: 1, thickness: 1, color: AtlasColors.border),
          const SizedBox(height: 20),
          if (_isLoading)
            _buildLoadingState()
          else if (_errorMessage != null)
            _buildErrorState()
          else
            _buildAnalyticsContent(),
        ],
      ),
    );
  }

  Widget _buildLoadingState() {
    return SizedBox(
      height: 430,
      child: Center(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Container(
              width: 62,
              height: 62,
              alignment: Alignment.center,
              decoration: BoxDecoration(
                color: _focusBlue.withValues(alpha: 0.15),
                borderRadius: BorderRadius.circular(16),
              ),
              child: const SizedBox(
                width: 29,
                height: 29,
                child: CircularProgressIndicator(
                  color: _primary,
                  strokeWidth: 2.8,
                ),
              ),
            ),
            const SizedBox(height: 15),
            Text(
              'Loading analytics…',
              style: AtlasText.poppins(
                color: _muted,
                fontSize: 12,
                fontWeight: FontWeight.w500,
              ),
            ),
          ],
        ),
      ),
    );
  }

  Widget _buildErrorState() {
    return Container(
      width: double.infinity,
      padding: const EdgeInsets.all(24),
      decoration: BoxDecoration(
        color: AtlasColors.fill(_red),
        borderRadius: BorderRadius.circular(16),
      ),
      child: Column(
        children: [
          Container(
            width: 58,
            height: 58,
            alignment: Alignment.center,
            decoration: BoxDecoration(
              color: AtlasColors.fill(_red),
              borderRadius: BorderRadius.circular(16),
            ),
            child: const AtlasIcon(
              AtlasIcons.error_outline_rounded,
              color: _red,
              size: 30,
            ),
          ),
          const SizedBox(height: 13),
          Text(
            'Unable to load analytics',
            textAlign: TextAlign.center,
            style: AtlasText.outfit(
              color: _primary,
              fontSize: 18,
              fontWeight: FontWeight.w700,
            ),
          ),
          const SizedBox(height: 6),
          Text(
            _errorMessage!,
            textAlign: TextAlign.center,
            style: AtlasText.poppins(
              color: _muted,
              fontSize: 11.5,
              height: 1.5,
            ),
          ),
          const SizedBox(height: 14),
          AtlasActionShell(
            child: FilledButton.icon(
              onPressed: _loadAnalytics,
              style: FilledButton.styleFrom(
                backgroundColor: _primary,
                foregroundColor: Colors.white,
                shape: RoundedRectangleBorder(
                  borderRadius: BorderRadius.circular(12),
                ),
              ),
              icon: const AtlasIcon(AtlasIcons.refresh_rounded, size: 19),
              label: Text(
                'TRY AGAIN',
                style: AtlasText.outfit(fontWeight: FontWeight.w700),
              ),
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildAnalyticsContent() {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        SizedBox(
          width: double.infinity,
          child: AtlasActionShell(
            child: FilledButton.icon(
              onPressed: _exporting ? null : _downloadAllEvents,
              icon: _exporting
                  ? const SizedBox(
                      width: 18,
                      height: 18,
                      child: CircularProgressIndicator(
                        strokeWidth: 2,
                        color: Colors.white,
                      ),
                    )
                  : const AtlasIcon(AtlasIcons.download_rounded, size: 20),
              label: const Text('DOWNLOAD FILE FOR SERVICING'),
              style: FilledButton.styleFrom(
                backgroundColor: _primary,
                foregroundColor: Colors.white,
                minimumSize: const Size.fromHeight(48),
                textStyle: AtlasText.outfit(
                  fontSize: 10.5,
                  fontWeight: FontWeight.w700,
                ),
                shape: RoundedRectangleBorder(
                  borderRadius: BorderRadius.circular(12),
                ),
              ),
            ),
          ),
        ),
        const SizedBox(height: 22),
        _sectionTitle(
          title: 'OVERVIEW',
          subtitle: 'Current ATLAS system totals.',
        ),
        const SizedBox(height: 13),
        _buildOverviewCards(),
        const SizedBox(height: 22),
        _sectionDivider(),
        const SizedBox(height: 21),
        _sectionTitle(
          title: 'EVENT STATUS',
          subtitle: 'Distribution of events by their current phase.',
        ),
        const SizedBox(height: 13),
        _buildEventStatusCard(),
        const SizedBox(height: 22),
        _sectionDivider(),
        const SizedBox(height: 21),
        _sectionTitle(
          title: 'ATTENDANCE DISTRIBUTION',
          subtitle: 'Combined attendance results from student records.',
        ),
        const SizedBox(height: 13),
        _buildAttendanceRateCard(),
        const SizedBox(height: 13),
        _buildAttendanceDistribution(),
      ],
    );
  }

  Widget _buildOverviewCards() {
    return LayoutBuilder(
      builder: (context, constraints) {
        final width = constraints.maxWidth >= 520
            ? (constraints.maxWidth - 12) / 2
            : constraints.maxWidth;
        return Wrap(
          spacing: 12,
          runSpacing: 12,
          children: [
            _summaryCard(
              width: width,
              title: 'TOTAL EVENTS',
              value: _totalEvents.toString(),
              icon: AtlasIcons.calendar_month_outlined,
              color: _blue,
            ),
            _summaryCard(
              width: width,
              title: 'TOTAL STUDENTS',
              value: _totalStudents.toString(),
              icon: AtlasIcons.people_outline_rounded,
              color: _purple,
            ),
            _summaryCard(
              width: width,
              title: 'ATTENDANCE RECORDS',
              value: _totalAttendanceRecords.toString(),
              icon: AtlasIcons.fact_check_outlined,
              color: _green,
            ),
          ],
        );
      },
    );
  }

  Widget _summaryCard({
    required double width,
    required String title,
    required String value,
    required IconData icon,
    required Color color,
  }) {
    return Container(
      width: width,
      padding: const EdgeInsets.all(15),
      decoration: BoxDecoration(
        color: AtlasColors.fill(color),
        borderRadius: BorderRadius.circular(16),
      ),
      child: Row(
        children: [
          Container(
            width: 45,
            height: 45,
            alignment: Alignment.center,
            decoration: BoxDecoration(
              color: AtlasColors.fill(color),
              borderRadius: BorderRadius.circular(12),
            ),
            child: AtlasIcon(icon, color: color, size: 23),
          ),
          const SizedBox(width: 12),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  value,
                  style: AtlasText.outfit(
                    color: _primary,
                    fontSize: 22,
                    fontWeight: FontWeight.w700,
                    height: 1,
                  ),
                ),
                const SizedBox(height: 5),
                Text(
                  title,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: AtlasText.poppins(
                    color: _muted,
                    fontSize: 9.5,
                    fontWeight: FontWeight.w600,
                    letterSpacing: 0.35,
                  ),
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildEventStatusCard() {
    final maximum = [_upcomingEvents, _ongoingEvents, _closedEvents].fold<int>(
      1,
      (current, value) {
        return value > current ? value : current;
      },
    );
    return Container(
      padding: const EdgeInsets.all(16),
      decoration: BoxDecoration(
        color: AtlasColors.background,
        borderRadius: BorderRadius.circular(16),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(
            'Event status breakdown',
            style: AtlasText.outfit(
              color: _primary,
              fontWeight: FontWeight.w700,
            ),
          ),
          const SizedBox(height: 16),
          _analyticsBar(
            label: 'Upcoming',
            value: _upcomingEvents,
            maximum: maximum,
            color: _blue,
          ),
          const SizedBox(height: 15),
          _analyticsBar(
            label: 'Ongoing',
            value: _ongoingEvents,
            maximum: maximum,
            color: _green,
          ),
          const SizedBox(height: 15),
          _analyticsBar(
            label: 'Closed',
            value: _closedEvents,
            maximum: maximum,
            color: _muted,
          ),
        ],
      ),
    );
  }

  Widget _buildAttendanceRateCard() {
    return Container(
      width: double.infinity,
      padding: const EdgeInsets.all(17),
      decoration: BoxDecoration(
        gradient: LinearGradient(
          colors: [_primary, _primary.withValues(alpha: 0.88)],
        ),
        borderRadius: BorderRadius.circular(16),
        boxShadow: [AtlasShadows.accent(_primary)],
      ),
      child: Row(
        children: [
          Container(
            width: 60,
            height: 60,
            alignment: Alignment.center,
            decoration: BoxDecoration(
              color: Colors.white.withValues(alpha: 0.12),
              borderRadius: BorderRadius.circular(16),
            ),
            child: const AtlasIcon(
              AtlasIcons.donut_large_rounded,
              color: Colors.white,
              size: 29,
            ),
          ),
          const SizedBox(width: 14),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  '${_attendanceRate.toStringAsFixed(1)}%',
                  style: AtlasText.outfit(
                    color: Colors.white,
                    fontSize: 27,
                    fontWeight: FontWeight.w800,
                    height: 1,
                  ),
                ),
                const SizedBox(height: 6),
                Text(
                  'OVERALL PRESENT RATE',
                  style: AtlasText.poppins(
                    color: AtlasColors.lightFill,
                    fontSize: 10,
                    fontWeight: FontWeight.w600,
                    letterSpacing: 0.5,
                  ),
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildAttendanceDistribution() {
    final maximum = [_present, _absent, _inOnly, _outOnly, _excused].fold<int>(
      1,
      (current, value) {
        return value > current ? value : current;
      },
    );
    return Container(
      padding: const EdgeInsets.all(16),
      decoration: BoxDecoration(
        color: AtlasColors.background,
        borderRadius: BorderRadius.circular(16),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(
            'Attendance by status',
            style: AtlasText.outfit(
              color: _primary,
              fontWeight: FontWeight.w700,
            ),
          ),
          const SizedBox(height: 16),
          _analyticsBar(
            label: 'Present',
            value: _present,
            maximum: maximum,
            color: AtlasColors.green,
          ),
          const SizedBox(height: 14),
          _analyticsBar(
            label: 'Absent',
            value: _absent,
            maximum: maximum,
            color: AtlasColors.red,
          ),
          const SizedBox(height: 14),
          _analyticsBar(
            label: 'In Only',
            value: _inOnly,
            maximum: maximum,
            color: AtlasColors.purple,
          ),
          const SizedBox(height: 14),
          _analyticsBar(
            label: 'Out Only',
            value: _outOnly,
            maximum: maximum,
            color: AtlasColors.blue,
          ),
          const SizedBox(height: 14),
          _analyticsBar(
            label: 'Excused',
            value: _excused,
            maximum: maximum,
            color: AtlasColors.yellow,
          ),
        ],
      ),
    );
  }

  Widget _analyticsBar({
    required String label,
    required int value,
    required int maximum,
    required Color color,
  }) {
    final progress = maximum <= 0 ? 0.0 : value / maximum;
    return Column(
      children: [
        Row(
          children: [
            Expanded(
              child: Text(
                label,
                style: AtlasText.poppins(
                  color: AtlasColors.text,
                  fontSize: 11.5,
                  fontWeight: FontWeight.w600,
                ),
              ),
            ),
            Text(
              value.toString(),
              style: AtlasText.outfit(
                color: AtlasColors.ink(color),
                fontSize: 13,
                fontWeight: FontWeight.w700,
              ),
            ),
          ],
        ),
        const SizedBox(height: 7),
        ClipRRect(
          borderRadius: BorderRadius.circular(20),
          child: LinearProgressIndicator(
            minHeight: 8,
            value: progress.clamp(0.0, 1.0),
            backgroundColor: color.withValues(alpha: 0.10),
            valueColor: AlwaysStoppedAnimation<Color>(color),
          ),
        ),
      ],
    );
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
            message: 'Export every event and its attendance records to one Excel file. Each event will have its own sheet.',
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
          mimeType: 'application/vnd.openxmlformats-officedocument.spreadsheetml.sheet',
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
        (a, b) =>
            _eventName(a.data())
                .toLowerCase()
                .compareTo(_eventName(b.data()).toLowerCase()),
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

  String _eventName(Map<String, dynamic> event) {
    final value = event['eventName'] ?? event['name'] ?? event['title'];
    final result = value?.toString().trim() ?? '';
    return result.isEmpty ? 'Unnamed Event' : result;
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

  Widget _sectionTitle({required String title, required String subtitle}) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text(
          title,
          style: AtlasText.outfit(
            color: _primary,
            fontSize: 15.5,
            fontWeight: FontWeight.w700,
            letterSpacing: 0.55,
          ),
        ),
        const SizedBox(height: 4),
        Text(
          subtitle,
          style: AtlasText.poppins(color: _muted, fontSize: 10.5, height: 1.45),
        ),
      ],
    );
  }

  Widget _sectionDivider() {
    return const Divider(height: 1, thickness: 1, color: AtlasColors.border);
  }

  Widget _buildAiButton() {
    return FloatingActionButton.extended(
      heroTag: 'adminAiAnalyticsButton',
      onPressed: _openAiAnalytics,
      elevation: 7,
      backgroundColor: _primary,
      foregroundColor: Colors.white,
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(16)),
      icon: Container(
        width: 31,
        height: 31,
        alignment: Alignment.center,
        decoration: BoxDecoration(
          color: Colors.white.withValues(alpha: 0.13),
          borderRadius: BorderRadius.circular(12),
        ),
        child: const AtlasIcon(AtlasIcons.auto_awesome_rounded, size: 18),
      ),
      label: Text(
        'AI ANALYTICS',
        style: AtlasText.outfit(
          fontSize: 11.5,
          fontWeight: FontWeight.w700,
          letterSpacing: 0.4,
        ),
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
