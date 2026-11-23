import 'dart:async';
import 'dart:convert';

import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';

/// Public numeric policy only. No student identity or biometric data belongs here.
/// One listener per app process; the last valid policy remains usable offline.
class AtlasFacePolicy {
  AtlasFacePolicy._();
  static final instance = AtlasFacePolicy._();
  static const defaults = <String, double>{
    'attendanceMatchThreshold': 0.70,
    'duplicateFaceThreshold': 0.95,
    'livenessThreshold': 0.0,
    'enrollmentConsistencyThreshold': 0.75,
    'liveSampleConsistencyThreshold': 0.75,
  };
  static const _cacheKey = 'atlas.facePolicy.v1';
  static const _storage = FlutterSecureStorage();
  Map<String, double> _values = Map.of(defaults);
  Future<void>? _starting;
  Future<void> _writes = Future<void>.value();
  // Retained for the lifetime of the process, including sign-out and registration.
  StreamSubscription<DocumentSnapshot<Map<String, dynamic>>>? _subscription;

  double get attendance => _values['attendanceMatchThreshold']!;
  double get duplicate => _values['duplicateFaceThreshold']!;
  double get liveness => _values['livenessThreshold']!;
  double get enrollmentConsistency =>
      _values['enrollmentConsistencyThreshold']!;
  double get liveSampleConsistency =>
      _values['liveSampleConsistencyThreshold']!;

  static Map<String, double> parse(Map<String, dynamic> data) => {
    for (final entry in defaults.entries)
      entry.key: _number(
        data[entry.key],
        entry.value,
        allowZero: entry.key == 'livenessThreshold',
      ),
  };

  static double _number(
    Object? value,
    double fallback, {
    required bool allowZero,
  }) {
    if (value is! num ||
        !value.isFinite ||
        value > 1 ||
        (allowZero ? value < 0 : value <= 0)) {
      return fallback;
    }
    return value.toDouble();
  }

  Future<void> start() => _starting ??= _start();

  Future<void> _start() async {
    try {
      final raw = await _storage.read(key: _cacheKey);
      if (raw != null) {
        final decoded = jsonDecode(raw);
        if (decoded is Map<String, dynamic>) {
          _values = parse(decoded);
        }
      }
    } catch (_) {
      // A damaged local policy must not prevent login or offline attendance.
    }
    _subscription ??= FirebaseFirestore.instance
        .doc('atlas_settings/face_policy')
        .snapshots(includeMetadataChanges: true)
        .listen(
          (snapshot) {
            if (snapshot.metadata.hasPendingWrites ||
                snapshot.metadata.isFromCache) {
              return;
            }
            _values = parse(snapshot.data() ?? const <String, dynamic>{});
            final encoded = jsonEncode(_values);
            // Serial writes prevent an older snapshot overwriting a newer disk cache.
            _writes = _writes
                .then((_) => _storage.write(key: _cacheKey, value: encoded))
                .catchError((Object _) {});
          },
          onError: (Object _) {
            // Connectivity and permission failures retain the last working policy.
          },
        );
  }
}
