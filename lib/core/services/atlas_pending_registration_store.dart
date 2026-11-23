import 'atlas_operation.dart';
import 'dart:convert';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import '../../features/registration/domain/entities/student_registration.dart';

class PendingAtlasRegistration {
  const PendingAtlasRegistration({
    required this.uid,
    required this.registration,
    required this.savedAt,
    this.lastEmailSentAt,
  });
  final String uid;
  final StudentRegistration registration;
  final DateTime savedAt;
  final DateTime? lastEmailSentAt;
}

/// Short-lived encrypted draft. Passwords and camera images are never saved.
class AtlasPendingRegistrationStore {
  AtlasPendingRegistrationStore._();
  static final instance = AtlasPendingRegistrationStore._();
  static const _key = 'atlas.pendingRegistration.v1';
  final FlutterSecureStorage _storage = const FlutterSecureStorage();

  Future<void> save(PendingAtlasRegistration draft) async {
    return AtlasOperation.run(() async {
      final atlasAttempt = AtlasOperation.current;

      final r = draft.registration;
      await _storage.write(
        key: _key,
        value: jsonEncode({
          'uid': draft.uid,
          'studentId': r.studentId,
          'firstName': r.firstName,
          'email': r.email,
          'savedAt': draft.savedAt.toUtc().toIso8601String(),
          'lastEmailSentAt': draft.lastEmailSentAt?.toUtc().toIso8601String(),
        }),
      );
      atlasAttempt?.check();
    });
  }

  Future<PendingAtlasRegistration?> read() async {
    final atlasAttempt = AtlasOperation.current;

    final value = await _storage.read(key: _key);
    atlasAttempt?.check();
    if (value == null) {
      return null;
    }
    try {
      final d = jsonDecode(value) as Map<String, dynamic>;
      final saved = DateTime.parse(d['savedAt'] as String);
      final age = DateTime.now().toUtc().difference(saved.toUtc());
      if (age.isNegative || age > const Duration(hours: 24)) {
        await clear();
        atlasAttempt?.check();
        return null;
      }
      // Older draft face fields are deliberately ignored. Identity and email
      // verification progress still resume without requiring another scan.
      return PendingAtlasRegistration(
        uid: d['uid'] as String,
        savedAt: saved,
        lastEmailSentAt: d['lastEmailSentAt'] == null
            ? null
            : DateTime.parse(d['lastEmailSentAt'] as String),
        registration: StudentRegistration(
          studentId: d['studentId'] as String,
          firstName: d['firstName'] as String,
          email: d['email'] as String,
          password: '',
        ),
      );
    } catch (_) {
      await clear();
      atlasAttempt?.check();
      return null;
    }
  }

  Future<void> clear() => _storage.delete(key: _key);
}
