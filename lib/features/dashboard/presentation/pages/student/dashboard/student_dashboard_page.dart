import '../../../../../../core/services/atlas_student_records.dart';
import '../../../../../../core/services/atlas_service_points.dart';
import '../../../../../../core/services/atlas_operation.dart';
import '../../../../../../core/theme/atlas_design.dart';
import '../student_ui.dart';
import '../../../../../../core/services/atlas_firestore_cache.dart';

import 'dart:async';
import 'dart:math' as math;

import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:firebase_auth/firebase_auth.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:atlas/features/face_recognition/data/services/student_face_embedding_store.dart';

import '../attendance/check_location.dart';
import '../accounts/student_account.dart';
import '../attendance/student_attendance.dart';
import '../events/student_events.dart';
import '../excuses/submit_excuse_letter.dart';

class StudentDashboardPage extends StatefulWidget {
  const StudentDashboardPage({this.initialIndex = 0, super.key});
  final int initialIndex;
  @override
  State<StudentDashboardPage> createState() => _StudentDashboardPageState();
}

class _StudentDashboardPageState extends State<StudentDashboardPage>
    with WidgetsBindingObserver {
  static const Color _primary = AtlasColors.primary;
  static const Color _background = AtlasColors.background;
  static const Color _focusBlue = AtlasColors.lightBlue;
  static const Color _muted = AtlasColors.muted;
  final FirebaseAuth _auth = FirebaseAuth.instance;
  final FirebaseFirestore _firestore = FirebaseFirestore.instance;
  final GlobalKey<ScaffoldState> _scaffoldKey = GlobalKey<ScaffoldState>();
  Timer? _systemUiTimer;
  StreamSubscription<DocumentSnapshot<Map<String, dynamic>>>? _faceCacheChanges;
  late int _selectedIndex;
  final Set<int> _visitedTabs = {};
  String get _uid => _auth.currentUser?.uid ?? '';
  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    _selectedIndex = widget.initialIndex.clamp(0, 3);
    _visitedTabs.add(_selectedIndex);
    if (_uid.isNotEmpty) {
      _faceCacheChanges = StudentFaceEmbeddingStore.instance.watchForUid(_uid);
    }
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
    unawaited(_faceCacheChanges?.cancel());
    SystemChrome.setEnabledSystemUIMode(SystemUiMode.edgeToEdge);
    super.dispose();
  }

  void _selectPage(int index) {
    Navigator.of(context).maybePop();
    if (_selectedIndex != index) {
      setState(() {
        _selectedIndex = index;
        _visitedTabs.add(index);
      });
    }
    _showSystemBars();
  }

  Future<void> _confirmLogout() async {
    return AtlasOperation.run(() async {
      final atlasAttempt = AtlasOperation.current;

      if (_scaffoldKey.currentState?.isEndDrawerOpen ?? false) {
        Navigator.of(context).pop();
      }
      final shouldLogout = await showDialog<bool>(
        context: context,
        barrierDismissible: false,
        builder: (dialogContext) => _AtlasMessageDialog(
          icon: AtlasIcons.logout_rounded,
          color: AtlasColors.red,
          title: 'Log out?',
          message: 'You will need to sign in again to access your account.',
          primaryLabel: 'LOG OUT',
          secondaryLabel: 'CANCEL',
          primaryColor: AtlasColors.red,
          onPrimary: () => Navigator.pop(dialogContext, true),
          onSecondary: () => Navigator.pop(dialogContext, false),
        ),
      );
      atlasAttempt?.check();
      if (shouldLogout != true || !mounted) {
        _showSystemBars();
        return;
      }
      try {
        final signedInUid = _auth.currentUser?.uid;
        try {
          if (signedInUid != null && signedInUid.isNotEmpty) {
            await StudentFaceEmbeddingStore.instance.clearForUid(signedInUid);
            atlasAttempt?.check();
          } else {
            await StudentFaceEmbeddingStore.instance.clearCurrentStudent();
            atlasAttempt?.check();
          }
        } catch (_) {
          // Retry using the current-session pointer if its UID record was stale.
          try {
            await StudentFaceEmbeddingStore.instance.clearCurrentStudent();
            atlasAttempt?.check();
          } catch (_) {
            // Continue with Firebase sign-out so no authenticated session remains.
          }
        }
        await _auth.signOut();
        atlasAttempt?.check();
        if (!mounted) {
          return;
        }
        Navigator.pushNamedAndRemoveUntil(context, '/login', (route) => false);
      } catch (_) {
        if (mounted) {
          _showMessage('Logout failed. Please try again.', isError: true);
        }
      }
    });
  }

  void _showMessage(String message, {bool isError = false}) {
    unawaited(
      showDialog<void>(
        context: context,
        barrierDismissible: false,
        builder: (dialogContext) => _AtlasMessageDialog(
          icon: isError
              ? AtlasIcons.error_outline_rounded
              : AtlasIcons.check_circle_outline_rounded,
          color: isError ? AtlasColors.red : AtlasColors.green,
          title: isError ? 'Something went wrong' : 'Success',
          message: message,
          primaryLabel: 'OK',
          onPrimary: () => Navigator.pop(dialogContext),
        ),
      ),
    );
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
        resizeToAvoidBottomInset: false,
        extendBody: false,
        endDrawer: _buildSideMenu(),
        onEndDrawerChanged: (opened) {
          if (!opened) {
            _showSystemBars();
          }
        },
        body: SafeArea(
          top: false,
          bottom: false,
          child: Stack(
            fit: StackFit.expand,
            children: [
              _buildHeader(statusBarHeight),
              Positioned.fill(
                top: statusBarHeight + 94,
                bottom: 0,
                child: IndexedStack(
                  index: _selectedIndex,
                  children: [
                    if (_visitedTabs.contains(0))
                      _StudentHomeTab(uid: _uid, firestore: _firestore)
                    else
                      const SizedBox.shrink(),
                    if (_visitedTabs.contains(1))
                      StudentEventsPage(onBack: () => _selectPage(0))
                    else
                      const SizedBox.shrink(),
                    if (_visitedTabs.contains(2))
                      StudentAttendancePage(
                        isActive: _selectedIndex == 2,
                        onBack: () => _selectPage(0),
                      )
                    else
                      const SizedBox.shrink(),
                    if (_visitedTabs.contains(3))
                      StudentAccountPage(
                        isActive: _selectedIndex == 3,
                        onBack: () => _selectPage(0),
                      )
                    else
                      const SizedBox.shrink(),
                  ],
                ),
              ),
              _buildHeaderBranding(statusBarHeight),
            ],
          ),
        ),
        bottomNavigationBar: StudentNavigationInset(
          child: _buildBottomNavigation(),
        ),
      ),
    );
  }

  Widget _buildHeader(double statusBarHeight) {
    return Positioned(
      top: 0,
      left: 0,
      right: 0,
      child: IgnorePointer(
        child: SizedBox(
          height: statusBarHeight + 275,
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
              CustomPaint(painter: _HeaderHoneycombPainter(color: _focusBlue)),
            ],
          ),
        ),
      ),
    );
  }

  Widget _buildHeaderBranding(double statusBarHeight) {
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
                  'Attendance Tracking, Logging,\n& Analytics System',
                  style: AtlasText.poppins(
                    color: AtlasColors.lightFill,
                    fontSize: 9.5,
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
                    border: Border.all(
                      color: Colors.white.withValues(alpha: 0.16),
                    ),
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
                          fontSize: 15,
                          fontWeight: FontWeight.w700,
                          letterSpacing: 0.6,
                        ),
                      ),
                      const SizedBox(height: 3),
                      Text(
                        'ATLAS student portal',
                        style: AtlasText.poppins(
                          color: AtlasColors.lightFill,
                          fontSize: 11.5,
                          fontWeight: FontWeight.w400,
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
          Expanded(
            child: ListView(
              padding: const EdgeInsets.symmetric(vertical: 14),
              children: [
                _drawerItem(
                  icon: AtlasIcons.home_outlined,
                  title: 'Dashboard',
                  subtitle: 'View upcoming and ongoing events',
                  onTap: () => _selectPage(0),
                ),
                _drawerItem(
                  icon: AtlasIcons.fact_check_outlined,
                  title: 'Attendance',
                  subtitle: 'Review your attendance records',
                  onTap: () => _selectPage(2),
                ),
                _drawerItem(
                  icon: AtlasIcons.description_outlined,
                  title: 'Excuse letters',
                  subtitle: 'View your submitted excuse letters',
                  onTap: () => _openSidebarRoute('/student-excuse-letters'),
                ),
                _drawerItem(
                  icon: AtlasIcons.cloud_off_outlined,
                  title: 'Offline attendance',
                  subtitle: 'Submit offline attendance requests',
                  onTap: () => _openSidebarRoute('/offline-attendance'),
                ),
                _drawerItem(
                  icon: AtlasIcons.person_outline_rounded,
                  title: 'Account',
                  subtitle: 'View your student profile',
                  onTap: () => _selectPage(3),
                ),
                const Padding(
                  padding: EdgeInsets.symmetric(horizontal: 18, vertical: 10),
                  child: Divider(height: 1, color: AtlasColors.border),
                ),
                _drawerItem(
                  icon: AtlasIcons.logout_rounded,
                  title: 'Log out',
                  subtitle: 'Return to student login',
                  foregroundColor: AtlasColors.red,
                  backgroundColor: AtlasColors.redFill,
                  onTap: _confirmLogout,
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }

  void _openSidebarRoute(String route) {
    if (_scaffoldKey.currentState?.isEndDrawerOpen ?? false) {
      Navigator.of(context).pop();
    }
    Navigator.of(context).pushNamed(route);
    _showSystemBars();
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
              selectedIcon: AtlasIcons.home_rounded,
            ),
            _navigationItem(
              index: 1,
              label: 'Events',
              icon: AtlasIcons.calendar_month_outlined,
              selectedIcon: AtlasIcons.calendar_month_rounded,
            ),
            _navigationItem(
              index: 2,
              label: 'Attendance',
              icon: AtlasIcons.fact_check_outlined,
              selectedIcon: AtlasIcons.fact_check_rounded,
            ),
            _navigationItem(
              index: 3,
              label: 'Account',
              icon: AtlasIcons.person_outline_rounded,
              selectedIcon: AtlasIcons.person_rounded,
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
    required IconData selectedIcon,
  }) {
    final selected = _selectedIndex == index;
    final color = selected ? _primary : AtlasColors.muted;
    return Expanded(
      child: InkWell(
        onTap: () => _selectPage(index),
        borderRadius: BorderRadius.circular(12),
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
                child: AtlasIcon(
                  selected ? selectedIcon : icon,
                  color: color,
                  size: 21,
                ),
              ),
              const SizedBox(height: 2),
              Text(
                label,
                style: AtlasText.poppins(
                  color: AtlasColors.ink(color),
                  fontSize: 10.5,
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

class _StudentHomeTab extends StatelessWidget {
  const _StudentHomeTab({required this.uid, required this.firestore});
  final String uid;
  final FirebaseFirestore firestore;
  static const Color _primary = AtlasColors.primary;
  @override
  Widget build(BuildContext context) {
    return StreamBuilder<DocumentSnapshot<Map<String, dynamic>>>(
      stream: uid.isEmpty
          ? const Stream.empty()
          : AtlasStudentRecords.cachedSnapshots(firestore, uid),
      builder: (context, studentSnapshot) {
        final student = studentSnapshot.data?.data() ?? <String, dynamic>{};
        final firstName = _string(student['firstName']);
        return RefreshIndicator(
          color: _primary,
          onRefresh: () async {
            if (uid.isNotEmpty) {
              await (await AtlasStudentRecords.reference(
                firestore,
                uid,
              )).get(const GetOptions(source: Source.server));
            }
          },
          child: ListView(
            physics: const AlwaysScrollableScrollPhysics(
              parent: BouncingScrollPhysics(),
            ),
            padding: const EdgeInsets.fromLTRB(14, 14, 14, 38),
            children: [
              _welcomeCard(firstName),
              const SizedBox(height: 16),
              _activeEventCard(
                context,
                studentId: _string(student['studentId']).toUpperCase(),
              ),
              const SizedBox(height: 16),
              _attendanceOverview(student, studentSnapshot.connectionState),
            ],
          ),
        );
      },
    );
  }

  Widget _welcomeCard(String firstName) {
    return Container(
      width: double.infinity,
      padding: const EdgeInsets.all(18),
      decoration: _cardDecoration(),
      child: Row(
        children: [
          Container(
            width: 52,
            height: 52,
            alignment: Alignment.center,
            decoration: BoxDecoration(
              color: AtlasColors.primaryFill,
              borderRadius: BorderRadius.circular(16),
            ),
            child: const AtlasIcon(
              AtlasIcons.waving_hand_rounded,
              color: _primary,
              size: 27,
            ),
          ),
          const SizedBox(width: 13),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  firstName.isEmpty ? 'Welcome!' : 'Welcome, $firstName!',
                  style: AtlasText.outfit(
                    color: _primary,
                    fontSize: 15,
                    fontWeight: FontWeight.w700,
                  ),
                ),
                const SizedBox(height: 3),
                Text(
                  'View events and keep track of your attendance.',
                  style: AtlasText.poppins(
                    color: AtlasColors.muted,
                    fontSize: 12.5,
                    height: 1.4,
                  ),
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }

  Widget _activeEventCard(BuildContext context, {required String studentId}) {
    return Container(
      padding: const EdgeInsets.all(17),
      decoration: _cardDecoration(),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          _heading(
            'UPCOMING AND ONGOING EVENTS',
            'Ongoing events first, followed by upcoming events',
          ),
          const SizedBox(height: 14),
          StreamBuilder<QuerySnapshot<Map<String, dynamic>>>(
            stream: firestore
                .collection('events')
                .where('status', whereIn: const ['upcoming', 'ongoing'])
                .orderBy('startTime')
                .limit(20)
                .atlasSnapshots(),
            builder: (context, snapshot) {
              if (snapshot.connectionState == ConnectionState.waiting &&
                  !snapshot.hasData) {
                return const _LoadingCard(message: 'Loading events...');
              }
              if (snapshot.hasError) {
                return const _EmptyState(
                  icon: AtlasIcons.cloud_off_outlined,
                  title: 'Unable to load events',
                  message: 'Check your connection and Firestore permissions.',
                );
              }
              final events =
                  (snapshot.data?.docs ?? [])
                      .map(
                        (document) => <String, dynamic>{
                          ...document.data(),
                          '_documentId': document.id,
                        },
                      )
                      .where((event) {
                        final status = _string(event['status']).toLowerCase();
                        return status == 'upcoming' || status == 'ongoing';
                      })
                      .toList()
                    ..sort((a, b) {
                      final aOngoing =
                          _string(a['status']).toLowerCase() == 'ongoing';
                      final bOngoing =
                          _string(b['status']).toLowerCase() == 'ongoing';
                      if (aOngoing != bOngoing) {
                        return aOngoing ? -1 : 1;
                      }
                      final aStart = _eventSortDate(a);
                      final bStart = _eventSortDate(b);
                      if (aStart == null && bStart != null) {
                        return 1;
                      }
                      if (aStart != null && bStart == null) {
                        return -1;
                      }
                      if (aStart != null && bStart != null) {
                        final result = bStart.compareTo(aStart);
                        if (result != 0) {
                          return result;
                        }
                      }
                      return _string(a['_documentId'])
                          .compareTo(_string(b['_documentId']));
                    });
              if (events.isEmpty) {
                return const _EmptyState(
                  icon: AtlasIcons.event_available_outlined,
                  title: 'No upcoming or ongoing events',
                  message: 'Upcoming and ongoing events will appear here.',
                );
              }
              if (studentId.isEmpty) {
                return const _EmptyState(
                  icon: AtlasIcons.person_off_outlined,
                  title: 'Student profile unavailable',
                  message: 'Your Student ID could not be loaded.',
                );
              }
              return Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  for (var index = 0; index < events.length; index++) ...[
                    if (index > 0) const SizedBox(height: 14),
                    Builder(
                      key: ValueKey(events[index]['_documentId']),
                      builder: (context) {
                        final event = events[index];
                        final eventId = _string(event['_documentId']);
                        final ongoing =
                            _string(event['status']).toLowerCase() == 'ongoing';
                        final phase = _string(event['attendancePhase']);
                        final start = _date(event['startTime']);
                        return StreamBuilder<
                          DocumentSnapshot<Map<String, dynamic>>
                        >(
                          stream: firestore
                              .collection('events')
                              .doc(eventId)
                              .collection('attendance')
                              .doc(studentId)
                              .atlasSnapshots(),
                          builder: (context, attendanceSnapshot) {
                            final attendance =
                                attendanceSnapshot.data?.data() ??
                                <String, dynamic>{};
                            return StreamBuilder<
                              DocumentSnapshot<Map<String, dynamic>>
                            >(
                              stream: firestore
                                  .collection('excuseLetters')
                                  .doc('${eventId}_$uid')
                                  .atlasSnapshots(),
                              builder: (context, excuseSnapshot) {
                                final excuseLoading =
                                    excuseSnapshot.hasError ||
                                    (excuseSnapshot.connectionState ==
                                            ConnectionState.waiting &&
                                        !excuseSnapshot.hasData);
                                final alreadySubmitted =
                                    (excuseSnapshot.data?.exists ?? false) &&
                                    excuseSnapshot.data?.data()?['status'] !=
                                        'rejected';
                                return _CurrentEventCard(
                                  event: event,
                                  attendance: attendance,
                                  attendanceLoading:
                                      attendanceSnapshot.hasError ||
                                      attendanceSnapshot.connectionState ==
                                              ConnectionState.waiting &&
                                          !attendanceSnapshot.hasData,
                                  excuseLoading: excuseLoading,
                                  excuseSubmitted: alreadySubmitted,
                                  ongoing: ongoing,
                                  phase: phase,
                                  start: start,
                                  onAttendanceAction: (action) {
                                    Navigator.of(context).push(
                                      MaterialPageRoute<void>(
                                        builder: (_) => CheckLocationPage(
                                          eventId: eventId,
                                          attendanceAction: action,
                                        ),
                                      ),
                                    );
                                  },
                                  onAlreadyRecorded: (message) =>
                                      _showExcuseError(context, message),
                                  onSubmitExcuse: () =>
                                      _openExcuseSubmission(context, eventId),
                                );
                              },
                            );
                          },
                        );
                      },
                    ),
                  ],
                ],
              );
            },
          ),
        ],
      ),
    );
  }

  Widget _attendanceOverview(
    Map<String, dynamic> student,
    ConnectionState state,
  ) {
    return Container(
      padding: const EdgeInsets.all(17),
      decoration: _cardDecoration(),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          _heading('ATTENDANCE OVERVIEW', 'Your cumulative attendance totals'),
          const SizedBox(height: 8),
          if (state == ConnectionState.waiting && student.isEmpty)
            const _LoadingCard(message: 'Loading attendance summary...')
          else
            GridView.count(
              padding: EdgeInsets.zero,
              crossAxisCount: 3,
              shrinkWrap: true,
              physics: const NeverScrollableScrollPhysics(),
              mainAxisSpacing: 9,
              crossAxisSpacing: 9,
              childAspectRatio: 1.02,
              children: [
                _metric(
                  'Present',
                  _integer(student['present']),
                  AtlasColors.green,
                ),
                _metric('Absent', _integer(student['absent']), AtlasColors.red),
                _metric(
                  'In Only',
                  _integer(student['inOnly']),
                  AtlasColors.purple,
                ),
                _metric(
                  'Out Only',
                  _integer(student['outOnly']),
                  AtlasColors.blue,
                ),
                _metric(
                  'Excused',
                  _integer(student['excused']),
                  AtlasColors.yellow,
                ),
                _metric(
                  'Points',
                  AtlasServicePoints.read(student['servicingPoints']),
                  _primary,
                ),
              ],
            ),
        ],
      ),
    );
  }

  Widget _metric(String label, num value, Color color) {
    return Container(
      padding: const EdgeInsets.all(10),
      decoration: BoxDecoration(
        color: AtlasColors.fill(color),
        borderRadius: BorderRadius.circular(12),
      ),
      child: Column(
        mainAxisAlignment: MainAxisAlignment.center,
        children: [
          Text(
            AtlasServicePoints.number(value),
            style: AtlasText.outfit(
              color: AtlasColors.ink(color),
              fontSize: 23,
              fontWeight: FontWeight.w800,
            ),
          ),
          const SizedBox(height: 3),
          Text(
            label,
            textAlign: TextAlign.center,
            style: AtlasText.poppins(
              color: AtlasColors.greyInk,
              fontSize: 10.5,
              fontWeight: FontWeight.w600,
            ),
          ),
          if (label == 'Points') ...[
            const SizedBox(height: 4),
            Text(
              AtlasServicePoints.duration(value),
              textAlign: TextAlign.center,
              style: AtlasText.poppins(
                color: AtlasColors.greyInk,
                fontSize: 10,
              ),
            ),
          ],
        ],
      ),
    );
  }

  Widget _heading(String title, String subtitle) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text(
          title,
          style: AtlasText.outfit(
            color: _primary,
            fontSize: 18,
            fontWeight: FontWeight.w800,
            letterSpacing: 0.45,
          ),
        ),
        const SizedBox(height: 3),
        Text(
          subtitle,
          style: AtlasText.poppins(
            color: AtlasColors.muted,
            fontSize: 11.5,
            fontWeight: FontWeight.w400,
          ),
        ),
        const SizedBox(height: 10),
        const Divider(height: 1, thickness: 0.7, color: AtlasColors.border),
      ],
    );
  }

  Future<void> _openExcuseSubmission(
    BuildContext context,
    String eventId,
  ) async {
    return AtlasOperation.run(() async {
      final atlasAttempt = AtlasOperation.current;

      if (uid.isEmpty) {
        _showExcuseError(context, 'Your session has expired. Log in again.');
        return;
      }
      final navigator = Navigator.of(context);
      final loadingRoute = DialogRoute<void>(
        context: context,
        barrierDismissible: false,
        builder: (_) => const PopScope(
          canPop: false,
          child: _AtlasMessageDialog(
            icon: AtlasIcons.hourglass_top_rounded,
            color: AtlasColors.primary,
            title: 'Please wait',
            message: 'ATLAS is checking your excuse-letter eligibility.',
            showProgress: true,
          ),
        ),
      );
      unawaited(navigator.push(loadingRoute));
      String? failure;
      try {
        final student = await AtlasOperation.wait(
          (await AtlasStudentRecords.reference(
            firestore,
            uid,
          )).get(const GetOptions(source: Source.server)),
          atlasAttempt,
        );
        atlasAttempt?.check();
        final studentId =
            student.data()?['studentId']?.toString().trim().toUpperCase() ?? '';
        if (studentId.isEmpty) {
          throw StateError('Student ID unavailable.');
        }
        final keys = {studentId, uid};
        final records = await AtlasOperation.wait(
          Future.wait(
            keys.map(
              (key) => firestore
                  .collection('events')
                  .doc(eventId)
                  .collection('attendance')
                  .doc(key)
                  .get(const GetOptions(source: Source.server)),
            ),
          ),
          atlasAttempt,
        );
        atlasAttempt?.check();
        if (records.any((record) => _hasRecordedSignIn(record.data() ?? {}))) {
          failure = 'You have already signed in. Excuse submission is unavailable for this event.';
        } else {
          final letter = await AtlasOperation.wait(
            firestore
                .collection('excuseLetters')
                .doc('${eventId}_$uid')
                .get(const GetOptions(source: Source.server)),
            atlasAttempt,
          );
          atlasAttempt?.check();
          if (letter.exists && letter.data()?['status'] != 'rejected') {
            failure = 'You already submitted an excuse letter for this event.';
          }
        }
      } on FirebaseException catch (error) {
        failure = error.code == 'permission-denied'
            ? 'Firestore access rules prevented the eligibility check. '
                  'An administrator needs to update the attendance and '
                  'excuse-letter rules for upcoming events.'
            : 'ATLAS could not check eligibility. Check your connection '
                  'and try again.';
      } catch (_) {
        failure = 'ATLAS could not check your excuse-letter eligibility.';
      } finally {
        if (navigator.mounted && loadingRoute.isActive) {
          navigator.removeRoute(loadingRoute);
        }
      }
      if (!context.mounted) {
        return;
      }
      if (failure != null) {
        _showExcuseError(context, failure);
        return;
      }
      final confirmed = await showDialog<bool>(
        context: context,
        barrierDismissible: false,
        builder: (dialogContext) => _AtlasMessageDialog(
          icon: AtlasIcons.help_outline_rounded,
          color: AtlasColors.primary,
          title: 'Submit an excuse letter?',
          message: 'Continue to the excuse-letter form for this event?',
          primaryLabel: 'CONTINUE',
          secondaryLabel: 'CANCEL',
          onPrimary: () => Navigator.pop(dialogContext, true),
          onSecondary: () => Navigator.pop(dialogContext, false),
        ),
      );
      atlasAttempt?.check();
      if (confirmed != true || !context.mounted) {
        return;
      }
      await navigator.push(
        MaterialPageRoute<void>(
          builder: (_) => SubmitExcuseLetterPage(eventId: eventId),
        ),
      );
      atlasAttempt?.check();
    });
  }

  void _showExcuseError(BuildContext context, String message) {
    unawaited(
      showDialog<void>(
        context: context,
        barrierDismissible: false,
        builder: (dialogContext) => _AtlasMessageDialog(
          icon: AtlasIcons.error_outline_rounded,
          color: AtlasColors.red,
          title: 'Unable to continue',
          message: message,
          primaryLabel: 'OK',
          primaryColor: AtlasColors.red,
          onPrimary: () => Navigator.pop(dialogContext),
        ),
      ),
    );
  }
}

class _CurrentEventCard extends StatelessWidget {
  const _CurrentEventCard({
    required this.event,
    required this.attendance,
    required this.attendanceLoading,
    required this.excuseLoading,
    required this.excuseSubmitted,
    required this.ongoing,
    required this.phase,
    required this.start,
    required this.onAttendanceAction,
    required this.onAlreadyRecorded,
    required this.onSubmitExcuse,
  });
  final Map<String, dynamic> event;
  final Map<String, dynamic> attendance;
  final bool attendanceLoading;
  final bool excuseLoading;
  final bool excuseSubmitted;
  final bool ongoing;
  final String phase;
  final DateTime? start;
  final ValueChanged<String> onAttendanceAction;
  final ValueChanged<String> onAlreadyRecorded;
  final VoidCallback onSubmitExcuse;
  static const Color _primary = AtlasColors.primary;
  @override
  Widget build(BuildContext context) {
    final hasTimeIn = _hasRecordedSignIn(attendance);
    final hasTimeOut = attendance['timeOut'] is Timestamp;
    final action = _actionForPhase(
      phase: phase,
      attendanceLoading: attendanceLoading,
      hasTimeIn: hasTimeIn,
      hasTimeOut: hasTimeOut,
    );
    final signInUnavailable = (excuseLoading || excuseSubmitted);
    final eventDate = _date(event['date']) ?? start;
    final statusColor = ongoing ? AtlasColors.green : AtlasColors.blue;
    return Container(
      width: double.infinity,
      padding: const EdgeInsets.all(14),
      decoration: BoxDecoration(
        color: Colors.white,
        borderRadius: BorderRadius.circular(16),
        boxShadow: [AtlasShadows.accent(statusColor)],
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          StudentExpandableCard(
            key: ValueKey(event['_documentId'] ?? event['eventId']),
            header: StudentEventHeading(
              eventCode: event['eventCode']?.toString() ?? '',
              name: _string(event['eventName']).isEmpty
                  ? 'Untitled Event'
                  : _string(event['eventName']),
              date: _formatDateOnly(eventDate),
              time: _formatTimeOnly(start),
              color: statusColor,
              badge: _StatusPill(
                text: ongoing ? 'ONGOING' : 'UPCOMING',
                color: statusColor,
              ),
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
                const SizedBox(height: 12),
                Row(
                  children: [
                    Expanded(
                      child: _EventValueTile(
                        icon: AtlasIcons.calendar_month_outlined,
                        iconColor: AtlasColors.blue,
                        label: 'DATE',
                        value: _formatDateOnly(eventDate),
                      ),
                    ),
                    const SizedBox(width: 9),
                    Expanded(
                      child: _EventValueTile(
                        icon: AtlasIcons.schedule_outlined,
                        iconColor: AtlasColors.blue,
                        label: 'TIME',
                        value: _formatTimeOnly(start),
                      ),
                    ),
                  ],
                ),
                const SizedBox(height: 10),
                Row(
                  children: [
                    Expanded(
                      child: _EventValueTile(
                        icon: AtlasIcons.volunteer_activism_outlined,
                        iconColor: AtlasColors.green,
                        label: 'POINTS',
                        value: '${_integer(event['pointsPerSignature'])}',
                      ),
                    ),
                    const SizedBox(width: 9),
                    Expanded(
                      child: _EventValueTile(
                        icon: AtlasIcons.radar_rounded,
                        iconColor: AtlasColors.amber,
                        label: 'RADIUS',
                        value: '${_numberText(event['radiusMeters'])} m',
                      ),
                    ),
                  ],
                ),
                const SizedBox(height: 10),
                _EventValueTile(
                  icon: AtlasIcons.location_on_outlined,
                  iconColor: AtlasColors.red,
                  label: 'EVENT LOCATION',
                  value: _string(event['locationName']).isEmpty
                      ? 'Location not assigned'
                      : _string(event['locationName']),
                ),
              ],
            ),
          ),
          const SizedBox(height: 12),
          const Divider(height: 1, thickness: 0.7, color: AtlasColors.border),
          const SizedBox(height: 13),
          SizedBox(
            width: double.infinity,
            height: 48,
            child: AtlasActionShell(
              child: FilledButton.icon(
                onPressed: signInUnavailable
                    ? null
                    : action.showRecordedError
                    ? () => onAlreadyRecorded(action.errorMessage)
                    : action.enabled
                    ? () => onAttendanceAction(action.action)
                    : null,
                style: FilledButton.styleFrom(
                  backgroundColor: action.showRecordedError
                      ? AtlasColors.disabled
                      : _primary,
                  foregroundColor: action.showRecordedError
                      ? AtlasColors.muted
                      : Colors.white,
                  disabledBackgroundColor: AtlasColors.disabled,
                  disabledForegroundColor: AtlasColors.muted,
                  shape: RoundedRectangleBorder(
                    borderRadius: BorderRadius.circular(12),
                  ),
                ),
                icon: attendanceLoading
                    ? const SizedBox(
                        width: 17,
                        height: 17,
                        child: CircularProgressIndicator(
                          color: Colors.white,
                          strokeWidth: 2,
                        ),
                      )
                    : AtlasIcon(action.icon, size: 18),
                label: Text(
                  signInUnavailable
                      ? (excuseLoading
                            ? 'CHECKING ELIGIBILITY...'
                            : 'EXCUSE LETTER SUBMITTED')
                      : action.label,
                  style: AtlasText.outfit(
                    fontSize: 10.5,
                    fontWeight: FontWeight.w700,
                    letterSpacing: 0.4,
                  ),
                ),
              ),
            ),
          ),
          const SizedBox(height: 9),
          SizedBox(
            width: double.infinity,
            height: 48,
            child: OutlinedButton.icon(
              onPressed:
                  attendanceLoading ||
                      hasTimeIn ||
                      hasTimeOut ||
                      excuseLoading ||
                      excuseSubmitted
                  ? null
                  : onSubmitExcuse,
              style: OutlinedButton.styleFrom(
                foregroundColor: _primary,
                side: const BorderSide(color: AtlasColors.lightBlue),
                backgroundColor: Colors.white,
                disabledForegroundColor: AtlasColors.muted,
                disabledBackgroundColor: AtlasColors.border,
                shape: RoundedRectangleBorder(
                  borderRadius: BorderRadius.circular(12),
                ),
              ),
              icon: attendanceLoading || excuseLoading
                  ? const SizedBox(
                      width: 17,
                      height: 17,
                      child: CircularProgressIndicator(
                        color: AtlasColors.muted,
                        strokeWidth: 2,
                      ),
                    )
                  : AtlasIcon(
                      hasTimeIn
                          ? AtlasIcons.lock_outline_rounded
                          : excuseSubmitted
                          ? AtlasIcons.check_circle_outline_rounded
                          : AtlasIcons.description_outlined,
                      size: 18,
                    ),
              label: Text(
                attendanceLoading || excuseLoading
                    ? 'CHECKING ELIGIBILITY...'
                    : hasTimeIn
                    ? 'UNAVAILABLE AFTER SIGN-IN'
                    : excuseSubmitted
                    ? 'EXCUSE LETTER SUBMITTED'
                    : 'SUBMIT EXCUSE LETTER',
                style: AtlasText.outfit(
                  fontSize: 10.5,
                  fontWeight: FontWeight.w700,
                  letterSpacing: 0.35,
                ),
              ),
            ),
          ),
        ],
      ),
    );
  }

  _EventAttendanceAction _actionForPhase({
    required String phase,
    required bool attendanceLoading,
    required bool hasTimeIn,
    required bool hasTimeOut,
  }) {
    if (attendanceLoading) {
      return const _EventAttendanceAction(
        label: 'CHECKING ATTENDANCE...',
        icon: AtlasIcons.hourglass_top_rounded,
      );
    }
    if (phase == 'signInOpen') {
      if (hasTimeIn) {
        return const _EventAttendanceAction(
          label: 'ALREADY SIGNED IN',
          icon: AtlasIcons.check_circle_outline_rounded,
          showRecordedError: true,
          errorMessage: 'You have already signed in to this event.',
        );
      }
      return const _EventAttendanceAction(
        label: 'SIGN IN',
        icon: AtlasIcons.login_rounded,
        enabled: true,
        action: 'signIn',
      );
    }
    if (phase == 'signOutOpen') {
      if (hasTimeOut) {
        return const _EventAttendanceAction(
          label: 'ALREADY SIGNED OUT',
          icon: AtlasIcons.check_circle_outline_rounded,
          showRecordedError: true,
          errorMessage: 'You have already signed out of this event.',
        );
      }
      return const _EventAttendanceAction(
        label: 'SIGN OUT',
        icon: AtlasIcons.logout_rounded,
        enabled: true,
        action: 'signOut',
      );
    }
    if (phase == 'signInClosed') {
      return const _EventAttendanceAction(
        label: 'SIGN-IN IS CLOSED',
        icon: AtlasIcons.lock_clock_outlined,
      );
    }
    if (phase == 'closed' || phase == 'finalizing') {
      return const _EventAttendanceAction(
        label: 'EVENT CLOSED',
        icon: AtlasIcons.event_busy_outlined,
      );
    }
    return const _EventAttendanceAction(
      label: 'EVENT HAS NOT STARTED',
      icon: AtlasIcons.schedule_outlined,
    );
  }
}

class _EventValueTile extends StatelessWidget {
  const _EventValueTile({
    required this.icon,
    required this.iconColor,
    required this.label,
    required this.value,
  });
  final IconData icon;
  final Color iconColor;
  final String label;
  final String value;
  @override
  Widget build(BuildContext context) {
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
              color: iconColor.withValues(alpha: 0.11),
              borderRadius: BorderRadius.circular(12),
            ),
            child: AtlasIcon(icon, color: iconColor, size: 17),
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
                    color: AtlasColors.muted,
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
}

class _EventAttendanceAction {
  const _EventAttendanceAction({
    required this.label,
    required this.icon,
    this.enabled = false,
    this.action = '',
    this.showRecordedError = false,
    this.errorMessage = '',
  });
  final String label;
  final IconData icon;
  final bool enabled;
  final String action;
  final bool showRecordedError;
  final String errorMessage;
}

class _LoadingCard extends StatelessWidget {
  const _LoadingCard({required this.message});
  final String message;
  @override
  Widget build(BuildContext context) {
    return Container(
      width: double.infinity,
      padding: const EdgeInsets.symmetric(vertical: 27),
      decoration: BoxDecoration(
        color: AtlasColors.lightBlue.withValues(alpha: 0.08),
        borderRadius: BorderRadius.circular(16),
      ),
      child: Column(
        children: [
          const SizedBox(
            width: 27,
            height: 27,
            child: CircularProgressIndicator(
              color: AtlasColors.primary,
              strokeWidth: 2.4,
            ),
          ),
          const SizedBox(height: 11),
          Text(
            message,
            style: AtlasText.poppins(color: AtlasColors.muted, fontSize: 12),
          ),
        ],
      ),
    );
  }
}

class _EmptyState extends StatelessWidget {
  const _EmptyState({
    required this.icon,
    required this.title,
    required this.message,
  });
  final IconData icon;
  final String title;
  final String message;
  @override
  Widget build(BuildContext context) {
    return Container(
      width: double.infinity,
      padding: const EdgeInsets.symmetric(horizontal: 18, vertical: 25),
      decoration: BoxDecoration(
        color: AtlasColors.lightBlue.withValues(alpha: 0.08),
        borderRadius: BorderRadius.circular(16),
      ),
      child: Column(
        children: [
          AtlasIcon(icon, color: AtlasColors.primary, size: 34),
          const SizedBox(height: 9),
          Text(
            title,
            textAlign: TextAlign.center,
            style: AtlasText.outfit(
              color: AtlasColors.text,
              fontSize: 16,
              fontWeight: FontWeight.w700,
            ),
          ),
          const SizedBox(height: 4),
          Text(
            message,
            textAlign: TextAlign.center,
            style: AtlasText.poppins(
              color: AtlasColors.muted,
              fontSize: 11.5,
              height: 1.45,
            ),
          ),
        ],
      ),
    );
  }
}

class _StatusPill extends StatelessWidget {
  const _StatusPill({required this.text, required this.color});
  final String text;
  final Color color;
  @override
  Widget build(BuildContext context) {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
      decoration: BoxDecoration(
        color: AtlasColors.fill(color),
        borderRadius: BorderRadius.circular(20),
      ),
      child: Text(
        text,
        style: AtlasText.outfit(
          color: AtlasColors.ink(color),
          fontSize: 10.5,
          fontWeight: FontWeight.w800,
          letterSpacing: 0.3,
        ),
      ),
    );
  }
}

BoxDecoration _cardDecoration() {
  return BoxDecoration(
    color: Colors.white,
    borderRadius: BorderRadius.circular(16),
    boxShadow: [AtlasShadows.accent(AtlasColors.primary)],
  );
}

String _string(Object? value) => value?.toString().trim() ?? '';
int _integer(Object? value) {
  if (value is int) {
    return value;
  }
  if (value is num) {
    return value.toInt();
  }
  return int.tryParse(_string(value)) ?? 0;
}

DateTime? _date(Object? value) {
  if (value is Timestamp) {
    return value.toDate();
  }
  if (value is DateTime) {
    return value;
  }
  return null;
}

DateTime? _eventSortDate(Map<String, dynamic> event) {
  DateTime? read(Object? value) {
    if (value is Timestamp) {
      return value.toDate();
    }
    if (value is DateTime) {
      return value;
    }
    if (value is num) {
      return DateTime.fromMillisecondsSinceEpoch(value.toInt());
    }
    return DateTime.tryParse(value?.toString() ?? '');
  }

  final date = read(event['date'] ?? event['eventDate']);
  final start = read(
    event['startTime'] ??
        event['startAt'] ??
        event['eventStart'] ??
        event['startDateTime'],
  );
  if (date == null) {
    return start;
  }
  if (start == null) {
    return date;
  }
  final localDate = date.toLocal();
  final localStart = start.toLocal();
  return DateTime(
    localDate.year,
    localDate.month,
    localDate.day,
    localStart.hour,
    localStart.minute,
    localStart.second,
    localStart.millisecond,
    localStart.microsecond,
  );
}

String _formatDateOnly(DateTime? value) {
  if (value == null) {
    return 'Not assigned';
  }
  const months = [
    'Jan',
    'Feb',
    'Mar',
    'Apr',
    'May',
    'Jun',
    'Jul',
    'Aug',
    'Sep',
    'Oct',
    'Nov',
    'Dec',
  ];
  return '${months[value.month - 1]} ${value.day}, ${value.year}';
}

String _formatTimeOnly(DateTime? value) {
  if (value == null) {
    return 'Not assigned';
  }
  final hour = value.hour == 0
      ? 12
      : value.hour > 12
      ? value.hour - 12
      : value.hour;
  final minute = value.minute.toString().padLeft(2, '0');
  final period = value.hour >= 12 ? 'PM' : 'AM';
  return '$hour:$minute $period';
}

String _numberText(Object? value) {
  if (value is int) {
    return '$value';
  }
  if (value is double) {
    return value == value.roundToDouble()
        ? '${value.toInt()}'
        : value.toStringAsFixed(1);
  }
  if (value is num) {
    return '$value';
  }
  return '0';
}

class _HeaderHoneycombPainter extends CustomPainter {
  const _HeaderHoneycombPainter({required this.color});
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
  bool shouldRepaint(covariant _HeaderHoneycombPainter oldDelegate) {
    return oldDelegate.color != color;
  }
}

// Use the recorded sign-in, not the event's current phase, for eligibility.
bool _hasRecordedSignIn(Map<String, dynamic> attendance) {
  final value = attendance['timeIn'];
  if (value is Timestamp || value is DateTime) {
    return true;
  }
  if (value is String && DateTime.tryParse(value) != null) {
    return true;
  }
  final status = attendance['attendanceStatus']?.toString().toLowerCase();
  return status == 'present' || status == 'inonly';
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
