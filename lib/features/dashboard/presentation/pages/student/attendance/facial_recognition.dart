import 'check_location.dart';
import '../../../../../../core/widgets/atlas_face_change_pages.dart'
    show StudentFaceRegistrationPage;
import '../../../../../../core/services/atlas_attendance_reservation.dart';
import '../../../../../../core/services/atlas_face_model.dart';
import '../../../../../../core/services/atlas_student_records.dart';
import '../../../../../../core/services/atlas_operation.dart';
import '../../../../../face_recognition/data/services/atlas_liveness_service.dart';
import '../../../../../../core/theme/atlas_design.dart';
import '../../../../../face_recognition/presentation/widgets/face_capture_guide.dart';
import '../../../../../../core/services/atlas_attendance_submission.dart';

import 'dart:async';
import 'dart:io';

import 'package:camera/camera.dart';
import 'package:permission_handler/permission_handler.dart' as permissions;
import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:firebase_auth/firebase_auth.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:google_mlkit_face_detection/google_mlkit_face_detection.dart';

import '../../../../../face_recognition/data/services/mobile_facenet_service.dart';
import '../../../../../face_recognition/data/services/preview_face_lighting.dart';
import '../../../../../face_recognition/data/services/student_face_embedding_store.dart';

enum _RecognitionStage { matching, completed }

class FacialRecognitionPage extends StatefulWidget {
  const FacialRecognitionPage({
    required this.eventId,
    required this.attendanceAction,
    this.offlineVerificationOnly = false,
    this.reservationRequestId,
    this.reservationStudentId,
    super.key,
  });
  final String eventId;
  final String attendanceAction;
  final bool offlineVerificationOnly;
  final String? reservationRequestId;
  final String? reservationStudentId;
  @override
  State<FacialRecognitionPage> createState() => _FacialRecognitionPageState();
}

class OfflineFaceVerificationResult {
  const OfflineFaceVerificationResult({
    required this.studentId,
    required this.similarity,
    required this.verifiedAt,
    DateTime? capturedAt,
  }) : capturedAt = capturedAt ?? verifiedAt;
  final String studentId;
  final double similarity;
  final DateTime verifiedAt;
  final DateTime capturedAt;
}

class _FacialRecognitionPageState extends State<FacialRecognitionPage>
    with WidgetsBindingObserver {
  static const Color _primary = AtlasColors.primary;
  static double get _singleCaptureThreshold =>
      MobileFaceNetService.recognitionThreshold;
  static const int _stageDurationSeconds = 30;
  final FirebaseAuth _auth = FirebaseAuth.instance;
  final FirebaseFirestore _firestore = FirebaseFirestore.instance;
  final AtlasLivenessService _liveness = AtlasLivenessService();
  final MobileFaceNetService _faceNet = MobileFaceNetService();
  final List<List<double>> _samples = [];
  bool _confirmingExit = false;
  int _verificationEpoch = 0;
  OfflineFaceVerificationResult? _offlineResult;
  CameraController? _camera;
  late final FaceDetector _detector;
  _RecognitionStage _stage = _RecognitionStage.matching;
  bool _initializing = true;
  bool _permissionBlocked = false;
  bool _permissionNeedsSettings = false;
  bool _openingSettings = false;
  bool _initializationRunning = false;
  bool _processing = false;
  bool _verifyingCapture = false;
  bool _previewProcessing = false;
  bool _captureQueued = false;
  DateTime? _lastPreviewCheck;
  DateTime? _captureStartedAt;
  Size _previewViewport = Size.zero;
  final FaceCaptureHoldGate _holdGate = FaceCaptureHoldGate(
    holdDuration: const Duration(seconds: 3),
  );
  bool _identityVerified = false;
  bool _connectionFailure = false;
  String _uploadStatus = 'Preparing your verified attendance…';
  double? _uploadProgress = .10;
  Future<_AttendanceWriteResult>? _uploadInFlight;
  _AttendanceWriteResult? _confirmedUpload;
  bool _faceAligned = false;
  bool _guidanceShown = false;
  bool _canLowerPhone = false;
  String _poseLabel = 'Face angle: waiting for a face';
  String? _profileUid;
  bool _stopped = false;
  bool _submitting = false;
  bool _pendingSubmission = false;
  bool _rejectedSavedRequest = false;
  bool _awaitingRescan = false;
  bool _attendanceAlreadyRecorded = false;
  String _instruction = 'Preparing secure facial verification…';
  String? _error;
  bool _needsFaceRegistration = false;
  bool _openingFaceRegistration = false;
  String? _captureBlocker;
  String _studentId = '';
  List<double> _storedEmbedding = const [];
  Timer? _scanTimer;
  int _stageSecondsRemaining = _stageDurationSeconds;
  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    unawaited(
      SystemChrome.setPreferredOrientations(const [
        DeviceOrientation.portraitUp,
      ]),
    );
    unawaited(_showSystemBars());
    _detector = FaceDetector(
      options: FaceDetectorOptions(
        performanceMode: FaceDetectorMode.accurate,
        enableLandmarks: true,
        enableClassification: true,
        enableTracking: true,
        minFaceSize: 0.15,
      ),
    );
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) {
        unawaited(_initialize());
      }
    });
  }

  Future<void> _initialize() async {
    return AtlasOperation.run(() async {
      final atlasAttempt = AtlasOperation.current;

      if (_initializationRunning || !mounted) {
        return;
      }
      _initializationRunning = true;
      _needsFaceRegistration = false;
      try {
        if (!_guidanceShown) {
          _guidanceShown = true;
          await showFaceCaptureInstructions(context);
          atlasAttempt?.check();
          if (!mounted) {
            return;
          }
        }
        final user = _auth.currentUser;
        if (user == null) {
          throw const _RecognitionException('Your session has expired.');
        }
        if (!widget.offlineVerificationOnly) {
          final saved = await AtlasAttendanceSubmission.pendingForOnlineRetry(
            user.uid,
            widget.eventId,
            widget.attendanceAction,
          );
          atlasAttempt?.check();
          if (saved != null && mounted) {
            _rejectedSavedRequest = saved['rejected'] == true;
            _profileUid = user.uid;
            _studentId = saved['studentId'] as String;
            _initializing = false;
            _identityVerified = true;
            _showSubmissionRetry(
              _rejectedSavedRequest
                  ? saved['rejectionReason']?.toString() ??
                        'This request cannot be submitted. Start again.'
                  : 'A verified attendance request is saved on this phone. Tap Retry to confirm it.',
            );
            return;
          }
        }
        if (_profileUid != user.uid) {
          String? storedModel;
          String? storedVersion;
          final cachedProfile = await StudentFaceEmbeddingStore.instance
              .readForUid(user.uid);
          atlasAttempt?.check();
          if (cachedProfile != null || widget.offlineVerificationOnly) {
            final stored = cachedProfile;
            if (stored == null) {
              // The email-only private profile is cached at login, including offline.
              try {
                final local = await _firestore
                    .collection('student_private')
                    .doc(user.uid)
                    .get(const GetOptions(source: Source.cache));
                if (local.exists &&
                    !local.data()!.containsKey('faceEmbedding')) {
                  throw const _RecognitionException(
                    'Register your face before recording attendance.',
                    faceRegistrationRequired: true,
                  );
                }
              } on FirebaseException {
                // No cached metadata: retain the reconnect/cache recovery guidance.
              }
              throw const _RecognitionException(
                'No facial profile is cached on this device. Log in once while '
                'online before using offline attendance.',
              );
            }
            _studentId = stored.studentId.trim().toUpperCase();
            _storedEmbedding = stored.embedding;
            storedModel = stored.modelName;
            storedVersion = stored.modelVersion;
          } else {
            final results = await AtlasOperation.wait(
              Future.wait([
                (await AtlasStudentRecords.reference(
                  _firestore,
                  user.uid,
                )).get(),
                _firestore.collection('student_private').doc(user.uid).get(),
              ]),
              atlasAttempt,
            );
            atlasAttempt?.check();
            final studentSnapshot = results[0];
            final privateSnapshot = results[1];
            if (!studentSnapshot.exists) {
              throw const _RecognitionException(
                'Your student profile was not found.',
              );
            }
            if (!privateSnapshot.exists) {
              throw const _RecognitionException(
                'Register your face before recording attendance.',
                faceRegistrationRequired: true,
              );
            }
            _studentId =
                studentSnapshot
                    .data()?['studentId']
                    ?.toString()
                    .trim()
                    .toUpperCase() ??
                '';
            if (!privateSnapshot.data()!.containsKey('faceEmbedding')) {
              throw const _RecognitionException(
                'Register your face before recording attendance.',
                faceRegistrationRequired: true,
              );
            }
            final rawEmbedding = privateSnapshot.data()?['faceEmbedding'];
            storedModel = privateSnapshot.data()?['embeddingModel']?.toString();
            storedVersion = privateSnapshot
                .data()?['embeddingModelVersion']
                ?.toString();
            if (rawEmbedding is! List) {
              throw const _RecognitionException(
                'Your student account has incomplete facial data.',
              );
            }
            _storedEmbedding = rawEmbedding
                .whereType<num>()
                .map((value) => value.toDouble())
                .toList(growable: false);
          }
          if (_studentId.isEmpty) {
            throw const _RecognitionException(
              'Your student account has incomplete facial data.',
            );
          }
          if (storedModel != MobileFaceNetService.modelName ||
              storedVersion != MobileFaceNetService.modelVersion) {
            throw const _RecognitionException(AtlasFaceModel.migrationMessage);
          }
          if (_storedEmbedding.length !=
                  MobileFaceNetService.expectedEmbeddingSize ||
              _storedEmbedding.any((value) => !value.isFinite)) {
            throw const _RecognitionException(
              'Your stored facial embedding is invalid. Contact an administrator.',
            );
          }
          _profileUid = user.uid;
        }
        if (!await _ensureCameraPermission() || !mounted) {
          return;
        }
        await _faceNet.initialize();
        atlasAttempt?.check();
        if (!mounted) {
          return;
        }
        final cameras = await availableCameras();
        atlasAttempt?.check();
        if (cameras.isEmpty) {
          throw const _RecognitionException('No camera is available.');
        }
        final frontCamera = cameras.firstWhere(
          (camera) => camera.lensDirection == CameraLensDirection.front,
          orElse: () => cameras.first,
        );
        final controller = CameraController(
          frontCamera,
          ResolutionPreset.high,
          enableAudio: false,
          imageFormatGroup: Platform.isAndroid
              ? ImageFormatGroup.nv21
              : ImageFormatGroup.bgra8888,
        );
        await controller.initialize();
        atlasAttempt?.check();
        await controller.lockCaptureOrientation(DeviceOrientation.portraitUp);
        atlasAttempt?.check();
        if (!mounted) {
          await controller.dispose();
          atlasAttempt?.check();
          return;
        }
        setState(() {
          _camera = controller;
          _initializing = false;
          _stopped = false;
          _instruction = 'Place your face inside the guide and look straight.';
        });
        _startScanTimer();
        await _startAutomaticPreview();
        atlasAttempt?.check();
      } on CameraException catch (error) {
        if (error.code.startsWith('CameraAccessDenied') ||
            error.code == 'CameraAccessRestricted') {
          _permissionBlocked = true;
          _permissionNeedsSettings = error.code != 'CameraAccessDenied';
        }
        _showFatal(_cameraMessage(error));
      } on FirebaseException catch (error) {
        debugPrint('ATLAS facial profile read failed: ${error.code}');
        _showFatal(_firebaseMessage(error));
      } on _RecognitionException catch (error) {
        _needsFaceRegistration = error.faceRegistrationRequired;
        _showFatal(error.message);
      } on StateError catch (error) {
        final message = error.message.toString();
        if (message.contains('already have a sign-in record') ||
            message.contains('already have a sign-out record')) {
          _showRecordedAttendanceError(message);
        } else {
          _showFatal(message);
        }
      } on AttendanceUnconfirmed {
        _showFatal(
          'Your previous upload is still running. Please try again shortly.',
        );
      } catch (_) {
        _showFatal('Facial verification could not be started.');
      } finally {
        _initializationRunning = false;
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
    if (status.isGranted) {
      _permissionBlocked = false;
      _permissionNeedsSettings = false;
      return true;
    }
    _permissionBlocked = true;
    _permissionNeedsSettings =
        status.isPermanentlyDenied || status.isRestricted;
    _showFatal(
      _permissionNeedsSettings
          ? 'Camera access is off. Open Settings, allow Camera for ATLAS, '
                'then return to this page.'
          : 'Camera permission is required to verify your face. '
                'Tap ALLOW CAMERA to try again.',
    );
    return false;
  }

  Future<void> _retryCameraPermission() async {
    return AtlasOperation.run(() async {
      final atlasAttempt = AtlasOperation.current;

      if (!mounted || _initializationRunning || _submitting) {
        return;
      }
      if (_permissionNeedsSettings) {
        _openingSettings = true;
        final opened = await permissions.openAppSettings();
        atlasAttempt?.check();
        if (!opened && mounted) {
          _openingSettings = false;
          _showFatal(
            'Unable to open Settings. Open your phone settings, '
            'select ATLAS, then allow Camera.',
          );
        }
        return;
      }
      await _restartCameraVerification();
      atlasAttempt?.check();
    });
  }

  Future<void> _restartCameraVerification() async {
    return AtlasOperation.run(() async {
      final atlasAttempt = AtlasOperation.current;

      if (!mounted || _initializationRunning || _submitting) {
        return;
      }
      _scanTimer?.cancel();
      _stopped = true;
      while ((_processing || _previewProcessing) && mounted) {
        await Future<void>.delayed(const Duration(milliseconds: 40));
        atlasAttempt?.check();
      }
      if (!mounted) {
        return;
      }
      final oldCamera = _camera;
      _camera = null;
      await oldCamera?.dispose();
      atlasAttempt?.check();
      if (!mounted) {
        return;
      }
      _verificationEpoch++;
      _resetFaceSamples();
      setState(() {
        _initializing = true;
        _error = null;
        _awaitingRescan = false;
        _identityVerified = false;
        _connectionFailure = false;
        _stage = _RecognitionStage.matching;
        _captureQueued = false;
        _canLowerPhone = false;
        _instruction = 'Preparing secure facial verification…';
      });
      await _initialize();
      atlasAttempt?.check();
    });
  }

  Future<void> _resumeAfterCameraSettings() async {
    return AtlasOperation.run(() async {
      final atlasAttempt = AtlasOperation.current;

      final status = await permissions.Permission.camera.status;
      atlasAttempt?.check();
      if (!mounted) {
        return;
      }
      if (status.isGranted) {
        await _restartCameraVerification();
        atlasAttempt?.check();
      } else {
        _showFatal(
          'Camera is still off. Allow Camera for ATLAS in Settings, '
          'then return to this page.',
        );
      }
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
      _captureBlocker = null;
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
      throw const _RecognitionException('Unsupported camera orientation.');
    }
    if (Platform.isIOS) {
      if (frame.planes.length != 1 ||
          frame.format.group != ImageFormatGroup.bgra8888) {
        throw const _RecognitionException('Unsupported camera preview format.');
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
      throw const _RecognitionException('Unsupported camera preview format.');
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
        final box = assessment.displayBox;
        final canCapture =
            assessment.accepted && lightingIssue == null && box != null;
        final stable =
            box != null &&
            canCapture &&
            _holdGate.update(
              box,
              DateTime.now(),
              FaceCaptureGeometry.guideRect(_previewViewport).width,
            );
        if (!canCapture) {
          _holdGate.reset();
        }
        setState(() {
          _captureBlocker = canCapture
              ? null
              : (assessment.accepted ? lightingIssue : assessment.message);
          _faceAligned = canCapture;
          _poseLabel = '';
          _instruction = canCapture
              ? 'Capturing — hold still'
              : (_captureBlocker ?? assessment.message);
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
      if (camera == null ||
          !camera.value.isInitialized ||
          camera.value.isTakingPicture ||
          _processing) {
        return;
      }
      _processing = true;
      XFile? picture;
      NormalizedFaceImage? normalizedImage;
      try {
        setState(() {
          _verifyingCapture = true;
          _captureBlocker = null;
          _canLowerPhone = false;
        });
        if (camera.value.isStreamingImages) {
          await camera.stopImageStream();
          atlasAttempt?.check();
        }
        if (!mounted || _stopped) {
          return;
        }
        _captureStartedAt = DateTime.now().toUtc();
        picture = await camera.takePicture();
        atlasAttempt?.check();
        if (!mounted || _stopped) {
          return;
        }
        // Show loading immediately; every remaining check uses this saved image.
        _scanTimer?.cancel();
        setState(() {
          _verifyingCapture = true;
          _error = null;
          _instruction = 'Photo captured. Hold still for one more second.';
        });
        await WidgetsBinding.instance.endOfFrame;
        atlasAttempt?.check();
        if (!mounted) {
          return;
        }
        setState(() => _camera = null);
        await camera.dispose();
        atlasAttempt?.check();
        await Future<void>.delayed(const Duration(seconds: 1));
        atlasAttempt?.check();
        if (!mounted || _stopped) {
          return;
        }
        setState(() => _canLowerPhone = true);
        normalizedImage = await _faceNet.normalizeCapturedImage(picture.path);
        atlasAttempt?.check();
        // Preserve original facial boundaries for detection and model cropping.
        // The UI outline does not mask or reshape the recognition input.
        final faces = await _detector.processImage(
          InputImage.fromFilePath(normalizedImage.path),
        );
        atlasAttempt?.check();
        if (!mounted || _stopped) {
          return;
        }
        final capturedAssessment = FaceCaptureGeometry.assess(
          faces: faces,
          imageSize: Size(
            normalizedImage.width.toDouble(),
            normalizedImage.height.toDouble(),
          ),
          viewport: _previewViewport,
          cropped: false,
        );
        final face = capturedAssessment.face;
        if (!capturedAssessment.accepted || face == null) {
          _showRescan(capturedAssessment.message);
          return;
        }
        await _handleFace(face, normalizedImage.path);
        atlasAttempt?.check();
      } on CameraException catch (error) {
        _showRescan(_cameraMessage(error));
      } on _RecognitionException catch (error) {
        _showRescan(error.message);
      } on FaceEmbeddingException catch (error) {
        _showRescan(error.message);
      } catch (_) {
        _showRescan('The captured photo could not be processed. Tap RESCAN.');
      } finally {
        if (picture != null) {
          await _deleteFile(picture.path);
        }
        if (normalizedImage != null) {
          await _deleteFile(normalizedImage.path);
        }
        _processing = false;
        if (mounted) {
          setState(() => _verifyingCapture = false);
        }
      }
    });
  }

  void _resetFaceSamples() {
    _samples.clear();
  }

  Future<void> _handleFace(Face face, String imagePath) async {
    return AtlasOperation.run(() async {
      final atlasAttempt = AtlasOperation.current;

      if (_stage == _RecognitionStage.completed || _stopped) {
        return;
      }
      final epoch = _verificationEpoch;
      // Use the single contained face confirmed against the shared guide.
      _resetFaceSamples();
      _updateInstruction('Photo captured. You can lower your phone now.');
      // Lighting was checked in the live preview before capture.
      if (AtlasLivenessService.enabled) {
        _updateInstruction('Checking that a live face is present…');
      } else {
        _updateInstruction('Comparing your face…');
      }
      try {
        await _liveness.verify(imagePath, face);
        atlasAttempt?.check();
      } on StateError catch (error) {
        _showRescan(error.message.toString());
        return;
      } catch (_) {
        _showRescan(
          'Liveness check could not run. Restart the app and try again.',
        );
        return;
      }
      if (!mounted || _stopped || epoch != _verificationEpoch) {
        return;
      }
      final embedding = await _faceNet.createEmbedding(
        normalizedImagePath: imagePath,
        face: face,
      );
      atlasAttempt?.check();
      // Do not start uploading while the user is deciding whether to cancel.
      while (mounted && _confirmingExit) {
        await Future<void>.delayed(const Duration(milliseconds: 40));
        atlasAttempt?.check();
      }
      if (!mounted || _stopped || epoch != _verificationEpoch) {
        return;
      }
      final refreshedFace = await StudentFaceEmbeddingStore.instance.readForUid(
        _profileUid!,
      );
      if (!mounted ||
          _stopped ||
          epoch != _verificationEpoch ||
          FirebaseAuth.instance.currentUser?.uid != _profileUid) {
        return;
      }
      if (refreshedFace != null &&
          refreshedFace.modelName == MobileFaceNetService.modelName &&
          refreshedFace.modelVersion == MobileFaceNetService.modelVersion) {
        _storedEmbedding = refreshedFace.embedding;
      }
      final similarity = _faceNet.cosineSimilarity(embedding, _storedEmbedding);
      if (!similarity.isFinite || similarity < _singleCaptureThreshold) {
        _showRescan(_faceMatchFailure(similarity));
        return;
      }
      atlasAttempt?.check();
      _samples
        ..clear()
        ..add(embedding);
      _scanTimer?.cancel();
      await _verifyMatch();
      atlasAttempt?.check();
    });
  }

  String _faceMatchFailure(double similarity) {
    if (!similarity.isFinite) {
      return 'Your face could not be compared. Please scan again.';
    }
    return 'Your face did not match this account. Please scan again.';
  }

  Future<void> _verifyMatch() async {
    return AtlasOperation.run(() async {
      final atlasAttempt = AtlasOperation.current;

      if (_submitting) {
        return;
      }
      setState(() {
        _submitting = true;
        _stopped = true;
      });
      try {
        if (_samples.length != 1) {
          throw const _RecognitionException(
            'A valid facial image was not captured.',
          );
        }
        final similarity = _faceNet.cosineSimilarity(
          _samples.single,
          _storedEmbedding,
        );
        if (!similarity.isFinite || similarity < _singleCaptureThreshold) {
          throw _RecognitionException(_faceMatchFailure(similarity));
        }
        if (widget.offlineVerificationOnly) {
          _scanTimer?.cancel();
          if (!mounted) {
            return;
          }
          setState(() {
            _stage = _RecognitionStage.completed;
            _instruction = 'Face verified for offline attendance.';
            _error = null;
          });
          _offlineResult = OfflineFaceVerificationResult(
            studentId: _studentId,
            similarity: similarity,
            verifiedAt: DateTime.now().toUtc(),
            capturedAt:
                _captureStartedAt ??
                (throw StateError('Capture time missing.')),
          );
          return;
        }
        setState(() {
          _identityVerified = true;
          _verifyingCapture = false;
          _instruction = 'Face verified. Uploading attendance…';
        });
        final attendanceResult = await _submitWithTimeout();
        atlasAttempt?.check();
        if (!mounted) {
          return;
        }
        _scanTimer?.cancel();
        setState(() {
          _stage = _RecognitionStage.completed;
          _instruction = attendanceResult.message;
          _error = null;
        });
      } on AttendanceUnconfirmed {
        _showSubmissionRetry();
      } on TimeoutException {
        _showSubmissionRetry();
      } on SocketException {
        _showSubmissionRetry();
      } on _RecognitionException catch (error) {
        debugPrint('Recognition/attendance error: ${error.message}');
        if (error.attendanceAlreadyRecorded) {
          _showRecordedAttendanceError(error.message);
        } else if (_identityVerified) {
          _showSubmissionRetry(error.message);
        } else {
          _showRescan(error.message);
        }
      } on FirebaseException catch (error, stackTrace) {
        debugPrint(
          'Firebase error:\n'
          'plugin=${error.plugin}\n'
          'code=${error.code}\n'
          'message=${error.message}\n'
          'stackTrace=$stackTrace',
        );
        if (const {
          'unavailable',
          'deadline-exceeded',
          'network-request-failed',
        }.contains(error.code)) {
          _showSubmissionRetry();
        } else {
          _showSubmissionRetry(_firebaseMessage(error));
        }
      } catch (error, stackTrace) {
        debugPrint(
          'Unexpected attendance error:\n'
          'error=$error\n'
          'stackTrace=$stackTrace',
        );
        _showSubmissionRetry(
          'Face verified. Attendance could not be confirmed. Retry uploading.',
        );
      }
    });
  }

  Future<_AttendanceWriteResult> _submitWithTimeout() {
    final confirmed = _confirmedUpload;
    if (confirmed != null) {
      return Future.value(confirmed);
    }
    // Retain one in-flight upload. A UI timeout cannot cancel a Firestore write.
    final future = _uploadInFlight ??= () async {
      try {
        return await _recordAttendance();
      } finally {
        _uploadInFlight = null;
      }
    }();
    return future.timeout(const Duration(seconds: 120));
  }

  Future<_AttendanceWriteResult> _recordAttendance() async {
    final atlasAttempt = AtlasOperation.current;

    final user = _auth.currentUser;
    if (user == null || user.uid != _profileUid) {
      throw const _RecognitionException('Your session has expired.');
    }
    try {
      final data = await AtlasAttendanceSubmission.submit(
        uid: user.uid,
        studentId: _studentId,
        eventId: widget.eventId,
        action: widget.attendanceAction,
        capturedAt: _captureStartedAt,
        reservationRequestId: widget.reservationRequestId,
        onProgress: (message, progress) {
          if (!mounted) {
            return;
          }
          setState(() {
            _uploadStatus = message;
            _uploadProgress = progress;
          });
        },
      );
      atlasAttempt?.check();
      _pendingSubmission = false;
      final result = _AttendanceWriteResult(
        message: data['message']?.toString() ?? 'Attendance recorded.',
      );
      _confirmedUpload = result;
      return result;
    } on StateError catch (error) {
      final message = error.message.toString();
      final saved = await AtlasAttendanceSubmission.pending(
        _profileUid!,
        widget.eventId,
        widget.attendanceAction,
      );
      _rejectedSavedRequest = saved?['rejected'] == true;
      final alreadyRecorded =
          message.contains('already have a sign-in record') ||
          message.contains('already have a sign-out record') ||
          message.contains('already marked present');
      throw _RecognitionException(
        message,
        attendanceAlreadyRecorded: alreadyRecorded,
      );
    }
  }

  Future<void> _replaceRejectedRequest() async {
    if (_submitting) {
      return;
    }
    setState(() => _submitting = true);
    try {
      final uid = _auth.currentUser?.uid;
      if (uid == null) throw StateError('Sign in again.');
      await AtlasAttendanceSubmission.discardRejected(
        uid,
        widget.eventId,
        widget.attendanceAction,
      );
      if (!mounted) return;
      _rejectedSavedRequest = false;
      _pendingSubmission = false;
      _identityVerified = false;
      _submitting = false;
      // A rejected request must restart admission and GPS, not reuse the
      // expired reservation passed to this facial-verification page.
      await Navigator.of(context).pushReplacement<void, void>(
        MaterialPageRoute<void>(
          builder: (_) => CheckLocationPage(
            eventId: widget.eventId,
            attendanceAction: widget.attendanceAction,
          ),
        ),
      );
    } catch (error) {
      final message = error is StateError
          ? error.message.toString()
          : 'Weak or no internet connection. Connect and try again.';
      if (message.contains('already have a sign-in record') ||
          message.contains('already have a sign-out record')) {
        _showRecordedAttendanceError(message);
      } else {
        _rejectedSavedRequest = true;
        _showSubmissionRetry(message);
      }
    } finally {
      if (mounted) setState(() => _submitting = false);
    }
  }

  void _showSubmissionRetry([String? message]) {
    if (!mounted) {
      return;
    }
    _scanTimer?.cancel();
    setState(() {
      _pendingSubmission = true;
      _connectionFailure = message == null;
      _submitting = false;
      _stopped = true;
      _awaitingRescan = false;
      _error =
          message ??
          'Face already verified, but attendance upload failed due to weak '
              'or no internet connection. Check Wi-Fi or mobile data and tap Retry.';
      _instruction = 'Face verified · upload not confirmed';
    });
  }

  Future<void> _retrySubmission() async {
    return AtlasOperation.run(() async {
      final atlasAttempt = AtlasOperation.current;

      if (_submitting) {
        return;
      }
      setState(() {
        _submitting = true;
        _error = null;
      });
      try {
        final result = await _submitWithTimeout();
        atlasAttempt?.check();
        if (!mounted) {
          return;
        }
        setState(() {
          _stage = _RecognitionStage.completed;
          _instruction = result.message;
          _error = null;
        });
      } on AttendanceUnconfirmed {
        _showSubmissionRetry();
      } on _RecognitionException catch (error) {
        if (error.attendanceAlreadyRecorded) {
          _showRecordedAttendanceError(error.message);
        } else {
          _showSubmissionRetry(error.message);
        }
      } on FirebaseException catch (error) {
        if (const {
          'unavailable',
          'deadline-exceeded',
          'network-request-failed',
        }.contains(error.code)) {
          _showSubmissionRetry();
        } else {
          _showSubmissionRetry(_firebaseMessage(error));
        }
      } on TimeoutException {
        _showSubmissionRetry();
      } on SocketException {
        _showSubmissionRetry();
      } catch (_) {
        _showSubmissionRetry(
          'Face verified. Attendance could not be confirmed. Retry uploading.',
        );
      } finally {
        if (mounted) {
          setState(() => _submitting = false);
        }
      }
    });
  }

  void _updateInstruction(String value) {
    if (!mounted || _instruction == value) {
      return;
    }
    setState(() {
      _instruction = value;
      _error = null;
    });
  }

  void _showFatal(String value) {
    _verificationEpoch++;
    _resetFaceSamples();
    _scanTimer?.cancel();
    if (!mounted) {
      return;
    }
    setState(() {
      _initializing = false;
      _stopped = true;
      _error = value;
      _instruction = 'Facial verification unavailable';
    });
  }

  void _openFaceRegistration() {
    if (!mounted || _openingFaceRegistration) {
      return;
    }
    _openingFaceRegistration = true;
    unawaited(
      Navigator.of(context).pushReplacement<void, void>(
        MaterialPageRoute<void>(
          builder: (_) =>
              const StudentFaceRegistrationPage(startImmediately: true),
        ),
      ),
    );
  }

  void _returnToDashboard() {
    if (!mounted) {
      return;
    }
    Navigator.pushNamedAndRemoveUntil(
      context,
      '/student-dashboard',
      (route) => false,
    );
  }

  void _showRecordedAttendanceError(String message) {
    _scanTimer?.cancel();
    _verificationEpoch++;
    _resetFaceSamples();
    if (!mounted) {
      return;
    }
    setState(() {
      _attendanceAlreadyRecorded = true;
      _pendingSubmission = false;
      _rejectedSavedRequest = false;
      _initializing = false;
      _submitting = false;
      _stopped = true;
      _awaitingRescan = false;
      _error = message;
      _instruction = 'Attendance submission ended';
    });
  }

  void _showRescan(String message) {
    _scanTimer?.cancel();
    _verificationEpoch++;
    _resetFaceSamples();
    _submitting = false;
    _stopped = true;
    _awaitingRescan = true;
    if (!mounted) {
      return;
    }
    setState(() {
      _stage = _RecognitionStage.matching;
      _error = message;
      _instruction = 'Verification was not completed.';
    });
  }

  Future<void> _rescan() async {
    return AtlasOperation.run(() async {
      final atlasAttempt = AtlasOperation.current;

      await _restartCameraVerification();
      atlasAttempt?.check();
    });
  }

  void _startScanTimer() {
    _scanTimer?.cancel();
    if (!mounted || _stage == _RecognitionStage.completed) {
      return;
    }
    _stageSecondsRemaining = _stageDurationSeconds;
    _scanTimer = Timer.periodic(const Duration(seconds: 1), (timer) {
      if (!mounted || _stage == _RecognitionStage.completed) {
        timer.cancel();
        return;
      }
      // Live guidance clears itself; do not turn a lighting/positioning issue
      // into a timeout dialog while the student is correcting it.
      if (_captureBlocker != null) {
        return;
      }
      if (_stageSecondsRemaining <= 1) {
        timer.cancel();
        _showRescan(
          'The ${_stageLabel.toLowerCase()} stage timed out after 30 seconds. '
          'Tap Rescan to try again.',
        );
        return;
      }
      _stageSecondsRemaining--;
    });
  }

  String get _stageLabel => 'Verify';
  Future<void> _showSystemBars() async {
    return AtlasOperation.run(() async {
      final atlasAttempt = AtlasOperation.current;

      await SystemChrome.setEnabledSystemUIMode(SystemUiMode.edgeToEdge);
      atlasAttempt?.check();
    });
  }

  void _finishSuccess() {
    if (widget.offlineVerificationOnly) {
      Navigator.of(context).pop(_offlineResult);
    } else {
      Navigator.pushNamedAndRemoveUntil(
        context,
        '/student-dashboard',
        (route) => false,
      );
    }
  }

  Future<void> _confirmExit() async {
    return AtlasOperation.run(() async {
      final atlasAttempt = AtlasOperation.current;

      if (_confirmingExit) {
        return;
      }
      if (_attendanceAlreadyRecorded) {
        _returnToDashboard();
        return;
      }
      if (_stage == _RecognitionStage.completed) {
        _finishSuccess();
        return;
      }
      _confirmingExit = true;
      final wasUploading = _identityVerified || _pendingSubmission;
      final shouldExit = await showDialog<bool>(
        context: context,
        barrierDismissible: false,
        builder: (dialogContext) => FaceCaptureMessageDialog(
          icon: AtlasIcons.help_outline_rounded,
          color: _primary,
          title: wasUploading
              ? 'Leave attendance upload?'
              : 'Cancel verification?',
          message: wasUploading
              ? 'A request already sent may still finish. Leaving does not undo attendance. Check your record before trying again.'
              : 'Your current face scan will be discarded.',
          primaryLabel: 'LEAVE',
          secondaryLabel: 'CONTINUE',
          onPrimary: () => Navigator.pop(dialogContext, true),
          onSecondary: () => Navigator.pop(dialogContext, false),
        ),
      );
      atlasAttempt?.check();
      _confirmingExit = false;
      if (!mounted) {
        return;
      }
      if (shouldExit == true) {
        _stopped = true;
        _verificationEpoch++;
        _scanTimer?.cancel();
        AtlasOperation.cancelAll();
        Navigator.pop(context);
      }
    });
  }

  Future<void> _deleteFile(String path) async {
    try {
      final file = File(path);
      if (await file.exists()) {
        await file.delete();
      }
    } catch (_) {}
  }

  String _firebaseMessage(FirebaseException error) => switch (error.code) {
    'permission-denied' => 'Attendance access was denied. Please sign in again. If it continues, contact an administrator.',
    'unauthenticated' => 'Your session expired. Please sign in again.',
    'unavailable' || 'deadline-exceeded' || 'network-request-failed' => 'Cannot reach the server. Check Wi-Fi or mobile data and retry uploading.',
    'aborted' => 'The attendance server is busy updating records. Please retry. Your face is already verified.',
    _ => 'Attendance could not be saved. Please try again.',
  };

  String _cameraMessage(CameraException error) {
    if (error.code.startsWith('CameraAccessDenied') ||
        error.code == 'CameraAccessRestricted') {
      return 'Camera permission was denied.';
    }
    return 'The camera could not be started.';
  }

  @override
  void didChangeMetrics() {
    super.didChangeMetrics();
    Future<void>.delayed(const Duration(milliseconds: 600), () {
      if (mounted) {
        unawaited(_showSystemBars());
      }
    });
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.resumed && _openingSettings) {
      _openingSettings = false;
      unawaited(_resumeAfterCameraSettings());
      return;
    }
    // Permission dialogs also cause lifecycle changes: do not start a loop.
    if (_initializationRunning ||
        _permissionBlocked ||
        _confirmingExit ||
        _verifyingCapture ||
        _captureQueued) {
      return;
    }
    if (_stage == _RecognitionStage.completed ||
        _awaitingRescan ||
        _pendingSubmission) {
      return;
    }
    if (state == AppLifecycleState.paused ||
        state == AppLifecycleState.inactive) {
      _stopped = true;
      _holdGate.reset();
      _faceAligned = false;
      _verificationEpoch++;
      _resetFaceSamples();
      _scanTimer?.cancel();
    } else if (state == AppLifecycleState.resumed && !_submitting) {
      unawaited(_showSystemBars());
      _stopped = false;
      _startScanTimer();
      unawaited(_startAutomaticPreview());
    }
  }

  @override
  void dispose() {
    final uid = _auth.currentUser?.uid;
    final requestId = widget.reservationRequestId;
    final studentId = _studentId.isNotEmpty
        ? _studentId
        : widget.reservationStudentId;
    if (!widget.offlineVerificationOnly &&
        !_identityVerified &&
        uid != null &&
        requestId != null &&
        studentId != null) {
      unawaited(
        AtlasAttendanceReservation.cancel(
          db: _firestore,
          uid: uid,
          eventId: widget.eventId,
          studentId: studentId,
          action: widget.attendanceAction,
          requestId: requestId,
        ),
      );
    }
    _stopped = true;
    _scanTimer?.cancel();
    WidgetsBinding.instance.removeObserver(this);
    _verificationEpoch++;
    unawaited(_disposeResources());
    SystemChrome.setEnabledSystemUIMode(SystemUiMode.edgeToEdge);
    unawaited(SystemChrome.setPreferredOrientations(DeviceOrientation.values));
    super.dispose();
  }

  Future<void> _disposeResources() async {
    while (_processing || _previewProcessing || _initializationRunning) {
      await Future<void>.delayed(const Duration(milliseconds: 40));
    }
    await _camera?.dispose();
    await _detector.close();
    await _liveness.dispose();
    _faceNet.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final success = _stage == _RecognitionStage.completed;
    final busy = _initializing || _verifyingCapture || _submitting;
    Widget? overlay;
    if (success || _error != null) {
      overlay = FaceCaptureMessageDialog(
        icon: success
            ? AtlasIcons.check_circle_outline_rounded
            : AtlasIcons.error_outline_rounded,
        color: success ? AtlasColors.green : AtlasColors.red,
        title: success
            ? (widget.offlineVerificationOnly
                  ? 'Face verified'
                  : 'Attendance recorded')
            : _needsFaceRegistration
            ? 'Register your face'
            : _connectionFailure
            ? 'Weak or no internet connection'
            : _identityVerified
            ? 'Attendance upload failed'
            : 'Verification failed',
        message: success ? _instruction : _error!,
        primaryLabel: success
            ? 'DONE'
            : _needsFaceRegistration
            ? 'REGISTER FACE'
            : _rejectedSavedRequest
            ? 'START AGAIN'
            : _pendingSubmission
            ? 'RETRY'
            : _attendanceAlreadyRecorded
            ? 'DONE'
            : _permissionBlocked
            ? (_permissionNeedsSettings ? 'OPEN SETTINGS' : 'ALLOW CAMERA')
            : _awaitingRescan
            ? 'RESCAN'
            : 'RETRY',
        secondaryLabel: success || _attendanceAlreadyRecorded ? null : 'CANCEL',
        onSecondary: success || _attendanceAlreadyRecorded
            ? null
            : _confirmExit,
        onPrimary: success
            ? _finishSuccess
            : _needsFaceRegistration
            ? _openFaceRegistration
            : _rejectedSavedRequest
            ? _replaceRejectedRequest
            : _pendingSubmission
            ? _retrySubmission
            : _attendanceAlreadyRecorded
            ? _returnToDashboard
            : _permissionBlocked
            ? _retryCameraPermission
            : _awaitingRescan
            ? _rescan
            : _restartCameraVerification,
      );
    } else if (busy) {
      overlay = FaceCaptureMessageDialog(
        icon: AtlasIcons.face_retouching_natural,
        color: _primary,
        title: _initializing
            ? 'Preparing verification'
            : _identityVerified
            ? '2 of 2 · Uploading attendance'
            : '1 of 2 · Verifying face',
        message: _initializing
            ? 'Preparing the camera.'
            : _identityVerified
            ? 'Face verified. Sending attendance. You can lower your phone.'
            : _canLowerPhone
            ? 'Comparing your face on this phone.'
            : 'Hold still while your photo is captured.',
        secondaryLabel: 'CANCEL',
        onSecondary: _confirmExit,
        progressLabel: _identityVerified ? _uploadStatus : null,
        progressValue: _identityVerified ? _uploadProgress : null,
        showProgress: true,
      );
    }
    return AnnotatedRegion<SystemUiOverlayStyle>(
      value: const SystemUiOverlayStyle(
        statusBarColor: Colors.transparent,
        statusBarIconBrightness: Brightness.dark,
        systemNavigationBarColor: Colors.white,
        systemNavigationBarIconBrightness: Brightness.dark,
        systemNavigationBarDividerColor: Colors.transparent,
        systemNavigationBarContrastEnforced: false,
      ),
      child: PopScope(
        canPop: false,
        onPopInvokedWithResult: (didPop, result) {
          if (!didPop) {
            unawaited(_confirmExit());
          }
        },
        child: ColoredBox(
          color: Colors.white,
          child: SafeArea(
            top: false,
            child: FaceCaptureView(
              title: 'FACIAL RECOGNITION',
              camera: _camera,
              instruction: _instruction,
              poseLabel: _poseLabel,
              aligned: _faceAligned,
              countdown: _faceAligned && !_processing && !_captureQueued
                  ? _holdGate.secondsRemaining.ceil().clamp(1, 3).toInt()
                  : null,
              overlay: overlay,
              captureNotice: overlay == null ? _captureBlocker : null,
              onViewport: (size) => _previewViewport = size,
              onBack: _confirmExit,
            ),
          ),
        ),
      ),
    );
  }
}

class _RecognitionException implements Exception {
  const _RecognitionException(
    this.message, {
    this.attendanceAlreadyRecorded = false,
    this.faceRegistrationRequired = false,
  });
  final String message;
  final bool attendanceAlreadyRecorded;
  final bool faceRegistrationRequired;
}

class _AttendanceWriteResult {
  const _AttendanceWriteResult({required this.message});
  final String message;
}
