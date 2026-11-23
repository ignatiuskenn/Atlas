import '../entities/student_registration.dart';

abstract interface class RegistrationRepository {
  Future<RegistrationResult> registerStudent(StudentRegistration registration);
}

class RegistrationResult {
  const RegistrationResult({required this.uid, required this.studentId});

  final String uid;
  final String studentId;
}

class RegistrationException implements Exception {
  const RegistrationException({required this.code, required this.message});

  final String code;
  final String message;

  @override
  String toString() {
    return 'RegistrationException($code): $message';
  }
}
