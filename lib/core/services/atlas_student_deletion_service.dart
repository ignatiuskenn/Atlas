import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:cloud_functions/cloud_functions.dart';
import 'package:firebase_storage/firebase_storage.dart';
import 'atlas_operation.dart';
import 'atlas_trash_service.dart';

/// Compatibility entry point: deletion now archives data and disables Auth.
/// It never permanently deletes a student's Authentication account.
class AtlasStudentDeletionService {
  AtlasStudentDeletionService({
    FirebaseFirestore? firestore,
    FirebaseStorage? storage,
    FirebaseFunctions? functions,
  }) : _trash = AtlasTrashService(firestore: firestore, functions: functions);
  final AtlasTrashService _trash;

  Future<void> deleteStudent({
    required String uid,
    required String studentId,
    String? deletionAuditId,
  }) async {
    return AtlasOperation.run(() async {
      AtlasOperation.describe(
        'Moving student to Trash',
        'Saving the student data, disabling sign-in, and updating event summaries…',
      );
      await _trash.trashStudent(
        uid: uid,
        studentId: studentId.trim().toUpperCase(),
      );
    });
  }
}
