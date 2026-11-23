import '../../../../core/services/atlas_face_model.dart';
import 'facenet_preprocessing.dart';
import '../../../../core/services/atlas_face_policy.dart';
import '../../../../core/services/atlas_operation.dart';
import 'dart:io';
import 'dart:math' as math;

import 'package:google_mlkit_face_detection/google_mlkit_face_detection.dart';
import 'package:image/image.dart' as img;
import 'package:tflite_flutter/tflite_flutter.dart';

import '../../domain/entities/face_enrollment.dart';

// Class/file name retained for callers; all new inference uses FaceNet-128.
class MobileFaceNetService {
  static const String modelAsset = AtlasFaceModel.asset;
  static const String modelName = AtlasFaceModel.name;
  static const String modelVersion = AtlasFaceModel.version;
  static const int inputSize = AtlasFaceModel.inputSize;
  static const int expectedEmbeddingSize = AtlasFaceModel.dimension;
  static const int requiredSamples = 2;

  // These remain operator-controlled starting thresholds, not calibrated claims
  // of FaceNet accuracy. Evaluate genuine/impostor scores before rollout.
  static double get enrollmentConsistencyThreshold =>
      AtlasFacePolicy.instance.enrollmentConsistency;
  static double get recognitionThreshold => AtlasFacePolicy.instance.attendance;
  static double get verificationAverageThreshold => recognitionThreshold;
  static double get verificationMinimumThreshold => recognitionThreshold;
  static double get liveSampleConsistencyThreshold =>
      AtlasFacePolicy.instance.liveSampleConsistency;

  Interpreter? _interpreter;

  bool get isInitialized => _interpreter != null;

  Future<void> initialize() async {
    return AtlasOperation.run(() async {
      final atlasAttempt = AtlasOperation.current;

      if (_interpreter != null) {
        return;
      }

      final interpreter = await Interpreter.fromAsset(
        modelAsset,
        options: InterpreterOptions()..threads = 2,
      );
      atlasAttempt?.check();

      final inputShape = interpreter.getInputTensor(0).shape;
      final outputShape = interpreter.getOutputTensor(0).shape;

      if (inputShape.length != 4 ||
          inputShape[0] != 1 ||
          inputShape[1] != inputSize ||
          inputShape[2] != inputSize ||
          inputShape[3] != 3) {
        interpreter.close();
        throw FaceEmbeddingException(
          'Unsupported model input shape: $inputShape. '
          'Expected [1, 160, 160, 3].',
        );
      }

      if (outputShape.length != 2 ||
          outputShape[0] != 1 ||
          outputShape[1] != expectedEmbeddingSize) {
        interpreter.close();
        throw FaceEmbeddingException(
          'Unsupported model output shape: $outputShape. '
          'Expected [1, 128] embedding output.',
        );
      }

      if (interpreter.getInputTensor(0).type.toString().split('.').last !=
              'float32' ||
          interpreter.getOutputTensor(0).type.toString().split('.').last !=
              'float32') {
        interpreter.close();
        throw const FaceEmbeddingException(
          'FaceNet requires float32 input and output.',
        );
      }
      _interpreter = interpreter;
    });
  }

  /// Writes an orientation-normalized PNG. ML Kit and FaceNet must both
  /// use the returned file so their coordinates refer to identical pixels.
  Future<NormalizedFaceImage> normalizeCapturedImage(String sourcePath) async {
    final atlasAttempt = AtlasOperation.current;

    final bytes = await File(sourcePath).readAsBytes();
    atlasAttempt?.check();
    final decoded = img.decodeImage(bytes);

    if (decoded == null) {
      throw const FaceEmbeddingException(
        'The captured camera image could not be decoded.',
      );
    }

    final normalized = img.bakeOrientation(decoded);
    final normalizedPath = '$sourcePath.atlas_normalized.png';

    await File(
      normalizedPath,
    ).writeAsBytes(img.encodePng(normalized), flush: true);
    atlasAttempt?.check();

    return NormalizedFaceImage(
      path: normalizedPath,
      width: normalized.width,
      height: normalized.height,
      brightness: averageBrightness(normalized),
      sharpness: sharpnessScore(normalized),
    );
  }

  Future<List<double>> createEmbedding({
    required String normalizedImagePath,
    required Face face,
  }) async {
    final atlasAttempt = AtlasOperation.current;

    await initialize();
    atlasAttempt?.check();

    final bytes = await File(normalizedImagePath).readAsBytes();
    atlasAttempt?.check();
    final image = img.decodeImage(bytes);

    if (image == null) {
      throw const FaceEmbeddingException(
        'The normalized camera image could not be decoded.',
      );
    }

    final croppedFace = _cropFace(image, face);
    final input = FaceNetPreprocessing.input(croppedFace);

    final output = <List<double>>[
      List<double>.filled(expectedEmbeddingSize, 0),
    ];

    _interpreter!.run(input, output);
    return normalize(output.first);
  }

  Future<String?> validateCapture({
    required Face face,
    required NormalizedFaceImage image,
    double minimumBrightness = 70,
    double maximumBrightness = 195,
    double minimumSharpness = 35,
    bool checkLighting = true,
    bool checkSharpness = true,
  }) async {
    final atlasAttempt = AtlasOperation.current;

    final box = face.boundingBox;

    // Enrollment callers keep their existing defaults. Recognition measures
    // lighting in the live stream and skips sharpness entirely.
    if (checkLighting || checkSharpness) {
      final bytes = await File(image.path).readAsBytes();
      atlasAttempt?.check();
      final decoded = img.decodeImage(bytes);
      if (decoded == null) {
        return 'The camera image could not be checked. Please try again.';
      }
      final faceImage = _cropFace(decoded, face);
      if (checkLighting) {
        final brightness = averageBrightness(faceImage);
        if (brightness < minimumBrightness) {
          return 'Your face is too dark. Move to a well-lit room or face a light source.';
        }
        if (brightness > maximumBrightness) {
          return 'Your face is too bright. Move away from direct light or glare.';
        }
      }
      if (checkSharpness && sharpnessScore(faceImage) < minimumSharpness) {
        return 'The image is blurry. Hold the phone still.';
      }
    }
    if (box.width < 150 || box.height < 150) {
      return 'Move closer to the camera.';
    }

    final centerX = box.left + (box.width / 2);
    final centerY = box.top + (box.height / 2);
    final allowedX = image.width * 0.20;
    final allowedY = image.height * 0.20;

    if ((centerX - image.width / 2).abs() > allowedX ||
        (centerY - image.height / 2).abs() > allowedY) {
      return 'Center your face inside the guide.';
    }

    return null;
  }

  img.Image _cropFace(img.Image image, Face face) {
    final box = face.boundingBox;
    return FaceNetPreprocessing.crop(
      image,
      left: box.left,
      top: box.top,
      right: box.right,
      bottom: box.bottom,
    );
  }

  List<double> averageEmbeddings(List<List<double>> embeddings) {
    if (embeddings.isEmpty) {
      throw const FaceEmbeddingException('No facial samples were captured.');
    }

    if (embeddings.any((item) => item.length != expectedEmbeddingSize)) {
      throw const FaceEmbeddingException(
        'One or more facial samples have an invalid size.',
      );
    }

    final average = List<double>.filled(expectedEmbeddingSize, 0);
    for (final embedding in embeddings) {
      final normalized = normalize(embedding);
      for (var index = 0; index < expectedEmbeddingSize; index++) {
        average[index] += normalized[index];
      }
    }

    for (var index = 0; index < expectedEmbeddingSize; index++) {
      average[index] /= embeddings.length;
    }

    return normalize(average);
  }

  FaceSampleConsistency checkEnrollmentConsistency(List<List<double>> samples) {
    if (samples.length != requiredSamples) {
      return const FaceSampleConsistency(
        accepted: false,
        similarity: 0,
        message: 'Exactly two facial samples are required.',
      );
    }

    final similarity = cosineSimilarity(samples[0], samples[1]);
    return FaceSampleConsistency(
      accepted: similarity >= enrollmentConsistencyThreshold,
      similarity: similarity,
      message: similarity >= enrollmentConsistencyThreshold
          ? 'Facial samples are consistent.'
          : 'The two captures were inconsistent. Please repeat the scan.',
    );
  }

  FaceVerificationResult verifyIdentity({
    required List<List<double>> liveSamples,
    required List<double> storedEmbedding,
  }) {
    if (liveSamples.length != requiredSamples) {
      return const FaceVerificationResult(
        accepted: false,
        averageSimilarity: 0,
        minimumSimilarity: 0,
        liveConsistency: 0,
        scores: <double>[],
        message: 'Exactly two valid facial samples are required.',
      );
    }

    final stored = normalize(storedEmbedding);
    final first = normalize(liveSamples[0]);
    final second = normalize(liveSamples[1]);
    final scores = <double>[
      cosineSimilarity(first, stored),
      cosineSimilarity(second, stored),
    ];
    final average = (scores[0] + scores[1]) / 2;
    final minimum = math.min(scores[0], scores[1]);
    final liveConsistency = cosineSimilarity(first, second);

    final accepted = average >= recognitionThreshold;

    return FaceVerificationResult(
      accepted: accepted,
      averageSimilarity: average,
      minimumSimilarity: minimum,
      liveConsistency: liveConsistency,
      scores: List<double>.unmodifiable(scores),
      message: accepted
          ? 'Identity verified successfully.'
          : 'Your face did not match the registered facial profile.',
    );
  }

  List<double> normalize(List<double> embedding) {
    if (embedding.length != expectedEmbeddingSize ||
        embedding.any((value) => !value.isFinite)) {
      throw const FaceEmbeddingException('The facial embedding is invalid.');
    }

    var squaredSum = 0.0;
    for (final value in embedding) {
      squaredSum += value * value;
    }

    final magnitude = math.sqrt(squaredSum);
    if (magnitude <= 0 || !magnitude.isFinite) {
      throw const FaceEmbeddingException('The facial embedding is invalid.');
    }

    return embedding.map((value) => value / magnitude).toList(growable: false);
  }

  double cosineSimilarity(List<double> first, List<double> second) {
    final normalizedFirst = normalize(first);
    final normalizedSecond = normalize(second);
    var dotProduct = 0.0;

    for (var index = 0; index < expectedEmbeddingSize; index++) {
      dotProduct += normalizedFirst[index] * normalizedSecond[index];
    }

    return dotProduct.clamp(-1.0, 1.0).toDouble();
  }

  double averageBrightness(img.Image image) {
    var total = 0.0;
    var count = 0;
    for (var y = 0; y < image.height; y += 8) {
      for (var x = 0; x < image.width; x += 8) {
        final pixel = image.getPixel(x, y);
        total += 0.299 * pixel.r + 0.587 * pixel.g + 0.114 * pixel.b;
        count++;
      }
    }
    return count == 0 ? 0 : total / count;
  }

  /// Lightweight edge-variance blur score. Higher means sharper.
  double sharpnessScore(img.Image image) {
    final grayscale = img.grayscale(image);
    final values = <double>[];

    for (var y = 1; y < grayscale.height - 1; y += 4) {
      for (var x = 1; x < grayscale.width - 1; x += 4) {
        double luminance(int px, int py) =>
            grayscale.getPixel(px, py).r.toDouble();

        final laplacian =
            (4 * luminance(x, y)) -
            luminance(x - 1, y) -
            luminance(x + 1, y) -
            luminance(x, y - 1) -
            luminance(x, y + 1);
        values.add(laplacian);
      }
    }

    if (values.isEmpty) {
      return 0;
    }
    final mean = values.reduce((a, b) => a + b) / values.length;
    var variance = 0.0;
    for (final value in values) {
      final difference = value - mean;
      variance += difference * difference;
    }
    return variance / values.length;
  }

  FaceEnrollment createEnrollment(List<List<double>> samples) {
    final consistency = checkEnrollmentConsistency(samples);
    if (!consistency.accepted) {
      throw FaceEmbeddingException(consistency.message);
    }

    return FaceEnrollment(
      embedding: averageEmbeddings(samples),
      modelName: modelName,
      modelVersion: modelVersion,
      consentAt: DateTime.now(),
    );
  }

  void dispose() {
    _interpreter?.close();
    _interpreter = null;
  }
}

class NormalizedFaceImage {
  const NormalizedFaceImage({
    required this.path,
    required this.width,
    required this.height,
    required this.brightness,
    required this.sharpness,
  });

  final String path;
  final int width;
  final int height;
  final double brightness;
  final double sharpness;
}

class FaceSampleConsistency {
  const FaceSampleConsistency({
    required this.accepted,
    required this.similarity,
    required this.message,
  });

  final bool accepted;
  final double similarity;
  final String message;
}

class FaceVerificationResult {
  const FaceVerificationResult({
    required this.accepted,
    required this.averageSimilarity,
    required this.minimumSimilarity,
    required this.liveConsistency,
    required this.scores,
    required this.message,
  });

  final bool accepted;
  final double averageSimilarity;
  final double minimumSimilarity;
  final double liveConsistency;
  final List<double> scores;
  final String message;
}

class FaceEmbeddingException implements Exception {
  const FaceEmbeddingException(this.message);

  final String message;

  @override
  String toString() => message;
}
