import 'dart:typed_data';
import 'dart:ui';
import 'package:atlas/features/face_recognition/data/services/preview_face_lighting.dart';
import 'package:atlas/features/face_recognition/presentation/widgets/face_capture_guide.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  double? sharpness(Uint8List bytes, {int rotation = 0}) =>
      PreviewFaceLighting.sharpness(bytes: bytes, width: 64, height: 64,
          rowStride: 64, pixelStride: 1, bgra: false,
          rotationDegrees: rotation, left: 8, top: 8, right: 56, bottom: 56);

  test('live clarity distinguishes flat frames from fine texture', () {
    expect(sharpness(Uint8List.fromList(List.filled(4096, 128))), 0);
    final texture = Uint8List.fromList(List.generate(4096,
        (i) => ((i % 64 + i ~/ 64).isEven ? 60 : 180)));
    for (final rotation in [0, 90, 180, 270]) {
      expect(sharpness(texture, rotation: rotation), greaterThan(25));
    }
    expect(sharpness(Uint8List(0)), isNull);
  });

  test('enrollment countdown requires continuous observations and resets on movement', () {
    final gate = FaceCaptureHoldGate(minimumObservations: 6,
        maximumDriftRatio: 0.05);
    final t = DateTime.utc(2026);
    const face = Rect.fromLTWH(50, 50, 100, 150);
    for (var i = 0; i < 5; i++) {
      expect(gate.update(face, t.add(Duration(milliseconds: i * 600)), 200), false);
    }
    expect(gate.update(face, t.add(const Duration(seconds: 3)), 200), true);
    expect(gate.update(face.shift(const Offset(20, 0)),
        t.add(const Duration(milliseconds: 3300)), 200), false);
    gate.reset();
    expect(gate.secondsRemaining, 3);
  });

  test('recognition default does not acquire the enrollment-only movement restriction', () {
    final gate = FaceCaptureHoldGate();
    final t = DateTime.utc(2026);
    for (var i = 0; i < 3; i++) {
      expect(gate.update(Rect.fromLTWH(i * 5, 0, 100, 150),
          t.add(Duration(seconds: i)), 200), false);
    }
    expect(gate.update(const Rect.fromLTWH(15, 0, 100, 150),
        t.add(const Duration(seconds: 3)), 200), true);
  });
}
