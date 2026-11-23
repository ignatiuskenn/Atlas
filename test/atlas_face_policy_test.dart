import 'package:atlas/core/services/atlas_face_policy.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  test('missing policy retains the shipped defaults', () {
    expect(AtlasFacePolicy.parse({}), AtlasFacePolicy.defaults);
  });

  test('numeric policy fields are independent; zero only disables liveness', () {
    final p = AtlasFacePolicy.parse({
      'attendanceMatchThreshold': 0.8,
      'duplicateFaceThreshold': 0.96,
      'livenessThreshold': 0,
      'enrollmentConsistencyThreshold': 0.78,
      'liveSampleConsistencyThreshold': 0.79,
    });
    expect(p['attendanceMatchThreshold'], 0.8);
    expect(p['duplicateFaceThreshold'], 0.96);
    expect(p['livenessThreshold'], 0.0);
    expect(p['enrollmentConsistencyThreshold'], 0.78);
    expect(p['liveSampleConsistencyThreshold'], 0.79);
  });

  test('invalid manual values use the same attendance fallback as the rules', () {
    for (final invalid in [null, '0.6', 0, -0.1, 1.1, double.nan, double.infinity]) {
      expect(AtlasFacePolicy.parse({'attendanceMatchThreshold': invalid})
          ['attendanceMatchThreshold'], 0.70);
    }
    expect(AtlasFacePolicy.parse({'livenessThreshold': 0.1})
        ['livenessThreshold'], 0.1);
  });
}
