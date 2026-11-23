import 'atlas_user_message.dart';
import 'atlas_face_policy.dart';
import 'atlas_student_records.dart';

import 'dart:math' as math;

import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:firebase_auth/firebase_auth.dart';

import '../../features/face_recognition/domain/entities/face_enrollment.dart';
import '../../features/face_recognition/data/services/student_face_embedding_store.dart';
import 'atlas_audit.dart';
import 'atlas_operation.dart';

/// Client-side duplicate screening. Security rules enforce approval/expiry,
/// but cannot enforce the cosine comparison against a modified client.
class AtlasFaceDuplicates {
  static double get threshold => AtlasFacePolicy.instance.duplicate;

  static Future<void> check(
    FirebaseFirestore db,
    FaceEnrollment face, {
    String? excludeUid,
  }) async {
    if (!face.isValid) {
      throw StateError('Please capture your face again.');
    }
    final duplicateThreshold = threshold;
    final docs = await db
        .collection('student_private')
        .get(const GetOptions(source: Source.server))
        .timeout(const Duration(seconds: 45));
    AtlasOperation.check();
    for (final doc in docs.docs) {
      if (doc.id == excludeUid) {
        continue;
      }
      final d = doc.data();
      if (d['embeddingModel'] != face.modelName ||
          d['embeddingModelVersion'] != face.modelVersion) {
        continue;
      }
      final raw = d['faceEmbedding'];
      if (raw is! List ||
          raw.length != face.dimension ||
          raw.any((v) => v is! num || !v.isFinite)) {
        throw StateError(
          'An existing facial record needs administrator review. Please try again after it is corrected.',
        );
      }
      double dot = 0, a = 0, b = 0;
      for (var i = 0; i < raw.length; i++) {
        final x = face.embedding[i], y = (raw[i] as num).toDouble();
        dot += x * y;
        a += x * x;
        b += y * y;
      }
      if (b <= 1e-12) {
        throw StateError(
          'An existing facial record needs administrator review.',
        );
      }
      if (dot / math.sqrt(a * b) >= duplicateThreshold) {
        throw StateError(
          'This face is already registered to another student. Contact an administrator if this is incorrect.',
        );
      }
    }
  }
}

class AtlasFaceChangeService {
  final FirebaseFirestore db;
  final FirebaseAuth auth;
  AtlasFaceChangeService({
    FirebaseFirestore? firestore,
    FirebaseAuth? authentication,
  }) : db = firestore ?? FirebaseFirestore.instance,
       auth = authentication ?? FirebaseAuth.instance;
  static const validity = Duration(hours: 24);
  DocumentReference<Map<String, dynamic>> request(String uid) =>
      db.collection('face_change_requests').doc(uid);

  /// Past attempts live with the permanent student record, so roster/trash
  /// cleanup includes them and history does not grow the current request document.
  Future<Query<Map<String, dynamic>>> history() async {
    final owner = uid;
    final account = await db
        .collection('users')
        .doc(owner)
        .get(const GetOptions(source: Source.server));
    AtlasOperation.check();
    if (auth.currentUser?.uid != owner) {
      throw StateError('Please sign in again.');
    }
    if (!account.exists) {
      throw StateError('Your account was not found. Please sign in again.');
    }
    final recordId = account.data()?['studentRecordId']?.toString() ?? owner;
    if (recordId.trim().isEmpty || recordId.contains('/')) {
      throw StateError('Your student profile needs administrator review.');
    }
    AtlasStudentRecords.remember(db, owner, recordId);
    return db
        .collection('students')
        .doc(recordId)
        .collection('faceChangeRequests')
        .orderBy('createdAt', descending: true);
  }

  static String status(Map<String, dynamic> data, {DateTime? now}) {
    final state = data['status']?.toString() ?? 'none';
    final at = data['approvedAt'];
    if (state == 'approved' &&
        at is Timestamp &&
        !(now ?? DateTime.now()).isBefore(at.toDate().add(validity))) {
      return 'expired';
    }
    return state;
  }

  String get uid {
    final id = auth.currentUser?.uid;
    if (id == null) {
      throw StateError('Please sign in again.');
    }
    return id;
  }

  static bool _hasNoFace(Map<String, dynamic>? data) =>
      data == null ||
      !data.keys.any(
        const {
          'faceEmbedding',
          'embeddingModel',
          'embeddingModelVersion',
          'embeddingDimension',
          'biometricConsentAt',
          'biometricUpdatedAt',
        }.contains,
      );

  static bool _sameFace(Map<String, dynamic>? data, FaceEnrollment face) {
    final raw = data?['faceEmbedding'];
    if (data?['embeddingModel'] != face.modelName ||
        data?['embeddingModelVersion'] != face.modelVersion ||
        raw is! List ||
        raw.length != face.dimension) {
      return false;
    }
    for (var i = 0; i < raw.length; i++) {
      if (raw[i] != face.embedding[i]) {
        return false;
      }
    }
    return true;
  }

  Future<bool> canEnrollFirst() async {
    final owner = uid;
    final record = await AtlasStudentRecords.reference(db, owner);
    final docs = await Future.wait([
      record.get(const GetOptions(source: Source.server)),
      db
          .collection('student_private')
          .doc(owner)
          .get(const GetOptions(source: Source.server)),
    ]);
    AtlasOperation.check();
    if (auth.currentUser?.uid != owner ||
        !docs[0].exists ||
        docs[0].data()?['accountStatus'] == 'deleting') {
      throw StateError('Your student account is unavailable. Sign in again.');
    }
    return docs[0].data()?['faceEnrolled'] != true &&
        _hasNoFace(docs[1].data());
  }

  /// First capture only. Existing face data can never be overwritten here.
  /// A confirmed identical prior save is an idempotent retry, not a replacement.
  Future<bool> enrollFirst(FaceEnrollment face) async {
    if (!face.isValid) {
      throw StateError('Please capture your face again.');
    }
    final owner = uid;
    final record = await AtlasStudentRecords.reference(db, owner);
    final privateRef = db.collection('student_private').doc(owner);
    final prior = await Future.wait([
      record.get(const GetOptions(source: Source.server)),
      privateRef.get(const GetOptions(source: Source.server)),
    ]);
    AtlasOperation.check();
    final retrySaved =
        prior[0].data()?['faceEnrolled'] == true &&
        _sameFace(prior[1].data(), face);
    if (!retrySaved) {
      if (prior[0].data()?['faceEnrolled'] == true ||
          !_hasNoFace(prior[1].data())) {
        throw StateError(
          'A face is already registered. Request approval to change it.',
        );
      }
      await AtlasFaceDuplicates.check(db, face, excludeUid: owner);
      AtlasOperation.check();
    }
    String? studentId;
    await db.runTransaction((tx) async {
      final p = await tx.get(record);
      final old = await tx.get(privateRef);
      final account = await tx.get(db.collection('users').doc(owner));
      final profile = p.data();
      if (auth.currentUser?.uid != owner ||
          profile == null ||
          profile['uid'] != owner ||
          profile['accountStatus'] == 'deleting' ||
          account.data()?['role'] != 'student' ||
          account.data()?['accountId'] != profile['studentId']) {
        throw StateError('Your student account changed. Sign in again.');
      }
      studentId = profile['studentId'].toString();
      if (profile['faceEnrolled'] == true && _sameFace(old.data(), face)) {
        return;
      }
      if (profile['faceEnrolled'] == true || !_hasNoFace(old.data())) {
        throw StateError(
          'A face is already registered. Request approval to change it.',
        );
      }
      final stamp = FieldValue.serverTimestamp();
      final biometric = <String, dynamic>{
        'faceEmbedding': List<double>.from(face.embedding),
        'embeddingModel': face.modelName,
        'embeddingModelVersion': face.modelVersion,
        'embeddingDimension': face.dimension,
        'biometricConsentAt': stamp,
        'biometricUpdatedAt': stamp,
      };
      AtlasOperation.check();
      if (old.exists) {
        tx.update(privateRef, biometric);
      } else {
        tx.set(privateRef, {
          'uid': owner,
          'email': account.data()!['email'],
          'emailVerified': account.data()!['emailVerified'],
          ...biometric,
        });
      }
      tx.update(record, {'faceEnrolled': true, 'updatedAt': stamp});
    });
    // Save the exact confirmed embedding immediately; no extra server fetch is
    // needed. The existing profile listener refreshes other connected devices.
    try {
      if (auth.currentUser?.uid != owner) {
        return false;
      }
      await StudentFaceEmbeddingStore.instance.save(
        uid: owner,
        studentId: studentId!,
        embedding: face.embedding,
        modelName: face.modelName,
        modelVersion: face.modelVersion,
      );
      if (auth.currentUser?.uid != owner) {
        await StudentFaceEmbeddingStore.instance.clearForUid(owner);
        return false;
      }
      return true;
    } catch (_) {
      return false;
    }
  }

  Future<void> submit(String reason) async {
    final owner = uid;
    final text = reason.trim();
    if (text.length < 5 || text.length > 500) {
      throw StateError('Enter a reason between 5 and 500 characters.');
    }
    final ref = request(owner);
    final record = await AtlasStudentRecords.reference(db, owner);
    final requestId = db.collection('face_change_requests').doc().id;
    AtlasOperation.check();
    await db.runTransaction((tx) async {
      final p = await tx.get(record);
      final old = await tx.get(ref);
      final private = await tx.get(db.collection('student_private').doc(owner));
      final account = await tx.get(db.collection('users').doc(owner));
      final d = p.data();
      if (auth.currentUser?.uid != owner ||
          d == null ||
          d['accountStatus'] == 'deleting') {
        throw StateError('An active student account is required.');
      }
      if (d['faceEnrolled'] != true && _hasNoFace(private.data())) {
        throw StateError(
          'Register your first face from Account. No approval is needed.',
        );
      }
      if (old.exists && ['pending', 'approved'].contains(status(old.data()!))) {
        throw StateError(
          'You already have a pending request or a valid approval.',
        );
      }
      DocumentReference<Map<String, dynamic>>? historyRef;
      DocumentSnapshot<Map<String, dynamic>>? archived;
      if (old.exists) {
        final previousId = old.data()?['requestId'];
        if (previousId is! String || previousId.isEmpty) {
          throw StateError('Your previous request needs administrator review.');
        }
        historyRef = record.collection('faceChangeRequests').doc(previousId);
        archived = await tx.get(historyRef);
      }
      AtlasOperation.check();
      if (historyRef != null && archived?.exists != true) {
        tx.set(historyRef, old.data()!);
      }
      tx.set(ref, {
        'uid': owner,
        'studentId': d['studentId'],
        'studentName': account.data()?['displayName'] ?? AtlasAudit.name(d),
        'requestId': requestId,
        'reason': text,
        'status': 'pending',
        'createdAt': FieldValue.serverTimestamp(),
      });
    });
  }

  Future<void> cancel(String requestId) async {
    final owner = uid;
    AtlasOperation.check();
    await db.runTransaction((tx) async {
      final ref = request(owner), old = await tx.get(request(owner));
      if (old.data()?['requestId'] != requestId ||
          old.data()?['status'] != 'pending') {
        throw StateError(
          'This request has already changed. Refresh and try again.',
        );
      }
      AtlasOperation.check();
      tx.update(ref, {
        'status': 'cancelled',
        'cancelledAt': FieldValue.serverTimestamp(),
      });
    });
  }

  // Face-change review deliberately ignores isActive. It still requires the
  // same administrator role in both profiles and preserves deletion guards.
  Future<Map<String, dynamic>> _reviewActor(String actorUid) async {
    final docs = await Future.wait([
      db
          .collection('users')
          .doc(actorUid)
          .get(const GetOptions(source: Source.server)),
      db
          .collection('admins')
          .doc(actorUid)
          .get(const GetOptions(source: Source.server)),
    ]);
    AtlasOperation.check();
    final user = docs[0].data(), admin = docs[1].data();
    final name = admin?['fullName'], id = admin?['adminId'];
    if (auth.currentUser?.uid != actorUid ||
        user == null ||
        admin == null ||
        !const {'admin', 'superAdmin'}.contains(user['role']) ||
        admin['role'] != user['role'] ||
        admin['deletionStatus'] == 'deleting' ||
        name is! String ||
        name.trim().isEmpty ||
        id is! String ||
        id.isEmpty) {
      throw StateError(
        'An administrator profile with a name and Admin ID is required.',
      );
    }
    return {'performedByName': name, 'performedByAdminId': id};
  }

  Future<void> review(
    String owner,
    String requestId,
    bool approve,
    String reason,
  ) async {
    final actorUid = uid;
    final actor = await _reviewActor(actorUid);
    final rejection = reason.trim();
    if (!approve && (rejection.isEmpty || rejection.length > 500)) {
      throw StateError('Enter a rejection reason (maximum 500 characters).');
    }
    final decision = approve ? 'approved' : 'rejected';
    AtlasOperation.check();
    await db.runTransaction((tx) async {
      final ref = request(owner), old = await tx.get(request(owner));
      if (old.data()?['requestId'] != requestId ||
          old.data()?['status'] != 'pending') {
        throw StateError(
          'This request has already been reviewed. Refresh and try again.',
        );
      }
      final mapping = await tx.get(
        db
            .collection('student_ids')
            .doc(old.data()?['studentId']?.toString() ?? ''),
      );
      final recordId =
          mapping.data()?['studentRecordId']?.toString() ??
          mapping.data()?['uid']?.toString() ??
          owner;
      final profile = await tx.get(db.collection('students').doc(recordId));
      if (!profile.exists ||
          mapping.data()?['uid'] != owner ||
          profile.data()?['accountStatus'] == 'deleting') {
        throw StateError('The student is no longer available.');
      }
      AtlasOperation.check();
      tx.update(ref, {
        'status': decision,
        'reviewedBy': actorUid,
        ...actor,
        'reviewedAt': FieldValue.serverTimestamp(),
        if (approve) 'approvedAt': FieldValue.serverTimestamp(),
        if (!approve) 'rejectionReason': rejection,
      });
      tx.set(db.collection('audit_logs').doc('face_${requestId}_$decision'), {
        ...actor,
        'performedBy': actorUid,
        'targetUid': owner,
        'faceRequestId': requestId,
        'decision': decision,
        'actionType': 'faceChangeReviewed',
        'action':
            '${approve ? 'Approved' : 'Rejected'} facial-data change for ${old.data()!['studentName']} (${old.data()!['studentId']})${approve ? '. Approval is valid for 24 hours.' : ': $rejection'}',
        'createdAt': FieldValue.serverTimestamp(),
      });
    });
  }

  /// Returns false when the server saved successfully but the cache needs retry.
  Future<bool> replace(String requestId, FaceEnrollment face) async {
    if (!face.isValid) {
      throw StateError(
        'Capture new facial data using the current FaceNet model.',
      );
    }
    final owner = uid, ref = request(uid);
    final snapshot = await ref.get(const GetOptions(source: Source.server));
    if (snapshot.data()?['requestId'] == requestId &&
        snapshot.data()?['status'] == 'completed') {
      try {
        await refreshCache();
        return true;
      } catch (_) {
        return false;
      }
    }
    if (snapshot.data()?['requestId'] != requestId ||
        status(snapshot.data() ?? {}) != 'approved') {
      throw StateError(
        'This approval has expired or is no longer available. Submit a new request.',
      );
    }
    await AtlasFaceDuplicates.check(db, face, excludeUid: owner);
    AtlasOperation.check();
    await db.runTransaction((tx) async {
      final approval = await tx.get(ref);
      final privateRef = db.collection('student_private').doc(owner);
      final private = await tx.get(privateRef);
      final profile = await tx.get(
        (await AtlasStudentRecords.reference(db, owner)),
      );
      final d = approval.data();
      // A lost server response must not cause a second replacement.
      if (d?['requestId'] == requestId && d?['status'] == 'completed') {
        return;
      }
      if (auth.currentUser?.uid != owner ||
          d == null ||
          d['requestId'] != requestId ||
          status(d) != 'approved' ||
          !private.exists ||
          !profile.exists ||
          profile.data()?['accountStatus'] == 'deleting') {
        throw StateError(
          'Your approval is no longer valid. Refresh and try again.',
        );
      }
      AtlasOperation.check();
      tx.update(privateRef, {
        'faceEmbedding': List<double>.from(face.embedding),
        'embeddingModel': face.modelName,
        'embeddingModelVersion': face.modelVersion,
        'embeddingDimension': face.dimension,
        'biometricConsentAt': FieldValue.serverTimestamp(),
        'biometricUpdatedAt': FieldValue.serverTimestamp(),
      });
      AtlasOperation.check();
      tx.update(ref, {
        'status': 'completed',
        'completedAt': FieldValue.serverTimestamp(),
      });
      tx.set(db.collection('audit_logs').doc('face_${requestId}_completed'), {
        'performedBy': owner,
        'performedByName': d['studentName'],
        'targetUid': owner,
        'faceRequestId': requestId,
        'actionType': 'faceChangeCompleted',
        'action':
            'Student ${d['studentName']} (${d['studentId']}) updated facial data after administrator approval.',
        'createdAt': FieldValue.serverTimestamp(),
      });
    });
    try {
      await refreshCache();
      return true;
    } catch (_) {
      // A committed replacement must not leave the superseded face usable here.
      try {
        await StudentFaceEmbeddingStore.instance.clearForUid(owner);
      } catch (_) {}
      return false;
    }
  }

  Future<void> refreshCache() async {
    final owner = uid;
    final docs = await Future.wait([
      (await AtlasStudentRecords.reference(
        db,
        owner,
      )).get(const GetOptions(source: Source.server)),
      db
          .collection('student_private')
          .doc(owner)
          .get(const GetOptions(source: Source.server)),
    ]);
    if (auth.currentUser?.uid != owner) {
      throw StateError('Your account changed. Sign in again.');
    }
    final p = docs[0].data(), d = docs[1].data();
    if (p == null || d == null) {
      throw StateError('Your facial profile is unavailable.');
    }
    await StudentFaceEmbeddingStore.instance.save(
      uid: owner,
      studentId: p['studentId'].toString(),
      embedding: (d['faceEmbedding'] as List)
          .map((v) => (v as num).toDouble())
          .toList(),
      modelName: d['embeddingModel'].toString(),
      modelVersion: d['embeddingModelVersion'].toString(),
    );
  }

  static String message(Object error) => AtlasUserMessage.error(error);
}
