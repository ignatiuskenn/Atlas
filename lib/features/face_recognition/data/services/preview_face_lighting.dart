import 'dart:typed_data';

/// Samples at most 24 x 24 pixels from the face region of an existing camera
/// buffer. No full-image conversion, JPEG encoding, model, or network request.
class PreviewFaceLighting {
  static double? meanLuminance({
    required Uint8List bytes,
    required int width,
    required int height,
    required int rowStride,
    required int pixelStride,
    required bool bgra,
    required int rotationDegrees,
    required double left,
    required double top,
    required double right,
    required double bottom,
  }) {
    if (width <= 0 ||
        height <= 0 ||
        rowStride <= 0 ||
        pixelStride <= 0 ||
        bytes.isEmpty ||
        !left.isFinite ||
        !top.isFinite ||
        !right.isFinite ||
        !bottom.isFinite) {
      return null;
    }
    final rotation = ((rotationDegrees % 360) + 360) % 360;
    if (!const [0, 90, 180, 270].contains(rotation)) {
      return null;
    }
    final rotatedWidth = rotation == 90 || rotation == 270 ? height : width;
    final rotatedHeight = rotation == 90 || rotation == 270 ? width : height;
    final l = left.clamp(0.0, rotatedWidth.toDouble());
    final t = top.clamp(0.0, rotatedHeight.toDouble());
    final r = right.clamp(0.0, rotatedWidth.toDouble());
    final b = bottom.clamp(0.0, rotatedHeight.toDouble());
    if (r <= l || b <= t || (bgra && pixelStride < 4)) {
      return null;
    }
    var total = 0.0;
    var samples = 0;
    const grid = 24;
    for (var gy = 0; gy < grid; gy++) {
      final v = (t + (gy + .5) * (b - t) / grid).floor();
      for (var gx = 0; gx < grid; gx++) {
        final u = (l + (gx + .5) * (r - l) / grid).floor();
        final int x;
        final int y;
        switch (rotation) {
          case 90:
            x = v;
            y = height - 1 - u;
            break;
          case 180:
            x = width - 1 - u;
            y = height - 1 - v;
            break;
          case 270:
            x = width - 1 - v;
            y = u;
            break;
          default:
            x = u;
            y = v;
        }
        if (x < 0 || x >= width || y < 0 || y >= height) {
          continue;
        }
        final offset = y * rowStride + x * pixelStride;
        if (offset < 0 || offset + (bgra ? 2 : 0) >= bytes.length) {
          continue;
        }
        if (bgra) {
          total +=
              .114 * bytes[offset] +
              .587 * bytes[offset + 1] +
              .299 * bytes[offset + 2];
        } else {
          // Android NV21/YUV420 Y is normally video-range luminance.
          total += ((bytes[offset] - 16) * 255 / 219).clamp(0.0, 255.0);
        }
        samples++;
      }
    }
    return samples < 16 ? null : total / samples;
  }

  /// Variance of the local luminance Laplacian in the live face region.
  /// Samples source pixels directly; no photo, model, or JPEG is needed.
  static double? sharpness({
    required Uint8List bytes,
    required int width,
    required int height,
    required int rowStride,
    required int pixelStride,
    required bool bgra,
    required int rotationDegrees,
    required double left,
    required double top,
    required double right,
    required double bottom,
  }) {
    if (width < 3 ||
        height < 3 ||
        rowStride <= 0 ||
        pixelStride <= 0 ||
        (bgra && pixelStride < 4) ||
        ![left, top, right, bottom].every((v) => v.isFinite)) {
      return null;
    }
    final rotation = ((rotationDegrees % 360) + 360) % 360;
    if (!const [0, 90, 180, 270].contains(rotation)) {
      return null;
    }
    final rw = rotation == 90 || rotation == 270 ? height : width;
    final rh = rotation == 90 || rotation == 270 ? width : height;
    final l = left.clamp(1.0, rw - 2.0), t = top.clamp(1.0, rh - 2.0);
    final r = right.clamp(1.0, rw - 2.0), b = bottom.clamp(1.0, rh - 2.0);
    if (r <= l || b <= t) {
      return null;
    }
    double? pixel(int u, int v) {
      final int x, y;
      switch (rotation) {
        case 90:
          x = v;
          y = height - 1 - u;
          break;
        case 180:
          x = width - 1 - u;
          y = height - 1 - v;
          break;
        case 270:
          x = width - 1 - v;
          y = u;
          break;
        default:
          x = u;
          y = v;
      }
      if (x < 0 || y < 0 || x >= width || y >= height) {
        return null;
      }
      final i = y * rowStride + x * pixelStride;
      if (i < 0 || i + (bgra ? 2 : 0) >= bytes.length) {
        return null;
      }
      return bgra
          ? .114 * bytes[i] + .587 * bytes[i + 1] + .299 * bytes[i + 2]
          : ((bytes[i] - 16) * 255 / 219).clamp(0.0, 255.0).toDouble();
    }

    var count = 0;
    var sum = 0.0, squares = 0.0;
    for (var gy = 0; gy < 32; gy++) {
      final y = (t + (gy + .5) * (b - t) / 32).floor();
      for (var gx = 0; gx < 32; gx++) {
        final x = (l + (gx + .5) * (r - l) / 32).floor();
        final c = pixel(x, y),
            a = pixel(x - 1, y),
            d = pixel(x + 1, y),
            e = pixel(x, y - 1),
            f = pixel(x, y + 1);
        if (c == null || a == null || d == null || e == null || f == null) {
          continue;
        }
        final lap = a + d + e + f - 4 * c;
        sum += lap;
        squares += lap * lap;
        count++;
      }
    }
    if (count < 16) {
      return null;
    }
    final variance = squares / count - (sum / count) * (sum / count);
    return variance < 0 ? 0.0 : variance;
  }
}
