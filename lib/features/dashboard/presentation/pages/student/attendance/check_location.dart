import '../../../../../../core/services/atlas_attendance_reservation.dart';
import '../../../../../../core/services/atlas_attendance_submission.dart';
import '../../../../../../core/services/atlas_student_records.dart';
import '../../../../../../core/services/atlas_gps_acquisition.dart';
import '../../../../../../core/services/atlas_gps_policy.dart';
import '../../../../../../core/services/atlas_operation.dart';
import '../../../../../../core/theme/atlas_design.dart';
import '../student_ui.dart';

import 'dart:async';
import 'dart:io';
import 'dart:math' as math;

import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:device_info_plus/device_info_plus.dart';
import 'package:firebase_auth/firebase_auth.dart';
import 'package:flutter/material.dart';
import 'package:flutter/foundation.dart' show kDebugMode;
import 'package:flutter/services.dart';
import 'package:geolocator/geolocator.dart';
import 'package:flutter_map/flutter_map.dart';
import 'package:latlong2/latlong.dart' show LatLng;
import 'package:url_launcher/url_launcher.dart';
import 'package:atlas/features/face_recognition/data/services/student_face_embedding_store.dart';

import 'facial_recognition.dart';

enum _CheckState {
  loading,
  checking,
  success,
  outside,
  disabled,
  denied,
  deniedForever,
  spoofed,
  unavailable,
  failure,
}

class CheckLocationPage extends StatefulWidget {
  const CheckLocationPage({
    required this.eventId,
    required this.attendanceAction,
    super.key,
  });
  final String eventId;
  final String attendanceAction;
  @override
  State<CheckLocationPage> createState() => _CheckLocationPageState();
}

class _CheckLocationPageState extends State<CheckLocationPage>
    with WidgetsBindingObserver {
  static const Color _primary = AtlasColors.primary;
  static const Color _blue = AtlasColors.lightBlue;
  static const Color _background = AtlasColors.background;
  static const Color _green = AtlasColors.green;
  static const Color _red = AtlasColors.red;
  static const Color _orange = AtlasColors.amber;
  static const Color _text = AtlasColors.text;
  static const Color _muted = AtlasColors.muted;
  final FirebaseFirestore _firestore = FirebaseFirestore.instance;
  final FirebaseAuth _auth = FirebaseAuth.instance;
  final GlobalKey<ScaffoldState> _scaffoldKey = GlobalKey<ScaffoldState>();
  _CheckState _state = _CheckState.loading;
  bool _busy = false;
  String? _reservationRequestId;
  String? _reservationStudentId;
  Map<String, dynamic>? _reservation;
  AtlasAttempt? _locationAttempt;
  bool _returningFromSettings = false;
  LatLng? _currentMapPosition;
  LatLng? _eventMapPosition;
  bool _navigating = false;
  bool _loggingOut = false;
  Timer? _systemUiTimer;
  String _eventName = '';
  String _locationName = '';
  String _message = 'Loading event location…';
  double? _radius;
  double? _distance;
  double? _northNeeded;
  double? _eastNeeded;
  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    unawaited(_showSystemBars());
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) {
        unawaited(_checkLocation());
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

  void _scheduleNavigationBarHide() {
    _systemUiTimer?.cancel();
    _systemUiTimer = Timer(const Duration(milliseconds: 900), () {
      if (mounted) {
        unawaited(_showSystemBars());
      }
    });
  }

  @override
  void didChangeMetrics() {
    super.didChangeMetrics();
    _scheduleNavigationBarHide();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    super.didChangeAppLifecycleState(state);
    if (state == AppLifecycleState.resumed) {
      unawaited(_showSystemBars());
      if (_returningFromSettings) {
        _returningFromSettings = false;
        unawaited(_checkLocation());
      }
    } else if (state == AppLifecycleState.paused ||
        state == AppLifecycleState.hidden) {
      _locationAttempt?.cancel();
    }
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    _systemUiTimer?.cancel();
    if (!_navigating) {
      _locationAttempt?.cancel();
      final uid = _auth.currentUser?.uid;
      final studentId =
          _reservation?['studentId'] as String? ?? _reservationStudentId;
      final requestId = _reservationRequestId;
      if (uid != null && studentId != null && requestId != null) {
        unawaited(
          AtlasAttendanceReservation.cancel(
            db: _firestore,
            uid: uid,
            studentId: studentId,
            eventId: widget.eventId,
            action: widget.attendanceAction,
            requestId: requestId,
          ),
        );
      }
    }
    super.dispose();
  }

  /// Debug-only, read-only evidence after a denied request. Firestore does
  /// not disclose the particular rule condition that rejected the operation.
  Future<void> _logLocationPermissionDiagnostics({
    required int diagnosticId,
    required String? profilePath,
    required String? attemptUid,
    required String failedStep,
    required String? attemptedStudentId,
    required String? requestId,
    required DateTime? capturedAt,
  }) async {
    if (!kDebugMode) {
      return;
    }
    final user = _auth.currentUser;
    if (user == null || user.uid != attemptUid) {
      debugPrint(
        '[ATLAS LOCATION $diagnosticId] DIAG accountChangedOrSignedOut=true',
      );
      return;
    }
    final reads = <String, Map<String, dynamic>?>{};
    final failedReads = <String>{};
    Future<Map<String, dynamic>?> inspect(
      String path,
      List<String> fields,
    ) async {
      try {
        final snapshot = await _firestore
            .doc(path)
            .get(const GetOptions(source: Source.server))
            .timeout(const Duration(seconds: 5));
        final data = snapshot.data();
        reads[path] = data;
        final selected = {for (final field in fields) field: data?[field]};
        debugPrint(
          '[ATLAS LOCATION $diagnosticId] DIAG path=$path '
          'exists=${snapshot.exists} fields=$selected',
        );
        return data;
      } catch (error) {
        failedReads.add(path);
        debugPrint(
          '[ATLAS LOCATION $diagnosticId] DIAG path=$path '
          'readFailed=$error',
        );
        return null;
      }
    }

    debugPrint(
      '[ATLAS LOCATION $diagnosticId] DIAG authUid=${user.uid} '
      'phoneUtc=${DateTime.now().toUtc().toIso8601String()} '
      'emailVerified=${user.emailVerified}',
    );
    final initial = await Future.wait([
      inspect('users/${user.uid}', ['studentRecordId', 'role', 'isActive']),
      inspect('events/${widget.eventId}', [
        'status',
        'attendancePhase',
        'eventStartedAt',
        'signInCutoff',
        'outStart',
        'signOutStart',
        'eventClosedAt',
        'endTime',
        'noSignOut',
      ]),
      inspect('atlas_maintenance_status/state', [
        'active',
        'scope',
        'operation',
      ]),
      inspect('excuseLetters/${widget.eventId}_${user.uid}', ['status']),
    ]);
    final serverAccount = initial[0];
    final serverRecordId =
        serverAccount?['studentRecordId']?.toString() ?? user.uid;
    final serverPath = serverAccount == null
        ? null
        : 'students/$serverRecordId';
    debugPrint(
      '[ATLAS LOCATION $diagnosticId] DIAG '
      'usedProfilePath=$profilePath serverProfilePath=$serverPath '
      'mappingMismatch=${profilePath != null && serverPath != null ? profilePath != serverPath : 'unknown'}',
    );
    final paths = <String>{?serverPath, ?profilePath};
    final profiles = await Future.wait(
      paths.map(
        (path) => inspect(path, [
          'studentId',
          'uid',
          'accountStatus',
          'isActive',
          'registrationStatus',
        ]),
      ),
    );
    final studentIds = <String>{
      ?attemptedStudentId,
      for (final profile in profiles)
        if (profile?['studentId'] is String)
          (profile?['studentId'] as String).trim().toUpperCase(),
    }.where((sid) => sid.isNotEmpty && !sid.contains('/'));
    await Future.wait(
      studentIds.expand(
        (sid) => [
          inspect('student_ids/$sid', ['uid', 'studentRecordId', 'trashed']),
          inspect(
            'attendanceSubmissions/${widget.eventId}__${sid}__${widget.attendanceAction}',
            [
              'uid',
              'studentId',
              'state',
              'requestId',
              'createdAt',
              'capturedAt',
              'onlineAttempt',
            ],
          ),
        ],
      ),
    );
    void check(String name, bool? passed, String detail) {
      final result = passed == null
          ? 'UNKNOWN'
          : passed
          ? 'PASS'
          : 'FAIL';
      debugPrint('[ATLAS LOCATION $diagnosticId] CHECK $name=$result $detail');
    }

    bool? known(String path, bool value) =>
        failedReads.contains(path) || !reads.containsKey(path) ? null : value;
    debugPrint(
      '[ATLAS LOCATION $diagnosticId] SUMMARY failedStep=$failedStep '
      'requestId=$requestId attemptedStudentId=$attemptedStudentId '
      'phoneCapturedAt=${capturedAt?.toIso8601String()}',
    );
    final userPath = 'users/${user.uid}';
    check(
      'student-account',
      known(
        userPath,
        serverAccount?['role'] == 'student' &&
            serverAccount?['isActive'] == true,
      ),
      'Requires users role=student and isActive=true.',
    );
    check(
      'cached-profile-mapping',
      profilePath == null || serverPath == null
          ? null
          : profilePath == serverPath,
      'used=$profilePath server=$serverPath',
    );
    final profile = serverPath == null ? null : reads[serverPath];
    check(
      'active-profile',
      serverPath == null
          ? null
          : known(
              serverPath,
              profile != null &&
                  const [
                    'active',
                    'Active',
                  ].contains(profile['accountStatus']) &&
                  profile['isActive'] != false,
            ),
      'Requires an active student profile; missing isActive defaults to allowed.',
    );
    final sid = attemptedStudentId;
    if (sid != null && sid.isNotEmpty && !sid.contains('/')) {
      final mappingPath = 'student_ids/$sid';
      final mapping = reads[mappingPath];
      check(
        'student-id-owner',
        known(mappingPath, mapping?['uid'] == user.uid),
        'Mapping UID must match signed-in UID.',
      );
      check(
        'profile-student-id',
        serverPath == null
            ? null
            : known(serverPath, profile?['studentId'] == sid),
        'Profile Student ID must match request.',
      );
      final markerPath =
          'attendanceSubmissions/${widget.eventId}__${sid}__${widget.attendanceAction}';
      final marker = reads[markerPath];
      final state = marker?['state'];
      check(
        'reservation-owner',
        known(markerPath, marker == null || marker['uid'] == user.uid),
        'state=$state storedRequestId=${marker?['requestId']} requestedRequestId=$requestId',
      );
      check(
        'reservation-replaceable',
        known(markerPath, true) == null
            ? null
            : marker == null || state != 'pending'
            ? true
            : null,
        state == 'pending'
            ? 'Pending marker: expiry requires server-time validation.'
            : 'A missing or non-pending marker can start a new request if all other rules pass.',
      );
    }
    final excusePath = 'excuseLetters/${widget.eventId}_${user.uid}';
    final excuse = reads[excusePath];
    check(
      'excuse-letter',
      known(excusePath, excuse == null || excuse['status'] == 'rejected'),
      'status=${excuse?['status']}; missing or rejected is allowed.',
    );
    const maintenancePath = 'atlas_maintenance_status/state';
    final maintenance = reads[maintenancePath];
    check(
      'maintenance-writable',
      known(
        maintenancePath,
        maintenance == null ||
            maintenance['active'] != true ||
            maintenance['scope'] == 'logs',
      ),
      failedReads.contains(maintenancePath)
          ? 'Published maintenance status could not be read. Check deployed rules or connectivity.'
          : 'active=${maintenance?['active']} scope=${maintenance?['scope']}',
    );
    final eventPath = 'events/${widget.eventId}';
    final event = reads[eventPath];
    final action = widget.attendanceAction;
    check(
      'new-online-attempt-window',
      known(
        eventPath,
        event?['status'] == 'ongoing' &&
            event?['attendancePhase'] ==
                (action == 'signIn' ? 'signInOpen' : 'signOutOpen') &&
            (action == 'signIn' ||
                action == 'signOut' && event?['noSignOut'] != true),
      ),
      'status=${event?['status']} phase=${event?['attendancePhase']} action=$action',
    );
    final opening = action == 'signIn'
        ? (event?['eventStartedAt'])
        : (event?['outStart'] ?? event?['signOutStart']);
    final closing = action == 'signIn'
        ? (event?['signInCutoff'])
        : (event?['eventClosedAt'] ?? event?['endTime']);
    check(
      'phone-time-in-event-window',
      capturedAt == null
          ? null
          : known(
              eventPath,
              opening is Timestamp &&
                  !capturedAt.isBefore(opening.toDate()) &&
                  (closing == null ||
                      closing is Timestamp &&
                          !capturedAt.isAfter(closing.toDate())),
            ),
      'Informational phone-time check only; online admission uses server time. opening=$opening closing=$closing',
    );
    check(
      'request-id',
      requestId == null
          ? null
          : requestId.length >= 16 && requestId.length <= 250,
      'Rules require 16 to 250 characters.',
    );
    check(
      'server-admission-time',
      null,
      'Online reservations now send server timestamps for capturedAt and createdAt. '
          'The rejected write server time is not exposed by Firestore.',
    );
    debugPrint(
      '[ATLAS LOCATION $diagnosticId] SUMMARY END '
      'These are follow-up server reads, not one atomic snapshot of the rejected transaction. '
      'PASS does not prove the deployed rule passed at rejection time.',
    );
  }

  Future<void> _checkLocation() async {
    return AtlasOperation.run(() async {
      final atlasAttempt = AtlasOperation.current;

      if (_busy || _navigating) {
        return;
      }
      final diagnosticId = DateTime.now().microsecondsSinceEpoch;
      var diagnosticStep = 'starting';
      String? diagnosticProfilePath;
      final diagnosticAuthUid = _auth.currentUser?.uid;
      String? diagnosticStudentId;
      String? diagnosticRequestId;
      DateTime? diagnosticCapturedAt;
      void diagnostic(String step, [String details = '']) {
        diagnosticStep = step;
        if (kDebugMode) {
          debugPrint(
            '[ATLAS LOCATION $diagnosticId] $step '
            'event=${widget.eventId} action=${widget.attendanceAction} $details',
          );
        }
      }

      diagnostic('starting', 'signedIn=${_auth.currentUser != null}');
      _busy = true;
      _locationAttempt = atlasAttempt;
      _changeState(
        _CheckState.loading,
        'Loading event location…',
        clearMeasurements: true,
      );
      try {
        final physicalDevice = await _isSupportedPhysicalDevice();
        atlasAttempt?.check();
        if (!physicalDevice) {
          _changeState(
            _CheckState.spoofed,
            'Attendance verification cannot be completed on an '
            'emulator or virtual device. Use a physical Android phone.',
          );
          return;
        }
        diagnostic('event-read');
        final eventSnapshot = await AtlasOperation.wait(
          _firestore
              .collection('events')
              .doc(widget.eventId)
              .get(const GetOptions(source: Source.server)),
          atlasAttempt,
        );
        atlasAttempt?.check();
        if (!eventSnapshot.exists) {
          _changeState(
            _CheckState.unavailable,
            'The selected event could not be found.',
          );
          return;
        }
        final event = eventSnapshot.data() ?? <String, dynamic>{};
        diagnostic(
          'event-read-ok',
          'status=${event['status']} phase=${event['attendancePhase']}',
        );
        var eventLatitude = _number(event['latitude']);
        var eventLongitude = _number(event['longitude']);
        var eventRadius = _number(event['radiusMeters']);
        _eventName = _readText(event['eventName'], 'Event');
        _locationName = _readText(event['locationName'], 'Event location');
        if (eventLatitude == null ||
            eventLongitude == null ||
            eventRadius == null ||
            !eventLatitude.isFinite ||
            !eventLongitude.isFinite ||
            !eventRadius.isFinite ||
            eventLatitude < -90 ||
            eventLatitude > 90 ||
            eventLongitude < -180 ||
            eventLongitude > 180 ||
            eventRadius <= 0) {
          _changeState(
            _CheckState.unavailable,
            'This event does not contain a valid location and radius.',
          );
          return;
        }
        _radius = eventRadius;
        _eventMapPosition = LatLng(eventLatitude, eventLongitude);
        if (!_phaseAllowsAction(event)) {
          final action = widget.attendanceAction == 'signOut'
              ? 'sign-out'
              : 'sign-in';
          _changeState(
            _CheckState.unavailable,
            'Student $action is not currently open for this event.',
          );
          return;
        }
        diagnostic('location-readiness');
        final servicesEnabled = await Geolocator.isLocationServiceEnabled();
        atlasAttempt?.check();
        if (!servicesEnabled) {
          _changeState(
            _CheckState.disabled,
            'Location Services are turned off. Turn them on and '
            'check your location again.',
          );
          return;
        }
        var permission = await Geolocator.checkPermission();
        atlasAttempt?.check();
        if (permission == LocationPermission.denied) {
          permission = await Geolocator.requestPermission();
          atlasAttempt?.check();
        }
        if (permission == LocationPermission.denied) {
          _changeState(
            _CheckState.denied,
            'Location permission is required. Tap ALLOW LOCATION to request it again.',
          );
          return;
        }
        if (permission == LocationPermission.deniedForever) {
          _changeState(
            _CheckState.deniedForever,
            'Location permission has been permanently denied. '
            'Enable it from the ATLAS application settings.',
          );
          return;
        }
        if (await Geolocator.getLocationAccuracy() ==
            LocationAccuracyStatus.reduced) {
          _changeState(
            _CheckState.deniedForever,
            'Enable precise location for ATLAS in Android settings, then retry.',
          );
          return;
        }
        // Reserve before GPS/camera work. Closure cannot admit a new attempt.
        final user = _auth.currentUser;
        if (user == null) {
          throw StateError('Sign in again.');
        }
        diagnostic('resolve-student-record');
        final profileRef = await AtlasStudentRecords.reference(
          _firestore,
          user.uid,
        );
        diagnosticProfilePath = profileRef.path;
        diagnostic('student-profile-read', 'path=${profileRef.path}');
        final profile = await profileRef.get(
          const GetOptions(source: Source.server),
        );
        final studentId = '${profile.data()?['studentId'] ?? ''}'
            .trim()
            .toUpperCase();
        diagnosticStudentId = studentId;
        diagnostic(
          'student-profile-read-ok',
          'exists=${profile.exists} studentId=$studentId '
              'profileUid=${profile.data()?['uid']} authUid=${user.uid} '
              'accountStatus=${profile.data()?['accountStatus']}',
        );
        if (studentId.isEmpty) {
          throw StateError('Your student profile was not found.');
        }
        _reservationStudentId = studentId;
        diagnostic('read-local-pending-request');
        var saved = await AtlasAttendanceSubmission.pendingForOnlineRetry(
          user.uid,
          widget.eventId,
          widget.attendanceAction,
        );
        atlasAttempt?.check();
        if (saved?['rejected'] == true) {
          await AtlasAttendanceSubmission.discardRejected(
            user.uid,
            widget.eventId,
            widget.attendanceAction,
          );
          atlasAttempt?.check();
          saved = null;
        }
        final savedRequestId = saved?['requestId'] as String?;
        final oldRequestId = _reservationRequestId;
        if (oldRequestId == null ||
            !AtlasAttendanceReservation.live(
              _reservation,
              oldRequestId,
              user.uid,
              DateTime.now(),
            )) {
          _reservationRequestId =
              savedRequestId ??
              await AtlasAttendanceReservation.recoverOnlineRequestId(
                db: _firestore,
                uid: user.uid,
                studentId: studentId,
                eventId: widget.eventId,
                action: widget.attendanceAction,
              ) ??
              _firestore.collection('attendanceSubmissions').doc().id;
          atlasAttempt?.check();
        }
        diagnosticRequestId = _reservationRequestId;
        diagnosticCapturedAt = DateTime.now().toUtc();
        diagnostic(
          'reservation-transaction',
          'path=attendanceSubmissions/${widget.eventId}__${studentId}__${widget.attendanceAction} '
              'requestId=$_reservationRequestId phoneCapturedAt=${diagnosticCapturedAt.toIso8601String()} admissionTimestamp=server',
        );
        await AtlasAttendanceReservation.begin(
          db: _firestore,
          uid: user.uid,
          studentId: studentId,
          eventId: widget.eventId,
          action: widget.attendanceAction,
          requestId: _reservationRequestId!,
          capturedAt: diagnosticCapturedAt,
          onlineAttempt: true,
        );
        diagnostic('reservation-read');
        _reservation = (await AtlasAttendanceReservation.reference(
          _firestore,
          widget.eventId,
          studentId,
          widget.attendanceAction,
        ).get(const GetOptions(source: Source.server))).data();
        atlasAttempt?.check();
        diagnostic('gps-start');
        _changeState(
          _CheckState.checking,
          'Getting your current location. Please stand still…',
        );
        double currentLatitude = eventLatitude;
        double currentLongitude = eventLongitude;
        double currentRadius = eventRadius;
        Position? verifiedPosition;
        Position? lastPosition;
        double? verifiedDistance;
        String lastIssue = 'Your location could not be confirmed.';
        for (var check = 1; check <= 3; check++) {
          atlasAttempt?.check();
          _changeState(
            _CheckState.checking,
            'Checking location ($check of 3)…',
          );
          Position position;
          try {
            position = await AtlasGpsAcquisition.acquire(
              attempt: atlasAttempt,
              useFallbackProvider: check == 3,
              onProgress: (m) => _changeState(
                _CheckState.checking,
                'Checking location ($check of 3)… $m',
              ),
            );
          } on AtlasGpsException catch (e) {
            if (e.mocked) rethrow;
            lastIssue = e.message;
            continue;
          } on AtlasCancelled {
            rethrow;
          } on PermissionDeniedException {
            rethrow;
          } on LocationServiceDisabledException {
            rethrow;
          } catch (_) {
            lastIssue = 'No usable GPS reading arrived.';
            continue;
          }
          atlasAttempt?.check();
          lastPosition = position;
          _distance = null;
          _changeState(_CheckState.checking, 'Checking event location…');
          diagnostic('event-recheck', 'gpsAttempt=$check');
          final latest = await AtlasOperation.wait(
            _firestore
                .collection('events')
                .doc(widget.eventId)
                .get(const GetOptions(source: Source.server)),
            atlasAttempt,
          );
          atlasAttempt?.check();
          final latestEvent = latest.data();
          if (latestEvent == null || !_phaseAllowsAction(latestEvent)) {
            _changeState(
              _CheckState.unavailable,
              'The event changed or attendance is no longer open. Return to Events and check again.',
            );
            return;
          }
          eventLatitude = _number(latestEvent['latitude']);
          eventLongitude = _number(latestEvent['longitude']);
          eventRadius = _number(latestEvent['radiusMeters']);
          if (eventLatitude == null ||
              eventLongitude == null ||
              eventRadius == null ||
              !eventLatitude.isFinite ||
              !eventLongitude.isFinite ||
              !eventRadius.isFinite ||
              eventLatitude.abs() > 90 ||
              eventLongitude.abs() > 180 ||
              eventRadius <= 0) {
            _changeState(
              _CheckState.unavailable,
              'The event location needs administrator review.',
            );
            return;
          }
          _eventName = _readText(latestEvent['eventName'], 'Event');
          _locationName = _readText(
            latestEvent['locationName'],
            'Event location',
          );
          _radius = eventRadius;
          _eventMapPosition = LatLng(eventLatitude, eventLongitude);
          currentLatitude = eventLatitude;
          currentLongitude = eventLongitude;
          currentRadius = eventRadius;
          final gpsError = AtlasGpsPolicy.rejection(
            latitude: position.latitude,
            longitude: position.longitude,
            accuracy: position.accuracy,
            timestamp: position.timestamp,
            mocked: position.isMocked,
          );
          if (gpsError != null) {
            lastIssue = gpsError;
            continue;
          }
          final distance = Geolocator.distanceBetween(
            position.latitude,
            position.longitude,
            eventLatitude,
            eventLongitude,
          );
          if (!distance.isFinite || distance < 0) {
            lastIssue = 'Could not calculate your distance.';
            continue;
          }
          _distance = distance;
          _currentMapPosition = LatLng(position.latitude, position.longitude);
          if (distance <= eventRadius) {
            verifiedPosition = position;
            verifiedDistance = distance;
            break;
          }
          lastIssue = 'Move inside the event area and retry.';
        }
        if (verifiedPosition == null || verifiedDistance == null) {
          final last = lastPosition;
          final distance = _distance;
          if (last != null && distance != null && distance > currentRadius) {
            _calculateMovement(
              currentLatitude: last.latitude,
              currentLongitude: last.longitude,
              targetLatitude: currentLatitude,
              targetLongitude: currentLongitude,
              distance: distance,
              radius: currentRadius,
            );
            _changeState(_CheckState.outside, lastIssue);
          } else {
            _changeState(_CheckState.failure, lastIssue);
          }
          return;
        }
        final distance = verifiedDistance;
        if (distance <= currentRadius) {
          if (!mounted || _navigating) {
            return;
          }
          setState(() {
            _navigating = true;
          });
          // Give Flutter one frame to display the secure-transition overlay.
          await Future<void>.delayed(const Duration(milliseconds: 120));
          atlasAttempt?.check();
          if (!mounted) {
            return;
          }
          try {
            // GPS work is finished. Disposing this route must not cancel the
            // newly opened facial page through the parent operation context.
            _locationAttempt = null;
            await Navigator.of(context).pushReplacement<void, void>(
              MaterialPageRoute<void>(
                builder: (_) => FacialRecognitionPage(
                  eventId: widget.eventId,
                  attendanceAction: widget.attendanceAction,
                  reservationRequestId: _reservationRequestId,
                  reservationStudentId: _reservation?['studentId'] as String?,
                ),
              ),
            );
            atlasAttempt?.check();
          } catch (error, stackTrace) {
            if (mounted) {
              setState(() {
                _navigating = false;
              });
            }
            debugPrint('Opening facial verification failed: $error');
            debugPrintStack(stackTrace: stackTrace);
            _changeState(
              _CheckState.failure,
              'Your location was verified, but facial verification '
              'could not be opened. Please try again.',
            );
          }
          return;
        }
      } on AtlasCancelled {
        _navigating = false;
        _changeState(
          _CheckState.failure,
          'Location check cancelled. Tap Recheck location when you are ready.',
        );
      } on AtlasGpsException catch (error) {
        _changeState(
          error.mocked ? _CheckState.spoofed : _CheckState.failure,
          error.message,
        );
      } on TimeoutException {
        _changeState(
          _CheckState.failure,
          'ATLAS could not receive a location reading in time. '
          'Move outdoors, turn Location Services off and on, '
          'then try again.',
        );
      } on FirebaseException catch (error, stackTrace) {
        if (kDebugMode) {
          debugPrint(
            '[ATLAS LOCATION $diagnosticId] FAILED step=$diagnosticStep '
            'plugin=${error.plugin} code=${error.code} message=${error.message}',
          );
          debugPrintStack(stackTrace: stackTrace);
          if (error.code == 'permission-denied') {
            unawaited(
              _logLocationPermissionDiagnostics(
                diagnosticId: diagnosticId,
                profilePath: diagnosticProfilePath,
                attemptUid: diagnosticAuthUid,
                failedStep: diagnosticStep,
                attemptedStudentId: diagnosticStudentId,
                requestId: diagnosticRequestId,
                capturedAt: diagnosticCapturedAt,
              ),
            );
          }
        }
        final message = switch (error.code) {
          'permission-denied' =>
            'ATLAS does not have permission to read this event. '
                'Check the deployed Firestore rules.',
          'unavailable' =>
            'The event service is temporarily unavailable. '
                'Check your internet connection and try again.',
          _ =>
            'The event location could not be loaded. '
                'Please try again.',
        };
        _changeState(_CheckState.failure, message);
      } on LocationServiceDisabledException {
        _changeState(
          _CheckState.disabled,
          'Location Services were turned off. Turn them on and '
          'check your location again.',
        );
      } on PermissionDeniedException {
        _changeState(
          _CheckState.denied,
          'ATLAS does not have permission to access your location.',
        );
      } on StateError catch (error) {
        if (kDebugMode) {
          debugPrint(
            '[ATLAS LOCATION $diagnosticId] FAILED step=$diagnosticStep '
            'code=state-error message=${error.message}',
          );
        }
        _changeState(_CheckState.unavailable, error.message.toString());
      } catch (error, stackTrace) {
        debugPrint('Location verification failed: $error');
        debugPrintStack(stackTrace: stackTrace);
        _changeState(
          _CheckState.failure,
          'Location verification failed. Check your GPS and '
          'internet connection, then try again.',
        );
      } finally {
        if (identical(_locationAttempt, atlasAttempt)) {
          _locationAttempt = null;
        }
        _busy = false;
        if (mounted) {
          setState(() {});
        }
      }
    });
  }

  bool _phaseAllowsAction(Map<String, dynamic> event) {
    final status = _readText(event['status']).toLowerCase();
    final phase = _readText(event['attendancePhase']);
    final requestId = _reservationRequestId;
    final uid = _auth.currentUser?.uid;
    if (requestId != null &&
        uid != null &&
        const {'ongoing', 'closed'}.contains(status) &&
        (widget.attendanceAction != 'signOut' || event['noSignOut'] != true) &&
        AtlasAttendanceReservation.live(
          _reservation,
          requestId,
          uid,
          DateTime.now(),
        )) {
      return true;
    }
    if (status != 'ongoing') {
      return false;
    }
    if (widget.attendanceAction == 'signOut') {
      return phase == 'signOutOpen';
    }
    return phase == 'signInOpen';
  }

  Future<bool> _isSupportedPhysicalDevice() async {
    final atlasAttempt = AtlasOperation.current;

    if (!Platform.isAndroid) {
      return true;
    }
    final androidInformation = await DeviceInfoPlugin().androidInfo;
    atlasAttempt?.check();
    return androidInformation.isPhysicalDevice;
  }

  void _calculateMovement({
    required double currentLatitude,
    required double currentLongitude,
    required double targetLatitude,
    required double targetLongitude,
    required double distance,
    required double radius,
  }) {
    const metersPerDegree = 111320.0;
    final north = (targetLatitude - currentLatitude) * metersPerDegree;
    final averageLatitude =
        ((targetLatitude + currentLatitude) / 2) * math.pi / 180;
    final east =
        (targetLongitude - currentLongitude) *
        metersPerDegree *
        math.cos(averageLatitude);
    /*
     * Add a 10-meter margin so the instruction leads the student
     * slightly inside the event area instead of exactly to its edge.
     */
    final neededDistance = math.max(0.0, distance - radius + 10);
    final scale = distance <= 0 ? 0.0 : neededDistance / distance;
    _northNeeded = north * scale;
    _eastNeeded = east * scale;
  }

  void _changeState(
    _CheckState state,
    String message, {
    bool clearMeasurements = false,
  }) {
    if (!mounted) {
      return;
    }
    setState(() {
      _state = state;
      _message = message;
      if (clearMeasurements) {
        _distance = null;
        _northNeeded = null;
        _eastNeeded = null;
      }
    });
  }

  Future<void> _cancelLocation() async {
    if (_navigating) {
      return;
    }
    _locationAttempt?.cancel();
    _changeState(
      _CheckState.failure,
      'Location check cancelled. Tap Recheck location when you are ready.',
    );
  }

  Future<void> _recheckLocation() async {
    return AtlasOperation.run(() async {
      final atlasAttempt = AtlasOperation.current;

      if (_busy || _navigating) {
        return;
      }
      await _showSystemBars();
      atlasAttempt?.check();
      await _checkLocation();
      atlasAttempt?.check();
    });
  }

  Future<void> _openSettings() async {
    return AtlasOperation.run(() async {
      final atlasAttempt = AtlasOperation.current;

      _returningFromSettings = true;
      final opened = _state == _CheckState.disabled
          ? await Geolocator.openLocationSettings()
          : await Geolocator.openAppSettings();
      atlasAttempt?.check();
      if (!opened && mounted) {
        _returningFromSettings = false;
        _changeState(
          _CheckState.failure,
          'The device settings could not be opened. Open Settings '
          'manually and enable location access for ATLAS.',
        );
      }
    });
  }

  Future<void> _goBack() async {
    return AtlasOperation.run(() async {
      if (_navigating) {
        return;
      }
      if (_scaffoldKey.currentState?.isEndDrawerOpen ?? false) {
        Navigator.of(context).pop();
        return;
      }
      if (Navigator.of(context).canPop()) {
        Navigator.of(context).pop();
      } else {
        Navigator.of(context).pushReplacementNamed('/student-dashboard');
      }
    });
  }

  void _goToDashboard() {
    if (_navigating) {
      return;
    }
    if (_scaffoldKey.currentState?.isEndDrawerOpen ?? false) {
      Navigator.of(context).pop();
    }
    Navigator.of(context)
        .pushNamedAndRemoveUntil('/student-dashboard', (route) => false);
  }

  void _openStudentRoute(String route) {
    if (_busy || _navigating || _loggingOut) {
      return;
    }
    if (_scaffoldKey.currentState?.isEndDrawerOpen ?? false) {
      Navigator.of(context).pop();
    }
    Navigator.of(context).pushReplacementNamed(route);
  }

  Future<void> _confirmLogout() async {
    return AtlasOperation.run(() async {
      final atlasAttempt = AtlasOperation.current;

      if (_loggingOut || _navigating) {
        return;
      }
      if (_scaffoldKey.currentState?.isEndDrawerOpen ?? false) {
        Navigator.of(context).pop();
      }
      final shouldLogout = await showDialog<bool>(
        context: context,
        barrierDismissible: false,
        builder: (dialogContext) {
          return AtlasAlertDialog(
            backgroundColor: Colors.white,
            surfaceTintColor: Colors.transparent,
            shape: RoundedRectangleBorder(
              borderRadius: BorderRadius.circular(20),
            ),
            icon: Container(
              width: 56,
              height: 56,
              alignment: Alignment.center,
              decoration: BoxDecoration(
                color: AtlasColors.redFill,
                borderRadius: BorderRadius.circular(16),
              ),
              child: const AtlasIcon(
                AtlasIcons.logout_rounded,
                color: _red,
                size: 28,
              ),
            ),
            title: Text(
              'Log out?',
              textAlign: TextAlign.center,
              style: AtlasText.outfit(
                color: _primary,
                fontSize: 22,
                fontWeight: FontWeight.w700,
              ),
            ),
            content: Text(
              'Are you sure you want to log out of your '
              'student account?',
              textAlign: TextAlign.center,
              style: AtlasText.poppins(
                color: _muted,
                fontSize: 13,
                height: 1.5,
              ),
            ),
            actionsPadding: const EdgeInsets.fromLTRB(18, 0, 18, 18),
            actions: [
              Row(
                children: [
                  Expanded(
                    child: TextButton(
                      onPressed: () {
                        Navigator.pop(dialogContext, false);
                      },
                      style: TextButton.styleFrom(
                        foregroundColor: _primary,
                        backgroundColor: AtlasColors.greyFill,
                        minimumSize: const Size.fromHeight(44),
                        shape: RoundedRectangleBorder(
                          borderRadius: BorderRadius.circular(12),
                        ),
                      ),
                      child: Text(
                        'CANCEL',
                        style: AtlasText.outfit(
                          fontSize: 12,
                          fontWeight: FontWeight.w700,
                        ),
                      ),
                    ),
                  ),
                  const SizedBox(width: 10),
                  Expanded(
                    child: AtlasActionShell(
                      child: FilledButton(
                        onPressed: () {
                          Navigator.pop(dialogContext, true);
                        },
                        style: FilledButton.styleFrom(
                          backgroundColor: _red,
                          foregroundColor: Colors.white,
                          minimumSize: const Size.fromHeight(44),
                          shape: RoundedRectangleBorder(
                            borderRadius: BorderRadius.circular(12),
                          ),
                        ),
                        child: Text(
                          'LOG OUT',
                          style: AtlasText.outfit(
                            fontSize: 12,
                            fontWeight: FontWeight.w700,
                          ),
                        ),
                      ),
                    ),
                  ),
                ],
              ),
            ],
          );
        },
      );
      atlasAttempt?.check();
      if (shouldLogout != true || !mounted) {
        await _showSystemBars();
        atlasAttempt?.check();
        return;
      }
      setState(() {
        _loggingOut = true;
      });
      try {
        /*
       * Remove the locally cached facial embedding before ending
       * the Firebase session.
       */
        await StudentFaceEmbeddingStore.instance.clearCurrentStudent();
        atlasAttempt?.check();
        await _auth.signOut();
        atlasAttempt?.check();
        if (!mounted) {
          return;
        }
        Navigator.of(context)
            .pushNamedAndRemoveUntil('/login', (route) => false);
      } catch (error, stackTrace) {
        debugPrint('Logout failed: $error');
        debugPrintStack(stackTrace: stackTrace);
        if (!mounted) {
          return;
        }
        setState(() {
          _loggingOut = false;
        });
        _showMessage('ATLAS could not log out. Please try again.', error: true);
      }
    });
  }

  void _showMessage(String message, {bool error = false}) {
    if (!mounted) {
      return;
    }
    ScaffoldMessenger.of(context)
      ..hideCurrentSnackBar()
      ..showSnackBar(
        atlasSnackBar(
          behavior: SnackBarBehavior.floating,
          backgroundColor: error ? _red : _primary,
          margin: const EdgeInsets.all(14),
          shape: RoundedRectangleBorder(
            borderRadius: BorderRadius.circular(12),
          ),
          content: Row(
            children: [
              AtlasIcon(
                error
                    ? AtlasIcons.error_outline_rounded
                    : AtlasIcons.check_circle_outline,
                color: Colors.white,
              ),
              const SizedBox(width: 10),
              Expanded(
                child: Text(
                  message,
                  style: AtlasText.poppins(
                    color: Colors.white,
                    fontSize: 11,
                    height: 1.4,
                  ),
                ),
              ),
            ],
          ),
        ),
      );
  }

  double? _number(Object? value) {
    if (value is num) {
      return value.toDouble();
    }
    return double.tryParse(value?.toString() ?? '');
  }

  String _readText(Object? value, [String fallback = '']) {
    final result = value?.toString().trim() ?? '';
    return result.isEmpty ? fallback : result;
  }

  bool get _isChecking {
    return _state == _CheckState.loading || _state == _CheckState.checking;
  }

  Color get _stateColor {
    return switch (_state) {
      _CheckState.success => _green,
      _CheckState.outside => _orange,
      _CheckState.loading => _primary,
      _CheckState.checking => _primary,
      _ => _red,
    };
  }

  IconData get _stateIcon {
    return switch (_state) {
      _CheckState.success => AtlasIcons.location_on_rounded,
      _CheckState.outside => AtlasIcons.wrong_location_rounded,
      _CheckState.disabled => AtlasIcons.location_disabled_rounded,
      _CheckState.denied => AtlasIcons.lock_outline_rounded,
      _CheckState.deniedForever => AtlasIcons.lock_outline_rounded,
      _CheckState.spoofed => AtlasIcons.gpp_bad_rounded,
      _CheckState.unavailable => AtlasIcons.event_busy_rounded,
      _CheckState.failure => AtlasIcons.error_outline_rounded,
      _ => AtlasIcons.my_location_rounded,
    };
  }

  String get _title {
    return switch (_state) {
      _CheckState.loading => 'Preparing Verification',
      _CheckState.checking => 'Checking Your Location',
      _CheckState.success => 'Location Verified',
      _CheckState.outside => 'Location verification failed',
      _CheckState.disabled => 'Location Is Turned Off',
      _CheckState.denied => 'Permission Required',
      _CheckState.deniedForever => 'Enable Permission',
      _CheckState.spoofed => 'Location Rejected',
      _CheckState.unavailable => 'Attendance Unavailable',
      _CheckState.failure => 'Location verification failed',
    };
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
        systemNavigationBarColor: Colors.transparent,
        systemNavigationBarIconBrightness: Brightness.dark,
        systemNavigationBarDividerColor: Colors.transparent,
        systemNavigationBarContrastEnforced: false,
      ),
      child: Scaffold(
        key: _scaffoldKey,
        backgroundColor: _background,
        extendBody: true,
        endDrawer: _buildSideMenu(),
        onEndDrawerChanged: (opened) {
          if (!opened) {
            unawaited(_showSystemBars());
          }
        },
        bottomNavigationBar: StudentNavigationInset(
          child: _buildBottomNavigation(),
        ),
        body: SafeArea(
          top: false,
          bottom: false,
          child: Stack(
            fit: StackFit.expand,
            children: [
              _buildHeader(statusBarHeight),
              Positioned.fill(
                top: statusBarHeight + 98,
                child: SingleChildScrollView(
                  physics: const BouncingScrollPhysics(),
                  padding: const EdgeInsets.fromLTRB(14, 18, 14, 100),
                  child: Center(
                    child: ConstrainedBox(
                      constraints: const BoxConstraints(maxWidth: 560),
                      child: Column(
                        children: [
                          _buildEventCard(),
                          const SizedBox(height: 15),
                          _buildStatusCard(),
                          if (_state == _CheckState.outside) ...[
                            const SizedBox(height: 15),
                            _buildMapCard(),
                            const SizedBox(height: 15),
                            _buildMovementCard(),
                          ],
                          const SizedBox(height: 15),
                          _buildSecurityNotice(),
                          const SizedBox(height: 18),
                          _buildBackButton(),
                        ],
                      ),
                    ),
                  ),
                ),
              ),
              _buildHeaderBranding(statusBarHeight),
              if (_navigating) _buildNavigationOverlay(),
            ],
          ),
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
              CustomPaint(
                painter: _LocationHeaderHoneycombPainter(color: _blue),
              ),
            ],
          ),
        ),
      ),
    );
  }

  Widget _buildHeaderBranding(double statusBarHeight) {
    return Positioned(
      top: statusBarHeight + 20,
      left: 14,
      right: 18,
      child: Row(
        children: [
          IconButton(
            tooltip: 'Back',
            onPressed: _navigating ? null : _goBack,
            style: IconButton.styleFrom(
              foregroundColor: Colors.white,
              disabledForegroundColor: Colors.white54,
              backgroundColor: Colors.white.withValues(alpha: 0.12),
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
                  'Location Check',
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
            onPressed: _navigating
                ? null
                : () {
                    FocusScope.of(context).unfocus();
                    _scaffoldKey.currentState?.openEndDrawer();
                  },
            style: IconButton.styleFrom(
              foregroundColor: Colors.white,
              disabledForegroundColor: Colors.white54,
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
                          fontSize: 17,
                          fontWeight: FontWeight.w700,
                          letterSpacing: 0.6,
                        ),
                      ),
                      const SizedBox(height: 3),
                      Text(
                        'ATLAS student portal',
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
                  onPressed: () {
                    Navigator.of(context).pop();
                  },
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
          const SizedBox(height: 14),
          _buildDrawerItem(
            icon: AtlasIcons.home_outlined,
            title: 'Dashboard',
            subtitle: 'Return to student home',
            onTap: _goToDashboard,
          ),
          _buildDrawerItem(
            icon: AtlasIcons.location_on_outlined,
            title: 'Location check',
            subtitle: 'Verify the event area',
            onTap: () {
              Navigator.of(context).pop();
            },
          ),
          const Spacer(),
          const Padding(
            padding: EdgeInsets.symmetric(horizontal: 18),
            child: Divider(height: 1, color: AtlasColors.border),
          ),
          const SizedBox(height: 10),
          _buildDrawerItem(
            icon: AtlasIcons.logout_rounded,
            title: 'Log out',
            subtitle: 'Return to student login',
            foregroundColor: _red,
            backgroundColor: AtlasColors.redFill,
            onTap: _confirmLogout,
          ),
          const SizedBox(height: 20),
        ],
      ),
    );
  }

  Widget _buildDrawerItem({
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

  Widget _buildEventCard() {
    return Container(
      width: double.infinity,
      padding: const EdgeInsets.all(17),
      decoration: _cardDecoration(),
      child: Row(
        children: [
          Container(
            width: 50,
            height: 50,
            alignment: Alignment.center,
            decoration: BoxDecoration(
              color: AtlasColors.fill(_blue),
              borderRadius: BorderRadius.circular(12),
            ),
            child: const AtlasIcon(
              AtlasIcons.location_on_outlined,
              color: _primary,
              size: 25,
            ),
          ),
          const SizedBox(width: 13),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  _eventName.isEmpty ? 'Loading event…' : _eventName,
                  style: AtlasText.outfit(
                    color: _primary,
                    fontSize: 16,
                    fontWeight: FontWeight.w700,
                  ),
                ),
                const SizedBox(height: 5),
                Row(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    const AtlasIcon(
                      AtlasIcons.place_outlined,
                      color: AtlasColors.blue,
                      size: 16,
                    ),
                    const SizedBox(width: 5),
                    Expanded(
                      child: Text(
                        _locationName.isEmpty
                            ? 'Loading location…'
                            : _locationName,
                        style: AtlasText.poppins(
                          color: _muted,
                          fontSize: 11,
                          height: 1.35,
                        ),
                      ),
                    ),
                  ],
                ),
                if (_radius != null) ...[
                  const SizedBox(height: 5),
                  Row(
                    children: [
                      const AtlasIcon(
                        AtlasIcons.radar_rounded,
                        color: AtlasColors.purple,
                        size: 15,
                      ),
                      const SizedBox(width: 5),
                      Text(
                        'Allowed radius: '
                        '${_meters(_radius!)}',
                        style: AtlasText.poppins(color: _muted, fontSize: 10.5),
                      ),
                    ],
                  ),
                ],
              ],
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildStatusCard() {
    return AnimatedContainer(
      duration: const Duration(milliseconds: 220),
      width: double.infinity,
      padding: const EdgeInsets.all(21),
      decoration: BoxDecoration(
        color: Colors.white,
        borderRadius: BorderRadius.circular(20),
        boxShadow: [AtlasShadows.accent(_stateColor), AtlasShadows.surface],
      ),
      child: Column(
        children: [
          Container(
            width: 74,
            height: 74,
            alignment: Alignment.center,
            decoration: BoxDecoration(
              color: _stateColor.withValues(alpha: 0.11),
              borderRadius: BorderRadius.circular(20),
            ),
            child: _isChecking
                ? SizedBox(
                    width: 31,
                    height: 31,
                    child: CircularProgressIndicator(
                      color: _primary,
                      strokeWidth: 3,
                      backgroundColor: _blue.withValues(alpha: 0.25),
                    ),
                  )
                : AtlasIcon(_stateIcon, color: _stateColor, size: 36),
          ),
          const SizedBox(height: 15),
          Text(
            _title,
            textAlign: TextAlign.center,
            style: AtlasText.outfit(
              color: _stateColor,
              fontSize: 20,
              fontWeight: FontWeight.w700,
            ),
          ),
          const SizedBox(height: 7),
          Text(
            _message,
            textAlign: TextAlign.center,
            style: AtlasText.poppins(color: _text, fontSize: 11.5, height: 1.5),
          ),
          /*
           * The location-quality policy is enforced separately from radius.
           * Reported uncertainty never increases the event's allowed radius.
           */
          if (_isChecking) ...[
            const SizedBox(height: 16),
            const LinearProgressIndicator(
              color: AtlasColors.primary,
              backgroundColor: AtlasColors.lightBlue,
            ),
            const SizedBox(height: 12),
            _buildActionButton(
              label: 'CANCEL LOCATION CHECK',
              icon: AtlasIcons.close_rounded,
              onPressed: _cancelLocation,
            ),
          ],
          if (_distance != null) ...[
            const SizedBox(height: 16),
            _buildMeasurement(
              label: 'DISTANCE FROM EVENT',
              value: _meters(_distance!),
              icon: AtlasIcons.near_me_outlined,
            ),
          ],
          if (_state == _CheckState.disabled ||
              _state == _CheckState.deniedForever) ...[
            const SizedBox(height: 17),
            _buildActionButton(
              label: 'OPEN SETTINGS',
              icon: AtlasIcons.settings_outlined,
              onPressed: _busy ? null : _openSettings,
            ),
          ] else if (!_isChecking && _state != _CheckState.success) ...[
            const SizedBox(height: 17),
            _buildActionButton(
              label: _state == _CheckState.denied
                  ? 'ALLOW LOCATION'
                  : 'RECHECK LOCATION',
              icon: AtlasIcons.my_location_rounded,
              onPressed: _busy ? null : _recheckLocation,
            ),
          ],
        ],
      ),
    );
  }

  Future<void> _openWalkingDirections() async {
    return AtlasOperation.run(() async {
      final atlasAttempt = AtlasOperation.current;

      final current = _currentMapPosition;
      final target = _eventMapPosition;
      if (current == null || target == null) {
        return;
      }
      final uri = Uri.https('www.google.com', '/maps/dir/', {
        'api': '1',
        'origin': '${current.latitude},${current.longitude}',
        'destination': '${target.latitude},${target.longitude}',
        'travelmode': 'walking',
      });
      try {
        final opened = await launchUrl(
          uri,
          mode: LaunchMode.externalApplication,
        );
        atlasAttempt?.check();
        if (!opened && mounted) {
          ScaffoldMessenger.of(context).showSnackBar(
            atlasSnackBar(
              content: Text('Unable to open walking directions. Try again.'),
            ),
          );
        }
      } catch (_) {
        if (mounted) {
          ScaffoldMessenger.of(context).showSnackBar(
            atlasSnackBar(
              content: Text('Unable to open walking directions. Try again.'),
            ),
          );
        }
      }
    });
  }

  Widget _buildMapCard() {
    final current = _currentMapPosition;
    final target = _eventMapPosition;
    final radius = _radius;
    if (current == null || target == null || radius == null) {
      return const SizedBox.shrink();
    }
    final latitudeOffset = radius / 111320;
    final longitudeOffset =
        radius /
        (111320 * math.max(0.01, math.cos(target.latitude * math.pi / 180)));
    final bounds = LatLngBounds.fromPoints([
      current,
      target,
      LatLng(
        math.max(-90, target.latitude - latitudeOffset),
        math.max(-180, target.longitude - longitudeOffset),
      ),
      LatLng(
        math.min(90, target.latitude + latitudeOffset),
        math.min(180, target.longitude + longitudeOffset),
      ),
    ]);
    return Container(
      width: double.infinity,
      padding: const EdgeInsets.all(14),
      decoration: BoxDecoration(
        color: Colors.white,
        borderRadius: BorderRadius.circular(16),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(
            'EVENT LOCATION MAP',
            style: AtlasText.outfit(
              color: _primary,
              fontSize: 14,
              fontWeight: FontWeight.w700,
            ),
          ),
          const SizedBox(height: 10),
          ClipRRect(
            borderRadius: BorderRadius.circular(12),
            child: SizedBox(
              height: 280,
              child: FlutterMap(
                key: ValueKey(
                  '${current.latitude}:${current.longitude}:'
                  '${target.latitude}:${target.longitude}:$radius',
                ),
                options: MapOptions(
                  initialCenter: target,
                  initialCameraFit: CameraFit.bounds(
                    bounds: bounds,
                    padding: const EdgeInsets.all(38),
                    maxZoom: 18,
                  ),
                ),
                children: [
                  TileLayer(
                    urlTemplate:
                        'https://tile.openstreetmap.org/{z}/{x}/{y}.png',
                    userAgentPackageName: 'com.inc.atlas',
                  ),
                  CircleLayer(
                    circles: [
                      CircleMarker(
                        point: target,
                        radius: radius,
                        useRadiusInMeter: true,
                        color: _green.withValues(alpha: 0.13),
                        borderColor: _green,
                        borderStrokeWidth: 2,
                      ),
                    ],
                  ),
                  PolylineLayer(
                    polylines: [
                      Polyline(
                        points: [current, target],
                        color: _primary,
                        strokeWidth: 4,
                      ),
                    ],
                  ),
                  MarkerLayer(
                    markers: [
                      Marker(
                        point: current,
                        width: 36,
                        height: 36,
                        child: const AtlasIcon(
                          AtlasIcons.my_location_rounded,
                          color: AtlasColors.blue,
                          size: 30,
                        ),
                      ),
                      Marker(
                        point: target,
                        width: 40,
                        height: 40,
                        child: const AtlasIcon(
                          AtlasIcons.location_on_rounded,
                          color: _green,
                          size: 38,
                        ),
                      ),
                    ],
                  ),
                  RichAttributionWidget(
                    attributions: [
                      TextSourceAttribution(
                        'OpenStreetMap contributors',
                        onTap: () => launchUrl(
                          Uri.parse('https://www.openstreetmap.org/copyright'),
                        ),
                      ),
                    ],
                  ),
                ],
              ),
            ),
          ),
          const SizedBox(height: 10),
          Text(
            'Blue marker: your last checked location. Green circle: allowed '
            'event area. The line points toward the event center; follow safe '
            'walkways. Recheck your location after moving.',
            style: AtlasText.poppins(fontSize: 12, color: _muted, height: 1.5),
          ),
          const SizedBox(height: 10),
          _buildActionButton(
            label: 'OPEN WALKING DIRECTIONS',
            icon: AtlasIcons.directions_walk_rounded,
            onPressed: _openWalkingDirections,
          ),
        ],
      ),
    );
  }

  Widget _buildMovementCard() {
    return Container(
      width: double.infinity,
      padding: const EdgeInsets.all(18),
      decoration: _cardDecoration(),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Container(
                width: 42,
                height: 42,
                alignment: Alignment.center,
                decoration: BoxDecoration(
                  color: AtlasColors.yellowFill,
                  borderRadius: BorderRadius.circular(12),
                ),
                child: const AtlasIcon(
                  AtlasIcons.directions_walk_rounded,
                  color: _orange,
                  size: 23,
                ),
              ),
              const SizedBox(width: 11),
              Expanded(
                child: Text(
                  'How to enter the event area',
                  style: AtlasText.outfit(
                    color: _primary,
                    fontSize: 15,
                    fontWeight: FontWeight.w700,
                  ),
                ),
              ),
            ],
          ),
          const SizedBox(height: 13),
          Text(
            'Move approximately ${_movementText()}. '
            'This direction leads slightly inside the '
            '${_meters(_radius ?? 0)} event radius.',
            style: AtlasText.poppins(color: _text, fontSize: 11, height: 1.55),
          ),
          const SizedBox(height: 10),
          Container(
            width: double.infinity,
            padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
            decoration: BoxDecoration(
              color: AtlasColors.fill(_blue),
              borderRadius: BorderRadius.circular(12),
            ),
            child: Row(
              children: [
                const AtlasIcon(
                  AtlasIcons.flag_outlined,
                  color: _primary,
                  size: 18,
                ),
                const SizedBox(width: 8),
                Expanded(
                  child: Text(
                    'Destination: '
                    '$_locationName',
                    style: AtlasText.poppins(
                      color: _primary,
                      fontSize: 10.5,
                      fontWeight: FontWeight.w600,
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

  Widget _buildSecurityNotice() {
    return Container(
      width: double.infinity,
      padding: const EdgeInsets.all(14),
      decoration: BoxDecoration(
        color: AtlasColors.blueFill,
        borderRadius: BorderRadius.circular(16),
        boxShadow: [AtlasShadows.accent(_primary)],
      ),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Container(
            width: 38,
            height: 38,
            alignment: Alignment.center,
            decoration: BoxDecoration(
              color: AtlasColors.fill(_blue),
              borderRadius: BorderRadius.circular(12),
            ),
            child: const AtlasIcon(
              AtlasIcons.shield_outlined,
              color: _primary,
              size: 21,
            ),
          ),
          const SizedBox(width: 11),
          Expanded(
            child: Text(
              'ATLAS uses the current device location, rejects '
              'locations reported as mocked, and prevents attendance '
              'verification on virtual devices.',
              style: AtlasText.poppins(color: _text, fontSize: 10, height: 1.5),
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildMeasurement({
    required String label,
    required String value,
    required IconData icon,
  }) {
    return Container(
      width: double.infinity,
      padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 12),
      decoration: BoxDecoration(
        color: AtlasColors.background,
        borderRadius: BorderRadius.circular(12),
      ),
      child: Row(
        mainAxisAlignment: MainAxisAlignment.center,
        children: [
          AtlasIcon(icon, color: AtlasColors.blue, size: 19),
          const SizedBox(width: 9),
          Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(
                label,
                style: AtlasText.outfit(
                  color: AtlasColors.muted,
                  fontSize: 8.5,
                  fontWeight: FontWeight.w700,
                  letterSpacing: 0.25,
                ),
              ),
              const SizedBox(height: 2),
              Text(
                value,
                style: AtlasText.poppins(
                  color: _primary,
                  fontSize: 12,
                  fontWeight: FontWeight.w700,
                ),
              ),
            ],
          ),
        ],
      ),
    );
  }

  Widget _buildActionButton({
    required String label,
    required IconData icon,
    required Future<void> Function()? onPressed,
  }) {
    return SizedBox(
      width: double.infinity,
      height: 48,
      child: AtlasActionShell(
        child: FilledButton.icon(
          onPressed: onPressed,
          style: FilledButton.styleFrom(
            backgroundColor: _primary,
            disabledBackgroundColor: _primary.withValues(alpha: 0.65),
            foregroundColor: Colors.white,
            disabledForegroundColor: Colors.white.withValues(alpha: 0.85),
            elevation: 0,
            shadowColor: _primary.withValues(alpha: 0.20),
            shape: RoundedRectangleBorder(
              borderRadius: BorderRadius.circular(12),
            ),
          ),
          icon: AtlasIcon(icon, size: 19),
          label: Text(
            label,
            style: AtlasText.outfit(
              fontSize: 11.5,
              fontWeight: FontWeight.w700,
              letterSpacing: 0.45,
            ),
          ),
        ),
      ),
    );
  }

  Widget _buildBackButton() {
    return SizedBox(
      width: double.infinity,
      height: 48,
      child: AtlasActionShell(
        child: FilledButton.icon(
          onPressed: _navigating ? null : _goBack,
          style: FilledButton.styleFrom(
            backgroundColor: _primary,
            disabledBackgroundColor: _primary.withValues(alpha: 0.65),
            foregroundColor: Colors.white,
            disabledForegroundColor: Colors.white.withValues(alpha: 0.80),
            elevation: 0,
            shadowColor: _primary.withValues(alpha: 0.22),
            shape: RoundedRectangleBorder(
              borderRadius: BorderRadius.circular(12),
            ),
          ),
          icon: const AtlasIcon(AtlasIcons.arrow_back_rounded, size: 19),
          label: Text(
            'BACK',
            style: AtlasText.outfit(
              fontSize: 11.5,
              fontWeight: FontWeight.w700,
              letterSpacing: 0.45,
            ),
          ),
        ),
      ),
    );
  }

  Widget _buildBottomNavigation() {
    return Container(
      height: 66,
      decoration: BoxDecoration(color: Colors.white),
      child: Row(
        children: [
          _bottomNavigationItem(
            icon: AtlasIcons.home_outlined,
            label: 'Home',
            route: '/student-dashboard',
          ),
          _bottomNavigationItem(
            icon: AtlasIcons.event_outlined,
            label: 'Events',
            route: '/student-events',
          ),
          _bottomNavigationItem(
            icon: AtlasIcons.fact_check_outlined,
            label: 'Attendance',
            route: '/student-attendance',
          ),
          _bottomNavigationItem(
            icon: AtlasIcons.person_outline_rounded,
            label: 'Account',
            route: '/student-account',
          ),
        ],
      ),
    );
  }

  Widget _bottomNavigationItem({
    required IconData icon,
    required String label,
    required String route,
    bool selected = false,
  }) {
    final color = selected ? _primary : AtlasColors.muted;
    return Expanded(
      child: InkWell(
        onTap: _busy || _navigating || _loggingOut
            ? null
            : () => _openStudentRoute(route),
        child: Column(
          mainAxisAlignment: MainAxisAlignment.center,
          children: [
            AtlasIcon(icon, color: color, size: 21),
            const SizedBox(height: 3),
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
    );
  }

  Widget _buildNavigationOverlay() {
    return AtlasDismissibleLayer(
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
    );
  }

  String _movementText() {
    final movements = <String>[];
    final north = _northNeeded ?? 0;
    final east = _eastNeeded ?? 0;
    if (north.abs() >= 1) {
      movements.add(
        '${_meters(north.abs())} '
        '${north >= 0 ? 'north' : 'south'}',
      );
    }
    if (east.abs() >= 1) {
      movements.add(
        '${_meters(east.abs())} '
        '${east >= 0 ? 'east' : 'west'}',
      );
    }
    if (movements.isEmpty) {
      return 'a few meters toward '
          '$_locationName';
    }
    return movements.join(' and ');
  }

  String _meters(double value) {
    if (!value.isFinite || value < 0) {
      return 'Unknown';
    }
    if (value >= 1000) {
      return '${(value / 1000).toStringAsFixed(2)} km';
    }
    return '${value.round()} m';
  }

  BoxDecoration _cardDecoration() {
    return BoxDecoration(
      color: Colors.white,
      borderRadius: BorderRadius.circular(20),
      boxShadow: [AtlasShadows.accent(_primary), AtlasShadows.surface],
    );
  }
}

class _LocationHeaderHoneycombPainter extends CustomPainter {
  const _LocationHeaderHoneycombPainter({required this.color});
  final Color color;
  @override
  void paint(Canvas canvas, Size size) {
    const radius = 17.0;
    final width = math.sqrt(3) * radius;
    final verticalSpacing = radius * 1.5;
    final bounds = Offset.zero & size;
    canvas.saveLayer(bounds, Paint());
    final patternPaint = Paint()
      ..style = PaintingStyle.stroke
      ..strokeWidth = 1
      ..strokeCap = StrokeCap.round
      ..strokeJoin = StrokeJoin.round
      ..color = color.withValues(alpha: 0.20);
    var row = 0;
    for (double y = -radius; y <= size.height + radius; y += verticalSpacing) {
      final horizontalOffset = row.isOdd ? width / 2 : 0.0;
      for (double x = -width; x <= size.width + width; x += width) {
        canvas.drawPath(
          _createHexagon(Offset(x + horizontalOffset, y), radius),
          patternPaint,
        );
      }
      row++;
    }
    /*
     * Match the student dashboard pattern:
     * visible on the right and faded toward the left.
     */
    final horizontalFade = Paint()
      ..blendMode = BlendMode.dstIn
      ..shader = const LinearGradient(
        begin: Alignment.centerRight,
        end: Alignment.centerLeft,
        colors: [
          Colors.white,
          Color(0xCFFFFFFF),
          Color(0x75FFFFFF),
          Color(0x00FFFFFF),
        ],
        stops: [0.0, 0.35, 0.68, 1.0],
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

  Path _createHexagon(Offset center, double radius) {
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

  @override
  bool shouldRepaint(covariant _LocationHeaderHoneycombPainter oldDelegate) {
    return oldDelegate.color != color;
  }
}
