import '../../../../core/services/atlas_face_policy.dart';
import '../../../../core/services/atlas_operation.dart';

import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';

import 'package:passive_liveness/passive_liveness.dart';
import 'package:google_mlkit_face_detection/google_mlkit_face_detection.dart';

class AtlasLivenessService {
  // Zero bypasses the detector entirely. Set a positive value to restore it.
  static double get minimumLiveScore => AtlasFacePolicy.instance.liveness;
  static bool get enabled => minimumLiveScore > 0;
  final _detector = PassiveLivenessDetector();
  bool _ready = false;
  Future<void> verify(String normalizedImagePath, Face face) async {
    final threshold = minimumLiveScore;
    if (threshold <= 0) {
      return;
    }
    return AtlasOperation.run(() async {
      final atlasAttempt = AtlasOperation.current;

      if (!_ready) {
        try {
          await _detector.initialize();
        } catch (error, stack) {
          debugPrint('Liveness initialization failed: $error');
          debugPrintStack(stackTrace: stack);
          throw StateError(
            'The liveness detector could not initialize. Restart the app and try again.',
          );
        }
        _ready = true;
        atlasAttempt?.check();
      }
      // Keep plugin failures separate from a genuine anti-spoof rejection.
      try {
        _detector.resetEma();
        final bytes = await File(normalizedImagePath).readAsBytes();
        atlasAttempt?.check();
        final result = await _detector.detectLivenessFromImageBytes(
          bytes,
          boundingBox: FaceBoundingBox.fromRect(face.boundingBox),
          threshold: threshold,
        );
        atlasAttempt?.check();
        if (!result.realScore.isFinite) {
          throw StateError(
            'The liveness detector returned an invalid result. Try capturing again.',
          );
        }
        if (!result.isReal || result.realScore < threshold) {
          throw StateError(
            'The liveness check did not confirm a live face. Try again using your face directly.',
          );
        }
      } on AtlasCancelled {
        rethrow;
      } on StateError {
        rethrow;
      } on FileSystemException catch (error) {
        debugPrint('Liveness image read failed: $error');
        throw StateError(
          'The captured image could not be read for the liveness check. Capture again.',
        );
      } on PlatformException catch (error) {
        debugPrint(
          'Liveness platform failure: ${error.code}: ${error.message}',
        );
        throw StateError(
          'The liveness detector could not process this capture (${error.code}). Restart the camera and try again.',
        );
      } catch (error, stack) {
        debugPrint('Liveness processing failed: $error');
        debugPrintStack(stackTrace: stack);
        throw StateError(
          'The liveness detector encountered a processing error. Restart the app and try again.',
        );
      }
    });
  }

  Future<void> dispose() async {
    if (_ready) {
      await _detector.dispose();
    }
  }
}
