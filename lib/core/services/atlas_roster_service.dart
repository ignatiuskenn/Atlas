import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:firebase_auth/firebase_auth.dart';

import 'atlas_audit.dart';
import 'atlas_operation.dart';

/// Creates roster identities without creating Authentication users.
class AtlasRosterService {
  static Future<int> add(
    FirebaseFirestore db,
    List<Map<String, dynamic>> rows, {
    DocumentReference<Map<String, dynamic>>? auditReference,
    void Function(int completed, int total)? onProgress,
  }) async {
    final actorUid = FirebaseAuth.instance.currentUser?.uid;
    if (actorUid == null) {
      throw StateError('Sign in again.');
    }
    final actor = await AtlasAudit.actor(db, actorUid);
    final audit = auditReference ?? db.collection('audit_logs').doc();
    var totalAdded = 0;
    onProgress?.call(0, rows.length);
    for (var start = 0; start < rows.length; start += 4) {
      AtlasOperation.check();
      final chunk = rows.skip(start).take(4).toList();
      final generated = {
        for (final row in chunk)
          row['studentId'].toString().trim().toUpperCase(): db
              .collection('students')
              .doc()
              .id,
      };
      totalAdded += await db.runTransaction<int>((tx) async {
        final prior = await tx.get(audit);
        final entries = <Map<String, dynamic>>[];
        for (final row in chunk) {
          final id = row['studentId'].toString().trim().toUpperCase();
          if (!RegExp(r'^\d{2}-\d{5}$').hasMatch(id)) {
            throw StateError('Invalid Student ID: $id');
          }
          final eligibleRef = db.collection('eligible_students').doc(id);
          final mapRef = db.collection('student_ids').doc(id);
          final eligible = await tx.get(eligibleRef),
              mapping = await tx.get(mapRef);
          final existingUid =
              mapping.data()?['uid']?.toString() ??
              eligible.data()?['claimedBy']?.toString();
          final recordId =
              mapping.data()?['studentRecordId']?.toString() ??
              existingUid ??
              generated[id]!;
          final profileRef = db.collection('students').doc(recordId);
          final profile = await tx.get(profileRef);
          if (mapping.data()?['trashed'] == true ||
              eligible.data()?['trashed'] == true) {
            throw StateError('$id is in trash. Restore it first.');
          }
          if (existingUid != null && !profile.exists) {
            throw StateError(
              'Registered profile $id is missing. Ask the project owner to repair it.',
            );
          }
          entries.add({
            'row': row,
            'id': id,
            'eligible': eligible,
            'mapping': mapping,
            'profile': profile,
            'recordId': recordId,
            'uid': existingUid,
          });
        }
        var added = 0;
        for (final entry in entries) {
          final row = entry['row'] as Map<String, dynamic>;
          final eligible =
              entry['eligible'] as DocumentSnapshot<Map<String, dynamic>>;
          final mapping =
              entry['mapping'] as DocumentSnapshot<Map<String, dynamic>>;
          final profile =
              entry['profile'] as DocumentSnapshot<Map<String, dynamic>>;
          final uid = entry['uid'];
          final stamp = FieldValue.serverTimestamp();
          final source = eligible.data() ?? row;
          if (!eligible.exists) {
            tx.set(eligible.reference, {
              ...row,
              'studentId': entry['id'],
              'claimedBy': null,
              'claimedAt': null,
              'isActive': true,
              'createdAt': stamp,
            });
            added++;
          }
          if (!mapping.exists) {
            tx.set(mapping.reference, {
              'studentId': entry['id'],
              'studentRecordId': entry['recordId'],
              'uid': uid,
              'createdAt': stamp,
            });
          } else if (mapping.data()?['studentRecordId'] == null) {
            tx.update(mapping.reference, {
              'studentRecordId': entry['recordId'],
            });
          }
          if (!profile.exists) {
            tx.set(profile.reference, {
              'uid': null,
              'studentId': entry['id'],
              'firstName': source['firstName'],
              'middleName': source['middleName'],
              'lastName': source['lastName'],
              'yearLevel': source['yearLevel'],
              'section': source['section'],
              'registrationStatus': 'unregistered',
              'accountStatus': source['isActive'] == false
                  ? 'inactive'
                  : 'active',
              'faceEnrolled': false,
              'servicingPoints': 0,
              'absent': 0,
              'present': 0,
              'inOnly': 0,
              'outOnly': 0,
              'excused': 0,
              'eligibleSince': stamp,
              'createdAt': stamp,
              'updatedAt': stamp,
            });
          } else if (profile.data()?['registrationStatus'] == null) {
            tx.update(profile.reference, {
              'registrationStatus': uid == null ? 'unregistered' : 'registered',
              'updatedAt': stamp,
            });
          }
        }
        if (added > 0) {
          final count =
              ((prior.data()?['count'] as num?)?.toInt() ?? 0) + added;
          tx.set(audit, {
            ...actor,
            'performedBy': actorUid,
            'actionType': 'eligibleStudentsAdded',
            'action': 'Added $count eligible students.',
            'count': count,
            'createdAt':
                prior.data()?['createdAt'] ?? FieldValue.serverTimestamp(),
            'updatedAt': FieldValue.serverTimestamp(),
          });
        }
        return added;
      });
      onProgress?.call(start + chunk.length, rows.length);
    }
    return totalAdded;
  }

  /// Reads the closure roster without rewriting existing student identities.
  /// Repairs remain an explicit Maintenance operation.
  static Future<Map<String, String>> readClosureRoster(
    FirebaseFirestore db, {
    required Timestamp closedAt,
  }) async {
    AtlasOperation.check();
    final snapshots = await Future.wait([
      db
          .collection('eligible_students')
          .get(const GetOptions(source: Source.server)),
      db.collection('student_ids').get(const GetOptions(source: Source.server)),
      db.collection('students').get(const GetOptions(source: Source.server)),
    ]);
    AtlasOperation.check();
    final eligible = {
      for (final doc in snapshots[0].docs)
        if (doc.data()['trashed'] != true)
          doc.id.trim().toUpperCase(): doc.data(),
    };
    final mappings = {
      for (final doc in snapshots[1].docs)
        doc.id.trim().toUpperCase(): doc.data(),
    };
    final profiles = {for (final doc in snapshots[2].docs) doc.id: doc.data()};
    bool existed(Object? stamp) =>
        stamp is! Timestamp || stamp.compareTo(closedAt) <= 0;
    String normalized(Object? value) =>
        value?.toString().trim().toUpperCase() ?? '';
    String recordFor(Map<String, dynamic>? mapping) =>
        (mapping?['studentRecordId'] ?? mapping?['uid'])?.toString().trim() ??
        '';
    Never needsRepair() => throw StateError(
      'Student roster needs repair. Open Maintenance and prepare the existing student roster, then retry closure.',
    );

    // Never silently omit an eligible student whose profile is missing.
    for (final entry in eligible.entries) {
      if (!existed(entry.value['createdAt'])) continue;
      final mapping = mappings[entry.key];
      final profile = profiles[recordFor(mapping)];
      if (mapping == null ||
          mapping['trashed'] == true ||
          profile == null ||
          normalized(profile['studentId']) != entry.key) {
        needsRepair();
      }
    }

    final roster = <String, String>{};
    final seenIds = <String>{};
    for (final entry in profiles.entries) {
      final profile = entry.value;
      if (profile['accountStatus'] != 'active') continue;
      final sid = normalized(profile['studentId']);
      final eligibleData = eligible[sid];
      final included =
          existed(profile['eligibleSince'] ?? profile['createdAt']) ||
          (eligibleData != null && existed(eligibleData['createdAt']));
      if (!included) continue;
      final mapping = mappings[sid];
      if (!RegExp(r'^\d{2}-\d{5}$').hasMatch(sid) ||
          mapping == null ||
          mapping['trashed'] == true ||
          recordFor(mapping) != entry.key ||
          !seenIds.add(sid)) {
        needsRepair();
      }
      roster[entry.key] = sid;
    }
    return roster;
  }

  static Future<int> prepareExisting(
    FirebaseFirestore db, {
    void Function(int completed, int total)? onProgress,
  }) async {
    final rows = await db
        .collection('eligible_students')
        .get(const GetOptions(source: Source.server));
    final records = rows.docs
        .where((d) => d.data()['trashed'] != true)
        .map((d) => <String, dynamic>{...d.data(), 'studentId': d.id})
        .toList();
    await add(db, records, onProgress: onProgress);
    return records.length;
  }
}
