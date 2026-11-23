import 'dart:io';
import 'dart:ui';

import 'package:atlas/features/face_recognition/data/services/mobile_facenet_service.dart';
import 'package:atlas/features/face_recognition/presentation/widgets/face_capture_guide.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:image/image.dart' as img;

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test('head contour includes center and excludes rectangular corners', () {
    const bounds = Rect.fromLTWH(0, 0, 200, 260);
    final path = FaceCaptureGeometry.outlinePath(bounds);
    expect(path.contains(bounds.center), true);
    expect(path.contains(const Offset(2, 2)), false);
    expect(path.contains(const Offset(10, 250)), false);
    expect(path.contains(const Offset(190, 250)), false);
    expect(path.contains(const Offset(100, 250)), true);
  });

  test(
    'processing crop preserves real pixels instead of a gray silhouette',
    () async {
      final temp = await Directory.systemTemp.createTemp('atlas-outline-');
      try {
        final source = img.Image(width: 240, height: 320, numChannels: 3);
        for (var y = 0; y < source.height; y++) {
          for (var x = 0; x < source.width; x++) {
            source.setPixelRgb(x, y, x % 251, y % 251, 19);
          }
        }
        final file = File('${temp.path}/source.png');
        await file.writeAsBytes(img.encodePng(source));
        const viewport = Size(240, 320);
        final result = await cropImageToFaceGuide(
          NormalizedFaceImage(
            path: file.path,
            width: 240,
            height: 320,
            brightness: 100,
            sharpness: 100,
          ),
          viewport,
        );
        final crop = img.decodeImage(await File(result.path).readAsBytes())!;
        for (final pixel in crop) {
          expect(pixel.b.toInt(), 19);
        }
      } finally {
        await temp.delete(recursive: true);
      }
    },
  );
}
