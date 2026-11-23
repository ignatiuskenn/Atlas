import '../../../../../../core/widgets/atlas_admin_recovery.dart';
import '../../../../../../core/services/atlas_operation.dart';
import '../../../../../../core/theme/atlas_design.dart';
import '../../../widgets/admin_page_shell.dart';

import 'dart:async';

import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:firebase_auth/firebase_auth.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

class AdminAccountPage extends StatefulWidget {
  const AdminAccountPage({super.key});
  @override
  State<AdminAccountPage> createState() => _AdminAccountPageState();
}

class _AdminAccountPageState extends State<AdminAccountPage>
    with WidgetsBindingObserver {
  static const _atlasBlue = AtlasColors.primary;

  static const _muted = AtlasColors.muted;
  static const _red = AtlasColors.red;
  static const _green = AtlasColors.green;
  final _scaffoldKey = GlobalKey<ScaffoldState>();
  final _auth = FirebaseAuth.instance;
  final _firestore = FirebaseFirestore.instance;
  bool _loadingRole = true;
  bool _isSuperAdmin = false;
  bool _activeAdmin = false;
  bool _loggingOut = false;
  bool _changingPassword = false;
  String _displayName = 'Administrator';
  String? _loadError;
  Map<String, dynamic> _profile = {};
  bool get _busy => _changingPassword || _loggingOut;
  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    unawaited(_hideNavigation());
    unawaited(_loadProfile());
  }

  Future<void> _hideNavigation() =>
      SystemChrome.setEnabledSystemUIMode(SystemUiMode.edgeToEdge);
  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.resumed) {
      unawaited(_hideNavigation());
    }
  }

  @override
  void didChangeMetrics() {
    Future<void>.delayed(const Duration(milliseconds: 600), () {
      if (mounted && MediaQuery.viewInsetsOf(context).bottom == 0) {
        unawaited(_hideNavigation());
      }
    });
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    unawaited(SystemChrome.setEnabledSystemUIMode(SystemUiMode.edgeToEdge));
    super.dispose();
  }

  Future<void> _loadProfile() async {
    return AtlasOperation.run(() async {
      final atlasAttempt = AtlasOperation.current;

      if (_busy) {
        return;
      }
      setState(() {
        _loadingRole = true;
        _loadError = null;
      });
      try {
        final user = _auth.currentUser;
        if (user == null) {
          throw StateError('Your session has expired. Please log in again.');
        }
        final docs = await AtlasOperation.wait(
          Future.wait([
            _firestore.collection('users').doc(user.uid).get(),
            _firestore.collection('admins').doc(user.uid).get(),
          ]),
          atlasAttempt,
        );
        atlasAttempt?.check();
        if (!mounted) {
          return;
        }
        final account = docs[0].data() ?? <String, dynamic>{};
        final admin = docs[1].data() ?? <String, dynamic>{};
        final role = account['role'];
        _activeAdmin =
            docs[0].exists &&
            docs[1].exists &&
            (role == 'admin' || role == 'superAdmin') &&
            admin['role'] == role &&
            account['isActive'] == true &&
            admin['isActive'] == true;
        if (!_activeAdmin) {
          throw StateError(
            'This account is not an active administrator account.',
          );
        }
        setState(() {
          _profile = {...account, ...admin};
          final name =
              (admin['fullName'] ?? account['displayName'] ?? user.displayName)
                  ?.toString()
                  .trim() ??
              '';
          _displayName = name.isEmpty ? 'Administrator' : name;
          _isSuperAdmin = role == 'superAdmin';
          _loadingRole = false;
        });
      } catch (error) {
        if (!mounted) {
          return;
        }
        setState(() {
          _loadingRole = false;
          _activeAdmin = false;
          _isSuperAdmin = false;
          _loadError = error is StateError
              ? error.message.toString()
              : 'ATLAS could not load your account. Check your connection and try again.';
        });
      }
    });
  }

  Future<bool?> _confirm(
    String title,
    String message,
    String label, {
    bool logout = false,
  }) => showDialog<bool>(
    context: context,
    barrierDismissible: false,
    barrierColor: Colors.black.withValues(alpha: .32),
    builder: (ctx) => _AtlasMessageDialog(
      icon: logout
          ? AtlasIcons.logout_rounded
          : AtlasIcons.help_outline_rounded,
      color: logout ? _red : AtlasColors.amber,
      title: title,
      message: message,
      primaryLabel: label,
      secondaryLabel: 'CANCEL',
      primaryColor: logout ? _red : _atlasBlue,
      onPrimary: () => Navigator.pop(ctx, true),
      onSecondary: () => Navigator.pop(ctx, false),
    ),
  );
  Future<void> _message(String title, String message, {bool success = false}) =>
      showDialog<void>(
        context: context,
        barrierDismissible: false,
        barrierColor: Colors.black.withValues(alpha: .32),
        builder: (ctx) => _AtlasMessageDialog(
          icon: success
              ? AtlasIcons.check_circle_outline_rounded
              : AtlasIcons.error_outline_rounded,
          color: success ? _green : _red,
          title: title,
          message: message,
          primaryLabel: 'DONE',
          onPrimary: () => Navigator.pop(ctx),
        ),
      );
  Future<void> _changePassword() async {
    return AtlasOperation.run(() async {
      final atlasAttempt = AtlasOperation.current;

      if (_busy || !_activeAdmin) {
        return;
      }
      final passwords = await showDialog<Map<String, String>>(
        context: context,
        barrierDismissible: false,
        barrierColor: Colors.black.withValues(alpha: .32),
        builder: (_) => const _PasswordDialog(),
      );
      atlasAttempt?.check();
      if (!mounted || passwords == null) {
        return;
      }
      final confirmed = await _confirm(
        'Change password?',
        'Update your administrator password? Use the new password the next time you log in.',
        'CONFIRM',
      );
      atlasAttempt?.check();
      if (!mounted || confirmed != true) {
        return;
      }
      setState(() => _changingPassword = true);
      String? failure;
      try {
        final user = _auth.currentUser;
        final email = user?.email;
        if (user == null || email == null || email.isEmpty) {
          throw StateError(
            'Your account has no sign-in email. Please log in again.',
          );
        }
        // Never trim passwords or save them in Firestore.
        final credential = EmailAuthProvider.credential(
          email: email,
          password: passwords['current']!,
        );
        await user.reauthenticateWithCredential(credential);
        atlasAttempt?.check();
        await user.updatePassword(passwords['new']!);
        atlasAttempt?.check();
      } on FirebaseAuthException catch (error) {
        failure = switch (error.code) {
          'wrong-password' ||
          'invalid-credential' ||
          'invalid-login-credentials' => 'The current password is incorrect.',
          'weak-password' || 'password-does-not-meet-requirements' =>
            'The new password does not meet the password requirements.',
          'too-many-requests' =>
            'Too many attempts. Please wait before trying again.',
          'network-request-failed' =>
            'Check your internet connection and try again.',
          'requires-recent-login' ||
          'user-token-expired' ||
          'invalid-user-token' =>
            'Your session has expired. Please log in again.',
          'user-disabled' => 'This administrator account is disabled.',
          _ => 'ATLAS could not change your password. Please try again.',
        };
      } catch (error) {
        failure = error is StateError
            ? error.message.toString()
            : 'ATLAS could not change your password. Please try again.';
      }
      if (!mounted) {
        return;
      }
      setState(() => _changingPassword = false);
      await _message(
        failure == null ? 'Password changed' : 'Something went wrong',
        failure ??
            'Your password was changed successfully. Use your new password when you log in.',
        success: failure == null,
      );
      atlasAttempt?.check();
    });
  }

  Future<void> _confirmLogout() async {
    return AtlasOperation.run(() async {
      final atlasAttempt = AtlasOperation.current;

      if (_busy) {
        return;
      }
      if (_scaffoldKey.currentState?.isEndDrawerOpen ?? false) {
        Navigator.pop(context);
      }
      final confirmed = await _confirm(
        'Log out?',
        'Are you sure you want to end your administrator session?',
        'LOG OUT',
        logout: true,
      );
      atlasAttempt?.check();
      if (!mounted || confirmed != true) {
        return;
      }
      setState(() => _loggingOut = true);
      try {
        await _auth.signOut();
        atlasAttempt?.check();
        if (!mounted) {
          return;
        }
        Navigator.pushNamedAndRemoveUntil(context, '/login', (_) => false);
      } catch (_) {
        if (!mounted) {
          return;
        }
        setState(() => _loggingOut = false);
        await _message(
          'Something went wrong',
          'ATLAS could not log out. Please try again.',
        );
        atlasAttempt?.check();
      }
    });
  }

  @override
  Widget build(BuildContext context) {
    return AdminPageShell(
      title: 'MY ACCOUNT',
      currentPage: null,
      navigationEnabled: !(_busy || _loadingRole),
      child: Stack(
        fit: StackFit.expand,
        children: [
          AtlasDismissibleLayer(
            child: Positioned.fill(
              child: ListView(
                padding: const EdgeInsets.fromLTRB(14, 16, 14, 34),
                children: [
                  if (!_loadingRole && _loadError == null)
                    _buildMainContainer(),
                  if (_loadError != null)
                    _AtlasMessageDialog(
                      icon: AtlasIcons.error_outline_rounded,
                      color: _red,
                      title: 'Something went wrong',
                      message: _loadError!,
                      primaryLabel: 'TRY AGAIN',
                      secondaryLabel: 'LOG OUT',
                      onPrimary: _loadProfile,
                      onSecondary: _confirmLogout,
                    ),
                ],
              ),
            ),
          ),
          if (_busy || _loadingRole)
            AtlasDismissibleLayer(
              child: Positioned.fill(
                child: ColoredBox(
                  color: Colors.black.withValues(alpha: .32),
                  child: _AtlasMessageDialog(
                    icon: AtlasIcons.hourglass_top_rounded,
                    color: _atlasBlue,
                    title: 'Please wait',
                    showProgress: true,
                    message: _changingPassword
                        ? 'ATLAS is securely updating your password.'
                        : _loggingOut
                        ? 'ATLAS is closing your administrator session.'
                        : 'ATLAS is loading your administrator account.',
                  ),
                ),
              ),
            ),
        ],
      ),
    );
  }

  String _value(String field) {
    final value = _profile[field]?.toString().trim() ?? '';
    return value.isEmpty ? 'Not available' : value;
  }

  Widget _detail(String label, String value) => Padding(
    padding: const EdgeInsets.symmetric(vertical: 8),
    child: Row(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        SizedBox(
          width: 105,
          child: Text(
            label,
            style: AtlasText.outfit(
              color: _muted,
              fontSize: 12,
              fontWeight: FontWeight.w700,
            ),
          ),
        ),
        Expanded(
          child: SelectableText(
            value,
            textAlign: TextAlign.right,
            style: AtlasText.poppins(
              color: _atlasBlue,
              fontSize: 12,
              fontWeight: FontWeight.w600,
            ),
          ),
        ),
      ],
    ),
  );
  Widget _buildMainContainer() {
    final words = _displayName
        .split(RegExp(r'\s+'))
        .where((v) => v.isNotEmpty)
        .toList();
    final initials = words.isEmpty
        ? 'A'
        : '${words.first[0]}${words.length > 1 ? words.last[0] : ''}'
              .toUpperCase();
    return Container(
      padding: const EdgeInsets.fromLTRB(19, 22, 19, 20),
      decoration: BoxDecoration(
        color: Colors.white,
        borderRadius: BorderRadius.circular(20),
        boxShadow: [AtlasShadows.surface],
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Column(
            crossAxisAlignment: CrossAxisAlignment.center,
            children: [
              Container(
                width: 76,
                height: 76,
                alignment: Alignment.center,
                decoration: BoxDecoration(
                  color: _atlasBlue,
                  boxShadow: [AtlasShadows.focus],
                  borderRadius: BorderRadius.circular(20),
                ),
                child: Text(
                  initials,
                  style: AtlasText.outfit(
                    color: Colors.white,
                    fontSize: 26,
                    fontWeight: FontWeight.w800,
                  ),
                ),
              ),
              const SizedBox(height: 13),
              Text(
                _displayName,
                textAlign: TextAlign.center,
                style: AtlasText.outfit(
                  color: _atlasBlue,
                  fontSize: 23,
                  fontWeight: FontWeight.w700,
                ),
              ),
              const SizedBox(height: 4),
              Text(
                _value('adminId') == 'Not available'
                    ? _value('accountId')
                    : _value('adminId'),
                style: AtlasText.poppins(
                  color: _muted,
                  fontSize: 10.5,
                  fontWeight: FontWeight.w500,
                ),
              ),
            ],
          ),
          Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              const SizedBox(height: 18),
              const Divider(color: AtlasColors.border),
              _detail('POSITION', _value('position')),
              _detail('EMAIL', _auth.currentUser?.email ?? _value('email')),
              _detail(
                'ROLE',
                _isSuperAdmin ? 'Super Administrator' : 'Administrator',
              ),
              const SizedBox(height: 18),
            ],
          ),
          Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              SizedBox(
                width: double.infinity,
                height: 48,
                child: AtlasActionShell(
                  child: FilledButton.icon(
                    onPressed: _busy ? null : _changePassword,
                    style: FilledButton.styleFrom(
                      backgroundColor: _atlasBlue,
                      foregroundColor: Colors.white,
                      shape: RoundedRectangleBorder(
                        borderRadius: BorderRadius.circular(12),
                      ),
                    ),
                    icon: const AtlasIcon(
                      AtlasIcons.lock_reset_rounded,
                      size: 20,
                    ),
                    label: Text(
                      'CHANGE PASSWORD',
                      style: AtlasText.outfit(
                        fontSize: 10.5,
                        fontWeight: FontWeight.w700,
                      ),
                    ),
                  ),
                ),
              ),
              const SizedBox(height: 10),
              SizedBox(
                width: double.infinity,
                height: 48,
                child: AtlasActionShell(
                  child: FilledButton.icon(
                    onPressed: _busy ? null : _confirmLogout,
                    style: FilledButton.styleFrom(
                      backgroundColor: _red,
                      foregroundColor: Colors.white,
                      shape: RoundedRectangleBorder(
                        borderRadius: BorderRadius.circular(12),
                      ),
                    ),
                    icon: const AtlasIcon(AtlasIcons.logout_rounded, size: 20),
                    label: Text(
                      'LOG OUT',
                      style: AtlasText.outfit(
                        fontSize: 10.5,
                        fontWeight: FontWeight.w700,
                      ),
                    ),
                  ),
                ),
              ),
            ],
          ),
          if (!_isSuperAdmin)
            AtlasAdminRecoveryActions(
              ownerUid: _auth.currentUser?.uid ?? '',
              onReturned: () {
                unawaited(_loadProfile());
              },
            ),
        ],
      ),
    );
  }
}

class _AtlasMessageDialog extends StatelessWidget {
  const _AtlasMessageDialog({
    required this.icon,
    required this.color,
    required this.title,
    required this.message,
    this.primaryLabel,
    this.secondaryLabel,
    this.primaryColor = AtlasColors.primary,
    this.onPrimary,
    this.onSecondary,
    this.showProgress = false,
  });
  final IconData icon;
  final Color color;
  final String title;
  final String message;
  final String? primaryLabel;
  final String? secondaryLabel;
  final Color primaryColor;
  final VoidCallback? onPrimary;
  final VoidCallback? onSecondary;
  final bool showProgress;
  @override
  Widget build(BuildContext context) => AtlasFeedback(
    icon: icon,
    color: color,
    title: title,
    message: message,
    primaryLabel: primaryLabel,
    secondaryLabel: secondaryLabel,
    primaryColor: primaryColor,
    onPrimary: onPrimary,
    onSecondary: onSecondary,
    showProgress: showProgress,
  );
}

class _PasswordDialog extends StatefulWidget {
  const _PasswordDialog();
  @override
  State<_PasswordDialog> createState() => _PasswordDialogState();
}

class _PasswordDialogState extends State<_PasswordDialog> {
  final _form = GlobalKey<FormState>();
  final _current = TextEditingController();
  final _new = TextEditingController();
  final _confirm = TextEditingController();
  final List<bool> _hidden = [true, true, true];
  @override
  void dispose() {
    _current.dispose();
    _new.dispose();
    _confirm.dispose();
    super.dispose();
  }

  Widget _field(
    String label,
    TextEditingController controller,
    int index,
    String? Function(String) validator,
  ) => FormField<String>(
    validator: (_) => validator(controller.text),
    autovalidateMode: AutovalidateMode.onUserInteraction,
    builder: (field) => Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text(
          label,
          style: AtlasText.outfit(
            color: AtlasColors.primary,
            fontSize: 12,
            fontWeight: FontWeight.w700,
          ),
        ),
        const SizedBox(height: 7),
        AtlasFieldShell(
          child: TextField(
            controller: controller,
            obscureText: _hidden[index],
            autocorrect: false,
            enableSuggestions: false,
            onChanged: (value) {
              field.didChange(value);
              if (index == 1) {
                _form.currentState?.validate();
              }
            },
            style: AtlasText.poppins(
              fontSize: 12,
              fontWeight: FontWeight.w600,
              color: AtlasColors.primary,
            ),
            decoration: InputDecoration(
              hintText: 'Enter ${label.toLowerCase()}',
              hintStyle: AtlasText.poppins(
                fontSize: 11.5,
                color: AtlasColors.muted,
              ),
              filled: true,
              fillColor: Colors.white,
              prefixIcon: const AtlasIcon(
                AtlasIcons.lock_outline_rounded,
                color: AtlasColors.primary,
                size: 20,
              ),
              suffixIcon: IconButton(
                onPressed: () =>
                    setState(() => _hidden[index] = !_hidden[index]),
                icon: AtlasIcon(
                  _hidden[index]
                      ? AtlasIcons.visibility_off_outlined
                      : AtlasIcons.visibility_outlined,
                  size: 20,
                ),
              ),
              contentPadding: const EdgeInsets.symmetric(
                horizontal: 14,
                vertical: 15,
              ),
              enabledBorder: OutlineInputBorder(
                borderRadius: BorderRadius.circular(12),
                borderSide: BorderSide(
                  color: field.hasError
                      ? AtlasColors.red
                      : AtlasColors.lightBlue,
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
        if (field.hasError) ...[
          const SizedBox(height: 5),
          Text(
            field.errorText!,
            style: AtlasText.poppins(color: AtlasColors.red, fontSize: 11.5),
          ),
        ],
      ],
    ),
  );
  @override
  Widget build(BuildContext context) => AtlasDialog(
    showCloseButton: false,
    backgroundColor: Colors.white,
    surfaceTintColor: Colors.transparent,
    insetPadding: const EdgeInsets.all(22),
    shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(20)),
    child: ConstrainedBox(
      constraints: const BoxConstraints(maxWidth: 520),
      child: SingleChildScrollView(
        padding: const EdgeInsets.all(22),
        child: Form(
          key: _form,
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Row(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(
                          'CHANGE PASSWORD',
                          style: AtlasText.outfit(
                            color: AtlasColors.primary,
                            fontSize: 20,
                            fontWeight: FontWeight.w700,
                          ),
                        ),
                        const SizedBox(height: 3),
                        Text(
                          'Enter your current password and choose a new password.',
                          style: AtlasText.poppins(
                            color: AtlasColors.muted,
                            fontSize: 11.5,
                            height: 1.45,
                          ),
                        ),
                      ],
                    ),
                  ),
                  const SizedBox(width: 10),
                  IconButton(
                    tooltip: 'Close',
                    onPressed: () {
                      FocusScope.of(context).unfocus();
                      Navigator.pop(context);
                    },
                    style: IconButton.styleFrom(
                      foregroundColor: AtlasColors.primary,
                      backgroundColor: AtlasColors.lightBlue.withValues(
                        alpha: 0.15,
                      ),
                      minimumSize: const Size(40, 40),
                      maximumSize: const Size(40, 40),
                      shape: RoundedRectangleBorder(
                        borderRadius: BorderRadius.circular(12),
                      ),
                    ),
                    icon: const AtlasIcon(AtlasIcons.close_rounded, size: 21),
                  ),
                ],
              ),
              const SizedBox(height: 17),
              const Divider(height: 1, thickness: 1, color: AtlasColors.border),
              const SizedBox(height: 20),
              _field(
                'CURRENT PASSWORD',
                _current,
                0,
                (v) => v.isEmpty ? 'Enter your current password.' : null,
              ),
              const SizedBox(height: 15),
              _field(
                'NEW PASSWORD',
                _new,
                1,
                (v) => v.length < 8 || v.length > 128
                    ? 'Use between 8 and 128 characters.'
                    : v == _current.text
                    ? 'Choose a different password.'
                    : null,
              ),
              const SizedBox(height: 15),
              _field(
                'CONFIRM PASSWORD',
                _confirm,
                2,
                (v) => v.isEmpty
                    ? 'Confirm your new password.'
                    : v != _new.text
                    ? 'Passwords do not match.'
                    : null,
              ),
              const SizedBox(height: 20),
              SizedBox(
                width: double.infinity,
                child: AtlasActionShell(
                  child: FilledButton(
                    onPressed: () {
                      if (_form.currentState!.validate()) {
                        Navigator.pop(context, <String, String>{
                          'current': _current.text,
                          'new': _new.text,
                        });
                      }
                    },
                    style: FilledButton.styleFrom(
                      backgroundColor: AtlasColors.primary,
                      foregroundColor: Colors.white,
                      minimumSize: const Size.fromHeight(52),
                      shape: RoundedRectangleBorder(
                        borderRadius: BorderRadius.circular(12),
                      ),
                    ),
                    child: Text(
                      'SAVE',
                      style: AtlasText.outfit(
                        fontSize: 10.5,
                        fontWeight: FontWeight.w700,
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
  );
}
