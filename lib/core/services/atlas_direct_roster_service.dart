import 'dart:convert';
import 'dart:math';

import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:cloud_functions/cloud_functions.dart';
import 'package:firebase_auth/firebase_auth.dart';
import 'package:firebase_storage/firebase_storage.dart';

import 'atlas_import_hash.dart';

/// Roster management executes on this phone. The callable only deletes Auth.
class AtlasDirectRosterService {
  AtlasDirectRosterService({
    FirebaseFirestore? firestore,
    FirebaseAuth? auth,
    FirebaseFunctions? functions,
    FirebaseStorage? storage,
  }) : db = firestore ?? FirebaseFirestore.instance,
       auth = auth ?? FirebaseAuth.instance,
       functions =
           functions ??
           FirebaseFunctions.instanceFor(region: 'asia-southeast1'),
       storage = storage ?? FirebaseStorage.instance;
  final FirebaseFirestore db;
  final FirebaseAuth auth;
  final FirebaseFunctions functions;
  final FirebaseStorage storage;
  static const server = GetOptions(source: Source.server);
  DocumentReference<Map<String, dynamic>> get _state =>
      db.doc('atlas_maintenance_control/state');
  DocumentReference<Map<String, dynamic>> get _public =>
      db.doc('atlas_maintenance_status/state');
  DocumentReference<Map<String, dynamic>> get _lock =>
      db.doc('atlas_trash_control/operation');
  String get _uid => auth.currentUser?.uid ?? '';
  Future<Map<String, dynamic>> _actor() async {
    if (_uid.isEmpty) throw StateError('Sign in again.');
    final rows = await Future.wait([
      db.doc('users/$_uid').get(server),
      db.doc('admins/$_uid').get(server),
    ]);
    if (rows.any(
      (r) => r.data()?['role'] != 'superAdmin' || r.data()?['isActive'] != true,
    )) {
      throw StateError('Only a super admin can update students.');
    }
    return rows[1].data()!;
  }

  static Object? _canonical(Object? v) {
    if (v is Timestamp) return [v.seconds, v.nanoseconds];
    if (v is GeoPoint) return [v.latitude, v.longitude];
    if (v is DocumentReference) return v.path;
    if (v is Map) {
      final keys = v.keys.map((k) => k.toString()).toList()..sort();
      return {for (final k in keys) k: _canonical(v[k])};
    }
    if (v is List) return v.map(_canonical).toList();
    return v;
  }

  static String _hash(List<QueryDocumentSnapshot<Map<String, dynamic>>> docs) {
    final rows = docs.map((d) => [d.id, _canonical(d.data())]).toList()
      ..sort((a, b) => (a[0] as String).compareTo(b[0] as String));
    return atlasImportHash(jsonEncode(rows));
  }

  Future<Map<String, dynamic>> preview(
    String owner,
    String jobId,
    List<Map<String, dynamic>> rows,
  ) async {
    await _actor();
    if (owner != _uid) throw StateError('Open Update students again.');
    if ((await _state.get(server)).data()?['active'] == true) {
      throw StateError('Maintenance is running. Finish it first.');
    }
    final roster = await db.collection('students').get(server);
    final index = <String, Map<String, dynamic>>{}, owners = <String>{};
    for (final d in roster.docs) {
      final p = d.data(),
          sid = (p['studentId'] ?? '').toString().trim().toUpperCase();
      final uid = p['registrationStatus'] == 'unregistered'
          ? null
          : (p['uid'] as String?);
      if (!RegExp(r'^\d{2}-\d{5}$').hasMatch(sid) ||
          index.containsKey(sid) ||
          p['accountStatus'] == 'deleting' ||
          (uid != null && !owners.add(uid))) {
        throw StateError(
          'Check duplicate IDs or unfinished student deletions.',
        );
      }
      if (p['registrationStatus'] != 'unregistered' && uid == null) {
        throw StateError('$sid has no linked account. Repair it first.');
      }
      index[sid] = {
        'id': d.id,
        'studentId': sid,
        'uid': uid,
        'name': [p['firstName'], p['lastName']].whereType<String>().join(' '),
        'yearLevel': p['yearLevel'] ?? 0,
        'section': p['section'] ?? '',
        'previousYear': p['yearLevel'] ?? 0,
        'previousSection': p['section'] ?? '',
      };
    }
    final seen = <String>{};
    final updates = <Map<String, dynamic>>[];
    if (rows.isEmpty || rows.length > 2000) {
      throw StateError('Include 1–2,000 students.');
    }
    for (final row in rows) {
      final sid = row['studentId'].toString();
      final year = row['yearLevel'];
      final section = row['section'];
      if (!seen.add(sid) ||
          year is! int ||
          year < 1 ||
          year > 4 ||
          section is! String ||
          section.trim().isEmpty ||
          section.length > 50) {
        throw StateError('Check duplicate IDs, year and section.');
      }
      final old = index[sid];
      if (old == null) {
        throw StateError('$sid is not in the roster. Add the student first.');
      }
      updates.add({...old, 'yearLevel': year, 'section': section});
    }
    final removals = index.values
        .where((p) => !seen.contains(p['studentId']))
        .toList();
    final data = <String, dynamic>{
      'mode': 'directAuthOnly',
      'validated': false,
      'status': 'preview',
      'updates': updates,
      'removals': removals,
      'rosterHash': _hash(roster.docs),
      'updateCursor': 0,
      'deleteCursor': 0,
      'updatedCount': 0,
      'deletedCount': 0,
      'createdAt': FieldValue.serverTimestamp(),
      'updatedAt': FieldValue.serverTimestamp(),
    };
    if (utf8
            .encode(
              jsonEncode(
                _canonical(
                  data
                    ..remove('createdAt')
                    ..remove('updatedAt'),
                ),
              ),
            )
            .length >
        700000) {
      throw StateError(
        'The roster is too large. Ask the project owner for help.',
      );
    }
    data.addAll({
      'createdAt': FieldValue.serverTimestamp(),
      'updatedAt': FieldValue.serverTimestamp(),
    });
    await db.doc('admins/$owner/rosterJobs/$jobId').set(data);
    return {'success': true, 'updates': updates, 'removals': removals};
  }

  Future<void> _fence(Transaction tx, String nonce) async {
    final lock = await tx.get(_lock);
    final data = lock.data();
    if (data?['nonce'] != nonce || data?['actorUid'] != _uid) {
      throw StateError('This update paused. Resume from Maintenance.');
    }
    final until = data?['leaseUntil'];
    if (until is! Timestamp || !until.toDate().isAfter(DateTime.now())) {
      throw StateError('This update paused. Resume from Maintenance.');
    }
  }

  Future<void> _renew(String nonce) async {
    await db.runTransaction((tx) async {
      await _fence(tx, nonce);
      tx.update(_lock, {
        'leaseUntil': Timestamp.fromDate(
          DateTime.now().add(const Duration(minutes: 10)),
        ),
      });
      tx.update(_state, {
        'leaseUntil': Timestamp.fromDate(
          DateTime.now().add(const Duration(minutes: 10)),
        ),
      });
    });
  }

  Future<Map<String, dynamic>> apply(
    String owner,
    String jobId, {
    required bool Function() shouldPause,
    required void Function(String) onProgress,
  }) async {
    final actor = await _actor();
    final job = db.doc('admins/$owner/rosterJobs/$jobId');
    final nonce =
        '${_uid}_${DateTime.now().microsecondsSinceEpoch}_${Random.secure().nextInt(1 << 30)}';
    var acquired = false;
    try {
      final finished = await db.runTransaction((tx) async {
        final saved = await tx.get(job),
            state = await tx.get(_state),
            lock = await tx.get(_lock);
        final d = saved.data();
        if (d?['mode'] != 'directAuthOnly') {
          throw StateError(
            'Finish this older update with the previous app first.',
          );
        }
        if (d?['status'] == 'complete') return true;
        if (d?['status'] == 'stale') {
          throw StateError('Choose the file again for a fresh preview.');
        }
        if (state.data()?['active'] == true &&
            state.data()?['jobPath'] != job.path) {
          throw StateError('Another maintenance task is running.');
        }
        final lease = lock.data()?['leaseUntil'];
        if (lease is Timestamp && lease.toDate().isAfter(DateTime.now())) {
          throw StateError('An update is still running. Please wait.');
        }
        if (d?['validated'] != true &&
            (d?['createdAt'] is! Timestamp ||
                DateTime.now().difference(
                      (d!['createdAt'] as Timestamp).toDate(),
                    ) >
                    const Duration(days: 1))) {
          throw StateError('This preview expired. Choose the file again.');
        }
        tx.set(_lock, {
          'nonce': nonce,
          'actorUid': _uid,
          'leaseUntil': Timestamp.fromDate(
            DateTime.now().add(const Duration(minutes: 10)),
          ),
        });
        tx.set(_state, {
          'active': true,
          'operation': 'rosterUpdate',
          'mode': 'directAuthOnly',
          'scope': 'students',
          'jobPath': job.path,
          'startedBy': _uid,
          'nonce': nonce,
          'leaseUntil': Timestamp.fromDate(
            DateTime.now().add(const Duration(minutes: 10)),
          ),
          'startedAt': FieldValue.serverTimestamp(),
        });
        tx.set(_public, {
          'active': true,
          'scope': 'students',
          'updatedAt': FieldValue.serverTimestamp(),
        });
        tx.update(job, {
          'status': d?['validated'] != true ? 'validating' : 'running',
          'updatedAt': FieldValue.serverTimestamp(),
        });
        return false;
      });
      if (finished) return {'complete': true};
      acquired = true;
      var data = (await job.get(server)).data()!;
      if (data['status'] == 'validating') {
        final current = await db.collection('students').get(server);
        if (_hash(current.docs) != data['rosterHash']) {
          await db.runTransaction((tx) async {
            await _fence(tx, nonce);
            tx.update(job, {
              'status': 'stale',
              'updatedAt': FieldValue.serverTimestamp(),
            });
            tx.set(_state, {
              'active': false,
              'updatedAt': FieldValue.serverTimestamp(),
            });
            tx.set(_public, {
              'active': false,
              'updatedAt': FieldValue.serverTimestamp(),
            });
          });
          throw StateError(
            'The roster changed. Choose the file again for a fresh preview.',
          );
        }
        await job.update({
          'status': 'running',
          'validated': true,
          'updatedAt': FieldValue.serverTimestamp(),
        });
      } else if (data['status'] == 'stale') {
        throw StateError('Choose the file again for a fresh preview.');
      }
      data = (await job.get(server)).data()!;
      final updates = (data['updates'] as List)
          .map((v) => Map<String, dynamic>.from(v as Map))
          .toList();
      final removals = (data['removals'] as List)
          .map((v) => Map<String, dynamic>.from(v as Map))
          .toList();
      var u = (data['updateCursor'] as num).toInt(),
          r = (data['deleteCursor'] as num).toInt();
      while (u < updates.length && !shouldPause()) {
        final end = min(u + 20, updates.length);
        onProgress('Updating students $u of ${updates.length}…');
        await db.runTransaction((tx) async {
          await _fence(tx, nonce);
          // Read concurrently; every read completes before the first write.
          final pairs = await Future.wait(
            updates
                .sublist(u, end)
                .map(
                  (p) => Future.wait([
                    tx.get(db.doc('students/${p['id']}')),
                    tx.get(db.doc('eligible_students/${p['studentId']}')),
                  ]),
                ),
          );
          final leaseUntil = Timestamp.fromDate(
            DateTime.now().add(const Duration(minutes: 10)),
          );
          tx.update(_lock, {'leaseUntil': leaseUntil});
          tx.update(_state, {'leaseUntil': leaseUntil});
          for (var i = 0; i < pairs.length; i++) {
            final p = updates[u + i], s = pairs[i][0], e = pairs[i][1];
            if (s.data()?['studentId'] != p['studentId'] ||
                (s.data()?['uid']) != p['uid']) {
              throw StateError('A student changed. Review this update first.');
            }
            final values = {
              'yearLevel': p['yearLevel'],
              'section': p['section'],
              'updatedAt': FieldValue.serverTimestamp(),
            };
            bool changed(Map<String, dynamic>? current) =>
                current?['yearLevel'] != p['yearLevel'] ||
                current?['section'] != p['section'];
            if (changed(s.data())) {
              tx.update(s.reference, values);
            }
            if (e.exists && changed(e.data())) {
              tx.update(e.reference, values);
            }
          }
          tx.update(job, {
            'updateCursor': end,
            'updatedCount': end,
            'updatedAt': FieldValue.serverTimestamp(),
          });
        });
        u = end;
        onProgress('Processed students $u of ${updates.length}…');
      }
      while (r < removals.length && !shouldPause()) {
        await _renew(nonce);
        onProgress('Deleting students $r of ${removals.length}…');
        await _removeStudent(job, removals[r], nonce);
        r++;
        onProgress('Deleted students $r of ${removals.length}…');
        await job.update({
          'deleteCursor': r,
          'deletedCount': r,
          'updatedAt': FieldValue.serverTimestamp(),
        });
      }
      if (u == updates.length && r == removals.length && !shouldPause()) {
        onProgress('Removing linked files…');
        if (removals.isNotEmpty) {
          await _cleanStorage(storage.ref(), job.path, nonce, shouldPause);
        }
        if (!shouldPause()) {
          await _drain(
            db
                .collection('atlas_roster_targets')
                .where('jobPath', isEqualTo: job.path),
            nonce,
            (d) => _deleteLeaf(d.reference, nonce),
          );
          await db.runTransaction((tx) async {
            await _fence(tx, nonce);
            tx.set(db.doc('audit_logs/roster_${owner}_$jobId'), {
              'performedBy': _uid,
              'performedByName':
                  actor['fullName'] ?? actor['displayName'] ?? 'Super Admin',
              'performedByAdminId':
                  actor['adminId'] ?? actor['accountId'] ?? '',
              'actionType': 'studentRosterUpdated',
              'action':
                  'Processed ${updates.length} students (matching year/section kept unchanged); permanently deleted ${removals.length}.',
              'createdAt': FieldValue.serverTimestamp(),
            });
            tx.update(job, {
              'status': 'complete',
              'completedAt': FieldValue.serverTimestamp(),
              'updatedAt': FieldValue.serverTimestamp(),
              'rosterHash': FieldValue.delete(),
              'updates': FieldValue.delete(),
              'removals': FieldValue.delete(),
            });
            tx.set(_state, {
              'active': false,
              'updatedAt': FieldValue.serverTimestamp(),
            });
            tx.set(_public, {
              'active': false,
              'updatedAt': FieldValue.serverTimestamp(),
            });
          });
          return {'complete': true};
        }
      }
      await job.update({
        'status': 'paused',
        'updatedAt': FieldValue.serverTimestamp(),
      });
      return {'complete': false};
    } catch (_) {
      if (acquired) {
        try {
          await db.runTransaction((tx) async {
            await _fence(tx, nonce);
            final s = await tx.get(job);
            if (s.data()?['status'] != 'stale' &&
                s.data()?['status'] != 'complete') {
              tx.update(job, {
                'status': 'paused',
                'updatedAt': FieldValue.serverTimestamp(),
              });
            }
          });
        } catch (_) {
          /* Keep resumable state after network loss. */
        }
      }
      rethrow;
    } finally {
      if (acquired) {
        try {
          await db.runTransaction((tx) async {
            final l = await tx.get(_lock);
            if (l.data()?['nonce'] == nonce) tx.delete(_lock);
          });
        } catch (_) {
          /* Expiry allows another device to resume. */
        }
      }
    }
  }

  static const _related = [
    'attendanceClosures',
    'excuseLetters',
    'offlineAttendanceRequests',
    'attendanceSubmissions',
    'notifications',
    'excuses',
    'attendanceCounterShards',
    'trashed_attendance',
    'trashed_documents',
  ];
  static const _children = [
    'faceChangeRequests',
    'attendance',
    'excuses',
    'notifications',
    'offlineAttendanceRequests',
    'messages',
  ];
  Future<void> _removeStudent(
    DocumentReference<Map<String, dynamic>> job,
    Map<String, dynamic> p,
    String nonce,
  ) async {
    final id = p['id'] as String,
        sid = p['studentId'] as String,
        uid = p['uid'] as String?;
    final ref = db.doc('students/$id');
    final existing = await ref.get(server);
    final marker = db.doc('atlas_roster_targets/$id');
    if (!existing.exists) {
      final prior = await marker.get(server);
      if (prior.data()?['jobPath'] == job.path &&
          prior.data()?['dataDeleted'] == true) {
        return;
      }
      throw StateError(
        'A student is missing. Ask the project owner to review the update.',
      );
    }
    await db.runTransaction((tx) async {
      await _fence(tx, nonce);
      final current = await tx.get(ref);
      DocumentSnapshot<Map<String, dynamic>>? user, mapping, admin;
      if (uid != null) {
        user = await tx.get(db.doc('users/$uid'));
        admin = await tx.get(db.doc('admins/$uid'));
      }
      mapping = await tx.get(db.doc('student_ids/$sid'));
      final archived = await tx.get(db.doc('trashed_students/$id'));
      if (archived.exists) {
        throw StateError('This student also exists in Trash. Review it first.');
      }
      if (current.data()?['studentId'] != sid ||
          current.data()?['uid'] != uid ||
          (uid != null &&
              (user?.data()?['role'] != 'student' || admin!.exists)) ||
          (mapping.exists &&
              (mapping.data()?['studentRecordId'] ?? mapping.data()?['uid']) !=
                  id)) {
        throw StateError(
          'The student identity changed. Review it before deleting.',
        );
      }
      final target = {
        'recordId': id,
        'studentId': sid,
        'uid': uid,
        'jobPath': job.path,
        'dataDeleted': false,
      };
      for (final key in {id, sid, ?uid}) {
        tx.set(db.doc('atlas_roster_targets/$key'), target);
      }
      tx.update(ref, {
        'accountStatus': 'deleting',
        'isActive': false,
        'updatedAt': FieldValue.serverTimestamp(),
      });
    });
    if (uid != null) {
      await db.runTransaction((tx) async {
        await _fence(tx, nonce);
        final user = await tx.get(db.doc('users/$uid'));
        if (user.data()?['role'] != 'student') {
          throw StateError('An administrator account is protected.');
        }
        tx.update(user.reference, {
          'isActive': false,
          'updatedAt': FieldValue.serverTimestamp(),
        });
      });
      final result = await functions
          .httpsCallable(
            'deleteStudentRosterAuth',
            options: HttpsCallableOptions(timeout: const Duration(seconds: 60)),
          )
          .call<Map<String, dynamic>>({
            'jobPath': job.path,
            'recordId': id,
            'nonce': nonce,
          });
      if (result.data['success'] != true) {
        throw StateError(
          'Account deletion was not confirmed. Resume from Maintenance.',
        );
      }
    }
    // Root and archived event records both remain discoverable by stable identity.
    for (final field in ['studentRecordId', 'studentId', 'uid']) {
      final value = field == 'studentRecordId'
          ? id
          : field == 'studentId'
          ? sid
          : uid ?? id;
      await _drain(
        db.collectionGroup('attendance').where(field, isEqualTo: value),
        nonce,
        (d) => _deleteAttendance(d.reference, nonce),
      );
    }
    // Include older event attendance documents identified only by document ID.
    final events = await db.collection('events').get(server);
    for (final e in events.docs) {
      for (final key in {sid, id, ?uid}) {
        await _deleteAttendance(
          e.reference.collection('attendance').doc(key),
          nonce,
        );
      }
    }
    for (final collection in _related) {
      for (final field in [
        'studentRecordId',
        'uid',
        'studentUid',
        'studentId',
      ]) {
        for (final value in field == 'studentId' ? {sid} : {id, ?uid}) {
          await _drain(
            db.collection(collection).where(field, isEqualTo: value),
            nonce,
            (d) => _deleteTree(d.reference, nonce),
          );
        }
      }
    }
    for (final field in ['uid', 'studentUid', 'studentId']) {
      for (final value in field == 'studentId' ? {sid} : {id, ?uid}) {
        await _drain(
          db.collectionGroup('excuses').where(field, isEqualTo: value),
          nonce,
          (d) => _deleteTree(d.reference, nonce),
        );
      }
    }
    for (final key in {id, ?uid}) {
      for (final collection in [
        'face_change_requests',
        'users',
        'student_private',
        'registration_faces',
      ]) {
        final r = db.doc('$collection/$key');
        if (collection == 'users') {
          final user = await r.get(server);
          if (user.exists && user.data()?['role'] != 'student') {
            throw StateError('An administrator account is protected.');
          }
        }
        await _deleteTree(r, nonce);
      }
    }
    for (final child in _children) {
      await _drain(
        ref.collection(child),
        nonce,
        (d) => _deleteTree(d.reference, nonce),
      );
    }
    await db.runTransaction((tx) async {
      await _fence(tx, nonce);
      tx.delete(db.doc('student_ids/$sid'));
      tx.delete(db.doc('eligible_students/$sid'));
      tx.delete(ref);
      for (final key in {id, sid, ?uid}) {
        tx.update(db.doc('atlas_roster_targets/$key'), {'dataDeleted': true});
      }
    });
  }

  Future<void> _drain(
    Query<Map<String, dynamic>> q,
    String nonce,
    Future<void> Function(QueryDocumentSnapshot<Map<String, dynamic>>) action,
  ) async {
    for (;;) {
      await _renew(nonce);
      final page = await q.limit(50).get(server);
      if (page.docs.isEmpty) return;
      for (final d in page.docs) {
        await action(d);
      }
    }
  }

  Future<void> _deleteTree(
    DocumentReference<Map<String, dynamic>> ref,
    String nonce,
  ) async {
    for (final child in _children) {
      await _drain(
        ref.collection(child),
        nonce,
        (d) => _deleteLeaf(d.reference, nonce),
      );
    }
    await _deleteLeaf(ref, nonce);
  }

  Future<void> _deleteLeaf(
    DocumentReference<Map<String, dynamic>> ref,
    String nonce,
  ) async {
    await db.runTransaction((tx) async {
      await _fence(tx, nonce);
      final d = await tx.get(ref);
      if (d.exists) tx.delete(ref);
    });
  }

  Future<void> _deleteAttendance(
    DocumentReference<Map<String, dynamic>> ref,
    String nonce,
  ) async {
    if (ref.parent.parent?.parent.id != 'events') {
      await _deleteLeaf(ref, nonce);
      return;
    }
    await db.runTransaction((tx) async {
      await _fence(tx, nonce);
      final row = await tx.get(ref);
      final eventRef = ref.parent.parent!;
      final event = await tx.get(eventRef);
      if (!row.exists) return;
      final d = row.data()!;
      final status = (d['attendanceStatus'] ?? d['appliedStatus'] ?? '')
          .toString();
      final key = [
        'absent',
        'present',
        'inOnly',
        'outOnly',
        'excused',
      ].where((s) => s.toLowerCase() == status.toLowerCase()).firstOrNull;
      if (key == null) {
        throw StateError('An attendance status needs review before deleting.');
      }
      num number(Object? v) => v is num && v.isFinite && v >= 0 ? v : 0;
      if (event.exists && event.data()?['status'] == 'closed') {
        final e = event.data()!;
        final points = number(d['appliedServicePoints'] ?? d['servicePoints']);
        tx.update(eventRef, {
          key: max(0, number(e[key]) - 1),
          'attendanceCount': max(0, number(e['attendanceCount']) - 1),
          'totalServicePoints': max(
            0,
            number(e['totalServicePoints']) - points,
          ),
          'updatedAt': FieldValue.serverTimestamp(),
        });
      }
      tx.delete(ref);
    });
  }

  Future<void> _cleanStorage(
    Reference root,
    String jobPath,
    String nonce,
    bool Function() shouldPause,
  ) async {
    String? token;
    do {
      if (shouldPause()) return;
      await _renew(nonce);
      var pageStarted = DateTime.now();
      final page = await root.list(
        ListOptions(maxResults: 100, pageToken: token),
      );
      for (final folder in page.prefixes) {
        await _cleanStorage(folder, jobPath, nonce, shouldPause);
        if (shouldPause()) return;
      }
      for (final file in page.items) {
        if (shouldPause()) return;
        if (DateTime.now().difference(pageStarted) >
            const Duration(minutes: 1)) {
          await _renew(nonce);
          pageStarted = DateTime.now();
        }
        final meta = await file.getMetadata();
        final parts = file.fullPath.split('/');
        final m = meta.customMetadata ?? <String, String>{};
        final keys = <String>{
          if (['students', 'student_uploads'].contains(parts.first) &&
              parts.length > 1)
            parts[1],
          if (parts.first == 'excuse_letters' && parts.length > 2) ...[
            parts[1],
            parts[2],
          ],
          ?m['uid'],
          ?m['studentUid'],
          ?m['studentId'],
        };
        var remove = false;
        for (final key in keys) {
          if (key.isEmpty || key.contains('/')) continue;
          final target = await db.doc('atlas_roster_targets/$key').get(server);
          if (target.data()?['jobPath'] == jobPath &&
              target.data()?['dataDeleted'] == true) {
            remove = true;
          }
        }
        if (remove) {
          try {
            await file.delete();
          } on FirebaseException catch (e) {
            if (e.code != 'object-not-found') rethrow;
          }
        }
      }
      token = page.nextPageToken;
    } while (token != null);
  }
}
