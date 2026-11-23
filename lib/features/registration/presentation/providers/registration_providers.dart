import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:firebase_auth/firebase_auth.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../data/data_sources/registration_remote_data_source.dart';
import '../../data/repositories/firebase_registration_repository.dart';
import '../../domain/repositories/registration_repository.dart';
import '../../domain/use_cases/register_student.dart';

final firebaseAuthProvider = Provider<FirebaseAuth>((ref) {
  return FirebaseAuth.instance;
});

final firestoreProvider = Provider<FirebaseFirestore>((ref) {
  return FirebaseFirestore.instance;
});

final registrationRemoteDataSourceProvider =
    Provider<RegistrationRemoteDataSource>((ref) {
      return FirebaseRegistrationRemoteDataSource(
        ref.watch(firebaseAuthProvider),
        ref.watch(firestoreProvider),
      );
    });

final registrationRepositoryProvider = Provider<RegistrationRepository>((ref) {
  return FirebaseRegistrationRepository(
    ref.watch(registrationRemoteDataSourceProvider),
  );
});

final registerStudentUseCaseProvider = Provider<RegisterStudent>((ref) {
  return RegisterStudent(ref.watch(registrationRepositoryProvider));
});
