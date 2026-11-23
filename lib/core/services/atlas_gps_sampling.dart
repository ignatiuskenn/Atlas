import 'dart:math' as math;

/// A real provider reading. Selection never fabricates/averages coordinates.
class AtlasGpsReading {
  const AtlasGpsReading({
    required this.latitude,
    required this.longitude,
    required this.accuracy,
    required this.timestamp,
  });
  final double latitude;
  final double longitude;
  final double accuracy;
  final DateTime timestamp;
}

enum AtlasGpsBoundary { inside, uncertain, outside }

/// Local sampling only: no Firestore reads, writes, or Cloud Functions.
class AtlasGpsSampling {
  AtlasGpsSampling(this.startedAt);
  final DateTime startedAt;
  final List<AtlasGpsReading> _readings = [];
  static const window = Duration(seconds: 12);
  static const settlingTime = Duration(seconds: 4);

  bool add(AtlasGpsReading reading, DateTime now) {
    if (!reading.latitude.isFinite ||
        !reading.longitude.isFinite ||
        reading.latitude.abs() > 90 ||
        reading.longitude.abs() > 180 ||
        !reading.accuracy.isFinite ||
        reading.accuracy <= 0 ||
        reading.timestamp.isBefore(startedAt) ||
        reading.timestamp.isAfter(now) ||
        now.difference(reading.timestamp) > window) {
      return false;
    }
    _readings.removeWhere((p) => now.difference(p.timestamp) > window);
    // A repeated cached fix is not another independent sample.
    if (_readings.any(
      (p) =>
          p.timestamp.difference(reading.timestamp).inMilliseconds.abs() < 750,
    )) {
      return false;
    }
    _readings.add(reading);
    _readings.sort((a, b) => a.timestamp.compareTo(b.timestamp));
    if (_readings.length > 5) {
      _readings.removeAt(0);
    }
    return true;
  }

  AtlasGpsReading? select(
    DateTime now, {
    required double maximumAccuracy,
    required Duration maximumAge,
  }) {
    if (now.difference(startedAt) < settlingTime) {
      return null;
    }
    final points = _readings
        .where(
          (p) =>
              p.accuracy <= maximumAccuracy &&
              !p.timestamp.isAfter(now) &&
              now.difference(p.timestamp) <= maximumAge &&
              now.difference(p.timestamp) <= window,
        )
        .toList();
    if (points.length < 3 ||
        points.last.timestamp.difference(points.first.timestamp) <
            const Duration(seconds: 2)) {
      return null;
    }
    // Conflicting readings must settle; never cherry-pick an inside outlier.
    for (var i = 0; i < points.length; i++) {
      for (var j = i + 1; j < points.length; j++) {
        final a = points[i], b = points[j];
        final allowedSpread = math.max(
          10.0,
          math.min(30.0, (a.accuracy + b.accuracy) / 2),
        );
        if (distance(a.latitude, a.longitude, b.latitude, b.longitude) >
            allowedSpread) {
          return null;
        }
      }
    }
    points.sort((a, b) {
      final accuracyOrder = a.accuracy.compareTo(b.accuracy);
      return accuracyOrder != 0
          ? accuracyOrder
          : b.timestamp.compareTo(a.timestamp);
    });
    return points.first;
  }

  /// Uncertainty can request a retry, but never extends the acceptance radius.
  static AtlasGpsBoundary boundary({
    required double distance,
    required double radius,
    required double accuracy,
  }) {
    if (![distance, radius, accuracy].every((v) => v.isFinite) ||
        distance < 0 ||
        radius <= 0 ||
        accuracy <= 0) {
      throw ArgumentError('Invalid event distance, radius, or GPS accuracy.');
    }
    if (distance <= radius) {
      return AtlasGpsBoundary.inside;
    }
    return distance - accuracy <= radius
        ? AtlasGpsBoundary.uncertain
        : AtlasGpsBoundary.outside;
  }

  static double distance(double lat1, double lon1, double lat2, double lon2) {
    const radians = math.pi / 180;
    final dLat = (lat2 - lat1) * radians;
    final dLon = (lon2 - lon1) * radians;
    final h =
        math.pow(math.sin(dLat / 2), 2) +
        math.cos(lat1 * radians) *
            math.cos(lat2 * radians) *
            math.pow(math.sin(dLon / 2), 2);
    return 6371000 * 2 * math.asin(math.sqrt(h.clamp(0.0, 1.0)));
  }
}
