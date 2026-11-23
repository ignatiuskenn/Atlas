import 'dart:async';
import 'package:cloud_firestore/cloud_firestore.dart';

/// Public event codes never replace internal document IDs.
class AtlasEventCodes {
  static String normalize(String value) => value.trim().toUpperCase();
  static bool valid(String value) =>
      RegExp(r'^EVT-[0-9]{3,}$').hasMatch(normalize(value));
  static String label(Map<String, dynamic> event) {
    final code = event['eventCode']?.toString().trim() ?? '';
    return 'ID: ${code.isEmpty ? "Not assigned" : code}';
  }

  static Future<String> resolve(FirebaseFirestore db, String input) async {
    final code = normalize(input);
    if (!valid(code)) {
      throw StateError('Enter an Event ID such as EVT-001.');
    }
    final mapping = await db
        .collection('event_codes')
        .doc(code)
        .get(const GetOptions(source: Source.server));
    final id = mapping.data()?['eventId'];
    if (id is! String || id.isEmpty) {
      throw StateError('Event ID $code was not found.');
    }
    final event = await db
        .collection('events')
        .doc(id)
        .get(const GetOptions(source: Source.server));
    if (!event.exists ||
        event.data()?['eventCode'] != code ||
        event.data()?['status'] == 'deleting') {
      throw StateError('Event ID $code no longer exists.');
    }
    return id;
  }

  /// The counter, code mapping, event and audit are committed together.
  static Future<String> create({
    required FirebaseFirestore db,
    required DocumentReference<Map<String, dynamic>> reference,
    required Map<String, dynamic> event,
    required DocumentReference<Map<String, dynamic>> auditReference,
    required Map<String, dynamic> audit,
  }) async {
    for (var retry = 0; retry < 8; retry++) {
      int? attemptedNumber;
      try {
        return await db.runTransaction<String>((tx) async {
          final counter = db.collection('event_sequences').doc('events');
          final snapshots = await Future.wait([
            tx.get(counter),
            tx.get(reference),
          ]);
          if (snapshots[1].exists) {
            final existing = snapshots[1].data()?['eventCode'];
            if (existing is String && existing.isNotEmpty) {
              return existing;
            }
            throw StateError(
              'This event creation attempt already exists. Refresh the page.',
            );
          }
          final last = snapshots[0].data()?['lastNumber'] ?? 0;
          if (last is! int || last < 0) {
            throw StateError('The event sequence needs administrator review.');
          }
          final number = last + 1;
          attemptedNumber = number;
          final code = 'EVT-${number.toString().padLeft(3, "0")}';
          final mapping = db.collection('event_codes').doc(code);
          if ((await tx.get(mapping)).exists) {
            throw StateError('The event sequence needs administrator review.');
          }
          final now = FieldValue.serverTimestamp();
          tx.set(counter, {
            'lastNumber': number,
            'lastEventId': reference.id,
            'updatedAt': now,
          });
          tx.set(mapping, {
            'eventCode': code,
            'eventId': reference.id,
            'createdAt': now,
          });
          tx.set(reference, {...event, 'eventCode': code});
          tx.set(auditReference, audit);
          return code;
        });
      } on FirebaseException catch (error) {
        // Rules may reject a stale counter before the transaction conflict
        // reaches the SDK. Retry only when another creation advanced it.
        if (error.code != 'permission-denied' ||
            attemptedNumber == null ||
            retry == 7) {
          rethrow;
        }
        final current = await db
            .collection('event_sequences')
            .doc('events')
            .get(const GetOptions(source: Source.server));
        final last = current.data()?['lastNumber'];
        if (last is! int || last < attemptedNumber!) {
          rethrow;
        }
        await Future<void>.delayed(Duration(milliseconds: 100 * (retry + 1)));
      }
    }
    throw StateError('Event creation is busy. Please try again.');
  }
}
