import '../../../../../../core/services/atlas_student_records.dart';
import '../../../../../../core/services/atlas_maintenance_status.dart';
import '../../../../../../core/services/atlas_service_points.dart';
import '../../../../../../core/services/atlas_trash_service.dart';
import '../../../../../../core/services/atlas_event_codes.dart';
import '../../../../../../core/services/atlas_operation.dart';
import '../../../../../../core/theme/atlas_design.dart';
import '../../../../../../core/services/atlas_audit.dart';
import '../../../widgets/admin_page_shell.dart';

import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/foundation.dart';
import 'package:excel_community/excel_community.dart' as xlsx;
import 'package:file_picker/file_picker.dart';
import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:firebase_auth/firebase_auth.dart';

import '../../../../../../core/services/atlas_event_finalizer.dart';

import 'package:flutter/material.dart';
import 'package:flutter_map/flutter_map.dart';
import 'package:latlong2/latlong.dart' show LatLng;
import 'package:flutter/services.dart';

import '../students/admin_student_details.dart';

class AdminEventDetailsPage extends StatefulWidget {
  const AdminEventDetailsPage({required this.event, super.key});
  final Map<String, dynamic> event;
  @override
  State<AdminEventDetailsPage> createState() {
    return _AdminEventDetailsPageState();
  }
}

class _AdminEventDetailsPageState extends State<AdminEventDetailsPage>
    with SingleTickerProviderStateMixin, WidgetsBindingObserver {
  static const Color _primary = AtlasColors.primary;

  static const Color _focusBlue = AtlasColors.lightBlue;
  static const Color _green = AtlasColors.green;
  static const Color _red = AtlasColors.red;
  static const Color _yellow = AtlasColors.yellow;
  static const Color _orange = AtlasColors.amber;
  static const Color _purple = AtlasColors.purple;
  static const Color _blue = AtlasColors.blue;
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
  int _lastSelectedTab = 1;
  String _attendanceSearch = '';
  StreamSubscription<QuerySnapshot<Map<String, dynamic>>>? _attendanceChanges;
  Timer? _attendanceRefreshTimer;
  StreamSubscription<DocumentSnapshot<Map<String, dynamic>>>? _eventChanges;
  QuerySnapshot<Map<String, dynamic>>? _liveAttendance;
  final Completer<void> _firstAttendance = Completer<void>();
  final Map<String, int> _liveCounts = {};
  bool _queuedAttendanceRefresh = false;
  bool _recoveringClosure = false;
  Timer? _closureRecoveryTimer;

  final Map<String, List<_StudentAttendanceRecord>> _recordsByStatus =
      <String, List<_StudentAttendanceRecord>>{};
  final Set<String> _loadedStatuses = <String>{};
  final Set<String> _loadingStatuses = <String>{};
  final Map<String, String> _statusErrors = <String, String>{};
  final Map<String, Map<String, dynamic>> _studentCache =
      <String, Map<String, dynamic>>{};
  static const int _attendancePageSize = 10;
  final Map<String, int> _attendancePages = {};
  final Set<String> _expandedAttendanceIds = {};
  bool _checkedClosedSummary = false;
  bool _isLoading = true;
  bool _isUpdating = false;
  DialogRoute<void>? _processingRoute;
  NavigatorState? _processingNavigator;
  String? _errorMessage;
  String? _updatingRecordId;
  late Map<String, dynamic> _eventData;
  Map<String, dynamic> get _event => _eventData;
  String get _eventDocumentId {
    final documentId = _event['_documentId']?.toString().trim() ?? '';
    if (documentId.isNotEmpty) {
      return documentId;
    }
    return _event['eventId']?.toString().trim() ?? '';
  }

  String get _eventName {
    final value = _event['eventName'] ?? _event['name'] ?? _event['title'];
    final text = value?.toString().trim() ?? '';
    return text.isEmpty ? 'Unnamed Event' : text;
  }

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    unawaited(_hidePhoneNavigationBar());
    _eventData = Map<String, dynamic>.from(widget.event);
    _tabController = TabController(length: 6, initialIndex: 1, vsync: this);
    _tabController.addListener(_handleTabChange);
    _firstAttendance.future.ignore();
    _loadAttendance();
    _watchSelectedAttendance();
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    unawaited(_eventChanges?.cancel());
    _closureRecoveryTimer?.cancel();
    _navigationRestoreTimer?.cancel();
    unawaited(_attendanceChanges?.cancel());
    _attendanceRefreshTimer?.cancel();
    _tabController.removeListener(_handleTabChange);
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

  String get _selectedAttendanceStatus {
    return _attendanceStatuses[_tabController.index];
  }

  void _watchSelectedAttendance() {
    if (_eventDocumentId.isEmpty || _attendanceChanges != null) {
      return;
    }
    final ref = _firestore.collection('events').doc(_eventDocumentId);
    _eventChanges = ref.snapshots().listen(
      (snapshot) {
        if (!mounted) {
          return;
        }
        if (!snapshot.exists) {
          setState(() {
            _errorMessage = 'This event was moved to trash or deleted.';
            _isLoading = false;
          });
          return;
        }
        setState(
          () => _eventData = {...?snapshot.data(), '_documentId': snapshot.id},
        );
        if (snapshot.data()?['attendancePhase'] == 'finalizing') {
          unawaited(_recoverClosure());
        } else {
          _closureRecoveryTimer?.cancel();
        }
      },
      onError: (Object error) {
        if (mounted) {
          setState(() => _errorMessage = error.toString());
        }
      },
    );
    // One bounded event roster listener. Document changes are delivered
    // incrementally; tab switches and updates reuse this same snapshot.
    _attendanceChanges = ref
        .collection('attendance')
        .orderBy(FieldPath.documentId)
        .snapshots(includeMetadataChanges: true)
        .listen(
          (snapshot) {
            _liveAttendance = snapshot;
            _liveCounts.clear();
            for (final record in snapshot.docs) {
              final status =
                  record.data()['attendanceStatus']?.toString() ?? 'absent';
              _liveCounts[status] = (_liveCounts[status] ?? 0) + 1;
            }
            if (!_firstAttendance.isCompleted) {
              _firstAttendance.complete();
            }
            if (!mounted) {
              return;
            }
            setState(() {});
            final status = _selectedAttendanceStatus;
            _loadedStatuses.remove(status);
            if (_loadingStatuses.contains(status)) {
              _queuedAttendanceRefresh = true;
              return;
            }
            _attendanceRefreshTimer?.cancel();
            _attendanceRefreshTimer = Timer(
              const Duration(milliseconds: 250),
              () {
                if (mounted && !_isUpdating) {
                  unawaited(_loadAttendance(status: _selectedAttendanceStatus));
                }
              },
            );
          },
          onError: (Object error, StackTrace stack) {
            if (!_firstAttendance.isCompleted) {
              _firstAttendance.completeError(error, stack);
            }
            if (mounted) {
              setState(
                () =>
                    _statusErrors[_selectedAttendanceStatus] = error.toString(),
              );
            }
          },
        );
  }

  Future<void> _recoverClosure() async {
    if (!mounted ||
        _recoveringClosure ||
        _event['attendancePhase'] != 'finalizing') {
      return;
    }
    if (_isUpdating) {
      _closureRecoveryTimer?.cancel();
      _closureRecoveryTimer = Timer(
        const Duration(seconds: 30),
        () => unawaited(_recoverClosure()),
      );
      return;
    }
    _recoveringClosure = true;
    try {
      await AtlasEventFinalizer(firestore: _firestore).closeEvent(
        eventId: _eventDocumentId,
        noSignOut: _event['noSignOut'] == true,
      );
    } catch (error) {
      // An active owner keeps its lease. Recovery retries after an interrupted
      // owner expires; no second writer can take over a live owner's cursor.
      if (mounted && !error.toString().contains('Another administrator')) {
        setState(
          () =>
              _errorMessage = 'Closure is paused. Reconnecting will resume it.',
        );
      }
    } finally {
      _recoveringClosure = false;
      _closureRecoveryTimer?.cancel();
      if (mounted && _event['attendancePhase'] == 'finalizing') {
        _closureRecoveryTimer = Timer(
          const Duration(seconds: 30),
          () => unawaited(_recoverClosure()),
        );
      }
    }
  }

  void _handleTabChange() {
    if (!mounted || _lastSelectedTab == _tabController.index) {
      return;
    }
    _lastSelectedTab = _tabController.index;
    setState(() {});
    _watchSelectedAttendance();
    _loadedStatuses.remove(_selectedAttendanceStatus);
    unawaited(_loadAttendance(status: _selectedAttendanceStatus, force: true));
  }

  Future<void> _loadAttendance({
    String? status,
    bool force = false,
    int? page,
  }) async {
    return AtlasOperation.run(() async {
      final atlasAttempt = AtlasOperation.current;

      final requestedStatus = status ?? _selectedAttendanceStatus;
      final requestedPage = page ?? _attendancePages[requestedStatus] ?? 0;
      if (page != null && !force && _loadedStatuses.contains(requestedStatus)) {
        setState(() => _attendancePages[requestedStatus] = requestedPage);
        return;
      }
      if (_eventDocumentId.isEmpty) {
        setState(() {
          _isLoading = false;
          _errorMessage = 'The event document ID is missing.';
        });
        return;
      }
      if (!force &&
          _loadedStatuses.contains(requestedStatus) &&
          requestedPage == (_attendancePages[requestedStatus] ?? 0)) {
        return;
      }
      if (_loadingStatuses.contains(requestedStatus)) {
        return;
      }
      atlasAttempt?.check();
      setState(() {
        atlasAttempt?.check();
        _loadingStatuses.add(requestedStatus);
        _statusErrors.remove(requestedStatus);
        if (_eventData['_documentId'] == null) {
          _isLoading = true;
        }
        _errorMessage = null;
      });
      try {
        var eventSnapshot = await AtlasOperation.wait(
          _firestore.collection('events').doc(_eventDocumentId).get(),
          atlasAttempt,
        );
        atlasAttempt?.check();
        if (!eventSnapshot.exists) {
          throw const _AttendanceUpdateException(
            'The selected event could not be found.',
          );
        }
        if (eventSnapshot.data()?['pointsReconciliationPending'] == true) {
          await AtlasEventFinalizer(firestore: _firestore)
              .recalculateClosedEventPoints(_eventDocumentId);
          atlasAttempt?.check();
          eventSnapshot = await AtlasOperation.wait(
            _firestore.collection('events').doc(_eventDocumentId).get(),
            atlasAttempt,
          );
          atlasAttempt?.check();
        }
        final loadedEvent = eventSnapshot.data() ?? <String, dynamic>{};
        if (loadedEvent['status'] == 'closed' &&
            loadedEvent['attendanceFinalized'] == true &&
            !_checkedClosedSummary &&
            loadedEvent['attendanceSummaryVersion'] != 1) {
          await AtlasEventFinalizer(firestore: _firestore)
              .rebuildEventSummary(_eventDocumentId);
          atlasAttempt?.check();
          _checkedClosedSummary = true;
          eventSnapshot = await AtlasOperation.wait(
            _firestore
                .collection('events')
                .doc(_eventDocumentId)
                .get(const GetOptions(source: Source.server)),
            atlasAttempt,
          );
          atlasAttempt?.check();
        }
        _watchSelectedAttendance();
        await _firstAttendance.future;
        final pageDocuments = _liveAttendance!.docs
            .where(
              (doc) =>
                  requestedStatus == 'all' ||
                  doc.data()['attendanceStatus'] == requestedStatus,
            )
            .toList();
        if (_studentCache.isEmpty && pageDocuments.isNotEmpty) {
          final profiles = await _firestore
              .collection('students')
              .get(const GetOptions(source: Source.server));
          for (final profile in profiles.docs) {
            _studentCache[profile.id] = {
              ...profile.data(),
              '_documentId': profile.id,
            };
          }
        }
        final recordFutures = pageDocuments.map((attendanceDocument) async {
          final attendanceData = attendanceDocument.data();
          var studentUid =
              attendanceData['studentRecordId']?.toString() ??
              _readStudentUid(attendanceData);
          if (studentUid.isEmpty) {
            final mappingSnapshot = await AtlasOperation.wait(
              _firestore
                  .collection('student_ids')
                  .doc(attendanceDocument.id.trim().toUpperCase())
                  .get(),
              atlasAttempt,
            );
            atlasAttempt?.check();
            studentUid =
                (mappingSnapshot.data()?['studentRecordId'] ??
                        mappingSnapshot.data()?['uid'])
                    ?.toString()
                    .trim() ??
                '';
          }
          Map<String, dynamic> studentData =
              _studentCache[studentUid] ?? <String, dynamic>{};
          if (studentUid.isNotEmpty && studentData.isEmpty) {
            final studentSnapshot = await AtlasOperation.wait(
              (await AtlasStudentRecords.reference(
                _firestore,
                studentUid,
              )).get(),
              atlasAttempt,
            );
            atlasAttempt?.check();
            if (studentSnapshot.exists) {
              studentData = <String, dynamic>{
                ...?studentSnapshot.data(),
                '_documentId': studentSnapshot.id,
              };
              _studentCache[studentUid] = studentData;
            }
          }
          return _StudentAttendanceRecord(
            attendanceDocumentId: attendanceDocument.id,
            studentUid: studentUid,
            attendanceData: attendanceData,
            studentData: studentData,
          );
        });
        atlasAttempt?.check();
        final records = await Future.wait(recordFutures);
        atlasAttempt?.check();
        records.sort((first, second) {
          final firstName = first.fullName.toLowerCase();
          final secondName = second.fullName.toLowerCase();
          final nameComparison = firstName.compareTo(secondName);
          if (nameComparison != 0) {
            return nameComparison;
          }
          return first.studentId.compareTo(second.studentId);
        });
        if (!mounted) {
          return;
        }
        atlasAttempt?.check();
        setState(() {
          final incoming = eventSnapshot.data() ?? <String, dynamic>{};
          final existingTime = _eventData['updatedAt'];
          final incomingTime = incoming['updatedAt'];
          if (existingTime is! Timestamp ||
              incomingTime is! Timestamp ||
              incomingTime.compareTo(existingTime) >= 0) {
            _eventData = {...incoming, '_documentId': eventSnapshot.id};
          }
          _recordsByStatus[requestedStatus] = records;
          _attendancePages[requestedStatus] = requestedPage;
          atlasAttempt?.check();
          _loadedStatuses.add(requestedStatus);
          _loadingStatuses.remove(requestedStatus);
          _statusErrors.remove(requestedStatus);
          _isLoading = false;
        });
      } on _AttendanceUpdateException catch (error) {
        if (!mounted) {
          return;
        }
        setState(() {
          _loadingStatuses.remove(requestedStatus);
          _statusErrors[requestedStatus] = error.message;
          _isLoading = false;
          _errorMessage = error.message;
        });
      } on FirebaseException catch (error) {
        if (!mounted) {
          return;
        }
        setState(() {
          _loadingStatuses.remove(requestedStatus);
          _statusErrors[requestedStatus] =
              error.message ?? 'Firestore could not load attendance.';
          _isLoading = false;
          _errorMessage =
              error.message ?? 'Firestore could not load attendance.';
        });
      } catch (error) {
        if (!mounted) {
          return;
        }
        setState(() {
          _loadingStatuses.remove(requestedStatus);
          _statusErrors[requestedStatus] = 'Unable to load attendance: $error';
          _isLoading = false;
          _errorMessage = 'Unable to load attendance: $error';
        });
      }
      if (_queuedAttendanceRefresh && mounted) {
        _queuedAttendanceRefresh = false;
        _loadedStatuses.remove(_selectedAttendanceStatus);
        unawaited(_loadAttendance(status: _selectedAttendanceStatus));
      }
    });
  }

  String _readStudentUid(Map<String, dynamic> attendanceData) {
    final recordId = attendanceData['studentRecordId']?.toString().trim() ?? '';
    if (recordId.isNotEmpty) {
      return recordId;
    }
    final studentUid = attendanceData['studentUid']?.toString().trim() ?? '';
    if (studentUid.isNotEmpty) {
      return studentUid;
    }
    final uid = attendanceData['uid']?.toString().trim() ?? '';
    if (uid.isNotEmpty) {
      return uid;
    }
    return '';
  }

  void _openStudentDetails(_StudentAttendanceRecord record) {
    if (_isUpdating) {
      return;
    }
    if (record.studentData.isEmpty) {
      _showErrorMessage('The student profile could not be found.');
      return;
    }
    Navigator.of(context).push(
      MaterialPageRoute<void>(
        builder: (_) => AdminStudentDetailsPage(student: record.studentData),
      ),
    );
  }

  Future<void> _verifyAdministrator() async {
    return AtlasOperation.run(() async {
      final atlasAttempt = AtlasOperation.current;

      final uid = FirebaseAuth.instance.currentUser?.uid;
      if (uid == null) {
        throw const _AttendanceUpdateException(
          'Your administrator session has expired. Log in again.',
        );
      }
      final userSnapshot = await AtlasOperation.wait(
        _firestore.collection('users').doc(uid).get(),
        atlasAttempt,
      );
      atlasAttempt?.check();
      final user = userSnapshot.data();
      final role = user?['role']?.toString();
      if (!userSnapshot.exists ||
          user?['isActive'] != true ||
          (role != 'admin' && role != 'superAdmin')) {
        throw const _AttendanceUpdateException(
          'Only an active admin or superAdmin can perform this action.',
        );
      }
    });
  }

  Future<void> _editEvent() async {
    return AtlasOperation.run(() async {
      final atlasAttempt = AtlasOperation.current;

      if (_isUpdating) {
        return;
      }
      try {
        await AtlasMaintenanceStatus.checkBeforeWrite(includesAudit: true);
        final latest = await _firestore
            .collection('events')
            .doc(_eventDocumentId)
            .get(const GetOptions(source: Source.server));
        if (!latest.exists) {
          throw StateError(
            'This event is no longer available. It may have been moved to trash.',
          );
        }
        if (!mounted) {
          return;
        }
        setState(
          () => _eventData = {...?latest.data(), '_documentId': latest.id},
        );
      } catch (error) {
        if (mounted) {
          await _showErrorMessage(
            error is StateError ? error.message.toString() : error.toString(),
          );
        }
        return;
      }
      if (_event['status'] != 'upcoming') {
        await _showErrorMessage('Only upcoming events can be edited.');
        atlasAttempt?.check();
        return;
      }
      if (!mounted) {
        return;
      }
      final updates = await showDialog<Map<String, dynamic>>(
        context: context,
        barrierDismissible: false,
        barrierColor: Colors.black.withValues(alpha: .32),
        builder: (_) => _EventEditDialog(event: _event, eventName: _eventName),
      );
      atlasAttempt?.check();
      if (updates == null || !mounted) {
        return;
      }
      final confirmed = await _confirmAction(
        title: 'Save event changes?',
        message: 'Save the updated event details for $_eventName?',
        action: 'SAVE',
      );
      atlasAttempt?.check();
      if (confirmed != true || !mounted) {
        return;
      }
      setState(() => _isUpdating = true);
      _startProcessing('ATLAS is updating the event.');
      try {
        await AtlasMaintenanceStatus.checkBeforeWrite(includesAudit: true);
        await _verifyAdministrator();
        atlasAttempt?.check();
        final date = updates['date'];
        final startTime = updates['startTime'];
        if (date is! Timestamp || startTime is! Timestamp) {
          throw const _AttendanceUpdateException('The event date is invalid.');
        }
        final uid = FirebaseAuth.instance.currentUser?.uid;
        if (uid == null) {
          throw const _AttendanceUpdateException(
            'Your administrator session has expired. Log in again.',
          );
        }
        final eventRef = _firestore.collection('events').doc(_eventDocumentId);
        final auditActor = await AtlasAudit.actor(_firestore, uid);
        atlasAttempt?.check();
        final auditRef = _firestore.collection('audit_logs').doc();
        atlasAttempt?.check();
        await _firestore.runTransaction((transaction) async {
          final snapshot = await AtlasOperation.wait(
            transaction.get(eventRef),
            atlasAttempt,
          );
          atlasAttempt?.check();
          final previous = snapshot.data();
          if (!snapshot.exists ||
              previous == null ||
              previous['status'] != 'upcoming' ||
              previous['attendancePhase'] != 'waiting') {
            throw const _AttendanceUpdateException(
              'Only upcoming events can be edited. This event may have already started.',
            );
          }
          final changes = <String, dynamic>{
            for (final field in updates.keys)
              if (previous[field] != updates[field])
                field: {'from': previous[field], 'to': updates[field]},
          };
          atlasAttempt?.check();
          transaction.update(eventRef, {
            ...updates,
            'latitude': updates['latitude'] ?? previous['latitude'],
            'longitude': updates['longitude'] ?? previous['longitude'],
            'updatedBy': uid,
            'updatedAt': FieldValue.serverTimestamp(),
          });
          if (changes.isNotEmpty) {
            atlasAttempt?.check();
            transaction.set(auditRef, {
              ...auditActor,
              'action': AtlasAudit.changes(
                'Event “${previous['eventName'] ?? _eventDocumentId}”',
                previous,
                updates,
              ),
              'actionType': 'eventEdited',
              'eventId': _eventDocumentId,
              'eventName': updates['eventName'],
              'changes': changes,
              'performedBy': uid,
              'status': 'completed',
              'createdAt': FieldValue.serverTimestamp(),
            });
          }
        });
        atlasAttempt?.check();
        if (!mounted) {
          return;
        }
        setState(() {
          _eventData = <String, dynamic>{..._eventData, ...updates};
          _isUpdating = false;
        });
        _stopProcessing();
        await _loadAttendance(force: true);
        atlasAttempt?.check();
        _showSuccessMessage('Event details were updated successfully.');
      } on _AttendanceUpdateException catch (error) {
        _finishUpdateWithError(error.message);
      } on FirebaseException catch (error) {
        _finishUpdateWithError(
          error.message ?? 'The event could not be updated.',
        );
      } catch (error) {
        _finishUpdateWithError('Unable to update the event: $error');
      }
    });
  }

  Future<void> _showStatusChoices(_StudentAttendanceRecord record) async {
    return AtlasOperation.run(() async {
      final atlasAttempt = AtlasOperation.current;

      if (_isUpdating) {
        return;
      }
      final newStatus = await showModalBottomSheet<String>(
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
                      fontSize: 21,
                      fontWeight: FontWeight.w700,
                    ),
                  ),
                  const SizedBox(height: 4),
                  Text(
                    '${record.fullName} • ${record.studentId}',
                    style: AtlasText.poppins(
                      color: AtlasColors.muted,
                      fontSize: 13.5,
                    ),
                  ),
                  const SizedBox(height: 15),
                  _statusOption(
                    sheetContext: sheetContext,
                    record: record,
                    status: 'present',
                  ),
                  _statusOption(
                    sheetContext: sheetContext,
                    record: record,
                    status: 'absent',
                  ),
                  _statusOption(
                    sheetContext: sheetContext,
                    record: record,
                    status: 'inOnly',
                  ),
                  _statusOption(
                    sheetContext: sheetContext,
                    record: record,
                    status: 'outOnly',
                  ),
                  _statusOption(
                    sheetContext: sheetContext,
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
      if (newStatus == null || !mounted) {
        return;
      }
      await _confirmStatusChange(record, newStatus);
      atlasAttempt?.check();
    });
  }

  Widget _statusOption({
    required BuildContext sheetContext,
    required _StudentAttendanceRecord record,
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
                  Navigator.pop(sheetContext, status);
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
                      fontSize: 14.5,
                      fontWeight: FontWeight.w600,
                    ),
                  ),
                ),
                if (selected)
                  Text(
                    'CURRENT',
                    style: AtlasText.outfit(
                      color: AtlasColors.ink(color),
                      fontSize: 11,
                      fontWeight: FontWeight.w700,
                      letterSpacing: 0.45,
                    ),
                  ),
              ],
            ),
          ),
        ),
      ),
    );
  }

  Future<void> _confirmStatusChange(
    _StudentAttendanceRecord record,
    String newStatus,
  ) async {
    return AtlasOperation.run(() async {
      final atlasAttempt = AtlasOperation.current;

      if (record.normalizedStatus == newStatus) {
        return;
      }
      final confirmed = await _confirmAction(
        title: 'Confirm status change',
        message:
            'Change ${record.fullName} from ${_statusLabel(record.normalizedStatus)} '
            'to ${_statusLabel(newStatus)} for $_eventName?',
        action: 'CONFIRM',
      );
      atlasAttempt?.check();
      if (confirmed != true || !mounted) {
        return;
      }
      await _updateStatus(record, newStatus);
      atlasAttempt?.check();
    });
  }

  Future<void> _updateStatus(
    _StudentAttendanceRecord record,
    String newStatus,
  ) async {
    return AtlasOperation.run(() async {
      final atlasAttempt = AtlasOperation.current;

      if (_isUpdating || _event['status'] == 'deleting') {
        return;
      }
      setState(() {
        _isUpdating = true;
        _updatingRecordId = record.attendanceDocumentId;
      });
      _startProcessing('ATLAS is updating the attendance record.');
      try {
        await _verifyAdministrator();
        atlasAttempt?.check();
        await AtlasEventFinalizer(firestore: _firestore).updateAttendanceStatus(
          eventId: _eventDocumentId,
          studentId: record.studentId,
          attendanceStatus: newStatus,
          studentUid: record.studentUid,
        );
        atlasAttempt?.check();
        if (!mounted) {
          return;
        }
        // Changing status invalidates both tab counts and document cursors.
        _recordsByStatus.clear();
        _loadedStatuses.clear();
        _attendancePages.clear();
        _studentCache.remove(record.studentUid);
        await _loadAttendance(force: true);
        atlasAttempt?.check();
        if (!mounted) {
          return;
        }
        setState(() {
          _isUpdating = false;
          _updatingRecordId = null;
        });
        _stopProcessing();
        _showSuccessMessage(
          '${record.fullName} is now marked ${_statusLabel(newStatus)}.',
        );
      } on _AttendanceUpdateException catch (error) {
        _finishUpdateWithError(error.message);
      } on FirebaseException catch (error) {
        _finishUpdateWithError(
          error.message ?? 'Firestore rejected the update.',
        );
      } catch (error) {
        _finishUpdateWithError('Unable to update attendance: $error');
      }
    });
  }

  String _normalizeStatus(String? value) {
    final normalized = value
        ?.trim()
        .toLowerCase()
        .replaceAll(' ', '')
        .replaceAll('_', '')
        .replaceAll('-', '');
    switch (normalized) {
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
      case 'excused':
      case 'excuse':
        return 'excused';
      case 'absent':
      default:
        return 'absent';
    }
  }

  void _finishUpdateWithError(String message) {
    _stopProcessing();
    if (!mounted) {
      return;
    }
    setState(() {
      _isUpdating = false;
      _updatingRecordId = null;
    });
    _showErrorMessage(message);
  }

  Future<void> _showSuccessMessage(String message) => _message(
    title: 'Success',
    message: message,
    color: _green,
    icon: AtlasIcons.check_circle_outline_rounded,
  );
  Future<void> _showErrorMessage(String message) => _message(
    title: 'Something went wrong',
    message: message,
    color: _red,
    icon: AtlasIcons.error_outline_rounded,
  );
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
      case 'excused':
        return AtlasColors.yellow;
      case 'inOnly':
        return AtlasColors.purple;
      case 'outOnly':
        return AtlasColors.blue;
      default:
        return _primary;
    }
  }

  List<_StudentAttendanceRecord> _recordsForStatus(String status) {
    return _recordsByStatus[status] ?? <_StudentAttendanceRecord>[];
  }

  @override
  Widget build(BuildContext context) {
    return AdminPageShell(
      title: 'EVENT DETAILS',
      showBackButton: true,
      currentPage: AdminPrimaryPage.events,
      navigationEnabled: !(_isUpdating),
      child: Stack(
        fit: StackFit.expand,
        children: [
          Positioned.fill(child: _buildPageContent()),

          if (_isUpdating)
            const Positioned.fill(
              child: AbsorbPointer(child: ColoredBox(color: Color(0x16000000))),
            ),
        ],
      ),
    );
  }

  Widget _buildPageContent() {
    return RefreshIndicator(
      color: _primary,
      onRefresh: () {
        return _loadAttendance(status: _selectedAttendanceStatus, force: true);
      },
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
                  _buildEventInformationCard(),
                  const SizedBox(height: 18),
                  _buildAttendanceCard(),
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
        height: 360,
        label: 'Loading event details and attendance records...',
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
              fontSize: 13.5,
              fontWeight: FontWeight.w500,
            ),
          ),
        ],
      ),
    );
  }

  ButtonStyle _eventButtonStyle(Color color) => FilledButton.styleFrom(
    backgroundColor: color,
    foregroundColor: Colors.white,
    minimumSize: const Size.fromHeight(44),
    textStyle: AtlasText.outfit(fontSize: 10.5, fontWeight: FontWeight.w700),
    shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(12)),
  );
  Future<bool?> _confirmAction({
    required String title,
    required String message,
    required String action,
    Color? color,
  }) {
    return showDialog<bool>(
      context: context,
      barrierDismissible: false,
      barrierColor: Colors.black.withValues(alpha: .32),
      builder: (dialogContext) => _AtlasMessageDialog(
        icon: AtlasIcons.help_outline_rounded,
        color: color ?? _orange,
        title: title,
        message: message,
        primaryColor: color ?? _primary,
        secondaryLabel: 'CANCEL',
        primaryLabel: action,
        onSecondary: () => Navigator.pop(dialogContext, false),
        onPrimary: () => Navigator.pop(dialogContext, true),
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

  Future<void> _deleteEvent() async {
    return AtlasOperation.run(() async {
      final atlasAttempt = AtlasOperation.current;

      if (_isUpdating || _eventDocumentId.isEmpty) {
        return;
      }
      setState(() => _isUpdating = true);
      try {
        final confirmed = await showDialog<bool>(
          context: context,
          barrierDismissible: false,
          barrierColor: Colors.black.withValues(alpha: .32),
          builder: (_) => _TypedEventDeleteDialog(eventName: _eventName),
        );
        atlasAttempt?.check();
        if (confirmed != true || !mounted) {
          return;
        }
        _startProcessing(
          'ATLAS is saving the event in Trash and updating student summaries.',
        );
        await _verifyAdministrator();
        atlasAttempt?.check();
        await _deleteEventDirectly();
        atlasAttempt?.check();
        _stopProcessing();
        if (!mounted) {
          return;
        }
        await _showSuccessMessage(
          'The event was moved to Trash. Its attendance contributions were removed from student summaries. A super admin can restore it.',
        );
        atlasAttempt?.check();
        if (mounted) {
          Navigator.of(context).pop(true);
        }
      } catch (error) {
        _stopProcessing();
        if (mounted) {
          final message = error is FirebaseException
              ? error.message ?? 'Firestore could not finish deletion.'
              : error is _AttendanceUpdateException
              ? error.message
              : error.toString();
          await _showErrorMessage(
            '$message\nThe operation may continue on the server. Retry Move to Trash to confirm or resume it safely.',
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

  Future<void> _deleteEventDirectly() async {
    AtlasOperation.describe(
      'Moving event to Trash',
      'Saving the event and attendance, and reversing student summary contributions…',
    );
    await AtlasTrashService(firestore: _firestore).trashEvent(_eventDocumentId);
  }

  Future<void> _downloadEvent() async {
    return AtlasOperation.run(() async {
      final atlasAttempt = AtlasOperation.current;

      if (_isUpdating || _eventDocumentId.isEmpty) {
        return;
      }
      setState(() => _isUpdating = true);
      try {
        final confirmed = await _confirmAction(
          title: 'Download event?',
          message:
              'Export $_eventName and all of its attendance records to one Excel file?',
          action: 'DOWNLOAD',
        );
        atlasAttempt?.check();
        if (confirmed != true || !mounted) {
          return;
        }
        _startProcessing(
          'ATLAS is preparing the event details and attendance records.',
        );
        await Future<void>.delayed(Duration.zero);
        atlasAttempt?.check();
        await _verifyAdministrator();
        atlasAttempt?.check();
        final eventRef = _firestore.collection('events').doc(_eventDocumentId);
        final eventSnapshot = await AtlasOperation.wait(
          eventRef.get(const GetOptions(source: Source.server)),
          atlasAttempt,
        );
        atlasAttempt?.check();
        if (!eventSnapshot.exists) {
          throw StateError('The event could not be found.');
        }
        final attendance = await AtlasOperation.wait(
          eventRef
              .collection('attendance')
              .get(const GetOptions(source: Source.server)),
          atlasAttempt,
        );
        atlasAttempt?.check();
        final students = await AtlasOperation.wait(
          _firestore
              .collection('students')
              .get(const GetOptions(source: Source.server)),
          atlasAttempt,
        );
        atlasAttempt?.check();
        final profiles = <String, Map<String, dynamic>>{};
        for (final student in students.docs) {
          profiles[student.id] = student.data();
          for (final key in ['studentId', 'student_id', 'uid']) {
            final id = student.data()[key]?.toString().trim() ?? '';
            if (id.isNotEmpty) {
              profiles[id.toUpperCase()] = student.data();
            }
          }
        }
        for (final document in attendance.docs) {
          final record = document.data();
          final key = (record['studentId'] ?? document.id)
              .toString()
              .trim()
              .toUpperCase();
          if (profiles[_readStudentUid(record)] != null ||
              profiles[key] != null) {
            continue;
          }
          final mapping = await AtlasOperation.wait(
            _firestore
                .collection('student_ids')
                .doc(key)
                .get(const GetOptions(source: Source.server)),
            atlasAttempt,
          );
          atlasAttempt?.check();
          final uid =
              (mapping.data()?['studentRecordId'] ?? mapping.data()?['uid'])
                  ?.toString() ??
              '';
          final profile = profiles[uid];
          if (profile != null) {
            profiles[key] = profile;
          }
        }
        final rows = attendance.docs.map((document) {
          final record = document.data();
          final profile =
              profiles[_readStudentUid(record)] ??
              profiles[(record['studentId'] ?? document.id)
                  .toString()
                  .toUpperCase()] ??
              <String, dynamic>{};
          String field(String key, String legacy) {
            for (final value in [
              record[key],
              profile[key],
              record[legacy],
              profile[legacy],
            ]) {
              final text = value?.toString().trim() ?? '';
              if (text.isNotEmpty) {
                return text;
              }
            }
            return '';
          }

          final studentId = field('studentId', 'student_id');
          return <String, dynamic>{
            'studentId': studentId.isEmpty ? document.id : studentId,
            'firstName': field('firstName', 'first_name'),
            'lastName': field('lastName', 'last_name'),
            'attendanceStatus': _exportStatus(record),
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
        final book = xlsx.Excel.createExcel();
        final defaultSheet = book.getDefaultSheet();
        final used = <String>{
          if (defaultSheet != null) defaultSheet.toLowerCase(),
        };
        final data = eventSnapshot.data()!;
        final title =
            (data['eventName'] ?? data['name'] ?? data['title'] ?? _eventName)
                .toString();
        final sheet = book[_uniqueSheetName(title, used)];
        _writeEventSheet(sheet, data, rows);
        if (defaultSheet != null) {
          atlasAttempt?.check();
          book.delete(defaultSheet);
        }
        book.setDefaultSheet(sheet.sheetName);
        final encoded = book.encode();
        if (encoded == null) {
          throw StateError('The Excel file could not be generated.');
        }
        _stopProcessing();
        if (!mounted) {
          return;
        }
        final safeName = title
            .replaceAll(RegExp(r'[<>:"/\\|?*\x00-\x1F]'), '_')
            .trim();
        final saved = await FilePicker.saveFile(
          dialogTitle: 'Save ATLAS event workbook',
          fileName:
              'ATLAS_${safeName.isEmpty ? "Event" : safeName.substring(0, math.min(safeName.length, 100))}.xlsx',
          bytes: Uint8List.fromList(encoded),
          mimeType: 'application/vnd.openxmlformats-officedocument.spreadsheetml.sheet',
          type: FileType.custom,
          allowedExtensions: ['xlsx'],
        );
        atlasAttempt?.check();
        if (saved == null || !mounted) {
          return;
        }
        await _showSuccessMessage(
          'The event details and ${rows.length} attendance records were saved successfully.',
        );
        atlasAttempt?.check();
      } catch (error, stack) {
        _stopProcessing();
        debugPrint('Event export failed: $error\n$stack');
        if (!mounted) {
          return;
        }
        await _showErrorMessage(
          error is StateError
              ? error.message.toString()
              : error is _AttendanceUpdateException
              ? error.message
              : 'ATLAS could not export the event. Check your connection and access permissions, then try again.',
        );
        atlasAttempt?.check();
      } finally {
        _stopProcessing();
        if (mounted) {
          setState(() => _isUpdating = false);
        }
      }
    });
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
    section(
      0,
      (event['eventName'] ?? event['name'] ?? event['title'] ?? _eventName)
          .toString()
          .toUpperCase(),
    );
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

  Widget _buildEventInformationCard() {
    return Container(
      width: double.infinity,
      padding: const EdgeInsets.fromLTRB(19, 21, 19, 21),
      decoration: _mainCardDecoration(),
      child: Column(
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
                      _eventName,
                      style: AtlasText.outfit(
                        color: _primary,
                        fontSize: 18,
                        fontWeight: FontWeight.w800,
                      ),
                    ),
                    const SizedBox(height: 5),
                    Text(
                      AtlasEventCodes.label(_event),
                      style: AtlasText.poppins(
                        color: AtlasColors.muted,
                        fontSize: 12,
                      ),
                    ),
                  ],
                ),
              ),
              _eventStatusBadge(),
            ],
          ),
          const SizedBox(height: 18),
          const Divider(height: 1, color: AtlasColors.border),
          const SizedBox(height: 14),
          Text(
            'DESCRIPTION',
            style: AtlasText.outfit(
              color: _primary,
              fontSize: 12,
              fontWeight: FontWeight.w700,
              letterSpacing: 0.6,
            ),
          ),
          const SizedBox(height: 7),
          Text(
            _eventText(<String>['description', 'eventDescription']),
            style: AtlasText.poppins(
              color: AtlasColors.greyInk,
              fontSize: 12,
              height: 1.55,
            ),
          ),
          const SizedBox(height: 14),
          const Divider(height: 1, color: AtlasColors.border),
          const SizedBox(height: 8),
          if (_event['status'] == 'closed' && _event['noSignOut'] == true)
            _eventDetailRow(label: 'Sign-out', value: 'Not required'),
          _eventDetailRow(label: 'Date', value: _eventDateLabel),
          _eventDetailRow(
            label: 'Start time',
            value: _eventTimeLabel(<String>['startTime', 'startAt', 'start']),
          ),
          _eventDetailRow(
            label: 'Location',
            value: _eventText(<String>['locationName', 'location', 'venue']),
          ),
          _eventDetailRow(
            label: 'Radius',
            value: '${_eventText(<String>['radiusMeters', 'radius'])} meters',
          ),
          _eventDetailRow(
            label: 'Attendance phase',
            value: _eventText(<String>['attendancePhase']),
          ),
          _eventDetailRow(
            label: 'Points per signature',
            value: _eventText(<String>['pointsPerSignature']),
          ),
          const SizedBox(height: 14),
          _buildSummary(),
          const SizedBox(height: 16),
          SizedBox(
            width: double.infinity,
            child: AtlasActionShell(
              child: FilledButton.icon(
                onPressed: _isUpdating ? null : _downloadEvent,
                icon: const AtlasIcon(AtlasIcons.download_rounded, size: 18),
                label: const Text('DOWNLOAD'),
                style: _eventButtonStyle(_primary),
              ),
            ),
          ),
          const SizedBox(height: 10),
          Row(
            children: [
              Expanded(
                child: AtlasActionShell(
                  child: FilledButton.icon(
                    onPressed: _isUpdating ? null : _deleteEvent,
                    icon: const AtlasIcon(
                      AtlasIcons.delete_outline_rounded,
                      size: 18,
                    ),
                    label: Text(
                      _event['status'] == 'deleting'
                          ? 'RESUME TRASH'
                          : 'MOVE TO TRASH',
                    ),
                    style: _eventButtonStyle(_red),
                  ),
                ),
              ),
              const SizedBox(width: 10),
              Expanded(
                child: AtlasActionShell(
                  child: FilledButton.icon(
                    onPressed: _isUpdating || _event['status'] != 'upcoming'
                        ? null
                        : _editEvent,
                    icon: const AtlasIcon(AtlasIcons.edit_outlined, size: 18),
                    label: const Text('EDIT'),
                    style: _eventButtonStyle(_primary),
                  ),
                ),
              ),
            ],
          ),
        ],
      ),
    );
  }

  String _eventText(List<String> fields) {
    for (final field in fields) {
      final value = _event[field];
      if (value == null) {
        continue;
      }
      final text = value.toString().trim();
      if (text.isNotEmpty) {
        return text;
      }
    }
    return 'Not provided';
  }

  String get _eventDateLabel {
    final date =
        _readDate(_event['date']) ??
        _readDate(_event['startTime']) ??
        _readDate(_event['eventDate']);
    if (date == null) {
      return 'Not provided';
    }
    return _formatDate(date);
  }

  String _eventTimeLabel(List<String> fields) {
    for (final field in fields) {
      final value = _event[field];
      if (value == null) {
        continue;
      }
      final date = _readDate(value);
      if (date != null) {
        return _formatTime(date);
      }
      final text = value.toString().trim();
      if (text.isNotEmpty) {
        return text;
      }
    }
    return 'Not provided';
  }

  Widget _eventStatusBadge() {
    final status = _eventText(<String>['status']);
    Color color;
    switch (status.toLowerCase()) {
      case 'ongoing':
        color = _green;
        break;
      case 'upcoming':
        color = AtlasColors.blue;
        break;
      case 'closed':
      case 'ended':
        color = AtlasColors.muted;
        break;
      default:
        color = _primary;
    }
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 5),
      decoration: BoxDecoration(
        color: AtlasColors.fill(color),
        borderRadius: BorderRadius.circular(20),
      ),
      child: Text(
        status.toUpperCase(),
        style: AtlasText.outfit(
          color: AtlasColors.ink(color),
          fontSize: 10.5,
          fontWeight: FontWeight.w800,
        ),
      ),
    );
  }

  Widget _eventDetailRow({required String label, required String value}) {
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
                fontSize: 12,
                fontWeight: FontWeight.w700,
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

  Widget _buildSummary() {
    if (_event['status'] != 'closed' || _event['attendanceFinalized'] != true) {
      return Container(
        width: double.infinity,
        padding: const EdgeInsets.all(16),
        decoration: BoxDecoration(
          color: AtlasColors.lightFill,
          borderRadius: BorderRadius.circular(16),
        ),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(
              'Attendance summary',
              style: AtlasText.outfit(
                color: _primary,
                fontSize: 16,
                fontWeight: FontWeight.w700,
              ),
            ),
            const SizedBox(height: 6),
            Text(
              'Totals are calculated when this event is closed. '
              'Individual attendance records remain available below.',
              style: AtlasText.poppins(color: AtlasColors.muted, fontSize: 12),
            ),
          ],
        ),
      );
    }
    if (_liveAttendance == null) {
      return const Center(child: CircularProgressIndicator());
    }
    final statuses = ['absent', 'present', 'inOnly', 'outOnly', 'excused'];
    final values = statuses.map(_eventCounter).toList();
    final total = values.fold<int>(
      0,
      (runningTotal, statusCount) => runningTotal + statusCount,
    );
    final labels = [
      'Absent',
      'Present',
      'In Only',
      'Out Only',
      'Excused',
      'Total',
    ];
    final colors = [_red, _green, _purple, _blue, _yellow, _primary];
    return Column(
      children: [
        for (int row = 0; row < 2; row++) ...[
          if (row > 0) const SizedBox(height: 8),
          Row(
            children: [
              for (int column = 0; column < 3; column++) ...[
                if (column > 0) const SizedBox(width: 8),
                Expanded(
                  child: _summaryItem(
                    label: labels[row * 3 + column],
                    value:
                        (row * 3 + column == 5
                                ? total
                                : values[row * 3 + column])
                            .toString(),
                    color: colors[row * 3 + column],
                  ),
                ),
              ],
            ],
          ),
        ],
      ],
    );
  }

  int _eventCounter(String field) {
    if (_liveAttendance != null) {
      return _liveCounts[field] ?? 0;
    }
    // The roster listener is the authority, including late submissions.
    // Parent event counters are only snapshots saved during closure.
    return 0;
  }

  Widget _summaryItem({
    required String label,
    required String value,
    required Color color,
  }) {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 4, vertical: 10),
      decoration: BoxDecoration(
        color: AtlasColors.fill(color),
        borderRadius: BorderRadius.circular(12),
      ),
      child: Column(
        children: [
          Text(
            value,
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
            style: AtlasText.poppins(color: AtlasColors.muted, fontSize: 10.5),
          ),
        ],
      ),
    );
  }

  Widget _attendanceSearchField() => Padding(
    padding: const EdgeInsets.only(bottom: 14),
    child: AtlasFieldShell(
      child: TextField(
        decoration: const InputDecoration(
          hintText: 'Search name, Student ID or status',
          prefixIcon: AtlasIcon(AtlasIcons.search_rounded),
          filled: true,
          fillColor: Colors.white,
        ),
        onChanged: (value) => setState(() {
          _attendanceSearch = value.trim().toLowerCase();
          _attendancePages.clear();
        }),
      ),
    ),
  );

  Widget _buildAttendanceCard() {
    return Container(
      width: double.infinity,
      padding: const EdgeInsets.fromLTRB(14, 18, 14, 18),
      decoration: _mainCardDecoration(),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(
            'STUDENT ATTENDANCE',
            style: AtlasText.outfit(
              color: _primary,
              fontSize: 18,
              fontWeight: FontWeight.w800,
              letterSpacing: 0.8,
            ),
          ),
          const SizedBox(height: 4),
          Text(
            'Select a student to view their profile or change their status.',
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
          _buildStudentList(_selectedAttendanceStatus),
        ],
      ),
    );
  }

  Widget _buildStudentList(String status) {
    if ((_loadingStatuses.contains(status) ||
            !_loadedStatuses.contains(status)) &&
        _recordsForStatus(status).isEmpty) {
      if (_statusErrors[status] == null) {
        return const Padding(
          padding: EdgeInsets.all(24),
          child: Center(child: CircularProgressIndicator(color: _primary)),
        );
      }
    }
    final error = _statusErrors[status];
    if (error != null) {
      return _buildErrorState(status: status, message: error);
    }
    final matches = _recordsForStatus(status).where((record) {
      if (_attendanceSearch.isEmpty) {
        return true;
      }
      return '${record.fullName} ${record.studentId} ${record.normalizedStatus}'
              .toLowerCase()
              .contains(_attendanceSearch) ||
          record.normalizedStatus.toLowerCase().contains(
            _attendanceSearch.replaceAll(' ', ''),
          );
    }).toList();
    final maxPage = matches.isEmpty
        ? 0
        : (matches.length - 1) ~/ _attendancePageSize;
    final page = math.min(_attendancePages[status] ?? 0, maxPage);
    final records = matches
        .skip(page * _attendancePageSize)
        .take(_attendancePageSize)
        .toList();
    final hasNext = (page + 1) * _attendancePageSize < matches.length;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        if (records.isEmpty) _buildEmptyState(status),
        for (final record in records) ...[
          _buildStudentCard(record),
          const SizedBox(height: 10),
        ],
        if (page > 0 || hasNext) ...[
          const SizedBox(height: 6),
          Row(
            children: [
              IconButton(
                tooltip: 'Previous 10 records',
                onPressed: page > 0 && !_isUpdating
                    ? () => _loadAttendance(status: status, page: page - 1)
                    : null,
                icon: const AtlasIcon(AtlasIcons.chevron_left_rounded),
              ),
              Expanded(
                child: Text(
                  'Page ${page + 1} · ${records.length} of up to 10 records',
                  textAlign: TextAlign.center,
                  style: AtlasText.poppins(fontSize: 11, color: _primary),
                ),
              ),
              IconButton(
                tooltip: 'Next 10 records',
                onPressed: hasNext && !_isUpdating
                    ? () => _loadAttendance(status: status, page: page + 1)
                    : null,
                icon: const AtlasIcon(AtlasIcons.chevron_right_rounded),
              ),
            ],
          ),
        ],
      ],
    );
  }

  Widget _buildStudentCard(_StudentAttendanceRecord record) {
    final status = record.normalizedStatus;
    final color = _statusColor(status);
    final textColor = status == 'excused' ? AtlasColors.amber : color;
    final updating = _updatingRecordId == record.attendanceDocumentId;
    final expanded = _expandedAttendanceIds.contains(
      record.attendanceDocumentId,
    );
    return Container(
      key: ValueKey<String>('attendance-${record.attendanceDocumentId}'),
      padding: const EdgeInsets.all(12),
      decoration: BoxDecoration(
        color: Colors.white,
        borderRadius: BorderRadius.circular(12),
        boxShadow: [AtlasShadows.accent(color)],
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Material(
                color: color.withValues(alpha: 0.18),
                borderRadius: BorderRadius.circular(12),
                child: InkWell(
                  onTap: _isUpdating ? null : () => _openStudentDetails(record),
                  borderRadius: BorderRadius.circular(12),
                  child: SizedBox(
                    width: 42,
                    height: 42,
                    child: Center(
                      child: Text(
                        record.initials,
                        style: AtlasText.outfit(
                          color: textColor,
                          fontSize: 16,
                          fontWeight: FontWeight.w800,
                        ),
                      ),
                    ),
                  ),
                ),
              ),
              const SizedBox(width: 10),
              Expanded(
                child: InkWell(
                  onTap: _isUpdating ? null : () => _openStudentDetails(record),
                  child: Padding(
                    padding: const EdgeInsets.symmetric(vertical: 2),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(
                          record.fullName,
                          style: AtlasText.outfit(
                            color: _primary,
                            fontSize: 14,
                            fontWeight: FontWeight.w700,
                          ),
                        ),
                        const SizedBox(height: 3),
                        Text(
                          record.studentId,
                          style: AtlasText.poppins(
                            color: AtlasColors.muted,
                            fontSize: 11,
                          ),
                        ),
                        const SizedBox(height: 5),
                        Text(
                          _statusLabel(status).toUpperCase(),
                          style: AtlasText.outfit(
                            color: textColor,
                            fontSize: 10.5,
                            fontWeight: FontWeight.w700,
                          ),
                        ),
                      ],
                    ),
                  ),
                ),
              ),
              IconButton(
                tooltip: 'Change attendance status',
                visualDensity: VisualDensity.compact,
                onPressed: _isUpdating
                    ? null
                    : () => _showStatusChoices(record),
                icon: updating
                    ? const SizedBox(
                        width: 16,
                        height: 16,
                        child: CircularProgressIndicator(strokeWidth: 2),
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
                visualDensity: VisualDensity.compact,
                onPressed: () => setState(() {
                  if (expanded) {
                    _expandedAttendanceIds.remove(record.attendanceDocumentId);
                  } else {
                    _expandedAttendanceIds.add(record.attendanceDocumentId);
                  }
                }),
                icon: AtlasIcon(
                  expanded
                      ? AtlasIcons.keyboard_arrow_up_rounded
                      : AtlasIcons.keyboard_arrow_down_rounded,
                  color: _primary,
                  size: 22,
                ),
              ),
            ],
          ),
          if (expanded) ...[
            const SizedBox(height: 10),
            const Divider(height: 1, color: AtlasColors.border),
            const SizedBox(height: 10),
            Text(
              '${record.yearLabel} · Section ${record.section}',
              style: AtlasText.poppins(color: _primary, fontSize: 11.5),
            ),
            const SizedBox(height: 8),
            Text(
              'Time in: ${_attendanceTimeLabel(record.attendanceData['timeIn'])}',
              style: AtlasText.poppins(color: AtlasColors.muted, fontSize: 11),
            ),
            const SizedBox(height: 6),
            Text(
              'Time out: ${_attendanceTimeLabel(record.attendanceData['timeOut'])}',
              style: AtlasText.poppins(color: AtlasColors.muted, fontSize: 11),
            ),
          ],
        ],
      ),
    );
  }

  String _attendanceTimeLabel(Object? value) {
    final date = _readDate(value);
    return date == null
        ? 'Not recorded'
        : '${_formatDate(date)} · ${_formatTime(date)}';
  }

  Widget _buildErrorState({String? status, String? message}) {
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
            message ?? _errorMessage ?? 'Unable to load attendance.',
            textAlign: TextAlign.center,
            style: AtlasText.poppins(color: _red, fontSize: 13.5),
          ),
          const SizedBox(height: 8),
          TextButton(
            onPressed: () {
              _loadAttendance(
                status: status ?? _selectedAttendanceStatus,
                force: true,
              );
            },
            child: const Text('TRY AGAIN'),
          ),
        ],
      ),
    );
  }

  Widget _buildEmptyState(String status) {
    return Center(
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 18, vertical: 34),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            AtlasIcon(
              AtlasIcons.people_outline_rounded,
              color: _statusColor(status).withValues(alpha: 0.65),
              size: 38,
            ),
            const SizedBox(height: 11),
            Text(
              'No ${_statusLabel(status).toLowerCase()} students',
              textAlign: TextAlign.center,
              style: AtlasText.outfit(
                color: _primary,
                fontSize: 17,
                fontWeight: FontWeight.w700,
              ),
            ),
            const SizedBox(height: 5),
            Text(
              'Students with this status will appear here.',
              textAlign: TextAlign.center,
              style: AtlasText.poppins(
                color: AtlasColors.muted,
                fontSize: 12.5,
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

  static String _formatDate(DateTime date) {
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

  static String _formatTime(DateTime date) {
    final hour = date.hour == 0
        ? 12
        : date.hour > 12
        ? date.hour - 12
        : date.hour;
    final minute = date.minute.toString().padLeft(2, '0');
    final period = date.hour >= 12 ? 'PM' : 'AM';
    return '$hour:$minute $period';
  }
}

class _StudentAttendanceRecord {
  const _StudentAttendanceRecord({
    required this.attendanceDocumentId,
    required this.studentUid,
    required this.attendanceData,
    required this.studentData,
  });
  final String attendanceDocumentId;
  final String studentUid;
  final Map<String, dynamic> attendanceData;
  final Map<String, dynamic> studentData;
  _StudentAttendanceRecord copyWith({Map<String, dynamic>? attendanceData}) {
    return _StudentAttendanceRecord(
      attendanceDocumentId: attendanceDocumentId,
      studentUid: studentUid,
      attendanceData: attendanceData ?? this.attendanceData,
      studentData: studentData,
    );
  }

  String get studentId {
    final value = studentData['studentId'] ?? attendanceData['studentId'];
    final text = value?.toString().trim() ?? '';
    return text.isEmpty ? 'No Student ID' : text;
  }

  String get fullName {
    final firstName = studentData['firstName']?.toString().trim() ?? '';
    final middleName = studentData['middleName']?.toString().trim() ?? '';
    final lastName = studentData['lastName']?.toString().trim() ?? '';
    final name = <String>[
      firstName,
      middleName,
      lastName,
    ].where((part) => part.isNotEmpty).join(' ');
    return name.isEmpty
        ? (attendanceData['studentName']?.toString().trim().isNotEmpty == true
              ? attendanceData['studentName'].toString()
              : 'Unknown Student')
        : name;
  }

  String get initials {
    final parts = fullName
        .split(RegExp(r'\s+'))
        .where((part) => part.isNotEmpty)
        .toList();
    if (parts.isEmpty) {
      return '?';
    }
    var result = parts.first.substring(0, 1).toUpperCase();
    if (parts.length > 1) {
      result += parts.last.substring(0, 1).toUpperCase();
    }
    return result;
  }

  String get section {
    final value =
        (studentData['section'] ?? attendanceData['section'])
            ?.toString()
            .trim() ??
        '';
    return value.isEmpty ? 'Unassigned' : value;
  }

  String get yearLabel {
    final value = studentData['yearLevel'] ?? attendanceData['yearLevel'];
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
      case 'excused':
      case 'excuse':
        return 'excused';
      case 'absent':
      default:
        return 'absent';
    }
  }
}

class _AttendanceUpdateException implements Exception {
  const _AttendanceUpdateException(this.message);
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

/// Owns its controller until the dialog route is fully removed.
class _TypedEventDeleteDialog extends StatefulWidget {
  const _TypedEventDeleteDialog({required this.eventName});
  final String eventName;
  @override
  State<_TypedEventDeleteDialog> createState() =>
      _TypedEventDeleteDialogState();
}

class _TypedEventDeleteDialogState extends State<_TypedEventDeleteDialog> {
  static const _primary = AtlasColors.primary;
  static const _red = AtlasColors.red;
  final _controller = TextEditingController();
  bool _focused = false;
  bool _closing = false;
  // Match the attached example: ignore surrounding spaces and letter case.
  bool get _confirmed => _controller.text.trim().toUpperCase() == 'CONFIRM';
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
                    color: AtlasColors.fill(_red),
                    borderRadius: BorderRadius.circular(16),
                  ),
                  child: const AtlasIcon(
                    AtlasIcons.delete_outline_rounded,
                    color: _red,
                    size: 29,
                  ),
                ),
                const SizedBox(height: 14),
                Text(
                  'Move event to Trash?',
                  textAlign: TextAlign.center,
                  style: AtlasText.outfit(
                    color: _primary,
                    fontSize: 21,
                    fontWeight: FontWeight.w700,
                  ),
                ),
                const SizedBox(height: 7),
                Text(
                  'Move “${widget.eventName}” and its attendance to Trash. '
                  'Student totals will be updated, and the data will be retained. '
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
                              fontSize: 13,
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

class _EventEditDialog extends StatefulWidget {
  const _EventEditDialog({required this.event, required this.eventName});
  final Map<String, dynamic> event;
  final String eventName;
  @override
  State<_EventEditDialog> createState() => _EventEditDialogState();
}

class _EventEditDialogState extends State<_EventEditDialog> {
  static const _primary = AtlasColors.primary;
  final _form = GlobalKey<FormState>();
  late final TextEditingController _name,
      _description,
      _location,
      _radius,
      _points,
      _latitude,
      _longitude;
  late DateTime _date;
  late TimeOfDay _time;
  LatLng? _point;
  String _locationChoice = 'existing';
  bool _customPointConfirmed = false;
  String? _locationError;
  bool get _custom => _locationChoice == 'custom';
  static const _presetLocations =
      <String, ({String name, double latitude, double longitude})>{
        'slsu_cc': (
          name: 'SLSU-CC',
          latitude: 10.2491970065916,
          longitude: 124.98360520639613,
        ),
        'it_building': (
          name: 'IT Building',
          latitude: 10.248995249201096,
          longitude: 124.98235221332436,
        ),
      };

  void _selectEditLocation(String? choice) {
    if (choice == null || choice == _locationChoice) {
      return;
    }
    setState(() {
      _locationChoice = choice;
      _locationError = null;
      if (choice == 'custom') {
        _customPointConfirmed = false;
        _location.text = 'Custom Location';
      } else if (_presetLocations.containsKey(choice)) {
        final preset = _presetLocations[choice]!;
        _location.text = preset.name;
        _point = LatLng(preset.latitude, preset.longitude);
        _latitude.text = preset.latitude.toStringAsFixed(12);
        _longitude.text = preset.longitude.toStringAsFixed(12);
        _customPointConfirmed = false;
      }
    });
    if (choice == 'custom') {
      _pickCustomLocation();
    }
  }

  String _text(List<String> fields) {
    for (final field in fields) {
      final value = widget.event[field];
      if (value != null && value.toString().trim().isNotEmpty) {
        return value.toString();
      }
    }
    return '';
  }

  DateTime? _readDate(Object? value) {
    if (value is Timestamp) {
      return value.toDate();
    }
    if (value is DateTime) {
      return value;
    }
    return DateTime.tryParse(value?.toString() ?? '');
  }

  @override
  void initState() {
    super.initState();
    _name = TextEditingController(text: widget.eventName);
    _description = TextEditingController(
      text: _text(['description', 'eventDescription']),
    );
    _location = TextEditingController(
      text: _text(['locationName', 'location', 'venue']),
    );
    _radius = TextEditingController(text: _text(['radiusMeters', 'radius']));
    _points = TextEditingController(text: _text(['pointsPerSignature']));
    _latitude = TextEditingController(text: _text(['latitude']));
    _longitude = TextEditingController(text: _text(['longitude']));
    _date =
        _readDate(widget.event['date']) ??
        _readDate(widget.event['startTime']) ??
        DateTime.now();
    _time = TimeOfDay.fromDateTime(
      _readDate(widget.event['startTime']) ?? _date,
    );
    final latitude = double.tryParse(
      widget.event['latitude']?.toString() ?? '',
    );
    final longitude = double.tryParse(
      widget.event['longitude']?.toString() ?? '',
    );
    if (latitude != null &&
        longitude != null &&
        latitude.isFinite &&
        longitude.isFinite &&
        latitude.abs() <= 90 &&
        longitude.abs() <= 180) {
      _point = LatLng(latitude, longitude);
    }
    if (widget.event['locationType'] == 'custom' ||
        widget.event['locationId'] == 'custom') {
      _locationChoice = 'custom';
      _customPointConfirmed = _point != null;
    } else {
      final currentName = _location.text.toLowerCase();
      for (final entry in _presetLocations.entries) {
        final preset = entry.value;
        final samePoint =
            _point != null &&
            (_point!.latitude - preset.latitude).abs() < 0.0000001 &&
            (_point!.longitude - preset.longitude).abs() < 0.0000001;
        if (widget.event['locationId'] == entry.key ||
            samePoint ||
            currentName == preset.name.toLowerCase() ||
            (entry.key == 'slsu_cc' && currentName == 'covered court')) {
          _locationChoice = entry.key;
          _location.text = preset.name;
          _point = LatLng(preset.latitude, preset.longitude);
          _latitude.text = preset.latitude.toStringAsFixed(12);
          _longitude.text = preset.longitude.toStringAsFixed(12);
          break;
        }
      }
    }
  }

  @override
  void dispose() {
    _name.dispose();
    _description.dispose();
    _location.dispose();
    _radius.dispose();
    _points.dispose();
    _latitude.dispose();
    _longitude.dispose();
    super.dispose();
  }

  String? _required(String? value) =>
      value == null || value.trim().isEmpty ? 'This field is required.' : null;
  void _save() {
    if (!_form.currentState!.validate()) {
      return;
    }
    if (_coordinateError(_latitude.text, 90) != null ||
        _coordinateError(_longitude.text, 180) != null ||
        (_custom && !_customPointConfirmed)) {
      setState(
        () =>
            _locationError = 'Select and confirm a valid location on the map.',
      );
      return;
    }
    Navigator.pop(context, <String, dynamic>{
      'eventName': _name.text.trim(),
      'description': _description.text.trim().isEmpty
          ? 'N/A'
          : _description.text.trim(),
      'locationName': _location.text.trim(),
      'locationType': _custom ? 'custom' : 'preset',
      if (_locationChoice != 'existing') 'locationId': _locationChoice,
      'latitude': double.parse(_latitude.text.trim()),
      'longitude': double.parse(_longitude.text.trim()),
      'radiusMeters': double.parse(_radius.text),
      'pointsPerSignature': int.parse(_points.text),
      'date': Timestamp.fromDate(DateTime(_date.year, _date.month, _date.day)),
      'startTime': Timestamp.fromDate(
        DateTime(_date.year, _date.month, _date.day, _time.hour, _time.minute),
      ),
    });
  }

  Widget _field(
    String label,
    TextEditingController controller,
    IconData icon,
    String? Function(String?) validator, {
    TextInputType keyboardType = TextInputType.text,
    int maxLines = 1,
  }) => _EventEditField(
    controller: controller,
    label: label,
    hint: 'Enter ${label.toLowerCase()}',
    icon: icon,
    validator: validator,
    keyboardType: keyboardType,
    maxLines: maxLines,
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
                          'EDIT EVENT DETAILS',
                          style: AtlasText.outfit(
                            color: _primary,
                            fontSize: 21,
                            fontWeight: FontWeight.w700,
                          ),
                        ),
                        const SizedBox(height: 5),
                        Text(
                          'Update the event information below.',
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
                      foregroundColor: _primary,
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
              _field('Event name', _name, AtlasIcons.event_outlined, _required),
              const SizedBox(height: 15),
              _field(
                'Description',
                _description,
                AtlasIcons.notes_outlined,
                (_) => null,
                maxLines: 3,
              ),
              const SizedBox(height: 15),
              _pickerField(
                'DATE',
                MaterialLocalizations.of(context).formatFullDate(_date),
                AtlasIcons.calendar_month_outlined,
                () async {
                  final picked = await showDatePicker(
                    context: context,
                    initialDate: _date,
                    firstDate: DateTime(2000),
                    lastDate: DateTime(2100),
                  );
                  if (picked != null && mounted) {
                    setState(() => _date = picked);
                  }
                },
              ),
              const SizedBox(height: 15),
              _pickerField(
                'START TIME',
                _time.format(context),
                AtlasIcons.schedule_outlined,
                () async {
                  final picked = await showTimePicker(
                    context: context,
                    initialTime: _time,
                  );
                  if (picked != null && mounted) {
                    setState(() => _time = picked);
                  }
                },
              ),
              const SizedBox(height: 15),
              AtlasFieldShell(
                child: DropdownButtonFormField<String>(
                  icon: const AtlasIcon(
                    AtlasIcons.keyboard_arrow_down_rounded,
                    color: AtlasColors.muted,
                    size: 20,
                  ),
                  initialValue: _locationChoice,
                  isExpanded: true,
                  decoration: const InputDecoration(
                    labelText: 'LOCATION',
                    filled: true,
                    fillColor: Colors.white,
                    prefixIcon: AtlasIcon(AtlasIcons.location_on_outlined),
                    border: OutlineInputBorder(),
                  ),
                  items: [
                    if (_locationChoice == 'existing')
                      DropdownMenuItem(
                        value: 'existing',
                        child: Text(
                          _location.text.isEmpty
                              ? 'Current location'
                              : _location.text,
                        ),
                      ),
                    const DropdownMenuItem(
                      value: 'slsu_cc',
                      child: Text('SLSU-CC (Covered Court)'),
                    ),
                    const DropdownMenuItem(
                      value: 'it_building',
                      child: Text('IT Building'),
                    ),
                    const DropdownMenuItem(
                      value: 'custom',
                      child: Text('Custom Location'),
                    ),
                  ],
                  onChanged: _selectEditLocation,
                ),
              ),
              if (_custom || _locationChoice == 'existing') ...[
                const SizedBox(height: 15),
                _field(
                  'Location name',
                  _location,
                  AtlasIcons.edit_location_alt_outlined,
                  _required,
                ),
              ],
              if (_custom) ...[
                const SizedBox(height: 10),
                SizedBox(
                  width: double.infinity,
                  child: AtlasActionShell(
                    child: FilledButton.icon(
                      onPressed: _pickCustomLocation,
                      icon: const AtlasIcon(AtlasIcons.map_outlined, size: 20),
                      label: Text(
                        'SELECT LOCATION ON MAP',
                        style: AtlasText.outfit(
                          fontSize: 10.5,
                          fontWeight: FontWeight.w700,
                        ),
                      ),
                      style: FilledButton.styleFrom(
                        backgroundColor: _primary,
                        foregroundColor: Colors.white,
                        minimumSize: const Size.fromHeight(52),
                        shape: RoundedRectangleBorder(
                          borderRadius: BorderRadius.circular(12),
                        ),
                      ),
                    ),
                  ),
                ),
              ],
              const SizedBox(height: 15),
              if (_locationError != null) ...[
                Text(
                  _locationError!,
                  style: AtlasText.poppins(color: Colors.red, fontSize: 12),
                ),
                const SizedBox(height: 15),
              ],
              _field(
                'Radius in meters',
                _radius,
                AtlasIcons.radar_outlined,
                (value) {
                  final n = double.tryParse(value ?? '');
                  return n == null || !n.isFinite || n <= 0 || n > 5000
                      ? 'Enter a radius from 1–5000 meters.'
                      : null;
                },
                keyboardType: const TextInputType.numberWithOptions(
                  decimal: true,
                ),
              ),
              const SizedBox(height: 15),
              _field(
                'Points per signature',
                _points,
                AtlasIcons.stars_outlined,
                (value) {
                  final n = int.tryParse(value ?? '');
                  return n == null || n <= 0
                      ? 'Enter positive whole-number points.'
                      : null;
                },
                keyboardType: TextInputType.number,
              ),
              const SizedBox(height: 22),
              SizedBox(
                width: double.infinity,
                child: AtlasActionShell(
                  child: FilledButton(
                    onPressed: _save,
                    style: FilledButton.styleFrom(
                      backgroundColor: _primary,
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
  String? _coordinateError(String? value, double limit) {
    final coordinate = double.tryParse(value?.trim() ?? '');
    return coordinate == null ||
            !coordinate.isFinite ||
            coordinate.abs() > limit
        ? 'Enter a valid coordinate from -$limit to $limit.'
        : null;
  }

  Widget _pickerField(
    String label,
    String value,
    IconData icon,
    VoidCallback onTap,
  ) => Column(
    crossAxisAlignment: CrossAxisAlignment.start,
    children: [
      Text(
        label,
        style: AtlasText.outfit(
          color: _primary,
          fontSize: 12,
          fontWeight: FontWeight.w700,
        ),
      ),
      const SizedBox(height: 7),
      SizedBox(
        width: double.infinity,
        child: OutlinedButton.icon(
          onPressed: onTap,
          icon: AtlasIcon(icon, size: 20),
          label: Align(alignment: Alignment.centerLeft, child: Text(value)),
          style: _pickerStyle.copyWith(
            minimumSize: const WidgetStatePropertyAll(Size.fromHeight(52)),
          ),
        ),
      ),
    ],
  );
  ButtonStyle get _pickerStyle => OutlinedButton.styleFrom(
    foregroundColor: _primary,
    minimumSize: const Size.fromHeight(46),
    side: const BorderSide(color: AtlasColors.lightBlue),
    textStyle: AtlasText.poppins(fontSize: 12, fontWeight: FontWeight.w600),
    shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(12)),
  );
  Future<void> _pickCustomLocation() async {
    return AtlasOperation.run(() async {
      final atlasAttempt = AtlasOperation.current;

      FocusManager.instance.primaryFocus?.unfocus();
      final latitude = double.tryParse(_latitude.text.trim());
      final longitude = double.tryParse(_longitude.text.trim());
      LatLng? selected =
          latitude != null &&
              longitude != null &&
              latitude.isFinite &&
              longitude.isFinite &&
              latitude.abs() <= 90 &&
              longitude.abs() <= 180
          ? LatLng(latitude, longitude)
          : _point;
      final initial = selected ?? const LatLng(10.249197, 124.983605);
      final point = await showDialog<LatLng>(
        context: context,
        barrierDismissible: false,
        barrierColor: Colors.black.withValues(alpha: .32),
        builder: (dialogContext) => StatefulBuilder(
          builder: (context, update) => AtlasDialog(
            backgroundColor: Colors.white,
            surfaceTintColor: Colors.transparent,
            insetPadding: const EdgeInsets.all(20),
            shape: RoundedRectangleBorder(
              borderRadius: BorderRadius.circular(20),
            ),
            child: ConstrainedBox(
              constraints: const BoxConstraints(maxWidth: 650),
              child: Padding(
                padding: const EdgeInsets.all(18),
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Text(
                      'SELECT LOCATION',
                      style: AtlasText.outfit(
                        fontSize: 21,
                        fontWeight: FontWeight.w600,
                        color: _primary,
                      ),
                    ),
                    const SizedBox(height: 8),
                    Text(
                      'Tap the map to place the event location. Drag to move and pinch to zoom.',
                      textAlign: TextAlign.center,
                      style: AtlasText.poppins(fontSize: 12.5),
                    ),
                    const SizedBox(height: 12),
                    SizedBox(
                      height: MediaQuery.sizeOf(context).height * 0.45,
                      child: ClipRRect(
                        borderRadius: BorderRadius.circular(12),
                        child: FlutterMap(
                          options: MapOptions(
                            initialCenter: initial,
                            initialZoom: 17,
                            onTap: (_, position) =>
                                update(() => selected = position),
                          ),
                          children: [
                            TileLayer(
                              urlTemplate: 'https://tile.openstreetmap.org/{z}/{x}/{y}.png',
                              userAgentPackageName: 'com.inc.atlas',
                            ),
                            if (selected != null)
                              MarkerLayer(
                                markers: [
                                  Marker(
                                    point: selected!,
                                    width: 44,
                                    height: 44,
                                    alignment: Alignment.topCenter,
                                    child: const AtlasIcon(
                                      AtlasIcons.location_pin,
                                      color: _primary,
                                      size: 44,
                                    ),
                                  ),
                                ],
                              ),
                            Align(
                              alignment: Alignment.bottomRight,
                              child: ColoredBox(
                                color: Colors.white,
                                child: Padding(
                                  padding: EdgeInsets.all(4),
                                  child: Text(
                                    '© OpenStreetMap contributors',
                                    style: AtlasText.poppins(fontSize: 10),
                                  ),
                                ),
                              ),
                            ),
                          ],
                        ),
                      ),
                    ),
                    const SizedBox(height: 10),
                    Text(
                      selected == null
                          ? 'No point selected.'
                          : '${selected!.latitude.toStringAsFixed(6)}, ${selected!.longitude.toStringAsFixed(6)}',
                      style: AtlasText.poppins(fontSize: 12.5),
                    ),
                    const SizedBox(height: 12),
                    Row(
                      children: [
                        Expanded(
                          child: OutlinedButton(
                            style: OutlinedButton.styleFrom(
                              foregroundColor: _primary,
                              minimumSize: const Size.fromHeight(48),
                              shape: RoundedRectangleBorder(
                                borderRadius: BorderRadius.circular(12),
                              ),
                            ),
                            onPressed: () => Navigator.pop(dialogContext),
                            child: Text(
                              'CANCEL',
                              style: AtlasText.outfit(
                                fontSize: 10.5,
                                fontWeight: FontWeight.w700,
                              ),
                            ),
                          ),
                        ),
                        const SizedBox(width: 10),
                        Expanded(
                          child: AtlasActionShell(
                            child: FilledButton(
                              style: FilledButton.styleFrom(
                                backgroundColor: _primary,
                                foregroundColor: Colors.white,
                                minimumSize: const Size.fromHeight(48),
                                shape: RoundedRectangleBorder(
                                  borderRadius: BorderRadius.circular(12),
                                ),
                              ),
                              onPressed: selected == null
                                  ? null
                                  : () =>
                                        Navigator.pop(dialogContext, selected),
                              child: Text(
                                'CONFIRM',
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
                  ],
                ),
              ),
            ),
          ),
        ),
      );
      atlasAttempt?.check();
      if (mounted && point != null) {
        setState(() {
          _point = point;
          _customPointConfirmed = true;
          _locationError = null;
          _latitude.text = point.latitude.toStringAsFixed(12);
          _longitude.text = point.longitude.toStringAsFixed(12);
        });
      }
    });
  }
}

class _EventEditField extends StatefulWidget {
  const _EventEditField({
    required this.controller,
    required this.label,
    required this.hint,
    required this.icon,
    required this.validator,
    this.keyboardType = TextInputType.text,
    this.maxLines = 1,
  });
  final TextEditingController controller;
  final String label;
  final String hint;
  final IconData icon;
  final String? Function(String?) validator;
  final TextInputType keyboardType;
  final int maxLines;
  @override
  State<_EventEditField> createState() => _EventEditFieldState();
}

class _EventEditFieldState extends State<_EventEditField> {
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
                keyboardType: widget.keyboardType,
                maxLines: widget.maxLines,
                textCapitalization: TextCapitalization.none,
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
