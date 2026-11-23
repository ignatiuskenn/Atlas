import 'package:atlas/core/services/atlas_gps_sampling.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  final start = DateTime.utc(2026, 10, 20, 8);
  AtlasGpsReading reading(
    int second, {
    double latitude = 10,
    double longitude = 124,
    double accuracy = 10,
  }) => AtlasGpsReading(
    latitude: latitude,
    longitude: longitude,
    accuracy: accuracy,
    timestamp: start.add(Duration(seconds: second)),
  );
  AtlasGpsReading? select(
    AtlasGpsSampling buffer,
    int second, {
    double accuracy = 50,
    int age = 120,
  }) => buffer.select(
    start.add(Duration(seconds: second)),
    maximumAccuracy: accuracy,
    maximumAge: Duration(seconds: age),
  );

  test('a lone fix or repeated cached timestamp never settles', () {
    final buffer = AtlasGpsSampling(start);
    for (var i = 1; i <= 6; i++) {
      buffer.add(reading(1), start.add(Duration(seconds: i)));
    }
    expect(select(buffer, 6), isNull);
  });

  test('pre-permission fixes and future timestamps cannot participate', () {
    final buffer = AtlasGpsSampling(start);
    expect(buffer.add(reading(-1), start), isFalse);
    expect(buffer.add(reading(2), start), isFalse);
    expect(select(buffer, 5), isNull);
  });

  test('requires distinct readings and settling time; returns a real fix', () {
    final buffer = AtlasGpsSampling(start);
    final points = [
      reading(1),
      reading(2, longitude: 124.00001, accuracy: 7),
      reading(3, longitude: 124.00002, accuracy: 12),
    ];
    for (final point in points) {
      expect(buffer.add(point, point.timestamp), isTrue);
    }
    expect(select(buffer, 3), isNull);
    expect(identical(select(buffer, 4), points[1]), isTrue);
  });

  test(
    'an isolated inside-looking outlier cannot approve a drifting cluster',
    () {
      final buffer = AtlasGpsSampling(start);
      for (final point in [
        reading(1),
        reading(2),
        reading(3, longitude: 124.002),
      ]) {
        buffer.add(point, point.timestamp);
      }
      expect(select(buffer, 5), isNull);
      // A later coherent stream replaces the drifting window.
      for (var i = 4; i <= 8; i++) {
        buffer.add(reading(i), start.add(Duration(seconds: i)));
      }
      expect(select(buffer, 8), isNotNull);
    },
  );

  test('relaxed configured age cannot resurrect expired sampling windows', () {
    final buffer = AtlasGpsSampling(start);
    for (var i = 1; i <= 3; i++) {
      buffer.add(reading(i), start.add(Duration(seconds: i)));
    }
    expect(select(buffer, 30, age: 120), isNull);
    expect(select(buffer, 5, accuracy: 5), isNull);
    expect(select(buffer, 5, age: 1), isNull);
  });

  test('uncertainty requests retry but never extends acceptance radius', () {
    expect(
      AtlasGpsSampling.boundary(distance: 100, radius: 100, accuracy: 25),
      AtlasGpsBoundary.inside,
    );
    expect(
      AtlasGpsSampling.boundary(distance: 115, radius: 100, accuracy: 25),
      AtlasGpsBoundary.uncertain,
    );
    expect(
      AtlasGpsSampling.boundary(distance: 150, radius: 100, accuracy: 25),
      AtlasGpsBoundary.outside,
    );
    expect(
      () => AtlasGpsSampling.boundary(
        distance: double.nan,
        radius: 100,
        accuracy: 25,
      ),
      throwsArgumentError,
    );
  });
}
