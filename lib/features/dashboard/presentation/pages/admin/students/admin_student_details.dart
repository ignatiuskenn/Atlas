import '../../../../../../core/services/atlas_user_message.dart';
import '../../../../../../core/services/atlas_student_history.dart';
import '../../../../../../core/services/atlas_student_records.dart';
import '../../../../../../core/services/atlas_maintenance_status.dart';
import '../../../../../../core/services/atlas_service_points.dart';
import '../../../../../../core/services/atlas_event_codes.dart';

import 'dart:math' as math;

import '../../../../../../core/services/atlas_operation.dart';
import '../../../../../../core/theme/atlas_design.dart';
import '../../../../../../core/services/atlas_audit.dart';
import '../../../widgets/admin_page_shell.dart';

import 'dart:async';

import 'package:excel_community/excel_community.dart' as xlsx;
import 'package:file_picker/file_picker.dart';

import '../events/admin_event_details.dart';

import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:cloud_functions/cloud_functions.dart';

import '../../../../../../core/services/atlas_student_deletion_service.dart';

import 'package:firebase_auth/firebase_auth.dart';

import '../../../../../../core/services/atlas_event_finalizer.dart';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

class AdminStudentDetailsPage extends StatefulWidget {
  const AdminStudentDetailsPage({required this.student, super.key});
  final Map<String, dynamic> student;
  @override
  State<AdminStudentDetailsPage> createState() {
    return _AdminStudentDetailsPageState();
  }
}

class _AdminStudentDetailsPageState extends State<AdminStudentDetailsPage>
    with SingleTickerProviderStateMixin, WidgetsBindingObserver {
  static const Color _primary = AtlasColors.primary;

  static const Color _focusBlue = AtlasColors.lightBlue;
  static const Color _green = AtlasColors.green;
  static const Color _red = AtlasColors.red;
  static const Color _yellow = AtlasColors.yellow;
  static const Color _orange = AtlasColors.amber;
  static const Color _purple = AtlasColors.purple;
  static const Color _excusedBlue = AtlasColors.blue;
  static const List<String> _attendanceStatuses = <String>[
    'all',
    'absent',
    'present',
    'inOnly',
    'outOnly',
    'excused',
  ];
  final FirebaseFirestore _firestore = FirebaseFirestore.instance;

  late final TabController _tabController;
  String _attendanceSearch = '';
  Timer? _searchDebounce;
  int _historyEpoch = 0;
  AtlasStudentHistory? _attendanceHistory;
  AtlasStudentHistory get _history {
    final id = _studentId.trim().toUpperCase();
    if (_attendanceHistory?.studentId != id) {
      _attendanceHistory = AtlasStudentHistory(
        studentId: id,
        pageSize: _attendancePageSize,
      );
    }
    return _attendanceHistory!;
  }

  final Map<String, int> _attendancePages = {};
  static const int _attendancePageSize = 10;
  final Map<String, List<_EventAttendanceRecord>> _recordsByStatus =
      <String, List<_EventAttendanceRecord>>{
        for (final status in _attendanceStatuses)
          status: <_EventAttendanceRecord>[],
      };
  final Set<String> _expandedAttendanceRecords = {};
  final Set<String> _loadedStatuses = <String>{};
  final Set<String> _loadingStatuses = <String>{};
  final Map<String, String> _statusErrors = <String, String>{};

  bool _isLoading = true;
  bool _isUpdating = false;
  bool _isDeleting = false;
  DialogRoute<void>? _processingRoute;
  NavigatorState? _processingNavigator;
  final Map<String, String> _attendanceAuditOperations = {};
  String? _errorMessage;
  String? _updatingRecordKey;
  StreamSubscription<DocumentSnapshot<Map<String, dynamic>>>? _studentChanges;
  Map<String, dynamic>? _pendingStudentEdits;
  late Map<String, dynamic> _studentData;
  Map<String, dynamic> get _student => _studentData;
  String get _studentUid {
    final recordId = _student['_documentId']?.toString().trim() ?? '';
    if (recordId.isNotEmpty) {
      return recordId;
    }
    final uid = _student['uid']?.toString().trim() ?? '';
    if (uid.isNotEmpty) {
      return uid;
    }
    return _student['_documentId']?.toString().trim() ?? '';
  }

  String get _studentId {
    final studentId = _student['studentId']?.toString().trim() ?? '';
    if (studentId.isNotEmpty) {
      return studentId;
    }
    return _student['student_id']?.toString().trim() ?? 'Not available';
  }

  String get _fullName {
    final firstName = _readStudentValue('firstName', fallback: '');
    final middleName = _readStudentValue('middleName', fallback: '');
    final lastName = _readStudentValue('lastName', fallback: '');
    final name = <String>[
      firstName,
      middleName,
      lastName,
    ].where((part) => part.isNotEmpty).join(' ');
    return name.isEmpty ? 'Unnamed Student' : name;
  }

  String get _initials {
    final parts = _fullName
        .split(RegExp(r'\s+'))
        .where((part) => part.isNotEmpty)
        .toList();
    if (parts.isEmpty) {
      return '?';
    }
    var initials = parts.first.substring(0, 1).toUpperCase();
    if (parts.length > 1) {
      initials += parts.last.substring(0, 1).toUpperCase();
    }
    return initials;
  }

  String get _yearLabel {
    final value = _student['yearLevel'];
    final year = value is num
        ? value.toInt()
        : int.tryParse(value?.toString() ?? '');
    switch (year) {
      case 1:
        return '1st Year';
      case 2:
        return '2nd Year';
      case 3:
        return '3rd Year';
      case 4:
        return '4th Year';
      default:
        return year == null ? 'Unknown year' : 'Year $year';
    }
  }

  Future<bool?> _showCenteredConfirmation({
    required String title,
    required String message,
    required IconData icon,
    required Color color,
    required String confirmLabel,
  }) => showDialog<bool>(
    context: context,
    barrierDismissible: false,
    barrierColor: Colors.black.withValues(alpha: .32),
    builder: (dialogContext) => _AtlasMessageDialog(
      icon: icon,
      color: color,
      title: title,
      message: message,
      primaryColor: color,
      secondaryLabel: 'CANCEL',
      primaryLabel: confirmLabel,
      onSecondary: () => Navigator.pop(dialogContext, false),
      onPrimary: () => Navigator.pop(dialogContext, true),
    ),
  );
  Future<void> _deleteStudent() async {
    return AtlasOperation.run(() async {
      final atlasAttempt = AtlasOperation.current;

      if (_isUpdating || _isDeleting) {
        return;
      }
      setState(() => _isDeleting = true);
      try {
        final confirmed = await showDialog<bool>(
          context: context,
          barrierDismissible: false,
          barrierColor: Colors.black.withValues(alpha: .32),
          builder: (_) =>
              _TypedStudentDeleteDialog(eventName: '$_fullName ($_studentId)'),
        );
        atlasAttempt?.check();
        if (confirmed != true || !mounted) {
          return;
        }
        _startProcessing(
          'Saving the student in Trash, disabling sign-in, and updating event summaries.',
        );
        await _verifyAdministrator();
        atlasAttempt?.check();
        await AtlasStudentDeletionService(firestore: _firestore).deleteStudent(
          uid: _studentUid,
          studentId: _studentId,
          deletionAuditId: _student['deletionAuditId']?.toString(),
        );
        atlasAttempt?.check();
        _stopProcessing();
        if (!mounted) {
          return;
        }
        await _showSuccess(
          'The student was moved to Trash and sign-in was disabled. A super admin can restore the account and its data.',
        );
        atlasAttempt?.check();
        if (mounted) {
          Navigator.of(context).pop(true);
        }
      } catch (error) {
        _stopProcessing();
        if (!mounted) {
          return;
        }
        try {
          await _reloadStudentProfile();
          atlasAttempt?.check();
        } catch (_) {
          /* Keep the original error. */
        }
        if (!mounted) {
          return;
        }
        await _showUpdateError(
          error is FirebaseFunctionsException
              ? error.message ?? 'The server could not delete this student.'
              : error is StateError
              ? error.message.toString()
              : error is FirebaseException
              ? error.message ?? 'Data cleanup failed. Retry to finish cleanup.'
              : 'The student could not be deleted. Retry to finish cleanup.',
        );
        atlasAttempt?.check();
      } finally {
        _stopProcessing();
        if (mounted) {
          setState(() => _isDeleting = false);
        }
      }
    });
  }

  void _openEventDetails(_EventAttendanceRecord record) {
    if (_isUpdating) {
      return;
    }
    Navigator.of(context).push(
      MaterialPageRoute<void>(
        builder: (_) => AdminEventDetailsPage(
          event: <String, dynamic>{
            ...record.eventData,
            '_documentId': record.eventDocumentId,
          },
        ),
      ),
    );
  }

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    unawaited(_hidePhoneNavigationBar());
    _studentData = Map<String, dynamic>.from(widget.student);
    final uid = _studentUid;
    if (uid.isNotEmpty) {
      _studentChanges =
          AtlasStudentRecords.snapshots(
            _firestore,
            uid,
            includeMetadataChanges: true,
          ).listen(
            (snapshot) {
              if (!mounted || snapshot.metadata.isFromCache) {
                return;
              }
              setState(() {
                if (snapshot.exists) {
                  _applyLatestStudent({
                    ...?snapshot.data(),
                    '_documentId': snapshot.id,
                  });
                } else {
                  _errorMessage = 'This student is no longer available. The account may have been moved to trash.';
                }
              });
            },
            onError: (Object error) {
              if (mounted) {
                setState(
                  () => _errorMessage = 'The student details could not be refreshed. Check your connection or permissions.',
                );
              }
            },
          );
    }
    _tabController = TabController(length: 6, initialIndex: 1, vsync: this)
      ..addListener(_handleAttendanceTabChanged);
    _loadAttendance();
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    _navigationRestoreTimer?.cancel();
    _searchDebounce?.cancel();
    unawaited(_studentChanges?.cancel());
    _tabController.removeListener(_handleAttendanceTabChanged);
    _tabController.dispose();
    super.dispose();
  }

  Timer? _navigationRestoreTimer;
  bool _appResumed = true;
  Future<void> _hidePhoneNavigationBar() async {
    return AtlasOperation.run(() async {
      final atlasAttempt = AtlasOperation.current;

      if (!mounted || !_appResumed) {
        return;
      }
      await SystemChrome.setEnabledSystemUIMode(SystemUiMode.edgeToEdge);
      atlasAttempt?.check();
    });
  }

  void _scheduleNavigationRestore() {
    _navigationRestoreTimer?.cancel();
    _navigationRestoreTimer = Timer(const Duration(milliseconds: 1300), () {
      if (mounted &&
          _appResumed &&
          MediaQuery.viewInsetsOf(context).bottom == 0) {
        unawaited(_hidePhoneNavigationBar());
      }
    });
  }

  @override
  void didChangeMetrics() {
    _scheduleNavigationRestore();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    _appResumed = state == AppLifecycleState.resumed;
    if (_appResumed) {
      unawaited(_hidePhoneNavigationBar());
      _scheduleNavigationRestore();
    }
  }

  void _handleAttendanceTabChanged() {
    if (_tabController.indexIsChanging) {
      return;
    }
    if (mounted) {
      setState(() {});
    }
    final status = _attendanceStatuses[_tabController.index];
    _loadStatus(status);
  }

  String _readStudentValue(String field, {String fallback = 'Not available'}) {
    final value = _student[field];
    if (value == null) {
      return fallback;
    }
    final text = value.toString().trim();
    return text.isEmpty ? fallback : text;
  }

  num _readStudentNumber(String field) {
    final value = _student[field];
    if (value is num) {
      return value;
    }
    return num.tryParse(value?.toString() ?? '') ?? 0;
  }

  Future<void> _verifyAdministrator() async {
    return AtlasOperation.run(() async {
      final atlasAttempt = AtlasOperation.current;

      final uid = FirebaseAuth.instance.currentUser?.uid;
      if (uid == null) {
        throw const _StatusUpdateException(
          'Your administrator session has expired. Log in again.',
        );
      }
      final snapshot = await AtlasOperation.wait(
        _firestore.collection('users').doc(uid).get(),
        atlasAttempt,
      );
      atlasAttempt?.check();
      final data = snapshot.data();
      final role = data?['role']?.toString();
      if (!snapshot.exists ||
          data?['isActive'] != true ||
          (role != 'admin' && role != 'superAdmin')) {
        throw const _StatusUpdateException(
          'Only an active admin or superAdmin can edit student information.',
        );
      }
    });
  }

  void _applyLatestStudent(Map<String, dynamic> incoming) {
    final currentTime = _studentData['updatedAt'];
    final incomingTime = incoming['updatedAt'];
    if (currentTime is Timestamp &&
        incomingTime is Timestamp &&
        currentTime.compareTo(incomingTime) > 0) {
      return;
    }
    _studentData = incoming;
  }

  Future<void> _readFreshStudent() async {
    final uid = _studentUid;
    if (uid.isEmpty) {
      throw StateError('The student UID is missing. Refresh and try again.');
    }
    final snapshot = await (await AtlasStudentRecords.reference(
      _firestore,
      uid,
    )).get(const GetOptions(source: Source.server));
    if (!snapshot.exists) {
      throw StateError(
        'This student is no longer available. The account may have been moved to trash.',
      );
    }
    if (mounted) {
      setState(
        () => _applyLatestStudent({
          ...?snapshot.data(),
          '_documentId': snapshot.id,
        }),
      );
    }
  }

  Future<void> _editStudentDetails() async {
    return AtlasOperation.run(() async {
      final atlasAttempt = AtlasOperation.current;

      if (_isUpdating || _isDeleting) {
        return;
      }
      try {
        await AtlasMaintenanceStatus.checkBeforeWrite(includesAudit: true);
        await _readFreshStudent();
        if (_student['accountStatus'] == 'deleting') {
          throw StateError(
            'This student is being moved to trash. Please try again after it finishes.',
          );
        }
      } catch (error) {
        if (mounted) {
          await _showUpdateError(
            error is StateError ? error.message.toString() : error.toString(),
          );
        }
        return;
      }
      if (!mounted) {
        return;
      }
      final editBase = Map<String, dynamic>.from(_student);
      final updates = await showDialog<Map<String, dynamic>>(
        context: context,
        barrierDismissible: false,
        barrierColor: Colors.black.withValues(alpha: .32),
        builder: (_) => _StudentEditDialog(
          student: {..._student, ...?_pendingStudentEdits},
          studentId: _studentId,
          yearLevel:
              int.tryParse(
                (_pendingStudentEdits?['yearLevel'] ?? _student['yearLevel'])
                        ?.toString() ??
                    '',
              ) ??
              1,
        ),
      );
      atlasAttempt?.check();
      if (updates == null || !mounted) {
        return;
      }
      final confirmed = await _showCenteredConfirmation(
        title: 'Save student changes?',
        message: 'Save the updated details for $_fullName?',
        icon: AtlasIcons.help_outline_rounded,
        color: _primary,
        confirmLabel: 'SAVE',
      );
      atlasAttempt?.check();
      if (confirmed != true || !mounted) {
        return;
      }
      setState(() => _isUpdating = true);
      _startProcessing('ATLAS is updating the student profile.');
      try {
        await AtlasMaintenanceStatus.checkBeforeWrite(includesAudit: true);
        await _verifyAdministrator();
        atlasAttempt?.check();
        final uid = _studentUid;
        final studentId = editBase['studentId'].toString().trim().toUpperCase();
        final actor = FirebaseAuth.instance.currentUser!.uid;
        if (uid.isEmpty) {
          throw const _StatusUpdateException(
            'The student UID is missing. Refresh and try again.',
          );
        }
        final fields = <String, dynamic>{
          'firstName': updates['firstName'],
          'middleName': updates['middleName'] ?? '',
          'lastName': updates['lastName'],
          'section': updates['section'],
          'yearLevel': updates['yearLevel'],
        };
        final ref = (await AtlasStudentRecords.reference(_firestore, uid));
        final accountUid = _student['uid']?.toString() ?? '';
        final userRef = _firestore
            .collection('users')
            .doc(accountUid.isEmpty ? uid : accountUid);
        final eligibleRef = _firestore
            .collection('eligible_students')
            .doc(studentId);
        final auditActor = await AtlasAudit.actor(_firestore, actor);
        atlasAttempt?.check();
        final auditRef = _firestore.collection('audit_logs').doc();
        atlasAttempt?.check();
        await _firestore.runTransaction((tx) async {
          final profile = await AtlasOperation.wait(tx.get(ref), atlasAttempt);
          atlasAttempt?.check();
          final user = await AtlasOperation.wait(tx.get(userRef), atlasAttempt);
          atlasAttempt?.check();
          final eligible = await AtlasOperation.wait(
            tx.get(eligibleRef),
            atlasAttempt,
          );
          atlasAttempt?.check();
          final before = profile.data();
          if (!profile.exists || before == null) {
            throw const _StatusUpdateException(
              'The student profile or account record is missing. Refresh and try again.',
            );
          }
          if (before['accountStatus'] == 'deleting') {
            throw const _StatusUpdateException(
              'This student is being moved to trash. Please try again after it finishes.',
            );
          }
          if (accountUid.isNotEmpty && user.data()?['role'] != 'student') {
            throw const _StatusUpdateException(
              'This account is not a student account.',
            );
          }
          if (before['studentId']?.toString().trim().toUpperCase() !=
                  studentId ||
              fields.keys.any((key) => before[key] != editBase[key])) {
            throw const _StatusUpdateException(
              'The student details changed while you were editing. Your entries are saved; reopen Edit to review and retry.',
            );
          }
          final claimedBy = eligible.data()?['claimedBy'];
          if (claimedBy != null && claimedBy != accountUid) {
            throw const _StatusUpdateException(
              'The eligible profile belongs to another account.',
            );
          }
          final changed = fields.keys
              .where((key) => (before[key] ?? '') != (fields[key] ?? ''))
              .toList();
          if (changed.isEmpty) {
            return;
          }
          final now = FieldValue.serverTimestamp();
          atlasAttempt?.check();
          tx.update(ref, {...fields, 'updatedAt': now});
          atlasAttempt?.check();
          if (accountUid.isNotEmpty) {
            tx.update(userRef, {
              'displayName': [
                fields['firstName'],
                fields['middleName'],
                fields['lastName'],
              ].whereType<String>().where((part) => part.isNotEmpty).join(' '),
              'updatedAt': now,
            });
          }
          if (eligible.exists) {
            atlasAttempt?.check();
            tx.update(eligibleRef, {...fields, 'updatedAt': now});
          }
          atlasAttempt?.check();
          tx.set(auditRef, {
            ...auditActor,
            'action': AtlasAudit.changes(
              'Student ${AtlasAudit.name(before, fallback: studentId)} ($studentId)',
              before,
              fields,
            ),
            'actionType': 'studentEdited',
            'targetUid': uid,
            'studentId': studentId,
            'performedBy': actor,
            'before': {for (final key in changed) key: before[key]},
            'after': fields,
            'createdAt': now,
          });
        });
        atlasAttempt?.check();
        if (!mounted) {
          return;
        }
        _pendingStudentEdits = null;
        try {
          await _readFreshStudent();
        } catch (_) {
          /* The live listener will refresh the committed save. */
        }
        _stopProcessing();
        await _showSuccess('Student details were updated successfully.');
        atlasAttempt?.check();
      } on _StatusUpdateException catch (error) {
        _pendingStudentEdits = Map<String, dynamic>.from(updates);
        try {
          await _readFreshStudent();
        } catch (_) {
          /* Preserve the original error and draft. */
        }
        _stopProcessing();
        if (mounted) {
          await _showUpdateError(error.message);
          atlasAttempt?.check();
        }
      } on FirebaseException catch (error) {
        _pendingStudentEdits = Map<String, dynamic>.from(updates);
        try {
          await _readFreshStudent();
        } catch (_) {
          /* Preserve the original error and draft. */
        }
        _stopProcessing();
        if (mounted) {
          await _showUpdateError(
            error.message ?? 'The student could not be updated.',
          );
          atlasAttempt?.check();
        }
      } catch (error) {
        _pendingStudentEdits = Map<String, dynamic>.from(updates);
        try {
          await _readFreshStudent();
        } catch (_) {
          /* Preserve the original error and draft. */
        }
        _stopProcessing();
        if (mounted) {
          await _showUpdateError(
            error is StateError
                ? error.message.toString()
                : 'Unable to update the student: $error',
          );
          atlasAttempt?.check();
        }
      } finally {
        _stopProcessing();
        if (mounted) {
          setState(() => _isUpdating = false);
        }
      }
    });
  }

  Future<void> _loadAttendance() async {
    return AtlasOperation.run(() async {
      final atlasAttempt = AtlasOperation.current;

      final normalizedStudentId = _studentId.trim().toUpperCase();
      if (normalizedStudentId.isEmpty ||
          normalizedStudentId == 'NOT AVAILABLE') {
        setState(() {
          _isLoading = false;
          _errorMessage = 'This student does not have a valid Student ID.';
        });
        return;
      }
      if (_tabController.index != 1) {
        _tabController.index = 1;
      }
      setState(() {
        _isLoading = true;
        _errorMessage = null;
        _historyEpoch++;
        _history.invalidate();
        _attendancePages.clear();
        _loadedStatuses.clear();
        _loadingStatuses.clear();
        _statusErrors.clear();
        for (final status in _attendanceStatuses) {
          _recordsByStatus[status] = <_EventAttendanceRecord>[];
        }
      });
      try {
        final studentFuture = _studentUid.isEmpty
            ? Future<DocumentSnapshot<Map<String, dynamic>>?>.value(null)
            : (await AtlasStudentRecords.reference(
                _firestore,
                _studentUid,
              )).get(const GetOptions(source: Source.server));
        final absentFuture = _queryAttendanceStatus('absent');
        final results = await Future.wait<dynamic>(<Future<dynamic>>[
          studentFuture,
          absentFuture,
        ]);
        atlasAttempt?.check();
        final studentSnapshot =
            results[0] as DocumentSnapshot<Map<String, dynamic>>?;
        final absentRecords = results[1] as List<_EventAttendanceRecord>;
        if (!mounted) {
          return;
        }
        atlasAttempt?.check();
        setState(() {
          final latestStudent = studentSnapshot?.data();
          if (latestStudent != null && studentSnapshot != null) {
            _applyLatestStudent({
              ...latestStudent,
              '_documentId': studentSnapshot.id,
            });
          }
          _recordsByStatus['absent'] = absentRecords;
          atlasAttempt?.check();
          _loadedStatuses.add('absent');
          _isLoading = false;
        });
      } on FirebaseException catch (error) {
        if (!mounted) {
          return;
        }
        setState(() {
          _isLoading = false;
          _errorMessage =
              error.message ??
              'Firestore could not load the attendance records.';
        });
      } catch (error) {
        if (!mounted) {
          return;
        }
        setState(() {
          _isLoading = false;
          _errorMessage = 'Unable to load attendance: $error';
        });
      }
    });
  }

  Future<List<_EventAttendanceRecord>> _queryAttendanceStatus(
    String status,
  ) async {
    final atlasAttempt = AtlasOperation.current;

    final rows = await AtlasOperation.wait(
      _history.load(
        status: status,
        page: _attendancePages[status] ?? 0,
        searching: _attendanceSearch.isNotEmpty,
      ),
      atlasAttempt,
    );
    atlasAttempt?.check();
    return rows
        .map(
          (row) => _EventAttendanceRecord(
            eventDocumentId: row.eventId,
            attendanceDocumentId: row.attendanceId,
            eventData: row.event,
            attendanceData: row.attendance,
          ),
        )
        .toList();
  }

  Future<void> _loadStatus(String status, {bool force = false}) async {
    return AtlasOperation.run(() async {
      final atlasAttempt = AtlasOperation.current;

      if (_isLoading ||
          !_attendanceStatuses.contains(status) ||
          _loadingStatuses.contains(status) ||
          (!force && _loadedStatuses.contains(status))) {
        return;
      }
      if (mounted) {
        atlasAttempt?.check();
        setState(() {
          atlasAttempt?.check();
          _loadingStatuses.add(status);
          _statusErrors.remove(status);
        });
      }
      final epoch = _historyEpoch;
      try {
        final records = await _queryAttendanceStatus(status);
        atlasAttempt?.check();
        if (!mounted) {
          return;
        }
        atlasAttempt?.check();
        if (epoch != _historyEpoch) {
          _loadingStatuses.remove(status);
          unawaited(_loadStatus(status, force: true));
          return;
        }
        setState(() {
          _recordsByStatus[status] = records;
          atlasAttempt?.check();
          _loadedStatuses.add(status);
          _loadingStatuses.remove(status);
        });
      } on FirebaseException catch (error) {
        if (!mounted) {
          return;
        }
        if (epoch != _historyEpoch) {
          _loadingStatuses.remove(status);
          unawaited(_loadStatus(status, force: true));
          return;
        }
        setState(() {
          _loadingStatuses.remove(status);
          _statusErrors[status] = error.code == 'failed-precondition'
              ? 'A Firestore index is required for this attendance tab.'
              : error.message ?? 'Unable to load this attendance tab.';
        });
      } catch (error) {
        if (!mounted) {
          return;
        }
        if (epoch != _historyEpoch) {
          _loadingStatuses.remove(status);
          unawaited(_loadStatus(status, force: true));
          return;
        }
        setState(() {
          _loadingStatuses.remove(status);
          _statusErrors[status] = 'Unable to load this tab: $error';
        });
      }
    });
  }

  Future<void> _reloadStudentProfile() async {
    return AtlasOperation.run(() async {
      final atlasAttempt = AtlasOperation.current;

      if (_studentUid.isEmpty) {
        return;
      }
      final snapshot = await AtlasOperation.wait(
        (await AtlasStudentRecords.reference(_firestore, _studentUid)).get(),
        atlasAttempt,
      );
      atlasAttempt?.check();
      if (!mounted || !snapshot.exists) {
        return;
      }
      setState(() {
        _studentData = <String, dynamic>{
          ...?snapshot.data(),
          '_documentId': snapshot.id,
        };
      });
    });
  }

  Future<void> _requestStatusChange(
    _EventAttendanceRecord record,
    String newStatus,
  ) async {
    return AtlasOperation.run(() async {
      final atlasAttempt = AtlasOperation.current;

      if (_isUpdating || record.normalizedStatus == newStatus) {
        return;
      }
      final confirmed = await _showCenteredConfirmation(
        title: 'Change attendance status?',
        message:
            'Change $_fullName from '
            '${_statusLabel(record.normalizedStatus)} to '
            '${_statusLabel(newStatus)} for ${record.eventName}?',
        icon: AtlasIcons.fact_check_outlined,
        color: _statusColor(newStatus),
        confirmLabel: 'CONFIRM',
      );
      atlasAttempt?.check();
      if (confirmed != true || !mounted) {
        return;
      }
      await _updateAttendanceStatus(record, newStatus);
      atlasAttempt?.check();
    });
  }

  Future<void> _updateAttendanceStatus(
    _EventAttendanceRecord record,
    String newStatus,
  ) async {
    return AtlasOperation.run(() async {
      final atlasAttempt = AtlasOperation.current;

      final recordKey =
          '${record.eventDocumentId}/${record.attendanceDocumentId}';
      setState(() {
        _isUpdating = true;
        _updatingRecordKey = recordKey;
      });
      _startProcessing('ATLAS is updating the attendance record.');
      try {
        await _verifyAdministrator();
        atlasAttempt?.check();
        final operationKey = '$recordKey:$newStatus';
        final operationId = _attendanceAuditOperations.putIfAbsent(
          operationKey,
          () => _firestore.collection('audit_logs').doc().id,
        );
        await AtlasEventFinalizer(firestore: _firestore).updateAttendanceStatus(
          eventId: record.eventDocumentId,
          studentId: _studentId.trim().toUpperCase(),
          attendanceStatus: newStatus,
          studentUid: _studentUid,
          auditOperationId: operationId,
        );
        atlasAttempt?.check();
        _attendanceAuditOperations.remove(operationKey);
        if (!mounted) {
          return;
        }
        final previousStatus = record.normalizedStatus;
        _history.invalidate();
        _historyEpoch++;
        setState(() {
          _loadedStatuses.clear();
          _attendancePages.clear();
          _recordsByStatus[previousStatus]?.removeWhere((item) {
            return item.eventDocumentId == record.eventDocumentId &&
                item.attendanceDocumentId == record.attendanceDocumentId;
          });
          _loadedStatuses.remove('all');
          _loadedStatuses.remove(previousStatus);
          _loadedStatuses.remove(newStatus);
          _isUpdating = false;
          _updatingRecordKey = null;
        });
        if (mounted) {
          final visibleStatus = _attendanceStatuses[_tabController.index];
          await Future.wait<void>(<Future<void>>[
            _loadStatus(visibleStatus, force: true),
            _reloadStudentProfile(),
          ]);
          atlasAttempt?.check();
        }
        if (!mounted) {
          return;
        }
        _stopProcessing();
        await _showSuccess('Attendance changed to ${_statusLabel(newStatus)}.');
        atlasAttempt?.check();
      } on _StatusUpdateException catch (error) {
        _showUpdateError(error.message);
      } on FirebaseException catch (error) {
        _showUpdateError(
          error.message ?? 'Firestore rejected the attendance update.',
        );
      } catch (error) {
        _showUpdateError('Unable to update attendance: $error');
      }
    });
  }

  Future<void> _showUpdateError(String message) {
    _stopProcessing();
    if (!mounted) {
      return Future<void>.value();
    }
    setState(() {
      _isUpdating = false;
      _updatingRecordKey = null;
    });
    return _message(
      title: 'Something went wrong',
      message: message,
      icon: AtlasIcons.error_outline_rounded,
      color: _red,
    );
  }

  Future<void> _showSuccess(String message) => _message(
    title: 'Success',
    message: message,
    icon: AtlasIcons.check_circle_outline_rounded,
    color: _green,
  );
  String _normalizeStatus(String? value) {
    final status = value
        ?.trim()
        .toLowerCase()
        .replaceAll(' ', '')
        .replaceAll('_', '')
        .replaceAll('-', '');
    switch (status) {
      case 'present':
      case 'complete':
      case 'completed':
        return 'present';
      case 'absent':
        return 'absent';
      case 'excused':
        return 'excused';
      case 'presentin':
      case 'inonly':
      case 'signinonly':
      case 'incompletein':
        return 'inOnly';
      case 'presentout':
      case 'outonly':
      case 'signoutonly':
      case 'incompleteout':
        return 'outOnly';
      default:
        return 'absent';
    }
  }

  String _statusLabel(String status) {
    switch (_normalizeStatus(status)) {
      case 'present':
        return 'Present';
      case 'absent':
        return 'Absent';
      case 'inOnly':
        return 'In Only';
      case 'outOnly':
        return 'Out Only';
      case 'excused':
        return 'Excused';
      default:
        return 'Unknown';
    }
  }

  Color _statusColor(String status) {
    switch (_normalizeStatus(status)) {
      case 'present':
        return AtlasColors.green;
      case 'absent':
        return AtlasColors.red;
      case 'inOnly':
        return AtlasColors.purple;
      case 'outOnly':
        return _excusedBlue;
      case 'excused':
        return AtlasColors.yellow;
      default:
        return _primary;
    }
  }

  List<_EventAttendanceRecord> _recordsForStatus(String status) {
    return _recordsByStatus[status] ?? <_EventAttendanceRecord>[];
  }

  @override
  Widget build(BuildContext context) {
    return AdminPageShell(
      title: 'STUDENT DETAILS',
      showBackButton: true,
      currentPage: AdminPrimaryPage.students,
      navigationEnabled: !(_isUpdating || _isDeleting),
      child: Stack(
        fit: StackFit.expand,
        children: [
          Positioned.fill(child: _buildPageContent()),
          if (_isUpdating && !_isDeleting)
            const Positioned.fill(
              child: AbsorbPointer(child: ColoredBox(color: Color(0x18000000))),
            ),
        ],
      ),
    );
  }

  Widget _buildPageContent() {
    return RefreshIndicator(
      color: _primary,
      onRefresh: _loadAttendance,
      child: CustomScrollView(
        physics: const AlwaysScrollableScrollPhysics(
          parent: ClampingScrollPhysics(),
        ),
        slivers: [
          SliverPadding(
            padding: const EdgeInsets.fromLTRB(14, 18, 14, 30),
            sliver: SliverList(
              delegate: SliverChildListDelegate([
                if (_isLoading)
                  ..._buildLoadingCards()
                else ...[
                  _buildStudentProfileCard(),
                  const SizedBox(height: 18),
                  _buildAttendanceSection(),
                ],
              ]),
            ),
          ),
        ],
      ),
    );
  }

  List<Widget> _buildLoadingCards() {
    return <Widget>[
      _loadingCard(
        height: 440,
        label: 'Loading student details and attendance records...',
      ),
    ];
  }

  Widget _loadingCard({required double height, required String label}) {
    return Container(
      width: double.infinity,
      height: height,
      alignment: Alignment.center,
      decoration: _mainCardDecoration(),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          const SizedBox(
            width: 27,
            height: 27,
            child: CircularProgressIndicator(color: _primary, strokeWidth: 2.5),
          ),
          const SizedBox(height: 12),
          Text(
            label,
            style: AtlasText.poppins(
              color: AtlasColors.muted,
              fontSize: 12,
              fontWeight: FontWeight.w500,
            ),
          ),
        ],
      ),
    );
  }

  Future<void> _message({
    required String title,
    required String message,
    required Color color,
    required IconData icon,
  }) {
    if (!mounted) {
      return Future<void>.value();
    }
    return showDialog<void>(
      context: context,
      barrierDismissible: false,
      barrierColor: Colors.black.withValues(alpha: .32),
      builder: (dialogContext) => _AtlasMessageDialog(
        icon: icon,
        color: color,
        title: title,
        message: message,
        primaryLabel: 'DONE',
        onPrimary: () => Navigator.pop(dialogContext),
      ),
    );
  }

  void _startProcessing(String message) {
    if (!mounted || _processingRoute != null) {
      return;
    }
    final navigator = Navigator.of(context, rootNavigator: true);
    final route = DialogRoute<void>(
      context: context,
      barrierDismissible: false,
      barrierColor: Colors.black.withValues(alpha: .32),
      builder: (_) => PopScope(
        canPop: false,
        child: _AtlasMessageDialog(
          icon: AtlasIcons.hourglass_top_rounded,
          color: _primary,
          title: 'Please wait',
          message: message,
          showProgress: true,
        ),
      ),
    );
    _processingNavigator = navigator;
    _processingRoute = route;
    navigator.push<void>(route);
  }

  void _stopProcessing() {
    final route = _processingRoute;
    final navigator = _processingNavigator;
    _processingRoute = null;
    _processingNavigator = null;
    if (route != null &&
        route.isActive &&
        navigator != null &&
        navigator.mounted) {
      navigator.removeRoute(route);
    }
  }

  String _exportStatus(Map<String, dynamic> record) {
    final stored = (record['attendanceStatus'] ?? record['status'] ?? '')
        .toString()
        .trim();
    final normalized = stored.toLowerCase().replaceAll(RegExp(r'[\s_-]'), '');
    switch (normalized) {
      case 'present':
      case 'complete':
      case 'completed':
        return 'Present';
      case 'absent':
        return 'Absent';
      case 'excused':
      case 'excuse':
        return 'Excused';
      case 'inonly':
      case 'timeinonly':
      case 'signinonly':
      case 'presentin':
      case 'incompletein':
        return 'In only';
      case 'outonly':
      case 'timeoutonly':
      case 'signoutonly':
      case 'presentout':
      case 'incompleteout':
        return 'Out only';
    }
    if (stored.isNotEmpty) {
      return stored;
    }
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
    return 'Not recorded';
  }

  String _exportDate(Object? value, {bool dateOnly = false}) {
    if (value == null || value.toString().trim().isEmpty) {
      return 'Not recorded';
    }
    final parsed = _EventAttendanceRecord._readDate(value);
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

  ButtonStyle _studentButtonStyle(Color color) => FilledButton.styleFrom(
    backgroundColor: color,
    foregroundColor: Colors.white,
    minimumSize: const Size.fromHeight(46),
    textStyle: AtlasText.outfit(fontSize: 10.5, fontWeight: FontWeight.w700),
    shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(12)),
  );
  Future<void> _downloadStudent() async {
    return AtlasOperation.run(() async {
      final atlasAttempt = AtlasOperation.current;

      if (_isUpdating || _isDeleting) {
        return;
      }
      setState(() => _isUpdating = true);
      try {
        final confirmed = await _showCenteredConfirmation(
          title: 'Download student record?',
          message:
              'Export $_fullName and all attendance records to one Excel file?',
          icon: AtlasIcons.help_outline_rounded,
          color: _primary,
          confirmLabel: 'DOWNLOAD',
        );
        atlasAttempt?.check();
        if (confirmed != true || !mounted) {
          return;
        }
        _startProcessing(
          'ATLAS is preparing the student details and attendance records.',
        );
        await Future<void>.delayed(Duration.zero);
        atlasAttempt?.check();
        await _verifyAdministrator();
        atlasAttempt?.check();
        final profile = await AtlasOperation.wait(
          (await AtlasStudentRecords.reference(
            _firestore,
            _studentUid,
          )).get(const GetOptions(source: Source.server)),
          atlasAttempt,
        );
        atlasAttempt?.check();
        if (!profile.exists) {
          throw StateError('The student no longer exists.');
        }
        final snapshots = await AtlasOperation.wait(
          Future.wait([
            _firestore
                .collectionGroup('attendance')
                .where('uid', isEqualTo: _studentUid)
                .get(const GetOptions(source: Source.server)),
            _firestore
                .collectionGroup('attendance')
                .where('studentUid', isEqualTo: _studentUid)
                .get(const GetOptions(source: Source.server)),
            _firestore
                .collectionGroup('attendance')
                .where('studentId', isEqualTo: _studentId.toUpperCase())
                .get(const GetOptions(source: Source.server)),
          ]),
          atlasAttempt,
        );
        atlasAttempt?.check();
        final documents =
            <String, QueryDocumentSnapshot<Map<String, dynamic>>>{};
        for (final snapshot in snapshots) {
          for (final document in snapshot.docs) {
            documents[document.reference.path] = document;
          }
        }
        final eventCache = <String, Map<String, dynamic>>{};
        final rows = <Map<String, dynamic>>[];
        for (final document in documents.values) {
          final attendance = document.data();
          final ref = document.reference.parent.parent;
          var event = <String, dynamic>{};
          if (ref != null) {
            if (!eventCache.containsKey(ref.path)) {
              eventCache[ref.path] =
                  (await AtlasOperation.wait(
                    ref.get(const GetOptions(source: Source.server)),
                    atlasAttempt,
                  )).data() ??
                  {};
              atlasAttempt?.check();
            }
            event = eventCache[ref.path]!;
          }
          final rawDate =
              event['date'] ??
              event['eventDate'] ??
              event['eventStartedAt'] ??
              attendance['date'];
          atlasAttempt?.check();
          rows.add({
            'eventCode': event['eventCode'] ?? '',
            'eventName':
                event['eventName'] ??
                event['name'] ??
                event['title'] ??
                attendance['eventName'] ??
                'Deleted event',
            'date': _exportDate(rawDate, dateOnly: true),
            '_sortDate': _EventAttendanceRecord._readDate(rawDate),
            'location':
                event['locationName'] ??
                event['location'] ??
                event['venue'] ??
                attendance['location'] ??
                '',
            'attendanceStatus': _exportStatus(attendance),
            'servicePoints': attendance['servicePoints'],
          });
        }
        rows.sort((a, b) {
          final ad = a['_sortDate'] as DateTime?;
          final bd = b['_sortDate'] as DateTime?;
          if (ad == null && bd != null) {
            return 1;
          }
          if (ad != null && bd == null) {
            return -1;
          }
          final dateComparison = ad == null ? 0 : ad.compareTo(bd!);
          return dateComparison != 0
              ? dateComparison
              : a['eventName'].toString().toLowerCase().compareTo(
                  b['eventName'].toString().toLowerCase(),
                );
        });
        final book = xlsx.Excel.createExcel();
        final sheetName = book.getDefaultSheet()!;
        book.rename(sheetName, 'Student record');
        _writeStudentSheet(book['Student record'], profile.data()!, rows);
        final encoded = book.encode();
        if (encoded == null) {
          throw StateError('The Excel file could not be generated.');
        }
        _stopProcessing();
        if (!mounted) {
          return;
        }
        final safeId = _studentId.replaceAll(
          RegExp(r'[<>:"/\\|?*\x00-\x1F]'),
          '_',
        );
        final saved = await FilePicker.saveFile(
          dialogTitle: 'Save ATLAS student workbook',
          fileName: 'ATLAS_Student_$safeId.xlsx',
          bytes: Uint8List.fromList(encoded),
          type: FileType.custom,
          allowedExtensions: ['xlsx'],
          mimeType: 'application/vnd.openxmlformats-officedocument.spreadsheetml.sheet',
        );
        atlasAttempt?.check();
        if (saved == null || !mounted) {
          return;
        }
        await _showSuccess(
          'Student details and ${rows.length} attendance records were saved successfully.',
        );
        atlasAttempt?.check();
      } catch (error) {
        _stopProcessing();
        if (mounted) {
          await _showUpdateError(
            error is StateError ? error.message.toString() : 'ATLAS could not export the student. Check your connection and attendance query indexes, then try again.',
          );
          atlasAttempt?.check();
        }
      } finally {
        _stopProcessing();
        if (mounted) {
          setState(() => _isUpdating = false);
        }
      }
    });
  }

  void _writeStudentSheet(
    xlsx.Sheet sheet,
    Map<String, dynamic> student,
    List<Map<String, dynamic>> rows,
  ) {
    final blue = xlsx.ExcelColor.fromHexString('#060E4D');
    final border = xlsx.Border(
      borderStyle: xlsx.BorderStyle.Thin,
      borderColorHex: xlsx.ExcelColor.fromHexString('#E2E8F0'),
    );
    xlsx.CellStyle style({
      bool heading = false,
      bool centered = false,
      bool bold = false,
      String fill = '#FFFFFF',
      int size = 12,
    }) => xlsx.CellStyle(
      fontFamily: 'Aptos',
      fontSize: size,
      bold: heading || bold,
      fontColorHex: heading ? xlsx.ExcelColor.white : blue,
      backgroundColorHex: heading ? blue : xlsx.ExcelColor.fromHexString(fill),
      horizontalAlign: heading || centered
          ? xlsx.HorizontalAlign.Center
          : xlsx.HorizontalAlign.Left,
      verticalAlign: xlsx.VerticalAlign.Center,
      textWrapping: xlsx.TextWrapping.WrapText,
      leftBorder: border,
      rightBorder: border,
      topBorder: border,
      bottomBorder: border,
    );
    void cell(
      int row,
      int col,
      xlsx.CellValue value,
      xlsx.CellStyle appearance,
    ) => sheet.updateCell(
      xlsx.CellIndex.indexByColumnRow(columnIndex: col, rowIndex: row),
      value,
      cellStyle: appearance,
    );
    void section(int row, String title) {
      sheet.merge(
        xlsx.CellIndex.indexByColumnRow(columnIndex: 0, rowIndex: row),
        xlsx.CellIndex.indexByColumnRow(columnIndex: 6, rowIndex: row),
      );
      cell(row, 0, xlsx.TextCellValue(title), style(heading: true, size: 14));
      sheet.setRowHeight(row, 32);
    }

    const widths = [20.0, 35.0, 26.0, 35.0, 23.0, 23.0, 30.0];
    for (int i = 0; i < widths.length; i++) {
      sheet.setColumnWidth(i, widths[i]);
    }
    sheet.setDefaultRowHeight(28);
    final name =
        [student['firstName'], student['middleName'], student['lastName']]
            .where((part) => part != null && part.toString().trim().isNotEmpty)
            .join(' ');
    section(0, (name.isEmpty ? _fullName : name).toUpperCase());
    section(2, 'STUDENT DETAILS');
    const fields = [
      'studentId',
      'firstName',
      'middleName',
      'lastName',
      'present',
      'inOnly',
      'outOnly',
      'absent',
      'excused',
      'servicingPoints',
      'yearLevel',
      'section',
    ];
    int row = 3;
    for (final field in fields) {
      cell(
        row,
        0,
        xlsx.TextCellValue(field),
        style(centered: true, bold: true, fill: '#EFF6FF'),
      );
      sheet.merge(
        xlsx.CellIndex.indexByColumnRow(columnIndex: 1, rowIndex: row),
        xlsx.CellIndex.indexByColumnRow(columnIndex: 6, rowIndex: row),
      );
      final raw = student[field];
      final numeric = [
        'present',
        'inOnly',
        'outOnly',
        'absent',
        'excused',
        'servicingPoints',
        'yearLevel',
      ].contains(field);
      final number = numeric
          ? (raw is num ? raw : num.tryParse(raw?.toString() ?? ''))
          : null;
      cell(
        row,
        1,
        number != null && number.isFinite
            ? xlsx.DoubleCellValue(number.toDouble())
            : xlsx.TextCellValue(raw?.toString() ?? ''),
        style(),
      );
      row++;
    }
    cell(
      row,
      0,
      xlsx.TextCellValue('Servicing time (1 point = 1 minute)'),
      style(),
    );
    cell(
      row++,
      1,
      xlsx.TextCellValue(
        AtlasServicePoints.duration(student['servicingPoints']),
      ),
      style(),
    );
    row++;
    section(row++, 'ATTENDANCE RECORD — ${rows.length} events');
    const fieldsOut = [
      'eventCode',
      'eventName',
      'date',
      'location',
      'attendanceStatus',
      'servicePoints',
      'servicingTime',
    ];
    const labels = [
      'Event ID',
      'eventName',
      'date',
      'location',
      'attendanceStatus',
      'Servicing points (servicePoints)',
      'Servicing time (1 point = 1 minute)',
    ];
    for (int col = 0; col < labels.length; col++) {
      cell(row, col, xlsx.TextCellValue(labels[col]), style(heading: true));
    }
    sheet.setRowHeight(row++, 40);
    if (row + rows.length > 1048576) {
      throw StateError('Too many attendance records for one Excel sheet.');
    }
    const colors = {
      'Present': '#DCFCE7',
      'Absent': '#FEE2E2',
      'Excused': '#FEF08A',
      'In only': '#E9D5FF',
      'Out only': '#DBEAFE',
    };
    for (int i = 0; i < rows.length; i++) {
      final fill = i.isEven ? '#FFFFFF' : '#F8FAFC';
      for (int col = 0; col < fieldsOut.length; col++) {
        final raw = col == 6
            ? AtlasServicePoints.duration(rows[i]['servicePoints'])
            : rows[i][fieldsOut[col]];
        final number = col == 5
            ? (raw is num ? raw : num.tryParse(raw?.toString() ?? ''))
            : null;
        cell(
          row,
          col,
          number != null && number.isFinite
              ? xlsx.DoubleCellValue(number.toDouble())
              : xlsx.TextCellValue(raw?.toString() ?? ''),
          style(fill: col == 4 ? colors[raw] ?? fill : fill, bold: col == 4),
        );
      }
      sheet.setRowHeight(row++, 42);
    }
    if (rows.isEmpty) {
      cell(row, 0, xlsx.TextCellValue('No attendance records.'), style());
    }
  }

  Widget _buildStudentProfileCard() {
    return Container(
      width: double.infinity,
      padding: const EdgeInsets.fromLTRB(19, 22, 19, 21),
      decoration: _mainCardDecoration(),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Column(
            crossAxisAlignment: CrossAxisAlignment.center,
            children: [
              Container(
                width: 72,
                height: 72,
                alignment: Alignment.center,
                decoration: BoxDecoration(
                  color: _primary,
                  boxShadow: [AtlasShadows.focus],
                  borderRadius: BorderRadius.circular(20),
                ),
                child: Text(
                  _initials,
                  style: AtlasText.outfit(
                    color: Colors.white,
                    fontSize: 23,
                    fontWeight: FontWeight.w800,
                  ),
                ),
              ),
              const SizedBox(height: 13),
              Text(
                _fullName,
                textAlign: TextAlign.center,
                style: AtlasText.outfit(
                  color: _primary,
                  fontSize: 23,
                  fontWeight: FontWeight.w700,
                ),
              ),
              const SizedBox(height: 4),
              Text(
                _studentId,
                style: AtlasText.poppins(
                  color: AtlasColors.muted,
                  fontSize: 10.5,
                  fontWeight: FontWeight.w500,
                ),
              ),
            ],
          ),
          Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              const SizedBox(height: 19),
              const Divider(height: 1, color: AtlasColors.border),
              const SizedBox(height: 9),
              _detailRow(
                label: 'First name',
                value: _readStudentValue('firstName'),
              ),
              _detailRow(
                label: 'Middle name',
                value: _readStudentValue(
                  'middleName',
                  fallback: 'Not provided',
                ),
              ),
              _detailRow(
                label: 'Last name',
                value: _readStudentValue('lastName'),
              ),
              _detailRow(label: 'Year level', value: _yearLabel),
              _detailRow(label: 'Section', value: _readStudentValue('section')),
              _detailRow(
                label: 'Account status',
                value: AtlasStudentRecords.registered(_student)
                    ? 'Registered'
                    : 'Unregistered',
              ),
              _detailRow(
                label: 'Face enrolled',
                value: _student['faceEnrolled'] == true ? 'Yes' : 'No',
              ),
              const SizedBox(height: 11),
            ],
          ),
          Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Row(
                children: [
                  Expanded(
                    child: _summaryCard(
                      label: 'Absent',
                      value: _readStudentNumber('absent'),
                      color: AtlasColors.red,
                    ),
                  ),
                  const SizedBox(width: 8),
                  Expanded(
                    child: _summaryCard(
                      label: 'Present',
                      value: _readStudentNumber('present'),
                      color: AtlasColors.green,
                    ),
                  ),
                  const SizedBox(width: 8),
                  Expanded(
                    child: _summaryCard(
                      label: 'In Only',
                      value: _readStudentNumber('inOnly'),
                      color: AtlasColors.purple,
                    ),
                  ),
                ],
              ),
              const SizedBox(height: 8),
              Row(
                children: [
                  Expanded(
                    child: _summaryCard(
                      label: 'Out Only',
                      value: _readStudentNumber('outOnly'),
                      color: AtlasColors.blue,
                    ),
                  ),
                  const SizedBox(width: 8),
                  Expanded(
                    child: _summaryCard(
                      label: 'Excused',
                      value: _readStudentNumber('excused'),
                      color: AtlasColors.yellow,
                    ),
                  ),
                  const SizedBox(width: 8),
                  Expanded(
                    child: Material(
                      color: Colors.transparent,
                      child: InkWell(
                        onTap: _isUpdating || _isDeleting
                            ? null
                            : _toggleClearance,
                        borderRadius: BorderRadius.circular(12),
                        child: _summaryCard(
                          label: 'Servicing Points',
                          value: _readStudentNumber('servicingPoints'),
                          color: _primary,
                          cleared: _student['cleared'] == true,
                        ),
                      ),
                    ),
                  ),
                ],
              ),
              const SizedBox(height: 16),
              SizedBox(
                width: double.infinity,
                child: AtlasActionShell(
                  child: FilledButton.icon(
                    onPressed: _isUpdating || _isDeleting
                        ? null
                        : _downloadStudent,
                    icon: const AtlasIcon(
                      AtlasIcons.download_rounded,
                      size: 18,
                    ),
                    label: const Text('DOWNLOAD'),
                    style: _studentButtonStyle(_primary),
                  ),
                ),
              ),
              const SizedBox(height: 10),
              Row(
                children: [
                  Expanded(
                    child: AtlasActionShell(
                      child: FilledButton.icon(
                        onPressed: _isUpdating || _isDeleting
                            ? null
                            : _deleteStudent,
                        icon: const AtlasIcon(
                          AtlasIcons.delete_outline_rounded,
                          size: 18,
                        ),
                        label: Text(
                          _student['accountStatus'] == 'deleting'
                              ? 'RESUME TRASH'
                              : 'MOVE TO TRASH',
                        ),
                        style: _studentButtonStyle(_red),
                      ),
                    ),
                  ),
                  const SizedBox(width: 10),
                  Expanded(
                    child: AtlasActionShell(
                      child: FilledButton.icon(
                        onPressed: _isUpdating || _isDeleting
                            ? null
                            : _editStudentDetails,
                        icon: const AtlasIcon(
                          AtlasIcons.edit_outlined,
                          size: 18,
                        ),
                        label: const Text('EDIT'),
                        style: _studentButtonStyle(_primary),
                      ),
                    ),
                  ),
                ],
              ),
            ],
          ),
        ],
      ),
    );
  }

  Widget _detailRow({required String label, required String value}) {
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 7),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          SizedBox(
            width: 125,
            child: Text(
              label,
              style: AtlasText.outfit(
                color: AtlasColors.muted,
                fontWeight: FontWeight.w700,
                fontSize: 12,
              ),
            ),
          ),
          Expanded(
            child: Text(
              value,
              textAlign: TextAlign.right,
              style: AtlasText.poppins(
                color: AtlasColors.text,
                fontSize: 12,
                fontWeight: FontWeight.w600,
              ),
            ),
          ),
        ],
      ),
    );
  }

  Future<void> _toggleClearance() async {
    if (_isUpdating || _isDeleting) {
      return;
    }
    final clear = _student['cleared'] != true;
    final yes = await showDialog<bool>(
      context: context,
      builder: (c) => AtlasFeedback(
        icon: AtlasIcons.help_outline_rounded,
        color: _primary,
        title: clear ? 'Clear student?' : 'Unclear student?',
        message: clear
            ? 'The student will be marked cleared. Their servicing points will be kept.'
            : 'Show their servicing points again?',
        primaryLabel: clear ? 'CLEAR STUDENT' : 'UNCLEAR STUDENT',
        secondaryLabel: 'CANCEL',
        onPrimary: () => Navigator.pop(c, true),
        onSecondary: () => Navigator.pop(c, false),
        onClose: () => Navigator.pop(c, false),
      ),
    );
    if (!mounted || yes != true) {
      return;
    }
    setState(() => _isUpdating = true);
    _startProcessing('Saving student status…');
    try {
      final actorUid = FirebaseAuth.instance.currentUser?.uid;
      if (actorUid == null) {
        throw StateError('Please sign in again.');
      }
      final actor = await AtlasAudit.actor(_firestore, actorUid);
      final ref = _firestore.collection('students').doc(_studentUid);
      final audit = _firestore.collection('audit_logs').doc();
      await _firestore.runTransaction((tx) async {
        final snap = await tx.get(ref);
        if (!snap.exists || snap.data()?['accountStatus'] == 'deleting') {
          throw StateError(
            'This student is unavailable. Refresh and try again.',
          );
        }
        if ((snap.data()?['cleared'] == true) == clear) {
          return;
        }
        tx.update(ref, {
          'cleared': clear ? true : FieldValue.delete(),
          'uncleared': clear ? FieldValue.delete() : true,
          'updatedAt': FieldValue.serverTimestamp(),
        });
        tx.set(audit, {
          ...actor,
          'performedBy': actorUid,
          'targetUid': _studentUid,
          'studentId': _studentId,
          'actionType': 'studentEdited',
          'action': clear ? 'Cleared student' : 'Uncleared student',
          'before': {'cleared': snap.data()?['cleared'] == true},
          'after': {'cleared': clear},
          'createdAt': FieldValue.serverTimestamp(),
        });
      });
      if (mounted) {
        setState(() {
          _studentData.remove(clear ? 'uncleared' : 'cleared');
          _studentData[clear ? 'cleared' : 'uncleared'] = true;
        });
      }
      _stopProcessing();
      if (mounted) {
        await _showSuccess(
          clear ? 'Student cleared.' : 'Student marked uncleared.',
        );
      }
    } catch (e) {
      _stopProcessing();
      if (mounted) {
        await _showUpdateError(AtlasUserMessage.error(e));
      }
    } finally {
      _stopProcessing();
      if (mounted) setState(() => _isUpdating = false);
    }
  }

  Widget _summaryCard({
    required String label,
    required num value,
    required Color color,
    bool cleared = false,
  }) {
    // Reserve the same duration area in all six cards, including when cleared.
    final servicingDuration = AtlasServicePoints.duration(
      _readStudentNumber('servicingPoints'),
    );
    return Container(
      constraints: const BoxConstraints(minHeight: 88),
      padding: const EdgeInsets.symmetric(horizontal: 4, vertical: 10),
      decoration: BoxDecoration(
        color: cleared ? AtlasColors.green : AtlasColors.fill(color),
        borderRadius: BorderRadius.circular(12),
      ),
      child: Stack(
        alignment: Alignment.center,
        children: [
          Visibility(
            visible: !cleared,
            maintainSize: true,
            maintainAnimation: true,
            maintainState: true,
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                Text(
                  AtlasServicePoints.number(value),
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: AtlasText.outfit(
                    color: color == _yellow ? AtlasColors.amber : color,
                    fontSize: 20,
                    fontWeight: FontWeight.w700,
                  ),
                ),
                const SizedBox(height: 2),
                Text(
                  label,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: AtlasText.poppins(
                    color: AtlasColors.muted,
                    fontSize: 10.5,
                  ),
                ),
                Visibility(
                  visible: label == 'Servicing Points',
                  maintainSize: true,
                  maintainAnimation: true,
                  maintainState: true,
                  child: Column(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      const SizedBox(height: 4),
                      Text(
                        servicingDuration,
                        textAlign: TextAlign.center,
                        style: AtlasText.poppins(
                          color: AtlasColors.muted,
                          fontSize: 10,
                        ),
                      ),
                    ],
                  ),
                ),
              ],
            ),
          ),
          if (cleared)
            Text(
              'CLEARED',
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: AtlasText.outfit(
                color: Colors.white,
                fontSize: 16,
                fontWeight: FontWeight.w700,
              ),
            ),
        ],
      ),
    );
  }

  Widget _attendanceSearchField() => Padding(
    padding: const EdgeInsets.only(bottom: 14),
    child: AtlasFieldShell(
      child: TextField(
        enabled: !_isLoading,
        decoration: const InputDecoration(
          hintText: 'Search event name, Event ID or status',
          prefixIcon: AtlasIcon(AtlasIcons.search_rounded),
          filled: true,
          fillColor: Colors.white,
        ),
        onChanged: (value) {
          _searchDebounce?.cancel();
          _searchDebounce = Timer(const Duration(milliseconds: 350), () {
            if (!mounted) {
              return;
            }
            setState(() {
              _attendanceSearch = value.trim().toLowerCase();
              _attendancePages.clear();
              _loadedStatuses.clear();
              _historyEpoch++;
            });
            unawaited(_loadStatus(_attendanceStatuses[_tabController.index]));
          });
        },
      ),
    ),
  );

  Widget _buildAttendanceSection() {
    return Container(
      width: double.infinity,
      padding: const EdgeInsets.fromLTRB(14, 18, 14, 18),
      decoration: _mainCardDecoration(),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(
            'ATTENDANCE RECORDS',
            style: AtlasText.outfit(
              color: _primary,
              fontSize: 18,
              fontWeight: FontWeight.w800,
              letterSpacing: 0.8,
            ),
          ),
          const SizedBox(height: 4),
          Text(
            'Review events and adjust the student attendance status.',
            style: AtlasText.poppins(
              color: AtlasColors.muted,
              fontSize: 11.5,
              height: 1.45,
            ),
          ),
          const SizedBox(height: 15),
          const Divider(height: 1, color: AtlasColors.border),
          const SizedBox(height: 15),
          _attendanceSearchField(),
          Container(
            height: 43,
            padding: const EdgeInsets.all(4),
            decoration: BoxDecoration(
              color: _focusBlue.withValues(alpha: 0.10),
              borderRadius: BorderRadius.circular(12),
            ),
            child: TabBar(
              controller: _tabController,
              isScrollable: true,
              tabAlignment: TabAlignment.start,
              dividerColor: Colors.transparent,
              indicatorSize: TabBarIndicatorSize.tab,
              indicator: BoxDecoration(
                color: Colors.white,
                borderRadius: BorderRadius.circular(8),
                boxShadow: [AtlasShadows.focus],
              ),
              labelColor: _primary,
              unselectedLabelColor: AtlasColors.muted,
              labelStyle: AtlasText.outfit(
                fontSize: 10.5,
                fontWeight: FontWeight.w700,
              ),
              unselectedLabelStyle: AtlasText.outfit(
                fontSize: 10.5,
                fontWeight: FontWeight.w700,
              ),
              tabs: const [
                Tab(text: 'ALL'),
                Tab(text: 'ABSENT'),
                Tab(text: 'PRESENT'),
                Tab(text: 'IN ONLY'),
                Tab(text: 'OUT ONLY'),
                Tab(text: 'EXCUSED'),
              ],
            ),
          ),
          const SizedBox(height: 15),
          if (_isLoading)
            _buildLoadingState()
          else if (_errorMessage != null)
            _buildErrorState()
          else
            _buildStatusTab(_attendanceStatuses[_tabController.index]),
        ],
      ),
    );
  }

  Widget _buildStatusTab(String status) {
    if (_loadingStatuses.contains(status) ||
        (!_loadedStatuses.contains(status) &&
            !_statusErrors.containsKey(status))) {
      return _buildLoadingState();
    }
    final error = _statusErrors[status];
    if (error != null) {
      return _buildStatusErrorState(status, error);
    }
    return _buildRecordList(status);
  }

  Widget _buildStatusErrorState(String status, String message) {
    return Center(
      child: Container(
        width: double.infinity,
        margin: const EdgeInsets.all(4),
        padding: const EdgeInsets.all(22),
        decoration: BoxDecoration(
          color: AtlasColors.redFill,
          borderRadius: BorderRadius.circular(12),
        ),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            const AtlasIcon(
              AtlasIcons.error_outline_rounded,
              color: _red,
              size: 35,
            ),
            const SizedBox(height: 10),
            Text(
              message,
              textAlign: TextAlign.center,
              style: AtlasText.poppins(color: _red, fontSize: 12),
            ),
            const SizedBox(height: 9),
            TextButton(
              onPressed: () => _loadStatus(status, force: true),
              child: const Text('TRY AGAIN'),
            ),
          ],
        ),
      ),
    );
  }

  Widget _buildRecordList(String status) {
    final matches = _recordsForStatus(status).where((record) {
      if (_attendanceSearch.isEmpty) {
        return true;
      }
      return '${record.eventName} ${record.eventData['eventCode'] ?? ''} ${record.normalizedStatus}'
              .toLowerCase()
              .contains(_attendanceSearch) ||
          record.normalizedStatus.toLowerCase().contains(
            _attendanceSearch.replaceAll(' ', ''),
          );
    }).toList();
    if (matches.isEmpty) {
      return _buildEmptyState(status);
    }
    final searching = _attendanceSearch.isNotEmpty;
    final total = searching ? matches.length : _history.total(status);
    final page = searching
        ? math.min(
            _attendancePages[status] ?? 0,
            (matches.length - 1) ~/ _attendancePageSize,
          )
        : _attendancePages[status] ?? 0;
    final records = searching
        ? matches
              .skip(page * _attendancePageSize)
              .take(_attendancePageSize)
              .toList()
        : matches;
    void changePage(int next) {
      setState(() => _attendancePages[status] = next);
      if (!searching) {
        unawaited(_loadStatus(status, force: true));
      }
    }

    return Column(
      children: [
        for (final record in records) ...[
          _buildEventCard(record),
          const SizedBox(height: 11),
        ],
        if (page > 0 || (page + 1) * _attendancePageSize < total)
          Row(
            children: [
              IconButton(
                tooltip: 'Previous 10 records',
                onPressed: page > 0 ? () => changePage(page - 1) : null,
                icon: const AtlasIcon(AtlasIcons.chevron_left_rounded),
              ),
              Expanded(
                child: Text(
                  'Page ${page + 1} · $total matching records',
                  textAlign: TextAlign.center,
                  style: AtlasText.poppins(fontSize: 11, color: _primary),
                ),
              ),
              IconButton(
                tooltip: 'Next 10 records',
                onPressed: (page + 1) * _attendancePageSize < total
                    ? () => changePage(page + 1)
                    : null,
                icon: const AtlasIcon(AtlasIcons.chevron_right_rounded),
              ),
            ],
          ),
      ],
    );
  }

  Widget _buildEventCard(_EventAttendanceRecord record) {
    final key = '${record.eventDocumentId}/${record.attendanceDocumentId}';
    final expanded = _expandedAttendanceRecords.contains(key);
    final updating = _updatingRecordKey == key;
    final color = _statusColor(record.normalizedStatus);
    return Container(
      decoration: BoxDecoration(
        borderRadius: BorderRadius.circular(16),
        boxShadow: [AtlasShadows.accent(color)],
      ),
      child: Material(
        surfaceTintColor: Colors.transparent,
        color: Colors.white,
        borderRadius: BorderRadius.circular(16),
        child: InkWell(
          borderRadius: BorderRadius.circular(16),
          onTap: _isUpdating || _isDeleting
              ? null
              : () => _openEventDetails(record),
          child: Padding(
            padding: const EdgeInsets.all(15),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Row(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Container(
                      width: 44,
                      height: 44,
                      alignment: Alignment.center,
                      decoration: BoxDecoration(
                        color: AtlasColors.fill(color),
                        borderRadius: BorderRadius.circular(12),
                      ),
                      child: AtlasIcon(
                        AtlasIcons.calendar_month_outlined,
                        color: color,
                        size: 23,
                      ),
                    ),
                    const SizedBox(width: 11),
                    Expanded(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Text(
                            record.eventName,
                            style: AtlasText.outfit(
                              color: _primary,
                              fontSize: 15,
                              fontWeight: FontWeight.w700,
                            ),
                          ),
                          const SizedBox(height: 4),
                          Text(
                            AtlasEventCodes.label(record.eventData),
                            style: AtlasText.poppins(
                              color: AtlasColors.muted,
                              fontSize: 11,
                            ),
                          ),
                        ],
                      ),
                    ),
                    const SizedBox(width: 6),
                    Column(
                      crossAxisAlignment: CrossAxisAlignment.end,
                      children: [
                        Container(
                          padding: const EdgeInsets.symmetric(
                            horizontal: 8,
                            vertical: 5,
                          ),
                          decoration: BoxDecoration(
                            color: AtlasColors.fill(color),
                            borderRadius: BorderRadius.circular(20),
                          ),
                          child: Text(
                            _statusLabel(record.normalizedStatus).toUpperCase(),
                            style: AtlasText.outfit(
                              color: AtlasColors.ink(color),
                              fontSize: 10,
                              fontWeight: FontWeight.w800,
                            ),
                          ),
                        ),
                        const SizedBox(height: 4),
                        Row(
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            IconButton(
                              tooltip: 'Change attendance status',
                              visualDensity: VisualDensity.compact,
                              onPressed: _isUpdating || _isDeleting
                                  ? null
                                  : () => _showStatusOptions(record),
                              icon: updating
                                  ? const SizedBox(
                                      width: 16,
                                      height: 16,
                                      child: CircularProgressIndicator(
                                        strokeWidth: 2,
                                      ),
                                    )
                                  : const AtlasIcon(
                                      AtlasIcons.edit_outlined,
                                      color: _primary,
                                      size: 19,
                                    ),
                            ),
                            IconButton(
                              tooltip: expanded
                                  ? 'Hide attendance details'
                                  : 'Show attendance details',
                              onPressed: () => setState(() {
                                if (expanded) {
                                  _expandedAttendanceRecords.remove(key);
                                } else {
                                  _expandedAttendanceRecords.add(key);
                                }
                              }),
                              icon: AtlasIcon(
                                expanded
                                    ? AtlasIcons.keyboard_arrow_up_rounded
                                    : AtlasIcons.keyboard_arrow_down_rounded,
                                color: _primary,
                              ),
                            ),
                          ],
                        ),
                      ],
                    ),
                  ],
                ),
                if (expanded) ...[
                  _attendanceValueTile(
                    icon: AtlasIcons.schedule_rounded,
                    iconColor: _primary,
                    label: 'DATE AND TIME',
                    value: '${record.dateLabel} · ${record.startTimeLabel}',
                  ),
                  const SizedBox(height: 12),
                  const Divider(height: 1, color: AtlasColors.border),
                  const SizedBox(height: 12),
                  Row(
                    children: [
                      Expanded(
                        child: _attendanceValueTile(
                          icon: AtlasIcons.login_rounded,
                          iconColor: _excusedBlue,
                          label: 'TIME IN',
                          value: record.timeInLabel,
                        ),
                      ),
                      const SizedBox(width: 9),
                      Expanded(
                        child: _attendanceValueTile(
                          icon: AtlasIcons.logout_rounded,
                          iconColor: _orange,
                          label: 'TIME OUT',
                          value: record.timeOutLabel,
                        ),
                      ),
                    ],
                  ),
                  const SizedBox(height: 9),
                  _attendanceValueTile(
                    icon: AtlasIcons.location_on_outlined,
                    iconColor: _purple,
                    label: 'EVENT LOCATION',
                    value: record.locationName,
                  ),
                ],
              ],
            ),
          ),
        ),
      ),
    );
  }

  Widget _attendanceValueTile({
    required IconData icon,
    required Color iconColor,
    required String label,
    required String value,
  }) {
    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 2, vertical: 5),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Container(
            width: 36,
            height: 36,
            alignment: Alignment.center,
            decoration: BoxDecoration(
              color: iconColor.withValues(alpha: 0.10),
              borderRadius: BorderRadius.circular(12),
            ),
            child: AtlasIcon(icon, color: iconColor, size: 19),
          ),
          const SizedBox(width: 10),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  label,
                  style: AtlasText.outfit(
                    color: AtlasColors.muted,
                    fontSize: 12,
                    fontWeight: FontWeight.w700,
                  ),
                ),
                const SizedBox(height: 3),
                Text(
                  value,
                  maxLines: 2,
                  overflow: TextOverflow.ellipsis,
                  style: AtlasText.poppins(
                    color: AtlasColors.text,
                    fontSize: 12,
                    fontWeight: FontWeight.w700,
                  ),
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }

  Future<void> _showStatusOptions(_EventAttendanceRecord record) async {
    return AtlasOperation.run(() async {
      final atlasAttempt = AtlasOperation.current;

      final selectedStatus = await showModalBottomSheet<String>(
        context: context,
        backgroundColor: Colors.transparent,
        builder: (sheetContext) {
          return SafeArea(
            top: false,
            child: Container(
              padding: const EdgeInsets.fromLTRB(18, 12, 18, 22),
              decoration: const BoxDecoration(
                color: Colors.white,
                borderRadius: BorderRadius.only(
                  topLeft: Radius.circular(22),
                  topRight: Radius.circular(22),
                ),
              ),
              child: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Center(
                    child: Container(
                      width: 42,
                      height: 4,
                      decoration: BoxDecoration(
                        color: AtlasColors.border,
                        borderRadius: BorderRadius.circular(20),
                      ),
                    ),
                  ),
                  const SizedBox(height: 18),
                  Text(
                    'Select Attendance Status',
                    style: AtlasText.outfit(
                      color: _primary,
                      fontSize: 14,
                      fontWeight: FontWeight.w700,
                    ),
                  ),
                  const SizedBox(height: 4),
                  Text(
                    record.eventName,
                    style: AtlasText.poppins(
                      color: AtlasColors.muted,
                      fontSize: 12,
                    ),
                  ),
                  const SizedBox(height: 15),
                  _statusOption(
                    context: sheetContext,
                    record: record,
                    status: 'present',
                  ),
                  _statusOption(
                    context: sheetContext,
                    record: record,
                    status: 'absent',
                  ),
                  _statusOption(
                    context: sheetContext,
                    record: record,
                    status: 'inOnly',
                  ),
                  _statusOption(
                    context: sheetContext,
                    record: record,
                    status: 'outOnly',
                  ),
                  _statusOption(
                    context: sheetContext,
                    record: record,
                    status: 'excused',
                  ),
                ],
              ),
            ),
          );
        },
      );
      atlasAttempt?.check();
      if (selectedStatus == null || !mounted) {
        return;
      }
      await _requestStatusChange(record, selectedStatus);
      atlasAttempt?.check();
    });
  }

  Widget _statusOption({
    required BuildContext context,
    required _EventAttendanceRecord record,
    required String status,
  }) {
    final selected = record.normalizedStatus == status;
    final color = _statusColor(status);
    return Padding(
      padding: const EdgeInsets.only(bottom: 8),
      child: Material(
        color: color.withValues(alpha: 0.07),
        borderRadius: BorderRadius.circular(12),
        child: InkWell(
          onTap: selected
              ? null
              : () {
                  Navigator.pop(context, status);
                },
          borderRadius: BorderRadius.circular(12),
          child: Padding(
            padding: const EdgeInsets.symmetric(horizontal: 13, vertical: 12),
            child: Row(
              children: [
                Expanded(
                  child: Text(
                    _statusLabel(status),
                    style: AtlasText.poppins(
                      color: _primary,
                      fontSize: 12,
                      fontWeight: FontWeight.w600,
                    ),
                  ),
                ),
                if (selected)
                  Text(
                    'CURRENT',
                    style: AtlasText.outfit(
                      color: AtlasColors.ink(color),
                      fontSize: 12,
                      fontWeight: FontWeight.w700,
                    ),
                  ),
              ],
            ),
          ),
        ),
      ),
    );
  }

  Widget _buildLoadingState() {
    return const SizedBox(
      height: 300,
      child: Center(
        child: CircularProgressIndicator(color: _primary, strokeWidth: 2.5),
      ),
    );
  }

  Widget _buildErrorState() {
    return Container(
      width: double.infinity,
      padding: const EdgeInsets.all(24),
      decoration: BoxDecoration(
        color: AtlasColors.redFill,
        borderRadius: BorderRadius.circular(12),
      ),
      child: Column(
        children: [
          const AtlasIcon(
            AtlasIcons.error_outline_rounded,
            color: _red,
            size: 35,
          ),
          const SizedBox(height: 10),
          Text(
            _errorMessage!,
            textAlign: TextAlign.center,
            style: AtlasText.poppins(color: _red, fontSize: 12, height: 1.5),
          ),
          const SizedBox(height: 9),
          TextButton(
            onPressed: _loadAttendance,
            child: const Text('TRY AGAIN'),
          ),
        ],
      ),
    );
  }

  Widget _buildEmptyState(String status) {
    return Center(
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 18, vertical: 32),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            AtlasIcon(
              AtlasIcons.event_busy_outlined,
              color: _statusColor(status).withValues(alpha: 0.65),
              size: 38,
            ),
            const SizedBox(height: 11),
            Text(
              'No ${_statusLabel(status).toLowerCase()} records',
              textAlign: TextAlign.center,
              style: AtlasText.outfit(
                color: _primary,
                fontSize: 12,
                fontWeight: FontWeight.w700,
              ),
            ),
            const SizedBox(height: 5),
            Text(
              'Events with this attendance status will appear here.',
              textAlign: TextAlign.center,
              style: AtlasText.poppins(
                color: AtlasColors.muted,
                fontSize: 12,
                height: 1.5,
              ),
            ),
          ],
        ),
      ),
    );
  }

  BoxDecoration _mainCardDecoration() {
    return BoxDecoration(
      color: Colors.white,
      borderRadius: BorderRadius.circular(20),
      boxShadow: [AtlasShadows.surface],
    );
  }
}

class _EventAttendanceRecord {
  const _EventAttendanceRecord({
    required this.eventDocumentId,
    required this.attendanceDocumentId,
    required this.eventData,
    required this.attendanceData,
  });
  final String eventDocumentId;
  final String attendanceDocumentId;
  final Map<String, dynamic> eventData;
  final Map<String, dynamic> attendanceData;
  _EventAttendanceRecord copyWith({Map<String, dynamic>? attendanceData}) {
    return _EventAttendanceRecord(
      eventDocumentId: eventDocumentId,
      attendanceDocumentId: attendanceDocumentId,
      eventData: eventData,
      attendanceData: attendanceData ?? this.attendanceData,
    );
  }

  String get eventName {
    final value =
        eventData['eventName'] ?? eventData['name'] ?? eventData['title'];
    final text = value?.toString().trim() ?? '';
    return text.isEmpty ? 'Unnamed Event' : text;
  }

  String get locationName {
    final value =
        eventData['locationName'] ??
        eventData['location'] ??
        eventData['venue'];
    final text = value?.toString().trim() ?? '';
    return text.isEmpty ? 'Location not provided' : text;
  }

  String get normalizedStatus {
    final value =
        (attendanceData['attendanceStatus'] ?? attendanceData['status'])
            ?.toString()
            .trim()
            .toLowerCase()
            .replaceAll(' ', '')
            .replaceAll('_', '')
            .replaceAll('-', '');
    switch (value) {
      case 'present':
      case 'complete':
      case 'completed':
        return 'present';
      case 'presentin':
      case 'inonly':
      case 'signinonly':
      case 'incompletein':
        return 'inOnly';
      case 'presentout':
      case 'outonly':
      case 'signoutonly':
      case 'incompleteout':
        return 'outOnly';
      case 'absent':
        return 'absent';
      case 'excused':
        return 'excused';
      default:
        return 'absent';
    }
  }

  DateTime get sortDate {
    return _readDate(eventData['eventStartedAt']) ??
        _readDate(eventData['eventDate']) ??
        _readDate(eventData['date']) ??
        _readDate(eventData['startAt']) ??
        DateTime.fromMillisecondsSinceEpoch(0);
  }

  String get dateLabel {
    final date =
        _readDate(eventData['eventStartedAt']) ??
        _readDate(eventData['eventDate']) ??
        _readDate(eventData['date']) ??
        _readDate(eventData['startAt']);
    if (date == null) {
      return 'Date not provided';
    }
    return _formatDate(date);
  }

  String get startTimeLabel {
    return _formatTimeValue(
      eventData['startAt'] ?? eventData['startTime'] ?? eventData['start'],
    );
  }

  DateTime? get timeIn => _readDate(attendanceData['timeIn']);
  DateTime? get timeOut =>
      _readDate(attendanceData['timeOut'] ?? attendanceData['timeout']);
  String get timeInLabel {
    return timeIn == null ? 'No sign-in' : _formatTime(timeIn!);
  }

  String get timeOutLabel {
    return timeOut == null ? 'No sign-out' : _formatTime(timeOut!);
  }

  static DateTime? _readDate(dynamic value) {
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

  static String _formatDate(DateTime value) {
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
    return '${months[value.month - 1]} ${value.day}, ${value.year}';
  }

  static String _formatTimeValue(dynamic value) {
    final date = _readDate(value);
    if (date != null) {
      return _formatTime(date);
    }
    final text = value?.toString().trim() ?? '';
    return text.isEmpty ? 'Not provided' : text;
  }

  static String _formatTime(DateTime value) {
    final hour = value.hour == 0
        ? 12
        : value.hour > 12
        ? value.hour - 12
        : value.hour;
    final minute = value.minute.toString().padLeft(2, '0');
    final period = value.hour >= 12 ? 'PM' : 'AM';
    return '$hour:$minute $period';
  }
}

class _StatusUpdateException implements Exception {
  const _StatusUpdateException(this.message);
  final String message;
}

class _AtlasMessageDialog extends StatelessWidget {
  const _AtlasMessageDialog({
    required this.icon,
    required this.color,
    required this.title,
    required this.message,
    this.primaryLabel,
    this.secondaryLabel,
    this.primaryColor = AtlasColors.primary,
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
  final Color primaryColor;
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

class _TypedStudentDeleteDialog extends StatefulWidget {
  const _TypedStudentDeleteDialog({required this.eventName});
  final String eventName;
  @override
  State<_TypedStudentDeleteDialog> createState() =>
      _TypedStudentDeleteDialogState();
}

class _TypedStudentDeleteDialogState extends State<_TypedStudentDeleteDialog> {
  static const _primary = AtlasColors.primary;
  static const _focusBlue = AtlasColors.lightBlue;
  static const _red = AtlasColors.red;
  final _controller = TextEditingController();
  bool _focused = false;
  bool _closing = false;
  // Match the attached example: ignore surrounding spaces and letter case.
  bool get _confirmed => _controller.text.trim() == 'CONFIRM';
  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  void _close(bool delete) {
    if (_closing || (delete && !_confirmed)) {
      return;
    }
    setState(() => _closing = true);
    FocusScope.of(context).unfocus();
    Navigator.of(context).pop(delete);
  }

  @override
  Widget build(BuildContext context) {
    final canDelete = _confirmed && !_closing;
    return AtlasDialog(
      backgroundColor: Colors.white,
      insetPadding: const EdgeInsets.symmetric(horizontal: 24, vertical: 24),
      child: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: 430),
        child: Container(
          padding: const EdgeInsets.fromLTRB(21, 23, 21, 20),
          decoration: BoxDecoration(
            color: Colors.white,
            borderRadius: BorderRadius.circular(20),
            boxShadow: [AtlasShadows.surface],
          ),
          child: SingleChildScrollView(
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                Container(
                  width: 60,
                  height: 60,
                  alignment: Alignment.center,
                  decoration: BoxDecoration(
                    color: _focusBlue.withValues(alpha: 0.12),
                    borderRadius: BorderRadius.circular(16),
                  ),
                  child: const AtlasIcon(
                    AtlasIcons.person_remove_alt_1_rounded,
                    color: _red,
                    size: 29,
                  ),
                ),
                const SizedBox(height: 14),
                Text(
                  'Move student to Trash?',
                  textAlign: TextAlign.center,
                  style: AtlasText.outfit(
                    color: _primary,
                    fontSize: 21,
                    fontWeight: FontWeight.w700,
                  ),
                ),
                const SizedBox(height: 7),
                Text(
                  'Move “${widget.eventName}” and the account data to Trash. '
                  'Sign-in will be disabled. The records and files will be retained. '
                  'A super admin can restore it or permanently delete it. Type CONFIRM below.',
                  textAlign: TextAlign.center,
                  style: AtlasText.poppins(
                    color: AtlasColors.muted,
                    fontSize: 12.5,
                    height: 1.5,
                  ),
                ),
                const SizedBox(height: 17),
                Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      'CONFIRMATION',
                      style: AtlasText.outfit(
                        color: AtlasColors.text,
                        fontSize: 12,
                        fontWeight: FontWeight.w700,
                        letterSpacing: 0.65,
                      ),
                    ),
                    const SizedBox(height: 6),
                    Focus(
                      onFocusChange: (focused) {
                        if (mounted) {
                          setState(() => _focused = focused);
                        }
                      },
                      child: AnimatedContainer(
                        duration: const Duration(milliseconds: 130),
                        curve: Curves.easeOut,
                        decoration: BoxDecoration(
                          borderRadius: BorderRadius.circular(12),
                          boxShadow: _focused ? [AtlasShadows.focus] : const [],
                        ),
                        child: AtlasFieldShell(
                          child: TextField(
                            controller: _controller,
                            enabled: !_closing,
                            textCapitalization: TextCapitalization.characters,
                            textInputAction: TextInputAction.done,
                            autocorrect: false,
                            enableSuggestions: false,
                            onChanged: (_) => setState(() {}),
                            onSubmitted: (_) {
                              if (_confirmed) {
                                _close(true);
                              }
                            },
                            decoration: InputDecoration(
                              hintText: 'TYPE CONFIRM',
                              hintStyle: AtlasText.poppins(
                                color: AtlasColors.muted,
                                fontSize: 12.5,
                              ),
                              prefixIcon: const AtlasIcon(
                                AtlasIcons.edit_outlined,
                                color: _primary,
                                size: 19,
                              ),
                              filled: true,
                              fillColor: Colors.white,
                              contentPadding: const EdgeInsets.symmetric(
                                horizontal: 14,
                                vertical: 13,
                              ),
                              border: OutlineInputBorder(
                                borderRadius: BorderRadius.circular(12),
                                borderSide: const BorderSide(
                                  color: AtlasColors.border,
                                ),
                              ),
                              enabledBorder: OutlineInputBorder(
                                borderRadius: BorderRadius.circular(12),
                                borderSide: const BorderSide(
                                  color: AtlasColors.border,
                                ),
                              ),
                              focusedBorder: OutlineInputBorder(
                                borderRadius: BorderRadius.circular(12),
                                borderSide: const BorderSide(
                                  color: AtlasColors.lightBlue,
                                  width: 1.6,
                                ),
                              ),
                            ),
                            style: AtlasText.poppins(
                              color: AtlasColors.text,
                              fontSize: 12.5,
                            ),
                          ),
                        ),
                      ),
                    ),
                  ],
                ),
                const SizedBox(height: 19),
                Row(
                  children: [
                    Expanded(
                      child: OutlinedButton(
                        onPressed: _closing ? null : () => _close(false),
                        style: OutlinedButton.styleFrom(
                          foregroundColor: _primary,
                          minimumSize: const Size.fromHeight(46),
                          shape: RoundedRectangleBorder(
                            borderRadius: BorderRadius.circular(12),
                          ),
                        ),
                        child: const Text('CANCEL'),
                      ),
                    ),
                    const SizedBox(width: 10),
                    Expanded(
                      child: AtlasActionShell(
                        child: FilledButton(
                          onPressed: canDelete ? () => _close(true) : null,
                          style: FilledButton.styleFrom(
                            backgroundColor: _red,
                            foregroundColor: Colors.white,
                            minimumSize: const Size.fromHeight(46),
                            shape: RoundedRectangleBorder(
                              borderRadius: BorderRadius.circular(12),
                            ),
                          ),
                          child: const Text('MOVE TO TRASH'),
                        ),
                      ),
                    ),
                  ],
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

class _StudentEditDialog extends StatefulWidget {
  const _StudentEditDialog({
    required this.student,
    required this.studentId,
    required this.yearLevel,
  });
  final Map<String, dynamic> student;
  final String studentId;
  final int yearLevel;
  @override
  State<_StudentEditDialog> createState() => _StudentEditDialogState();
}

class _StudentEditDialogState extends State<_StudentEditDialog> {
  final _form = GlobalKey<FormState>();
  late final TextEditingController _first;
  late final TextEditingController _middle;
  late final TextEditingController _last;
  late final TextEditingController _section;
  late int _year;
  @override
  void initState() {
    super.initState();
    _first = TextEditingController(
      text: widget.student['firstName']?.toString() ?? '',
    );
    _middle = TextEditingController(
      text: widget.student['middleName']?.toString() ?? '',
    );
    _last = TextEditingController(
      text: widget.student['lastName']?.toString() ?? '',
    );
    _section = TextEditingController(
      text: widget.student['section']?.toString() ?? '',
    );
    _year = widget.yearLevel.clamp(1, 4);
  }

  @override
  void dispose() {
    _first.dispose();
    _middle.dispose();
    _last.dispose();
    _section.dispose();
    super.dispose();
  }

  String? _required(String? value) =>
      value == null || value.trim().isEmpty ? 'This field is required.' : null;
  Widget _field(
    String label,
    TextEditingController controller,
    IconData icon, {
    bool optional = false,
    bool section = false,
  }) => _StudentEditTextField(
    controller: controller,
    label: label,
    hint: 'Enter ${label.toLowerCase()}',
    icon: icon,
    textCapitalization: section
        ? TextCapitalization.characters
        : TextCapitalization.words,
    validator: optional ? (_) => null : _required,
  );
  @override
  Widget build(BuildContext context) => AtlasDialog(
    showCloseButton: false,
    backgroundColor: Colors.white,
    surfaceTintColor: Colors.transparent,
    insetPadding: const EdgeInsets.symmetric(horizontal: 22, vertical: 24),
    shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(20)),
    child: ConstrainedBox(
      constraints: const BoxConstraints(maxWidth: 520),
      child: SingleChildScrollView(
        padding: const EdgeInsets.all(22),
        child: Form(
          key: _form,
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Row(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(
                          'EDIT STUDENT DETAILS',
                          style: AtlasText.outfit(
                            color: AtlasColors.primary,
                            fontSize: 21,
                            fontWeight: FontWeight.w700,
                          ),
                        ),
                        const SizedBox(height: 5),
                        Text(
                          'Update the student information below.',
                          style: AtlasText.poppins(
                            color: AtlasColors.muted,
                            fontSize: 11.5,
                            height: 1.45,
                          ),
                        ),
                      ],
                    ),
                  ),
                  const SizedBox(width: 10),
                  IconButton(
                    tooltip: 'Close',
                    onPressed: () {
                      FocusScope.of(context).unfocus();
                      Navigator.pop(context);
                    },
                    style: IconButton.styleFrom(
                      foregroundColor: AtlasColors.primary,
                      backgroundColor: const Color(0xFF93C5FD)
                          .withValues(alpha: 0.18),
                      minimumSize: const Size(38, 38),
                      shape: RoundedRectangleBorder(
                        borderRadius: BorderRadius.circular(12),
                      ),
                    ),
                    icon: const AtlasIcon(AtlasIcons.close_rounded, size: 20),
                  ),
                ],
              ),
              const SizedBox(height: 16),
              const Divider(
                height: 1,
                thickness: 0.7,
                color: AtlasColors.border,
              ),
              const SizedBox(height: 20),
              InputDecorator(
                decoration: const InputDecoration(
                  labelText: 'STUDENT ID',
                  filled: true,
                  fillColor: Colors.white,
                  prefixIcon: AtlasIcon(AtlasIcons.badge_outlined),
                  border: OutlineInputBorder(),
                  helperText: 'Student ID is fixed to preserve linked attendance and login.',
                ),
                child: Text(
                  widget.studentId,
                  style: AtlasText.poppins(
                    color: AtlasColors.primary,
                    fontSize: 12,
                  ),
                ),
              ),
              const SizedBox(height: 15),
              _field('First name', _first, AtlasIcons.person_outline),
              const SizedBox(height: 15),
              _field(
                'Middle name',
                _middle,
                AtlasIcons.person_outline,
                optional: true,
              ),
              const SizedBox(height: 15),
              _field('Last name', _last, AtlasIcons.person_outline),
              const SizedBox(height: 15),
              Text(
                'YEAR LEVEL',
                style: AtlasText.outfit(
                  color: AtlasColors.primary,
                  fontSize: 12,
                  fontWeight: FontWeight.w700,
                ),
              ),
              const SizedBox(height: 7),
              AtlasFieldShell(
                child: DropdownButtonFormField<int>(
                  icon: const AtlasIcon(
                    AtlasIcons.keyboard_arrow_down_rounded,
                    color: AtlasColors.muted,
                    size: 20,
                  ),
                  initialValue: _year,
                  isExpanded: true,
                  style: AtlasText.poppins(
                    color: AtlasColors.primary,
                    fontSize: 12,
                    fontWeight: FontWeight.w600,
                  ),
                  decoration: InputDecoration(
                    filled: true,
                    fillColor: Colors.white,
                    prefixIcon: const AtlasIcon(
                      AtlasIcons.school_outlined,
                      color: AtlasColors.primary,
                      size: 20,
                    ),
                    contentPadding: const EdgeInsets.symmetric(
                      horizontal: 14,
                      vertical: 15,
                    ),
                    enabledBorder: OutlineInputBorder(
                      borderRadius: BorderRadius.circular(12),
                      borderSide: const BorderSide(
                        color: AtlasColors.lightBlue,
                      ),
                    ),
                    focusedBorder: OutlineInputBorder(
                      borderRadius: BorderRadius.circular(12),
                      borderSide: const BorderSide(
                        color: AtlasColors.lightBlue,
                        width: 1.6,
                      ),
                    ),
                  ),
                  items: List.generate(
                    4,
                    (i) => DropdownMenuItem(
                      value: i + 1,
                      child: Text('Year ${i + 1}'),
                    ),
                  ),
                  onChanged: (value) {
                    if (value != null) {
                      _year = value;
                    }
                  },
                ),
              ),
              const SizedBox(height: 15),
              _field(
                'Section',
                _section,
                AtlasIcons.groups_outlined,
                section: true,
              ),
              const SizedBox(height: 22),
              SizedBox(
                width: double.infinity,
                child: AtlasActionShell(
                  child: FilledButton(
                    onPressed: () {
                      if (_form.currentState!.validate()) {
                        Navigator.pop(context, <String, dynamic>{
                          'newStudentId': widget.studentId,
                          'firstName': _first.text.trim(),
                          'middleName': _middle.text.trim().isEmpty
                              ? null
                              : _middle.text.trim(),
                          'lastName': _last.text.trim(),
                          'section': _section.text.trim().toUpperCase(),
                          'yearLevel': _year,
                        });
                      }
                    },
                    style: FilledButton.styleFrom(
                      backgroundColor: AtlasColors.primary,
                      foregroundColor: Colors.white,
                      minimumSize: const Size.fromHeight(52),
                      shape: RoundedRectangleBorder(
                        borderRadius: BorderRadius.circular(12),
                      ),
                    ),
                    child: Text(
                      'SAVE',
                      style: AtlasText.outfit(
                        fontSize: 10.5,
                        fontWeight: FontWeight.w700,
                      ),
                    ),
                  ),
                ),
              ),
            ],
          ),
        ),
      ),
    ),
  );
}

class _StudentEditTextField extends StatefulWidget {
  const _StudentEditTextField({
    required this.controller,
    required this.label,
    required this.hint,
    required this.icon,
    required this.validator,
    this.textCapitalization = TextCapitalization.none,
  });
  final TextEditingController controller;
  final String label;
  final String hint;
  final IconData icon;
  final String? Function(String?) validator;
  final TextCapitalization textCapitalization;
  @override
  State<_StudentEditTextField> createState() => _StudentEditTextFieldState();
}

class _StudentEditTextFieldState extends State<_StudentEditTextField> {
  static const _primary = AtlasColors.primary;
  static const _muted = AtlasColors.muted;
  final FocusNode _focusNode = FocusNode();
  bool _focused = false;
  @override
  void initState() {
    super.initState();
    _focusNode.addListener(_handleFocus);
  }

  void _handleFocus() {
    if (mounted) {
      setState(() => _focused = _focusNode.hasFocus);
    }
  }

  @override
  void dispose() {
    _focusNode.removeListener(_handleFocus);
    _focusNode.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return FormField<String>(
      initialValue: widget.controller.text,
      validator: (_) => widget.validator(widget.controller.text),
      autovalidateMode: AutovalidateMode.onUserInteraction,
      builder: (field) => Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(
            widget.label.toUpperCase(),
            style: AtlasText.outfit(
              color: _primary,
              fontSize: 12,
              fontWeight: FontWeight.w700,
              letterSpacing: 0.55,
            ),
          ),
          const SizedBox(height: 7),
          AnimatedContainer(
            duration: const Duration(milliseconds: 180),
            decoration: BoxDecoration(
              color: Colors.white,
              borderRadius: BorderRadius.circular(12),
              boxShadow: _focused
                  ? [AtlasShadows.focus]
                  : [AtlasShadows.surface],
            ),
            child: AtlasFieldShell(
              child: TextField(
                controller: widget.controller,
                focusNode: _focusNode,
                keyboardType: TextInputType.text,
                textCapitalization: widget.textCapitalization,
                onChanged: field.didChange,
                style: AtlasText.poppins(
                  color: _primary,
                  fontSize: 12,
                  fontWeight: FontWeight.w600,
                ),
                decoration: InputDecoration(
                  enabledBorder: OutlineInputBorder(
                    borderRadius: BorderRadius.circular(12),
                    borderSide: BorderSide(
                      color: field.hasError
                          ? AtlasColors.red
                          : AtlasColors.lightBlue,
                    ),
                  ),
                  focusedBorder: OutlineInputBorder(
                    borderRadius: BorderRadius.circular(12),
                    borderSide: const BorderSide(
                      color: AtlasColors.lightBlue,
                      width: 1.6,
                    ),
                  ),
                  hintText: widget.hint,
                  hintStyle: AtlasText.poppins(color: _muted, fontSize: 11.5),
                  prefixIcon: AtlasIcon(widget.icon, color: _primary, size: 20),
                  filled: true,
                  fillColor: Colors.white,
                  contentPadding: const EdgeInsets.symmetric(
                    horizontal: 14,
                    vertical: 15,
                  ),
                  border: OutlineInputBorder(
                    borderRadius: BorderRadius.circular(12),
                    borderSide: BorderSide.none,
                  ),
                  errorBorder: OutlineInputBorder(
                    borderRadius: BorderRadius.circular(12),
                    borderSide: const BorderSide(color: AtlasColors.red),
                  ),
                  focusedErrorBorder: OutlineInputBorder(
                    borderRadius: BorderRadius.circular(12),
                    borderSide: const BorderSide(
                      color: AtlasColors.red,
                      width: 1.7,
                    ),
                  ),
                ),
              ),
            ),
          ),
          if (field.hasError)
            Padding(
              padding: const EdgeInsets.only(left: 14, right: 14, top: 6),
              child: Text(
                field.errorText!,
                style: AtlasText.poppins(
                  color: AtlasColors.red,
                  fontSize: 11.5,
                  height: 1.4,
                ),
              ),
            ),
        ],
      ),
    );
  }
}
