import '../entities/student_registration.dart';
import '../repositories/registration_repository.dart';

class RegisterStudent {
  const RegisterStudent(this._repository);

  final RegistrationRepository _repository;

  Future<RegistrationResult> call(StudentRegistration registration) {
    return _repository.registerStudent(registration);
  }
}
