import '../../../../../../core/services/atlas_roster_service.dart';
import '../../../../../../core/services/atlas_operation.dart';
import '../../../../../../core/theme/atlas_design.dart';
import '../../../widgets/admin_page_shell.dart';

import 'dart:convert';

import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:firebase_auth/firebase_auth.dart';
import 'package:csv/csv.dart';
import 'package:excel_community/excel_community.dart' as excel;
import 'package:file_picker/file_picker.dart' as file_picker;
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

class AddStudentsPage extends StatefulWidget {
  const AddStudentsPage({super.key});
  @override
  State<AddStudentsPage> createState() => _AddStudentsPageState();
}

class _AddStudentsPageState extends State<AddStudentsPage>
    with WidgetsBindingObserver {
  static const Color _primary = AtlasColors.primary;
  static const Map<String, _AddStudentsDraft> _drafts = {};
  late final String _draftOwner;
  final bool _discardDraft = false;
  final FirebaseAuth _auth = FirebaseAuth.instance;

  static const Color _focusBlue = AtlasColors.lightBlue;

  static const Color _success = AtlasColors.green;
  static const Color _error = AtlasColors.red;
  static const String _collectionName = 'eligible_students';
  static const List<String> _requiredColumns = <String>[
    'StudentNo',
    'LastName',
    'FirstName',
    'MiddleName',
    'Year',
    'Section',
  ];
  final FirebaseFirestore _firestore = FirebaseFirestore.instance;

  final GlobalKey<FormState> _formKey = GlobalKey<FormState>();
  final ScrollController _scrollController = ScrollController();
  final TextEditingController _studentNoController = TextEditingController();
  final TextEditingController _lastNameController = TextEditingController();
  final TextEditingController _firstNameController = TextEditingController();
  final TextEditingController _middleNameController = TextEditingController();
  final TextEditingController _sectionController = TextEditingController();
  final FocusNode _studentNoFocus = FocusNode();
  final FocusNode _lastNameFocus = FocusNode();
  final FocusNode _firstNameFocus = FocusNode();
  final FocusNode _middleNameFocus = FocusNode();
  final FocusNode _yearFocus = FocusNode();
  final FocusNode _sectionFocus = FocusNode();
  String? _selectedYear;
  String? _selectedFileName;
  List<_EligibleStudentRow> _previewRows = <_EligibleStudentRow>[];
  bool _isBusy = false;
  String _loadingTitle = '';
  String _loadingMessage = '';
  @override
  void initState() {
    super.initState();
    _draftOwner = _auth.currentUser?.uid ?? '';
    final draft = _drafts[_draftOwner];
    if (draft != null && _draftOwner.isNotEmpty) {
      _studentNoController.text = draft.studentNo;
      _lastNameController.text = draft.lastName;
      _firstNameController.text = draft.firstName;
      _middleNameController.text = draft.middleName;
      _sectionController.text = draft.section;
      _selectedYear = draft.year;
      _selectedFileName = draft.fileName;
      _previewRows = List<_EligibleStudentRow>.of(draft.rows);
    }
    WidgetsBinding.instance.addObserver(this);
    for (final node in _focusNodes) {
      node.addListener(_refreshFocus);
    }
    _hidePhoneNavigationBar();
  }

  List<FocusNode> get _focusNodes => <FocusNode>[
    _studentNoFocus,
    _lastNameFocus,
    _firstNameFocus,
    _middleNameFocus,
    _yearFocus,
    _sectionFocus,
  ];
  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.resumed) {
      _hidePhoneNavigationBar();
    }
  }

  void _refreshFocus() {
    if (mounted) {
      setState(() {});
    }
  }

  Future<void> _hidePhoneNavigationBar() async {
    return AtlasOperation.run(() async {
      final atlasAttempt = AtlasOperation.current;

      await SystemChrome.setEnabledSystemUIMode(SystemUiMode.edgeToEdge);
      atlasAttempt?.check();
    });
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    if (!_discardDraft && _draftOwner.isNotEmpty) {
      _drafts[_draftOwner] = _AddStudentsDraft(
        studentNo: _studentNoController.text,
        lastName: _lastNameController.text,
        firstName: _firstNameController.text,
        middleName: _middleNameController.text,
        section: _sectionController.text,
        year: _selectedYear,
        fileName: _selectedFileName,
        rows: List<_EligibleStudentRow>.of(_previewRows),
      );
    }
    _studentNoController.dispose();
    _lastNameController.dispose();
    _firstNameController.dispose();
    _middleNameController.dispose();
    _sectionController.dispose();
    _scrollController.dispose();
    for (final node in _focusNodes) {
      node
        ..removeListener(_refreshFocus)
        ..dispose();
    }
    super.dispose();
  }

  String _cleanText(String value) {
    return value.trim().replaceAll(RegExp(r'\s+'), ' ');
  }

  String _normalizeStudentNo(String value) {
    return value.trim().replaceAll(RegExp(r'\s+'), '').toUpperCase();
  }

  String _normalizeHeader(String value) {
    return value
        .replaceFirst('\uFEFF', '')
        .trim()
        .replaceAll(RegExp(r'\s+'), '')
        .toLowerCase();
  }

  String _cellText(dynamic value) {
    if (value == null) {
      return '';
    }
    return value.toString().trim().replaceAll(RegExp(r'\.0$'), '');
  }

  Map<String, dynamic> _studentData(_EligibleStudentRow student) {
    return <String, dynamic>{
      'claimedAt': null,
      'claimedBy': null,
      'isActive': true,
      'firstName': student.firstName,
      'lastName': student.lastName,
      'middleName': student.middleName,
      'yearLevel': int.parse(student.year),
      'section': student.section,
    };
  }

  void _startLoading({required String title, required String message}) {
    if (!mounted) {
      return;
    }
    setState(() {
      _isBusy = true;
      _loadingTitle = title;
      _loadingMessage = message;
    });
  }

  void _updateLoading({required String title, required String message}) {
    if (!mounted) {
      return;
    }
    setState(() {
      _loadingTitle = title;
      _loadingMessage = message;
    });
  }

  void _stopLoading() {
    if (!mounted) {
      return;
    }
    setState(() {
      _isBusy = false;
      _loadingTitle = '';
      _loadingMessage = '';
    });
  }

  Future<void> _refreshAfterSuccessfulAdd() async {
    return AtlasOperation.run(() async {
      final atlasAttempt = AtlasOperation.current;

      if (!mounted) {
        return;
      }
      setState(() {});
      await WidgetsBinding.instance.endOfFrame;
      atlasAttempt?.check();
      if (_scrollController.hasClients) {
        await _scrollController.animateTo(
          0,
          duration: const Duration(milliseconds: 280),
          curve: Curves.easeOutCubic,
        );
        atlasAttempt?.check();
      }
    });
  }

  Future<void> _showSuccessBanner(String message) async {
    return AtlasOperation.run(() async {
      final atlasAttempt = AtlasOperation.current;

      if (!mounted) {
        return;
      }
      await _showMessageDialog(
        type: _MessageType.success,
        title: 'Success',
        message: message,
        confirmLabel: 'DONE',
      );
      atlasAttempt?.check();
    });
  }

  Future<void> _saveManualStudent() async {
    return AtlasOperation.run(() async {
      final atlasAttempt = AtlasOperation.current;

      if (_isBusy) {
        return;
      }
      FocusManager.instance.primaryFocus?.unfocus();
      if (_formKey.currentState?.validate() != true) {
        return;
      }
      final student = _EligibleStudentRow(
        studentNo: _normalizeStudentNo(_studentNoController.text),
        lastName: _cleanText(_lastNameController.text),
        firstName: _cleanText(_firstNameController.text),
        middleName: _cleanText(_middleNameController.text),
        year: _selectedYear!,
        section: _cleanText(_sectionController.text),
      );
      final confirmed = await _showMessageDialog(
        type: _MessageType.confirmation,
        title: 'Add eligible student?',
        message:
            '${student.fullName}\n\n'
            'Student No: ${student.studentNo}\n'
            'Year ${student.year} • Section ${student.section}',
        confirmLabel: 'ADD STUDENT',
        cancelLabel: 'CANCEL',
      );
      atlasAttempt?.check();
      if (confirmed != true || !mounted) {
        return;
      }
      _startLoading(
        title: 'Adding student',
        message: 'Checking the Student Number and saving the record...',
      );
      try {
        final reference = _firestore
            .collection(_collectionName)
            .doc(student.studentNo);
        final actor = FirebaseAuth.instance.currentUser?.uid;
        if (actor == null) {
          throw StateError('Please log in again.');
        }
        if ((await reference.get(
          const GetOptions(source: Source.server),
        )).exists) {
          throw FirebaseException(
            plugin: 'cloud_firestore',
            code: 'already-exists',
            message:
                'This Student ID is already eligible. Open its student details to edit it.',
          );
        }
        final added = await AtlasRosterService.add(_firestore, [
          {..._studentData(student), 'studentId': student.studentNo},
        ]);
        if (added == 0) {
          throw FirebaseException(
            plugin: 'cloud_firestore',
            code: 'already-exists',
            message:
                'This Student ID was already added by another administrator.',
          );
        }
        atlasAttempt?.check();
        _stopLoading();
        _clearManualForm();
        await _refreshAfterSuccessfulAdd();
        atlasAttempt?.check();
        await _showSuccessBanner(
          '${student.fullName} was successfully added as an eligible student.',
        );
        atlasAttempt?.check();
      } on FirebaseException catch (error) {
        _stopLoading();
        await _showMessageDialog(
          type: _MessageType.error,
          title: 'Unable to add student',
          message: error.code == 'permission-denied'
              ? 'Firestore denied this request. Confirm that you are signed '
                    'in as an active administrator and that the rules allow '
                    'writes to eligible_students.'
              : error.message ?? 'The student could not be saved.',
          confirmLabel: 'OKAY',
        );
        atlasAttempt?.check();
      } catch (error) {
        _stopLoading();
        await _showMessageDialog(
          type: _MessageType.error,
          title: 'Unable to add student',
          message: error is StateError
              ? error.message.toString()
              : 'The student could not be saved. Please try again.',
          confirmLabel: 'OKAY',
        );
        atlasAttempt?.check();
      }
    });
  }

  void _clearManualForm() {
    _formKey.currentState?.reset();
    _studentNoController.clear();
    _lastNameController.clear();
    _firstNameController.clear();
    _middleNameController.clear();
    _sectionController.clear();
    if (mounted) {
      setState(() {
        _selectedYear = null;
      });
    }
  }

  Future<void> _selectImportFile() async {
    return AtlasOperation.run(() async {
      final atlasAttempt = AtlasOperation.current;

      if (_isBusy) {
        return;
      }
      FocusManager.instance.primaryFocus?.unfocus();
      try {
        final selectedFile = await file_picker.FilePicker.pickFile(
          type: file_picker.FileType.custom,
          allowedExtensions: const <String>['csv', 'xlsx'],
        );
        atlasAttempt?.check();
        if (selectedFile == null || !mounted) {
          return;
        }
        _startLoading(
          title: 'Reading file',
          message: 'Opening ${selectedFile.name}...',
        );
        final bytes = await selectedFile.readAsBytes();
        atlasAttempt?.check();
        if (bytes.isEmpty) {
          throw const _ImportException(
            'The selected file is empty or could not be read.',
          );
        }
        _updateLoading(
          title: 'Parsing student data',
          message:
              'Validating the columns and checking every student record...',
        );
        await Future<void>.delayed(const Duration(milliseconds: 250));
        atlasAttempt?.check();
        final extension = (selectedFile.extension ?? '').trim().toLowerCase();
        late final List<List<dynamic>> table;
        if (extension == 'csv') {
          table = _readCsv(bytes);
        } else if (extension == 'xlsx') {
          table = _readExcel(bytes);
        } else {
          throw const _ImportException(
            'Only CSV and XLSX files are supported.',
          );
        }
        final students = _validateAndConvertTable(table);
        if (!mounted) {
          return;
        }
        _stopLoading();
        setState(() {
          _selectedFileName = selectedFile.name;
          _previewRows = students;
        });
        await _showSuccessBanner(
          '${students.length} student record'
          '${students.length == 1 ? '' : 's'} passed validation and '
          'are ready for preview.',
        );
        atlasAttempt?.check();
      } on _ImportException catch (error) {
        _stopLoading();
        await _showMessageDialog(
          type: _MessageType.error,
          title: 'Invalid import file',
          message: error.message,
          confirmLabel: 'OKAY',
        );
        atlasAttempt?.check();
      } on FormatException {
        _stopLoading();
        await _showMessageDialog(
          type: _MessageType.error,
          title: 'Unreadable file',
          message:
              'The file contains invalid data. Save it again as CSV or XLSX '
              'and retry.',
          confirmLabel: 'OKAY',
        );
        atlasAttempt?.check();
      } catch (error) {
        _stopLoading();
        await _showMessageDialog(
          type: _MessageType.error,
          title: 'Unable to read file',
          message:
              'The selected file could not be processed. Confirm that it '
              'is a valid CSV or XLSX document.',
          confirmLabel: 'OKAY',
        );
        atlasAttempt?.check();
        debugPrint('Student import error: $error');
      }
    });
  }

  List<List<dynamic>> _readCsv(Uint8List bytes) {
    String content;
    try {
      content = utf8.decode(bytes);
    } on FormatException {
      content = latin1.decode(bytes);
    }
    return Csv()
        .decode(content)
        .map<List<dynamic>>((List<dynamic> row) => List<dynamic>.from(row))
        .toList();
  }

  List<List<dynamic>> _readExcel(Uint8List bytes) {
    final workbook = excel.Excel.decodeBytes(bytes);
    if (workbook.tables.isEmpty) {
      throw const _ImportException(
        'The Excel workbook does not contain a worksheet.',
      );
    }
    final sheet = workbook.tables.values.first;
    if (sheet.rows.isEmpty) {
      throw const _ImportException('The first Excel worksheet is empty.');
    }
    return sheet.rows.map<List<dynamic>>((row) {
      return row.map<dynamic>((cell) => cell?.value).toList();
    }).toList();
  }

  List<_EligibleStudentRow> _validateAndConvertTable(
    List<List<dynamic>> table,
  ) {
    final rows = table.where((row) {
      return row.any((cell) => _cellText(cell).isNotEmpty);
    }).toList();
    if (rows.isEmpty) {
      throw const _ImportException('The selected file is empty.');
    }
    final headers = rows.first
        .map((cell) => _normalizeHeader(_cellText(cell)))
        .toList();
    if (headers.length != _requiredColumns.length) {
      throw _ImportException(
        'The file must contain exactly these six columns:\n\n'
        '${_requiredColumns.join(', ')}',
      );
    }
    for (var index = 0; index < _requiredColumns.length; index++) {
      if (headers[index] != _normalizeHeader(_requiredColumns[index])) {
        throw _ImportException(
          'The columns are missing or incorrectly arranged.\n\n'
          'Required order:\n${_requiredColumns.join(', ')}',
        );
      }
    }
    final students = <_EligibleStudentRow>[];
    final studentNumbers = <String>{};
    for (var rowIndex = 1; rowIndex < rows.length; rowIndex++) {
      final row = rows[rowIndex];
      final displayedRow = rowIndex + 1;
      String readCell(int index) {
        return index < row.length ? _cellText(row[index]) : '';
      }

      final studentNo = _normalizeStudentNo(readCell(0));
      final lastName = _cleanText(readCell(1));
      final firstName = _cleanText(readCell(2));
      final middleName = _cleanText(readCell(3));
      final year = _cleanText(readCell(4));
      final section = _cleanText(readCell(5));
      if (studentNo.isEmpty ||
          lastName.isEmpty ||
          firstName.isEmpty ||
          year.isEmpty ||
          section.isEmpty) {
        throw _ImportException(
          'Row $displayedRow contains missing required information.\n\n'
          'Only MiddleName may be empty.',
        );
      }
      if (!RegExp(r'^[1-4]$').hasMatch(year)) {
        throw _ImportException(
          'Row $displayedRow has an invalid Year value: "$year".\n\n'
          'Year must be 1, 2, 3, or 4.',
        );
      }
      if (!studentNumbers.add(studentNo)) {
        throw _ImportException(
          'Student No. $studentNo appears more than once in the file.',
        );
      }
      students.add(
        _EligibleStudentRow(
          studentNo: studentNo,
          lastName: lastName,
          firstName: firstName,
          middleName: middleName,
          year: year,
          section: section,
        ),
      );
    }
    if (students.isEmpty) {
      throw const _ImportException(
        'The file contains headers but no student records.',
      );
    }
    return students;
  }

  Future<void> _uploadPreviewRows() async {
    return AtlasOperation.run(() async {
      final atlasAttempt = AtlasOperation.current;

      if (_previewRows.isEmpty || _isBusy) {
        return;
      }
      final confirmed = await _showMessageDialog(
        type: _MessageType.confirmation,
        title: 'Upload eligible students?',
        message:
            '${_previewRows.length} validated student record'
            '${_previewRows.length == 1 ? '' : 's'} will be uploaded.\n\n'
            'Existing Student Numbers will be skipped and not overwritten.',
        confirmLabel: 'UPLOAD',
        cancelLabel: 'CANCEL',
      );
      atlasAttempt?.check();
      if (confirmed != true || !mounted) {
        return;
      }
      _startLoading(
        title: 'Preparing upload',
        message: 'Checking for existing Student Numbers...',
      );
      try {
        final existingNumbers = <String>{};
        for (var start = 0; start < _previewRows.length; start += 30) {
          final end = mathMin(start + 30, _previewRows.length);
          _updateLoading(
            title: 'Checking records',
            message:
                'Checking students ${start + 1}–$end of '
                '${_previewRows.length}...',
          );
          final identifiers = _previewRows
              .sublist(start, end)
              .map((student) => student.studentNo)
              .toList();
          final snapshot = await AtlasOperation.wait(
            _firestore
                .collection(_collectionName)
                .where(FieldPath.documentId, whereIn: identifiers)
                .get(),
            atlasAttempt,
          );
          atlasAttempt?.check();
          existingNumbers.addAll(snapshot.docs.map((document) => document.id));
        }
        final studentsToUpload = _previewRows.where((student) {
          return !existingNumbers.contains(student.studentNo);
        }).toList();
        var uploaded = 0;
        final actor = FirebaseAuth.instance.currentUser?.uid;
        if (actor == null) {
          throw StateError('Please log in again.');
        }
        final audit = _firestore.collection('audit_logs').doc();
        for (var start = 0; start < studentsToUpload.length; start += 4) {
          final chunk = studentsToUpload.skip(start).take(4).toList();
          _updateLoading(
            title: 'Uploading students',
            message: 'Saving ${start + 1} of ${studentsToUpload.length}…',
          );
          uploaded += await AtlasRosterService.add(
            _firestore,
            chunk
                .map(
                  (student) => <String, dynamic>{
                    ..._studentData(student),
                    'studentId': student.studentNo,
                  },
                )
                .toList(),
            auditReference: audit,
          );
          atlasAttempt?.check();
        }
        final skipped = _previewRows.length - uploaded;
        _stopLoading();
        setState(() {
          _selectedFileName = null;
          _previewRows = <_EligibleStudentRow>[];
        });
        await _refreshAfterSuccessfulAdd();
        atlasAttempt?.check();
        await _showSuccessBanner(
          '$uploaded student record'
          '${uploaded == 1 ? '' : 's'} uploaded successfully.'
          '${skipped == 0 ? '' : ' $skipped existing record'
                    '${skipped == 1 ? ' was' : 's were'} skipped.'}',
        );
        atlasAttempt?.check();
      } on FirebaseException catch (error) {
        _stopLoading();
        await _showMessageDialog(
          type: _MessageType.error,
          title: 'Upload failed',
          message: error.code == 'permission-denied'
              ? 'Firestore denied the upload. Confirm that the account is '
                    'an active administrator and that your rules allow list '
                    'and create operations on eligible_students.'
              : error.message ?? 'The records could not be uploaded.',
          confirmLabel: 'OKAY',
        );
        atlasAttempt?.check();
      } catch (error) {
        _stopLoading();
        await _showMessageDialog(
          type: _MessageType.error,
          title: 'Upload failed',
          message: error is StateError
              ? '${error.message} Some earlier rows may already be saved. Retry the same file after correcting this issue.'
              : 'The upload could not finish. Some rows may already be saved; retry the same file.',
          confirmLabel: 'OKAY',
        );
        atlasAttempt?.check();
        debugPrint('Eligible-student upload error: $error');
      }
    });
  }

  int mathMin(int first, int second) {
    return first < second ? first : second;
  }

  void _clearSelectedFile() {
    if (_isBusy) {
      return;
    }
    setState(() {
      _selectedFileName = null;
      _previewRows = <_EligibleStudentRow>[];
    });
  }

  Future<bool?> _showMessageDialog({
    required _MessageType type,
    required String title,
    required String message,
    required String confirmLabel,
    String? cancelLabel,
  }) {
    final color = switch (type) {
      _MessageType.success => _success,
      _MessageType.error => _error,
      _MessageType.confirmation => AtlasColors.amber,
    };
    final icon = switch (type) {
      _MessageType.success => AtlasIcons.check_circle_outline_rounded,
      _MessageType.error => AtlasIcons.error_outline_rounded,
      _MessageType.confirmation => AtlasIcons.help_outline_rounded,
    };
    return showDialog<bool>(
      context: context,
      barrierDismissible: false,
      barrierColor: Colors.black.withValues(alpha: .32),
      builder: (dialogContext) => _AtlasMessageDialog(
        icon: icon,
        color: color,
        title: title,
        message: message,
        primaryLabel: confirmLabel,
        secondaryLabel: cancelLabel,
        onPrimary: () => Navigator.pop(dialogContext, true),
        onSecondary: cancelLabel == null
            ? null
            : () => Navigator.pop(dialogContext, false),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    return AdminPageShell(
      title: 'ADD STUDENTS',
      showBackButton: true,
      currentPage: AdminPrimaryPage.students,
      navigationEnabled: !(_isBusy),
      child: Stack(
        fit: StackFit.expand,
        children: [
          Positioned.fill(
            child: GestureDetector(
              behavior: HitTestBehavior.opaque,
              onTap: () => FocusManager.instance.primaryFocus?.unfocus(),
              child: _buildContent(),
            ),
          ),
          if (_isBusy) _buildLoadingOverlay(),
        ],
      ),
    );
  }

  Widget _buildContent() {
    return SingleChildScrollView(
      controller: _scrollController,
      keyboardDismissBehavior: ScrollViewKeyboardDismissBehavior.onDrag,
      physics: const AlwaysScrollableScrollPhysics(
        parent: ClampingScrollPhysics(),
      ),
      padding: const EdgeInsets.fromLTRB(12, 12, 12, 32),
      child: Center(
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 720),
          child: Column(
            children: [
              _buildManualCard(),
              const SizedBox(height: 17),
              _buildImportCard(),
            ],
          ),
        ),
      ),
    );
  }

  Widget _buildManualCard() {
    return _pageCard(
      child: Form(
        key: _formKey,
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            _sectionHeading(
              title: 'ADD ELIGIBLE STUDENT',
              subtitle:
                  'Enter one student manually. The Student Number will '
                  'be used as the Firestore document ID.',
            ),
            const SizedBox(height: 16),
            const Divider(height: 1, thickness: 1, color: AtlasColors.border),
            const SizedBox(height: 20),
            _textField(
              label: 'STUDENT NUMBER',
              hint: 'Example: 23-10348',
              icon: AtlasIcons.badge_outlined,
              controller: _studentNoController,
              focusNode: _studentNoFocus,
              textCapitalization: TextCapitalization.characters,
              onSubmitted: (_) => _lastNameFocus.requestFocus(),
              validator: (value) => _normalizeStudentNo(value ?? '').isEmpty
                  ? 'Student Number is required.'
                  : null,
            ),
            const SizedBox(height: 15),
            _textField(
              label: 'LAST NAME',
              hint: 'Enter last name',
              icon: AtlasIcons.person_outline_rounded,
              controller: _lastNameController,
              focusNode: _lastNameFocus,
              textCapitalization: TextCapitalization.words,
              onSubmitted: (_) => _firstNameFocus.requestFocus(),
              validator: _requiredValidator,
            ),
            const SizedBox(height: 15),
            _textField(
              label: 'FIRST NAME',
              hint: 'Enter first name',
              icon: AtlasIcons.person_outline_rounded,
              controller: _firstNameController,
              focusNode: _firstNameFocus,
              textCapitalization: TextCapitalization.words,
              onSubmitted: (_) => _middleNameFocus.requestFocus(),
              validator: _requiredValidator,
            ),
            const SizedBox(height: 15),
            _textField(
              label: 'MIDDLE NAME',
              hint: 'Optional',
              icon: AtlasIcons.person_outline_rounded,
              controller: _middleNameController,
              focusNode: _middleNameFocus,
              textCapitalization: TextCapitalization.words,
              onSubmitted: (_) => _yearFocus.requestFocus(),
            ),
            const SizedBox(height: 15),
            _yearDropdown(),
            const SizedBox(height: 15),
            _textField(
              label: 'SECTION',
              hint: 'Example: 2',
              icon: AtlasIcons.groups_2_outlined,
              controller: _sectionController,
              focusNode: _sectionFocus,
              textCapitalization: TextCapitalization.characters,
              textInputAction: TextInputAction.done,
              onSubmitted: (_) => _saveManualStudent(),
              validator: _requiredValidator,
            ),
            const SizedBox(height: 23),
            _primaryButton(
              icon: AtlasIcons.person_add_alt_1_rounded,
              label: 'ADD ELIGIBLE STUDENT',
              onPressed: _saveManualStudent,
            ),
          ],
        ),
      ),
    );
  }

  Widget _buildImportCard() {
    return _pageCard(
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          _sectionHeading(
            icon: AtlasIcons.upload_file_rounded,
            title: 'IMPORT STUDENT LIST',
            subtitle:
                'Upload multiple eligible students from a CSV or XLSX file.',
          ),
          const SizedBox(height: 18),
          _formatReminder(),
          const SizedBox(height: 17),
          _outlineButton(
            icon: AtlasIcons.file_open_outlined,
            label: 'SELECT CSV OR EXCEL FILE',
            onPressed: _selectImportFile,
          ),
          if (_previewRows.isNotEmpty) ...[
            const SizedBox(height: 18),
            _selectedFileTile(),
            const SizedBox(height: 18),
            _previewTable(),
            const SizedBox(height: 18),
            _primaryButton(
              icon: AtlasIcons.cloud_upload_outlined,
              label: 'UPLOAD ${_previewRows.length} STUDENTS',
              onPressed: _uploadPreviewRows,
            ),
          ],
        ],
      ),
    );
  }

  Widget _textField({
    required String label,
    required String hint,
    required IconData icon,
    required TextEditingController controller,
    required FocusNode focusNode,
    String? Function(String?)? validator,
    ValueChanged<String>? onSubmitted,
    TextCapitalization textCapitalization = TextCapitalization.none,
    TextInputAction textInputAction = TextInputAction.next,
  }) {
    final focused = focusNode.hasFocus;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        _fieldLabel(label),
        const SizedBox(height: 6),
        AnimatedContainer(
          duration: const Duration(milliseconds: 130),
          curve: Curves.easeOut,
          decoration: BoxDecoration(
            borderRadius: BorderRadius.circular(12),
            boxShadow: focused ? [AtlasShadows.focus] : const [],
          ),
          child: AtlasFieldShell(
            child: TextFormField(
              controller: controller,
              focusNode: focusNode,
              textInputAction: textInputAction,
              textCapitalization: textCapitalization,
              autocorrect: false,
              validator: validator,
              onFieldSubmitted: onSubmitted,
              style: AtlasText.poppins(color: AtlasColors.text, fontSize: 13),
              decoration: _inputDecoration(hint, icon, focused),
            ),
          ),
        ),
      ],
    );
  }

  Widget _yearDropdown() {
    final focused = _yearFocus.hasFocus;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        _fieldLabel('YEAR'),
        const SizedBox(height: 6),
        AnimatedContainer(
          duration: const Duration(milliseconds: 130),
          decoration: BoxDecoration(
            borderRadius: BorderRadius.circular(12),
            boxShadow: focused ? [AtlasShadows.focus] : const [],
          ),
          child: AtlasFieldShell(
            child: DropdownButtonFormField<String>(
              initialValue: _selectedYear,
              focusNode: _yearFocus,
              isExpanded: true,
              validator: (value) => value == null ? 'Year is required.' : null,
              onChanged: (value) {
                setState(() => _selectedYear = value);
                _sectionFocus.requestFocus();
              },
              icon: const AtlasIcon(
                AtlasIcons.keyboard_arrow_down_rounded,
                color: _primary,
              ),
              decoration: _inputDecoration(
                'Select year level',
                AtlasIcons.school_outlined,
                focused,
              ),
              style: AtlasText.poppins(color: AtlasColors.text, fontSize: 13),
              dropdownColor: Colors.white,
              items: const [
                DropdownMenuItem(value: '1', child: Text('1st Year')),
                DropdownMenuItem(value: '2', child: Text('2nd Year')),
                DropdownMenuItem(value: '3', child: Text('3rd Year')),
                DropdownMenuItem(value: '4', child: Text('4th Year')),
              ],
            ),
          ),
        ),
      ],
    );
  }

  InputDecoration _inputDecoration(String hint, IconData icon, bool focused) {
    return InputDecoration(
      hintText: hint,
      hintStyle: AtlasText.poppins(color: AtlasColors.muted, fontSize: 12.5),
      prefixIcon: AtlasIcon(icon, color: _primary, size: 19),
      filled: true,
      fillColor: Colors.white,
      contentPadding: const EdgeInsets.symmetric(horizontal: 14, vertical: 13),
      border: _fieldBorder(AtlasColors.border, 1),
      enabledBorder: _fieldBorder(AtlasColors.border, 1),
      focusedBorder: OutlineInputBorder(
        borderRadius: BorderRadius.circular(12),
        borderSide: const BorderSide(color: AtlasColors.lightBlue, width: 1.6),
      ),
      errorBorder: _fieldBorder(_error, 1),
      focusedErrorBorder: _fieldBorder(_error, 2),
      errorStyle: AtlasText.poppins(color: _error, fontSize: 9),
    );
  }

  OutlineInputBorder _fieldBorder(Color color, double width) {
    return OutlineInputBorder(
      borderRadius: BorderRadius.circular(12),
      borderSide: BorderSide(color: color, width: width),
    );
  }

  String? _requiredValidator(String? value) {
    return _cleanText(value ?? '').isEmpty ? 'This field is required.' : null;
  }

  Widget _fieldLabel(String text) {
    return Text(
      text,
      style: AtlasText.outfit(
        color: AtlasColors.text,
        fontSize: 9.5,
        fontWeight: FontWeight.w700,
        letterSpacing: .65,
      ),
    );
  }

  Widget _sectionHeading({
    IconData? icon,
    required String title,
    required String subtitle,
  }) {
    return Row(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        if (icon != null) ...[
          Container(
            width: 44,
            height: 44,
            alignment: Alignment.center,
            decoration: BoxDecoration(
              color: _focusBlue.withValues(alpha: .17),
              borderRadius: BorderRadius.circular(12),
            ),
            child: AtlasIcon(icon, color: _primary, size: 22),
          ),
          const SizedBox(width: 13),
        ],
        Expanded(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(
                title,
                style: AtlasText.outfit(
                  color: _primary,
                  fontSize: 16,
                  fontWeight: FontWeight.w700,
                  letterSpacing: .55,
                ),
              ),
              const SizedBox(height: 4),
              Text(
                subtitle,
                style: AtlasText.poppins(
                  color: AtlasColors.muted,
                  fontSize: 9.5,
                  height: 1.45,
                ),
              ),
            ],
          ),
        ),
      ],
    );
  }

  Widget _formatReminder() {
    return Container(
      width: double.infinity,
      padding: const EdgeInsets.all(15),
      decoration: BoxDecoration(
        color: _focusBlue.withValues(alpha: .11),
        borderRadius: BorderRadius.circular(12),
        border: Border.all(color: _focusBlue.withValues(alpha: .55)),
      ),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          const AtlasIcon(
            AtlasIcons.info_outline_rounded,
            color: _primary,
            size: 21,
          ),
          const SizedBox(width: 11),
          Expanded(
            child: Text(
              'Required column order:\n'
              '${_requiredColumns.join(', ')}\n\n'
              'MiddleName may be empty. All other fields are required. '
              'Year must be 1, 2, 3, or 4. Student Numbers must be unique.',
              style: AtlasText.poppins(
                color: AtlasColors.greyInk,
                fontSize: 9.5,
                height: 1.55,
              ),
            ),
          ),
        ],
      ),
    );
  }

  Widget _selectedFileTile() {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 13, vertical: 9),
      decoration: BoxDecoration(
        color: AtlasColors.greenFill,
        borderRadius: BorderRadius.circular(12),
        border: Border.all(color: AtlasColors.greenFill),
      ),
      child: Row(
        children: [
          const AtlasIcon(AtlasIcons.description_outlined, color: _success),
          const SizedBox(width: 10),
          Expanded(
            child: Text(
              _selectedFileName ?? '',
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: AtlasText.poppins(
                color: AtlasColors.green,
                fontSize: 10,
                fontWeight: FontWeight.w600,
              ),
            ),
          ),
          IconButton(
            tooltip: 'Remove file',
            onPressed: _clearSelectedFile,
            icon: const AtlasIcon(
              AtlasIcons.close_rounded,
              color: _success,
              size: 19,
            ),
          ),
        ],
      ),
    );
  }

  Widget _previewTable() {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text(
          'DATA PREVIEW',
          style: AtlasText.outfit(
            color: _primary,
            fontSize: 12,
            fontWeight: FontWeight.w700,
            letterSpacing: .55,
          ),
        ),
        const SizedBox(height: 4),
        Text(
          '${_previewRows.length} validated record'
          '${_previewRows.length == 1 ? '' : 's'}',
          style: AtlasText.poppins(color: AtlasColors.muted, fontSize: 9.5),
        ),
        const SizedBox(height: 11),
        Container(
          width: double.infinity,
          constraints: const BoxConstraints(maxHeight: 350),
          decoration: BoxDecoration(
            color: Colors.white,
            borderRadius: BorderRadius.circular(12),
          ),
          child: ClipRRect(
            borderRadius: BorderRadius.circular(12),
            child: Scrollbar(
              thumbVisibility: true,
              child: SingleChildScrollView(
                scrollDirection: Axis.horizontal,
                child: SingleChildScrollView(
                  child: DataTable(
                    headingRowColor: WidgetStateProperty.all(_primary),
                    columnSpacing: 22,
                    horizontalMargin: 14,
                    headingTextStyle: AtlasText.outfit(
                      color: Colors.white,
                      fontSize: 9,
                      fontWeight: FontWeight.w700,
                    ),
                    dataTextStyle: AtlasText.poppins(
                      color: AtlasColors.text,
                      fontSize: 9,
                    ),
                    columns: const [
                      DataColumn(label: Text('Student No.')),
                      DataColumn(label: Text('Last Name')),
                      DataColumn(label: Text('First Name')),
                      DataColumn(label: Text('Middle Name')),
                      DataColumn(label: Text('Year')),
                      DataColumn(label: Text('Section')),
                    ],
                    rows: _previewRows.map((student) {
                      return DataRow(
                        cells: [
                          DataCell(Text(student.studentNo)),
                          DataCell(Text(student.lastName)),
                          DataCell(Text(student.firstName)),
                          DataCell(
                            Text(
                              student.middleName.isEmpty
                                  ? '—'
                                  : student.middleName,
                            ),
                          ),
                          DataCell(Text(student.year)),
                          DataCell(Text(student.section)),
                        ],
                      );
                    }).toList(),
                  ),
                ),
              ),
            ),
          ),
        ),
      ],
    );
  }

  Widget _pageCard({required Widget child}) {
    return Container(
      width: double.infinity,
      padding: const EdgeInsets.fromLTRB(22, 23, 22, 28),
      decoration: BoxDecoration(
        color: Colors.white,
        borderRadius: BorderRadius.circular(20),
        boxShadow: [AtlasShadows.surface],
      ),
      child: child,
    );
  }

  Widget _primaryButton({
    required IconData icon,
    required String label,
    required VoidCallback onPressed,
  }) {
    return SizedBox(
      width: double.infinity,
      height: 48,
      child: AtlasActionShell(
        child: FilledButton.icon(
          onPressed: _isBusy ? null : onPressed,
          style: FilledButton.styleFrom(
            backgroundColor: _primary,
            foregroundColor: Colors.white,
            shape: RoundedRectangleBorder(
              borderRadius: BorderRadius.circular(12),
            ),
          ),
          icon: AtlasIcon(icon, size: 19),
          label: Text(
            label,
            style: AtlasText.outfit(
              fontSize: 11.5,
              fontWeight: FontWeight.w700,
              letterSpacing: .5,
            ),
          ),
        ),
      ),
    );
  }

  Widget _outlineButton({
    required IconData icon,
    required String label,
    required VoidCallback onPressed,
  }) {
    return SizedBox(
      width: double.infinity,
      height: 48,
      child: OutlinedButton.icon(
        onPressed: _isBusy ? null : onPressed,
        style: OutlinedButton.styleFrom(
          foregroundColor: _primary,
          side: const BorderSide(color: _focusBlue, width: 1.5),
          shape: RoundedRectangleBorder(
            borderRadius: BorderRadius.circular(12),
          ),
        ),
        icon: AtlasIcon(icon, size: 19),
        label: Text(
          label,
          style: AtlasText.outfit(
            fontSize: 11,
            fontWeight: FontWeight.w700,
            letterSpacing: .45,
          ),
        ),
      ),
    );
  }

  Widget _buildLoadingOverlay() {
    return AtlasDismissibleLayer(
      child: Positioned.fill(
        child: ColoredBox(
          color: Colors.black.withValues(alpha: .32),
          child: Center(
            child: _AtlasMessageDialog(
              icon: AtlasIcons.hourglass_top_rounded,
              color: _primary,
              title: _loadingTitle.isEmpty ? 'Please wait' : _loadingTitle,
              message: _loadingMessage,
              showProgress: true,
            ),
          ),
        ),
      ),
    );
  }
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
  final Color primaryColor = AtlasColors.primary;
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

class _EligibleStudentRow {
  const _EligibleStudentRow({
    required this.studentNo,
    required this.lastName,
    required this.firstName,
    required this.middleName,
    required this.year,
    required this.section,
  });
  final String studentNo;
  final String lastName;
  final String firstName;
  final String middleName;
  final String year;
  final String section;
  String get fullName {
    return <String>[
      firstName,
      middleName,
      lastName,
    ].where((part) => part.isNotEmpty).join(' ');
  }
}

class _ImportException implements Exception {
  const _ImportException(this.message);
  final String message;
}

enum _MessageType { success, error, confirmation }

class _AddStudentsDraft {
  const _AddStudentsDraft({
    required this.studentNo,
    required this.lastName,
    required this.firstName,
    required this.middleName,
    required this.section,
    required this.year,
    required this.fileName,
    required this.rows,
  });
  final String studentNo;
  final String lastName;
  final String firstName;
  final String middleName;
  final String section;
  final String? year;
  final String? fileName;
  final List<_EligibleStudentRow> rows;
}
