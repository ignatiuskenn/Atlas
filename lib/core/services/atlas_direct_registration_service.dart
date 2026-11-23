import 'atlas_student_records.dart';
import 'atlas_operation.dart';

import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:firebase_auth/firebase_auth.dart';

import '../../features/registration/domain/entities/student_registration.dart';
import '../../features/registration/domain/repositories/registration_repository.dart';

/// Registers a verified eligible student. Facial enrollment happens in Account.
class AtlasDirectRegistrationService {
  AtlasDirectRegistrationService({required this.auth, required this.firestore});
  final FirebaseAuth auth;
  final FirebaseFirestore firestore;
  static const _server = GetOptions(source: Source.server);

  String _name(String value) =>
      value.trim().replaceAll(RegExp(r'\s+'), ' ').toLowerCase();

  Map<String, dynamic> _official(
    Map<String, dynamic>? data,
    StudentRegistration r,
  ) {
    if (data == null || data['isActive'] != true) {
      throw StateError(
        'This Student ID is not currently eligible to register.',
      );
    }
    if ((data['claimedBy']?.toString().trim() ?? '').isNotEmpty) {
      throw StateError('This Student ID has already been registered.');
    }
    final first = data['firstName']?.toString().trim() ?? '';
    if (_name(first) != _name(r.firstName)) {
      throw StateError(
        'The first name does not match this Student ID’s approved record.',
      );
    }
    final last = data['lastName']?.toString().trim() ?? '';
    final section = data['section']?.toString().trim() ?? '';
    final year = data['yearLevel'];
    if (first.isEmpty ||
        last.isEmpty ||
        section.isEmpty ||
        year is! int ||
        year < 1 ||
        year > 4) {
      throw StateError(
        'Your approved student record is incomplete. Contact an administrator.',
      );
    }
    return data;
  }

  void _validInput(StudentRegistration r) {
    if (!RegExp(r'^\d{2}-\d{5}$').hasMatch(r.studentId.trim().toUpperCase())) {
      throw StateError('Use the Student ID format 23-12345.');
    }
  }

  Future<void> prepare(StudentRegistration r, String uid) async {
    return AtlasOperation.run(() async {
      final atlasAttempt = AtlasOperation.current;

      _validInput(r);
      final id = r.studentId.trim().toUpperCase();
      final docs = await AtlasOperation.wait(
        Future.wait([
          firestore.collection('eligible_students').doc(id).get(_server),
          firestore.collection('student_ids').doc(id).get(_server),
          firestore.collection('users').doc(uid).get(_server),
        ]),
        atlasAttempt,
      );
      atlasAttempt?.check();
      if (docs[2].exists) {
        throw StateError(
          'This email already has an ATLAS account. Log in instead.',
        );
      }
      _official(docs[0].data(), r);
      if (docs[1].data()?['uid'] != null) {
        throw StateError('This Student ID has already been registered.');
      }
      if (!docs[1].exists) {
        throw StateError(
          'Ask an administrator to prepare your student roster record first.',
        );
      }
      atlasAttempt?.check();
    });
  }

  Future<RegistrationResult> complete(StudentRegistration r, User user) async {
    final atlasAttempt = AtlasOperation.current;

    _validInput(r);
    final uid = user.uid;
    final id = r.studentId.trim().toUpperCase();
    final email = r.email.trim().toLowerCase();
    final userRef = firestore.collection('users').doc(uid);
    final mapping = await firestore
        .collection('student_ids')
        .doc(id)
        .get(_server);
    final recordId =
        mapping.data()?['studentRecordId']?.toString() ??
        mapping.data()?['uid']?.toString();
    if (recordId == null || recordId.isEmpty) {
      throw StateError('Your roster record needs administrator preparation.');
    }
    final studentRef = firestore.collection('students').doc(recordId);
    final privateRef = firestore.collection('student_private').doc(uid);
    final mappingRef = firestore.collection('student_ids').doc(id);
    final eligibleRef = firestore.collection('eligible_students').doc(id);

    Future<bool> savedAlready() => firestore.runTransaction<bool>((tx) async {
      final u = await AtlasOperation.wait(tx.get(userRef), atlasAttempt);
      atlasAttempt?.check();
      if (!u.exists) {
        return false;
      }
      final others = await AtlasOperation.wait(
        Future.wait([
          tx.get(studentRef),
          tx.get(privateRef),
          tx.get(mappingRef),
          tx.get(eligibleRef),
        ]),
        atlasAttempt,
      );
      atlasAttempt?.check();
      if (u.data()?['role'] == 'student' &&
          u.data()?['accountId'] == id &&
          u.data()?['email'] == email &&
          u.data()?['isActive'] == true &&
          others[0].data()?['studentId'] == id &&
          others[1].data()?['uid'] == uid &&
          others[2].data()?['uid'] == uid &&
          others[3].data()?['claimedBy'] == uid) {
        return true;
      }
      throw StateError(
        'This email already has an ATLAS account or an incomplete profile. Ask an administrator to review it.',
      );
    });

    if (await savedAlready()) {
      AtlasStudentRecords.remember(firestore, uid, recordId);
      return RegistrationResult(uid: uid, studentId: id);
    }
    String? fullName;
    for (var attempt = 0; attempt < 4; attempt++) {
      atlasAttempt?.check();
      try {
        atlasAttempt?.check();
        await firestore.runTransaction((tx) async {
          // Only registration metadata changes; existing school totals are not read or reset.
          final docs = await AtlasOperation.wait(
            Future.wait([
              tx.get(userRef),
              tx.get(privateRef),
              tx.get(mappingRef),
              tx.get(eligibleRef),
            ]),
            atlasAttempt,
          );
          atlasAttempt?.check();
          final current = auth.currentUser;
          if (current?.uid != uid ||
              current?.emailVerified != true ||
              current?.email?.trim().toLowerCase() != email) {
            throw StateError(
              'The signed-in account changed. Please sign in again.',
            );
          }
          if (docs[0].exists ||
              docs[1].exists ||
              docs[2].data()?['uid'] != null) {
            throw const _RegistrationChanged();
          }
          final e = _official(docs[3].data(), r);
          final middle = e['middleName']?.toString().trim() ?? '';
          fullName = [
            e['firstName'].toString().trim(),
            if (middle.isNotEmpty) middle,
            e['lastName'].toString().trim(),
          ].join(' ');
          final stamp = FieldValue.serverTimestamp();
          atlasAttempt?.check();
          tx.update(mappingRef, {
            'uid': uid,
            'studentRecordId': recordId,
            'claimedAt': stamp,
          });
          atlasAttempt?.check();
          tx.set(userRef, {
            'uid': uid,
            'accountId': id,
            'studentRecordId': recordId,
            'role': 'student',
            'displayName': fullName,
            'email': email,
            'emailVerified': true,
            'photoUrl': null,
            'isActive': true,
            'createdAt': stamp,
            'updatedAt': stamp,
          });
          atlasAttempt?.check();
          tx.update(studentRef, {
            'uid': uid,
            'registrationStatus': 'registered',
            'registeredAt': stamp,
            'faceEnrolled': false,
            'updatedAt': stamp,
          });
          // An email mirror keeps account recovery functional before enrollment.
          // No empty/fake embedding or model fields are written.
          atlasAttempt?.check();
          tx.set(privateRef, {
            'uid': uid,
            'email': email,
            'emailVerified': true,
          });
          atlasAttempt?.check();
          tx.update(eligibleRef, {'claimedBy': uid, 'claimedAt': stamp});
        });
        atlasAttempt?.check();
        try {
          await user.updateDisplayName(fullName);
          atlasAttempt?.check();
        } on FirebaseAuthException {
          // The canonical name is already committed in Firestore.
        }
        AtlasStudentRecords.remember(firestore, uid, recordId);
        return RegistrationResult(uid: uid, studentId: id);
      } on _RegistrationChanged {
        if (await savedAlready()) {
          AtlasStudentRecords.remember(firestore, uid, recordId);
          return RegistrationResult(uid: uid, studentId: id);
        }
      }
    }
    throw StateError(
      'Registration changed while saving. Refresh your details and retry.',
    );
  }
}

class _RegistrationChanged implements Exception {
  const _RegistrationChanged();
}
