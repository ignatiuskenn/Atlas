import '../../../../../../core/services/atlas_event_codes.dart';
import '../../../../../../core/services/atlas_operation.dart';
import '../../../../../../core/theme/atlas_design.dart';
import '../../../../../../core/services/atlas_audit.dart';
import '../../../../../../core/services/atlas_firestore_cache.dart';

import 'dart:async';

import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:firebase_auth/firebase_auth.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../excuses/admin_excuse_letter_management.dart';
import '../events/admin_event_details.dart';
import '../../../widgets/admin_page_shell.dart';
import '../../../../../../core/services/atlas_event_finalizer.dart';

enum _EventAction { startEvent, closeSignIn, startTimeOut, closeEvent }

enum _TimeOutChoice { startSignOut, closeWithoutSignOut }

class AdminHomePage extends StatefulWidget {
  const AdminHomePage({super.key});
  @override
  State<AdminHomePage> createState() => _AdminHomePageState();
}

class _AdminHomePageState extends State<AdminHomePage>
    with WidgetsBindingObserver {
  static const Color _primary = AtlasColors.primary;
  static const Color _focusBlue = AtlasColors.lightBlue;
  static const Color _textColor = AtlasColors.text;
  static const Color _secondaryText = AtlasColors.muted;
  final FirebaseFirestore _firestore = FirebaseFirestore.instance;
  final FirebaseAuth _auth = FirebaseAuth.instance;
  String? _processingEventId;
  final Set<String> _expandedEventIds = <String>{};
  late final Stream<QuerySnapshot<Map<String, dynamic>>> _eventsStream;
  bool _loadingDialogVisible = false;
  BuildContext? _loadingDialogContext;
  @override
  void initState() {
    super.initState();
    _eventsStream = _firestore.collection('events').atlasSnapshots();
    WidgetsBinding.instance.addObserver(this);
    WidgetsBinding.instance.addPostFrameCallback((_) {
      _scheduleNavigationRestore();
    });
  }

  // Leave navigation style to Android and the user's system settings.
  void _scheduleNavigationRestore() {
    if (!mounted) {
      return;
    }
    unawaited(SystemChrome.setEnabledSystemUIMode(SystemUiMode.edgeToEdge));
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.resumed) {
      _scheduleNavigationRestore();
    }
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    super.dispose();
  }

  Future<T?> _showHomeDialog<T>({
    required BuildContext context,
    required WidgetBuilder builder,
    bool barrierDismissible = true,
    Color? barrierColor,
  }) async {
    try {
      return await showDialog<T>(
        context: context,
        builder: builder,
        barrierDismissible: barrierDismissible,
        barrierColor: barrierColor,
      );
    } finally {
      _scheduleNavigationRestore();
    }
  }

  void _openPrimary(String route) {
    Navigator.pushReplacementNamed(context, route);
  }

  void _openSecondary(String route) {
    Navigator.pushNamed(context, route);
  }

  @override
  Widget build(BuildContext context) {
    return AdminPageShell(
      title: 'ADMIN HOME',
      currentPage: AdminPrimaryPage.home,
      child: _buildPageContent(context),
    );
  }

  Widget _buildPageContent(BuildContext context) {
    return ColoredBox(
      color: Colors.transparent,
      child: RefreshIndicator(
        color: _primary,
        onRefresh: _refresh,
        child: ListView(
          key: const PageStorageKey<String>('admin-home-scroll'),
          physics: const AlwaysScrollableScrollPhysics(
            parent: ClampingScrollPhysics(),
          ),
          padding: const EdgeInsets.fromLTRB(14, 14, 14, 38),
          children: [
            _buildConditionalEventsSection(),
            const SizedBox(height: 18),
            _buildOverviewContainer(),
          ],
        ),
      ),
    );
  }

  Widget _buildConditionalEventsSection() {
    return StreamBuilder<QuerySnapshot<Map<String, dynamic>>>(
      stream: _eventsStream,
      builder: (context, snapshot) {
        // Keep the section mounted so loading, errors, and an empty events
        // list all appear inside the same container without removing its space.
        return Column(
          children: [
            _buildEventsContainer(snapshot),
            const SizedBox(height: 18),
          ],
        );
      },
    );
  }

  Future<void> _openExcuseLetters() async {
    return AtlasOperation.run(() async {
      final atlasAttempt = AtlasOperation.current;

      await Navigator.of(context).push<void>(
        MaterialPageRoute<void>(
          builder: (_) => const AdminExcuseLetterManagementPage(),
        ),
      );
      atlasAttempt?.check();
    });
  }

  Future<void> _refresh() async {
    return AtlasOperation.run(() async {
      final atlasAttempt = AtlasOperation.current;

      try {
        await AtlasOperation.wait(
          Future.wait([
            _firestore
                .collection('events')
                .limit(1)
                .get(const GetOptions(source: Source.server)),
            _firestore
                .collection('students')
                .limit(1)
                .get(const GetOptions(source: Source.server)),
          ]),
          atlasAttempt,
        );
        atlasAttempt?.check();
      } catch (_) {
        // StreamBuilder displays any Firestore error.
      }
    });
  }

  // ===========================================================================
  // UPCOMING AND ONGOING EVENTS
  // ===========================================================================
  Widget _buildEventsContainer(
    AsyncSnapshot<QuerySnapshot<Map<String, dynamic>>> snapshot,
  ) {
    return Container(
      width: double.infinity,
      padding: const EdgeInsets.fromLTRB(17, 18, 17, 18),
      decoration: _mainCardDecoration(),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          _sectionHeading(
            title: 'UPCOMING AND ONGOING EVENTS',
            subtitle: 'Monitor events and control their attendance phases.',
          ),
          const SizedBox(height: 17),
          Builder(
            builder: (context) {
              if (snapshot.connectionState == ConnectionState.waiting &&
                  !snapshot.hasData) {
                return _buildLoadingEvents();
              }
              if (snapshot.hasError) {
                return _messageState(
                  icon: AtlasIcons.cloud_off_outlined,
                  title: 'Unable to load events',
                  message:
                      'Check your internet connection and Firestore rules.',
                  iconColor: AtlasColors.red,
                  backgroundColor: AtlasColors.redFill,
                );
              }
              final events = _readVisibleEvents(snapshot.data?.docs ?? []);
              if (events.isEmpty) {
                return _messageState(
                  icon: AtlasIcons.event_busy_outlined,
                  title: 'No upcoming or ongoing events',
                  message:
                      'Create an event to begin managing student attendance.',
                  iconColor: _primary,
                  backgroundColor: _focusBlue.withValues(alpha: 0.08),
                  actionLabel: 'CREATE EVENT',
                  onAction: () => _openSecondary('/admin-create-event'),
                );
              }
              return Column(
                children: [
                  for (var index = 0; index < events.length; index++) ...[
                    _buildEventCard(events[index]),
                    if (index != events.length - 1) const SizedBox(height: 12),
                  ],
                ],
              );
            },
          ),
        ],
      ),
    );
  }

  List<Map<String, dynamic>> _readVisibleEvents(
    List<QueryDocumentSnapshot<Map<String, dynamic>>> documents,
  ) {
    final events = documents
        .map((document) {
          return <String, dynamic>{
            ...document.data(),
            '_documentId': document.id,
          };
        })
        .where((event) {
          final status = _eventStatus(event);
          return status == 'upcoming' || status == 'ongoing';
        })
        .toList();
    events.sort((first, second) {
      final firstStatus = _eventStatus(first);
      final secondStatus = _eventStatus(second);
      if (firstStatus == 'ongoing' && secondStatus != 'ongoing') {
        return -1;
      }
      if (firstStatus != 'ongoing' && secondStatus == 'ongoing') {
        return 1;
      }
      final firstStart = _eventSortDate(first);
      final secondStart = _eventSortDate(second);
      if (firstStart == null && secondStart == null) {
        return 0;
      }
      if (firstStart == null) {
        return 1;
      }
      if (secondStart == null) {
        return -1;
      }
      final byDate = secondStart.compareTo(firstStart);
      if (byDate != 0) {
        return byDate;
      }
      return (first['_documentId']?.toString() ?? '').compareTo(
        second['_documentId']?.toString() ?? '',
      );
    });
    return events;
  }

  DateTime? _eventSortDate(Map<String, dynamic> event) {
    final date = _readDate(event, ['date', 'eventDate']);
    final start = _eventStart(event);
    if (date == null) {
      return start;
    }
    if (start == null) {
      return date;
    }
    // Use the event's calendar date and scheduled start time together.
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

  void _openEventDetails(Map<String, dynamic> event) {
    final eventId = event['_documentId']?.toString().trim() ?? '';
    if (eventId.isEmpty) {
      return;
    }
    Navigator.of(context)
        .push<void>(
          MaterialPageRoute<void>(
            builder: (_) => AdminEventDetailsPage(
              event: <String, dynamic>{...event, '_documentId': eventId},
            ),
          ),
        )
        .then((_) {
          _scheduleNavigationRestore();
        });
  }

  Widget _buildEventCard(Map<String, dynamic> event) {
    final eventId = event['_documentId']?.toString().trim() ?? '';
    final eventName = _readString(event, ['eventName', 'name', 'title']);
    final locationName = _readString(event, [
      'locationName',
      'venueName',
      'venue',
      'location',
    ]);
    final status = _eventStatus(event);
    final phase = _attendancePhase(event);
    final startTime = _eventStart(event);
    final eventDate = _readDate(event, ['date', 'eventDate']) ?? startTime;
    final points = _integerValue(event['pointsPerSignature']);
    final radius = _numberText(event['radiusMeters']);
    final action = _nextAction(event);
    final processing = _processingEventId == eventId;
    final expanded = _expandedEventIds.contains(eventId);
    final ongoing = status == 'ongoing';
    final statusColor = ongoing ? AtlasColors.green : AtlasColors.blue;
    final statusBackground = ongoing
        ? AtlasColors.greenFill
        : AtlasColors.blueFill;

    return Container(
      key: ValueKey<String>('event-card-$eventId'),
      width: double.infinity,
      decoration: BoxDecoration(
        color: Colors.white,
        borderRadius: BorderRadius.circular(16),
        boxShadow: [AtlasShadows.accent(statusColor)],
      ),
      child: Material(
        color: Colors.transparent,
        borderRadius: BorderRadius.circular(16),
        child: InkWell(
          onTap: eventId.isEmpty ? null : () => _openEventDetails(event),
          borderRadius: BorderRadius.circular(16),
          child: Padding(
            padding: const EdgeInsets.all(14),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Row(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Container(
                      width: 40,
                      height: 40,
                      alignment: Alignment.center,
                      decoration: BoxDecoration(
                        color: statusBackground,
                        borderRadius: BorderRadius.circular(12),
                      ),
                      child: AtlasIcon(
                        AtlasIcons.calendar_month_outlined,
                        color: statusColor,
                        size: 22,
                      ),
                    ),
                    const SizedBox(width: 10),
                    Expanded(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Text(
                            eventName.isEmpty ? 'Untitled Event' : eventName,
                            maxLines: expanded ? null : 2,
                            overflow: expanded
                                ? TextOverflow.visible
                                : TextOverflow.ellipsis,
                            style: AtlasText.outfit(
                              color: _textColor,
                              fontSize: 16,
                              fontWeight: FontWeight.w700,
                              height: 1.25,
                            ),
                          ),
                          const SizedBox(height: 5),
                          Text(
                            AtlasEventCodes.label(event),
                            style: AtlasText.poppins(
                              color: _secondaryText,
                              fontSize: 11,
                              height: 1.5,
                            ),
                          ),
                        ],
                      ),
                    ),
                    IconButton(
                      tooltip: expanded
                          ? 'Hide extra details'
                          : 'Show extra details',
                      onPressed: eventId.isEmpty
                          ? null
                          : () {
                              setState(() {
                                if (expanded) {
                                  _expandedEventIds.remove(eventId);
                                } else {
                                  _expandedEventIds.add(eventId);
                                }
                              });
                            },
                      color: _primary,
                      icon: AtlasIcon(
                        expanded
                            ? AtlasIcons.keyboard_arrow_up_rounded
                            : AtlasIcons.keyboard_arrow_down_rounded,
                      ),
                    ),
                  ],
                ),
                if (expanded) ...[
                  Text(
                    '${_formatDateOnly(eventDate)} · ${_formatTimeOnly(startTime)}',
                    style: AtlasText.poppins(color: _primary, fontSize: 12),
                  ),
                  const SizedBox(height: 13),
                  const Divider(height: 1, color: AtlasColors.border),
                  const SizedBox(height: 12),
                  Wrap(
                    spacing: 6,
                    runSpacing: 5,
                    children: [
                      _statusBadge(
                        text: ongoing ? 'ONGOING' : 'UPCOMING',
                        foregroundColor: statusColor,
                        backgroundColor: statusBackground,
                      ),
                      _statusBadge(
                        text: _phaseLabel(phase).toUpperCase(),
                        foregroundColor: _primary,
                        backgroundColor: _focusBlue.withValues(alpha: 0.14),
                      ),
                    ],
                  ),
                  const SizedBox(height: 10),
                  Row(
                    children: [
                      Expanded(
                        child: _eventValueTile(
                          icon: AtlasIcons.volunteer_activism_outlined,
                          iconColor: AtlasColors.green,
                          label: 'POINTS PER SIGNATURE',
                          value: '$points',
                        ),
                      ),
                      const SizedBox(width: 9),
                      Expanded(
                        child: _eventValueTile(
                          icon: AtlasIcons.radar_rounded,
                          iconColor: AtlasColors.amber,
                          label: 'RADIUS',
                          value: '$radius m',
                        ),
                      ),
                    ],
                  ),
                  const SizedBox(height: 9),
                  _eventValueTile(
                    icon: AtlasIcons.location_on_outlined,
                    iconColor: AtlasColors.red,
                    label: 'EVENT LOCATION',
                    value: locationName.isEmpty
                        ? 'Location not assigned'
                        : locationName,
                  ),
                ],
                const SizedBox(height: 12),
                _buildPhaseProgress(status: status, phase: phase),
                if (action != null) const SizedBox(height: 13),
                if (action != null)
                  SizedBox(
                    width: double.infinity,
                    height: 48,
                    child: AtlasActionShell(
                      child: FilledButton.icon(
                        onPressed:
                            processing || !_actionIsAvailable(event, action)
                            ? null
                            : () {
                                _confirmTypedAction(
                                  event: event,
                                  action: action,
                                );
                              },
                        style: FilledButton.styleFrom(
                          backgroundColor: action == _EventAction.closeEvent
                              ? AtlasColors.red
                              : _primary,
                          foregroundColor: Colors.white,
                          disabledBackgroundColor: _primary.withValues(
                            alpha: 0.40,
                          ),
                          disabledForegroundColor: Colors.white.withValues(
                            alpha: 0.85,
                          ),
                          shape: RoundedRectangleBorder(
                            borderRadius: BorderRadius.circular(12),
                          ),
                        ),
                        icon: processing
                            ? const SizedBox(
                                width: 17,
                                height: 17,
                                child: CircularProgressIndicator(
                                  color: Colors.white,
                                  strokeWidth: 2,
                                ),
                              )
                            : AtlasIcon(_actionIcon(action), size: 18),
                        label: Text(
                          processing
                              ? 'UPDATING EVENT...'
                              : _eventButtonLabel(event, action),
                          style: AtlasText.outfit(
                            fontSize: 10.5,
                            fontWeight: FontWeight.w700,
                            letterSpacing: 0.45,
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

  Widget _eventValueTile({
    required IconData icon,
    required Color iconColor,
    required String label,
    required String value,
  }) {
    return ConstrainedBox(
      constraints: const BoxConstraints(minHeight: 68),
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 2, vertical: 8),
        child: Row(
          children: [
            Container(
              width: 34,
              height: 34,
              alignment: Alignment.center,
              decoration: BoxDecoration(
                color: iconColor.withValues(alpha: 0.12),
                borderRadius: BorderRadius.circular(12),
              ),
              child: AtlasIcon(icon, color: iconColor, size: 19),
            ),
            const SizedBox(width: 8),
            Expanded(
              child: Column(
                mainAxisAlignment: MainAxisAlignment.center,
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    label,
                    style: AtlasText.outfit(
                      color: _secondaryText,
                      fontSize: 10.5,
                      fontWeight: FontWeight.w700,
                      letterSpacing: 0.4,
                    ),
                  ),
                  const SizedBox(height: 2),
                  Text(
                    value,
                    maxLines: 2,
                    overflow: TextOverflow.ellipsis,
                    style: AtlasText.poppins(
                      color: _textColor,
                      fontSize: 12,
                      fontWeight: FontWeight.w600,
                    ),
                  ),
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }

  Widget _statusBadge({
    required String text,
    required Color foregroundColor,
    required Color backgroundColor,
  }) {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
      decoration: BoxDecoration(
        color: backgroundColor,
        borderRadius: BorderRadius.circular(20),
      ),
      child: Text(
        text,
        style: AtlasText.outfit(
          color: foregroundColor,
          fontSize: 10.5,
          fontWeight: FontWeight.w800,
          letterSpacing: 0.35,
        ),
      ),
    );
  }

  Widget _buildPhaseProgress({required String status, required String phase}) {
    final step = phase == 'closed' || phase == 'finalizing'
        ? 4
        : phase == 'signOutOpen'
        ? 3
        : phase == 'signInClosed'
        ? 2
        : phase == 'signInOpen' || status == 'ongoing'
        ? 1
        : 0;
    const labels = [
      'Upcoming',
      'Sign-in',
      'Sign-in closed',
      'Sign-out',
      'Closed',
    ];
    const currentGreen = AtlasColors.green;
    const currentBorderGreen = AtlasColors.greenFill;
    const phaseBackground = AtlasColors.background;
    return Container(
      width: double.infinity,
      padding: const EdgeInsets.fromLTRB(13, 12, 13, 10),
      decoration: BoxDecoration(
        color: phaseBackground,
        borderRadius: BorderRadius.circular(12),
      ),
      child: Column(
        children: [
          SizedBox(
            height: 18,
            child: LayoutBuilder(
              builder: (context, constraints) {
                final segment = constraints.maxWidth / labels.length;
                final left = segment / 2;
                return Stack(
                  children: [
                    Positioned(
                      left: left,
                      right: left,
                      top: 8,
                      child: Container(height: 2, color: _primary),
                    ),
                    Row(
                      children: List.generate(labels.length, (index) {
                        final current = index == step;
                        final completed = index < step;
                        return Expanded(
                          child: Center(
                            child: Container(
                              width: 12,
                              height: 12,
                              decoration: BoxDecoration(
                                color: current || completed
                                    ? currentGreen
                                    : phaseBackground,
                                shape: BoxShape.circle,
                                border: Border.all(
                                  color: current
                                      ? currentBorderGreen
                                      : completed
                                      ? currentGreen
                                      : _primary,
                                  width: 1.5,
                                ),
                                boxShadow: current
                                    ? [AtlasShadows.accent(currentGreen)]
                                    : null,
                              ),
                            ),
                          ),
                        );
                      }),
                    ),
                  ],
                );
              },
            ),
          ),
          const SizedBox(height: 5),
          Row(
            children: List.generate(
              labels.length,
              (index) => Expanded(
                child: Text(
                  labels[index],
                  textAlign: TextAlign.center,
                  style: AtlasText.poppins(
                    color: index == step ? _primary : _secondaryText,
                    fontSize: 9,
                    fontWeight: index == step
                        ? FontWeight.w600
                        : FontWeight.w400,
                  ),
                ),
              ),
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildLoadingEvents() {
    return Container(
      width: double.infinity,
      padding: const EdgeInsets.symmetric(horizontal: 20, vertical: 31),
      decoration: BoxDecoration(
        color: _focusBlue.withValues(alpha: 0.07),
        borderRadius: BorderRadius.circular(16),
      ),
      child: Column(
        children: [
          const SizedBox(
            width: 28,
            height: 28,
            child: CircularProgressIndicator(color: _primary, strokeWidth: 2.5),
          ),
          const SizedBox(height: 12),
          Text(
            'Loading upcoming and ongoing events...',
            textAlign: TextAlign.center,
            style: AtlasText.poppins(color: _secondaryText, fontSize: 12),
          ),
        ],
      ),
    );
  }

  Widget _messageState({
    required IconData icon,
    required String title,
    required String message,
    required Color iconColor,
    required Color backgroundColor,
    String? actionLabel,
    VoidCallback? onAction,
  }) {
    return Container(
      width: double.infinity,
      padding: const EdgeInsets.fromLTRB(18, 25, 18, 22),
      decoration: BoxDecoration(
        color: backgroundColor,
        borderRadius: BorderRadius.circular(16),
      ),
      child: Column(
        children: [
          AtlasIcon(icon, color: iconColor, size: 35),
          const SizedBox(height: 10),
          Text(
            title,
            textAlign: TextAlign.center,
            style: AtlasText.outfit(
              color: _textColor,
              fontSize: 14,
              fontWeight: FontWeight.w600,
            ),
          ),
          const SizedBox(height: 5),
          Text(
            message,
            textAlign: TextAlign.center,
            style: AtlasText.poppins(
              color: _secondaryText,
              fontSize: 12,
              height: 1.45,
            ),
          ),
          if (actionLabel != null && onAction != null) ...[
            const SizedBox(height: 10),
            TextButton(
              onPressed: onAction,
              style: TextButton.styleFrom(foregroundColor: iconColor),
              child: Text(
                actionLabel,
                style: AtlasText.outfit(
                  fontSize: 10.5,
                  fontWeight: FontWeight.w700,
                ),
              ),
            ),
          ],
        ],
      ),
    );
  }

  String _eventStatus(Map<String, dynamic> event) {
    final status = _readString(event, ['status', 'eventStatus']).toLowerCase();
    if (status == 'ongoing' ||
        status == 'active' ||
        status == 'inprogress' ||
        status == 'in_progress' ||
        status == 'in progress') {
      return 'ongoing';
    }
    if (status == 'closed' || status == 'completed' || status == 'finished') {
      return 'closed';
    }
    return 'upcoming';
  }

  String _attendancePhase(Map<String, dynamic> event) {
    final phase = _readString(event, ['attendancePhase']);
    if (phase.isEmpty && _eventStatus(event) == 'upcoming') {
      return 'waiting';
    }
    return phase;
  }

  String _phaseLabel(String phase) {
    return switch (phase) {
      'waiting' => 'Waiting to start',
      'signInOpen' => 'Sign-in open',
      'signInClosed' => 'Sign-in closed',
      'signOutOpen' => 'Sign-out open',
      'finalizing' => 'Closing event',
      'closed' => 'Closed',
      _ => 'Phase unavailable',
    };
  }

  _EventAction? _nextAction(Map<String, dynamic> event) {
    final status = _eventStatus(event);
    final phase = _attendancePhase(event);
    if (status == 'upcoming' && phase == 'waiting') {
      return _EventAction.startEvent;
    }
    if (status == 'ongoing' && phase == 'signInOpen') {
      return _EventAction.closeSignIn;
    }
    if (status == 'ongoing' && phase == 'signInClosed') {
      return _EventAction.startTimeOut;
    }
    if (status == 'ongoing' &&
        (phase == 'signOutOpen' || phase == 'finalizing')) {
      return _EventAction.closeEvent;
    }
    return null;
  }

  bool _actionIsAvailable(Map<String, dynamic> event, _EventAction action) {
    if (action != _EventAction.startEvent) {
      return true;
    }
    final start = _eventStart(event);
    if (start == null) {
      return false;
    }
    return !DateTime.now().isBefore(start);
  }

  String _eventButtonLabel(Map<String, dynamic> event, _EventAction action) {
    if (action == _EventAction.startEvent &&
        !_actionIsAvailable(event, action)) {
      final start = _eventStart(event);
      if (start == null) {
        return 'START TIME NOT AVAILABLE';
      }
      return 'AVAILABLE AT ${_formatTime(start)}';
    }
    return _actionLabel(action).toUpperCase();
  }

  String _actionLabel(_EventAction action) {
    return switch (action) {
      _EventAction.startEvent => 'Start Event',
      _EventAction.closeSignIn => 'Close Sign-In',
      _EventAction.startTimeOut => 'Start Time-Out',
      _EventAction.closeEvent => 'Close Event',
    };
  }

  IconData _actionIcon(_EventAction action) {
    return switch (action) {
      _EventAction.startEvent => AtlasIcons.play_arrow_rounded,
      _EventAction.closeSignIn => AtlasIcons.person_off_outlined,
      _EventAction.startTimeOut => AtlasIcons.logout_rounded,
      _EventAction.closeEvent => AtlasIcons.event_busy_outlined,
    };
  }

  String _confirmationMessage(_EventAction action, String eventName) {
    return switch (action) {
      _EventAction.startEvent =>
        'Start “$eventName”? Student sign-in will become available.',
      _EventAction.closeSignIn =>
        'Close sign-in for “$eventName”? Students will no longer be able to record their time-in.',
      _EventAction.startTimeOut =>
        'Start time-out for “$eventName”? Students will be allowed to record their time-out.',
      _EventAction.closeEvent =>
        'Close “$eventName”? Attendance categories and servicing points will be finalized.',
    };
  }

  Future<void> _confirmTypedAction({
    required Map<String, dynamic> event,
    required _EventAction action,
  }) async {
    return AtlasOperation.run(() async {
      final atlasAttempt = AtlasOperation.current;

      final controller = TextEditingController();
      var choice = _TimeOutChoice.startSignOut;
      var confirmationFieldFocused = false;
      final eventName = _readString(event, ['eventName', 'name', 'title']);
      final displayName = eventName.isEmpty ? 'this event' : eventName;
      final result = await _showHomeDialog<_ActionConfirmation>(
        context: context,
        barrierDismissible: false,
        barrierColor: Colors.black.withValues(alpha: .32),
        builder: (dialogContext) {
          return StatefulBuilder(
            builder: (context, setDialogState) {
              final confirmed =
                  controller.text.trim().toUpperCase() == 'CONFIRM';
              final closingWithoutSignOut =
                  action == _EventAction.startTimeOut &&
                  choice == _TimeOutChoice.closeWithoutSignOut;
              final destructive =
                  action == _EventAction.closeEvent || closingWithoutSignOut;
              return AtlasDialog(
                backgroundColor: Colors.white,
                insetPadding: const EdgeInsets.symmetric(
                  horizontal: 24,
                  vertical: 24,
                ),
                child: ConstrainedBox(
                  constraints: const BoxConstraints(maxWidth: 430),
                  child: Container(
                    padding: const EdgeInsets.fromLTRB(21, 23, 21, 20),
                    decoration: BoxDecoration(
                      color: Colors.white,
                      borderRadius: BorderRadius.circular(20),
                      boxShadow: [AtlasShadows.surface],
                    ),
                    child: SingleChildScrollView(
                      child: Column(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          Container(
                            width: 60,
                            height: 60,
                            alignment: Alignment.center,
                            decoration: BoxDecoration(
                              color: (destructive ? AtlasColors.red : _primary)
                                  .withValues(alpha: 0.11),
                              borderRadius: BorderRadius.circular(16),
                            ),
                            child: AtlasIcon(
                              closingWithoutSignOut
                                  ? AtlasIcons.event_busy_outlined
                                  : _actionIcon(action),
                              color: destructive ? AtlasColors.red : _primary,
                              size: 29,
                            ),
                          ),
                          const SizedBox(height: 14),
                          Text(
                            closingWithoutSignOut
                                ? 'Close Without Sign-Out'
                                : _actionLabel(action),
                            textAlign: TextAlign.center,
                            style: AtlasText.outfit(
                              color: _primary,
                              fontSize: 21,
                              fontWeight: FontWeight.w700,
                            ),
                          ),
                          if (action != _EventAction.startTimeOut) ...[
                            const SizedBox(height: 7),
                            Text(
                              closingWithoutSignOut
                                  ? 'Close “$displayName” immediately. Absent '
                                        'students receive ×1 service points and '
                                        'In Only students receive zero points.'
                                  : _confirmationMessage(action, displayName),
                              textAlign: TextAlign.center,
                              style: AtlasText.poppins(
                                color: _secondaryText,
                                fontSize: 12.5,
                                height: 1.5,
                              ),
                            ),
                          ],
                          if (action == _EventAction.startTimeOut) ...[
                            const SizedBox(height: 16),
                            _phaseChoice(
                              title: 'START SIGN OUT',
                              selected: choice == _TimeOutChoice.startSignOut,
                              onTap: () {
                                setDialogState(() {
                                  choice = _TimeOutChoice.startSignOut;
                                });
                              },
                            ),
                            const SizedBox(height: 8),
                            _phaseChoice(
                              title: 'CLOSE WITHOUT SIGN OUT',
                              selected:
                                  choice == _TimeOutChoice.closeWithoutSignOut,
                              onTap: () {
                                setDialogState(() {
                                  choice = _TimeOutChoice.closeWithoutSignOut;
                                });
                              },
                            ),
                          ],
                          const SizedBox(height: 17),
                          Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              Text(
                                'CONFIRMATION',
                                style: AtlasText.outfit(
                                  color: AtlasColors.text,
                                  fontSize: 12,
                                  fontWeight: FontWeight.w700,
                                  letterSpacing: 0.65,
                                ),
                              ),
                              const SizedBox(height: 6),
                              Focus(
                                onFocusChange: (focused) {
                                  setDialogState(() {
                                    confirmationFieldFocused = focused;
                                  });
                                },
                                child: AnimatedContainer(
                                  duration: const Duration(milliseconds: 130),
                                  curve: Curves.easeOut,
                                  decoration: BoxDecoration(
                                    borderRadius: BorderRadius.circular(12),
                                    boxShadow: confirmationFieldFocused
                                        ? [AtlasShadows.focus]
                                        : const [],
                                  ),
                                  child: AtlasFieldShell(
                                    child: TextField(
                                      controller: controller,
                                      textCapitalization:
                                          TextCapitalization.characters,
                                      textInputAction: TextInputAction.done,
                                      onChanged: (_) => setDialogState(() {}),
                                      decoration: InputDecoration(
                                        hintText: 'TYPE CONFIRM',
                                        hintStyle: AtlasText.poppins(
                                          color: AtlasColors.muted,
                                          fontSize: 12.5,
                                        ),
                                        prefixIcon: const AtlasIcon(
                                          AtlasIcons.edit_outlined,
                                          color: _primary,
                                          size: 19,
                                        ),
                                        filled: true,
                                        fillColor: Colors.white,
                                        contentPadding:
                                            const EdgeInsets.symmetric(
                                              horizontal: 14,
                                              vertical: 13,
                                            ),
                                        border: OutlineInputBorder(
                                          borderRadius: BorderRadius.circular(
                                            12,
                                          ),
                                          borderSide: const BorderSide(
                                            color: AtlasColors.border,
                                          ),
                                        ),
                                        enabledBorder: OutlineInputBorder(
                                          borderRadius: BorderRadius.circular(
                                            12,
                                          ),
                                          borderSide: const BorderSide(
                                            color: AtlasColors.border,
                                          ),
                                        ),
                                        focusedBorder: OutlineInputBorder(
                                          borderRadius: BorderRadius.circular(
                                            12,
                                          ),
                                          borderSide: const BorderSide(
                                            color: AtlasColors.lightBlue,
                                            width: 1.6,
                                          ),
                                        ),
                                      ),
                                      style: AtlasText.poppins(
                                        color: _textColor,
                                        fontSize: 13,
                                      ),
                                    ),
                                  ),
                                ),
                              ),
                            ],
                          ),
                          const SizedBox(height: 19),
                          Row(
                            children: [
                              Expanded(
                                child: OutlinedButton(
                                  onPressed: () => Navigator.pop(dialogContext),
                                  style: OutlinedButton.styleFrom(
                                    foregroundColor: _primary,
                                    minimumSize: const Size.fromHeight(46),
                                    shape: RoundedRectangleBorder(
                                      borderRadius: BorderRadius.circular(12),
                                    ),
                                  ),
                                  child: const Text('CANCEL'),
                                ),
                              ),
                              const SizedBox(width: 10),
                              Expanded(
                                child: AtlasActionShell(
                                  child: FilledButton(
                                    onPressed: confirmed
                                        ? () {
                                            Navigator.pop(
                                              dialogContext,
                                              _ActionConfirmation(
                                                closeWithoutSignOut:
                                                    closingWithoutSignOut,
                                              ),
                                            );
                                          }
                                        : null,
                                    style: FilledButton.styleFrom(
                                      backgroundColor: destructive
                                          ? AtlasColors.red
                                          : _primary,
                                      foregroundColor: Colors.white,
                                      minimumSize: const Size.fromHeight(46),
                                      shape: RoundedRectangleBorder(
                                        borderRadius: BorderRadius.circular(12),
                                      ),
                                    ),
                                    child: const Text('CONTINUE'),
                                  ),
                                ),
                              ),
                            ],
                          ),
                        ],
                      ),
                    ),
                  ),
                ),
              );
            },
          );
        },
      );
      atlasAttempt?.check();
      // Allow the dialog's reverse animation to release the TextField before
      // disposing its controller. Disposing immediately can briefly render
      // Flutter's red error screen while the route is still leaving the overlay.
      await Future<void>.delayed(const Duration(milliseconds: 250));
      atlasAttempt?.check();
      controller.dispose();
      _scheduleNavigationRestore();
      if (result == null || !mounted) {
        return;
      }
      await _performEventAction(
        event,
        action,
        closeWithoutSignOut: result.closeWithoutSignOut,
      );
      atlasAttempt?.check();
    });
  }

  Widget _phaseChoice({
    required String title,
    required bool selected,
    required VoidCallback onTap,
  }) => Material(
    color: selected ? _primary : AtlasColors.background,
    borderRadius: BorderRadius.circular(12),
    child: InkWell(
      onTap: onTap,
      borderRadius: BorderRadius.circular(12),
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 13, vertical: 14),
        child: Row(
          children: [
            Expanded(
              child: Text(
                title,
                style: AtlasText.outfit(
                  color: selected ? Colors.white : _primary,
                  fontSize: 10.5,
                  fontWeight: FontWeight.w700,
                ),
              ),
            ),
            AtlasIcon(
              selected
                  ? AtlasIcons.radio_button_checked
                  : AtlasIcons.radio_button_off,
              color: selected ? Colors.white : _primary,
              size: 20,
            ),
          ],
        ),
      ),
    ),
  );
  // Kept only as a reference to the previous confirmation implementation.
  // ignore: unused_element

  Future<void> _performEventAction(
    Map<String, dynamic> event,
    _EventAction action, {
    bool closeWithoutSignOut = false,
  }) async {
    return AtlasOperation.run(() async {
      final atlasAttempt = AtlasOperation.current;

      final eventId = event['_documentId']?.toString().trim() ?? '';
      if (eventId.isEmpty || _processingEventId != null) {
        return;
      }
      setState(() {
        _processingEventId = eventId;
      });
      try {
        await _showLoadingDialog(
          closeWithoutSignOut
              ? 'Closing the event without sign-out.'
              : 'Updating the event attendance phase.',
        );
        atlasAttempt?.check();
        if (action == _EventAction.closeEvent || closeWithoutSignOut) {
          await AtlasEventFinalizer(
            firestore: _firestore,
            auth: _auth,
          ).closeEvent(eventId: eventId, noSignOut: closeWithoutSignOut);
          atlasAttempt?.check();
        } else {
          await _updateEventPhase(eventId, action);
          atlasAttempt?.check();
        }
        await _dismissLoadingDialog();
        atlasAttempt?.check();
        if (!mounted) {
          return;
        }
        await _showResultDialog(
          success: true,
          title: 'Event updated',
          message: closeWithoutSignOut
              ? 'The event was closed without sign-out.'
              : _successMessage(action),
        );
        atlasAttempt?.check();
      } catch (_) {
        await _dismissLoadingDialog();
        atlasAttempt?.check();
        if (!mounted) {
          return;
        }
        await _showResultDialog(
          success: false,
          title: 'Unable to update event',
          message:
              'An unexpected error occurred. Check your connection and '
              'try again.',
        );
        atlasAttempt?.check();
      } finally {
        if (mounted) {
          setState(() {
            _processingEventId = null;
          });
        }
      }
    });
  }

  Future<void> _updateEventPhase(String eventId, _EventAction action) async {
    return AtlasOperation.run(() async {
      final atlasAttempt = AtlasOperation.current;

      final uid = _auth.currentUser?.uid;
      if (uid == null) {
        throw StateError('Your administrator session expired.');
      }
      final eventRef = _firestore.collection('events').doc(eventId);
      final adminRef = _firestore.collection('users').doc(uid);
      final auditActor = await AtlasAudit.actor(_firestore, uid);
      atlasAttempt?.check();
      final auditRef = _firestore.collection('audit_logs').doc();
      atlasAttempt?.check();
      await _firestore.runTransaction((transaction) async {
        final adminSnapshot = await AtlasOperation.wait(
          transaction.get(adminRef),
          atlasAttempt,
        );
        atlasAttempt?.check();
        final eventSnapshot = await AtlasOperation.wait(
          transaction.get(eventRef),
          atlasAttempt,
        );
        atlasAttempt?.check();
        final admin = adminSnapshot.data() ?? <String, dynamic>{};
        final event = eventSnapshot.data() ?? <String, dynamic>{};
        if (admin['isActive'] != true ||
            !const {'admin', 'superAdmin'}.contains(admin['role'])) {
          throw StateError('Only an active administrator may control events.');
        }
        if (!eventSnapshot.exists) {
          throw StateError('The event was not found.');
        }

        final now = FieldValue.serverTimestamp();
        late final Map<String, dynamic> updates;
        late final String auditAction;
        switch (action) {
          case _EventAction.startEvent:
            final startTime = event['startTime'];
            if (event['status'] != 'upcoming' ||
                event['attendancePhase'] != 'waiting' ||
                startTime is! Timestamp ||
                startTime.toDate().isAfter(DateTime.now())) {
              throw StateError(
                'The scheduled event start time has not arrived.',
              );
            }
            updates = {
              'status': 'ongoing',
              'attendancePhase': 'signInOpen',
              'eventStartedAt': now,
              'updatedAt': now,
            };
            auditAction = 'eventStarted';
            break;
          case _EventAction.closeSignIn:
            if (event['status'] != 'ongoing' ||
                event['attendancePhase'] != 'signInOpen') {
              throw StateError('Sign-in is not currently open.');
            }
            updates = {
              'attendancePhase': 'signInClosed',
              'signInCutoff': now,
              'updatedAt': now,
            };
            auditAction = 'signInClosed';
            break;
          case _EventAction.startTimeOut:
            if (event['status'] != 'ongoing' ||
                event['attendancePhase'] != 'signInClosed') {
              throw StateError(
                'Sign-in must be closed before sign-out starts.',
              );
            }
            updates = {
              'attendancePhase': 'signOutOpen',
              'noSignOut': false,
              'outStart': now,
              'updatedAt': now,
            };
            auditAction = 'signOutStarted';
            break;
          case _EventAction.closeEvent:
            throw StateError(
              'Event closure must use the finalization workflow.',
            );
        }
        atlasAttempt?.check();
        transaction.update(eventRef, updates);
        atlasAttempt?.check();
        transaction.set(auditRef, {
          ...auditActor,
          'actionType': auditAction,
          'action':
              'Event “${event['eventName'] ?? eventId}”: attendance phase '
              'changed from ${AtlasAudit.phase(event['attendancePhase'] ?? 'waiting')} '
              'to ${AtlasAudit.phase(updates['attendancePhase'])}.',
          'eventId': eventId,
          'performedBy': uid,
          'createdAt': now,
        });
      });
      atlasAttempt?.check();
    });
  }

  String _successMessage(_EventAction action) {
    return switch (action) {
      _EventAction.startEvent =>
        'The event has started and student sign-in is now open.',
      _EventAction.closeSignIn =>
        'Student sign-in has been closed successfully.',
      _EventAction.startTimeOut => 'The event time-out period is now open.',
      _EventAction.closeEvent =>
        'The event was closed and attendance was finalized.',
    };
  }

  // ===========================================================================
  // OVERVIEW
  // ===========================================================================
  Widget _buildOverviewContainer() {
    return Container(
      width: double.infinity,
      padding: const EdgeInsets.fromLTRB(17, 18, 17, 19),
      decoration: _mainCardDecoration(),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          _sectionHeading(
            title: 'OVERVIEW',
            subtitle: 'Live totals from the ATLAS database.',
          ),
          const SizedBox(height: 16),
          LayoutBuilder(
            builder: (context, constraints) {
              const spacing = 11.0;
              final width = (constraints.maxWidth - spacing) / 2;
              return Wrap(
                spacing: spacing,
                runSpacing: spacing,
                children: [
                  SizedBox(
                    width: width,
                    child: _countCard(
                      collectionName: 'students',
                      label: 'Students',
                      icon: AtlasIcons.school_outlined,
                      color: AtlasColors.blue,
                      onTap: () => _openPrimary('/admin-students'),
                    ),
                  ),
                  SizedBox(
                    width: width,
                    child: _countCard(
                      collectionName: 'events',
                      label: 'Total Events',
                      icon: AtlasIcons.event_note_outlined,
                      color: AtlasColors.purple,
                      onTap: () => _openPrimary('/admin-events'),
                    ),
                  ),
                  SizedBox(
                    width: width,
                    child: _countCard(
                      collectionName: 'excuseLetters',
                      label: 'Excuse Letters',
                      icon: AtlasIcons.mark_email_read_outlined,
                      color: AtlasColors.green,
                      onTap: _openExcuseLetters,
                    ),
                  ),
                ],
              );
            },
          ),
        ],
      ),
    );
  }

  Widget _countCard({
    required String collectionName,
    required String label,
    required IconData icon,
    required Color color,
    required VoidCallback onTap,
  }) {
    return StreamBuilder<QuerySnapshot<Map<String, dynamic>>>(
      stream: _firestore.collection(collectionName).atlasSnapshots(),
      builder: (context, snapshot) {
        final loading =
            snapshot.connectionState == ConnectionState.waiting &&
            !snapshot.hasData;
        final count = snapshot.data?.docs.length ?? 0;
        return Material(
          color: Colors.transparent,
          borderRadius: BorderRadius.circular(16),
          child: InkWell(
            onTap: onTap,
            borderRadius: BorderRadius.circular(16),
            child: Container(
              width: double.infinity,
              // A fixed height is required because this card contains Spacer().
              // Without a bounded height, the ListView gives the Column
              // unlimited vertical space and causes a RenderFlex exception.
              height: 168,
              padding: const EdgeInsets.fromLTRB(13, 14, 13, 13),
              decoration: BoxDecoration(
                color: Colors.white,
                borderRadius: BorderRadius.circular(16),
                border: Border.all(color: color.withValues(alpha: 0.20)),
                boxShadow: [AtlasShadows.accent(color)],
              ),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Container(
                    width: 40,
                    height: 40,
                    alignment: Alignment.center,
                    decoration: BoxDecoration(
                      color: AtlasColors.fill(color),
                      borderRadius: BorderRadius.circular(12),
                    ),
                    child: AtlasIcon(icon, color: color, size: 22),
                  ),
                  const SizedBox(height: 13),
                  if (loading)
                    SizedBox(
                      width: 24,
                      height: 24,
                      child: CircularProgressIndicator(
                        color: color,
                        strokeWidth: 2.2,
                      ),
                    )
                  else
                    Text(
                      snapshot.hasError ? '—' : '$count',
                      style: AtlasText.outfit(
                        color: _primary,
                        fontSize: 29,
                        fontWeight: FontWeight.w800,
                      ),
                    ),
                  const SizedBox(height: 5),
                  Text(
                    label,
                    maxLines: 2,
                    overflow: TextOverflow.ellipsis,
                    style: AtlasText.poppins(
                      color: _secondaryText,
                      fontSize: 12,
                      fontWeight: FontWeight.w500,
                      height: 1.35,
                    ),
                  ),
                  const Spacer(),
                  Row(
                    children: [
                      Text(
                        'View',
                        style: AtlasText.poppins(
                          color: AtlasColors.ink(color),
                          fontSize: 12,
                          fontWeight: FontWeight.w600,
                        ),
                      ),
                      const SizedBox(width: 3),
                      AtlasIcon(
                        AtlasIcons.arrow_forward_rounded,
                        color: color,
                        size: 14,
                      ),
                    ],
                  ),
                ],
              ),
            ),
          ),
        );
      },
    );
  }

  // ===========================================================================
  // SHARED DESIGN
  // ===========================================================================
  Widget _sectionHeading({required String title, required String subtitle}) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text(
          title,
          style: AtlasText.outfit(
            color: _primary,
            fontSize: 18,
            fontWeight: FontWeight.w800,
            letterSpacing: 0.65,
          ),
        ),
        const SizedBox(height: 4),
        Text(
          subtitle,
          style: AtlasText.poppins(
            color: _secondaryText,
            fontSize: 11.5,
            height: 1.4,
          ),
        ),
        const SizedBox(height: 13),
        const Divider(height: 1, thickness: 0.7, color: AtlasColors.border),
      ],
    );
  }

  // ignore: unused_element

  BoxDecoration _mainCardDecoration() {
    return BoxDecoration(
      color: Colors.white,
      borderRadius: BorderRadius.circular(20),
      boxShadow: [AtlasShadows.accent(_primary)],
    );
  }

  // ===========================================================================
  // DATA HELPERS
  // ===========================================================================
  String _readString(Map<String, dynamic> data, List<String> keys) {
    for (final key in keys) {
      final value = data[key]?.toString().trim();
      if (value != null && value.isNotEmpty) {
        return value;
      }
    }
    return '';
  }

  DateTime? _readDate(Map<String, dynamic> data, List<String> keys) {
    for (final key in keys) {
      final value = data[key];
      if (value is Timestamp) {
        return value.toDate();
      }
      if (value is DateTime) {
        return value;
      }
      if (value is String) {
        final parsed = DateTime.tryParse(value);
        if (parsed != null) {
          return parsed;
        }
      }
      if (value is int) {
        return DateTime.fromMillisecondsSinceEpoch(value);
      }
      if (value is num) {
        return DateTime.fromMillisecondsSinceEpoch(value.toInt());
      }
    }
    return null;
  }

  DateTime? _eventStart(Map<String, dynamic> event) {
    return _readDate(event, [
      'startTime',
      'startAt',
      'eventStart',
      'startDateTime',
      'date',
    ]);
  }

  String _formatDateOnly(DateTime? date) {
    if (date == null) {
      return 'Not assigned';
    }
    return '${_monthName(date.month)} ${date.day}, ${date.year}';
  }

  String _formatTimeOnly(DateTime? date) {
    return date == null ? 'Not assigned' : _formatTime(date);
  }

  int _integerValue(Object? value) {
    if (value is num) {
      return value.toInt();
    }
    return int.tryParse(value?.toString() ?? '') ?? 0;
  }

  String _numberText(Object? value) {
    final number = value is num
        ? value.toDouble()
        : double.tryParse(value?.toString() ?? '') ?? 0;
    return number == number.roundToDouble()
        ? number.round().toString()
        : number.toStringAsFixed(1);
  }

  String _formatTime(DateTime date) {
    final hour = date.hour == 0
        ? 12
        : date.hour > 12
        ? date.hour - 12
        : date.hour;
    final minute = date.minute.toString().padLeft(2, '0');
    final period = date.hour >= 12 ? 'PM' : 'AM';
    return '$hour:$minute $period';
  }

  String _monthName(int month) {
    const months = <String>[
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
    return months[month - 1];
  }

  Future<void> _showLoadingDialog(String message) async {
    return AtlasOperation.run(() async {
      final atlasAttempt = AtlasOperation.current;

      if (!mounted || _loadingDialogVisible) {
        return;
      }
      _loadingDialogVisible = true;
      final dialogReady = Completer<void>();
      unawaited(
        _showHomeDialog<void>(
          context: context,
          barrierDismissible: false,
          barrierColor: Colors.black.withValues(alpha: .32),
          builder: (dialogContext) {
            _loadingDialogContext = dialogContext;
            if (!dialogReady.isCompleted) {
              dialogReady.complete();
            }
            return PopScope(
              canPop: false,
              child: _AtlasMessageDialog(
                icon: AtlasIcons.hourglass_top_rounded,
                color: _primary,
                title: 'Please wait',
                message: message,
                showProgress: true,
              ),
            );
          },
        ).whenComplete(() {
          _loadingDialogContext = null;
          _loadingDialogVisible = false;
          _scheduleNavigationRestore();
        }),
      );
      await dialogReady.future;
      atlasAttempt?.check();
    });
  }

  Future<void> _dismissLoadingDialog() async {
    return AtlasOperation.run(() async {
      final atlasAttempt = AtlasOperation.current;

      if (!_loadingDialogVisible) {
        return;
      }
      final dialogContext = _loadingDialogContext;
      _loadingDialogVisible = false;
      _loadingDialogContext = null;
      if (dialogContext != null && dialogContext.mounted) {
        Navigator.of(dialogContext).pop();
        await Future<void>.delayed(const Duration(milliseconds: 220));
        atlasAttempt?.check();
      }
    });
  }

  Future<void> _showResultDialog({
    required bool success,
    required String title,
    required String message,
  }) async {
    return AtlasOperation.run(() async {
      final atlasAttempt = AtlasOperation.current;

      if (!mounted) {
        return;
      }
      final color = success ? AtlasColors.green : AtlasColors.red;
      await _showHomeDialog<void>(
        context: context,
        barrierDismissible: false,
        barrierColor: Colors.black.withValues(alpha: .32),
        builder: (dialogContext) => _AtlasMessageDialog(
          icon: success
              ? AtlasIcons.check_circle_outline_rounded
              : AtlasIcons.error_outline_rounded,
          color: color,
          title: title,
          message: message,
          primaryLabel: 'DONE',
          onPrimary: () => Navigator.pop(dialogContext),
        ),
      );
      atlasAttempt?.check();
    });
  }

  // Kept for pages that may restore short floating feedback later.
  // ignore: unused_element
}

class _ActionConfirmation {
  const _ActionConfirmation({required this.closeWithoutSignOut});
  final bool closeWithoutSignOut;
}

class _AtlasMessageDialog extends StatelessWidget {
  const _AtlasMessageDialog({
    required this.icon,
    required this.color,
    required this.title,
    required this.message,
    this.primaryLabel,
    this.onPrimary,
    this.showProgress = false,
  });
  final IconData icon;
  final Color color;
  final String title;
  final String message;
  final String? primaryLabel;
  final VoidCallback? onPrimary;
  final bool showProgress;
  @override
  Widget build(BuildContext context) => AtlasFeedback(
    icon: icon,
    color: color,
    title: title,
    message: message,
    primaryLabel: primaryLabel,
    onPrimary: onPrimary,
    showProgress: showProgress,
  );
}
