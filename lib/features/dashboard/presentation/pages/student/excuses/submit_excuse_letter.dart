import '../../../../../../core/services/atlas_student_records.dart';
import '../../../../../../core/services/atlas_operation.dart';
import '../../../../../../core/theme/atlas_design.dart';
import '../student_ui.dart';
import '../../../../../../core/services/atlas_excuse_service.dart';

import 'dart:async';
import 'dart:io';
import 'dart:math' as math;

import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:file_picker/file_picker.dart' as picker;
import 'package:firebase_auth/firebase_auth.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:open_filex/open_filex.dart';

class SubmitExcuseLetterPage extends StatefulWidget {
  const SubmitExcuseLetterPage({required this.eventId, super.key});
  final String eventId;
  @override
  State<SubmitExcuseLetterPage> createState() => _SubmitExcuseLetterPageState();
}

class _SubmitExcuseLetterPageState extends State<SubmitExcuseLetterPage>
    with WidgetsBindingObserver {
  static const Color _atlasBlue = AtlasColors.primary;
  static const Color _lightBlue = AtlasColors.lightBlue;
  static const Color _background = AtlasColors.background;
  static const Color _muted = AtlasColors.muted;
  static const int _maximumFileBytes = 5 * 1024 * 1024;
  final FirebaseAuth _auth = FirebaseAuth.instance;
  final FirebaseFirestore _firestore = FirebaseFirestore.instance;
  picker.PlatformFile? _selectedPdf;
  int _selectedPdfSize = 0;
  String _eventName = '';
  bool _loadingPage = true;
  bool _submitting = false;
  bool _alreadySubmitted = false;
  double _uploadProgress = 0;
  String? _errorMessage;
  String? _successMessage;
  Timer? _systemUiTimer;
  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    unawaited(_showSystemBars());
    unawaited(_loadSubmissionContext());
  }

  Future<void> _showSystemBars() async {
    return AtlasOperation.run(() async {
      final atlasAttempt = AtlasOperation.current;

      await SystemChrome.setEnabledSystemUIMode(SystemUiMode.edgeToEdge);
      atlasAttempt?.check();
    });
  }

  @override
  void didChangeMetrics() {
    super.didChangeMetrics();
    _systemUiTimer?.cancel();
    _systemUiTimer = Timer(const Duration(milliseconds: 900), () {
      if (mounted) {
        unawaited(_showSystemBars());
      }
    });
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.resumed) {
      unawaited(_showSystemBars());
    }
  }

  Future<void> _loadSubmissionContext() async {
    return AtlasOperation.run(() async {
      final atlasAttempt = AtlasOperation.current;

      final user = _auth.currentUser;
      if (user == null) {
        _setLoadError('Your session has expired. Please log in again.');
        return;
      }
      try {
        final eventReference = _firestore
            .collection('events')
            .doc(widget.eventId);
        final studentReference = (await AtlasStudentRecords.reference(
          _firestore,
          user.uid,
        ));
        final excuseReference = _firestore
            .collection('excuseLetters')
            .doc('${widget.eventId}_${user.uid}');
        final results = await AtlasOperation.wait(
          Future.wait([
            eventReference.get(),
            studentReference.get(),
            excuseReference.get(),
          ]),
          atlasAttempt,
        );
        atlasAttempt?.check();
        final eventSnapshot = results[0];
        final studentSnapshot = results[1];
        final excuseSnapshot = results[2];
        if (!eventSnapshot.exists) {
          throw const _PageException('The selected event could not be found.');
        }
        if (!studentSnapshot.exists) {
          throw const _PageException(
            'Your student profile could not be found.',
          );
        }
        final eventData = eventSnapshot.data() ?? <String, dynamic>{};
        final studentData = studentSnapshot.data() ?? <String, dynamic>{};
        final studentId = _stringValue(studentData['studentId']);
        final eventName = _stringValue(
          eventData['eventName'],
          fallback: 'Selected event',
        );
        if (studentId.isEmpty) {
          throw const _PageException(
            'Your student profile does not contain a Student ID.',
          );
        }
        if (!mounted) {
          return;
        }
        setState(() {
          _eventName = eventName;
          _alreadySubmitted =
              excuseSnapshot.exists &&
              excuseSnapshot.data()?['status'] != 'rejected';
          _loadingPage = false;
          if (_alreadySubmitted) {
            _errorMessage =
                'You already submitted an excuse letter for this event.';
          }
        });
      } on FirebaseException catch (error) {
        _setLoadError(_firebaseMessage(error, operation: 'load'));
      } on _PageException catch (error) {
        _setLoadError(error.message);
      } catch (_) {
        _setLoadError(
          'The excuse-letter form could not be loaded. Please try again.',
        );
      }
    });
  }

  void _setLoadError(String message) {
    if (!mounted) {
      return;
    }
    setState(() {
      _loadingPage = false;
      _errorMessage = message;
    });
  }

  String _stringValue(Object? value, {String fallback = ''}) {
    final result = value?.toString().trim() ?? '';
    return result.isEmpty ? fallback : result;
  }

  Future<void> _pickPdf() async {
    return AtlasOperation.run(() async {
      final atlasAttempt = AtlasOperation.current;

      if (_submitting || _alreadySubmitted) {
        return;
      }
      setState(() {
        _errorMessage = null;
        _successMessage = null;
      });
      try {
        final selectedFile = await picker.FilePicker.pickFile(
          type: picker.FileType.custom,
          allowedExtensions: const ['pdf'],
        );
        atlasAttempt?.check();
        if (selectedFile == null || !mounted) {
          return;
        }
        final filePath = selectedFile.path;
        if (filePath == null || filePath.trim().isEmpty) {
          _showError('The selected PDF could not be accessed.');
          return;
        }
        final extension = selectedFile.extension?.toLowerCase();
        final hasPdfExtension =
            extension == 'pdf' ||
            selectedFile.name.toLowerCase().endsWith('.pdf');
        if (!hasPdfExtension) {
          _showError('Only PDF files are accepted.');
          return;
        }
        final localFile = File(filePath);
        if (!await localFile.exists()) {
          _showError('The selected PDF no longer exists on this device.');
          return;
        }
        final fileSize = await localFile.length();
        atlasAttempt?.check();
        if (fileSize <= 0) {
          _showError('The selected PDF is empty.');
          return;
        }
        if (fileSize > _maximumFileBytes) {
          _showError('The PDF must not be larger than 5 MB.');
          return;
        }
        if (!mounted) {
          return;
        }
        setState(() {
          _selectedPdf = selectedFile;
          _selectedPdfSize = fileSize;
          _errorMessage = null;
        });
      } on PlatformException {
        _showError('The file picker could not be opened. Please try again.');
      } catch (_) {
        _showError(
          'The selected PDF could not be prepared. Please select it again.',
        );
      }
    });
  }

  Future<void> _previewPdf() async {
    return AtlasOperation.run(() async {
      final atlasAttempt = AtlasOperation.current;

      final filePath = _selectedPdf?.path;
      if (filePath == null || filePath.isEmpty) {
        _showError('Select a PDF before opening the preview.');
        return;
      }
      final result = await OpenFilex.open(filePath, type: 'application/pdf');
      atlasAttempt?.check();
      if (result.type != ResultType.done) {
        _showError(
          'The PDF could not be opened. Make sure a PDF viewer is installed.',
        );
      }
    });
  }

  Future<void> _confirmSubmission() async {
    return AtlasOperation.run(() async {
      final atlasAttempt = AtlasOperation.current;

      if (_selectedPdf == null || _submitting || _alreadySubmitted) {
        return;
      }
      final confirmed = await showDialog<bool>(
        context: context,
        barrierDismissible: false,
        builder: (dialogContext) {
          return AtlasAlertDialog(
            backgroundColor: Colors.white,
            surfaceTintColor: Colors.transparent,
            shape: RoundedRectangleBorder(
              borderRadius: BorderRadius.circular(20),
            ),
            icon: Container(
              width: 58,
              height: 58,
              alignment: Alignment.center,
              decoration: BoxDecoration(
                color: AtlasColors.lightFill,
                borderRadius: BorderRadius.circular(16),
              ),
              child: const AtlasIcon(
                AtlasIcons.upload_file_rounded,
                color: _atlasBlue,
                size: 30,
              ),
            ),
            title: Text(
              'Submit excuse letter?',
              textAlign: TextAlign.center,
              style: AtlasText.outfit(
                color: _atlasBlue,
                fontSize: 20,
                fontWeight: FontWeight.w700,
              ),
            ),
            content: Text(
              'Confirm that the selected PDF is the correct excuse letter '
              'for $_eventName. It cannot be replaced after submission.',
              textAlign: TextAlign.center,
              style: AtlasText.poppins(
                color: _muted,
                fontSize: 12,
                height: 1.5,
              ),
            ),
            actionsPadding: const EdgeInsets.fromLTRB(18, 0, 18, 18),
            actions: [
              Row(
                children: [
                  Expanded(
                    child: OutlinedButton(
                      onPressed: () {
                        Navigator.pop(dialogContext, false);
                      },
                      style: OutlinedButton.styleFrom(
                        foregroundColor: _atlasBlue,
                        minimumSize: const Size.fromHeight(45),
                        side: const BorderSide(color: AtlasColors.border),
                        shape: RoundedRectangleBorder(
                          borderRadius: BorderRadius.circular(12),
                        ),
                      ),
                      child: Text(
                        'CANCEL',
                        style: AtlasText.outfit(
                          fontSize: 11,
                          fontWeight: FontWeight.w700,
                        ),
                      ),
                    ),
                  ),
                  const SizedBox(width: 10),
                  Expanded(
                    child: AtlasActionShell(
                      child: FilledButton(
                        onPressed: () {
                          Navigator.pop(dialogContext, true);
                        },
                        style: FilledButton.styleFrom(
                          backgroundColor: _atlasBlue,
                          foregroundColor: Colors.white,
                          minimumSize: const Size.fromHeight(45),
                          shape: RoundedRectangleBorder(
                            borderRadius: BorderRadius.circular(12),
                          ),
                        ),
                        child: Text(
                          'SUBMIT',
                          style: AtlasText.outfit(
                            fontSize: 11,
                            fontWeight: FontWeight.w700,
                          ),
                        ),
                      ),
                    ),
                  ),
                ],
              ),
            ],
          );
        },
      );
      atlasAttempt?.check();
      unawaited(_showSystemBars());
      if (confirmed == true) {
        await _submitExcuseLetter();
        atlasAttempt?.check();
      }
    });
  }

  Future<void> _submitExcuseLetter() async {
    return AtlasOperation.run(() async {
      final atlasAttempt = AtlasOperation.current;

      final selected = _selectedPdf;
      final path = selected?.path;
      if (_auth.currentUser == null) {
        _showError('Your session has expired. Please log in again.');
        return;
      }
      if (selected == null || path == null || _submitting) {
        _showError('Select your excuse-letter PDF first.');
        return;
      }
      setState(() {
        _submitting = true;
        _uploadProgress = 0;
        _errorMessage = null;
        _successMessage = null;
      });
      try {
        await AtlasExcuseService(firestore: _firestore, auth: _auth).submit(
          eventId: widget.eventId,
          file: File(path),
          originalFileName: selected.name,
          onProgress: (value) {
            if (mounted) {
              setState(() => _uploadProgress = value);
            }
          },
        );
        atlasAttempt?.check();
        if (!mounted) {
          return;
        }
        setState(() {
          _submitting = false;
          _alreadySubmitted = true;
          _uploadProgress = 1;
          _successMessage =
              'Your excuse letter was submitted successfully and is '
              'waiting for administrator review.';
        });
      } on StateError catch (error) {
        _finishWithError(error.message.toString());
      } on FirebaseException catch (error) {
        _finishWithError(
          _firebaseMessage(
            error,
            operation: error.plugin == 'firebase_storage'
                ? 'storage'
                : 'firestore',
          ),
        );
      } catch (_) {
        _finishWithError(
          'Your excuse letter could not be submitted. Please try again.',
        );
      }
    });
  }

  String _firebaseMessage(
    FirebaseException error, {
    required String operation,
  }) {
    if (error.code == 'permission-denied' || error.code == 'unauthorized') {
      if (operation == 'storage') {
        return 'The PDF upload was denied by Firebase Storage. '
            'Deploy the updated storage.rules file.';
      }
      if (operation == 'firestore' ||
          operation == 'check' ||
          operation == 'load') {
        return 'The excuse-letter request was denied by Firestore. '
            'Deploy the updated firestore.rules file and verify that your '
            'users document has role "student" and isActive set to true.';
      }
    }
    switch (error.code) {
      case 'canceled':
        return 'The PDF upload was canceled.';
      case 'object-not-found':
        return 'The uploaded PDF could not be found.';
      case 'quota-exceeded':
        return 'File uploads are temporarily unavailable.';
      case 'unavailable':
      case 'network-request-failed':
      case 'retry-limit-exceeded':
        return 'Check your internet connection and try again.';
      case 'already-exists':
        return 'You already submitted an excuse letter for this event.';
      default:
        return 'Submission failed (${error.code}). Please try again.';
    }
  }

  void _finishWithError(String message) {
    if (!mounted) {
      return;
    }
    setState(() {
      _submitting = false;
      _uploadProgress = 0;
      _errorMessage = message;
      _successMessage = null;
    });
  }

  void _showError(String message) {
    if (!mounted) {
      return;
    }
    setState(() {
      _errorMessage = message;
      _successMessage = null;
    });
  }

  String _fileSizeLabel(int bytes) {
    if (bytes >= 1024 * 1024) {
      return '${(bytes / (1024 * 1024)).toStringAsFixed(1)} MB';
    }
    return '${(bytes / 1024).toStringAsFixed(1)} KB';
  }

  Future<void> _goBack() async {
    return AtlasOperation.run(() async {
      if (_submitting) {
        _showError('Please wait until the upload is complete.');
        return;
      }
      if (mounted) {
        Navigator.pop(context);
      }
    });
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    _systemUiTimer?.cancel();
    SystemChrome.setEnabledSystemUIMode(SystemUiMode.edgeToEdge);
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final statusBarHeight = MediaQuery.paddingOf(context).top;
    return AnnotatedRegion<SystemUiOverlayStyle>(
      value: const SystemUiOverlayStyle(
        statusBarColor: Colors.transparent,
        statusBarIconBrightness: Brightness.light,
        statusBarBrightness: Brightness.dark,
        systemStatusBarContrastEnforced: false,
        systemNavigationBarColor: Colors.transparent,
        systemNavigationBarIconBrightness: Brightness.dark,
        systemNavigationBarDividerColor: Colors.transparent,
        systemNavigationBarContrastEnforced: false,
      ),
      child: PopScope(
        canPop: !_submitting,
        child: Scaffold(
          backgroundColor: _background,
          extendBody: true,
          body: Stack(
            fit: StackFit.expand,
            children: [
              _buildHeaderBackground(statusBarHeight),
              Positioned.fill(
                top: statusBarHeight + 102,
                child: _loadingPage
                    ? _buildLoadingState()
                    : SingleChildScrollView(
                        physics: const BouncingScrollPhysics(),
                        padding: const EdgeInsets.fromLTRB(18, 24, 18, 96),
                        child: Center(
                          child: ConstrainedBox(
                            constraints: const BoxConstraints(maxWidth: 520),
                            child: _buildForm(),
                          ),
                        ),
                      ),
              ),
              _buildHeaderContent(statusBarHeight),
            ],
          ),
          bottomNavigationBar: StudentNavigationInset(
            child: _buildBottomNavigation(),
          ),
        ),
      ),
    );
  }

  Widget _buildHeaderBackground(double statusBarHeight) {
    return Positioned(
      top: 0,
      left: 0,
      right: 0,
      child: IgnorePointer(
        child: SizedBox(
          height: statusBarHeight + 265,
          child: Stack(
            fit: StackFit.expand,
            children: [
              const DecoratedBox(
                decoration: BoxDecoration(
                  gradient: LinearGradient(
                    begin: Alignment.topCenter,
                    end: Alignment.bottomCenter,
                    colors: [
                      AtlasColors.primary,
                      AtlasColors.primary,
                      Color(0xF0060E4D),
                      Color(0xC7060E4D),
                      Color(0x8F060E4D),
                      Color(0x52060E4D),
                      Color(0x22060E4D),
                      Color(0x00060E4D),
                    ],
                    stops: [0, 0.30, 0.42, 0.55, 0.67, 0.78, 0.90, 1],
                  ),
                ),
              ),
              CustomPaint(painter: const _HeaderHoneycombPainter()),
            ],
          ),
        ),
      ),
    );
  }

  Widget _buildHeaderContent(double statusBarHeight) {
    return Positioned(
      top: statusBarHeight + 16,
      left: 18,
      right: 18,
      child: Row(
        children: [
          IconButton(
            tooltip: 'Back',
            onPressed: _goBack,
            style: IconButton.styleFrom(
              foregroundColor: Colors.white,
              backgroundColor: _lightBlue.withValues(alpha: 0.18),
              side: BorderSide(color: _lightBlue.withValues(alpha: 0.32)),
              minimumSize: const Size(44, 44),
              shape: RoundedRectangleBorder(
                borderRadius: BorderRadius.circular(12),
              ),
            ),
            icon: const AtlasIcon(AtlasIcons.arrow_back_rounded, size: 22),
          ),
          const SizedBox(width: 13),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  'SUBMIT EXCUSE LETTER',
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: AtlasText.outfit(
                    color: Colors.white,
                    fontSize: 19,
                    fontWeight: FontWeight.w800,
                    letterSpacing: 0.5,
                    height: 1,
                  ),
                ),
                const SizedBox(height: 5),
                Text(
                  'Upload a PDF for administrator review',
                  style: AtlasText.poppins(
                    color: AtlasColors.lightFill,
                    fontSize: 9.5,
                    fontWeight: FontWeight.w500,
                  ),
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildLoadingState() {
    return Center(
      child: Container(
        margin: const EdgeInsets.symmetric(horizontal: 28),
        padding: const EdgeInsets.symmetric(horizontal: 24, vertical: 22),
        decoration: BoxDecoration(
          color: Colors.white,
          borderRadius: BorderRadius.circular(16),
          boxShadow: [AtlasShadows.surface],
        ),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            const CircularProgressIndicator(
              color: _atlasBlue,
              strokeWidth: 2.5,
            ),
            const SizedBox(height: 14),
            Text(
              'Preparing the excuse-letter form…',
              textAlign: TextAlign.center,
              style: AtlasText.poppins(
                color: _muted,
                fontSize: 12,
                fontWeight: FontWeight.w500,
              ),
            ),
          ],
        ),
      ),
    );
  }

  Widget _buildForm() {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        _buildEventCard(),
        const SizedBox(height: 16),
        if (_errorMessage != null) ...[
          _StatusMessage(
            type: _alreadySubmitted
                ? _StatusType.information
                : _StatusType.error,
            message: _errorMessage!,
          ),
          const SizedBox(height: 16),
        ],
        if (_successMessage != null) ...[
          _StatusMessage(type: _StatusType.success, message: _successMessage!),
          const SizedBox(height: 16),
        ],
        _buildUploadCard(),
        const SizedBox(height: 18),
        SizedBox(
          height: 48,
          child: AtlasActionShell(
            child: FilledButton.icon(
              onPressed:
                  _selectedPdf != null && !_submitting && !_alreadySubmitted
                  ? _confirmSubmission
                  : null,
              style: FilledButton.styleFrom(
                backgroundColor: _atlasBlue,
                foregroundColor: Colors.white,
                disabledBackgroundColor: AtlasColors.disabled,
                shape: RoundedRectangleBorder(
                  borderRadius: BorderRadius.circular(12),
                ),
              ),
              icon: _submitting
                  ? const SizedBox(
                      width: 19,
                      height: 19,
                      child: CircularProgressIndicator(
                        color: Colors.white,
                        strokeWidth: 2.2,
                      ),
                    )
                  : const AtlasIcon(AtlasIcons.cloud_upload_outlined, size: 20),
              label: Text(
                _submitting
                    ? 'UPLOADING ${(_uploadProgress * 100).round()}%'
                    : _alreadySubmitted
                    ? 'ALREADY SUBMITTED'
                    : 'SUBMIT EXCUSE LETTER',
                style: AtlasText.outfit(
                  fontSize: 12,
                  fontWeight: FontWeight.w700,
                  letterSpacing: 0.5,
                ),
              ),
            ),
          ),
        ),
      ],
    );
  }

  Widget _buildEventCard() {
    return Container(
      padding: const EdgeInsets.all(17),
      decoration: BoxDecoration(
        color: Colors.white,
        borderRadius: BorderRadius.circular(16),
        boxShadow: [AtlasShadows.surface],
      ),
      child: Row(
        children: [
          Container(
            width: 46,
            height: 46,
            alignment: Alignment.center,
            decoration: BoxDecoration(
              color: AtlasColors.lightFill,
              borderRadius: BorderRadius.circular(12),
            ),
            child: const AtlasIcon(
              AtlasIcons.event_note_rounded,
              color: _atlasBlue,
              size: 24,
            ),
          ),
          const SizedBox(width: 13),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  'EVENT',
                  style: AtlasText.outfit(
                    color: _muted,
                    fontSize: 9,
                    fontWeight: FontWeight.w700,
                    letterSpacing: 0.7,
                  ),
                ),
                const SizedBox(height: 3),
                Text(
                  _eventName,
                  maxLines: 2,
                  overflow: TextOverflow.ellipsis,
                  style: AtlasText.outfit(
                    color: _atlasBlue,
                    fontSize: 16,
                    fontWeight: FontWeight.w700,
                  ),
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildUploadCard() {
    final selectedFile = _selectedPdf;
    return Container(
      padding: const EdgeInsets.all(19),
      decoration: BoxDecoration(
        color: Colors.white,
        borderRadius: BorderRadius.circular(20),
        boxShadow: [AtlasShadows.surface],
      ),
      child: Column(
        children: [
          Container(
            width: 62,
            height: 62,
            alignment: Alignment.center,
            decoration: BoxDecoration(
              color: AtlasColors.redFill,
              borderRadius: BorderRadius.circular(16),
            ),
            child: const AtlasIcon(
              AtlasIcons.picture_as_pdf_rounded,
              color: AtlasColors.red,
              size: 31,
            ),
          ),
          const SizedBox(height: 14),
          Text(
            selectedFile == null
                ? 'Upload your excuse letter'
                : selectedFile.name,
            maxLines: 2,
            overflow: TextOverflow.ellipsis,
            textAlign: TextAlign.center,
            style: AtlasText.outfit(
              color: _atlasBlue,
              fontSize: 16,
              fontWeight: FontWeight.w700,
            ),
          ),
          const SizedBox(height: 6),
          Text(
            selectedFile == null
                ? 'PDF only • Maximum file size: 5 MB'
                : '${_fileSizeLabel(_selectedPdfSize)} • Ready to submit',
            textAlign: TextAlign.center,
            style: AtlasText.poppins(color: _muted, fontSize: 10.5),
          ),
          if (_submitting) ...[
            const SizedBox(height: 17),
            ClipRRect(
              borderRadius: BorderRadius.circular(20),
              child: LinearProgressIndicator(
                value: _uploadProgress,
                minHeight: 7,
                color: _atlasBlue,
                backgroundColor: AtlasColors.border,
              ),
            ),
          ],
          const SizedBox(height: 18),
          Row(
            children: [
              Expanded(
                child: OutlinedButton.icon(
                  onPressed: !_submitting && !_alreadySubmitted
                      ? _pickPdf
                      : null,
                  style: OutlinedButton.styleFrom(
                    foregroundColor: _atlasBlue,
                    minimumSize: const Size.fromHeight(46),
                    side: const BorderSide(color: _atlasBlue),
                    shape: RoundedRectangleBorder(
                      borderRadius: BorderRadius.circular(12),
                    ),
                  ),
                  icon: const AtlasIcon(
                    AtlasIcons.folder_open_rounded,
                    size: 18,
                  ),
                  label: Text(
                    selectedFile == null ? 'SELECT PDF' : 'CHANGE PDF',
                    style: AtlasText.outfit(
                      fontSize: 11,
                      fontWeight: FontWeight.w700,
                    ),
                  ),
                ),
              ),
              if (selectedFile != null) ...[
                const SizedBox(width: 10),
                Expanded(
                  child: AtlasActionShell(
                    child: FilledButton.icon(
                      onPressed: _submitting ? null : _previewPdf,
                      style: FilledButton.styleFrom(
                        backgroundColor: _atlasBlue,
                        foregroundColor: Colors.white,
                        minimumSize: const Size.fromHeight(46),
                        shape: RoundedRectangleBorder(
                          borderRadius: BorderRadius.circular(12),
                        ),
                      ),
                      icon: const AtlasIcon(
                        AtlasIcons.visibility_outlined,
                        size: 18,
                      ),
                      label: Text(
                        'PREVIEW',
                        style: AtlasText.outfit(
                          fontSize: 11,
                          fontWeight: FontWeight.w700,
                        ),
                      ),
                    ),
                  ),
                ),
              ],
            ],
          ),
        ],
      ),
    );
  }

  void _openStudentRoute(String route) {
    if (_submitting) {
      _showError('Please wait until the upload is complete.');
      return;
    }
    Navigator.of(context).pushReplacementNamed(route);
  }

  Widget _buildBottomNavigation() {
    return Container(
      height: 66,
      decoration: BoxDecoration(color: Colors.white),
      child: Row(
        children: [
          _bottomNavigationItem(
            icon: AtlasIcons.home_outlined,
            label: 'Home',
            route: '/student-dashboard',
          ),
          _bottomNavigationItem(
            icon: AtlasIcons.event_outlined,
            label: 'Events',
            route: '/student-events',
          ),
          _bottomNavigationItem(
            icon: AtlasIcons.fact_check_outlined,
            label: 'Attendance',
            route: '/student-attendance',
          ),
          _bottomNavigationItem(
            icon: AtlasIcons.person_outline_rounded,
            label: 'Account',
            route: '/student-account',
          ),
        ],
      ),
    );
  }

  Widget _bottomNavigationItem({
    required IconData icon,
    required String label,
    required String route,
  }) {
    return Expanded(
      child: InkWell(
        onTap: _submitting ? null : () => _openStudentRoute(route),
        child: Column(
          mainAxisAlignment: MainAxisAlignment.center,
          children: [
            AtlasIcon(icon, color: AtlasColors.muted, size: 21),
            const SizedBox(height: 3),
            Text(
              label,
              style: AtlasText.poppins(
                color: AtlasColors.muted,
                fontSize: 10.5,
                fontWeight: FontWeight.w500,
              ),
            ),
          ],
        ),
      ),
    );
  }
}

enum _StatusType { success, error, information }

class _StatusMessage extends StatelessWidget {
  const _StatusMessage({required this.type, required this.message});
  final _StatusType type;
  final String message;
  @override
  Widget build(BuildContext context) => AtlasFeedback(
    floating: false,
    icon: type == _StatusType.error
        ? AtlasIcons.error_outline_rounded
        : type == _StatusType.success
        ? AtlasIcons.check_circle_outline_rounded
        : AtlasIcons.info_outline_rounded,
    color: type == _StatusType.error
        ? AtlasColors.red
        : type == _StatusType.success
        ? AtlasColors.green
        : AtlasColors.blue,
    title: type == _StatusType.error
        ? 'Unable to continue'
        : type == _StatusType.success
        ? 'Success'
        : 'Information',
    message: message,
  );
}

class _HeaderHoneycombPainter extends CustomPainter {
  const _HeaderHoneycombPainter();
  @override
  void paint(Canvas canvas, Size size) {
    const radius = 17.0;
    final hexWidth = math.sqrt(3) * radius;
    final verticalSpacing = radius * 1.5;
    final bounds = Offset.zero & size;
    canvas.saveLayer(bounds, Paint());
    final patternPaint = Paint()
      ..color = AtlasColors.lightBlue.withValues(alpha: 0.17)
      ..style = PaintingStyle.stroke
      ..strokeWidth = 1;
    var row = 0;
    for (
      double centerY = -radius;
      centerY < size.height + radius;
      centerY += verticalSpacing
    ) {
      final horizontalOffset = row.isOdd ? hexWidth / 2 : 0.0;
      for (
        double centerX = -hexWidth;
        centerX < size.width + hexWidth;
        centerX += hexWidth
      ) {
        final path = Path();
        for (var side = 0; side < 6; side++) {
          final angle = (math.pi / 180) * ((60 * side) - 30);
          final point = Offset(
            centerX + horizontalOffset + radius * math.cos(angle),
            centerY + radius * math.sin(angle),
          );
          if (side == 0) {
            path.moveTo(point.dx, point.dy);
          } else {
            path.lineTo(point.dx, point.dy);
          }
        }
        path.close();
        canvas.drawPath(path, patternPaint);
      }
      row++;
    }
    final horizontalFadePaint = Paint()
      ..blendMode = BlendMode.dstIn
      ..shader = const LinearGradient(
        begin: Alignment.centerLeft,
        end: Alignment.centerRight,
        colors: [
          Color(0x00FFFFFF),
          Color(0x3DFFFFFF),
          Color(0x99FFFFFF),
          Color(0xE6FFFFFF),
          Colors.white,
        ],
        stops: [0.0, 0.18, 0.42, 0.68, 1.0],
      ).createShader(bounds);
    canvas.drawRect(bounds, horizontalFadePaint);
    final verticalFadePaint = Paint()
      ..blendMode = BlendMode.dstIn
      ..shader = const LinearGradient(
        begin: Alignment.topCenter,
        end: Alignment.bottomCenter,
        colors: [
          Colors.white,
          Colors.white,
          Color(0xCCFFFFFF),
          Color(0x66FFFFFF),
          Color(0x00FFFFFF),
        ],
        stops: [0, 0.30, 0.55, 0.77, 1],
      ).createShader(bounds);
    canvas.drawRect(bounds, verticalFadePaint);
    canvas.restore();
  }

  @override
  bool shouldRepaint(covariant _HeaderHoneycombPainter oldDelegate) {
    return false;
  }
}

class _PageException implements Exception {
  const _PageException(this.message);
  final String message;
}
