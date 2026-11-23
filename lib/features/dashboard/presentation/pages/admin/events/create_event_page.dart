import '../../../../../../core/services/atlas_event_codes.dart';
import '../../../../../../core/services/atlas_operation.dart';
import '../../../../../../core/theme/atlas_design.dart';
import '../../../../../../core/services/atlas_audit.dart';
import '../../../widgets/admin_page_shell.dart';

import 'dart:async';

import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:firebase_auth/firebase_auth.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_map/flutter_map.dart';
import 'package:latlong2/latlong.dart' show LatLng;

class CreateEventPage extends StatefulWidget {
  const CreateEventPage({super.key});
  @override
  State<CreateEventPage> createState() => _CreateEventPageState();
}

class _CreateEventPageState extends State<CreateEventPage>
    with WidgetsBindingObserver {
  static const Color _primary = AtlasColors.primary;

  static const Color _success = AtlasColors.green;
  static const Color _error = AtlasColors.red;
  static const Color _warning = AtlasColors.amber;
  static const List<_EventLocation> _locations = <_EventLocation>[
    _EventLocation(
      id: 'slsu_cc',
      name: 'SLSU-CC',
      latitude: 10.2491970065916,
      longitude: 124.98360520639613,
    ),
    _EventLocation(
      id: 'it_building',
      name: 'IT Building',
      latitude: 10.248995249201096,
      longitude: 124.98235221332436,
    ),
    _EventLocation(id: 'custom', name: 'Custom Location', isCustom: true),
  ];
  final GlobalKey<FormState> _formKey = GlobalKey<FormState>();

  final FirebaseAuth _auth = FirebaseAuth.instance;
  final FirebaseFirestore _firestore = FirebaseFirestore.instance;
  final ScrollController _scrollController = ScrollController();

  final TextEditingController _eventNameController = TextEditingController();
  final TextEditingController _descriptionController = TextEditingController();
  final TextEditingController _customLocationController =
      TextEditingController();
  final TextEditingController _latitudeController = TextEditingController();
  final TextEditingController _longitudeController = TextEditingController();
  final TextEditingController _radiusController = TextEditingController();
  final TextEditingController _pointsController = TextEditingController();
  final FocusNode _eventNameFocus = FocusNode();
  final FocusNode _descriptionFocus = FocusNode();
  final FocusNode _dateFocus = FocusNode();
  final FocusNode _startTimeFocus = FocusNode();
  final FocusNode _locationFocus = FocusNode();
  final FocusNode _customLocationFocus = FocusNode();
  final FocusNode _radiusFocus = FocusNode();
  final FocusNode _pointsFocus = FocusNode();
  String? _selectedLocationId;
  DateTime? _selectedDate;
  TimeOfDay? _selectedStartTime;
  bool _isBusy = false;
  List<FocusNode> get _focusNodes => <FocusNode>[
    _eventNameFocus,
    _descriptionFocus,
    _dateFocus,
    _startTimeFocus,
    _locationFocus,
    _customLocationFocus,
    _radiusFocus,
    _pointsFocus,
  ];
  bool get _isCustomLocation => _selectedLocationId == 'custom';
  _EventLocation? get _selectedLocation {
    for (final location in _locations) {
      if (location.id == _selectedLocationId) {
        return location;
      }
    }
    return null;
  }

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    for (final node in _focusNodes) {
      node.addListener(_refreshFocus);
    }
    unawaited(_showPhoneNavigationBar());
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.resumed) {
      unawaited(_showPhoneNavigationBar());
    }
  }

  @override
  void didChangeMetrics() {
    super.didChangeMetrics();
    Future<void>.delayed(const Duration(milliseconds: 700), () {
      if (mounted) {
        unawaited(_showPhoneNavigationBar());
      }
    });
  }

  void _refreshFocus() {
    if (mounted) {
      setState(() {});
    }
  }

  Future<void> _showPhoneNavigationBar() async {
    return AtlasOperation.run(() async {
      final atlasAttempt = AtlasOperation.current;

      await SystemChrome.setEnabledSystemUIMode(SystemUiMode.edgeToEdge);
      atlasAttempt?.check();
    });
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    _scrollController.dispose();
    _eventNameController.dispose();
    _descriptionController.dispose();
    _customLocationController.dispose();
    _latitudeController.dispose();
    _longitudeController.dispose();
    _radiusController.dispose();
    _pointsController.dispose();
    for (final node in _focusNodes) {
      node
        ..removeListener(_refreshFocus)
        ..dispose();
    }
    super.dispose();
  }

  void _selectLocation(String? locationId) {
    if (locationId == null || _isBusy) {
      return;
    }
    final location = _locations.firstWhere((item) => item.id == locationId);
    final previousLocationId = _selectedLocationId;
    setState(() {
      _selectedLocationId = locationId;
      if (!location.isCustom) {
        _latitudeController.text = location.latitude!.toStringAsFixed(12);
        _longitudeController.text = location.longitude!.toStringAsFixed(12);
      } else if (locationId != previousLocationId) {
        _latitudeController.clear();
        _longitudeController.clear();
      }
    });
    if (location.isCustom) {
      unawaited(_pickCustomLocation());
    }
  }

  Future<void> _pickCustomLocation() async {
    return AtlasOperation.run(() async {
      final atlasAttempt = AtlasOperation.current;

      if (_isBusy) {
        return;
      }
      FocusManager.instance.primaryFocus?.unfocus();
      final latitude = double.tryParse(_latitudeController.text);
      final longitude = double.tryParse(_longitudeController.text);
      final valid =
          latitude != null &&
          longitude != null &&
          latitude.isFinite &&
          longitude.isFinite &&
          latitude.abs() <= 90 &&
          longitude.abs() <= 180;
      LatLng? selected = valid ? LatLng(latitude, longitude) : null;
      final initial = selected ?? const LatLng(10.249197, 124.983605);
      final point = await showDialog<LatLng>(
        context: context,
        barrierDismissible: false,
        barrierColor: Colors.black.withValues(alpha: .32),
        builder: (dialogContext) => StatefulBuilder(
          builder: (context, update) => AtlasDialog(
            backgroundColor: Colors.white,
            surfaceTintColor: Colors.transparent,
            insetPadding: const EdgeInsets.all(20),
            shape: RoundedRectangleBorder(
              borderRadius: BorderRadius.circular(20),
            ),
            child: ConstrainedBox(
              constraints: const BoxConstraints(maxWidth: 650),
              child: Padding(
                padding: const EdgeInsets.all(18),
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Text(
                      'SELECT LOCATION',
                      style: AtlasText.outfit(
                        fontSize: 21,
                        fontWeight: FontWeight.w600,
                        color: _primary,
                      ),
                    ),
                    const SizedBox(height: 8),
                    Text(
                      'Tap the map to place the event location. Drag to move and pinch to zoom.',
                      textAlign: TextAlign.center,
                      style: AtlasText.poppins(fontSize: 12.5),
                    ),
                    const SizedBox(height: 12),
                    SizedBox(
                      height: MediaQuery.sizeOf(context).height * 0.45,
                      child: ClipRRect(
                        borderRadius: BorderRadius.circular(12),
                        child: FlutterMap(
                          options: MapOptions(
                            initialCenter: initial,
                            initialZoom: 17,
                            onTap: (_, position) =>
                                update(() => selected = position),
                          ),
                          children: [
                            TileLayer(
                              urlTemplate:
                                  'https://tile.openstreetmap.org/{z}/{x}/{y}.png',
                              userAgentPackageName: 'com.inc.atlas',
                            ),
                            if (selected != null)
                              MarkerLayer(
                                markers: [
                                  Marker(
                                    point: selected!,
                                    width: 44,
                                    height: 44,
                                    alignment: Alignment.topCenter,
                                    child: const AtlasIcon(
                                      AtlasIcons.location_pin,
                                      color: _primary,
                                      size: 44,
                                    ),
                                  ),
                                ],
                              ),
                            Align(
                              alignment: Alignment.bottomRight,
                              child: ColoredBox(
                                color: Colors.white,
                                child: Padding(
                                  padding: EdgeInsets.all(4),
                                  child: Text(
                                    '© OpenStreetMap contributors',
                                    style: AtlasText.poppins(fontSize: 10),
                                  ),
                                ),
                              ),
                            ),
                          ],
                        ),
                      ),
                    ),
                    const SizedBox(height: 10),
                    Text(
                      selected == null
                          ? 'No point selected.'
                          : '${selected!.latitude.toStringAsFixed(6)}, ${selected!.longitude.toStringAsFixed(6)}',
                      style: AtlasText.poppins(fontSize: 12.5),
                    ),
                    const SizedBox(height: 12),
                    Row(
                      children: [
                        Expanded(
                          child: OutlinedButton(
                            style: OutlinedButton.styleFrom(
                              foregroundColor: _primary,
                              minimumSize: const Size.fromHeight(48),
                              shape: RoundedRectangleBorder(
                                borderRadius: BorderRadius.circular(12),
                              ),
                            ),
                            onPressed: () => Navigator.pop(dialogContext),
                            child: Text(
                              'CANCEL',
                              style: AtlasText.outfit(
                                fontSize: 10.5,
                                fontWeight: FontWeight.w700,
                              ),
                            ),
                          ),
                        ),
                        const SizedBox(width: 10),
                        Expanded(
                          child: AtlasActionShell(
                            child: FilledButton(
                              style: FilledButton.styleFrom(
                                backgroundColor: _primary,
                                foregroundColor: Colors.white,
                                minimumSize: const Size.fromHeight(48),
                                shape: RoundedRectangleBorder(
                                  borderRadius: BorderRadius.circular(12),
                                ),
                              ),
                              onPressed: selected == null
                                  ? null
                                  : () =>
                                        Navigator.pop(dialogContext, selected),
                              child: Text(
                                'CONFIRM',
                                style: AtlasText.outfit(
                                  fontSize: 10.5,
                                  fontWeight: FontWeight.w700,
                                ),
                              ),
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
        ),
      );
      atlasAttempt?.check();
      if (!mounted || point == null) {
        return;
      }
      setState(() {
        _latitudeController.text = point.latitude.toStringAsFixed(12);
        _longitudeController.text = point.longitude.toStringAsFixed(12);
      });
      _customLocationFocus.requestFocus();
    });
  }

  Future<void> _pickDate() async {
    return AtlasOperation.run(() async {
      final atlasAttempt = AtlasOperation.current;

      if (_isBusy) {
        return;
      }
      FocusManager.instance.primaryFocus?.unfocus();
      _dateFocus.requestFocus();
      final DateTime now = DateTime.now();
      final DateTime? selected = await showDatePicker(
        context: context,
        initialDate: _selectedDate ?? now,
        firstDate: DateTime(now.year, now.month, now.day),
        lastDate: DateTime(now.year + 5),
        helpText: 'SELECT EVENT DATE',
        confirmText: 'SELECT',
        cancelText: 'CANCEL',
        builder: (context, child) {
          return Theme(
            data: Theme.of(context).copyWith(
              colorScheme: const ColorScheme.light(
                primary: _primary,
                onPrimary: Colors.white,
                surface: Colors.white,
                onSurface: AtlasColors.text,
              ),
              textTheme: AtlasText.poppinsTextTheme(),
            ),
            child: child!,
          );
        },
      );
      atlasAttempt?.check();
      _dateFocus.unfocus();
      if (selected == null || !mounted) {
        return;
      }
      setState(() {
        _selectedDate = DateTime(selected.year, selected.month, selected.day);
      });
    });
  }

  Future<void> _pickStartTime() async {
    return AtlasOperation.run(() async {
      final atlasAttempt = AtlasOperation.current;

      if (_isBusy) {
        return;
      }
      FocusManager.instance.primaryFocus?.unfocus();
      _startTimeFocus.requestFocus();
      final TimeOfDay? selected = await showTimePicker(
        context: context,
        initialTime: _selectedStartTime ?? TimeOfDay.now(),
        helpText: 'SELECT START TIME',
        confirmText: 'SELECT',
        cancelText: 'CANCEL',
        builder: (context, child) {
          return Theme(
            data: Theme.of(context).copyWith(
              colorScheme: const ColorScheme.light(
                primary: _primary,
                onPrimary: Colors.white,
                surface: Colors.white,
                onSurface: AtlasColors.text,
              ),
              textTheme: AtlasText.poppinsTextTheme(),
            ),
            child: child!,
          );
        },
      );
      atlasAttempt?.check();
      _startTimeFocus.unfocus();
      if (selected == null || !mounted) {
        return;
      }
      setState(() {
        _selectedStartTime = selected;
      });
    });
  }

  String _formatDate(DateTime date) {
    const List<String> months = <String>[
      'January',
      'February',
      'March',
      'April',
      'May',
      'June',
      'July',
      'August',
      'September',
      'October',
      'November',
      'December',
    ];
    return '${months[date.month - 1]} ${date.day}, ${date.year}';
  }

  String _formatTime(TimeOfDay time) {
    final int hour = time.hourOfPeriod == 0 ? 12 : time.hourOfPeriod;
    final String minute = time.minute.toString().padLeft(2, '0');
    final String period = time.period == DayPeriod.am ? 'AM' : 'PM';
    return '$hour:$minute $period';
  }

  DateTime _combineDateAndTime() {
    return DateTime(
      _selectedDate!.year,
      _selectedDate!.month,
      _selectedDate!.day,
      _selectedStartTime!.hour,
      _selectedStartTime!.minute,
    );
  }

  String? _requiredValidator(String? value) {
    if (value == null || value.trim().isEmpty) {
      return 'This field is required.';
    }
    return null;
  }

  String? _validateLatitude(String? value) {
    if (value == null || value.trim().isEmpty) {
      return 'Latitude is required.';
    }
    final double? latitude = double.tryParse(value.trim());
    if (latitude == null || !latitude.isFinite) {
      return 'Enter a valid latitude.';
    }
    if (latitude < -90 || latitude > 90) {
      return 'Latitude must be between -90 and 90.';
    }
    return null;
  }

  String? _validateLongitude(String? value) {
    if (value == null || value.trim().isEmpty) {
      return 'Longitude is required.';
    }
    final double? longitude = double.tryParse(value.trim());
    if (longitude == null || !longitude.isFinite) {
      return 'Enter a valid longitude.';
    }
    if (longitude < -180 || longitude > 180) {
      return 'Longitude must be between -180 and 180.';
    }
    return null;
  }

  String? _validateRadius(String? value) {
    if (value == null || value.trim().isEmpty) {
      return 'Radius is required.';
    }
    final double? radius = double.tryParse(value.trim());
    if (radius == null || !radius.isFinite) {
      return 'Enter a valid radius.';
    }
    if (radius <= 0) {
      return 'Radius must be greater than zero.';
    }
    if (radius > 5000) {
      return 'Radius cannot exceed 5,000 meters.';
    }
    return null;
  }

  String? _validatePoints(String? value) {
    if (value == null || value.trim().isEmpty) {
      return 'Points per signature are required.';
    }
    final int? points = int.tryParse(value.trim());
    if (points == null) {
      return 'Enter a valid whole number.';
    }
    if (points <= 0) {
      return 'Points must be greater than zero.';
    }
    return null;
  }

  Future<void> _createEvent() async {
    return AtlasOperation.run(() async {
      final atlasAttempt = AtlasOperation.current;

      if (_isBusy) {
        return;
      }
      FocusManager.instance.primaryFocus?.unfocus();
      final bool formIsValid = _formKey.currentState?.validate() ?? false;
      if (!formIsValid) {
        _showFloatingMessage(
          type: _MessageType.error,
          title: 'Check the form',
          message: 'Complete the required fields and correct any errors.',
        );
        return;
      }
      if (_selectedDate == null) {
        _showFloatingMessage(
          type: _MessageType.error,
          title: 'Date required',
          message: 'Select the event date before continuing.',
        );
        return;
      }
      if (_selectedStartTime == null) {
        _showFloatingMessage(
          type: _MessageType.error,
          title: 'Start time required',
          message: 'Select the event start time before continuing.',
        );
        return;
      }
      final _EventLocation? location = _selectedLocation;
      if (location == null) {
        _showFloatingMessage(
          type: _MessageType.error,
          title: 'Location required',
          message: 'Select the location of the event.',
        );
        return;
      }
      if (_validateLatitude(_latitudeController.text) != null ||
          _validateLongitude(_longitudeController.text) != null) {
        _showFloatingMessage(
          type: _MessageType.error,
          title: 'Location required',
          message:
              'Select a preset location or choose a valid point on the map.',
        );
        return;
      }
      final DateTime startTime = _combineDateAndTime();
      if (!startTime.isAfter(DateTime.now())) {
        _showFloatingMessage(
          type: _MessageType.error,
          title: 'Invalid schedule',
          message: 'The event start time must be in the future.',
        );
        return;
      }
      final String locationName = location.isCustom
          ? _customLocationController.text.trim()
          : location.name;
      final bool? confirmed = await _showConfirmationDialog(
        eventName: _eventNameController.text.trim(),
        locationName: locationName,
      );
      atlasAttempt?.check();
      if (confirmed != true || !mounted) {
        return;
      }
      setState(() {
        _isBusy = true;
      });
      try {
        final uid = _auth.currentUser?.uid;
        if (uid == null) {
          throw StateError('Please sign in again.');
        }
        final date = DateTime(
          _selectedDate!.year,
          _selectedDate!.month,
          _selectedDate!.day,
        );
        final latitude = double.parse(_latitudeController.text.trim());
        final longitude = double.parse(_longitudeController.text.trim());
        final radius = double.parse(_radiusController.text.trim());
        final points = int.parse(_pointsController.text.trim());
        if (startTime.isBefore(DateTime.now()) ||
            !latitude.isFinite ||
            !longitude.isFinite ||
            latitude < -90 ||
            latitude > 90 ||
            longitude < -180 ||
            longitude > 180 ||
            radius <= 0 ||
            radius > 5000 ||
            points <= 0) {
          throw const FormatException(
            'Check the event date and location values.',
          );
        }
        final auditActor = await AtlasAudit.actor(_firestore, uid);
        atlasAttempt?.check();
        final ref = _firestore.collection('events').doc();
        atlasAttempt?.check();
        final eventPayload = <String, dynamic>{
          'eventId': ref.id,
          'eventName': _eventNameController.text.trim(),
          'description': _descriptionController.text.trim().isEmpty
              ? 'N/A'
              : _descriptionController.text.trim(),
          'date': Timestamp.fromDate(date),
          'startTime': Timestamp.fromDate(startTime),
          'locationType': location.isCustom ? 'custom' : 'preset',
          'locationName': locationName,
          'latitude': latitude,
          'longitude': longitude,
          'radiusMeters': radius,
          'pointsPerSignature': points,
          'status': 'upcoming',
          'attendancePhase': 'waiting',
          'noSignOut': false,
          'attendanceFinalized': false,
          'signInCutoff': null,
          'outStart': null,
          'eventClosedAt': null,
          'present': 0,
          'absent': 0,
          'inOnly': 0,
          'outOnly': 0,
          'excused': 0,
          'totalServicePoints': 0,
          'attendanceCount': 0,
          'createdBy': uid,
          'createdAt': FieldValue.serverTimestamp(),
          'updatedAt': FieldValue.serverTimestamp(),
        };
        atlasAttempt?.check();
        final auditPayload = <String, dynamic>{
          ...auditActor,
          'action':
              'Created event “${_eventNameController.text.trim()}” '
              'scheduled for ${AtlasAudit.value(Timestamp.fromDate(startTime))} '
              'at “$locationName”.',
          'actionType': 'eventCreated',
          'eventId': ref.id,
          'performedBy': uid,
          'createdAt': FieldValue.serverTimestamp(),
        };
        atlasAttempt?.check();
        final createdCode = await AtlasOperation.wait(
          AtlasEventCodes.create(
            db: _firestore,
            reference: ref,
            event: eventPayload,
            auditReference: _firestore.collection('audit_logs').doc(),
            audit: auditPayload,
          ),
          atlasAttempt,
        );
        atlasAttempt?.check();
        if (!mounted) {
          return;
        }
        setState(() {
          _isBusy = false;
        });
        _clearForm();
        _showFloatingMessage(
          type: _MessageType.success,
          title: 'Event created',
          message: '$createdCode was created successfully.',
        );
      } on FirebaseException catch (error) {
        if (!mounted) {
          return;
        }
        setState(() {
          _isBusy = false;
        });
        String message = error.message ?? 'The event could not be created.';
        if (error.code == 'unauthenticated') {
          message = 'Your session has expired. Please log in again.';
        } else if (error.code == 'permission-denied') {
          message = 'Only an authorized administrator can create events.';
        } else if (error.code == 'failed-precondition') {
          message =
              error.message ??
              'The event could not be created because a requirement is missing.';
        } else if (error.code == 'deadline-exceeded') {
          message =
              'The request took too long. Check your connection and try again.';
        } else if (error.code == 'unavailable') {
          message =
              'Weak or no internet connection. Check Wi-Fi or mobile data and retry.';
        }
        _showFloatingMessage(
          type: _MessageType.error,
          title: 'Unable to create event',
          message: message,
        );
      } catch (error) {
        if (!mounted) {
          return;
        }
        setState(() {
          _isBusy = false;
        });
        debugPrint('Create event error: $error');
        _showFloatingMessage(
          type: _MessageType.error,
          title: 'Unable to create event',
          message:
              'An unexpected error occurred. Check your connection and try again.',
        );
      }
    });
  }

  void _clearForm() {
    _formKey.currentState?.reset();
    _eventNameController.clear();
    _descriptionController.clear();
    _customLocationController.clear();
    _latitudeController.clear();
    _longitudeController.clear();
    _radiusController.clear();
    _pointsController.clear();
    setState(() {
      _selectedLocationId = null;
      _selectedDate = null;
      _selectedStartTime = null;
    });
  }

  Future<bool?> _showConfirmationDialog({
    required String eventName,
    required String locationName,
  }) {
    return showDialog<bool>(
      context: context,
      barrierDismissible: false,
      barrierColor: Colors.black.withValues(alpha: .32),
      builder: (dialogContext) => _AtlasMessageDialog(
        icon: AtlasIcons.event_available_outlined,
        color: _warning,
        title: 'Create this event?',
        message:
            '$eventName\n\n'
            '${_formatDate(_selectedDate!)} • '
            '${_formatTime(_selectedStartTime!)}\n'
            '$locationName\n\n'
            'Attendance records will be added when students participate '
            'or when the event closes.',
        secondaryLabel: 'CANCEL',
        primaryLabel: 'CREATE',
        onSecondary: () => Navigator.pop(dialogContext, false),
        onPrimary: () => Navigator.pop(dialogContext, true),
      ),
    );
  }

  void _showFloatingMessage({
    required _MessageType type,
    required String title,
    required String message,
  }) {
    final bool successful = type == _MessageType.success;
    unawaited(
      showDialog<void>(
        context: context,
        barrierDismissible: false,
        barrierColor: Colors.black.withValues(alpha: .32),
        builder: (dialogContext) => _AtlasMessageDialog(
          icon: successful
              ? AtlasIcons.check_circle_outline_rounded
              : AtlasIcons.error_outline_rounded,
          color: successful ? _success : _error,
          title: title,
          message: message,
          primaryLabel: 'DONE',
          onPrimary: () => Navigator.pop(dialogContext),
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    return AdminPageShell(
      title: 'CREATE EVENT',
      currentPage: null,
      navigationEnabled: !(_isBusy),
      child: Stack(
        fit: StackFit.expand,
        children: [
          Positioned.fill(
            child: GestureDetector(
              behavior: HitTestBehavior.opaque,
              onTap: () => FocusManager.instance.primaryFocus?.unfocus(),
              child: _buildContent(),
            ),
          ),
          if (_isBusy) _buildLoadingOverlay(),
        ],
      ),
    );
  }

  Widget _buildContent() {
    return SingleChildScrollView(
      controller: _scrollController,
      keyboardDismissBehavior: ScrollViewKeyboardDismissBehavior.onDrag,
      physics: const AlwaysScrollableScrollPhysics(
        parent: ClampingScrollPhysics(),
      ),
      padding: const EdgeInsets.fromLTRB(12, 12, 12, 32),
      child: Center(
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 720),
          child: _buildEventCard(),
        ),
      ),
    );
  }

  Widget _buildEventCard() {
    return _pageCard(
      child: Form(
        key: _formKey,
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: <Widget>[
            Text(
              'CREATE EVENT',
              style: AtlasText.outfit(
                color: _primary,
                fontSize: 18,
                fontWeight: FontWeight.w800,
              ),
            ),
            const SizedBox(height: 7),
            Text(
              'Enter the event schedule, location, geofence radius, '
              'and service points.',
              style: AtlasText.poppins(fontSize: 12, color: AtlasColors.muted),
            ),
            const SizedBox(height: 16),
            const Divider(height: 1, thickness: 1, color: AtlasColors.border),
            const SizedBox(height: 20),
            _textField(
              label: 'EVENT NAME',
              hint: 'Enter event name',
              icon: AtlasIcons.title_rounded,
              controller: _eventNameController,
              focusNode: _eventNameFocus,
              validator: _requiredValidator,
              textCapitalization: TextCapitalization.words,
              onSubmitted: (_) {
                _descriptionFocus.requestFocus();
              },
            ),
            const SizedBox(height: 15),
            _textField(
              label: 'DESCRIPTION',
              hint: 'Optional',
              icon: AtlasIcons.notes_rounded,
              controller: _descriptionController,
              focusNode: _descriptionFocus,
              textCapitalization: TextCapitalization.sentences,
              maxLines: 4,
              maxLength: 100,
              autovalidateMode: AutovalidateMode.onUserInteraction,
              validator: (value) {
                if ((value?.length ?? 0) >= 100) {
                  return 'Description must be fewer than 100 characters.';
                }
                return null;
              },
              textInputAction: TextInputAction.newline,
            ),
            const SizedBox(height: 15),
            _pickerField(
              label: 'EVENT DATE',
              hint: 'Select event date',
              value: _selectedDate == null ? null : _formatDate(_selectedDate!),
              icon: AtlasIcons.calendar_month_outlined,
              focusNode: _dateFocus,
              onTap: _pickDate,
            ),
            const SizedBox(height: 15),
            _pickerField(
              label: 'START TIME',
              hint: 'Select start time',
              value: _selectedStartTime == null
                  ? null
                  : _formatTime(_selectedStartTime!),
              icon: AtlasIcons.schedule_rounded,
              focusNode: _startTimeFocus,
              onTap: _pickStartTime,
            ),
            const SizedBox(height: 15),
            _locationDropdown(),
            if (_isCustomLocation) ...<Widget>[
              const SizedBox(height: 10),
              SizedBox(
                width: double.infinity,
                height: 48,
                child: AtlasActionShell(
                  child: FilledButton.icon(
                    onPressed: _isBusy ? null : _pickCustomLocation,
                    style: FilledButton.styleFrom(
                      backgroundColor: _primary,
                      foregroundColor: Colors.white,
                      padding: const EdgeInsets.symmetric(
                        horizontal: 14,
                        vertical: 13,
                      ),
                      shape: RoundedRectangleBorder(
                        borderRadius: BorderRadius.circular(12),
                      ),
                      textStyle: AtlasText.poppins(
                        fontSize: 12,
                        fontWeight: FontWeight.w600,
                      ),
                    ),
                    icon: const AtlasIcon(AtlasIcons.map_outlined, size: 20),
                    label: const Text('SELECT LOCATION ON MAP'),
                  ),
                ),
              ),
              const SizedBox(height: 15),
              _textField(
                label: 'CUSTOM LOCATION NAME',
                hint: 'Enter location name',
                icon: AtlasIcons.edit_location_alt_outlined,
                controller: _customLocationController,
                focusNode: _customLocationFocus,
                validator: _requiredValidator,
                textCapitalization: TextCapitalization.words,
                onSubmitted: (_) {
                  _radiusFocus.requestFocus();
                },
              ),
            ],
            const SizedBox(height: 15),
            _textField(
              label: 'RADIUS',
              hint: 'Enter allowed radius',
              icon: AtlasIcons.radar_rounded,
              controller: _radiusController,
              focusNode: _radiusFocus,
              validator: _validateRadius,
              keyboardType: const TextInputType.numberWithOptions(
                decimal: true,
              ),
              inputFormatters: <TextInputFormatter>[
                FilteringTextInputFormatter.allow(RegExp(r'^\d*\.?\d*')),
              ],
              suffixText: 'meters',
              onSubmitted: (_) {
                _pointsFocus.requestFocus();
              },
            ),
            const SizedBox(height: 15),
            _textField(
              label: 'POINTS PER SIGNATURE',
              hint: 'Enter service points',
              icon: AtlasIcons.stars_outlined,
              controller: _pointsController,
              focusNode: _pointsFocus,
              validator: _validatePoints,
              keyboardType: TextInputType.number,
              inputFormatters: <TextInputFormatter>[
                FilteringTextInputFormatter.digitsOnly,
              ],
              suffixText: 'points',
              textInputAction: TextInputAction.done,
              onSubmitted: (_) {
                _createEvent();
              },
            ),
            const SizedBox(height: 23),
            _primaryButton(),
          ],
        ),
      ),
    );
  }

  Widget _textField({
    required String label,
    required String hint,
    required IconData icon,
    required TextEditingController controller,
    required FocusNode focusNode,
    String? Function(String?)? validator,
    ValueChanged<String>? onSubmitted,
    TextCapitalization textCapitalization = TextCapitalization.none,
    TextInputAction textInputAction = TextInputAction.next,
    TextInputType? keyboardType,
    List<TextInputFormatter>? inputFormatters,
    int maxLines = 1,
    int? maxLength,
    AutovalidateMode autovalidateMode = AutovalidateMode.disabled,
    bool enabled = true,
    String? suffixText,
  }) {
    final bool focused = focusNode.hasFocus;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: <Widget>[
        _fieldLabel(label),
        const SizedBox(height: 6),
        AnimatedContainer(
          duration: const Duration(milliseconds: 130),
          curve: Curves.easeOut,
          decoration: BoxDecoration(
            borderRadius: BorderRadius.circular(12),
            boxShadow: focused
                ? <BoxShadow>[AtlasShadows.focus]
                : const <BoxShadow>[],
          ),
          child: AtlasFieldShell(
            child: TextFormField(
              controller: controller,
              focusNode: focusNode,
              enabled: enabled && !_isBusy,
              validator: validator,
              autovalidateMode: autovalidateMode,
              onFieldSubmitted: onSubmitted,
              textCapitalization: textCapitalization,
              textInputAction: textInputAction,
              keyboardType: keyboardType,
              inputFormatters: inputFormatters,
              maxLines: maxLines,
              maxLength: maxLength,
              autocorrect: false,
              style: AtlasText.poppins(
                color: AtlasColors.text,
                fontSize: 12,
                fontWeight: FontWeight.w600,
              ),
              decoration: _inputDecoration(
                hint,
                icon,
                focused,
                suffixText: suffixText,
              ),
            ),
          ),
        ),
      ],
    );
  }

  Widget _pickerField({
    required String label,
    required String hint,
    required String? value,
    required IconData icon,
    required FocusNode focusNode,
    required VoidCallback onTap,
  }) {
    final bool focused = focusNode.hasFocus;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: <Widget>[
        _fieldLabel(label),
        const SizedBox(height: 6),
        AnimatedContainer(
          duration: const Duration(milliseconds: 130),
          curve: Curves.easeOut,
          decoration: BoxDecoration(
            borderRadius: BorderRadius.circular(12),
            boxShadow: focused
                ? <BoxShadow>[AtlasShadows.focus]
                : const <BoxShadow>[],
          ),
          child: InkWell(
            onTap: _isBusy ? null : onTap,
            borderRadius: BorderRadius.circular(12),
            child: InputDecorator(
              decoration: _inputDecoration(hint, icon, focused).copyWith(
                suffixIcon: const AtlasIcon(
                  AtlasIcons.keyboard_arrow_down_rounded,
                  color: _primary,
                ),
              ),
              child: Text(
                value ?? hint,
                style: AtlasText.poppins(
                  color: value == null ? AtlasColors.muted : AtlasColors.text,
                  fontSize: 12,
                ),
              ),
            ),
          ),
        ),
      ],
    );
  }

  Widget _locationDropdown() {
    final bool focused = _locationFocus.hasFocus;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: <Widget>[
        _fieldLabel('LOCATION'),
        const SizedBox(height: 6),
        AnimatedContainer(
          duration: const Duration(milliseconds: 130),
          curve: Curves.easeOut,
          decoration: BoxDecoration(
            borderRadius: BorderRadius.circular(12),
            boxShadow: focused
                ? <BoxShadow>[AtlasShadows.focus]
                : const <BoxShadow>[],
          ),
          child: AtlasFieldShell(
            child: DropdownButtonFormField<String>(
              initialValue: _selectedLocationId,
              focusNode: _locationFocus,
              isExpanded: true,
              validator: (value) {
                if (value == null) {
                  return 'Location is required.';
                }
                return null;
              },
              onChanged: _isBusy ? null : _selectLocation,
              icon: const AtlasIcon(
                AtlasIcons.keyboard_arrow_down_rounded,
                color: _primary,
              ),
              decoration: _inputDecoration(
                'Select event location',
                AtlasIcons.place_outlined,
                focused,
              ),
              dropdownColor: Colors.white,
              style: AtlasText.poppins(
                color: AtlasColors.text,
                fontSize: 12,
                fontWeight: FontWeight.w600,
              ),
              items: _locations.map((location) {
                return DropdownMenuItem<String>(
                  value: location.id,
                  child: Text(location.name, overflow: TextOverflow.ellipsis),
                );
              }).toList(),
            ),
          ),
        ),
      ],
    );
  }

  InputDecoration _inputDecoration(
    String hint,
    IconData icon,
    bool focused, {
    String? suffixText,
  }) {
    return InputDecoration(
      hintText: hint,
      suffixText: suffixText,
      suffixStyle: AtlasText.poppins(
        color: AtlasColors.muted,
        fontSize: 12,
        fontWeight: FontWeight.w500,
      ),
      hintStyle: AtlasText.poppins(
        color: AtlasColors.muted,
        fontSize: 12,
        fontWeight: FontWeight.w600,
      ),
      prefixIcon: AtlasIcon(icon, color: _primary, size: 19),
      filled: true,
      fillColor: Colors.white,
      contentPadding: const EdgeInsets.symmetric(horizontal: 14, vertical: 13),
      border: _fieldBorder(AtlasColors.border, 1),
      enabledBorder: _fieldBorder(AtlasColors.border, 1),
      disabledBorder: _fieldBorder(AtlasColors.border, 1),
      focusedBorder: OutlineInputBorder(
        borderRadius: BorderRadius.circular(12),
        borderSide: const BorderSide(color: AtlasColors.lightBlue, width: 1.6),
      ),
      errorBorder: _fieldBorder(_error, 1),
      focusedErrorBorder: _fieldBorder(_error, 2),
      errorStyle: AtlasText.poppins(color: _error, fontSize: 12),
    );
  }

  OutlineInputBorder _fieldBorder(Color color, double width) {
    return OutlineInputBorder(
      borderRadius: BorderRadius.circular(12),
      borderSide: BorderSide(color: color, width: width),
    );
  }

  Widget _fieldLabel(String text) {
    return Text(
      text,
      style: AtlasText.outfit(
        color: AtlasColors.text,
        fontSize: 12,
        fontWeight: FontWeight.w700,
        letterSpacing: 0.65,
      ),
    );
  }

  Widget _pageCard({required Widget child}) {
    return Container(
      width: double.infinity,
      padding: const EdgeInsets.fromLTRB(22, 23, 22, 28),
      decoration: BoxDecoration(
        color: Colors.white,
        borderRadius: BorderRadius.circular(20),
        boxShadow: <BoxShadow>[AtlasShadows.surface],
      ),
      child: child,
    );
  }

  Widget _primaryButton() {
    return SizedBox(
      width: double.infinity,
      height: 48,
      child: AtlasActionShell(
        child: FilledButton.icon(
          onPressed: _isBusy ? null : _createEvent,
          style: FilledButton.styleFrom(
            backgroundColor: _primary,
            foregroundColor: Colors.white,
            disabledBackgroundColor: _primary.withValues(alpha: 0.50),
            shape: RoundedRectangleBorder(
              borderRadius: BorderRadius.circular(12),
            ),
          ),
          icon: const AtlasIcon(
            AtlasIcons.add_circle_outline_rounded,
            size: 19,
          ),
          label: Text(
            'CREATE EVENT',
            style: AtlasText.outfit(
              fontSize: 10.5,
              fontWeight: FontWeight.w700,
              letterSpacing: 0.5,
            ),
          ),
        ),
      ),
    );
  }

  Widget _buildLoadingOverlay() {
    return AtlasDismissibleLayer(
      child: Positioned.fill(
        child: ColoredBox(
          color: Colors.black.withValues(alpha: .32),
          child: const Center(
            child: PopScope(
              canPop: false,
              child: _AtlasMessageDialog(
                icon: AtlasIcons.event_available_outlined,
                color: _primary,
                title: 'Creating event',
                message:
                    'ATLAS is saving the event details and attendance settings.',
                showProgress: true,
              ),
            ),
          ),
        ),
      ),
    );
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
  final Color primaryColor = AtlasColors.primary;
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

class _EventLocation {
  const _EventLocation({
    required this.id,
    required this.name,
    this.latitude,
    this.longitude,
    this.isCustom = false,
  });
  final String id;
  final String name;
  final double? latitude;
  final double? longitude;
  final bool isCustom;
}

enum _MessageType { success, error }

// Keep the top shadow out of the white Android system navigation area.
