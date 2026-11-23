import 'core/services/atlas_face_model.dart';
import 'core/services/atlas_gps_policy.dart';
import 'core/services/atlas_face_policy.dart';
import 'core/services/atlas_student_records.dart';
import 'core/services/atlas_operation.dart';
import 'core/widgets/atlas_face_change_pages.dart';
import 'core/services/atlas_password_reset_return_service.dart';
import 'features/authentication/presentation/pages/forgot_password.dart';
import 'core/services/atlas_pending_registration_store.dart';
import 'core/services/atlas_account_email_service.dart';
import 'core/theme/atlas_design.dart';

import 'dart:async';

import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:firebase_auth/firebase_auth.dart';
import 'package:firebase_core/firebase_core.dart';
import 'package:flutter/material.dart';
import 'package:geolocator/geolocator.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import 'features/authentication/presentation/pages/admin_login_page.dart';
import 'features/authentication/presentation/pages/student_login_page.dart';
import 'features/dashboard/presentation/pages/admin/students/add_students_page.dart';
import 'features/dashboard/presentation/pages/admin/accounts/admin_account_page.dart';
import 'features/dashboard/presentation/pages/admin/analytics/admin_analytics_page.dart';
import 'features/dashboard/presentation/pages/admin/events/admin_events_page.dart';
import 'features/dashboard/presentation/pages/admin/excuses/admin_excuse_letter_management.dart';
import 'features/dashboard/presentation/pages/admin/dashboard/admin_home_page.dart';
import 'features/dashboard/presentation/pages/admin/logs/admin_logs_page.dart';
import 'features/dashboard/presentation/pages/admin/dashboard/admin_maintainance.dart';
import 'features/dashboard/presentation/pages/admin/accounts/admin_management.dart';
import 'features/dashboard/presentation/pages/admin/students/admin_students_page.dart';
import 'features/dashboard/presentation/pages/admin/events/create_event_page.dart';
import 'features/dashboard/presentation/pages/student/offline/offline_attendance.dart';
import 'features/dashboard/presentation/pages/student/dashboard/student_dashboard_page.dart';
import 'features/dashboard/presentation/pages/student/excuses/student_excuse_letter_management.dart';
// ignore: lines_longer_than_80_chars
import 'features/face_recognition/data/services/student_face_embedding_store.dart';
import 'features/registration/presentation/pages/register_page.dart';

Future<void> main() async {
  WidgetsFlutterBinding.ensureInitialized();
  // Capture a return link early, including when Android recreates the app.
  try {
    await AtlasPasswordResetReturnService.instance.initialize();
  } catch (_) {
    // Link feedback must never prevent normal sign-in or registration.
  }
  // Firebase is initialized while the native ATLAS splash screen is still
  // visible. This prevents a separate Flutter loading page from appearing
  // before the saved-session check.
  await Firebase.initializeApp();
  FirebaseFirestore.instance.settings = const Settings(
    persistenceEnabled: true,
  );
  // Restore numeric settings locally; do not wait for a network connection.
  await Future.wait([AtlasFacePolicy.instance.start(), AtlasGpsPolicy.start()]);
  // Apply the system-bar appearance before the first Flutter frame.
  unawaited(SystemChrome.setEnabledSystemUIMode(SystemUiMode.edgeToEdge));
  SystemChrome.setSystemUIOverlayStyle(
    const SystemUiOverlayStyle(
      statusBarColor: Colors.transparent,
      statusBarIconBrightness: Brightness.dark,
      statusBarBrightness: Brightness.light,
      systemStatusBarContrastEnforced: false,
      systemNavigationBarColor: Colors.white,
      systemNavigationBarIconBrightness: Brightness.dark,
      systemNavigationBarDividerColor: Colors.transparent,
      systemNavigationBarContrastEnforced: false,
    ),
  );
  runApp(const ProviderScope(child: AtlasApp()));
}

class AtlasApp extends StatelessWidget {
  const AtlasApp({super.key});
  @override
  Widget build(BuildContext context) {
    return MaterialApp(
      title: 'ATLAS',
      debugShowCheckedModeBanner: false,
      theme: AtlasTheme.light(),
      home: const _AtlasSessionGate(),
      routes: {
        '/login': (_) => const StudentLoginPage(),
        '/admin-login': (_) => const AdminLoginPage(),
        '/register': (_) => const RegisterPage(),
        '/student-dashboard': (_) => const StudentDashboardPage(),
        '/student-events': (_) => const StudentDashboardPage(initialIndex: 1),
        '/student-attendance': (_) =>
            const StudentDashboardPage(initialIndex: 2),
        '/student-account': (_) => const StudentDashboardPage(initialIndex: 3),
        '/student-excuse-letters': (_) =>
            const StudentExcuseLetterManagementPage(),
        '/admin-dashboard': (_) => const AdminHomePage(),
        '/admin-events': (_) => const AdminEventsPage(),
        '/admin-create-event': (_) => const CreateEventPage(),
        '/admin-students': (_) => const AdminStudentsPage(),
        '/admin-add-students': (_) => const AddStudentsPage(),
        '/admin-analytics': (_) => const AdminAnalyticsPage(),
        '/admin-excuse-letters': (_) => const AdminExcuseLetterManagementPage(),
        '/admin-face-requests': (_) => const AdminFaceChangeRequestsPage(),
        '/admin-maintenance': (_) => const AdminMaintenancePage(),
        '/admin-logs': (_) => const AdminLogsPage(),
        '/admin-management': (_) => const AdminManagementPage(),
        '/admin-account': (_) => const AdminAccountPage(),
        '/offline-attendance': (_) => const OfflineAttendancePage(),
      },
    );
  }
}

class _AtlasSessionGate extends StatefulWidget {
  const _AtlasSessionGate();
  @override
  State<_AtlasSessionGate> createState() => _AtlasSessionGateState();
}

class _AtlasSessionGateState extends State<_AtlasSessionGate>
    with WidgetsBindingObserver {
  late Future<_StartupDestination> _sessionCheck;
  String? _cachedStudentUid;
  String _recoveryLoginRoute = '/login';
  bool _backgroundValidationRunning = false;
  DateTime? _lastValidationAttempt;
  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    _sessionCheck = _requestLocationThenRestore();
  }

  Future<_StartupDestination> _requestLocationThenRestore() async {
    await WidgetsBinding.instance.endOfFrame;
    if (!mounted) {
      return _StartupDestination.studentLogin;
    }
    try {
      if (await Geolocator.checkPermission() == LocationPermission.denied) {
        await Geolocator.requestPermission();
      }
    } catch (_) {
      // Denied location access must not block login or registration.
    }
    return _restoreSavedSession();
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    super.dispose();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.resumed &&
        _cachedStudentUid != null &&
        FirebaseAuth.instance.currentUser?.uid == _cachedStudentUid) {
      unawaited(_refreshStudentSession(_cachedStudentUid!));
    }
  }

  Future<bool> _canRestoreCachedStudent(User user) async {
    final atlasAttempt = AtlasOperation.current;

    if (!user.emailVerified ||
        FirebaseAuth.instance.currentUser?.uid != user.uid) {
      return false;
    }
    try {
      final db = FirebaseFirestore.instance;
      const cache = GetOptions(source: Source.cache);
      final profiles = await AtlasOperation.wait(
        Future.wait([
          db.collection('users').doc(user.uid).get(cache),
          (await AtlasStudentRecords.reference(db, user.uid)).get(cache),
        ]),
        atlasAttempt,
      );
      atlasAttempt?.check();
      final account = profiles[0].data();
      final student = profiles[1].data();
      final studentId = account?['accountId']?.toString().trim().toUpperCase();
      if (account == null ||
          student == null ||
          account['role'] != 'student' ||
          account['isActive'] != true ||
          account['emailVerified'] != true ||
          student['accountStatus'] != 'active' ||
          studentId == null ||
          !RegExp(r'^\d{2}-\d{5}$').hasMatch(studentId) ||
          student['studentId'] != studentId ||
          (account['uid'] != null && account['uid'] != user.uid) ||
          (student['uid'] != null && student['uid'] != user.uid)) {
        return false;
      }
      final mapping = await AtlasOperation.wait(
        db.collection('student_ids').doc(studentId).get(cache),
        atlasAttempt,
      );
      atlasAttempt?.check();
      // A face is required for attendance, not for restoring an account session.
      return FirebaseAuth.instance.currentUser?.uid == user.uid &&
          mapping.data()?['uid'] == user.uid;
    } catch (_) {
      return false;
    }
  }

  Future<void> _refreshStudentSession(String uid) async {
    return AtlasOperation.run(() async {
      final atlasAttempt = AtlasOperation.current;

      if (!mounted ||
          _backgroundValidationRunning ||
          FirebaseAuth.instance.currentUser?.uid != uid) {
        return;
      }
      final now = DateTime.now();
      if (_lastValidationAttempt != null &&
          now.difference(_lastValidationAttempt!) <
              const Duration(minutes: 1)) {
        return;
      }
      _lastValidationAttempt = now;
      _backgroundValidationRunning = true;
      try {
        final destination = await _restoreSavedSession(
          allowCachedStudent: false,
        );
        atlasAttempt?.check();
        if (!mounted) {
          return;
        }
        final currentUid = FirebaseAuth.instance.currentUser?.uid;
        if (currentUid != null && currentUid != uid) {
          return;
        }
        if (destination != _StartupDestination.studentDashboard) {
          _cachedStudentUid = null;
          setState(() => _sessionCheck = Future.value(destination));
        }
      } catch (_) {
        // Network failure keeps the existing saved Auth session and face cache.
        // Firestore still enforces current permissions on every server operation.
      } finally {
        _backgroundValidationRunning = false;
      }
    });
  }

  Future<_StartupDestination> _restoreSavedSession({
    bool allowCachedStudent = true,
  }) async {
    final atlasAttempt = AtlasOperation.current;

    final recoveryReceipt = await AtlasPasswordResetReturnService.instance
        .read();
    if (recoveryReceipt != null && recoveryReceipt.returnedAt != null) {
      _recoveryLoginRoute = recoveryReceipt.loginRoute;
      return _StartupDestination.passwordRecovery;
    }
    final user = FirebaseAuth.instance.currentUser;
    final pending = await AtlasPendingRegistrationStore.instance.read();
    atlasAttempt?.check();
    if (pending != null && (user == null || user.uid == pending.uid)) {
      return _StartupDestination.studentRegistration;
    }
    if (user == null) {
      return _StartupDestination.studentLogin;
    }
    if (allowCachedStudent && await _canRestoreCachedStudent(user)) {
      _cachedStudentUid = user.uid;
      // Show the cached student dashboard immediately, even with Wi-Fi off.
      // Revalidate on the server without blocking offline access.
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted) {
          unawaited(_refreshStudentSession(user.uid));
        }
      });
      return _StartupDestination.studentDashboard;
    }
    final startedAt = DateTime.now();
    try {
      // A verified email change may have completed outside the app.
      await AtlasOperation.wait(
        user.reload().timeout(const Duration(seconds: 20)),
        atlasAttempt,
      );
      atlasAttempt?.check();
      final refreshedUser = FirebaseAuth.instance.currentUser;
      if (refreshedUser == null || refreshedUser.uid != user.uid) {
        await _clearInvalidSession(expectedUid: user.uid);
        atlasAttempt?.check();
        return _StartupDestination.studentLogin;
      }
      await AtlasAccountEmailService.synchronize(
        auth: FirebaseAuth.instance,
        firestore: FirebaseFirestore.instance,
      );
      atlasAttempt?.check();
      // Resolve the saved role before applying student email verification.
      // Admin email/password sessions retain their existing verification policy.
      final userSnapshot = await AtlasOperation.wait(
        FirebaseFirestore.instance
            .collection('users')
            .doc(user.uid)
            .get(const GetOptions(source: Source.server))
            .timeout(const Duration(seconds: 20)),
        atlasAttempt,
      );
      atlasAttempt?.check();
      if (!userSnapshot.exists) {
        await _clearInvalidSession(expectedUid: user.uid);
        atlasAttempt?.check();
        return _StartupDestination.studentLogin;
      }
      final userData = userSnapshot.data() ?? <String, dynamic>{};
      final role = userData['role']?.toString().trim();
      final isActive = userData['isActive'] == true;
      if (!isActive) {
        await _clearInvalidSession(expectedUid: user.uid);
        atlasAttempt?.check();
        return _StartupDestination.studentLogin;
      }
      if (role == 'admin' || role == 'superAdmin') {
        final adminId =
            userData['accountId']?.toString().trim().toUpperCase() ?? '';
        if (!RegExp(r'^[A-Z0-9-]{3,30}$').hasMatch(adminId)) {
          await _clearInvalidSession(expectedUid: user.uid);
          atlasAttempt?.check();
          return _StartupDestination.studentLogin;
        }
        final db = FirebaseFirestore.instance;
        final snapshots = await AtlasOperation.wait(
          Future.wait([
            db
                .collection('admins')
                .doc(user.uid)
                .get(const GetOptions(source: Source.server)),
            db
                .collection('admin_ids')
                .doc(adminId)
                .get(const GetOptions(source: Source.server)),
          ]).timeout(const Duration(seconds: 20)),
          atlasAttempt,
        );
        atlasAttempt?.check();
        final admin = snapshots[0].data();
        final mapping = snapshots[1].data();
        if (admin == null ||
            mapping == null ||
            admin['isActive'] != true ||
            admin['role'] != role ||
            admin['adminId']?.toString().trim().toUpperCase() != adminId ||
            mapping['uid'] != user.uid ||
            (admin['uid'] != null && admin['uid'] != user.uid)) {
          await _clearInvalidSession(expectedUid: user.uid);
          atlasAttempt?.check();
          return _StartupDestination.studentLogin;
        }
        await _completeMinimumLoggingTime(startedAt);
        atlasAttempt?.check();
        return _StartupDestination.adminDashboard;
      }
      if (role != 'student') {
        await _clearInvalidSession(expectedUid: user.uid);
        atlasAttempt?.check();
        return _StartupDestination.studentLogin;
      }
      if (!refreshedUser.emailVerified) {
        await _clearInvalidSession(expectedUid: user.uid);
        atlasAttempt?.check();
        return _StartupDestination.studentLogin;
      }
      final studentId = userData['accountId']?.toString().trim().toUpperCase();
      if (studentId == null || studentId.isEmpty) {
        await _clearInvalidSession(expectedUid: user.uid);
        atlasAttempt?.check();
        return _StartupDestination.studentLogin;
      }
      final db = FirebaseFirestore.instance;
      final identity = await AtlasOperation.wait(
        Future.wait([
          (await AtlasStudentRecords.reference(
            db,
            user.uid,
          )).get(const GetOptions(source: Source.server)),
          db
              .collection('student_ids')
              .doc(studentId)
              .get(const GetOptions(source: Source.server)),
        ]).timeout(const Duration(seconds: 20)),
        atlasAttempt,
      );
      atlasAttempt?.check();
      final student = identity[0].data();
      if (student == null ||
          student['accountStatus'] != 'active' ||
          student['studentId'] != studentId ||
          identity[1].data()?['uid'] != user.uid ||
          (student['uid'] != null && student['uid'] != user.uid)) {
        await _clearInvalidSession(expectedUid: user.uid);
        atlasAttempt?.check();
        return _StartupDestination.studentLogin;
      }
      await _cacheStudentFaceEmbedding(
        user: refreshedUser,
        studentId: studentId,
      );
      atlasAttempt?.check();
      await _completeMinimumLoggingTime(startedAt);
      atlasAttempt?.check();
      return _StartupDestination.studentDashboard;
    } on TimeoutException catch (error, stackTrace) {
      debugPrint('Saved session timed out: $error');
      debugPrintStack(stackTrace: stackTrace);
      // A timeout does not revoke the saved Authentication session.
      if (await _canRestoreCachedStudent(user)) {
        return _StartupDestination.studentDashboard;
      }
      rethrow;
    } on FirebaseException catch (error, stackTrace) {
      debugPrint('Saved session Firebase error: ${error.code}');
      debugPrintStack(stackTrace: stackTrace);
      if (const {
        'network-request-failed',
        'unavailable',
        'deadline-exceeded',
        'aborted',
      }.contains(error.code)) {
        if (await _canRestoreCachedStudent(user)) {
          return _StartupDestination.studentDashboard;
        }
        rethrow;
      }
      await _clearInvalidSession(expectedUid: user.uid);
      atlasAttempt?.check();
      return _StartupDestination.studentLogin;
    } catch (error, stackTrace) {
      debugPrint('Saved session restoration error: $error');
      debugPrintStack(stackTrace: stackTrace);
      await _clearInvalidSession(expectedUid: user.uid);
      atlasAttempt?.check();
      return _StartupDestination.studentLogin;
    }
  }

  Future<void> _completeMinimumLoggingTime(DateTime startedAt) async {
    return AtlasOperation.run(() async {
      final atlasAttempt = AtlasOperation.current;

      const minimumDuration = Duration(milliseconds: 900);
      final elapsed = DateTime.now().difference(startedAt);
      if (elapsed < minimumDuration) {
        await Future<void>.delayed(minimumDuration - elapsed);
        atlasAttempt?.check();
      }
    });
  }

  Future<void> _clearInvalidSession({required String expectedUid}) async {
    return AtlasOperation.run(() async {
      final atlasAttempt = AtlasOperation.current;

      final user = FirebaseAuth.instance.currentUser;
      if (user == null || user.uid != expectedUid) {
        return;
      }
      await StudentFaceEmbeddingStore.instance.clearForUid(user.uid);
      atlasAttempt?.check();
      if (FirebaseAuth.instance.currentUser?.uid == expectedUid) {
        await FirebaseAuth.instance.signOut();
        atlasAttempt?.check();
      }
    });
  }

  Future<void> _cacheStudentFaceEmbedding({
    required User user,
    required String studentId,
  }) async {
    return AtlasOperation.run(() async {
      final atlasAttempt = AtlasOperation.current;

      final privateSnapshot = await AtlasOperation.wait(
        FirebaseFirestore.instance
            .collection('student_private')
            .doc(user.uid)
            .get(const GetOptions(source: Source.server))
            .timeout(const Duration(seconds: 20)),
        atlasAttempt,
      );
      atlasAttempt?.check();
      if (!privateSnapshot.exists) {
        throw StateError('The facial enrollment record was not found.');
      }
      final privateData = privateSnapshot.data() ?? <String, dynamic>{};
      if (!privateData.containsKey('faceEmbedding')) {
        await StudentFaceEmbeddingStore.instance.clearForUid(user.uid);
        atlasAttempt?.check();
        return;
      }
      final rawEmbedding = privateData['faceEmbedding'];
      if (rawEmbedding is! List) {
        throw StateError('The facial embedding is invalid.');
      }
      final embedding = <double>[];
      for (final value in rawEmbedding) {
        if (value is! num || !value.toDouble().isFinite) {
          throw StateError('The facial embedding contains an invalid value.');
        }
        atlasAttempt?.check();
        embedding.add(value.toDouble());
      }
      if (!AtlasFaceModel.readable(
        embedding,
        privateData['embeddingModel']?.toString() ?? 'mobilefacenet',
        privateData['embeddingModelVersion']?.toString() ?? '1.0',
      )) {
        throw StateError('The facial profile needs administrator review.');
      }
      await StudentFaceEmbeddingStore.instance.save(
        uid: user.uid,
        studentId: studentId,
        embedding: embedding,
        modelName: privateData['embeddingModel']?.toString() ?? 'mobilefacenet',
        modelVersion: privateData['embeddingModelVersion']?.toString() ?? '1.0',
      );
      atlasAttempt?.check();
    });
  }

  @override
  Widget build(BuildContext context) {
    final hasSavedSession = FirebaseAuth.instance.currentUser != null;
    return FutureBuilder<_StartupDestination>(
      future: _sessionCheck,
      builder: (context, snapshot) {
        if (snapshot.connectionState != ConnectionState.done) {
          return _AtlasStartupLoadingPage(isLoggingIn: hasSavedSession);
        }
        if (snapshot.hasError) {
          return _AtlasStartupErrorPage(
            onRetry: () {
              setState(() {
                _sessionCheck = _restoreSavedSession();
              });
            },
          );
        }
        return switch (snapshot.data ?? _StartupDestination.studentLogin) {
          _StartupDestination.passwordRecovery => ForgotPasswordPage(
            loginRoute: _recoveryLoginRoute,
          ),
          _StartupDestination.studentRegistration => const RegisterPage(),
          _StartupDestination.studentLogin => const StudentLoginPage(),
          _StartupDestination.studentDashboard => const StudentDashboardPage(),
          _StartupDestination.adminDashboard => const AdminHomePage(),
        };
      },
    );
  }
}

enum _StartupDestination {
  passwordRecovery,
  studentRegistration,
  studentLogin,
  studentDashboard,
  adminDashboard,
}

class _AtlasStartupLoadingPage extends StatelessWidget {
  const _AtlasStartupLoadingPage({required this.isLoggingIn});
  final bool isLoggingIn;
  static const Color _atlasBlue = AtlasColors.primary;
  @override
  Widget build(BuildContext context) {
    return AnnotatedRegion<SystemUiOverlayStyle>(
      value: const SystemUiOverlayStyle(
        statusBarColor: Colors.white,
        statusBarIconBrightness: Brightness.dark,
        statusBarBrightness: Brightness.light,
        systemStatusBarContrastEnforced: false,
        systemNavigationBarColor: Colors.white,
        systemNavigationBarIconBrightness: Brightness.dark,
        systemNavigationBarDividerColor: Colors.transparent,
        systemNavigationBarContrastEnforced: false,
      ),
      child: Scaffold(
        backgroundColor: Colors.white,
        body: SafeArea(
          child: Center(
            child: Padding(
              padding: const EdgeInsets.symmetric(horizontal: 30),
              child: Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  SizedBox(
                    width: 92,
                    height: 92,
                    child: Stack(
                      alignment: Alignment.center,
                      children: [
                        const SizedBox(
                          width: 92,
                          height: 92,
                          child: CircularProgressIndicator(
                            color: _atlasBlue,
                            backgroundColor: AtlasColors.primaryFill,
                            strokeWidth: 4,
                          ),
                        ),
                        Container(
                          width: 68,
                          height: 68,
                          alignment: Alignment.center,
                          decoration: BoxDecoration(
                            color: AtlasColors.primaryFill,
                            borderRadius: BorderRadius.circular(20),
                          ),
                          clipBehavior: Clip.antiAlias,
                          child: Image.asset(
                            'assets/icons/atlas_logo.png',
                            width: 68,
                            height: 68,
                            fit: BoxFit.cover,
                            errorBuilder: (context, error, stackTrace) {
                              return const AtlasIcon(
                                AtlasIcons.hub_outlined,
                                color: _atlasBlue,
                                size: 34,
                              );
                            },
                          ),
                        ),
                      ],
                    ),
                  ),
                  const SizedBox(height: 26),
                  Text(
                    isLoggingIn ? 'LOGGING YOU IN' : 'LOADING',
                    textAlign: TextAlign.center,
                    style: AtlasText.outfit(
                      color: _atlasBlue,
                      fontSize: 17,
                      fontWeight: FontWeight.w800,
                      letterSpacing: 0.9,
                    ),
                  ),
                  const SizedBox(height: 8),
                  Text(
                    isLoggingIn
                        ? 'Please wait while ATLAS opens your dashboard.'
                        : 'Please wait while ATLAS prepares the application.',
                    textAlign: TextAlign.center,
                    style: AtlasText.poppins(
                      color: AtlasColors.muted,
                      fontSize: 12,
                      fontWeight: FontWeight.w400,
                      height: 1.5,
                    ),
                  ),
                  const SizedBox(height: 20),
                  const _StartupLoadingDots(),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }
}

class _StartupLoadingDots extends StatefulWidget {
  const _StartupLoadingDots();
  @override
  State<_StartupLoadingDots> createState() => _StartupLoadingDotsState();
}

class _StartupLoadingDotsState extends State<_StartupLoadingDots>
    with SingleTickerProviderStateMixin {
  static const Color _atlasBlue = AtlasColors.primary;
  late final AnimationController _controller;
  @override
  void initState() {
    super.initState();
    _controller = AnimationController(
      vsync: this,
      duration: const Duration(milliseconds: 1050),
    )..repeat();
  }

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return AnimatedBuilder(
      animation: _controller,
      builder: (context, child) {
        return Row(
          mainAxisSize: MainAxisSize.min,
          children: List<Widget>.generate(3, (index) {
            final shiftedValue = (_controller.value - (index * 0.18)) % 1.0;
            final waveValue =
                (MathHelper.sin(shiftedValue * MathHelper.twoPi) + 1) / 2;
            return Padding(
              padding: const EdgeInsets.symmetric(horizontal: 3),
              child: Transform.translate(
                offset: Offset(0, -3 * waveValue),
                child: Opacity(
                  opacity: 0.35 + (waveValue * 0.65),
                  child: Container(
                    width: 7,
                    height: 7,
                    decoration: const BoxDecoration(
                      color: _atlasBlue,
                      shape: BoxShape.circle,
                    ),
                  ),
                ),
              ),
            );
          }),
        );
      },
    );
  }
}

/*
 * Small local sine helper so the startup page does not require another
 * application package.
 */
abstract final class MathHelper {
  static const double twoPi = 6.283185307179586;
  static double sin(double value) {
    /*
     * This delegates to Flutter's built-in transformation through a compact
     * approximation that is sufficient for the decorative loading dots.
     */
    value %= twoPi;
    if (value > 3.141592653589793) {
      value -= twoPi;
    }
    final squared = value * value;
    return value *
        (1 -
            (squared / 6) +
            ((squared * squared) / 120) -
            ((squared * squared * squared) / 5040));
  }
}

class _AtlasStartupErrorPage extends StatelessWidget {
  const _AtlasStartupErrorPage({required this.onRetry});
  final VoidCallback onRetry;
  static const Color _atlasBlue = AtlasColors.primary;
  @override
  Widget build(BuildContext context) {
    return AnnotatedRegion<SystemUiOverlayStyle>(
      value: const SystemUiOverlayStyle(
        statusBarColor: Colors.white,
        statusBarIconBrightness: Brightness.dark,
        statusBarBrightness: Brightness.light,
        systemNavigationBarColor: Colors.white,
        systemNavigationBarIconBrightness: Brightness.dark,
        systemNavigationBarDividerColor: Colors.transparent,
      ),
      child: Scaffold(
        backgroundColor: Colors.white,
        body: SafeArea(
          child: Center(
            child: Padding(
              padding: const EdgeInsets.all(28),
              child: Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Container(
                    width: 76,
                    height: 76,
                    alignment: Alignment.center,
                    decoration: BoxDecoration(
                      color: AtlasColors.redFill,
                      borderRadius: BorderRadius.circular(20),
                    ),
                    child: const AtlasIcon(
                      AtlasIcons.cloud_off_rounded,
                      color: AtlasColors.red,
                      size: 37,
                    ),
                  ),
                  const SizedBox(height: 22),
                  Text(
                    'ATLAS COULD NOT START',
                    textAlign: TextAlign.center,
                    style: AtlasText.outfit(
                      color: _atlasBlue,
                      fontSize: 17,
                      fontWeight: FontWeight.w800,
                      letterSpacing: 0.7,
                    ),
                  ),
                  const SizedBox(height: 8),
                  Text(
                    'Check your internet connection and try again.',
                    textAlign: TextAlign.center,
                    style: AtlasText.poppins(
                      color: AtlasColors.muted,
                      fontSize: 12,
                      height: 1.5,
                    ),
                  ),
                  const SizedBox(height: 24),
                  SizedBox(
                    width: 190,
                    height: 48,
                    child: AtlasActionShell(
                      child: FilledButton.icon(
                        onPressed: onRetry,
                        style: FilledButton.styleFrom(
                          backgroundColor: _atlasBlue,
                          foregroundColor: Colors.white,
                          shape: RoundedRectangleBorder(
                            borderRadius: BorderRadius.circular(12),
                          ),
                        ),
                        icon: const AtlasIcon(
                          AtlasIcons.refresh_rounded,
                          size: 20,
                        ),
                        label: Text(
                          'TRY AGAIN',
                          style: AtlasText.outfit(
                            fontSize: 13,
                            fontWeight: FontWeight.w700,
                            letterSpacing: 0.5,
                          ),
                        ),
                      ),
                    ),
                  ),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }
}
