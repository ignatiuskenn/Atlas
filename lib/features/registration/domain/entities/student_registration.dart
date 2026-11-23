class StudentRegistration {
  const StudentRegistration({
    required this.studentId,
    required this.firstName,
    required this.email,
    required this.password,
  });

  final String studentId;
  final String firstName;
  final String email;

  // Never save the password in Firestore or local storage.
  final String password;
}
