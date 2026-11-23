import '../../../../core/theme/atlas_design.dart';

import 'dart:io';
import 'dart:math' as math;

import 'package:camera/camera.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:google_mlkit_face_detection/google_mlkit_face_detection.dart';
import 'package:image/image.dart' as img;

import '../../data/services/mobile_facenet_service.dart';

/// One coordinate system for the preview, guide, face checks and saved crop.
class FaceCaptureGeometry {
  // Degrees from a straight-facing head pose. Keep both capture flows aligned.
  static const double maximumYawDegrees = 30;
  static const double maximumPitchDegrees = 25;
  static const double maximumRollDegrees = 25;
  static const String extremeAngleMessage =
      'Extreme angle. Center your face properly.';

  static String? angleIssue(Face face) {
    final pitch = face.headEulerAngleX;
    final yaw = face.headEulerAngleY;
    final roll = face.headEulerAngleZ;
    // Reject an extreme value even if another axis is unavailable.
    if ((pitch != null &&
            pitch.isFinite &&
            pitch.abs() > maximumPitchDegrees) ||
        (yaw != null && yaw.isFinite && yaw.abs() > maximumYawDegrees) ||
        (roll != null && roll.isFinite && roll.abs() > maximumRollDegrees)) {
      return extremeAngleMessage;
    }
    if (pitch == null ||
        !pitch.isFinite ||
        yaw == null ||
        !yaw.isFinite ||
        roll == null ||
        !roll.isFinite) {
      return 'Face angle could not be checked. Look straight and hold still.';
    }
    return null;
  }

  static Rect guideRect(Size viewport) {
    final height = math.min(viewport.height * 0.50, 440.0);
    final width = math.min(
      math.min(viewport.width * 0.86, height * 0.78),
      350.0,
    );
    return Rect.fromCenter(
      center: Offset(viewport.width / 2, viewport.height * 0.52),
      width: width,
      height: height,
    );
  }

  static Rect imageRegion(Size imageSize, Size viewport) {
    final scale = math.max(
      viewport.width / imageSize.width,
      viewport.height / imageSize.height,
    );
    final dx = (imageSize.width * scale - viewport.width) / 2;
    final dy = (imageSize.height * scale - viewport.height) / 2;
    final guide = guideRect(viewport);
    return Rect.fromLTWH(
      (guide.left + dx) / scale,
      (guide.top + dy) / scale,
      guide.width / scale,
      guide.height / scale,
    );
  }

  static Rect _displayBox(
    Rect box,
    Size imageSize,
    Size viewport,
    bool mirrored,
  ) {
    final scale = math.max(
      viewport.width / imageSize.width,
      viewport.height / imageSize.height,
    );
    final dx = (imageSize.width * scale - viewport.width) / 2;
    final dy = (imageSize.height * scale - viewport.height) / 2;
    final left = mirrored ? imageSize.width - box.right : box.left;
    return Rect.fromLTWH(
      left * scale - dx,
      box.top * scale - dy,
      box.width * scale,
      box.height * scale,
    );
  }

  /// One smooth head contour is used for drawing, clipping, hit tests and
  /// visual guidance. No eye, nose, mouth or separate oval template.
  static final List<Offset> normalizedOutline = _makeOutline();

  static List<Offset> _makeOutline() {
    final points = <Offset>[];
    void curve(Offset a, Offset b, Offset c, Offset d) {
      for (var i = 0; i < 24; i++) {
        final t = i / 24, u = 1 - t;
        points.add(
          a * (u * u * u) +
              b * (3 * u * u * t) +
              c * (3 * u * t * t) +
              d * (t * t * t),
        );
      }
    }

    curve(
      const Offset(.5, .015),
      const Offset(.18, .015),
      const Offset(.04, .16),
      const Offset(.04, .36),
    );
    curve(
      const Offset(.04, .36),
      const Offset(.04, .61),
      const Offset(.20, .88),
      const Offset(.43, .985),
    );
    curve(
      const Offset(.43, .985),
      const Offset(.47, 1),
      const Offset(.53, 1),
      const Offset(.57, .985),
    );
    curve(
      const Offset(.57, .985),
      const Offset(.80, .88),
      const Offset(.96, .61),
      const Offset(.96, .36),
    );
    curve(
      const Offset(.96, .36),
      const Offset(.96, .16),
      const Offset(.82, .015),
      const Offset(.5, .015),
    );
    return List.unmodifiable(points);
  }

  static Path outlinePath(Rect bounds) => Path()
    ..addPolygon([
      for (final p in normalizedOutline)
        Offset(
          bounds.left + p.dx * bounds.width,
          bounds.top + p.dy * bounds.height,
        ),
    ], true);

  static bool _insideGuide(Offset point, Rect guide) =>
      outlinePath(guide).contains(point);

  static FaceCaptureAssessment assess({
    required List<Face> faces,
    required Size imageSize,
    required Size viewport,
    bool mirrored = false,
    bool cropped = false,
    bool strictEnrollment = false,
  }) {
    if (imageSize.isEmpty || viewport.isEmpty) {
      return const FaceCaptureAssessment(message: 'Preparing the face guide…');
    }
    final guide = cropped ? Offset.zero & imageSize : guideRect(viewport);
    Rect boxFor(Face face) => cropped
        ? face.boundingBox
        : _displayBox(face.boundingBox, imageSize, viewport, mirrored);
    // Exactly one detected face may be centered inside the visible outline.
    final candidates =
        faces.where((face) {
          final box = boxFor(face);
          return box.width > 0 &&
              box.height > 0 &&
              _insideGuide(box.center, guide);
        }).toList()..sort((a, b) {
          final first = boxFor(a);
          final second = boxFor(b);
          return (second.width * second.height).compareTo(
            first.width * first.height,
          );
        });
    if (candidates.isEmpty) {
      return const FaceCaptureAssessment(
        message: 'No face detected inside the outline. Move your face into it.',
      );
    }
    final face = candidates.first;
    final box = boxFor(face);
    if (candidates.length > 1) {
      return const FaceCaptureAssessment(
        message:
            'Two nearby faces are inside the guide. Keep only your face there.',
      );
    }
    FaceCaptureAssessment result(String message, {bool accepted = false}) =>
        FaceCaptureAssessment(
          face: face,
          displayBox: box,
          message: message,
          accepted: accepted,
        );
    // Used for every live observation and again on the captured image.
    // Rejecting here resets the existing hold gate and hides its countdown.
    final poseIssue = angleIssue(face);
    if (poseIssue != null) {
      return result(poseIssue);
    }
    if (box.width < guide.width * (strictEnrollment ? 0.68 : 0.60) ||
        box.height < guide.height * (strictEnrollment ? 0.72 : 0.65)) {
      return result('Move a little closer to the face outline.');
    }
    final intersection = box.intersect(guide);
    final overlap = intersection.isEmpty
        ? 0.0
        : intersection.width * intersection.height / (box.width * box.height);
    // Require the face center to stay near the visible guide center while
    // allowing small natural movements throughout the capture countdown.
    final dx = box.center.dx - guide.center.dx;
    final dy = box.center.dy - guide.center.dy;
    if (dx.abs() > guide.width * (strictEnrollment ? 0.07 : 0.10)) {
      return result(
        dx > 0
            ? 'Move your face slightly left toward the outline center.'
            : 'Move your face slightly right toward the outline center.',
      );
    }
    if (dy.abs() > guide.height * (strictEnrollment ? 0.08 : 0.12)) {
      return result(
        dy > 0
            ? 'Move your face slightly up toward the outline center.'
            : 'Move your face slightly down toward the outline center.',
      );
    }
    if (overlap < 0.98) {
      return result(
        'Your face extends outside the outline. Move slightly farther away.',
      );
    }
    // Landmarks remain internal detection data; none are drawn on the guide.
    // Reject a subject whose visible facial features extend beyond its contour.
    for (final landmark in face.landmarks.values.whereType<FaceLandmark>()) {
      final p = landmark.position;
      final point = cropped
          ? Offset(p.x.toDouble(), p.y.toDouble())
          : _displayBox(
              Rect.fromLTWH(p.x.toDouble(), p.y.toDouble(), 0, 0),
              imageSize,
              viewport,
              mirrored,
            ).center;
      if (!_insideGuide(point, guide)) {
        return result(
          'Keep your whole face inside the outline. Move slightly farther away.',
        );
      }
    }
    return result('Hold still. Capturing automatically…', accepted: true);
  }
}

class FaceCaptureAssessment {
  const FaceCaptureAssessment({
    required this.message,
    this.face,
    this.displayBox,
    this.accepted = false,
    this.poseLabel = '',
  });
  final Face? face;
  final Rect? displayBox;
  final bool accepted;
  final String message;
  final String poseLabel;
}

/// Requires consecutive centered observations for the full hold duration.
/// Reset by the caller whenever no suitable, centered face is observed.
/// Shared by recognition and enrollment, with no extra timers or model calls.
class FaceCaptureHoldGate {
  FaceCaptureHoldGate({
    this.holdDuration = const Duration(seconds: 3),
    this.maximumObservationGap = const Duration(milliseconds: 2000),
    this.minimumObservations = 2,
    this.maximumDriftRatio,
  });

  final Duration holdDuration;
  final Duration maximumObservationGap;
  final int minimumObservations;
  final double? maximumDriftRatio;
  Rect? _anchor;
  DateTime? _since;
  DateTime? _lastAt;
  int _checks = 0;

  double get secondsRemaining {
    final elapsed = _since == null || _lastAt == null
        ? Duration.zero
        : _lastAt!.difference(_since!);
    final remaining = holdDuration.inMilliseconds - elapsed.inMilliseconds;
    return remaining <= 0 ? 0 : remaining / 1000;
  }

  void reset() {
    _anchor = null;
    _since = null;
    _lastAt = null;
    _checks = 0;
  }

  bool update(Rect box, DateTime now, double guideWidth) {
    if (box.isEmpty || !guideWidth.isFinite || guideWidth <= 0) {
      reset();
      return false;
    }
    final anchor = _anchor;
    final drift = maximumDriftRatio;
    final moved =
        anchor != null &&
        drift != null &&
        ((box.center - anchor.center).distance > guideWidth * drift ||
            (box.width - anchor.width).abs() > guideWidth * drift ||
            (box.height - anchor.height).abs() > guideWidth * drift);
    if (_lastAt == null ||
        moved ||
        now.isBefore(_lastAt!) ||
        now.difference(_lastAt!) > maximumObservationGap) {
      _anchor = box;
      _since = now;
      _checks = 0;
    }
    _lastAt = now;
    _checks++;
    return _checks >= minimumObservations &&
        now.difference(_since!) >= holdDuration;
  }
}

/// Optional unmasked guide rectangle for compatibility callers. The active
/// FaceNet pipeline detects on the orientation-corrected original and uses the
/// detected face bounds; its input never contains an artificial silhouette.
Future<NormalizedFaceImage> cropImageToFaceGuide(
  NormalizedFaceImage source,
  Size viewport,
) async {
  if (viewport.isEmpty) {
    throw const FaceEmbeddingException(
      'The face guide is not ready. Tap RESCAN.',
    );
  }
  final region = FaceCaptureGeometry.imageRegion(
    Size(source.width.toDouble(), source.height.toDouble()),
    viewport,
  );
  final result = await compute(_cropGuideWorker, <String, Object>{
    'path': source.path,
    'left': region.left,
    'top': region.top,
    'right': region.right,
    'bottom': region.bottom,
  });
  return NormalizedFaceImage(
    path: result['path']! as String,
    width: result['width']! as int,
    height: result['height']! as int,
    brightness: result['brightness']! as double,
    sharpness: result['sharpness']! as double,
  );
}

Map<String, Object> _cropGuideWorker(Map<String, Object> request) {
  final path = request['path']! as String;
  final decoded = img.decodeImage(File(path).readAsBytesSync());
  if (decoded == null) {
    throw StateError('The captured image could not be decoded.');
  }
  final left = (request['left']! as double)
      .floor()
      .clamp(0, decoded.width - 1)
      .toInt();
  final top = (request['top']! as double)
      .floor()
      .clamp(0, decoded.height - 1)
      .toInt();
  final right = (request['right']! as double)
      .ceil()
      .clamp(left + 1, decoded.width)
      .toInt();
  final bottom = (request['bottom']! as double)
      .ceil()
      .clamp(top + 1, decoded.height)
      .toInt();
  // Start a fresh RGB image: never carry source EXIF, thumbnails, comments,
  // GPS metadata or other camera-container data into the retained crop.
  final crop = img.Image(
    width: right - left,
    height: bottom - top,
    numChannels: 3,
  );
  // This helper is retained for compatibility only. Recognition/enrollment
  // detect on the original orientation-corrected image, then crop the face.
  // Never erase ears, jaw or forehead with a synthetic silhouette mask.
  for (var y = 0; y < crop.height; y++) {
    for (var x = 0; x < crop.width; x++) {
      final pixel = decoded.getPixel(left + x, top + y);
      crop.setPixelRgb(x, y, pixel.r, pixel.g, pixel.b);
    }
  }
  final outputPath = '$path.guide.png';
  File(outputPath).writeAsBytesSync(img.encodePng(crop));
  // These metadata fields remain meaningful; validation independently measures
  // quality on the selected face, not on the background.
  final quality = MobileFaceNetService();
  return <String, Object>{
    'path': outputPath,
    'width': crop.width,
    'height': crop.height,
    'brightness': quality.averageBrightness(crop),
    'sharpness': quality.sharpnessScore(crop),
  };
}

Future<void> showFaceCaptureInstructions(BuildContext context) async {
  await showDialog<void>(
    context: context,
    barrierDismissible: false,
    builder: (dialogContext) => PopScope(
      canPop: false,
      child: FaceCaptureMessageDialog(
        icon: AtlasIcons.face_retouching_natural,
        color: AtlasColors.primary,
        title: 'Before your face scan',
        message:
            'Use a well-lit area with light facing you. Avoid backlighting.\n\n'
            'Remove sunglasses, glasses with glare, masks and anything covering your face.\n\n'
            'Use a neutral expression without smiling. Look straight at the camera.\n\n'
            'Hold your phone at eye level. Center your face in the outline. '
            'Wait until ATLAS says you can lower your phone.',
        primaryLabel: "I'M READY",
        onPrimary: () => Navigator.pop(dialogContext),
      ),
    ),
  );
}

class FaceCaptureView extends StatelessWidget {
  const FaceCaptureView({
    super.key,
    required this.title,
    required this.camera,
    required this.instruction,
    required this.poseLabel,
    required this.aligned,
    required this.onViewport,
    required this.onBack,
    this.overlay,
    this.captureNotice,
    this.countdown,
  });
  final String title;
  final CameraController? camera;
  final String instruction;
  final String poseLabel;
  final bool aligned;
  final ValueChanged<Size> onViewport;
  final VoidCallback? onBack;
  final Widget? overlay;
  final String? captureNotice;
  final int? countdown;

  @override
  Widget build(BuildContext context) {
    const primary = AtlasColors.primary;
    return Scaffold(
      backgroundColor: Colors.white,
      body: LayoutBuilder(
        builder: (context, constraints) {
          final size = constraints.biggest;
          onViewport(size);
          final guide = FaceCaptureGeometry.guideRect(size);
          final insets = MediaQuery.paddingOf(context);
          final activeCamera = camera;
          return Stack(
            fit: StackFit.expand,
            children: [
              if (activeCamera != null && activeCamera.value.isInitialized)
                Positioned.fill(
                  child: ClipPath(
                    clipper: const _FaceWindowClipper(),
                    child: _GuideCameraPreview(camera: activeCamera),
                  ),
                ),
              IgnorePointer(
                child: CustomPaint(
                  painter: _FaceOutlinePainter(aligned: aligned),
                ),
              ),
              Positioned(
                top: insets.top + 18,
                left: 16,
                right: 16,
                child: Text(
                  title,
                  textAlign: TextAlign.center,
                  style: AtlasText.outfit(
                    color: primary,
                    fontSize: 15,
                    fontWeight: FontWeight.w700,
                    letterSpacing: 0.9,
                  ),
                ),
              ),
              if (overlay == null && captureNotice == null) ...[
                Positioned(
                  top: insets.top + 56,
                  left: 24,
                  right: 24,
                  child: Container(
                    padding: const EdgeInsets.symmetric(
                      horizontal: 14,
                      vertical: 12,
                    ),
                    decoration: BoxDecoration(
                      color: AtlasColors.greyFill,
                      borderRadius: BorderRadius.circular(16),
                    ),
                    child: Text(
                      instruction,
                      textAlign: TextAlign.center,
                      style: AtlasText.poppins(
                        color: primary,
                        fontSize: 12,
                        height: 1.4,
                        fontWeight: FontWeight.w600,
                      ),
                    ),
                  ),
                ),
                Positioned(
                  top: guide.bottom + 12,
                  left: 16,
                  right: 16,
                  child: Text(
                    'Fill the outline • look straight • hold still',
                    textAlign: TextAlign.center,
                    style: AtlasText.poppins(
                      color: AtlasColors.muted,
                      fontSize: 10,
                    ),
                  ),
                ),
              ],
              Positioned(
                bottom: insets.bottom + 18,
                left: 24,
                right: 24,
                child: SizedBox(
                  height: 48,
                  child: AtlasActionShell(
                    child: FilledButton.icon(
                      onPressed: onBack,
                      icon: const AtlasIcon(
                        AtlasIcons.arrow_back_rounded,
                        size: 19,
                      ),
                      label: const Text('BACK'),
                      style: FilledButton.styleFrom(
                        backgroundColor: primary,
                        foregroundColor: Colors.white,
                        shape: RoundedRectangleBorder(
                          borderRadius: BorderRadius.circular(13),
                        ),
                      ),
                    ),
                  ),
                ),
              ),
              if (overlay == null && captureNotice == null && countdown != null)
                Positioned.fill(
                  child: IgnorePointer(
                    child: Center(
                      child: Container(
                        padding: const EdgeInsets.symmetric(
                          horizontal: 24,
                          vertical: 18,
                        ),
                        decoration: BoxDecoration(
                          color: AtlasColors.primary.withValues(alpha: .88),
                          borderRadius: BorderRadius.circular(18),
                          boxShadow: [AtlasShadows.accent(AtlasColors.primary)],
                        ),
                        child: Column(
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            Text(
                              'Capturing — hold still',
                              style: AtlasText.outfit(
                                color: Colors.white,
                                fontSize: 16,
                                fontWeight: FontWeight.w700,
                              ),
                            ),
                            const SizedBox(height: 6),
                            Text(
                              '$countdown',
                              style: AtlasText.outfit(
                                color: Colors.white,
                                fontSize: 48,
                                fontWeight: FontWeight.w800,
                              ),
                            ),
                          ],
                        ),
                      ),
                    ),
                  ),
                ),
              if (overlay == null && captureNotice != null)
                Positioned.fill(
                  child: IgnorePointer(
                    child: Center(
                      child: Padding(
                        padding: const EdgeInsets.symmetric(horizontal: 28),
                        child: ConstrainedBox(
                          constraints: const BoxConstraints(maxWidth: 320),
                          child: AnimatedSwitcher(
                            duration: const Duration(milliseconds: 160),
                            child: Container(
                              key: ValueKey(captureNotice),
                              padding: const EdgeInsets.symmetric(
                                horizontal: 16,
                                vertical: 14,
                              ),
                              decoration: BoxDecoration(
                                color: AtlasColors.red.withValues(alpha: .95),
                                borderRadius: BorderRadius.circular(16),
                                boxShadow: [
                                  AtlasShadows.accent(AtlasColors.red),
                                ],
                              ),
                              child: Row(
                                mainAxisSize: MainAxisSize.min,
                                children: [
                                  const AtlasIcon(
                                    AtlasIcons.error_outline_rounded,
                                    color: Colors.white,
                                    size: 22,
                                  ),
                                  const SizedBox(width: 10),
                                  Flexible(
                                    child: Text(
                                      captureNotice!,
                                      textAlign: TextAlign.center,
                                      style: AtlasText.poppins(
                                        color: Colors.white,
                                        fontSize: 13,
                                        fontWeight: FontWeight.w600,
                                      ),
                                    ),
                                  ),
                                ],
                              ),
                            ),
                          ),
                        ),
                      ),
                    ),
                  ),
                ),
              if (overlay != null)
                AtlasDismissibleLayer(
                  presentation: overlay,
                  child: Positioned.fill(
                    child: ColoredBox(
                      color: Colors.black.withValues(alpha: .32),
                      child: Center(
                        child: SingleChildScrollView(child: overlay!),
                      ),
                    ),
                  ),
                ),
            ],
          );
        },
      ),
    );
  }
}

class _GuideCameraPreview extends StatelessWidget {
  const _GuideCameraPreview({required this.camera});
  final CameraController camera;
  @override
  Widget build(BuildContext context) {
    final size = camera.value.previewSize;
    if (size == null) {
      return CameraPreview(camera);
    }
    return SizedBox.expand(
      child: FittedBox(
        fit: BoxFit.cover,
        clipBehavior: Clip.hardEdge,
        child: SizedBox(
          width: math.min(size.width, size.height),
          height: math.max(size.width, size.height),
          child: CameraPreview(camera),
        ),
      ),
    );
  }
}

class _FaceWindowClipper extends CustomClipper<Path> {
  const _FaceWindowClipper();
  @override
  Path getClip(Size size) =>
      FaceCaptureGeometry.outlinePath(FaceCaptureGeometry.guideRect(size));
  @override
  bool shouldReclip(covariant _FaceWindowClipper oldClipper) => false;
}

class _FaceOutlinePainter extends CustomPainter {
  const _FaceOutlinePainter({required this.aligned});
  final bool aligned;
  @override
  void paint(Canvas canvas, Size size) {
    final outline = FaceCaptureGeometry.outlinePath(
      FaceCaptureGeometry.guideRect(size),
    );
    final color = aligned ? AtlasColors.green : Colors.white;
    canvas.drawPath(
      outline,
      Paint()
        ..color = Colors.black.withValues(alpha: 0.20)
        ..style = PaintingStyle.stroke
        ..strokeJoin = StrokeJoin.round
        ..strokeWidth = 7,
    );
    canvas.drawPath(
      outline,
      Paint()
        ..color = color
        ..style = PaintingStyle.stroke
        ..strokeJoin = StrokeJoin.round
        ..strokeWidth = 4.5,
    );
  }

  @override
  bool shouldRepaint(covariant _FaceOutlinePainter oldDelegate) =>
      aligned != oldDelegate.aligned;
}

class FaceCaptureMessageDialog extends StatelessWidget
    implements AtlasFeedbackPresentation {
  const FaceCaptureMessageDialog({
    super.key,
    required this.icon,
    required this.color,
    required this.title,
    required this.message,
    this.primaryLabel,
    this.secondaryLabel,
    this.onPrimary,
    this.onSecondary,
    this.showProgress = false,
    this.progressLabel,
    this.progressValue,
  });
  final IconData icon;
  final Color color;
  final String title;
  @override
  final String message;
  final String? primaryLabel;
  final String? secondaryLabel;
  final VoidCallback? onPrimary;
  final VoidCallback? onSecondary;
  @override
  final bool showProgress;
  final String? progressLabel;
  final double? progressValue;
  @override
  Widget build(BuildContext context) => AtlasFeedback(
    icon: icon,
    color: color,
    title: title,
    message: message,
    primaryLabel: primaryLabel,
    secondaryLabel: secondaryLabel,
    onPrimary: onPrimary,
    onSecondary: onSecondary,
    onClose: showProgress ? onSecondary : null,
    onCancel: onSecondary,
    showProgress: showProgress,
    progressText: progressLabel,
    progressValue: progressValue,
  );
}
