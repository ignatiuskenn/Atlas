import 'package:atlas/core/services/atlas_gps_policy.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  final now = DateTime.utc(2026, 10, 19, 9);
  String? check({double accuracy = 10, int age = 0, bool mocked = false}) =>
      AtlasGpsPolicy.rejection(
        latitude: 10,
        longitude: 124,
        accuracy: accuracy,
        timestamp: now.subtract(Duration(seconds: age)),
        mocked: mocked,
        now: now,
      );

  test('mock location fails even with precise, fresh coordinates', () {
    expect(check(mocked: true), contains('simulated'));
    expect(check(), isNull);
  });

  test('uncertainty and age are independent gates', () {
    expect(check(accuracy: 50, age: 30), isNull);
    expect(check(accuracy: 51), contains('uncertainty'));
    expect(check(age: 31), contains('old'));
    expect(check(age: -5), isNull);
    expect(check(age: -6), contains('time'));
    expect(check(accuracy: double.nan), contains('invalid'));
  });

  test('only bounded integer configuration is accepted', () {
    expect(AtlasGpsPolicy.parse({}), AtlasGpsPolicy.defaults);
    expect(
      AtlasGpsPolicy.parse({
        'maximumAccuracyMeters': 20,
        'maximumReadingAgeSeconds': 15,
      }),
      {'maximumAccuracyMeters': 20, 'maximumReadingAgeSeconds': 15},
    );
    for (final v in [0, -1, 101, '20', 20.0, double.nan]) {
      expect(
        AtlasGpsPolicy.parse({
          'maximumAccuracyMeters': v,
        })['maximumAccuracyMeters'],
        50,
      );
    }
    for (final v in [0, -1, 121, '30', 30.0]) {
      expect(
        AtlasGpsPolicy.parse({
          'maximumReadingAgeSeconds': v,
        })['maximumReadingAgeSeconds'],
        30,
      );
    }
  });
}
