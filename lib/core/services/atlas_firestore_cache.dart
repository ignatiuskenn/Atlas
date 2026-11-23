import 'dart:async';

import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:firebase_auth/firebase_auth.dart';

/// Shares live listeners and their latest snapshot within one signed-in session.
/// Firestore's disk cache remains the authoritative offline cache; removals and
/// updates arrive through the same live query, rather than timestamp polling.
class AtlasFirestoreCache {
  AtlasFirestoreCache._() {
    FirebaseAuth.instance.authStateChanges().listen((user) {
      if (_uid != user?.uid) {
        _uid = user?.uid;
        for (final entry in _entries.values) {
          entry.close();
        }
        _entries.clear();
      }
    });
    _uid = FirebaseAuth.instance.currentUser?.uid;
  }

  static final instance = AtlasFirestoreCache._();
  final Map<Object, _SharedSnapshot<dynamic>> _entries = {};
  String? _uid;

  Stream<T> watch<T>(Object key, Stream<T> Function() source) {
    final entry = _entries.putIfAbsent(
      key,
      () => _SharedSnapshot<T>(source, () => _entries.remove(key)),
    );
    return entry.stream.cast<T>();
  }
}

class _SharedSnapshot<T> {
  _SharedSnapshot(this.source, this.onIdle);
  final Stream<T> Function() source;
  final void Function() onIdle;
  final Set<StreamController<T>> _listeners = {};
  StreamSubscription<T>? _subscription;
  Timer? _idleTimer;
  T? _latest;
  bool _hasLatest = false;
  bool _closed = false;

  Stream<T> get stream => _ReplayStream<T>(this);

  Stream<T> _createListenerStream() {
    late StreamController<T> controller;
    controller = StreamController<T>(
      onListen: () {
        if (_closed) {
          unawaited(controller.close());
          return;
        }
        _idleTimer?.cancel();
        _listeners.add(controller);
        if (_hasLatest) {
          controller.add(_latest as T);
        }
        _subscription ??= source().listen(
          (value) {
            _latest = value;
            _hasLatest = true;
            for (final listener in _listeners.toList()) {
              listener.add(value);
            }
          },
          onError: (Object error, StackTrace trace) {
            // Never replay a previously authorized snapshot after access fails.
            _latest = null;
            _hasLatest = false;
            for (final listener in _listeners.toList()) {
              listener.addError(error, trace);
            }
            unawaited(_subscription?.cancel());
            _subscription = null;
          },
        );
      },
      onCancel: () {
        _listeners.remove(controller);
        if (_listeners.isEmpty && !_closed) {
          // Brief navigation reuse, without leaving unused queries active.
          _idleTimer = Timer(const Duration(seconds: 30), () {
            close();
            onIdle();
          });
        }
      },
    );
    return controller.stream;
  }

  void close() {
    _closed = true;
    _idleTimer?.cancel();
    unawaited(_subscription?.cancel());
    for (final listener in _listeners.toList()) {
      unawaited(listener.close());
    }
    _listeners.clear();
    _latest = null;
    _hasLatest = false;
  }
}

extension AtlasQueryCache<T> on Query<T> {
  Stream<QuerySnapshot<T>> atlasSnapshots() =>
      AtlasFirestoreCache.instance.watch(this, () => snapshots());
}

extension AtlasDocumentCache<T> on DocumentReference<T> {
  Stream<DocumentSnapshot<T>> atlasSnapshots() =>
      AtlasFirestoreCache.instance.watch(this, () => snapshots());
}

/// Each listen creates an independent subscription and replays the last value.
/// Unlike a stored single-subscription controller, this supports tab revisits.
class _ReplayStream<T> extends Stream<T> {
  _ReplayStream(this.entry);
  final _SharedSnapshot<T> entry;

  @override
  bool get isBroadcast => true;

  @override
  StreamSubscription<T> listen(
    void Function(T)? onData, {
    Function? onError,
    void Function()? onDone,
    bool? cancelOnError,
  }) => entry._createListenerStream().listen(
    onData,
    onError: onError,
    onDone: onDone,
    cancelOnError: cancelOnError,
  );
}
