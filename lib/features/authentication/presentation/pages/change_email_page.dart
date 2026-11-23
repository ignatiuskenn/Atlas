import '../../../../core/services/atlas_operation.dart';

import 'dart:async';
import 'dart:math' as math;

import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:firebase_auth/firebase_auth.dart';
import 'package:firebase_core/firebase_core.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../../../../core/services/atlas_account_email_service.dart';
import '../../../../core/theme/atlas_design.dart';
import '../../../../core/widgets/atlas_recovery_ui.dart';

import 'package:heroicons/heroicons.dart';

/// Verification changes Authentication first. Firestore mirrors are updated
/// only after a refreshed, verified token confirms the new address.
class ChangeEmailPage extends StatefulWidget {
  const ChangeEmailPage({
    super.key,
    this.initialEmail,
    this.ownerUid,
    this.adminOnly = false,
    this.loginRoute = '/login',
  });
  final String? initialEmail, ownerUid;
  final bool adminOnly;
  final String loginRoute;
  @override
  State<ChangeEmailPage> createState() => _ChangeEmailPageState();
}

class _ChangeEmailPageState extends State<ChangeEmailPage>
    with WidgetsBindingObserver {
  final _form = GlobalKey<FormState>();
  final _currentEmail = TextEditingController();
  final _password = TextEditingController();
  final _newEmail = TextEditingController();
  final _confirmEmail = TextEditingController();
  FirebaseApp? _secondaryApp;
  FirebaseAuth? _auth;
  FirebaseFirestore? _db;
  String? _expectedUid;
  String? _requestedEmail;
  bool _signedInAtOpen = false;
  bool _busy = false;
  bool _sent = false;
  bool _complete = false;
  bool _verifiedInAuth = false;
  String? _message;
  bool _error = false;
  int _cooldown = 0;
  Timer? _timer;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    unawaited(SystemChrome.setEnabledSystemUIMode(SystemUiMode.edgeToEdge));
    final user = FirebaseAuth.instance.currentUser;
    _signedInAtOpen = user != null;
    _expectedUid = user?.uid;
    _currentEmail.text = user?.email ?? widget.initialEmail ?? '';
    if (_signedInAtOpen) {
      _auth = FirebaseAuth.instance;
      _db = FirebaseFirestore.instance;
    }
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.resumed && _sent && !_complete && !_busy) {
      unawaited(_checkVerification(quiet: true));
    }
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    _timer?.cancel();
    _currentEmail.dispose();
    _password.dispose();
    _newEmail.dispose();
    _confirmEmail.dispose();
    // A signed-out recovery flow never signs the primary app into an account.
    final app = _secondaryApp;
    if (app != null) {
      unawaited(_disposeSecondary(app));
    }
    super.dispose();
  }

  Future<void> _disposeSecondary(FirebaseApp app) async {
    try {
      await FirebaseAuth.instanceFor(app: app).signOut();
      await app.delete();
    } catch (_) {
      // Disposal must not report a successful change as a failure.
    }
  }

  void _notice(String message, {bool error = false}) {
    if (mounted) {
      setState(() {
        _message = message;
        _error = error;
      });
    }
  }

  Future<void> _prepareAuth() async {
    return AtlasOperation.run(() async {
      final atlasAttempt = AtlasOperation.current;

      if (_auth != null) {
        return;
      }
      final app = await Firebase.initializeApp(
        name: 'atlas-email-change-${DateTime.now().microsecondsSinceEpoch}',
        options: Firebase.app().options,
      );
      atlasAttempt?.check();
      _secondaryApp = app;
      _auth = FirebaseAuth.instanceFor(app: app);
      _db = FirebaseFirestore.instanceFor(app: app);
      // No persistent copy of a signed-out recovery session's private documents.
      _db!.settings = const Settings(persistenceEnabled: false);
    });
  }

  Future<void> _proveOwnership() async {
    return AtlasOperation.run(() async {
      final atlasAttempt = AtlasOperation.current;

      if (widget.ownerUid != null &&
          FirebaseAuth.instance.currentUser?.uid != widget.ownerUid) {
        throw StateError('Only the account owner can change this email.');
      }
      await _prepareAuth();
      atlasAttempt?.check();
      final auth = _auth!;
      if (_signedInAtOpen) {
        final user = auth.currentUser;
        if (user == null || user.uid != _expectedUid) {
          throw StateError(
            'Your session changed. Close this page and sign in again.',
          );
        }
        await user.reauthenticateWithCredential(
          EmailAuthProvider.credential(
            email: user.email!,
            password: _password.text,
          ),
        );
        atlasAttempt?.check();
      } else {
        final result = await AtlasOperation.wait(
          auth.signInWithEmailAndPassword(
            email: _currentEmail.text.trim(),
            password: _password.text,
          ),
          atlasAttempt,
        );
        atlasAttempt?.check();
        final uid = result.user?.uid;
        if (uid == null || (_expectedUid != null && uid != _expectedUid)) {
          await auth.signOut();
          atlasAttempt?.check();
          throw StateError(
            'Sign in with the account that started this email change.',
          );
        }
        _expectedUid = uid;
      }
      final profile = await AtlasOperation.wait(
        _db!
            .collection('users')
            .doc(_expectedUid)
            .get(const GetOptions(source: Source.server)),
        atlasAttempt,
      );
      atlasAttempt?.check();
      final data = profile.data();
      if (data == null ||
          data['isActive'] != true ||
          !['student', 'admin', 'superAdmin'].contains(data['role']) ||
          (widget.adminOnly && data['role'] != 'admin')) {
        throw StateError('An active, registered ATLAS account is required.');
      }
    });
  }

  void _startCooldown() {
    _timer?.cancel();
    _cooldown = 60;
    _timer = Timer.periodic(const Duration(seconds: 1), (timer) {
      if (!mounted || _cooldown <= 1) {
        timer.cancel();
        if (mounted) {
          setState(() => _cooldown = 0);
        }
      } else {
        setState(() => _cooldown--);
      }
    });
  }

  Future<void> _send() async {
    return AtlasOperation.run(() async {
      final atlasAttempt = AtlasOperation.current;

      if (_busy || !_form.currentState!.validate()) {
        return;
      }
      FocusScope.of(context).unfocus();
      setState(() {
        _busy = true;
        _message = null;
      });
      try {
        await _proveOwnership();
        atlasAttempt?.check();
        final email = _newEmail.text.trim().toLowerCase();
        await _auth!.currentUser!.verifyBeforeUpdateEmail(
          email,
          ActionCodeSettings(
            url:
                'https://atlas-9b49e-registration.web.app/'
                'atlas-registration-return.html?flow=change-email',
            handleCodeInApp: false,
          ),
        );
        atlasAttempt?.check();
        if (!mounted) {
          return;
        }
        _requestedEmail = email;
        setState(() => _sent = true);
        _startCooldown();
        _notice(
          'A change email link has been sent to $email. Check your inbox or spam folder.',
        );
      } catch (error) {
        _showError(error);
      } finally {
        if (mounted) {
          setState(() => _busy = false);
        }
      }
    });
  }

  Future<void> _checkVerification({bool quiet = false}) async {
    return AtlasOperation.run(() async {
      final atlasAttempt = AtlasOperation.current;

      if (_busy || !_sent || _complete || _requestedEmail == null) {
        return;
      }
      setState(() {
        _busy = true;
        _message = null;
      });
      try {
        final auth = _auth!;
        if (_signedInAtOpen &&
            auth.currentUser != null &&
            auth.currentUser!.uid != _expectedUid) {
          throw StateError(
            'Your session changed. Close this page and sign in again.',
          );
        }
        // Email changes may revoke the old session. Signing in with the NEW
        // address gives us fresh credentials without relying on the old token.
        if (_password.text.isEmpty) {
          throw StateError(
            'Enter your current password to finish the email change.',
          );
        }
        User? user;
        try {
          user = (await AtlasOperation.wait(
            auth.signInWithEmailAndPassword(
              email: _requestedEmail!,
              password: _password.text,
            ),
            atlasAttempt,
          )).user;
          atlasAttempt?.check();
        } on FirebaseAuthException catch (error) {
          if (const [
            'invalid-credential',
            'wrong-password',
            'user-not-found',
            'invalid-login-credentials',
          ].contains(error.code)) {
            _notice(
              'Open the change email link, then return to ATLAS.',
              error: !quiet,
            );
            return;
          }
          rethrow;
        }
        // Never synchronize a different account, even if its email/password work.
        if (user == null || user.uid != _expectedUid) {
          await auth.signOut();
          atlasAttempt?.check();
          throw StateError(
            'The verified email belongs to a different account. '
            'Sign in with the account that started this change.',
          );
        }
        await AtlasOperation.wait(user.reload(), atlasAttempt);
        atlasAttempt?.check();
        user = auth.currentUser;
        if (user == null ||
            user.uid != _expectedUid ||
            !user.emailVerified ||
            user.email?.trim().toLowerCase() != _requestedEmail) {
          throw StateError(
            'Complete verification of the new email address first.',
          );
        }
        _verifiedInAuth = true;
        await AtlasAccountEmailService.synchronize(auth: auth, firestore: _db!);
        atlasAttempt?.check();
        _password.clear();
        _timer?.cancel();
        if (!mounted) {
          return;
        }
        setState(() => _complete = true);
        _notice('Your email has been changed to $_requestedEmail.');
      } catch (error) {
        _showError(error);
      } finally {
        if (mounted) {
          setState(() => _busy = false);
        }
      }
    });
  }

  void _goBack() {
    if (_busy) {
      return;
    }
    FocusManager.instance.primaryFocus?.unfocus();
    if (Navigator.of(context).canPop()) {
      Navigator.of(context).pop();
    } else {
      Navigator.of(
        context,
      ).pushNamedAndRemoveUntil(widget.loginRoute, (_) => false);
    }
  }

  void _showError(Object error) {
    final String message;
    if (error is FirebaseAuthException) {
      message = switch (error.code) {
        'wrong-password' ||
        'invalid-credential' ||
        'invalid-login-credentials' ||
        'user-not-found' => 'Check your current email and password.',
        'email-already-in-use' ||
        'credential-already-in-use' ||
        'account-exists-with-different-credential' =>
          'That email is already used by another account. Choose a different email.',
        'invalid-email' => 'Enter a valid email address.',
        'user-disabled' => 'This account is disabled.',
        'too-many-requests' => 'Please wait before trying again.',
        'network-request-failed' => 'Check your connection and try again.',
        'requires-recent-login' => 'Sign in again and retry.',
        'unauthorized-continue-uri' =>
          'The email return domain is not authorized.',
        _ => 'The email change could not be completed. Please try again.',
      };
    } else if (error is FirebaseException) {
      message = _verifiedInAuth
          ? 'Your email is verified. Retry saving your profile.'
          : 'Unable to access your account. Please try again.';
    } else if (error is StateError) {
      message = error.message;
    } else {
      message = 'Please try again.';
    }
    _notice(message, error: true);
  }

  String? _validateEmail(String? value) {
    return RegExp(r'^[^@\s]+@[^@\s]+\.[^@\s]+$').hasMatch((value ?? '').trim())
        ? null
        : 'Enter a valid email address.';
  }

  @override
  Widget build(BuildContext context) => _ChangeEmailSurface(
    title: 'Change email',
    subtitle: 'Enter your current password and verify your new email.',
    busy: _busy,
    loadingMessage: _sent
        ? 'Checking your email.'
        : 'Sending your change email link.',
    notice: _message == null
        ? null
        : AtlasRecoveryNotice(
            title: _error
                ? 'Unable to complete change'
                : _complete
                ? 'Email changed'
                : 'Check your email',
            message: _message!,
            color: _error
                ? AtlasColors.red
                : _complete
                ? AtlasColors.green
                : AtlasColors.blue,
            icon: _error
                ? HeroIcons.exclamationCircle
                : _complete
                ? HeroIcons.checkCircle
                : HeroIcons.envelope,
          ),
    onCloseNotice: () => setState(() => _message = null),
    onNoticePrimary: _complete
        ? _goBack
        : () => setState(() => _message = null),
    noticePrimaryLabel: _complete ? 'Done' : 'OK',
    onBack: _goBack,
    child: Form(
      key: _form,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          const Divider(height: 1, thickness: 0.7, color: AtlasColors.border),
          const SizedBox(height: 20),
          AtlasRecoveryField(
            label: 'Current email',
            controller: _currentEmail,
            enabled: !_busy,
            readOnly: _signedInAtOpen || _sent || _complete,
            validator: _validateEmail,
          ),
          if (!_complete)
            AtlasRecoveryField(
              label: 'Current password',
              controller: _password,
              enabled: !_busy,
              password: true,
              validator: (value) =>
                  (value ?? '').isEmpty ? 'Enter your current password.' : null,
            ),
          AtlasRecoveryField(
            label: 'New email',
            controller: _newEmail,
            enabled: !_busy,
            readOnly: _sent || _complete,
            validator: (value) {
              final invalid = _validateEmail(value);
              if (invalid != null) {
                return invalid;
              }
              return value!.trim().toLowerCase() ==
                      _currentEmail.text.trim().toLowerCase()
                  ? 'Choose a different email address.'
                  : null;
            },
          ),
          AtlasRecoveryField(
            label: 'Confirm new email',
            controller: _confirmEmail,
            enabled: !_busy,
            readOnly: _sent || _complete,
            validator: (value) =>
                (value ?? '').trim().toLowerCase() ==
                    _newEmail.text.trim().toLowerCase()
                ? null
                : 'The email addresses do not match.',
          ),
          if (!_sent)
            AtlasRecoveryButton(
              label: 'Send change email link',
              onPressed: _busy ? null : _send,
            ),
          if (_sent && !_complete && !_verifiedInAuth) ...[
            AtlasRecoveryButton(
              label: _cooldown > 0
                  ? 'Resend in ${_cooldown}s'
                  : 'Resend change email link',
              onPressed: _busy || _cooldown > 0 ? null : _send,
            ),
            const SizedBox(height: 12),
            Text(
              'Your email will be checked when you return to ATLAS.',
              textAlign: TextAlign.center,
              style: AtlasText.poppins(color: AtlasColors.muted, fontSize: 12),
            ),
          ],
          if (_verifiedInAuth && !_complete)
            AtlasRecoveryButton(
              label: 'Retry profile update',
              onPressed: _busy ? null : () => _checkVerification(),
            ),
          if (_complete) AtlasRecoveryButton(label: 'Done', onPressed: _goBack),
        ],
      ),
    ),
  );
}

class _ChangeEmailSurface extends StatefulWidget {
  const _ChangeEmailSurface({
    required this.title,
    required this.subtitle,
    required this.onBack,
    required this.busy,
    required this.child,
    this.loadingMessage = 'Please wait.',
    this.notice,
    this.onCloseNotice,
    this.onNoticePrimary,
    this.noticePrimaryLabel = 'OK',
  });
  final String title;
  final String subtitle;
  final VoidCallback onBack;
  final bool busy;
  final String loadingMessage;
  final AtlasRecoveryNotice? notice;
  final VoidCallback? onCloseNotice;
  final VoidCallback? onNoticePrimary;
  final String noticePrimaryLabel;
  final Widget child;

  @override
  State<_ChangeEmailSurface> createState() => _ChangeEmailSurfaceState();
}

class _ChangeEmailSurfaceState extends State<_ChangeEmailSurface> {
  bool _hideProgress = false;

  @override
  void didUpdateWidget(_ChangeEmailSurface oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.busy != widget.busy) {
      _hideProgress = false;
    }
  }

  @override
  Widget build(BuildContext context) {
    final notice = widget.notice;
    return AnnotatedRegion<SystemUiOverlayStyle>(
      value: const SystemUiOverlayStyle(
        statusBarColor: Colors.transparent,
        statusBarIconBrightness: Brightness.light,
        statusBarBrightness: Brightness.dark,
        systemNavigationBarColor: Colors.white,
        systemNavigationBarIconBrightness: Brightness.dark,
        systemNavigationBarDividerColor: Colors.transparent,
        systemNavigationBarContrastEnforced: false,
      ),
      child: PopScope(
        canPop: !widget.busy,
        child: Scaffold(
          backgroundColor: AtlasColors.background,
          body: Stack(
            fit: StackFit.expand,
            children: [
              _background(context),
              Padding(
                padding: EdgeInsets.only(
                  top: MediaQuery.paddingOf(context).top + 94,
                ),
                child: AbsorbPointer(
                  absorbing: widget.busy,
                  child: SafeArea(
                    top: false,
                    child: SingleChildScrollView(
                      keyboardDismissBehavior:
                          ScrollViewKeyboardDismissBehavior.onDrag,
                      padding: const EdgeInsets.fromLTRB(14, 14, 14, 36),
                      child: Center(
                        child: ConstrainedBox(
                          constraints: const BoxConstraints(maxWidth: 520),
                          child: Container(
                            padding: const EdgeInsets.all(24),
                            decoration: BoxDecoration(
                              color: Colors.white,
                              borderRadius: BorderRadius.circular(20),
                              boxShadow: const [AtlasShadows.surface],
                            ),
                            child: Column(
                              crossAxisAlignment: CrossAxisAlignment.stretch,
                              children: [
                                Text(
                                  widget.title,
                                  style: AtlasText.outfit(
                                    color: AtlasColors.primary,
                                    fontSize: 24,
                                  ),
                                ),
                                const SizedBox(height: 8),
                                Text(
                                  widget.subtitle,
                                  style: AtlasText.poppins(
                                    color: AtlasColors.muted,
                                    height: 1.6,
                                  ),
                                ),
                                const SizedBox(height: 24),
                                widget.child,
                              ],
                            ),
                          ),
                        ),
                      ),
                    ),
                  ),
                ),
              ),
              _header(context),
              if (widget.busy && !_hideProgress)
                _ChangeEmailMessage(
                  notice: AtlasRecoveryNotice(
                    title: 'Please wait',
                    message: widget.loadingMessage,
                    icon: HeroIcons.arrowPath,
                  ),
                  loading: true,
                  onClose: () => setState(() => _hideProgress = true),
                ),
              if (!widget.busy && notice != null)
                _ChangeEmailMessage(
                  notice: notice,
                  onClose: widget.onCloseNotice ?? () {},
                  onPrimary: widget.onNoticePrimary ?? widget.onCloseNotice,
                  primaryLabel: widget.noticePrimaryLabel,
                ),
            ],
          ),
        ),
      ),
    );
  }

  Widget _background(BuildContext context) => Positioned(
    top: 0,
    left: 0,
    right: 0,
    child: IgnorePointer(
      child: SizedBox(
        height: MediaQuery.paddingOf(context).top + 275,
        child: const Stack(
          fit: StackFit.expand,
          children: [
            DecoratedBox(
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
                  stops: [0.00, 0.30, 0.42, 0.55, 0.67, 0.78, 0.90, 1.00],
                ),
              ),
            ),
            CustomPaint(
              painter: _ChangeEmailHeaderPainter(color: AtlasColors.lightBlue),
            ),
          ],
        ),
      ),
    ),
  );
  Widget _header(BuildContext context) => Positioned(
    top: MediaQuery.paddingOf(context).top + 20,
    left: 14,
    right: 18,
    child: Row(
      children: [
        IconButton(
          tooltip: 'Back',
          onPressed: widget.busy ? null : widget.onBack,
          style: IconButton.styleFrom(
            foregroundColor: Colors.white,
            disabledForegroundColor: Colors.white54,
          ),
          icon: const HeroIcon(
            HeroIcons.arrowLeft,
            color: Colors.white,
            size: 22,
          ),
        ),
        const SizedBox(width: 5),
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
                'Change Email',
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
      ],
    ),
  );
}

class _ChangeEmailMessage extends StatelessWidget {
  const _ChangeEmailMessage({
    required this.notice,
    required this.onClose,
    this.onPrimary,
    this.primaryLabel = 'OK',
    this.loading = false,
  });
  final AtlasRecoveryNotice notice;
  final VoidCallback onClose;
  final VoidCallback? onPrimary;
  final String primaryLabel;
  final bool loading;

  @override
  Widget build(BuildContext context) => Positioned.fill(
    child: ColoredBox(
      color: Colors.black.withValues(alpha: .32),
      child: SafeArea(
        child: Center(
          child: AtlasFeedback(
            icon: loading
                ? AtlasIcons.hourglass_top_rounded
                : notice.color == AtlasColors.red
                ? AtlasIcons.error_outline_rounded
                : notice.color == AtlasColors.green
                ? AtlasIcons.check_circle_outline_rounded
                : AtlasIcons.info_outline_rounded,
            color: notice.color,
            title: notice.title,
            message: notice.message,
            showProgress: loading,
            onClose: onClose,
            onCancel: loading
                ? () {
                    AtlasOperation.cancelAll();
                    onClose();
                  }
                : null,
            primaryLabel: loading ? null : primaryLabel,
            onPrimary: onPrimary ?? onClose,
          ),
        ),
      ),
    ),
  );
}

class _ChangeEmailHeaderPainter extends CustomPainter {
  const _ChangeEmailHeaderPainter({required this.color});
  final Color color;
  @override
  void paint(Canvas canvas, Size size) {
    const radius = 17.0;
    final width = math.sqrt(3) * radius;
    final spacing = radius * 1.5;
    final bounds = Offset.zero & size;
    canvas.saveLayer(bounds, Paint());
    final paint = Paint()
      ..style = PaintingStyle.stroke
      ..strokeWidth = 1
      ..color = color.withValues(alpha: 0.22);
    var row = 0;
    for (double y = -radius; y <= size.height + radius; y += spacing) {
      final offset = row.isOdd ? width / 2 : 0.0;
      for (double x = -width; x <= size.width + width; x += width) {
        canvas.drawPath(_hexagon(Offset(x + offset, y), radius), paint);
      }
      row++;
    }
    final horizontalFade = Paint()
      ..blendMode = BlendMode.dstIn
      ..shader = const LinearGradient(
        begin: Alignment.centerLeft,
        end: Alignment.centerRight,
        colors: [Color(0x00FFFFFF), Color(0xB8FFFFFF), Colors.white],
        stops: [0.0, 0.42, 1.0],
      ).createShader(bounds);
    canvas.drawRect(bounds, horizontalFade);
    final verticalFade = Paint()
      ..blendMode = BlendMode.dstIn
      ..shader = const LinearGradient(
        begin: Alignment.topCenter,
        end: Alignment.bottomCenter,
        colors: [
          Colors.white,
          Color(0xE6FFFFFF),
          Color(0x8AFFFFFF),
          Color(0x00FFFFFF),
        ],
        stops: [0.0, 0.35, 0.68, 1.0],
      ).createShader(bounds);
    canvas.drawRect(bounds, verticalFade);
    canvas.restore();
  }

  Path _hexagon(Offset center, double radius) {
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
    return path..close();
  }

  @override
  bool shouldRepaint(covariant _ChangeEmailHeaderPainter oldDelegate) {
    return oldDelegate.color != color;
  }
}
