import '../../../../core/services/atlas_operation.dart';
import '../../data/services/atlas_liveness_service.dart';
import '../../../../core/theme/atlas_design.dart';
import '../widgets/face_capture_guide.dart';

import 'dart:async';
import 'dart:io';

import 'package:camera/camera.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:google_mlkit_face_detection/google_mlkit_face_detection.dart';
import 'package:permission_handler/permission_handler.dart' as permissions;

import '../../data/services/mobile_facenet_service.dart';
import '../../data/services/preview_face_lighting.dart';
import '../../domain/entities/face_enrollment.dart';

class FaceEnrollmentPage extends StatefulWidget {
  const FaceEnrollmentPage({super.key});

  @override
  State<FaceEnrollmentPage> createState() => _FaceEnrollmentPageState();
}

class _FaceEnrollmentPageState extends State<FaceEnrollmentPage>
    with WidgetsBindingObserver {
  static const Color _primary = AtlasColors.primary;
  final AtlasLivenessService _liveness = AtlasLivenessService();
  final MobileFaceNetService _embeddingService = MobileFaceNetService();
  late final FaceDetector _detector;
  CameraController? _camera;
  bool _modelReady = false;
  bool _initializing = true;
  bool _initializationRunning = false;
  bool _processing = false;
  bool _previewProcessing = false;
  bool _captureQueued = false;
  bool _completed = false;
  FaceEnrollment? _completedEnrollment;
  bool _stopped = false;
  bool _confirmingExit = false;
  bool _permissionBlocked = false;
  bool _permissionNeedsSettings = false;
  bool _openingSettings = false;
  bool _appActive = true;
  int _verificationEpoch = 0;
  DateTime? _lastPreviewCheck;
  Size _previewViewport = Size.zero;
  final FaceCaptureHoldGate _holdGate = FaceCaptureHoldGate(
    minimumObservations: 6,
    maximumDriftRatio: 0.05,
    maximumObservationGap: const Duration(milliseconds: 1500),
  );
  // Conservative live-preview starting point; validate on your pilot phones.
  static const double _minimumPreviewSharpness = 25.0;
  bool _faceAligned = false;
  bool _guidanceShown = false;
  bool _canLowerPhone = false;
  String _poseLabel = 'Face angle: waiting for a face';
  Timer? _scanTimer;
  String _instruction = 'Preparing the camera…';
  String? _error;
  String? _captureNotice;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    _detector = FaceDetector(
      options: FaceDetectorOptions(
        performanceMode: FaceDetectorMode.accurate,
        enableLandmarks: true,
        enableClassification: true,
        enableTracking: false,
        minFaceSize: 0.15,
      ),
    );
    unawaited(
      SystemChrome.setPreferredOrientations(const [
        DeviceOrientation.portraitUp,
      ]),
    );
    unawaited(_hidePhoneNavigationBar());
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) {
        unawaited(_initialize());
      }
    });
  }

  Future<void> _initialize() async {
    return AtlasOperation.run(() async {
      final atlasAttempt = AtlasOperation.current;

      if (!mounted || _initializationRunning || _processing || _completed) {
        return;
      }
      _initializationRunning = true;
      _stopped = true;
      _verificationEpoch++;
      _scanTimer?.cancel();
      setState(() {
        _initializing = true;
        _error = null;
        _canLowerPhone = false;
      });
      CameraController? pendingCamera;
      try {
        if (!_guidanceShown) {
          _guidanceShown = true;
          await showFaceCaptureInstructions(context);
          atlasAttempt?.check();
          if (!mounted) {
            return;
          }
        }
        while (_previewProcessing && mounted) {
          await Future<void>.delayed(const Duration(milliseconds: 40));
          atlasAttempt?.check();
        }
        final previous = _camera;
        _camera = null;
        await previous?.dispose();
        atlasAttempt?.check();
        if (!mounted || !await _ensureCameraPermission()) {
          return;
        }
        if (!_modelReady) {
          await _embeddingService.initialize();
          atlasAttempt?.check();
          _modelReady = true;
        }
        if (!mounted || !_appActive) {
          return;
        }
        final cameras = await availableCameras();
        atlasAttempt?.check();
        if (cameras.isEmpty) {
          throw const FaceEmbeddingException('No camera is available.');
        }
        final front = cameras.firstWhere(
          (camera) => camera.lensDirection == CameraLensDirection.front,
          orElse: () => cameras.first,
        );
        final controller = CameraController(
          front,
          ResolutionPreset.high,
          enableAudio: false,
          imageFormatGroup: Platform.isAndroid
              ? ImageFormatGroup.nv21
              : ImageFormatGroup.bgra8888,
        );
        pendingCamera = controller;
        await controller.initialize();
        atlasAttempt?.check();
        await controller.lockCaptureOrientation(DeviceOrientation.portraitUp);
        atlasAttempt?.check();
        if (!mounted || !_appActive) {
          return;
        }
        setState(() {
          _camera = controller;
          _initializing = false;
          _stopped = false;
          _captureQueued = false;
          _instruction =
              'Center your face, look straight, and keep both eyes open.';
        });
        pendingCamera = null;
        _startTimer();
        await _startAutomaticPreview();
        atlasAttempt?.check();
      } on FaceEmbeddingException catch (error) {
        _showRescan(error.message);
      } on CameraException catch (error) {
        _showRescan(_cameraMessage(error));
      } catch (error, stack) {
        debugPrint('Facial enrollment initialization failed: $error');
        debugPrintStack(stackTrace: stack);
        _showRescan('The camera could not be started. Please try again.');
      } finally {
        try {
          await pendingCamera?.dispose();
        } finally {
          _initializationRunning = false;
          if (mounted && _initializing) {
            setState(() => _initializing = false);
          }
        }
      }
    });
  }

  Future<bool> _ensureCameraPermission() async {
    final atlasAttempt = AtlasOperation.current;

    var status = await permissions.Permission.camera.status;
    atlasAttempt?.check();
    if (!status.isGranted) {
      status = await permissions.Permission.camera.request();
      atlasAttempt?.check();
    }
    if (!mounted) {
      return false;
    }
    _permissionBlocked = !status.isGranted;
    _permissionNeedsSettings =
        status.isPermanentlyDenied || status.isRestricted;
    if (status.isGranted) {
      return true;
    }
    _showRescan(
      _permissionNeedsSettings
          ? 'Allow Camera for ATLAS in Settings, then return to this page.'
          : 'Camera permission is required. Tap ALLOW CAMERA to try again.',
    );
    return false;
  }

  Future<void> _retry() async {
    return AtlasOperation.run(() async {
      final atlasAttempt = AtlasOperation.current;

      if (!mounted || _initializationRunning || _processing || _completed) {
        return;
      }
      if (_permissionBlocked && _permissionNeedsSettings) {
        _openingSettings = true;
        final opened = await permissions.openAppSettings();
        atlasAttempt?.check();
        if (!opened) {
          _openingSettings = false;
          _showRescan('Open your phone settings and allow Camera for ATLAS.');
        }
        return;
      }
      await _initialize();
      atlasAttempt?.check();
    });
  }

  Future<void> _startAutomaticPreview() async {
    return AtlasOperation.run(() async {
      final atlasAttempt = AtlasOperation.current;

      final camera = _camera;
      if (!mounted ||
          _stopped ||
          _captureQueued ||
          camera == null ||
          !camera.value.isInitialized ||
          camera.value.isStreamingImages) {
        return;
      }
      _holdGate.reset();
      _faceAligned = false;
      _lastPreviewCheck = null;
      await camera.startImageStream((frame) {
        unawaited(_checkPreview(frame));
      });
      atlasAttempt?.check();
    });
  }

  int _rotationDegrees(CameraController camera) {
    if (Platform.isIOS) {
      return camera.description.sensorOrientation;
    }
    const orientations = {
      DeviceOrientation.portraitUp: 0,
      DeviceOrientation.landscapeLeft: 90,
      DeviceOrientation.portraitDown: 180,
      DeviceOrientation.landscapeRight: 270,
    };
    final device = orientations[camera.value.deviceOrientation] ?? 0;
    final sensor = camera.description.sensorOrientation;
    return camera.description.lensDirection == CameraLensDirection.front
        ? (sensor + device) % 360
        : (sensor - device + 360) % 360;
  }

  InputImage _previewInput(CameraImage frame, int degrees) {
    final rotation = InputImageRotationValue.fromRawValue(degrees);
    if (rotation == null) {
      throw const FaceEmbeddingException('Unsupported camera orientation.');
    }
    if (Platform.isIOS) {
      if (frame.planes.length != 1 ||
          frame.format.group != ImageFormatGroup.bgra8888) {
        throw const FaceEmbeddingException(
          'Unsupported camera preview format.',
        );
      }
      return InputImage.fromBytes(
        bytes: frame.planes.single.bytes,
        metadata: InputImageMetadata(
          size: Size(frame.width.toDouble(), frame.height.toDouble()),
          rotation: rotation,
          format: InputImageFormat.bgra8888,
          bytesPerRow: frame.planes.single.bytesPerRow,
        ),
      );
    }
    Uint8List bytes;
    if (frame.planes.length == 1 &&
        frame.planes.single.bytes.length >=
            frame.width * frame.height * 3 ~/ 2) {
      bytes = frame.planes.single.bytes;
    } else if (frame.planes.length == 3) {
      // Some Android camera backends return YUV420 despite an NV21 request.
      // Repack the planes respecting row/pixel strides: Y followed by VU.
      final width = frame.width;
      final height = frame.height;
      final chromaWidth = (width + 1) ~/ 2;
      final chromaHeight = (height + 1) ~/ 2;
      bytes = Uint8List(width * height + 2 * chromaWidth * chromaHeight);
      var offset = 0;
      final y = frame.planes[0];
      final u = frame.planes[1];
      final v = frame.planes[2];
      for (var row = 0; row < height; row++) {
        for (var col = 0; col < width; col++) {
          bytes[offset++] =
              y.bytes[row * y.bytesPerRow + col * (y.bytesPerPixel ?? 1)];
        }
      }
      for (var row = 0; row < chromaHeight; row++) {
        for (var col = 0; col < chromaWidth; col++) {
          bytes[offset++] =
              v.bytes[row * v.bytesPerRow + col * (v.bytesPerPixel ?? 1)];
          bytes[offset++] =
              u.bytes[row * u.bytesPerRow + col * (u.bytesPerPixel ?? 1)];
        }
      }
    } else {
      throw const FaceEmbeddingException('Unsupported camera preview format.');
    }
    return InputImage.fromBytes(
      bytes: bytes,
      metadata: InputImageMetadata(
        size: Size(frame.width.toDouble(), frame.height.toDouble()),
        rotation: rotation,
        format: InputImageFormat.nv21,
        bytesPerRow: frame.width,
      ),
    );
  }

  Future<void> _checkPreview(CameraImage frame) async {
    return AtlasOperation.run(() async {
      final atlasAttempt = AtlasOperation.current;

      final camera = _camera;
      final now = DateTime.now();
      if (!mounted ||
          _stopped ||
          _captureQueued ||
          _previewProcessing ||
          _processing ||
          _confirmingExit ||
          camera == null ||
          _previewViewport.isEmpty) {
        return;
      }
      if (_lastPreviewCheck != null &&
          now.difference(_lastPreviewCheck!) <
              const Duration(milliseconds: 300)) {
        return;
      }
      _lastPreviewCheck = now;
      _previewProcessing = true;
      final epoch = _verificationEpoch;
      var capture = false;
      try {
        final degrees = _rotationDegrees(camera);
        final faces = await _detector.processImage(
          _previewInput(frame, degrees),
        );
        atlasAttempt?.check();
        if (!mounted ||
            _stopped ||
            _captureQueued ||
            epoch != _verificationEpoch) {
          return;
        }
        // Android ML Kit returns bounding boxes in the rotated image space.
        final rotated = Platform.isAndroid && (degrees == 90 || degrees == 270);
        final sourceSize = Size(
          (rotated ? frame.height : frame.width).toDouble(),
          (rotated ? frame.width : frame.height).toDouble(),
        );
        final assessment = FaceCaptureGeometry.assess(
          faces: faces,
          strictEnrollment: true,
          imageSize: sourceSize,
          viewport: _previewViewport,
          mirrored:
              camera.description.lensDirection == CameraLensDirection.front,
        );
        final faceBox = assessment.face?.boundingBox;
        final region = faceBox == null
            ? FaceCaptureGeometry.imageRegion(sourceSize, _previewViewport)
            : Rect.fromCenter(
                center: faceBox.center,
                width: faceBox.width * .70,
                height: faceBox.height * .70,
              );
        final plane = frame.planes.first;
        final bgra = frame.format.group == ImageFormatGroup.bgra8888;
        final brightness = PreviewFaceLighting.meanLuminance(
          bytes: plane.bytes,
          width: frame.width,
          height: frame.height,
          rowStride: plane.bytesPerRow,
          pixelStride: plane.bytesPerPixel ?? (bgra ? 4 : 1),
          bgra: bgra,
          rotationDegrees: Platform.isAndroid ? degrees : 0,
          left: region.left,
          top: region.top,
          right: region.right,
          bottom: region.bottom,
        );
        final String? lightingIssue = brightness == null
            ? 'Lighting could not be checked. Hold your phone steady.'
            : brightness < 70
            ? 'Too dark. Move to brighter light.'
            : brightness > 195
            ? 'Too bright. Move away from glare.'
            : null;
        final sharpness = PreviewFaceLighting.sharpness(
          bytes: plane.bytes,
          width: frame.width,
          height: frame.height,
          rowStride: plane.bytesPerRow,
          pixelStride: plane.bytesPerPixel ?? (bgra ? 4 : 1),
          bgra: bgra,
          rotationDegrees: Platform.isAndroid ? degrees : 0,
          left: region.left,
          top: region.top,
          right: region.right,
          bottom: region.bottom,
        );
        final clarityIssue = sharpness == null
            ? 'The camera feed is not ready. Hold still.'
            : sharpness < _minimumPreviewSharpness
            ? 'Your face looks blurred. Clean the lens and hold still.'
            : null;
        // Extreme pose takes priority so it is shown before the shutter,
        // even when lighting or clarity is also unsuitable.
        final issue =
            assessment.message == FaceCaptureGeometry.extremeAngleMessage
            ? assessment.message
            : lightingIssue ?? clarityIssue;
        final box = assessment.displayBox;
        final ready = assessment.accepted && issue == null && box != null;
        atlasAttempt?.check();
        final stable =
            box != null &&
            assessment.accepted &&
            issue == null &&
            _holdGate.update(
              box,
              DateTime.now(),
              FaceCaptureGeometry.guideRect(_previewViewport).width,
            );
        if (!ready) {
          _holdGate.reset();
        }
        setState(() {
          _captureNotice =
              issue ?? (assessment.accepted ? null : assessment.message);
          _faceAligned = ready;
          _poseLabel = assessment.poseLabel;
          _instruction =
              issue ??
              (assessment.accepted
                  ? 'Hold still. Capturing automatically…'
                  : assessment.message);
        });
        if (stable) {
          _captureQueued = true;
          _scanTimer?.cancel();
          capture = true;
        }
      } catch (error, stack) {
        debugPrint('Face preview check failed: $error');
        debugPrintStack(stackTrace: stack);
        _showRescan('The preview could not be checked. Tap RESCAN.');
      } finally {
        _previewProcessing = false;
      }
      if (capture && mounted && !_stopped && epoch == _verificationEpoch) {
        await _processFrame();
        atlasAttempt?.check();
      }
    });
  }

  Future<void> _processFrame() async {
    return AtlasOperation.run(() async {
      final atlasAttempt = AtlasOperation.current;

      final camera = _camera;
      if (!mounted ||
          _stopped ||
          _processing ||
          camera == null ||
          !camera.value.isInitialized) {
        return;
      }
      _processing = true;
      _scanTimer?.cancel();
      setState(() {});
      XFile? picture;
      NormalizedFaceImage? image;
      try {
        if (camera.value.isStreamingImages) {
          await camera.stopImageStream();
          atlasAttempt?.check();
        }
        if (!mounted || _stopped) {
          return;
        }
        picture = await camera.takePicture();
        atlasAttempt?.check();
        if (!mounted || _stopped) {
          return;
        }
        setState(() {
          _camera = null;
          _canLowerPhone = false;
        });
        await WidgetsBinding.instance.endOfFrame;
        atlasAttempt?.check();
        await camera.dispose();
        atlasAttempt?.check();
        if (!mounted) {
          return;
        }
        // Never tell the user to lower the phone immediately after takePicture.
        await Future<void>.delayed(const Duration(seconds: 1));
        atlasAttempt?.check();
        if (!mounted || _stopped) {
          return;
        }
        setState(() => _canLowerPhone = true);
        image = await _embeddingService.normalizeCapturedImage(picture.path);
        atlasAttempt?.check();
        // Preserve original facial boundaries for detection and model cropping.
        // The UI outline does not mask or reshape the recognition input.
        final faces = await _detector.processImage(
          InputImage.fromFilePath(image.path),
        );
        atlasAttempt?.check();
        if (!mounted) {
          return;
        }
        // Exposure and clarity are checked in the live preview. Recheck
        // centering on the actual pixels in case the phone moved at shutter time.
        if (faces.isEmpty) {
          throw const FaceEmbeddingException(
            'The camera could not read your face in the photo. Please try again.',
          );
        }
        final capturedAssessment = FaceCaptureGeometry.assess(
          faces: faces,
          imageSize: Size(image.width.toDouble(), image.height.toDouble()),
          viewport: _previewViewport,
          cropped: false,
          strictEnrollment: true,
        );
        final face = capturedAssessment.face;
        if (!capturedAssessment.accepted || face == null) {
          throw FaceEmbeddingException(capturedAssessment.message);
        }
        // Confirm liveness locally before creating the enrollment embedding.
        try {
          await _liveness.verify(image.path, face);
          atlasAttempt?.check();
        } on StateError catch (error) {
          throw FaceEmbeddingException(error.message.toString());
        }
        final embedding = await _embeddingService.createEmbedding(
          normalizedImagePath: image.path,
          face: face,
        );
        atlasAttempt?.check();
        if (embedding.length != MobileFaceNetService.expectedEmbeddingSize ||
            embedding.any((value) => !value.isFinite)) {
          throw const FaceEmbeddingException(
            'The generated facial embedding is invalid.',
          );
        }
        final enrollment = FaceEnrollment(
          embedding: _embeddingService.normalize(embedding),
          modelName: MobileFaceNetService.modelName,
          modelVersion: MobileFaceNetService.modelVersion,
          consentAt: DateTime.now(),
        );
        if (!enrollment.isValid) {
          throw const FaceEmbeddingException(
            'The completed facial enrollment is invalid.',
          );
        }
        if (!mounted) {
          return;
        }
        setState(() {
          _completedEnrollment = enrollment;
          _completed = true;
          _error = null;
        });
        // The DONE button returns the enrollment to the registration form.
      } on FaceEmbeddingException catch (error) {
        _showRescan(error.message);
      } on CameraException catch (error) {
        _showRescan(_cameraMessage(error));
      } catch (error, stack) {
        debugPrint('Facial enrollment failed: $error');
        debugPrintStack(stackTrace: stack);
        _showRescan('The captured photo could not be processed. Tap RESCAN.');
      } finally {
        if (picture != null) {
          await _deleteFile(picture.path);
        }
        if (image != null) {
          await _deleteFile(image.path);
        }
        _processing = false;
        if (mounted) {
          setState(() {});
        }
      }
    });
  }

  void _showRescan(String message) {
    _stopped = true;
    _verificationEpoch++;
    _scanTimer?.cancel();
    if (mounted) {
      setState(() {
        _initializing = false;
        _error = message;
      });
    }
  }

  void _startTimer() {
    _scanTimer?.cancel();
    _scanTimer = Timer(const Duration(seconds: 30), () {
      if (mounted && !_processing && !_captureQueued && !_completed) {
        if (_captureNotice != null) {
          _startTimer();
          return;
        }
        _showRescan('No suitable face was captured. Tap RESCAN to try again.');
      }
    });
  }

  String _cameraMessage(CameraException error) {
    if (error.code.startsWith('CameraAccessDenied') ||
        error.code == 'CameraAccessRestricted') {
      _permissionBlocked = true;
      _permissionNeedsSettings = error.code != 'CameraAccessDenied';
      return 'Camera access was denied. Allow Camera for ATLAS and try again.';
    }
    return 'The camera could not capture your photo. Try again.';
  }

  Future<void> _deleteFile(String path) async {
    try {
      final file = File(path);
      if (await file.exists()) {
        await file.delete();
      }
    } catch (error) {
      debugPrint('Temporary photo cleanup failed: $error');
    }
  }

  void _finishEnrollment() {
    final enrollment = _completedEnrollment;
    if (!mounted || enrollment == null) {
      return;
    }
    Navigator.pop<FaceEnrollment>(context, enrollment);
  }

  Future<void> _confirmExit() async {
    return AtlasOperation.run(() async {
      final atlasAttempt = AtlasOperation.current;

      if (_confirmingExit || _completed) {
        return;
      }
      _confirmingExit = true;
      _stopped = true;
      _verificationEpoch++;
      _scanTimer?.cancel();
      final leave = await showDialog<bool>(
        context: context,
        barrierDismissible: false,
        barrierColor: Colors.black.withValues(alpha: .32),
        builder: (dialogContext) => PopScope(
          canPop: false,
          child: FaceCaptureMessageDialog(
            icon: AtlasIcons.help_outline_rounded,
            color: AtlasColors.amber,
            title: 'Cancel enrollment?',
            message: 'Your current facial scan will be discarded.',
            primaryLabel: 'LEAVE',
            secondaryLabel: 'CONTINUE',
            onPrimary: () => Navigator.pop(dialogContext, true),
            onSecondary: () => Navigator.pop(dialogContext, false),
          ),
        ),
      );
      atlasAttempt?.check();
      _confirmingExit = false;
      if (!mounted) {
        return;
      }
      if (leave == true) {
        AtlasOperation.cancelAll();
        Navigator.pop(context);
      } else if (_error == null) {
        await _initialize();
        atlasAttempt?.check();
      }
    });
  }

  Future<void> _hidePhoneNavigationBar() async {
    return AtlasOperation.run(() async {
      final atlasAttempt = AtlasOperation.current;

      await SystemChrome.setEnabledSystemUIMode(SystemUiMode.edgeToEdge);
      atlasAttempt?.check();
    });
  }

  Future<void> _resumeCamera() async {
    return AtlasOperation.run(() async {
      final atlasAttempt = AtlasOperation.current;

      while (_initializationRunning && mounted) {
        await Future<void>.delayed(const Duration(milliseconds: 40));
        atlasAttempt?.check();
      }
      if (!mounted ||
          !_appActive ||
          _processing ||
          _completed ||
          _confirmingExit) {
        return;
      }
      if (_openingSettings) {
        _openingSettings = false;
        await _initialize();
        atlasAttempt?.check();
      } else if (_error == null &&
          !_permissionBlocked &&
          (_camera == null || _stopped)) {
        await _initialize();
        atlasAttempt?.check();
      }
    });
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.resumed) {
      _appActive = true;
      unawaited(_hidePhoneNavigationBar());
      if (!_captureQueued && !_processing) {
        unawaited(_resumeCamera());
      }
    } else if (state == AppLifecycleState.inactive ||
        state == AppLifecycleState.paused) {
      _appActive = false;
      if (!_captureQueued && !_processing && !_initializationRunning) {
        _stopped = true;
        _verificationEpoch++;
        _scanTimer?.cancel();
        _holdGate.reset();
        _faceAligned = false;
      }
    }
  }

  @override
  void dispose() {
    _stopped = true;
    _verificationEpoch++;
    _scanTimer?.cancel();
    WidgetsBinding.instance.removeObserver(this);
    unawaited(_disposeResources());
    unawaited(SystemChrome.setEnabledSystemUIMode(SystemUiMode.edgeToEdge));
    unawaited(SystemChrome.setPreferredOrientations(DeviceOrientation.values));
    super.dispose();
  }

  Future<void> _disposeResources() async {
    while (_processing || _previewProcessing || _initializationRunning) {
      await Future<void>.delayed(const Duration(milliseconds: 40));
    }
    try {
      await _camera?.dispose();
      await _detector.close();
      await _liveness.dispose();
      _embeddingService.dispose();
    } catch (error) {
      debugPrint('Enrollment cleanup failed: $error');
    }
  }

  @override
  Widget build(BuildContext context) {
    final busy =
        _initializing || (_processing && !_completed && _error == null);
    Widget? overlay;
    if (_completed || _error != null) {
      overlay = FaceCaptureMessageDialog(
        icon: _completed
            ? AtlasIcons.check_circle_outline_rounded
            : AtlasIcons.error_outline_rounded,
        color: _completed ? AtlasColors.green : AtlasColors.red,
        title: _completed ? 'Face enrolled' : 'Enrollment failed',
        message: _completed
            ? 'Your facial profile is ready. Tap DONE to continue registration.'
            : _error!,
        primaryLabel: _completed
            ? 'DONE'
            : _permissionBlocked
            ? (_permissionNeedsSettings ? 'OPEN SETTINGS' : 'ALLOW CAMERA')
            : 'RESCAN',
        onPrimary: _completed ? _finishEnrollment : _retry,
      );
    } else if (busy) {
      overlay = FaceCaptureMessageDialog(
        icon: AtlasIcons.face_retouching_natural,
        color: _primary,
        title: _initializing
            ? 'Preparing enrollment'
            : _canLowerPhone
            ? 'Photo captured'
            : 'Hold still',
        message: _initializing
            ? 'Please wait while ATLAS prepares the camera.'
            : _canLowerPhone
            ? 'You can lower your phone while ATLAS creates your facial profile.'
            : 'Keep looking straight and hold still for one more second.',
        showProgress: true,
        onSecondary: _confirmExit,
      );
    }
    return AnnotatedRegion<SystemUiOverlayStyle>(
      value: const SystemUiOverlayStyle(
        statusBarColor: Colors.transparent,
        statusBarIconBrightness: Brightness.dark,
      ),
      child: PopScope(
        canPop: false,
        onPopInvokedWithResult: (didPop, result) {
          if (!didPop) {
            unawaited(_confirmExit());
          }
        },
        child: FaceCaptureView(
          title: 'FACIAL REGISTRATION',
          camera: _camera,
          instruction: _instruction,
          poseLabel: _poseLabel,
          aligned: _faceAligned,
          countdown:
              _faceAligned && !_processing && !_captureQueued && !_completed
              ? _holdGate.secondsRemaining.ceil().clamp(1, 3).toInt()
              : null,
          overlay: overlay,
          captureNotice: overlay == null ? _captureNotice : null,
          onViewport: (size) => _previewViewport = size,
          onBack: busy || _completed ? null : _confirmExit,
        ),
      ),
    );
  }
}
