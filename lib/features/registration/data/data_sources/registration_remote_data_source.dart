import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:firebase_auth/firebase_auth.dart';

import '../../../../core/services/atlas_registration_flow_service.dart';
import '../../domain/entities/student_registration.dart';
import '../../domain/repositories/registration_repository.dart';

abstract interface class RegistrationRemoteDataSource {
  Future<RegistrationResult> registerStudent(StudentRegistration registration);
}

class FirebaseRegistrationRemoteDataSource
    implements RegistrationRemoteDataSource {
  // Keep the existing provider constructor compatible. Services use the default
  // Firebase app, as the current ATLAS providers do.
  FirebaseRegistrationRemoteDataSource(
    FirebaseAuth auth,
    FirebaseFirestore firestore,
  );

  @override
  Future<RegistrationResult> registerStudent(
    StudentRegistration registration,
  ) async {
    try {
      return await AtlasRegistrationFlowService.instance.complete(registration);
    } catch (error) {
      throw RegistrationException(
        code: 'registration-failed',
        message: AtlasRegistrationFlowService.message(error),
      );
    }
  }
}
