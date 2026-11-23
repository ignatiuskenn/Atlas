import '../../features/dashboard/presentation/widgets/admin_page_shell.dart';
import '../services/atlas_roster_update_parser.dart';

import 'dart:async';
import 'dart:convert';
import 'dart:typed_data';

import 'package:cloud_firestore/cloud_firestore.dart';

import '../services/atlas_direct_roster_service.dart';

import 'package:csv/csv.dart';
import 'package:excel_community/excel_community.dart' as excel;
import 'package:firebase_auth/firebase_auth.dart';
import 'package:file_picker/file_picker.dart';
import 'package:flutter/material.dart';

import '../services/atlas_user_message.dart';
import '../theme/atlas_design.dart';

class AtlasStudentRosterUpdatePage extends StatefulWidget {
  const AtlasStudentRosterUpdatePage({
    this.jobId,
    this.ownerUid,
    this.embedded = false,
    this.externalBusy = false,
    this.onBusyChanged,
    this.onCancelChanged,
    this.onProgress,
    super.key,
  });
  final bool embedded;
  final bool externalBusy;
  final ValueChanged<bool>? onBusyChanged;
  final ValueChanged<VoidCallback?>? onCancelChanged;
  final void Function(String title, String message, double? fraction)?
  onProgress;
  final String? jobId;
  final String? ownerUid;
  @override
  State<AtlasStudentRosterUpdatePage> createState() =>
      _AtlasStudentRosterUpdatePageState();
}

class _AtlasStudentRosterUpdatePageState
    extends State<AtlasStudentRosterUpdatePage> {
  final _db = FirebaseFirestore.instance;
  late String _owner;
  late Future<bool> _allowed;
  static final _drafts =
      <
        String,
        ({String fileName, List<Map<String, dynamic>> rows, DateTime savedAt})
      >{};
  List<Map<String, dynamic>> _rows = [];
  int _watchVersion = 0;
  int _updatePreviewPage = 0, _deletePreviewPage = 0;
  String _lastError = '';
  String _notice = '';
  bool _previewReady = false;
  String? _jobId;
  String? _fileName;
  String _status = 'preview';
  String _progress = '';
  bool _busy = false, _pause = false;
  List<Map<String, dynamic>> _updates = [], _removals = [];
  StreamSubscription<DocumentSnapshot<Map<String, dynamic>>>? _subscription;
  @override
  void initState() {
    super.initState();
    _owner = widget.ownerUid ?? FirebaseAuth.instance.currentUser?.uid ?? '';
    _jobId = widget.jobId;
    _allowed = _loadAccess();
    if (_jobId != null) {
      _status = 'loading';
      _watch();
    } else {
      _drafts.removeWhere(
        (_, d) =>
            DateTime.now().difference(d.savedAt) > const Duration(minutes: 30),
      );
      final draft = _drafts[_owner];
      if (draft != null && _owner.isNotEmpty) {
        _rows = draft.rows.map((r) => Map<String, dynamic>.from(r)).toList();
        _fileName = draft.fileName;
        _notice =
            'Selected file restored. Tap RETRY PREVIEW to check it again.';
      }
    }
  }

  Future<bool> _loadAccess() async {
    final uid = FirebaseAuth.instance.currentUser?.uid ?? '';
    if (uid.isEmpty) {
      return false;
    }
    final snapshot = await _db
        .collection('users')
        .doc(uid)
        .get(const GetOptions(source: Source.server))
        .timeout(const Duration(seconds: 20));
    return snapshot.data()?['role'] == 'superAdmin';
  }

  @override
  void didUpdateWidget(covariant AtlasStudentRosterUpdatePage oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (!_busy &&
        (widget.jobId != oldWidget.jobId ||
            widget.ownerUid != oldWidget.ownerUid)) {
      _owner = widget.ownerUid ?? FirebaseAuth.instance.currentUser?.uid ?? '';
      _jobId = widget.jobId;
      _lastError = '';
      _notice = '';
      _updatePreviewPage = 0;
      _deletePreviewPage = 0;
      _updates = [];
      _removals = [];
      _previewReady = false;
      _status = 'loading';
      if (_jobId != null) {
        _watch();
      }
    }
  }

  String _error(Object error) => error is TimeoutException
      ? 'Preview is taking longer than expected. Your selected file is retained; check your connection and tap RETRY PREVIEW.'
      : AtlasUserMessage.error(error);

  void _report(String message) {
    if (!mounted) {
      return;
    }
    setState(() => _progress = message);
    final title =
        message.startsWith('Deleting') || message.startsWith('Deleted')
        ? 'Deleting students'
        : message.startsWith('Checking') || message.startsWith('Validating')
        ? 'Checking student roster'
        : message.startsWith('Removing')
        ? 'Cleaning linked student data'
        : 'Updating student roster';
    widget.onProgress?.call(title, message, null);
  }

  void _setBusy(bool value) {
    if (!mounted) {
      return;
    }
    setState(() => _busy = value);
    widget.onBusyChanged?.call(value);
    widget.onCancelChanged?.call(value ? _requestPause : null);
  }

  void _requestPause() {
    _pause = true;
    _report('Finishing the current step before pausing…');
  }

  DocumentReference<Map<String, dynamic>> get _job =>
      _db.collection('admins').doc(_owner).collection('rosterJobs').doc(_jobId);
  void _watch() {
    final version = ++_watchVersion;
    unawaited(_subscription?.cancel());
    _subscription = _job.snapshots().listen(
      (s) {
        if (!mounted || version != _watchVersion) {
          return;
        }
        if (!s.exists) {
          setState(() {
            _previewReady = false;
            _lastError = 'This saved update could not be found. Retry status or choose your file again.';
          });
          return;
        }
        final data = s.data()!;
        setState(() {
          _status = data['status']?.toString() ?? 'preview';
          _previewReady = true;
          if (data['updates'] is List) {
            _updates = (data['updates'] as List)
                .map((v) => Map<String, dynamic>.from(v as Map))
                .toList();
          }
          if (data['removals'] is List) {
            _removals = (data['removals'] as List)
                .map((v) => Map<String, dynamic>.from(v as Map))
                .toList();
          }
          _progress =
              'Processed ${data['updatedCount'] ?? 0} · Deleted ${data['deletedCount'] ?? 0}';
        });
      },
      onError: (Object e) {
        if (mounted && version == _watchVersion) {
          setState(() => _lastError = _error(e));
        }
      },
    );
  }

  @override
  void dispose() {
    _pause = true;
    _watchVersion++;
    unawaited(_subscription?.cancel());
    super.dispose();
  }

  Future<void> _message(String title, String message, {bool success = false}) =>
      showDialog<void>(
        context: context,
        builder: (c) => AtlasFeedback(
          title: title,
          message: message,
          icon: success
              ? AtlasIcons.check_circle_outline_rounded
              : AtlasIcons.error_outline_rounded,
          color: success ? AtlasColors.green : AtlasColors.red,
          primaryLabel: 'OK',
          onPrimary: () => Navigator.pop(c),
          onClose: () => Navigator.pop(c),
        ),
      );
  Future<Map<String, dynamic>> _call(Map<String, dynamic> data) async {
    final service = AtlasDirectRosterService();
    if (data['action'] == 'preview') {
      return service.preview(
        _owner,
        data['jobId'] as String,
        (data['rows'] as List)
            .map((v) => Map<String, dynamic>.from(v as Map))
            .toList(),
      );
    }
    if (data['action'] == 'apply') {
      return service.apply(
        _owner,
        data['jobId'] as String,
        shouldPause: () => _pause || !mounted,
        onProgress: (message) {
          _report(message);
        },
      );
    }
    throw StateError('Choose an update file first.');
  }

  Future<void> _template() async {
    try {
      final book = excel.Excel.createExcel();
      final defaultName = book.getDefaultSheet();
      final data = book['Data'];
      const headers = ['StudentNo', 'Year', 'Section'];
      data.appendRow(headers.map((h) => excel.TextCellValue(h)).toList());
      const widths = [24.0, 12.0, 18.0];
      for (var i = 0; i < headers.length; i++) {
        data.setColumnWidth(i, widths[i]);
        data
            .cell(excel.CellIndex.indexByColumnRow(columnIndex: i, rowIndex: 0))
            .cellStyle = excel.CellStyle(
          bold: true,
          backgroundColorHex: excel.ExcelColor.fromHexString('#060E4D'),
          fontColorHex: excel.ExcelColor.white,
        );
      }
      final instructions = book['Instructions'];
      for (final note in const [
        'Fill the Data sheet. Keep the StudentNo, Year and Section headers unchanged.',
        'Include the COMPLETE roster of students you want to keep. Students omitted from the file are listed for PERMANENT DELETION.',
        'StudentNo: existing Student ID in the format 23-12345. Each student must appear only once.',
        'Year: whole number from 1 to 4. Section: required text, maximum 50 characters.',
        'This upload updates year and section only. New students must be added to the roster first.',
        'Review the update and deletion lists before confirming. Blank rows are ignored.',
      ]) {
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
        throw StateError('Could not generate the student update template.');
      }
      await FilePicker.saveFile(
        dialogTitle: 'Save update template',
        fileName: 'ATLAS_student_update_template.xlsx',
        type: FileType.custom,
        allowedExtensions: ['xlsx'],
        bytes: Uint8List.fromList(bytes),
      );
    } catch (e) {
      if (mounted) {
        await _message('Could not save template', AtlasUserMessage.error(e));
      }
    }
  }

  Future<void> _pick() async {
    if (_busy || widget.externalBusy) {
      return;
    }
    _setBusy(true);
    _pause = false;
    _report('Choose your student roster file…');
    try {
      final currentUid = FirebaseAuth.instance.currentUser?.uid;
      if (currentUid == null) {
        throw StateError('Sign in again before choosing a student roster.');
      }
      final selected = await FilePicker.pickFile(
        type: FileType.custom,
        allowedExtensions: ['csv', 'xlsx'],
      );
      if (selected == null || !mounted) {
        return;
      }
      setState(() {
        _lastError = '';
        _notice = '';
        _progress = 'Checking your file…';
      });
      final file = selected;
      final bytes = await file.readAsBytes();
      if (bytes.isEmpty || bytes.length > 5 * 1024 * 1024) {
        throw StateError('Choose a CSV or Excel file smaller than 5 MB.');
      }
      final List<List<String>> table;
      if (file.name.toLowerCase().endsWith('.csv')) {
        table = Csv()
            .decode(utf8.decode(bytes).replaceFirst('\uFEFF', ''))
            .map((r) => r.map((v) => v.toString()).toList())
            .toList();
      } else {
        final book = excel.Excel.decodeBytes(bytes);
        if (book.tables.isEmpty) {
          throw StateError('The Excel file has no worksheet.');
        }
        final sheet = book.tables['Data'] ?? book.tables.values.first;
        table = sheet.rows
            .map((r) => r.map((v) => v?.value?.toString() ?? '').toList())
            .toList();
      }
      final rows = AtlasRosterUpdateParser.parse(table);
      if (_pause) {
        return;
      }
      await _subscription?.cancel();
      _subscription = null;
      setState(() {
        _owner = currentUid;
        _rows = rows;
        _fileName = file.name;
        _jobId = null;
        _previewReady = false;
        _updates = [];
        _removals = [];
      });
      _drafts[_owner] = (
        fileName: file.name,
        rows: rows,
        savedAt: DateTime.now(),
      );
      await _preview();
    } catch (e) {
      if (mounted) {
        setState(() => _lastError = _error(e));
      }
    } finally {
      _setBusy(false);
    }
  }

  Future<void> _retryPreview() async {
    if (_busy || widget.externalBusy || _rows.isEmpty) {
      return;
    }
    _setBusy(true);
    _pause = false;
    try {
      await _preview();
    } catch (e) {
      if (mounted) {
        setState(() => _lastError = _error(e));
      }
    } finally {
      _setBusy(false);
    }
  }

  Future<void> _preview() async {
    _report('Checking ${_rows.length} students against the current roster…');
    setState(() {
      _lastError = '';
      _notice = '';
      _previewReady = false;
    });
    // A fresh ID prevents a retry from overwriting an already submitted job.
    final id = _db
        .collection('admins')
        .doc(_owner)
        .collection('rosterJobs')
        .doc()
        .id;
    final data = await _call({'action': 'preview', 'jobId': id, 'rows': _rows})
        .timeout(
          const Duration(seconds: 45),
          onTimeout: () => throw TimeoutException(
            'Preview took too long. Check your connection and tap RETRY PREVIEW. Your selected file is retained.',
          ),
        );
    if (!mounted || _pause) {
      return;
    }
    setState(() {
      _jobId = id;
      _status = 'preview';
      _previewReady = true;
      _updatePreviewPage = 0;
      _deletePreviewPage = 0;
      _updates = (data['updates'] as List)
          .map((v) => Map<String, dynamic>.from(v as Map))
          .toList();
      _removals = (data['removals'] as List)
          .map((v) => Map<String, dynamic>.from(v as Map))
          .toList();
      _notice =
          'Preview ready. Review ${_updates.length} students and ${_removals.length} permanent deletions before applying.';
    });
    _watch();
  }

  Future<bool> _confirm() async {
    if (_removals.isNotEmpty) {
      final typed = TextEditingController();
      try {
        return await showDialog<bool>(
              context: context,
              barrierDismissible: false,
              builder: (c) => StatefulBuilder(
                builder: (c, change) => Dialog(
                  backgroundColor: AtlasColors.red,
                  shape: RoundedRectangleBorder(
                    borderRadius: BorderRadius.circular(22),
                  ),
                  child: SingleChildScrollView(
                    child: Padding(
                      padding: const EdgeInsets.all(24),
                      child: Column(
                        mainAxisSize: MainAxisSize.min,
                        crossAxisAlignment: CrossAxisAlignment.stretch,
                        children: [
                          Text(
                            'Delete ${_removals.length} students?',
                            style: AtlasText.outfit(
                              color: Colors.white,
                              fontSize: 21,
                              fontWeight: FontWeight.w700,
                            ),
                          ),
                          const SizedBox(height: 12),
                          Text(
                            'The students listed for deletion, their accounts and their data will be permanently removed.',
                            style: AtlasText.poppins(
                              color: Colors.white,
                              fontSize: 13,
                            ),
                          ),
                          const SizedBox(height: 16),
                          Text(
                            'Type i understand to confirm',
                            style: AtlasText.poppins(
                              color: Colors.white,
                              fontSize: 13,
                            ),
                          ),
                          const SizedBox(height: 8),
                          TextField(
                            controller: typed,
                            autocorrect: false,
                            enableSuggestions: false,
                            cursorColor: AtlasColors.primary,
                            onChanged: (_) => change(() {}),
                            style: AtlasText.poppins(
                              color: AtlasColors.primary,
                            ),
                            decoration: const InputDecoration(
                              hintText: 'i understand',
                              hintStyle: TextStyle(color: AtlasColors.muted),
                              filled: true,
                              fillColor: Colors.white,
                              contentPadding: EdgeInsets.symmetric(
                                horizontal: 14,
                                vertical: 16,
                              ),
                              enabledBorder: OutlineInputBorder(
                                borderSide: BorderSide(color: Colors.white),
                              ),
                              focusedBorder: OutlineInputBorder(
                                borderSide: BorderSide(
                                  color: Colors.white,
                                  width: 2,
                                ),
                              ),
                            ),
                          ),
                          const SizedBox(height: 16),
                          FilledButton(
                            onPressed: typed.text.trim() == 'i understand'
                                ? () => Navigator.pop(c, true)
                                : null,
                            style: FilledButton.styleFrom(
                              backgroundColor: Colors.white,
                              foregroundColor: AtlasColors.red,
                            ),
                            child: const Text('UPDATE AND DELETE'),
                          ),
                          TextButton(
                            onPressed: () => Navigator.pop(c, false),
                            child: const Text(
                              'CANCEL',
                              style: TextStyle(color: Colors.white),
                            ),
                          ),
                        ],
                      ),
                    ),
                  ),
                ),
              ),
            ) ==
            true;
      } finally {
        unawaited(
          Future<void>.delayed(
            const Duration(milliseconds: 400),
            typed.dispose,
          ),
        );
      }
    }
    return await showDialog<bool>(
          context: context,
          builder: (c) => AtlasFeedback(
            title: 'Update students?',
            message: 'Year and section will be updated.',
            icon: AtlasIcons.help_outline_rounded,
            color: AtlasColors.primary,
            primaryLabel: 'UPDATE',
            secondaryLabel: 'CANCEL',
            onPrimary: () => Navigator.pop(c, true),
            onSecondary: () => Navigator.pop(c, false),
            onClose: () => Navigator.pop(c, false),
          ),
        ) ==
        true;
  }

  Future<void> _apply() async {
    if (_busy ||
        widget.externalBusy ||
        !_previewReady ||
        _jobId == null ||
        _status == 'complete') {
      return;
    }
    if (_status == 'stale') {
      await _message(
        'Choose the file again',
        'The roster changed. Create a fresh preview.',
      );
      return;
    }
    if (_status == 'preview' && !await _confirm()) {
      return;
    }
    if (!mounted) {
      return;
    }
    _setBusy(true);
    _pause = false;
    setState(() {
      _lastError = '';
      _notice = '';
    });
    _report('Validating the roster before updating…');
    try {
      var complete = false;
      while (!complete && !_pause) {
        final result = await _call({
          'action': 'apply',
          'jobId': _jobId,
          'ownerUid': _owner,
          'confirmation': 'i understand',
        });
        complete = result['complete'] == true;
        if (!complete) {
          break;
        }
      }
      if (mounted) {
        setState(() {
          _status = complete ? 'complete' : 'paused';
          _notice = complete
              ? 'Update complete. Your student roster is up to date.'
              : 'Update paused. Tap RESUME UPDATE to continue from the saved progress.';
        });
        if (complete) {
          _drafts.remove(_owner);
        }
      }
    } catch (e) {
      if (mounted) {
        setState(
          () => _lastError =
              '${AtlasUserMessage.error(e)} Check saved progress, then use RESUME UPDATE.',
        );
      }
    } finally {
      _setBusy(false);
    }
  }

  Widget _card(String title, List<Widget> children) => Container(
    margin: const EdgeInsets.only(bottom: 20),
    padding: const EdgeInsets.all(20),
    decoration: BoxDecoration(
      color: Colors.white,
      borderRadius: BorderRadius.circular(20),
      boxShadow: [AtlasShadows.surface],
    ),
    child: Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Text(
          title.toUpperCase(),
          style: AtlasText.outfit(
            color: AtlasColors.primary,
            fontSize: 18,
            fontWeight: FontWeight.w700,
          ),
        ),
        const SizedBox(height: 12),
        const Divider(color: AtlasColors.border),
        const SizedBox(height: 12),
        ...children,
      ],
    ),
  );
  @override
  Widget build(BuildContext context) {
    if (widget.embedded) {
      return _body();
    }
    return PopScope(
      canPop: !_busy,
      child: AdminPageShell(
        title: 'UPDATE STUDENTS',
        currentPage: null,
        showBackButton: !_busy,
        navigationEnabled: !_busy,
        child: _body(),
      ),
    );
  }

  Widget _previewSection(String title, List<Widget> children) =>
      _card(title, children);

  Widget _rosterPreviewTable(
    List<Map<String, dynamic>> rows, {
    required bool deleting,
  }) {
    if (rows.isEmpty) {
      return const Text('No students to display.');
    }
    const pageSize = 20;
    final pageCount = (rows.length + pageSize - 1) ~/ pageSize;
    final page = (deleting ? _deletePreviewPage : _updatePreviewPage)
        .clamp(0, pageCount - 1)
        .toInt();
    final start = page * pageSize;
    final end = (start + pageSize).clamp(0, rows.length).toInt();
    final disabled = _busy || widget.externalBusy;
    final headings = deleting
        ? ['No.', 'Student ID', 'Name', 'Year', 'Section']
        : [
            'No.',
            'Student ID',
            'Name',
            'Previous year',
            'New year',
            'Previous section',
            'New section',
          ];
    String text(Object? value) =>
        value == null || value.toString().isEmpty ? '—' : value.toString();
    void changePage(int next) => setState(() {
      if (deleting) {
        _deletePreviewPage = next;
      } else {
        _updatePreviewPage = next;
      }
    });
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        ConstrainedBox(
          constraints: const BoxConstraints(maxHeight: 360),
          child: SingleChildScrollView(
            child: _RosterPreviewScroll(
              child: DataTable(
                columnSpacing: 22,
                horizontalMargin: 12,
                headingRowColor: WidgetStateProperty.all(
                  const Color(0xFFEEF8FD),
                ),
                border: TableBorder.all(
                  color: const Color(0xFFD4EAF6),
                  width: .6,
                ),
                headingTextStyle: AtlasText.poppins(
                  color: AtlasColors.primary,
                  fontSize: 12,
                  fontWeight: FontWeight.w600,
                ),
                dataTextStyle: AtlasText.poppins(
                  color: deleting ? AtlasColors.red : AtlasColors.primary,
                  fontSize: 12,
                ),
                columns: [
                  for (final heading in headings)
                    DataColumn(label: Text(heading)),
                ],
                rows: [
                  for (var i = start; i < end; i++)
                    DataRow(
                      cells: [
                        DataCell(Text('${i + 1}')),
                        DataCell(Text(text(rows[i]['studentId']))),
                        DataCell(Text(text(rows[i]['name']))),
                        if (deleting) ...[
                          DataCell(
                            Text(
                              text(
                                rows[i]['yearLevel'] ?? rows[i]['previousYear'],
                              ),
                            ),
                          ),
                          DataCell(
                            Text(
                              text(
                                rows[i]['section'] ??
                                    rows[i]['previousSection'],
                              ),
                            ),
                          ),
                        ] else ...[
                          DataCell(Text(text(rows[i]['previousYear']))),
                          DataCell(Text(text(rows[i]['yearLevel']))),
                          DataCell(Text(text(rows[i]['previousSection']))),
                          DataCell(Text(text(rows[i]['section']))),
                        ],
                      ],
                    ),
                ],
              ),
            ),
          ),
        ),
        const SizedBox(height: 12),
        Text(
          'Showing ${start + 1}–$end of ${rows.length} students • Page ${page + 1} of $pageCount',
          style: AtlasText.poppins(fontSize: 12, color: AtlasColors.muted),
        ),
        const SizedBox(height: 8),
        Row(
          children: [
            Expanded(
              child: SizedBox(
                height: 48,
                child: OutlinedButton(
                  style: OutlinedButton.styleFrom(
                    foregroundColor: AtlasColors.primary,
                    padding: const EdgeInsets.symmetric(horizontal: 12),
                    shape: RoundedRectangleBorder(
                      borderRadius: BorderRadius.circular(12),
                    ),
                  ),
                  onPressed: disabled || page == 0
                      ? null
                      : () => changePage(page - 1),
                  child: const Text('PREVIOUS'),
                ),
              ),
            ),
            const SizedBox(width: 12),
            Expanded(
              child: SizedBox(
                height: 48,
                child: FilledButton(
                  style: FilledButton.styleFrom(
                    backgroundColor: AtlasColors.primary,
                    foregroundColor: Colors.white,
                    padding: const EdgeInsets.symmetric(horizontal: 12),
                    shape: RoundedRectangleBorder(
                      borderRadius: BorderRadius.circular(12),
                    ),
                  ),
                  onPressed: disabled || page + 1 >= pageCount
                      ? null
                      : () => changePage(page + 1),
                  child: const Text('NEXT'),
                ),
              ),
            ),
          ],
        ),
      ],
    );
  }

  Widget _uploadControls() {
    final children = <Widget>[
      if (!widget.embedded)
        Text(
          'Include every student you want to keep. Year and section will be updated; students missing from the file will be permanently deleted.',
          style: AtlasText.poppins(color: AtlasColors.muted, fontSize: 13),
        ),
      if (!widget.embedded) const SizedBox(height: 12),
      OutlinedButton(
        onPressed:
            _busy ||
                widget.externalBusy ||
                (_jobId != null &&
                    _status != 'preview' &&
                    _status != 'complete' &&
                    _status != 'stale' &&
                    _status != 'loading')
            ? null
            : _template,
        child: const Text('DOWNLOAD TEMPLATE'),
      ),
      const SizedBox(height: 12),
      FilledButton(
        onPressed:
            _busy ||
                widget.externalBusy ||
                (_jobId != null &&
                    _status != 'preview' &&
                    _status != 'complete' &&
                    _status != 'stale' &&
                    _status != 'loading')
            ? null
            : _pick,
        child: const Text('CHOOSE CSV OR EXCEL'),
      ),
      if (_fileName != null) ...[
        const SizedBox(height: 12),
        Text(
          _fileName!,
          style: AtlasText.poppins(color: AtlasColors.muted, fontSize: 12),
        ),
      ],
    ];
    return _card(
      widget.embedded ? 'Update students' : 'Update student roster',
      [
        if (widget.embedded) ...[
          Text(
            'Update year and section; students omitted from the file are permanently deleted.',
            style: AtlasText.poppins(fontSize: 12, color: AtlasColors.muted),
          ),
          const SizedBox(height: 12),
        ],
        ...children,
      ],
    );
  }

  Widget _body() => FutureBuilder<bool>(
    future: _allowed,
    builder: (context, snapshot) {
      if (snapshot.hasError) {
        return Center(
          child: AtlasFeedback(
            title: 'Could not load',
            message: AtlasUserMessage.error(snapshot.error!),
            icon: AtlasIcons.error_outline_rounded,
            color: AtlasColors.red,
            primaryLabel: 'RETRY',
            onPrimary: () => setState(() => _allowed = _loadAccess()),
          ),
        );
      }
      if (!snapshot.hasData) {
        return const Center(child: CircularProgressIndicator());
      }
      if (snapshot.data != true) {
        return const Center(
          child: Text('Only a super admin can update the roster.'),
        );
      }
      return Stack(
        children: [
          ListView(
            shrinkWrap: widget.embedded,
            physics: widget.embedded
                ? const NeverScrollableScrollPhysics()
                : null,
            padding: widget.embedded
                ? EdgeInsets.zero
                : const EdgeInsets.all(18),
            children: [
              if (_lastError.isNotEmpty) ...[
                Text(
                  'Update needs attention: $_lastError',
                  style: AtlasText.poppins(
                    color: AtlasColors.red,
                    fontSize: 13,
                  ),
                ),
                const SizedBox(height: 12),
                if (_jobId != null)
                  OutlinedButton(
                    onPressed: _busy || widget.externalBusy
                        ? null
                        : () {
                            setState(() => _lastError = '');
                            _watch();
                          },
                    child: const Text('RETRY STATUS'),
                  ),
              ],
              if (_notice.isNotEmpty) ...[
                Text(
                  _notice,
                  style: AtlasText.poppins(
                    color: AtlasColors.primary,
                    fontSize: 13,
                  ),
                ),
                const SizedBox(height: 12),
              ],
              if (_jobId != null && !_previewReady && _lastError.isEmpty)
                const Padding(
                  padding: EdgeInsets.all(12),
                  child: Text('Loading saved student update…'),
                ),
              if (_rows.isNotEmpty && !_previewReady && _jobId == null)
                OutlinedButton(
                  onPressed: _busy || widget.externalBusy
                      ? null
                      : _retryPreview,
                  child: const Text('RETRY PREVIEW'),
                ),
              _uploadControls(),
              if (_jobId != null && _previewReady) ...[
                _previewSection('Students to update (${_updates.length})', [
                  _rosterPreviewTable(_updates, deleting: false),
                ]),
                _previewSection('Students to delete (${_removals.length})', [
                  Text(
                    _removals.isEmpty ? 'No students will be deleted.' : 'These students are missing from your file and will be permanently deleted.',
                    style: AtlasText.poppins(
                      color: _removals.isEmpty
                          ? AtlasColors.muted
                          : AtlasColors.red,
                      fontSize: 13,
                    ),
                  ),
                  if (_removals.isNotEmpty) ...[
                    const SizedBox(height: 12),
                    _rosterPreviewTable(_removals, deleting: true),
                  ],
                ]),
                if (_status == 'complete')
                  const Text('Update complete.')
                else
                  FilledButton(
                    onPressed:
                        _busy || widget.externalBusy || _status == 'stale'
                        ? null
                        : _apply,
                    child: Text(
                      _status == 'preview'
                          ? 'REVIEW AND APPLY'
                          : 'RESUME UPDATE',
                    ),
                  ),
              ],
            ],
          ),
          if (_busy && !widget.embedded)
            Positioned.fill(
              child: ColoredBox(
                color: Colors.black.withValues(alpha: .32),
                child: Center(
                  child: AtlasFeedback(
                    title: 'Please wait',
                    message: _progress,
                    icon: AtlasIcons.hourglass_top_rounded,
                    color: AtlasColors.primary,
                    showProgress: true,
                    onCancel: _requestPause,
                  ),
                ),
              ),
            ),
        ],
      );
    },
  );
}

class _RosterPreviewScroll extends StatelessWidget {
  const _RosterPreviewScroll({required this.child});
  final Widget child;

  @override
  Widget build(BuildContext context) =>
      SingleChildScrollView(scrollDirection: Axis.horizontal, child: child);
}
