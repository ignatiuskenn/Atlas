import '../../../../core/services/atlas_operation.dart';
import '../../../../core/theme/atlas_design.dart';

import 'dart:math' as math;
import 'dart:async';

import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:firebase_auth/firebase_auth.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

enum AdminPrimaryPage { home, events, students, analytics }

class AdminPageShell extends StatefulWidget {
  const AdminPageShell({
    required this.title,
    required this.currentPage,
    required this.child,
    this.navigationEnabled = true,
    this.showBackButton = false,
    this.whiteHeader = false,
    this.showHeaderPattern = true,
    this.hideSystemNavigation = false,
    super.key,
  });
  final String title;
  final AdminPrimaryPage? currentPage;
  final Widget child;
  final bool navigationEnabled;
  final bool showBackButton;
  final bool whiteHeader;
  final bool showHeaderPattern;
  final bool hideSystemNavigation;
  @override
  State<AdminPageShell> createState() => _AdminPageShellState();
}

class _AdminPageShellState extends State<AdminPageShell>
    with WidgetsBindingObserver {
  Timer? _navigationRestoreTimer;
  static const Color _primary = AtlasColors.primary;
  static const Color _focusBlue = AtlasColors.lightBlue;
  static const Color _background = AtlasColors.background;
  static const Color _muted = AtlasColors.muted;
  static const Color _red = AtlasColors.red;
  final GlobalKey<ScaffoldState> _scaffoldKey = GlobalKey<ScaffoldState>();
  final FirebaseAuth _auth = FirebaseAuth.instance;
  final FirebaseFirestore _firestore = FirebaseFirestore.instance;
  bool _loadingRole = true;
  String _displayName = 'Administrator';
  bool _isSuperAdmin = false;
  bool _loggingOut = false;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    _enableSystemNavigation();
    _loadAccountRole();
  }

  Future<void> _enableSystemNavigation() async {
    return AtlasOperation.run(() async {
      final atlasAttempt = AtlasOperation.current;

      if (widget.hideSystemNavigation) {
        // Keep the status bar and request that only the phone navigation hides.
        // Android SDK 36+ can ignore non-edge-to-edge modes.
        await SystemChrome.setEnabledSystemUIMode(
          SystemUiMode.manual,
          overlays: [SystemUiOverlay.top],
        );
      } else {
        await SystemChrome.setEnabledSystemUIMode(SystemUiMode.edgeToEdge);
      }
      atlasAttempt?.check();
    });
  }

  @override
  void didUpdateWidget(covariant AdminPageShell oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.hideSystemNavigation != widget.hideSystemNavigation) {
      unawaited(_enableSystemNavigation());
    }
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.resumed &&
        mounted &&
        (ModalRoute.of(context)?.isCurrent ?? false)) {
      unawaited(_enableSystemNavigation());
    }
  }

  @override
  void didChangeMetrics() {
    if (!widget.hideSystemNavigation) {
      return;
    }
    _navigationRestoreTimer?.cancel();
    _navigationRestoreTimer = Timer(const Duration(milliseconds: 1200), () {
      if (mounted &&
          (ModalRoute.of(context)?.isCurrent ?? false) &&
          MediaQuery.viewInsetsOf(context).bottom == 0) {
        unawaited(_enableSystemNavigation());
      }
    });
  }

  @override
  void dispose() {
    _navigationRestoreTimer?.cancel();
    WidgetsBinding.instance.removeObserver(this);
    if (widget.hideSystemNavigation) {
      unawaited(SystemChrome.setEnabledSystemUIMode(SystemUiMode.edgeToEdge));
    }
    super.dispose();
  }

  Future<void> _loadAccountRole() async {
    return AtlasOperation.run(() async {
      final atlasAttempt = AtlasOperation.current;

      final uid = _auth.currentUser?.uid;
      if (uid == null || uid.isEmpty) {
        if (!mounted) {
          return;
        }
        setState(() => _loadingRole = false);
        return;
      }
      try {
        final snapshot = await AtlasOperation.wait(
          _firestore
              .collection('users')
              .doc(uid)
              .get(const GetOptions(source: Source.serverAndCache)),
          atlasAttempt,
        );
        atlasAttempt?.check();
        final data = snapshot.data() ?? <String, dynamic>{};
        if (!mounted) {
          return;
        }
        setState(() {
          _displayName =
              data['displayName']?.toString().trim().isNotEmpty == true
              ? data['displayName'].toString().trim()
              : 'Administrator';
          _isSuperAdmin =
              data['role']?.toString() == 'superAdmin' &&
              data['isActive'] == true;
          _loadingRole = false;
        });
      } catch (_) {
        if (!mounted) {
          return;
        }
        setState(() {
          // Secure default: privileged menu entries stay hidden on read failure.
          _isSuperAdmin = false;
          _loadingRole = false;
        });
      }
    });
  }

  void _closeDrawer() {
    if (_scaffoldKey.currentState?.isEndDrawerOpen ?? false) {
      Navigator.pop(context);
    }
  }

  void _openPrimaryRoute(String route) {
    if (!widget.navigationEnabled) {
      return;
    }
    _closeDrawer();
    if (ModalRoute.of(context)?.settings.name == route) {
      return;
    }
    Navigator.pushReplacementNamed(context, route);
  }

  void _openSecondaryRoute(String route) {
    if (!widget.navigationEnabled) {
      return;
    }
    _closeDrawer();
    Navigator.pushNamed(context, route).then((_) {
      if (mounted && (ModalRoute.of(context)?.isCurrent ?? false)) {
        unawaited(_enableSystemNavigation());
      }
    });
  }

  Future<void> _logout() async {
    return AtlasOperation.run(() async {
      final atlasAttempt = AtlasOperation.current;

      if (!widget.navigationEnabled) {
        return;
      }
      _closeDrawer();
      final confirmed = await showDialog<bool>(
        context: context,
        barrierDismissible: false,
        barrierColor: Colors.black.withValues(alpha: .32),
        builder: (dialogContext) => AtlasAlertDialog(
          backgroundColor: Colors.white,
          surfaceTintColor: Colors.transparent,
          shape: RoundedRectangleBorder(
            borderRadius: BorderRadius.circular(20),
          ),
          title: Column(
            children: [
              Container(
                width: 58,
                height: 58,
                alignment: Alignment.center,
                decoration: BoxDecoration(
                  color: AtlasColors.fill(_red),
                  borderRadius: BorderRadius.circular(16),
                ),
                child: const AtlasIcon(
                  AtlasIcons.logout_rounded,
                  color: _red,
                  size: 29,
                ),
              ),
              const SizedBox(height: 13),
              Text(
                'Log out?',
                textAlign: TextAlign.center,
                style: AtlasText.outfit(
                  color: _primary,
                  fontSize: 21,
                  fontWeight: FontWeight.w700,
                ),
              ),
            ],
          ),
          content: Text(
            'Are you sure you want to end your administrator session?',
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
              style: OutlinedButton.styleFrom(
                foregroundColor: _primary,
                shape: RoundedRectangleBorder(
                  borderRadius: BorderRadius.circular(12),
                ),
              ),
              child: const Text('CANCEL'),
            ),
            AtlasActionShell(
              child: FilledButton(
                onPressed: () => Navigator.pop(dialogContext, true),
                style: FilledButton.styleFrom(
                  backgroundColor: _red,
                  foregroundColor: Colors.white,
                  shape: RoundedRectangleBorder(
                    borderRadius: BorderRadius.circular(12),
                  ),
                ),
                child: const Text('LOG OUT'),
              ),
            ),
          ],
        ),
      );
      atlasAttempt?.check();
      if (confirmed != true || !mounted) {
        return;
      }
      setState(() => _loggingOut = true);
      try {
        await _auth.signOut();
        atlasAttempt?.check();
        await SystemChrome.setEnabledSystemUIMode(SystemUiMode.edgeToEdge);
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
        ScaffoldMessenger.of(context)
          ..hideCurrentSnackBar()
          ..showSnackBar(
            atlasSnackBar(content: Text('Logout failed. Please try again.')),
          );
      }
    });
  }

  @override
  Widget build(BuildContext context) {
    final statusBarHeight = MediaQuery.paddingOf(context).top;
    return AnnotatedRegion<SystemUiOverlayStyle>(
      value: SystemUiOverlayStyle(
        statusBarColor: Colors.transparent,
        statusBarIconBrightness: widget.whiteHeader
            ? Brightness.dark
            : Brightness.light,
        statusBarBrightness: widget.whiteHeader
            ? Brightness.light
            : Brightness.dark,
        systemStatusBarContrastEnforced: false,
        systemNavigationBarColor: Colors.transparent,
        systemNavigationBarIconBrightness: Brightness.dark,
        systemNavigationBarDividerColor: Colors.transparent,
        systemNavigationBarContrastEnforced: false,
      ),
      child: PopScope(
        canPop: widget.navigationEnabled,
        child: Scaffold(
          key: _scaffoldKey,
          backgroundColor: _background,
          extendBody: false,
          endDrawer: widget.navigationEnabled
              ? _buildDrawer(statusBarHeight)
              : null,
          onEndDrawerChanged: (isOpen) {
            if (!isOpen) {
              _enableSystemNavigation();
            }
          },
          body: SafeArea(
            top: false,
            bottom: false,
            child: Stack(
              fit: StackFit.expand,
              children: [
                _headerBackground(statusBarHeight),
                Positioned.fill(
                  top: statusBarHeight + 94,
                  bottom: 0,
                  child: ClipRect(
                    child: Theme(
                      data: Theme.of(context).copyWith(
                        inputDecorationTheme: Theme.of(context)
                            .inputDecorationTheme
                            .copyWith(filled: true, fillColor: Colors.white),
                      ),
                      child: widget.child,
                    ),
                  ),
                ),
                _headerEdgeShadow(statusBarHeight),
                _header(statusBarHeight),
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
            ),
          ),
          // Paint the system navigation area white and reserve its real inset.
          // Android keeps control of three-button or gesture navigation.
          bottomNavigationBar: ColoredBox(
            color: Colors.white,
            child: SafeArea(
              top: false,
              maintainBottomViewPadding: true,
              child: AbsorbPointer(
                absorbing: !widget.navigationEnabled,
                child: _bottomNavigation(),
              ),
            ),
          ),
        ),
      ),
    );
  }

  Widget _headerEdgeShadow(double statusBarHeight) {
    return Positioned(
      top: statusBarHeight + 94,
      left: 0,
      right: 0,
      child: IgnorePointer(
        child: Container(
          height: 24,
          decoration: BoxDecoration(
            gradient: LinearGradient(
              begin: Alignment.topCenter,
              end: Alignment.bottomCenter,
              colors: [
                Colors.black.withValues(alpha: 0.16),
                Colors.black.withValues(alpha: 0.10),
                Colors.black.withValues(alpha: 0.055),
                Colors.black.withValues(alpha: 0.022),
                Colors.transparent,
              ],
              stops: const [0.0, 0.20, 0.44, 0.70, 1.0],
            ),
          ),
        ),
      ),
    );
  }

  Widget _headerBackground(double statusBarHeight) {
    if (widget.whiteHeader) {
      return Positioned(
        top: 0,
        left: 0,
        right: 0,
        height: statusBarHeight + 94,
        child: const ColoredBox(color: Colors.white),
      );
    }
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
                      _primary,
                      _primary,
                      Color(0xFA060E4D),
                      Color(0xE8060E4D),
                      Color(0xCB060E4D),
                      Color(0xA3060E4D),
                      Color(0x76060E4D),
                      Color(0x49060E4D),
                      Color(0x21060E4D),
                      Color(0x00060E4D),
                    ],
                    stops: [
                      0.0,
                      0.48,
                      0.54,
                      0.61,
                      0.68,
                      0.75,
                      0.82,
                      0.89,
                      0.95,
                      1.0,
                    ],
                  ),
                ),
              ),
              if (widget.showHeaderPattern)
                const CustomPaint(painter: _HoneycombPainter()),
            ],
          ),
        ),
      ),
    );
  }

  Widget _header(double statusBarHeight) {
    return Positioned(
      top: statusBarHeight + 14,
      left: 14,
      right: 14,
      child: Row(
        children: [
          if (widget.showBackButton) ...[
            IconButton(
              tooltip: 'Back',
              onPressed: widget.navigationEnabled
                  ? () => Navigator.maybePop(context)
                  : null,
              style: _headerButtonStyle(),
              icon: const AtlasIcon(AtlasIcons.arrow_back_rounded, size: 22),
            ),
            const SizedBox(width: 10),
          ],
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  'ATLAS',
                  style: AtlasText.outfit(
                    color: widget.whiteHeader ? _primary : Colors.white,
                    fontSize: 23,
                    fontWeight: FontWeight.w800,
                    letterSpacing: 0.7,
                    height: 1,
                  ),
                ),
                const SizedBox(height: 4),
                Text(
                  widget.title.toUpperCase(),
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: AtlasText.poppins(
                    color: widget.whiteHeader ? _muted : AtlasColors.lightFill,
                    fontSize: 9.5,
                    fontWeight: FontWeight.w400,
                    letterSpacing: 0.65,
                  ),
                ),
              ],
            ),
          ),
          IconButton(
            tooltip: 'Open menu',
            onPressed: widget.navigationEnabled
                ? () => _scaffoldKey.currentState?.openEndDrawer()
                : null,
            style: _headerButtonStyle(),
            icon: const AtlasIcon(AtlasIcons.menu_rounded, size: 23),
          ),
        ],
      ),
    );
  }

  ButtonStyle _headerButtonStyle() {
    return IconButton.styleFrom(
      foregroundColor: widget.whiteHeader ? _primary : Colors.white,
      backgroundColor: _focusBlue.withValues(alpha: 0.14),
      side: BorderSide(color: _focusBlue.withValues(alpha: 0.20)),
      minimumSize: const Size(42, 42),
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(12)),
    );
  }

  Widget _buildDrawer(double statusBarHeight) {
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
                    AtlasIcons.admin_panel_settings_outlined,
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
                        _displayName.toUpperCase(),
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: AtlasText.outfit(
                          color: Colors.white,
                          fontSize: 17,
                          fontWeight: FontWeight.w700,
                        ),
                      ),
                      const SizedBox(height: 3),
                      Text(
                        _loadingRole
                            ? 'Checking account role…'
                            : _isSuperAdmin
                            ? 'Super administrator'
                            : 'Administrator',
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
                  onPressed: () => Navigator.pop(context),
                  style: IconButton.styleFrom(
                    foregroundColor: Colors.white,
                    backgroundColor: Colors.white.withValues(alpha: 0.12),
                    minimumSize: const Size(42, 42),
                    shape: RoundedRectangleBorder(
                      borderRadius: BorderRadius.circular(12),
                    ),
                  ),
                  icon: const AtlasIcon(AtlasIcons.close_rounded, size: 22),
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
                  title: 'Home',
                  subtitle: 'Dashboard overview',
                  route: '/admin-dashboard',
                ),
                _drawerItem(
                  icon: AtlasIcons.event_outlined,
                  title: 'Events',
                  subtitle: 'Manage all events',
                  route: '/admin-events',
                ),
                _drawerItem(
                  icon: AtlasIcons.add_circle_outline_rounded,
                  title: 'Create event',
                  subtitle: 'Set up a new event',
                  route: '/admin-create-event',
                ),
                _drawerItem(
                  icon: AtlasIcons.groups_outlined,
                  title: 'Students',
                  subtitle: 'View student records',
                  route: '/admin-students',
                ),
                _drawerItem(
                  icon: AtlasIcons.person_add_alt_outlined,
                  title: 'Add students',
                  subtitle: 'Add eligible student records',
                  route: '/admin-add-students',
                ),
                _drawerItem(
                  icon: AtlasIcons.analytics_outlined,
                  title: 'Analytics',
                  subtitle: 'Review attendance insights',
                  route: '/admin-analytics',
                ),
                _drawerItem(
                  icon: AtlasIcons.description_outlined,
                  title: 'Excuse letters',
                  subtitle: 'Review submitted requests',
                  route: '/admin-excuse-letters',
                ),
                _drawerItem(
                  icon: AtlasIcons.person_outline_rounded,
                  title: 'Facial data requests',
                  subtitle: 'Review facial-data changes',
                  route: '/admin-face-requests',
                ),
                if (_isSuperAdmin)
                  _drawerItem(
                    icon: AtlasIcons.build_circle_outlined,
                    title: 'Maintenance',
                    subtitle: 'Open system maintenance',
                    route: '/admin-maintenance',
                  ),
                if (_isSuperAdmin) ...[
                  _drawerItem(
                    icon: AtlasIcons.receipt_long_outlined,
                    title: 'Activity logs',
                    subtitle: 'Review administrative activity',
                    route: '/admin-logs',
                  ),
                  _drawerItem(
                    icon: AtlasIcons.admin_panel_settings_outlined,
                    title: 'Admin accounts',
                    subtitle: 'Manage administrators',
                    route: '/admin-management',
                  ),
                ],
                _drawerItem(
                  icon: AtlasIcons.account_circle_outlined,
                  title: 'Account',
                  subtitle: 'Manage your administrator profile',
                  route: '/admin-account',
                ),
                const Padding(
                  padding: EdgeInsets.symmetric(horizontal: 18, vertical: 10),
                  child: Divider(
                    height: 1,
                    thickness: 1,
                    color: AtlasColors.border,
                  ),
                ),
                _drawerItem(
                  icon: AtlasIcons.logout_rounded,
                  title: 'Log out',
                  subtitle: 'End this administrator session',
                  route: '',
                  foregroundColor: _red,
                  backgroundColor: AtlasColors.redFill,
                  onTap: _logout,
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }

  Widget _drawerItem({
    required IconData icon,
    required String title,
    required String subtitle,
    required String route,
    Color foregroundColor = _primary,
    Color backgroundColor = AtlasColors.lightFill,
    VoidCallback? onTap,
  }) {
    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 4),
      child: Material(
        color: Colors.transparent,
        borderRadius: BorderRadius.circular(12),
        child: InkWell(
          onTap: _loggingOut
              ? null
              : onTap ??
                    () {
                      const primaryRoutes = <String>{
                        '/admin-dashboard',
                        '/admin-events',
                        '/admin-students',
                        '/admin-analytics',
                      };
                      if (primaryRoutes.contains(route)) {
                        _openPrimaryRoute(route);
                      } else {
                        _openSecondaryRoute(route);
                      }
                    },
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
                  size: 20,
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }

  Widget _bottomNavigation() {
    return AtlasNavigationSurface(
      child: Container(
        height: 66,
        decoration: BoxDecoration(color: Colors.white),
        child: Row(
          children: [
            _navItem(
              AdminPrimaryPage.home,
              AtlasIcons.home_outlined,
              'Home',
              '/admin-dashboard',
            ),
            _navItem(
              AdminPrimaryPage.events,
              AtlasIcons.calendar_month_outlined,
              'Events',
              '/admin-events',
            ),
            _addEventItem(),
            _navItem(
              AdminPrimaryPage.students,
              AtlasIcons.people_outline_rounded,
              'Students',
              '/admin-students',
            ),
            _navItem(
              AdminPrimaryPage.analytics,
              AtlasIcons.analytics_outlined,
              'Analytics',
              '/admin-analytics',
            ),
          ],
        ),
      ),
    );
  }

  Widget _navItem(
    AdminPrimaryPage page,
    IconData icon,
    String label,
    String route,
  ) {
    final selected = widget.currentPage == page;
    return Expanded(
      child: InkWell(
        onTap: selected ? null : () => _openPrimaryRoute(route),
        child: Column(
          mainAxisAlignment: MainAxisAlignment.center,
          children: [
            AtlasIcon(
              icon,
              color: selected ? _primary : AtlasColors.muted,
              size: 21,
            ),
            const SizedBox(height: 3),
            Text(
              label,
              style: AtlasText.poppins(
                color: selected ? _primary : AtlasColors.muted,
                fontSize: 10.5,
                fontWeight: selected ? FontWeight.w700 : FontWeight.w500,
              ),
            ),
          ],
        ),
      ),
    );
  }

  Widget _addEventItem() {
    return Expanded(
      child: InkWell(
        onTap: () => _openSecondaryRoute('/admin-create-event'),
        child: Column(
          mainAxisAlignment: MainAxisAlignment.center,
          children: [
            Container(
              width: 36,
              height: 31,
              alignment: Alignment.center,
              decoration: BoxDecoration(
                color: _primary,
                borderRadius: BorderRadius.circular(12),
              ),
              child: const AtlasIcon(
                AtlasIcons.add_rounded,
                color: Colors.white,
                size: 22,
              ),
            ),
            const SizedBox(height: 3),
            Text(
              'Add Event',
              style: AtlasText.poppins(
                color: _primary,
                fontSize: 10.5,
                fontWeight: FontWeight.w600,
              ),
            ),
          ],
        ),
      ),
    );
  }
}

class _HoneycombPainter extends CustomPainter {
  const _HoneycombPainter();
  @override
  void paint(Canvas canvas, Size size) {
    const radius = 18.0;
    final bounds = Offset.zero & size;
    final width = math.sqrt(3) * radius;
    final spacing = radius * 1.5;
    canvas.saveLayer(bounds, Paint());
    final paint = Paint()
      ..style = PaintingStyle.stroke
      ..strokeWidth = 1
      ..strokeCap = StrokeCap.round
      ..strokeJoin = StrokeJoin.round
      ..color = _AdminPageShellState._focusBlue.withValues(alpha: 0.27);
    var row = 0;
    for (double y = -radius; y <= size.height + radius; y += spacing) {
      final offset = row.isOdd ? width / 2 : 0.0;
      for (double x = -width; x <= size.width + width; x += width) {
        final path = Path();
        for (var side = 0; side < 6; side++) {
          final angle = math.pi / 180 * ((60 * side) - 30);
          final point = Offset(
            x + offset + radius * math.cos(angle),
            y + radius * math.sin(angle),
          );
          if (side == 0) {
            path.moveTo(point.dx, point.dy);
          } else {
            path.lineTo(point.dx, point.dy);
          }
        }
        canvas.drawPath(path..close(), paint);
      }
      row++;
    }
    final horizontalFade = Paint()
      ..blendMode = BlendMode.dstIn
      ..shader = const LinearGradient(
        begin: Alignment.centerLeft,
        end: Alignment.centerRight,
        colors: [
          Color(0x20FFFFFF),
          Color(0x38FFFFFF),
          Color(0x55FFFFFF),
          Color(0x76FFFFFF),
          Color(0x99FFFFFF),
          Color(0xBBFFFFFF),
          Color(0xDDFFFFFF),
          Colors.white,
        ],
        stops: [0.0, 0.14, 0.28, 0.42, 0.57, 0.72, 0.87, 1.0],
      ).createShader(bounds);
    canvas.drawRect(bounds, horizontalFade);
    final verticalFade = Paint()
      ..blendMode = BlendMode.dstIn
      ..shader = const LinearGradient(
        begin: Alignment.topCenter,
        end: Alignment.bottomCenter,
        colors: [
          Colors.white,
          Colors.white,
          Color(0xF2FFFFFF),
          Color(0xD6FFFFFF),
          Color(0xAEFFFFFF),
          Color(0x7DFFFFFF),
          Color(0x4AFFFFFF),
          Color(0x20FFFFFF),
          Color(0x00FFFFFF),
        ],
        stops: [0.0, 0.45, 0.53, 0.61, 0.69, 0.77, 0.85, 0.93, 1.0],
      ).createShader(bounds);
    canvas.drawRect(bounds, verticalFade);
    canvas.restore();
  }

  @override
  bool shouldRepaint(covariant _HoneycombPainter oldDelegate) => false;
}

// Preserve the shadow above the ATLAS bar while clipping its bottom edge.

/// Compact details with a separate expand control; summary actions remain intact.
class AdminCollapsibleSection extends StatefulWidget {
  const AdminCollapsibleSection({
    required this.summary,
    required this.child,
    this.footer,
    super.key,
  });

  final Widget summary;
  final Widget child;
  final Widget? footer;

  @override
  State<AdminCollapsibleSection> createState() =>
      _AdminCollapsibleSectionState();
}

class _AdminCollapsibleSectionState extends State<AdminCollapsibleSection> {
  bool _expanded = false;
  bool _restored = false;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    if (!_restored) {
      if (widget.key is PageStorageKey<String>) {
        final saved = PageStorage.maybeOf(context)
            ?.readState(context, identifier: widget.key);
        _expanded = saved is bool ? saved : false;
      }
      _restored = true;
    }
  }

  @override
  Widget build(BuildContext context) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Row(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Expanded(child: widget.summary),
            IconButton(
              tooltip: _expanded ? 'Hide extra details' : 'Show extra details',
              color: AtlasColors.primary,
              onPressed: () {
                setState(() => _expanded = !_expanded);
                if (widget.key is PageStorageKey<String>) {
                  PageStorage.maybeOf(context)
                      ?.writeState(context, _expanded, identifier: widget.key);
                }
              },
              icon: AtlasIcon(
                _expanded
                    ? AtlasIcons.keyboard_arrow_up_rounded
                    : AtlasIcons.keyboard_arrow_down_rounded,
              ),
            ),
          ],
        ),
        if (_expanded) ...[const SizedBox(height: 10), widget.child],
        if (widget.footer != null) ...[
          const SizedBox(height: 10),
          widget.footer!,
        ],
      ],
    );
  }
}
