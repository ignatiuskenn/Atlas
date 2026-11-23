import '../../domain/entities/student_registration.dart';
import '../../domain/repositories/registration_repository.dart';
import '../data_sources/registration_remote_data_source.dart';

class FirebaseRegistrationRepository implements RegistrationRepository {
  const FirebaseRegistrationRepository(this._remoteDataSource);

  final RegistrationRemoteDataSource _remoteDataSource;

  @override
  Future<RegistrationResult> registerStudent(StudentRegistration registration) {
    return _remoteDataSource.registerStudent(registration);
  }
}
