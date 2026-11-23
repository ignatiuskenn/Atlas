import 'package:atlas/core/services/atlas_face_model.dart';
import 'package:atlas/features/face_recognition/data/services/facenet_preprocessing.dart';
import 'package:atlas/features/face_recognition/data/services/mobile_facenet_service.dart';
import 'package:atlas/features/face_recognition/domain/entities/face_enrollment.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:image/image.dart' as img;

void main() {
  test(
    'new enrollment accepts only the exact FaceNet identity and nonzero 128-D vector',
    () {
      FaceEnrollment face(List<double> values, String model, String revision) =>
          FaceEnrollment(
            embedding: values,
            modelName: model,
            modelVersion: revision,
            consentAt: DateTime.utc(2026),
          );
      final current = List<double>.filled(128, .1);
      expect(
        face(current, AtlasFaceModel.name, AtlasFaceModel.version).isValid,
        isTrue,
      );
      expect(face(current, 'mobilefacenet', '3.0').isValid, isFalse);
      expect(
        face(current, AtlasFaceModel.name, 'different-processing').isValid,
        isFalse,
      );
      expect(
        face(
          List.filled(128, 0),
          AtlasFaceModel.name,
          AtlasFaceModel.version,
        ).isValid,
        isFalse,
      );
      expect(
        face(
          [...current.take(127), double.nan],
          AtlasFaceModel.name,
          AtlasFaceModel.version,
        ).isValid,
        isFalse,
      );
    },
  );

  test(
    'legacy vectors remain readable for login but cannot become current enrollments',
    () {
      final old = List<double>.filled(192, .1);
      expect(AtlasFaceModel.readable(old, 'mobilefacenet', '3.0'), isTrue);
      expect(AtlasFaceModel.isCurrent(old, 'mobilefacenet', '3.0'), isFalse);
      expect(
        AtlasFaceModel.readable(old, 'facenet128', AtlasFaceModel.version),
        isFalse,
      );
      expect(
        AtlasFaceModel.readable(List.filled(128, .1), 'mobilefacenet', '3.0'),
        isFalse,
      );
    },
  );

  test(
    'flat images prewhiten to finite zeros and preserve the 160x160 RGB input contract',
    () {
      final input = FaceNetPreprocessing.input(
        img.Image(width: 200, height: 260, numChannels: 3),
      );
      expect(input.length, 1);
      expect(input[0].length, 160);
      expect(input[0][0].length, 160);
      expect(input[0][0][0].length, 3);
      expect(
        input
            .expand((a) => a)
            .expand((a) => a)
            .expand((a) => a)
            .every((v) => v.isFinite && v == 0),
        isTrue,
      );
    },
  );

  test(
    'RGB prewhitening is image-standardized, not fixed 127.5/128 normalization',
    () {
      final source = img.Image(width: 160, height: 160, numChannels: 3);
      for (var y = 0; y < 160; y++) {
        for (var x = 0; x < 160; x++) {
          source.setPixelRgb(x, y, 255, 0, 128);
        }
      }
      final input = FaceNetPreprocessing.input(source);
      final values = input
          .expand((a) => a)
          .expand((a) => a)
          .expand((a) => a)
          .toList();
      final mean = values.reduce((a, b) => a + b) / values.length;
      final variance =
          values.map((v) => v * v).reduce((a, b) => a + b) / values.length;
      expect(mean, closeTo(0, 1e-8));
      expect(variance, closeTo(1, 1e-8));
      expect(input[0][0][0][0], greaterThan(1));
      expect(input[0][0][0][1], lessThan(-1));
      final cropped = FaceNetPreprocessing.crop(
        source,
        left: 10,
        top: 20,
        right: 70,
        bottom: 100,
      );
      expect([cropped.width, cropped.height], [60, 80]);
      expect(cropped.getPixel(0, 0).r, 255);
      expect(
        () => FaceNetPreprocessing.crop(
          source,
          left: 30,
          top: 20,
          right: 10,
          bottom: 30,
        ),
        throwsArgumentError,
      );
    },
  );

  test('matching L2-normalizes 128-D outputs and refuses 192-D input', () {
    final service = MobileFaceNetService();
    final a = List<double>.filled(128, 0)..[0] = 3;
    final b = List<double>.filled(128, 0)..[0] = 9;
    expect(service.cosineSimilarity(a, b), closeTo(1, 1e-12));
    expect(service.normalize(a)[0], 1);
    expect(
      () => service.normalize(List.filled(192, .1)),
      throwsA(isA<FaceEmbeddingException>()),
    );
  });
}
