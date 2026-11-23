import 'atlas_student_records.dart';
import 'atlas_service_points.dart';
import 'atlas_attendance_reservation.dart';
import 'atlas_operation.dart';
import 'atlas_write_patch.dart';
import 'atlas_event_finalizer.dart';

import 'dart:async';
import 'dart:io';
import 'dart:convert';
import 'dart:math';

import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:firebase_auth/firebase_auth.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';

class AttendanceUnconfirmed implements Exception {
  const AttendanceUnconfirmed();
}

/// Account-scoped durable requests. Retry never changes the request identity.
class AtlasAttendanceSubmission {
  static const _storage = FlutterSecureStorage();
  static String _key(String uid, String eventId, String action) =>
      'atlas_attendance_${base64Url.encode(utf8.encode('$uid/$eventId/$action'))}';

  static Future<Map<String, dynamic>?> pending(
    String uid,
    String eventId,
    String action,
  ) async {
    final atlasAttempt = AtlasOperation.current;

    final saved = await _storage.read(key: _key(uid, eventId, action));
    atlasAttempt?.check();
    if (saved == null) {
      return null;
    }
    final data = jsonDecode(saved) as Map<String, dynamic>;
    if (data['uid'] != uid ||
        data['eventId'] != eventId ||
        data['action'] != action ||
        data['studentId'] is! String ||
        data['requestId'] is! String) {
      throw StateError('The saved attendance request is invalid.');
    }
    return data;
  }

  /// Preserve unconfirmed uploads, but classify expired online reservations
  /// before an old request ID is reused. Offline requests use a separate store.
  static Future<Map<String, dynamic>?> pendingForOnlineRetry(
    String uid,
    String eventId,
    String action,
  ) async {
    final attempt = AtlasOperation.current;
    final saved = await pending(uid, eventId, action);
    attempt?.check();
    if (saved == null || saved['rejected'] == true) {
      return saved;
    }
    if (_inFlight.containsKey(_key(uid, eventId, action))) {
      throw const AttendanceUnconfirmed();
    }
    if (FirebaseAuth.instance.currentUser?.uid != uid) {
      throw StateError('Your account changed. Sign in again.');
    }
    final db = FirebaseFirestore.instance;
    final studentId = (saved['studentId'] as String).trim().toUpperCase();
    final snapshots = await Future.wait([
      db
          .collection('events')
          .doc(eventId)
          .collection('attendance')
          .doc(studentId)
          .get(const GetOptions(source: Source.server)),
      AtlasAttendanceReservation.reference(
        db,
        eventId,
        studentId,
        action,
      ).get(const GetOptions(source: Source.server)),
    ]);
    attempt?.check();
    if (FirebaseAuth.instance.currentUser?.uid != uid) {
      throw StateError('Your account changed. Sign in again.');
    }
    final record = snapshots[0].data();
    final timeField = action == 'signIn' ? 'timeIn' : 'timeOut';
    if (record?['uid'] == uid && record?[timeField] is Timestamp) {
      // A confirmed attendance record must never be replaced by another scan.
      await _storage.delete(key: _key(uid, eventId, action));
      throw StateError(
        action == 'signIn'
            ? 'You already have a sign-in record for this event.'
            : 'You already have a sign-out record for this event.',
      );
    }
    final marker = snapshots[1].data();
    final expiredOnline =
        marker?['uid'] == uid &&
        marker?['requestId'] == saved['requestId'] &&
        marker?['onlineAttempt'] == true &&
        marker?['state'] == 'pending' &&
        marker?['createdAt'] is Timestamp &&
        !AtlasAttendanceReservation.live(
          marker,
          saved['requestId'] as String,
          uid,
          DateTime.now(),
        );
    if (!expiredOnline) {
      return saved;
    }
    final rejected = <String, dynamic>{
      ...saved,
      'rejected': true,
      'rejectionReason': 'This attendance attempt expired. Start again while attendance is open.',
    };
    await _storage.write(
      key: _key(uid, eventId, action),
      value: jsonEncode(rejected),
    );
    attempt?.check();
    return rejected;
  }

  /// Only definite rejection can be discarded. Unknown network outcomes retain
  /// their request ID until the server confirms the outcome.
  static Future<void> discardRejected(
    String uid,
    String eventId,
    String action,
  ) async {
    final key = _key(uid, eventId, action);
    if (_inFlight.containsKey(key)) {
      throw StateError('Wait for the current attempt to finish.');
    }
    final saved = await pending(uid, eventId, action);
    if (saved == null) {
      return;
    }
    if (saved['rejected'] != true) {
      throw StateError(
        'This upload is not confirmed yet. Retry it before starting a new scan.',
      );
    }
    if (FirebaseAuth.instance.currentUser?.uid != uid) {
      throw StateError('Your account changed. Sign in again.');
    }
    final db = FirebaseFirestore.instance;
    final studentId = (saved['studentId'] as String).trim().toUpperCase();
    final attendanceRef = db
        .collection('events')
        .doc(eventId)
        .collection('attendance')
        .doc(studentId);
    final markerRef = AtlasAttendanceReservation.reference(
      db,
      eventId,
      studentId,
      action,
    );
    // Checking attendance and cancelling the old marker in one transaction
    // prevents an outstanding attendance write from racing local cleanup.
    final recorded = await db.runTransaction<bool>((tx) async {
      if (FirebaseAuth.instance.currentUser?.uid != uid) {
        throw StateError('Your account changed. Sign in again.');
      }
      final snapshots = await Future.wait([
        tx.get(attendanceRef),
        tx.get(markerRef),
      ]);
      final record = snapshots[0].data();
      final timeField = action == 'signIn' ? 'timeIn' : 'timeOut';
      if (record?['uid'] == uid && record?[timeField] is Timestamp) {
        return true;
      }
      final marker = snapshots[1].data();
      if (marker?['requestId'] == saved['requestId']) {
        if (marker?['uid'] != uid || marker?['onlineAttempt'] != true) {
          throw StateError(
            'This request cannot be replaced. Contact an administrator.',
          );
        }
        if (marker?['state'] == 'completed') {
          throw StateError('Attendance is being confirmed. Retry shortly.');
        }
        if (marker?['state'] == 'pending') {
          tx.update(markerRef, {'state': 'cancelled'});
        }
      }
      return false;
    });
    if (FirebaseAuth.instance.currentUser?.uid != uid) {
      throw StateError('Your account changed. Sign in again.');
    }
    await _storage.delete(key: key);
    if (recorded) {
      throw StateError(
        action == 'signIn'
            ? 'You already have a sign-in record for this event.'
            : 'You already have a sign-out record for this event.',
      );
    }
  }

  static final _inFlight = <String, Future<Map<String, dynamic>>>{};
  static final _progressListeners =
      <String, Set<void Function(String, double?)>>{};

  static Future<Map<String, dynamic>> submit({
    required String uid,
    required String studentId,
    required String eventId,
    required String action,
    DateTime? capturedAt,
    String? reservationRequestId,
    void Function(String message, double? progress)? onProgress,
  }) async {
    final atlasAttempt = AtlasOperation.current;

    final key = _key(uid, eventId, action);
    final listeners = _progressListeners.putIfAbsent(key, () => {});
    if (onProgress != null) {
      atlasAttempt?.check();
      listeners.add(onProgress);
    }
    void report(String message, double? value) {
      for (final listener in [...?_progressListeners[key]]) {
        try {
          listener(message, value);
        } catch (error) {
          debugPrint('Attendance progress listener failed: $error');
        }
      }
    }

    try {
      var running = _inFlight[key];
      if (running == null) {
        running = () async {
          try {
            return await _submitSavedRequest(
              uid: uid,
              studentId: studentId,
              eventId: eventId,
              action: action,
              capturedAt: capturedAt,
              reservationRequestId: reservationRequestId,
              report: report,
            );
          } finally {
            _inFlight.remove(key);
          }
        }();
        atlasAttempt?.check();
        _inFlight[key] = running;
      }
      return await running;
    } finally {
      if (onProgress != null) {
        listeners.remove(onProgress);
      }
      if (listeners.isEmpty) {
        _progressListeners.remove(key);
      }
    }
  }

  static Future<Map<String, dynamic>> _submitSavedRequest({
    required String uid,
    required String studentId,
    required String eventId,
    required String action,
    required DateTime? capturedAt,
    required String? reservationRequestId,
    required void Function(String, double?) report,
  }) async {
    final atlasAttempt = AtlasOperation.current;

    final auth = FirebaseAuth.instance;
    final initialUser = auth.currentUser;
    if (initialUser == null || initialUser.uid != uid) {
      throw StateError('Your session changed. Please sign in again.');
    }
    report('Saving your verified request on this phone…', .10);
    final key = _key(uid, eventId, action);
    final saved = await pending(uid, eventId, action);
    atlasAttempt?.check();
    if (saved != null && saved['studentId'] != studentId) {
      throw StateError('The saved request belongs to another student.');
    }
    final effectiveCapture = saved == null
        ? capturedAt?.toUtc()
        : DateTime.tryParse(saved['capturedAt']?.toString() ?? '')?.toUtc();
    if (effectiveCapture == null) {
      throw StateError('Capture time is missing. Please scan your face again.');
    }
    final requestId =
        saved?['requestId'] as String? ??
        reservationRequestId ??
        base64Url
            .encode(List<int>.generate(24, (_) => Random.secure().nextInt(256)))
            .replaceAll('=', '');
    if (saved == null) {
      await _storage.write(
        key: key,
        value: jsonEncode({
          'uid': uid,
          'studentId': studentId,
          'eventId': eventId,
          'action': action,
          'requestId': requestId,
          'capturedAt': effectiveCapture.toIso8601String(),
        }),
      );
      atlasAttempt?.check();
    }

    Future<Map<String, dynamic>?> check() async {
      if (auth.currentUser?.uid != uid) {
        throw StateError('Your session changed. Please sign in again.');
      }
      final snapshot = await AtlasOperation.wait(
        FirebaseFirestore.instance
            .collection('events')
            .doc(eventId)
            .collection('attendance')
            .doc(studentId)
            .get(const GetOptions(source: Source.server))
            .timeout(const Duration(seconds: 8)),
        atlasAttempt,
      );
      atlasAttempt?.check();
      final data = snapshot.data();
      final idField = action == 'signIn'
          ? 'signInRequestId'
          : 'signOutRequestId';
      final timeField = action == 'signIn' ? 'timeIn' : 'timeOut';
      if (data?['uid'] != uid ||
          data?[idField] != requestId ||
          data?[timeField] is! Timestamp) {
        return null;
      }
      return {
        'success': true,
        'eventId': eventId,
        'studentId': studentId,
        'message': 'Attendance recorded successfully.',
      };
    }

    Future<Map<String, dynamic>> confirmed(Map<String, dynamic> result) async {
      report('Attendance confirmed by the server.', 1);
      // A local cleanup failure must never turn a confirmed write into failure.
      try {
        atlasAttempt?.check();
        await AtlasOperation.wait(
          _storage.delete(key: key).timeout(const Duration(seconds: 2)),
          atlasAttempt,
        );
        atlasAttempt?.check();
      } catch (error) {
        debugPrint(
          'Attendance confirmed; pending-request cleanup failed: $error',
        );
      }
      return result;
    }

    const networkCodes = {
      'unavailable',
      'deadline-exceeded',
      'network-request-failed',
    };
    final elapsed = Stopwatch()..start();
    for (var attempt = 0; attempt < 3; attempt++) {
      try {
        final user = auth.currentUser;
        if (user == null || user.uid != uid) {
          throw StateError('Your session changed. Please sign in again.');
        }
        report('Checking your signed-in account…', .25);
        // Native Auth still supplies a valid session token. Attendance rules
        // authorize the active student profile rather than email_verified.
        await AtlasOperation.wait(
          user.getIdTokenResult().timeout(const Duration(seconds: 15)),
          atlasAttempt,
        );
        atlasAttempt?.check();
        if (auth.currentUser?.uid != uid) {
          throw StateError('Your session changed. Please sign in again.');
        }
        if (saved != null || attempt > 0) {
          report('Checking whether this attendance was already saved…', .40);
          try {
            final existing = await check();
            atlasAttempt?.check();
            if (existing != null) {
              return await confirmed(existing);
            }
          } catch (error) {
            final transient =
                error is TimeoutException ||
                error is SocketException ||
                (error is FirebaseException &&
                    networkCodes.contains(error.code));
            if (!transient) {
              rethrow;
            }
            // Replaying the same request ID is safe even if the confirmation
            // read is slow: the transaction itself checks this ID before writes.
          }
        }
        report('Reserving your student ID before attendance upload…', .45);
        await AtlasAttendanceReservation.begin(
          db: FirebaseFirestore.instance,
          uid: uid,
          studentId: studentId.trim().toUpperCase(),
          eventId: eventId,
          action: action,
          requestId: requestId,
          capturedAt: effectiveCapture,
          onlineAttempt: true,
        );
        atlasAttempt?.check();
        report('Saving attendance and updating the required totals…', null);
        final result = await _writeAttendanceDirectly(
          uid: uid,
          studentId: studentId,
          eventId: eventId,
          action: action,
          requestId: requestId,
          capturedAt: effectiveCapture,
        );
        atlasAttempt?.check();
        return await confirmed(result);
      } catch (error) {
        final isNetwork =
            error is TimeoutException ||
            error is SocketException ||
            (error is FirebaseException && networkCodes.contains(error.code));
        final closureConflict =
            error is FirebaseException &&
            error.code == 'permission-denied' &&
            await AtlasAttendanceReservation.mayRetryClosureConflict(
              db: FirebaseFirestore.instance,
              uid: uid,
              eventId: eventId,
              studentId: studentId.trim().toUpperCase(),
              action: action,
              requestId: requestId,
            );
        final isBusy =
            closureConflict ||
            (error is FirebaseException && error.code == 'aborted');
        if (!isNetwork && !isBusy) {
          final reason = error is StateError ? error.message.toString() : '';
          final definite =
              reason.contains('attendance attempt expired') ||
              reason.contains('No new attempts can start') ||
              reason.contains('capture was outside') ||
              reason.contains('captured before') ||
              reason.contains('captured after') ||
              reason.contains('capture time is ahead') ||
              reason.contains('event was not found') ||
              reason.contains('active student account could not be verified');
          if (definite) {
            try {
              await _storage.write(
                key: key,
                value: jsonEncode({
                  'uid': uid,
                  'studentId': studentId,
                  'eventId': eventId,
                  'action': action,
                  'requestId': requestId,
                  'capturedAt': effectiveCapture.toIso8601String(),
                  'rejected': true,
                  'rejectionReason': reason,
                }),
              );
            } catch (_) {
              /* Keep the original rejection visible. */
            }
          }
          unawaited(
            AtlasAttendanceReservation.cancel(
              db: FirebaseFirestore.instance,
              uid: uid,
              eventId: eventId,
              studentId: studentId.trim().toUpperCase(),
              action: action,
              requestId: requestId,
            ),
          );
          rethrow;
        }
        // A lost response does not prove that the atomic write failed.
        report('Checking the server for attendance confirmation…', null);
        try {
          final existing = await check();
          atlasAttempt?.check();
          if (existing != null) {
            return await confirmed(existing);
          }
        } catch (confirmationError) {
          if (confirmationError is StateError) {
            rethrow;
          }
          if (confirmationError is FirebaseException &&
              !networkCodes.contains(confirmationError.code) &&
              confirmationError.code != 'aborted') {
            rethrow;
          }
        }
        if (attempt == 2 || elapsed.elapsed > const Duration(seconds: 80)) {
          if (isBusy) {
            rethrow;
          }
          throw const AttendanceUnconfirmed();
        }
        report(
          isBusy
              ? 'Attendance is busy. Retrying safely…'
              : 'Connection is slow. Retrying the same request…',
          null,
        );
        await Future<void>.delayed(
          Duration(
            milliseconds: (1000 * (1 << attempt)) + Random().nextInt(500),
          ),
        );
        atlasAttempt?.check();
      }
    }
    throw const AttendanceUnconfirmed();
  }

  static Future<Map<String, dynamic>> _writeAttendanceDirectly({
    required String uid,
    required String studentId,
    required String eventId,
    required String action,
    required String requestId,
    required DateTime capturedAt,
  }) async {
    final atlasAttempt = AtlasOperation.current;

    if (action != 'signIn' && action != 'signOut') {
      throw StateError('Invalid attendance action.');
    }
    final db = FirebaseFirestore.instance;
    final normalizedStudentId = studentId.trim().toUpperCase();
    final userRef = db.collection('users').doc(uid);
    final studentRef = (await AtlasStudentRecords.reference(db, uid));
    final mappingRef = db.collection('student_ids').doc(normalizedStudentId);
    final eventRef = db.collection('events').doc(eventId);
    final reservationRef = AtlasAttendanceReservation.reference(
      db,
      eventId,
      normalizedStudentId,
      action,
    );
    final attendanceRef = eventRef
        .collection('attendance')
        .doc(normalizedStudentId);

    try {
      return await db.runTransaction(
        (transaction) async {
          Future<DocumentSnapshot<Map<String, dynamic>>> read(
            DocumentReference<Map<String, dynamic>> ref,
          ) async {
            try {
              return await AtlasOperation.wait(
                transaction.get(ref),
                atlasAttempt,
              );
            } on FirebaseException catch (error) {
              debugPrint(
                'ATLAS attendance read failed: ${ref.path}; ${error.code}',
              );
              rethrow;
            }
          }

          final snapshots = await Future.wait([
            read(userRef),
            read(studentRef),
            read(mappingRef),
            read(eventRef),
            read(attendanceRef),
            read(reservationRef),
            read(db.collection('excuseLetters').doc('${eventId}_$uid')),
          ]);
          atlasAttempt?.check();
          final user = snapshots[0].data() ?? <String, dynamic>{};
          final student = snapshots[1].data() ?? <String, dynamic>{};
          final mapping = snapshots[2].data() ?? <String, dynamic>{};
          final event = snapshots[3].data() ?? <String, dynamic>{};
          final current = snapshots[4].data() ?? <String, dynamic>{};
          if (!snapshots[0].exists ||
              user['role'] != 'student' ||
              user['isActive'] != true ||
              !snapshots[1].exists ||
              student['accountStatus'] != 'active' ||
              student['studentId']?.toString().trim().toUpperCase() !=
                  normalizedStudentId ||
              mapping['uid'] != uid) {
            throw StateError(
              'This active student account could not be verified.',
            );
          }
          if (!snapshots[3].exists) {
            throw StateError('The event was not found.');
          }

          final requestField = action == 'signIn'
              ? 'signInRequestId'
              : 'signOutRequestId';
          final timeField = action == 'signIn' ? 'timeIn' : 'timeOut';
          if (current['uid'] == uid &&
              current[requestField] == requestId &&
              current[timeField] is Timestamp) {
            return {
              'success': true,
              'eventId': eventId,
              'studentId': normalizedStudentId,
              'attendanceStatus': current['attendanceStatus'] ?? 'inOnly',
              'message': 'Attendance recorded successfully.',
            };
          }
          if (snapshots[4].exists &&
              current['uid'] != null &&
              current['uid'] != uid) {
            throw StateError(
              'The attendance record belongs to another account.',
            );
          }
          final letter = snapshots[6].data();
          if (letter != null && letter['status'] != 'rejected') {
            throw StateError(
              'A pending or accepted excuse letter prevents attendance submission.',
            );
          }
          final statusBefore = AtlasEventFinalizer.attendanceStatusOf(current);
          if (statusBefore == 'present') {
            throw StateError('You are already marked present for this event.');
          }
          if ((action == 'signIn' && statusBefore == 'inOnly') ||
              (action == 'signOut' && statusBefore == 'outOnly')) {
            throw StateError(
              action == 'signIn'
                  ? 'You already have a sign-in record for this event.'
                  : 'You already have a sign-out record for this event.',
            );
          }
          final reservation = snapshots[5].data();
          final reserved = AtlasAttendanceReservation.live(
            reservation,
            requestId,
            uid,
            DateTime.now(),
          );
          if (!reserved) {
            throw StateError(
              'This attendance attempt expired. Start again while attendance is open.',
            );
          }
          _validateCaptureWindow(event, action, capturedAt, reserved: reserved);
          final closed =
              event['status'] == 'closed' &&
              const {'finalizing', 'closed'}.contains(event['attendancePhase']);
          final capturedTimestamp = Timestamp.fromDate(capturedAt);

          final now = FieldValue.serverTimestamp();
          final oldStatus = snapshots[4].exists
              ? (_validStatus(current['appliedStatus'])
                    ? current['appliedStatus'] as String
                    : statusBefore)
              : null;
          final hasOtherSignature = action == 'signIn'
              ? statusBefore == 'outOnly'
              : statusBefore == 'inOnly';
          final completesWithoutSignOut =
              closed && event['noSignOut'] == true && action == 'signIn';
          final nextStatus = (hasOtherSignature || completesWithoutSignOut)
              ? 'present'
              : action == 'signIn'
              ? 'inOnly'
              : 'outOnly';
          final nextPoints = closed ? _pointsForStatus(event, nextStatus) : 0;
          final oldPoints = _number(
            current['appliedServicePoints'] ?? current['servicePoints'],
          );
          final updatedStudent = AtlasEventFinalizer.studentCounterChanges(
            student,
            oldStatus: oldStatus,
            nextStatus: nextStatus,
            oldPoints: oldPoints,
            nextPoints: nextPoints,
          );
          atlasAttempt?.check();
          final attendance = <String, dynamic>{
            'eventId': eventId,
            'uid': uid,
            'studentId': normalizedStudentId,
            'attendanceStatus': nextStatus,
            'manualStatus': FieldValue.delete(),
            'faceVerified': true,
            'faceVerifiedAt': capturedTimestamp,
            'onlineAttendanceAction': action,
            'onlineCapturedAt': capturedTimestamp,
            'attendanceSource': 'online',
            'studentTotalsApplied': true,
            'appliedStatus': nextStatus,
            'appliedServicePoints': nextPoints,
            'pointsFinalized': closed,
            'pointsFinalizedAt': closed ? now : FieldValue.delete(),
            'servicePoints': nextPoints,
            requestField: requestId,
            timeField: capturedTimestamp,
            'creditedTimeIn':
                action == 'signOut' &&
                hasOtherSignature &&
                current['timeIn'] is! Timestamp,
            'creditedTimeOut':
                completesWithoutSignOut ||
                action == 'signIn' &&
                    hasOtherSignature &&
                    current['timeOut'] is! Timestamp,
            'updatedAt': now,
          };
          if (!snapshots[4].exists) {
            attendance.addAll({
              'timeIn': action == 'signIn' ? capturedTimestamp : null,
              'timeOut': action == 'signOut' ? capturedTimestamp : null,
              'createdAt': now,
            });
          }
          // Preserve only the opposite signature justified by its current status.
          // An overwritten absent/excused/manual record must not retain stale times.
          attendance[action == 'signIn'
              ? 'timeOut'
              : 'timeIn'] = hasOtherSignature
              ? current[action == 'signIn' ? 'timeOut' : 'timeIn']
              : null;
          if (snapshots[4].exists && !current.containsKey('createdAt')) {
            attendance['createdAt'] = null;
          }
          if (!current.containsKey('manualStatus')) {
            attendance.remove('manualStatus');
          }
          atlasAttempt?.check();
          transaction.set(
            attendanceRef,
            AtlasWritePatch.changed(current, attendance),
            SetOptions(merge: true),
          );

          atlasAttempt?.check();
          transaction.update(studentRef, {
            ...updatedStudent,
            'lastAttendanceEventId': eventId,
            'updatedAt': now,
          });
          if (reservation?['requestId'] == requestId &&
              reservation?['state'] == 'pending') {
            atlasAttempt?.check();
            transaction.update(reservationRef, {'state': 'completed'});
          }

          return {
            'success': true,
            'eventId': eventId,
            'studentId': normalizedStudentId,
            'attendanceStatus': nextStatus,
            'message': nextStatus == 'present'
                ? 'Attendance recorded. Your status is Present.'
                : nextStatus == 'inOnly'
                ? 'Sign-in recorded. Your status is In Only.'
                : 'Sign-out recorded. Your status is Out Only.',
          };
        },
        timeout: const Duration(seconds: 45),
        maxAttempts: 5,
      );
    } on FirebaseException catch (error) {
      debugPrint(
        'ATLAS attendance transaction failed: ${error.code}; '
        'event=$eventId; action=$action',
      );
      rethrow;
    }
  }

  static void _validateCaptureWindow(
    Map<String, dynamic> event,
    String action,
    DateTime capturedAt, {
    bool reserved = false,
  }) {
    final closed =
        event['status'] == 'closed' &&
        const {'finalizing', 'closed'}.contains(event['attendancePhase']);
    final phase = event['attendancePhase'];
    final phaseAllowed =
        event['status'] == 'ongoing' &&
        (action == 'signIn'
            ? const [
                'signInOpen',
                'signInClosed',
                'signOutOpen',
              ].contains(phase)
            : phase == 'signOutOpen');
    if ((phase == 'finalizing' && !reserved) ||
        (!closed && !phaseAllowed && !reserved)) {
      throw StateError('Attendance is not available for this event.');
    }
    final points = event['pointsPerSignature'];
    if (points is! num ||
        !points.isFinite ||
        points <= 0 ||
        points != points.toInt()) {
      throw StateError('The event servicing points need administrator review.');
    }
    if (action == 'signOut' && event['noSignOut'] == true) {
      throw StateError('This event does not require sign-out.');
    }
    final start = action == 'signIn'
        ? event['eventStartedAt']
        : (event['outStart'] ?? event['signOutStart']);
    final end = action == 'signIn'
        ? (event['signInCutoff'] ??
              (closed ? (event['eventClosedAt'] ?? event['endTime']) : null))
        : (event['eventClosedAt'] ?? event['endTime']);
    if (start is! Timestamp || (closed && end is! Timestamp)) {
      throw StateError('The event attendance times need administrator review.');
    }
    if (capturedAt.isAfter(DateTime.now())) {
      throw StateError('Check automatic date and time, then retry.');
    }
    if (capturedAt.isBefore(start.toDate()) ||
        (!reserved && end is Timestamp && capturedAt.isAfter(end.toDate()))) {
      throw StateError(
        action == 'signIn'
            ? 'Your capture was outside the sign-in time.'
            : 'Your capture was outside the sign-out time.',
      );
    }
  }

  static num _pointsForStatus(Map<String, dynamic> event, String status) =>
      AtlasServicePoints.forStatus(
        status,
        _number(event['pointsPerSignature']),
        event['noSignOut'] == true,
      );

  static bool _validStatus(Object? value) => const {
    'absent',
    'present',
    'inOnly',
    'outOnly',
    'excused',
  }.contains(value);

  static num _number(Object? value) => AtlasServicePoints.read(value);
}
