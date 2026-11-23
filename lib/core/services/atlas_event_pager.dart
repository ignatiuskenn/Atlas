import 'atlas_operation.dart';
import 'package:cloud_firestore/cloud_firestore.dart';

import 'atlas_firestore_cache.dart';

class AtlasEventPage {
  const AtlasEventPage(this.snapshot, this.total);
  final QuerySnapshot<Map<String, dynamic>> snapshot;
  final int total;
}

/// Server-side cursors for unsearched lists. The full query is used only while
/// searching, to preserve the existing substring search across all events.
class AtlasEventPager {
  final Map<Object, List<QueryDocumentSnapshot<Map<String, dynamic>>>>
  _cursors = {};
  final Map<Object, int> _counts = {};

  int _generation = 0;

  void clear() {
    _generation++;
    _cursors.clear();
    _counts.clear();
  }

  Stream<AtlasEventPage> watch(
    Query<Map<String, dynamic>> base, {
    required int page,
    required int pageSize,
    required bool searching,
  }) => AtlasFirestoreCache.instance.watch((
    this,
    _generation,
    base,
    page,
    pageSize,
    searching,
  ), () => _watch(base, page: page, pageSize: pageSize, searching: searching));

  Stream<AtlasEventPage> _watch(
    Query<Map<String, dynamic>> base, {
    required int page,
    required int pageSize,
    required bool searching,
  }) async* {
    final atlasAttempt = AtlasOperation.current;

    if (searching) {
      await for (final snapshot in base.atlasSnapshots()) {
        yield AtlasEventPage(snapshot, snapshot.docs.length);
      }
      return;
    }
    final ordered = base
        .orderBy('date', descending: true)
        .orderBy('startTime', descending: true);
    final cursors = _cursors.putIfAbsent(ordered, () => []);
    // A numbered-page jump obtains missing cursors in page-sized queries.
    // Previously visited cursors are reused; there are no offset reads.
    while (cursors.length < page) {
      Query<Map<String, dynamic>> query = ordered.limit(pageSize);
      if (cursors.isNotEmpty) {
        query = query.startAfterDocument(cursors.last);
      }
      final previous = await AtlasOperation.wait(query.get(), atlasAttempt);
      atlasAttempt?.check();
      if (previous.docs.isEmpty) {
        break;
      }
      atlasAttempt?.check();
      cursors.add(previous.docs.last);
    }
    Query<Map<String, dynamic>> query = ordered.limit(pageSize);
    if (page > 0 && cursors.length >= page) {
      query = query.startAfterDocument(cursors[page - 1]);
    }
    String? countedMembership;
    await for (final snapshot in AtlasFirestoreCache.instance.watch((
      query,
      'pager-metadata',
    ), () => query.snapshots(includeMetadataChanges: true))) {
      if (snapshot.docs.isNotEmpty) {
        if (cursors.length == page) {
          atlasAttempt?.check();
          cursors.add(snapshot.docs.last);
        } else if (cursors.length > page) {
          final previous = cursors[page];
          final next = snapshot.docs.last;
          cursors[page] = next;
          if (previous.id != next.id ||
              previous.get('date') != next.get('date') ||
              previous.get('startTime') != next.get('startTime')) {
            cursors.removeRange(page + 1, cursors.length);
          }
        }
      }
      var total = _counts[ordered] ?? (page * pageSize + snapshot.docs.length);
      // Disk-cache snapshots can render immediately while offline.
      yield AtlasEventPage(snapshot, total);
      final membership = snapshot.docs.map((doc) => doc.id).join('|');
      if (!snapshot.metadata.isFromCache && countedMembership != membership) {
        try {
          total =
              (await AtlasOperation.wait(
                ordered.count().get(),
                atlasAttempt,
              )).count ??
              0;
          atlasAttempt?.check();
          countedMembership = membership;
          _counts[ordered] = total;
          yield AtlasEventPage(snapshot, total);
        } on FirebaseException {
          // Keep cached records visible if aggregation is unavailable.
        }
      }
    }
  }
}
