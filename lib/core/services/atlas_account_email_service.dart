import 'atlas_operation.dart';
import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:firebase_auth/firebase_auth.dart';

/// Mirrors an already verified Authentication email. Never changes identity,
/// attendance, roles, biometric data, or an unverified email.
class AtlasAccountEmailService {
  static Future<void> synchronize({
    required FirebaseAuth auth,
    required FirebaseFirestore firestore,
  }) async {
    return AtlasOperation.run(() async {
      final atlasAttempt = AtlasOperation.current;

      final user = auth.currentUser;
      if (user == null || !user.emailVerified) {
        return;
      }
      final email = user.email;
      if (email == null || email.isEmpty) {
        return;
      }
      // Refresh BEFORE Firestore reads. Email changes can invalidate the old
      // credentials; rules must see the newly verified Authentication identity.
      final token = await AtlasOperation.wait(
        user.getIdTokenResult(true),
        atlasAttempt,
      );
      atlasAttempt?.check();
      if (auth.currentUser?.uid != user.uid ||
          token.claims?['email_verified'] != true ||
          token.claims?['email'] != email) {
        throw StateError('Sign in again with your verified email address.');
      }
      final userRef = firestore.collection('users').doc(user.uid);
      final snapshot = await AtlasOperation.wait(
        userRef.get(const GetOptions(source: Source.server)),
        atlasAttempt,
      );
      atlasAttempt?.check();
      final data = snapshot.data();
      if (data == null || data['isActive'] != true) {
        throw StateError('An active ATLAS account is required.');
      }
      final role = data['role'];
      if (role != 'student' && role != 'admin' && role != 'superAdmin') {
        throw StateError('This account cannot change its email.');
      }
      final profileRef = firestore
          .collection(role == 'student' ? 'student_private' : 'admins')
          .doc(user.uid);
      final profile = await AtlasOperation.wait(
        profileRef.get(const GetOptions(source: Source.server)),
        atlasAttempt,
      );
      atlasAttempt?.check();
      if (!profile.exists) {
        throw StateError('Your ATLAS account profile is incomplete.');
      }
      if (data['email'] == email &&
          data['emailVerified'] == true &&
          profile.data()?['email'] == email &&
          profile.data()?['emailVerified'] == true) {
        return;
      }
      atlasAttempt?.check();
      await firestore.runTransaction((transaction) async {
        final latestUser = await AtlasOperation.wait(
          transaction.get(userRef),
          atlasAttempt,
        );
        atlasAttempt?.check();
        final latestProfile = await AtlasOperation.wait(
          transaction.get(profileRef),
          atlasAttempt,
        );
        atlasAttempt?.check();
        if (auth.currentUser?.uid != user.uid ||
            auth.currentUser?.email != email ||
            latestUser.data()?['isActive'] != true ||
            latestUser.data()?['role'] != role ||
            !latestProfile.exists ||
            (role != 'student' && latestProfile.data()?['isActive'] != true)) {
          throw StateError('Your account changed. Please sign in again.');
        }
        final changes = <String, dynamic>{
          'email': email,
          'emailVerified': true,
          'emailUpdatedAt': FieldValue.serverTimestamp(),
        };
        atlasAttempt?.check();
        transaction.update(userRef, changes);
        atlasAttempt?.check();
        transaction.update(profileRef, changes);
      });
      atlasAttempt?.check();
    });
  }
}
