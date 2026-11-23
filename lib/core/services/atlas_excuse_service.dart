import 'atlas_student_records.dart';
import 'atlas_service_points.dart';
import 'atlas_operation.dart';
import 'atlas_audit.dart';

import 'dart:convert';
import 'dart:io';
import 'dart:math';
import 'dart:typed_data';

import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:firebase_auth/firebase_auth.dart';
import 'package:firebase_storage/firebase_storage.dart';

import 'atlas_event_finalizer.dart';

/// Direct SDK operations. No callable functions or Base64 file transport.
class AtlasExcuseService {
  AtlasExcuseService({
    FirebaseFirestore? firestore,
    FirebaseAuth? auth,
    FirebaseStorage? storage,
  }) : _db = firestore ?? FirebaseFirestore.instance,
       _auth = auth ?? FirebaseAuth.instance,
       _storage = storage ?? FirebaseStorage.instance;

  final FirebaseFirestore _db;
  final FirebaseAuth _auth;
  final FirebaseStorage _storage;
  static const maximumBytes = 5 * 1024 * 1024;

  String get _uid {
    final uid = _auth.currentUser?.uid;
    if (uid == null) {
      throw StateError('Please log in again.');
    }
    return uid;
  }

  static String _uniqueId() => base64UrlEncode(
    List<int>.generate(24, (_) => Random.secure().nextInt(256)),
  ).replaceAll('=', '');

  static void _checkPdf(Uint8List bytes, String name) {
    if (!name.toLowerCase().endsWith('.pdf') ||
        name.length > 255 ||
        bytes.length < 5 ||
        bytes.length > maximumBytes ||
        ascii.decode(bytes.sublist(0, 5), allowInvalid: true) != '%PDF-') {
      throw StateError('Choose a PDF no larger than 5 MB.');
    }
  }

  Future<String> _upload({
    required String uid,
    required String eventId,
    required String letterId,
    required Uint8List bytes,
    void Function(double)? onProgress,
  }) async {
    final atlasAttempt = AtlasOperation.current;

    final ref = _storage.ref('excuse_letters/$eventId/$uid/${_uniqueId()}.pdf');
    atlasAttempt?.check();
    final task = ref.putData(
      bytes,
      SettableMetadata(
        contentType: 'application/pdf',
        customMetadata: {
          'uid': uid,
          'eventId': eventId,
          'excuseLetterId': letterId,
        },
      ),
    );
    AtlasOperation.current?.onCancel(() {
      task.cancel();
    });
    final subscription = task.snapshotEvents.listen((snapshot) {
      if (snapshot.totalBytes > 0) {
        onProgress?.call(snapshot.bytesTransferred / snapshot.totalBytes);
      }
    }, onError: (Object error) {});
    try {
      await AtlasOperation.wait(task, atlasAttempt);
      atlasAttempt?.check();
      return ref.fullPath;
    } finally {
      await subscription.cancel();
    }
  }

  /// Storage rules permit cleanup only of the caller's unreferenced files.
  /// A referenced accepted or pending PDF cannot be accidentally deleted.
  Future<bool> _cleanup(String? path) async {
    if (path == null || path.isEmpty) {
      return false;
    }
    try {
      await _storage.ref(path).delete();
      return false;
    } on FirebaseException catch (error) {
      return error.code != 'object-not-found';
    } catch (_) {
      return true;
    }
  }

  Future<void> submit({
    required String eventId,
    required File file,
    required String originalFileName,
    void Function(double)? onProgress,
  }) async {
    return AtlasOperation.run(() async {
      final atlasAttempt = AtlasOperation.current;
      AtlasOperation.describe(
        'Submitting excuse letter',
        'Checking your PDF and preparing its upload…',
      );

      final uid = _uid;
      if (await file.length() > maximumBytes) {
        throw StateError('Choose a PDF no larger than 5 MB.');
      }
      final bytes = await file.readAsBytes();
      atlasAttempt?.check();
      _checkPdf(bytes, originalFileName);
      final id = '${eventId}_$uid';
      final ref = _db.collection('excuseLetters').doc(id);
      final previous = await AtlasOperation.wait(
        ref.get(const GetOptions(source: Source.server)),
        atlasAttempt,
      );
      if (previous.exists && previous.data()?['status'] != 'rejected') {
        throw StateError(
          'You already submitted an excuse letter for this event.',
        );
      }
      String? uploadedPath;
      try {
        uploadedPath = await _upload(
          uid: uid,
          eventId: eventId,
          letterId: id,
          bytes: bytes,
          onProgress: onProgress,
        );
        atlasAttempt?.check();
        final url = await _storage.ref(uploadedPath).getDownloadURL();
        atlasAttempt?.check();
        atlasAttempt?.check();
        await _db.runTransaction((tx) async {
          if (_uid != uid) {
            throw StateError('Your account changed. Sign in again.');
          }
          final letter = await AtlasOperation.wait(tx.get(ref), atlasAttempt);
          atlasAttempt?.check();
          final event = await AtlasOperation.wait(
            tx.get(_db.collection('events').doc(eventId)),
            atlasAttempt,
          );
          atlasAttempt?.check();
          final student = await AtlasOperation.wait(
            tx.get((await AtlasStudentRecords.reference(_db, uid))),
            atlasAttempt,
          );
          atlasAttempt?.check();
          if (letter.exists &&
              (letter.data()?['uid'] != uid ||
                  letter.data()?['status'] != 'rejected')) {
            throw StateError('A request already exists. Refresh the page.');
          }
          if (!event.exists || !student.exists) {
            throw StateError('Event or student not found.');
          }
          final data = student.data()!;
          if (data['accountStatus'] == 'deleting') {
            throw StateError('Your student account is being removed.');
          }
          final sid = data['studentId']?.toString().trim().toUpperCase() ?? '';
          if (sid.isEmpty) {
            throw StateError('Your Student ID is missing.');
          }
          final name = [data['firstName'], data['middleName'], data['lastName']]
              .whereType<String>()
              .where((part) => part.trim().isNotEmpty)
              .join(' ');
          final now = FieldValue.serverTimestamp();
          atlasAttempt?.check();
          tx.set(ref, {
            'excuseLetterId': id,
            'eventId': eventId,
            'eventName': event.data()?['eventName'] ?? 'Event',
            'eventCode': event.data()?['eventCode'] ?? '',
            'uid': uid,
            'studentId': sid,
            'studentName': name,
            'originalFileName': originalFileName,
            'fileSizeBytes': bytes.length,
            'contentType': 'application/pdf',
            'storagePath': uploadedPath,
            'downloadUrl': url,
            'status': 'pending',
            'submittedAt': now,
            'updatedAt': now,
            'reviewedAt': null,
            'reviewedBy': null,
            'reviewNote': null,
            'reviewHistory': [
              ...?letter.data()?['reviewHistory'] as List?,
              if (letter.exists)
                {
                  'reason': letter.data()?['reviewNote'],
                  'reviewedAt': letter.data()?['reviewedAt'],
                },
            ],
          });
        });
        atlasAttempt?.check();
        if (previous.exists) {
          await _cleanup(previous.data()?['storagePath'] as String?);
        }
      } catch (_) {
        // If a commit succeeded but its reply was lost, retain its referenced PDF
        // and treat the matching server record as success when confirmation works.
        try {
          final existing = await AtlasOperation.wait(
            ref.get(const GetOptions(source: Source.server)),
            atlasAttempt,
          );
          atlasAttempt?.check();
          if (_auth.currentUser?.uid == uid &&
              uploadedPath != null &&
              existing.data()?['uid'] == uid &&
              existing.data()?['storagePath'] == uploadedPath) {
            return;
          }
        } catch (_) {}
        await _cleanup(uploadedPath);
        atlasAttempt?.check();
        rethrow;
      }
    });
  }

  /// Returns true when the request was deleted but PDF cleanup needs retry.
  Future<bool> deletePending(String id, {String? expectedStoragePath}) async {
    final atlasAttempt = AtlasOperation.current;
    AtlasOperation.describe(
      'Deleting excuse letter',
      'Checking request ownership and removing the pending request…',
    );

    final uid = _uid;
    final ref = _db.collection('excuseLetters').doc(id);
    final audit = _db.collection('audit_logs').doc();
    atlasAttempt?.check();
    final path = await _db.runTransaction<String?>((tx) async {
      final letter = await AtlasOperation.wait(tx.get(ref), atlasAttempt);
      atlasAttempt?.check();
      if (!letter.exists) {
        return expectedStoragePath;
      }
      final data = letter.data()!;
      if (data['uid'] != uid) {
        throw StateError('This is not your request.');
      }
      if (data['status'] != 'pending') {
        throw StateError('Only pending requests can be deleted.');
      }
      atlasAttempt?.check();
      tx.delete(ref);
      atlasAttempt?.check();
      tx.set(audit, {
        'action': 'student_delete_excuse_letter',
        'actorUid': uid,
        'excuseLetterId': id,
        'eventId': data['eventId'],
        'studentId': data['studentId'],
        'createdAt': FieldValue.serverTimestamp(),
      });
      return data['storagePath'] as String?;
    });
    atlasAttempt?.check();
    return _cleanup(path);
  }

  /// Compare-and-swap prevents stale edits from replacing a newer PDF.
  Future<bool> replacePendingFile({
    required String id,
    required String expectedStoragePath,
    required String originalFileName,
    required Uint8List bytes,
  }) async {
    final atlasAttempt = AtlasOperation.current;
    AtlasOperation.describe(
      'Replacing excuse document',
      'Validating the replacement PDF…',
    );

    final uid = _uid;
    _checkPdf(bytes, originalFileName);
    final ref = _db.collection('excuseLetters').doc(id);
    final letter = await AtlasOperation.wait(
      ref.get(const GetOptions(source: Source.server)),
      atlasAttempt,
    );
    atlasAttempt?.check();
    final before = letter.data();
    if (before?['uid'] != uid || before?['status'] != 'pending') {
      throw StateError('Only your own pending request can be edited.');
    }
    if (before?['storagePath'] != expectedStoragePath) {
      throw StateError('The file has changed. Refresh and try again.');
    }
    final eventId = before!['eventId'] as String;
    String? uploadedPath;
    var committed = false;
    try {
      uploadedPath = await _upload(
        uid: uid,
        eventId: eventId,
        letterId: id,
        bytes: bytes,
      );
      atlasAttempt?.check();
      final url = await _storage.ref(uploadedPath).getDownloadURL();
      atlasAttempt?.check();
      atlasAttempt?.check();
      await _db.runTransaction((tx) async {
        final latest = await AtlasOperation.wait(tx.get(ref), atlasAttempt);
        atlasAttempt?.check();
        if (latest.data()?['uid'] != uid ||
            latest.data()?['status'] != 'pending') {
          throw StateError('This request can no longer be edited.');
        }
        if (latest.data()?['storagePath'] != expectedStoragePath) {
          throw StateError('Another edit occurred. Refresh and try again.');
        }
        atlasAttempt?.check();
        tx.update(ref, {
          'storagePath': uploadedPath,
          'downloadUrl': url,
          'originalFileName': originalFileName,
          'fileSizeBytes': bytes.length,
          'contentType': 'application/pdf',
          'updatedAt': FieldValue.serverTimestamp(),
        });
      });
      atlasAttempt?.check();
      committed = true;
    } catch (_) {
      try {
        final latest = await AtlasOperation.wait(
          ref.get(const GetOptions(source: Source.server)),
          atlasAttempt,
        );
        atlasAttempt?.check();
        committed =
            uploadedPath != null &&
            latest.data()?['uid'] == uid &&
            latest.data()?['storagePath'] == uploadedPath;
      } catch (_) {}
      if (!committed) {
        await _cleanup(uploadedPath);
        atlasAttempt?.check();
        rethrow;
      }
    }
    return _cleanup(expectedStoragePath);
  }

  /// Approval, attendance, summaries, points and audit share one transaction.
  Future<void> review({
    required String id,
    required bool accept,
    String? reason,
  }) async {
    return AtlasOperation.run(() async {
      final atlasAttempt = AtlasOperation.current;
      AtlasOperation.describe(
        accept ? 'Accepting excuse letter' : 'Rejecting excuse letter',
        'Checking the request and attendance changes…',
      );

      final note = reason?.trim() ?? '';
      if (!accept && (note.isEmpty || note.length > 500)) {
        throw StateError('Enter a rejection reason, up to 500 characters.');
      }
      final caller = _uid;
      final auditActor = await AtlasAudit.actor(_db, caller);
      atlasAttempt?.check();
      final ref = _db.collection('excuseLetters').doc(id);
      final audit = _db.collection('audit_logs').doc();
      atlasAttempt?.check();
      await _db.runTransaction((tx) async {
        final letter = await AtlasOperation.wait(tx.get(ref), atlasAttempt);
        atlasAttempt?.check();
        final admin = await AtlasOperation.wait(
          tx.get(_db.collection('users').doc(caller)),
          atlasAttempt,
        );
        atlasAttempt?.check();
        final role = admin.data() ?? {};
        if (role['isActive'] != true ||
            !const {'admin', 'superAdmin'}.contains(role['role'])) {
          throw StateError('Active administrator access is required.');
        }
        if (!letter.exists) {
          throw StateError('The excuse letter no longer exists.');
        }
        final data = letter.data()!;
        final decision = accept ? 'accepted' : 'rejected';
        if (data['status'] == decision) {
          return;
        } // Safe retry of completed review.
        if (data['status'] != 'pending' &&
            !(accept && data['status'] == 'rejected')) {
          throw StateError('This request can no longer receive that decision.');
        }
        final eventId = data['eventId'] as String;
        final studentUid = data['uid'] as String;
        final studentId = data['studentId'] as String;
        final eventRef = _db.collection('events').doc(eventId);
        final studentRef = (await AtlasStudentRecords.reference(
          _db,
          studentUid,
        ));
        final attendanceRef = eventRef.collection('attendance').doc(studentId);
        final eventSnapshot = await AtlasOperation.wait(
          tx.get(eventRef),
          atlasAttempt,
        );
        atlasAttempt?.check();
        final studentSnapshot = await AtlasOperation.wait(
          tx.get(studentRef),
          atlasAttempt,
        );
        atlasAttempt?.check();
        final attendanceSnapshot = await AtlasOperation.wait(
          tx.get(attendanceRef),
          atlasAttempt,
        );
        atlasAttempt?.check();
        if (!eventSnapshot.exists ||
            !studentSnapshot.exists ||
            studentSnapshot.data()?['studentId'] != studentId) {
          throw StateError(
            'The event or matching student profile was not found.',
          );
        }
        final event = eventSnapshot.data()!;
        if (event['attendancePhase'] == 'finalizing' ||
            (event['status'] == 'closed' &&
                event['attendanceFinalized'] != true)) {
          throw StateError(
            'The event is closing. Retry after finalization finishes.',
          );
        }
        if (!const {
          'upcoming',
          'ongoing',
          'closed',
        }.contains(event['status'])) {
          throw StateError('This event is not available for review.');
        }
        final attendance = attendanceSnapshot.data() ?? <String, dynamic>{};
        if (attendanceSnapshot.exists && attendance['uid'] != studentUid) {
          throw StateError('Attendance ownership does not match this student.');
        }
        final now = FieldValue.serverTimestamp();
        if (accept) {
          final oldStatus = attendanceSnapshot.exists
              ? (const {
                      'absent',
                      'present',
                      'inOnly',
                      'outOnly',
                      'excused',
                    }.contains(attendance['appliedStatus'])
                    ? attendance['appliedStatus'] as String
                    : AtlasEventFinalizer.attendanceStatusOf(attendance))
              : null;
          final rawPoints =
              attendance['appliedServicePoints'] ?? attendance['servicePoints'];
          final oldPoints = rawPoints is num && rawPoints.isFinite
              ? max(0, rawPoints)
              : 0;
          final perSignature = event['pointsPerSignature'];
          if (perSignature is! num ||
              !perSignature.isFinite ||
              perSignature <= 0 ||
              perSignature != perSignature.toInt()) {
            throw StateError('The event has invalid points per signature.');
          }
          final nextPoints = AtlasServicePoints.forStatus(
            'excused',
            perSignature,
            event['noSignOut'] == true,
          );
          final studentChanges = AtlasEventFinalizer.studentCounterChanges(
            studentSnapshot.data()!,
            oldStatus: oldStatus,
            nextStatus: 'excused',
            oldPoints: oldPoints,
            nextPoints: nextPoints,
          );
          final closed = event['status'] == 'closed';
          atlasAttempt?.check();
          tx.set(attendanceRef, {
            'uid': studentUid,
            'studentId': studentId,
            'eventId': eventId,
            'attendanceStatus': 'excused',
            'manualStatus': 'excused',
            'manualStatusUpdatedBy': caller,
            'manualStatusUpdatedAt': now,
            'excuseLetterId': id,
            'servicePoints': nextPoints,
            'appliedStatus': 'excused',
            'appliedServicePoints': nextPoints,
            'studentTotalsApplied': true,
            'pointsFinalized': closed,
            'pointsFinalizedAt': closed ? now : null,
            'createdAt': attendance['createdAt'] ?? now,
            'updatedAt': now,
            if (!attendanceSnapshot.exists) 'timeIn': null,
            if (!attendanceSnapshot.exists) 'timeOut': null,
          }, SetOptions(merge: true));
          if (studentChanges.isNotEmpty) {
            atlasAttempt?.check();
            tx.update(studentRef, {
              ...studentChanges,
              'lastAttendanceEventId': eventId,
              'updatedAt': now,
            });
          }
        }
        atlasAttempt?.check();
        tx.update(ref, {
          'status': decision,
          'reviewNote': accept ? null : note,
          'reviewedBy': caller,
          'reviewedAt': now,
          'updatedAt': now,
          'lastReviewOperationId': audit.id,
        });
        atlasAttempt?.check();
        tx.set(audit, {
          ...auditActor,
          'action':
              'Excuse letter for ${AtlasAudit.name(studentSnapshot.data()!, fallback: studentId)} '
              'for event “${event['eventName'] ?? data['eventName'] ?? eventId}” '
              'changed from ${data['status']} to $decision.',
          'actionType': 'excuseLetterReviewed',
          'excuseLetterId': id,
          'eventId': eventId,
          'studentUid': studentUid,
          'studentId': studentId,
          'decision': decision,
          'performedBy': caller,
          'createdAt': now,
        });
      });
      atlasAttempt?.check();
    });
  }
}
