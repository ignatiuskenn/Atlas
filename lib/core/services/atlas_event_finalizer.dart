import 'atlas_face_policy.dart';
import 'atlas_roster_service.dart';
import 'atlas_student_records.dart';
import 'atlas_closure_lease.dart';
import 'atlas_gps_policy.dart';
import 'atlas_gps_sampling.dart';
import 'atlas_service_points.dart';
import 'atlas_attendance_reservation.dart';
import 'atlas_operation.dart';
import 'atlas_write_patch.dart';
import 'atlas_audit.dart';

import 'dart:math';
import 'dart:developer' as developer;
import 'dart:async';
import 'dart:io';

import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:firebase_auth/firebase_auth.dart';

/// Finalizes an event from an administrator's device using direct Firestore
/// transactions. The operation is idempotent, so it can be resumed safely.
class AtlasEventFinalizer {
  AtlasEventFinalizer({FirebaseFirestore? firestore, FirebaseAuth? auth})
    : _db = firestore ?? FirebaseFirestore.instance,
      _auth = auth ?? FirebaseAuth.instance;

  final FirebaseFirestore _db;
  final FirebaseAuth _auth;

  Future<void> closeEvent({
    required String eventId,
    required bool noSignOut,
    void Function(int processed, int total)? onProgress,
  }) async {
    return AtlasOperation.run(() async {
      final atlasAttempt = AtlasOperation.current;
      AtlasOperation.describe(
        'Closing event',
        'Checking administrator access and reserving the closure window…',
      );

      final uid = _auth.currentUser?.uid;
      if (uid == null) {
        throw StateError('You must be logged in.');
      }

      final closureClock = Stopwatch()..start();
      var stageStarted = 0;
      void logStage(String stage) {
        final elapsed = closureClock.elapsedMilliseconds;
        developer.log(
          'event=$eventId stage=$stage elapsedMs=${elapsed - stageStarted} totalMs=$elapsed',
          name: 'ATLAS.closure',
        );
        stageStarted = elapsed;
      }

      final lease = await AtlasClosureLease.acquire(_db, eventId, uid);
      if (lease == null) {
        return;
      }
      try {
        final eventRef = _db.collection('events').doc(eventId);
        final adminRef = _db.collection('users').doc(uid);
        final auditActor = await AtlasAudit.actor(_db, uid);
        atlasAttempt?.check();
        final phaseAudit = _db.collection('audit_logs').doc();
        var shouldSkip = false;
        var effectiveNoSignOut = noSignOut;
        atlasAttempt?.check();
        await _db.runTransaction((transaction) async {
          await lease.check(transaction);
          final snapshots = await AtlasOperation.wait(
            Future.wait([transaction.get(adminRef), transaction.get(eventRef)]),
            atlasAttempt,
          );
          atlasAttempt?.check();
          final admin = snapshots[0].data() ?? <String, dynamic>{};
          final event = snapshots[1].data() ?? <String, dynamic>{};
          if (admin['isActive'] != true ||
              !const {'admin', 'superAdmin'}.contains(admin['role'])) {
            throw StateError('Only an active administrator may close events.');
          }
          if (!snapshots[1].exists) {
            throw StateError('The event was not found.');
          }
          if (event['status'] == 'closed' &&
              event['attendanceFinalized'] == true) {
            shouldSkip = true;
            return;
          }
          final resuming =
              event['attendancePhase'] == 'finalizing' ||
              (event['status'] == 'closed' &&
                  event['attendanceFinalized'] != true);
          if (resuming) {
            effectiveNoSignOut = event['noSignOut'] == true;
          } else {
            final allowed = effectiveNoSignOut
                ? const {'signInClosed', 'finalizing'}
                : const {'signOutOpen', 'finalizing'};
            if (event['status'] != 'ongoing' ||
                !allowed.contains(event['attendancePhase'])) {
              throw StateError(
                effectiveNoSignOut
                    ? 'Sign-in must be closed before closing without sign-out.'
                    : 'Sign-out must be open before closing the event.',
              );
            }
          }
          if (!resuming) {
            atlasAttempt?.check();
            transaction.set(phaseAudit, {
              ...auditActor,
              'action':
                  'Event “${event['eventName'] ?? eventId}”: attendance '
                  'phase changed from ${event['attendancePhase']} to finalizing; '
                  'event closure started.',
              'actionType': 'eventClosureStarted',
              'eventId': eventId,
              'performedBy': uid,
              'createdAt': FieldValue.serverTimestamp(),
            });
          }
          atlasAttempt?.check();
          transaction.update(eventRef, {
            'status': 'closed',
            'attendancePhase': 'finalizing',
            'noSignOut': effectiveNoSignOut,
            'attendanceFinalized': false,
            'eventClosedAt':
                event['eventClosedAt'] ?? FieldValue.serverTimestamp(),
            'updatedAt': FieldValue.serverTimestamp(),
          });
        });
        atlasAttempt?.check();
        logStage('close-admission');
        if (shouldSkip) {
          // An older client may have closed this event without updating its cards.
          await rebuildEventSummary(eventId);
          atlasAttempt?.check();
          return;
        }

        final closing = await AtlasOperation.wait(
          eventRef.get(const GetOptions(source: Source.server)),
          atlasAttempt,
        );
        final closedAt = closing.data()?['eventClosedAt'];
        if (closedAt is! Timestamp) {
          throw StateError('The event closing time is missing. Retry closure.');
        }
        // Admission is already closed. Finalize immediately; live reservations
        // reconcile their attendance and student totals in their own transaction.
        AtlasOperation.report('Checking the student roster…');
        final pointsPerSignature = _readPointsPerSignature(closing.data());
        final saved = await lease.progress();
        List<_RosterStudent> roster;
        if (saved['roster'] is List) {
          roster = (saved['roster'] as List)
              .map(
                (entry) => _RosterStudent(
                  uid: entry['uid'] as String,
                  studentId: entry['studentId'] as String,
                ),
              )
              .toList();
        } else {
          final identities = await AtlasRosterService.readClosureRoster(
            _db,
            closedAt: closedAt,
          );
          atlasAttempt?.check();
          roster = identities.entries
              .map(
                (entry) =>
                    _RosterStudent(uid: entry.key, studentId: entry.value),
              )
              .toList();
          await lease.checkpoint(
            roster: roster
                .map(
                  (entry) => <String, dynamic>{
                    'uid': entry.uid,
                    'studentId': entry.studentId,
                  },
                )
                .toList(),
            cursor: 0,
          );
        }
        logStage('roster-${roster.length}');
        final cursor = (saved['cursor'] as num? ?? 0)
            .toInt()
            .clamp(0, roster.length)
            .toInt();
        for (var start = cursor; start < roster.length; start += 8) {
          final page = roster.skip(start).take(8).toList(growable: false);
          await Future.wait(
            page.map(
              (student) => _finalizeStudent(
                eventRef: eventRef,
                student: student,
                noSignOut: effectiveNoSignOut,
                pointsPerSignature: pointsPerSignature,
                lease: lease,
              ),
            ),
          );
          atlasAttempt?.check();
          await lease.checkpoint(cursor: start + page.length);
          onProgress?.call(start + page.length, roster.length);
          AtlasOperation.report(
            'Finalizing attendance: ${start + page.length} of ${roster.length} students.',
            roster.isEmpty ? 1 : (start + page.length) / roster.length,
          );
        }

        logStage('student-finalization');

        // Overwrite all event summary buckets using the actual attendance records.
        // Do this once after processing the roster, instead of updating a shared
        // event counter from every concurrent student-finalization transaction.
        AtlasOperation.report(
          'Checking final attendance totals and servicing points…',
        );
        await _writeSummaryFromAttendance(
          eventRef,
          rosterSize: roster.length,
          lease: lease,
        );
        logStage('summary');
        await lease.finish();
        atlasAttempt?.check();
      } finally {
        await lease.release();
        logStage('release');
        closureClock.stop();
      }
    });
  }

  /// Repairs the cards of an already closed event without changing attendance
  /// records or applying student servicing points a second time.
  Future<void> rebuildEventSummary(String eventId) async {
    return AtlasOperation.run(() async {
      final atlasAttempt = AtlasOperation.current;

      final uid = _auth.currentUser?.uid;
      if (uid == null) {
        throw StateError('You must be logged in.');
      }
      final admin = await AtlasOperation.wait(
        _db
            .collection('users')
            .doc(uid)
            .get(const GetOptions(source: Source.server)),
        atlasAttempt,
      );
      atlasAttempt?.check();
      final data = admin.data() ?? <String, dynamic>{};
      if (data['isActive'] != true ||
          !const {'admin', 'superAdmin'}.contains(data['role'])) {
        throw StateError(
          'Only an active administrator may rebuild event summaries.',
        );
      }
      await _writeSummaryFromAttendance(_db.collection('events').doc(eventId));
      atlasAttempt?.check();
    });
  }

  Future<void> _writeSummaryFromAttendance(
    DocumentReference<Map<String, dynamic>> eventRef, {
    int? rosterSize,
    AtlasClosureLease? lease,
  }) async {
    return AtlasOperation.run(() async {
      final atlasAttempt = AtlasOperation.current;

      const fromServer = GetOptions(source: Source.server);
      // Parent counters are a closure snapshot. Live cards read attendance.
      // Reserved submissions can still finish during this scan; their individual
      // attendance and student totals stay atomic and are never overwritten here.
      final actorUid = _auth.currentUser!.uid;
      final auditActor = await AtlasAudit.actor(_db, actorUid);
      atlasAttempt?.check();
      final closureAudit = _db.collection('audit_logs').doc();
      for (var attempt = 0; attempt < 8; attempt++) {
        final beforeScan = await AtlasOperation.wait(
          eventRef.get(fromServer),
          atlasAttempt,
        );
        atlasAttempt?.check();
        if (!beforeScan.exists) {
          throw StateError('The event was deleted.');
        }
        final initial = beforeScan.data()!;
        final finalizing = initial['attendancePhase'] == 'finalizing';
        final closed =
            initial['status'] == 'closed' &&
            initial['attendancePhase'] == 'closed' &&
            initial['attendanceFinalized'] == true;
        if ((!finalizing || rosterSize == null) && !closed) {
          throw StateError(
            'The event is not ready for its final attendance summary.',
          );
        }
        final records = await AtlasOperation.wait(
          eventRef.collection('attendance').get(fromServer),
          atlasAttempt,
        );
        atlasAttempt?.check();
        final counts = <String, int>{
          'absent': 0,
          'present': 0,
          'inOnly': 0,
          'outOnly': 0,
          'excused': 0,
        };
        num points = 0;
        for (final record in records.docs) {
          final attendance = record.data();
          final storedStatus = attendance['attendanceStatus'];
          final status = _isStatus(storedStatus)
              ? storedStatus as String
              : _calculatedStatus(attendance);
          counts[status] = counts[status]! + 1;
          points += _safeNumber(
            attendance['servicePoints'] ?? attendance['appliedServicePoints'],
          );
        }
        atlasAttempt?.check();
        final committed = await _db.runTransaction<bool>((transaction) async {
          if (lease != null) {
            await lease.check(transaction);
          }
          final latest = await AtlasOperation.wait(
            transaction.get(eventRef),
            atlasAttempt,
          );
          atlasAttempt?.check();
          if (!latest.exists) {
            throw StateError('The event was deleted.');
          }
          final event = latest.data()!;
          if (event['updatedAt'] != initial['updatedAt'] ||
              event['attendancePhase'] != initial['attendancePhase'] ||
              event['status'] != initial['status']) {
            return false;
          }
          final finishing = event['attendancePhase'] == 'finalizing';
          if (finishing && rosterSize == null) {
            throw StateError(
              'Finish event closure before rebuilding the summary.',
            );
          }
          if (!finishing &&
              (event['status'] != 'closed' ||
                  event['attendanceFinalized'] != true)) {
            throw StateError('Event closure was interrupted. Retry to resume.');
          }
          if (!finishing &&
              event['attendanceSummaryVersion'] == 1 &&
              counts.entries.every(
                (entry) => event[entry.key] == entry.value,
              ) &&
              event['attendanceCount'] == records.size &&
              event['totalServicePoints'] == points) {
            return true;
          }
          final now = FieldValue.serverTimestamp();
          if (finishing) {
            atlasAttempt?.check();
            transaction.set(closureAudit, {
              ...auditActor,
              'action':
                  'Event “${event['eventName'] ?? eventRef.id}”: attendance '
                  'phase changed from finalizing to closed; attendance finalized.',
              'actionType': 'eventClosed',
              'eventId': eventRef.id,
              'performedBy': actorUid,
              'createdAt': now,
            });
          }
          atlasAttempt?.check();
          transaction.update(eventRef, <String, dynamic>{
            ...counts,
            'attendanceCount': records.size,
            'totalServicePoints': points,
            'attendanceSummaryVersion': 1,
            'attendanceSummaryRebuiltAt': now,
            if (finishing) ...{
              'status': 'closed',
              'attendancePhase': 'closed',
              'attendanceRosterSize': rosterSize!,
              'attendanceFinalized': true,
              'attendanceFinalizedAt': now,
            },
            'updatedAt': now,
          });
          return true;
        });
        atlasAttempt?.check();
        if (committed) {
          return;
        }
      }
      throw StateError(
        'Attendance changed while totals were being rebuilt. Refresh and retry.',
      );
    });
  }

  int _readPointsPerSignature(Map<String, dynamic>? event) {
    final value = event?['pointsPerSignature'];
    if (value is! num || value.toInt() <= 0 || value != value.toInt()) {
      throw StateError('The event has invalid points per signature.');
    }
    return value.toInt();
  }

  /// Recomputes finalized service points on the administrator's device after
  /// an event's point value is edited. The transactions are idempotent and
  /// touch only attendance records whose computed totals changed.
  Future<void> recalculateClosedEventPoints(String eventId) async {
    return AtlasOperation.run(() async {
      final atlasAttempt = AtlasOperation.current;

      final eventRef = _db.collection('events').doc(eventId);
      final eventSnapshot = await AtlasOperation.wait(
        eventRef.get(),
        atlasAttempt,
      );
      atlasAttempt?.check();
      final event = eventSnapshot.data() ?? <String, dynamic>{};
      if (!eventSnapshot.exists ||
          event['status'] != 'closed' ||
          event['attendanceFinalized'] != true) {
        return;
      }
      final attendance = await AtlasOperation.wait(
        eventRef.collection('attendance').get(),
        atlasAttempt,
      );
      atlasAttempt?.check();
      for (var start = 0; start < attendance.docs.length; start += 8) {
        final page = attendance.docs
            .skip(start)
            .take(8)
            .toList(growable: false);
        await Future.wait(
          page.map(
            (record) =>
                _recalculateOne(eventRef: eventRef, attendanceId: record.id),
          ),
        );
        atlasAttempt?.check();
      }
      await rebuildEventSummary(eventId);
      atlasAttempt?.check();
      atlasAttempt?.check();
      await _db.runTransaction((transaction) async {
        final latest = await AtlasOperation.wait(
          transaction.get(eventRef),
          atlasAttempt,
        );
        atlasAttempt?.check();
        if (latest.exists &&
            latest.data()?['status'] == 'closed' &&
            latest.data()?['attendanceFinalized'] == true &&
            latest.data()?['pointsReconciliationPending'] == true) {
          atlasAttempt?.check();
          transaction.update(eventRef, {
            'pointsReconciliationPending': false,
            'updatedAt': FieldValue.serverTimestamp(),
          });
        }
      });
      atlasAttempt?.check();
    });
  }

  Future<void> _recalculateOne({
    required DocumentReference<Map<String, dynamic>> eventRef,
    required String attendanceId,
  }) async {
    return AtlasOperation.run(() async {
      final atlasAttempt = AtlasOperation.current;

      final attendanceRef = eventRef.collection('attendance').doc(attendanceId);
      final mappingRef = _db.collection('student_ids').doc(attendanceId);
      atlasAttempt?.check();
      await _db.runTransaction((transaction) async {
        final eventSnapshot = await AtlasOperation.wait(
          transaction.get(eventRef),
          atlasAttempt,
        );
        atlasAttempt?.check();
        final attendanceSnapshot = await AtlasOperation.wait(
          transaction.get(attendanceRef),
          atlasAttempt,
        );
        atlasAttempt?.check();
        if (!eventSnapshot.exists ||
            eventSnapshot.data()?['status'] != 'closed' ||
            eventSnapshot.data()?['attendanceFinalized'] != true ||
            !attendanceSnapshot.exists) {
          return;
        }
        final event = eventSnapshot.data() ?? <String, dynamic>{};
        final attendance = attendanceSnapshot.data() ?? <String, dynamic>{};
        var studentUid = (attendance['uid'] ?? attendance['studentUid'] ?? '')
            .toString()
            .trim();
        if (studentUid.isEmpty) {
          final mapping = await AtlasOperation.wait(
            transaction.get(mappingRef),
            atlasAttempt,
          );
          atlasAttempt?.check();
          studentUid =
              (mapping.data()?['studentRecordId'] ??
                      mapping.data()?['uid'] ??
                      '')
                  .toString()
                  .trim();
        }
        if (studentUid.isEmpty) {
          return;
        }
        final studentRef = (await AtlasStudentRecords.reference(
          _db,
          studentUid,
        ));
        final studentSnapshot = await AtlasOperation.wait(
          transaction.get(studentRef),
          atlasAttempt,
        );
        atlasAttempt?.check();
        if (!studentSnapshot.exists) {
          return;
        }
        final student = studentSnapshot.data() ?? <String, dynamic>{};
        final status = _calculatedStatus(attendance);
        final points = _pointsForStatus(
          status,
          _readPoints(event['pointsPerSignature']),
          event['noSignOut'] == true,
        );
        // Older records may predate appliedStatus/appliedServicePoints. Derive
        // their previous values from the attendance record so changing status
        // replaces the old totals instead of counting the student twice.
        final oldStatus = attendanceSnapshot.exists
            ? (_isStatus(attendance['appliedStatus'])
                  ? attendance['appliedStatus'] as String
                  : _calculatedStatus(attendance))
            : null;
        final oldPoints = _safeNumber(
          attendance['appliedServicePoints'] ?? attendance['servicePoints'],
        );
        final alreadyCorrect =
            attendance['studentTotalsApplied'] == true &&
            oldStatus == status &&
            oldPoints == points &&
            attendance['attendanceStatus'] == status &&
            _safeNumber(attendance['servicePoints']) == points &&
            attendance['pointsFinalized'] == true;
        if (alreadyCorrect) {
          return;
        }

        final totals = _counterUpdates(
          student,
          oldStatus: oldStatus,
          nextStatus: status,
          oldPoints: oldPoints,
          nextPoints: points,
        );
        final now = FieldValue.serverTimestamp();
        atlasAttempt?.check();
        transaction.set(attendanceRef, {
          'eventId': eventRef.id,
          'uid': student['uid'],
          'studentRecordId': studentRef.id,
          'studentId': attendanceId,
          'attendanceStatus': status,
          'servicePoints': points,
          'appliedStatus': status,
          'appliedServicePoints': points,
          'studentTotalsApplied': true,
          'pointsFinalized': true,
          'pointsFinalizedAt': attendance['pointsFinalizedAt'] ?? now,
          'updatedAt': now,
        }, SetOptions(merge: true));
        if (totals.isNotEmpty) {
          atlasAttempt?.check();
          transaction.update(studentRef, {
            ...totals,
            'lastAttendanceEventId': eventRef.id,
            'updatedAt': now,
          });
        }
        atlasAttempt?.check();
      });
      atlasAttempt?.check();
    });
  }

  /// Applies a locally captured attendance request after the phone reconnects.
  /// The attendance record, student summary, and completion
  /// receipt are committed atomically so retrying the same request is safe.
  Future<void> submitOfflineAttendance({
    required String requestId,
    required String eventId,
    required String studentId,
    required String action,
    required DateTime capturedAt,
    required double latitude,
    required double longitude,
    required double accuracyMeters,
    required double faceSimilarity,
    required bool locationIsMocked,
    void Function(String)? onProgress,
  }) async {
    return AtlasOperation.run(() async {
      final atlasAttempt = AtlasOperation.current;
      AtlasOperation.describe(
        'Submitting offline attendance',
        'Checking the saved face, location and attendance request…',
      );

      if (action != 'signIn' && action != 'signOut') {
        throw StateError('Invalid offline attendance action.');
      }
      final uid = _auth.currentUser?.uid;
      if (uid == null) {
        throw StateError('You must be logged in.');
      }
      await _ensureOfflineSubmissionSession(uid);
      atlasAttempt?.check();
      final normalizedId = studentId.trim().toUpperCase();
      if (normalizedId.isEmpty || requestId.trim().isEmpty) {
        throw StateError('The offline attendance request is incomplete.');
      }
      if (locationIsMocked) {
        throw StateError('Mock or spoofed GPS was detected.');
      }
      if (!accuracyMeters.isFinite ||
          accuracyMeters <= 0 ||
          accuracyMeters > AtlasGpsPolicy.offlineMaximumAccuracyMeters) {
        throw StateError(
          'The saved GPS reading needs ${AtlasGpsPolicy.offlineMaximumAccuracyMeters.round()} m accuracy or better. Capture a new request in an open area. Wi-Fi is not required for capture.',
        );
      }
      if (!latitude.isFinite ||
          !longitude.isFinite ||
          latitude < -90 ||
          latitude > 90 ||
          longitude < -180 ||
          longitude > 180) {
        throw StateError('The captured GPS coordinates are invalid.');
      }
      if (!faceSimilarity.isFinite ||
          faceSimilarity < AtlasFacePolicy.instance.attendance ||
          faceSimilarity > 1) {
        throw StateError(
          'Facial verification did not meet the required match threshold.',
        );
      }
      final captured = Timestamp.fromDate(capturedAt.toUtc());
      if (capturedAt.isAfter(DateTime.now().add(const Duration(seconds: 30)))) {
        throw StateError('The capture timestamp is in the future.');
      }

      final eventRef = _db.collection('events').doc(eventId);
      final attendanceRef = eventRef.collection('attendance').doc(normalizedId);
      final studentRef = (await AtlasStudentRecords.reference(_db, uid));
      final userRef = _db.collection('users').doc(uid);
      final mappingRef = _db.collection('student_ids').doc(normalizedId);
      final receiptRef = _db
          .collection('offlineAttendanceRequests')
          .doc(requestId);

      onProgress?.call('Checking the actual attendance window…');
      await _offlineSubmissionStep(
        'reserving the upload',
        () => AtlasAttendanceReservation.begin(
          db: _db,
          uid: uid,
          studentId: normalizedId,
          eventId: eventId,
          action: action,
          requestId: requestId,
          capturedAt: capturedAt,
        ),
      );
      final reservationRef = AtlasAttendanceReservation.reference(
        _db,
        eventId,
        normalizedId,
        action,
      );
      atlasAttempt?.check();
      await _offlineSubmissionStep(
        'saving attendance and summaries',
        () => _retryOfflineWrite(
          () => _db.runTransaction<void>(
            (transaction) async {
              onProgress?.call(
                'Checking your account, event schedule and saved request…',
              );
              final snapshots = await AtlasOperation.wait(
                Future.wait([
                  transaction.get(receiptRef),
                  transaction.get(eventRef),
                  transaction.get(studentRef),
                  transaction.get(userRef),
                  transaction.get(mappingRef),
                  transaction.get(attendanceRef),
                  transaction.get(reservationRef),
                  transaction.get(
                    _db.collection('excuseLetters').doc('${eventId}_$uid'),
                  ),
                ]),
                atlasAttempt,
              );
              atlasAttempt?.check();
              final receiptSnapshot = snapshots[0];
              final eventSnapshot = snapshots[1];
              final studentSnapshot = snapshots[2];
              final userSnapshot = snapshots[3];
              final mappingSnapshot = snapshots[4];
              final attendanceSnapshot = snapshots[5];
              final reservation = snapshots[6].data();
              final reserved = AtlasAttendanceReservation.live(
                reservation,
                requestId,
                uid,
                DateTime.now(),
              );

              if (receiptSnapshot.exists) {
                final receipt = receiptSnapshot.data() ?? <String, dynamic>{};
                if (receipt['uid'] == uid &&
                    receipt['eventId'] == eventId &&
                    receipt['studentId'] == normalizedId &&
                    receipt['attendanceAction'] == action &&
                    receipt['capturedAt'] == captured &&
                    receipt['status'] == 'completed') {
                  return;
                }
                throw StateError('This request ID has already been used.');
              }
              if (!eventSnapshot.exists) {
                throw StateError('The selected event no longer exists.');
              }
              final event = eventSnapshot.data() ?? <String, dynamic>{};
              final student = studentSnapshot.data() ?? <String, dynamic>{};
              final user = userSnapshot.data() ?? <String, dynamic>{};
              final attendance =
                  attendanceSnapshot.data() ?? <String, dynamic>{};
              if (!studentSnapshot.exists ||
                  !userSnapshot.exists ||
                  user['role'] != 'student' ||
                  user['isActive'] != true ||
                  student['studentId']?.toString().trim().toUpperCase() !=
                      normalizedId ||
                  (student['accountStatus'] != 'active' &&
                      student['accountStatus'] != 'Active') ||
                  mappingSnapshot.data()?['uid'] != uid) {
                throw StateError(
                  'This request does not match your active student account.',
                );
              }

              final letter = snapshots[7].data();
              if (letter != null && letter['status'] != 'rejected') {
                throw StateError(
                  'A pending or accepted excuse letter prevents attendance submission.',
                );
              }
              final eventStatus = event['status']?.toString().toLowerCase();
              final phase = event['attendancePhase']?.toString();
              final isClosed =
                  eventStatus == 'closed' &&
                  (phase == 'finalizing' || phase == 'closed');
              final isOngoing = eventStatus == 'ongoing';
              if (!isClosed && !isOngoing) {
                throw StateError(
                  'The event is not accepting attendance sync yet.',
                );
              }
              final allowedOngoingPhases = action == 'signIn'
                  ? const {'signInOpen', 'signInClosed', 'signOutOpen'}
                  : const {'signOutOpen'};
              if (isOngoing &&
                  !allowedOngoingPhases.contains(phase) &&
                  !(reserved && phase == 'finalizing')) {
                throw StateError(
                  'The event is changing attendance phases. Retry after it is closed.',
                );
              }

              final eventLatitude = _finiteNumber(event['latitude']);
              final eventLongitude = _finiteNumber(event['longitude']);
              final radius = _finiteNumber(event['radiusMeters']);
              if (eventLatitude == null ||
                  eventLongitude == null ||
                  radius == null ||
                  radius <= 0) {
                throw StateError('The event has no valid attendance location.');
              }
              final distance = _distanceMeters(
                latitude,
                longitude,
                eventLatitude,
                eventLongitude,
              );
              final boundary = AtlasGpsSampling.boundary(
                distance: distance,
                radius: radius,
                accuracy: accuracyMeters,
              );
              if (boundary == AtlasGpsBoundary.uncertain) {
                throw StateError(
                  'The saved GPS location overlaps the event boundary and could '
                  'not be confirmed. Your request remains saved. If attendance '
                  'is still open, capture a new request farther inside the venue; '
                  'otherwise contact an administrator.',
                );
              }
              if (boundary == AtlasGpsBoundary.outside) {
                throw StateError(
                  'The saved GPS location is outside the event’s current area. '
                  'Your request remains saved. Ask an administrator to check '
                  'the event location and radius.',
                );
              }

              final eventStart = _timestampDate(event['eventStartedAt']);
              final signInCutoff = _timestampDate(event['signInCutoff']);
              final signOutStart = _timestampDate(
                event['outStart'] ?? event['signOutStart'],
              );
              final eventEnd = _timestampDate(
                event['eventClosedAt'] ?? event['endTime'],
              );
              if (action == 'signIn') {
                if (eventStart == null || capturedAt.isBefore(eventStart)) {
                  throw StateError(
                    'The sign-in was captured before sign-in opened.',
                  );
                }
                final signInEnd = signInCutoff ?? (isClosed ? eventEnd : null);
                if (isClosed && signInEnd == null) {
                  throw StateError(
                    'The closed event has no sign-in cutoff time.',
                  );
                }
                if (signInEnd != null && capturedAt.isAfter(signInEnd)) {
                  throw StateError(
                    'The sign-in was captured after the sign-in cutoff.',
                  );
                }
              } else {
                if (event['noSignOut'] == true) {
                  throw StateError('This event does not have a sign-out.');
                }
                if (signOutStart == null || capturedAt.isBefore(signOutStart)) {
                  throw StateError(
                    'The sign-out was captured before sign-out opened.',
                  );
                }
                if (isClosed && eventEnd == null) {
                  throw StateError(
                    'The closed event has no sign-out cutoff time.',
                  );
                }
                if (eventEnd != null && capturedAt.isAfter(eventEnd)) {
                  throw StateError(
                    'The sign-out was captured after the event closed.',
                  );
                }
              }

              if (attendanceSnapshot.exists &&
                  attendance['uid'] != null &&
                  attendance['uid'] != uid) {
                throw StateError(
                  'The attendance record belongs to another account.',
                );
              }
              final beforeStatus = _calculatedStatus(attendance);
              if (beforeStatus == 'present') {
                throw StateError(
                  'You are already marked present for this event.',
                );
              }
              // A partial administrator credit is a signature credit, not an invented
              // capture timestamp. Absent/excused overrides discard stale signatures.
              final hasTimeIn = beforeStatus == 'inOnly';
              final hasTimeOut = beforeStatus == 'outOnly';
              if ((action == 'signIn' && hasTimeIn) ||
                  (action == 'signOut' && hasTimeOut)) {
                throw StateError(
                  action == 'signIn'
                      ? 'A sign-in is already recorded for this event.'
                      : 'A sign-out is already recorded for this event.',
                );
              }
              final nextTimeIn = action == 'signIn'
                  ? captured
                  : hasTimeIn
                  ? attendance['timeIn']
                  : null;
              final nextTimeOut = action == 'signOut'
                  ? captured
                  : hasTimeOut
                  ? attendance['timeOut']
                  : null;
              final creditedTimeIn =
                  action == 'signOut' && hasTimeIn && nextTimeIn is! Timestamp;
              final completesWithoutSignOut =
                  isClosed && event['noSignOut'] == true && action == 'signIn';
              final creditedTimeOut =
                  completesWithoutSignOut ||
                  action == 'signIn' && hasTimeOut && nextTimeOut is! Timestamp;
              final nextStatus =
                  completesWithoutSignOut ||
                      (action == 'signIn' || hasTimeIn) &&
                          (action == 'signOut' || hasTimeOut)
                  ? 'present'
                  : action == 'signIn'
                  ? 'inOnly'
                  : 'outOnly';
              final pointsPerSignature = _readPoints(
                event['pointsPerSignature'],
              );
              final nextPoints = isClosed
                  ? _pointsForStatus(
                      nextStatus,
                      pointsPerSignature,
                      event['noSignOut'] == true,
                    )
                  : 0;
              final oldStatus = attendanceSnapshot.exists
                  ? (_isStatus(attendance['appliedStatus'])
                        ? attendance['appliedStatus'] as String
                        : _calculatedStatus(attendance))
                  : null;
              final oldPoints = _safeNumber(
                attendance['appliedServicePoints'] ??
                    attendance['servicePoints'],
              );
              final studentTotals = _counterUpdates(
                student,
                oldStatus: oldStatus,
                nextStatus: nextStatus,
                oldPoints: oldPoints,
                nextPoints: nextPoints,
              );
              onProgress?.call(
                'Saving attendance and the required summary changes…',
              );
              final now = FieldValue.serverTimestamp();
              final attendancePatch = <String, dynamic>{
                'eventId': eventId,
                'uid': uid,
                'studentId': normalizedId,
                'attendanceStatus': nextStatus,
                'manualStatus': null,
                'timeIn': nextTimeIn,
                'timeOut': nextTimeOut,
                'creditedTimeIn': creditedTimeIn,
                'creditedTimeOut': creditedTimeOut,
                'faceVerified': true,
                'faceSimilarity': faceSimilarity,
                'faceVerifiedAt': captured,
                'attendanceSource': 'offlineValidated',
                'offlineRequestId': requestId,
                'offlineAttendanceAction': action,
                'studentTotalsApplied': true,
                'appliedStatus': nextStatus,
                'appliedServicePoints': nextPoints,
                'pointsFinalized': isClosed,
                'pointsFinalizedAt': isClosed ? now : null,
                'servicePoints': nextPoints,
                'createdAt': attendance['createdAt'] ?? now,
                'updatedAt': now,
              };
              atlasAttempt?.check();
              transaction.set(
                attendanceRef,
                AtlasWritePatch.changed(attendance, attendancePatch),
                SetOptions(merge: true),
              );
              atlasAttempt?.check();
              transaction.update(studentRef, {
                ...studentTotals,
                'lastAttendanceEventId': eventId,
                'updatedAt': now,
              });

              atlasAttempt?.check();
              transaction.set(receiptRef, {
                'uid': uid,
                'studentId': normalizedId,
                'eventId': eventId,
                'eventName': (event['eventName'] ?? eventId).toString(),
                'attendanceAction': action,
                'capturedAt': captured,
                'capturedLatitude': latitude,
                'capturedLongitude': longitude,
                'capturedAccuracyMeters': accuracyMeters,
                'locationIsMocked': false,
                'status': 'completed',
                'attendanceStatus': nextStatus,
                'createdAt': now,
              });
              if (reservation?['requestId'] == requestId &&
                  reservation?['state'] == 'pending') {
                atlasAttempt?.check();
                transaction.update(reservationRef, {'state': 'completed'});
              }
            },
            timeout: const Duration(seconds: 45),
            maxAttempts: 3,
          ),
          mayRetryPermission: () =>
              AtlasAttendanceReservation.mayRetryClosureConflict(
                db: _db,
                uid: uid,
                eventId: eventId,
                studentId: normalizedId,
                action: action,
                requestId: requestId,
              ),
          onRetry: () => onProgress?.call('Retrying your saved attendance…'),
        ),
      );
      atlasAttempt?.check();
      onProgress?.call('Attendance confirmed by the server.');
    });
  }

  Future<void> _ensureOfflineSubmissionSession(String uid) async {
    final attempt = AtlasOperation.current;
    final user = _auth.currentUser;
    if (user == null || user.uid != uid) {
      throw FirebaseException(
        plugin: 'cloud_firestore',
        code: 'unauthenticated',
        message: 'Sign in again with the account that captured this request.',
      );
    }
    // A valid signed-in token is required; attendance does not require its
    // email_verified claim. The rules validate the registered student profile.
    await AtlasOperation.wait(
      user.getIdTokenResult().timeout(const Duration(seconds: 20)),
      attempt,
    );
    attempt?.check();
    if (_auth.currentUser?.uid != uid) {
      throw FirebaseException(
        plugin: 'cloud_firestore',
        code: 'unauthenticated',
        message: 'Your session changed. Sign in again before retrying.',
      );
    }
  }

  Future<void> _offlineSubmissionStep(
    String stage,
    Future<void> Function() operation,
  ) async {
    try {
      await operation();
    } on FirebaseException catch (error) {
      if (error.code != 'permission-denied') {
        rethrow;
      }
      // Preserve the Firebase error type so the page keeps this request pending.
      throw FirebaseException(
        plugin: error.plugin,
        code: error.code,
        message:
            'ATLAS_OFFLINE: Firestore blocked $stage. Your request is still saved. Ask an administrator to check the deployed rules and your student profile.',
      );
    }
  }

  Future<void> _retryOfflineWrite(
    Future<void> Function() save, {
    void Function()? onRetry,
    Future<bool> Function()? mayRetryPermission,
  }) async {
    final attempt = AtlasOperation.current;
    for (var retry = 0; retry < 3; retry++) {
      attempt?.check();
      try {
        await AtlasOperation.wait(save(), attempt);
        attempt?.check();
        return;
      } catch (error) {
        final closureConflict =
            error is FirebaseException &&
            error.code == 'permission-denied' &&
            mayRetryPermission != null &&
            await mayRetryPermission();
        final transient =
            closureConflict ||
            error is TimeoutException ||
            error is SocketException ||
            (error is FirebaseException &&
                const {
                  'unavailable',
                  'deadline-exceeded',
                  'network-request-failed',
                  'aborted',
                }.contains(error.code));
        if (!transient || retry == 2) {
          rethrow;
        }
        onRetry?.call();
        await AtlasOperation.wait(
          Future<void>.delayed(
            Duration(milliseconds: 400 * (retry + 1) + Random().nextInt(250)),
          ),
          attempt,
        );
      }
    }
  }

  static String attendanceStatusOf(Map<String, dynamic> data) =>
      _calculatedStatus(data);

  static Map<String, num> studentCounterChanges(
    Map<String, dynamic> student, {
    required String? oldStatus,
    required String nextStatus,
    required num oldPoints,
    required num nextPoints,
  }) => _counterUpdates(
    student,
    oldStatus: oldStatus,
    nextStatus: nextStatus,
    oldPoints: oldPoints,
    nextPoints: nextPoints,
  );

  static Map<String, num> eventCounterChanges(
    Map<String, dynamic> event, {
    required String? oldStatus,
    required String nextStatus,
    required num oldPoints,
    required num nextPoints,
    required bool attendanceExists,
  }) => _eventCounterUpdates(
    event,
    oldStatus: oldStatus,
    nextStatus: nextStatus,
    oldPoints: oldPoints,
    nextPoints: nextPoints,
    attendanceExists: attendanceExists,
  );

  /// Administrator-only repair of historical aggregate drift. No attendance
  /// or penalty is changed. Refuses ambiguous duplicate records instead of
  /// deleting either record or counting the same event twice.
  Future<void> rebuildStudentSummary(String studentUid) async {
    return AtlasOperation.run(() async {
      final atlasAttempt = AtlasOperation.current;

      final caller = _auth.currentUser?.uid;
      if (caller == null) {
        throw StateError('You must be logged in.');
      }
      final adminRef = _db.collection('users').doc(caller);
      final admin = (await AtlasOperation.wait(
        adminRef.get(const GetOptions(source: Source.server)),
        atlasAttempt,
      )).data();
      atlasAttempt?.check();
      if (admin?['isActive'] != true ||
          !const {'admin', 'superAdmin'}.contains(admin?['role'])) {
        throw StateError('Only an active administrator may rebuild summaries.');
      }
      final studentRef = (await AtlasStudentRecords.reference(_db, studentUid));
      for (var attempt = 0; attempt < 8; attempt++) {
        final before = await AtlasOperation.wait(
          studentRef.get(const GetOptions(source: Source.server)),
          atlasAttempt,
        );
        atlasAttempt?.check();
        if (!before.exists) {
          throw StateError('The student was not found.');
        }
        final studentId = before
            .data()?['studentId']
            ?.toString()
            .trim()
            .toUpperCase();
        if (studentId == null || studentId.isEmpty) {
          throw StateError('The student has no valid Student ID.');
        }
        final records = await AtlasOperation.wait(
          _db
              .collectionGroup('attendance')
              .where('studentId', isEqualTo: studentId)
              .get(const GetOptions(source: Source.server)),
          atlasAttempt,
        );
        atlasAttempt?.check();
        final totals = <String, num>{
          'absent': 0,
          'present': 0,
          'inOnly': 0,
          'outOnly': 0,
          'excused': 0,
          'servicingPoints': 0,
        };
        final events = <String>{};
        for (final record in records.docs) {
          final data = record.data();
          final event = record.reference.parent.parent;
          if (event == null || event.parent.id != 'events') {
            continue;
          }
          if ((data['studentRecordId'] != null &&
                  data['studentRecordId'] != studentRef.id) ||
              !events.add(event.path)) {
            throw StateError(
              'Duplicate or mismatched attendance exists for '
              '$studentId in ${event.id}. Inspect those records before repair.',
            );
          }
          final status = _calculatedStatus(data);
          totals[status] = totals[status]! + 1;
          totals['servicingPoints'] =
              totals['servicingPoints']! +
              _safeNumber(
                data['servicePoints'] ?? data['appliedServicePoints'],
              );
        }
        atlasAttempt?.check();
        final saved = await _db.runTransaction((tx) async {
          final current = await AtlasOperation.wait(
            tx.get(studentRef),
            atlasAttempt,
          );
          atlasAttempt?.check();
          final callerSnapshot = await AtlasOperation.wait(
            tx.get(adminRef),
            atlasAttempt,
          );
          atlasAttempt?.check();
          final role = callerSnapshot.data();
          if (role?['isActive'] != true ||
              !const {'admin', 'superAdmin'}.contains(role?['role'])) {
            throw StateError('Administrator access has changed.');
          }
          if (!current.exists ||
              current.data()?['updatedAt'] != before.data()?['updatedAt'] ||
              current.data()?['studentId'] != before.data()?['studentId']) {
            return false;
          }
          final changed = totals.entries.any(
            (entry) => _safeNumber(current.data()?[entry.key]) != entry.value,
          );
          if (changed) {
            atlasAttempt?.check();
            tx.update(studentRef, {
              ...totals,
              'updatedAt': FieldValue.serverTimestamp(),
            });
          }
          return true;
        });
        atlasAttempt?.check();
        if (saved) {
          return;
        }
      }
      throw StateError(
        'Attendance is changing. Refresh to retry the summary repair.',
      );
    });
  }

  static double? _finiteNumber(Object? value) {
    if (value is! num || !value.isFinite) {
      return null;
    }
    return value.toDouble();
  }

  static DateTime? _timestampDate(Object? value) {
    return value is Timestamp ? value.toDate() : null;
  }

  static double _distanceMeters(
    double latitudeA,
    double longitudeA,
    double latitudeB,
    double longitudeB,
  ) {
    const earthRadiusMeters = 6371000.0;
    double radians(double degrees) => degrees * (pi / 180);
    final latitudeDifference = radians(latitudeB - latitudeA);
    final longitudeDifference = radians(longitudeB - longitudeA);
    final firstLatitude = radians(latitudeA);
    final secondLatitude = radians(latitudeB);
    final value =
        sin(latitudeDifference / 2) * sin(latitudeDifference / 2) +
        cos(firstLatitude) *
            cos(secondLatitude) *
            sin(longitudeDifference / 2) *
            sin(longitudeDifference / 2);
    final boundedValue = value.clamp(0.0, 1.0);
    return earthRadiusMeters *
        2 *
        atan2(sqrt(boundedValue), sqrt(1 - boundedValue));
  }

  Future<void> updateAttendanceStatus({
    required String eventId,
    required String studentId,
    required String attendanceStatus,
    String? studentUid,
    String? auditOperationId,
  }) async {
    return AtlasOperation.run(() async {
      final atlasAttempt = AtlasOperation.current;

      if (!_isStatus(attendanceStatus)) {
        throw StateError('Invalid attendance status.');
      }
      final uid = _auth.currentUser?.uid;
      if (uid == null) {
        throw StateError('You must be logged in.');
      }
      final normalizedId = studentId.trim().toUpperCase();
      final suppliedStudentUid = studentUid?.trim() ?? '';
      final adminRef = _db.collection('users').doc(uid);
      final mappingRef = _db.collection('student_ids').doc(normalizedId);
      final eventRef = _db.collection('events').doc(eventId);
      final attendanceRef = eventRef.collection('attendance').doc(normalizedId);
      final auditActor = await AtlasAudit.actor(_db, uid);
      atlasAttempt?.check();
      final auditRef = _db.collection('audit_logs').doc(auditOperationId);

      atlasAttempt?.check();
      await _db.runTransaction((transaction) async {
        final existingAudit = await AtlasOperation.wait(
          transaction.get(auditRef),
          atlasAttempt,
        );
        atlasAttempt?.check();
        if (existingAudit.exists) {
          final data = existingAudit.data() ?? <String, dynamic>{};
          if (data['performedBy'] != uid ||
              data['eventId'] != eventId ||
              data['attendanceDocumentId'] != normalizedId ||
              data['newStatus'] != attendanceStatus) {
            throw StateError('The audit operation ID is already in use.');
          }
          return;
        }
        final adminSnapshot = await AtlasOperation.wait(
          transaction.get(adminRef),
          atlasAttempt,
        );
        atlasAttempt?.check();
        final mappingSnapshot = suppliedStudentUid.isEmpty
            ? await AtlasOperation.wait(
                transaction.get(mappingRef),
                atlasAttempt,
              )
            : null;
        atlasAttempt?.check();
        final eventSnapshot = await AtlasOperation.wait(
          transaction.get(eventRef),
          atlasAttempt,
        );
        atlasAttempt?.check();
        final attendanceSnapshot = await AtlasOperation.wait(
          transaction.get(attendanceRef),
          atlasAttempt,
        );
        atlasAttempt?.check();
        final admin = adminSnapshot.data() ?? <String, dynamic>{};
        final event = eventSnapshot.data() ?? <String, dynamic>{};
        final attendance = attendanceSnapshot.data() ?? <String, dynamic>{};
        if (admin['isActive'] != true ||
            !const {'admin', 'superAdmin'}.contains(admin['role'])) {
          throw StateError(
            'Only an active administrator may change attendance.',
          );
        }
        if (!eventSnapshot.exists) {
          throw StateError('The event was not found.');
        }
        final targetStudentUid = suppliedStudentUid.isNotEmpty
            ? suppliedStudentUid
            : (mappingSnapshot?.data()?['studentRecordId'] ??
                          mappingSnapshot?.data()?['uid'])
                      ?.toString()
                      .trim() ??
                  '';
        if (targetStudentUid.isEmpty) {
          throw StateError('The student account was not found.');
        }
        final studentRef = (await AtlasStudentRecords.reference(
          _db,
          targetStudentUid,
        ));
        final studentSnapshot = await AtlasOperation.wait(
          transaction.get(studentRef),
          atlasAttempt,
        );
        atlasAttempt?.check();
        final student = studentSnapshot.data() ?? <String, dynamic>{};
        if (!studentSnapshot.exists ||
            student['studentId']?.toString().trim().toUpperCase() !=
                normalizedId) {
          throw StateError('The student profile could not be verified.');
        }

        if (event['attendancePhase'] == 'finalizing' ||
            (event['status'] == 'closed' &&
                event['attendanceFinalized'] != true)) {
          throw StateError(
            'The event is closing. Retry after finalization finishes.',
          );
        }

        // Older attendance documents may not have applied* fields. Derive the
        // previous values so changing status replaces the existing totals.
        final oldStatus = attendanceSnapshot.exists
            ? (_isStatus(attendance['appliedStatus'])
                  ? attendance['appliedStatus'] as String
                  : _calculatedStatus(attendance))
            : null;
        final oldPoints = _safeNumber(
          attendance['appliedServicePoints'] ?? attendance['servicePoints'],
        );
        final pointsFinalized = event['status'] == 'closed';
        // An explicit administrator correction applies its penalty immediately,
        // including during an ongoing event. pointsFinalized still describes
        // event closure, not whether this manual adjustment has been applied.
        // The appliedServicePoints ledger makes closure charge only a difference.
        final nextPoints = _pointsForStatus(
          attendanceStatus,
          _readPoints(event['pointsPerSignature']),
          event['noSignOut'] == true,
        );
        final totals = _counterUpdates(
          student,
          oldStatus: oldStatus,
          nextStatus: attendanceStatus,
          oldPoints: oldPoints,
          nextPoints: nextPoints,
        );
        final now = FieldValue.serverTimestamp();
        final displayName =
            [student['firstName'], student['middleName'], student['lastName']]
                .whereType<String>()
                .where((value) => value.trim().isNotEmpty)
                .join(' ');
        final oldStatusText = oldStatus ?? _calculatedStatus(attendance);
        atlasAttempt?.check();
        transaction.set(attendanceRef, {
          'eventId': eventId,
          'uid': student['uid'],
          'studentRecordId': studentRef.id,
          'studentId': normalizedId,
          'manualStatus': attendanceStatus,
          'manualStatusUpdatedBy': uid,
          'manualStatusUpdatedAt': now,
          'attendanceStatus': attendanceStatus,
          'servicePoints': nextPoints,
          'appliedStatus': attendanceStatus,
          'appliedServicePoints': nextPoints,
          'studentTotalsApplied': true,
          'pointsFinalized': pointsFinalized,
          'pointsFinalizedAt': pointsFinalized ? now : null,
          'createdAt': attendance['createdAt'] ?? now,
          'updatedAt': now,
        }, SetOptions(merge: true));
        if (totals.isNotEmpty) {
          atlasAttempt?.check();
          transaction.update(studentRef, {
            ...totals,
            'lastAttendanceEventId': eventId,
            'updatedAt': now,
          });
        }

        {
          final eventName = (event['eventName'] ?? eventId).toString();
          atlasAttempt?.check();
          transaction.set(auditRef, {
            ...auditActor,
            'action':
                'Attendance record of ${displayName.isEmpty ? normalizedId : displayName} '
                '($normalizedId) changed from $oldStatusText to $attendanceStatus '
                'for event “$eventName”',
            'actionType': 'attendanceStatusChanged',
            'status': 'completed',
            'eventId': eventId,
            'eventName': eventName,
            'attendanceDocumentId': normalizedId,
            'studentId': normalizedId,
            'studentUid': targetStudentUid,
            'studentName': displayName,
            'oldStatus': oldStatusText,
            'newStatus': attendanceStatus,
            'oldServicePoints': attendance['servicePoints'],
            'newServicePoints': nextPoints,
            'performedBy': uid,
            'createdAt': now,
            'completedAt': now,
          });
        }
      });
      atlasAttempt?.check();
    });
  }

  Future<bool> _finalizeStudent({
    required DocumentReference<Map<String, dynamic>> eventRef,
    required _RosterStudent student,
    required bool noSignOut,
    required int pointsPerSignature,
    required AtlasClosureLease lease,
  }) async {
    final atlasAttempt = AtlasOperation.current;

    // The checkpoint stores permanent profile IDs, including legacy UID IDs.
    final studentRef = _db.collection('students').doc(student.uid);
    final attendanceRef = eventRef
        .collection('attendance')
        .doc(student.studentId);
    return _db.runTransaction<bool>((transaction) async {
      await lease.check(transaction);
      final snapshots = await AtlasOperation.wait(
        Future.wait([
          transaction.get(eventRef),
          transaction.get(studentRef),
          transaction.get(attendanceRef),
        ]),
        atlasAttempt,
      );
      atlasAttempt?.check();
      final event = snapshots[0].data() ?? <String, dynamic>{};
      final currentStudent = snapshots[1].data() ?? <String, dynamic>{};
      final currentAttendance = snapshots[2].data() ?? <String, dynamic>{};
      if (!snapshots[0].exists || event['attendancePhase'] != 'finalizing') {
        throw StateError('The event is no longer being finalized.');
      }
      if (!snapshots[1].exists || currentStudent['accountStatus'] != 'active') {
        return false;
      }
      if (currentAttendance.isNotEmpty &&
          currentAttendance['uid'] != null &&
          currentAttendance['uid'] != currentStudent['uid'] &&
          currentAttendance['studentRecordId'] != studentRef.id) {
        throw StateError('Attendance record ownership does not match roster.');
      }

      final calculated = _calculatedStatus(currentAttendance);
      final completesWithoutSignOut = noSignOut && calculated == 'inOnly';
      final nextStatus = completesWithoutSignOut ? 'present' : calculated;
      final nextPoints = _pointsForStatus(
        nextStatus,
        pointsPerSignature,
        noSignOut,
      );
      final oldStatus = snapshots[2].exists
          ? (_isStatus(currentAttendance['appliedStatus'])
                ? currentAttendance['appliedStatus'] as String
                : _calculatedStatus(currentAttendance))
          : null;
      final oldPoints = _safeNumber(
        currentAttendance['appliedServicePoints'] ??
            currentAttendance['servicePoints'],
      );
      final alreadyCorrect =
          currentAttendance['studentTotalsApplied'] == true &&
          oldStatus == nextStatus &&
          oldPoints == nextPoints &&
          currentAttendance['attendanceStatus'] == nextStatus &&
          _safeNumber(currentAttendance['servicePoints']) == nextPoints &&
          currentAttendance['pointsFinalized'] == true;
      if (alreadyCorrect) {
        return true;
      }

      final totals = _counterUpdates(
        currentStudent,
        oldStatus: oldStatus,
        nextStatus: nextStatus,
        oldPoints: oldPoints,
        nextPoints: nextPoints,
      );
      final now = FieldValue.serverTimestamp();
      final attendance = <String, dynamic>{
        'eventId': eventRef.id,
        'uid': currentStudent['uid'],
        'studentRecordId': studentRef.id,
        'studentId': student.studentId,
        'attendanceStatus': nextStatus,
        if (completesWithoutSignOut) 'manualStatus': null,
        if (completesWithoutSignOut) 'creditedTimeOut': true,
        'servicePoints': nextPoints,
        'appliedStatus': nextStatus,
        'appliedServicePoints': nextPoints,
        'studentTotalsApplied': true,
        'pointsFinalized': true,
        'pointsFinalizedAt': currentAttendance['pointsFinalizedAt'] ?? now,
        'updatedAt': now,
      };
      if (!snapshots[2].exists) {
        attendance.addAll({
          'timeIn': null,
          'timeOut': null,
          'manualStatus': null,
          'faceVerified': false,
          'attendanceSource': 'event-finalization',
          'createdAt': now,
        });
      }
      atlasAttempt?.check();
      transaction.set(attendanceRef, attendance, SetOptions(merge: true));
      if (totals.isNotEmpty) {
        atlasAttempt?.check();
        transaction.update(studentRef, {
          ...totals,
          'lastAttendanceEventId': eventRef.id,
          'updatedAt': now,
        });
      }
      return true;
    });
  }

  static bool _isStatus(Object? value) => const {
    'absent',
    'present',
    'inOnly',
    'outOnly',
    'excused',
  }.contains(value);

  static String _calculatedStatus(Map<String, dynamic> data) {
    final manual = data['manualStatus'];
    if (_isStatus(manual)) {
      return manual as String;
    }
    // Excuse records may have no signatures and no manualStatus field.
    if (data['attendanceStatus'] == 'excused') {
      return 'excused';
    }
    final hasTimeIn =
        data['timeIn'] is Timestamp || data['creditedTimeIn'] == true;
    final hasTimeOut =
        data['timeOut'] is Timestamp || data['creditedTimeOut'] == true;
    if (hasTimeIn && hasTimeOut) {
      return 'present';
    }
    if (hasTimeIn) {
      return 'inOnly';
    }
    if (hasTimeOut) {
      return 'outOnly';
    }
    final stored = data['attendanceStatus'];
    return _isStatus(stored) ? stored as String : 'absent';
  }

  static num _pointsForStatus(
    String status,
    int perSignature,
    bool noSignOut,
  ) => AtlasServicePoints.forStatus(status, perSignature, noSignOut);

  static num _safeNumber(Object? value) => AtlasServicePoints.read(value);

  static int _readPoints(Object? value) {
    if (value is! num || value.toInt() <= 0 || value != value.toInt()) {
      throw StateError('The event has invalid points per signature.');
    }
    return value.toInt();
  }

  static Map<String, num> _counterUpdates(
    Map<String, dynamic> student, {
    required String? oldStatus,
    required String nextStatus,
    required num oldPoints,
    required num nextPoints,
  }) {
    const fields = ['absent', 'present', 'inOnly', 'outOnly', 'excused'];
    final updates = <String, num>{};
    for (final field in fields) {
      final delta =
          (field == nextStatus ? 1 : 0) - (field == oldStatus ? 1 : 0);
      if (delta != 0) {
        updates[field] = max(0, _safeNumber(student[field]) + delta);
      }
    }
    final pointsDelta = nextPoints - oldPoints;
    if (pointsDelta != 0) {
      updates['servicingPoints'] = max(
        0,
        _safeNumber(student['servicingPoints']) + pointsDelta,
      );
    }
    return updates;
  }

  static Map<String, num> _eventCounterUpdates(
    Map<String, dynamic> event, {
    required String? oldStatus,
    required String nextStatus,
    required num oldPoints,
    required num nextPoints,
    required bool attendanceExists,
  }) {
    const fields = ['absent', 'present', 'inOnly', 'outOnly', 'excused'];
    final updates = <String, num>{};
    for (final field in fields) {
      final delta =
          (field == nextStatus ? 1 : 0) - (field == oldStatus ? 1 : 0);
      if (delta != 0) {
        updates[field] = max(0, _safeNumber(event[field]) + delta);
      }
    }

    if (!attendanceExists) {
      updates['attendanceCount'] = _safeNumber(event['attendanceCount']) + 1;
    }
    final pointsDelta = nextPoints - oldPoints;
    if (pointsDelta != 0) {
      updates['totalServicePoints'] = max(
        0,
        _safeNumber(event['totalServicePoints']) + pointsDelta,
      );
    }
    return updates;
  }
}

class _RosterStudent {
  const _RosterStudent({required this.uid, required this.studentId});

  final String uid;
  final String studentId;
}
