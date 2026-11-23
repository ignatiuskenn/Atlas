import 'dart:async';
import 'dart:convert';
import 'dart:typed_data';

import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:firebase_auth/firebase_auth.dart';

import '../services/atlas_direct_import_service.dart';

import 'package:csv/csv.dart';
import 'package:excel_community/excel_community.dart' as excel;
import 'package:file_picker/file_picker.dart';
import 'package:flutter/material.dart';

import '../services/atlas_operation.dart';
import '../theme/atlas_design.dart';
import '../../features/dashboard/presentation/widgets/admin_page_shell.dart';

class _AtlasImportDraft {
  _AtlasImportDraft(this.rows, this.sourceRows, this.fileName)
    : savedAt = DateTime.now();
  final List<Map<String, dynamic>> rows;
  final List<int> sourceRows;
  final String fileName;
  final DateTime savedAt;
}

class AtlasMaintenanceImportPage extends StatefulWidget {
  const AtlasMaintenanceImportPage({
    required this.kind,
    this.embedded = false,
    this.externalBusy = false,
    this.onBusyChanged,
    this.onCancelChanged,
    this.onProgress,
    super.key,
  });
  final String kind;
  final bool embedded;
  final bool externalBusy;
  final ValueChanged<bool>? onBusyChanged;
  final ValueChanged<VoidCallback?>? onCancelChanged;
  final void Function(String title, String message, double? fraction)?
  onProgress;
  @override
  State<AtlasMaintenanceImportPage> createState() =>
      _AtlasMaintenanceImportPageState();
}

class _AtlasMaintenanceImportPageState
    extends State<AtlasMaintenanceImportPage> {
  static const eventFields = [
    'importKey',
    'eventName',
    'description',
    'date',
    'startTime',
    'status',
    'pointsPerSignature',
    'noSignOut',
    'locationName',
    'latitude',
    'longitude',
    'radiusMeters',
    'eventStartedAt',
    'signInCutoff',
    'outStart',
    'eventClosedAt',
  ];
  static const attendanceFields = [
    'eventCode',
    'studentId',
    'attendanceStatus',
    'timeIn',
    'timeOut',
  ];
  static final _drafts = <String, _AtlasImportDraft>{};
  String get _draftKey =>
      '${FirebaseAuth.instance.currentUser?.uid ?? 'signed-out'}/${widget.kind}';
  String _lastError = '';

  @override
  void initState() {
    super.initState();
    _drafts.removeWhere(
      (_, value) =>
          DateTime.now().difference(value.savedAt) >
          const Duration(minutes: 30),
    );
    final draft = _drafts[_draftKey];
    if (draft != null && FirebaseAuth.instance.currentUser != null) {
      _rows = draft.rows.map((row) => Map<String, dynamic>.from(row)).toList();
      _sourceRows = List<int>.from(draft.sourceRows);
      _fileName = draft.fileName;
      _lastError = 'Your selected file was restored. Tap RETRY PREVIEW to check it again.';
    }
  }

  @override
  void dispose() {
    _attempt?.cancel();
    super.dispose();
  }

  void _rememberDraft() {
    if (FirebaseAuth.instance.currentUser == null) return;
    _drafts[_draftKey] = _AtlasImportDraft(
      _rows.map((row) => Map<String, dynamic>.from(row)).toList(),
      List<int>.from(_sourceRows),
      _fileName,
    );
  }

  List<Map<String, dynamic>> _rows = [], _preview = [];
  List<int> _sourceRows = [];
  bool _busy = false;
  double? _fraction;
  String _progress = '', _fileName = '';
  AtlasAttempt? _attempt;
  final _importer = AtlasDirectImportService();
  bool get _events => widget.kind == 'events';
  List<String> get _headers => _events ? eventFields : attendanceFields;

  Future<void> _message(String title, String text, {bool success = false}) =>
      showDialog<void>(
        context: context,
        barrierDismissible: false,
        builder: (c) => AtlasFeedback(
          icon: success
              ? AtlasIcons.check_circle_outline_rounded
              : AtlasIcons.error_outline_rounded,
          color: success ? AtlasColors.green : AtlasColors.red,
          title: title,
          message: text,
          primaryLabel: 'OK',
          onPrimary: () => Navigator.pop(c),
          onClose: () => Navigator.pop(c),
        ),
      );
  Future<void> _run(
    String text,
    Future<void> Function() work,
  ) => AtlasOperation.run(() async {
    if (_busy || widget.externalBusy) {
      return;
    }
    _attempt = AtlasOperation.current;
    AtlasOperation.describe('Importing data', text);
    setState(() {
      _busy = true;
      _lastError = '';
      _progress = text;
      _fraction = null;
    });
    widget.onProgress?.call(
      _events ? 'Importing events' : 'Importing student attendance',
      text,
      null,
    );
    widget.onCancelChanged?.call(() {
      _attempt?.cancel();
    });
    widget.onBusyChanged?.call(true);
    try {
      await work();
    } on AtlasCancelled {
      /* A committed row is never rolled back. */
    } catch (e) {
      if (mounted) {
        if (e is StateError &&
            e.message.toString().toLowerCase().contains('preview')) {
          setState(() => _preview = []);
        }
        final detail = _connectionFailure(e)
            ? 'Could not reach Firestore. Restore the connection, then retry.'
            : e is FirebaseException
            ? e.message ?? e.code
            : e is StateError
            ? e.message.toString()
            : e.toString();
        setState(() => _lastError = detail);
        await _message(
          'Import paused',
          '$detail\n\n${_rows.isNotEmpty ? 'Your selected file is retained. Tap OK, stay on this page, and use RETRY PREVIEW. ' : ''}'
              'If saving had started, already committed rows remain saved. A retry checks them again.',
        );
      }
    } finally {
      _attempt = null;
      widget.onCancelChanged?.call(null);
      widget.onBusyChanged?.call(false);
      if (mounted) {
        setState(() => _busy = false);
      }
    }
  });
  void _report(String text, double value) {
    AtlasOperation.describe(
      _events ? 'Importing events' : 'Importing student attendance',
      text,
    );
    AtlasOperation.report(text, value);
    widget.onProgress?.call(
      _events ? 'Importing events' : 'Importing student attendance',
      text,
      value,
    );
    if (mounted) {
      setState(() {
        _progress = text;
        _fraction = value;
      });
    }
  }

  Future<void> _template() => _run('Preparing template…', () async {
    final book = excel.Excel.createExcel();
    final defaultName = book.getDefaultSheet();
    final data = book['Data'];
    data.appendRow(_headers.map((h) => excel.TextCellValue(h)).toList());
    for (var i = 0; i < _headers.length; i++) {
      data.setColumnWidth(i, 26);
      data
          .cell(excel.CellIndex.indexByColumnRow(columnIndex: i, rowIndex: 0))
          .cellStyle = excel.CellStyle(
        bold: true,
        backgroundColorHex: excel.ExcelColor.fromHexString('#060E4D'),
        fontColorHex: excel.ExcelColor.white,
      );
    }
    final instructions = book['Instructions'];
    final notes = [
      'Fill the Data sheet. Keep the column headers. Delete no headers. Blank optional cells are allowed.',
      'All dates and times are Philippines time. Use YYYY-MM-DD and YYYY-MM-DD HH:mm, for example 2026-10-01 08:00.',
      if (_events) ...[
        'importKey: your unique permanent import reference, for example SPORTS_2025_OPENING. Use the same key when retrying.',
        'status: upcoming or closed only. EVT code is assigned automatically. Existing events are never overwritten.',
        'Required: importKey, eventName, date, startTime, status, pointsPerSignature, locationName, latitude, longitude, radiusMeters.',
        'pointsPerSignature: positive whole number. radiusMeters: 1 to 5000. noSignOut: true or false.',
        'Closed events require actual eventStartedAt and eventClosedAt. Optional signInCutoff and outStart describe the actual windows.',
        'Upcoming events must leave actual window times blank. Imported closed events do not automatically mark missing students absent.',
        'Import events first. Find their assigned EVT codes in Events or an event export, then fill the attendance template.',
      ] else ...[
        'Required: eventCode (EVT-001), studentId (26-12345), attendanceStatus.',
        'attendanceStatus: present, absent, inOnly, outOnly or excused. Each event/student pair may appear only once.',
        'The student must already have a roster profile. Registration is not required. The event must be closed and finalized.',
        'timeIn and timeOut are optional historical signature times. Leave them blank if unknown. No face verification is invented.',
        'An existing record is replaced only after preview and confirmation. Points are calculated from the event, not entered here.',
        'For no-sign-out events, inOnly becomes present with zero points. Excused receives half the absence points, rounded to a whole point.',
      ],
      'Preview checks every row before upload. Re-uploading identical completed rows does not double-count attendance or points.',
    ];
    for (final note in notes) {
      instructions.appendRow([excel.TextCellValue(note)]);
    }
    instructions.setColumnWidth(0, 110);
    if (defaultName != null &&
        defaultName != 'Data' &&
        defaultName != 'Instructions') {
      book.delete(defaultName);
    }
    book.setDefaultSheet('Data');
    final bytes = book.encode();
    if (bytes == null) {
      throw StateError('Could not generate the template.');
    }
    await FilePicker.saveFile(
      dialogTitle: 'Save import template',
      fileName: 'ATLAS_${widget.kind}_template.xlsx',
      type: FileType.custom,
      allowedExtensions: ['xlsx'],
      bytes: Uint8List.fromList(bytes),
    );
  });

  String _date(String value, String header) {
    if (value.isEmpty) {
      return '';
    }
    final match = RegExp(
      r'^(\d{4})-(\d{2})-(\d{2})(?:[ T](\d{2}):(\d{2})(?::(\d{2})(?:[.]\d{1,6})?)?)?Z?$',
    ).firstMatch(value);
    if (match == null) {
      throw StateError('$header must use YYYY-MM-DD HH:mm (Philippines time).');
    }
    final y = int.parse(match[1]!),
        m = int.parse(match[2]!),
        d = int.parse(match[3]!);
    final h = int.parse(match[4] ?? '0'),
        min = int.parse(match[5] ?? '0'),
        sec = int.parse(match[6] ?? '0');
    final date = DateTime.utc(y, m, d, h, min, sec);
    if (date.year != y ||
        date.month != m ||
        date.day != d ||
        h > 23 ||
        min > 59 ||
        sec > 59) {
      throw StateError('Invalid $header.');
    }
    return date.subtract(const Duration(hours: 8)).toIso8601String();
  }

  Future<void> _pick() async {
    if (_busy || widget.externalBusy) {
      return;
    }
    final file = await FilePicker.pickFile(
      type: FileType.custom,
      allowedExtensions: ['xlsx', 'csv'],
    );
    if (file == null || !mounted) {
      return;
    }
    await _run('Reading and validating the file…', () async {
      final bytes = await file.readAsBytes();
      if (bytes.isEmpty || bytes.length > 10 * 1024 * 1024) {
        throw StateError('Choose a CSV or XLSX file no larger than 10 MB.');
      }
      List<List<dynamic>> table;
      if (file.extension?.toLowerCase() == 'csv') {
        table = Csv().decode(utf8.decode(bytes).replaceFirst('\uFEFF', ''));
      } else {
        final book = excel.Excel.decodeBytes(bytes);
        final sheet = book.tables['Data'] ?? book.tables.values.first;
        table = sheet.rows
            .map((row) => row.map((c) => c?.value?.toString() ?? '').toList())
            .toList();
      }
      final headerIndex = table.indexWhere(
        (row) => row.any((v) => v.toString().trim().isNotEmpty),
      );
      if (headerIndex < 0) {
        throw StateError('Fill between 1 and 20,000 data rows.');
      }
      final headers = table[headerIndex]
          .map((v) => v.toString().trim())
          .toList();
      if (headers.toSet().length != headers.length ||
          _headers.any((h) => !headers.contains(h)) ||
          headers.any((h) => !_headers.contains(h))) {
        throw StateError(
          'Use the downloaded template without changing its column headers.',
        );
      }
      final records = <Map<String, dynamic>>[], seen = <String>{};
      final sourceRows = <int>[];
      for (var i = headerIndex + 1; i < table.length; i++) {
        if (!table[i].any((v) => v.toString().trim().isNotEmpty)) {
          continue;
        }
        if (records.length >= 20000) {
          throw StateError('Fill between 1 and 20,000 data rows.');
        }
        sourceRows.add(i + 1);
        if (table[i].length > headers.length &&
            table[i]
                .skip(headers.length)
                .any((c) => c.toString().trim().isNotEmpty)) {
          throw StateError('Spreadsheet row ${i + 1} has extra columns.');
        }
        final row = <String, dynamic>{
          for (var c = 0; c < headers.length; c++)
            headers[c]: c < table[i].length
                ? table[i][c].toString().trim()
                : '',
        };
        final key = _events
            ? row['importKey'].toString()
            : "${row['eventCode'].toString().toUpperCase()}/${row['studentId'].toString().toUpperCase()}";
        if (!seen.add(key)) {
          throw StateError(
            'Spreadsheet row ${i + 1} repeats an import key or event/student pair.',
          );
        }
        for (final name in [
          'date',
          'startTime',
          'eventStartedAt',
          'signInCutoff',
          'outStart',
          'eventClosedAt',
          'timeIn',
          'timeOut',
        ]) {
          if (row.containsKey(name)) {
            row[name] = _date(
              row[name].toString(),
              'Spreadsheet row ${i + 1}: $name',
            );
          }
        }
        records.add(row);
      }
      if (records.isEmpty) {
        throw StateError('Fill between 1 and 20,000 data rows.');
      }
      _sourceRows = sourceRows;
      _rows = records;
      _preview = [];
      _fileName = file.name;
      _rememberDraft();
      await _validate();
    });
  }

  bool _connectionFailure(Object error) {
    if (error is TimeoutException) return true;
    if (error is FirebaseException &&
        const [
          'unavailable',
          'deadline-exceeded',
          'network-request-failed',
        ].contains(error.code))
      return true;
    final text = error.toString().toLowerCase();
    return text.contains('unknownhostexception') ||
        text.contains('unable to resolve host') ||
        text.contains('failed host lookup') ||
        text.contains('client is offline');
  }

  Future<Map<String, dynamic>> _previewRow(Map<String, dynamic> row) async {
    for (var attempt = 0; attempt < 3; attempt++) {
      AtlasOperation.check();
      try {
        // Only read-only preview work is retried automatically.
        return await _importer
            .process(kind: widget.kind, row: row, preview: true)
            .timeout(const Duration(seconds: 20));
      } on AtlasCancelled {
        rethrow;
      } catch (error) {
        if (!_connectionFailure(error) || attempt == 2) rethrow;
        _report(
          'Connection interrupted. Retrying preview (${attempt + 2}/3)…',
          _fraction ?? 0,
        );
        await AtlasOperation.wait(
          Future<void>.delayed(Duration(seconds: 2 * (attempt + 1))),
          _attempt,
        );
      }
    }
    throw StateError('Preview could not finish. Retry after reconnecting.');
  }

  Future<Map<String, dynamic>> _call(
    List<Map<String, dynamic>> chunk,
    bool preview,
    int rowOffset,
  ) async {
    final results = <Map<String, dynamic>>[];
    // Preview is read-only. Confirmed writes stay sequential because rows
    // update the same event summary and may also share a student profile.
    final parallelism = preview ? 4 : 1;
    for (var offset = 0; offset < chunk.length; offset += parallelism) {
      AtlasOperation.check();
      final end = (offset + parallelism).clamp(0, chunk.length).toInt();
      final tasks = <Future<Map<String, dynamic>>>[];
      for (var index = offset; index < end; index++) {
        final absolute = rowOffset + index;
        tasks.add(() async {
          try {
            AtlasOperation.check();
            return await AtlasOperation.wait(
              preview
                  ? _previewRow(chunk[index])
                  : _importer.process(
                      kind: widget.kind,
                      row: chunk[index],
                      preview: false,
                      expected: _preview[absolute],
                    ),
              _attempt,
            );
          } on AtlasCancelled {
            rethrow;
          } catch (error) {
            final detail = error is StateError
                ? error.message.toString()
                : error is FirebaseException
                ? error.message ?? error.code
                : error.toString();
            throw StateError(
              'Spreadsheet row ${_sourceRows[absolute]}: $detail',
            );
          }
        }());
      }
      // Drain the entire read group before reporting a failure. Results stay
      // in spreadsheet order even when individual requests finish out of order.
      results.addAll(await Future.wait(tasks, eagerError: false));
      AtlasOperation.check();
      final completed = rowOffset + end;
      _report(
        '${preview ? 'Checked' : 'Saved'} $completed out of ${_rows.length} rows.',
        completed / _rows.length,
      );
    }
    return {'success': true, 'results': results};
  }

  Future<void> _validate() async {
    _importer.beginPass();
    final results = <Map<String, dynamic>>[];
    for (var start = 0; start < _rows.length; start += 20) {
      _report(
        'Checking rows ${start + 1}–${(start + 20).clamp(0, _rows.length)} of ${_rows.length}…',
        start / _rows.length,
      );
      final response = await _call(
        _rows.skip(start).take(20).toList(),
        true,
        start,
      );
      results.addAll(
        (response['results'] as List).map(
          (r) => Map<String, dynamic>.from(r as Map),
        ),
      );
    }
    if (mounted) {
      setState(() => _preview = results);
    }
  }

  Future<void> _apply() async {
    if (_busy || _preview.length != _rows.length || _rows.isEmpty) {
      return;
    }
    final replacements = _preview.where((r) => r['result'] == 'replace').length;
    final yes = await showDialog<bool>(
      context: context,
      barrierDismissible: false,
      builder: (c) => AtlasFeedback(
        icon: AtlasIcons.help_outline_rounded,
        color: AtlasColors.primary,
        title: 'Apply reviewed import?',
        message: _events
            ? 'Create the reviewed events. Existing identical imports are skipped.'
            : 'Import ${_rows.length} attendance rows. $replacements existing records will be replaced and student points recalculated.',
        primaryLabel: 'UPLOAD',
        secondaryLabel: 'CANCEL',
        onPrimary: () => Navigator.pop(c, true),
        onSecondary: () => Navigator.pop(c, false),
        onClose: () => Navigator.pop(c, false),
      ),
    );
    if (!mounted || yes != true) {
      return;
    }
    await _run('Uploading reviewed rows…', () async {
      _importer.beginPass();
      for (var start = 0; start < _rows.length; start += 20) {
        _report(
          'Saving rows ${start + 1}–${(start + 20).clamp(0, _rows.length)} of ${_rows.length}…',
          start / _rows.length,
        );
        await _call(_rows.skip(start).take(20).toList(), false, start);
      }
      if (!mounted) {
        return;
      }
      _drafts.remove(_draftKey);
      setState(() {
        _rows = [];
        _sourceRows = [];
        _preview = [];
        _fileName = '';
      });
      await _message(
        'Import complete',
        _events
            ? 'Events were saved. Use their assigned EVT codes in the attendance template.'
            : 'Attendance records and their student summaries and points were updated.',
        success: true,
      );
    });
  }

  Widget _button(
    String label,
    IconData icon,
    VoidCallback? onPressed, {
    bool filled = false,
  }) {
    final child = Row(
      children: [
        SizedBox(width: 24, child: AtlasIcon(icon, size: 20)),
        const SizedBox(width: 12),
        Expanded(child: Text(label, textAlign: TextAlign.left)),
      ],
    );
    final style = ButtonStyle(
      minimumSize: const WidgetStatePropertyAll(Size.fromHeight(50)),
      padding: const WidgetStatePropertyAll(
        EdgeInsets.symmetric(horizontal: 14, vertical: 12),
      ),
      alignment: Alignment.centerLeft,
      shape: WidgetStatePropertyAll(
        RoundedRectangleBorder(borderRadius: BorderRadius.circular(12)),
      ),
      textStyle: WidgetStatePropertyAll(
        AtlasText.outfit(fontSize: 12, fontWeight: FontWeight.w700),
      ),
    );
    return SizedBox(
      width: double.infinity,
      child: filled
          ? FilledButton(onPressed: onPressed, style: style, child: child)
          : OutlinedButton(onPressed: onPressed, style: style, child: child),
    );
  }

  Widget _controls() {
    final disabled = _busy || widget.externalBusy;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Text(
          _events
              ? 'Download the template, fill the Data sheet, then upload the file for preview. New EVT codes are assigned automatically.'
              : 'Upload historical attendance for closed events. Match by Event ID and Student ID. Points are calculated automatically.',
          style: AtlasText.poppins(color: AtlasColors.muted, fontSize: 12),
        ),
        const SizedBox(height: 16),
        _button(
          'DOWNLOAD TEMPLATE',
          AtlasIcons.download_rounded,
          disabled ? null : _template,
        ),
        const SizedBox(height: 12),
        _button(
          'UPLOAD DATA',
          AtlasIcons.upload_file_rounded,
          disabled ? null : _pick,
        ),
        if (_rows.isNotEmpty) ...[
          const SizedBox(height: 12),
          _button(
            'RETRY PREVIEW',
            AtlasIcons.refresh_rounded,
            disabled
                ? null
                : () => _run('Refreshing preview…', () async {
                    setState(() => _preview = []);
                    await _validate();
                  }),
          ),
        ],
        if (_lastError.isNotEmpty) ...[
          const SizedBox(height: 12),
          Text(_lastError, style: AtlasText.poppins(fontSize: 12)),
        ],
        if (_fileName.isNotEmpty) ...[
          const SizedBox(height: 12),
          Text(
            _fileName,
            style: AtlasText.poppins(color: AtlasColors.muted, fontSize: 12),
          ),
        ],
        if (_preview.isNotEmpty) ...[
          const SizedBox(height: 14),
          Text(
            '${_preview.length} rows checked • ${_preview.where((r) => r['result'] == 'replace').length} replacements • ${_preview.where((r) => r['result'] == 'unchanged').length} unchanged',
            style: AtlasText.poppins(color: AtlasColors.primary, fontSize: 12),
          ),
          for (final r in _preview.take(100))
            ListTile(
              dense: true,
              contentPadding: EdgeInsets.zero,
              title: Text(
                '${r['label']}',
                style: AtlasText.outfit(
                  color: AtlasColors.primary,
                  fontSize: 12,
                ),
              ),
              subtitle: Text(
                '${r['result']}${r['status'] == null ? '' : ' • ${r['oldStatus'] ?? 'no record'} → ${r['status']} • ${r['points']} points'}',
                style: AtlasText.poppins(
                  fontSize: 11,
                  color: AtlasColors.muted,
                ),
              ),
            ),
          if (_preview.length > 100)
            Text('Showing the first 100 of ${_preview.length} validated rows.'),
          const SizedBox(height: 12),
          _button(
            'UPLOAD REVIEWED DATA',
            AtlasIcons.upload_file_rounded,
            disabled ? null : _apply,
            filled: true,
          ),
        ],
      ],
    );
  }

  @override
  Widget build(BuildContext context) {
    if (widget.embedded) return _controls();
    return AdminPageShell(
      title: _events ? 'IMPORT EVENTS' : 'IMPORT ATTENDANCE',
      currentPage: null,
      showBackButton: true,
      navigationEnabled: !_busy,
      child: PopScope(
        canPop: !_busy,
        child: Stack(
          fit: StackFit.expand,
          children: [
            ListView(
              padding: const EdgeInsets.all(18),
              children: [
                Container(
                  padding: const EdgeInsets.all(18),
                  decoration: BoxDecoration(
                    color: Colors.white,
                    borderRadius: BorderRadius.circular(20),
                    boxShadow: const [AtlasShadows.surface],
                  ),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                      Text(
                        _events ? 'UPLOAD EVENTS' : 'UPLOAD ATTENDANCE',
                        style: AtlasText.outfit(
                          color: AtlasColors.primary,
                          fontSize: 18,
                          fontWeight: FontWeight.w800,
                        ),
                      ),
                      const SizedBox(height: 10),
                      const Divider(color: AtlasColors.border),
                      const SizedBox(height: 10),
                      _controls(),
                    ],
                  ),
                ),
              ],
            ),
            if (_busy)
              Positioned.fill(
                child: ColoredBox(
                  color: Colors.black38,
                  child: Center(
                    child: AtlasFeedback(
                      icon: AtlasIcons.hourglass_top_rounded,
                      color: AtlasColors.primary,
                      title: _events
                          ? 'Importing events'
                          : 'Importing student attendance',
                      message: _progress,
                      showProgress: true,
                      progressValue: _fraction,
                      onCancel: () => _attempt?.cancel(),
                    ),
                  ),
                ),
              ),
          ],
        ),
      ),
    );
  }
}
