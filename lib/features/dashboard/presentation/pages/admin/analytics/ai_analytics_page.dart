import 'package:heroicons/heroicons.dart';

import '../../../../../../core/services/atlas_operation.dart';
import '../../../../../../core/theme/atlas_design.dart';
import '../../../widgets/admin_page_shell.dart';

import 'dart:async';

import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:cloud_functions/cloud_functions.dart';
import 'package:firebase_auth/firebase_auth.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

class AiAnalyticsPage extends StatefulWidget {
  const AiAnalyticsPage({super.key});
  @override
  State<AiAnalyticsPage> createState() => _AiAnalyticsPageState();
}

class _AiAnalyticsPageState extends State<AiAnalyticsPage>
    with WidgetsBindingObserver {
  static const Color _primary = AtlasColors.primary;

  static const Color _muted = AtlasColors.muted;

  final TextEditingController _questionController = TextEditingController();
  final ScrollController _messageController = ScrollController();
  final FocusNode _questionFocus = FocusNode();
  final List<_AnalyticsMessage> _messages = <_AnalyticsMessage>[];
  late final FirebaseFunctions _functions;
  final String? _sessionUid = FirebaseAuth.instance.currentUser?.uid;
  final String _sessionToken =
      FirebaseFirestore.instance.collection('ai_analytics_control').doc().id +
      FirebaseFirestore.instance.collection('ai_analytics_control').doc().id;
  final _sessionRef = FirebaseFirestore.instance.doc(
    'ai_analytics_control/session',
  );
  Timer? _sessionTimer;
  StreamSubscription<User?>? _authSubscription;
  StreamSubscription<DocumentSnapshot<Map<String, dynamic>>>?
  _sessionSubscription;
  bool _accessReady = false;
  bool _entering = false;
  bool _foreground = true;
  bool _routeVisible = true;
  Animation<double>? _coverAnimation;
  bool _renewing = false;
  String? _accessError;
  bool get _hasSession =>
      mounted &&
      _foreground &&
      _routeVisible &&
      _accessReady &&
      FirebaseAuth.instance.currentUser?.uid == _sessionUid;
  bool _sending = false;
  bool _loadingHistory = true;
  bool _loadingOlderHistory = false;
  bool _hasMoreHistory = true;
  bool _historyPaginationReady = false;

  final bool _loggingOut = false;

  QueryDocumentSnapshot<Map<String, dynamic>>? _oldestHistoryDocument;
  static const int _historyPageSize = 10;
  static const List<String> _suggestions = <String>[
    'Which events had the highest absence rate?',
    'Compare attendance by year level.',
    'Who has the most service points and why?',
    'Show attendance trends over time.',
  ];
  @override
  void initState() {
    super.initState();
    _functions = FirebaseFunctions.instanceFor(region: 'asia-southeast1');
    _messageController.addListener(_handleHistoryScroll);
    WidgetsBinding.instance.addObserver(this);
    _authSubscription = FirebaseAuth.instance.authStateChanges().listen((user) {
      if (user?.uid != _sessionUid) {
        unawaited(_releaseSession());
        _denySession(
          'Your account changed. Reopen AI Analytics after signing in.',
        );
      }
    });
    unawaited(_enterAnalytics());
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    final animation = ModalRoute.of(context)?.secondaryAnimation;
    if (_coverAnimation != animation) {
      _coverAnimation?.removeStatusListener(_routeVisibilityChanged);
      _coverAnimation = animation;
      _coverAnimation?.addStatusListener(_routeVisibilityChanged);
    }
  }

  void _routeVisibilityChanged(AnimationStatus status) {
    if (status == AnimationStatus.forward ||
        status == AnimationStatus.completed) {
      _routeVisible = false;
      _sessionTimer?.cancel();
      if (mounted) {
        setState(() => _accessReady = false);
      }
      unawaited(_releaseSession());
    } else if (status == AnimationStatus.dismissed) {
      _routeVisible = true;
      unawaited(_enterAnalytics());
    }
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.resumed) {
      _foreground = true;
      unawaited(_enterAnalytics());
    } else if (state == AppLifecycleState.paused ||
        state == AppLifecycleState.detached ||
        state == AppLifecycleState.hidden) {
      _foreground = false;
      _sessionTimer?.cancel();
      if (mounted) {
        setState(() => _accessReady = false);
      }
      unawaited(_releaseSession());
    }
  }

  Future<void> _enterAnalytics() async {
    if (_entering ||
        !_foreground ||
        !_routeVisible ||
        !mounted ||
        _hasSession) {
      return;
    }
    _entering = true;
    setState(() {
      _accessError = null;
      _accessReady = false;
    });
    try {
      if (_sessionUid == null ||
          FirebaseAuth.instance.currentUser?.uid != _sessionUid) {
        throw StateError('Your session expired. Sign in again.');
      }
      final accepted = await FirebaseFirestore.instance.runTransaction<bool>(
        (tx) async {
          final snapshot = await tx.get(_sessionRef);
          final data = snapshot.data();
          final own =
              data?['ownerUid'] == _sessionUid &&
              data?['token'] == _sessionToken;
          final heartbeat = data?['heartbeatAt'];
          final requestUntil = data?['requestUntil'];
          final now = DateTime.now();
          final occupied =
              data?['state'] == 'active' &&
              heartbeat is Timestamp &&
              now.isBefore(heartbeat.toDate().add(const Duration(seconds: 90)));
          final processing =
              requestUntil is Timestamp && now.isBefore(requestUntil.toDate());
          if (!own && (occupied || processing)) {
            return false;
          }
          if (own) {
            tx.update(_sessionRef, {
              'state': 'active',
              'heartbeatAt': FieldValue.serverTimestamp(),
            });
          } else {
            tx.set(_sessionRef, {
              'ownerUid': _sessionUid,
              'token': _sessionToken,
              'state': 'active',
              'heartbeatAt': FieldValue.serverTimestamp(),
              'requestToken': null,
              'requestUntil': null,
            });
          }
          return true;
        },
        timeout: const Duration(seconds: 20),
        maxAttempts: 3,
      );
      if (!mounted ||
          !_foreground ||
          !_routeVisible ||
          FirebaseAuth.instance.currentUser?.uid != _sessionUid) {
        if (accepted) {
          await _releaseSession();
        }
        return;
      }
      if (!accepted) {
        _denySession('AI analytics is busy. An admin is currently using it.');
        return;
      }
      setState(() {
        _accessReady = true;
        _accessError = null;
        _loadingHistory = true;
        _sending = false;
      });
      _sessionTimer?.cancel();
      _sessionTimer = Timer.periodic(
        const Duration(seconds: 25),
        (_) => unawaited(_renewSession()),
      );
      await _sessionSubscription?.cancel();
      if (!_hasSession) {
        return;
      }
      _sessionSubscription = _sessionRef.snapshots().listen(
        (snapshot) {
          final data = snapshot.data();
          if (_hasSession &&
              (data?['ownerUid'] != _sessionUid ||
                  data?['token'] != _sessionToken ||
                  data?['state'] != 'active')) {
            _denySession(
              'AI analytics is busy. An admin is currently using it.',
            );
          }
        },
        onError: (Object error) {
          _denySession(
            'Your AI session could not be checked. Reconnect and try again.',
          );
        },
      );
      await _loadStoredChats();
    } on FirebaseException catch (_) {
      _denySession(
        'Unable to open AI Analytics. Check your connection and access permissions.',
      );
    } catch (error) {
      _denySession(
        error is StateError
            ? error.message.toString()
            : 'Unable to open AI Analytics. Please try again.',
      );
    } finally {
      _entering = false;
    }
  }

  Future<void> _renewSession() async {
    if (!_hasSession || _renewing) {
      return;
    }
    _renewing = true;
    try {
      await FirebaseFirestore.instance.runTransaction<void>(
        (tx) async {
          final snapshot = await tx.get(_sessionRef);
          final data = snapshot.data();
          if (data?['ownerUid'] != _sessionUid ||
              data?['token'] != _sessionToken ||
              data?['state'] != 'active') {
            throw StateError('Session changed');
          }
          tx.update(_sessionRef, {'heartbeatAt': FieldValue.serverTimestamp()});
        },
        timeout: const Duration(seconds: 15),
        maxAttempts: 1,
      );
    } catch (_) {
      _denySession('Your AI session disconnected. Reconnect and try again.');
    } finally {
      _renewing = false;
    }
  }

  Future<void> _releaseSession() async {
    _sessionTimer?.cancel();
    try {
      await FirebaseFirestore.instance.runTransaction<void>(
        (tx) async {
          final snapshot = await tx.get(_sessionRef);
          final data = snapshot.data();
          if (data?['ownerUid'] == _sessionUid &&
              data?['token'] == _sessionToken) {
            tx.update(_sessionRef, {
              'state': 'released',
              'heartbeatAt': FieldValue.serverTimestamp(),
            });
          }
        },
        timeout: const Duration(seconds: 10),
        maxAttempts: 1,
      );
    } catch (_) {
      /* A crashed/disconnected phone releases through lease expiry. */
    }
  }

  void _denySession(String message) {
    _sessionTimer?.cancel();
    if (!mounted) {
      return;
    }
    setState(() {
      _accessReady = false;
      _accessError = message;
      _messages.clear();
      _historyPaginationReady = false;
    });
  }

  Widget _accessState() => Center(
    child: Padding(
      padding: const EdgeInsets.all(24),
      child: _accessError == null
          ? const CircularProgressIndicator(color: _primary)
          : AtlasFeedback(
              floating: false,
              icon: AtlasIcons.error_outline_rounded,
              color: AtlasColors.red,
              title: _accessError!.startsWith('AI analytics is busy')
                  ? 'AI analytics is busy'
                  : 'Unable to open AI Analytics',
              message: _accessError!.startsWith('AI analytics is busy')
                  ? 'An admin is currently using it.'
                  : _accessError!,
              primaryLabel: 'TRY AGAIN',
              onPrimary: () => unawaited(_enterAnalytics()),
            ),
    ),
  );

  void _handleHistoryScroll() {
    if (!_hasSession ||
        !_messageController.hasClients ||
        _messageController.position.pixels > 160 ||
        _loadingHistory ||
        _loadingOlderHistory ||
        !_historyPaginationReady ||
        !_hasMoreHistory) {
      return;
    }
    unawaited(_loadOlderChats());
  }

  Future<void> _loadStoredChats() async {
    if (!_hasSession) {
      return;
    }
    return AtlasOperation.run(() async {
      final atlasAttempt = AtlasOperation.current;

      final uid = FirebaseAuth.instance.currentUser?.uid;
      if (uid == null || uid.isEmpty) {
        if (!_hasSession) {
          return;
        }
        setState(() {
          _loadingHistory = false;
          _addWelcomeMessage();
        });
        return;
      }
      try {
        final snapshot = await AtlasOperation.wait(
          FirebaseFirestore.instance
              .collection('ai_analytics_chats')
              .doc(uid)
              .collection('messages')
              .orderBy('createdAt', descending: true)
              .limit(_historyPageSize)
              .get(const GetOptions(source: Source.serverAndCache)),
          atlasAttempt,
        );
        atlasAttempt?.check();
        final loaded = _messagesFromDocuments(snapshot.docs.reversed);
        if (!_hasSession) {
          return;
        }
        setState(() {
          _oldestHistoryDocument = snapshot.docs.isEmpty
              ? null
              : snapshot.docs.last;
          _hasMoreHistory = snapshot.docs.length == _historyPageSize;
          _messages
            ..clear()
            ..addAll(loaded);
          if (_messages.isEmpty) {
            _addWelcomeMessage();
          }
          _loadingHistory = false;
        });
        _scrollToBottom(jump: true);
        WidgetsBinding.instance.addPostFrameCallback((_) {
          if (_hasSession) {
            _historyPaginationReady = true;
          }
        });
      } on FirebaseException catch (error) {
        if (!_hasSession) {
          return;
        }
        atlasAttempt?.check();
        setState(() {
          _loadingHistory = false;
          _addWelcomeMessage();
          atlasAttempt?.check();
          _messages.add(
            _AnalyticsMessage(
              role: _MessageRole.assistant,
              text: error.code == 'permission-denied'
                  ? 'Your saved conversations could not be opened because '
                        'chat-history access has not been allowed yet.'
                  : 'Your previous conversations could not be loaded.',
              isError: true,
            ),
          );
        });
      }
    });
  }

  Future<void> _loadOlderChats() async {
    if (!_hasSession) {
      return;
    }
    return AtlasOperation.run(() async {
      final atlasAttempt = AtlasOperation.current;

      final uid = FirebaseAuth.instance.currentUser?.uid;
      final cursor = _oldestHistoryDocument;
      if (uid == null || uid.isEmpty || cursor == null) {
        _hasMoreHistory = false;
        return;
      }
      setState(() => _loadingOlderHistory = true);
      final previousExtent = _messageController.hasClients
          ? _messageController.position.maxScrollExtent
          : 0.0;
      try {
        final snapshot = await AtlasOperation.wait(
          FirebaseFirestore.instance
              .collection('ai_analytics_chats')
              .doc(uid)
              .collection('messages')
              .orderBy('createdAt', descending: true)
              .startAfterDocument(cursor)
              .limit(_historyPageSize)
              .get(const GetOptions(source: Source.serverAndCache)),
          atlasAttempt,
        );
        atlasAttempt?.check();
        final olderMessages = _messagesFromDocuments(snapshot.docs.reversed);
        if (!_hasSession) {
          return;
        }
        setState(() {
          if (snapshot.docs.isNotEmpty) {
            _oldestHistoryDocument = snapshot.docs.last;
            _messages.insertAll(0, olderMessages);
          }
          _hasMoreHistory = snapshot.docs.length == _historyPageSize;
          _loadingOlderHistory = false;
        });
        WidgetsBinding.instance.addPostFrameCallback((_) {
          if (!_hasSession || !_messageController.hasClients) {
            return;
          }
          final addedExtent =
              _messageController.position.maxScrollExtent - previousExtent;
          _messageController.jumpTo(
            (_messageController.position.pixels + addedExtent)
                .clamp(
                  _messageController.position.minScrollExtent,
                  _messageController.position.maxScrollExtent,
                )
                .toDouble(),
          );
        });
      } catch (_) {
        if (_hasSession) {
          setState(() => _loadingOlderHistory = false);
        }
      }
    });
  }

  List<_AnalyticsMessage> _messagesFromDocuments(
    Iterable<QueryDocumentSnapshot<Map<String, dynamic>>> documents,
  ) {
    final loaded = <_AnalyticsMessage>[];
    for (final document in documents) {
      final data = document.data();
      final question = data['question']?.toString().trim() ?? '';
      final answer = _plainChatText(data['answer']?.toString() ?? '');
      final tables = _AnalyticsTable.fromList(data['tables']);
      final counts = data['recordCount'] is Map
          ? Map<String, dynamic>.from(data['recordCount'] as Map)
          : <String, dynamic>{};
      final recordTotal = counts.values.fold<int>(
        0,
        (total, value) => total + (value is num ? value.toInt() : 0),
      );
      if (question.isNotEmpty) {
        loaded.add(_AnalyticsMessage(role: _MessageRole.user, text: question));
      }
      if (answer.isNotEmpty) {
        loaded.add(
          _AnalyticsMessage(
            role: _MessageRole.assistant,
            text: answer,
            tables: tables,
            metadata: recordTotal > 0
                ? '$recordTotal database records analyzed'
                : null,
          ),
        );
      }
    }
    return loaded;
  }

  void _addWelcomeMessage() {
    _messages.add(
      const _AnalyticsMessage(
        role: _MessageRole.assistant,
        text:
            'Ask me about ATLAS attendance analytics, including students, '
            'events, service points, comparisons, trends, and patterns.',
      ),
    );
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    _coverAnimation?.removeStatusListener(_routeVisibilityChanged);
    _foreground = false;
    _sessionTimer?.cancel();
    unawaited(_sessionSubscription?.cancel());
    unawaited(_authSubscription?.cancel());
    unawaited(_releaseSession());
    _questionController.dispose();
    _messageController.removeListener(_handleHistoryScroll);
    _messageController.dispose();
    _questionFocus.dispose();
    super.dispose();
  }

  Future<void> _sendQuestion([String? suggestedQuestion]) async {
    return AtlasOperation.run(() async {
      final atlasAttempt = AtlasOperation.current;

      final question = (suggestedQuestion ?? _questionController.text).trim();
      if (!_hasSession || _sending || _loadingHistory || question.isEmpty) {
        return;
      }
      final history = _messages
          .where((message) => !message.isError)
          .map(
            (message) => <String, String>{
              'role': message.role == _MessageRole.user ? 'user' : 'assistant',
              'text': message.text,
            },
          )
          .toList();
      FocusManager.instance.primaryFocus?.unfocus();
      _questionController.clear();
      atlasAttempt?.check();
      setState(() {
        _sending = true;
        atlasAttempt?.check();
        _messages.add(
          _AnalyticsMessage(role: _MessageRole.user, text: question),
        );
      });
      _scrollToBottom();
      try {
        final callable = _functions.httpsCallable(
          'askAiAnalytics',
          options: HttpsCallableOptions(timeout: const Duration(seconds: 120)),
        );
        final result = await callable.call(<String, Object>{
          'sessionToken': _sessionToken,
          'question': question,
          'history': history.length > 8
              ? history.sublist(history.length - 8)
              : history,
        });
        atlasAttempt?.check();
        final data = Map<String, dynamic>.from(result.data as Map);
        final answer = _plainChatText(data['answer']?.toString() ?? '');
        final tables = _AnalyticsTable.fromList(data['tables']);
        if (answer.isEmpty) {
          throw const FormatException('The AI returned an empty answer.');
        }
        final counts = data['recordCount'] is Map
            ? Map<String, dynamic>.from(data['recordCount'] as Map)
            : <String, dynamic>{};
        final totalRecords = counts.values.fold<int>(
          0,
          (total, value) => total + (value is num ? value.toInt() : 0),
        );
        if (!_hasSession) {
          return;
        }
        atlasAttempt?.check();
        setState(() {
          atlasAttempt?.check();
          _messages.add(
            _AnalyticsMessage(
              role: _MessageRole.assistant,
              text: answer,
              tables: tables,
              metadata: totalRecords > 0
                  ? '$totalRecords database records analyzed'
                  : null,
            ),
          );
        });
      } on FirebaseFunctionsException catch (error) {
        if (error.code == 'failed-precondition') {
          _denySession(
            error.message ?? 'Your AI session expired. Reopen the page.',
          );
          return;
        }
        if (!_hasSession) {
          return;
        }
        atlasAttempt?.check();
        setState(() {
          atlasAttempt?.check();
          _messages.add(
            _AnalyticsMessage(
              role: _MessageRole.assistant,
              text: _functionError(error),
              isError: true,
            ),
          );
        });
      } catch (_) {
        if (!_hasSession) {
          return;
        }
        atlasAttempt?.check();
        setState(() {
          atlasAttempt?.check();
          _messages.add(
            const _AnalyticsMessage(
              role: _MessageRole.assistant,
              text: 'ATLAS could not complete the analysis. Please try again.',
              isError: true,
            ),
          );
        });
      } finally {
        if (_hasSession) {
          setState(() => _sending = false);
          _scrollToBottom();
        }
      }
    });
  }

  String _functionError(FirebaseFunctionsException error) {
    switch (error.code) {
      case 'unauthenticated':
        return 'Your session expired. Sign in again to use AI Analytics.';
      case 'permission-denied':
        return 'Your account does not have permission to use AI Analytics.';
      case 'unavailable':
        return error.message ??
            'The AI service or internet connection is unavailable.';
      case 'deadline-exceeded':
        return 'The analysis took too long. Try a narrower question.';
      case 'resource-exhausted':
        return 'The AI request limit was reached. Please try again later.';
      default:
        return error.message ??
            'ATLAS could not complete the analysis. Please try again.';
    }
  }

  String _plainChatText(String value) {
    return value
        .replaceAll('*', '')
        .replaceAll(RegExp(r'^\s*#{1,6}\s*', multiLine: true), '')
        .replaceAll(RegExp(r'^\s*[-•]\s+', multiLine: true), '')
        .replaceAll(RegExp(r'^\s*\d+[.)]\s+', multiLine: true), '')
        .trim();
  }

  void _scrollToBottom({bool jump = false}) {
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!_messageController.hasClients) {
        return;
      }
      if (jump) {
        _messageController.jumpTo(_messageController.position.maxScrollExtent);
      } else {
        unawaited(
          _messageController.animateTo(
            _messageController.position.maxScrollExtent,
            duration: const Duration(milliseconds: 320),
            curve: Curves.easeOut,
          ),
        );
      }
    });
  }

  @override
  Widget build(BuildContext context) {
    return AdminPageShell(
      title: 'AI ANALYTICS',
      showHeaderPattern: false,
      currentPage: AdminPrimaryPage.analytics,
      navigationEnabled: !(_loggingOut),
      child: Stack(
        fit: StackFit.expand,
        children: [
          Positioned.fill(
            child: _accessReady ? _buildConversation() : _accessState(),
          ),
        ],
      ),
    );
  }

  Widget _buildConversation() {
    return Container(
      color: AtlasColors.background,
      child: Column(
        children: <Widget>[
          Expanded(child: _buildMessages()),
          _buildComposer(),
        ],
      ),
    );
  }

  Widget _buildMessages() {
    if (_loadingHistory) {
      return Center(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: <Widget>[
            const SizedBox(
              width: 27,
              height: 27,
              child: CircularProgressIndicator(
                color: _primary,
                strokeWidth: 2.4,
              ),
            ),
            const SizedBox(height: 11),
            Text(
              'Loading previous conversations…',
              style: AtlasText.poppins(color: _muted, fontSize: 11.5),
            ),
          ],
        ),
      );
    }
    final leadingItems = _loadingOlderHistory ? 1 : 0;
    return ListView.builder(
      controller: _messageController,
      keyboardDismissBehavior: ScrollViewKeyboardDismissBehavior.onDrag,
      physics: const ClampingScrollPhysics(),
      padding: const EdgeInsets.fromLTRB(14, 17, 14, 15),
      itemCount: leadingItems + _messages.length + (_sending ? 1 : 0),
      itemBuilder: (context, index) {
        if (_loadingOlderHistory && index == 0) {
          return const Padding(
            padding: EdgeInsets.only(bottom: 12),
            child: Center(
              child: SizedBox(
                width: 22,
                height: 22,
                child: CircularProgressIndicator(
                  color: _primary,
                  strokeWidth: 2.2,
                ),
              ),
            ),
          );
        }
        final messageIndex = index - leadingItems;
        if (_sending && messageIndex == _messages.length) {
          return const _TypingBubble();
        }
        final message = _messages[messageIndex];
        return Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: <Widget>[
            _MessageBubble(message: message),
            if (messageIndex == 0 && _messages.length == 1) _buildSuggestions(),
            const SizedBox(height: 12),
          ],
        );
      },
    );
  }

  Widget _buildSuggestions() {
    return Padding(
      padding: const EdgeInsets.only(top: 13),
      child: Wrap(
        spacing: 8,
        runSpacing: 8,
        children: _suggestions.map((suggestion) {
          return ActionChip(
            onPressed: _sending ? null : () => _sendQuestion(suggestion),
            backgroundColor: AtlasColors.lightFill,
            side: BorderSide.none,
            shape: RoundedRectangleBorder(
              borderRadius: BorderRadius.circular(12),
            ),
            label: Text(
              suggestion,
              style: AtlasText.poppins(
                color: _primary,
                fontSize: 10.5,
                fontWeight: FontWeight.w500,
              ),
            ),
          );
        }).toList(),
      ),
    );
  }

  Widget _buildComposer() {
    return SafeArea(
      top: false,
      bottom: false,
      child: Container(
        padding: const EdgeInsets.fromLTRB(12, 9, 12, 10),
        decoration: const BoxDecoration(color: Colors.white),
        child: Row(
          crossAxisAlignment: CrossAxisAlignment.end,
          children: <Widget>[
            Expanded(
              child: AtlasFieldShell(
                child: TextField(
                  controller: _questionController,
                  focusNode: _questionFocus,
                  enabled: !_sending && !_loadingHistory,
                  minLines: 1,
                  maxLines: 5,
                  maxLength: 1200,
                  textCapitalization: TextCapitalization.sentences,
                  keyboardType: TextInputType.multiline,
                  textInputAction: TextInputAction.newline,
                  style: AtlasText.poppins(
                    color: AtlasColors.text,
                    fontSize: 12.5,
                  ),
                  decoration: InputDecoration(
                    counterText: '',
                    hintText: 'Ask about attendance, students, or events…',
                    hintStyle: AtlasText.poppins(
                      color: AtlasColors.muted,
                      fontSize: 12,
                    ),
                    filled: true,
                    fillColor: Colors.white,
                    contentPadding: const EdgeInsets.symmetric(
                      horizontal: 15,
                      vertical: 13,
                    ),
                    enabledBorder: OutlineInputBorder(
                      borderRadius: BorderRadius.circular(20),
                      borderSide: const BorderSide(
                        color: AtlasColors.lightBlue,
                        width: 1,
                      ),
                    ),
                    focusedBorder: OutlineInputBorder(
                      borderRadius: BorderRadius.circular(12),
                      borderSide: const BorderSide(
                        color: AtlasColors.lightBlue,
                        width: 1.6,
                      ),
                    ),
                    disabledBorder: OutlineInputBorder(
                      borderRadius: BorderRadius.circular(20),
                      borderSide: const BorderSide(
                        color: AtlasColors.lightBlue,
                        width: 1,
                      ),
                    ),
                  ),
                ),
              ),
            ),
            const SizedBox(width: 9),
            SizedBox(
              width: 46,
              height: 48,
              child: AtlasActionShell(
                child: FilledButton(
                  onPressed: _sending || _loadingHistory ? null : _sendQuestion,
                  style: FilledButton.styleFrom(
                    backgroundColor: Colors.white,
                    foregroundColor: _primary,
                    disabledBackgroundColor: Colors.white,
                    disabledForegroundColor: _primary.withValues(alpha: 0.4),
                    padding: EdgeInsets.zero,
                    shape: RoundedRectangleBorder(
                      borderRadius: BorderRadius.circular(20),
                    ),
                  ),
                  child: const HeroIcon(
                    HeroIcons.paperAirplane,
                    style: HeroIconStyle.solid,
                    color: AtlasColors.primary,
                    size: 21,
                  ),
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }
}

enum _MessageRole { user, assistant }

class _AnalyticsMessage {
  const _AnalyticsMessage({
    required this.role,
    required this.text,
    this.metadata,
    this.tables = const <_AnalyticsTable>[],
    this.isError = false,
  });
  final _MessageRole role;
  final String text;
  final String? metadata;
  final List<_AnalyticsTable> tables;
  final bool isError;
}

class _AnalyticsTable {
  const _AnalyticsTable({
    required this.title,
    required this.columns,
    required this.rows,
  });
  final String title;
  final List<String> columns;
  final List<List<String>> rows;
  static List<_AnalyticsTable> fromList(Object? value) {
    if (value is! List) {
      return const <_AnalyticsTable>[];
    }
    final tables = <_AnalyticsTable>[];
    for (final item in value) {
      if (item is! Map) {
        continue;
      }
      final data = Map<String, dynamic>.from(item);
      final columns = data['columns'] is List
          ? (data['columns'] as List)
                .map((column) => column.toString())
                .toList()
          : <String>[];
      final rows = <List<String>>[];
      if (data['rows'] is List) {
        for (final row in data['rows'] as List) {
          if (row is List) {
            rows.add(row.map((cell) => cell.toString()).toList());
          } else if (row is Map && row['cells'] is List) {
            rows.add(
              (row['cells'] as List).map((cell) => cell.toString()).toList(),
            );
          }
        }
      }
      if (columns.isNotEmpty) {
        tables.add(
          _AnalyticsTable(
            title: data['title']?.toString() ?? 'Results',
            columns: columns,
            rows: rows,
          ),
        );
      }
    }
    return tables;
  }
}

class _MessageBubble extends StatelessWidget {
  const _MessageBubble({required this.message});
  final _AnalyticsMessage message;
  Future<void> _copyMessage(BuildContext context) async {
    return AtlasOperation.run(() async {
      final atlasAttempt = AtlasOperation.current;

      await Clipboard.setData(ClipboardData(text: message.text));
      atlasAttempt?.check();
      if (!context.mounted) {
        return;
      }
      unawaited(
        showDialog<void>(
          context: context,
          barrierDismissible: false,
          barrierColor: Colors.transparent,
          builder: (_) => Center(
            child: Material(
              color: Colors.transparent,
              child: Container(
                padding: const EdgeInsets.symmetric(
                  horizontal: 24,
                  vertical: 13,
                ),
                decoration: BoxDecoration(
                  color: AtlasColors.green,
                  borderRadius: BorderRadius.circular(12),
                  boxShadow: <BoxShadow>[AtlasShadows.surface],
                ),
                child: Text(
                  'Copied!',
                  style: AtlasText.poppins(
                    color: Colors.white,
                    fontSize: 13,
                    fontWeight: FontWeight.w600,
                  ),
                ),
              ),
            ),
          ),
        ),
      );
      await Future<void>.delayed(const Duration(seconds: 1));
      atlasAttempt?.check();
      if (context.mounted &&
          Navigator.of(context, rootNavigator: true).canPop()) {
        Navigator.of(context, rootNavigator: true).pop();
      }
    });
  }

  @override
  Widget build(BuildContext context) {
    const primary = AtlasColors.primary;
    const red = AtlasColors.red;
    final user = message.role == _MessageRole.user;
    final hasVisualizations = message.tables.isNotEmpty;
    final bubbleColor = message.isError
        ? AtlasColors.redFill
        : user
        ? primary
        : AtlasColors.lightFill;
    final textColor = message.isError
        ? red
        : user
        ? Colors.white
        : AtlasColors.text;
    return Align(
      alignment: user ? Alignment.centerRight : Alignment.centerLeft,
      child: ConstrainedBox(
        constraints: BoxConstraints(
          maxWidth:
              MediaQuery.sizeOf(context).width *
              (hasVisualizations && !user ? 0.90 : 0.76),
        ),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: <Widget>[
            if (!user) ...<Widget>[
              Container(
                width: 34,
                height: 34,
                alignment: Alignment.center,
                decoration: BoxDecoration(
                  color: message.isError
                      ? red.withValues(alpha: 0.10)
                      : AtlasColors.lightFill,
                  borderRadius: BorderRadius.circular(12),
                ),
                child: AtlasIcon(
                  message.isError
                      ? AtlasIcons.error_outline_rounded
                      : AtlasIcons.auto_awesome_rounded,
                  color: message.isError ? red : primary,
                  size: 18,
                ),
              ),
              const SizedBox(width: 8),
            ],
            Flexible(
              child: Container(
                padding: const EdgeInsets.fromLTRB(14, 11, 14, 11),
                decoration: BoxDecoration(
                  color: bubbleColor,
                  borderRadius: BorderRadius.only(
                    topLeft: Radius.circular(user ? 17 : 5),
                    topRight: Radius.circular(user ? 5 : 17),
                    bottomLeft: const Radius.circular(17),
                    bottomRight: const Radius.circular(17),
                  ),
                ),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: <Widget>[
                    SelectableText(
                      message.text,
                      style: AtlasText.poppins(
                        color: textColor,
                        fontSize: 12,
                        height: 1.52,
                      ),
                    ),
                    for (final table in message.tables) ...<Widget>[
                      const SizedBox(height: 14),
                      _AnalyticsTableView(table: table),
                    ],
                    if (message.metadata != null) ...<Widget>[
                      const SizedBox(height: 8),
                      Text(
                        message.metadata!,
                        style: AtlasText.poppins(
                          color: user ? Colors.white70 : AtlasColors.muted,
                          fontSize: 9.5,
                          fontWeight: FontWeight.w500,
                        ),
                      ),
                    ],
                    const SizedBox(height: 5),
                    Align(
                      alignment: Alignment.centerRight,
                      child: Tooltip(
                        message: 'Copy message',
                        child: InkWell(
                          onTap: () => _copyMessage(context),
                          borderRadius: BorderRadius.circular(8),
                          child: Padding(
                            padding: const EdgeInsets.all(5),
                            child: AtlasIcon(
                              AtlasIcons.copy_rounded,
                              size: 16,
                              color: user
                                  ? Colors.white.withValues(alpha: 0.82)
                                  : message.isError
                                  ? red
                                  : primary.withValues(alpha: 0.72),
                            ),
                          ),
                        ),
                      ),
                    ),
                  ],
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }
}

class _AnalyticsTableView extends StatelessWidget {
  const _AnalyticsTableView({required this.table});
  final _AnalyticsTable table;
  @override
  Widget build(BuildContext context) {
    return Container(
      width: double.infinity,
      padding: const EdgeInsets.fromLTRB(12, 13, 12, 8),
      decoration: BoxDecoration(
        color: Colors.white,
        borderRadius: BorderRadius.circular(12),
        boxShadow: <BoxShadow>[AtlasShadows.focus],
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: <Widget>[
          Text(
            table.title,
            style: AtlasText.outfit(
              color: AtlasColors.primary,
              fontSize: 13.5,
              fontWeight: FontWeight.w700,
            ),
          ),
          const SizedBox(height: 8),
          SingleChildScrollView(
            scrollDirection: Axis.horizontal,
            child: DataTable(
              headingRowHeight: 42,
              dataRowMinHeight: 42,
              dataRowMaxHeight: 58,
              horizontalMargin: 10,
              columnSpacing: 20,
              headingRowColor: WidgetStatePropertyAll<Color>(
                AtlasColors.lightBlue.withValues(alpha: 0.14),
              ),
              columns: table.columns
                  .map(
                    (column) => DataColumn(
                      label: Text(
                        column,
                        style: AtlasText.outfit(
                          color: AtlasColors.primary,
                          fontSize: 11,
                          fontWeight: FontWeight.w700,
                        ),
                      ),
                    ),
                  )
                  .toList(),
              rows: table.rows
                  .map(
                    (row) => DataRow(
                      cells: List<DataCell>.generate(
                        table.columns.length,
                        (index) => DataCell(
                          Text(
                            index < row.length ? row[index] : '',
                            style: AtlasText.poppins(
                              color: AtlasColors.text,
                              fontSize: 10.5,
                            ),
                          ),
                        ),
                      ),
                    ),
                  )
                  .toList(),
            ),
          ),
        ],
      ),
    );
  }
}

class _TypingBubble extends StatelessWidget {
  const _TypingBubble();
  @override
  Widget build(BuildContext context) {
    return Align(
      alignment: Alignment.centerLeft,
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: <Widget>[
          Container(
            width: 34,
            height: 34,
            alignment: Alignment.center,
            decoration: BoxDecoration(
              color: AtlasColors.lightFill,
              borderRadius: BorderRadius.circular(12),
            ),
            child: const AtlasIcon(
              AtlasIcons.auto_awesome_rounded,
              color: AtlasColors.primary,
              size: 18,
            ),
          ),
          const SizedBox(width: 8),
          Container(
            padding: const EdgeInsets.symmetric(horizontal: 15, vertical: 13),
            decoration: BoxDecoration(
              color: AtlasColors.lightFill,
              borderRadius: const BorderRadius.only(
                topLeft: Radius.circular(5),
                topRight: Radius.circular(17),
                bottomLeft: Radius.circular(17),
                bottomRight: Radius.circular(17),
              ),
            ),
            child: const SizedBox(
              width: 19,
              height: 19,
              child: CircularProgressIndicator(
                color: AtlasColors.primary,
                strokeWidth: 2.2,
              ),
            ),
          ),
        ],
      ),
    );
  }
}
