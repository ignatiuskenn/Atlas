import 'dart:convert';
import 'dart:io';
import 'dart:math' as math;
import 'package:image/image.dart' as img;
import 'package:atlas/core/services/atlas_face_model.dart';
import 'package:atlas/features/face_recognition/data/services/facenet_preprocessing.dart';
import 'package:atlas/features/face_recognition/domain/entities/face_enrollment.dart';

void check(bool value, String message) {
  if (!value) {
    throw StateError(message);
  }
}

void main(List<String> arguments) {
  final legacy = List<double>.filled(192, .1);
  final current = List<double>.filled(128, .1);
  check(
    AtlasFaceModel.readable(legacy, 'mobilefacenet', '3.0'),
    'Legacy session must remain readable',
  );
  check(
    !AtlasFaceModel.isCurrent(legacy, 'mobilefacenet', '3.0'),
    'Legacy vectors must not become current',
  );
  check(
    AtlasFaceModel.isCurrent(
      current,
      AtlasFaceModel.name,
      AtlasFaceModel.version,
    ),
    'Current identity rejected',
  );
  check(
    !AtlasFaceModel.isCurrent(current, AtlasFaceModel.name, 'wrong'),
    'Wrong preprocessing version accepted',
  );
  check(
    !AtlasFaceModel.validVector(List<double>.filled(128, 0), 128),
    'Zero vector accepted',
  );
  check(
    !AtlasFaceModel.validVector([...current.take(127), double.nan], 128),
    'NaN vector accepted',
  );
  check(
    !FaceEnrollment(
      embedding: legacy,
      modelName: 'mobilefacenet',
      modelVersion: '3.0',
      consentAt: DateTime.utc(2026),
    ).isValid,
    'Legacy enrollment accepted',
  );
  final image = img.Image(width: 200, height: 240, numChannels: 3);
  for (var y = 0; y < image.height; y++) {
    for (var x = 0; x < image.width; x++) {
      image.setPixelRgb(
        x,
        y,
        (x * 3 + y) % 256,
        (x + y * 2) % 256,
        (x * 2 + y * 5) % 256,
      );
    }
  }
  final crop = FaceNetPreprocessing.crop(
    image,
    left: 20,
    top: 30,
    right: 180,
    bottom: 210,
  );
  check(crop.width == 160 && crop.height == 180, 'Crop boundaries incorrect');
  check(
    crop.getPixel(0, 0).r == image.getPixel(20, 30).r,
    'Crop altered source colors',
  );
  final tensor = FaceNetPreprocessing.input(crop);
  check(
    tensor.length == 1 &&
        tensor[0].length == 160 &&
        tensor[0][0].length == 160 &&
        tensor[0][0][0].length == 3,
    'Invalid tensor shape',
  );
  final values = tensor
      .expand((a) => a)
      .expand((a) => a)
      .expand((a) => a)
      .toList();
  check(values.every((v) => v.isFinite), 'Nonfinite preprocessed pixels');
  final mean = values.reduce((a, b) => a + b) / values.length;
  final variance =
      values.map((v) => v * v).reduce((a, b) => a + b) / values.length;
  check(
    mean.abs() < 1e-8 && (variance - 1).abs() < 1e-8,
    'Incorrect image standardization',
  );
  final flat = FaceNetPreprocessing.input(
    img.Image(width: 80, height: 100, numChannels: 3),
  );
  check(
    flat
        .expand((a) => a)
        .expand((a) => a)
        .expand((a) => a)
        .every((v) => v == 0),
    'Flat-image normalization failed',
  );
  final rgb = img.Image(width: 160, height: 160, numChannels: 3);
  for (final pixel in rgb) {
    pixel.setRgb(255, 0, 128);
  }
  final channels = FaceNetPreprocessing.input(rgb)[0][0][0];
  check(
    channels[0] > 1 && channels[1] < -1 && channels[2].abs() < .01,
    'RGB channels changed',
  );
  if (arguments.isNotEmpty) {
    File(arguments[0]).writeAsStringSync(jsonEncode(tensor));
  }
  stdout.writeln(
    jsonEncode({
      'status': 'passed',
      'preprocessing': 'RGB crop, bilinear resize, per-image standardization',
      'shape': [1, 160, 160, 3],
      'mean': mean,
      'std': math.sqrt(variance),
      'legacyLoginReadable': true,
      'legacyEnrollmentRejected': true,
    }),
  );
}
