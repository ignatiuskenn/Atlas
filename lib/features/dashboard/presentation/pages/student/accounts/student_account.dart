import '../../../../../../core/services/atlas_student_records.dart';
import '../../../../../../core/services/atlas_student_history.dart';
import '../../../../../../core/services/atlas_service_points.dart';
import '../../../../../../core/services/atlas_operation.dart';
import '../../../../../authentication/presentation/pages/change_email_page.dart';
import '../../../../../authentication/presentation/pages/forgot_password.dart';
import '../../../../../../core/theme/atlas_design.dart';
import '../student_ui.dart';

import 'dart:async';

import '../../../../../../core/widgets/atlas_face_change_pages.dart';

import 'dart:math' as math;

import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:firebase_auth/firebase_auth.dart';
import 'package:flutter/material.dart';

enum _AttendanceFilter { all, absent, present, inOnly, outOnly, excused }

class StudentAccountPage extends StatefulWidget {
  const StudentAccountPage({this.onBack, this.isActive = true, super.key});
  final bool isActive;
  final VoidCallback? onBack;
  @override
  State<StudentAccountPage> createState() => _StudentAccountPageState();
}

class _StudentAccountPageState extends State<StudentAccountPage>
    with SingleTickerProviderStateMixin {
  static const Color _primary = AtlasColors.primary;
  static const Color _background = AtlasColors.background;
  static const Color _focusBlue = AtlasColors.lightBlue;
  static const Color _muted = AtlasColors.muted;
  static const Color _green = AtlasColors.green;
  static const Color _red = AtlasColors.red;
  static const Color _orange = AtlasColors.amber;
  static const Color _purple = AtlasColors.purple;
  static const Color _blue = AtlasColors.blue;
  static const Color _yellow = AtlasColors.yellow;
  static const int _eventsPerPage = 10;
  int _currentPage = 0;
  final bool _isUpdating = false;
  DialogRoute<void>? _processingRoute;
  NavigatorState? _processingNavigator;
  final FirebaseFirestore _firestore = FirebaseFirestore.instance;
  final FirebaseAuth _auth = FirebaseAuth.instance;
  final Map<String, Future<List<_AttendanceRecord>>> _attendanceFutures = {};
  late final TabController _tabController;
  final TextEditingController _attendanceSearchController =
      TextEditingController();
  String _attendanceSearch = '';
  Map<String, dynamic> _student = <String, dynamic>{};
  StreamSubscription<DocumentSnapshot<Map<String, dynamic>>>?
  _profileSubscription;
  bool _loadingProfile = true;
  bool _loggingOut = false;
  String? _profileError;
  _AttendanceFilter _selectedFilter = _AttendanceFilter.absent;
  String get _uid => _auth.currentUser?.uid ?? '';
  String get _studentId =>
      _student['studentId']?.toString().trim().toUpperCase() ?? '';
  String get _fullName {
    final parts = <String>[
      _text('firstName', fallback: ''),
      _text('middleName', fallback: ''),
      _text('lastName', fallback: ''),
    ].where((value) => value.isNotEmpty).toList();
    return parts.isEmpty ? 'Student' : parts.join(' ');
  }

  String get _initials {
    final parts = _fullName
        .split(RegExp(r'\s+'))
        .where((value) => value.isNotEmpty)
        .toList();
    if (parts.isEmpty) {
      return '?';
    }
    if (parts.length == 1) {
      return parts.first[0].toUpperCase();
    }
    return '${parts.first[0]}${parts.last[0]}'.toUpperCase();
  }

  String get _yearLabel {
    final value = _student['yearLevel'];
    final year = value is num
        ? value.toInt()
        : int.tryParse(value?.toString() ?? '');
    switch (year) {
      case 1:
        return '1st Year';
      case 2:
        return '2nd Year';
      case 3:
        return '3rd Year';
      case 4:
        return '4th Year';
      default:
        return year == null ? 'Not available' : 'Year $year';
    }
  }

  AtlasStudentHistory? _history;
  StreamSubscription<QuerySnapshot<Map<String, dynamic>>>? _historyChanges;
  Timer? _historyRefreshTimer;
  String? _profileFingerprint;
  String? _latestHistoryFingerprint;
  bool _historyDirty = false;

  void _watchHistoryChanges() {
    if (!widget.isActive || _historyChanges != null || _history == null) {
      return;
    }
    _historyChanges = _history!.changes().listen(
      (snapshot) {
        final fingerprint = snapshot.docs
            .map((doc) => '${doc.reference.path}:${doc.data()['updatedAt']}')
            .join('|');
        final previous = _latestHistoryFingerprint;
        _latestHistoryFingerprint = fingerprint;
        if (previous != null && previous != fingerprint) {
          _queueHistoryRefresh();
        }
      },
      onError: (Object error) {
        // The explicit history load/refresh presents query errors.
      },
    );
  }

  void _queueHistoryRefresh() {
    if (!widget.isActive || !mounted) {
      _historyDirty = true;
      return;
    }
    _historyRefreshTimer?.cancel();
    _historyRefreshTimer = Timer(const Duration(milliseconds: 250), () {
      if (!mounted || !widget.isActive) {
        return;
      }
      setState(() {
        _historyDirty = false;
        unawaited(_historyChanges?.cancel());
        _historyChanges = null;
        _latestHistoryFingerprint = null;
        _history = null;
        _attendanceFutures.clear();
      });
    });
  }

  @override
  void didUpdateWidget(StudentAccountPage oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.isActive == widget.isActive) {
      return;
    }
    if (widget.isActive) {
      // Hidden tabs do not fetch history. Revisit also catches updates/deletes
      // made while its bounded history listener was detached.
      _historyDirty = false;
      _latestHistoryFingerprint = null;
      _history = null;
      _attendanceFutures.clear();
    } else {
      _historyDirty = true;
      _historyRefreshTimer?.cancel();
      unawaited(_historyChanges?.cancel());
      _historyChanges = null;
    }
  }

  @override
  void initState() {
    super.initState();
    _tabController = TabController(length: 6, initialIndex: 1, vsync: this)
      ..addListener(_handleTabChange);
    _loadProfile();
  }

  @override
  void dispose() {
    unawaited(_profileSubscription?.cancel());
    unawaited(_historyChanges?.cancel());
    _historyRefreshTimer?.cancel();
    _tabController.removeListener(_handleTabChange);
    _tabController.dispose();
    _attendanceSearchController.dispose();
    super.dispose();
  }

  void _handleTabChange() {
    if (_tabController.indexIsChanging) {
      return;
    }
    final filter = _AttendanceFilter.values[_tabController.index];
    if (filter == _selectedFilter) {
      return;
    }
    setState(() {
      _selectedFilter = filter;
      _currentPage = 0;
      _recordsFor(filter);
    });
  }

  void _watchProfile() {
    final uid = _uid;
    if (uid.isEmpty) {
      return;
    }
    unawaited(_profileSubscription?.cancel());
    _profileSubscription =
        AtlasStudentRecords.snapshots(
          _firestore,
          uid,
          includeMetadataChanges: true,
        ).listen(
          (snapshot) {
            if (!mounted ||
                _uid != uid ||
                !snapshot.exists ||
                _loadingProfile) {
              return;
            }
            setState(() {
              final fingerprint = atlasHistoryFingerprint(snapshot.data());
              final previous = _profileFingerprint;
              _profileFingerprint = fingerprint;
              _student = {...?snapshot.data(), '_documentId': snapshot.id};
              if (previous != null && previous != fingerprint) {
                _queueHistoryRefresh();
              }
            });
          },
          onError: (Object error) {
            // Existing data remains visible; pull-to-refresh surfaces read failures.
          },
        );
  }

  Future<void> _loadProfile() async {
    if (_student.isNotEmpty) {
      AtlasHistoryEvents.instance.clear();
    }
    return AtlasOperation.run(() async {
      final atlasAttempt = AtlasOperation.current;

      if (_uid.isEmpty) {
        if (!mounted) {
          return;
        }
        setState(() {
          _loadingProfile = false;
          _profileError = 'Your student session has expired.';
        });
        return;
      }
      setState(() {
        _loadingProfile = true;
        _profileError = null;
      });
      try {
        await _profileSubscription?.cancel();
        _profileSubscription = null;
        atlasAttempt?.check();
        final snapshot = await AtlasOperation.wait(
          (await AtlasStudentRecords.reference(
            _firestore,
            _uid,
          )).get(const GetOptions(source: Source.serverAndCache)),
          atlasAttempt,
        );
        atlasAttempt?.check();
        if (!snapshot.exists) {
          throw const _AccountException('Your student profile was not found.');
        }
        if (!mounted) {
          return;
        }
        setState(() {
          _student = <String, dynamic>{
            ...?snapshot.data(),
            '_documentId': snapshot.id,
          };
          _attendanceFutures.clear();
          _history = null;
          _profileFingerprint = atlasHistoryFingerprint(snapshot.data());
          _selectedFilter = _AttendanceFilter.absent;
          _tabController.index = 1;
          _loadingProfile = false;
        });
        // Subscribe after the initial read so no clearance update is discarded
        // while the profile is loading. The first snapshot catches any change
        // made between the read and attaching the live listener.
        _watchProfile();
      } on _AccountException catch (error) {
        if (!mounted) {
          return;
        }
        setState(() {
          _loadingProfile = false;
          _profileError = error.message;
        });
      } on FirebaseException catch (error) {
        if (!mounted) {
          return;
        }
        setState(() {
          _loadingProfile = false;
          _profileError = error.message ?? 'Your account could not be loaded.';
        });
      } catch (_) {
        if (!mounted) {
          return;
        }
        setState(() {
          _loadingProfile = false;
          _profileError = 'Your account could not be loaded. Please try again.';
        });
      }
    });
  }

  Future<List<_AttendanceRecord>> _loadAttendance(
    _AttendanceFilter filter,
  ) async {
    if (_studentId.isEmpty) {
      throw const _AccountException(
        'Your profile does not contain a valid Student ID.',
      );
    }
    final history = _history ??= AtlasStudentHistory(
      studentId: _studentId,
      pageSize: _eventsPerPage,
    );
    _watchHistoryChanges();
    final records = await history.load(
      status: _statusValue(filter),
      page: _currentPage,
      searching: _attendanceSearch.isNotEmpty,
    );
    return records
        .map(
          (record) => _AttendanceRecord(
            attendance: record.attendance,
            event: record.event,
          ),
        )
        .toList();
  }

  Future<List<_AttendanceRecord>> _recordsFor(_AttendanceFilter filter) {
    if (!widget.isActive) {
      return Future.value(<_AttendanceRecord>[]);
    }
    if (_historyDirty) {
      _historyDirty = false;
      _history = null;
      _attendanceFutures.clear();
    }
    final key = '${filter.name}|$_currentPage|${_attendanceSearch.isNotEmpty}';
    return _attendanceFutures.putIfAbsent(key, () => _loadAttendance(filter));
  }

  void _openForgotPassword() {
    Navigator.of(
      context,
    ).push(MaterialPageRoute<void>(builder: (_) => const ForgotPasswordPage()));
  }

  Future<void> _openChangeEmail() async {
    return AtlasOperation.run(() async {
      final atlasAttempt = AtlasOperation.current;

      if (_isUpdating || _loggingOut) {
        return;
      }
      await Navigator.of(context).push<void>(
        MaterialPageRoute<void>(builder: (_) => const ChangeEmailPage()),
      );
      atlasAttempt?.check();
      if (mounted) {
        setState(() {});
      }
    });
  }

  Future<void> _openChangePassword() async {
    return AtlasOperation.run(() async {
      final atlasAttempt = AtlasOperation.current;

      if (_isUpdating || _loggingOut) {
        return;
      }
      await showDialog<void>(
        context: context,
        barrierDismissible: false,
        barrierColor: Colors.black.withValues(alpha: .32),
        builder: (dialogContext) => _AccountPasswordDialog(
          onSave: _changeAccountPassword,
          onChangeEmail: () {
            Navigator.of(dialogContext).pop();
            unawaited(_openChangeEmail());
          },
        ),
      );
      atlasAttempt?.check();
    });
  }

  Future<bool> _changeAccountPassword(String current, String next) async {
    final atlasAttempt = AtlasOperation.current;

    final user = _auth.currentUser;
    final email = user?.email;
    if (user == null || email == null || email.isEmpty) {
      await _showUpdateError('Your session is invalid. Please sign in again.');
      atlasAttempt?.check();
      return false;
    }
    final confirmed = await _showCenteredConfirmation(
      title: 'Change password?',
      message: 'Use the new password the next time you sign in.',
      icon: AtlasIcons.lock_reset_rounded,
      color: _primary,
      confirmLabel: 'CHANGE',
    );
    atlasAttempt?.check();
    if (confirmed != true || !mounted) {
      return false;
    }
    _startProcessing('ATLAS is changing your account password.');
    String? errorMessage;
    try {
      await user.reauthenticateWithCredential(
        EmailAuthProvider.credential(email: email, password: current),
      );
      atlasAttempt?.check();
      await user.updatePassword(next);
      atlasAttempt?.check();
    } on FirebaseAuthException catch (error) {
      switch (error.code) {
        case 'wrong-password':
        case 'invalid-credential':
          errorMessage = 'The current password is incorrect.';
          break;
        case 'weak-password':
          errorMessage =
              'Choose a stronger password with at least 8 characters.';
          break;
        case 'requires-recent-login':
          errorMessage = 'Sign in again, then retry.';
          break;
        case 'too-many-requests':
          errorMessage = 'Too many attempts. Please wait and try again.';
          break;
        case 'network-request-failed':
          errorMessage = 'Check your internet connection and try again.';
          break;
        default:
          errorMessage = error.message ?? 'The password could not be changed.';
      }
    } catch (_) {
      errorMessage = 'ATLAS could not change your password. Please try again.';
    } finally {
      _stopProcessing();
    }
    if (!mounted) {
      return false;
    }
    if (errorMessage != null) {
      await _showUpdateError(errorMessage);
      atlasAttempt?.check();
      return false;
    }
    await _showSuccess(
      'Password changed successfully. Use your new password next time.',
    );
    atlasAttempt?.check();
    return true;
  }

  Future<void> _logout() async {
    return AtlasOperation.run(() async {
      final atlasAttempt = AtlasOperation.current;

      if (_loggingOut) {
        return;
      }
      final confirmed = await _showCenteredConfirmation(
        title: 'Log out?',
        message: 'You will need to sign in again.',
        icon: AtlasIcons.logout_rounded,
        color: _red,
        confirmLabel: 'LOG OUT',
      );
      atlasAttempt?.check();
      if (confirmed != true || !mounted) {
        return;
      }
      setState(() => _loggingOut = true);
      try {
        await _auth.signOut();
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
        await _showUpdateError('ATLAS could not log out. Please try again.');
        atlasAttempt?.check();
      }
    });
  }

  @override
  Widget build(BuildContext context) {
    return Stack(
      fit: StackFit.expand,
      children: [
        // The dashboard owns the shared header and gradient, just as it does
        // for the attendance tab. Do not paint a second background over it.
        Positioned.fill(child: _buildPageContent()),
        if (_loggingOut)
          AtlasDismissibleLayer(
            child: Positioned.fill(
              child: ColoredBox(
                color: Colors.black.withValues(alpha: .32),
                child: Center(
                  child: AtlasFeedback(
                    icon: AtlasIcons.hourglass_top_rounded,
                    color: AtlasColors.primary,
                    title: 'Logging out',
                    message: 'Please wait while ATLAS signs you out.',
                    showProgress: true,
                  ),
                ),
              ),
            ),
          ),
      ],
    );
  }

  Widget _buildPageContent() {
    return RefreshIndicator(
      color: _primary,
      onRefresh: _loadProfile,
      child: SingleChildScrollView(
        physics: const AlwaysScrollableScrollPhysics(
          parent: ClampingScrollPhysics(),
        ),
        padding: const EdgeInsets.fromLTRB(14, 14, 14, 36),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            if (_loadingProfile)
              _loadingCard()
            else if (_profileError != null)
              _errorCard()
            else ...[
              _profileCard(),
              const SizedBox(height: 16),
              _attendanceSection(),
              const SizedBox(height: 16),
              _securityCard(),
              const SizedBox(height: 16),
              _logoutButton(),
            ],
          ],
        ),
      ),
    );
  }

  Widget _loadingCard() => const _AtlasMessageDialog(
    icon: AtlasIcons.hourglass_top_rounded,
    color: _primary,
    title: 'Please wait',
    message: 'Loading your student account.',
    showProgress: true,
  );
  Widget _errorCard() => _AtlasMessageDialog(
    icon: AtlasIcons.error_outline_rounded,
    color: _red,
    title: 'Unable to load account',
    message: _profileError ?? 'Please try again.',
    primaryLabel: 'TRY AGAIN',
    onPrimary: () => unawaited(_loadProfile()),
  );
  Future<void> _message({
    required String title,
    required String message,
    required Color color,
    required IconData icon,
  }) {
    if (!mounted) {
      return Future<void>.value();
    }
    return showDialog<void>(
      context: context,
      barrierDismissible: false,
      barrierColor: Colors.black.withValues(alpha: .32),
      builder: (dialogContext) => _AtlasMessageDialog(
        icon: icon,
        color: color,
        title: title,
        message: message,
        primaryLabel: 'DONE',
        onPrimary: () => Navigator.pop(dialogContext),
      ),
    );
  }

  void _startProcessing(String message) {
    if (!mounted || _processingRoute != null) {
      return;
    }
    final navigator = Navigator.of(context, rootNavigator: true);
    final route = DialogRoute<void>(
      context: context,
      barrierDismissible: false,
      barrierColor: Colors.black.withValues(alpha: .32),
      builder: (_) => PopScope(
        canPop: false,
        child: _AtlasMessageDialog(
          icon: AtlasIcons.hourglass_top_rounded,
          color: _primary,
          title: 'Please wait',
          message: message,
          showProgress: true,
        ),
      ),
    );
    _processingNavigator = navigator;
    _processingRoute = route;
    navigator.push<void>(route);
  }

  void _stopProcessing() {
    final route = _processingRoute;
    final navigator = _processingNavigator;
    _processingRoute = null;
    _processingNavigator = null;
    if (route != null &&
        route.isActive &&
        navigator != null &&
        navigator.mounted) {
      navigator.removeRoute(route);
    }
  }

  Future<bool?> _showCenteredConfirmation({
    required String title,
    required String message,
    required IconData icon,
    required Color color,
    required String confirmLabel,
  }) => showDialog<bool>(
    context: context,
    barrierDismissible: false,
    builder: (dialogContext) => _AtlasMessageDialog(
      title: title,
      message: message,
      icon: icon,
      color: color,
      primaryLabel: confirmLabel,
      secondaryLabel: 'CANCEL',
      primaryColor: color,
      onPrimary: () => Navigator.pop(dialogContext, true),
      onSecondary: () => Navigator.pop(dialogContext, false),
    ),
  );
  Future<void> _showSuccess(String message) => _message(
    title: 'Success',
    message: message,
    color: _green,
    icon: AtlasIcons.check_circle_outline_rounded,
  );
  Future<void> _showUpdateError(String message) => _message(
    title: 'Unable to complete action',
    message: message,
    color: _red,
    icon: AtlasIcons.error_outline_rounded,
  );
  Widget _profileCard() {
    return Container(
      padding: const EdgeInsets.fromLTRB(19, 22, 19, 21),
      decoration: _cardDecoration(),
      child: Column(
        children: [
          Container(
            width: 76,
            height: 76,
            alignment: Alignment.center,
            decoration: BoxDecoration(
              color: _primary,
              boxShadow: [AtlasShadows.focus],
              borderRadius: BorderRadius.circular(20),
            ),
            child: Text(
              _initials,
              style: AtlasText.outfit(
                color: Colors.white,
                fontSize: 26,
                fontWeight: FontWeight.w800,
              ),
            ),
          ),
          const SizedBox(height: 13),
          Text(
            _fullName,
            textAlign: TextAlign.center,
            style: AtlasText.outfit(
              color: _primary,
              fontSize: 23,
              fontWeight: FontWeight.w700,
            ),
          ),
          const SizedBox(height: 4),
          Text(
            _studentId.isEmpty ? 'Student ID unavailable' : _studentId,
            style: AtlasText.poppins(color: _muted, fontSize: 12.5),
          ),
          const SizedBox(height: 19),
          const Divider(height: 1, color: AtlasColors.border),
          const SizedBox(height: 10),
          _detailRow('First name', _text('firstName')),
          _detailRow('Middle name', _text('middleName')),
          _detailRow('Last name', _text('lastName')),
          _detailRow('Year level', _yearLabel),
          _detailRow('Section', _text('section')),
          _detailRow(
            'Account status',
            _text('accountStatus', fallback: 'Active'),
          ),
          _detailRow(
            'Face enrolled',
            _student['faceEnrolled'] == true ? 'Yes' : 'No',
          ),
          const SizedBox(height: 13),
          _summaryGrid(),
        ],
      ),
    );
  }

  Widget _summaryGrid() => Column(
    children: [
      Row(
        children: [
          Expanded(
            child: _summary('Absent', _number('absent'), AtlasColors.red),
          ),
          const SizedBox(width: 8),
          Expanded(
            child: _summary('Present', _number('present'), AtlasColors.green),
          ),
          const SizedBox(width: 8),
          Expanded(
            child: _summary('In Only', _number('inOnly'), AtlasColors.purple),
          ),
        ],
      ),
      const SizedBox(height: 8),
      Row(
        children: [
          Expanded(
            child: _summary('Out Only', _number('outOnly'), AtlasColors.blue),
          ),
          const SizedBox(width: 8),
          Expanded(
            child: _summary('Excused', _number('excused'), AtlasColors.yellow),
          ),
          const SizedBox(width: 8),
          Expanded(
            child: _summary(
              'Servicing Points',
              _number('servicingPoints'),
              _primary,
              showDuration: true,
            ),
          ),
        ],
      ),
    ],
  );
  void _goToPreviousPage() {
    if (_currentPage > 0) {
      setState(() {
        _currentPage--;
      });
    }
  }

  void _goToNextPage(int totalPages) {
    if (_currentPage < totalPages - 1) {
      setState(() {
        _currentPage++;
      });
    }
  }

  void _goToPage(int page) {
    setState(() {
      _currentPage = page;
    });
  }

  Widget _buildPagination({
    required int effectivePage,
    required int totalPages,
    required int totalResults,
  }) {
    if (totalResults <= _eventsPerPage) {
      return const SizedBox.shrink();
    }
    final visiblePages = _visiblePageIndexes(effectivePage, totalPages);
    return Column(
      children: [
        const SizedBox(height: 10),
        Row(
          children: [
            _paginationArrow(
              tooltip: 'Previous page',
              icon: AtlasIcons.chevron_left_rounded,
              enabled: effectivePage > 0,
              onPressed: _goToPreviousPage,
            ),
            const SizedBox(width: 7),
            Expanded(
              child: Wrap(
                alignment: WrapAlignment.center,
                runSpacing: 6,
                children: visiblePages.map((page) {
                  return Padding(
                    padding: const EdgeInsets.symmetric(horizontal: 3),
                    child: _pageButton(
                      pageIndex: page,
                      selected: page == effectivePage,
                    ),
                  );
                }).toList(),
              ),
            ),
            const SizedBox(width: 7),
            _paginationArrow(
              tooltip: 'Next page',
              icon: AtlasIcons.chevron_right_rounded,
              enabled: effectivePage < totalPages - 1,
              onPressed: () {
                _goToNextPage(totalPages);
              },
            ),
          ],
        ),
        const SizedBox(height: 9),
        Text(
          'Page ${effectivePage + 1} '
          'of $totalPages',
          style: AtlasText.poppins(color: _muted, fontSize: 9),
        ),
      ],
    );
  }

  List<int> _visiblePageIndexes(int currentPage, int totalPages) {
    if (totalPages <= 5) {
      return List<int>.generate(totalPages, (index) => index);
    }
    var start = currentPage - 2;
    var end = currentPage + 2;
    if (start < 0) {
      start = 0;
      end = 4;
    }
    if (end >= totalPages) {
      end = totalPages - 1;
      start = end - 4;
    }
    return List<int>.generate(end - start + 1, (index) => start + index);
  }

  Widget _pageButton({required int pageIndex, required bool selected}) {
    return InkWell(
      onTap: () {
        _goToPage(pageIndex);
      },
      borderRadius: BorderRadius.circular(8),
      child: AnimatedContainer(
        duration: const Duration(milliseconds: 160),
        width: 32,
        height: 32,
        alignment: Alignment.center,
        decoration: BoxDecoration(
          color: selected ? _primary : _focusBlue.withValues(alpha: 0.12),
          borderRadius: BorderRadius.circular(8),
        ),
        child: Text(
          '${pageIndex + 1}',
          style: AtlasText.outfit(
            color: selected ? Colors.white : _primary,
            fontSize: 10.5,
            fontWeight: selected ? FontWeight.w700 : FontWeight.w600,
          ),
        ),
      ),
    );
  }

  Widget _paginationArrow({
    required String tooltip,
    required IconData icon,
    required bool enabled,
    required VoidCallback onPressed,
  }) {
    return IconButton(
      tooltip: tooltip,
      onPressed: enabled ? onPressed : null,
      style: IconButton.styleFrom(
        foregroundColor: _primary,
        disabledForegroundColor: AtlasColors.border,
        backgroundColor: _focusBlue.withValues(alpha: enabled ? 0.14 : 0.05),
        minimumSize: const Size(36, 36),
        maximumSize: const Size(36, 36),
        padding: EdgeInsets.zero,
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(12)),
      ),
      icon: AtlasIcon(icon, size: 20),
    );
  }

  Widget _attendanceSection() {
    return Container(
      padding: const EdgeInsets.fromLTRB(14, 18, 14, 18),
      decoration: _cardDecoration(),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(
            'ATTENDANCE RECORDS',
            style: AtlasText.outfit(
              color: _primary,
              fontSize: 19,
              fontWeight: FontWeight.w700,
              letterSpacing: 0.7,
            ),
          ),
          const SizedBox(height: 4),
          Text(
            'Select a category to review your event attendance.',
            style: AtlasText.poppins(color: _muted, fontSize: 11.5),
          ),
          const SizedBox(height: 15),
          const Divider(height: 1, color: AtlasColors.border),
          const SizedBox(height: 16),
          TextField(
            controller: _attendanceSearchController,
            onChanged: (value) => setState(() {
              _attendanceSearch = value.trim().toLowerCase();
              _currentPage = 0;
            }),
            decoration: InputDecoration(
              hintText: 'Search event name, Event ID or status',
              filled: true,
              fillColor: Colors.white,
              prefixIcon: const AtlasIcon(
                AtlasIcons.search_rounded,
                color: _muted,
              ),
              suffixIcon: _attendanceSearchController.text.isEmpty
                  ? null
                  : IconButton(
                      tooltip: 'Clear search',
                      icon: const AtlasIcon(
                        AtlasIcons.close_rounded,
                        color: _muted,
                      ),
                      onPressed: () => setState(() {
                        _attendanceSearchController.clear();
                        _attendanceSearch = '';
                        _currentPage = 0;
                      }),
                    ),
              border: OutlineInputBorder(
                borderRadius: BorderRadius.circular(12),
                borderSide: const BorderSide(color: AtlasColors.lightBlue),
              ),
              enabledBorder: OutlineInputBorder(
                borderRadius: BorderRadius.circular(12),
                borderSide: const BorderSide(color: AtlasColors.lightBlue),
              ),
              focusedBorder: OutlineInputBorder(
                borderRadius: BorderRadius.circular(12),
                borderSide: const BorderSide(color: _primary, width: 1.5),
              ),
            ),
          ),
          const SizedBox(height: 14),
          Container(
            height: 47,
            padding: const EdgeInsets.all(5),
            decoration: BoxDecoration(
              color: _focusBlue.withValues(alpha: 0.12),
              borderRadius: BorderRadius.circular(12),
            ),
            child: TabBar(
              controller: _tabController,
              isScrollable: true,
              tabAlignment: TabAlignment.start,
              labelPadding: const EdgeInsets.symmetric(horizontal: 13),
              dividerColor: Colors.transparent,
              indicatorSize: TabBarIndicatorSize.tab,
              indicator: BoxDecoration(
                color: Colors.white,
                borderRadius: BorderRadius.circular(12),
                boxShadow: [AtlasShadows.focus],
              ),
              labelColor: _primary,
              unselectedLabelColor: _muted,
              labelStyle: AtlasText.outfit(
                fontSize: 10.5,
                fontWeight: FontWeight.w700,
              ),
              tabs: const [
                Tab(text: 'ALL'),
                Tab(text: 'ABSENT'),
                Tab(text: 'PRESENT'),
                Tab(text: 'IN ONLY'),
                Tab(text: 'OUT ONLY'),
                Tab(text: 'EXCUSED'),
              ],
            ),
          ),
          const SizedBox(height: 15),
          _attendanceTab(_selectedFilter),
        ],
      ),
    );
  }

  Widget _attendanceTab(_AttendanceFilter filter) {
    return FutureBuilder<List<_AttendanceRecord>>(
      future: _recordsFor(filter),
      builder: (context, snapshot) {
        if (snapshot.connectionState == ConnectionState.waiting) {
          return Padding(
            padding: const EdgeInsets.symmetric(vertical: 32),
            child: Center(
              child: Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  const SizedBox(
                    width: 28,
                    height: 28,
                    child: CircularProgressIndicator(
                      color: _primary,
                      strokeWidth: 2.4,
                    ),
                  ),
                  const SizedBox(height: 12),
                  Text(
                    'Loading attendance records.',
                    style: AtlasText.poppins(color: _muted, fontSize: 12),
                  ),
                ],
              ),
            ),
          );
        }
        if (snapshot.hasError) {
          return _attendanceError(filter, snapshot.error);
        }
        final records = (snapshot.data ?? <_AttendanceRecord>[]).where((
          record,
        ) {
          if (_attendanceSearch.isEmpty) {
            return true;
          }
          final name = record.eventName.toLowerCase();
          final code =
              (record.event['eventCode'] ??
                      record.attendance['eventCode'] ??
                      '')
                  .toString()
                  .toLowerCase();
          final status = record.statusLabel.toLowerCase();
          return name.contains(_attendanceSearch) ||
              code.contains(_attendanceSearch) ||
              status.contains(_attendanceSearch) ||
              record.status.toLowerCase().contains(
                _attendanceSearch.replaceAll(' ', ''),
              );
        }).toList();
        final searching = _attendanceSearch.isNotEmpty;
        final totalResults = searching
            ? records.length
            : (_history?.total(_statusValue(filter)) ?? records.length);
        final totalPages = math.max(1, (totalResults / _eventsPerPage).ceil());
        final page = math.min(_currentPage, totalPages - 1);
        if (page != _currentPage) {
          WidgetsBinding.instance.addPostFrameCallback((_) {
            if (mounted && _currentPage != page) {
              setState(() => _currentPage = page);
            }
          });
        }
        if (records.isEmpty) {
          return _attendanceEmpty(filter);
        }
        final first = page * _eventsPerPage;
        final last = math.min(first + _eventsPerPage, totalResults);
        return Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(
              'Showing ${first + 1}–$last of $totalResults records',
              style: AtlasText.poppins(fontSize: 11.5, color: _muted),
            ),
            const SizedBox(height: 13),
            ...(searching ? records.sublist(first, last) : records).map(
              _attendanceCard,
            ),
            _buildPagination(
              effectivePage: page,
              totalPages: totalPages,
              totalResults: totalResults,
            ),
          ],
        );
      },
    );
  }

  Widget _attendanceCard(_AttendanceRecord record) {
    final eventName = record.eventName;
    final date = record.dateLabel;
    final location = record.locationName;
    final status = record.statusLabel;
    final startTime = record.startTimeLabel;
    final statusColor = _statusColor(record.status);
    return Padding(
      padding: const EdgeInsets.only(bottom: 12),
      child: Container(
        width: double.infinity,
        padding: const EdgeInsets.all(14),
        decoration: BoxDecoration(
          color: Colors.white,
          borderRadius: BorderRadius.circular(16),
          boxShadow: [AtlasShadows.accent(statusColor)],
        ),
        child: StudentExpandableCard(
          key: ValueKey(
            record.attendance['eventId'] ??
                record.event['eventId'] ??
                record.eventName,
          ),
          header: StudentEventHeading(
            eventCode: record.event['eventCode']?.toString() ?? '',
            name: eventName,
            date: date,
            time: startTime,
            color: statusColor,
            badge: _badge(status, statusColor),
          ),
          detailsBuilder: (_) => Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              const SizedBox(height: 12),
              const Divider(
                height: 1,
                thickness: 0.7,
                color: AtlasColors.border,
              ),
              const SizedBox(height: 11),
              Row(
                children: [
                  Expanded(
                    child: _attendanceValueTile(
                      label: 'DATE',
                      value: date,
                      icon: AtlasIcons.calendar_month_outlined,
                      color: AtlasColors.blue,
                    ),
                  ),
                  const SizedBox(width: 9),
                  Expanded(
                    child: _attendanceValueTile(
                      label: 'TIME',
                      value: startTime,
                      icon: AtlasIcons.schedule_outlined,
                      color: AtlasColors.blue,
                    ),
                  ),
                ],
              ),
              const SizedBox(height: 10),
              Row(
                children: [
                  Expanded(
                    child: _attendanceValueTile(
                      label: 'TIME IN',
                      value: record.timeInLabel,
                      icon: AtlasIcons.volunteer_activism_outlined,
                      color: AtlasColors.green,
                    ),
                  ),
                  const SizedBox(width: 9),
                  Expanded(
                    child: _attendanceValueTile(
                      label: 'TIME OUT',
                      value: record.timeOutLabel,
                      icon: AtlasIcons.radar_rounded,
                      color: AtlasColors.amber,
                    ),
                  ),
                ],
              ),
              const SizedBox(height: 10),
              Row(
                children: [
                  Expanded(
                    child: _attendanceValueTile(
                      label: 'LOCATION',
                      value: location,
                      icon: AtlasIcons.location_on_outlined,
                      color: AtlasColors.red,
                    ),
                  ),
                  const SizedBox(width: 9),
                  Expanded(
                    child: _attendanceValueTile(
                      label: 'SERVICE POINTS',
                      value: record.servicePointsLabel,
                      icon: AtlasIcons.stars_outlined,
                      color: _orange,
                    ),
                  ),
                ],
              ),
              const SizedBox(height: 12),
              const Divider(
                height: 1,
                thickness: 0.7,
                color: AtlasColors.border,
              ),
              const SizedBox(height: 13),
              SizedBox(
                width: double.infinity,
                height: 48,
                child: AtlasActionShell(
                  child: FilledButton.icon(
                    onPressed: () => _showEventDetails(record),
                    style: FilledButton.styleFrom(
                      foregroundColor: Colors.white,
                      backgroundColor: _primary,
                      shape: RoundedRectangleBorder(
                        borderRadius: BorderRadius.circular(12),
                      ),
                      shadowColor: _focusBlue.withValues(alpha: 0.10),
                      elevation: 0,
                    ),
                    icon: const AtlasIcon(
                      AtlasIcons.visibility_outlined,
                      size: 18,
                    ),
                    label: Text(
                      'VIEW DETAILS',
                      style: AtlasText.outfit(
                        fontSize: 10.5,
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
    );
  }

  Widget _attendanceValueTile({
    required String label,
    required String value,
    required IconData icon,
    required Color color,
  }) {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 10),
      decoration: BoxDecoration(
        color: Colors.white,
        borderRadius: BorderRadius.circular(12),
      ),
      child: Row(
        children: [
          Container(
            width: 30,
            height: 30,
            alignment: Alignment.center,
            decoration: BoxDecoration(
              color: AtlasColors.fill(color),
              borderRadius: BorderRadius.circular(12),
            ),
            child: AtlasIcon(icon, color: color, size: 17),
          ),
          const SizedBox(width: 7),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  label,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: AtlasText.outfit(
                    color: _muted,
                    fontSize: 12,
                    fontWeight: FontWeight.w700,
                    letterSpacing: 0.25,
                  ),
                ),
                const SizedBox(height: 2),
                Text(
                  value,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: AtlasText.poppins(
                    color: AtlasColors.text,
                    fontSize: 12,
                    fontWeight: FontWeight.w600,
                  ),
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }

  Future<void> _showEventDetails(_AttendanceRecord record) async {
    return AtlasOperation.run(() async {
      final atlasAttempt = AtlasOperation.current;

      final color = _statusColor(record.status);
      await showModalBottomSheet<void>(
        context: context,
        isScrollControlled: true,
        useSafeArea: true,
        backgroundColor: Colors.transparent,
        builder: (sheetContext) {
          return DraggableScrollableSheet(
            initialChildSize: 0.80,
            minChildSize: 0.55,
            maxChildSize: 0.95,
            expand: false,
            builder: (_, controller) {
              return Container(
                decoration: const BoxDecoration(
                  color: _background,
                  borderRadius: BorderRadius.vertical(top: Radius.circular(28)),
                ),
                child: Column(
                  children: [
                    const SizedBox(height: 10),
                    Container(
                      width: 42,
                      height: 5,
                      decoration: BoxDecoration(
                        color: AtlasColors.disabled,
                        borderRadius: BorderRadius.circular(20),
                      ),
                    ),
                    Padding(
                      padding: const EdgeInsets.fromLTRB(18, 13, 10, 12),
                      child: Row(
                        children: [
                          Text(
                            'Event Details',
                            style: AtlasText.outfit(
                              color: _primary,
                              fontSize: 21,
                              fontWeight: FontWeight.w700,
                            ),
                          ),
                          const Spacer(),
                          IconButton(
                            onPressed: () => Navigator.pop(sheetContext),
                            icon: const AtlasIcon(AtlasIcons.close_rounded),
                            color: _primary,
                          ),
                        ],
                      ),
                    ),
                    Expanded(
                      child: ListView(
                        controller: controller,
                        padding: const EdgeInsets.fromLTRB(16, 4, 16, 28),
                        children: [
                          Container(
                            padding: const EdgeInsets.all(18),
                            decoration: _cardDecoration(),
                            child: Column(
                              crossAxisAlignment: CrossAxisAlignment.start,
                              children: [
                                Row(
                                  crossAxisAlignment: CrossAxisAlignment.start,
                                  children: [
                                    Expanded(
                                      child: Text(
                                        record.eventName,
                                        style: AtlasText.outfit(
                                          color: _primary,
                                          fontSize: 22,
                                          fontWeight: FontWeight.w700,
                                        ),
                                      ),
                                    ),
                                    _badge(record.statusLabel, color),
                                  ],
                                ),
                                if (record.description.isNotEmpty) ...[
                                  const SizedBox(height: 13),
                                  const Divider(color: AtlasColors.border),
                                  const SizedBox(height: 10),
                                  Text(
                                    record.description,
                                    style: AtlasText.poppins(
                                      color: AtlasColors.greyInk,
                                      fontSize: 12.5,
                                      height: 1.5,
                                    ),
                                  ),
                                ],
                              ],
                            ),
                          ),
                          const SizedBox(height: 14),
                          Container(
                            padding: const EdgeInsets.all(17),
                            decoration: _cardDecoration(),
                            child: Column(
                              children: [
                                _eventRow(
                                  AtlasIcons.calendar_today_outlined,
                                  _blue,
                                  'Event date',
                                  record.dateLabel,
                                ),
                                _eventRow(
                                  AtlasIcons.schedule_rounded,
                                  _orange,
                                  'Start time',
                                  record.startTimeLabel,
                                ),
                                _eventRow(
                                  AtlasIcons.location_on_outlined,
                                  _purple,
                                  'Location',
                                  record.locationName,
                                ),
                                _eventRow(
                                  AtlasIcons.radar_rounded,
                                  AtlasColors.blue,
                                  'Radius',
                                  record.radiusLabel,
                                ),
                                _eventRow(
                                  AtlasIcons.stars_outlined,
                                  _orange,
                                  'Points',
                                  record.pointsLabel,
                                  divider: false,
                                ),
                              ],
                            ),
                          ),
                          const SizedBox(height: 14),
                          Container(
                            padding: const EdgeInsets.all(17),
                            decoration: BoxDecoration(
                              color: AtlasColors.fill(color),
                              borderRadius: BorderRadius.circular(20),
                            ),
                            child: Column(
                              crossAxisAlignment: CrossAxisAlignment.start,
                              children: [
                                Text(
                                  'Your Attendance',
                                  style: AtlasText.outfit(
                                    color: _primary,
                                    fontSize: 18,
                                    fontWeight: FontWeight.w700,
                                  ),
                                ),
                                const SizedBox(height: 14),
                                _eventRow(
                                  AtlasIcons.fact_check_outlined,
                                  color,
                                  'Status',
                                  record.statusLabel,
                                ),
                                _eventRow(
                                  AtlasIcons.login_rounded,
                                  _blue,
                                  'Time in',
                                  record.timeInLabel,
                                ),
                                _eventRow(
                                  AtlasIcons.logout_rounded,
                                  _orange,
                                  'Time out',
                                  record.timeOutLabel,
                                ),
                                _eventRow(
                                  AtlasIcons.stars_outlined,
                                  record.servicePoints > 0 ? _orange : _green,
                                  'Service points',
                                  record.servicePointsLabel,
                                  divider: false,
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
            },
          );
        },
      );
      atlasAttempt?.check();
    });
  }

  Widget _securityCard() {
    return Container(
      padding: const EdgeInsets.all(18),
      decoration: _cardDecoration(),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(
            'ACCOUNT SECURITY',
            style: AtlasText.outfit(
              color: _primary,
              fontSize: 18,
              fontWeight: FontWeight.w700,
            ),
          ),
          const SizedBox(height: 5),
          Text(
            'Manage the security and recovery of your account.',
            style: AtlasText.poppins(color: _muted, fontSize: 11.5),
          ),
          const SizedBox(height: 15),
          const Divider(height: 1, color: AtlasColors.border),
          const SizedBox(height: 15),
          _securityOption(
            'Forgot password',
            'Recover access through your email.',
            AtlasIcons.lock_reset_rounded,
            _openForgotPassword,
          ),
          const SizedBox(height: 10),
          _securityOption(
            'Change password',
            'Update your account password.',
            AtlasIcons.password_rounded,
            _openChangePassword,
          ),
          const SizedBox(height: 10),
          _securityOption(
            'Change email',
            'Verify a new address for login and password resets.',
            AtlasIcons.email_outlined,
            _openChangeEmail,
          ),
          const SizedBox(height: 10),
          _securityOption(
            _student['faceEnrolled'] == true
                ? 'Change facial data'
                : 'Register a face now',
            _student['faceEnrolled'] == true
                ? 'Request approval to update your saved face.'
                : 'Register your face before recording attendance. No approval needed.',
            AtlasIcons.person_outline_rounded,
            () => Navigator.of(context).push<void>(
              MaterialPageRoute(
                builder: (_) => _student['faceEnrolled'] == true
                    ? const StudentFaceChangePage()
                    : const StudentFaceRegistrationPage(startImmediately: true),
              ),
            ),
          ),
        ],
      ),
    );
  }

  Widget _securityOption(
    String title,
    String subtitle,
    IconData icon,
    VoidCallback onTap,
  ) => Material(
    color: _focusBlue.withValues(alpha: 0.10),
    borderRadius: BorderRadius.circular(12),
    child: InkWell(
      onTap: onTap,
      borderRadius: BorderRadius.circular(12),
      child: Padding(
        padding: const EdgeInsets.all(14),
        child: Row(
          children: [
            Container(
              width: 42,
              height: 42,
              alignment: Alignment.center,
              decoration: BoxDecoration(
                color: _focusBlue.withValues(alpha: 0.22),
                borderRadius: BorderRadius.circular(12),
              ),
              child: AtlasIcon(icon, color: _primary),
            ),
            const SizedBox(width: 12),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    title,
                    style: AtlasText.outfit(
                      fontSize: 15,
                      fontWeight: FontWeight.w700,
                      color: _primary,
                    ),
                  ),
                  Text(
                    subtitle,
                    style: AtlasText.poppins(fontSize: 11.5, color: _muted),
                  ),
                ],
              ),
            ),
            const AtlasIcon(
              AtlasIcons.chevron_right_rounded,
              color: _primary,
              size: 20,
            ),
          ],
        ),
      ),
    ),
  );
  Widget _logoutButton() {
    return SizedBox(
      width: double.infinity,
      height: 48,
      child: AtlasActionShell(
        child: FilledButton.icon(
          onPressed: _loggingOut ? null : _logout,
          style: FilledButton.styleFrom(
            foregroundColor: Colors.white,
            backgroundColor: _red,
            disabledForegroundColor: Colors.white,
            disabledBackgroundColor: _red.withValues(alpha: 0.65),
            elevation: 0,
            shadowColor: _red.withValues(alpha: 0.28),
            shape: RoundedRectangleBorder(
              borderRadius: BorderRadius.circular(12),
            ),
          ),
          icon: const AtlasIcon(AtlasIcons.logout_rounded, size: 20),
          label: Text(
            'LOG OUT',
            style: AtlasText.outfit(
              fontSize: 13,
              fontWeight: FontWeight.w700,
              letterSpacing: 0.5,
            ),
          ),
        ),
      ),
    );
  }

  Widget _attendanceError(_AttendanceFilter filter, Object? error) {
    var message = 'Attendance records could not be loaded.';
    if (error is _AccountException) {
      message = error.message;
    }
    if (error is FirebaseException) {
      message = error.code == 'failed-precondition'
          ? 'A Firestore attendance index is required.'
          : error.message ?? message;
    }
    return _AtlasMessageDialog(
      icon: AtlasIcons.error_outline_rounded,
      color: _red,
      title: 'Unable to load attendance',
      message: message,
      primaryLabel: 'TRY AGAIN',
      onPrimary: () {
        setState(() {
          _history = null;
          _attendanceFutures.clear();
          _recordsFor(filter);
        });
      },
    );
  }

  Widget _attendanceEmpty(_AttendanceFilter filter) {
    final color = _statusColor(_statusValue(filter));
    return Center(
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          AtlasIcon(AtlasIcons.event_busy_outlined, color: color, size: 38),
          const SizedBox(height: 11),
          Text(
            _attendanceSearch.isNotEmpty
                ? 'No matching attendance records'
                : filter == _AttendanceFilter.all
                ? 'No attendance records'
                : 'No ${_filterLabel(filter).toLowerCase()} records',
            style: AtlasText.outfit(
              color: _primary,
              fontSize: 16,
              fontWeight: FontWeight.w700,
            ),
          ),
        ],
      ),
    );
  }

  Widget _detailRow(String label, String value) {
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 7),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          SizedBox(
            width: 125,
            child: Text(
              label,
              style: AtlasText.poppins(color: _muted, fontSize: 11.5),
            ),
          ),
          Expanded(
            child: Text(
              value,
              textAlign: TextAlign.right,
              style: AtlasText.poppins(
                color: AtlasColors.text,
                fontSize: 11.5,
                fontWeight: FontWeight.w600,
              ),
            ),
          ),
        ],
      ),
    );
  }

  Widget _summary(
    String label,
    num value,
    Color color, {
    bool showDuration = false,
  }) {
    final cleared = showDuration && _student['cleared'] == true;
    final content = Column(
      mainAxisSize: MainAxisSize.min,
      children: [
        Text(
          AtlasServicePoints.number(value),
          style: AtlasText.outfit(
            color: color == _yellow ? AtlasColors.amber : color,
            fontSize: 20,
            fontWeight: FontWeight.w700,
          ),
        ),
        Text(
          label,
          maxLines: 1,
          overflow: TextOverflow.ellipsis,
          style: AtlasText.poppins(color: _muted, fontSize: 10.5),
        ),
        Visibility(
          visible: showDuration,
          maintainSize: true,
          maintainAnimation: true,
          maintainState: true,
          child: Padding(
            padding: const EdgeInsets.only(top: 4),
            child: Text(
              // Reserve the servicing duration's space in every summary.
              AtlasServicePoints.duration(
                showDuration ? value : _number('servicingPoints'),
              ),
              textAlign: TextAlign.center,
              style: AtlasText.poppins(color: _muted, fontSize: 10),
            ),
          ),
        ),
      ],
    );
    return Container(
      padding: const EdgeInsets.symmetric(vertical: 10),
      decoration: BoxDecoration(
        color: cleared ? AtlasColors.green : AtlasColors.fill(color),
        borderRadius: BorderRadius.circular(12),
      ),
      child: Stack(
        alignment: Alignment.center,
        children: [
          Visibility(
            visible: !cleared,
            maintainSize: true,
            maintainAnimation: true,
            maintainState: true,
            child: content,
          ),
          if (cleared)
            Padding(
              padding: const EdgeInsets.symmetric(horizontal: 4),
              child: Text(
                'CLEARED',
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: AtlasText.outfit(
                  color: Colors.white,
                  fontSize: 16,
                  fontWeight: FontWeight.w700,
                ),
              ),
            ),
        ],
      ),
    );
  }

  Widget _eventRow(
    IconData icon,
    Color color,
    String label,
    String value, {
    bool divider = true,
  }) {
    return Column(
      children: [
        Row(
          children: [
            Container(
              width: 39,
              height: 39,
              alignment: Alignment.center,
              decoration: BoxDecoration(
                color: AtlasColors.fill(color),
                borderRadius: BorderRadius.circular(12),
              ),
              child: AtlasIcon(icon, color: color, size: 21),
            ),
            const SizedBox(width: 11),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    label.toUpperCase(),
                    style: AtlasText.outfit(
                      color: _muted,
                      fontSize: 10,
                      fontWeight: FontWeight.w700,
                    ),
                  ),
                  Text(
                    value,
                    style: AtlasText.poppins(
                      color: _primary,
                      fontSize: 12.5,
                      fontWeight: FontWeight.w600,
                    ),
                  ),
                ],
              ),
            ),
          ],
        ),
        if (divider) ...[
          const SizedBox(height: 12),
          const Divider(height: 1, color: AtlasColors.border),
          const SizedBox(height: 12),
        ],
      ],
    );
  }

  Widget _badge(String label, Color color) {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 5),
      decoration: BoxDecoration(
        color: AtlasColors.fill(color),
        borderRadius: BorderRadius.circular(20),
      ),
      child: Text(
        label.toUpperCase(),
        style: AtlasText.outfit(
          color: AtlasColors.ink(color),
          fontSize: 8.5,
          fontWeight: FontWeight.w700,
        ),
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

  String _text(String field, {String fallback = 'Not available'}) {
    final value = _student[field]?.toString().trim() ?? '';
    return value.isEmpty ? fallback : value;
  }

  num _number(String field) {
    final value = _student[field];
    return AtlasServicePoints.read(value);
  }

  String _statusValue(_AttendanceFilter filter) {
    switch (filter) {
      case _AttendanceFilter.all:
        return 'all';
      case _AttendanceFilter.absent:
        return 'absent';
      case _AttendanceFilter.present:
        return 'present';
      case _AttendanceFilter.inOnly:
        return 'inOnly';
      case _AttendanceFilter.outOnly:
        return 'outOnly';
      case _AttendanceFilter.excused:
        return 'excused';
    }
  }

  String _filterLabel(_AttendanceFilter filter) {
    switch (filter) {
      case _AttendanceFilter.all:
        return 'All';
      case _AttendanceFilter.absent:
        return 'Absent';
      case _AttendanceFilter.present:
        return 'Present';
      case _AttendanceFilter.inOnly:
        return 'In Only';
      case _AttendanceFilter.outOnly:
        return 'Out Only';
      case _AttendanceFilter.excused:
        return 'Excused';
    }
  }

  Color _statusColor(String status) {
    switch (status) {
      case 'present':
        return AtlasColors.green;
      case 'absent':
        return AtlasColors.red;
      case 'inOnly':
        return AtlasColors.purple;
      case 'outOnly':
        return AtlasColors.blue;
      case 'excused':
        return AtlasColors.yellow;
      default:
        return _muted;
    }
  }
}

class _AttendanceRecord {
  const _AttendanceRecord({required this.attendance, required this.event});
  final Map<String, dynamic> attendance;
  final Map<String, dynamic> event;
  String get eventName => _value(event['eventName'], 'Event');
  String get description {
    final value = _value(event['description'], '');
    return value.toLowerCase() == 'n/a' ? '' : value;
  }

  String get locationName => _value(event['locationName'], 'Not provided');
  String get status => _value(attendance['attendanceStatus'], 'absent');
  String get statusLabel {
    switch (status) {
      case 'present':
        return 'Present';
      case 'inOnly':
        return 'In Only';
      case 'outOnly':
        return 'Out Only';
      case 'excused':
        return 'Excused';
      default:
        return 'Absent';
    }
  }

  DateTime get eventDate =>
      _date(event['date']) ??
      _date(event['startTime']) ??
      _date(attendance['createdAt']) ??
      DateTime.fromMillisecondsSinceEpoch(0);
  DateTime? get startTime => _date(event['startTime']);
  DateTime? get timeIn => _date(attendance['timeIn']);
  DateTime? get timeOut =>
      _date(attendance['timeOut'] ?? attendance['timeout']);
  double get servicePoints => _numeric(
    attendance['servicePoints'] ?? attendance['appliedServicePoints'],
  );
  String get dateLabel => eventDate.millisecondsSinceEpoch == 0
      ? 'Date not provided'
      : _formatDate(eventDate);
  String get startTimeLabel =>
      startTime == null ? 'Not provided' : _formatTime(startTime!);
  String get timeInLabel =>
      timeIn == null ? 'No sign-in' : _formatTime(timeIn!);
  String get timeOutLabel =>
      timeOut == null ? 'No sign-out' : _formatTime(timeOut!);
  String get radiusLabel {
    final radius = _numeric(event['radiusMeters']);
    if (radius <= 0) {
      return 'Not provided';
    }
    if (radius >= 1000) {
      return '${_formatNumber(radius / 1000)} km';
    }
    return '${_formatNumber(radius)} meters';
  }

  String get pointsLabel {
    final points = _numeric(event['pointsPerSignature']);
    return '${_formatNumber(points)} ${points == 1 ? 'point' : 'points'}';
  }

  String get servicePointsLabel => _formatNumber(servicePoints);
  static String _value(Object? value, String fallback) {
    final text = value?.toString().trim() ?? '';
    return text.isEmpty ? fallback : text;
  }

  static double _numeric(Object? value) =>
      value is num ? value.toDouble() : double.tryParse('$value') ?? 0;
  static DateTime? _date(Object? value) {
    if (value is Timestamp) {
      return value.toDate();
    }
    if (value is DateTime) {
      return value;
    }
    if (value is String) {
      return DateTime.tryParse(value);
    }
    return null;
  }

  static String _formatNumber(double value) => value == value.roundToDouble()
      ? value.round().toString()
      : value.toStringAsFixed(1);
  static String _formatDate(DateTime value) {
    const months = <String>[
      'Jan',
      'Feb',
      'Mar',
      'Apr',
      'May',
      'Jun',
      'Jul',
      'Aug',
      'Sept',
      'Oct',
      'Nov',
      'Dec',
    ];
    return '${months[value.month - 1]} ${value.day}, ${value.year}';
  }

  static String _formatTime(DateTime value) {
    final hour = value.hour == 0
        ? 12
        : value.hour > 12
        ? value.hour - 12
        : value.hour;
    final minute = value.minute.toString().padLeft(2, '0');
    return '$hour:$minute ${value.hour >= 12 ? 'PM' : 'AM'}';
  }
}

class _AccountException implements Exception {
  const _AccountException(this.message);
  final String message;
  @override
  String toString() => message;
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

class _AccountPasswordDialog extends StatefulWidget {
  const _AccountPasswordDialog({
    required this.onSave,
    required this.onChangeEmail,
  });
  final VoidCallback onChangeEmail;
  final Future<bool> Function(String current, String next) onSave;
  @override
  State<_AccountPasswordDialog> createState() => _AccountPasswordDialogState();
}

class _AccountPasswordDialogState extends State<_AccountPasswordDialog> {
  static const _primary = AtlasColors.primary;
  static const _focusBlue = AtlasColors.lightBlue;
  static const _muted = AtlasColors.muted;
  static const _red = AtlasColors.red;
  final _formKey = GlobalKey<FormState>();
  final _currentPassword = TextEditingController();
  final _newPassword = TextEditingController();
  final _confirmPassword = TextEditingController();
  final _currentFocus = FocusNode();
  final _newFocus = FocusNode();
  final _confirmFocus = FocusNode();
  bool _hideCurrent = true;
  bool _hideNew = true;
  bool _hideConfirm = true;
  bool _saving = false;
  @override
  void dispose() {
    _currentPassword.dispose();
    _newPassword.dispose();
    _confirmPassword.dispose();
    _currentFocus.dispose();
    _newFocus.dispose();
    _confirmFocus.dispose();
    super.dispose();
  }

  Future<void> _changePassword() async {
    return AtlasOperation.run(() async {
      final atlasAttempt = AtlasOperation.current;

      if (_saving || !(_formKey.currentState?.validate() ?? false)) {
        return;
      }
      FocusManager.instance.primaryFocus?.unfocus();
      setState(() => _saving = true);
      try {
        final changed = await widget.onSave(
          _currentPassword.text,
          _newPassword.text,
        );
        atlasAttempt?.check();
        if (!mounted) {
          return;
        }
        if (changed) {
          Navigator.pop(context);
        }
      } finally {
        if (mounted) {
          setState(() => _saving = false);
        }
      }
    });
  }

  @override
  Widget build(BuildContext context) => PopScope(
    canPop: !_saving,
    child: Dialog(
      backgroundColor: Colors.transparent,
      insetPadding: const EdgeInsets.symmetric(horizontal: 22, vertical: 24),
      child: ConstrainedBox(
        constraints: BoxConstraints(
          maxWidth: 520,
          maxHeight: MediaQuery.sizeOf(context).height * 0.85,
        ),
        child: SingleChildScrollView(child: _buildPasswordCard()),
      ),
    ),
  );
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
            Row(
              children: [
                Expanded(
                  child: Text(
                    'CHANGE PASSWORD',
                    style: AtlasText.outfit(
                      color: _primary,
                      fontSize: 23,
                      fontWeight: FontWeight.w700,
                      letterSpacing: 0.5,
                    ),
                  ),
                ),
                IconButton(
                  onPressed: _saving ? null : () => Navigator.pop(context),
                  tooltip: 'Close',
                  style: IconButton.styleFrom(
                    backgroundColor: _focusBlue.withValues(alpha: 0.15),
                    foregroundColor: _primary,
                    shape: RoundedRectangleBorder(
                      borderRadius: BorderRadius.circular(12),
                    ),
                  ),
                  icon: const AtlasIcon(AtlasIcons.close_rounded, size: 20),
                ),
              ],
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
            const SizedBox(height: 10),
            SizedBox(
              width: double.infinity,
              child: OutlinedButton.icon(
                onPressed: _saving ? null : widget.onChangeEmail,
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
}
