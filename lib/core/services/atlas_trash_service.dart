import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:cloud_functions/cloud_functions.dart';
import 'atlas_operation.dart';

/// No automatic purge. Maintenance uses these restore/purge methods; the backend and rules independently enforce super-admin access.
class AtlasTrashService {
  AtlasTrashService({
    FirebaseFunctions? functions,
    FirebaseFirestore? firestore,
  }) : _functions =
           functions ??
           FirebaseFunctions.instanceFor(region: 'asia-southeast1'),
       _db = firestore ?? FirebaseFirestore.instance;
  final FirebaseFunctions _functions;
  final FirebaseFirestore _db;

  Future<void> _call(String name, Map<String, dynamic> data) async {
    final attempt = AtlasOperation.current;
    final result = await AtlasOperation.wait(
      _functions
          .httpsCallable(
            name,
            options: HttpsCallableOptions(
              timeout: const Duration(seconds: 540),
            ),
          )
          .call<Map<String, dynamic>>(data),
      attempt,
    );
    attempt?.check();
    if (result.data['success'] != true) {
      throw StateError(
        'The trash operation was not confirmed. Retry the same action safely.',
      );
    }
  }

  Future<void> trashStudent({required String uid, required String studentId}) =>
      _call('manageAtlasTrash', {
        'kind': 'student',
        'id': uid,
        'studentId': studentId,
        'action': 'trash',
        'trashOnly': true,
      });
  Future<void> trashAdmin(String uid) => _call('manageAtlasTrash', {
    'kind': 'admin',
    'id': uid,
    'action': 'trash',
    'trashOnly': true,
  });

  Future<void> trashEvent(String eventId) => _call('manageAtlasTrash', {
    'kind': 'event',
    'id': eventId,
    'action': 'trash',
    'trashOnly': true,
  });

  Stream<QuerySnapshot<Map<String, dynamic>>> watchStudents({int limit = 50}) =>
      _db
          .collection('trashed_students')
          .orderBy('deletedAt', descending: true)
          .limit(limit.clamp(1, 100).toInt())
          .snapshots();
  Stream<QuerySnapshot<Map<String, dynamic>>> watchEvents({int limit = 50}) =>
      _db
          .collection('trashed_events')
          .orderBy('deletedAt', descending: true)
          .limit(limit.clamp(1, 100).toInt())
          .snapshots();

  Future<void> act(String kind, String id, String action) =>
      _call('manageAtlasTrash', {
        'kind': kind,
        'id': id,
        'action': action,
        if (action == 'purge') 'confirmation': 'i understand',
        if (action == 'trash') 'trashOnly': true,
      });

  Future<void> restoreStudent(String uid) => _call('manageAtlasTrash', {
    'kind': 'student',
    'id': uid,
    'action': 'restore',
  });
  Future<void> restoreEvent(String eventId) => _call('manageAtlasTrash', {
    'kind': 'event',
    'id': eventId,
    'action': 'restore',
  });
  Future<void> permanentlyDeleteStudent(
    String uid, {
    required String confirmation,
  }) => _call('manageAtlasTrash', {
    'kind': 'student',
    'id': uid,
    'action': 'purge',
    'confirmation': confirmation,
  });
  Future<void> permanentlyDeleteEvent(
    String eventId, {
    required String confirmation,
  }) => _call('manageAtlasTrash', {
    'kind': 'event',
    'id': eventId,
    'action': 'purge',
    'confirmation': confirmation,
  });
}
