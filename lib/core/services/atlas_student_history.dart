import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:firebase_auth/firebase_auth.dart';

import 'atlas_firestore_cache.dart';

/// Shared, short-lived metadata only. Never caches another student's history.
/// The disk cache remains available offline; refresh invalidates this layer.
class AtlasHistoryEvents {
  AtlasHistoryEvents._();
  static final instance = AtlasHistoryEvents._();
  final _documents = <String, Future<Map<String, dynamic>>>{};
  final _batches = <int, Future<QuerySnapshot<Map<String, dynamic>>>>{};
  String? _uid;
  Future<bool>? _legacyMetadata;
  DateTime _expires = DateTime.fromMillisecondsSinceEpoch(0);

  void _checkSession() {
    final uid = FirebaseAuth.instance.currentUser?.uid;
    if (_uid != uid || DateTime.now().isAfter(_expires)) {
      clear();
      _uid = uid;
    }
  }

  void clear() {
    _legacyMetadata = null;
    _documents.clear();
    _batches.clear();
    _expires = DateTime.now().add(const Duration(seconds: 30));
  }

  /// Aggregates detect historical parents excluded by date ordering. The result
  /// is shared with event metadata; this never downloads the full event catalog.
  Future<bool> hasLegacyMetadata() {
    _checkSession();
    return _legacyMetadata ??= () async {
      try {
        final events = FirebaseFirestore.instance.collection('events');
        final counts = await Future.wait([
          events.count().get(),
          events
              .orderBy('date', descending: true)
              .orderBy('startTime', descending: true)
              .count()
              .get(),
        ]);
        return (counts[0].count ?? 0) != (counts[1].count ?? 0);
      } catch (_) {
        _legacyMetadata = null;
        rethrow;
      }
    }();
  }

  Future<Map<String, dynamic>> event(String id) {
    _checkSession();
    return _documents.putIfAbsent(id, () async {
      try {
        final snapshot = await FirebaseFirestore.instance
            .collection('events')
            .doc(id)
            .get(const GetOptions(source: Source.serverAndCache));
        return snapshot.data() ?? <String, dynamic>{};
      } catch (_) {
        _documents.remove(id);
        rethrow;
      }
    });
  }

  Future<QuerySnapshot<Map<String, dynamic>>> batch(int index) {
    _checkSession();
    return _batches.putIfAbsent(index, () async {
      try {
        Query<Map<String, dynamic>> query = FirebaseFirestore.instance
            .collection('events')
            .orderBy('date', descending: true)
            .orderBy('startTime', descending: true)
            .limit(20);
        if (index > 0) {
          final previous = await batch(index - 1);
          if (previous.docs.isNotEmpty) {
            query = query.startAfterDocument(previous.docs.last);
          }
        }
        final snapshot = await query.get(
          const GetOptions(source: Source.serverAndCache),
        );
        for (final doc in snapshot.docs) {
          _documents[doc.id] = Future.value(doc.data());
        }
        return snapshot;
      } catch (_) {
        _batches.remove(index);
        rethrow;
      }
    });
  }
}

class AtlasHistoryRecord {
  const AtlasHistoryRecord({
    required this.eventId,
    required this.attendanceId,
    required this.attendance,
    required this.event,
  });
  final String eventId;
  final String attendanceId;
  final Map<String, dynamic> attendance;
  final Map<String, dynamic> event;
}

class _HistoryScan {
  final records = <AtlasHistoryRecord>[];
  final seen = <String>{};
  int eventBatch = 0;
  bool complete = false;
}

/// Normal browsing scans bounded event/attendance batches in event-date order.
/// Full-category downloads are reserved for an explicit text search, because
/// Firestore cannot perform substring searches over joined event metadata.
class AtlasStudentHistory {
  AtlasStudentHistory({required this.studentId, required this.pageSize});
  final String studentId;
  final int pageSize;
  final _scans = <String, _HistoryScan>{};
  final _counts = <String, int>{};
  final _countFutures = <String, Future<int>>{};
  final _searches = <String, Future<List<AtlasHistoryRecord>>>{};
  final _compatibility = <String, Future<bool>>{};

  Query<Map<String, dynamic>> _query(String status) {
    Query<Map<String, dynamic>> query = FirebaseFirestore.instance
        .collectionGroup('attendance')
        .where('studentId', isEqualTo: studentId);
    if (status != 'all') {
      query = query.where('attendanceStatus', isEqualTo: status);
    }
    return query;
  }

  int total(String status) => _counts[status] ?? 0;

  void invalidate({bool metadata = false}) {
    _scans.clear();
    _counts.clear();
    _countFutures.clear();
    _searches.clear();
    _compatibility.clear();
    if (metadata) {
      AtlasHistoryEvents.instance.clear();
    }
  }

  Future<int> _count(String status) => _countFutures.putIfAbsent(
    status,
    () async {
      try {
        final result = await _query(status).count().get();
        return _counts[status] = result.count ?? 0;
      } on FirebaseException catch (error) {
        if (error.code != 'unavailable' && error.code != 'deadline-exceeded') {
          _countFutures.remove(status);
          rethrow;
        }
        // Aggregations require the server. Offline, use only this student's
        // previously cached records; never turn a connection failure into zero.
        final snapshot = await _query(
          status,
        ).get(const GetOptions(source: Source.cache));
        return _counts[status] = snapshot.size;
      }
    },
  );

  Future<bool> _needsCompatibility(String status, int total) =>
      _compatibility.putIfAbsent(status, () async {
        try {
          final results = await Future.wait<dynamic>([
            _query(status).where('eventId', isGreaterThan: '').count().get(),
            AtlasHistoryEvents.instance.hasLegacyMetadata(),
          ]);
          return (results[0] as AggregateQuerySnapshot).count != total ||
              results[1] == true;
        } catch (_) {
          _compatibility.remove(status);
          // Preserve visibility when the server cannot confirm the metadata.
          // The compatibility loader still uses bounded queries and disk cache.
          return true;
        }
      });

  Future<List<AtlasHistoryRecord>> load({
    required String status,
    required int page,
    required bool searching,
  }) async {
    if (searching) {
      return _searches.putIfAbsent(status, () => _search(status));
    }
    final scan = _scans.putIfAbsent(status, _HistoryScan.new);
    final totalCount = await _count(status);
    if (totalCount == 0) {
      return [];
    }
    if (totalCount > pageSize &&
        await _needsCompatibility(status, totalCount)) {
      // Only malformed/legacy histories use the complete category fallback.
      // Derive the event from its actual parent path, not the optional eventId.
      final records = await _searches.putIfAbsent(
        status,
        () => _search(status),
      );
      _counts[status] = records.length;
      return records.skip(page * pageSize).take(pageSize).toList();
    }
    // A one-page category needs no event-catalog scan. Read only its records
    // and parents, then retain the same event-date ordering as larger lists.
    if (!scan.complete && totalCount <= pageSize) {
      final rows = await _query(status)
          .orderBy(FieldPath.documentId)
          .limit(pageSize)
          .get(const GetOptions(source: Source.serverAndCache));
      scan.records.addAll(await _hydrate(rows.docs));
      _sort(scan.records);
      scan.complete = true;
      _counts[status] = scan.records.length;
    }
    final end = (page + 1) * pageSize;
    while (!scan.complete && scan.records.length < end) {
      final events = await AtlasHistoryEvents.instance.batch(scan.eventBatch);
      final ids = events.docs.map((doc) => doc.id).toList();
      if (ids.isEmpty) {
        scan.complete = true;
        break;
      }
      final rows = await _query(status)
          .where('eventId', whereIn: ids)
          .orderBy(FieldPath.documentId)
          .limit(20)
          .get(const GetOptions(source: Source.serverAndCache));
      final byEvent = <String, QueryDocumentSnapshot<Map<String, dynamic>>>{
        for (final doc in rows.docs) doc.data()['eventId'].toString(): doc,
      };
      for (final event in events.docs) {
        final row = byEvent[event.id];
        if (row != null && scan.seen.add(row.reference.path)) {
          scan.records.add(
            AtlasHistoryRecord(
              eventId: event.id,
              attendanceId: row.id,
              attendance: row.data(),
              event: event.data(),
            ),
          );
        }
      }
      scan.eventBatch++;
      scan.complete =
          events.docs.length < 20 || scan.records.length >= totalCount;
    }
    if (scan.complete) {
      // Exclude orphan records whose parent event no longer exists.
      _counts[status] = scan.records.length;
    }
    final start = page * pageSize;
    if (start >= scan.records.length) {
      return [];
    }
    return scan.records.skip(start).take(pageSize).toList();
  }

  Future<List<AtlasHistoryRecord>> _search(String status) async {
    final result = <AtlasHistoryRecord>[];
    QueryDocumentSnapshot<Map<String, dynamic>>? cursor;
    for (;;) {
      Query<Map<String, dynamic>> query = _query(
        status,
      ).orderBy(FieldPath.documentId).limit(30);
      if (cursor != null) {
        query = query.startAfterDocument(cursor);
      }
      final rows = await query.get(
        const GetOptions(source: Source.serverAndCache),
      );
      result.addAll(await _hydrate(rows.docs));
      if (rows.docs.length < 30) {
        break;
      }
      cursor = rows.docs.last;
    }
    _sort(result);
    return result;
  }

  Future<List<AtlasHistoryRecord>> _hydrate(
    List<QueryDocumentSnapshot<Map<String, dynamic>>> rows,
  ) async {
    final records = await Future.wait(
      rows.map((row) async {
        final eventId = row.reference.parent.parent?.id;
        if (eventId == null) {
          return null;
        }
        final event = await AtlasHistoryEvents.instance.event(eventId);
        if (event.isEmpty) {
          return null;
        }
        return AtlasHistoryRecord(
          eventId: eventId,
          attendanceId: row.id,
          attendance: row.data(),
          event: event,
        );
      }),
    );
    return records.whereType<AtlasHistoryRecord>().toList();
  }

  void _sort(List<AtlasHistoryRecord> records) {
    records.sort((a, b) {
      for (final field in ['date', 'startTime']) {
        final first = a.event[field];
        final second = b.event[field];
        if (first is Timestamp && second is Timestamp) {
          final order = second.compareTo(first);
          if (order != 0) {
            return order;
          }
        }
      }
      return b.eventId.compareTo(a.eventId);
    });
  }

  /// One shared, bounded listener notices updates even when status counts stay
  /// unchanged. Profile counter changes also invalidate deletes/moved records.
  Stream<QuerySnapshot<Map<String, dynamic>>> changes() => FirebaseFirestore
      .instance
      .collectionGroup('attendance')
      .where('studentId', isEqualTo: studentId)
      .orderBy('updatedAt', descending: true)
      .limit(1)
      .atlasSnapshots();
}

String atlasHistoryFingerprint(Map<String, dynamic>? profile) => [
  'studentId',
  'present',
  'absent',
  'inOnly',
  'outOnly',
  'excused',
  'servicingPoints',
].map((field) => (profile?[field])?.toString() ?? '').join('|');
