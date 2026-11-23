import '../../../../core/services/atlas_operation.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../domain/entities/student_registration.dart';
import '../../domain/repositories/registration_repository.dart';
import '../providers/registration_providers.dart';

enum RegistrationStatus { initial, loading, success, failure }

class RegistrationState {
  const RegistrationState({
    this.status = RegistrationStatus.initial,
    this.message,
    this.result,
  });

  final RegistrationStatus status;
  final String? message;
  final RegistrationResult? result;

  bool get isLoading => status == RegistrationStatus.loading;

  bool get isSuccess => status == RegistrationStatus.success;

  bool get hasError => status == RegistrationStatus.failure;
}

final registrationControllerProvider =
    NotifierProvider<RegistrationController, RegistrationState>(
      RegistrationController.new,
    );

class RegistrationController extends Notifier<RegistrationState> {
  @override
  RegistrationState build() {
    return const RegistrationState();
  }

  Future<bool> registerStudent(StudentRegistration registration) async {
    final atlasAttempt = AtlasOperation.current;

    if (state.isLoading) {
      return false;
    }

    state = const RegistrationState(status: RegistrationStatus.loading);

    try {
      final result = await AtlasOperation.wait(
        ref.read(registerStudentUseCaseProvider).call(registration),
        atlasAttempt,
      );
      atlasAttempt?.check();

      state = RegistrationState(
        status: RegistrationStatus.success,
        message: 'Congratulations! You are now registered.',
        result: result,
      );

      return true;
    } on RegistrationException catch (error) {
      state = RegistrationState(
        status: RegistrationStatus.failure,
        message: error.message,
      );

      return false;
    } catch (_) {
      state = const RegistrationState(
        status: RegistrationStatus.failure,
        message: 'An unexpected error occurred. Please try again.',
      );

      return false;
    }
  }

  void showFailure(String message) {
    if (state.isLoading) {
      return;
    }

    state = RegistrationState(
      status: RegistrationStatus.failure,
      message: message,
    );
  }

  void clearFeedback() {
    if (state.isLoading) {
      return;
    }

    state = const RegistrationState();
  }
}
