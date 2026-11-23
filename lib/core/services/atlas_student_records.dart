import 'dart:async';
import 'package:cloud_firestore/cloud_firestore.dart';
import 'atlas_firestore_cache.dart';

/// A school roster record can exist before its Authentication account.
class AtlasStudentRecords {
  static final Map<String, String> _links = {};
  static String _key(FirebaseFirestore db, String identity) =>
      '${db.app.name}:$identity';
  static void remember(FirebaseFirestore db, String uid, String recordId) {
    if (uid.isNotEmpty && recordId.isNotEmpty) {
      _links[_key(db, uid)] = recordId;
    }
  }

  static Future<DocumentReference<Map<String, dynamic>>> reference(
    FirebaseFirestore db,
    String identity,
  ) async {
    if (identity.isEmpty || identity.contains('/')) {
      throw StateError('Student identity is missing.');
    }
    final key = _key(db, identity);
    var id = _links[key];
    if (id == null) {
      final account = db.collection('users').doc(identity);
      DocumentSnapshot<Map<String, dynamic>>? user;
      try {
        final cached = await account.get(
          const GetOptions(source: Source.cache),
        );
        if (cached.exists) {
          user = cached;
        }
      } on FirebaseException {
        // A missing cache falls back to the normal server/cache read below.
      }
      final resolved = user ?? await account.get();
      id = resolved.data()?['studentRecordId']?.toString() ?? identity;
      _links[key] = id;
    }
    return db.collection('students').doc(id);
  }

  static Future<DocumentSnapshot<Map<String, dynamic>>> get(
    FirebaseFirestore db,
    String identity, [
    GetOptions? options,
  ]) async => (await reference(db, identity)).get(options);
  static Stream<DocumentSnapshot<Map<String, dynamic>>> snapshots(
    FirebaseFirestore db,
    String identity, {
    bool includeMetadataChanges = false,
  }) => Stream.fromFuture(reference(db, identity)).asyncExpand(
    (ref) => ref.snapshots(includeMetadataChanges: includeMetadataChanges),
  );
  static Stream<DocumentSnapshot<Map<String, dynamic>>> cachedSnapshots(
    FirebaseFirestore db,
    String identity,
  ) => Stream.fromFuture(
    reference(db, identity),
  ).asyncExpand((ref) => ref.atlasSnapshots());
  static bool registered(Map<String, dynamic> data) =>
      data['registrationStatus'] == 'registered' ||
      (data['registrationStatus'] == null &&
          (data['uid']?.toString().isNotEmpty ?? false));
}
