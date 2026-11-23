import '../../../../../../core/services/atlas_operation.dart';
import '../../../../../../core/theme/atlas_design.dart';
import '../../../widgets/admin_page_shell.dart';
import '../../../../../../core/services/atlas_firestore_cache.dart';

import 'dart:async';

import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:cloud_functions/cloud_functions.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import 'admin_details.dart';

class AdminManagementPage extends StatefulWidget {
  const AdminManagementPage({super.key});
  @override
  State<AdminManagementPage> createState() => _AdminManagementPageState();
}

class _AdminManagementPageState extends State<AdminManagementPage>
    with WidgetsBindingObserver {
  static const _primary = AtlasColors.primary;

  static const _focusBlue = AtlasColors.lightBlue;
  static const _muted = AtlasColors.muted;
  static const _green = AtlasColors.green;
  static const _red = AtlasColors.red;

  final _firestore = FirebaseFirestore.instance;

  final _searchController = TextEditingController();
  final _searchFocus = FocusNode();
  String _search = '';

  Timer? _navigationRestoreTimer;
  bool _appResumed = true;
  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    unawaited(_hidePhoneNavigationBar());
    _searchFocus.addListener(_refreshSearchFocus);
  }

  Future<void> _hidePhoneNavigationBar() async {
    return AtlasOperation.run(() async {
      final atlasAttempt = AtlasOperation.current;

      if (!mounted || !_appResumed) {
        return;
      }
      await SystemChrome.setEnabledSystemUIMode(SystemUiMode.edgeToEdge);
      atlasAttempt?.check();
    });
  }

  void _scheduleNavigationRestore() {
    _navigationRestoreTimer?.cancel();
    _navigationRestoreTimer = Timer(const Duration(milliseconds: 1300), () {
      if (mounted &&
          _appResumed &&
          MediaQuery.viewInsetsOf(context).bottom == 0) {
        unawaited(_hidePhoneNavigationBar());
      }
    });
  }

  @override
  void didChangeMetrics() {
    _scheduleNavigationRestore();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    _appResumed = state == AppLifecycleState.resumed;
    if (_appResumed) {
      unawaited(_hidePhoneNavigationBar());
      _scheduleNavigationRestore();
    }
  }

  void _refreshSearchFocus() {
    _scheduleNavigationRestore();
    if (mounted) {
      setState(() {});
    }
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    _navigationRestoreTimer?.cancel();
    _searchFocus.removeListener(_refreshSearchFocus);
    _searchFocus.dispose();
    _searchController.dispose();
    super.dispose();
  }

  Future<void> _openAddAdmin() async {
    return AtlasOperation.run(() async {
      final atlasAttempt = AtlasOperation.current;

      final created = await showGeneralDialog<bool>(
        context: context,
        barrierDismissible: false,
        barrierLabel: 'Add administrator',
        barrierColor: Colors.black.withValues(alpha: .32),
        transitionDuration: const Duration(milliseconds: 220),
        pageBuilder: (context, animation, secondaryAnimation) {
          return const _AddAdminDialog();
        },
        transitionBuilder: (context, animation, secondaryAnimation, child) {
          final curved = CurvedAnimation(
            parent: animation,
            curve: Curves.easeOutCubic,
          );
          return FadeTransition(
            opacity: curved,
            child: ScaleTransition(
              scale: Tween<double>(begin: 0.94, end: 1).animate(curved),
              child: child,
            ),
          );
        },
      );
      atlasAttempt?.check();
      if (created == true && mounted) {
        await _showCreatedMessage();
        atlasAttempt?.check();
      }
    });
  }

  Future<void> _showCreatedMessage() async {
    return AtlasOperation.run(() async {
      final atlasAttempt = AtlasOperation.current;

      await showDialog<void>(
        context: context,
        builder: (dialogContext) => AtlasAlertDialog(
          backgroundColor: Colors.white,
          surfaceTintColor: Colors.transparent,
          shape: RoundedRectangleBorder(
            borderRadius: BorderRadius.circular(20),
          ),
          icon: Container(
            width: 58,
            height: 58,
            alignment: Alignment.center,
            decoration: BoxDecoration(
              color: AtlasColors.fill(_green),
              borderRadius: BorderRadius.circular(16),
            ),
            child: const AtlasIcon(
              AtlasIcons.person_add_alt_1_rounded,
              color: _green,
              size: 29,
            ),
          ),
          title: Text(
            'Administrator added',
            textAlign: TextAlign.center,
            style: AtlasText.outfit(
              color: _primary,
              fontSize: 21,
              fontWeight: FontWeight.w700,
            ),
          ),
          content: Text(
            'The Authentication account and administrator profiles were '
            'created successfully.',
            textAlign: TextAlign.center,
            style: AtlasText.poppins(
              color: _muted,
              fontSize: 12.5,
              height: 1.5,
            ),
          ),
          actionsPadding: const EdgeInsets.fromLTRB(20, 0, 20, 20),
          actions: [
            SizedBox(
              width: double.infinity,
              child: AtlasActionShell(
                child: FilledButton(
                  onPressed: () => Navigator.pop(dialogContext),
                  style: FilledButton.styleFrom(
                    backgroundColor: _primary,
                    foregroundColor: Colors.white,
                    minimumSize: const Size.fromHeight(47),
                    shape: RoundedRectangleBorder(
                      borderRadius: BorderRadius.circular(12),
                    ),
                  ),
                  child: Text(
                    'DONE',
                    style: AtlasText.outfit(fontWeight: FontWeight.w700),
                  ),
                ),
              ),
            ),
          ],
        ),
      );
      atlasAttempt?.check();
    });
  }

  void _openAdmin(DocumentSnapshot<Map<String, dynamic>> document) {
    final data = document.data() ?? <String, dynamic>{};
    Navigator.push(
      context,
      MaterialPageRoute<void>(
        builder: (_) => AdminDetailsPage(
          adminUid: document.id,
          adminId: data['adminId']?.toString() ?? '',
          adminName: data['fullName']?.toString() ?? 'Administrator',
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    return AdminPageShell(
      title: 'ADMIN MANAGEMENT',
      currentPage: null,
      child: _content(),
    );
  }

  Widget _addAdminAction() => Tooltip(
    message: 'Add administrator',
    child: Container(
      width: 40,
      height: 40,
      margin: const EdgeInsets.only(bottom: 4),
      decoration: BoxDecoration(
        borderRadius: BorderRadius.circular(12),
        boxShadow: [AtlasShadows.accent(_primary)],
      ),
      child: Material(
        color: _primary,
        borderRadius: BorderRadius.circular(12),
        clipBehavior: Clip.antiAlias,
        child: InkWell(
          onTap: _openAddAdmin,
          child: const Center(
            child: AtlasIcon(
              AtlasIcons.person_add_alt_1_rounded,
              color: Colors.white,
              size: 20,
            ),
          ),
        ),
      ),
    ),
  );

  Widget _content() {
    return ListView(
      physics: const ClampingScrollPhysics(),
      padding: const EdgeInsets.fromLTRB(14, 16, 14, 34),
      children: [
        Container(
          padding: const EdgeInsets.fromLTRB(18, 20, 18, 22),
          decoration: _cardDecoration(),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(
                'ADMIN MANAGEMENT',
                style: AtlasText.outfit(
                  color: _primary,
                  fontSize: 20,
                  fontWeight: FontWeight.w800,
                  letterSpacing: 0.7,
                ),
              ),
              const SizedBox(height: 4),
              Text(
                'Create and manage regular administrator accounts.',
                style: AtlasText.poppins(color: _muted, fontSize: 11.5),
              ),
              const SizedBox(height: 15),
              const Divider(height: 1, color: AtlasColors.border),
              const SizedBox(height: 15),
              Row(
                children: [
                  Expanded(
                    child: AnimatedContainer(
                      duration: const Duration(milliseconds: 180),
                      decoration: BoxDecoration(
                        color: Colors.white,
                        borderRadius: BorderRadius.circular(12),
                        boxShadow: const <BoxShadow>[],
                      ),
                      child: AtlasFieldShell(
                        child: TextField(
                          focusNode: _searchFocus,
                          style: AtlasText.poppins(
                            color: _primary,
                            fontSize: 12.5,
                          ),
                          controller: _searchController,
                          onChanged: (value) {
                            setState(
                              () => _search = value.trim().toLowerCase(),
                            );
                          },
                          decoration: InputDecoration(
                            hintText: 'Search administrators',
                            hintStyle: AtlasText.poppins(
                              color: AtlasColors.muted,
                              fontSize: 12,
                            ),
                            prefixIcon: const AtlasIcon(
                              AtlasIcons.search_rounded,
                              color: _primary,
                            ),
                            suffixIcon: _search.isEmpty
                                ? null
                                : IconButton(
                                    onPressed: () {
                                      _searchController.clear();
                                      setState(() => _search = '');
                                    },
                                    icon: const AtlasIcon(
                                      AtlasIcons.close_rounded,
                                    ),
                                  ),
                            filled: true,
                            fillColor: Colors.white,
                            enabledBorder: OutlineInputBorder(
                              borderRadius: BorderRadius.circular(12),
                              borderSide: const BorderSide(
                                color: AtlasColors.lightBlue,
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
                  ),
                  const SizedBox(width: 10),
                  _addAdminAction(),
                ],
              ),
              const SizedBox(height: 17),
              _adminList(),
            ],
          ),
        ),
      ],
    );
  }

  Widget _adminList() {
    return StreamBuilder<QuerySnapshot<Map<String, dynamic>>>(
      stream: _firestore.collection('admins').atlasSnapshots(),
      builder: (context, snapshot) {
        if (snapshot.hasError) {
          final error = snapshot.error;
          final message =
              error is FirebaseException && error.code == 'permission-denied'
              ? 'You do not have permission to view administrator accounts.'
              : 'Administrator accounts could not be loaded.';
          return _stateBox(AtlasIcons.error_outline_rounded, message, _red);
        }
        if (!snapshot.hasData) {
          return const Padding(
            padding: EdgeInsets.symmetric(vertical: 36),
            child: Center(child: CircularProgressIndicator(color: _primary)),
          );
        }
        final admins =
            snapshot.data!.docs.where((document) {
              final data = document.data();
              final role = data['role']?.toString() ?? '';
              if (role == 'superAdmin') {
                return false;
              }
              if (_search.isEmpty) {
                return true;
              }
              final searchable = <Object?>[
                data['fullName'],
                data['adminId'],
                data['email'],
                data['position'],
              ].join(' ').toLowerCase();
              return searchable.contains(_search);
            }).toList()..sort((a, b) {
              final first = a.data()['fullName']?.toString() ?? '';
              final second = b.data()['fullName']?.toString() ?? '';
              return first.toLowerCase().compareTo(second.toLowerCase());
            });
        if (admins.isEmpty) {
          return _stateBox(
            AtlasIcons.admin_panel_settings_outlined,
            _search.isEmpty
                ? 'No regular administrators have been added.'
                : 'No administrator matches your search.',
            _muted,
          );
        }
        return ListView.separated(
          shrinkWrap: true,
          physics: const NeverScrollableScrollPhysics(),
          itemCount: admins.length,
          separatorBuilder: (_, _) => const SizedBox(height: 12),
          itemBuilder: (_, index) => _adminCard(admins[index]),
        );
      },
    );
  }

  Widget _adminCard(DocumentSnapshot<Map<String, dynamic>> document) {
    final data = document.data() ?? <String, dynamic>{};
    final name = data['fullName']?.toString().trim() ?? '';
    final adminId = data['adminId']?.toString().trim() ?? '';
    final position = data['position']?.toString().trim() ?? '';
    final initials = name
        .split(RegExp(r'\s+'))
        .where((part) => part.isNotEmpty)
        .take(2)
        .map((part) => part[0].toUpperCase())
        .join();
    return Material(
      color: Colors.white,
      borderRadius: BorderRadius.circular(16),
      elevation: 3,
      shadowColor: _focusBlue.withValues(alpha: 0.30),
      child: InkWell(
        onTap: () => _openAdmin(document),
        borderRadius: BorderRadius.circular(16),
        child: Padding(
          padding: const EdgeInsets.all(14),
          child: Row(
            children: [
              Container(
                width: 48,
                height: 48,
                alignment: Alignment.center,
                decoration: BoxDecoration(
                  color: _focusBlue.withValues(alpha: 0.24),
                  borderRadius: BorderRadius.circular(12),
                ),
                child: Text(
                  initials.isEmpty ? 'A' : initials,
                  style: AtlasText.outfit(
                    color: _primary,
                    fontSize: 16,
                    fontWeight: FontWeight.w800,
                  ),
                ),
              ),
              const SizedBox(width: 12),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      name.isEmpty ? 'Administrator' : name,
                      style: AtlasText.outfit(
                        color: _primary,
                        fontSize: 15,
                        fontWeight: FontWeight.w700,
                      ),
                    ),
                    const SizedBox(height: 2),
                    Text(
                      [
                        adminId,
                        position,
                      ].where((value) => value.isNotEmpty).join(' • '),
                      style: AtlasText.poppins(color: _muted, fontSize: 11),
                    ),
                  ],
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }

  Widget _stateBox(IconData icon, String message, Color color) {
    return Container(
      width: double.infinity,
      padding: const EdgeInsets.symmetric(horizontal: 20, vertical: 28),
      decoration: BoxDecoration(
        color: AtlasColors.fill(color),
        borderRadius: BorderRadius.circular(16),
      ),
      child: Column(
        children: [
          AtlasIcon(icon, color: color, size: 34),
          const SizedBox(height: 9),
          Text(
            message,
            textAlign: TextAlign.center,
            style: AtlasText.poppins(
              color: AtlasColors.ink(color),
              fontSize: 11.5,
            ),
          ),
        ],
      ),
    );
  }

  BoxDecoration _cardDecoration() {
    return BoxDecoration(
      color: Colors.white,
      borderRadius: BorderRadius.circular(20),
      boxShadow: [AtlasShadows.surface],
    );
  }
}

class _AddAdminDialog extends StatefulWidget {
  const _AddAdminDialog();
  @override
  State<_AddAdminDialog> createState() => _AddAdminDialogState();
}

class _AddAdminDialogState extends State<_AddAdminDialog> {
  static const _primary = AtlasColors.primary;
  static const _focusBlue = AtlasColors.lightBlue;
  static const _muted = AtlasColors.muted;
  static const _red = AtlasColors.red;
  final _formKey = GlobalKey<FormState>();
  final _adminId = TextEditingController();
  final _fullName = TextEditingController();
  final _position = TextEditingController();
  final _email = TextEditingController();
  final _password = TextEditingController();
  bool _saving = false;
  bool _hidePassword = true;
  String? _error;
  @override
  void dispose() {
    _adminId.dispose();
    _fullName.dispose();
    _position.dispose();
    _email.dispose();
    _password.dispose();
    super.dispose();
  }

  Future<void> _submit() async {
    return AtlasOperation.run(() async {
      final atlasAttempt = AtlasOperation.current;

      if (!_formKey.currentState!.validate() || _saving) {
        return;
      }
      setState(() {
        _saving = true;
        _error = null;
      });
      try {
        final callable = FirebaseFunctions.instanceFor(
          region: 'asia-southeast1',
        ).httpsCallable('createAdminAccount');
        await callable.call<void>({
          'adminId': _adminId.text.trim().toUpperCase(),
          'fullName': _fullName.text.trim(),
          'position': _position.text.trim(),
          'email': _email.text.trim().toLowerCase(),
          'password': _password.text,
        });
        atlasAttempt?.check();
        if (mounted) {
          Navigator.pop(context, true);
        }
      } on FirebaseFunctionsException catch (error) {
        if (mounted) {
          setState(() {
            _saving = false;
            _error = switch (error.code) {
              'unavailable' => 'No internet connection. Connect to the internet and try again.',
              'deadline-exceeded' => 'The request took too long. Check your connection and try again.',
              'permission-denied' =>
                'Only the super administrator can add administrator accounts.',
              'already-exists' =>
                error.message ??
                    'That Admin ID or email is already registered.',
              _ =>
                error.message ??
                    'The administrator account could not be created.',
            };
          });
        }
      } catch (_) {
        if (mounted) {
          setState(() {
            _saving = false;
            _error = 'The administrator could not be created. Try again.';
          });
        }
      }
    });
  }

  String? _required(String? value, String label) {
    if (value == null || value.trim().isEmpty) {
      return '$label is required.';
    }
    return null;
  }

  @override
  Widget build(BuildContext context) {
    final viewInsets = MediaQuery.viewInsetsOf(context);
    final screen = MediaQuery.sizeOf(context);
    return PopScope(
      canPop: !_saving,
      child: Material(
        color: Colors.transparent,
        child: AnimatedPadding(
          duration: const Duration(milliseconds: 180),
          curve: Curves.easeOut,
          padding: EdgeInsets.fromLTRB(18, 24, 18, 24 + viewInsets.bottom),
          child: Center(
            child: ConstrainedBox(
              constraints: BoxConstraints(
                maxWidth: 560,
                maxHeight: screen.height * 0.88,
              ),
              child: Stack(
                children: [
                  Container(
                    width: double.infinity,
                    decoration: BoxDecoration(
                      color: Colors.white,
                      borderRadius: BorderRadius.circular(20),
                      boxShadow: [AtlasShadows.surface],
                    ),
                    child: Column(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        Padding(
                          padding: const EdgeInsets.fromLTRB(20, 19, 12, 15),
                          child: Row(
                            children: [
                              Expanded(
                                child: Column(
                                  crossAxisAlignment: CrossAxisAlignment.start,
                                  children: [
                                    Text(
                                      'ADD ADMINISTRATOR',
                                      style: AtlasText.outfit(
                                        color: _primary,
                                        fontSize: 20,
                                        fontWeight: FontWeight.w700,
                                      ),
                                    ),
                                    const SizedBox(height: 2),
                                    Text(
                                      'Create a secure ATLAS admin account.',
                                      style: AtlasText.poppins(
                                        color: _muted,
                                        fontSize: 11.5,
                                      ),
                                    ),
                                  ],
                                ),
                              ),
                              IconButton(
                                tooltip: 'Close',
                                onPressed: _saving
                                    ? null
                                    : () => Navigator.pop(context),
                                style: IconButton.styleFrom(
                                  foregroundColor: _primary,
                                  backgroundColor: _focusBlue.withValues(
                                    alpha: 0.15,
                                  ),
                                  shape: RoundedRectangleBorder(
                                    borderRadius: BorderRadius.circular(12),
                                  ),
                                ),
                                icon: const AtlasIcon(AtlasIcons.close_rounded),
                              ),
                            ],
                          ),
                        ),
                        const Padding(
                          padding: EdgeInsets.symmetric(horizontal: 20),
                          child: Divider(
                            height: 1,
                            thickness: 1,
                            color: AtlasColors.border,
                          ),
                        ),
                        Flexible(
                          child: SingleChildScrollView(
                            padding: const EdgeInsets.all(20),
                            child: Form(
                              key: _formKey,
                              child: Column(
                                children: [
                                  _field(
                                    controller: _adminId,
                                    label: 'Admin ID',
                                    hint: 'Example: ADMIN-001',
                                    icon: AtlasIcons.badge_outlined,
                                    textCapitalization:
                                        TextCapitalization.characters,
                                    validator: (value) =>
                                        _required(value, 'Admin ID'),
                                  ),
                                  const SizedBox(height: 15),
                                  _field(
                                    controller: _fullName,
                                    label: 'Full name',
                                    hint: 'Enter the administrator name',
                                    icon: AtlasIcons.person_outline_rounded,
                                    textCapitalization:
                                        TextCapitalization.words,
                                    validator: (value) =>
                                        _required(value, 'Full name'),
                                  ),
                                  const SizedBox(height: 15),
                                  _field(
                                    controller: _position,
                                    label: 'Position',
                                    hint: 'Enter administrator position',
                                    icon: AtlasIcons.work_outline_rounded,
                                    textCapitalization:
                                        TextCapitalization.words,
                                    validator: (value) =>
                                        _required(value, 'Position'),
                                  ),
                                  const SizedBox(height: 15),
                                  _field(
                                    controller: _email,
                                    label: 'Email address',
                                    hint: 'Enter a valid email',
                                    icon: AtlasIcons.email_outlined,
                                    keyboardType: TextInputType.emailAddress,
                                    validator: _emailValidator,
                                  ),
                                  const SizedBox(height: 15),
                                  _field(
                                    controller: _password,
                                    label: 'Temporary password',
                                    hint: 'Use at least 8 characters',
                                    icon: AtlasIcons.lock_outline_rounded,
                                    obscureText: _hidePassword,
                                    suffixIcon: IconButton(
                                      onPressed: () => setState(
                                        () => _hidePassword = !_hidePassword,
                                      ),
                                      icon: AtlasIcon(
                                        _hidePassword
                                            ? AtlasIcons.visibility_outlined
                                            : AtlasIcons
                                                  .visibility_off_outlined,
                                        color: _muted,
                                      ),
                                    ),
                                    validator: _passwordValidator,
                                  ),
                                  if (_error != null) ...[
                                    const SizedBox(height: 15),
                                    Container(
                                      width: double.infinity,
                                      padding: const EdgeInsets.all(13),
                                      decoration: BoxDecoration(
                                        color: _red,
                                        borderRadius: BorderRadius.circular(12),
                                      ),
                                      child: Text(
                                        _error!,
                                        textAlign: TextAlign.center,
                                        style: AtlasText.poppins(
                                          color: Colors.white,
                                          fontSize: 11.5,
                                          fontWeight: FontWeight.w600,
                                        ),
                                      ),
                                    ),
                                  ],
                                  const SizedBox(height: 20),
                                  SizedBox(
                                    width: double.infinity,
                                    height: 48,
                                    child: AtlasActionShell(
                                      child: FilledButton.icon(
                                        onPressed: _saving ? null : _submit,
                                        style: FilledButton.styleFrom(
                                          backgroundColor: _primary,
                                          foregroundColor: Colors.white,
                                          disabledBackgroundColor: _primary
                                              .withValues(alpha: 0.60),
                                          shape: RoundedRectangleBorder(
                                            borderRadius: BorderRadius.circular(
                                              13,
                                            ),
                                          ),
                                        ),
                                        icon: const AtlasIcon(
                                          AtlasIcons.person_add_alt_1_rounded,
                                          size: 20,
                                        ),
                                        label: Text(
                                          'CREATE ADMINISTRATOR',
                                          style: AtlasText.outfit(
                                            fontSize: 13,
                                            fontWeight: FontWeight.w700,
                                            letterSpacing: 0.4,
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
                      ],
                    ),
                  ),
                  if (_saving)
                    AtlasDismissibleLayer(
                      child: Positioned.fill(
                        child: ColoredBox(
                          color: Colors.black.withValues(alpha: .32),
                          child: Center(
                            child: AtlasFeedback(
                              icon: AtlasIcons.hourglass_top_rounded,
                              color: AtlasColors.primary,
                              title: 'Please wait',
                              message: 'Your request is being processed.',
                              showProgress: true,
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

  String? _emailValidator(String? value) {
    if (value == null || value.trim().isEmpty) {
      return 'Email address is required.';
    }

    return null;
  }

  String? _passwordValidator(String? value) {
    final required = _required(value, 'Password');
    if (required != null) {
      return required;
    }
    if (value!.length < 8) {
      return 'Use at least 8 characters.';
    }
    if (value.length > 128) {
      return 'Use no more than 128 characters.';
    }
    return null;
  }

  Widget _field({
    required TextEditingController controller,
    required String label,
    required String hint,
    required IconData icon,
    required String? Function(String?) validator,
    TextInputType? keyboardType,
    TextCapitalization textCapitalization = TextCapitalization.none,
    bool obscureText = false,
    Widget? suffixIcon,
  }) {
    return _AdminFormField(
      controller: controller,
      label: label,
      hint: hint,
      icon: icon,
      keyboardType: keyboardType,
      textCapitalization: textCapitalization,
      obscureText: obscureText,
      validator: validator,
      suffixIcon: suffixIcon,
    );
  }
}

class _AdminFormField extends StatefulWidget {
  const _AdminFormField({
    required this.controller,
    required this.label,
    required this.hint,
    required this.icon,
    required this.validator,
    this.keyboardType,
    this.textCapitalization = TextCapitalization.none,
    this.obscureText = false,
    this.suffixIcon,
  });
  final TextEditingController controller;
  final String label;
  final String hint;
  final IconData icon;
  final String? Function(String?) validator;
  final TextInputType? keyboardType;
  final TextCapitalization textCapitalization;
  final bool obscureText;
  final Widget? suffixIcon;
  @override
  State<_AdminFormField> createState() => _AdminFormFieldState();
}

class _AdminFormFieldState extends State<_AdminFormField> {
  static const _primary = AtlasColors.primary;
  static const _muted = AtlasColors.muted;
  final FocusNode _focusNode = FocusNode();
  bool _focused = false;
  @override
  void initState() {
    super.initState();
    _focusNode.addListener(_handleFocus);
  }

  void _handleFocus() {
    if (mounted) {
      setState(() => _focused = _focusNode.hasFocus);
    }
  }

  @override
  void dispose() {
    _focusNode.removeListener(_handleFocus);
    _focusNode.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return FormField<String>(
      initialValue: widget.controller.text,
      validator: (_) => widget.validator(widget.controller.text),
      autovalidateMode: AutovalidateMode.onUserInteraction,
      builder: (field) => Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(
            widget.label.toUpperCase(),
            style: AtlasText.outfit(
              color: _primary,
              fontSize: 11,
              fontWeight: FontWeight.w700,
              letterSpacing: 0.55,
            ),
          ),
          const SizedBox(height: 7),
          AnimatedContainer(
            duration: const Duration(milliseconds: 180),
            decoration: BoxDecoration(
              color: Colors.white,
              borderRadius: BorderRadius.circular(12),
              boxShadow: _focused
                  ? [AtlasShadows.focus]
                  : [AtlasShadows.surface],
            ),
            child: AtlasFieldShell(
              child: TextField(
                controller: widget.controller,
                focusNode: _focusNode,
                keyboardType: widget.keyboardType,
                textCapitalization: widget.textCapitalization,
                obscureText: widget.obscureText,
                onChanged: field.didChange,
                style: AtlasText.poppins(color: _primary, fontSize: 12.5),
                decoration: InputDecoration(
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
                  hintText: widget.hint,
                  hintStyle: AtlasText.poppins(color: _muted, fontSize: 11.5),
                  prefixIcon: AtlasIcon(widget.icon, color: _primary, size: 20),
                  suffixIcon: widget.suffixIcon,
                  filled: true,
                  fillColor: Colors.white,
                  contentPadding: const EdgeInsets.symmetric(
                    horizontal: 14,
                    vertical: 15,
                  ),
                  border: OutlineInputBorder(
                    borderRadius: BorderRadius.circular(12),
                    borderSide: BorderSide.none,
                  ),
                  errorBorder: OutlineInputBorder(
                    borderRadius: BorderRadius.circular(12),
                    borderSide: const BorderSide(color: AtlasColors.red),
                  ),
                  focusedErrorBorder: OutlineInputBorder(
                    borderRadius: BorderRadius.circular(12),
                    borderSide: const BorderSide(
                      color: AtlasColors.red,
                      width: 1.7,
                    ),
                  ),
                ),
              ),
            ),
          ),
          if (field.hasError)
            Padding(
              padding: const EdgeInsets.only(left: 14, right: 14, top: 6),
              child: Text(
                field.errorText!,
                style: AtlasText.poppins(
                  color: AtlasColors.red,
                  fontSize: 11.5,
                  height: 1.4,
                ),
              ),
            ),
        ],
      ),
    );
  }
}
