import '../../../../core/services/atlas_face_model.dart';
import '../../../../core/services/atlas_student_records.dart';
import '../../../../core/services/atlas_operation.dart';
import '../../../../core/services/atlas_account_email_service.dart';
import '../../../../core/theme/atlas_design.dart';

import 'dart:async';

import 'dart:math' as math;

import 'package:cloud_firestore/cloud_firestore.dart';

import 'student_email_verification_page.dart';

import 'package:firebase_auth/firebase_auth.dart';

import 'package:flutter/material.dart';

import 'package:flutter/services.dart';

import 'package:atlas/features/face_recognition/data/services/student_face_embedding_store.dart';

import 'forgot_password.dart';

class StudentLoginPage extends StatefulWidget {
  const StudentLoginPage({super.key});

  @override
  State<StudentLoginPage> createState() => _StudentLoginPageState();
}

class _StudentLoginPageState extends State<StudentLoginPage>
    with SingleTickerProviderStateMixin, WidgetsBindingObserver {
  static const Color _atlasBlue = AtlasColors.primary;

  static const Color _accent = AtlasColors.text;

  static const Color _lightBlue = AtlasColors.lightBlue;

  static const Color _background = AtlasColors.background;

  final _emailController = TextEditingController();

  final _passwordController = TextEditingController();

  final _emailFocusNode = FocusNode();

  final _passwordFocusNode = FocusNode();

  bool _obscurePassword = true;

  bool _isLoading = false;

  String? _validationMessage;

  late final AnimationController _animationController;

  late final Animation<double> _fadeAnimation;

  late final Animation<Offset> _slideAnimation;

  @override
  void initState() {
    super.initState();

    WidgetsBinding.instance.addObserver(this);

    _emailFocusNode.addListener(_onFocusChanged);

    _passwordFocusNode.addListener(_onFocusChanged);

    _animationController = AnimationController(
      vsync: this,

      duration: const Duration(milliseconds: 650),
    );

    _fadeAnimation = CurvedAnimation(
      parent: _animationController,

      curve: Curves.easeOut,
    );

    _slideAnimation =
        Tween<Offset>(begin: const Offset(0, 0.06), end: Offset.zero).animate(
          CurvedAnimation(
            parent: _animationController,

            curve: Curves.easeOutCubic,
          ),
        );

    _animationController.forward();

    _hidePhoneNavigationBar();

    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) {
        _hidePhoneNavigationBar();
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
        throw const _StudentLoginException(
          'Your facial enrollment record could not be found.',
        );
      }

      final privateData = privateSnapshot.data() ?? <String, dynamic>{};

      if (!privateData.containsKey('faceEmbedding')) {
        await StudentFaceEmbeddingStore.instance.clearForUid(user.uid);
        atlasAttempt?.check();
        return;
      }
      final rawEmbedding = privateData['faceEmbedding'];

      if (rawEmbedding is! List) {
        throw const _StudentLoginException(
          'Your facial enrollment data is invalid. Please contact an administrator.',
        );
      }

      final embedding = <double>[];

      for (final value in rawEmbedding) {
        if (value is! num || !value.toDouble().isFinite) {
          throw const _StudentLoginException(
            'Your facial enrollment data is invalid. Please contact an administrator.',
          );
        }

        atlasAttempt?.check();
        embedding.add(value.toDouble());
      }

      if (!AtlasFaceModel.readable(
        embedding,
        privateData['embeddingModel']?.toString() ?? 'mobilefacenet',
        privateData['embeddingModelVersion']?.toString() ?? '1.0',
      )) {
        throw const _StudentLoginException(
          'Your facial enrollment has an unsupported embedding size.',
        );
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

  Future<void> _hidePhoneNavigationBar() async {
    return AtlasOperation.run(() async {
      final atlasAttempt = AtlasOperation.current;

      await SystemChrome.setEnabledSystemUIMode(SystemUiMode.edgeToEdge);
      atlasAttempt?.check();
    });
  }

  void _restoreSystemBars() {
    // Android temporarily shows the navigation bar when the keyboard opens.

    // It can be hidden again after the keyboard has closed.

    Future<void>.delayed(const Duration(milliseconds: 1100), () {
      if (mounted) {
        _hidePhoneNavigationBar();
      }
    });
  }

  @override
  void didChangeMetrics() {
    super.didChangeMetrics();

    // Called when the keyboard opens or closes.

    _restoreSystemBars();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    super.didChangeAppLifecycleState(state);

    if (state == AppLifecycleState.resumed) {
      _hidePhoneNavigationBar();
    }
  }

  void _onFocusChanged() {
    if (mounted) {
      setState(() {});
    }
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);

    _emailController.dispose();

    _passwordController.dispose();

    _emailFocusNode
      ..removeListener(_onFocusChanged)
      ..dispose();

    _passwordFocusNode
      ..removeListener(_onFocusChanged)
      ..dispose();

    _animationController.dispose();

    // Restore the phone navigation controls after leaving this page.

    SystemChrome.setEnabledSystemUIMode(SystemUiMode.edgeToEdge);

    super.dispose();
  }

  Future<void> _login() async {
    return AtlasOperation.run(() async {
      final atlasAttempt = AtlasOperation.current;

      if (_isLoading) {
        return;
      }

      FocusManager.instance.primaryFocus?.unfocus();

      _restoreSystemBars();

      final email = _emailController.text.trim().toLowerCase();
      final password = _passwordController.text;
      if (!RegExp(r'^[^@\s]+@[^@\s]+\.[^@\s]+$').hasMatch(email)) {
        _showError('Enter a valid email address.');
        return;
      }

      if (password.isEmpty) {
        _showError('Please enter your password.');

        return;
      }

      setState(() {
        _isLoading = true;

        _validationMessage = null;
      });

      try {
        // Direct Firebase Auth: no callable or Cloud Run service is involved.
        final credential = await AtlasOperation.wait(
          FirebaseAuth.instance.signInWithEmailAndPassword(
            email: email,
            password: password,
          ),
          atlasAttempt,
        );
        atlasAttempt?.check();
        var user = credential.user;
        if (user == null) {
          throw const _StudentLoginException(
            'The account could not be authenticated.',
          );
        }
        final userSnapshot = await AtlasOperation.wait(
          FirebaseFirestore.instance
              .collection('users')
              .doc(user.uid)
              .get(const GetOptions(source: Source.server))
              .timeout(const Duration(seconds: 30)),
          atlasAttempt,
        );
        atlasAttempt?.check();

        if (!userSnapshot.exists) {
          throw const _StudentLoginException(
            'Registration is not complete. Return to Register with the same email and password.',
          );
        }

        final userData = userSnapshot.data() ?? <String, dynamic>{};

        if (userData['role'] == 'admin' || userData['role'] == 'superAdmin') {
          throw const _StudentLoginException(
            'Use Admin Login for this account.',
          );
        }

        if (userData['role'] != 'student' || userData['isActive'] != true) {
          throw const _StudentLoginException(
            'This account is not an active student account.',
          );
        }

        if (!user.emailVerified) {
          if (!mounted) {
            await FirebaseAuth.instance.signOut();
            atlasAttempt?.check();
            return;
          }
          final verified = await Navigator.of(context).push<bool>(
            MaterialPageRoute<bool>(
              builder: (_) => StudentEmailVerificationPage(
                email: email,
                password: password,
                createAccount: false,
              ),
            ),
          );
          atlasAttempt?.check();
          if (verified != true) {
            throw const _StudentLoginException(
              'Verify your email before logging in. If registration is incomplete, return to Register.',
            );
          }
          user = FirebaseAuth.instance.currentUser;
        }
        if (user == null ||
            !user.emailVerified ||
            user.email?.trim().toLowerCase() != email) {
          throw const _StudentLoginException('Email verification is required.');
        }
        await AtlasOperation.wait(user.getIdToken(true), atlasAttempt);
        atlasAttempt?.check();

        final accountId =
            userData['accountId']?.toString().trim().toUpperCase() ?? '';

        if (accountId.isEmpty) {
          throw const _StudentLoginException(
            'Your student profile is incomplete. Return to Register.',
          );
        }
        final storedEmail =
            userData['email']?.toString().trim().toLowerCase() ?? '';
        if (storedEmail != email || userData['emailVerified'] != true) {
          await AtlasAccountEmailService.synchronize(
            auth: FirebaseAuth.instance,
            firestore: FirebaseFirestore.instance,
          );
          atlasAttempt?.check();
        }
        final studentId = accountId;
        // Populate persistent Firestore cache with a SERVER-verified identity.
        // Startup can then restore this same student without a network request.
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
        final mapping = identity[1].data();
        if (student == null ||
            mapping == null ||
            student['studentId'] != studentId ||
            student['accountStatus'] != 'active' ||
            mapping['uid'] != user.uid ||
            (student['uid'] != null && student['uid'] != user.uid)) {
          throw const _StudentLoginException(
            'Your student account needs administrator review.',
          );
        }

        await _cacheStudentFaceEmbedding(user: user, studentId: studentId);
        atlasAttempt?.check();
        final cachedFace = await StudentFaceEmbeddingStore.instance.readForUid(
          user.uid,
        );
        atlasAttempt?.check();
        if (student['faceEnrolled'] == true &&
            (cachedFace == null ||
                cachedFace.uid != user.uid ||
                cachedFace.studentId != studentId)) {
          throw const _StudentLoginException(
            'Your facial profile could not be saved on this phone. Please try again.',
          );
        }
        if (FirebaseAuth.instance.currentUser?.uid != user.uid) {
          throw const _StudentLoginException(
            'Your session changed. Please sign in again.',
          );
        }
        // Firebase Auth persists its own session/refresh credentials on Android.
        // Never copy a password or short-lived ID token into an app preference.

        if (!mounted) {
          return;
        }

        setState(() {
          _isLoading = false;
        });

        Navigator.pushReplacementNamed(context, '/student-dashboard');
      } on FirebaseAuthException catch (error) {
        await FirebaseAuth.instance.signOut();
        atlasAttempt?.check();

        if (!mounted) {
          return;
        }

        switch (error.code) {
          case 'user-not-found':
            _showError('No account was found with this email.');
            break;
          case 'wrong-password':
            _showError('Incorrect password. Please try again.');
            break;
          case 'invalid-credential':
          case 'invalid-login-credentials':
            // Enumeration protection deliberately combines unknown accounts
            // and incorrect passwords. Do not guess which one happened.
            _showError('Incorrect email or password.');
            break;

          case 'user-disabled':
            _showError(
              'This account has been disabled. '
              'Please contact an administrator.',
            );

            break;

          case 'network-request-failed':
            _showError(
              'No internet connection. '
              'Check your connection and try again.',
            );

            break;

          case 'too-many-requests':
            _showError(
              'Too many login attempts. '
              'Please wait and try again.',
            );

            break;

          default:
            _showError(
              error.message ?? 'ATLAS could not authenticate your account.',
            );
        }
      } on FirebaseException catch (error) {
        await FirebaseAuth.instance.signOut();
        atlasAttempt?.check();

        if (!mounted) {
          return;
        }

        if (error.code == 'permission-denied') {
          _showError(
            'ATLAS cannot read your student or '
            'facial enrollment record.',
          );
        } else {
          _showError(
            error.message ?? 'Your student information could not be loaded.',
          );
        }
      } on TimeoutException {
        await FirebaseAuth.instance.signOut();
        atlasAttempt?.check();

        if (mounted) {
          _showError(
            'Login took too long. '
            'Check your connection and try again.',
          );
        }
      } on _StudentLoginException catch (error) {
        await FirebaseAuth.instance.signOut();
        atlasAttempt?.check();

        if (mounted) {
          _showError(error.message);
        }
      } catch (error, stackTrace) {
        debugPrint('Student login error: $error');

        debugPrintStack(stackTrace: stackTrace);

        await FirebaseAuth.instance.signOut();
        atlasAttempt?.check();

        if (mounted) {
          _showError('Unable to complete login. Please try again.');
        }
      }
    });
  }

  void _showError(String message) {
    if (!mounted) {
      return;
    }

    setState(() {
      _validationMessage = message;

      _isLoading = false;
    });
  }

  void _openRegisterPage() {
    FocusManager.instance.primaryFocus?.unfocus();

    Navigator.pushReplacementNamed(context, '/register');
  }

  void _openAdminLogin() {
    FocusManager.instance.primaryFocus?.unfocus();

    Navigator.pushReplacementNamed(context, '/admin-login');
  }

  Future<void> _openForgotPassword() async {
    return AtlasOperation.run(() async {
      final atlasAttempt = AtlasOperation.current;

      FocusManager.instance.primaryFocus?.unfocus();

      await Navigator.of(context).push(
        MaterialPageRoute<void>(builder: (_) => const ForgotPasswordPage()),
      );
      atlasAttempt?.check();

      if (mounted) {
        _hidePhoneNavigationBar();
      }
    });
  }

  @override
  Widget build(BuildContext context) {
    final statusBarHeight = MediaQuery.paddingOf(context).top;

    final bottomSafeArea = MediaQuery.paddingOf(context).bottom;

    return AnnotatedRegion<SystemUiOverlayStyle>(
      value: const SystemUiOverlayStyle(
        statusBarColor: Colors.transparent,

        statusBarIconBrightness: Brightness.light,

        statusBarBrightness: Brightness.dark,

        systemStatusBarContrastEnforced: false,

        systemNavigationBarColor: Colors.transparent,

        systemNavigationBarIconBrightness: Brightness.dark,

        systemNavigationBarDividerColor: Colors.transparent,

        systemNavigationBarContrastEnforced: false,
      ),

      child: Scaffold(
        backgroundColor: _background,

        extendBody: true,

        body: Stack(
          fit: StackFit.expand,

          children: [
            // Bottom-left navy honeycomb decoration.
            const Positioned(
              left: 0,

              bottom: 0,

              width: 310,

              height: 300,

              child: IgnorePointer(
                child: ClipRect(
                  child: CustomPaint(painter: _BottomLeftHoneycombPainter()),
                ),
              ),
            ),

            // Back layer: solid navy header.
            Positioned(
              top: 0,

              left: 0,

              right: 0,

              child: _buildSolidHeader(statusBarHeight),
            ),

            // Middle layer: smooth faded header.
            Positioned(
              top: statusBarHeight + 128,

              left: 0,

              right: 0,

              child: const _FadedHeader(),
            ),

            // Front layer: login container.
            Positioned.fill(
              top: statusBarHeight + 112,

              child: GestureDetector(
                behavior: HitTestBehavior.opaque,

                onTap: () {
                  FocusManager.instance.primaryFocus?.unfocus();

                  _restoreSystemBars();
                },

                child: SingleChildScrollView(
                  physics: const BouncingScrollPhysics(),

                  keyboardDismissBehavior:
                      ScrollViewKeyboardDismissBehavior.onDrag,

                  padding: EdgeInsets.fromLTRB(14, 24, 14, bottomSafeArea + 30),

                  child: Center(
                    child: ConstrainedBox(
                      constraints: const BoxConstraints(maxWidth: 460),

                      child: FadeTransition(
                        opacity: _fadeAnimation,

                        child: SlideTransition(
                          position: _slideAnimation,

                          child: _buildLoginContainer(),
                        ),
                      ),
                    ),
                  ),
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }

  Widget _buildSolidHeader(double statusBarHeight) {
    return Container(
      width: double.infinity,

      height: statusBarHeight + 164,

      color: _atlasBlue,

      child: Stack(
        fit: StackFit.expand,

        children: [
          const Positioned.fill(
            child: IgnorePointer(
              child: ClipRect(
                child: CustomPaint(painter: _HoneycombPatternPainter()),
              ),
            ),
          ),

          Padding(
            padding: EdgeInsets.fromLTRB(22, statusBarHeight + 14, 22, 50),

            child: Row(
              crossAxisAlignment: CrossAxisAlignment.center,

              children: [
                Container(
                  width: 62,

                  height: 62,

                  decoration: BoxDecoration(
                    borderRadius: BorderRadius.circular(16),

                    boxShadow: [AtlasShadows.surface],
                  ),

                  child: ClipRRect(
                    borderRadius: BorderRadius.circular(16),

                    child: Image.asset(
                      'assets/icons/atlas_logo.png',

                      width: 62,

                      height: 62,

                      fit: BoxFit.cover,

                      errorBuilder: (context, error, stackTrace) {
                        return Container(
                          color: Colors.white.withValues(alpha: 0.12),

                          alignment: Alignment.center,

                          child: const AtlasIcon(
                            AtlasIcons.hub_outlined,

                            color: Colors.white,

                            size: 34,
                          ),
                        );
                      },
                    ),
                  ),
                ),

                const SizedBox(width: 16),

                Expanded(
                  child: Column(
                    mainAxisSize: MainAxisSize.min,

                    crossAxisAlignment: CrossAxisAlignment.start,

                    children: [
                      Text(
                        'ATLAS',

                        style: AtlasText.outfit(
                          color: Colors.white,

                          fontSize: 27,

                          fontWeight: FontWeight.w800,

                          letterSpacing: 1.2,

                          height: 1,
                        ),
                      ),

                      const SizedBox(height: 6),

                      Text(
                        'Attendance Tracking, Logging,\n'
                        '& Analytics System',

                        style: AtlasText.poppins(
                          color: AtlasColors.lightFill,

                          fontSize: 9,

                          fontWeight: FontWeight.w500,

                          height: 1.35,
                        ),
                      ),
                    ],
                  ),
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildLoginContainer() {
    return Container(
      width: double.infinity,

      padding: const EdgeInsets.fromLTRB(22, 27, 22, 30),

      decoration: BoxDecoration(
        color: Colors.white,

        borderRadius: BorderRadius.circular(20),

        boxShadow: [AtlasShadows.surface],
      ),

      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,

        children: [
          Text(
            'Welcome!',

            style: AtlasText.outfit(
              fontSize: 28,

              fontWeight: FontWeight.w700,

              letterSpacing: -0.4,

              color: _atlasBlue,
            ),
          ),

          const SizedBox(height: 5),

          Text(
            'Log in to access your account.',

            style: AtlasText.poppins(fontSize: 13.5, color: AtlasColors.muted),
          ),

          if (_validationMessage != null) ...[
            const SizedBox(height: 18),

            _buildErrorMessage(),
          ],

          const SizedBox(height: 28),

          _buildInputField(
            label: 'Email',

            hintText: 'Enter your email',

            icon: AtlasIcons.email_outlined,

            controller: _emailController,

            focusNode: _emailFocusNode,

            textInputAction: TextInputAction.next,

            keyboardType: TextInputType.emailAddress,

            onSubmitted: () {
              _passwordFocusNode.requestFocus();
            },
          ),

          const SizedBox(height: 17),

          _buildInputField(
            label: 'Password',

            hintText: 'Enter your password',

            icon: AtlasIcons.lock_outline_rounded,

            controller: _passwordController,

            focusNode: _passwordFocusNode,

            obscureText: _obscurePassword,

            textInputAction: TextInputAction.done,

            suffixIcon: IconButton(
              tooltip: _obscurePassword ? 'Show password' : 'Hide password',

              onPressed: () {
                setState(() {
                  _obscurePassword = !_obscurePassword;
                });
              },

              icon: AtlasIcon(
                _obscurePassword
                    ? AtlasIcons.visibility_outlined
                    : AtlasIcons.visibility_off_outlined,

                size: 18,

                color: AtlasColors.muted,
              ),
            ),

            onSubmitted: _login,
          ),

          Center(
            child: Padding(
              padding: const EdgeInsets.only(top: 10, bottom: 24),

              child: TextButton(
                onPressed: _isLoading ? null : _openForgotPassword,

                style: TextButton.styleFrom(
                  padding: const EdgeInsets.symmetric(
                    horizontal: 8,

                    vertical: 4,
                  ),
                ),

                child: Text(
                  'Forgot password?',

                  style: AtlasText.poppins(
                    fontSize: 11.5,

                    fontWeight: FontWeight.w600,

                    color: _lightBlue,
                  ),
                ),
              ),
            ),
          ),

          SizedBox(
            width: double.infinity,

            height: 48,

            child: AtlasActionShell(
              child: FilledButton(
                onPressed: _isLoading ? null : _login,

                style: FilledButton.styleFrom(
                  backgroundColor: _atlasBlue,

                  foregroundColor: Colors.white,

                  disabledBackgroundColor: _atlasBlue,

                  disabledForegroundColor: Colors.white,

                  elevation: 0,

                  shadowColor: _atlasBlue.withValues(alpha: 0.20),

                  shape: RoundedRectangleBorder(
                    borderRadius: BorderRadius.circular(12),
                  ),
                ),

                child: AnimatedSwitcher(
                  duration: const Duration(milliseconds: 180),

                  child: _isLoading
                      ? const SizedBox(
                          key: ValueKey('student-login-loading'),

                          width: 20,

                          height: 20,

                          child: CircularProgressIndicator(
                            color: Colors.white,

                            strokeWidth: 2.2,
                          ),
                        )
                      : Text(
                          'LOG IN',

                          key: const ValueKey('student-login-label'),

                          style: AtlasText.outfit(
                            fontSize: 13.5,

                            fontWeight: FontWeight.w700,

                            letterSpacing: 0.7,
                          ),
                        ),
                ),
              ),
            ),
          ),

          const SizedBox(height: 22),

          const Divider(height: 1, thickness: 1, color: AtlasColors.border),

          const SizedBox(height: 18),

          Center(
            child: Wrap(
              alignment: WrapAlignment.center,

              crossAxisAlignment: WrapCrossAlignment.center,

              children: [
                Text(
                  "Don't have an account yet? ",

                  style: AtlasText.poppins(
                    fontSize: 12,

                    color: AtlasColors.muted,
                  ),
                ),

                GestureDetector(
                  onTap: _isLoading ? null : _openRegisterPage,

                  child: Text(
                    'Create here',

                    style: AtlasText.poppins(
                      fontSize: 12,

                      fontWeight: FontWeight.w600,

                      color: _lightBlue,
                    ),
                  ),
                ),
              ],
            ),
          ),

          const SizedBox(height: 18),

          SizedBox(
            width: double.infinity,

            height: 48,

            child: OutlinedButton.icon(
              onPressed: _isLoading ? null : _openAdminLogin,

              style: OutlinedButton.styleFrom(
                foregroundColor: _atlasBlue,

                backgroundColor: Colors.transparent,

                side: const BorderSide(color: _atlasBlue, width: 1),

                shape: RoundedRectangleBorder(
                  borderRadius: BorderRadius.circular(12),
                ),
              ),

              icon: const AtlasIcon(
                AtlasIcons.admin_panel_settings_outlined,
                size: 19,
              ),

              label: Text(
                'ADMIN LOGIN',

                style: AtlasText.outfit(
                  fontSize: 12.5,

                  fontWeight: FontWeight.w700,

                  letterSpacing: 0.6,
                ),
              ),
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildInputField({
    required String label,

    required String hintText,

    required IconData icon,

    required TextEditingController controller,

    required FocusNode focusNode,

    bool obscureText = false,

    Widget? suffixIcon,

    TextInputAction? textInputAction,

    TextInputType? keyboardType,

    VoidCallback? onSubmitted,
  }) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,

      children: [
        Text(
          label.toUpperCase(),

          style: AtlasText.outfit(
            fontSize: 9.5,

            fontWeight: FontWeight.w700,

            letterSpacing: 0.65,

            color: _accent,
          ),
        ),

        const SizedBox(height: 6),

        AnimatedContainer(
          duration: const Duration(milliseconds: 130),

          curve: Curves.easeOut,

          decoration: BoxDecoration(
            borderRadius: BorderRadius.circular(12),

            boxShadow: const <BoxShadow>[],
          ),

          child: AtlasFieldShell(
            child: TextFormField(
              controller: controller,

              focusNode: focusNode,

              obscureText: obscureText,

              textInputAction: textInputAction,

              keyboardType: keyboardType,

              autocorrect: false,

              enableSuggestions: !obscureText,

              onChanged: (_) {
                if (_validationMessage != null) {
                  setState(() {
                    _validationMessage = null;
                  });
                }
              },

              onFieldSubmitted: (_) {
                onSubmitted?.call();
              },

              style: AtlasText.poppins(fontSize: 13.5, color: AtlasColors.text),

              decoration: InputDecoration(
                hintText: hintText,

                hintStyle: AtlasText.poppins(
                  fontSize: 13,

                  color: AtlasColors.muted,
                ),

                prefixIcon: AtlasIcon(icon, size: 19, color: _atlasBlue),

                suffixIcon: suffixIcon,

                filled: true,

                fillColor: Colors.white,

                contentPadding: const EdgeInsets.symmetric(
                  horizontal: 14,

                  vertical: 13,
                ),

                border: OutlineInputBorder(
                  borderRadius: BorderRadius.circular(12),

                  borderSide: const BorderSide(color: AtlasColors.border),
                ),

                enabledBorder: OutlineInputBorder(
                  borderRadius: BorderRadius.circular(12),

                  borderSide: const BorderSide(
                    color: AtlasColors.border,

                    width: 1,
                  ),
                ),

                focusedBorder: OutlineInputBorder(
                  borderRadius: BorderRadius.circular(12),
                  borderSide: const BorderSide(
                    color: AtlasColors.lightBlue,
                    width: 1.6,
                  ),
                ),
              ),
            ),
          ),
        ),
      ],
    );
  }

  Widget _buildErrorMessage() => Semantics(
    liveRegion: true,
    child: Container(
      width: double.infinity,
      padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 12),
      decoration: BoxDecoration(
        color: AtlasColors.redFill,
        borderRadius: BorderRadius.circular(12),
      ),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          const AtlasIcon(
            AtlasIcons.error_outline_rounded,
            color: AtlasColors.redInk,
            size: 18,
          ),
          const SizedBox(width: 10),
          Expanded(
            child: Text(
              _validationMessage ?? 'Unable to sign in.',
              style: AtlasText.poppins(color: AtlasColors.redInk, fontSize: 13),
            ),
          ),
        ],
      ),
    ),
  );
}

class _FadedHeader extends StatelessWidget {
  const _FadedHeader();

  @override
  Widget build(BuildContext context) {
    return Container(
      width: double.infinity,

      height: 180,

      decoration: const BoxDecoration(
        gradient: LinearGradient(
          begin: Alignment.topCenter,

          end: Alignment.bottomCenter,

          colors: [
            AtlasColors.primary,

            AtlasColors.primary,

            AtlasColors.primary,

            AtlasColors.primary,

            AtlasColors.muted,

            AtlasColors.muted,

            AtlasColors.border,

            AtlasColors.background,
          ],

          stops: [0.00, 0.12, 0.27, 0.43, 0.60, 0.75, 0.88, 1.00],
        ),
      ),
    );
  }
}

class _HoneycombPatternPainter extends CustomPainter {
  const _HoneycombPatternPainter();

  @override
  void paint(Canvas canvas, Size size) {
    const hexRadius = 17.0;

    const lineWidth = 1.0;

    final hexWidth = math.sqrt(3) * hexRadius;

    final verticalSpacing = hexRadius * 1.5;

    final bounds = Offset.zero & size;

    canvas.saveLayer(bounds, Paint());

    final patternPaint = Paint()
      ..style = PaintingStyle.stroke
      ..strokeWidth = lineWidth
      ..strokeCap = StrokeCap.round
      ..strokeJoin = StrokeJoin.round
      ..shader = const LinearGradient(
        begin: Alignment.centerLeft,

        end: Alignment.centerRight,

        colors: [
          Color(0x0090CEF8),

          Color(0x0890CEF8),

          Color(0x1590CEF8),

          Color(0x3090CEF8),

          Color(0x5590CEF8),
        ],

        stops: [0.00, 0.18, 0.40, 0.70, 1.00],
      ).createShader(bounds);

    var row = 0;

    for (
      double centerY = -hexRadius;

      centerY <= size.height + hexRadius;

      centerY += verticalSpacing
    ) {
      final horizontalOffset = row.isOdd ? hexWidth / 2 : 0.0;

      for (
        double centerX = -hexWidth;

        centerX <= size.width + hexWidth;

        centerX += hexWidth
      ) {
        canvas.drawPath(
          _createHexagon(
            center: Offset(centerX + horizontalOffset, centerY),

            radius: hexRadius,
          ),

          patternPaint,
        );
      }

      row++;
    }

    final fadePaint = Paint()
      ..blendMode = BlendMode.dstIn
      ..shader = const LinearGradient(
        begin: Alignment.topCenter,

        end: Alignment.bottomCenter,

        colors: [
          Colors.white,

          Colors.white,

          Color(0xF2FFFFFF),

          Color(0xB8FFFFFF),

          Color(0x66FFFFFF),

          Color(0x00FFFFFF),
        ],

        stops: [0.00, 0.30, 0.50, 0.68, 0.84, 1.00],
      ).createShader(bounds);

    canvas.drawRect(bounds, fadePaint);

    canvas.restore();
  }

  Path _createHexagon({required Offset center, required double radius}) {
    final path = Path();

    for (var side = 0; side < 6; side++) {
      final angle = (math.pi / 180) * ((60 * side) - 30);

      final point = Offset(
        center.dx + radius * math.cos(angle),

        center.dy + radius * math.sin(angle),
      );

      if (side == 0) {
        path.moveTo(point.dx, point.dy);
      } else {
        path.lineTo(point.dx, point.dy);
      }
    }

    path.close();

    return path;
  }

  @override
  bool shouldRepaint(covariant _HoneycombPatternPainter oldDelegate) {
    return false;
  }
}

class _BottomLeftHoneycombPainter extends CustomPainter {
  const _BottomLeftHoneycombPainter();

  @override
  void paint(Canvas canvas, Size size) {
    const hexRadius = 18.0;

    const lineWidth = 1.15;

    final hexWidth = math.sqrt(3) * hexRadius;

    final verticalSpacing = hexRadius * 1.5;

    final bounds = Offset.zero & size;

    canvas.saveLayer(bounds, Paint());

    final patternPaint = Paint()
      ..style = PaintingStyle.stroke
      ..strokeWidth = lineWidth
      ..strokeCap = StrokeCap.round
      ..strokeJoin = StrokeJoin.round
      ..color = AtlasColors.primary.withValues(alpha: 0.22);

    var row = 0;

    for (
      double centerY = -hexRadius;

      centerY <= size.height + hexRadius;

      centerY += verticalSpacing
    ) {
      final horizontalOffset = row.isOdd ? hexWidth / 2 : 0.0;

      for (
        double centerX = -hexWidth;

        centerX <= size.width + hexWidth;

        centerX += hexWidth
      ) {
        canvas.drawPath(
          _createBottomHexagon(
            center: Offset(centerX + horizontalOffset, centerY),

            radius: hexRadius,
          ),

          patternPaint,
        );
      }

      row++;
    }

    final horizontalFadePaint = Paint()
      ..blendMode = BlendMode.dstIn
      ..shader = const LinearGradient(
        begin: Alignment.centerLeft,

        end: Alignment.centerRight,

        colors: [
          Colors.white,

          Color(0xF2FFFFFF),

          Color(0xCCFFFFFF),

          Color(0x8CFFFFFF),

          Color(0x3DFFFFFF),

          Color(0x00FFFFFF),
        ],

        stops: [0.00, 0.20, 0.42, 0.64, 0.84, 1.00],
      ).createShader(bounds);

    canvas.drawRect(bounds, horizontalFadePaint);

    final verticalFadePaint = Paint()
      ..blendMode = BlendMode.dstIn
      ..shader = const LinearGradient(
        begin: Alignment.bottomCenter,

        end: Alignment.topCenter,

        colors: [
          Colors.white,

          Color(0xF2FFFFFF),

          Color(0xD1FFFFFF),

          Color(0x8CFFFFFF),

          Color(0x3DFFFFFF),

          Color(0x00FFFFFF),
        ],

        stops: [0.00, 0.20, 0.43, 0.66, 0.85, 1.00],
      ).createShader(bounds);

    canvas.drawRect(bounds, verticalFadePaint);

    canvas.restore();
  }

  Path _createBottomHexagon({required Offset center, required double radius}) {
    final path = Path();

    for (var side = 0; side < 6; side++) {
      final angle = (math.pi / 180) * ((60 * side) - 30);

      final point = Offset(
        center.dx + radius * math.cos(angle),

        center.dy + radius * math.sin(angle),
      );

      if (side == 0) {
        path.moveTo(point.dx, point.dy);
      } else {
        path.lineTo(point.dx, point.dy);
      }
    }

    path.close();

    return path;
  }

  @override
  bool shouldRepaint(covariant _BottomLeftHoneycombPainter oldDelegate) {
    return false;
  }
}

class _StudentLoginException implements Exception {
  const _StudentLoginException(this.message);

  final String message;
}
