import 'package:cloud_firestore/cloud_firestore.dart';
import '../../../../core/services/atlas_operation.dart';

import 'dart:async';
import 'dart:math' as math;

import 'package:firebase_auth/firebase_auth.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:heroicons/heroicons.dart';

import '../../../../core/services/atlas_password_reset_return_service.dart';
import '../../../../core/theme/atlas_design.dart';
import '../../../../core/widgets/atlas_recovery_ui.dart';

class ForgotPasswordPage extends StatefulWidget {
  const ForgotPasswordPage({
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
  State<ForgotPasswordPage> createState() => _ForgotPasswordPageState();
}

class _ForgotPasswordPageState extends State<ForgotPasswordPage>
    with WidgetsBindingObserver {
  final _form = GlobalKey<FormState>();
  final _email = TextEditingController();
  final _returnService = AtlasPasswordResetReturnService.instance;
  StreamSubscription<void>? _returnSubscription;
  Future<void> _restoreQueue = Future<void>.value();
  bool _sending = false;
  String? _completedLoginRoute;
  bool _sent = false;
  bool _completed = false;
  AtlasRecoveryNotice? _notice;
  int _cooldown = 0;
  Timer? _timer;

  @override
  void initState() {
    super.initState();
    _email.text = widget.initialEmail ?? '';
    WidgetsBinding.instance.addObserver(this);
    unawaited(SystemChrome.setEnabledSystemUIMode(SystemUiMode.edgeToEdge));
    _returnSubscription = _returnService.returns.listen(
      (_) => _restoreReturn(),
    );
    WidgetsBinding.instance.addPostFrameCallback((_) => _restoreReturn());
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.resumed) {
      _restoreReturn();
    }
  }

  void _restoreReturn() {
    _restoreQueue = _restoreQueue
        .then((_) async {
          if (!mounted) {
            return;
          }
          final pending = await _returnService.read();
          if (widget.ownerUid != null && pending?.ownerUid != widget.ownerUid) {
            return;
          }
          final receipt = await _returnService.consumeCompletedReturn();
          if (!mounted || receipt == null) {
            return;
          }
          _timer?.cancel();
          _email.text = receipt.email;
          setState(() {
            _completedLoginRoute = receipt.loginRoute;
            _completed = true;
            _cooldown = 0;
            _notice = const AtlasRecoveryNotice(
              title: 'Password reset complete',
              message: 'You can now sign in with your new password.',
              color: AtlasColors.green,
              icon: HeroIcons.checkCircle,
            );
          });
        })
        .catchError((Object _) {
          // A missing local receipt is not evidence that a password was changed.
        });
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    unawaited(_returnSubscription?.cancel());
    _timer?.cancel();
    _email.dispose();
    super.dispose();
  }

  void _goBack() {
    if (_sending) {
      return;
    }
    FocusManager.instance.primaryFocus?.unfocus();
    if (Navigator.of(context).canPop()) {
      Navigator.of(context).pop();
    } else {
      Navigator.of(context).pushNamedAndRemoveUntil(
        _completedLoginRoute ?? widget.loginRoute,
        (_) => false,
      );
    }
  }

  Future<void> _goToLogin() async {
    FocusManager.instance.primaryFocus?.unfocus();
    final route = _completedLoginRoute ?? widget.loginRoute;
    if (route == '/admin-login') {
      await FirebaseAuth.instance.signOut();
    }
    if (!mounted) {
      return;
    }
    Navigator.of(context).pushNamedAndRemoveUntil(route, (_) => false);
  }

  String? _validateEmail(String? value) {
    final text = (value ?? '').trim();
    return RegExp(r'^[^@\s]+@[^@\s]+\.[^@\s]+$').hasMatch(text)
        ? null
        : 'Enter a valid email address.';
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

      if (_sending ||
          _cooldown > 0 ||
          !(_form.currentState?.validate() ?? false)) {
        return;
      }
      FocusManager.instance.primaryFocus?.unfocus();
      final email = _email.text.trim().toLowerCase();
      setState(() {
        _sending = true;
        _notice = null;
      });
      try {
        if (widget.ownerUid != null) {
          final user = FirebaseAuth.instance.currentUser;
          if (user == null || user.uid != widget.ownerUid) {
            throw StateError('Your session changed. Sign in again.');
          }
          final profile = await FirebaseFirestore.instance
              .collection('users')
              .doc(user.uid)
              .get(const GetOptions(source: Source.server));
          if (FirebaseAuth.instance.currentUser?.uid != user.uid ||
              (widget.adminOnly && profile.data()?['role'] != 'admin') ||
              profile.data()?['isActive'] != true ||
              user.email?.trim().toLowerCase() != email) {
            throw StateError(
              'Only your own administrator email can be used here.',
            );
          }
        }
        final requestId = _returnService.newRequestId();
        final returnUrl = Uri.https(
          'atlas-9b49e-registration.web.app',
          '/atlas-registration-return.html',
          {'flow': 'password-reset', 'requestId': requestId},
        );
        await AtlasOperation.wait(
          FirebaseAuth.instance.sendPasswordResetEmail(
            email: email,
            actionCodeSettings: ActionCodeSettings(
              url: returnUrl.toString(),
              handleCodeInApp: false,
            ),
          ),
          atlasAttempt,
        );
        atlasAttempt?.check();
        await _returnService.saveSent(
          email: email,
          requestId: requestId,
          loginRoute: widget.loginRoute,
          ownerUid: widget.ownerUid,
        );
        atlasAttempt?.check();
        if (!mounted) {
          return;
        }
        _startCooldown();
        setState(() {
          _sent = true;
          _completed = false;
          _notice = AtlasRecoveryNotice(
            title: 'Reset link sent',
            message:
                'A reset link has been sent to $email. Check your inbox or spam folder.',
            color: AtlasColors.blue,
          );
        });
      } on FirebaseAuthException catch (error) {
        if (mounted) {
          setState(
            () => _notice = AtlasRecoveryNotice(
              title: 'Unable to send link',
              message: _authMessage(error),
              color: AtlasColors.red,
              icon: HeroIcons.exclamationCircle,
            ),
          );
        }
      } catch (error) {
        if (mounted) {
          setState(
            () => _notice = AtlasRecoveryNotice(
              title: 'Unable to send link',
              message: error is StateError
                  ? error.message.toString()
                  : 'Please try again.',
              color: AtlasColors.red,
              icon: HeroIcons.exclamationCircle,
            ),
          );
        }
      } finally {
        if (mounted) {
          setState(() => _sending = false);
          _restoreReturn();
        }
      }
    });
  }

  String _authMessage(FirebaseAuthException error) => switch (error.code) {
    'invalid-email' => 'Enter a valid email address.',
    'network-request-failed' => 'Check your connection and try again.',
    'too-many-requests' => 'Please wait before trying again.',
    'user-disabled' => 'Contact an administrator about this account.',
    'user-not-found' => 'Check the email address and try again.',
    'unauthorized-continue-uri' => 'The email return domain is not authorized.',
    _ => 'The reset link could not be sent. Please try again.',
  };

  @override
  Widget build(BuildContext context) => _ForgotPasswordSurface(
    title: 'Forgot password',
    subtitle: 'Enter the email registered with your ATLAS account.',
    busy: _sending,
    loadingMessage: 'Sending your reset link.',
    notice: _notice,
    onCloseNotice: () => setState(() => _notice = null),
    onNoticePrimary: _completed
        ? _goToLogin
        : () => setState(() => _notice = null),
    noticePrimaryLabel: _completed ? 'Go to login' : 'OK',
    onBack: _goBack,
    child: Form(
      key: _form,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          const Divider(height: 1, thickness: 0.7, color: AtlasColors.border),
          const SizedBox(height: 20),
          AtlasRecoveryField(
            label: 'Email',
            hint: 'Enter your email',
            controller: _email,
            enabled: !_sending,
            readOnly: widget.ownerUid != null,
            validator: _validateEmail,
          ),
          AtlasRecoveryButton(
            label: _cooldown > 0
                ? 'Resend in ${_cooldown}s'
                : _sent
                ? 'Resend reset link'
                : 'Send reset link',
            onPressed: _sending || _cooldown > 0 ? null : _send,
          ),
          const SizedBox(height: 12),
          AtlasRecoveryButton(
            label: 'Back to login',
            outlined: true,
            onPressed: _sending ? null : _goBack,
          ),
        ],
      ),
    ),
  );
}

class _ForgotPasswordSurface extends StatefulWidget {
  const _ForgotPasswordSurface({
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
  State<_ForgotPasswordSurface> createState() => _ForgotPasswordSurfaceState();
}

class _ForgotPasswordSurfaceState extends State<_ForgotPasswordSurface> {
  bool _hideProgress = false;

  @override
  void didUpdateWidget(_ForgotPasswordSurface oldWidget) {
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
                _ForgotPasswordMessage(
                  notice: AtlasRecoveryNotice(
                    title: 'Please wait',
                    message: widget.loadingMessage,
                    icon: HeroIcons.arrowPath,
                  ),
                  loading: true,
                  onClose: () => setState(() => _hideProgress = true),
                ),
              if (!widget.busy && notice != null)
                _ForgotPasswordMessage(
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
              painter: _ForgotHeaderPainter(color: AtlasColors.lightBlue),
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
                'Forgot Password',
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

class _ForgotPasswordMessage extends StatelessWidget {
  const _ForgotPasswordMessage({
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

class _ForgotHeaderPainter extends CustomPainter {
  const _ForgotHeaderPainter({required this.color});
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
  bool shouldRepaint(covariant _ForgotHeaderPainter oldDelegate) {
    return oldDelegate.color != color;
  }
}
