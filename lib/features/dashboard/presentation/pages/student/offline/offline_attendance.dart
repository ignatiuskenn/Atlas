import '../../../../../../core/services/atlas_gps_acquisition.dart';
import '../../../../../../core/services/atlas_student_records.dart';
import '../../../../../../core/services/atlas_event_codes.dart';
import '../../../../../../core/services/atlas_operation.dart';
import '../../../../../../core/theme/atlas_design.dart';
import '../student_ui.dart';
import '../../../../../../core/services/atlas_firestore_cache.dart';
import '../../../../../../core/services/atlas_event_finalizer.dart';

import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math' as math;

import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:firebase_auth/firebase_auth.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:geolocator/geolocator.dart';
import 'package:atlas/features/face_recognition/data/services/student_face_embedding_store.dart';

import '../attendance/facial_recognition.dart';

enum _Action { signIn, signOut }

enum _OfflineRequestTab { request, successful, failed }

class OfflineAttendancePage extends StatefulWidget {
  const OfflineAttendancePage({super.key});
  @override
  State<OfflineAttendancePage> createState() => _OfflineAttendancePageState();
}

class _OfflineAttendancePageState extends State<OfflineAttendancePage> {
  static const _blue = AtlasColors.primary;
  static const _lightBlue = AtlasColors.lightBlue;
  static const _background = AtlasColors.background;
  static const _muted = AtlasColors.muted;
  static const _red = AtlasColors.red;
  static const _green = AtlasColors.green;
  final Map<String, Future<Map<String, dynamic>>> _requestEvents = {};
  static const int _requestsPerPage = 5;
  final Map<_OfflineRequestTab, int> _requestPages = {};
  Stream<QuerySnapshot<Map<String, dynamic>>>? _requestStream;
  final _auth = FirebaseAuth.instance;
  final _db = FirebaseFirestore.instance;
  final _scaffoldKey = GlobalKey<ScaffoldState>();
  final _eventFocusNode = FocusNode();
  final _actionFocusNode = FocusNode();
  final _requestCache = _OfflineRequestCache();
  final _eventCodeController = TextEditingController();

  _Event? _event;
  _Action _action = _Action.signIn;
  OfflineFaceVerificationResult? _face;
  List<_CachedOfflineRequest> _cachedRequests = [];
  _CachedOfflineRequest? _activeCachedRequest;
  _OfflineRequestTab _selectedRequestTab = _OfflineRequestTab.request;
  bool _busy = false;
  String _busyMessage = '';
  String _studentId = '';
  String get _uid => _auth.currentUser?.uid ?? '';
  String get _actionValue => _action == _Action.signIn ? 'signIn' : 'signOut';
  @override
  void initState() {
    super.initState();
    if (_uid.isNotEmpty) {
      _requestStream = _db
          .collection('offlineAttendanceRequests')
          .where('uid', isEqualTo: _uid)
          .atlasSnapshots();
    }
    unawaited(_loadStudentIdentity());
    _eventFocusNode.addListener(_handleEventFocus);
    _actionFocusNode.addListener(_handleEventFocus);
    unawaited(_restoreCachedRequests());
    unawaited(SystemChrome.setEnabledSystemUIMode(SystemUiMode.edgeToEdge));
  }

  Future<void> _loadStudentIdentity() async {
    return AtlasOperation.run(() async {
      final atlasAttempt = AtlasOperation.current;

      if (_uid.isEmpty) {
        return;
      }
      try {
        final face = await StudentFaceEmbeddingStore.instance.readForUid(_uid);
        if (face != null && mounted) {
          setState(() => _studentId = face.studentId.trim().toUpperCase());
          return;
        }
        final snapshot = await AtlasOperation.wait(
          (await AtlasStudentRecords.reference(
            _db,
            _uid,
          )).get(const GetOptions(source: Source.cache)),
          atlasAttempt,
        );
        atlasAttempt?.check();
        final value = snapshot.data()?['studentId']?.toString().trim() ?? '';
        if (mounted) {
          setState(() => _studentId = value.toUpperCase());
        }
      } on FirebaseException catch (error) {
        if (error.code != 'unavailable' &&
            error.code != 'network-request-failed' &&
            mounted) {
          _message(_errorMessage(error), error: true);
        }
      }
    });
  }

  @override
  void dispose() {
    _eventCodeController.dispose();
    _eventFocusNode
      ..removeListener(_handleEventFocus)
      ..dispose();
    _actionFocusNode
      ..removeListener(_handleEventFocus)
      ..dispose();
    SystemChrome.setEnabledSystemUIMode(SystemUiMode.edgeToEdge);
    super.dispose();
  }

  void _handleEventFocus() {
    if (!mounted) {
      return;
    }
    setState(() {
      // Rebuild both field focus highlights.
    });
  }

  Future<void> _restoreCachedRequests() async {
    return AtlasOperation.run(() async {
      final atlasAttempt = AtlasOperation.current;

      final requests = await _requestCache.readForUid(_uid);
      atlasAttempt?.check();
      if (!mounted) {
        return;
      }
      setState(() {
        _cachedRequests = requests
          ..sort(
            (first, second) => second.capturedAt.compareTo(first.capturedAt),
          );
      });
    });
  }

  void _setBusy(String message) {
    if (!mounted) {
      return;
    }
    setState(() {
      _busy = true;
      _busyMessage = message;
    });
  }

  void _clearBusy() {
    if (!mounted) {
      return;
    }
    setState(() {
      _busy = false;
      _busyMessage = '';
    });
  }

  Future<bool> _locationPrompt({
    required String title,
    required String message,
    required String button,
  }) async {
    if (!mounted) {
      return false;
    }
    return await showDialog<bool>(
          context: context,
          barrierDismissible: false,
          builder: (dialogContext) => _AtlasMessageDialog(
            icon: AtlasIcons.location_on_outlined,
            color: _blue,
            title: title,
            message: message,
            primaryLabel: button,
            secondaryLabel: 'CANCEL',
            onPrimary: () => Navigator.pop(dialogContext, true),
            onSecondary: () => Navigator.pop(dialogContext, false),
          ),
        ) ??
        false;
  }

  Future<Position> _location() async {
    final atlasAttempt = AtlasOperation.current;

    var permission = await Geolocator.checkPermission();
    atlasAttempt?.check();
    if (permission == LocationPermission.denied) {
      final agreed = await _locationPrompt(
        title: 'Allow location access',
        message:
            'ATLAS needs your precise location to check the event area. '
            'This check can work without Wi-Fi or mobile data.',
        button: 'CONTINUE',
      );
      atlasAttempt?.check();
      if (!agreed || !mounted) {
        throw const _OfflineAttendanceException('Location check cancelled.');
      }
      // This opens the phone's permission dialog when Android permits it.
      permission = await Geolocator.requestPermission();
      atlasAttempt?.check();
    }
    if (permission == LocationPermission.deniedForever) {
      final open = await _locationPrompt(
        title: 'Enable location permission',
        message:
            'Open ATLAS permissions, allow Location while using the app, '
            'and turn on precise location. Then return and tap Verify again.',
        button: 'OPEN SETTINGS',
      );
      atlasAttempt?.check();
      if (open) {
        await Geolocator.openAppSettings();
      }
      throw const _OfflineAttendanceException(
        'Location access is blocked. Enable it in ATLAS settings and retry.',
      );
    }
    if (permission != LocationPermission.whileInUse &&
        permission != LocationPermission.always) {
      throw const _OfflineAttendanceException(
        'Location access was not granted. Allow it to check the event area.',
      );
    }
    if (!await Geolocator.isLocationServiceEnabled()) {
      final open = await _locationPrompt(
        title: 'Turn on phone location',
        message:
            'Location must be on to get a GPS reading, even offline. '
            'Turn it on, return to ATLAS, and tap Verify again.',
        button: 'OPEN LOCATION SETTINGS',
      );
      atlasAttempt?.check();
      if (open) {
        await Geolocator.openLocationSettings();
      }
      throw const _OfflineAttendanceException(
        'Phone location is off. Turn it on and retry.',
      );
    }
    if (await Geolocator.getLocationAccuracy() ==
        LocationAccuracyStatus.reduced) {
      final open = await _locationPrompt(
        title: 'Use precise location',
        message:
            'Approximate location cannot reliably check the event area. '
            'Open Location permissions and enable precise location, then retry.',
        button: 'OPEN SETTINGS',
      );
      atlasAttempt?.check();
      if (open) {
        await Geolocator.openAppSettings();
      }
      throw const _OfflineAttendanceException(
        'Precise location is required. Enable it in ATLAS permissions.',
      );
    }

    // No cached-event geofence/time gate at capture. The server's current
    // event details are used later during online submission.
    try {
      return await AtlasGpsAcquisition.acquire(
        attempt: atlasAttempt,
        offline: true,
        onProgress: (message) {
          if (mounted) {
            _setBusy(message);
          }
        },
      );
    } on AtlasGpsException catch (error) {
      throw _OfflineAttendanceException(error.message);
    }
  }

  Future<void> _checkExistingAttendance() async {
    return AtlasOperation.run(() async {
      final atlasAttempt = AtlasOperation.current;

      final event = _event;
      if (event == null) {
        throw const _OfflineAttendanceException('Select an event first.');
      }
      if (_studentId.isEmpty) {
        await _loadStudentIdentity();
        atlasAttempt?.check();
      }
      if (_studentId.isEmpty) {
        throw const _OfflineAttendanceException(
          'Your Student ID could not be loaded. Reopen this page while signed in.',
        );
      }
      final cachedDuplicate = _cachedRequests.any(
        (request) =>
            request.eventId == event.id &&
            request.attendanceAction == _actionValue,
      );
      if (cachedDuplicate) {
        throw _OfflineAttendanceException(
          _action == _Action.signIn
              ? 'You already have a cached time-in request for this event.'
              : 'You already have a cached time-out request for this event.',
        );
      }
      // Current server attendance is validated on submission. Do not require
      // an event document to have been cached before local capture.
    });
  }

  Future<void> _verify() async {
    return AtlasOperation.run(() async {
      final atlasAttempt = AtlasOperation.current;

      if (_busy) return;
      final code = AtlasEventCodes.normalize(_eventCodeController.text);
      if (!AtlasEventCodes.valid(code)) {
        _message('Enter an Event ID such as EVT-001.', error: true);
        return;
      }
      _event = _Event.fromData(code, {
        'eventCode': code,
        'eventName': 'Event $code',
      });
      // Freeze the selected event/action across dialogs and camera navigation.
      // A later snapshot may remove the event from the dropdown during capture.
      final event = _event!;
      final action = _actionValue;
      final captureUid = _uid;
      _setBusy('Checking location permission and finding your GPS position…');
      try {
        await _checkExistingAttendance();
        atlasAttempt?.check();
        final position = await _location();
        atlasAttempt?.check();
        if (!mounted) {
          return;
        }
        _clearBusy();
        final result = await Navigator.of(context)
            .push<OfflineFaceVerificationResult>(
              MaterialPageRoute<OfflineFaceVerificationResult>(
                builder: (_) => FacialRecognitionPage(
                  eventId: event.id,
                  attendanceAction: action,
                  offlineVerificationOnly: true,
                ),
              ),
            );
        atlasAttempt?.check();
        if (!mounted) {
          return;
        }
        if (result == null) {
          setState(() {
            _face = null;
          });
          _message(
            'Face verification was not completed. Keep your face inside the '
            'face outline and try again.',
            error: true,
          );
          return;
        }
        _setBusy('Saving the verified request securely on this device…');
        if (result.capturedAt
                .toUtc()
                .difference(position.timestamp.toUtc())
                .abs() >
            const Duration(minutes: 2)) {
          throw const _OfflineAttendanceException(
            'The GPS reading is too old for this capture. Verify again.',
          );
        }
        if (_uid != captureUid ||
            result.studentId.trim().toUpperCase() != _studentId) {
          throw const _OfflineAttendanceException(
            'Your account changed during capture. Verify again.',
          );
        }
        final request = _CachedOfflineRequest(
          cacheId: '${_uid}_${event.id}_$action',
          uid: _uid,
          studentId: result.studentId.trim().toUpperCase(),
          eventId: event.id,
          eventName: event.name,
          eventDetails: {
            'eventCode': code,
            'eventName': event.name,
            'locationName': event.location,
            'date': event.date?.toIso8601String(),
            'startTime': event.scheduledStart?.toIso8601String(),
            'pointsPerSignature': event.points,
            'radiusMeters': event.radiusMeters,
            'latitude': event.latitude,
            'longitude': event.longitude,
            'eventStartedAt': event.hasStart
                ? event.start.toIso8601String()
                : null,
          },
          attendanceAction: action,
          capturedAt: result.capturedAt,
          latitude: position.latitude,
          longitude: position.longitude,
          accuracyMeters: position.accuracy,
          faceSimilarity: result.similarity,
          locationIsMocked: position.isMocked,
        );
        await _requestCache.upsert(request);
        atlasAttempt?.check();
        setState(() {
          _face = result;
          _activeCachedRequest = request;
          _cachedRequests = [
            request,
            ..._cachedRequests.where((item) => item.cacheId != request.cacheId),
          ];
        });
        _clearBusy();
        _message(
          'Verification succeeded. The request is safely cached on this '
          'device and ready to submit when internet is available.',
        );
      } catch (error) {
        if (!mounted) {
          return;
        }
        _clearBusy();
        _message(_errorMessage(error), error: true);
      }
    });
  }

  Future<void> _confirmSubmit() async {
    return AtlasOperation.run(() async {
      final atlasAttempt = AtlasOperation.current;

      final request = _activeCachedRequest;
      if (request == null || _busy) {
        _message('Verify your face and location first.', error: true);
        return;
      }
      final confirmed = await showDialog<bool>(
        context: context,
        barrierDismissible: false,
        builder: (dialogContext) => _AtlasMessageDialog(
          icon: AtlasIcons.cloud_upload_rounded,
          color: _blue,
          title: 'Submit attendance?',
          message:
              'Submit your verified ${request.actionLabel.toLowerCase()} for ${request.eventName}? ATLAS will check the event schedule and update attendance totals.',
          primaryLabel: 'SUBMIT ATTENDANCE',
          secondaryLabel: 'CANCEL',
          primaryColor: _blue,
          onPrimary: () => Navigator.pop(dialogContext, true),
          onSecondary: () => Navigator.pop(dialogContext, false),
        ),
      );
      atlasAttempt?.check();
      if (confirmed == true && mounted) {
        await _submit(request);
        atlasAttempt?.check();
      }
    });
  }

  Future<void> _submit(_CachedOfflineRequest request) async {
    return AtlasOperation.run(() async {
      final atlasAttempt = AtlasOperation.current;

      final user = _auth.currentUser;
      if (user == null || user.uid != request.uid) {
        _message(
          'Your session expired. Log in again before submitting this request.',
          error: true,
        );
        return;
      }
      _setBusy('Checking your connection and submitting the request…');
      try {
        final id =
            '${request.cacheId}_${request.capturedAt.millisecondsSinceEpoch}';
        final resolvedId = AtlasEventCodes.valid(request.eventId)
            ? await AtlasOperation.wait(
                AtlasEventCodes.resolve(_db, request.eventId),
                atlasAttempt,
              )
            : request.eventId;
        atlasAttempt?.check();
        await AtlasEventFinalizer(
          firestore: _db,
          auth: _auth,
        ).submitOfflineAttendance(
          requestId: id,
          eventId: resolvedId,
          studentId: request.studentId,
          action: request.attendanceAction,
          capturedAt: request.capturedAt,
          latitude: request.latitude,
          longitude: request.longitude,
          accuracyMeters: request.accuracyMeters,
          faceSimilarity: request.faceSimilarity,
          locationIsMocked: request.locationIsMocked,
          onProgress: (message) {
            if (mounted) _setBusy(message);
          },
        );
        atlasAttempt?.check();
        // Server success is authoritative even if local cleanup cannot finish.
        try {
          await _requestCache
              .remove(request.cacheId)
              .timeout(const Duration(seconds: 2));
        } catch (error) {
          debugPrint(
            'Attendance confirmed; local request cleanup will retry: $error',
          );
        }
        atlasAttempt?.check();
        if (!mounted) {
          return;
        }
        setState(() {
          _face = null;
          _activeCachedRequest = null;
          _cachedRequests.removeWhere(
            (item) => item.cacheId == request.cacheId,
          );
        });
        _clearBusy();
        _message(
          'Your verified attendance was submitted and recorded successfully.',
        );
      } catch (error) {
        if (!mounted) {
          return;
        }
        final message = _errorMessage(error);
        final temporary =
            error is AtlasCancelled ||
            error is FirebaseException ||
            error is SocketException ||
            error is TimeoutException ||
            message.toLowerCase().contains('closing') ||
            message.toLowerCase().contains('phase') ||
            message.toLowerCase().contains('sign in again') ||
            message.toLowerCase().contains('session') ||
            message.toLowerCase().contains('in progress') ||
            message.toLowerCase().contains('not accepting') ||
            message.toLowerCase().contains('not available') ||
            message.toLowerCase().contains('pending request');
        if (!temporary) {
          final rejected = _CachedOfflineRequest.fromJson({
            ...request.toJson(),
            'failureReason': message,
          });
          await _requestCache.upsert(rejected);
          if (mounted) {
            setState(() {
              _cachedRequests = [
                rejected,
                ..._cachedRequests.where(
                  (item) => item.cacheId != request.cacheId,
                ),
              ];
              _selectedRequestTab = _OfflineRequestTab.failed;
            });
          }
        }
        _clearBusy();
        final displayMessage = temporary
            ? message
            : 'Rejected: ${message.replaceFirst(RegExp(r'^Rejected:\s*', caseSensitive: false), '')}';
        _message(displayMessage, error: true);
      }
    });
  }

  String _errorMessage(Object error) {
    if (error is _OfflineAttendanceException) {
      return error.message;
    }
    if (error is TimeoutException) {
      return 'Could not confirm submission. The server took too long to respond. '
          'Your verified request is still saved on this device. Retry shortly.';
    }
    if (error is SocketException) {
      return 'No internet connection. Your verified request remains cached '
          'safely on this device. Connect to the internet and submit it from '
          'the Request tab.';
    }
    if (error is FirebaseException) {
      switch (error.code) {
        case 'deadline-exceeded':
        case 'unavailable':
          return 'Could not confirm submission. The server may be busy or unreachable. '
              'Your verified request is still saved on this device. Retry shortly.';
        case 'network-request-failed':
          return 'No internet connection. Your verified request remains '
              'cached safely on this device.';
        case 'permission-denied':
          final detail = error.message;
          if (detail != null && detail.startsWith('ATLAS_OFFLINE: ')) {
            return detail.substring('ATLAS_OFFLINE: '.length);
          }
          return 'Firestore denied this submission. Your offline request is '
              'still saved on this device. Ask an administrator to check the '
              'deployed attendance rules and your student profile.';
        case 'unauthenticated':
          return 'Your session expired. Log in again and retry.';
        default:
          return error.message ?? 'The request could not be completed.';
      }
    }
    final message =
        (error is StateError ? error.message.toString() : error.toString())
            .replaceFirst(
              RegExp(r'^(?:Exception:|Bad state:)\s*', caseSensitive: false),
              '',
            )
            .trim();
    final lowerMessage = message.toLowerCase();
    if (lowerMessage.contains('network') ||
        lowerMessage.contains('internet') ||
        lowerMessage.contains('host lookup') ||
        lowerMessage.contains('connection')) {
      return 'No internet connection. Connect to Wi-Fi or mobile data and '
          'submit the cached request again.';
    }
    return message.isEmpty ? 'The request could not be completed.' : message;
  }

  void _message(String value, {bool error = false}) {
    if (!mounted) {
      return;
    }
    showDialog<void>(
      context: context,
      barrierDismissible: false,
      barrierColor: Colors.black.withValues(alpha: .32),
      builder: (dialogContext) => _AtlasMessageDialog(
        icon: error
            ? AtlasIcons.error_outline_rounded
            : AtlasIcons.check_circle_outline_rounded,
        color: error ? _red : _green,
        title: error ? 'Something went wrong' : 'Success',
        message: value,
        primaryLabel: 'OK',
        onPrimary: () => Navigator.pop(dialogContext),
      ),
    );
  }

  void _route(String route) {
    final navigator = Navigator.of(context);
    if (_scaffoldKey.currentState?.isEndDrawerOpen ?? false) {
      navigator.pop();
    }
    if (route == '/offline-attendance') {
      return;
    }
    const routes = {
      '/student-dashboard',
      '/student-events',
      '/student-attendance',
      '/student-account',
      '/student-excuse-letters',
    };
    if (!routes.contains(route)) {
      return;
    }
    navigator.pushReplacementNamed(route);
  }

  Future<void> _logout() async {
    return AtlasOperation.run(() async {
      final atlasAttempt = AtlasOperation.current;

      if (_scaffoldKey.currentState?.isEndDrawerOpen ?? false) {
        Navigator.pop(context);
      }
      final yes = await showDialog<bool>(
        context: context,
        builder: (dialogContext) => AtlasAlertDialog(
          backgroundColor: Colors.white,
          shape: RoundedRectangleBorder(
            borderRadius: BorderRadius.circular(20),
          ),
          icon: const AtlasIcon(
            AtlasIcons.logout_rounded,
            color: _red,
            size: 32,
          ),
          title: Text(
            'Log out?',
            textAlign: TextAlign.center,
            style: AtlasText.outfit(color: _blue, fontWeight: FontWeight.w700),
          ),
          content: const Text(
            'Your session and cached facial data will be removed.',
            textAlign: TextAlign.center,
          ),
          actions: [
            OutlinedButton(
              onPressed: () => Navigator.pop(dialogContext, false),
              child: const Text('CANCEL'),
            ),
            AtlasActionShell(
              child: FilledButton(
                onPressed: () => Navigator.pop(dialogContext, true),
                style: FilledButton.styleFrom(backgroundColor: _red),
                child: const Text('LOG OUT'),
              ),
            ),
          ],
        ),
      );
      atlasAttempt?.check();
      if (yes != true || !mounted) {
        return;
      }
      if (_uid.isNotEmpty) {
        await StudentFaceEmbeddingStore.instance.clearForUid(_uid);
        atlasAttempt?.check();
      }
      await _auth.signOut();
      atlasAttempt?.check();
      if (mounted) {
        Navigator.pushNamedAndRemoveUntil(context, '/login', (_) => false);
      }
    });
  }

  @override
  Widget build(BuildContext context) {
    final top = MediaQuery.paddingOf(context).top;
    return AnnotatedRegion<SystemUiOverlayStyle>(
      value: const SystemUiOverlayStyle(
        statusBarColor: Colors.transparent,
        statusBarIconBrightness: Brightness.light,
        systemNavigationBarColor: Colors.white,
        systemNavigationBarIconBrightness: Brightness.dark,
      ),
      child: Scaffold(
        key: _scaffoldKey,
        backgroundColor: _background,
        resizeToAvoidBottomInset: false,
        endDrawer: _drawer(),
        body: Stack(
          children: [
            _headerBackground(top),
            Positioned.fill(top: top + 94, child: _content()),
            _header(top),
            if (_busy)
              AtlasDismissibleLayer(
                child: Positioned.fill(
                  child: ColoredBox(
                    color: Colors.black.withValues(alpha: .32),
                    child: Center(
                      child: _AtlasMessageDialog(
                        icon: AtlasIcons.hourglass_top_rounded,
                        color: _blue,
                        title: 'Please wait',
                        message: _busyMessage,
                        showProgress: true,
                      ),
                    ),
                  ),
                ),
              ),
          ],
        ),
        bottomNavigationBar: StudentNavigationInset(child: _nav()),
      ),
    );
  }

  Widget _content() => ListView(
    physics: const BouncingScrollPhysics(),
    padding: const EdgeInsets.fromLTRB(14, 16, 14, 36),
    children: [_form(), const SizedBox(height: 16), _history()],
  );
  Widget _form() => Container(
    padding: const EdgeInsets.all(18),
    decoration: _card(),
    child: Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text(
          'OFFLINE ATTENDANCE',
          style: AtlasText.outfit(
            color: _blue,
            fontSize: 16,
            fontWeight: FontWeight.w800,
          ),
        ),
        Text(
          'Capture attendance offline and validate it after synchronization.',
          style: AtlasText.poppins(color: _muted, fontSize: 12),
        ),
        const SizedBox(height: 15),
        const Divider(),
        const SizedBox(height: 12),
        AtlasFieldShell(
          child: TextField(
            controller: _eventCodeController,
            focusNode: _eventFocusNode,
            enabled: !_busy,
            textCapitalization: TextCapitalization.characters,
            decoration: const InputDecoration(
              labelText: 'Event ID',
              hintText: 'EVT-001',
              filled: true,
              fillColor: Colors.white,
            ),
            onChanged: (_) => setState(() {
              _event = null;
              _face = null;
              _activeCachedRequest = null;
            }),
          ),
        ),
        const SizedBox(height: 15),
        _loginDropdown<_Action>(
          label: 'Attendance action',
          hint: 'Select attendance action',
          icon: AtlasIcons.login_rounded,
          focusNode: _actionFocusNode,
          value: _action,
          items: const [
            DropdownMenuItem(value: _Action.signIn, child: Text('Sign in')),
            DropdownMenuItem(value: _Action.signOut, child: Text('Sign out')),
          ],
          onChanged: _busy
              ? null
              : (value) {
                  if (value == null) {
                    return;
                  }
                  setState(() {
                    _action = value;
                    _face = null;
                    _activeCachedRequest = null;
                  });
                },
        ),
        const SizedBox(height: 14),
        SizedBox(
          width: double.infinity,
          height: 48,
          child: AtlasActionShell(
            child: FilledButton.icon(
              onPressed: _busy ? null : _verify,
              style: FilledButton.styleFrom(
                backgroundColor: _blue,
                foregroundColor: Colors.white,
                elevation: 0,
                shadowColor: _blue.withValues(alpha: 0.24),
                shape: RoundedRectangleBorder(
                  borderRadius: BorderRadius.circular(12),
                ),
              ),
              icon: const AtlasIcon(AtlasIcons.face_retouching_natural_rounded),
              label: Text(
                _face == null ? 'VERIFY FACE & LOCATION' : 'VERIFY AGAIN',
              ),
            ),
          ),
        ),
      ],
    ),
  );
  Widget _loginDropdown<T>({
    required String label,
    required String hint,
    required IconData icon,
    required FocusNode focusNode,
    required T? value,
    required List<DropdownMenuItem<T>> items,
    required ValueChanged<T?>? onChanged,
  }) {
    OutlineInputBorder border(Color color, double width) => OutlineInputBorder(
      borderRadius: BorderRadius.circular(12),
      borderSide: BorderSide(color: color, width: width),
    );
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text(
          label.toUpperCase(),
          style: AtlasText.outfit(
            fontSize: 9.5,
            fontWeight: FontWeight.w700,
            letterSpacing: 0.65,
            color: AtlasColors.text,
          ),
        ),
        const SizedBox(height: 6),
        AnimatedContainer(
          duration: const Duration(milliseconds: 130),
          curve: Curves.easeOut,
          decoration: BoxDecoration(
            borderRadius: BorderRadius.circular(12),
            boxShadow: const <BoxShadow>[],
          ),
          child: AtlasFieldShell(
            child: DropdownButtonFormField<T>(
              key: ValueKey<Object?>(value),
              initialValue: value,
              focusNode: focusNode,
              isExpanded: true,
              dropdownColor: Colors.white,
              icon: const AtlasIcon(
                AtlasIcons.keyboard_arrow_down_rounded,
                color: _blue,
              ),
              hint: Text(
                hint,
                style: AtlasText.poppins(
                  fontSize: 13,
                  color: AtlasColors.muted,
                ),
              ),
              style: AtlasText.poppins(fontSize: 12, color: AtlasColors.text),
              decoration: InputDecoration(
                prefixIcon: AtlasIcon(icon, size: 19, color: _blue),
                filled: true,
                fillColor: Colors.white,
                contentPadding: const EdgeInsets.symmetric(
                  horizontal: 14,
                  vertical: 13,
                ),
                border: border(AtlasColors.border, 1),
                enabledBorder: border(AtlasColors.border, 1),
                focusedBorder: OutlineInputBorder(
                  borderRadius: BorderRadius.circular(12),
                  borderSide: const BorderSide(
                    color: AtlasColors.lightBlue,
                    width: 1.6,
                  ),
                ),
              ),
              items: items,
              onChanged: onChanged,
            ),
          ),
        ),
      ],
    );
  }

  Widget _history() => Container(
    padding: const EdgeInsets.all(18),
    decoration: _card(),
    child: Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text(
          'OFFLINE REQUESTS',
          style: AtlasText.outfit(
            color: _blue,
            fontSize: 18,
            fontWeight: FontWeight.w800,
          ),
        ),
        const SizedBox(height: 4),
        Text(
          'Track attendance captured offline and synced when you are online.',
          style: AtlasText.poppins(color: _muted, fontSize: 11.5),
        ),
        const SizedBox(height: 15),
        const Divider(height: 1, color: AtlasColors.border),
        const SizedBox(height: 16),
        _requestTabs(),
        const SizedBox(height: 14),
        StreamBuilder<QuerySnapshot<Map<String, dynamic>>>(
          stream: _requestStream,
          builder: (context, snap) {
            if (snap.hasError) {
              return Column(
                children: [
                  _requestResults(const []),
                  _inlineMessage(_errorMessage(snap.error!), error: true),
                ],
              );
            }
            if (!snap.hasData) {
              return Column(
                children: [
                  _requestResults(const []),
                  const Padding(
                    padding: EdgeInsets.all(16),
                    child: CircularProgressIndicator(color: _blue),
                  ),
                ],
              );
            }
            final docs = [...snap.data!.docs]
              ..sort((first, second) {
                int milliseconds(Object? value) {
                  return value is Timestamp ? value.millisecondsSinceEpoch : 0;
                }

                final firstData = first.data();
                final secondData = second.data();
                return milliseconds(
                  secondData['capturedAt'] ?? secondData['createdAt'],
                ).compareTo(
                  milliseconds(
                    firstData['capturedAt'] ?? firstData['createdAt'],
                  ),
                );
              });
            final expectedStatus = switch (_selectedRequestTab) {
              _OfflineRequestTab.request => 'pending',
              _OfflineRequestTab.successful => 'completed',
              _OfflineRequestTab.failed => 'failed',
            };
            final visible = docs
                .where((doc) => doc.data()['status'] == expectedStatus)
                .toList();
            return _requestResults(
              visible
                  .map(
                    (doc) => <String, dynamic>{
                      ...doc.data(),
                      '_documentId': doc.id,
                    },
                  )
                  .toList(),
            );
          },
        ),
      ],
    ),
  );
  Widget _requestResults(List<Map<String, dynamic>> remote) {
    final cached = _cachedRequests
        .where(
          (request) => _selectedRequestTab == _OfflineRequestTab.request
              ? request.failureReason == null
              : _selectedRequestTab == _OfflineRequestTab.failed &&
                    request.failureReason != null,
        )
        .toList();
    final total = cached.length + remote.length;
    if (total == 0) {
      return _emptyRequests();
    }
    final pages = (total / _requestsPerPage).ceil();
    final requested = _requestPages[_selectedRequestTab] ?? 0;
    final page = math.min(requested, pages - 1);
    final start = page * _requestsPerPage;
    final end = math.min(start + _requestsPerPage, total);
    if (requested != page) {
      final tab = _selectedRequestTab;
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted) {
          setState(() {
            _requestPages[tab] = page;
          });
        }
      });
    }
    final cachedStart = math.min(start, cached.length);
    final cachedEnd = math.min(end, cached.length);
    final remoteStart = math.max(0, start - cached.length);
    final remoteEnd = math.max(0, end - cached.length);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text(
          'Showing ${start + 1}–$end of $total requests',
          style: AtlasText.poppins(color: _muted, fontSize: 11.5),
        ),
        const SizedBox(height: 12),
        if (cachedEnd > cachedStart) ...[
          Container(
            width: double.infinity,
            padding: const EdgeInsets.all(13),
            decoration: BoxDecoration(
              color: AtlasColors.yellowFill,
              borderRadius: BorderRadius.circular(12),
            ),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  'CACHED ON THIS DEVICE',
                  style: AtlasText.outfit(
                    color: AtlasColors.amber,
                    fontSize: 12,
                    fontWeight: FontWeight.w800,
                  ),
                ),
                const SizedBox(height: 8),
                for (int i = cachedStart; i < cachedEnd; i++) ...[
                  _cachedRequestTile(cached[i]),
                  if (i < cachedEnd - 1) const SizedBox(height: 12),
                ],
              ],
            ),
          ),
          const SizedBox(height: 12),
        ],
        for (int i = remoteStart; i < remoteEnd; i++) ...[
          _requestTile(remote[i]),
          const SizedBox(height: 12),
        ],
        if (pages > 1) ...[
          Row(
            children: [
              IconButton(
                onPressed: page > 0
                    ? () => setState(() {
                        _requestPages[_selectedRequestTab] = page - 1;
                      })
                    : null,
                icon: const AtlasIcon(AtlasIcons.chevron_left_rounded),
                color: _blue,
              ),
              Expanded(
                child: Wrap(
                  alignment: WrapAlignment.center,
                  spacing: 6,
                  runSpacing: 6,
                  children: [
                    for (
                      int i = math.max(0, math.min(page - 2, pages - 5));
                      i < math.min(pages, math.max(5, page + 3));
                      i++
                    )
                      InkWell(
                        onTap: () => setState(() {
                          _requestPages[_selectedRequestTab] = i;
                        }),
                        borderRadius: BorderRadius.circular(8),
                        child: Container(
                          width: 32,
                          height: 32,
                          alignment: Alignment.center,
                          decoration: BoxDecoration(
                            color: i == page
                                ? _blue
                                : _lightBlue.withValues(alpha: 0.12),
                            borderRadius: BorderRadius.circular(8),
                          ),
                          child: Text(
                            '${i + 1}',
                            style: AtlasText.outfit(
                              fontSize: 10.5,
                              fontWeight: FontWeight.w700,
                              color: i == page ? Colors.white : _blue,
                            ),
                          ),
                        ),
                      ),
                  ],
                ),
              ),
              IconButton(
                onPressed: page < pages - 1
                    ? () => setState(() {
                        _requestPages[_selectedRequestTab] = page + 1;
                      })
                    : null,
                icon: const AtlasIcon(AtlasIcons.chevron_right_rounded),
                color: _blue,
              ),
            ],
          ),
          Center(
            child: Text(
              'Page ${page + 1} of $pages',
              style: AtlasText.poppins(color: _muted, fontSize: 11.5),
            ),
          ),
        ],
      ],
    );
  }

  Widget _requestTabs() {
    const tabs = <(_OfflineRequestTab, String)>[
      (_OfflineRequestTab.request, 'PENDING'),
      (_OfflineRequestTab.successful, 'ACCEPTED'),
      (_OfflineRequestTab.failed, 'REJECTED'),
    ];
    return Container(
      height: 46,
      padding: const EdgeInsets.all(5),
      decoration: BoxDecoration(
        color: _lightBlue.withValues(alpha: 0.16),
        borderRadius: BorderRadius.circular(12),
      ),
      child: Row(
        children: [
          for (final tab in tabs)
            Expanded(
              child: InkWell(
                borderRadius: BorderRadius.circular(12),
                onTap: () => setState(() => _selectedRequestTab = tab.$1),
                child: AnimatedContainer(
                  duration: const Duration(milliseconds: 160),
                  alignment: Alignment.center,
                  decoration: BoxDecoration(
                    color: _selectedRequestTab == tab.$1
                        ? Colors.white
                        : Colors.transparent,
                    borderRadius: BorderRadius.circular(12),
                  ),
                  child: Text(
                    tab.$2,
                    style: AtlasText.outfit(
                      color: _selectedRequestTab == tab.$1 ? _blue : _muted,
                      fontSize: 12,
                      fontWeight: FontWeight.w700,
                    ),
                  ),
                ),
              ),
            ),
        ],
      ),
    );
  }

  Widget _emptyRequests() {
    final text = switch (_selectedRequestTab) {
      _OfflineRequestTab.request => 'No pending requests.',
      _OfflineRequestTab.successful => 'No successful requests yet.',
      _OfflineRequestTab.failed => 'No failed requests.',
    };
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 24),
      child: Center(
        child: Text(text, style: AtlasText.poppins(color: _muted)),
      ),
    );
  }

  Widget _inlineMessage(String message, {required bool error}) {
    final color = error ? _red : _green;
    return Container(
      width: double.infinity,
      padding: const EdgeInsets.all(13),
      decoration: BoxDecoration(
        color: AtlasColors.fill(color),
        borderRadius: BorderRadius.circular(12),
      ),
      child: Text(
        message,
        style: AtlasText.poppins(
          color: AtlasColors.ink(color),
          fontSize: 12,
          height: 1.45,
        ),
      ),
    );
  }

  Future<Map<String, dynamic>> _requestEvent(String eventId) {
    return _requestEvents.putIfAbsent(eventId, () async {
      try {
        return (await _db
                    .collection('events')
                    .doc(
                      AtlasEventCodes.valid(eventId)
                          ? await AtlasEventCodes.resolve(_db, eventId)
                          : eventId,
                    )
                    .get(const GetOptions(source: Source.serverAndCache)))
                .data() ??
            {};
      } catch (_) {
        return {};
      }
    });
  }

  Future<void> _deleteOfflineRequest({
    String? cacheId,
    String? documentId,
  }) async {
    return AtlasOperation.run(() async {
      final attempt = AtlasOperation.current;
      if (_busy) {
        return;
      }
      if (cacheId == null && (documentId == null || documentId.isEmpty)) {
        _message(
          'Refresh the request list before deleting this item.',
          error: true,
        );
        return;
      }
      final confirmed = await showDialog<bool>(
        context: context,
        barrierDismissible: false,
        builder: (dialogContext) => _AtlasMessageDialog(
          icon: AtlasIcons.delete_outline_rounded,
          color: _red,
          title: 'Delete offline request?',
          message: documentId == null
              ? 'This removes the saved request from this phone. It will not be submitted.'
              : 'This removes the request history. Recorded attendance and points will remain.',
          primaryLabel: 'DELETE',
          secondaryLabel: 'CANCEL',
          primaryColor: _red,
          onPrimary: () => Navigator.pop(dialogContext, true),
          onSecondary: () => Navigator.pop(dialogContext, false),
        ),
      );
      attempt?.check();
      if (confirmed != true) {
        return;
      }
      _setBusy('Deleting the selected offline request…');
      try {
        if (documentId != null && documentId.isNotEmpty) {
          await AtlasOperation.wait(
            _db
                .collection('offlineAttendanceRequests')
                .doc(documentId)
                .delete(),
            attempt,
          );
        }
        if (cacheId != null) {
          await _requestCache.remove(cacheId);
        }
        attempt?.check();
        if (!mounted) {
          return;
        }
        setState(() {
          _cachedRequests.removeWhere((request) => request.cacheId == cacheId);
          if (_activeCachedRequest?.cacheId == cacheId) {
            _activeCachedRequest = null;
            _face = null;
          }
        });
        _clearBusy();
        _message('The offline request was deleted.');
      } catch (error) {
        if (mounted) {
          _clearBusy();
          _message(_errorMessage(error), error: true);
        }
      } finally {
        if (mounted) {
          _clearBusy();
        }
      }
    });
  }

  Widget _cachedRequestTile(_CachedOfflineRequest request) => _requestCard(
    onDelete: () => _deleteOfflineRequest(cacheId: request.cacheId),
    requestKey: request.cacheId,
    eventId: request.eventId,
    name: request.eventName,
    action: request.actionLabel,
    status: request.failureReason == null ? 'PENDING' : 'REJECTED',
    color: request.failureReason == null ? AtlasColors.amber : _red,
    reason: request.failureReason,
    cached: true,
    initialData: request.eventDetails,
    onSubmit: _busy || request.failureReason != null
        ? null
        : () {
            setState(() => _activeCachedRequest = request);
            unawaited(_confirmSubmit());
          },
  );

  Widget _requestTile(Map<String, dynamic> data) {
    final stored = data['status']?.toString() ?? 'pending';
    final accepted = stored == 'completed';
    final rejected = stored == 'failed';
    return _requestCard(
      onDelete: () =>
          _deleteOfflineRequest(documentId: data['_documentId']?.toString()),
      requestKey:
          (data['_documentId'] ??
                  data['requestId'] ??
                  '${data['eventId']}:${data['attendanceAction']}:${data['capturedAt']}:${data['createdAt']}')
              .toString(),
      eventId: data['eventId']?.toString() ?? '',
      name: data['eventName']?.toString() ?? 'Event',
      action: data['attendanceAction'] == 'signOut' ? 'Sign out' : 'Sign in',
      status: accepted
          ? 'ACCEPTED'
          : rejected
          ? 'REJECTED'
          : 'PENDING',
      color: accepted
          ? _green
          : rejected
          ? _red
          : AtlasColors.amber,
      reason: rejected
          ? data['failureReason']?.toString() ?? 'Validation failed.'
          : null,
    );
  }

  Widget _requestCard({
    required String requestKey,
    required String eventId,
    required String name,
    required String action,
    required String status,
    required Color color,
    bool cached = false,
    String? reason,
    VoidCallback? onSubmit,
    VoidCallback? onDelete,
    Map<String, dynamic> initialData = const {},
  }) => Container(
    width: double.infinity,
    padding: const EdgeInsets.all(14),
    decoration: BoxDecoration(
      color: Colors.white,
      borderRadius: BorderRadius.circular(16),
      boxShadow: [AtlasShadows.accent(color)],
    ),
    child: FutureBuilder<Map<String, dynamic>>(
      future: initialData.isNotEmpty
          ? Future.value(initialData)
          : _requestEvent(eventId),
      builder: (context, snapshot) {
        final data = snapshot.data ?? initialData;
        final event = _Event.fromData(eventId, data);
        final date = _formatDateOnly(event.date ?? event.scheduledStart);
        final time = _formatTimeOnly(event.scheduledStart);
        return Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            StudentExpandableCard(
              key: ValueKey(requestKey),
              headerAction: onDelete == null
                  ? null
                  : IconButton(
                      tooltip: 'Delete request',
                      onPressed: _busy ? null : onDelete,
                      icon: const AtlasIcon(
                        AtlasIcons.delete_outline_rounded,
                        color: _red,
                        size: 20,
                      ),
                    ),
              header: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Row(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Expanded(
                        child: Text(
                          name,
                          style: AtlasText.outfit(
                            color: _blue,
                            fontSize: 18,
                            fontWeight: FontWeight.w700,
                          ),
                        ),
                      ),
                      const SizedBox(width: 8),
                      _StatusPill(text: status, color: color),
                    ],
                  ),
                  const SizedBox(height: 6),
                  Text(
                    AtlasEventCodes.label(data),
                    style: AtlasText.poppins(color: _muted, fontSize: 11.5),
                  ),
                  const SizedBox(height: 8),
                  Text(
                    action,
                    style: AtlasText.poppins(
                      color: AtlasColors.ink(color),
                      fontSize: 12,
                      fontWeight: FontWeight.w600,
                    ),
                  ),
                  const SizedBox(height: 12),
                  const Divider(height: 1, color: AtlasColors.border),
                ],
              ),
              detailsBuilder: (_) => Padding(
                padding: const EdgeInsets.only(top: 11),
                child: Column(
                  children: [
                    Text(
                      '$date · $time',
                      style: AtlasText.poppins(color: _muted, fontSize: 12),
                    ),
                    const SizedBox(height: 10),
                    Row(
                      children: [
                        Expanded(
                          child: _EventValueTile(
                            icon: AtlasIcons.volunteer_activism_outlined,
                            iconColor: AtlasColors.green,
                            label: 'POINTS',
                            value: data.isEmpty
                                ? 'Not provided'
                                : event.pointsLabel,
                          ),
                        ),
                        const SizedBox(width: 9),
                        Expanded(
                          child: _EventValueTile(
                            icon: AtlasIcons.radar_rounded,
                            iconColor: AtlasColors.amber,
                            label: 'RADIUS',
                            value: event.radiusLabel,
                          ),
                        ),
                      ],
                    ),
                    const SizedBox(height: 10),
                    _EventValueTile(
                      icon: AtlasIcons.location_on_outlined,
                      iconColor: AtlasColors.red,
                      label: 'EVENT LOCATION',
                      value: event.location,
                    ),
                  ],
                ),
              ),
            ),
            if (reason != null) ...[
              const SizedBox(height: 10),
              Text(reason, style: AtlasText.poppins(color: _red, fontSize: 12)),
            ],
            if (cached) ...[
              const SizedBox(height: 13),
              SizedBox(
                width: double.infinity,
                height: 48,
                child: AtlasActionShell(
                  child: FilledButton.icon(
                    onPressed: onSubmit,
                    style: FilledButton.styleFrom(
                      backgroundColor: _blue,
                      foregroundColor: Colors.white,
                      shape: RoundedRectangleBorder(
                        borderRadius: BorderRadius.circular(12),
                      ),
                    ),
                    icon: const AtlasIcon(
                      AtlasIcons.cloud_upload_rounded,
                      size: 17,
                    ),
                    label: Text(
                      'SUBMIT REQUEST',
                      style: AtlasText.outfit(
                        fontSize: 10.5,
                        fontWeight: FontWeight.w700,
                      ),
                    ),
                  ),
                ),
              ),
            ],
          ],
        );
      },
    ),
  );

  Widget _headerBackground(double statusBarHeight) {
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
                    stops: [0, 0.30, 0.42, 0.55, 0.67, 0.78, 0.90, 1],
                  ),
                ),
              ),
              CustomPaint(painter: _Honeycomb(color: _lightBlue)),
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
          IconButton(
            tooltip: 'Back',
            onPressed: () => Navigator.maybePop(context),
            style: _headerButtonStyle(),
            icon: const AtlasIcon(AtlasIcons.arrow_back_rounded, size: 22),
          ),
          const SizedBox(width: 11),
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
                  'OFFLINE ATTENDANCE',
                  style: AtlasText.poppins(
                    color: AtlasColors.lightFill,
                    fontSize: 9.5,
                    fontWeight: FontWeight.w600,
                    letterSpacing: 0.65,
                  ),
                ),
              ],
            ),
          ),
          IconButton(
            tooltip: 'Open menu',
            onPressed: () => _scaffoldKey.currentState?.openEndDrawer(),
            style: _headerButtonStyle(),
            icon: const AtlasIcon(AtlasIcons.menu_rounded, size: 23),
          ),
        ],
      ),
    );
  }

  ButtonStyle _headerButtonStyle() {
    return IconButton.styleFrom(
      foregroundColor: Colors.white,
      backgroundColor: Colors.white.withValues(alpha: 0.10),
      side: BorderSide(color: Colors.white.withValues(alpha: 0.16)),
      minimumSize: const Size(42, 42),
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(12)),
    );
  }

  Widget _drawer() {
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
              color: _blue,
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
                        'ATLAS STUDENT',
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: AtlasText.outfit(
                          color: Colors.white,
                          fontSize: 15.5,
                          fontWeight: FontWeight.w700,
                        ),
                      ),
                      const SizedBox(height: 3),
                      Text(
                        'Student account',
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
                  icon: AtlasIcons.dashboard_outlined,
                  title: 'Dashboard',
                  subtitle: 'View your student dashboard',
                  route: '/student-dashboard',
                ),
                _drawerItem(
                  icon: AtlasIcons.event_outlined,
                  title: 'Events',
                  subtitle: 'View campus events',
                  route: '/student-events',
                ),
                _drawerItem(
                  icon: AtlasIcons.fact_check_outlined,
                  title: 'Attendance',
                  subtitle: 'View your attendance',
                  route: '/student-attendance',
                ),
                _drawerItem(
                  icon: AtlasIcons.description_outlined,
                  title: 'Excuse letters',
                  subtitle: 'Submit and track excuses',
                  route: '/student-excuse-letters',
                ),
                _drawerItem(
                  icon: AtlasIcons.cloud_off_outlined,
                  title: 'Offline attendance',
                  subtitle: 'Submit offline requests',
                  route: '/offline-attendance',
                ),
                _drawerItem(
                  icon: AtlasIcons.person_outline,
                  title: 'Account',
                  subtitle: 'Manage your profile',
                  route: '/student-account',
                ),
                const Divider(),
                _drawerItem(
                  icon: AtlasIcons.logout_rounded,
                  title: 'Log out',
                  subtitle: 'End your student session',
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
    Color foregroundColor = _blue,
    Color backgroundColor = AtlasColors.lightFill,
    VoidCallback? onTap,
  }) {
    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 4),
      child: Material(
        color: Colors.transparent,
        borderRadius: BorderRadius.circular(12),
        child: InkWell(
          onTap: onTap ?? () => _route(route),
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

  Widget _nav() {
    return Container(
      decoration: BoxDecoration(color: Colors.white),
      child: SizedBox(
        height: 66,
        child: Row(
          children: [
            _navItem(AtlasIcons.home_outlined, 'Home', '/student-dashboard'),
            _navItem(AtlasIcons.event_outlined, 'Events', '/student-events'),
            _navItem(
              AtlasIcons.fact_check_outlined,
              'Attendance',
              '/student-attendance',
            ),
            _navItem(AtlasIcons.person_outline, 'Account', '/student-account'),
          ],
        ),
      ),
    );
  }

  Widget _navItem(
    IconData icon,
    String label,
    String route, {
    bool emphasized = false,
  }) {
    return Expanded(
      child: InkWell(
        onTap: () => _route(route),
        borderRadius: BorderRadius.circular(12),
        child: SizedBox(
          height: 64,
          child: Column(
            mainAxisAlignment: MainAxisAlignment.center,
            children: [
              Container(
                width: 36,
                height: 31,
                alignment: Alignment.center,
                decoration: BoxDecoration(
                  color: emphasized
                      ? _lightBlue.withValues(alpha: 0.25)
                      : Colors.transparent,
                  borderRadius: BorderRadius.circular(12),
                ),
                child: AtlasIcon(
                  icon,
                  color: emphasized ? _blue : AtlasColors.muted,
                  size: emphasized ? 22 : 21,
                ),
              ),
              const SizedBox(height: 3),
              Text(
                label,
                style: AtlasText.poppins(
                  color: emphasized ? _blue : AtlasColors.muted,
                  fontSize: 10.5,
                  fontWeight: emphasized ? FontWeight.w600 : FontWeight.w500,
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }

  BoxDecoration _card() => BoxDecoration(
    color: Colors.white,
    borderRadius: BorderRadius.circular(20),
    boxShadow: [AtlasShadows.surface],
  );
}

class _CachedOfflineRequest {
  const _CachedOfflineRequest({
    required this.cacheId,
    required this.uid,
    required this.studentId,
    required this.eventId,
    required this.eventName,
    this.eventDetails = const {},
    required this.attendanceAction,
    required this.capturedAt,
    required this.latitude,
    required this.longitude,
    required this.accuracyMeters,
    required this.faceSimilarity,
    required this.locationIsMocked,
    this.failureReason,
  });
  final String cacheId;
  final String uid;
  final String studentId;
  final String eventId;
  final String eventName;
  final Map<String, dynamic> eventDetails;
  final String attendanceAction;
  final DateTime capturedAt;
  final double latitude;
  final double longitude;
  final double accuracyMeters;
  final double faceSimilarity;
  final bool locationIsMocked;
  final String? failureReason;
  String get actionLabel =>
      attendanceAction == 'signOut' ? 'Sign out' : 'Sign in';
  Map<String, dynamic> toJson() => {
    'cacheId': cacheId,
    'uid': uid,
    'studentId': studentId,
    'eventId': eventId,
    'eventName': eventName,
    'eventDetails': eventDetails,
    'attendanceAction': attendanceAction,
    'capturedAt': capturedAt.toUtc().toIso8601String(),
    'latitude': latitude,
    'longitude': longitude,
    'accuracyMeters': accuracyMeters,
    'faceSimilarity': faceSimilarity,
    'locationIsMocked': locationIsMocked,
    if (failureReason != null) 'failureReason': failureReason,
  };
  factory _CachedOfflineRequest.fromJson(Map<String, dynamic> json) {
    double number(Object? value) {
      if (value is num) {
        return value.toDouble();
      }
      return double.parse(value.toString());
    }

    return _CachedOfflineRequest(
      cacheId: json['cacheId'].toString(),
      uid: json['uid'].toString(),
      studentId: json['studentId'].toString(),
      eventId: json['eventId'].toString(),
      eventName: json['eventName'].toString(),
      eventDetails: json['eventDetails'] is Map
          ? Map<String, dynamic>.from(json['eventDetails'] as Map)
          : const {},
      attendanceAction: json['attendanceAction'].toString(),
      capturedAt: DateTime.parse(json['capturedAt'].toString()),
      latitude: number(json['latitude']),
      longitude: number(json['longitude']),
      accuracyMeters: number(json['accuracyMeters']),
      faceSimilarity: number(json['faceSimilarity']),
      locationIsMocked: json['locationIsMocked'] == true,
      failureReason: json['failureReason'] as String?,
    );
  }
}

class _OfflineRequestCache {
  static const _storageKey = 'atlas.offlineAttendanceRequests.v1';
  final FlutterSecureStorage _storage = const FlutterSecureStorage();
  Future<List<_CachedOfflineRequest>> readAll() async {
    final atlasAttempt = AtlasOperation.current;

    final raw = await _storage.read(key: _storageKey);
    atlasAttempt?.check();
    if (raw == null || raw.trim().isEmpty) {
      return [];
    }
    try {
      final decoded = jsonDecode(raw);
      if (decoded is! List) {
        return [];
      }
      return decoded
          .whereType<Map>()
          .map(
            (item) =>
                _CachedOfflineRequest.fromJson(Map<String, dynamic>.from(item)),
          )
          .toList();
    } catch (_) {
      return [];
    }
  }

  Future<List<_CachedOfflineRequest>> readForUid(String uid) async {
    final atlasAttempt = AtlasOperation.current;

    if (uid.isEmpty) {
      return [];
    }
    final requests = await readAll();
    atlasAttempt?.check();
    return requests.where((request) => request.uid == uid).toList();
  }

  Future<void> upsert(_CachedOfflineRequest request) async {
    return AtlasOperation.run(() async {
      final atlasAttempt = AtlasOperation.current;

      final requests = await readAll();
      atlasAttempt?.check();
      requests.removeWhere((item) => item.cacheId == request.cacheId);
      atlasAttempt?.check();
      requests.add(request);
      await _write(requests);
      atlasAttempt?.check();
    });
  }

  Future<void> remove(String cacheId) async {
    return AtlasOperation.run(() async {
      final atlasAttempt = AtlasOperation.current;

      final requests = await readAll();
      atlasAttempt?.check();
      requests.removeWhere((item) => item.cacheId == cacheId);
      await _write(requests);
      atlasAttempt?.check();
    });
  }

  Future<void> _write(List<_CachedOfflineRequest> requests) {
    return _storage.write(
      key: _storageKey,
      value: jsonEncode(requests.map((request) => request.toJson()).toList()),
    );
  }
}

class _OfflineAttendanceException implements Exception {
  const _OfflineAttendanceException(this.message);
  final String message;
  @override
  String toString() => message;
}

class _Event {
  const _Event({
    required this.id,
    required this.name,
    required this.location,
    required this.start,
    required this.scheduledStart,
    required this.signOutStart,
    required this.signInCutoff,
    required this.end,
    required this.hasStart,
    required this.date,
    required this.status,
    required this.points,
    required this.radiusMeters,
    required this.latitude,
    required this.longitude,
  });
  final double? latitude, longitude;
  final String id, name, location, status;
  final DateTime start;
  final DateTime? scheduledStart;
  final DateTime? signOutStart, signInCutoff, end;
  final DateTime? date;
  final bool hasStart;
  final double points;
  final double radiusMeters;
  factory _Event.fromData(String id, Map<String, dynamic> d) {
    final raw = d['eventStartedAt'];
    final displayStart = raw ?? d['startTime'] ?? d['startAt'] ?? d['date'];
    final start = _date(displayStart) ?? DateTime(1970);
    String text(Object? value, String fallback) {
      final result = value?.toString().trim() ?? '';
      return result.isEmpty ? fallback : result;
    }

    double number(Object? value) {
      return value is num ? value.toDouble() : double.tryParse('$value') ?? 0;
    }

    return _Event(
      id: id,
      date: _date(d['date']),
      name: text(d['eventName'] ?? d['name'], 'Event'),
      location: text(
        d['locationName'] ?? d['location'] ?? d['venue'],
        'Not provided',
      ),
      start: start,
      scheduledStart: _date(d['startTime'] ?? d['startAt']),
      hasStart: raw is Timestamp || DateTime.tryParse('$raw') != null,
      signOutStart: _date(d['outStart'] ?? d['signOutStart']),
      signInCutoff: _date(d['signInCutoff']),
      end: _date(d['eventClosedAt'] ?? d['endTime']),
      status: text(d['status'], '').toLowerCase(),
      points: number(d['pointsPerSignature']),
      radiusMeters: number(d['radiusMeters']),
      latitude: _coordinate(d['latitude'], 90),
      longitude: _coordinate(d['longitude'], 180),
    );
  }
  static double? _coordinate(Object? value, double maximum) {
    final number = value is num ? value.toDouble() : double.tryParse('$value');
    return number != null && number.isFinite && number.abs() <= maximum
        ? number
        : null;
  }

  static DateTime? _date(dynamic value) => value is Timestamp
      ? value.toDate()
      : DateTime.tryParse(value?.toString() ?? '');
  String get timeLabel {
    final h = start.hour == 0
        ? 12
        : start.hour > 12
        ? start.hour - 12
        : start.hour;
    return '${start.month}/${start.day}/${start.year} • $h:${start.minute.toString().padLeft(2, '0')} ${start.hour >= 12 ? 'PM' : 'AM'}';
  }

  String get pointsLabel {
    final value = points == points.roundToDouble()
        ? points.round().toString()
        : points.toStringAsFixed(1);
    return '$value ${points == 1 ? 'point' : 'points'}';
  }

  String get radiusLabel {
    if (radiusMeters <= 0) {
      return 'Not provided';
    }
    if (radiusMeters >= 1000) {
      final value = radiusMeters / 1000;
      return '${value == value.roundToDouble() ? value.round() : value.toStringAsFixed(1)} km';
    }
    return '${radiusMeters == radiusMeters.roundToDouble() ? radiusMeters.round() : radiusMeters.toStringAsFixed(1)} m';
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

class _Honeycomb extends CustomPainter {
  const _Honeycomb({required this.color});
  final Color color;
  @override
  void paint(Canvas canvas, Size size) {
    const radius = 18.0;
    final bounds = Offset.zero & size;
    final width = math.sqrt(3) * radius;
    final verticalSpacing = radius * 1.5;
    canvas.saveLayer(bounds, Paint());
    final patternPaint = Paint()
      ..style = PaintingStyle.stroke
      ..strokeWidth = 1.05
      ..strokeCap = StrokeCap.round
      ..strokeJoin = StrokeJoin.round
      ..color = color.withValues(alpha: 0.30);
    var row = 0;
    for (double y = -radius; y <= size.height + radius; y += verticalSpacing) {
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
        canvas.drawPath(path..close(), patternPaint);
      }
      row++;
    }
    final horizontalFade = Paint()
      ..blendMode = BlendMode.dstIn
      ..shader = const LinearGradient(
        begin: Alignment.centerLeft,
        end: Alignment.centerRight,
        colors: [
          Color(0x12FFFFFF),
          Color(0x55FFFFFF),
          Color(0xB8FFFFFF),
          Colors.white,
        ],
        stops: [0.0, 0.24, 0.56, 1.0],
      ).createShader(bounds);
    canvas.drawRect(bounds, horizontalFade);
    final verticalFade = Paint()
      ..blendMode = BlendMode.dstIn
      ..shader = const LinearGradient(
        begin: Alignment.topCenter,
        end: Alignment.bottomCenter,
        colors: [
          Colors.white,
          Color(0xF2FFFFFF),
          Color(0xA6FFFFFF),
          Color(0x42FFFFFF),
          Color(0x00FFFFFF),
        ],
        stops: [0.0, 0.38, 0.62, 0.82, 1.0],
      ).createShader(bounds);
    canvas.drawRect(bounds, verticalFade);
    canvas.restore();
  }

  @override
  bool shouldRepaint(covariant _Honeycomb oldDelegate) {
    return oldDelegate.color != color;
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
        style: AtlasText.poppins(
          color: AtlasColors.ink(color),
          fontSize: 10.5,
          fontWeight: FontWeight.w800,
          letterSpacing: 0.3,
        ),
      ),
    );
  }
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
