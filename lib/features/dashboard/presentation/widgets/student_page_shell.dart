import 'dart:async';
import 'dart:math' as math;

import 'package:firebase_auth/firebase_auth.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../../../../core/services/atlas_operation.dart';
import '../../../../core/theme/atlas_design.dart';
import '../../../face_recognition/data/services/student_face_embedding_store.dart';
import '../pages/student/student_ui.dart';

/// Dashboard styling for a student route outside the four main tabs.
class StudentPageShell extends StatefulWidget {
  const StudentPageShell({
    required this.title,
    required this.child,
    this.currentIndex = 3,
    this.navigationEnabled = true,
    super.key,
  });
  final String title;
  final Widget child;
  final int currentIndex;
  final bool navigationEnabled;
  @override
  State<StudentPageShell> createState() => _StudentPageShellState();
}

class _StudentPageShellState extends State<StudentPageShell> {
  static const _primary = AtlasColors.primary;
  static const _focusBlue = AtlasColors.lightBlue;
  static const _background = AtlasColors.background;
  static const _muted = AtlasColors.muted;
  final _auth = FirebaseAuth.instance;
  final _scaffoldKey = GlobalKey<ScaffoldState>();
  bool _loggingOut = false;
  Future<void> _showSystemBars() =>
      SystemChrome.setEnabledSystemUIMode(SystemUiMode.edgeToEdge);
  @override
  void initState() {
    super.initState();
    unawaited(_showSystemBars());
  }

  void _selectPage(int index) {
    if (!widget.navigationEnabled) {
      return;
    }
    const routes = [
      '/student-dashboard',
      '/student-events',
      '/student-attendance',
      '/student-account',
    ];
    Navigator.of(context).pushNamedAndRemoveUntil(routes[index], (_) => false);
  }

  Future<void> _confirmLogout() async {
    if (!widget.navigationEnabled || _loggingOut) {
      return;
    }
    _loggingOut = true;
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
    }).whenComplete(() {
      _loggingOut = false;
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
        endDrawer: _buildSideMenu(),
        endDrawerEnableOpenDragGesture: widget.navigationEnabled,
        body: SafeArea(
          top: false,
          bottom: false,
          child: Stack(
            fit: StackFit.expand,
            children: [
              _buildHeader(statusBarHeight),
              Positioned.fill(top: statusBarHeight + 94, child: widget.child),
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
          IconButton(
            tooltip: 'Back',
            onPressed: widget.navigationEnabled
                ? () => Navigator.of(context).maybePop()
                : null,
            style: IconButton.styleFrom(
              foregroundColor: Colors.white,
              backgroundColor: Colors.white.withValues(alpha: 0.10),
              side: BorderSide(color: Colors.white.withValues(alpha: 0.16)),
              minimumSize: const Size(42, 42),
              shape: RoundedRectangleBorder(
                borderRadius: BorderRadius.circular(12),
              ),
            ),
            icon: const AtlasIcon(AtlasIcons.arrow_back_rounded, size: 22),
          ),
          const SizedBox(width: 12),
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
                  widget.title,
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
            onPressed: widget.navigationEnabled
                ? () {
                    FocusManager.instance.primaryFocus?.unfocus();
                    _scaffoldKey.currentState?.openEndDrawer();
                  }
                : null,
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
    if (!widget.navigationEnabled) {
      return;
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
    final selected = widget.currentIndex == index;
    final color = selected ? _primary : AtlasColors.muted;
    return Expanded(
      child: InkWell(
        onTap: widget.navigationEnabled ? () => _selectPage(index) : null,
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
    showProgress: false,
  );
}
