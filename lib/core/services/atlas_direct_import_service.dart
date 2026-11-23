import 'dart:convert';
import 'dart:math' as math;

import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:firebase_auth/firebase_auth.dart';

import 'atlas_audit.dart';
import 'atlas_import_hash.dart';
import 'atlas_maintenance_status.dart';
import 'atlas_operation.dart';

/// All domain writes are one row per transaction. The workbook stays on-device.
/// Preview tokens describe records/settings; unrelated summary changes do not
/// invalidate the preview. Firestore rules independently restrict imports.
class AtlasDirectImportService {
  AtlasDirectImportService({FirebaseFirestore? firestore, FirebaseAuth? auth})
    : db = firestore ?? FirebaseFirestore.instance,
      auth = auth ?? FirebaseAuth.instance;
  final FirebaseFirestore db;
  final FirebaseAuth auth;
  Map<String, dynamic>? _cachedActor;
  DateTime _actorUntil = DateTime.fromMillisecondsSinceEpoch(0);
  Future<Map<String, dynamic>>? _actorPending;
  final _mappingReads =
      <String, Future<DocumentSnapshot<Map<String, dynamic>>>>{};

  /// A fresh server-read cache for each preview or confirmed upload.
  /// Identity mappings are still checked again inside each transaction.
  void beginPass() {
    _mappingReads.clear();
    _cachedActor = null;
    _actorUntil = DateTime.fromMillisecondsSinceEpoch(0);
  }

  Future<DocumentSnapshot<Map<String, dynamic>>> _mapping(
    DocumentReference<Map<String, dynamic>> ref,
  ) {
    return _mappingReads.putIfAbsent(ref.path, () {
      late final Future<DocumentSnapshot<Map<String, dynamic>>> read;
      read = ref
          .get(const GetOptions(source: Source.server))
          .then(
            (snapshot) => snapshot,
            onError: (Object error, StackTrace stack) {
              // Do not cache a failed network read for the rest of this pass.
              if (identical(_mappingReads[ref.path], read)) {
                _mappingReads.remove(ref.path);
              }
              Error.throwWithStackTrace(error, stack);
            },
          );
      return read;
    });
  }

  static const statuses = ['absent', 'present', 'inOnly', 'outOnly', 'excused'];
  Future<Map<String, dynamic>> _actor() {
    // Concurrent preview rows share the same in-flight authorization read.
    return _actorPending ??= _loadActor().whenComplete(() {
      _actorPending = null;
    });
  }

  Future<Map<String, dynamic>> _loadActor() async {
    final user = auth.currentUser;
    if (user == null) {
      throw StateError('Sign in again.');
    }
    if (_cachedActor?['performedBy'] == user.uid &&
        DateTime.now().isBefore(_actorUntil)) {
      return _cachedActor!;
    }
    await AtlasMaintenanceStatus.checkBeforeWrite(includesAudit: true);
    final docs = await Future.wait([
      db
          .collection('users')
          .doc(user.uid)
          .get(const GetOptions(source: Source.server)),
      db
          .collection('admins')
          .doc(user.uid)
          .get(const GetOptions(source: Source.server)),
    ]);
    AtlasOperation.check();
    if (auth.currentUser?.uid != user.uid ||
        docs[0].data()?['role'] != 'superAdmin' ||
        docs[1].data()?['role'] != 'superAdmin' ||
        docs[0].data()?['isActive'] != true ||
        docs[1].data()?['isActive'] != true ||
        docs[1].data()?['deletionStatus'] == 'deleting') {
      throw StateError('Only an active super admin may import records.');
    }
    _cachedActor = {
      ...await AtlasAudit.actor(db, user.uid),
      'performedBy': user.uid,
    };
    _actorUntil = DateTime.now().add(const Duration(seconds: 15));
    return _cachedActor!;
  }

  static Object? _canonical(Object? v) {
    if (v is Timestamp) {
      return {'seconds': v.seconds, 'nanoseconds': v.nanoseconds};
    }
    if (v is Map) {
      final keys = v.keys.map((k) => k.toString()).toList()..sort();
      return {for (final k in keys) k: _canonical(v[k])};
    }
    if (v is GeoPoint) {
      return {'latitude': v.latitude, 'longitude': v.longitude};
    }
    if (v is DocumentReference) {
      return v.path;
    }
    if (v is List) {
      return v.map(_canonical).toList();
    }
    return v;
  }

  static String _version(Map<String, dynamic>? data) =>
      data == null ? 'missing' : atlasImportHash(jsonEncode(_canonical(data)));
  static String _policy(Map<String, dynamic> data) => _version({
    for (final key in [
      'status',
      'attendancePhase',
      'attendanceFinalized',
      'pointsPerSignature',
      'noSignOut',
      'eventStartedAt',
      'signInCutoff',
      'outStart',
      'eventClosedAt',
    ])
      key: data[key],
  });
  static String _text(Object? v, String label, {int max = 200}) {
    if (v is! String || v.trim().isEmpty || v.trim().length > max) {
      throw StateError('$label is required (maximum $max characters).');
    }
    return v.trim();
  }

  static num _number(Object? v, String label, num min, num max) {
    final n = v is num ? v : num.tryParse(v?.toString() ?? '');
    if (n == null || !n.isFinite || n < min || n > max) {
      throw StateError('Invalid $label.');
    }
    return n;
  }

  static num _num(Object? v) => v is num && v.isFinite ? v : 0;
  static Timestamp? _time(Object? v, String label, {bool required = false}) {
    if (v == null || v == '') {
      if (required) {
        throw StateError('$label is required.');
      }
      return null;
    }
    final d = v is String ? DateTime.tryParse(v) : null;
    if (d == null) {
      throw StateError(
        'Invalid $label. Use the template date and time format.',
      );
    }
    return Timestamp.fromDate(d.toUtc());
  }

  static bool _bool(Object? v) {
    if (v == true || v.toString().toLowerCase() == 'true') {
      return true;
    }
    if (v == null ||
        v == false ||
        v == '' ||
        v.toString().toLowerCase() == 'false') {
      return false;
    }
    throw StateError('noSignOut must be true or false.');
  }

  static Map<String, dynamic> _eventInput(Map<String, dynamic> row) {
    final key = _text(row['importKey'], 'Import key', max: 100);
    if (!RegExp(r'^[A-Za-z0-9_-]+$').hasMatch(key)) {
      throw StateError(
        'Import key may contain letters, numbers, underscores and hyphens only.',
      );
    }
    final status = _text(row['status'], 'Status').toLowerCase();
    if (!['upcoming', 'closed'].contains(status)) {
      throw StateError('Event status must be upcoming or closed.');
    }
    final pps = _number(
      row['pointsPerSignature'],
      'points per signature',
      1,
      100000,
    );
    if (pps != pps.round()) {
      throw StateError('Points per signature must be a whole number.');
    }
    final start = _time(row['startTime'], 'Start time', required: true)!;
    final date = _time(row['date'], 'Event date', required: true)!;
    final closed = _time(
      row['eventClosedAt'],
      'Closing time',
      required: status == 'closed',
    );
    final started = _time(
      row['eventStartedAt'],
      'Actual start time',
      required: status == 'closed',
    );
    final cutoff = _time(row['signInCutoff'], 'Sign-in cutoff');
    final out = _time(row['outStart'], 'Sign-out start');
    final noOut = _bool(row['noSignOut']);
    if (closed != null && started != null && closed.compareTo(started) < 0) {
      throw StateError('Closing time is before actual start.');
    }
    if (cutoff != null && started != null && cutoff.compareTo(started) < 0) {
      throw StateError('Sign-in cutoff is before actual start.');
    }
    if (cutoff != null && closed != null && cutoff.compareTo(closed) > 0) {
      throw StateError('Sign-in cutoff is after closing time.');
    }
    if (noOut && out != null) {
      throw StateError('A no-sign-out event must leave outStart blank.');
    }
    if (out != null &&
        (out.compareTo(cutoff ?? started ?? start) < 0 ||
            closed != null && out.compareTo(closed) > 0)) {
      throw StateError('Sign-out start is outside the event window.');
    }
    if (status == 'upcoming' &&
        [started, closed, cutoff, out].any((v) => v != null)) {
      throw StateError(
        'Upcoming events must leave actual attendance-window times blank.',
      );
    }
    return {
      'importKey': key,
      'eventName': _text(row['eventName'], 'Event name'),
      'description': row['description']?.toString() ?? '',
      'date': date,
      'startTime': start,
      'status': status,
      'attendancePhase': status == 'closed' ? 'closed' : 'waiting',
      'pointsPerSignature': pps.toInt(),
      'noSignOut': noOut,
      'locationType': 'custom',
      'locationName': _text(row['locationName'], 'Location'),
      'latitude': _number(row['latitude'], 'latitude', -90, 90),
      'longitude': _number(row['longitude'], 'longitude', -180, 180),
      'radiusMeters': _number(row['radiusMeters'], 'radius', 1, 5000),
      'eventStartedAt': ?started,
      'signInCutoff': cutoff,
      'outStart': out,
      'eventClosedAt': closed,
      'attendanceFinalized': status == 'closed',
    };
  }

  Future<Map<String, dynamic>> process({
    required String kind,
    required Map<String, dynamic> row,
    required bool preview,
    Map<String, dynamic>? expected,
  }) async {
    AtlasOperation.check();
    final actor = await _actor();
    try {
      if (kind == 'events') {
        return await _event(row, actor, preview, expected);
      }
      if (kind == 'attendance') {
        return await _attendance(row, actor, preview, expected);
      }
      throw StateError('Unknown import type.');
    } on FirebaseException {
      _cachedActor = null;
      rethrow;
    }
  }

  Future<Map<String, dynamic>> _event(
    Map<String, dynamic> row,
    Map<String, dynamic> actor,
    bool preview,
    Map<String, dynamic>? expected,
  ) async {
    final input = _eventInput(row);
    if ((input['description'] as String).length > 5000) {
      throw StateError('Description must not exceed 5,000 characters.');
    }
    final ref = db
        .collection('events')
        .doc('import_${atlasImportHash(input['importKey'] as String)}');
    final trash = db.collection('trashed_events').doc(ref.id);
    final audit = db.collection('audit_logs').doc();
    return db.runTransaction((tx) async {
      final old = await tx.get(ref), archived = await tx.get(trash);
      AtlasOperation.check();
      if (auth.currentUser?.uid != actor['performedBy']) {
        throw StateError('Your session changed. Sign in again.');
      }
      if (archived.exists) {
        throw StateError(
          'This event is in trash. Restore or permanently delete it before reusing its import key.',
        );
      }
      if (old.exists) {
        final before = old.data()!;
        if (input.keys.any(
          (k) => _version({'v': before[k]}) != _version({'v': input[k]}),
        )) {
          throw StateError(
            'This import key already belongs to an event with different details. Existing events are not overwritten.',
          );
        }
        return {
          'result': 'unchanged',
          'label': before['eventCode'],
          'name': input['eventName'],
          'version': _version(before),
        };
      }
      if (preview) {
        return {
          'result': 'create',
          'label': 'New EVT code assigned on upload',
          'name': input['eventName'],
          'version': 'missing',
        };
      }
      if (expected == null || expected['version'] != 'missing') {
        throw StateError(
          'The event changed after preview. Preview the file again.',
        );
      }
      final sequence = db.doc('event_sequences/events');
      final counter = await tx.get(sequence);
      final n = _num(counter.data()?['lastNumber']).toInt() + 1;
      final code = 'EVT-${n.toString().padLeft(3, '0')}';
      final mapping = db.doc('event_codes/$code');
      if ((await tx.get(mapping)).exists) {
        throw StateError('Event sequence needs administrator review.');
      }
      AtlasOperation.check();
      final stamp = FieldValue.serverTimestamp();
      tx.set(sequence, {
        'lastNumber': n,
        'lastEventId': ref.id,
        'updatedAt': stamp,
      });
      tx.set(mapping, {
        'eventCode': code,
        'eventId': ref.id,
        'createdAt': stamp,
      });
      tx.set(ref, {
        ...input,
        'eventId': ref.id,
        'eventCode': code,
        'importAuditId': audit.id,
        for (final s in statuses) s: 0,
        'attendanceCount': 0,
        'totalServicePoints': 0,
        'attendanceSummaryVersion': 1,
        'createdBy': actor['performedBy'],
        'createdAt': stamp,
        'updatedAt': stamp,
      });
      tx.set(audit, {
        ...actor,
        'actionType': 'eventImported',
        'eventId': ref.id,
        'action':
            'Imported event ${input['eventName']} ($code). No automatic historical absences were created.',
        'createdAt': stamp,
      });
      return {'result': 'created', 'label': code, 'name': input['eventName']};
    });
  }

  Future<Map<String, dynamic>> _attendance(
    Map<String, dynamic> row,
    Map<String, dynamic> actor,
    bool preview,
    Map<String, dynamic>? expected,
  ) async {
    final sid = _text(row['studentId'], 'Student ID').toUpperCase();
    final code = _text(row['eventCode'], 'Event ID').toUpperCase();
    if (!RegExp(r'^\d{2}-\d{5}$').hasMatch(sid) ||
        !RegExp(r'^EVT-\d{3,}$').hasMatch(code)) {
      throw StateError('Use a valid Student ID and EVT event code.');
    }
    final selected = statuses
        .where(
          (s) =>
              s.toLowerCase() ==
              row['attendanceStatus']?.toString().toLowerCase(),
        )
        .firstOrNull;
    if (selected == null) {
      throw StateError(
        'Status must be present, absent, inOnly, outOnly or excused.',
      );
    }
    final timeIn = _time(row['timeIn'], 'Time in'),
        timeOut = _time(row['timeOut'], 'Time out');
    if (timeIn != null && timeOut != null && timeOut.compareTo(timeIn) < 0) {
      throw StateError('Time out is before time in.');
    }
    if (selected == 'absent' && (timeIn != null || timeOut != null) ||
        selected == 'inOnly' && timeOut != null ||
        selected == 'outOnly' && timeIn != null) {
      throw StateError('Signature times conflict with the selected status.');
    }
    final mapRef = db.doc('student_ids/$sid'),
        codeRef = db.doc('event_codes/$code');
    final maps = await Future.wait([_mapping(mapRef), _mapping(codeRef)]);
    final rid = maps[0].data()?['studentRecordId'] ?? maps[0].data()?['uid'],
        eid = maps[1].data()?['eventId'];
    if (rid is! String ||
        rid.isEmpty ||
        eid is! String ||
        eid.isEmpty ||
        maps[0].data()?['trashed'] == true) {
      throw StateError(
        'Student or event is missing or in trash. Prepare the roster and import events first.',
      );
    }
    final profileRef = db.doc('students/$rid'),
        eventRef = db.doc('events/$eid');
    final ref = eventRef.collection('attendance').doc(sid),
        audit = db.collection('audit_logs').doc();
    // Refuse to introduce a duplicate alongside a historical non-canonical key.
    final legacy = await eventRef
        .collection('attendance')
        .where('studentId', isEqualTo: sid)
        .limit(2)
        .get(const GetOptions(source: Source.server));
    if (legacy.docs.any((d) => d.id != sid)) {
      throw StateError(
        'This student has legacy attendance under another document key. Repair that record before importing this pair.',
      );
    }
    return db.runTransaction((tx) async {
      final student = await tx.get(profileRef),
          event = await tx.get(eventRef),
          old = await tx.get(ref),
          sm = await tx.get(mapRef),
          em = await tx.get(codeRef);
      AtlasOperation.check();
      if (auth.currentUser?.uid != actor['performedBy']) {
        throw StateError('Your session changed. Sign in again.');
      }
      final p = student.data(), e = event.data(), before = old.data();
      if (p == null ||
          p['studentId'] != sid ||
          p['accountStatus'] == 'deleting' ||
          sm.data()?['trashed'] == true ||
          (sm.data()?['studentRecordId'] ?? sm.data()?['uid']) != rid ||
          em.data()?['eventId'] != eid) {
        throw StateError(
          'The student or event identity changed. Preview again.',
        );
      }
      if (e == null ||
          e['eventCode'] != code ||
          e['status'] != 'closed' ||
          e['attendanceFinalized'] != true ||
          e['attendancePhase'] == 'finalizing') {
        throw StateError(
          'Attendance import is for finalized closed events only.',
        );
      }
      final noOut = e['noSignOut'] == true,
          start = e['eventStartedAt'],
          end = e['eventClosedAt'];
      if (start is! Timestamp || end is! Timestamp) {
        throw StateError('The event is missing its actual attendance window.');
      }
      final cutoff = e['signInCutoff'] is Timestamp
          ? e['signInCutoff'] as Timestamp
          : end;
      final outStart = e['outStart'] is Timestamp
          ? e['outStart'] as Timestamp
          : start;
      if (timeIn != null &&
          (timeIn.compareTo(start) < 0 || timeIn.compareTo(cutoff) > 0)) {
        throw StateError('Time in is outside the actual sign-in window.');
      }
      if (timeOut != null &&
          (noOut ||
              timeOut.compareTo(outStart) < 0 ||
              timeOut.compareTo(end) > 0)) {
        throw StateError('Time out is outside the actual sign-out window.');
      }
      final next = noOut && selected == 'inOnly' ? 'present' : selected;
      final pps = _num(e['pointsPerSignature']);
      if (pps <= 0 || pps != pps.round()) {
        throw StateError('The event has invalid points per signature.');
      }
      final absence = pps * (noOut ? 1 : 2);
      final points = next == 'absent'
          ? absence
          : next == 'excused'
          ? (absence / 2).round()
          : ['inOnly', 'outOnly'].contains(next)
          ? pps
          : 0;
      if (before != null &&
          (before['studentId'] != sid ||
              before['studentRecordId'] != null &&
                  before['studentRecordId'] != rid ||
              before['uid'] != null && before['uid'] != p['uid'])) {
        throw StateError('Existing attendance belongs to another student.');
      }
      final oldStatus = before?['appliedStatus'] ?? before?['attendanceStatus'];
      final oldPoints = before?['studentTotalsApplied'] == false
          ? 0
          : _num(before?['appliedServicePoints'] ?? before?['servicePoints']);
      if (before != null && !statuses.contains(oldStatus)) {
        throw StateError(
          'Existing attendance needs administrator repair before import.',
        );
      }
      final unchanged =
          before != null &&
          before['attendanceStatus'] == next &&
          oldStatus == next &&
          before['studentTotalsApplied'] == true &&
          oldPoints == points &&
          before['timeIn'] == timeIn &&
          before['timeOut'] == timeOut;
      final result = {
        'result': unchanged
            ? 'unchanged'
            : before == null
            ? 'create'
            : 'replace',
        'label': '$sid / $code',
        'status': next,
        'oldStatus': oldStatus,
        'oldPoints': oldPoints,
        'points': points,
        'version': _version(before),
        'eventPolicy': _policy(e),
        'studentRecordId': rid,
      };
      if (preview || unchanged) {
        return result;
      }
      if (expected == null ||
          expected['version'] != _version(before) ||
          expected['eventPolicy'] != _policy(e) ||
          expected['studentRecordId'] != rid) {
        throw StateError(
          'This attendance record or event settings changed after preview. Preview the file again.',
        );
      }
      AtlasOperation.check();
      final stamp = FieldValue.serverTimestamp();
      tx.update(profileRef, {
        'servicingPoints': math.max(
          0,
          _num(p['servicingPoints']) - oldPoints + points,
        ),
        for (final s in statuses)
          s: math.max(
            0,
            _num(p[s]) -
                (before != null &&
                        before['studentTotalsApplied'] != false &&
                        oldStatus == s
                    ? 1
                    : 0) +
                (next == s ? 1 : 0),
          ),
        'lastAttendanceEventId': eid,
        'updatedAt': stamp,
      });
      tx.set(ref, {
        'eventId': eid,
        'studentId': sid,
        'studentRecordId': rid,
        'uid': p['uid'],
        'attendanceStatus': next,
        'manualStatus': next,
        'manualStatusUpdatedBy': actor['performedBy'],
        'manualStatusUpdatedAt': stamp,
        'timeIn': timeIn,
        'timeOut': timeOut,
        'creditedTimeIn': false,
        'creditedTimeOut': noOut && next == 'present',
        'faceVerified': false,
        'attendanceSource': 'maintenance-import',
        'servicePoints': points,
        'appliedStatus': next,
        'appliedServicePoints': points,
        'studentTotalsApplied': true,
        'pointsFinalized': true,
        'pointsFinalizedAt': stamp,
        'createdAt': before?['createdAt'] ?? stamp,
        'updatedAt': stamp,
        'importOperationId': audit.id,
      }, SetOptions(merge: true));
      tx.update(eventRef, {
        'attendanceCount': math.max(
          0,
          _num(e['attendanceCount']) + (before == null ? 1 : 0),
        ),
        'totalServicePoints': math.max(
          0,
          _num(e['totalServicePoints']) -
              (before == null ? 0 : _num(before['servicePoints'])) +
              points,
        ),
        for (final s in statuses)
          s: math.max(
            0,
            _num(e[s]) -
                (before != null && before['attendanceStatus'] == s ? 1 : 0) +
                (next == s ? 1 : 0),
          ),
        'lastImportStudentId': sid,
        'updatedAt': stamp,
      });
      tx.set(audit, {
        ...actor,
        'actionType': 'attendanceImported',
        'eventId': eid,
        'studentId': sid,
        'studentRecordId': rid,
        'action':
            'Imported attendance for ${AtlasAudit.name(p)} ($sid) in ${e['eventName']} ($code): ${oldStatus ?? 'no record'} to $next, $oldPoints to $points service points.',
        'createdAt': stamp,
      });
      return {...result, 'result': before == null ? 'created' : 'replaced'};
    });
  }
}
