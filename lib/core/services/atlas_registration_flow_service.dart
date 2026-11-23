import 'atlas_operation.dart';

import 'package:cloud_firestore/cloud_firestore.dart';

import 'atlas_direct_registration_service.dart';

import 'package:firebase_auth/firebase_auth.dart';

import '../../features/registration/domain/entities/student_registration.dart';
import '../../features/registration/domain/repositories/registration_repository.dart';
import 'atlas_pending_registration_store.dart';

class AtlasRegistrationFlowService {
  AtlasRegistrationFlowService._();
  static final instance = AtlasRegistrationFlowService._();
  final FirebaseAuth _auth = FirebaseAuth.instance;
  late final AtlasDirectRegistrationService _direct =
      AtlasDirectRegistrationService(
        auth: _auth,
        firestore: FirebaseFirestore.instance,
      );

  Future<PendingAtlasRegistration> prepare(
    StudentRegistration registration,
  ) async {
    final atlasAttempt = AtlasOperation.current;

    final email = registration.email.trim().toLowerCase();
    final previous = await AtlasPendingRegistrationStore.instance.read();
    atlasAttempt?.check();
    final current = _auth.currentUser;
    if (current != null && current.email?.trim().toLowerCase() != email) {
      throw StateError(
        'Another account is signed in. Return to Login and sign out before registering.',
      );
    }
    User? candidate;
    var created = false;
    try {
      if (registration.password.isEmpty) {
        throw StateError('Enter your password to resume registration.');
      }
      try {
        candidate = (await AtlasOperation.wait(
          _auth.createUserWithEmailAndPassword(
            email: email,
            password: registration.password,
          ),
          atlasAttempt,
        )).user;
        atlasAttempt?.check();
        created = true;
      } on FirebaseAuthException catch (e) {
        if (e.code != 'email-already-in-use') {
          rethrow;
        }
        // Always prove ownership; a leftover session never authorizes another form.
        candidate = (await AtlasOperation.wait(
          _auth.signInWithEmailAndPassword(
            email: email,
            password: registration.password,
          ),
          atlasAttempt,
        )).user;
        atlasAttempt?.check();
      }
      if (candidate == null) {
        throw StateError('Registration could not start.');
      }
      await _direct.prepare(registration, candidate.uid);
      atlasAttempt?.check();
      final sameDraft =
          previous?.uid == candidate.uid &&
          previous?.registration.email == email;
      final draft = PendingAtlasRegistration(
        uid: candidate.uid,
        registration: registration,
        savedAt: DateTime.now().toUtc(),
        lastEmailSentAt: sameDraft ? previous?.lastEmailSentAt : null,
      );
      await AtlasPendingRegistrationStore.instance.save(draft);
      atlasAttempt?.check();
      return draft;
    } catch (_) {
      // Delete only a brand new, incomplete Auth user from this attempt.
      if (created && candidate != null) {
        try {
          atlasAttempt?.check();
          await AtlasOperation.wait(candidate.delete(), atlasAttempt);
          atlasAttempt?.check();
        } catch (_) {
          /* Can be retried later. */
        }
      }
      rethrow;
    }
  }

  Future<User> checkedUser(PendingAtlasRegistration draft) async {
    final atlasAttempt = AtlasOperation.current;

    final current = _auth.currentUser;
    if (current == null || current.uid != draft.uid) {
      throw StateError(
        'Your session ended. Close verification, enter your password and submit again.',
      );
    }
    await AtlasOperation.wait(current.reload(), atlasAttempt);
    atlasAttempt?.check();
    final fresh = _auth.currentUser;
    if (fresh == null ||
        fresh.uid != draft.uid ||
        fresh.email?.trim().toLowerCase() !=
            draft.registration.email.trim().toLowerCase()) {
      throw StateError('The signed-in account changed. Please sign in again.');
    }
    return fresh;
  }

  Future<PendingAtlasRegistration> sendVerification(
    PendingAtlasRegistration draft, {
    User? recentlyCheckedUser,
  }) async {
    final atlasAttempt = AtlasOperation.current;

    final candidate = recentlyCheckedUser;
    final user =
        candidate != null &&
            candidate.uid == draft.uid &&
            _auth.currentUser?.uid == draft.uid &&
            candidate.email?.trim().toLowerCase() ==
                draft.registration.email.trim().toLowerCase()
        ? candidate
        : await checkedUser(draft);
    atlasAttempt?.check();
    if (user.emailVerified) {
      return draft;
    }
    final last = draft.lastEmailSentAt;
    if (last != null &&
        DateTime.now().toUtc().difference(last).inSeconds < 60) {
      throw StateError(
        'Please wait one minute before resending the verification email.',
      );
    }
    // The email action URL is configured in Firebase Authentication templates.
    // Firebase verifies the email first, then offers this return page.
    await AtlasOperation.wait(
      user.sendEmailVerification(
        ActionCodeSettings(
          url:
              'https://atlas-9b49e-registration.web.app/'
              'atlas-registration-return.html',
          handleCodeInApp: false,
        ),
      ),
      atlasAttempt,
    );
    atlasAttempt?.check();
    final updated = PendingAtlasRegistration(
      uid: draft.uid,
      registration: draft.registration,
      savedAt: draft.savedAt,
      lastEmailSentAt: DateTime.now().toUtc(),
    );
    await AtlasPendingRegistrationStore.instance.save(updated);
    atlasAttempt?.check();
    return updated;
  }

  Future<RegistrationResult> complete(StudentRegistration registration) async {
    final atlasAttempt = AtlasOperation.current;

    final draft = await AtlasPendingRegistrationStore.instance.read();
    atlasAttempt?.check();
    if (draft == null ||
        draft.registration.studentId !=
            registration.studentId.trim().toUpperCase() ||
        draft.registration.email != registration.email.trim().toLowerCase()) {
      throw StateError(
        'Your pending registration expired. Submit the form again.',
      );
    }
    final user = await checkedUser(draft);
    atlasAttempt?.check();
    if (!user.emailVerified) {
      throw StateError('Your email has not been verified yet.');
    }
    await AtlasOperation.wait(user.getIdToken(true), atlasAttempt);
    atlasAttempt?.check();
    final result = await _direct.complete(registration, user);
    atlasAttempt?.check();
    // Preserve the draft until the server confirms the atomic profile commit.
    await AtlasPendingRegistrationStore.instance.clear();
    atlasAttempt?.check();
    try {
      await _auth.signOut();
      atlasAttempt?.check();
    } catch (_) {
      /* The profile commit already succeeded. */
    }
    return result;
  }

  /// Cancel only an incomplete Auth identity. Completed school profiles and
  /// roster/attendance records are never deleted by this flow.
  Future<void> discard(
    PendingAtlasRegistration draft, {
    String password = '',
  }) async {
    var user = _auth.currentUser;
    if (user != null && user.uid != draft.uid) {
      throw StateError('Another account is signed in. Return to Login first.');
    }
    if (user == null) {
      if (password.isEmpty) {
        throw StateError(
          'Resume this registration with your password before cancelling it.',
        );
      }
      user = (await _auth.signInWithEmailAndPassword(
        email: draft.registration.email,
        password: password,
      )).user;
    }
    if (user == null || user.uid != draft.uid) {
      throw StateError('This registration belongs to another account.');
    }
    final account = await FirebaseFirestore.instance
        .collection('users')
        .doc(draft.uid)
        .get(const GetOptions(source: Source.server));
    if (account.exists) {
      throw StateError(
        'This account is already registered. Its data will not be deleted.',
      );
    }
    if (password.isNotEmpty) {
      await user.reauthenticateWithCredential(
        EmailAuthProvider.credential(
          email: draft.registration.email,
          password: password,
        ),
      );
    }
    // Requires internet and recent authentication. On failure the draft stays.
    await user.delete();
    await AtlasPendingRegistrationStore.instance.clear();
  }

  static String message(Object error) {
    if (error is FirebaseAuthException) {
      return switch (error.code) {
        'invalid-credential' ||
        'wrong-password' => 'The email or password is incorrect.',
        'network-request-failed' =>
          'No internet connection. Reconnect and retry.',
        'too-many-requests' =>
          'Too many attempts. Wait a few minutes and retry.',
        'requires-recent-login' =>
          'Return to the form and enter your password to cancel this registration.',
        'weak-password' =>
          'Use a stronger password with at least eight characters.',
        'invalid-email' => 'Enter a valid email address.',
        'user-disabled' =>
          'This account has been disabled. Contact an administrator.',
        _ => error.message ?? 'Authentication could not be completed.',
      };
    }
    if (error is FirebaseException) {
      return switch (error.code) {
        'permission-denied' =>
          'Registration could not be saved. Ask an administrator to check your access and the deployed rules.',
        'unavailable' || 'deadline-exceeded' =>
          'The connection was interrupted. Reconnect and retry; your draft is retained.',
        _ => error.message ?? 'Registration could not be saved. Please retry.',
      };
    }
    if (error is StateError) {
      return error.message.toString();
    }
    if (error is RegistrationException) {
      return error.message;
    }
    return 'Registration could not be completed. Check your connection and try again.';
  }
}
