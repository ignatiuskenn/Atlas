import '../../../../../../core/services/atlas_operation.dart';
import '../../../../../../core/theme/atlas_design.dart';
import '../student_ui.dart';
import '../../../../../../core/services/atlas_excuse_service.dart';
import '../../../../../../core/services/atlas_firestore_cache.dart';

import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:file_picker/file_picker.dart';
import 'package:open_filex/open_filex.dart';
import 'package:path_provider/path_provider.dart';

import 'dart:math' as math;

import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:firebase_auth/firebase_auth.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

enum _ExcuseTab { pending, accepted, rejected }

class StudentExcuseLetterManagementPage extends StatefulWidget {
  const StudentExcuseLetterManagementPage({super.key});
  @override
  State<StudentExcuseLetterManagementPage> createState() =>
      _StudentExcuseLetterManagementPageState();
}

class _StudentExcuseLetterManagementPageState
    extends State<StudentExcuseLetterManagementPage>
    with WidgetsBindingObserver {
  static const Color _primary = AtlasColors.primary;
  static const Color _background = AtlasColors.background;
  static const Color _focusBlue = AtlasColors.lightBlue;
  static const Color _muted = AtlasColors.muted;
  static const Color _red = AtlasColors.red;
  final FirebaseAuth _auth = FirebaseAuth.instance;
  final FirebaseFirestore _firestore = FirebaseFirestore.instance;
  final GlobalKey<ScaffoldState> _scaffoldKey = GlobalKey<ScaffoldState>();
  final TextEditingController _searchController = TextEditingController();
  final Map<String, Future<String>> _eventNameFutures =
      <String, Future<String>>{};
  _ExcuseTab _selectedTab = _ExcuseTab.pending;
  String _searchQuery = '';
  String? _deletingId;
  String? _busyId;
  late final Stream<QuerySnapshot<Map<String, dynamic>>> _cachedLetterStream;
  String get _uid => _auth.currentUser?.uid ?? '';
  String get _selectedStatus => switch (_selectedTab) {
    _ExcuseTab.pending => 'pending',
    _ExcuseTab.accepted => 'accepted',
    _ExcuseTab.rejected => 'rejected',
  };
  Stream<QuerySnapshot<Map<String, dynamic>>> get _letterStream =>
      _cachedLetterStream;
  @override
  void initState() {
    super.initState();
    _cachedLetterStream = _uid.isEmpty
        ? const Stream.empty()
        : _firestore
              .collection('excuseLetters')
              .where('uid', isEqualTo: _uid)
              .atlasSnapshots();
    WidgetsBinding.instance.addObserver(this);
    unawaited(_showSystemBars());
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.resumed) {
      unawaited(_showSystemBars());
    }
  }

  @override
  void didChangeMetrics() {
    super.didChangeMetrics();
    Future<void>.delayed(const Duration(milliseconds: 900), () {
      if (mounted) {
        unawaited(_showSystemBars());
      }
    });
  }

  Future<void> _showSystemBars() async {
    return AtlasOperation.run(() async {
      final atlasAttempt = AtlasOperation.current;

      await SystemChrome.setEnabledSystemUIMode(SystemUiMode.edgeToEdge);
      atlasAttempt?.check();
    });
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    _searchController.dispose();
    SystemChrome.setEnabledSystemUIMode(SystemUiMode.edgeToEdge);
    super.dispose();
  }

  List<QueryDocumentSnapshot<Map<String, dynamic>>> _visibleLetters(
    QuerySnapshot<Map<String, dynamic>> snapshot,
  ) {
    final query = _searchQuery.trim().toLowerCase();
    final letters = snapshot.docs.where((document) {
      final data = document.data();
      if (_text(data['status']).toLowerCase() != _selectedStatus) {
        return false;
      }
      if (query.isEmpty) {
        return true;
      }
      final searchable = <Object?>[
        data['eventName'],
        data['eventId'],
        data['originalFileName'],
      ].map((value) => value?.toString().toLowerCase() ?? '').join(' ');
      return searchable.contains(query);
    }).toList();
    letters.sort((first, second) {
      return _milliseconds(
        second.data()['submittedAt'],
      ).compareTo(_milliseconds(first.data()['submittedAt']));
    });
    return letters;
  }

  Future<String> _eventNameFor(Map<String, dynamic> letter) {
    final storedName = _text(letter['eventName']);
    final eventId = _text(letter['eventId']);
    if (storedName.isNotEmpty && storedName != eventId) {
      return Future<String>.value(storedName);
    }
    if (eventId.isEmpty) {
      return Future<String>.value('Event');
    }
    return _eventNameFutures.putIfAbsent(eventId, () async {
      try {
        final eventSnapshot = await _firestore
            .collection('events')
            .doc(eventId)
            .get(const GetOptions(source: Source.serverAndCache));
        final event = eventSnapshot.data() ?? <String, dynamic>{};
        return _text(
          event['eventName'] ?? event['name'] ?? event['title'],
          fallback: 'Event',
        );
      } on FirebaseException {
        return 'Event';
      }
    });
  }

  Future<bool> _confirm({
    required String title,
    required String message,
    required String label,
    Color color = _primary,
  }) async {
    final atlasAttempt = AtlasOperation.current;

    final result = await showDialog<bool>(
      context: context,
      barrierDismissible: false,
      builder: (dialogContext) => _AtlasMessageDialog(
        icon: AtlasIcons.help_outline_rounded,
        color: color,
        primaryColor: color,
        title: title,
        message: message,
        secondaryLabel: 'CANCEL',
        primaryLabel: label,
        onSecondary: () => Navigator.pop(dialogContext, false),
        onPrimary: () => Navigator.pop(dialogContext, true),
      ),
    );
    atlasAttempt?.check();
    unawaited(_showSystemBars());
    return result == true;
  }

  Future<T> _withLoading<T>(String message, Future<T> Function() work) async {
    final navigator = Navigator.of(context, rootNavigator: true);
    final route = DialogRoute<void>(
      context: context,
      barrierDismissible: false,
      builder: (_) => PopScope(
        canPop: false,
        child: _AtlasMessageDialog(
          icon: AtlasIcons.hourglass_top_rounded,
          color: _primary,
          title: 'Please wait',
          message: message,
          showProgress: true,
        ),
      ),
    );
    unawaited(navigator.push(route));
    try {
      return await work();
    } finally {
      if (route.isActive) {
        navigator.removeRoute(route);
      }
      if (mounted) {
        unawaited(_showSystemBars());
      }
    }
  }

  void _showMessage(String message, {bool isError = false}) {
    if (!mounted) {
      return;
    }
    unawaited(
      showDialog<void>(
        context: context,
        barrierDismissible: false,
        builder: (dialogContext) => _AtlasMessageDialog(
          icon: isError
              ? AtlasIcons.error_outline_rounded
              : AtlasIcons.check_circle_outline_rounded,
          color: isError ? _red : AtlasColors.green,
          title: isError ? 'Something went wrong' : 'Success',
          message: message,
          primaryLabel: 'OK',
          onPrimary: () => Navigator.pop(dialogContext),
        ),
      ).then((_) {
        if (mounted) {
          unawaited(_showSystemBars());
        }
      }),
    );
  }

  Future<void> _confirmDelete(
    QueryDocumentSnapshot<Map<String, dynamic>> document,
  ) async {
    return AtlasOperation.run(() async {
      final atlasAttempt = AtlasOperation.current;

      if (_busyId != null || _deletingId != null) {
        return;
      }
      final name = await _eventNameFor(document.data());
      atlasAttempt?.check();
      if (!mounted) {
        return;
      }
      final yes = await _confirm(
        title: 'Delete request?',
        message: 'Permanently delete your pending excuse letter for $name?',
        label: 'DELETE',
        color: _red,
      );
      atlasAttempt?.check();
      if (!mounted || !yes) {
        return;
      }
      setState(() => _deletingId = document.id);
      try {
        var cleanupPending = false;
        await _withLoading('Deleting your excuse-letter request…', () async {
          cleanupPending =
              await AtlasExcuseService(
                firestore: _firestore,
                auth: _auth,
              ).deletePending(
                document.id,
                expectedStoragePath: document.data()['storagePath'] as String?,
              );
          atlasAttempt?.check();
        });
        atlasAttempt?.check();
        _showMessage(
          cleanupPending
              ? 'Your request was deleted. Its old PDF could not be cleaned up yet.'
              : 'Your excuse-letter request was deleted.',
        );
      } on FirebaseException catch (error) {
        _showMessage(
          error.message ?? 'Unable to delete the request.',
          isError: true,
        );
      } catch (error) {
        _showMessage(
          error is StateError
              ? error.message.toString()
              : 'Unable to delete the request. Please try again.',
          isError: true,
        );
      } finally {
        if (mounted) {
          setState(() => _deletingId = null);
        }
      }
    });
  }

  Future<void> _editFile(
    QueryDocumentSnapshot<Map<String, dynamic>> document,
  ) async {
    return AtlasOperation.run(() async {
      final atlasAttempt = AtlasOperation.current;

      if (_busyId != null || _deletingId != null) {
        return;
      }
      setState(() => _busyId = document.id);
      try {
        final selected = await FilePicker.pickFile(
          type: FileType.custom,
          allowedExtensions: ['pdf'],
        );
        atlasAttempt?.check();
        if (!mounted || selected == null) {
          return;
        }
        final size = await selected.length();
        atlasAttempt?.check();
        if (size != null && (size <= 0 || size > 5 * 1024 * 1024)) {
          throw const FormatException('Choose a PDF no larger than 5 MB.');
        }
        final bytes = await selected.readAsBytes();
        atlasAttempt?.check();
        if (!mounted) {
          return;
        }
        if (bytes.isEmpty || bytes.length > 5 * 1024 * 1024) {
          throw const FormatException('Choose a PDF no larger than 5 MB.');
        }
        if (bytes.length < 5 ||
            ascii.decode(bytes.take(5).toList(), allowInvalid: true) !=
                '%PDF-') {
          throw const FormatException('The selected file is not a valid PDF.');
        }
        final yes = await _confirm(
          title: 'Replace document?',
          message:
              'Replace your submitted document with ${selected.name}? '
              'Your request will remain pending.',
          label: 'REPLACE FILE',
        );
        atlasAttempt?.check();
        if (!mounted || !yes) {
          return;
        }
        var cleanupPending = false;
        await _withLoading('Uploading and replacing your PDF…', () async {
          cleanupPending =
              await AtlasExcuseService(
                firestore: _firestore,
                auth: _auth,
              ).replacePendingFile(
                id: document.id,
                expectedStoragePath: document.data()['storagePath'] as String,
                originalFileName: selected.name,
                bytes: bytes,
              );
          atlasAttempt?.check();
        });
        atlasAttempt?.check();
        _showMessage(
          cleanupPending
              ? 'Your PDF was replaced. The old PDF still needs cleanup. Your request remains pending.'
              : 'Your PDF was replaced. Your request is still pending.',
        );
      } on FormatException catch (error) {
        _showMessage(error.message, isError: true);
      } on FirebaseException catch (error) {
        _showMessage(
          error.message ?? 'Unable to replace the PDF.',
          isError: true,
        );
      } catch (error) {
        _showMessage(
          error is StateError
              ? error.message.toString()
              : 'Unable to replace the PDF. Please try again.',
          isError: true,
        );
      } finally {
        if (mounted) {
          setState(() => _busyId = null);
          unawaited(_showSystemBars());
        }
      }
    });
  }

  Future<void> _viewFile(
    QueryDocumentSnapshot<Map<String, dynamic>> document,
  ) async {
    return AtlasOperation.run(() async {
      final atlasAttempt = AtlasOperation.current;

      if (_busyId != null || _deletingId != null) {
        return;
      }
      setState(() => _busyId = document.id);
      try {
        final file = await AtlasOperation.wait(
          _withLoading('Opening your submitted PDF…', () async {
            final latest = await AtlasOperation.wait(
              document.reference.get(),
              atlasAttempt,
            );
            atlasAttempt?.check();
            final data = latest.data();
            if (data == null || data['uid'] != _uid) {
              throw const FormatException(
                'This request is no longer available.',
              );
            }
            final path = _text(data['storagePath']);
            if (path.isEmpty) {
              throw const FormatException('The document path is missing.');
            }
            final directory = await getTemporaryDirectory();
            atlasAttempt?.check();
            final output = File(
              '${directory.path}/excuse_'
              '${DateTime.now().microsecondsSinceEpoch}.pdf',
            );
            final url = Uri.tryParse(_text(data['downloadUrl']));
            if (url == null ||
                url.scheme != 'https' ||
                url.host != 'firebasestorage.googleapis.com') {
              throw const FormatException(
                'The document download link is invalid.',
              );
            }
            final client = HttpClient()
              ..connectionTimeout = const Duration(seconds: 30);
            try {
              final request = await client.getUrl(url);
              atlasAttempt?.check();
              final response = await request.close().timeout(
                const Duration(seconds: 30),
              );
              atlasAttempt?.check();
              if (response.statusCode != HttpStatus.ok) {
                throw const FormatException('The PDF is no longer available.');
              }
              await response
                  .pipe(output.openWrite())
                  .timeout(const Duration(seconds: 60));
              atlasAttempt?.check();
            } finally {
              client.close(force: true);
            }
            return output;
          }),
          atlasAttempt,
        );
        atlasAttempt?.check();
        if (!mounted) {
          return;
        }
        final result = await OpenFilex.open(file.path, type: 'application/pdf');
        atlasAttempt?.check();
        if (result.type != ResultType.done) {
          _showMessage(
            'Install a PDF viewer to open your document.',
            isError: true,
          );
        }
      } on FormatException catch (error) {
        _showMessage(error.message, isError: true);
      } catch (_) {
        _showMessage(
          'Unable to open your PDF. Please try again.',
          isError: true,
        );
      } finally {
        if (mounted) {
          setState(() => _busyId = null);
          unawaited(_showSystemBars());
        }
      }
    });
  }

  void _openStudentRoute(String route) {
    if (_busyId != null || _deletingId != null) {
      return;
    }
    final navigator = Navigator.of(context);
    if (_scaffoldKey.currentState?.isEndDrawerOpen ?? false) {
      navigator.pop();
    }
    if (route == '/student-excuse-letters') {
      return;
    }
    const routes = {
      '/student-dashboard',
      '/student-events',
      '/student-attendance',
      '/student-account',
      '/offline-attendance',
    };
    if (!routes.contains(route)) {
      return;
    }
    navigator.pushReplacementNamed(route);
  }

  Future<void> _confirmLogout() async {
    return AtlasOperation.run(() async {
      final atlasAttempt = AtlasOperation.current;

      if (_busyId != null || _deletingId != null) {
        return;
      }
      if (_scaffoldKey.currentState?.isEndDrawerOpen ?? false) {
        Navigator.of(context).pop();
      }
      final yes = await _confirm(
        title: 'Log out?',
        message: 'You will need to sign in again to access your account.',
        label: 'LOG OUT',
        color: _red,
      );
      atlasAttempt?.check();
      if (!mounted || !yes) {
        return;
      }
      try {
        await _withLoading('Ending your student session…', _auth.signOut);
        atlasAttempt?.check();
        if (mounted) {
          Navigator.of(context).pushNamedAndRemoveUntil('/login', (_) => false);
        }
      } catch (_) {
        _showMessage('Unable to log out. Please try again.', isError: true);
      }
    });
  }

  @override
  Widget build(BuildContext context) {
    final statusBarHeight = MediaQuery.paddingOf(context).top;
    return AnnotatedRegion<SystemUiOverlayStyle>(
      value: const SystemUiOverlayStyle(
        statusBarColor: Colors.transparent,
        statusBarIconBrightness: Brightness.light,
        statusBarBrightness: Brightness.dark,
        systemNavigationBarColor: Colors.white,
        systemNavigationBarIconBrightness: Brightness.dark,
        systemNavigationBarDividerColor: Colors.transparent,
      ),
      child: Scaffold(
        key: _scaffoldKey,
        backgroundColor: _background,
        resizeToAvoidBottomInset: false,
        extendBody: true,
        endDrawer: _buildSideMenu(),
        onEndDrawerChanged: (opened) {
          if (!opened) {
            unawaited(_showSystemBars());
          }
        },
        body: SafeArea(
          top: false,
          bottom: false,
          child: Stack(
            fit: StackFit.expand,
            children: [
              _buildHeaderBackground(statusBarHeight),
              Positioned.fill(
                top: statusBarHeight + 94,
                bottom: 66,
                child: _buildScrollableContent(),
              ),
              _buildHeaderBranding(statusBarHeight),
            ],
          ),
        ),
        bottomNavigationBar: StudentNavigationInset(
          child: _buildBottomNavigation(),
        ),
      ),
    );
  }

  Widget _buildScrollableContent() {
    return ListView(
      clipBehavior: Clip.hardEdge,
      physics: const AlwaysScrollableScrollPhysics(
        parent: BouncingScrollPhysics(),
      ),
      keyboardDismissBehavior: ScrollViewKeyboardDismissBehavior.onDrag,
      padding: const EdgeInsets.fromLTRB(14, 16, 14, 36),
      children: [_buildManagementPanel()],
    );
  }

  Widget _buildManagementPanel() {
    return Container(
      decoration: BoxDecoration(
        color: Colors.white,
        borderRadius: BorderRadius.circular(20),
        boxShadow: [AtlasShadows.surface],
      ),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Padding(
            padding: const EdgeInsets.fromLTRB(17, 18, 17, 16),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  'MY EXCUSE LETTERS',
                  style: AtlasText.outfit(
                    color: _primary,
                    fontSize: 18,
                    fontWeight: FontWeight.w800,
                    letterSpacing: 0.6,
                  ),
                ),
                const SizedBox(height: 4),
                Text(
                  'Review the status of your submitted requests.',
                  style: AtlasText.poppins(color: _muted, fontSize: 11.5),
                ),
              ],
            ),
          ),
          const Padding(
            padding: EdgeInsets.symmetric(horizontal: 17),
            child: Divider(height: 1, color: AtlasColors.border),
          ),
          _buildSearchBar(),
          _buildTabs(),
          const SizedBox(height: 4),
          _buildLetterStream(),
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
            style: AtlasText.poppins(fontSize: 12.5),
            decoration: InputDecoration(
              hintText: 'Search event or document',
              hintStyle: AtlasText.poppins(
                color: AtlasColors.muted,
                fontSize: 11.5,
              ),
              prefixIcon: const AtlasIcon(
                AtlasIcons.search_rounded,
                color: AtlasColors.blue,
              ),
              suffixIcon: _searchQuery.isEmpty
                  ? null
                  : IconButton(
                      onPressed: () {
                        _searchController.clear();
                        setState(() => _searchQuery = '');
                      },
                      icon: const AtlasIcon(AtlasIcons.close_rounded, size: 20),
                    ),
              filled: true,
              fillColor: Colors.white,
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
      height: 47,
      margin: const EdgeInsets.fromLTRB(14, 12, 14, 0),
      padding: const EdgeInsets.all(5),
      decoration: BoxDecoration(
        color: AtlasColors.blueFill,
        borderRadius: BorderRadius.circular(12),
      ),
      child: Row(
        children: [
          _tab(_ExcuseTab.pending, 'Pending'),
          _tab(_ExcuseTab.accepted, 'Accepted'),
          _tab(_ExcuseTab.rejected, 'Rejected'),
        ],
      ),
    );
  }

  Widget _tab(_ExcuseTab tab, String label) {
    final selected = tab == _selectedTab;
    return Expanded(
      child: InkWell(
        onTap: () => setState(() => _selectedTab = tab),
        borderRadius: BorderRadius.circular(12),
        child: AnimatedContainer(
          duration: const Duration(milliseconds: 180),
          alignment: Alignment.center,
          decoration: BoxDecoration(
            color: selected ? Colors.white : Colors.transparent,
            borderRadius: BorderRadius.circular(12),
          ),
          child: Text(
            label,
            style: AtlasText.outfit(
              color: selected ? _primary : _muted,
              fontSize: 10.5,
              fontWeight: FontWeight.w700,
            ),
          ),
        ),
      ),
    );
  }

  Widget _buildLetterStream() {
    if (_uid.isEmpty) {
      return _messageState(
        AtlasIcons.lock_outline_rounded,
        'Session expired',
        'Log in again to view your excuse letters.',
        _red,
      );
    }
    return StreamBuilder<QuerySnapshot<Map<String, dynamic>>>(
      stream: _letterStream,
      builder: (context, snapshot) {
        if (snapshot.hasError) {
          final error = snapshot.error;
          final message =
              error is FirebaseException && error.code == 'permission-denied'
              ? 'Firestore does not yet allow students to list their own letters.'
              : 'Your excuse letters could not be loaded.';
          return _messageState(
            AtlasIcons.error_outline_rounded,
            'Unable to load requests',
            message,
            _red,
          );
        }
        if (!snapshot.hasData) {
          return const Center(
            child: CircularProgressIndicator(color: _primary),
          );
        }
        final letters = _visibleLetters(snapshot.data!);
        if (letters.isEmpty) {
          return _messageState(
            AtlasIcons.description_outlined,
            _searchQuery.trim().isEmpty
                ? 'No $_selectedStatus requests'
                : 'No matching requests',
            _searchQuery.trim().isEmpty
                ? 'Your requests under this status will appear here.'
                : 'Try a different event or document name.',
            _primary,
          );
        }
        return Padding(
          padding: const EdgeInsets.fromLTRB(14, 12, 14, 34),
          child: Column(
            children: [
              for (var index = 0; index < letters.length; index++) ...[
                _buildRequestCard(letters[index]),
                if (index != letters.length - 1) const SizedBox(height: 13),
              ],
            ],
          ),
        );
      },
    );
  }

  Widget _buildRequestCard(
    QueryDocumentSnapshot<Map<String, dynamic>> document,
  ) {
    final data = document.data();
    final status = _text(data['status'], fallback: 'pending').toLowerCase();
    final color = _statusColor(status);
    final deleting = _deletingId == document.id;
    final busy = _busyId != null || _deletingId != null;
    final reviewReason = (data['reviewNote'] ?? '').toString().trim();
    return Container(
      key: ValueKey(document.id),
      padding: const EdgeInsets.all(16),
      decoration: BoxDecoration(
        color: Colors.white,
        borderRadius: BorderRadius.circular(20),
        boxShadow: [AtlasShadows.accent(_primary)],
      ),
      child: StudentExpandableCard(
        key: ValueKey('excuse-${document.id}'),
        header: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Container(
                  width: 45,
                  height: 45,
                  alignment: Alignment.center,
                  decoration: BoxDecoration(
                    color: AtlasColors.fill(color),
                    borderRadius: BorderRadius.circular(12),
                  ),
                  child: AtlasIcon(
                    AtlasIcons.description_outlined,
                    color: color,
                    size: 23,
                  ),
                ),
                const SizedBox(width: 11),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      FutureBuilder<String>(
                        future: _eventNameFor(data),
                        builder: (context, snapshot) {
                          return Text(
                            snapshot.data ?? 'Loading event…',
                            maxLines: 2,
                            overflow: TextOverflow.ellipsis,
                            style: AtlasText.outfit(
                              color: _primary,
                              fontSize: 15.5,
                              fontWeight: FontWeight.w700,
                            ),
                          );
                        },
                      ),
                      const SizedBox(height: 3),
                      Text(
                        'ID: ${data['eventCode'] ?? 'Not assigned'}',
                        style: AtlasText.poppins(color: _muted, fontSize: 10.5),
                      ),
                    ],
                  ),
                ),
                const SizedBox(width: 8),
                _statusBadge(status, color),
              ],
            ),
            const SizedBox(height: 13),
            const Divider(height: 1, color: AtlasColors.border),
          ],
        ),
        detailsBuilder: (_) => Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            const SizedBox(height: 12),
            _informationRow(
              AtlasIcons.schedule_rounded,
              AtlasColors.blue,
              'SUBMITTED',
              _dateLabel(data['submittedAt']),
            ),
            _informationRow(
              AtlasIcons.picture_as_pdf_outlined,
              AtlasColors.red,
              'DOCUMENT',
              _text(data['originalFileName'], fallback: 'Excuse letter.pdf'),
            ),
            FutureBuilder<String>(
              future: _eventNameFor(data),
              builder: (context, snapshot) => _informationRow(
                AtlasIcons.event_outlined,
                AtlasColors.blue,
                'EVENT',
                snapshot.data ?? 'Loading event…',
              ),
            ),
            for (final item in (data['reviewHistory'] as List? ?? const []))
              if (item is Map &&
                  (item['reason'] ?? '').toString().trim().isNotEmpty)
                _informationRow(
                  AtlasIcons.description_outlined,
                  AtlasColors.red,
                  'PREVIOUS REJECTION REASON',
                  item['reason'].toString(),
                ),
            if (reviewReason.isNotEmpty)
              _informationRow(
                AtlasIcons.description_outlined,
                AtlasColors.red,
                'REASON',
                reviewReason,
              ),
            const SizedBox(height: 8),
            Row(
              children: [
                if (status == 'pending') ...[
                  Expanded(
                    child: _fileButton(
                      AtlasIcons.edit_document,
                      'EDIT FILE',
                      busy ? null : () => _editFile(document),
                    ),
                  ),
                  const SizedBox(width: 10),
                ],
                Expanded(
                  child: _fileButton(
                    AtlasIcons.visibility_outlined,
                    'VIEW LETTER',
                    busy ? null : () => _viewFile(document),
                  ),
                ),
              ],
            ),
            if (status == 'pending') ...[
              const SizedBox(height: 8),
              SizedBox(
                width: double.infinity,
                height: 48,
                child: AtlasActionShell(
                  child: FilledButton.icon(
                    onPressed: busy ? null : () => _confirmDelete(document),
                    style: FilledButton.styleFrom(
                      backgroundColor: _red,
                      foregroundColor: Colors.white,
                      disabledBackgroundColor: _red.withValues(alpha: 0.70),
                      disabledForegroundColor: Colors.white,
                      shape: RoundedRectangleBorder(
                        borderRadius: BorderRadius.circular(12),
                      ),
                    ),
                    icon: deleting
                        ? const SizedBox(
                            width: 17,
                            height: 17,
                            child: CircularProgressIndicator(
                              color: Colors.white,
                              strokeWidth: 2,
                            ),
                          )
                        : const AtlasIcon(
                            AtlasIcons.delete_outline_rounded,
                            size: 19,
                          ),
                    label: Text(
                      deleting ? 'DELETING…' : 'DELETE REQUEST',
                      style: AtlasText.outfit(
                        fontSize: 10.5,
                        fontWeight: FontWeight.w700,
                      ),
                    ),
                  ),
                ),
              ),
            ],
          ],
        ),
      ),
    );
  }

  Widget _fileButton(IconData icon, String label, VoidCallback? onPressed) {
    return SizedBox(
      height: 48,
      child: AtlasActionShell(
        child: FilledButton.icon(
          onPressed: onPressed,
          style: FilledButton.styleFrom(
            backgroundColor: _primary,
            foregroundColor: Colors.white,
            shape: RoundedRectangleBorder(
              borderRadius: BorderRadius.circular(12),
            ),
          ),
          icon: AtlasIcon(icon, size: 17),
          label: Text(
            label,
            style: AtlasText.outfit(
              fontSize: 10.5,
              fontWeight: FontWeight.w700,
            ),
          ),
        ),
      ),
    );
  }

  Widget _informationRow(
    IconData icon,
    Color color,
    String label,
    String value,
  ) {
    return Padding(
      padding: const EdgeInsets.only(bottom: 9),
      child: Row(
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
                    color: _muted,
                    fontSize: 12,
                    fontWeight: FontWeight.w700,
                  ),
                ),
                Text(
                  value,
                  style: AtlasText.poppins(
                    color: AtlasColors.text,
                    fontSize: 12,
                    fontWeight: FontWeight.w600,
                  ),
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }

  Widget _statusBadge(String status, Color color) {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 9, vertical: 5),
      decoration: BoxDecoration(
        color: AtlasColors.fill(color),
        borderRadius: BorderRadius.circular(20),
      ),
      child: Text(
        status.toUpperCase(),
        style: AtlasText.outfit(
          color: AtlasColors.ink(color),
          fontSize: 10.5,
          fontWeight: FontWeight.w800,
        ),
      ),
    );
  }

  Widget _messageState(
    IconData icon,
    String title,
    String message,
    Color color,
  ) {
    return Center(
      child: Padding(
        padding: const EdgeInsets.all(28),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Container(
              width: 66,
              height: 66,
              alignment: Alignment.center,
              decoration: BoxDecoration(
                color: AtlasColors.fill(color),
                borderRadius: BorderRadius.circular(20),
              ),
              child: AtlasIcon(icon, color: color, size: 31),
            ),
            const SizedBox(height: 13),
            Text(
              title,
              textAlign: TextAlign.center,
              style: AtlasText.outfit(
                color: _primary,
                fontSize: 17,
                fontWeight: FontWeight.w700,
              ),
            ),
            const SizedBox(height: 5),
            Text(
              message,
              textAlign: TextAlign.center,
              style: AtlasText.poppins(color: _muted, fontSize: 11),
            ),
          ],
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
          height: statusBarHeight + 275,
          child: const Stack(
            fit: StackFit.expand,
            children: [
              DecoratedBox(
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
                    stops: [0.00, 0.30, 0.42, 0.55, 0.67, 0.78, 0.90, 1.00],
                  ),
                ),
              ),
              CustomPaint(painter: _HoneycombPainter(color: _focusBlue)),
            ],
          ),
        ),
      ),
    );
  }

  Widget _buildHeaderBranding(double statusBarHeight) {
    return Positioned(
      top: statusBarHeight + 20,
      left: 23,
      right: 18,
      child: Row(
        children: [
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  'ATLAS',
                  style: AtlasText.outfit(
                    color: Colors.white,
                    fontSize: 23,
                    fontWeight: FontWeight.w800,
                    letterSpacing: 0.7,
                    height: 1,
                  ),
                ),
                const SizedBox(height: 4),
                Text(
                  'Attendance Tracking, Logging,\n& Analytics System',
                  style: AtlasText.poppins(
                    color: AtlasColors.lightFill,
                    fontSize: 9.5,
                    fontWeight: FontWeight.w500,
                    height: 1.35,
                  ),
                ),
              ],
            ),
          ),
          IconButton(
            tooltip: 'Open menu',
            onPressed: () {
              FocusManager.instance.primaryFocus?.unfocus();
              _scaffoldKey.currentState?.openEndDrawer();
            },
            style: IconButton.styleFrom(
              foregroundColor: Colors.white,
              backgroundColor: Colors.white.withValues(alpha: 0.10),
              side: BorderSide(color: Colors.white.withValues(alpha: 0.16)),
              minimumSize: const Size(42, 42),
              shape: RoundedRectangleBorder(
                borderRadius: BorderRadius.circular(12),
              ),
            ),
            icon: const AtlasIcon(AtlasIcons.menu_rounded, size: 23),
          ),
        ],
      ),
    );
  }

  Widget _buildSideMenu() {
    final statusBarHeight = MediaQuery.paddingOf(context).top;
    return Drawer(
      width: MediaQuery.sizeOf(context).width.clamp(0, 320).toDouble(),
      backgroundColor: Colors.white,
      surfaceTintColor: Colors.transparent,
      shape: const RoundedRectangleBorder(
        borderRadius: BorderRadius.horizontal(left: Radius.circular(24)),
      ),
      child: Column(
        children: [
          Container(
            width: double.infinity,
            padding: EdgeInsets.fromLTRB(22, statusBarHeight + 24, 18, 24),
            decoration: const BoxDecoration(
              color: _primary,
              borderRadius: BorderRadius.only(bottomLeft: Radius.circular(24)),
            ),
            child: Row(
              children: [
                Container(
                  width: 48,
                  height: 48,
                  alignment: Alignment.center,
                  decoration: BoxDecoration(
                    color: Colors.white.withValues(alpha: 0.12),
                    borderRadius: BorderRadius.circular(12),
                    border: Border.all(
                      color: Colors.white.withValues(alpha: 0.16),
                    ),
                  ),
                  child: const AtlasIcon(
                    AtlasIcons.school_outlined,
                    color: Colors.white,
                    size: 25,
                  ),
                ),
                const SizedBox(width: 13),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        'STUDENT',
                        style: AtlasText.outfit(
                          color: Colors.white,
                          fontSize: 15,
                          fontWeight: FontWeight.w700,
                          letterSpacing: 0.6,
                        ),
                      ),
                      const SizedBox(height: 3),
                      Text(
                        'ATLAS student portal',
                        style: AtlasText.poppins(
                          color: AtlasColors.lightFill,
                          fontSize: 11.5,
                          fontWeight: FontWeight.w400,
                        ),
                      ),
                    ],
                  ),
                ),
                IconButton(
                  tooltip: 'Close menu',
                  onPressed: () => Navigator.of(context).pop(),
                  style: IconButton.styleFrom(
                    foregroundColor: Colors.white,
                    backgroundColor: Colors.white.withValues(alpha: 0.12),
                    minimumSize: const Size(42, 42),
                    shape: RoundedRectangleBorder(
                      borderRadius: BorderRadius.circular(12),
                    ),
                  ),
                  icon: const AtlasIcon(AtlasIcons.close_rounded, size: 23),
                ),
              ],
            ),
          ),
          Expanded(
            child: ListView(
              padding: const EdgeInsets.symmetric(vertical: 14),
              children: [
                _drawerItem(
                  icon: AtlasIcons.home_outlined,
                  title: 'Dashboard',
                  subtitle: 'View upcoming and ongoing events',
                  onTap: () => _openStudentRoute('/student-dashboard'),
                ),
                _drawerItem(
                  icon: AtlasIcons.fact_check_outlined,
                  title: 'Attendance',
                  subtitle: 'Review your attendance records',
                  onTap: () => _openStudentRoute('/student-attendance'),
                ),
                _drawerItem(
                  icon: AtlasIcons.description_outlined,
                  title: 'Excuse letters',
                  subtitle: 'View your submitted excuse letters',
                  onTap: () => _openStudentRoute('/student-excuse-letters'),
                ),
                _drawerItem(
                  icon: AtlasIcons.cloud_off_outlined,
                  title: 'Offline attendance',
                  subtitle: 'Submit offline attendance requests',
                  onTap: () => _openStudentRoute('/offline-attendance'),
                ),
                _drawerItem(
                  icon: AtlasIcons.person_outline_rounded,
                  title: 'Account',
                  subtitle: 'View your student profile',
                  onTap: () => _openStudentRoute('/student-account'),
                ),
                const Padding(
                  padding: EdgeInsets.symmetric(horizontal: 18, vertical: 10),
                  child: Divider(height: 1, color: AtlasColors.border),
                ),
                _drawerItem(
                  icon: AtlasIcons.logout_rounded,
                  title: 'Log out',
                  subtitle: 'Return to student login',
                  foregroundColor: AtlasColors.red,
                  backgroundColor: AtlasColors.redFill,
                  onTap: _confirmLogout,
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }

  Widget _drawerItem({
    required IconData icon,
    required String title,
    required String subtitle,
    required VoidCallback onTap,
    Color foregroundColor = _primary,
    Color backgroundColor = AtlasColors.lightFill,
  }) {
    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 4),
      child: Material(
        color: Colors.transparent,
        child: InkWell(
          onTap: onTap,
          borderRadius: BorderRadius.circular(12),
          child: Padding(
            padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 11),
            child: Row(
              children: [
                Container(
                  width: 42,
                  height: 42,
                  alignment: Alignment.center,
                  decoration: BoxDecoration(
                    color: backgroundColor,
                    borderRadius: BorderRadius.circular(12),
                  ),
                  child: AtlasIcon(icon, color: foregroundColor, size: 21),
                ),
                const SizedBox(width: 13),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        title,
                        style: AtlasText.outfit(
                          color: foregroundColor,
                          fontSize: 15.5,
                          fontWeight: FontWeight.w700,
                        ),
                      ),
                      const SizedBox(height: 2),
                      Text(
                        subtitle,
                        style: AtlasText.poppins(color: _muted, fontSize: 11.5),
                      ),
                    ],
                  ),
                ),
                AtlasIcon(
                  AtlasIcons.chevron_right_rounded,
                  color: foregroundColor.withValues(alpha: 0.65),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }

  Widget _buildBottomNavigation() {
    return Container(
      height: 66,
      decoration: BoxDecoration(color: Colors.white),
      child: Row(
        children: [
          _bottomItem(AtlasIcons.home_outlined, 'Home', '/student-dashboard'),
          _bottomItem(AtlasIcons.event_outlined, 'Events', '/student-events'),
          _bottomItem(
            AtlasIcons.fact_check_outlined,
            'Attendance',
            '/student-attendance',
          ),
          _bottomItem(
            AtlasIcons.person_outline_rounded,
            'Account',
            '/student-account',
          ),
        ],
      ),
    );
  }

  Widget _bottomItem(IconData icon, String label, String route) {
    return Expanded(
      child: InkWell(
        onTap: () => _openStudentRoute(route),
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

  static String _text(Object? value, {String fallback = ''}) {
    final text = value?.toString().trim() ?? '';
    return text.isEmpty ? fallback : text;
  }

  static int _milliseconds(Object? value) {
    return value is Timestamp ? value.millisecondsSinceEpoch : 0;
  }

  static String _dateLabel(Object? value) {
    if (value is! Timestamp) {
      return 'Submission date unavailable';
    }
    final date = value.toDate();
    const months = <String>[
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
    final hour = date.hour == 0
        ? 12
        : (date.hour > 12 ? date.hour - 12 : date.hour);
    final minute = date.minute.toString().padLeft(2, '0');
    return '${months[date.month - 1]} ${date.day}, ${date.year} • '
        '$hour:$minute ${date.hour >= 12 ? 'PM' : 'AM'}';
  }

  static Color _statusColor(String status) {
    return switch (status) {
      'accepted' => AtlasColors.green,
      'rejected' => _red,
      _ => AtlasColors.amber,
    };
  }
}

class _HoneycombPainter extends CustomPainter {
  const _HoneycombPainter({required this.color});
  final Color color;
  @override
  void paint(Canvas canvas, Size size) {
    const radius = 18.0;
    final bounds = Offset.zero & size;
    final width = math.sqrt(3) * radius;
    final spacing = radius * 1.5;
    canvas.saveLayer(bounds, Paint());
    final paint = Paint()
      ..style = PaintingStyle.stroke
      ..strokeWidth = 1.05
      ..color = color.withValues(alpha: 0.30);
    var row = 0;
    for (double y = -radius; y <= size.height + radius; y += spacing) {
      final offset = row.isOdd ? width / 2 : 0.0;
      for (double x = -width; x <= size.width + width; x += width) {
        final path = Path();
        for (var side = 0; side < 6; side++) {
          final angle = math.pi / 180 * ((60 * side) - 30);
          final point = Offset(
            x + offset + radius * math.cos(angle),
            y + radius * math.sin(angle),
          );
          side == 0
              ? path.moveTo(point.dx, point.dy)
              : path.lineTo(point.dx, point.dy);
        }
        canvas.drawPath(path..close(), paint);
      }
      row++;
    }
    final horizontalFade = Paint()
      ..blendMode = BlendMode.dstIn
      ..shader = const LinearGradient(
        begin: Alignment.centerLeft,
        end: Alignment.centerRight,
        colors: [
          Color(0x00FFFFFF),
          Color(0x66FFFFFF),
          Color(0xD9FFFFFF),
          Colors.white,
        ],
        stops: [0.0, 0.20, 0.48, 0.72],
      ).createShader(bounds);
    canvas.drawRect(bounds, horizontalFade);
    final verticalFade = Paint()
      ..blendMode = BlendMode.dstIn
      ..shader = const LinearGradient(
        begin: Alignment.topCenter,
        end: Alignment.bottomCenter,
        colors: [Colors.white, Color(0xA6FFFFFF), Color(0x00FFFFFF)],
        stops: [0, 0.62, 1],
      ).createShader(bounds);
    canvas.drawRect(bounds, verticalFade);
    canvas.restore();
  }

  @override
  bool shouldRepaint(covariant _HoneycombPainter oldDelegate) {
    return oldDelegate.color != color;
  }
}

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
    this.showProgress = false,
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
  final bool showProgress;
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
