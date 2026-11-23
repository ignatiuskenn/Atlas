import '../../../../core/services/atlas_face_model.dart';
import '../../../../core/services/atlas_student_records.dart';
import '../../../../core/services/atlas_operation.dart';

import 'dart:convert';
import 'dart:async';

import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:firebase_auth/firebase_auth.dart';

import 'package:flutter_secure_storage/flutter_secure_storage.dart';

/// Encrypted device-local cache for the currently authenticated student's
/// facial embedding.
///
/// The password and temporary face images are never stored here. On Android,
/// flutter_secure_storage protects this value with the Android Keystore.
class StudentFaceEmbeddingStore {
  StudentFaceEmbeddingStore._();

  static final StudentFaceEmbeddingStore instance =
      StudentFaceEmbeddingStore._();

  static const String _currentUidKey = 'atlas.currentStudentUid';
  static const String _recordKeyPrefix = 'atlas.faceEmbedding.';

  final FlutterSecureStorage _storage = FlutterSecureStorage();

  /// One own-profile listener. Server snapshots refresh this phone after a
  /// replacement on another device; offline attendance keeps its local cache.
  StreamSubscription<DocumentSnapshot<Map<String, dynamic>>> watchForUid(
    String uid,
  ) {
    Future<void> queue = Future<void>.value();
    String? latestFingerprint;
    return FirebaseFirestore.instance
        .collection('student_private')
        .doc(uid)
        .snapshots(includeMetadataChanges: true)
        .listen(
          (snapshot) {
            if (snapshot.metadata.isFromCache ||
                snapshot.metadata.hasPendingWrites ||
                !snapshot.exists ||
                FirebaseAuth.instance.currentUser?.uid != uid) {
              return;
            }
            final data = snapshot.data()!;
            final fingerprint = jsonEncode([
              data['faceEmbedding'],
              data['embeddingModel'],
              data['embeddingModelVersion'],
            ]);
            if (latestFingerprint == fingerprint) {
              return;
            }
            latestFingerprint = fingerprint;
            queue = queue
                .then((_) async {
                  if (FirebaseAuth.instance.currentUser?.uid != uid ||
                      latestFingerprint != fingerprint) {
                    return;
                  }
                  final existing = await readForUid(uid);
                  final raw = data['faceEmbedding'];
                  if (raw is! List ||
                      !AtlasFaceModel.readable(
                        raw,
                        data['embeddingModel']?.toString(),
                        data['embeddingModelVersion']?.toString(),
                      )) {
                    // A confirmed incompatible server update supersedes the cache.
                    await clearForUid(uid);
                    return;
                  }
                  final profile = existing?.studentId.isNotEmpty == true
                      ? null
                      : await (await AtlasStudentRecords.reference(
                          FirebaseFirestore.instance,
                          uid,
                        )).get();
                  final studentId =
                      existing?.studentId ??
                      profile?.data()?['studentId']?.toString() ??
                      '';
                  if (studentId.isEmpty ||
                      FirebaseAuth.instance.currentUser?.uid != uid ||
                      latestFingerprint != fingerprint) {
                    return;
                  }
                  final same =
                      existing != null &&
                      jsonEncode([
                            existing.embedding,
                            existing.modelName,
                            existing.modelVersion,
                          ]) ==
                          fingerprint;
                  if (!same) {
                    await save(
                      uid: uid,
                      studentId: studentId,
                      embedding: raw.map((v) => (v as num).toDouble()).toList(),
                      modelName: data['embeddingModel'].toString(),
                      modelVersion: data['embeddingModelVersion'].toString(),
                    );
                    if (FirebaseAuth.instance.currentUser?.uid != uid) {
                      await clearForUid(uid);
                    }
                  }
                })
                .catchError((Object _) {
                  // Retain the working offline cache and retry on the next server event.
                  latestFingerprint = null;
                });
          },
          onError: (Object _) {
            latestFingerprint = null;
            // Losing connectivity must never clear a valid offline facial profile.
          },
        );
  }

  Future<void> save({
    required String uid,
    required String studentId,
    required List<double> embedding,
    required String modelName,
    required String modelVersion,
  }) async {
    return AtlasOperation.run(() async {
      final atlasAttempt = AtlasOperation.current;

      if (uid.trim().isEmpty || studentId.trim().isEmpty) {
        throw const FaceEmbeddingStorageException(
          'The student identity is invalid.',
        );
      }

      if (!AtlasFaceModel.readable(
        embedding,
        modelName.trim(),
        modelVersion.trim(),
      )) {
        throw const FaceEmbeddingStorageException(
          'The facial embedding is invalid.',
        );
      }

      final normalizedUid = uid.trim();
      final payload = jsonEncode(<String, dynamic>{
        'uid': normalizedUid,
        'studentId': studentId.trim().toUpperCase(),
        'faceEmbedding': embedding,
        'embeddingModel': modelName.trim(),
        'embeddingModelVersion': modelVersion.trim(),
        'embeddingDimension': embedding.length,
        'cachedAt': DateTime.now().toUtc().toIso8601String(),
      });

      await _storage.write(
        key: '$_recordKeyPrefix$normalizedUid',
        value: payload,
      );
      atlasAttempt?.check();
      await _storage.write(key: _currentUidKey, value: normalizedUid);
      atlasAttempt?.check();
    });
  }

  Future<StoredStudentFaceEmbedding?> readForCurrentStudent() async {
    final atlasAttempt = AtlasOperation.current;

    final uid = await _storage.read(key: _currentUidKey);
    atlasAttempt?.check();

    if (uid == null || uid.trim().isEmpty) {
      return null;
    }

    return readForUid(uid);
  }

  Future<StoredStudentFaceEmbedding?> readForUid(String uid) async {
    final atlasAttempt = AtlasOperation.current;

    final normalizedUid = uid.trim();

    if (normalizedUid.isEmpty) {
      return null;
    }

    final encoded = await _storage.read(key: '$_recordKeyPrefix$normalizedUid');
    atlasAttempt?.check();

    if (encoded == null || encoded.isEmpty) {
      return null;
    }

    try {
      final decoded = jsonDecode(encoded);

      if (decoded is! Map<String, dynamic>) {
        throw const FormatException();
      }

      final rawEmbedding = decoded['faceEmbedding'];

      if (rawEmbedding is! List) {
        throw const FormatException();
      }

      final embedding = rawEmbedding
          .map((value) {
            if (value is! num) {
              throw const FormatException();
            }

            return value.toDouble();
          })
          .toList(growable: false);

      if (decoded['uid'] != normalizedUid ||
          !AtlasFaceModel.readable(
            embedding,
            decoded['embeddingModel']?.toString() ?? 'mobilefacenet',
            decoded['embeddingModelVersion']?.toString() ?? '1.0',
          )) {
        throw const FormatException();
      }

      return StoredStudentFaceEmbedding(
        uid: decoded['uid']?.toString() ?? normalizedUid,
        studentId: decoded['studentId']?.toString() ?? '',
        embedding: embedding,
        modelName: decoded['embeddingModel']?.toString() ?? 'mobilefacenet',
        modelVersion: decoded['embeddingModelVersion']?.toString() ?? '1.0',
      );
    } catch (_) {
      await clearForUid(normalizedUid);
      atlasAttempt?.check();
      return null;
    }
  }

  Future<void> clearForUid(String uid) async {
    return AtlasOperation.run(() async {
      final atlasAttempt = AtlasOperation.current;

      final normalizedUid = uid.trim();

      if (normalizedUid.isEmpty) {
        return;
      }

      atlasAttempt?.check();
      await AtlasOperation.wait(
        _storage.delete(key: '$_recordKeyPrefix$normalizedUid'),
        atlasAttempt,
      );
      atlasAttempt?.check();

      final currentUid = await _storage.read(key: _currentUidKey);
      atlasAttempt?.check();

      if (currentUid == normalizedUid) {
        atlasAttempt?.check();
        await AtlasOperation.wait(
          _storage.delete(key: _currentUidKey),
          atlasAttempt,
        );
        atlasAttempt?.check();
      }
    });
  }

  Future<void> clearCurrentStudent() async {
    return AtlasOperation.run(() async {
      final atlasAttempt = AtlasOperation.current;

      final uid = await _storage.read(key: _currentUidKey);
      atlasAttempt?.check();

      if (uid != null && uid.isNotEmpty) {
        atlasAttempt?.check();
        await AtlasOperation.wait(
          _storage.delete(key: '$_recordKeyPrefix$uid'),
          atlasAttempt,
        );
        atlasAttempt?.check();
      }

      atlasAttempt?.check();
      await AtlasOperation.wait(
        _storage.delete(key: _currentUidKey),
        atlasAttempt,
      );
      atlasAttempt?.check();
    });
  }
}

class StoredStudentFaceEmbedding {
  const StoredStudentFaceEmbedding({
    required this.uid,
    required this.studentId,
    required this.embedding,
    required this.modelName,
    required this.modelVersion,
  });

  final String uid;
  final String studentId;
  final List<double> embedding;
  final String modelName;
  final String modelVersion;
  bool get isCurrent =>
      AtlasFaceModel.isCurrent(embedding, modelName, modelVersion);
}

class FaceEmbeddingStorageException implements Exception {
  const FaceEmbeddingStorageException(this.message);

  final String message;

  @override
  String toString() => message;
}
