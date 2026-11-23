import '../../../../../../core/services/atlas_operation.dart';
import '../../../../../authentication/presentation/pages/change_email_page.dart';
import '../../../../../../core/theme/atlas_design.dart';
import '../student_ui.dart';

import 'dart:async';
import 'dart:math' as math;

import 'package:firebase_auth/firebase_auth.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import 'package:atlas/features/face_recognition/data/services/student_face_embedding_store.dart';

import '../dashboard/student_dashboard_page.dart';

class ChangePasswordPage extends StatefulWidget {
  const ChangePasswordPage({super.key});

  @override
  State<ChangePasswordPage> createState() => _ChangePasswordPageState();
}

class _ChangePasswordPageState extends State<ChangePasswordPage>
    with WidgetsBindingObserver {
  static const Color _primary = AtlasColors.primary;
  static const Color _background = AtlasColors.background;
  static const Color _focusBlue = AtlasColors.lightBlue;
  static const Color _muted = AtlasColors.muted;
  static const Color _red = AtlasColors.red;
  static const Color _green = AtlasColors.green;

  final GlobalKey<ScaffoldState> _scaffoldKey = GlobalKey<ScaffoldState>();
  final GlobalKey<FormState> _formKey = GlobalKey<FormState>();
  final TextEditingController _currentPassword = TextEditingController();
  final TextEditingController _newPassword = TextEditingController();
  final TextEditingController _confirmPassword = TextEditingController();
  final FocusNode _currentFocus = FocusNode();
  final FocusNode _newFocus = FocusNode();
  final FocusNode _confirmFocus = FocusNode();

  Timer? _systemUiTimer;
  bool _hideCurrent = true;
  bool _hideNew = true;
  bool _hideConfirm = true;
  bool _saving = false;
  bool _loggingOut = false;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    _showSystemBars();
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) {
        _showSystemBars();
      }
    });
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.resumed) {
      _showSystemBars();
    }
  }

  @override
  void didChangeMetrics() {
    super.didChangeMetrics();
    _systemUiTimer?.cancel();
    _systemUiTimer = Timer(const Duration(milliseconds: 1100), () {
      if (mounted) {
        _showSystemBars();
      }
    });
  }

  Future<void> _showSystemBars() async {
    return AtlasOperation.run(() async {
      final atlasAttempt = AtlasOperation.current;

      await SystemChrome.setEnabledSystemUIMode(SystemUiMode.edgeToEdge);
      atlasAttempt?.check();
    });
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    _systemUiTimer?.cancel();
    _currentPassword.dispose();
    _newPassword.dispose();
    _confirmPassword.dispose();
    _currentFocus.dispose();
    _newFocus.dispose();
    _confirmFocus.dispose();
    SystemChrome.setEnabledSystemUIMode(SystemUiMode.edgeToEdge);
    super.dispose();
  }

  String? _validateCurrentPassword(String? value) {
    if ((value ?? '').isEmpty) {
      return 'Enter your current password.';
    }
    return null;
  }

  String? _validateNewPassword(String? value) {
    final password = value ?? '';
    if (password.isEmpty) {
      return 'Enter a new password.';
    }
    if (password.length < 8) {
      return 'Use at least 8 characters.';
    }
    return null;
  }

  String? _validateConfirmation(String? value) {
    if ((value ?? '').isEmpty) {
      return 'Confirm your new password.';
    }
    if (value != _newPassword.text) {
      return 'The passwords do not match.';
    }
    return null;
  }

  Future<void> _changePassword() async {
    return AtlasOperation.run(() async {
      final atlasAttempt = AtlasOperation.current;

      if (_saving || !(_formKey.currentState?.validate() ?? false)) {
        return;
      }

      FocusManager.instance.primaryFocus?.unfocus();
      final user = FirebaseAuth.instance.currentUser;
      final email = user?.email?.trim();

      if (user == null || email == null || email.isEmpty) {
        _showMessage('Your session is invalid. Please log in again.');
        return;
      }

      setState(() => _saving = true);

      try {
        final credential = EmailAuthProvider.credential(
          email: email,
          password: _currentPassword.text,
        );
        await user.reauthenticateWithCredential(credential);
        atlasAttempt?.check();
        await user.updatePassword(_newPassword.text);
        atlasAttempt?.check();
        await AtlasOperation.wait(user.reload(), atlasAttempt);
        atlasAttempt?.check();

        if (!mounted) {
          return;
        }
        _currentPassword.clear();
        _newPassword.clear();
        _confirmPassword.clear();
        _formKey.currentState?.reset();
        _showMessage(
          'Password changed successfully. Use your new password next time.',
          success: true,
        );
      } on FirebaseAuthException catch (error) {
        if (mounted) {
          _showMessage(_firebaseMessage(error));
        }
      } catch (_) {
        if (mounted) {
          _showMessage('ATLAS could not change your password. Try again.');
        }
      } finally {
        if (mounted) {
          setState(() => _saving = false);
        }
      }
    });
  }

  String _firebaseMessage(FirebaseAuthException error) {
    switch (error.code) {
      case 'wrong-password':
      case 'invalid-credential':
        return 'The current password is incorrect.';
      case 'weak-password':
        return 'Use a password containing at least 8 characters.';
      case 'requires-recent-login':
        return 'Log out, log in again, then retry.';
      case 'too-many-requests':
        return 'Too many attempts. Please wait and try again.';
      case 'network-request-failed':
        return 'Check your internet connection and try again.';
      case 'user-disabled':
        return 'This account has been disabled.';
      default:
        return error.message ?? 'The password could not be changed.';
    }
  }

  void _showMessage(String text, {bool success = false}) {
    ScaffoldMessenger.of(context)
      ..hideCurrentSnackBar()
      ..showSnackBar(
        atlasSnackBar(
          behavior: SnackBarBehavior.floating,
          margin: const EdgeInsets.fromLTRB(14, 0, 14, 78),
          backgroundColor: success ? _green : _red,
          elevation: 8,
          shape: RoundedRectangleBorder(
            borderRadius: BorderRadius.circular(12),
          ),
          content: Row(
            children: [
              Container(
                width: 37,
                height: 37,
                alignment: Alignment.center,
                decoration: BoxDecoration(
                  color: Colors.white.withValues(alpha: 0.16),
                  borderRadius: BorderRadius.circular(12),
                ),
                child: AtlasIcon(
                  success
                      ? AtlasIcons.check_rounded
                      : AtlasIcons.error_outline_rounded,
                  color: Colors.white,
                  size: 21,
                ),
              ),
              const SizedBox(width: 11),
              Expanded(
                child: Text(
                  text,
                  style: AtlasText.poppins(
                    color: Colors.white,
                    fontSize: 12.5,
                    fontWeight: FontWeight.w500,
                  ),
                ),
              ),
            ],
          ),
        ),
      );
  }

  void _openDashboard(int index) {
    FocusManager.instance.primaryFocus?.unfocus();
    if (_scaffoldKey.currentState?.isEndDrawerOpen ?? false) {
      Navigator.of(context).pop();
    }
    Navigator.of(context).pushAndRemoveUntil(
      MaterialPageRoute<void>(
        builder: (_) => StudentDashboardPage(initialIndex: index),
      ),
      (route) => false,
    );
  }

  Future<void> _confirmLogout() async {
    return AtlasOperation.run(() async {
      final atlasAttempt = AtlasOperation.current;

      if (_scaffoldKey.currentState?.isEndDrawerOpen ?? false) {
        Navigator.of(context).pop();
      }

      final confirmed = await showDialog<bool>(
        context: context,
        barrierDismissible: false,
        builder: (dialogContext) => AtlasAlertDialog(
          backgroundColor: Colors.white,
          surfaceTintColor: Colors.transparent,
          shape: RoundedRectangleBorder(
            borderRadius: BorderRadius.circular(20),
          ),
          title: Column(
            children: [
              Container(
                width: 56,
                height: 56,
                alignment: Alignment.center,
                decoration: BoxDecoration(
                  color: AtlasColors.fill(_red),
                  borderRadius: BorderRadius.circular(16),
                ),
                child: const AtlasIcon(
                  AtlasIcons.logout_rounded,
                  color: _red,
                  size: 28,
                ),
              ),
              const SizedBox(height: 12),
              Text(
                'Log out?',
                style: AtlasText.outfit(
                  color: _primary,
                  fontSize: 21,
                  fontWeight: FontWeight.w700,
                ),
              ),
            ],
          ),
          content: Text(
            'Your saved session and locally cached facial embedding will be removed.',
            textAlign: TextAlign.center,
            style: AtlasText.poppins(
              color: _muted,
              fontSize: 12.5,
              height: 1.5,
            ),
          ),
          actionsAlignment: MainAxisAlignment.center,
          actions: [
            OutlinedButton(
              onPressed: () => Navigator.pop(dialogContext, false),
              child: const Text('CANCEL'),
            ),
            AtlasActionShell(
              child: FilledButton(
                onPressed: () => Navigator.pop(dialogContext, true),
                style: FilledButton.styleFrom(backgroundColor: _red),
                child: const Text('LOG OUT'),
              ),
            ),
          ],
        ),
      );
      atlasAttempt?.check();

      if (confirmed != true || !mounted) {
        _showSystemBars();
        return;
      }

      setState(() => _loggingOut = true);
      try {
        await StudentFaceEmbeddingStore.instance.clearCurrentStudent();
        atlasAttempt?.check();
        await FirebaseAuth.instance.signOut();
        atlasAttempt?.check();
        if (!mounted) {
          return;
        }
        Navigator.of(context).pushNamedAndRemoveUntil('/login', (_) => false);
      } catch (_) {
        if (!mounted) {
          return;
        }
        setState(() => _loggingOut = false);
        _showMessage('ATLAS could not log out. Please try again.');
      }
    });
  }

  @override
  Widget build(BuildContext context) {
    final statusBarHeight = MediaQuery.paddingOf(context).top;

    return AnnotatedRegion<SystemUiOverlayStyle>(
      value: const SystemUiOverlayStyle(
        statusBarColor: Colors.transparent,
        statusBarIconBrightness: Brightness.light,
        statusBarBrightness: Brightness.dark,
        systemStatusBarContrastEnforced: false,
        systemNavigationBarColor: Colors.white,
        systemNavigationBarIconBrightness: Brightness.dark,
        systemNavigationBarDividerColor: Colors.transparent,
        systemNavigationBarContrastEnforced: false,
      ),
      child: Scaffold(
        key: _scaffoldKey,
        backgroundColor: _background,
        resizeToAvoidBottomInset: true,
        endDrawer: _buildSideMenu(),
        onEndDrawerChanged: (opened) {
          if (!opened) {
            _showSystemBars();
          }
        },
        body: Stack(
          fit: StackFit.expand,
          children: [
            _buildHeaderBackground(statusBarHeight),
            Positioned.fill(
              top: statusBarHeight + 94,
              child: SingleChildScrollView(
                physics: const BouncingScrollPhysics(),
                keyboardDismissBehavior:
                    ScrollViewKeyboardDismissBehavior.onDrag,
                padding: const EdgeInsets.fromLTRB(14, 20, 14, 35),
                child: Center(
                  child: ConstrainedBox(
                    constraints: const BoxConstraints(maxWidth: 520),
                    child: _buildPasswordCard(),
                  ),
                ),
              ),
            ),
            _buildHeader(statusBarHeight),
            if (_saving || _loggingOut)
              AtlasDismissibleLayer(
                child: Positioned.fill(
                  child: ColoredBox(
                    color: Colors.black.withValues(alpha: .32),
                    child: Center(
                      child: AtlasFeedback(
                        icon: AtlasIcons.hourglass_top_rounded,
                        color: AtlasColors.primary,
                        title: _saving ? 'Changing password' : 'Logging out',
                        message: _saving
                            ? 'Please wait while ATLAS updates your password.'
                            : 'Please wait while ATLAS signs you out.',
                        showProgress: true,
                      ),
                    ),
                  ),
                ),
              ),
          ],
        ),
        bottomNavigationBar: StudentNavigationInset(
          child: _buildBottomNavigation(),
        ),
      ),
    );
  }

  Widget _buildHeaderBackground(double statusBarHeight) {
    return Positioned(
      top: 0,
      left: 0,
      right: 0,
      child: IgnorePointer(
        child: SizedBox(
          height: statusBarHeight + 275,
          child: Stack(
            fit: StackFit.expand,
            children: [
              const DecoratedBox(
                decoration: BoxDecoration(
                  gradient: LinearGradient(
                    begin: Alignment.topCenter,
                    end: Alignment.bottomCenter,
                    colors: [
                      AtlasColors.primary,
                      AtlasColors.primary,
                      Color(0xF0060E4D),
                      Color(0xC7060E4D),
                      Color(0x8F060E4D),
                      Color(0x52060E4D),
                      Color(0x22060E4D),
                      Color(0x00060E4D),
                    ],
                    stops: [0, 0.30, 0.42, 0.55, 0.67, 0.78, 0.90, 1],
                  ),
                ),
              ),
              const CustomPaint(painter: _HeaderHoneycombPainter()),
            ],
          ),
        ),
      ),
    );
  }

  Widget _buildHeader(double statusBarHeight) {
    return Positioned(
      top: statusBarHeight + 20,
      left: 23,
      right: 18,
      child: Row(
        children: [
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  'ATLAS',
                  style: AtlasText.outfit(
                    color: Colors.white,
                    fontSize: 23,
                    fontWeight: FontWeight.w800,
                    letterSpacing: 0.7,
                    height: 1,
                  ),
                ),
                const SizedBox(height: 4),
                Text(
                  'Change Password',
                  style: AtlasText.poppins(
                    color: AtlasColors.lightFill,
                    fontSize: 10.5,
                    fontWeight: FontWeight.w500,
                    height: 1.35,
                  ),
                ),
              ],
            ),
          ),
          IconButton(
            tooltip: 'Open menu',
            onPressed: () {
              FocusManager.instance.primaryFocus?.unfocus();
              _scaffoldKey.currentState?.openEndDrawer();
            },
            style: IconButton.styleFrom(
              foregroundColor: Colors.white,
              backgroundColor: Colors.white.withValues(alpha: 0.10),
              side: BorderSide(color: Colors.white.withValues(alpha: 0.16)),
              minimumSize: const Size(42, 42),
              shape: RoundedRectangleBorder(
                borderRadius: BorderRadius.circular(12),
              ),
            ),
            icon: const AtlasIcon(AtlasIcons.menu_rounded, size: 23),
          ),
        ],
      ),
    );
  }

  Widget _buildPasswordCard() {
    return Container(
      width: double.infinity,
      padding: const EdgeInsets.fromLTRB(20, 25, 20, 24),
      decoration: BoxDecoration(
        color: Colors.white,
        borderRadius: BorderRadius.circular(20),
        boxShadow: [AtlasShadows.surface],
      ),
      child: Form(
        key: _formKey,
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(
              'CHANGE PASSWORD',
              style: AtlasText.outfit(
                color: _primary,
                fontSize: 23,
                fontWeight: FontWeight.w700,
                letterSpacing: 0.5,
              ),
            ),
            const SizedBox(height: 6),
            Text(
              'Enter your current password and choose a new password for your account.',
              style: AtlasText.poppins(
                color: _muted,
                fontSize: 12.5,
                height: 1.5,
              ),
            ),
            const SizedBox(height: 18),
            const Divider(height: 1, thickness: 1, color: AtlasColors.border),
            const SizedBox(height: 20),
            _buildPasswordField(
              label: 'Current password',
              controller: _currentPassword,
              focusNode: _currentFocus,
              obscureText: _hideCurrent,
              validator: _validateCurrentPassword,
              onVisibilityPressed: () {
                setState(() => _hideCurrent = !_hideCurrent);
              },
              onSubmitted: (_) => _newFocus.requestFocus(),
            ),
            const SizedBox(height: 17),
            _buildPasswordField(
              label: 'New password',
              controller: _newPassword,
              focusNode: _newFocus,
              obscureText: _hideNew,
              validator: _validateNewPassword,
              onVisibilityPressed: () {
                setState(() => _hideNew = !_hideNew);
              },
              onSubmitted: (_) => _confirmFocus.requestFocus(),
            ),
            const SizedBox(height: 17),
            _buildPasswordField(
              label: 'Confirm new password',
              controller: _confirmPassword,
              focusNode: _confirmFocus,
              obscureText: _hideConfirm,
              validator: _validateConfirmation,
              onVisibilityPressed: () {
                setState(() => _hideConfirm = !_hideConfirm);
              },
              onSubmitted: (_) => _changePassword(),
            ),
            const SizedBox(height: 13),
            Text(
              'Minimum of 8 characters. For better security, include uppercase and lowercase letters.',
              style: AtlasText.poppins(
                color: _muted,
                fontSize: 11.5,
                height: 1.45,
              ),
            ),
            const SizedBox(height: 22),
            SizedBox(
              width: double.infinity,
              height: 48,
              child: AtlasActionShell(
                child: FilledButton.icon(
                  onPressed: _saving ? null : _changePassword,
                  style: FilledButton.styleFrom(
                    backgroundColor: _primary,
                    disabledBackgroundColor: _primary,
                    foregroundColor: Colors.white,
                    disabledForegroundColor: Colors.white,
                    shape: RoundedRectangleBorder(
                      borderRadius: BorderRadius.circular(12),
                    ),
                  ),
                  icon: _saving
                      ? const SizedBox(
                          width: 18,
                          height: 18,
                          child: CircularProgressIndicator(
                            color: Colors.white,
                            strokeWidth: 2.2,
                          ),
                        )
                      : const AtlasIcon(
                          AtlasIcons.lock_reset_rounded,
                          size: 20,
                        ),
                  label: Text(
                    _saving ? 'CHANGING PASSWORD…' : 'CHANGE PASSWORD',
                    style: AtlasText.outfit(
                      fontSize: 13,
                      fontWeight: FontWeight.w700,
                      letterSpacing: 0.4,
                    ),
                  ),
                ),
              ),
            ),
            const SizedBox(height: 12),
            SizedBox(
              width: double.infinity,
              height: 48,
              child: OutlinedButton.icon(
                onPressed: _saving || _loggingOut
                    ? null
                    : () => Navigator.of(context).push<void>(
                        MaterialPageRoute<void>(
                          builder: (_) => const ChangeEmailPage(),
                        ),
                      ),
                icon: const AtlasIcon(AtlasIcons.email_outlined, size: 20),
                label: Text(
                  'CHANGE EMAIL',
                  style: AtlasText.outfit(fontSize: 13),
                ),
                style: OutlinedButton.styleFrom(
                  foregroundColor: AtlasColors.primary,
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }

  Widget _buildPasswordField({
    required String label,
    required TextEditingController controller,
    required FocusNode focusNode,
    required bool obscureText,
    required String? Function(String?) validator,
    required VoidCallback onVisibilityPressed,
    required ValueChanged<String> onSubmitted,
  }) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text(
          label.toUpperCase(),
          style: AtlasText.outfit(
            color: AtlasColors.text,
            fontSize: 10,
            fontWeight: FontWeight.w700,
            letterSpacing: 0.6,
          ),
        ),
        const SizedBox(height: 7),
        AtlasFieldShell(
          child: TextFormField(
            controller: controller,
            focusNode: focusNode,
            enabled: !_saving,
            obscureText: obscureText,
            validator: validator,
            textInputAction: focusNode == _confirmFocus
                ? TextInputAction.done
                : TextInputAction.next,
            onFieldSubmitted: onSubmitted,
            style: AtlasText.poppins(color: AtlasColors.text, fontSize: 13),
            decoration: InputDecoration(
              hintText: 'Enter $label',
              hintStyle: AtlasText.poppins(
                color: AtlasColors.muted,
                fontSize: 12.5,
              ),
              prefixIcon: const AtlasIcon(
                AtlasIcons.lock_outline_rounded,
                color: _primary,
                size: 20,
              ),
              suffixIcon: IconButton(
                onPressed: onVisibilityPressed,
                icon: AtlasIcon(
                  obscureText
                      ? AtlasIcons.visibility_outlined
                      : AtlasIcons.visibility_off_outlined,
                  color: _muted,
                  size: 20,
                ),
              ),
              filled: true,
              fillColor: Colors.white,
              border: _inputBorder(AtlasColors.border, 1),
              enabledBorder: _inputBorder(AtlasColors.border, 1),
              focusedBorder: OutlineInputBorder(
                borderRadius: BorderRadius.circular(12),
                borderSide: const BorderSide(
                  color: AtlasColors.lightBlue,
                  width: 1.6,
                ),
              ),
              errorBorder: _inputBorder(_red, 1.2),
              focusedErrorBorder: _inputBorder(_red, 2),
            ),
          ),
        ),
      ],
    );
  }

  OutlineInputBorder _inputBorder(Color color, double width) {
    return OutlineInputBorder(
      borderRadius: BorderRadius.circular(12),
      borderSide: BorderSide(color: color, width: width),
    );
  }

  Widget _buildSideMenu() {
    final statusBarHeight = MediaQuery.paddingOf(context).top;

    return Drawer(
      width: MediaQuery.sizeOf(context).width.clamp(0, 320).toDouble(),
      backgroundColor: Colors.white,
      surfaceTintColor: Colors.transparent,
      shape: const RoundedRectangleBorder(
        borderRadius: BorderRadius.horizontal(left: Radius.circular(24)),
      ),
      child: Column(
        children: [
          Container(
            width: double.infinity,
            padding: EdgeInsets.fromLTRB(22, statusBarHeight + 24, 18, 24),
            decoration: const BoxDecoration(
              color: _primary,
              borderRadius: BorderRadius.only(bottomLeft: Radius.circular(24)),
            ),
            child: Row(
              children: [
                Container(
                  width: 48,
                  height: 48,
                  alignment: Alignment.center,
                  decoration: BoxDecoration(
                    color: Colors.white.withValues(alpha: 0.12),
                    borderRadius: BorderRadius.circular(12),
                  ),
                  child: const AtlasIcon(
                    AtlasIcons.school_outlined,
                    color: Colors.white,
                    size: 25,
                  ),
                ),
                const SizedBox(width: 13),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        'STUDENT',
                        style: AtlasText.outfit(
                          color: Colors.white,
                          fontSize: 17,
                          fontWeight: FontWeight.w700,
                          letterSpacing: 0.6,
                        ),
                      ),
                      const SizedBox(height: 3),
                      Text(
                        'ATLAS student portal',
                        style: AtlasText.poppins(
                          color: AtlasColors.lightFill,
                          fontSize: 12,
                        ),
                      ),
                    ],
                  ),
                ),
                IconButton(
                  tooltip: 'Close menu',
                  onPressed: () => Navigator.of(context).pop(),
                  style: IconButton.styleFrom(
                    foregroundColor: Colors.white,
                    backgroundColor: Colors.white.withValues(alpha: 0.12),
                    minimumSize: const Size(42, 42),
                    shape: RoundedRectangleBorder(
                      borderRadius: BorderRadius.circular(12),
                    ),
                  ),
                  icon: const AtlasIcon(AtlasIcons.close_rounded, size: 23),
                ),
              ],
            ),
          ),
          const SizedBox(height: 14),
          _drawerItem(
            icon: AtlasIcons.home_outlined,
            title: 'Home',
            subtitle: 'Return to your dashboard',
            onTap: () => _openDashboard(0),
          ),
          _drawerItem(
            icon: AtlasIcons.calendar_month_outlined,
            title: 'Events',
            subtitle: 'View available events',
            onTap: () => _openDashboard(1),
          ),
          _drawerItem(
            icon: AtlasIcons.history_rounded,
            title: 'Attendance history',
            subtitle: 'Review your event records',
            onTap: () => _openDashboard(2),
          ),
          _drawerItem(
            icon: AtlasIcons.person_outline_rounded,
            title: 'Account',
            subtitle: 'View your student profile',
            onTap: () => _openDashboard(3),
          ),
          const Spacer(),
          const Padding(
            padding: EdgeInsets.symmetric(horizontal: 18),
            child: Divider(height: 1, color: AtlasColors.border),
          ),
          const SizedBox(height: 10),
          _drawerItem(
            icon: AtlasIcons.logout_rounded,
            title: 'Log out',
            subtitle: 'Return to student login',
            foregroundColor: _red,
            backgroundColor: AtlasColors.redFill,
            onTap: _confirmLogout,
          ),
          const SizedBox(height: 20),
        ],
      ),
    );
  }

  Widget _drawerItem({
    required IconData icon,
    required String title,
    required String subtitle,
    required VoidCallback onTap,
    Color foregroundColor = _primary,
    Color backgroundColor = AtlasColors.lightFill,
  }) {
    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 4),
      child: Material(
        color: Colors.transparent,
        child: InkWell(
          onTap: onTap,
          borderRadius: BorderRadius.circular(12),
          child: Padding(
            padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 11),
            child: Row(
              children: [
                Container(
                  width: 42,
                  height: 42,
                  alignment: Alignment.center,
                  decoration: BoxDecoration(
                    color: backgroundColor,
                    borderRadius: BorderRadius.circular(12),
                  ),
                  child: AtlasIcon(icon, color: foregroundColor, size: 21),
                ),
                const SizedBox(width: 13),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        title,
                        style: AtlasText.outfit(
                          color: foregroundColor,
                          fontSize: 15.5,
                          fontWeight: FontWeight.w700,
                        ),
                      ),
                      const SizedBox(height: 2),
                      Text(
                        subtitle,
                        style: AtlasText.poppins(color: _muted, fontSize: 11.5),
                      ),
                    ],
                  ),
                ),
                AtlasIcon(
                  AtlasIcons.chevron_right_rounded,
                  color: foregroundColor.withValues(alpha: 0.65),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }

  Widget _buildBottomNavigation() {
    return Container(
      decoration: BoxDecoration(color: Colors.white),
      child: SizedBox(
        height: 66,
        child: Row(
          children: [
            _navigationItem(
              index: 0,
              label: 'Home',
              icon: AtlasIcons.home_outlined,
            ),
            _navigationItem(
              index: 1,
              label: 'Events',
              icon: AtlasIcons.calendar_month_outlined,
            ),
            _navigationItem(
              index: 2,
              label: 'Attendance',
              icon: AtlasIcons.fact_check_outlined,
            ),
            _navigationItem(
              index: 3,
              label: 'Account',
              icon: AtlasIcons.person_rounded,
              selected: true,
            ),
          ],
        ),
      ),
    );
  }

  Widget _navigationItem({
    required int index,
    required String label,
    required IconData icon,
    bool selected = false,
  }) {
    final color = selected ? _primary : AtlasColors.muted;

    return Expanded(
      child: InkWell(
        onTap: () => _openDashboard(index),
        child: SizedBox(
          height: 64,
          child: Column(
            mainAxisAlignment: MainAxisAlignment.center,
            children: [
              AnimatedContainer(
                duration: const Duration(milliseconds: 180),
                width: 36,
                height: 31,
                alignment: Alignment.center,
                decoration: BoxDecoration(
                  color: selected
                      ? _focusBlue.withValues(alpha: 0.20)
                      : Colors.transparent,
                  borderRadius: BorderRadius.circular(12),
                ),
                child: AtlasIcon(icon, color: color, size: 21),
              ),
              const SizedBox(height: 2),
              Text(
                label,
                style: AtlasText.poppins(
                  color: AtlasColors.ink(color),
                  fontSize: 9.5,
                  fontWeight: selected ? FontWeight.w700 : FontWeight.w500,
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

class _HeaderHoneycombPainter extends CustomPainter {
  const _HeaderHoneycombPainter();

  @override
  void paint(Canvas canvas, Size size) {
    const radius = 18.0;
    final hexWidth = math.sqrt(3) * radius;
    final verticalSpacing = radius * 1.5;
    final bounds = Offset.zero & size;

    canvas.saveLayer(bounds, Paint());
    final patternPaint = Paint()
      ..style = PaintingStyle.stroke
      ..strokeWidth = 1
      ..color = _ChangePasswordPageState._focusBlue.withValues(alpha: 0.18);

    var row = 0;
    for (double y = -radius; y <= size.height + radius; y += verticalSpacing) {
      final offset = row.isOdd ? hexWidth / 2 : 0.0;
      for (double x = -hexWidth; x <= size.width + hexWidth; x += hexWidth) {
        canvas.drawPath(_hexagon(Offset(x + offset, y), radius), patternPaint);
      }
      row++;
    }

    // Transparent on the left, gradually becoming visible toward the right.
    final fadePaint = Paint()
      ..blendMode = BlendMode.dstIn
      ..shader = const LinearGradient(
        begin: Alignment.centerLeft,
        end: Alignment.centerRight,
        colors: [
          Color(0x00FFFFFF),
          Color(0x33FFFFFF),
          Color(0x99FFFFFF),
          Color(0xE6FFFFFF),
          Colors.white,
        ],
        stops: [0, 0.22, 0.50, 0.76, 1],
      ).createShader(bounds);

    canvas.drawRect(bounds, fadePaint);
    canvas.restore();
  }

  Path _hexagon(Offset center, double radius) {
    final path = Path();
    for (var side = 0; side < 6; side++) {
      final angle = math.pi / 180 * ((60 * side) - 30);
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
  bool shouldRepaint(covariant _HeaderHoneycombPainter oldDelegate) => false;
}
