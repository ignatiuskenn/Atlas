import '../../../../core/services/atlas_operation.dart';

import 'package:firebase_auth/firebase_auth.dart';

import 'dart:async';

import '../../../../core/services/atlas_pending_registration_store.dart';
import '../../../../core/services/atlas_registration_flow_service.dart';
import '../../../../core/theme/atlas_design.dart';

import 'dart:math' as math;

import 'package:flutter/material.dart';

import 'package:flutter/services.dart';

import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../../core/widgets/atlas_loading_overlay.dart';

import '../../domain/entities/student_registration.dart';

import '../controllers/registration_controller.dart';

class RegisterPage extends ConsumerStatefulWidget {
  const RegisterPage({super.key});

  @override
  ConsumerState<RegisterPage> createState() => _RegisterPageState();
}

class _RegisterPageState extends ConsumerState<RegisterPage>
    with WidgetsBindingObserver {
  static const Color _primary = AtlasColors.primary;

  static const Color _accent = AtlasColors.text;

  static const Color _background = AtlasColors.background;

  static const Color _focusBlue = AtlasColors.lightBlue;

  static const Color _error = AtlasColors.red;

  final GlobalKey<FormState> _formKey = GlobalKey<FormState>();

  final ScrollController _scrollController = ScrollController();

  final TextEditingController _studentIdController = TextEditingController();

  final TextEditingController _firstNameController = TextEditingController();

  final TextEditingController _emailController = TextEditingController();

  final TextEditingController _passwordController = TextEditingController();

  final TextEditingController _confirmPasswordController =
      TextEditingController();

  final FocusNode _studentIdFocusNode = FocusNode();

  final FocusNode _firstNameFocusNode = FocusNode();

  final FocusNode _emailFocusNode = FocusNode();

  final FocusNode _passwordFocusNode = FocusNode();

  final FocusNode _confirmPasswordFocusNode = FocusNode();

  bool _hidePassword = true;

  bool _hideConfirmPassword = true;

  bool _acceptedTerms = false;

  bool _submitted = false;

  bool _preparingVerification = false;

  bool _hasScrolled = false;
  PendingAtlasRegistration? _pending;
  bool _verificationVisible = false;
  bool _exitPromptOpen = false;
  bool _checkingVerification = false;
  String? _floatingError;
  String _verificationMessage = 'Your registration details are ready.';
  Timer? _verificationTimer;

  int get _resendSeconds {
    final last = _pending?.lastEmailSentAt;
    if (last == null) {
      return 0;
    }
    return math.max(
      0,
      60 - DateTime.now().toUtc().difference(last.toUtc()).inSeconds,
    );
  }

  Future<void> _restorePendingRegistration() async {
    return AtlasOperation.run(() async {
      final atlasAttempt = AtlasOperation.current;

      try {
        final draft = await AtlasPendingRegistrationStore.instance.read();
        atlasAttempt?.check();
        if (!mounted || draft == null) {
          return;
        }
        final user = FirebaseAuth.instance.currentUser;
        if (user != null && user.uid != draft.uid) {
          return;
        }
        _studentIdController.text = draft.registration.studentId;
        _firstNameController.text = draft.registration.firstName;
        _emailController.text = draft.registration.email;
        setState(() => _acceptedTerms = true);
        if (user == null) {
          _showFloatingError(
            'Your draft was restored. Enter your password and confirm it to resume registration.',
          );
          return;
        }
        setState(() {
          _pending = draft;
          _verificationVisible = true;
          _verificationMessage = draft.lastEmailSentAt == null
              ? 'Your details were checked. Send the verification email to continue.'
              : 'A verification email was sent to ${draft.registration.email}. Check your inbox or spam, open the link, then return to ATLAS.';
        });
        _startVerificationTimer();
        await _checkEmailVerification(quiet: true);
        atlasAttempt?.check();
      } catch (error) {
        _showFloatingError(AtlasRegistrationFlowService.message(error));
      }
    });
  }

  void _startVerificationTimer() {
    _verificationTimer?.cancel();
    // Updates the local resend countdown only. No background network polling.
    _verificationTimer = Timer.periodic(const Duration(seconds: 1), (_) {
      if (mounted && _verificationVisible) {
        setState(() {});
      }
    });
  }

  Future<void> _resendVerification() async {
    return AtlasOperation.run(() async {
      final atlasAttempt = AtlasOperation.current;

      final draft = _pending;
      if (draft == null || _preparingVerification || _checkingVerification) {
        return;
      }
      setState(() => _preparingVerification = true);
      try {
        final user = await AtlasRegistrationFlowService.instance.checkedUser(
          draft,
        );
        atlasAttempt?.check();
        if (user.emailVerified) {
          if (mounted) {
            setState(() => _preparingVerification = false);
          }
          await _checkEmailVerification();
          atlasAttempt?.check();
          return;
        }
        final updated = await AtlasOperation.wait(
          AtlasRegistrationFlowService.instance.sendVerification(
            draft,
            recentlyCheckedUser: user,
          ),
          atlasAttempt,
        );
        atlasAttempt?.check();
        if (!mounted) {
          return;
        }
        setState(() {
          _pending = updated;
          _verificationMessage =
              'Verification email sent to ${draft.registration.email}. Check your inbox or spam, open the link, then return to ATLAS.';
        });
      } catch (error) {
        _showFloatingError(AtlasRegistrationFlowService.message(error));
      } finally {
        if (mounted) {
          setState(() => _preparingVerification = false);
        }
      }
    });
  }

  Future<void> _checkEmailVerification({bool quiet = false}) async {
    return AtlasOperation.run(() async {
      final atlasAttempt = AtlasOperation.current;

      final draft = _pending;
      if (draft == null ||
          _exitPromptOpen ||
          _checkingVerification ||
          _preparingVerification) {
        return;
      }
      setState(() => _checkingVerification = true);
      try {
        final user = await AtlasRegistrationFlowService.instance.checkedUser(
          draft,
        );
        atlasAttempt?.check();
        if (!user.emailVerified) {
          if (!quiet) {
            _showFloatingError(
              'Your email has not been verified yet. Open the verification link in your Inbox or Spam, then return here.',
            );
          }
          return;
        }
        final successful = await ref
            .read(registrationControllerProvider.notifier)
            .registerStudent(draft.registration);
        atlasAttempt?.check();
        if (!mounted) {
          return;
        }
        if (!successful) {
          _showFloatingError(
            ref.read(registrationControllerProvider).message ??
                'Your profile could not be saved. Retry verification.',
          );
          return;
        }
        _verificationTimer?.cancel();
        setState(() {
          _pending = null;
          _verificationVisible = false;
          _floatingError = null;
        });
        _passwordController.clear();
        _confirmPasswordController.clear();
        _scrollToTop();
      } catch (error) {
        _showFloatingError(AtlasRegistrationFlowService.message(error));
      } finally {
        if (mounted) {
          setState(() => _checkingVerification = false);
        }
      }
    });
  }

  Future<void> _returnToRegistrationForm() async {
    return AtlasOperation.run(() async {
      final atlasAttempt = AtlasOperation.current;

      if (_preparingVerification || _checkingVerification) {
        return;
      }
      final draft = _pending;
      if (draft == null) {
        return;
      }
      setState(() => _preparingVerification = true);
      try {
        if (FirebaseAuth.instance.currentUser?.uid == draft.uid) {
          await FirebaseAuth.instance.signOut();
          atlasAttempt?.check();
        }
        if (!mounted) {
          return;
        }
        // Keep fields and the encrypted draft. Signing out permits correcting the
        // email; resubmitting proves ownership and reruns the eligibility checks.
        setState(() {
          _pending = null;
          _verificationVisible = false;
        });
        _verificationTimer?.cancel();
      } catch (error) {
        _showFloatingError(AtlasRegistrationFlowService.message(error));
      } finally {
        if (mounted) {
          setState(() => _preparingVerification = false);
        }
      }
      // A pending Auth user is not deleted just because a popup was closed.
    });
  }

  Widget _buildVerificationOverlay() => Positioned.fill(
    child: ColoredBox(
      color: Colors.black.withValues(alpha: .32),
      child: Center(
        child: SingleChildScrollView(
          padding: const EdgeInsets.all(16),
          child: AtlasFeedback(
            icon: AtlasIcons.email_outlined,
            color: AtlasColors.primary,
            title: 'Verify your email',
            message: _verificationMessage,
            onClose: _returnToRegistrationForm,
            actions: [
              TextButton(
                onPressed:
                    _resendSeconds > 0 ||
                        _preparingVerification ||
                        _checkingVerification
                    ? null
                    : _resendVerification,
                child: Text(
                  _preparingVerification
                      ? 'Sending…'
                      : _resendSeconds > 0
                      ? 'Resend in ${_resendSeconds}s'
                      : 'Resend verification email',
                ),
              ),
              TextButton(
                onPressed: _preparingVerification || _checkingVerification
                    ? null
                    : _returnToRegistrationForm,
                child: const Text('Back to form — keep attempt'),
              ),
              TextButton(
                onPressed: _preparingVerification || _checkingVerification
                    ? null
                    : _finishLater,
                child: const Text('Save and finish later'),
              ),
              TextButton(
                onPressed: _preparingVerification || _checkingVerification
                    ? null
                    : _confirmDiscard,
                style: TextButton.styleFrom(foregroundColor: AtlasColors.red),
                child: const Text('Cancel registration'),
              ),
            ],
          ),
        ),
      ),
    ),
  );

  Widget _buildFloatingErrorOverlay() => Positioned.fill(
    child: ColoredBox(
      color: Colors.black.withValues(alpha: .32),
      child: Center(
        child: SingleChildScrollView(
          padding: const EdgeInsets.all(16),
          child: AtlasFeedback(
            icon: AtlasIcons.error_outline_rounded,
            color: AtlasColors.red,
            title: 'Registration needs attention',
            message: _floatingError!,
            primaryLabel: 'OK',
            onPrimary: () => setState(() => _floatingError = null),
            onClose: () => setState(() => _floatingError = null),
          ),
        ),
      ),
    ),
  );

  List<FocusNode> get _focusNodes => <FocusNode>[
    _studentIdFocusNode,

    _firstNameFocusNode,

    _emailFocusNode,

    _passwordFocusNode,

    _confirmPasswordFocusNode,
  ];

  @override
  void initState() {
    super.initState();

    WidgetsBinding.instance.addObserver(this);

    _scrollController.addListener(_handleScroll);

    for (final focusNode in _focusNodes) {
      focusNode.addListener(_handleFocusChange);
    }

    _hideBottomSystemNavigation();

    WidgetsBinding.instance.addPostFrameCallback((_) {
      _hideBottomSystemNavigation();
      unawaited(_restorePendingRegistration());
    });
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.resumed) {
      _hideBottomSystemNavigation();
      unawaited(_checkEmailVerification(quiet: true));
    }
  }

  Future<void> _hideBottomSystemNavigation() async {
    return AtlasOperation.run(() async {
      final atlasAttempt = AtlasOperation.current;

      await SystemChrome.setEnabledSystemUIMode(SystemUiMode.edgeToEdge);
      atlasAttempt?.check();
    });
  }

  void _handleScroll() {
    final hasScrolled =
        _scrollController.hasClients && _scrollController.offset > 2;

    if (!mounted || hasScrolled == _hasScrolled) {
      return;
    }

    setState(() {
      _hasScrolled = hasScrolled;
    });
  }

  void _handleFocusChange() {
    if (mounted) {
      setState(() {});
    }
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    _verificationTimer?.cancel();

    _scrollController
      ..removeListener(_handleScroll)
      ..dispose();

    _studentIdController.dispose();

    _firstNameController.dispose();

    _emailController.dispose();

    _passwordController.dispose();

    _confirmPasswordController.dispose();

    for (final focusNode in _focusNodes) {
      focusNode
        ..removeListener(_handleFocusChange)
        ..dispose();
    }

    SystemChrome.setEnabledSystemUIMode(SystemUiMode.edgeToEdge);

    super.dispose();
  }

  Future<void> _finishLater() async {
    if (_preparingVerification || _checkingVerification) {
      return;
    }
    setState(() => _preparingVerification = true);
    try {
      final draft =
          _pending ?? await AtlasPendingRegistrationStore.instance.read();
      if (draft != null &&
          FirebaseAuth.instance.currentUser?.uid == draft.uid) {
        // Auth persists the pending identity; sign-out prevents using an
        // incomplete account elsewhere. Passwords are never written to disk.
        await FirebaseAuth.instance.signOut();
      }
      if (!mounted) {
        return;
      }
      _verificationTimer?.cancel();
      Navigator.pushNamedAndRemoveUntil(context, '/login', (route) => false);
    } catch (error) {
      _showFloatingError(AtlasRegistrationFlowService.message(error));
    } finally {
      if (mounted) {
        setState(() => _preparingVerification = false);
      }
    }
  }

  Future<void> _confirmDiscard() async {
    if (_preparingVerification || _checkingVerification || _exitPromptOpen) {
      return;
    }
    final draft =
        _pending ?? await AtlasPendingRegistrationStore.instance.read();
    if (!mounted || draft == null) {
      return;
    }
    _exitPromptOpen = true;
    bool? confirmed;
    try {
      confirmed = await showDialog<bool>(
        context: context,
        barrierDismissible: false,
        builder: (dialogContext) => AtlasFeedback(
          icon: AtlasIcons.error_outline_rounded,
          color: AtlasColors.red,
          title: 'Cancel registration?',
          message: 'Delete this unfinished account and saved registration attempt? Your school attendance record stays.',
          primaryLabel: 'CANCEL REGISTRATION',
          primaryColor: AtlasColors.red,
          secondaryLabel: 'KEEP ATTEMPT',
          onPrimary: () => Navigator.pop(dialogContext, true),
          onSecondary: () => Navigator.pop(dialogContext, false),
          onClose: () => Navigator.pop(dialogContext, false),
        ),
      );
    } finally {
      _exitPromptOpen = false;
    }
    if (!mounted || confirmed != true) {
      return;
    }
    setState(() => _preparingVerification = true);
    try {
      await AtlasRegistrationFlowService.instance.discard(
        draft,
        password: _passwordController.text,
      );
      if (!mounted) {
        return;
      }
      _verificationTimer?.cancel();
      setState(() {
        _pending = null;
        _verificationVisible = false;
        _preparingVerification = false;
      });
      _closeSuccessMessage();
      _verificationMessage = '';
      await showDialog<void>(
        context: context,
        builder: (dialogContext) => AtlasFeedback(
          icon: AtlasIcons.check_circle_outline_rounded,
          color: AtlasColors.green,
          title: 'Registration cancelled',
          message: 'The unfinished account and saved registration attempt were removed.',
          primaryLabel: 'OK',
          onPrimary: () => Navigator.pop(dialogContext),
          onClose: () => Navigator.pop(dialogContext),
        ),
      );
    } catch (error) {
      _showFloatingError(AtlasRegistrationFlowService.message(error));
    } finally {
      if (mounted) {
        setState(() => _preparingVerification = false);
      }
    }
  }

  Future<void> _goToLogin() async {
    final state = ref.read(registrationControllerProvider);
    if (state.isLoading ||
        _preparingVerification ||
        _checkingVerification ||
        _exitPromptOpen) {
      return;
    }
    FocusManager.instance.primaryFocus?.unfocus();
    final draft =
        _pending ?? await AtlasPendingRegistrationStore.instance.read();
    if (!mounted) {
      return;
    }
    if (draft == null || state.isSuccess) {
      Navigator.pushNamedAndRemoveUntil(context, '/login', (route) => false);
      return;
    }
    _exitPromptOpen = true;
    String? choice;
    try {
      choice = await showDialog<String>(
        context: context,
        builder: (dialogContext) => AtlasFeedback(
          icon: AtlasIcons.help_outline_rounded,
          color: AtlasColors.primary,
          title: 'Leave registration?',
          message: 'Keep your attempt for 24 hours, or cancel it completely.',
          onClose: () => Navigator.pop(dialogContext),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(dialogContext, 'later'),
              child: const Text('Save and finish later'),
            ),
            TextButton(
              onPressed: () => Navigator.pop(dialogContext, 'discard'),
              style: TextButton.styleFrom(foregroundColor: AtlasColors.red),
              child: const Text('Cancel registration'),
            ),
            TextButton(
              onPressed: () => Navigator.pop(dialogContext),
              child: const Text('Stay here'),
            ),
          ],
        ),
      );
    } finally {
      _exitPromptOpen = false;
    }
    if (!mounted) {
      return;
    }
    if (choice == 'later') {
      await _finishLater();
    } else if (choice == 'discard') {
      await _confirmDiscard();
    }
  }

  void _closeSuccessMessage() {
    final state = ref.read(registrationControllerProvider);

    if (state.isLoading || _preparingVerification || _checkingVerification) {
      return;
    }

    FocusManager.instance.primaryFocus?.unfocus();

    ref.read(registrationControllerProvider.notifier).clearFeedback();

    _formKey.currentState?.reset();

    _studentIdController.clear();

    _firstNameController.clear();

    _emailController.clear();

    _passwordController.clear();

    _confirmPasswordController.clear();

    setState(() {
      _acceptedTerms = false;

      _submitted = false;

      _hidePassword = true;

      _hideConfirmPassword = true;
    });

    _scrollToTop();
  }

  Future<void> _submit() async {
    return AtlasOperation.run(() async {
      final atlasAttempt = AtlasOperation.current;

      final state = ref.read(registrationControllerProvider);
      if (state.isLoading || _preparingVerification || _checkingVerification) {
        return;
      }
      if (_pending != null) {
        setState(() => _verificationVisible = true);
        return;
      }
      FocusManager.instance.primaryFocus?.unfocus();
      ref.read(registrationControllerProvider.notifier).clearFeedback();
      setState(() {
        _submitted = true;
      });

      await Future<void>.delayed(Duration.zero);
      atlasAttempt?.check();

      if (!mounted) {
        return;
      }

      final valid = _formKey.currentState?.validate() ?? false;

      if (!valid) {
        final firstError =
            _validateStudentId(_studentIdController.text) ??
            _validateFirstName(_firstNameController.text) ??
            _validateEmail(_emailController.text) ??
            _validatePassword(_passwordController.text) ??
            _validateConfirmPassword(_confirmPasswordController.text) ??
            'Check the highlighted registration field.';
        _showFloatingError(firstError);
        _scrollToTop();
        return;
      }

      if (!_acceptedTerms) {
        _showFloatingError(
          'Please accept the Terms and Conditions and Privacy Policy.',
        );

        return;
      }

      final registration = StudentRegistration(
        studentId: _studentIdController.text.trim().toUpperCase(),

        firstName: _firstNameController.text.trim(),

        email: _emailController.text.trim().toLowerCase(),

        password: _passwordController.text,
      );

      setState(() => _preparingVerification = true);
      try {
        final draft = await AtlasRegistrationFlowService.instance.prepare(
          registration,
        );
        atlasAttempt?.check();
        if (!mounted) {
          return;
        }
        setState(() {
          _pending = draft;
          _verificationVisible = true;
          _verificationMessage =
              'Your eligibility was checked. Preparing email verification…';
        });
        _startVerificationTimer();
        final user = await AtlasRegistrationFlowService.instance.checkedUser(
          draft,
        );
        atlasAttempt?.check();
        if (!user.emailVerified) {
          if (_resendSeconds == 0) {
            final sent = await AtlasOperation.wait(
              AtlasRegistrationFlowService.instance.sendVerification(
                draft,
                recentlyCheckedUser: user,
              ),
              atlasAttempt,
            );
            atlasAttempt?.check();
            if (!mounted) {
              return;
            }
            setState(() => _pending = sent);
          }
          if (!mounted) {
            return;
          }
          setState(() {
            _verificationMessage =
                'Verification email sent to ${registration.email}. Check your inbox or spam. Open the link, then return to ATLAS.';
          });
        }
      } catch (error) {
        if (mounted && _pending != null) {
          setState(
            () => _verificationMessage = 'Registration details are ready, but email delivery could not be confirmed. Use Resend to try again.',
          );
        }
        _showFloatingError(AtlasRegistrationFlowService.message(error));
      } finally {
        if (mounted) {
          setState(() => _preparingVerification = false);
        }
      }
      if (mounted && _pending != null) {
        await _checkEmailVerification(quiet: true);
        atlasAttempt?.check();
      }
    });
  }

  void _scrollToTop() {
    if (!_scrollController.hasClients) {
      return;
    }

    _scrollController.animateTo(
      0,

      duration: const Duration(milliseconds: 450),

      curve: Curves.easeOutCubic,
    );
  }

  void _showFloatingError(String message) {
    if (mounted) {
      setState(() => _floatingError = message);
    }
  }

  Future<void> _showLegalDocument(String title) async {
    return AtlasOperation.run(() async {
      final atlasAttempt = AtlasOperation.current;

      FocusManager.instance.primaryFocus?.unfocus();

      final isPrivacyPolicy = title == 'Privacy Policy';

      final sections = isPrivacyPolicy
          ? const <_LegalSection>[
              _LegalSection(
                heading: '1. Information collected',

                body: 'ATLAS collects your Student ID, official name, email, account identifiers, event attendance records, excuse-letter information, device-provided location data during verification, and a numerical facial embedding if you later enroll your face from Account. Account registration itself does not collect facial data.',
              ),

              _LegalSection(
                heading: '2. Purpose of processing',

                body: 'Your information is processed to create and secure your account, confirm eligibility, verify event attendance, manage excuse requests, calculate attendance status and servicing points, and provide authorized school administrators with attendance reports.',
              ),

              _LegalSection(
                heading: '3. Facial information',

                body: 'ATLAS converts a facial scan into a mathematical embedding for identity comparison. The embedding is used only for authorized attendance verification. To check duplicate accounts on the phone, a copy of the numerical face template is shared with signed-in ATLAS email accounts, including accounts awaiting email verification. Those users can download this copy. It does not include your email or name, but it remains sensitive biometric information. Temporary camera images are not saved in the registration draft.',
              ),

              _LegalSection(
                heading: '4. Location information',

                body: 'Location is checked when you attempt to record attendance to determine whether your device is within the event radius. Location verification does not guarantee continuous background tracking.',
              ),

              _LegalSection(
                heading: '5. Storage and access',

                body: 'Account and attendance information is stored in the ATLAS Firebase project. Facial embeddings are kept separately from general student profiles. Access is limited through authentication, role-based security rules, and trusted backend functions.',
              ),

              _LegalSection(
                heading: '6. Disclosure',

                body: 'Information is available only to the student, authorized administrators, the school organization operating ATLAS, and service providers required to operate the system. ATLAS does not sell student or biometric information.',
              ),

              _LegalSection(
                heading: '7. Retention and correction',

                body: 'Records are retained only for legitimate attendance, administrative, academic, security, and legal requirements. You may ask an authorized administrator to review or correct inaccurate profile or attendance information.',
              ),

              _LegalSection(
                heading: '8. Consent',

                body: 'By continuing with registration, you acknowledge this Privacy Policy and consent to the collection and processing described above, subject to applicable school policies and data-protection requirements.',
              ),
            ]
          : const <_LegalSection>[
              _LegalSection(
                heading: '1. Acceptance of terms',

                body: 'By registering for and using ATLAS, you agree to these Terms and Conditions, the Privacy Policy, and applicable school and organization policies. If you do not agree, do not create an account or use attendance verification.',
              ),

              _LegalSection(
                heading: '2. Student eligibility',

                body: 'Registration is limited to students included in the approved eligible-student list. You must provide your own valid Student ID, official first name, active email, and accurate registration information.',
              ),

              _LegalSection(
                heading: '3. Account responsibility',

                body: 'You are responsible for protecting your password and device. You must not share your account, allow another person to record attendance for you, or use another student’s identity or credentials.',
              ),

              _LegalSection(
                heading: '4. Attendance verification',

                body: 'ATLAS may require event-phase validation, location verification, and facial comparison before recording sign-in or sign-out. A completed scan does not create attendance unless the system confirms that the attendance record was successfully saved.',
              ),

              _LegalSection(
                heading: '5. Prohibited conduct',

                body: 'You must not falsify attendance, spoof location, manipulate facial verification, submit fraudulent excuse documents, interfere with ATLAS, exploit security weaknesses, or attempt to access information belonging to another user.',
              ),

              _LegalSection(
                heading: '6. Attendance results',

                body: 'Attendance may be classified as present, absent, in only, out only, or excused according to recorded event activity and approved administrative actions. Applicable servicing points are calculated using the event rules configured by authorized administrators.',
              ),

              _LegalSection(
                heading: '7. Excuse letters',

                body: 'Excuse letters must be genuine, relevant to the selected event, and submitted in the required format. Submission does not guarantee approval. Authorized administrators may accept or reject a request after reviewing it.',
              ),

              _LegalSection(
                heading: '8. Availability and changes',

                body: 'ATLAS may be temporarily unavailable because of maintenance, connectivity, device limitations, or third-party services. Features and these terms may be updated when necessary, with material changes communicated through appropriate channels.',
              ),

              _LegalSection(
                heading: '9. Suspension and administrative action',

                body: 'Accounts involved in fraud, unauthorized access, abuse, or repeated violations may be restricted or suspended. Attendance corrections and account actions remain subject to authorized administrative review.',
              ),

              _LegalSection(
                heading: '10. Confirmation',

                body: 'By checking the agreement box and registering, you confirm that you have read, understood, and accepted these Terms and Conditions and the ATLAS Privacy Policy.',
              ),
            ];

      await showDialog<void>(
        context: context,

        barrierColor: Colors.black.withValues(alpha: .32),

        builder: (dialogContext) {
          return AtlasDialog(
            insetPadding: const EdgeInsets.symmetric(
              horizontal: 18,

              vertical: 28,
            ),

            backgroundColor: Colors.transparent,

            child: ConstrainedBox(
              constraints: const BoxConstraints(maxWidth: 560, maxHeight: 720),

              child: Container(
                decoration: BoxDecoration(
                  color: Colors.white,

                  borderRadius: BorderRadius.circular(20),

                  boxShadow: [AtlasShadows.surface],
                ),

                clipBehavior: Clip.antiAlias,

                child: Column(
                  children: [
                    Container(
                      width: double.infinity,

                      padding: const EdgeInsets.fromLTRB(20, 20, 20, 18),

                      color: _primary,

                      child: Row(
                        children: [
                          Container(
                            width: 46,

                            height: 46,

                            alignment: Alignment.center,

                            decoration: BoxDecoration(
                              color: _focusBlue.withValues(alpha: 0.18),

                              borderRadius: BorderRadius.circular(12),
                            ),

                            child: AtlasIcon(
                              isPrivacyPolicy
                                  ? AtlasIcons.privacy_tip_outlined
                                  : AtlasIcons.description_outlined,

                              color: Colors.white,

                              size: 24,
                            ),
                          ),

                          const SizedBox(width: 13),

                          Expanded(
                            child: Column(
                              crossAxisAlignment: CrossAxisAlignment.start,

                              children: [
                                Text(
                                  title.toUpperCase(),

                                  style: AtlasText.outfit(
                                    color: Colors.white,

                                    fontSize: 17,

                                    fontWeight: FontWeight.w700,

                                    letterSpacing: 0.5,
                                  ),
                                ),

                                const SizedBox(height: 3),

                                Text(
                                  'ATLAS student registration agreement',

                                  style: AtlasText.poppins(
                                    color: AtlasColors.lightFill,

                                    fontSize: 9.5,
                                  ),
                                ),
                              ],
                            ),
                          ),
                        ],
                      ),
                    ),

                    Expanded(
                      child: Scrollbar(
                        child: SingleChildScrollView(
                          physics: const BouncingScrollPhysics(),

                          padding: const EdgeInsets.fromLTRB(20, 20, 20, 12),

                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,

                            children: [
                              Container(
                                width: double.infinity,

                                padding: const EdgeInsets.all(13),

                                decoration: BoxDecoration(
                                  color: AtlasColors.lightFill,

                                  borderRadius: BorderRadius.circular(12),

                                  border: Border.all(
                                    color: _focusBlue.withValues(alpha: 0.45),
                                  ),
                                ),

                                child: Text(
                                  isPrivacyPolicy
                                      ? 'Please review how ATLAS collects, uses, and protects your information before creating an account.'
                                      : 'Please read these conditions carefully before creating and using your ATLAS student account.',

                                  style: AtlasText.poppins(
                                    color: _primary,

                                    fontSize: 11,

                                    fontWeight: FontWeight.w500,

                                    height: 1.5,
                                  ),
                                ),
                              ),

                              const SizedBox(height: 18),

                              for (final section in sections) ...[
                                Text(
                                  section.heading,

                                  style: AtlasText.outfit(
                                    color: _primary,

                                    fontSize: 13.5,

                                    fontWeight: FontWeight.w700,
                                  ),
                                ),

                                const SizedBox(height: 5),

                                Text(
                                  section.body,

                                  textAlign: TextAlign.justify,

                                  style: AtlasText.poppins(
                                    color: AtlasColors.greyInk,

                                    fontSize: 10.5,

                                    height: 1.58,
                                  ),
                                ),

                                const SizedBox(height: 16),
                              ],
                            ],
                          ),
                        ),
                      ),
                    ),

                    Container(
                      width: double.infinity,

                      padding: const EdgeInsets.fromLTRB(18, 12, 18, 18),

                      decoration: const BoxDecoration(
                        color: Colors.white,

                        border: Border(
                          top: BorderSide(color: AtlasColors.border),
                        ),
                      ),

                      child: SizedBox(
                        width: double.infinity,

                        height: 48,

                        child: DecoratedBox(
                          decoration: BoxDecoration(
                            borderRadius: BorderRadius.circular(12),

                            boxShadow: [AtlasShadows.accent(_primary)],
                          ),

                          child: AtlasActionShell(
                            child: FilledButton(
                              onPressed: () => Navigator.pop(dialogContext),

                              style: FilledButton.styleFrom(
                                backgroundColor: _primary,

                                foregroundColor: Colors.white,

                                shape: RoundedRectangleBorder(
                                  borderRadius: BorderRadius.circular(12),
                                ),
                              ),

                              child: Text(
                                'OKAY',

                                style: AtlasText.outfit(
                                  fontSize: 12.5,

                                  fontWeight: FontWeight.w700,

                                  letterSpacing: 0.7,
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
        },
      );
      atlasAttempt?.check();

      if (mounted) {
        await _hideBottomSystemNavigation();
        atlasAttempt?.check();
      }
    });
  }

  @override
  Widget build(BuildContext context) {
    final state = ref.watch(registrationControllerProvider);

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

      child: PopScope(
        canPop: false,

        onPopInvokedWithResult: (didPop, result) {
          if (!didPop && !state.isLoading && !_preparingVerification) {
            if (state.isSuccess) {
              _closeSuccessMessage();
            } else {
              _goToLogin();
            }
          }
        },

        child: Scaffold(
          backgroundColor: _background,

          resizeToAvoidBottomInset: true,

          body: AtlasLoadingOverlay(
            isLoading: state.isLoading || _preparingVerification,

            message:
                'Verifying your student information and creating your '
                'account…',

            child: GestureDetector(
              behavior: HitTestBehavior.opaque,

              onTap: () {
                FocusManager.instance.primaryFocus?.unfocus();
              },

              child: Stack(
                fit: StackFit.expand,

                children: [
                  _buildHeader(state),

                  Positioned.fill(
                    top: statusBarHeight + 76,

                    child: ShaderMask(
                      blendMode: BlendMode.dstIn,

                      shaderCallback: (bounds) {
                        return const LinearGradient(
                          begin: Alignment.topCenter,

                          end: Alignment.bottomCenter,

                          colors: [
                            Color(0x66FFFFFF),

                            Color(0xE6FFFFFF),

                            Colors.white,

                            Colors.white,
                          ],

                          stops: [0.0, 0.035, 0.075, 1.0],
                        ).createShader(bounds);
                      },

                      child: SingleChildScrollView(
                        controller: _scrollController,

                        keyboardDismissBehavior:
                            ScrollViewKeyboardDismissBehavior.onDrag,

                        physics: const BouncingScrollPhysics(),

                        padding: const EdgeInsets.fromLTRB(12, 12, 12, 28),

                        child: AbsorbPointer(
                          absorbing: _pending != null || _checkingVerification,
                          child: _buildRegistrationContainer(state),
                        ),
                      ),
                    ),
                  ),

                  if (_pending != null &&
                      !_verificationVisible &&
                      !state.isSuccess)
                    Positioned(
                      bottom: MediaQuery.paddingOf(context).bottom + 16,
                      right: 16,
                      child: FilledButton(
                        onPressed: () =>
                            setState(() => _verificationVisible = true),
                        child: const Text('Continue email verification'),
                      ),
                    ),
                  if (_verificationVisible && _pending != null)
                    _buildVerificationOverlay(),
                  if (state.isSuccess) _buildSuccessOverlay(state),
                  if (_floatingError != null) _buildFloatingErrorOverlay(),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }

  Widget _buildHeader(RegistrationState state) {
    final statusBarHeight = MediaQuery.paddingOf(context).top;

    return Positioned(
      top: 0,

      left: 0,

      right: 0,

      child: SizedBox(
        height: statusBarHeight + 245,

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

                    AtlasColors.primary,

                    AtlasColors.primary,

                    AtlasColors.muted,

                    AtlasColors.muted,

                    AtlasColors.border,

                    AtlasColors.background,
                  ],

                  stops: [0.00, 0.17, 0.33, 0.49, 0.65, 0.78, 0.90, 1.00],
                ),
              ),
            ),

            const IgnorePointer(
              child: CustomPaint(painter: _HeaderHoneycombPainter()),
            ),

            Positioned(
              top: statusBarHeight + 6,

              left: 10,

              right: 20,

              child: SizedBox(
                height: 50,

                child: Row(
                  children: [
                    IconButton(
                      tooltip: 'Return to login',

                      onPressed: state.isLoading || _preparingVerification
                          ? null
                          : _goToLogin,

                      style: IconButton.styleFrom(
                        foregroundColor: Colors.white,

                        backgroundColor: _focusBlue.withValues(alpha: 0.18),

                        disabledForegroundColor: Colors.white.withValues(
                          alpha: 0.4,
                        ),

                        disabledBackgroundColor: _focusBlue.withValues(
                          alpha: 0.08,
                        ),

                        minimumSize: const Size(46, 46),

                        maximumSize: const Size(46, 46),

                        side: BorderSide(
                          color: _focusBlue.withValues(alpha: 0.32),
                        ),

                        shape: RoundedRectangleBorder(
                          borderRadius: BorderRadius.circular(12),
                        ),
                      ),

                      icon: const AtlasIcon(
                        AtlasIcons.arrow_back_rounded,
                        size: 23,
                      ),
                    ),

                    const SizedBox(width: 13),

                    Text(
                      'CREATE ACCOUNT',

                      style: AtlasText.outfit(
                        color: Colors.white,

                        fontSize: 15,

                        fontWeight: FontWeight.w700,

                        letterSpacing: 0.9,
                      ),
                    ),
                  ],
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }

  Widget _buildRegistrationContainer(RegistrationState state) {
    return Center(
      child: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: 620),

        child: Container(
          width: double.infinity,

          clipBehavior: Clip.antiAlias,

          decoration: BoxDecoration(
            color: Colors.white,

            borderRadius: BorderRadius.circular(24),

            boxShadow: [AtlasShadows.surface],
          ),

          child: _buildRegistrationForm(state),
        ),
      ),
    );
  }

  Widget _buildRegistrationForm(RegistrationState state) {
    return Form(
      key: _formKey,

      /*

       * Errors do not appear during initial typing. After Register is

       * pressed, invalid fields update as the user corrects them.

       */
      autovalidateMode: _submitted
          ? AutovalidateMode.onUserInteraction
          : AutovalidateMode.disabled,

      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,

        children: [
          Padding(
            padding: const EdgeInsets.fromLTRB(22, 24, 22, 16),

            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,

              children: [
                Text(
                  'STUDENT INFORMATION',

                  style: AtlasText.outfit(
                    color: _primary,

                    fontSize: 21,

                    fontWeight: FontWeight.w400,

                    letterSpacing: 1.1,
                  ),
                ),

                const SizedBox(height: 5),

                Text(
                  'Enter your Student ID and official first name.',

                  style: AtlasText.poppins(
                    color: _accent,

                    fontSize: 11.5,

                    height: 1.5,
                  ),
                ),
              ],
            ),
          ),

          AnimatedContainer(
            duration: const Duration(milliseconds: 180),

            height: 1,

            margin: const EdgeInsets.symmetric(horizontal: 22),

            decoration: BoxDecoration(
              color: AtlasColors.border,

              boxShadow: _hasScrolled ? [AtlasShadows.focus] : const [],
            ),
          ),

          Padding(
            padding: const EdgeInsets.fromLTRB(22, 22, 22, 30),

            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,

              children: [
                _textField(
                  controller: _studentIdController,

                  focusNode: _studentIdFocusNode,

                  label: 'STUDENT ID',

                  hint: 'Example: 23-12345',

                  icon: AtlasIcons.badge_outlined,

                  capitalization: TextCapitalization.characters,

                  keyboardType: TextInputType.text,

                  textInputAction: TextInputAction.next,

                  onFieldSubmitted: (_) {
                    _firstNameFocusNode.requestFocus();
                  },

                  validator: _validateStudentId,
                ),

                const SizedBox(height: 16),

                _textField(
                  controller: _firstNameController,

                  focusNode: _firstNameFocusNode,

                  label: 'FIRST NAME',

                  hint: 'Enter your first name',

                  icon: AtlasIcons.person_outline_rounded,

                  capitalization: TextCapitalization.words,

                  textInputAction: TextInputAction.next,

                  onFieldSubmitted: (_) {
                    _emailFocusNode.requestFocus();
                  },

                  validator: _validateFirstName,
                ),

                const SizedBox(height: 16),

                _textField(
                  controller: _emailController,

                  focusNode: _emailFocusNode,

                  label: 'EMAIL',

                  hint: 'name@example.com',

                  icon: AtlasIcons.email_outlined,

                  keyboardType: TextInputType.emailAddress,

                  textInputAction: TextInputAction.next,

                  onFieldSubmitted: (_) {
                    _passwordFocusNode.requestFocus();
                  },

                  validator: _validateEmail,
                ),

                const SizedBox(height: 16),

                _textField(
                  controller: _passwordController,

                  focusNode: _passwordFocusNode,

                  label: 'PASSWORD',

                  hint: 'Enter your password',

                  icon: AtlasIcons.lock_outline_rounded,

                  obscureText: _hidePassword,

                  textInputAction: TextInputAction.next,

                  onFieldSubmitted: (_) {
                    _confirmPasswordFocusNode.requestFocus();
                  },

                  suffix: IconButton(
                    tooltip: _hidePassword ? 'Show password' : 'Hide password',

                    onPressed: () {
                      setState(() {
                        _hidePassword = !_hidePassword;
                      });
                    },

                    icon: AtlasIcon(
                      _hidePassword
                          ? AtlasIcons.visibility_outlined
                          : AtlasIcons.visibility_off_outlined,

                      color: AtlasColors.muted,

                      size: 20,
                    ),
                  ),

                  validator: _validatePassword,
                ),

                const SizedBox(height: 16),

                _textField(
                  controller: _confirmPasswordController,

                  focusNode: _confirmPasswordFocusNode,

                  label: 'CONFIRM PASSWORD',

                  hint: 'Enter your password again',

                  icon: AtlasIcons.lock_reset_rounded,

                  obscureText: _hideConfirmPassword,

                  textInputAction: TextInputAction.done,

                  onFieldSubmitted: (_) {
                    _submit();
                  },

                  suffix: IconButton(
                    tooltip: _hideConfirmPassword
                        ? 'Show password'
                        : 'Hide password',

                    onPressed: () {
                      setState(() {
                        _hideConfirmPassword = !_hideConfirmPassword;
                      });
                    },

                    icon: AtlasIcon(
                      _hideConfirmPassword
                          ? AtlasIcons.visibility_outlined
                          : AtlasIcons.visibility_off_outlined,

                      color: AtlasColors.muted,

                      size: 20,
                    ),
                  ),

                  validator: _validateConfirmPassword,
                ),

                const SizedBox(height: 20),

                _buildTermsAgreement(state),

                const SizedBox(height: 18),

                SizedBox(
                  width: double.infinity,

                  height: 48,

                  child: AtlasActionShell(
                    child: FilledButton.icon(
                      onPressed: state.isLoading || _preparingVerification
                          ? null
                          : _submit,

                      style: FilledButton.styleFrom(
                        backgroundColor: _primary,

                        foregroundColor: Colors.white,

                        disabledBackgroundColor: _primary.withValues(
                          alpha: 0.55,
                        ),

                        elevation: 0,

                        shadowColor: _primary.withValues(alpha: 0.28),

                        shape: RoundedRectangleBorder(
                          borderRadius: BorderRadius.circular(12),
                        ),
                      ),

                      icon: AtlasIcon(
                        AtlasIcons.person_add_alt_1_rounded,

                        size: 20,
                      ),

                      label: Text(
                        'REGISTER',

                        style: AtlasText.outfit(
                          fontSize: 13,

                          fontWeight: FontWeight.w700,

                          letterSpacing: 0.7,
                        ),
                      ),
                    ),
                  ),
                ),

                const SizedBox(height: 20),

                Row(
                  children: [
                    const Expanded(child: Divider(color: AtlasColors.border)),

                    Padding(
                      padding: const EdgeInsets.symmetric(horizontal: 12),

                      child: Text(
                        'Already registered?',

                        style: AtlasText.poppins(
                          color: AtlasColors.muted,

                          fontSize: 11,
                        ),
                      ),
                    ),

                    const Expanded(child: Divider(color: AtlasColors.border)),
                  ],
                ),

                const SizedBox(height: 10),

                SizedBox(
                  width: double.infinity,

                  height: 48,

                  child: OutlinedButton(
                    onPressed: state.isLoading || _preparingVerification
                        ? null
                        : _goToLogin,

                    style: OutlinedButton.styleFrom(
                      foregroundColor: _primary,

                      side: const BorderSide(color: _primary),

                      shape: RoundedRectangleBorder(
                        borderRadius: BorderRadius.circular(12),
                      ),
                    ),

                    child: Text(
                      'GO TO LOGIN',

                      style: AtlasText.outfit(
                        color: _primary,

                        fontSize: 13,

                        fontWeight: FontWeight.w700,

                        letterSpacing: 0.7,
                      ),
                    ),
                  ),
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }

  Widget _textField({
    required TextEditingController controller,

    required FocusNode focusNode,

    required String label,

    required String hint,

    required IconData icon,

    required String? Function(String?) validator,

    TextInputType? keyboardType,

    TextCapitalization capitalization = TextCapitalization.none,

    TextInputAction? textInputAction,

    ValueChanged<String>? onFieldSubmitted,

    bool obscureText = false,

    Widget? suffix,
  }) {
    final focused = focusNode.hasFocus;

    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,

      children: [
        _label(label),

        const SizedBox(height: 6),

        AnimatedContainer(
          duration: const Duration(milliseconds: 140),

          curve: Curves.easeOut,

          decoration: BoxDecoration(
            borderRadius: BorderRadius.circular(12),

            boxShadow: focused ? [AtlasShadows.focus] : const [],
          ),

          child: AtlasFieldShell(
            child: TextFormField(
              controller: controller,

              focusNode: focusNode,

              keyboardType: keyboardType,

              textCapitalization: capitalization,

              textInputAction: textInputAction,

              obscureText: obscureText,

              validator: validator,

              onFieldSubmitted: onFieldSubmitted,

              autocorrect: !obscureText,

              enableSuggestions: !obscureText,

              style: AtlasText.poppins(color: AtlasColors.text, fontSize: 13.5),

              decoration: _fieldDecoration(
                hint: hint,

                icon: icon,

                suffix: suffix,
              ),
            ),
          ),
        ),
      ],
    );
  }

  InputDecoration _fieldDecoration({
    required String hint,

    required IconData icon,

    Widget? suffix,
  }) {
    OutlineInputBorder border(Color color, [double width = 1]) {
      return OutlineInputBorder(
        borderRadius: BorderRadius.circular(12),

        borderSide: BorderSide(color: color, width: width),
      );
    }

    return InputDecoration(
      hintText: hint,

      errorMaxLines: 2,

      hintStyle: AtlasText.poppins(color: AtlasColors.muted, fontSize: 13),

      errorStyle: AtlasText.poppins(color: _error, fontSize: 10, height: 1.3),

      prefixIcon: AtlasIcon(icon, color: _primary, size: 19),

      suffixIcon: suffix,

      filled: true,

      fillColor: Colors.white,

      contentPadding: const EdgeInsets.symmetric(horizontal: 14, vertical: 14),

      border: border(AtlasColors.border),

      enabledBorder: border(AtlasColors.border),

      disabledBorder: border(AtlasColors.border),

      focusedBorder: OutlineInputBorder(
        borderRadius: BorderRadius.circular(12),
        borderSide: const BorderSide(color: AtlasColors.lightBlue, width: 1.6),
      ),

      errorBorder: border(_error),

      focusedErrorBorder: border(AtlasColors.red, 2.3),
    );
  }

  Widget _label(String label) {
    return Text(
      label,

      style: AtlasText.outfit(
        color: _accent,

        fontSize: 9.5,

        fontWeight: FontWeight.w700,

        letterSpacing: 0.65,
      ),
    );
  }

  String? _validateStudentId(String? value) {
    final studentId = value?.trim() ?? '';

    if (studentId.isEmpty) {
      return 'Student ID is required.';
    }

    if (!RegExp(r'^\d{2}-\d{5}$').hasMatch(studentId)) {
      return 'Use the format 23-12345.';
    }

    return null;
  }

  String? _validateFirstName(String? value) {
    final name = value?.trim() ?? '';

    if (name.isEmpty) {
      return 'First Name is required.';
    }

    if (name.length < 2) {
      return 'Enter at least 2 characters.';
    }

    if (!RegExp(r"^[a-zA-ZÀ-ÿÑñ.' -]+$").hasMatch(name)) {
      return 'Enter a valid First Name.';
    }

    return null;
  }

  String? _validateEmail(String? value) {
    final email = value?.trim() ?? '';

    if (email.isEmpty) {
      return 'Email is required.';
    }

    if (!RegExp(r'^[^@\s]+@[^@\s]+\.[^@\s]+$').hasMatch(email)) {
      return 'Enter a valid email address.';
    }

    return null;
  }

  String? _validatePassword(String? value) {
    final password = value ?? '';

    if (password.isEmpty) {
      return 'Password is required.';
    }

    if (password.length < 8) {
      return 'Use at least 8 characters.';
    }

    return null;
  }

  String? _validateConfirmPassword(String? value) {
    final confirmation = value ?? '';

    if (confirmation.isEmpty) {
      return 'Confirm your password.';
    }

    if (confirmation != _passwordController.text) {
      return 'The passwords do not match.';
    }

    return null;
  }

  Widget _buildTermsAgreement(RegistrationState state) {
    final normalStyle = AtlasText.poppins(
      color: _accent,

      fontSize: 11,

      height: 1.45,
    );

    final linkStyle = AtlasText.poppins(
      color: AtlasColors.blue,

      fontSize: 11,

      fontWeight: FontWeight.w600,

      height: 1.45,
    );

    return Row(
      crossAxisAlignment: CrossAxisAlignment.start,

      children: [
        SizedBox(
          width: 34,

          height: 34,

          child: Checkbox(
            value: _acceptedTerms,

            activeColor: _primary,

            visualDensity: VisualDensity.compact,

            shape: RoundedRectangleBorder(
              borderRadius: BorderRadius.circular(8),
            ),

            onChanged: state.isLoading
                ? null
                : (value) {
                    setState(() {
                      _acceptedTerms = value ?? false;
                    });
                  },
          ),
        ),

        const SizedBox(width: 7),

        Expanded(
          child: Padding(
            padding: const EdgeInsets.only(top: 5),

            child: Wrap(
              spacing: 4,

              runSpacing: 2,

              crossAxisAlignment: WrapCrossAlignment.center,

              children: [
                Text('I have read and agree to the', style: normalStyle),

                _LegalTextLink(
                  label: 'Terms and Conditions',

                  style: linkStyle,

                  onTap: () {
                    _showLegalDocument('Terms and Conditions');
                  },
                ),

                Text('and', style: normalStyle),

                _LegalTextLink(
                  label: 'Privacy Policy',

                  style: linkStyle,

                  onTap: () {
                    _showLegalDocument('Privacy Policy');
                  },
                ),

                Text('.', style: normalStyle),
              ],
            ),
          ),
        ),
      ],
    );
  }

  Widget _buildSuccessOverlay(RegistrationState state) => Positioned.fill(
    child: ColoredBox(
      color: Colors.black.withValues(alpha: .32),
      child: Center(
        child: AtlasFeedback(
          color: AtlasColors.green,
          icon: AtlasIcons.check_circle_outline_rounded,
          title: 'Account created',
          message: 'Your email has been verified and your ATLAS account has been created. You may now log in.',
          primaryLabel: 'Go to login',
          onPrimary: _goToLogin,
          onClose: _closeSuccessMessage,
        ),
      ),
    ),
  );
}

class _LegalSection {
  const _LegalSection({required this.heading, required this.body});

  final String heading;

  final String body;
}

class _LegalTextLink extends StatelessWidget {
  const _LegalTextLink({
    required this.label,

    required this.style,

    required this.onTap,
  });

  final String label;

  final TextStyle style;

  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    return InkWell(
      onTap: onTap,

      borderRadius: BorderRadius.circular(8),

      child: Padding(
        padding: const EdgeInsets.symmetric(vertical: 2),

        child: Text(label, style: style),
      ),
    );
  }
}

class _HeaderHoneycombPainter extends CustomPainter {
  const _HeaderHoneycombPainter();

  @override
  void paint(Canvas canvas, Size size) {
    const radius = 17.0;

    final hexWidth = math.sqrt(3) * radius;

    final verticalSpacing = radius * 1.5;

    final bounds = Offset.zero & size;

    canvas.saveLayer(bounds, Paint());

    final patternPaint = Paint()
      ..style = PaintingStyle.stroke
      ..strokeWidth = 1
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

          Color(0xE6FFFFFF),

          Color(0xA6FFFFFF),

          Color(0x55FFFFFF),

          Color(0x00FFFFFF),
        ],

        stops: [0.00, 0.30, 0.48, 0.66, 0.83, 1.00],
      ).createShader(bounds);

    canvas.drawRect(bounds, fadePaint);

    canvas.restore();
  }

  @override
  bool shouldRepaint(covariant _HeaderHoneycombPainter oldDelegate) {
    return false;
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
