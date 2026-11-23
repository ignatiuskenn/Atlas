import 'dart:async';
import 'dart:convert';

import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';

/// GPS quality is separate from the event radius. Mock locations are never allowed.
class AtlasGpsPolicy {
  static const double offlineMaximumAccuracyMeters = 100;
  static const defaults = <String, int>{
    'maximumAccuracyMeters': 50,
    'maximumReadingAgeSeconds': 30,
  };
  static const futureTolerance = Duration(seconds: 5);
  static const _cacheKey = 'atlas.locationPolicy.v1';
  static const _storage = FlutterSecureStorage();
  static Map<String, int> _values = Map.of(defaults);
  static Future<void>? _starting;
  static Future<void> _writes = Future<void>.value();
  static StreamSubscription<DocumentSnapshot<Map<String, dynamic>>>?
  _subscription;

  static double get maximumAccuracyMeters =>
      _values['maximumAccuracyMeters']!.toDouble();
  static Duration get maximumAge =>
      Duration(seconds: _values['maximumReadingAgeSeconds']!);

  /// Deliberate guardrails, also enforced by the Firestore rules. Invalid Console
  /// edits fall back to defaults rather than silently disabling quality checks.
  static Map<String, int> parse(Map<String, dynamic> data) => {
    'maximumAccuracyMeters': _integer(data['maximumAccuracyMeters'], 50, 100),
    'maximumReadingAgeSeconds': _integer(
      data['maximumReadingAgeSeconds'],
      30,
      120,
    ),
  };

  static int _integer(Object? value, int fallback, int maximum) {
    return value is int && value >= 1 && value <= maximum
        ? value.toInt()
        : fallback;
  }

  static Future<void> start() => _starting ??= _start();
  static Future<void> _start() async {
    try {
      final raw = await _storage.read(key: _cacheKey);
      if (raw != null) {
        final decoded = jsonDecode(raw);
        if (decoded is Map<String, dynamic>) {
          _values = parse(decoded);
        }
      }
    } catch (_) {
      // A damaged cache must not prevent launch or GPS capture.
    }
    _subscription ??= FirebaseFirestore.instance
        .doc('atlas_settings/location_policy')
        .snapshots(includeMetadataChanges: true)
        .listen(
          (snapshot) {
            if (snapshot.metadata.isFromCache ||
                snapshot.metadata.hasPendingWrites) {
              return;
            }
            _values = parse(snapshot.data() ?? const <String, dynamic>{});
            final encoded = jsonEncode(_values);
            _writes = _writes
                .then((_) => _storage.write(key: _cacheKey, value: encoded))
                .catchError((Object _) {});
          },
          onError: (Object _) {
            // Retain the last usable policy through disconnection.
          },
        );
  }

  static bool isRecent(DateTime timestamp, {DateTime? now}) {
    final age = (now ?? DateTime.now()).toUtc().difference(timestamp.toUtc());
    return age.inMicroseconds >= -futureTolerance.inMicroseconds &&
        age <= maximumAge;
  }

  static String? rejection({
    required double latitude,
    required double longitude,
    required double accuracy,
    required DateTime timestamp,
    required bool mocked,
    DateTime? now,
    double? maximumAcceptedAccuracyMeters,
  }) {
    if (mocked) {
      return 'Mock location detected. Turn off fake-GPS apps and retry.';
    }
    if (!latitude.isFinite ||
        !longitude.isFinite ||
        latitude.abs() > 90 ||
        longitude.abs() > 180 ||
        !accuracy.isFinite ||
        accuracy <= 0) {
      return 'Could not read your location. Check Location settings and retry.';
    }
    if (!isRecent(timestamp, now: now)) {
      return 'The GPS reading is too old. Keep Location on and retry.';
    }
    final accuracyLimit =
        maximumAcceptedAccuracyMeters ?? maximumAccuracyMeters;
    if (accuracy > accuracyLimit) {
      return 'GPS is not accurate enough. Move to an open area and retry.';
    }
    return null;
  }
}
