import '../../../../core/services/atlas_operation.dart';
import 'dart:async';

import 'package:firebase_auth/firebase_auth.dart';
import 'package:flutter/material.dart';

import '../../../../core/theme/atlas_design.dart';

/// Creates or resumes a pending email/password account. No Firestore profile,
/// eligibility claim, attendance record or Cloud Function is created here.
class StudentEmailVerificationPage extends StatefulWidget {
  const StudentEmailVerificationPage({
    required this.email,
    required this.password,
    required this.createAccount,
    super.key,
  });

  final String email;
  // Used in memory for authentication only. Never written to disk or Firestore.
  final String password;
  final bool createAccount;

  @override
  State<StudentEmailVerificationPage> createState() =>
      _StudentEmailVerificationPageState();
}

class _StudentEmailVerificationPageState
    extends State<StudentEmailVerificationPage>
    with WidgetsBindingObserver {
  final FirebaseAuth _auth = FirebaseAuth.instance;
  String? _uid;
  String? _error;
  String _message = 'Preparing email verification…';
  bool _busy = true;
  bool _ready = false;
  bool _completed = false;
  bool _checking = false;
  DateTime? _resendAllowedAt;
  Timer? _countdown;

  String get _email => widget.email.trim().toLowerCase();
  int get _secondsRemaining {
    final until = _resendAllowedAt;
    if (until == null) {
      return 0;
    }
    final milliseconds = until.difference(DateTime.now()).inMilliseconds;
    return milliseconds <= 0 ? 0 : (milliseconds / 1000).ceil();
  }

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    unawaited(_prepare());
  }

  void _startCooldown(Duration duration) {
    _countdown?.cancel();
    _resendAllowedAt = DateTime.now().add(duration);
    _countdown = Timer.periodic(const Duration(seconds: 1), (timer) {
      if (!mounted || _secondsRemaining == 0) {
        timer.cancel();
      }
      if (mounted) {
        setState(() {});
      }
    });
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    // Check once after the student returns from their email app. No polling.
    if (state == AppLifecycleState.resumed && _ready && !_busy) {
      unawaited(_checkVerification(quiet: true));
    }
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    _countdown?.cancel();
    if (!_completed && _uid != null && _auth.currentUser?.uid == _uid) {
      unawaited(_auth.signOut());
    }
    super.dispose();
  }

  Future<void> _prepare() async {
    return AtlasOperation.run(() async {
      final atlasAttempt = AtlasOperation.current;

      setState(() {
        _busy = true;
        _error = null;
      });
      try {
        User? user;
        if (widget.createAccount) {
          // Always authenticate the entered credentials, including on retry.
          // An existing session alone must not authorize a different form.
          try {
            user = (await AtlasOperation.wait(
              _auth.createUserWithEmailAndPassword(
                email: _email,
                password: widget.password,
              ),
              atlasAttempt,
            )).user;
            atlasAttempt?.check();
          } on FirebaseAuthException catch (error) {
            if (error.code != 'email-already-in-use') {
              rethrow;
            }
            user = (await AtlasOperation.wait(
              _auth.signInWithEmailAndPassword(
                email: _email,
                password: widget.password,
              ),
              atlasAttempt,
            )).user;
            atlasAttempt?.check();
          }
        } else {
          user = _auth.currentUser;
          if (user == null || user.email?.trim().toLowerCase() != _email) {
            throw FirebaseAuthException(code: 'user-token-expired');
          }
        }
        if (user == null || user.email?.trim().toLowerCase() != _email) {
          throw FirebaseAuthException(code: 'user-token-expired');
        }
        _uid = user.uid;
        await AtlasOperation.wait(user.reload(), atlasAttempt);
        atlasAttempt?.check();
        final current = _auth.currentUser;
        if (current == null || current.uid != _uid) {
          throw FirebaseAuthException(code: 'user-token-expired');
        }
        if (current.emailVerified) {
          await _finish(current);
          atlasAttempt?.check();
          return;
        }
        _ready = true;
        // Firebase applies its own server-side throttling as well.
        await AtlasOperation.wait(
          current.sendEmailVerification(),
          atlasAttempt,
        );
        atlasAttempt?.check();
        _startCooldown(const Duration(seconds: 60));
        _message =
            'A verification link was sent to $_email. '
            'Open it, then return to ATLAS. Check spam if it is missing.';
      } on FirebaseAuthException catch (error) {
        _error = _authMessage(error);
      } catch (_) {
        _error =
            'Email verification could not be started. Check your connection and retry.';
      } finally {
        if (mounted && !_completed) {
          setState(() => _busy = false);
        }
      }
    });
  }

  Future<void> _finish(User user) async {
    return AtlasOperation.run(() async {
      final atlasAttempt = AtlasOperation.current;

      if (user.uid != _uid ||
          !user.emailVerified ||
          user.email?.trim().toLowerCase() != _email) {
        throw FirebaseAuthException(code: 'user-token-expired');
      }
      // Reload updates User.emailVerified; a fresh token updates security rules.
      await AtlasOperation.wait(user.getIdToken(true), atlasAttempt);
      atlasAttempt?.check();
      if (!mounted) {
        return;
      }
      _completed = true;
      // Re-enable PopScope before popping this route programmatically.
      setState(() => _busy = false);
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted) {
          Navigator.of(context).pop(true);
        }
      });
    });
  }

  Future<void> _checkVerification({bool quiet = false}) async {
    return AtlasOperation.run(() async {
      final atlasAttempt = AtlasOperation.current;

      if (_busy || _checking || !_ready || _completed) {
        return;
      }
      _checking = true;
      setState(() {
        _busy = true;
        _error = null;
      });
      try {
        final user = _auth.currentUser;
        if (user == null || user.uid != _uid) {
          throw FirebaseAuthException(code: 'user-token-expired');
        }
        await AtlasOperation.wait(user.reload(), atlasAttempt);
        atlasAttempt?.check();
        final current = _auth.currentUser;
        if (current == null || current.uid != _uid) {
          throw FirebaseAuthException(code: 'user-token-expired');
        }
        if (current.emailVerified) {
          await _finish(current);
          atlasAttempt?.check();
        } else if (!quiet) {
          _error =
              'Your email is not verified yet. Open the newest verification link, then try again.';
        }
      } on FirebaseAuthException catch (error) {
        _error = _authMessage(error);
      } catch (_) {
        _error =
            'Could not check verification. Check your connection and retry.';
      } finally {
        _checking = false;
        if (mounted && !_completed) {
          setState(() => _busy = false);
        }
      }
    });
  }

  Future<void> _resend() async {
    return AtlasOperation.run(() async {
      final atlasAttempt = AtlasOperation.current;

      if (_busy || _secondsRemaining > 0) {
        return;
      }
      setState(() {
        _busy = true;
        _error = null;
      });
      try {
        final user = _auth.currentUser;
        if (user == null || user.uid != _uid) {
          throw FirebaseAuthException(code: 'user-token-expired');
        }
        await AtlasOperation.wait(user.reload(), atlasAttempt);
        atlasAttempt?.check();
        final current = _auth.currentUser;
        if (current == null || current.uid != _uid) {
          throw FirebaseAuthException(code: 'user-token-expired');
        }
        if (current.emailVerified) {
          await _finish(current);
          atlasAttempt?.check();
          return;
        }
        await AtlasOperation.wait(
          current.sendEmailVerification(),
          atlasAttempt,
        );
        atlasAttempt?.check();
        _startCooldown(const Duration(seconds: 60));
        _message =
            'A new verification link was sent to $_email. Use the newest email.';
      } on FirebaseAuthException catch (error) {
        if (error.code == 'too-many-requests') {
          _startCooldown(const Duration(minutes: 2));
        }
        _error = _authMessage(error);
      } catch (_) {
        _error = 'Could not resend the email. Check your connection and retry.';
      } finally {
        if (mounted && !_completed) {
          setState(() => _busy = false);
        }
      }
    });
  }

  String _authMessage(FirebaseAuthException error) {
    switch (error.code) {
      case 'invalid-credential':
      case 'wrong-password':
        return 'This email already has an account. Enter its correct password, or reset the password from Login.';
      case 'invalid-email':
        return 'Enter a valid email address.';
      case 'weak-password':
        return 'Choose a stronger password with at least 8 characters.';
      case 'user-disabled':
        return 'This account is disabled. Contact an administrator.';
      case 'too-many-requests':
        return 'Too many requests. Wait a few minutes before trying again.';
      case 'network-request-failed':
        return 'Connect to the internet to verify your email.';
      case 'operation-not-allowed':
        return 'Email/password authentication is not enabled for this project.';
      case 'user-token-expired':
        return 'Your verification session expired. Go back and enter your details again.';
      default:
        return 'Firebase could not complete verification. Please try again.';
    }
  }

  @override
  Widget build(BuildContext context) => PopScope(
    canPop: !_busy,
    child: Scaffold(
      backgroundColor: AtlasColors.background,
      appBar: AppBar(
        backgroundColor: AtlasColors.primary,
        foregroundColor: Colors.white,
        title: Text(
          'Verify email',
          style: AtlasText.outfit(fontSize: 18, color: Colors.white),
        ),
      ),
      body: SafeArea(
        child: Center(
          child: SingleChildScrollView(
            padding: const EdgeInsets.all(20),
            child: ConstrainedBox(
              constraints: const BoxConstraints(maxWidth: 480),
              child: Container(
                padding: const EdgeInsets.all(24),
                decoration: BoxDecoration(
                  color: Colors.white,
                  borderRadius: BorderRadius.circular(20),
                  boxShadow: const [AtlasShadows.surface],
                ),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    const Center(
                      child: AtlasIcon(
                        AtlasIcons.email_outlined,
                        color: AtlasColors.primary,
                        size: 48,
                      ),
                    ),
                    const SizedBox(height: 18),
                    Text(
                      'Check your email',
                      textAlign: TextAlign.center,
                      style: AtlasText.outfit(fontSize: 24),
                    ),
                    const SizedBox(height: 10),
                    Text(
                      _email,
                      textAlign: TextAlign.center,
                      style: AtlasText.poppins(
                        color: AtlasColors.blue,
                        fontWeight: FontWeight.w600,
                      ),
                    ),
                    const SizedBox(height: 12),
                    Text(
                      _message,
                      textAlign: TextAlign.center,
                      style: AtlasText.poppins(color: AtlasColors.muted),
                    ),
                    if (widget.createAccount) ...[
                      const SizedBox(height: 12),
                      Text(
                        'Your Student ID is claimed and your ATLAS profile is '
                        'created only after verification and successful eligibility checks.',
                        textAlign: TextAlign.center,
                        style: AtlasText.poppins(),
                      ),
                    ],
                    if (_error != null) ...[
                      const SizedBox(height: 16),
                      AtlasFeedback(
                        floating: false,
                        icon: AtlasIcons.error_outline_rounded,
                        color: AtlasColors.red,
                        title: 'Verification needed',
                        message: _error!,
                        onClose: () => setState(() => _error = null),
                      ),
                    ],
                    const SizedBox(height: 22),
                    if (_busy) ...[
                      const Center(
                        child: SizedBox(
                          width: 26,
                          height: 26,
                          child: CircularProgressIndicator(strokeWidth: 2.5),
                        ),
                      ),
                      const SizedBox(height: 16),
                    ],
                    FilledButton.icon(
                      onPressed: _busy
                          ? null
                          : _ready
                          ? () => _checkVerification()
                          : _prepare,
                      icon: const AtlasIcon(
                        AtlasIcons.check_circle_outline_rounded,
                      ),
                      label: Text(
                        _ready ? 'I’VE VERIFIED MY EMAIL' : 'RETRY',
                        style: AtlasText.outfit(fontSize: 13),
                      ),
                    ),
                    const SizedBox(height: 10),
                    OutlinedButton.icon(
                      onPressed: _busy || !_ready || _secondsRemaining > 0
                          ? null
                          : _resend,
                      icon: const AtlasIcon(AtlasIcons.email_outlined),
                      label: Text(
                        _secondsRemaining > 0
                            ? 'RESEND IN ${_secondsRemaining}s'
                            : 'RESEND EMAIL',
                        style: AtlasText.outfit(fontSize: 13),
                      ),
                    ),
                    const SizedBox(height: 6),
                    TextButton(
                      onPressed: _busy
                          ? null
                          : () => Navigator.of(context).pop(false),
                      child: Text(
                        widget.createAccount
                            ? 'BACK / CHANGE EMAIL'
                            : 'BACK TO LOGIN',
                        style: AtlasText.outfit(fontSize: 13),
                      ),
                    ),
                  ],
                ),
              ),
            ),
          ),
        ),
      ),
    ),
  );
}
