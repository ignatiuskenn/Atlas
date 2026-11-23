import 'dart:async';
import 'dart:convert';

import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:firebase_auth/firebase_auth.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';

import 'atlas_operation.dart';

/// A compact, expiring marker; it is never counted as completed attendance.
class AtlasAttendanceReservation {
  static const lease = Duration(seconds: 120);

  // Admission tokens are separate from face-verified submission payloads.
  static const _tokenStorage = FlutterSecureStorage();
  static final _tokenQueues = <String, Future<void>>{};
  static final _releases = <String, Future<void>>{};
  static final _admissionReleases = <String, Future<void>>{};

  static String _tokenKey(String uid, String eventId, String action) =>
      'atlas_reservation_${base64Url.encode(utf8.encode('$uid/$eventId/$action'))}';

  static String _releaseKey(
    FirebaseFirestore db,
    String uid,
    String eventId,
    String studentId,
    String action,
    String requestId,
  ) => jsonEncode([db.app.name, uid, eventId, studentId, action, requestId]);

  static Future<T> _withTokenLock<T>(String key, Future<T> Function() work) {
    final previous = _tokenQueues[key] ?? Future<void>.value();
    final result = previous.then((_) => work());
    final done = result.then<void>(
      (_) {},
      onError: (Object _, StackTrace _) {},
    );
    _tokenQueues[key] = done;
    unawaited(
      done.whenComplete(() {
        if (identical(_tokenQueues[key], done)) {
          _tokenQueues.remove(key);
        }
      }),
    );
    return result;
  }

  static Future<void> _rememberOnlineToken({
    required String uid,
    required String studentId,
    required String eventId,
    required String action,
    required String requestId,
  }) => _withTokenLock(_tokenKey(uid, eventId, action), () async {
    if (FirebaseAuth.instance.currentUser?.uid != uid) {
      throw StateError('Your account changed. Sign in again.');
    }
    await _tokenStorage.write(
      key: _tokenKey(uid, eventId, action),
      value: jsonEncode({
        'uid': uid,
        'studentId': studentId,
        'eventId': eventId,
        'action': action,
        'requestId': requestId,
      }),
    );
  });

  static Future<void> _forgetOnlineToken(
    String uid,
    String eventId,
    String action,
    String requestId,
  ) => _withTokenLock(_tokenKey(uid, eventId, action), () async {
    final key = _tokenKey(uid, eventId, action);
    final encoded = await _tokenStorage.read(key: key);
    if (encoded == null) return;
    final data = jsonDecode(encoded);
    // Old cancellation must never erase a newer request's token.
    if (data is Map && data['uid'] == uid && data['requestId'] == requestId) {
      await _tokenStorage.delete(key: key);
    }
  });

  /// Recover only this phone's token, confirmed against the server marker.
  /// Reading the marker never grants face verification or extends its lease.
  static Future<String?> recoverOnlineRequestId({
    required FirebaseFirestore db,
    required String uid,
    required String studentId,
    required String eventId,
    required String action,
  }) async {
    if (FirebaseAuth.instance.currentUser?.uid != uid) {
      throw StateError('Your account changed. Sign in again.');
    }
    final encoded = await _withTokenLock(
      _tokenKey(uid, eventId, action),
      () => _tokenStorage.read(key: _tokenKey(uid, eventId, action)),
    );
    if (encoded == null) return null;
    final decoded = jsonDecode(encoded);
    if (decoded is! Map ||
        decoded['uid'] != uid ||
        decoded['studentId'] != studentId ||
        decoded['eventId'] != eventId ||
        decoded['action'] != action ||
        decoded['requestId'] is! String) {
      throw StateError(
        'The saved attempt is invalid. Contact an administrator.',
      );
    }
    final requestId = decoded['requestId'] as String;
    // Finish any local cancellation before deciding whether this ID is reusable.
    final releaseKey = _releaseKey(
      db,
      uid,
      eventId,
      studentId,
      action,
      requestId,
    );
    final release = _admissionReleases[releaseKey] ?? _releases[releaseKey];
    if (release != null) await release;
    final marker = (await reference(
      db,
      eventId,
      studentId,
      action,
    ).get(const GetOptions(source: Source.server))).data();
    if (FirebaseAuth.instance.currentUser?.uid != uid) {
      throw StateError('Your account changed. Sign in again.');
    }
    // A token may have been saved just before a transaction whose outcome
    // is unknown. Keep its identity when the server has no marker yet.
    if (marker == null) return requestId;
    final recovered =
        marker['studentId'] == studentId &&
        marker['eventId'] == eventId &&
        marker['action'] == action &&
        marker['onlineAttempt'] == true &&
        live(marker, requestId, uid, DateTime.now());
    if (recovered) return requestId;
    // Failed reads do not reach here, so uncertainty preserves the local token.
    await _forgetOnlineToken(uid, eventId, action, requestId);
    return null;
  }

  static DocumentReference<Map<String, dynamic>> reference(
    FirebaseFirestore db,
    String eventId,
    String studentId,
    String action,
  ) => db
      .collection('attendanceSubmissions')
      .doc('${eventId}__${studentId}__$action');

  static bool live(
    Map<String, dynamic>? marker,
    String requestId,
    String uid,
    DateTime now,
  ) {
    final created = marker?['createdAt'];
    return marker?['uid'] == uid &&
        marker?['requestId'] == requestId &&
        marker?['state'] == 'pending' &&
        created is Timestamp &&
        now.isBefore(created.toDate().add(lease));
  }

  /// Matches the existing rules' capture window before attempting a marker.
  /// This does not replace server-side authorization or grant attendance.
  static void validateCaptureWindow(
    Map<String, dynamic> event,
    String action,
    DateTime capturedAt,
  ) {
    DateTime? date(Object? value) => value is Timestamp
        ? value.toDate()
        : value is DateTime
        ? value
        : null;
    final closed =
        event['status'] == 'closed' &&
        const {'finalizing', 'closed'}.contains(event['attendancePhase']);
    if (event['status'] == 'closed' && !closed) {
      throw StateError('The event is closing. Retry after closure finishes.');
    }
    if (action != 'signIn' && action != 'signOut') {
      throw StateError('Invalid attendance action.');
    }
    final phase = event['attendancePhase'];
    final allowed = action == 'signIn'
        ? const {'signInOpen', 'signInClosed', 'signOutOpen', 'finalizing'}
        : const {'signOutOpen', 'finalizing'};
    if (!closed && (event['status'] != 'ongoing' || !allowed.contains(phase))) {
      throw StateError(
        'The event is not accepting this attendance action yet.',
      );
    }
    if (action == 'signOut' && event['noSignOut'] == true) {
      throw StateError('This event does not have a sign-out.');
    }
    final opening = date(
      action == 'signIn'
          ? event['eventStartedAt']
          : event['outStart'] ?? event['signOutStart'],
    );
    final eventEnd = date(event['eventClosedAt'] ?? event['endTime']);
    final closing = action == 'signIn'
        ? date(event['signInCutoff']) ?? (closed ? eventEnd : null)
        : eventEnd;
    if (opening == null || (closed && closing == null)) {
      throw StateError(
        'The actual attendance schedule is not available. Ask an administrator to check the event.',
      );
    }
    if (capturedAt.isBefore(opening)) {
      throw StateError(
        action == 'signIn'
            ? 'The sign-in was captured before sign-in opened.'
            : 'The sign-out was captured before sign-out opened.',
      );
    }
    if (closing != null && capturedAt.isAfter(closing)) {
      throw StateError(
        action == 'signIn'
            ? 'The sign-in was captured after the sign-in cutoff.'
            : 'The sign-out was captured after the event closed.',
      );
    }
    if (capturedAt.isAfter(DateTime.now())) {
      // Server rules permit no future timestamp. Keep the request retryable.
      throw StateError(
        'The capture time is ahead of the current time. Check automatic date and time, then retry the pending request.',
      );
    }
  }

  static Future<void> begin({
    required FirebaseFirestore db,
    required String uid,
    required String studentId,
    required String eventId,
    required String action,
    required String requestId,
    required DateTime capturedAt,
    bool onlineAttempt = false,
  }) async {
    final attempt = AtlasOperation.current;
    final markerRef = reference(db, eventId, studentId, action);
    final releaseKey = _releaseKey(
      db,
      uid,
      eventId,
      studentId,
      action,
      requestId,
    );
    final previousRelease =
        _admissionReleases[releaseKey] ?? _releases[releaseKey];
    if (previousRelease != null) await previousRelease;
    attempt?.check();
    final admissionSettled = Completer<void>();
    Future<void>? cleanup;
    void releaseAfterAdmission() {
      cleanup ??= () async {
        await admissionSettled.future;
        await cancel(
          db: db,
          uid: uid,
          eventId: eventId,
          studentId: studentId,
          action: action,
          requestId: requestId,
        );
      }();
      final runningCleanup = cleanup!;
      _admissionReleases[releaseKey] = runningCleanup;
      unawaited(
        runningCleanup.whenComplete(() {
          if (identical(_admissionReleases[releaseKey], runningCleanup)) {
            _admissionReleases.remove(releaseKey);
          }
        }),
      );
    }

    attempt?.onCancel(releaseAfterAdmission);
    Future<void>? transaction;
    try {
      attempt?.check();
      if (onlineAttempt) {
        await _rememberOnlineToken(
          uid: uid,
          studentId: studentId,
          eventId: eventId,
          action: action,
          requestId: requestId,
        );
        attempt?.check();
      }
      transaction = db.runTransaction<void>(
        (tx) async {
          final docs = await Future.wait([
            tx.get(db.collection('events').doc(eventId)),
            tx.get(markerRef),
            tx.get(db.doc('atlas_maintenance_status/state')),
          ]);
          attempt?.check();
          final event = docs[0].data();
          final marker = docs[1].data();
          final maintenance = docs[2].data();
          if (maintenance?['active'] == true &&
              maintenance?['scope'] != 'logs') {
            throw StateError(
              'App is under maintenance. Please try again later.',
            );
          }
          if (event == null) {
            throw StateError('The event was not found.');
          }
          if (marker?['requestId'] == requestId && marker?['uid'] == uid) {
            // Retrying never extends the server timestamp or holds closure forever.
            if (marker?['state'] == 'pending') {
              if (onlineAttempt &&
                  !live(marker, requestId, uid, DateTime.now())) {
                throw StateError(
                  'This attendance attempt expired. Start again while attendance is open.',
                );
              }
              return;
            }
            if (marker?['state'] == 'completed') {
              return;
            }
          }
          if (event['status'] == 'closed') {
            if (onlineAttempt) {
              throw StateError(
                'Attendance is closed. No new attempts can start.',
              );
            }
            validateCaptureWindow(event, action, capturedAt);
            return;
          }
          final priorCreated = marker?['createdAt'];
          if (marker?['state'] == 'pending' &&
              priorCreated is Timestamp &&
              DateTime.now().isBefore(priorCreated.toDate().add(lease))) {
            throw StateError(
              'Another attendance upload is already in progress. Wait for it to finish before retrying.',
            );
          }
          if (event['attendancePhase'] == 'finalizing') {
            throw StateError(
              'The event is closing. Keep this verified request and retry after closure.',
            );
          }
          if (event['status'] != 'ongoing') {
            throw StateError('The event is not accepting attendance.');
          }
          if (onlineAttempt &&
              event['attendancePhase'] !=
                  (action == 'signIn' ? 'signInOpen' : 'signOutOpen')) {
            throw StateError('Attendance is closed for this action.');
          }
          if (onlineAttempt) {
            if (action != 'signIn' && action != 'signOut') {
              throw StateError('Invalid attendance action.');
            }
            if (action == 'signOut' && event['noSignOut'] == true) {
              throw StateError('This event does not have a sign-out.');
            }
            final opening = action == 'signIn'
                ? event['eventStartedAt']
                : event['outStart'] ?? event['signOutStart'];
            if (opening is! Timestamp) {
              throw StateError(
                'The attendance schedule is missing. Ask an administrator to check it.',
              );
            }
            // The rules validate the actual admission time using the server
            // timestamp below. Do not validate it against the phone's clock.
          } else {
            validateCaptureWindow(event, action, capturedAt);
          }
          attempt?.check();
          tx.set(markerRef, {
            'uid': uid,
            'studentId': studentId,
            'eventId': eventId,
            'action': action,
            'requestId': requestId,
            'capturedAt': onlineAttempt
                ? FieldValue.serverTimestamp()
                : Timestamp.fromDate(capturedAt.toUtc()),
            'state': 'pending',
            if (onlineAttempt) 'onlineAttempt': true,
            'createdAt': FieldValue.serverTimestamp(),
          });
        },
        timeout: const Duration(seconds: 30),
        maxAttempts: 3,
      );
      // Observe completion independently of AtlasOperation.wait: cancellation
      // can win that race while Firestore is still committing the marker.
      unawaited(
        transaction.then<void>(
          (_) {
            if (!admissionSettled.isCompleted) admissionSettled.complete();
          },
          onError: (Object _, StackTrace _) {
            if (!admissionSettled.isCompleted) admissionSettled.complete();
          },
        ),
      );
      await AtlasOperation.wait(transaction, attempt);
      attempt?.check();
    } finally {
      if (transaction == null && !admissionSettled.isCompleted) {
        admissionSettled.complete();
      }
      if (attempt?.isCancelled == true) releaseAfterAdmission();
    }
  }

  /// A concurrent finalizer can invalidate a transaction's proposed deltas.
  /// Retry only the same still-live, pre-closure request; rules remain authoritative.
  static Future<bool> mayRetryClosureConflict({
    required FirebaseFirestore db,
    required String uid,
    required String eventId,
    required String studentId,
    required String action,
    required String requestId,
  }) async {
    if (FirebaseAuth.instance.currentUser?.uid != uid) {
      return false;
    }
    try {
      const server = GetOptions(source: Source.server);
      final docs = await Future.wait([
        db.collection('events').doc(eventId).get(server),
        reference(db, eventId, studentId, action).get(server),
      ]);
      final event = docs[0].data();
      final marker = docs[1].data();
      final closedAt = event?['eventClosedAt'];
      final createdAt = marker?['createdAt'];
      return event?['status'] == 'closed' &&
          const {'finalizing', 'closed'}.contains(event?['attendancePhase']) &&
          closedAt is Timestamp &&
          createdAt is Timestamp &&
          !createdAt.toDate().isAfter(closedAt.toDate()) &&
          live(marker, requestId, uid, DateTime.now());
    } catch (_) {
      return false;
    }
  }

  /// Best-effort release; a disconnected phone is recovered by lease expiry.
  static Future<void> cancel({
    required FirebaseFirestore db,
    required String uid,
    required String eventId,
    required String studentId,
    required String action,
    required String requestId,
  }) {
    final key = _releaseKey(db, uid, eventId, studentId, action, requestId);
    final existing = _releases[key];
    if (existing != null) return existing;
    final work = _cancelAndForget(
      db: db,
      uid: uid,
      eventId: eventId,
      studentId: studentId,
      action: action,
      requestId: requestId,
    );
    _releases[key] = work;
    unawaited(
      work.whenComplete(() {
        if (identical(_releases[key], work)) _releases.remove(key);
      }),
    );
    return work;
  }

  static Future<void> _cancelAndForget({
    required FirebaseFirestore db,
    required String uid,
    required String eventId,
    required String studentId,
    required String action,
    required String requestId,
  }) async {
    if (FirebaseAuth.instance.currentUser?.uid != uid) return;
    final ref = reference(db, eventId, studentId, action);
    try {
      final released = await db.runTransaction<bool>(
        (tx) async {
          final snapshot = await tx.get(ref);
          if (!snapshot.exists) return false;
          if (snapshot.data()?['requestId'] != requestId) return true;
          if (snapshot.data()?['uid'] == uid &&
              snapshot.data()?['requestId'] == requestId &&
              snapshot.data()?['state'] == 'pending') {
            tx.update(ref, {'state': 'cancelled'});
            return true;
          }
          return snapshot.data()?['uid'] == uid &&
              const {
                'cancelled',
                'completed',
              }.contains(snapshot.data()?['state']);
        },
        timeout: const Duration(seconds: 10),
        maxAttempts: 1,
      );
      if (released) {
        await _forgetOnlineToken(uid, eventId, action, requestId);
      }
    } catch (_) {
      // An unknown cancellation outcome retains the token for reconciliation.
      // The original server timestamp still bounds the reservation lifetime.
    }
  }

  /// One listener, not repeated full queries. A timer only expires local leases.
  static Future<void> waitForUploads(
    FirebaseFirestore db,
    String eventId,
    DateTime serverClosedAt,
  ) async {
    final attempt = AtlasOperation.current;
    final elapsed = Stopwatch()..start();
    final ready = Completer<void>();
    QuerySnapshot<Map<String, dynamic>>? latest;
    void evaluate() {
      if (ready.isCompleted) {
        return;
      }
      if (attempt?.isCancelled == true) {
        ready.completeError(const AtlasCancelled());
        return;
      }
      if (latest == null || latest!.metadata.isFromCache) {
        return;
      }
      final now = serverClosedAt.add(elapsed.elapsed);
      final active = latest!.docs.where((doc) {
        final data = doc.data();
        final created = data['createdAt'];
        return data['state'] == 'pending' &&
            created is Timestamp &&
            now.isBefore(created.toDate().add(lease));
      }).length;
      if (active == 0) {
        ready.complete();
        return;
      }
      AtlasOperation.report(
        'Waiting for $active verified attendance upload${active == 1 ? '' : 's'} before marking absence…',
      );
    }

    final subscription = db
        .collection('attendanceSubmissions')
        .where('eventId', isEqualTo: eventId)
        .snapshots(includeMetadataChanges: true)
        .listen(
          (snapshot) {
            latest = snapshot;
            evaluate();
          },
          onError: (Object error, StackTrace stack) {
            if (!ready.isCompleted) {
              ready.completeError(error, stack);
            }
          },
        );
    final timer = Timer.periodic(const Duration(seconds: 1), (_) {
      if (attempt?.isCancelled == true) {
        if (!ready.isCompleted) {
          ready.completeError(const AtlasCancelled());
        }
      } else {
        evaluate();
      }
    });
    try {
      await AtlasOperation.wait(
        ready.future.timeout(const Duration(seconds: 150)),
        attempt,
      );
    } finally {
      timer.cancel();
      elapsed.stop();
      await subscription.cancel();
    }
  }
}
