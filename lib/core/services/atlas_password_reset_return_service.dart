import 'atlas_operation.dart';
import 'dart:async';
import 'dart:convert';
import 'dart:math';

import 'package:app_links/app_links.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';

/// A return receipt controls feedback only. It never signs a user in, changes
/// a password, or grants access. Firebase and the next sign-in do that.
class AtlasPasswordResetReceipt {
  const AtlasPasswordResetReceipt({
    required this.email,
    required this.requestId,
    required this.sentAt,
    this.returnedAt,
    this.loginRoute = '/login',
    this.ownerUid,
  });
  final String email;
  final String requestId;
  final String loginRoute;
  final String? ownerUid;
  final DateTime sentAt;
  final DateTime? returnedAt;
}

class AtlasPasswordResetReturnService {
  AtlasPasswordResetReturnService._();
  static final instance = AtlasPasswordResetReturnService._();
  static const _key = 'atlas.passwordResetReturn.v1';
  final _storage = const FlutterSecureStorage();
  final _returns = StreamController<void>.broadcast();
  Stream<void> get returns => _returns.stream;
  StreamSubscription<Uri>? _subscription;
  Future<void> _queue = Future<void>.value();

  String newRequestId() {
    final random = Random.secure();
    return base64UrlEncode(
      List<int>.generate(24, (_) => random.nextInt(256)),
    ).replaceAll('=', '');
  }

  Future<void> initialize() async {
    return AtlasOperation.run(() async {
      final atlasAttempt = AtlasOperation.current;

      if (_subscription != null) {
        return;
      }
      final links = AppLinks();
      _subscription = links.uriLinkStream.listen(
        _enqueue,
        onError: (Object _) {},
      );
      final initial = await links.getInitialLink();
      atlasAttempt?.check();
      if (initial != null) {
        _enqueue(initial);
      }
      await _queue;
      atlasAttempt?.check();
    });
  }

  void _enqueue(Uri uri) {
    _queue = _queue.then((_) => _capture(uri)).catchError((Object _) {
      // A return-link failure must never bypass Authentication or crash startup.
    });
  }

  Future<void> saveSent({
    required String email,
    required String requestId,
    String loginRoute = '/login',
    String? ownerUid,
  }) async {
    return AtlasOperation.run(() async {
      final atlasAttempt = AtlasOperation.current;

      await _storage.write(
        key: _key,
        value: jsonEncode({
          'email': email,
          'loginRoute': loginRoute == '/admin-login'
              ? '/admin-login'
              : '/login',
          'ownerUid': ownerUid,
          'requestId': requestId,
          'sentAt': DateTime.now().toUtc().toIso8601String(),
        }),
      );
      atlasAttempt?.check();
    });
  }

  Future<AtlasPasswordResetReceipt?> read() async {
    final atlasAttempt = AtlasOperation.current;

    final raw = await _storage.read(key: _key);
    atlasAttempt?.check();
    if (raw == null) {
      return null;
    }
    try {
      final data = jsonDecode(raw) as Map<String, dynamic>;
      final email = data['email'] as String;
      final requestId = data['requestId'] as String;
      final sentAt = DateTime.parse(data['sentAt'] as String).toUtc();
      final age = DateTime.now().toUtc().difference(sentAt);
      if (email.isEmpty ||
          !RegExp(r'^[A-Za-z0-9_-]{32}$').hasMatch(requestId) ||
          age.isNegative ||
          age > const Duration(hours: 6)) {
        atlasAttempt?.check();
        await AtlasOperation.wait(_storage.delete(key: _key), atlasAttempt);
        atlasAttempt?.check();
        return null;
      }
      return AtlasPasswordResetReceipt(
        email: email,
        loginRoute: data['loginRoute'] == '/admin-login'
            ? '/admin-login'
            : '/login',
        ownerUid: data['ownerUid'] is String
            ? data['ownerUid'] as String
            : null,
        requestId: requestId,
        sentAt: sentAt,
        returnedAt: data['returnedAt'] is String
            ? DateTime.parse(data['returnedAt'] as String).toUtc()
            : null,
      );
    } catch (_) {
      atlasAttempt?.check();
      await AtlasOperation.wait(_storage.delete(key: _key), atlasAttempt);
      atlasAttempt?.check();
      return null;
    }
  }

  Future<void> _capture(Uri uri) async {
    return AtlasOperation.run(() async {
      final atlasAttempt = AtlasOperation.current;

      if (uri.scheme != 'atlas' ||
          uri.host != 'registration-verified' ||
          uri.queryParameters['flow'] != 'password-reset' ||
          uri.queryParameters['completed'] != '1') {
        return;
      }
      final pending = await read();
      atlasAttempt?.check();
      if (pending == null ||
          pending.returnedAt != null ||
          uri.queryParameters['requestId'] != pending.requestId) {
        return;
      }
      // Firebase's default reset page leads to our continue page after the reset.
      // This is a local UI receipt, not cryptographic proof of a password change.
      await _storage.write(
        key: _key,
        value: jsonEncode({
          'email': pending.email,
          'loginRoute': pending.loginRoute,
          'ownerUid': pending.ownerUid,
          'requestId': pending.requestId,
          'sentAt': pending.sentAt.toIso8601String(),
          'returnedAt': DateTime.now().toUtc().toIso8601String(),
        }),
      );
      atlasAttempt?.check();
      atlasAttempt?.check();
      _returns.add(null);
    });
  }

  Future<bool> hasCompletedReturn() async => (await read())?.returnedAt != null;

  Future<AtlasPasswordResetReceipt?> consumeCompletedReturn() async {
    final atlasAttempt = AtlasOperation.current;

    final receipt = await read();
    atlasAttempt?.check();
    if (receipt?.returnedAt == null) {
      return null;
    }
    atlasAttempt?.check();
    await AtlasOperation.wait(_storage.delete(key: _key), atlasAttempt);
    atlasAttempt?.check();
    return receipt;
  }
}
