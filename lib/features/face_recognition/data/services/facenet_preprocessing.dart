import 'dart:math' as math;
import 'package:image/image.dart' as img;
import '../../../../core/services/atlas_face_model.dart';

/// Matches the pinned source's RGB crop -> bilinear 160x160 -> StandardizeOp.
/// Do not substitute ArcFace's 112x112 anchors for this model's input contract.
class FaceNetPreprocessing {
  static img.Image crop(
    img.Image image, {
    required double left,
    required double top,
    required double right,
    required double bottom,
  }) {
    if (![left, top, right, bottom].every((v) => v.isFinite) ||
        right <= left ||
        bottom <= top ||
        right <= 0 ||
        bottom <= 0 ||
        left >= image.width ||
        top >= image.height) {
      throw ArgumentError('The face bounds are invalid.');
    }
    final l = left.floor().clamp(0, image.width - 1).toInt();
    final t = top.floor().clamp(0, image.height - 1).toInt();
    final r = right.ceil().clamp(0, image.width).toInt();
    final b = bottom.ceil().clamp(0, image.height).toInt();
    if (r <= l || b <= t) {
      throw ArgumentError('The face is outside the image.');
    }
    return img.copyCrop(image, x: l, y: t, width: r - l, height: b - t);
  }

  static List<List<List<List<double>>>> input(img.Image face) {
    final resized = img.copyResize(
      face,
      width: AtlasFaceModel.inputSize,
      height: AtlasFaceModel.inputSize,
      interpolation: img.Interpolation.linear,
    );
    const count = AtlasFaceModel.inputSize * AtlasFaceModel.inputSize * 3;
    var total = 0.0;
    for (final pixel in resized) {
      total += pixel.r.toDouble() + pixel.g.toDouble() + pixel.b.toDouble();
    }
    final mean = total / count;
    var variance = 0.0;
    for (final pixel in resized) {
      for (final value in [pixel.r, pixel.g, pixel.b]) {
        final delta = value.toDouble() - mean;
        variance += delta * delta;
      }
    }
    final divisor = math.max(math.sqrt(variance / count), 1 / math.sqrt(count));
    return [
      List.generate(
        AtlasFaceModel.inputSize,
        (y) => List.generate(AtlasFaceModel.inputSize, (x) {
          final pixel = resized.getPixel(x, y);
          return [
            (pixel.r.toDouble() - mean) / divisor,
            (pixel.g.toDouble() - mean) / divisor,
            (pixel.b.toDouble() - mean) / divisor,
          ];
        }),
      ),
    ];
  }
}
