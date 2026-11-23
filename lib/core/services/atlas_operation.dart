import 'dart:async';

class AtlasProgress {
  const AtlasProgress(this.message, this.fraction, {this.title});
  final String message;
  final double? fraction;
  final String? title;
}

class AtlasCancelled implements Exception {
  const AtlasCancelled();
  @override
  String toString() =>
      'Cancelled. Remaining steps were stopped; already saved changes remain.';
}

class AtlasAttempt {
  bool _cancelled = false;
  String? title;
  final _signal = Completer<void>();
  final _hooks = <void Function()>[];
  bool get isCancelled => _cancelled;
  Future<void> get whenCancelled => _signal.future;
  void check() {
    if (_cancelled) {
      throw const AtlasCancelled();
    }
  }

  void onCancel(void Function() hook) {
    if (_cancelled) {
      hook();
    } else {
      _hooks.add(hook);
    }
  }

  void cancel() {
    if (_cancelled) {
      return;
    }
    _cancelled = true;
    _signal.complete();
    for (final hook in [..._hooks]) {
      try {
        hook();
      } catch (_) {}
    }
    _hooks.clear();
  }
}

/// Cooperative cancellation, without claiming to undo an acknowledged or
/// already-sent Firebase write. Nested work shares the originating attempt.
class AtlasOperation {
  static final _progress = StreamController<AtlasProgress>.broadcast();
  static AtlasProgress? _latestProgress;
  static AtlasProgress? get latestProgress => _latestProgress;
  static Stream<AtlasProgress> get progress => _progress.stream;
  static void describe(String title, String message) {
    current?.title = title;
    report(message);
  }

  static void report(String message, [double? fraction]) {
    current?.check();
    final value = AtlasProgress(
      message,
      fraction?.clamp(0.0, 1.0).toDouble(),
      title: current?.title,
    );
    _latestProgress = value;
    _progress.add(value);
  }

  static final _zoneKey = Object();
  static final _active = <AtlasAttempt>{};
  static AtlasAttempt? get current => Zone.current[_zoneKey] as AtlasAttempt?;
  static void check() => current?.check();
  static void cancelAll() {
    for (final attempt in [..._active]) {
      attempt.cancel();
    }
  }

  static Future<void> run(Future<void> Function() action) async {
    final parent = current;
    if (parent != null) {
      parent.check();
      await action();
      return;
    }
    final attempt = AtlasAttempt();
    if (_active.isEmpty) {
      _latestProgress = null;
    }
    _active.add(attempt);
    try {
      await runZoned(action, zoneValues: {_zoneKey: attempt});
    } on AtlasCancelled {
      // Individual callers' finally blocks clear their loading flags.
    } finally {
      _active.remove(attempt);
      if (_active.isEmpty) {
        _latestProgress = null;
      }
    }
  }

  static Future<T> wait<T>(Future<T> work, AtlasAttempt? attempt) {
    if (attempt == null) {
      return work;
    }
    return Future.any<T>([
      work,
      attempt.whenCancelled.then<T>((_) => throw const AtlasCancelled()),
    ]);
  }
}
