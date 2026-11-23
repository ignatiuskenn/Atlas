import 'dart:async';
import 'dart:convert';
import 'dart:math';

import 'package:cloud_firestore/cloud_firestore.dart';

/// Durable roster/cursor with a fenced owner. No background function is needed.
class AtlasClosureLease {
  AtlasClosureLease._(this.db, this.ref, this.uid, this.token);
  final FirebaseFirestore db;
  final DocumentReference<Map<String, dynamic>> ref;
  final String uid, token;
  Timer? _timer;
  bool _renewing = false;
  bool _lost = false;
  static const lifetime = Duration(minutes: 3);
  static Future<AtlasClosureLease?> acquire(
    FirebaseFirestore db,
    String eventId,
    String uid,
  ) async {
    final ref = db.collection('attendanceClosures').doc(eventId);
    final token = base64UrlEncode(
      List.generate(24, (_) => Random.secure().nextInt(256)),
    ).replaceAll('=', '');
    final claimed = await db.runTransaction<bool>((tx) async {
      final event = await tx.get(db.collection('events').doc(eventId));
      final prior = await tx.get(ref);
      if (!event.exists) {
        throw StateError('The event was not found.');
      }
      if (event.get('status') == 'closed' &&
          event.data()?['attendanceFinalized'] == true) {
        return false;
      }
      final data = prior.data();
      final heartbeat = data?['updatedAt'];
      if (data?['state'] == 'running' &&
          data?['ownerUid'] != uid &&
          heartbeat is Timestamp &&
          DateTime.now().isBefore(heartbeat.toDate().add(lifetime))) {
        throw StateError(
          'Another administrator is closing this event. Recovery will be available if their connection stops.',
        );
      }
      tx.set(ref, {
        'eventId': eventId,
        'ownerUid': uid,
        'token': token,
        'state': 'running',
        'updatedAt': FieldValue.serverTimestamp(),
        'cursor': data?['cursor'] ?? 0,
        'roster': data?['roster'],
      });
      return true;
    });
    if (!claimed) {
      return null;
    }
    final lease = AtlasClosureLease._(db, ref, uid, token);
    lease._timer = Timer.periodic(const Duration(seconds: 30), (_) {
      unawaited(lease._renew());
    });
    return lease;
  }

  Future<void> check(Transaction tx) async {
    if (_lost) {
      throw StateError(
        'Closure ownership changed. Reopen this event to resume.',
      );
    }
    final current = await tx.get(ref);
    if (current.data()?['token'] != token ||
        current.data()?['state'] != 'running') {
      _lost = true;
      throw StateError(
        'Another administrator resumed closure. Refresh this event.',
      );
    }
  }

  Future<void> _renew() async {
    if (_renewing || _lost) {
      return;
    }
    _renewing = true;
    try {
      await db.runTransaction((tx) async {
        await check(tx);
        tx.update(ref, {'updatedAt': FieldValue.serverTimestamp()});
      });
    } catch (_) {
      /* A disconnected owner is recovered through the server lease. */
    } finally {
      _renewing = false;
    }
  }

  Future<Map<String, dynamic>> progress() async =>
      (await ref.get(const GetOptions(source: Source.server))).data()!;
  Future<void> checkpoint({
    List<Map<String, dynamic>>? roster,
    required int cursor,
  }) => db.runTransaction((tx) async {
    await check(tx);
    tx.update(ref, {
      'cursor': cursor,
      'roster': ?roster,
      'updatedAt': FieldValue.serverTimestamp(),
    });
  });
  Future<void> finish() async {
    _timer?.cancel();
    await db.runTransaction((tx) async {
      await check(tx);
      tx.update(ref, {
        'state': 'complete',
        'updatedAt': FieldValue.serverTimestamp(),
      });
    });
  }

  Future<void> release() async {
    _timer?.cancel();
    try {
      await db.runTransaction((tx) async {
        final current = await tx.get(ref);
        if (current.data()?['token'] == token &&
            current.data()?['state'] == 'running') {
          tx.update(ref, {
            'state': 'paused',
            'updatedAt': FieldValue.serverTimestamp(),
          });
        }
      });
    } catch (_) {
      /* The lease expires even if release cannot reach the server. */
    }
  }
}
