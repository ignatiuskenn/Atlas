import 'dart:async';

import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:firebase_auth/firebase_auth.dart';
import 'package:flutter/material.dart';

import '../services/atlas_face_change_service.dart';
import '../services/atlas_operation.dart';
import '../theme/atlas_design.dart';
import '../../features/dashboard/presentation/widgets/admin_page_shell.dart';
import '../../features/dashboard/presentation/widgets/student_page_shell.dart';
import '../../features/dashboard/presentation/pages/student/student_ui.dart';
import '../../features/face_recognition/domain/entities/face_enrollment.dart';
import '../../features/face_recognition/presentation/pages/face_enrollment_page.dart';

String _faceDate(Object? value) {
  if (value is! Timestamp) {
    return 'Not recorded';
  }
  final d = value.toDate().toUtc().add(const Duration(hours: 8));
  String two(int v) => v.toString().padLeft(2, '0');
  return '${d.year}-${two(d.month)}-${two(d.day)} ${two(d.hour)}:${two(d.minute)} PHT';
}

String _faceLabel(String status) =>
    status.isEmpty ? 'NONE' : status.toUpperCase();
Color _faceColor(String status) => switch (status) {
  'approved' || 'completed' => AtlasColors.green,
  'rejected' || 'expired' => AtlasColors.red,
  'pending' => AtlasColors.amber,
  _ => AtlasColors.muted,
};
BoxDecoration _faceCard() => BoxDecoration(
  color: Colors.white,
  borderRadius: BorderRadius.circular(20),
  boxShadow: [AtlasShadows.accent(AtlasColors.primary), AtlasShadows.surface],
);

Future<void> _faceMessage(
  BuildContext context,
  String title,
  String message, {
  bool success = false,
}) => showDialog<void>(
  context: context,
  barrierDismissible: false,
  builder: (c) => AtlasFeedback(
    icon: success
        ? AtlasIcons.check_circle_outline_rounded
        : AtlasIcons.error_outline_rounded,
    color: success ? AtlasColors.green : AtlasColors.red,
    title: title,
    message: message,
    primaryLabel: 'OK',
    onPrimary: () => Navigator.pop(c),
    onClose: () => Navigator.pop(c),
  ),
);

Future<bool> _faceConfirm(
  BuildContext context, {
  required String title,
  required String message,
  required String label,
  Color color = AtlasColors.primary,
}) async =>
    await showDialog<bool>(
      context: context,
      barrierDismissible: false,
      builder: (c) => AtlasFeedback(
        icon: AtlasIcons.help_outline_rounded,
        color: color,
        title: title,
        message: message,
        primaryLabel: label,
        secondaryLabel: 'CANCEL',
        primaryColor: color,
        onPrimary: () => Navigator.pop(c, true),
        onSecondary: () => Navigator.pop(c, false),
        onClose: () => Navigator.pop(c, false),
      ),
    ) ==
    true;

ButtonStyle _faceButton(Color color) => FilledButton.styleFrom(
  backgroundColor: color,
  foregroundColor: Colors.white,
  disabledBackgroundColor: AtlasColors.disabled,
  disabledForegroundColor: AtlasColors.muted,
  minimumSize: const Size(0, 46),
  textStyle: AtlasText.outfit(fontSize: 11, fontWeight: FontWeight.w700),
  shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(12)),
);

class StudentFaceRegistrationPage extends StatefulWidget {
  const StudentFaceRegistrationPage({this.startImmediately = false, super.key});
  final bool startImmediately;
  @override
  State<StudentFaceRegistrationPage> createState() =>
      _StudentFaceRegistrationPageState();
}

class _StudentFaceRegistrationPageState
    extends State<StudentFaceRegistrationPage> {
  final _service = AtlasFaceChangeService();
  late Future<bool> _available;
  late final String _uid;
  FaceEnrollment? _capture;
  AtlasAttempt? _attempt;
  bool _busy = false;
  bool _saved = false;
  bool _cachePending = false;
  String _progress = '';
  @override
  void initState() {
    super.initState();
    _uid = FirebaseAuth.instance.currentUser?.uid ?? '';
    _available = _service.canEnrollFirst();
    if (widget.startImmediately) {
      WidgetsBinding.instance.addPostFrameCallback(
        (_) => unawaited(_openCaptureDirectly()),
      );
    }
  }

  Future<void> _openCaptureDirectly() async {
    try {
      if (await _available && mounted) {
        await _save(skipConfirmation: true);
      }
    } catch (_) {
      // The page shows the same eligibility error and its retry action.
    }
  }

  Future<void> _save({bool skipConfirmation = false}) async {
    if (_busy || _saved && !_cachePending) {
      return;
    }
    if (_capture == null && !_cachePending) {
      if (!skipConfirmation) {
        final yes = await _faceConfirm(
          context,
          title: 'Register your face?',
          message: 'Register your face for attendance. No approval is needed.',
          label: 'CONTINUE',
        );
        if (!mounted || !yes) {
          return;
        }
      }
      final captured = await Navigator.of(context).push<FaceEnrollment>(
        MaterialPageRoute(builder: (_) => const FaceEnrollmentPage()),
      );
      if (!mounted || FirebaseAuth.instance.currentUser?.uid != _uid) {
        return;
      }
      if (captured == null) {
        if (skipConfirmation) {
          Navigator.of(context).pop();
        }
        return;
      }
      _capture = captured;
    }
    await AtlasOperation.run(() async {
      if (!mounted || _busy || FirebaseAuth.instance.currentUser?.uid != _uid) {
        return;
      }
      _attempt = AtlasOperation.current;
      setState(() {
        _busy = true;
        _progress = _cachePending
            ? 'Saving your facial profile on this phone…'
            : 'Checking and saving your face…';
      });
      AtlasOperation.describe('Registering your face', _progress);
      try {
        bool cached;
        if (_cachePending) {
          await _service.refreshCache();
          cached = true;
        } else {
          cached = await _service.enrollFirst(_capture!);
        }
        if (!mounted) {
          return;
        }
        setState(() {
          _saved = true;
          _cachePending = !cached;
        });
        await _faceMessage(
          context,
          cached ? 'Face registered' : 'Face saved',
          cached ? 'Your face is ready for attendance on this phone.' : 'Your face was saved. Tap Refresh face cache before using attendance.',
          success: true,
        );
        if (cached && mounted) {
          Navigator.of(context).pop();
        }
      } on AtlasCancelled {
        // A request already sent may still commit. Retry uses the same capture.
      } catch (error) {
        if (mounted) {
          await _faceMessage(
            context,
            'Unable to register face',
            AtlasFaceChangeService.message(error),
          );
        }
      } finally {
        _attempt = null;
        if (mounted) {
          setState(() => _busy = false);
        }
      }
    });
  }

  @override
  Widget build(BuildContext context) => PopScope(
    canPop: !_busy,
    child: Scaffold(
      backgroundColor: AtlasColors.background,
      appBar: AppBar(
        backgroundColor: AtlasColors.primary,
        foregroundColor: Colors.white,
        title: Text(
          'ATLAS',
          style: AtlasText.outfit(
            color: Colors.white,
            fontWeight: FontWeight.w800,
          ),
        ),
        leading: BackButton(
          onPressed: _busy ? null : () => Navigator.pop(context),
        ),
      ),
      body: SafeArea(
        child: Stack(
          children: [
            FutureBuilder<bool>(
              future: _available,
              builder: (context, snapshot) => ListView(
                padding: const EdgeInsets.all(18),
                children: [
                  Container(
                    padding: const EdgeInsets.all(18),
                    decoration: _faceCard(),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.stretch,
                      children: [
                        Text(
                          'REGISTER A FACE NOW',
                          style: AtlasText.outfit(
                            color: AtlasColors.primary,
                            fontSize: 19,
                            fontWeight: FontWeight.w700,
                          ),
                        ),
                        const SizedBox(height: 8),
                        Text(
                          'Register your face for attendance. No approval is needed.',
                          style: AtlasText.poppins(
                            color: AtlasColors.muted,
                            fontSize: 12,
                          ),
                        ),
                        const SizedBox(height: 14),
                        const Divider(color: AtlasColors.border),
                        const SizedBox(height: 14),
                        if (snapshot.hasError) ...[
                          Text(
                            AtlasFaceChangeService.message(snapshot.error!),
                            style: AtlasText.poppins(
                              color: AtlasColors.red,
                              fontSize: 12,
                            ),
                          ),
                          const SizedBox(height: 12),
                          FilledButton(
                            style: _faceButton(AtlasColors.primary),
                            onPressed: _busy
                                ? null
                                : () => setState(() {
                                    _available = _service.canEnrollFirst();
                                  }),
                            child: const Text('TRY AGAIN'),
                          ),
                        ] else if (!snapshot.hasData)
                          const LinearProgressIndicator(
                            color: AtlasColors.primary,
                          )
                        else if (snapshot.data == false && !_saved) ...[
                          Text(
                            'A face is already registered. Request approval to change it.',
                            style: AtlasText.poppins(
                              color: AtlasColors.muted,
                              fontSize: 12,
                            ),
                          ),
                          const SizedBox(height: 12),
                          FilledButton(
                            style: _faceButton(AtlasColors.primary),
                            onPressed: _busy
                                ? null
                                : () => Navigator.of(context)
                                      .pushReplacement<void, void>(
                                        MaterialPageRoute(
                                          builder: (_) =>
                                              const StudentFaceChangePage(),
                                        ),
                                      ),
                            child: const Text('CHANGE FACIAL DATA'),
                          ),
                        ] else
                          FilledButton(
                            style: _faceButton(AtlasColors.primary),
                            onPressed: _busy ? null : _save,
                            child: Text(
                              _cachePending
                                  ? 'REFRESH FACE CACHE'
                                  : _capture == null
                                  ? 'REGISTER FACE NOW'
                                  : 'RETRY SAVING CAPTURE',
                            ),
                          ),
                      ],
                    ),
                  ),
                ],
              ),
            ),
            if (_busy)
              Positioned.fill(
                child: ColoredBox(
                  color: Colors.black.withValues(alpha: .30),
                  child: Center(
                    child: AtlasFeedback(
                      icon: AtlasIcons.hourglass_top_rounded,
                      color: AtlasColors.primary,
                      title: 'Please wait',
                      message: _progress,
                      showProgress: true,
                      onCancel: () => _attempt?.cancel(),
                    ),
                  ),
                ),
              ),
          ],
        ),
      ),
    ),
  );
}

class StudentFaceChangePage extends StatefulWidget {
  const StudentFaceChangePage({super.key});
  @override
  State<StudentFaceChangePage> createState() => _StudentFaceChangePageState();
}

class _StudentFaceChangePageState extends State<StudentFaceChangePage> {
  final _service = AtlasFaceChangeService();
  final _reason = TextEditingController();
  late final String _uid;
  late Stream<DocumentSnapshot<Map<String, dynamic>>> _requests;
  bool _historyLoading = false;
  int _historyGeneration = 0;
  Stream<QuerySnapshot<Map<String, dynamic>>>? _historyStream;
  Object? _historyError;
  int _historyLimit = 20;
  Timer? _clock;
  bool _busy = false;
  AtlasAttempt? _attempt;
  String _progress = '';
  FaceEnrollment? _capture;
  String? _captureRequest;
  bool _cachePending = false;
  @override
  void initState() {
    super.initState();
    _uid = FirebaseAuth.instance.currentUser?.uid ?? '';
    _requests = _uid.isEmpty
        ? const Stream.empty()
        : _service.request(_uid).snapshots(includeMetadataChanges: true);
    unawaited(_loadHistory());
    _clock = Timer.periodic(const Duration(seconds: 15), (_) {
      if (mounted) {
        setState(() {});
      }
    });
  }

  @override
  void dispose() {
    _clock?.cancel();
    _reason.dispose();
    super.dispose();
  }

  Future<void> _run(String text, Future<void> Function() work) async {
    return AtlasOperation.run(() async {
      if (!mounted || _busy || FirebaseAuth.instance.currentUser?.uid != _uid) {
        return;
      }
      AtlasOperation.describe('Please wait', text);
      _attempt = AtlasOperation.current;
      setState(() {
        _busy = true;
        _progress = text;
      });
      try {
        // Keep the attempt busy until sent work settles; cancellation cannot
        // retract an already committed Firestore write.
        await work();
      } on AtlasCancelled {
        // A request already sent may finish; its live status remains authoritative.
      } catch (error) {
        if (mounted) {
          await _faceMessage(
            context,
            'Unable to continue',
            AtlasFaceChangeService.message(error),
          );
        }
      } finally {
        _attempt = null;
        if (mounted) {
          setState(() => _busy = false);
        }
      }
    });
  }

  Future<void> _save(Map<String, dynamic> data) async {
    if (_busy) {
      return;
    }
    final confirmed = await _faceConfirm(
      context,
      title: 'Update facial data?',
      message: 'Scan your face to replace your current facial data. This approval is used after a successful update.',
      label: 'CONTINUE',
    );
    if (!mounted || !confirmed) {
      return;
    }
    final id = data['requestId'].toString();
    if (_captureRequest != id) {
      _capture = null;
      _captureRequest = id;
    }
    if (_capture == null) {
      final face = await Navigator.of(context).push<FaceEnrollment>(
        MaterialPageRoute(builder: (_) => const FaceEnrollmentPage()),
      );
      if (!mounted || face == null) {
        return;
      }
      _capture = face;
    }
    if (!mounted) {
      return;
    }
    await _run(
      'Checking for an existing face, then saving your approved update…',
      () async {
        final cached = await _service.replace(id, _capture!);
        _capture = null;
        _cachePending = !cached;
        if (mounted) {
          await _faceMessage(
            context,
            cached ? 'Facial data updated' : 'Facial data saved',
            cached
                ? 'Your new face is ready on this phone. Other signed-in phones will update their saved facial data when they reconnect to the internet.'
                : 'Your new face was saved. Refresh the face cache before using attendance on this phone.',
            success: true,
          );
        }
      },
    );
  }

  Future<void> _loadHistory({bool more = false}) async {
    if (!mounted || _uid.isEmpty || _historyLoading) {
      return;
    }
    setState(() {
      _historyLoading = true;
      _historyError = null;
      _historyStream = null;
      _historyGeneration++;
    });
    try {
      // Resolve the current server mapping on every retry, rather than reusing
      // a query that may point at an outdated cached student record.
      final query = await _service.history();
      if (!mounted || FirebaseAuth.instance.currentUser?.uid != _uid) {
        return;
      }
      setState(() {
        if (more) {
          _historyLimit += 20;
        }
        _historyStream = query
            .limit(_historyLimit)
            .snapshots(includeMetadataChanges: true)
            .handleError((Object error, StackTrace stackTrace) {
              debugPrint('ATLAS FACE HISTORY: stream failed: $error');
              debugPrintStack(stackTrace: stackTrace);
              Error.throwWithStackTrace(error, stackTrace);
            });
      });
    } catch (error, stackTrace) {
      debugPrint('ATLAS FACE HISTORY: loading failed: $error');
      debugPrintStack(stackTrace: stackTrace);
      if (mounted) {
        setState(() => _historyError = error);
      }
    } finally {
      if (mounted) {
        setState(() => _historyLoading = false);
      }
    }
  }

  String _historyMessage(Object error) {
    if (error is FirebaseException) {
      return switch (error.code) {
        'permission-denied' =>
          'Request history access was denied. Please contact an administrator.',
        'unauthenticated' => 'Sign in again to view your requests.',
        'unavailable' ||
        'deadline-exceeded' => 'Could not reach the server. Please try again.',
        'failed-precondition' =>
          'Request history needs an administrator update.',
        _ => 'Could not load previous requests. Please try again.',
      };
    }
    return AtlasFaceChangeService.message(error);
  }

  Future<void> _submitRequest() async {
    if (_busy) {
      return;
    }
    final reason = _reason.text.trim();
    if (reason.length < 5 || reason.length > 500) {
      await _faceMessage(
        context,
        'Check your reason',
        'Enter a reason between 5 and 500 characters.',
      );
      return;
    }
    final confirmed = await _faceConfirm(
      context,
      title: 'Submit facial-data request?',
      message: 'An administrator must approve your request before you can update your face.',
      label: 'SUBMIT REQUEST',
    );
    if (!mounted || !confirmed) {
      return;
    }
    await _run('Sending your request…', () async {
      await _service.submit(reason);
      if (!mounted) {
        return;
      }
      _reason.clear();
      _capture = null;
      await _faceMessage(
        context,
        'Request submitted',
        'An administrator will review your request.',
        success: true,
      );
    });
  }

  Future<void> _cancelRequest(Map<String, dynamic> data) async {
    final confirmed = await _faceConfirm(
      context,
      title: 'Cancel request?',
      message: 'Your current facial data will remain active.',
      label: 'CANCEL REQUEST',
      color: AtlasColors.red,
    );
    if (!mounted || !confirmed) {
      return;
    }
    await _run('Cancelling your request…', () async {
      await _service.cancel(data['requestId'].toString());
      if (!mounted) {
        return;
      }
      await _faceMessage(
        context,
        'Request cancelled',
        'Your current facial data remains active.',
        success: true,
      );
    });
  }

  Future<void> _refreshFaceCache() async {
    await _run('Refreshing your face cache…', () async {
      await _service.refreshCache();
      if (!mounted) {
        return;
      }
      _cachePending = false;
      await _faceMessage(
        context,
        'Facial data updated',
        'Your new face is ready on this phone. Other signed-in phones will update their saved facial data when they reconnect to the internet.',
        success: true,
      );
    });
  }

  @override
  Widget build(BuildContext context) => PopScope(
    canPop: !_busy,
    child: StudentPageShell(
      title: 'CHANGE FACIAL DATA',
      navigationEnabled: !_busy,
      child: Stack(
        children: [
          StreamBuilder<DocumentSnapshot<Map<String, dynamic>>>(
            stream: _requests,
            builder: (context, snapshot) {
              final data = snapshot.data?.data();
              final status = data == null
                  ? 'none'
                  : AtlasFaceChangeService.status(data);
              final canRequest =
                  snapshot.hasData &&
                  !snapshot.hasError &&
                  const {
                    'none',
                    'rejected',
                    'expired',
                    'completed',
                    'cancelled',
                  }.contains(status);
              return ListView(
                padding: const EdgeInsets.fromLTRB(14, 14, 14, 28),
                children: [
                  _requestForm(canRequest, status, snapshot.hasError),
                  const SizedBox(height: 16),
                  _requestHistory(data),
                ],
              );
            },
          ),
          if (_busy)
            Positioned.fill(
              child: ColoredBox(
                color: Colors.black.withValues(alpha: .32),
                child: Center(
                  child: AtlasFeedback(
                    icon: AtlasIcons.hourglass_top_rounded,
                    color: AtlasColors.primary,
                    title: 'Please wait',
                    message: _progress,
                    showProgress: true,
                    onCancel: () {
                      _attempt?.cancel();
                      if (mounted) {
                        setState(
                          () => _progress = 'Stopping remaining steps. A request already sent may finish.',
                        );
                      }
                    },
                  ),
                ),
              ),
            ),
        ],
      ),
    ),
  );

  Widget _sectionTitle(String title, String description) => Column(
    crossAxisAlignment: CrossAxisAlignment.start,
    children: [
      Text(
        title,
        style: AtlasText.outfit(
          color: AtlasColors.primary,
          fontSize: 18,
          fontWeight: FontWeight.w700,
        ),
      ),
      const SizedBox(height: 5),
      Text(
        description,
        style: AtlasText.poppins(color: AtlasColors.muted, fontSize: 11.5),
      ),
      const SizedBox(height: 16),
      const Divider(height: 1, thickness: .7, color: AtlasColors.border),
      const SizedBox(height: 16),
    ],
  );

  Widget _requestForm(bool canRequest, String status, bool error) => Container(
    padding: const EdgeInsets.all(18),
    decoration: _faceCard(),
    child: Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        _sectionTitle(
          'SUBMIT REQUEST',
          'Ask an administrator to approve your facial-data update. Your current face stays active until the update is saved.',
        ),
        if (error) ...[
          Text(
            'Could not load your request. Please try again.',
            style: AtlasText.poppins(color: AtlasColors.red, fontSize: 12),
          ),
          TextButton(
            onPressed: _busy
                ? null
                : () {
                    setState(() {
                      _requests = _service
                          .request(_uid)
                          .snapshots(includeMetadataChanges: true);
                    });
                    unawaited(_loadHistory());
                  },
            child: const Text('TRY AGAIN'),
          ),
          const SizedBox(height: 10),
        ],
        Text(
          'REASON',
          style: AtlasText.outfit(
            color: AtlasColors.primary,
            fontSize: 11.5,
            fontWeight: FontWeight.w700,
          ),
        ),
        const SizedBox(height: 8),
        AtlasFieldShell(
          child: TextField(
            controller: _reason,
            enabled: !_busy && canRequest,
            maxLength: 500,
            minLines: 3,
            maxLines: 5,
            style: AtlasText.poppins(color: AtlasColors.text, fontSize: 12),
            decoration: const InputDecoration(
              hintText: 'Why do you need to change your facial data?',
              prefixIcon: AtlasIcon(
                AtlasIcons.description_outlined,
                color: AtlasColors.primary,
                size: 21,
              ),
            ),
          ),
        ),
        const SizedBox(height: 12),
        AtlasActionShell(
          child: FilledButton.icon(
            style: _faceButton(AtlasColors.primary),
            onPressed: _busy || !canRequest ? null : _submitRequest,
            icon: const AtlasIcon(AtlasIcons.description_outlined, size: 18),
            label: const Text('SUBMIT REQUEST'),
          ),
        ),
        if (status == 'pending' || status == 'approved') ...[
          const SizedBox(height: 10),
          Text(
            status == 'pending' ? 'Your request is waiting for review.' : 'Your approval is ready. Open the request below to update your face.',
            style: AtlasText.poppins(color: AtlasColors.muted, fontSize: 11.5),
          ),
        ],
        if (_cachePending) ...[
          const SizedBox(height: 10),
          OutlinedButton(
            onPressed: _busy ? null : _refreshFaceCache,
            child: const Text('REFRESH FACE CACHE'),
          ),
        ],
      ],
    ),
  );

  Widget _requestHistory(Map<String, dynamic>? current) => Container(
    padding: const EdgeInsets.all(18),
    decoration: _faceCard(),
    child: Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        _sectionTitle(
          'PREVIOUS REQUESTS',
          'Review your requests and their latest status.',
        ),
        StreamBuilder<QuerySnapshot<Map<String, dynamic>>>(
          key: ValueKey(_historyGeneration),
          stream: _historyStream,
          builder: (context, snapshot) {
            final error = snapshot.error ?? _historyError;
            final byId = <String, Map<String, dynamic>>{
              for (final row
                  in snapshot.data?.docs ??
                      <QueryDocumentSnapshot<Map<String, dynamic>>>[])
                row.id: row.data(),
            };
            if (current != null && current['requestId'] is String) {
              byId[current['requestId'] as String] = current;
            }
            final rows = byId.values.toList()
              ..sort((a, b) {
                int stamp(Map<String, dynamic> data) =>
                    data['createdAt'] is Timestamp
                    ? (data['createdAt'] as Timestamp).millisecondsSinceEpoch
                    : 0;
                final result = stamp(b).compareTo(stamp(a));
                return result != 0
                    ? result
                    : '${b['requestId']}'.compareTo('${a['requestId']}');
              });
            return Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                if (error != null) ...[
                  Text(
                    _historyMessage(error),
                    style: AtlasText.poppins(
                      color: AtlasColors.red,
                      fontSize: 12,
                    ),
                  ),
                  TextButton(
                    onPressed: _busy || _historyLoading
                        ? null
                        : () => unawaited(_loadHistory()),
                    child: const Text('TRY AGAIN'),
                  ),
                ] else if (!snapshot.hasData) ...[
                  const LinearProgressIndicator(color: AtlasColors.primary),
                  const SizedBox(height: 12),
                ] else if (rows.isEmpty) ...[
                  const SizedBox(height: 12),
                  const Center(
                    child: AtlasIcon(
                      AtlasIcons.description_outlined,
                      color: AtlasColors.primary,
                      size: 38,
                    ),
                  ),
                  const SizedBox(height: 12),
                  Text(
                    'No requests yet',
                    textAlign: TextAlign.center,
                    style: AtlasText.outfit(
                      color: AtlasColors.primary,
                      fontSize: 16,
                      fontWeight: FontWeight.w700,
                    ),
                  ),
                  const SizedBox(height: 5),
                  Text(
                    'Your facial-data requests will appear here.',
                    textAlign: TextAlign.center,
                    style: AtlasText.poppins(
                      color: AtlasColors.muted,
                      fontSize: 11.5,
                    ),
                  ),
                  const SizedBox(height: 12),
                ],
                for (final row in rows)
                  _requestCard(row, row['requestId'] == current?['requestId']),
                if (snapshot.hasData &&
                    snapshot.data!.docs.length >= _historyLimit)
                  TextButton.icon(
                    onPressed: _busy
                        ? null
                        : () => unawaited(_loadHistory(more: true)),
                    icon: const AtlasIcon(
                      AtlasIcons.expand_more_rounded,
                      size: 20,
                    ),
                    label: const Text('LOAD MORE'),
                  ),
              ],
            );
          },
        ),
      ],
    ),
  );

  Widget _requestCard(Map<String, dynamic> data, bool current) {
    final status = AtlasFaceChangeService.status(data);
    final color = _faceColor(status);
    final actions = current && (status == 'pending' || status == 'approved');
    return Padding(
      padding: const EdgeInsets.only(bottom: 12),
      child: Container(
        padding: const EdgeInsets.all(14),
        decoration: BoxDecoration(
          color: Colors.white,
          borderRadius: BorderRadius.circular(16),
          boxShadow: [AtlasShadows.accent(color)],
        ),
        child: StudentExpandableCard(
          key: ValueKey(data['requestId']),
          header: Row(
            children: [
              Container(
                width: 38,
                height: 38,
                alignment: Alignment.center,
                decoration: BoxDecoration(
                  color: AtlasColors.fill(color),
                  borderRadius: BorderRadius.circular(12),
                ),
                child: AtlasIcon(
                  AtlasIcons.person_outline_rounded,
                  color: color,
                  size: 21,
                ),
              ),
              const SizedBox(width: 10),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      'Facial-data request',
                      style: AtlasText.outfit(
                        color: AtlasColors.primary,
                        fontSize: 14,
                        fontWeight: FontWeight.w700,
                      ),
                    ),
                    const SizedBox(height: 3),
                    Text(
                      _faceDate(data['createdAt']),
                      style: AtlasText.poppins(
                        color: AtlasColors.muted,
                        fontSize: 10,
                      ),
                    ),
                  ],
                ),
              ),
              const SizedBox(width: 6),
              _FaceStatus(status),
            ],
          ),
          detailsBuilder: (_) => Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              const SizedBox(height: 12),
              const Divider(
                height: 1,
                thickness: .7,
                color: AtlasColors.border,
              ),
              const SizedBox(height: 10),
              _FaceDetail('Reason', data['reason']?.toString() ?? ''),
              _FaceDetail('Submitted', _faceDate(data['createdAt'])),
              if (data['performedByName'] is String)
                _FaceDetail('Reviewed by', data['performedByName'] as String),
              if (data['approvedAt'] is Timestamp) ...[
                _FaceDetail('Approved', _faceDate(data['approvedAt'])),
                _FaceDetail(
                  'Valid until',
                  _faceDate(
                    Timestamp.fromDate(
                      (data['approvedAt'] as Timestamp).toDate().add(
                        AtlasFaceChangeService.validity,
                      ),
                    ),
                  ),
                ),
              ],
              if (status == 'rejected')
                _FaceDetail(
                  'Rejection reason',
                  data['rejectionReason']?.toString() ?? '',
                ),
              if (status == 'completed')
                _FaceDetail('Updated', _faceDate(data['completedAt'])),
              if (status == 'cancelled')
                _FaceDetail('Cancelled', _faceDate(data['cancelledAt'])),
              if (status == 'expired')
                Text(
                  'This approval expired. Submit a new request.',
                  style: AtlasText.poppins(
                    color: AtlasColors.red,
                    fontSize: 11.5,
                  ),
                ),
              if (actions) ...[
                const SizedBox(height: 12),
                const Divider(
                  height: 1,
                  thickness: .7,
                  color: AtlasColors.border,
                ),
                const SizedBox(height: 12),
                if (status == 'pending')
                  OutlinedButton(
                    onPressed: _busy ? null : () => _cancelRequest(data),
                    child: const Text('CANCEL REQUEST'),
                  ),
                if (status == 'approved')
                  FilledButton(
                    style: _faceButton(AtlasColors.primary),
                    onPressed: _busy ? null : () => _save(data),
                    child: Text(
                      _capture != null && _captureRequest == data['requestId']
                          ? 'RETRY SAVING CAPTURE'
                          : 'UPDATE FACIAL DATA',
                    ),
                  ),
                if (status == 'approved' && _capture != null)
                  TextButton(
                    onPressed: _busy
                        ? null
                        : () {
                            setState(() => _capture = null);
                            unawaited(_save(data));
                          },
                    child: const Text('SCAN AGAIN'),
                  ),
              ],
            ],
          ),
        ),
      ),
    );
  }
}

class AdminFaceChangeRequestsPage extends StatefulWidget {
  const AdminFaceChangeRequestsPage({super.key});
  @override
  State<AdminFaceChangeRequestsPage> createState() =>
      _AdminFaceChangeRequestsPageState();
}

class _AdminFaceChangeRequestsPageState
    extends State<AdminFaceChangeRequestsPage>
    with SingleTickerProviderStateMixin {
  static const _tabs = [
    'all',
    'pending',
    'approved',
    'rejected',
    'expired',
    'completed',
  ];
  final _service = AtlasFaceChangeService();
  final _search = TextEditingController();
  late final TabController _tab;
  late final Stream<QuerySnapshot<Map<String, dynamic>>> _requests;
  Timer? _clock;
  int _page = 0;
  bool _busy = false;
  AtlasAttempt? _attempt;
  @override
  void initState() {
    super.initState();
    _tab = TabController(length: _tabs.length, initialIndex: 1, vsync: this);
    _tab.addListener(_changed);
    _requests = FirebaseFirestore.instance
        .collection('face_change_requests')
        .orderBy('createdAt', descending: true)
        .snapshots();
    _clock = Timer.periodic(const Duration(seconds: 15), (_) {
      if (mounted) {
        setState(() {});
      }
    });
  }

  void _changed() {
    if (mounted) {
      setState(() => _page = 0);
    }
  }

  @override
  void dispose() {
    _clock?.cancel();
    _tab.removeListener(_changed);
    _tab.dispose();
    _search.dispose();
    super.dispose();
  }

  Future<void> _review(
    DocumentSnapshot<Map<String, dynamic>> doc,
    bool approve,
  ) async {
    return AtlasOperation.run(() async {
      final d = doc.data()!;
      final reason = TextEditingController();
      final accepted = await showDialog<bool>(
        context: context,
        barrierDismissible: false,
        builder: (c) => StatefulBuilder(
          builder: (c, update) => AtlasFeedback(
            icon: approve
                ? AtlasIcons.check_circle_outline_rounded
                : AtlasIcons.error_outline_rounded,
            color: approve ? AtlasColors.green : AtlasColors.red,
            title: approve ? 'Approve facial update?' : 'Reject request?',
            message: approve
                ? 'The student has 24 hours to complete one update. Every later update requires a new approval.'
                : 'Enter a reason so the student knows why this request was rejected.',
            onClose: () => Navigator.pop(c, false),
            actions: [
              SizedBox(
                width: double.infinity,
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    if (!approve) ...[
                      TextField(
                        controller: reason,
                        onChanged: (_) => update(() {}),
                        maxLength: 500,
                        minLines: 2,
                        maxLines: 4,
                        style: AtlasText.poppins(
                          color: AtlasColors.text,
                          fontSize: 12,
                        ),
                        decoration: InputDecoration(
                          labelText: 'Rejection reason',
                          filled: true,
                          fillColor: Colors.white,
                          enabledBorder: OutlineInputBorder(
                            borderRadius: BorderRadius.circular(12),
                            borderSide: const BorderSide(
                              color: AtlasColors.lightBlue,
                            ),
                          ),
                          focusedBorder: OutlineInputBorder(
                            borderRadius: BorderRadius.circular(12),
                            borderSide: const BorderSide(
                              color: AtlasColors.lightBlue,
                              width: 1.6,
                            ),
                          ),
                        ),
                      ),
                      const SizedBox(height: 12),
                    ],
                    FilledButton(
                      style: _faceButton(
                        approve ? AtlasColors.green : AtlasColors.red,
                      ),
                      onPressed: approve || reason.text.trim().isNotEmpty
                          ? () => Navigator.pop(c, true)
                          : null,
                      child: Text(approve ? 'APPROVE' : 'REJECT'),
                    ),
                    TextButton(
                      onPressed: () => Navigator.pop(c, false),
                      child: const Text('CANCEL'),
                    ),
                  ],
                ),
              ),
            ],
          ),
        ),
      );
      final explanation = reason.text;
      // The dialog route may still be animating; dispose after its transition.
      Future<void>.delayed(const Duration(milliseconds: 400), reason.dispose);
      if (accepted != true || !mounted) {
        return;
      }
      AtlasOperation.describe(
        'Saving decision',
        approve
            ? 'Approving the facial-data request…'
            : 'Saving your rejection reason…',
      );
      _attempt = AtlasOperation.current;
      setState(() => _busy = true);
      try {
        await _service.review(
          doc.id,
          d['requestId'].toString(),
          approve,
          explanation,
        );
        if (mounted) {
          await _faceMessage(
            context,
            approve ? 'Request approved' : 'Request rejected',
            approve
                ? 'The student can update facial data within 24 hours.'
                : 'The student can view your reason and submit a new request.',
            success: true,
          );
        }
      } on AtlasCancelled {
        // The request listener shows any decision already committed.
      } catch (error) {
        if (mounted) {
          await _faceMessage(
            context,
            'Unable to review request',
            AtlasFaceChangeService.message(error),
          );
        }
      } finally {
        _attempt = null;
        if (mounted) {
          setState(() => _busy = false);
        }
      }
    });
  }

  @override
  Widget build(BuildContext context) => AdminPageShell(
    title: 'FACIAL DATA REQUESTS',
    currentPage: null,
    showBackButton: true,
    navigationEnabled: !_busy,
    child: PopScope(
      canPop: !_busy,
      child: Stack(
        fit: StackFit.expand,
        children: [
          ListView(
            physics: const AlwaysScrollableScrollPhysics(
              parent: ClampingScrollPhysics(),
            ),
            padding: const EdgeInsets.fromLTRB(14, 16, 14, 34),
            children: [
              Container(
                decoration: BoxDecoration(
                  color: Colors.white,
                  borderRadius: BorderRadius.circular(20),
                  boxShadow: [AtlasShadows.surface],
                ),
                padding: const EdgeInsets.only(bottom: 18),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    Padding(
                      padding: const EdgeInsets.fromLTRB(17, 18, 17, 16),
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Text(
                            'FACIAL DATA REQUESTS',
                            style: AtlasText.outfit(
                              color: AtlasColors.primary,
                              fontSize: 18,
                              fontWeight: FontWeight.w800,
                              letterSpacing: .6,
                            ),
                          ),
                          const SizedBox(height: 4),
                          Text(
                            'Review facial-data changes and track completed or expired approvals.',
                            style: AtlasText.poppins(
                              color: AtlasColors.muted,
                              fontSize: 11.5,
                              height: 1.45,
                            ),
                          ),
                        ],
                      ),
                    ),
                    const Padding(
                      padding: EdgeInsets.symmetric(horizontal: 17),
                      child: Divider(height: 1, color: AtlasColors.border),
                    ),
                    Padding(
                      padding: const EdgeInsets.fromLTRB(14, 15, 14, 0),
                      child: Container(
                        decoration: BoxDecoration(
                          borderRadius: BorderRadius.circular(12),
                          boxShadow: [AtlasShadows.focus],
                        ),
                        child: TextField(
                          controller: _search,
                          onChanged: (_) => setState(() => _page = 0),
                          style: AtlasText.poppins(
                            color: AtlasColors.text,
                            fontSize: 12.5,
                          ),
                          decoration: InputDecoration(
                            hintText: 'Search Student ID or name',
                            filled: true,
                            fillColor: Colors.white,
                            prefixIcon: const AtlasIcon(
                              AtlasIcons.search_rounded,
                              color: AtlasColors.blue,
                              size: 21,
                            ),
                            suffixIcon: _search.text.isEmpty
                                ? null
                                : IconButton(
                                    tooltip: 'Clear search',
                                    onPressed: () {
                                      _search.clear();
                                      setState(() => _page = 0);
                                    },
                                    icon: const AtlasIcon(
                                      AtlasIcons.close_rounded,
                                      color: AtlasColors.muted,
                                    ),
                                  ),
                            enabledBorder: OutlineInputBorder(
                              borderRadius: BorderRadius.circular(12),
                              borderSide: const BorderSide(
                                color: AtlasColors.lightBlue,
                              ),
                            ),
                            focusedBorder: OutlineInputBorder(
                              borderRadius: BorderRadius.circular(12),
                              borderSide: const BorderSide(
                                color: AtlasColors.lightBlue,
                                width: 1.6,
                              ),
                            ),
                          ),
                        ),
                      ),
                    ),
                    Container(
                      margin: const EdgeInsets.fromLTRB(14, 12, 14, 16),
                      padding: const EdgeInsets.all(5),
                      decoration: BoxDecoration(
                        color: AtlasColors.blueFill,
                        borderRadius: BorderRadius.circular(12),
                      ),
                      child: SingleChildScrollView(
                        scrollDirection: Axis.horizontal,
                        child: Row(
                          children: [
                            for (var i = 0; i < _tabs.length; i++)
                              Padding(
                                padding: const EdgeInsets.only(right: 3),
                                child: InkWell(
                                  borderRadius: BorderRadius.circular(12),
                                  onTap: _busy ? null : () => _tab.animateTo(i),
                                  child: AnimatedContainer(
                                    duration: const Duration(milliseconds: 180),
                                    padding: const EdgeInsets.symmetric(
                                      horizontal: 14,
                                      vertical: 11,
                                    ),
                                    decoration: BoxDecoration(
                                      color: _tab.index == i
                                          ? Colors.white
                                          : Colors.transparent,
                                      borderRadius: BorderRadius.circular(12),
                                      boxShadow: _tab.index == i
                                          ? [
                                              AtlasShadows.accent(
                                                AtlasColors.primary,
                                              ),
                                            ]
                                          : null,
                                    ),
                                    child: Text(
                                      _faceLabel(_tabs[i]),
                                      style: AtlasText.outfit(
                                        color: _tab.index == i
                                            ? AtlasColors.primary
                                            : AtlasColors.muted,
                                        fontSize: 10.5,
                                        fontWeight: FontWeight.w700,
                                      ),
                                    ),
                                  ),
                                ),
                              ),
                          ],
                        ),
                      ),
                    ),
                    StreamBuilder<QuerySnapshot<Map<String, dynamic>>>(
                      stream: _requests,
                      builder: (context, snapshot) {
                        if (snapshot.hasError) {
                          return Padding(
                            padding: const EdgeInsets.all(20),
                            child: Text(
                              AtlasFaceChangeService.message(snapshot.error!),
                              style: AtlasText.poppins(
                                color: AtlasColors.red,
                                fontSize: 12,
                              ),
                            ),
                          );
                        }
                        if (!snapshot.hasData) {
                          return const Padding(
                            padding: EdgeInsets.all(24),
                            child: LinearProgressIndicator(
                              color: AtlasColors.primary,
                            ),
                          );
                        }
                        final filter = _tabs[_tab.index],
                            term = _search.text.trim().toLowerCase();
                        final rows = snapshot.data!.docs.where((r) {
                          final d = r.data(),
                              state = AtlasFaceChangeService.status(r.data());
                          return (filter == 'all' || state == filter) &&
                              '${d['studentName']} ${d['studentId']}'
                                  .toLowerCase()
                                  .contains(term);
                        }).toList();
                        final pages = mathPages(rows.length),
                            page = _page
                                .clamp(0, mathPages(rows.length) - 1)
                                .toInt();
                        return Padding(
                          padding: const EdgeInsets.symmetric(horizontal: 14),
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.stretch,
                            children: [
                              if (rows.isEmpty)
                                Padding(
                                  padding: const EdgeInsets.all(24),
                                  child: Column(
                                    children: [
                                      const AtlasIcon(
                                        AtlasIcons.description_outlined,
                                        color: AtlasColors.primary,
                                        size: 34,
                                      ),
                                      const SizedBox(height: 12),
                                      Text(
                                        'No facial-data requests',
                                        style: AtlasText.outfit(
                                          color: AtlasColors.primary,
                                          fontSize: 16,
                                          fontWeight: FontWeight.w700,
                                        ),
                                      ),
                                      const SizedBox(height: 4),
                                      Text(
                                        'Requests matching this tab and search will appear here.',
                                        textAlign: TextAlign.center,
                                        style: AtlasText.poppins(
                                          color: AtlasColors.muted,
                                          fontSize: 12,
                                        ),
                                      ),
                                    ],
                                  ),
                                ),
                              for (final doc
                                  in rows.skip(page * 10).take(10)) ...[
                                _requestCard(doc),
                                const SizedBox(height: 13),
                              ],
                              if (rows.isNotEmpty)
                                Row(
                                  mainAxisAlignment:
                                      MainAxisAlignment.spaceBetween,
                                  children: [
                                    IconButton(
                                      onPressed: !_busy && page > 0
                                          ? () =>
                                                setState(() => _page = page - 1)
                                          : null,
                                      icon: const AtlasIcon(
                                        AtlasIcons.chevron_left_rounded,
                                      ),
                                    ),
                                    Text(
                                      'Page ${page + 1} of $pages',
                                      style: AtlasText.poppins(
                                        color: AtlasColors.muted,
                                        fontSize: 12,
                                      ),
                                    ),
                                    IconButton(
                                      onPressed: !_busy && page + 1 < pages
                                          ? () =>
                                                setState(() => _page = page + 1)
                                          : null,
                                      icon: const AtlasIcon(
                                        AtlasIcons.chevron_right_rounded,
                                      ),
                                    ),
                                  ],
                                ),
                            ],
                          ),
                        );
                      },
                    ),
                  ],
                ),
              ),
            ],
          ),
          if (_busy)
            Positioned.fill(
              child: ColoredBox(
                color: Colors.black.withValues(alpha: .32),
                child: Center(
                  child: AtlasFeedback(
                    icon: AtlasIcons.hourglass_top_rounded,
                    color: AtlasColors.primary,
                    title: 'Saving decision',
                    message: 'Updating the request and recording the decision…',
                    showProgress: true,
                    onCancel: () => _attempt?.cancel(),
                  ),
                ),
              ),
            ),
        ],
      ),
    ),
  );
  int mathPages(int n) => n == 0 ? 1 : (n / 10).ceil();
  Widget _requestCard(QueryDocumentSnapshot<Map<String, dynamic>> doc) {
    final d = doc.data(), status = AtlasFaceChangeService.status(doc.data());
    return Container(
      decoration: _faceCard(),
      padding: const EdgeInsets.all(16),
      child: AdminCollapsibleSection(
        key: PageStorageKey<String>('face-${doc.id}-${d['requestId']}'),
        summary: Row(
          children: [
            Container(
              width: 46,
              height: 46,
              decoration: BoxDecoration(
                color: AtlasColors.lightFill,
                borderRadius: BorderRadius.circular(12),
              ),
              child: const AtlasIcon(
                AtlasIcons.person_outline_rounded,
                color: AtlasColors.primary,
                size: 24,
              ),
            ),
            const SizedBox(width: 12),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    d['studentName']?.toString() ?? 'Student',
                    maxLines: 2,
                    overflow: TextOverflow.ellipsis,
                    style: AtlasText.outfit(
                      color: AtlasColors.primary,
                      fontSize: 15,
                      fontWeight: FontWeight.w700,
                    ),
                  ),
                  const SizedBox(height: 2),
                  Text(
                    d['studentId']?.toString() ?? '',
                    style: AtlasText.poppins(
                      color: AtlasColors.muted,
                      fontSize: 10.5,
                      fontWeight: FontWeight.w500,
                    ),
                  ),
                ],
              ),
            ),
            const SizedBox(width: 8),
            _FaceStatus(status),
          ],
        ),
        footer: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            const Divider(height: 1, color: AtlasColors.border),
            const SizedBox(height: 12),
            status == 'pending'
                ? Row(
                    children: [
                      Expanded(
                        child: FilledButton.icon(
                          style: _faceButton(AtlasColors.red),
                          onPressed: _busy ? null : () => _review(doc, false),
                          icon: const AtlasIcon(
                            AtlasIcons.close_rounded,
                            size: 18,
                          ),
                          label: const Text('REJECT'),
                        ),
                      ),
                      const SizedBox(width: 9),
                      Expanded(
                        child: FilledButton.icon(
                          style: _faceButton(AtlasColors.green),
                          onPressed: _busy ? null : () => _review(doc, true),
                          icon: const AtlasIcon(
                            AtlasIcons.check_rounded,
                            size: 18,
                          ),
                          label: const Text('APPROVE'),
                        ),
                      ),
                    ],
                  )
                : const SizedBox.shrink(),
          ],
        ),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            const SizedBox(height: 14),
            const Divider(height: 1, color: AtlasColors.border),
            const SizedBox(height: 13),
            _FaceDetail('Submitted', _faceDate(d['createdAt'])),
            if (d['reviewedAt'] is Timestamp)
              _FaceDetail('Reviewed', _faceDate(d['reviewedAt'])),
            if (d['performedByName'] != null)
              _FaceDetail('Reviewed by', d['performedByName'].toString()),
            if (d['approvedAt'] is Timestamp)
              _FaceDetail(
                'Valid until',
                _faceDate(
                  Timestamp.fromDate(
                    (d['approvedAt'] as Timestamp).toDate().add(
                      AtlasFaceChangeService.validity,
                    ),
                  ),
                ),
              ),
            if (status == 'completed')
              _FaceDetail('Updated', _faceDate(d['completedAt'])),
            _FaceDetail('Reason', d['reason']?.toString() ?? ''),
            if (status == 'rejected')
              _FaceDetail(
                'Rejection reason',
                d['rejectionReason']?.toString() ?? '',
              ),
            const SizedBox(height: 10),
          ],
        ),
      ),
    );
  }
}

class _FaceStatus extends StatelessWidget {
  const _FaceStatus(this.status);
  final String status;
  @override
  Widget build(BuildContext context) {
    final c = _faceColor(status);
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
      decoration: BoxDecoration(
        color: AtlasColors.fill(c),
        borderRadius: BorderRadius.circular(20),
      ),
      child: Text(
        _faceLabel(status),
        style: AtlasText.outfit(
          color: AtlasColors.ink(c),
          fontSize: 10,
          fontWeight: FontWeight.w700,
        ),
      ),
    );
  }
}

class _FaceDetail extends StatelessWidget {
  const _FaceDetail(this.label, this.value);
  final String label, value;
  @override
  Widget build(BuildContext context) {
    final reason = label.toLowerCase().contains('reason');
    final color = label == 'Rejection reason'
        ? AtlasColors.red
        : reason
        ? AtlasColors.blue
        : AtlasColors.amber;
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 5),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Container(
            width: 35,
            height: 35,
            alignment: Alignment.center,
            decoration: BoxDecoration(
              color: AtlasColors.fill(color),
              borderRadius: BorderRadius.circular(12),
            ),
            child: AtlasIcon(
              reason
                  ? AtlasIcons.description_outlined
                  : AtlasIcons.schedule_rounded,
              color: color,
              size: 18,
            ),
          ),
          const SizedBox(width: 10),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  label.toUpperCase(),
                  style: AtlasText.outfit(
                    color: AtlasColors.muted,
                    fontSize: 12,
                    fontWeight: FontWeight.w700,
                    letterSpacing: .45,
                  ),
                ),
                const SizedBox(height: 2),
                Text(
                  value,
                  style: AtlasText.poppins(
                    color: AtlasColors.text,
                    fontSize: 12,
                    fontWeight: FontWeight.w600,
                    height: 1.35,
                  ),
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }
}
