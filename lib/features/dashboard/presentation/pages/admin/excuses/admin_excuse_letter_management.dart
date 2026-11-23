import '../../../../../../core/services/atlas_operation.dart';
import '../../../../../../core/theme/atlas_design.dart';
import '../../../widgets/admin_page_shell.dart';
import '../../../../../../core/services/atlas_excuse_service.dart';

import 'dart:async';
import 'dart:io';
import 'dart:math' as math;

import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:firebase_auth/firebase_auth.dart';
import 'package:firebase_storage/firebase_storage.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:open_filex/open_filex.dart';
import 'package:path_provider/path_provider.dart';

enum _ExcuseTab { all, pending, accepted, rejected }

class AdminExcuseLetterManagementPage extends StatefulWidget {
  const AdminExcuseLetterManagementPage({super.key});
  @override
  State<AdminExcuseLetterManagementPage> createState() =>
      _AdminExcuseLetterManagementPageState();
}

class _AdminExcuseLetterManagementPageState
    extends State<AdminExcuseLetterManagementPage>
    with WidgetsBindingObserver {
  static const Color _atlasBlue = AtlasColors.primary;
  static const Color _lightBlue = AtlasColors.lightBlue;

  final FirebaseFirestore _firestore = FirebaseFirestore.instance;
  final FirebaseAuth _auth = FirebaseAuth.instance;
  final FirebaseStorage _storage = FirebaseStorage.instance;
  final TextEditingController _searchController = TextEditingController();

  _ExcuseTab _selectedTab = _ExcuseTab.pending;
  String _searchQuery = '';
  String? _busyDocumentId;
  String? _busyAction;
  static const Color _muted = AtlasColors.muted;
  static const Color _green = AtlasColors.green;
  static const Color _red = AtlasColors.red;
  static const Color _orange = AtlasColors.amber;
  bool _loadingRole = true;

  bool _canView = false;

  static const int _lettersPerPage = 5;
  final Map<_ExcuseTab, List<List<QueryDocumentSnapshot<Map<String, dynamic>>>>>
  _pages = {};
  final Map<_ExcuseTab, int> _pageIndices = {};
  final Map<_ExcuseTab, int> _totals = {};
  final Set<_ExcuseTab> _loadingTabs = {};
  final Map<_ExcuseTab, Object> _tabErrors = {};
  int _loadGeneration = 0;
  Future<void> _loadLetters(
    _ExcuseTab tab, {
    bool reset = false,
    int? page,
  }) async {
    return AtlasOperation.run(() async {
      final atlasAttempt = AtlasOperation.current;

      if (!_canView || _loadingTabs.contains(tab)) {
        return;
      }
      if (reset) {
        _pages.remove(tab);
        _pageIndices.remove(tab);
        _totals.remove(tab);
      }
      final target = page ?? _pageIndices[tab] ?? 0;
      final cached = _pages[tab] ?? [];
      if (target < cached.length) {
        setState(() {
          _pageIndices[tab] = target;
          _tabErrors.remove(tab);
        });
        return;
      }
      final generation = _loadGeneration;
      atlasAttempt?.check();
      setState(() {
        atlasAttempt?.check();
        _loadingTabs.add(tab);
        _tabErrors.remove(tab);
      });
      try {
        Query<Map<String, dynamic>> base = _firestore.collection(
          'excuseLetters',
        );
        if (tab != _ExcuseTab.all) {
          base = base.where('status', isEqualTo: tab.name);
        }
        base = base.orderBy('submittedAt', descending: true);
        if (!_totals.containsKey(tab)) {
          final count = await AtlasOperation.wait(
            base.count().get(),
            atlasAttempt,
          );
          atlasAttempt?.check();
          if (!mounted || generation != _loadGeneration) {
            return;
          }
          _totals[tab] = count.count ?? 0;
        }
        final pages = _pages.putIfAbsent(tab, () => []);
        // A jump to an unvisited numbered page obtains the missing cursors
        // in five-record batches. Previously visited pages require no reads.
        while (pages.length <= target) {
          Query<Map<String, dynamic>> query = base.limit(_lettersPerPage);
          if (pages.isNotEmpty && pages.last.isNotEmpty) {
            query = query.startAfterDocument(pages.last.last);
          }
          final result = await AtlasOperation.wait(query.get(), atlasAttempt);
          atlasAttempt?.check();
          if (!mounted || generation != _loadGeneration) {
            return;
          }
          if (result.docs.isEmpty && pages.isNotEmpty) {
            _totals[tab] = pages.fold<int>(
              0,
              (total, entries) => total + entries.length,
            );
            break;
          }
          atlasAttempt?.check();
          pages.add(result.docs);
          if (result.docs.length < _lettersPerPage) {
            _totals[tab] =
                (pages.length - 1) * _lettersPerPage + result.docs.length;
            break;
          }
        }
        setState(
          () => _pageIndices[tab] = math.min(
            target,
            math.max(0, pages.length - 1),
          ),
        );
      } catch (error) {
        if (mounted && generation == _loadGeneration) {
          setState(() => _tabErrors[tab] = error);
        }
      } finally {
        if (mounted) {
          setState(() => _loadingTabs.remove(tab));
        }
      }
    });
  }

  List<QueryDocumentSnapshot<Map<String, dynamic>>> get _currentDocuments {
    final pages = _pages[_selectedTab] ?? [];
    final documents = pages.isEmpty
        ? <QueryDocumentSnapshot<Map<String, dynamic>>>[]
        : pages[_pageIndices[_selectedTab] ?? 0];
    final query = _searchQuery.trim().toLowerCase();
    return documents.where((document) {
      if (query.isEmpty) {
        return true;
      }
      final data = document.data();
      return [
            data['studentName'],
            data['studentId'],
            data['eventName'],
            data['eventId'],
            data['originalFileName'],
          ]
          .map((value) => value?.toString().toLowerCase() ?? '')
          .join(' ')
          .contains(query);
    }).toList();
  }

  Future<void> _refreshCurrentPage() => _loadLetters(_selectedTab, reset: true);
  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    unawaited(_hidePhoneNavigationBar());
    unawaited(
      _loadRole().then((_) {
        if (mounted && _canView) {
          return _loadLetters(_selectedTab);
        }
      }),
    );
  }

  Future<void> _loadRole() async {
    return AtlasOperation.run(() async {
      final atlasAttempt = AtlasOperation.current;

      final uid = _auth.currentUser?.uid;
      if (uid == null || uid.isEmpty) {
        if (!mounted) {
          return;
        }
        setState(() => _loadingRole = false);
        return;
      }
      try {
        final snapshot = await AtlasOperation.wait(
          _firestore
              .collection('users')
              .doc(uid)
              .get(const GetOptions(source: Source.serverAndCache)),
          atlasAttempt,
        );
        atlasAttempt?.check();
        final data = snapshot.data() ?? <String, dynamic>{};
        if (!mounted) {
          return;
        }
        setState(() {
          _canView =
              data['isActive'] == true &&
              (data['role'] == 'admin' || data['role'] == 'superAdmin');
          _loadingRole = false;
        });
      } catch (_) {
        if (!mounted) {
          return;
        }
        setState(() {
          // Secure default: privileged menu entries stay hidden on read failure.

          _loadingRole = false;
        });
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

  @override
  void didChangeMetrics() {
    super.didChangeMetrics();
    Future<void>.delayed(const Duration(milliseconds: 700), () {
      if (mounted) {
        unawaited(_hidePhoneNavigationBar());
      }
    });
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.resumed) {
      unawaited(_hidePhoneNavigationBar());
    }
  }

  String get _statusValue => switch (_selectedTab) {
    _ExcuseTab.all => 'all requests',
    _ExcuseTab.pending => 'pending',
    _ExcuseTab.accepted => 'accepted',
    _ExcuseTab.rejected => 'rejected',
  };
  Future<void> _previewDocument(
    QueryDocumentSnapshot<Map<String, dynamic>> document,
  ) async {
    return AtlasOperation.run(() async {
      final atlasAttempt = AtlasOperation.current;

      await _obtainPdf(document, preview: true);
      atlasAttempt?.check();
    });
  }

  Future<void> _downloadDocument(
    QueryDocumentSnapshot<Map<String, dynamic>> document,
  ) async {
    return AtlasOperation.run(() async {
      final atlasAttempt = AtlasOperation.current;

      if (_busyDocumentId != null) {
        return;
      }
      final confirmed = await showDialog<bool>(
        context: context,
        barrierDismissible: false,
        barrierColor: Colors.black.withValues(alpha: .32),
        builder: (dialogContext) => _AtlasMessageDialog(
          icon: AtlasIcons.help_outline_rounded,
          color: _orange,
          title: 'Download document?',
          message:
              'Download this student’s excuse-letter document to your device?',
          secondaryLabel: 'CANCEL',
          primaryLabel: 'DOWNLOAD',
          onSecondary: () => Navigator.pop(dialogContext, false),
          onPrimary: () => Navigator.pop(dialogContext, true),
        ),
      );
      atlasAttempt?.check();
      if (!mounted || confirmed != true) {
        return;
      }
      await _obtainPdf(document, preview: false);
      atlasAttempt?.check();
    });
  }

  Future<void> _obtainPdf(
    QueryDocumentSnapshot<Map<String, dynamic>> document, {
    required bool preview,
  }) async {
    return AtlasOperation.run(() async {
      final atlasAttempt = AtlasOperation.current;

      if (_busyDocumentId != null) {
        return;
      }
      final data = document.data();
      final storagePath = _text(data['storagePath']);
      final originalName = _safeFileName(
        _text(data['originalFileName'], fallback: 'excuse_letter.pdf'),
      );
      if (storagePath.isEmpty) {
        _showMessage(
          'The stored PDF path is missing.',
          type: _MessageType.error,
        );
        return;
      }
      setState(() {
        _busyDocumentId = document.id;
        _busyAction = preview ? 'preview' : 'download';
      });
      try {
        final directory = preview
            ? await getTemporaryDirectory()
            : await _downloadDirectory();
        atlasAttempt?.check();
        final prefix = preview ? 'preview_' : '';
        final outputFile = File(
          '${directory.path}${Platform.pathSeparator}$prefix$originalName',
        );
        if (await outputFile.exists()) {
          await AtlasOperation.wait(outputFile.delete(), atlasAttempt);
        }
        final download = _storage.ref(storagePath).writeToFile(outputFile);
        atlasAttempt?.onCancel(() {
          unawaited(
            download.cancel().then<void>((_) {}).catchError((Object _) {}),
          );
        });
        final progress = download.snapshotEvents.listen((snapshot) {
          if (atlasAttempt?.isCancelled != true && snapshot.totalBytes > 0) {
            AtlasOperation.report(
              'Downloading the excuse-letter PDF…',
              snapshot.bytesTransferred / snapshot.totalBytes,
            );
          }
        }, onError: (Object error) {});
        try {
          await AtlasOperation.wait(download, atlasAttempt);
        } finally {
          await progress.cancel();
        }
        atlasAttempt?.check();
        if (!mounted) {
          return;
        }
        setState(() {
          _busyDocumentId = null;
          _busyAction = null;
        });
        if (preview) {
          final result = await OpenFilex.open(
            outputFile.path,
            type: 'application/pdf',
          );
          atlasAttempt?.check();
          if (result.type != ResultType.done) {
            _showMessage(
              'Install a PDF viewer to preview this document.',
              type: _MessageType.error,
            );
          }
        } else {
          _showMessage(
            'PDF downloaded to ${outputFile.path}',
            type: _MessageType.success,
          );
        }
      } on FirebaseException catch (error) {
        _clearBusyState();
        _showMessage(_firebaseMessage(error), type: _MessageType.error);
      } catch (error) {
        _clearBusyState();
        _showMessage(
          _operationErrorMessage(
            error,
            fallback: preview
                ? 'The PDF could not be opened.'
                : 'The PDF could not be downloaded.',
          ),
          type: _MessageType.error,
        );
      }
    });
  }

  Future<Directory> _downloadDirectory() async {
    final atlasAttempt = AtlasOperation.current;

    if (Platform.isAndroid) {
      final directory = await getExternalStorageDirectory();
      atlasAttempt?.check();
      if (directory != null) {
        return directory;
      }
    }
    return getApplicationDocumentsDirectory();
  }

  String _safeFileName(String name) {
    final normalized = name.replaceAll(RegExp(r'[^a-zA-Z0-9._-]'), '_');
    return normalized.toLowerCase().endsWith('.pdf')
        ? normalized
        : '$normalized.pdf';
  }

  void _clearBusyState() {
    if (!mounted) {
      return;
    }
    setState(() {
      _busyDocumentId = null;
      _busyAction = null;
    });
  }

  Future<void> _confirmReview(
    QueryDocumentSnapshot<Map<String, dynamic>> document, {
    required bool accept,
  }) async {
    return AtlasOperation.run(() async {
      final atlasAttempt = AtlasOperation.current;

      if (_busyDocumentId != null) {
        return;
      }
      final data = document.data();
      final studentName = _text(
        data['studentName'],
        fallback: _text(data['studentId'], fallback: 'this student'),
      );
      final eventName = _text(
        data['eventName'],
        fallback: 'the selected event',
      );
      String? rejectionReason;
      if (!accept) {
        final controller = TextEditingController();
        final form = GlobalKey<FormState>();
        try {
          rejectionReason = await showDialog<String>(
            context: context,
            barrierDismissible: false,
            builder: (dialogContext) => AtlasDialog(
              child: Padding(
                padding: const EdgeInsets.all(24),
                child: Form(
                  key: form,
                  child: Column(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Text(
                        'Reject excuse letter',
                        style: AtlasText.outfit(fontSize: 22),
                      ),
                      const SizedBox(height: 10),
                      Text(
                        'Explain why this request cannot be accepted. The student can read this reason.',
                        style: AtlasText.poppins(color: AtlasColors.muted),
                      ),
                      const SizedBox(height: 16),
                      TextFormField(
                        controller: controller,
                        minLines: 3,
                        maxLines: 5,
                        maxLength: 500,
                        decoration: const InputDecoration(
                          labelText: 'Reason for rejection',
                          filled: true,
                          fillColor: Colors.white,
                        ),
                        validator: (value) => (value ?? '').trim().isEmpty
                            ? 'Enter a reason.'
                            : null,
                      ),
                      const SizedBox(height: 16),
                      Row(
                        mainAxisAlignment: MainAxisAlignment.end,
                        children: [
                          TextButton(
                            onPressed: () => Navigator.pop(dialogContext),
                            child: const Text('CANCEL'),
                          ),
                          FilledButton(
                            onPressed: () {
                              if (form.currentState!.validate()) {
                                Navigator.pop(
                                  dialogContext,
                                  controller.text.trim(),
                                );
                              }
                            },
                            style: FilledButton.styleFrom(
                              backgroundColor: _red,
                            ),
                            child: const Text('REJECT'),
                          ),
                        ],
                      ),
                    ],
                  ),
                ),
              ),
            ),
          );
        } finally {
          await Future<void>.delayed(const Duration(milliseconds: 250));
          controller.dispose();
        }
        if (rejectionReason == null || !mounted) {
          return;
        }
        await _reviewRequest(document, accept: false, reason: rejectionReason);
        return;
      }
      final confirmed = await showDialog<bool>(
        context: context,
        barrierDismissible: false,
        barrierColor: Colors.black.withValues(alpha: .32),
        builder: (dialogContext) => _AtlasMessageDialog(
          icon: AtlasIcons.help_outline_rounded,
          color: _orange,
          title: accept ? 'Accept excuse letter?' : 'Reject excuse letter?',
          message: accept
              ? '$studentName will be marked excused for $eventName. '
                    'Existing attendance will be replaced and its service points removed.'
              : 'Reject the request submitted by $studentName for $eventName? Attendance will not change.',
          secondaryLabel: 'CANCEL',
          primaryLabel: accept ? 'ACCEPT' : 'REJECT',
          primaryColor: accept ? _green : _red,
          onSecondary: () => Navigator.pop(dialogContext, false),
          onPrimary: () => Navigator.pop(dialogContext, true),
        ),
      );
      atlasAttempt?.check();
      unawaited(_hidePhoneNavigationBar());
      if (confirmed == true) {
        await _reviewRequest(document, accept: accept);
        atlasAttempt?.check();
      }
    });
  }

  Future<void> _reviewRequest(
    QueryDocumentSnapshot<Map<String, dynamic>> document, {
    required bool accept,
    String? reason,
  }) async {
    return AtlasOperation.run(() async {
      final atlasAttempt = AtlasOperation.current;

      setState(() {
        _busyDocumentId = document.id;
        _busyAction = accept ? 'accept' : 'reject';
      });
      try {
        await AtlasExcuseService(
          firestore: _firestore,
          auth: _auth,
          storage: _storage,
        ).review(id: document.id, accept: accept, reason: reason);
        atlasAttempt?.check();
        if (!mounted) {
          return;
        }
        _loadGeneration++;
        _pages.clear();
        _pageIndices.clear();
        _totals.clear();
        _tabErrors.clear();
        await _loadLetters(_selectedTab, reset: true);
        atlasAttempt?.check();
        _clearBusyState();
        _showMessage(
          accept
              ? 'The request was accepted. Attendance is now excused.'
              : 'The request was rejected.',
          type: _MessageType.success,
        );
      } on FirebaseException catch (error) {
        _clearBusyState();
        _showMessage(_reviewErrorMessage(error), type: _MessageType.error);
      } catch (error) {
        _clearBusyState();
        _showMessage(
          _operationErrorMessage(
            error,
            fallback: 'The request could not be reviewed. Please try again.',
          ),
          type: _MessageType.error,
        );
      }
    });
  }

  void _showMessage(String message, {required _MessageType type}) {
    if (!mounted) {
      return;
    }
    final success = type == _MessageType.success;
    unawaited(
      showDialog<void>(
        context: context,
        barrierDismissible: false,
        barrierColor: Colors.black.withValues(alpha: .32),
        builder: (dialogContext) => _AtlasMessageDialog(
          icon: success
              ? AtlasIcons.check_circle_outline_rounded
              : AtlasIcons.error_outline_rounded,
          color: success ? _green : _red,
          title: success ? 'Success' : 'Something went wrong',
          message: message,
          primaryLabel: 'DONE',
          onPrimary: () => Navigator.pop(dialogContext),
        ),
      ),
    );
  }

  String _firebaseMessage(FirebaseException error) {
    switch (error.code) {
      case 'permission-denied':
      case 'unauthorized':
        return 'You do not have permission to access this PDF.';
      case 'object-not-found':
        return 'The submitted PDF could not be found.';
      case 'unavailable':
      case 'network-request-failed':
      case 'retry-limit-exceeded':
        return 'No internet connection. Connect to the internet and try again.';
      default:
        return 'The PDF could not be retrieved.';
    }
  }

  String _reviewErrorMessage(FirebaseException error) {
    switch (error.code) {
      case 'unavailable':
      case 'deadline-exceeded':
      case 'network-request-failed':
        return 'No internet connection. Connect to the internet and try again.';
      case 'permission-denied':
      case 'unauthenticated':
        return 'Your session is not authorized to review this request.';
      case 'not-found':
        return 'This excuse-letter request no longer exists.';
      case 'already-exists':
      case 'failed-precondition':
        return error.message ?? 'This request has already been reviewed.';
      default:
        return error.message ?? 'The request could not be reviewed.';
    }
  }

  String _operationErrorMessage(Object error, {required String fallback}) {
    if (error is SocketException) {
      return 'No internet connection. Connect to the internet and try again.';
    }
    if (error is FirebaseException) {
      return _firebaseMessage(error);
    }
    if (error is StateError) {
      return error.message.toString();
    }
    return fallback;
  }

  String _text(Object? value, {String fallback = ''}) {
    final text = value?.toString().trim() ?? '';
    return text.isEmpty ? fallback : text;
  }

  String _submittedLabel(Object? value) {
    if (value is! Timestamp) {
      return 'Submission time pending';
    }
    final date = value.toDate().toLocal();
    final hour = date.hour == 0
        ? 12
        : date.hour > 12
        ? date.hour - 12
        : date.hour;
    final minute = date.minute.toString().padLeft(2, '0');
    final period = date.hour >= 12 ? 'PM' : 'AM';
    return '${_monthName(date.month)} ${date.day}, ${date.year} • '
        '$hour:$minute $period';
  }

  String _monthName(int month) {
    const months = [
      'Jan',
      'Feb',
      'Mar',
      'Apr',
      'May',
      'Jun',
      'Jul',
      'Aug',
      'Sep',
      'Oct',
      'Nov',
      'Dec',
    ];
    return months[month - 1];
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    _searchController.dispose();
    SystemChrome.setEnabledSystemUIMode(SystemUiMode.edgeToEdge);
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final documents = _currentDocuments;
    final loading = _loadingRole || _loadingTabs.contains(_selectedTab);
    return AdminPageShell(
      title: 'EXCUSE LETTERS',
      currentPage: null,
      navigationEnabled: !(_busyDocumentId != null),
      child: Stack(
        fit: StackFit.expand,
        children: [
          Positioned.fill(
            child: RefreshIndicator(
              onRefresh: _refreshCurrentPage,
              color: _atlasBlue,
              child: ListView(
                physics: const AlwaysScrollableScrollPhysics(
                  parent: ClampingScrollPhysics(),
                ),
                padding: const EdgeInsets.fromLTRB(14, 16, 14, 34),
                children: [
                  Container(
                    padding: const EdgeInsets.only(bottom: 18),
                    decoration: BoxDecoration(
                      color: Colors.white,
                      borderRadius: BorderRadius.circular(20),
                      boxShadow: [AtlasShadows.surface],
                    ),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        _buildManagementHeading(),
                        const Padding(
                          padding: EdgeInsets.symmetric(horizontal: 17),
                          child: Divider(height: 1, color: AtlasColors.border),
                        ),
                        _buildSearchBar(),
                        _buildTabs(),
                        const SizedBox(height: 16),
                        if (loading)
                          _buildLoading()
                        else if (!_canView)
                          const Padding(
                            padding: EdgeInsets.all(20),
                            child: Text(
                              'An active administrator account is required.',
                            ),
                          )
                        else if (_tabErrors.containsKey(_selectedTab))
                          Column(
                            children: [
                              _buildStreamError(_tabErrors[_selectedTab]),
                              TextButton(
                                onPressed: _refreshCurrentPage,
                                child: const Text('RETRY'),
                              ),
                            ],
                          )
                        else if (documents.isEmpty)
                          _buildEmptyState()
                        else
                          Padding(
                            padding: const EdgeInsets.symmetric(horizontal: 14),
                            child: Column(
                              children: [
                                for (final document in documents) ...[
                                  _buildRequestCard(document),
                                  const SizedBox(height: 13),
                                ],
                              ],
                            ),
                          ),
                        if (_canView && !_loadingTabs.contains(_selectedTab))
                          Padding(
                            padding: const EdgeInsets.fromLTRB(14, 14, 14, 0),
                            child: _buildPagination(
                              effectivePage: _pageIndices[_selectedTab] ?? 0,
                              totalPages: math.max(
                                1,
                                ((_totals[_selectedTab] ?? 0) / _lettersPerPage)
                                    .ceil(),
                              ),
                              totalResults: _totals[_selectedTab] ?? 0,
                            ),
                          ),
                      ],
                    ),
                  ),
                ],
              ),
            ),
          ),
          if (_busyDocumentId != null)
            Positioned.fill(
              child: ColoredBox(
                color: Colors.black.withValues(alpha: .32),
                child: Center(
                  child: AtlasFeedback(
                    icon: AtlasIcons.hourglass_top_rounded,
                    color: _atlasBlue,
                    title: switch (_busyAction) {
                      'accept' => 'Accepting excuse letter',
                      'reject' => 'Rejecting excuse letter',
                      'preview' => 'Opening excuse document',
                      _ => 'Downloading excuse document',
                    },
                    message: 'Please wait while this request is processed.',
                    showProgress: true,
                  ),
                ),
              ),
            ),
        ],
      ),
    );
  }

  void _goToPreviousPage() {
    final page = _pageIndices[_selectedTab] ?? 0;
    if (page > 0) {
      unawaited(_loadLetters(_selectedTab, page: page - 1));
    }
  }

  void _goToNextPage(int totalPages) {
    final page = _pageIndices[_selectedTab] ?? 0;
    if (page + 1 < totalPages) {
      unawaited(_loadLetters(_selectedTab, page: page + 1));
    }
  }

  void _goToPage(int page) => unawaited(_loadLetters(_selectedTab, page: page));
  Widget _buildPagination({
    required int effectivePage,
    required int totalPages,
    required int totalResults,
  }) {
    if (totalResults <= _lettersPerPage) {
      return const SizedBox.shrink();
    }
    final visiblePages = _visiblePageIndexes(effectivePage, totalPages);
    return Column(
      children: [
        const SizedBox(height: 10),
        Row(
          children: [
            _paginationArrow(
              tooltip: 'Previous page',
              icon: AtlasIcons.chevron_left_rounded,
              enabled:
                  effectivePage > 0 && !_loadingTabs.contains(_selectedTab),
              onPressed: _goToPreviousPage,
            ),
            const SizedBox(width: 7),
            Expanded(
              child: Row(
                mainAxisAlignment: MainAxisAlignment.center,
                children: visiblePages.map((page) {
                  return Padding(
                    padding: const EdgeInsets.symmetric(horizontal: 3),
                    child: _pageButton(
                      pageIndex: page,
                      selected: page == effectivePage,
                    ),
                  );
                }).toList(),
              ),
            ),
            const SizedBox(width: 7),
            _paginationArrow(
              tooltip: 'Next page',
              icon: AtlasIcons.chevron_right_rounded,
              enabled:
                  effectivePage < totalPages - 1 &&
                  !_loadingTabs.contains(_selectedTab),
              onPressed: () {
                _goToNextPage(totalPages);
              },
            ),
          ],
        ),
        const SizedBox(height: 9),
        Text(
          'Page ${effectivePage + 1} '
          'of $totalPages',
          style: AtlasText.poppins(color: _muted, fontSize: 12),
        ),
      ],
    );
  }

  List<int> _visiblePageIndexes(int currentPage, int totalPages) {
    if (totalPages <= 5) {
      return List<int>.generate(totalPages, (index) => index);
    }
    var start = currentPage - 2;
    var end = currentPage + 2;
    if (start < 0) {
      start = 0;
      end = 4;
    }
    if (end >= totalPages) {
      end = totalPages - 1;
      start = end - 4;
    }
    return List<int>.generate(end - start + 1, (index) => start + index);
  }

  Widget _pageButton({required int pageIndex, required bool selected}) {
    return InkWell(
      onTap: () {
        _goToPage(pageIndex);
      },
      borderRadius: BorderRadius.circular(8),
      child: AnimatedContainer(
        duration: const Duration(milliseconds: 160),
        width: 32,
        height: 32,
        alignment: Alignment.center,
        decoration: BoxDecoration(
          color: selected ? _atlasBlue : _lightBlue.withValues(alpha: 0.12),
          borderRadius: BorderRadius.circular(8),
        ),
        child: Text(
          '${pageIndex + 1}',
          style: AtlasText.outfit(
            color: selected ? Colors.white : _atlasBlue,
            fontSize: 12,
            fontWeight: selected ? FontWeight.w700 : FontWeight.w600,
          ),
        ),
      ),
    );
  }

  Widget _paginationArrow({
    required String tooltip,
    required IconData icon,
    required bool enabled,
    required VoidCallback onPressed,
  }) {
    return IconButton(
      tooltip: tooltip,
      onPressed: enabled ? onPressed : null,
      style: IconButton.styleFrom(
        foregroundColor: _atlasBlue,
        disabledForegroundColor: AtlasColors.border,
        backgroundColor: _lightBlue.withValues(alpha: enabled ? 0.14 : 0.05),
        minimumSize: const Size(36, 36),
        maximumSize: const Size(36, 36),
        padding: EdgeInsets.zero,
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(12)),
      ),
      icon: AtlasIcon(icon, size: 20),
    );
  }

  ButtonStyle _letterButtonStyle(Color color) => FilledButton.styleFrom(
    backgroundColor: color,
    foregroundColor: Colors.white,
    textStyle: AtlasText.outfit(fontSize: 10.5, fontWeight: FontWeight.w700),
    minimumSize: const Size.fromHeight(43),
    shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(12)),
  );
  Widget _buildManagementHeading() {
    return Padding(
      padding: const EdgeInsets.fromLTRB(17, 18, 17, 16),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(
            'EXCUSE LETTER REQUESTS',
            style: AtlasText.outfit(
              color: _atlasBlue,
              fontSize: 18,
              fontWeight: FontWeight.w800,
              letterSpacing: 0.6,
            ),
          ),
          const SizedBox(height: 4),
          Text(
            'Review submitted documents and update attendance records.',
            style: AtlasText.poppins(
              color: AtlasColors.muted,
              fontSize: 11.5,
              height: 1.45,
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildSearchBar() {
    return Padding(
      padding: const EdgeInsets.fromLTRB(14, 15, 14, 0),
      child: Container(
        decoration: BoxDecoration(
          borderRadius: BorderRadius.circular(12),
          boxShadow: [AtlasShadows.focus],
        ),
        child: AtlasFieldShell(
          child: TextField(
            controller: _searchController,
            onChanged: (value) => setState(() => _searchQuery = value),
            textInputAction: TextInputAction.search,
            style: AtlasText.poppins(
              color: AtlasColors.text,
              fontSize: 12.5,
              fontWeight: FontWeight.w500,
            ),
            decoration: InputDecoration(
              hintText: 'Search letters on this page',
              hintStyle: AtlasText.poppins(
                color: AtlasColors.muted,
                fontSize: 11.5,
              ),
              prefixIcon: const AtlasIcon(
                AtlasIcons.search_rounded,
                color: AtlasColors.blue,
                size: 21,
              ),
              suffixIcon: _searchQuery.isEmpty
                  ? null
                  : IconButton(
                      tooltip: 'Clear search',
                      onPressed: () {
                        _searchController.clear();
                        setState(() => _searchQuery = '');
                      },
                      icon: const AtlasIcon(
                        AtlasIcons.close_rounded,
                        color: AtlasColors.muted,
                        size: 20,
                      ),
                    ),
              filled: true,
              fillColor: Colors.white,
              contentPadding: const EdgeInsets.symmetric(
                horizontal: 14,
                vertical: 13,
              ),
              enabledBorder: OutlineInputBorder(
                borderRadius: BorderRadius.circular(12),
                borderSide: const BorderSide(color: AtlasColors.lightBlue),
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
    );
  }

  Widget _buildTabs() {
    return Container(
      margin: const EdgeInsets.fromLTRB(14, 12, 14, 0),
      padding: const EdgeInsets.all(5),
      decoration: BoxDecoration(
        color: AtlasColors.blueFill,
        borderRadius: BorderRadius.circular(12),
      ),
      child: Row(
        children: [
          _tabButton(_ExcuseTab.all, 'All'),
          _tabButton(_ExcuseTab.pending, 'Pending'),
          _tabButton(_ExcuseTab.accepted, 'Accepted'),
          _tabButton(_ExcuseTab.rejected, 'Rejected'),
        ],
      ),
    );
  }

  Widget _tabButton(_ExcuseTab tab, String label) {
    final selected = _selectedTab == tab;
    return Expanded(
      child: InkWell(
        borderRadius: BorderRadius.circular(12),
        onTap: () {
          if (_busyDocumentId != null || selected) {
            return;
          }
          setState(() => _selectedTab = tab);
          if (!_pages.containsKey(tab)) {
            unawaited(_loadLetters(tab));
          }
        },
        child: AnimatedContainer(
          duration: const Duration(milliseconds: 180),
          padding: const EdgeInsets.symmetric(horizontal: 5, vertical: 11),
          decoration: BoxDecoration(
            color: selected ? Colors.white : Colors.transparent,
            borderRadius: BorderRadius.circular(12),
            boxShadow: selected ? [AtlasShadows.accent(_atlasBlue)] : null,
          ),
          child: Center(
            child: Text(
              label,
              overflow: TextOverflow.ellipsis,
              style: AtlasText.outfit(
                color: selected ? _atlasBlue : AtlasColors.muted,
                fontSize: 10.5,
                fontWeight: FontWeight.w700,
              ),
            ),
          ),
        ),
      ),
    );
  }

  Widget _buildRequestCard(
    QueryDocumentSnapshot<Map<String, dynamic>> document,
  ) {
    final data = document.data();
    final studentName = _text(data['studentName'], fallback: 'Student');
    final studentId = _text(data['studentId'], fallback: 'No student ID');
    final eventName = _text(data['eventName'], fallback: 'Unknown event');
    final fileName = _text(
      data['originalFileName'],
      fallback: 'excuse_letter.pdf',
    );
    final isBusy = _busyDocumentId == document.id;
    final recordStatus = _text(
      data['status'],
      fallback: 'pending',
    ).toLowerCase();
    return Container(
      padding: const EdgeInsets.all(16),
      decoration: BoxDecoration(
        color: Colors.white,
        borderRadius: BorderRadius.circular(20),
        boxShadow: [AtlasShadows.accent(_atlasBlue), AtlasShadows.surface],
      ),
      child: AdminCollapsibleSection(
        key: PageStorageKey<String>('excuse-${document.id}'),
        summary: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            if ((data['reviewNote'] ?? '').toString().trim().isNotEmpty)
              Padding(
                padding: const EdgeInsets.only(bottom: 12),
                child: Text(
                  'Reason: ${data['reviewNote']}',
                  style: AtlasText.poppins(
                    color: AtlasColors.red,
                    fontSize: 12,
                  ),
                ),
              ),

            Row(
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
                    color: _atlasBlue,
                    size: 24,
                  ),
                ),
                const SizedBox(width: 12),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        studentName,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: AtlasText.outfit(
                          color: _atlasBlue,
                          fontSize: 15,
                          fontWeight: FontWeight.w700,
                        ),
                      ),
                      const SizedBox(height: 2),
                      Text(
                        studentId,
                        style: AtlasText.poppins(
                          color: AtlasColors.muted,
                          fontSize: 10.5,
                          fontWeight: FontWeight.w500,
                        ),
                      ),
                    ],
                  ),
                ),
                _statusBadge(recordStatus),
              ],
            ),
          ],
        ),
        footer: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              children: [
                Expanded(
                  child: AtlasActionShell(
                    child: FilledButton.icon(
                      onPressed: isBusy
                          ? null
                          : () => _previewDocument(document),
                      style: _letterButtonStyle(_atlasBlue),
                      icon: isBusy && _busyAction == 'preview'
                          ? _smallLoader(Colors.white)
                          : const AtlasIcon(
                              AtlasIcons.visibility_outlined,
                              size: 18,
                            ),
                      label: const Text('PREVIEW'),
                    ),
                  ),
                ),
                const SizedBox(width: 9),
                Expanded(
                  child: AtlasActionShell(
                    child: FilledButton.icon(
                      onPressed: isBusy
                          ? null
                          : () => _downloadDocument(document),
                      style: _letterButtonStyle(_atlasBlue),
                      icon: isBusy && _busyAction == 'download'
                          ? _smallLoader(Colors.white)
                          : const AtlasIcon(
                              AtlasIcons.download_rounded,
                              size: 18,
                            ),
                      label: const Text('DOWNLOAD'),
                    ),
                  ),
                ),
              ],
            ),
            if (recordStatus == 'rejected') ...[
              const SizedBox(height: 10),
              SizedBox(
                width: double.infinity,
                child: AtlasActionShell(
                  child: FilledButton.icon(
                    onPressed: isBusy
                        ? null
                        : () => _confirmReview(document, accept: true),
                    style: _letterButtonStyle(_green),
                    icon: const AtlasIcon(AtlasIcons.restore_rounded, size: 19),
                    label: const Text('RECONSIDER AND ACCEPT'),
                  ),
                ),
              ),
            ],
            if (recordStatus == 'pending') ...[
              const SizedBox(height: 10),
              Row(
                children: [
                  Expanded(
                    child: AtlasActionShell(
                      child: FilledButton.icon(
                        onPressed: isBusy
                            ? null
                            : () => _confirmReview(document, accept: false),
                        style: _letterButtonStyle(_red),
                        icon: isBusy && _busyAction == 'reject'
                            ? _smallLoader(Colors.white)
                            : const AtlasIcon(
                                AtlasIcons.close_rounded,
                                size: 19,
                              ),
                        label: const Text('REJECT'),
                      ),
                    ),
                  ),
                  const SizedBox(width: 9),
                  Expanded(
                    child: AtlasActionShell(
                      child: FilledButton.icon(
                        onPressed: isBusy
                            ? null
                            : () => _confirmReview(document, accept: true),
                        style: _letterButtonStyle(_green),
                        icon: isBusy && _busyAction == 'accept'
                            ? _smallLoader(Colors.white)
                            : const AtlasIcon(
                                AtlasIcons.check_rounded,
                                size: 19,
                              ),
                        label: const Text('ACCEPT'),
                      ),
                    ),
                  ),
                ],
              ),
            ],
          ],
        ),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            const SizedBox(height: 14),
            const Divider(height: 1, color: AtlasColors.border),
            const SizedBox(height: 13),
            _informationRow(
              icon: AtlasIcons.event_outlined,
              color: AtlasColors.blue,
              label: 'EVENT',
              text: eventName,
            ),
            const SizedBox(height: 8),
            _informationRow(
              icon: AtlasIcons.picture_as_pdf_outlined,
              color: AtlasColors.red,
              label: 'DOCUMENT',
              text: fileName,
            ),
            const SizedBox(height: 8),
            _informationRow(
              icon: AtlasIcons.schedule_rounded,
              color: AtlasColors.amber,
              label: 'SUBMITTED',
              text: _submittedLabel(data['submittedAt']),
            ),
            const SizedBox(height: 15),
          ],
        ),
      ),
    );
  }

  Widget _statusBadge(String status) {
    final color = switch (status) {
      'accepted' => AtlasColors.green,
      'rejected' => AtlasColors.red,
      _ => AtlasColors.amber,
    };
    final label = switch (status) {
      'accepted' => 'ACCEPTED',
      'rejected' => 'REJECTED',
      _ => 'PENDING',
    };
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 9, vertical: 5),
      decoration: BoxDecoration(
        color: AtlasColors.fill(color),
        borderRadius: BorderRadius.circular(20),
      ),
      child: Text(
        label,
        style: AtlasText.outfit(
          color: AtlasColors.ink(color),
          fontSize: 10.5,
          fontWeight: FontWeight.w800,
          letterSpacing: 0.45,
        ),
      ),
    );
  }

  Widget _informationRow({
    required IconData icon,
    required Color color,
    required String label,
    required String text,
  }) {
    return Row(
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
          child: AtlasIcon(icon, color: color, size: 18),
        ),
        const SizedBox(width: 10),
        Expanded(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(
                label,
                style: AtlasText.outfit(
                  color: AtlasColors.muted,
                  fontSize: 12,
                  fontWeight: FontWeight.w700,
                  letterSpacing: 0.45,
                ),
              ),
              const SizedBox(height: 2),
              Text(
                text,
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
    );
  }

  Widget _smallLoader(Color color) {
    return SizedBox(
      width: 17,
      height: 17,
      child: CircularProgressIndicator(color: color, strokeWidth: 2),
    );
  }

  Widget _buildLoading() {
    return Center(
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          const CircularProgressIndicator(color: _atlasBlue, strokeWidth: 2.6),
          const SizedBox(height: 13),
          Text(
            'Loading ${_statusValue == 'pending' ? 'requests' : _statusValue}…',
            style: AtlasText.poppins(color: AtlasColors.muted, fontSize: 11.5),
          ),
        ],
      ),
    );
  }

  Widget _buildEmptyState() {
    final hasSearch = _searchQuery.trim().isNotEmpty;
    final message = hasSearch
        ? 'No matching requests'
        : switch (_selectedTab) {
            _ExcuseTab.all => 'No excuse-letter requests',
            _ExcuseTab.pending => 'No pending requests',
            _ExcuseTab.accepted => 'No accepted requests',
            _ExcuseTab.rejected => 'No rejected requests',
          };
    return Center(
      child: Padding(
        padding: const EdgeInsets.all(28),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Container(
              width: 68,
              height: 68,
              decoration: BoxDecoration(
                color: AtlasColors.lightFill,
                borderRadius: BorderRadius.circular(20),
              ),
              child: const AtlasIcon(
                AtlasIcons.mark_email_read_outlined,
                color: _atlasBlue,
                size: 32,
              ),
            ),
            const SizedBox(height: 14),
            Text(
              message,
              style: AtlasText.outfit(
                color: _atlasBlue,
                fontSize: 17,
                fontWeight: FontWeight.w700,
              ),
            ),
            const SizedBox(height: 5),
            Text(
              hasSearch
                  ? 'No match on this page. Try another search or another page.'
                  : 'Excuse-letter submissions will appear here.',
              textAlign: TextAlign.center,
              style: AtlasText.poppins(color: AtlasColors.muted, fontSize: 11),
            ),
          ],
        ),
      ),
    );
  }

  Widget _buildStreamError(Object? error) {
    final message =
        error is FirebaseException && error.code == 'failed-precondition'
        ? 'Create the excuseLetters index: status Ascending, submittedAt Descending (Collection scope), then pull down to retry.'
        : error is FirebaseException
        ? switch (error.code) {
            'unavailable' || 'network-request-failed' =>
              'No internet connection. Connect to the internet and try again.',
            'permission-denied' =>
              'You do not have permission to view excuse-letter requests.',
            _ =>
              error.message ??
                  'The excuse-letter requests could not be loaded.',
          }
        : 'The excuse-letter requests could not be loaded. Please try again.';
    return Center(
      child: Padding(
        padding: const EdgeInsets.all(26),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            const AtlasIcon(
              AtlasIcons.error_outline_rounded,
              color: AtlasColors.red,
              size: 42,
            ),
            const SizedBox(height: 12),
            Text(
              message,
              textAlign: TextAlign.center,
              style: AtlasText.poppins(
                color: AtlasColors.greyInk,
                fontSize: 12,
                fontWeight: FontWeight.w600,
              ),
            ),
          ],
        ),
      ),
    );
  }
}

enum _MessageType { success, error }

class _AtlasMessageDialog extends StatelessWidget {
  const _AtlasMessageDialog({
    required this.icon,
    required this.color,
    required this.title,
    required this.message,
    this.primaryLabel,
    this.secondaryLabel,
    this.primaryColor = AtlasColors.primary,
    this.onPrimary,
    this.onSecondary,
  });
  final IconData icon;
  final Color color;
  final String title;
  final String message;
  final String? primaryLabel;
  final String? secondaryLabel;
  final Color primaryColor;
  final VoidCallback? onPrimary;
  final VoidCallback? onSecondary;
  final bool showProgress = false;
  @override
  Widget build(BuildContext context) => AtlasFeedback(
    icon: icon,
    color: color,
    title: title,
    message: message,
    primaryLabel: primaryLabel,
    secondaryLabel: secondaryLabel,
    primaryColor: primaryColor,
    onPrimary: onPrimary,
    onSecondary: onSecondary,
    showProgress: showProgress,
  );
}
