import 'atlas_operation.dart';
import 'package:cloud_firestore/cloud_firestore.dart';

/// Direct Firestore audit helpers. No callable or background function is used.
class AtlasAudit {
  static Future<Map<String, dynamic>> actor(
    FirebaseFirestore db,
    String uid,
  ) async {
    final atlasAttempt = AtlasOperation.current;

    final snapshot = await AtlasOperation.wait(
      db
          .collection('admins')
          .doc(uid)
          .get(const GetOptions(source: Source.server)),
      atlasAttempt,
    );
    atlasAttempt?.check();
    final data = snapshot.data();
    if (data == null ||
        data['isActive'] != true ||
        !const {'admin', 'superAdmin'}.contains(data['role'])) {
      throw StateError('An active administrator profile is required.');
    }
    return {
      'performedByName': name(data, fallback: uid),
      'performedByAdminId': data['adminId']?.toString() ?? '',
    };
  }

  static String name(Map<String, dynamic> data, {String fallback = 'student'}) {
    for (final key in ['fullName', 'studentName', 'displayName']) {
      final text = data[key]?.toString().trim() ?? '';
      if (text.isNotEmpty) {
        return text;
      }
    }
    final parts = ['firstName', 'middleName', 'lastName']
        .map((key) => data[key]?.toString().trim() ?? '')
        .where((part) => part.isNotEmpty)
        .join(' ');
    return parts.isEmpty ? fallback : parts;
  }

  static String value(Object? value) {
    if (value == null || value.toString().isEmpty) {
      return 'not set';
    }
    if (value is Timestamp) {
      // Logs explicitly use Philippine time, independent of the phone's zone.
      final date = value.toDate().toUtc().add(const Duration(hours: 8));
      String two(int n) => n.toString().padLeft(2, '0');
      return '${date.year}-${two(date.month)}-${two(date.day)} '
          '${two(date.hour)}:${two(date.minute)} PHT';
    }
    return value.toString();
  }

  static String phase(Object? value) {
    return const {
          'waiting': 'waiting',
          'signInOpen': 'sign-in open',
          'signInClosed': 'sign-in closed',
          'signOutOpen': 'sign-out open',
          'finalizing': 'finalizing attendance',
          'closed': 'closed',
        }[value?.toString()] ??
        value?.toString() ??
        'not set';
  }

  static String changes(
    String subject,
    Map<String, dynamic> before,
    Map<String, dynamic> after,
  ) {
    const labels = {
      'fullName': 'name',
      'firstName': 'first name',
      'middleName': 'middle name',
      'lastName': 'last name',
      'yearLevel': 'year',
      'year': 'year',
      'section': 'section',
      'adminId': 'Admin ID',
      'position': 'position',
      'eventName': 'name',
      'startTime': 'start time',
      'date': 'date',
      'locationName': 'location',
      'locationType': 'location type',
      'latitude': 'latitude',
      'longitude': 'longitude',
      'radiusMeters': 'location radius (meters)',
      'pointsPerSignature': 'points per signature',
      'description': 'description',
    };
    final changes = <String>[];
    final renamed = {...before, ...after}
      ..remove('fullName')
      ..remove('studentName')
      ..remove('displayName');
    if (after.keys.any(['firstName', 'middleName', 'lastName'].contains) &&
        name(before) != name(renamed)) {
      changes.add(
        'name changed from “${name(before)}” to '
        '“${name(renamed)}”',
      );
    }
    for (final key in after.keys) {
      if (['updatedAt', 'firstName', 'middleName', 'lastName'].contains(key) ||
          before[key] == after[key]) {
        continue;
      }
      changes.add(
        '${labels[key] ?? key} changed from '
        '“${value(before[key])}” to “${value(after[key])}”',
      );
    }
    return changes.isEmpty
        ? '$subject: no details changed.'
        : '$subject: ${changes.join('; ')}.';
  }
}
