import '../../../../core/services/atlas_operation.dart';
import '../../../../core/services/atlas_account_email_service.dart';
import '../../../../core/theme/atlas_design.dart';

import 'dart:async';
import 'dart:math' as math;

import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:cloud_functions/cloud_functions.dart';
import 'package:firebase_auth/firebase_auth.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import 'forgot_password.dart';

class AdminLoginPage extends StatefulWidget {
  const AdminLoginPage({super.key});
  @override
  State<AdminLoginPage> createState() => _AdminLoginPageState();
}

class _AdminLoginPageState extends State<AdminLoginPage>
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
  bool _showEntryMessage = true;
  String? _validationMessage;
  Timer? _entryMessageTimer;
  Timer? _navigationRestoreTimer;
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
    // Follow the phone system navigation settings.
    _hidePhoneNavigationBar();
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) {
        _hidePhoneNavigationBar();
      }
    });
    _startEntryMessageTimer();
  }

  void _startEntryMessageTimer() {
    _entryMessageTimer?.cancel();
    _entryMessageTimer = Timer(const Duration(seconds: 2), () {
      if (!mounted) {
        return;
      }
      setState(() {
        _showEntryMessage = false;
      });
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
    _navigationRestoreTimer?.cancel();
    // Reapply edge-to-edge appearance after the keyboard closes.
    _navigationRestoreTimer = Timer(const Duration(milliseconds: 1100), () {
      if (mounted) {
        _hidePhoneNavigationBar();
      }
    });
  }

  @override
  void didChangeMetrics() {
    super.didChangeMetrics();
    // Runs when the keyboard opens or closes.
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
    _entryMessageTimer?.cancel();
    _navigationRestoreTimer?.cancel();
    _emailController.dispose();
    _passwordController.dispose();
    _emailFocusNode
      ..removeListener(_onFocusChanged)
      ..dispose();
    _passwordFocusNode
      ..removeListener(_onFocusChanged)
      ..dispose();
    _animationController.dispose();
    // Restore the normal phone navigation bar after leaving this page.
    SystemChrome.setEnabledSystemUIMode(SystemUiMode.edgeToEdge);
    super.dispose();
  }

  String _normalizeAdminId(String value) {
    return value.trim().toUpperCase();
  }

  Future<void> _login() async {
    return AtlasOperation.run(() async {
      final atlasAttempt = AtlasOperation.current;

      if (_isLoading) {
        return;
      }
      FocusManager.instance.primaryFocus?.unfocus();
      _restoreSystemBars();
      final input = _emailController.text.trim();
      final useLegacyLogin = _normalizeAdminId(input) == 'ADMIN-001';
      final email = input.toLowerCase();
      final password = _passwordController.text;
      if (input.isEmpty) {
        _showError('Please enter your email.');
        return;
      }
      if (!useLegacyLogin &&
          !RegExp(r'^[^@\s]+@[^@\s]+\.[^@\s]+$').hasMatch(email)) {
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
        await FirebaseAuth.instance.signOut();
        atlasAttempt?.check();
        final UserCredential credential;
        if (useLegacyLogin) {
          // This compatibility path still validates the password on the server.
          // It is not an authentication bypass, and is not advertised in the UI.
          final callable =
              FirebaseFunctions.instanceFor(
                region: 'asia-southeast1',
              ).httpsCallable(
                'loginAdminWithId',
                options: HttpsCallableOptions(
                  timeout: const Duration(seconds: 30),
                ),
              );
          final result = await AtlasOperation.wait(
            callable.call(<String, dynamic>{
              'adminId': 'ADMIN-001',
              'password': password,
            }),
            atlasAttempt,
          );
          atlasAttempt?.check();
          if (result.data is! Map) {
            throw const AdminLoginException();
          }
          final response = Map<String, dynamic>.from(result.data as Map);
          final customToken = response['customToken']?.toString().trim() ?? '';
          if (customToken.isEmpty) {
            throw const AdminLoginException();
          }
          credential = await AtlasOperation.wait(
            FirebaseAuth.instance
                .signInWithCustomToken(customToken)
                .timeout(const Duration(seconds: 30)),
            atlasAttempt,
          );
          atlasAttempt?.check();
        } else {
          // Email accounts authenticate directly; failures never invoke the ID function.
          credential = await AtlasOperation.wait(
            FirebaseAuth.instance.signInWithEmailAndPassword(
              email: email,
              password: password,
            ),
            atlasAttempt,
          );
          atlasAttempt?.check();
        }
        final user = credential.user;
        if (user == null) {
          throw const AdminLoginException();
        }
        if (!useLegacyLogin && user.email?.trim().toLowerCase() != email) {
          throw const AdminLoginException();
        }
        final db = FirebaseFirestore.instance;
        if (user.emailVerified) {
          await AtlasAccountEmailService.synchronize(
            auth: FirebaseAuth.instance,
            firestore: db,
          );
          atlasAttempt?.check();
        }
        // Check the current server state so a disabled or removed admin cannot
        // enter using a stale cached profile.
        final profiles = await AtlasOperation.wait(
          Future.wait([
            db
                .collection('users')
                .doc(user.uid)
                .get(const GetOptions(source: Source.server)),
            db
                .collection('admins')
                .doc(user.uid)
                .get(const GetOptions(source: Source.server)),
          ]).timeout(const Duration(seconds: 30)),
          atlasAttempt,
        );
        atlasAttempt?.check();
        final userData = profiles[0].data();
        final adminData = profiles[1].data();
        if (userData == null || adminData == null) {
          throw const AdminLoginException();
        }
        final role = userData['role']?.toString();
        final adminRole = adminData['role']?.toString();
        final accountId = _normalizeAdminId(
          userData['accountId']?.toString() ?? '',
        );
        final profileId = _normalizeAdminId(
          adminData['adminId']?.toString() ?? '',
        );
        final isAdministrator = role == 'admin' || role == 'superAdmin';
        if (!isAdministrator ||
            adminRole != role ||
            userData['isActive'] != true ||
            adminData['isActive'] != true ||
            !RegExp(r'^[A-Z0-9-]{3,30}$').hasMatch(accountId) ||
            profileId != accountId ||
            (useLegacyLogin && accountId != 'ADMIN-001') ||
            (userData['uid'] != null && userData['uid'] != user.uid) ||
            (adminData['uid'] != null && adminData['uid'] != user.uid)) {
          throw const AdminLoginException();
        }
        final mapping = await AtlasOperation.wait(
          db
              .collection('admin_ids')
              .doc(accountId)
              .get(const GetOptions(source: Source.server))
              .timeout(const Duration(seconds: 30)),
          atlasAttempt,
        );
        atlasAttempt?.check();
        if (!mapping.exists || mapping.data()?['uid'] != user.uid) {
          throw const AdminLoginException();
        }
        if (!mounted) {
          return;
        }
        Navigator.pushNamedAndRemoveUntil(
          context,
          '/admin-dashboard',
          (route) => false,
        );
      } on FirebaseFunctionsException catch (error) {
        debugPrint('Admin login service error: ${error.code}');
        await FirebaseAuth.instance.signOut();
        atlasAttempt?.check();
        if (!mounted) {
          return;
        }
        switch (error.code) {
          case 'invalid-argument':
          case 'unauthenticated':
            _showError('Invalid email or password.');
            break;
          case 'permission-denied':
            _showError(
              error.message ?? 'This administrator account cannot log in.',
            );
            break;
          case 'resource-exhausted':
            _showError('Too many login attempts. Please wait and try again.');
            break;
          case 'deadline-exceeded':
          case 'unavailable':
            _showError(
              'The login service is temporarily unavailable. Try again.',
            );
            break;
          case 'failed-precondition':
            _showError(
              error.message ?? 'The ATLAS login service is not configured.',
            );
            break;
          default:
            _showError(error.message ?? 'ATLAS could not complete login.');
        }
      } on FirebaseAuthException catch (error) {
        debugPrint('Admin authentication error: ${error.code}');
        await FirebaseAuth.instance.signOut();
        atlasAttempt?.check();
        if (mounted) {
          switch (error.code) {
            case 'user-not-found':
              _showError('No account was found with this email.');
              break;
            case 'wrong-password':
              _showError('Incorrect password. Please try again.');
              break;
            case 'invalid-credential':
            case 'invalid-login-credentials':
              _showError('Incorrect email or password.');
              break;
            case 'user-disabled':
              _showError('This account is disabled. Contact an administrator.');
              break;
            case 'too-many-requests':
              _showError('Too many login attempts. Please wait and try again.');
              break;
            case 'network-request-failed':
              _showError('Connect to the internet and try again.');
              break;
            case 'operation-not-allowed':
              _showError(
                'Email/password login is not enabled for this project.',
              );
              break;
            default:
              _showError('Invalid email or password.');
          }
        }
      } on AdminLoginException {
        await FirebaseAuth.instance.signOut();
        atlasAttempt?.check();
        if (mounted) {
          _showError('Invalid email or password.');
        }
      } on TimeoutException {
        await FirebaseAuth.instance.signOut();
        atlasAttempt?.check();
        if (mounted) {
          _showError(
            'Login took too long. Check your connection and try again.',
          );
        }
      } on FirebaseException catch (error) {
        debugPrint('Admin profile error: ${error.code}');
        await FirebaseAuth.instance.signOut();
        atlasAttempt?.check();
        if (mounted) {
          if (error.code == 'permission-denied') {
            _showError(
              'Access denied. Unable to read the administrator profile.',
            );
          } else {
            _showError('Administrator profile verification failed.');
          }
        }
      } catch (error, stackTrace) {
        debugPrint('Admin login error: $error');
        debugPrintStack(stackTrace: stackTrace);
        await FirebaseAuth.instance.signOut();
        atlasAttempt?.check();
        if (mounted) {
          _showError('Unable to complete the login. Please try again.');
        }
      } finally {
        if (mounted) {
          setState(() {
            _isLoading = false;
          });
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

  void _returnToStudentLogin() {
    if (_isLoading) {
      return;
    }
    FocusManager.instance.primaryFocus?.unfocus();
    Navigator.pushNamedAndRemoveUntil(context, '/login', (route) => false);
  }

  Future<void> _forgotPassword() async {
    return AtlasOperation.run(() async {
      final atlasAttempt = AtlasOperation.current;

      if (_isLoading) {
        return;
      }
      FocusManager.instance.primaryFocus?.unfocus();
      await Navigator.of(context).push<void>(
        MaterialPageRoute<void>(
          builder: (_) => const ForgotPasswordPage(loginRoute: '/admin-login'),
        ),
      );
      atlasAttempt?.check();
      if (!mounted) {
        return;
      }
      _restoreSystemBars();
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
      child: PopScope(
        canPop: false,
        onPopInvokedWithResult: (didPop, result) {
          if (!didPop && !_isLoading) {
            _returnToStudentLogin();
          }
        },
        child: Scaffold(
          backgroundColor: _background,
          extendBody: true,
          body: Stack(
            fit: StackFit.expand,
            children: [
              // Bottom-left honeycomb decoration.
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
              // Solid header.
              Positioned(
                top: 0,
                left: 0,
                right: 0,
                child: _buildSolidHeader(statusBarHeight),
              ),
              // Faded header behind the login container.
              Positioned(
                top: statusBarHeight + 128,
                left: 0,
                right: 0,
                child: const _FadedHeader(),
              ),
              // Login container.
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
                    padding: EdgeInsets.fromLTRB(
                      14,
                      24,
                      14,
                      bottomSafeArea + 30,
                    ),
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
              // Two-second entrance message.
              Positioned.fill(
                child: IgnorePointer(
                  child: AnimatedOpacity(
                    opacity: _showEntryMessage ? 1 : 0,
                    duration: const Duration(milliseconds: 220),
                    curve: Curves.easeOut,
                    child: Center(
                      child: Container(
                        margin: const EdgeInsets.symmetric(horizontal: 28),
                        padding: const EdgeInsets.symmetric(
                          horizontal: 20,
                          vertical: 13,
                        ),
                        decoration: BoxDecoration(
                          color: _atlasBlue.withValues(alpha: 0.92),
                          borderRadius: BorderRadius.circular(12),
                          boxShadow: [AtlasShadows.surface],
                        ),
                        child: Text(
                          'You are now in Admin Login',
                          textAlign: TextAlign.center,
                          style: AtlasText.poppins(
                            color: Colors.white,
                            fontSize: 13,
                            fontWeight: FontWeight.w600,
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
          // Honeycomb pattern behind the branding.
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
            'Admin Login',
            style: AtlasText.outfit(
              color: _atlasBlue,
              fontSize: 28,
              fontWeight: FontWeight.w700,
              letterSpacing: -0.4,
            ),
          ),
          const SizedBox(height: 5),
          Text(
            'Log in to manage ATLAS.',
            style: AtlasText.poppins(color: AtlasColors.muted, fontSize: 13.5),
          ),
          if (_validationMessage != null) ...[
            const SizedBox(height: 18),
            _buildErrorMessage(),
          ],
          const SizedBox(height: 28),
          _buildInputField(
            label: 'EMAIL',
            hint: 'Enter your email',
            icon: AtlasIcons.email_outlined,
            controller: _emailController,
            keyboardType: TextInputType.emailAddress,
            focusNode: _emailFocusNode,
            textInputAction: TextInputAction.next,
            onSubmitted: () {
              _passwordFocusNode.requestFocus();
            },
          ),
          const SizedBox(height: 17),
          _buildInputField(
            label: 'PASSWORD',
            hint: 'Enter your password',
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
                color: AtlasColors.muted,
                size: 18,
              ),
            ),
            onSubmitted: _login,
          ),
          Center(
            child: Padding(
              padding: const EdgeInsets.only(top: 10, bottom: 24),
              child: TextButton(
                onPressed: _isLoading ? null : _forgotPassword,
                child: Text(
                  'Forgot password?',
                  style: AtlasText.poppins(
                    color: _lightBlue,
                    fontSize: 11.5,
                    fontWeight: FontWeight.w600,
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
                  disabledBackgroundColor: _atlasBlue.withValues(alpha: 0.55),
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
                          key: ValueKey('loading'),
                          width: 20,
                          height: 20,
                          child: CircularProgressIndicator(
                            strokeWidth: 2.2,
                            color: Colors.white,
                          ),
                        )
                      : Text(
                          'LOG IN',
                          key: const ValueKey('login'),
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
          SizedBox(
            width: double.infinity,
            height: 48,
            child: OutlinedButton.icon(
              onPressed: _isLoading ? null : _returnToStudentLogin,
              style: OutlinedButton.styleFrom(
                foregroundColor: _atlasBlue,
                backgroundColor: Colors.transparent,
                side: const BorderSide(color: _atlasBlue, width: 1),
                shape: RoundedRectangleBorder(
                  borderRadius: BorderRadius.circular(12),
                ),
              ),
              icon: const AtlasIcon(AtlasIcons.school_outlined, size: 19),
              label: Text(
                'STUDENT LOGIN',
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
    required String hint,
    required IconData icon,
    required TextEditingController controller,
    required FocusNode focusNode,
    required TextInputAction textInputAction,
    bool obscureText = false,
    Widget? suffixIcon,
    TextInputType? keyboardType,
    VoidCallback? onSubmitted,
  }) {
    final focused = focusNode.hasFocus;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text(
          label,
          style: AtlasText.outfit(
            color: _accent,
            fontSize: 9.5,
            fontWeight: FontWeight.w700,
            letterSpacing: 0.65,
          ),
        ),
        const SizedBox(height: 6),
        AnimatedContainer(
          duration: const Duration(milliseconds: 130),
          curve: Curves.easeOut,
          decoration: BoxDecoration(
            borderRadius: BorderRadius.circular(12),
            boxShadow: focused ? [AtlasShadows.focus] : const [],
          ),
          child: AtlasFieldShell(
            child: TextFormField(
              keyboardType: keyboardType,
              controller: controller,
              focusNode: focusNode,
              obscureText: obscureText,
              textInputAction: textInputAction,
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
              style: AtlasText.poppins(color: AtlasColors.text, fontSize: 13.5),
              decoration: InputDecoration(
                hintText: hint,
                hintStyle: AtlasText.poppins(
                  color: AtlasColors.muted,
                  fontSize: 13,
                ),
                prefixIcon: AtlasIcon(icon, color: _atlasBlue, size: 19),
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
    _paintHoneycomb(
      canvas: canvas,
      size: size,
      paint: patternPaint,
      radius: hexRadius,
      hexWidth: hexWidth,
      verticalSpacing: verticalSpacing,
    );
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
    _paintHoneycomb(
      canvas: canvas,
      size: size,
      paint: patternPaint,
      radius: hexRadius,
      hexWidth: hexWidth,
      verticalSpacing: verticalSpacing,
    );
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

  @override
  bool shouldRepaint(covariant _BottomLeftHoneycombPainter oldDelegate) {
    return false;
  }
}

void _paintHoneycomb({
  required Canvas canvas,
  required Size size,
  required Paint paint,
  required double radius,
  required double hexWidth,
  required double verticalSpacing,
}) {
  var row = 0;
  for (
    double centerY = -radius;
    centerY <= size.height + radius;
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
          radius: radius,
        ),
        paint,
      );
    }
    row++;
  }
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

class AdminLoginException implements Exception {
  const AdminLoginException();
}
