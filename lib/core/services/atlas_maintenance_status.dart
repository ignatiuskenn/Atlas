import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:firebase_auth/firebase_auth.dart';

/// Reads only the minimal server-published maintenance status.
class AtlasMaintenanceStatus {
  static const title = 'App is under maintenance';
  static const message = 'Please try again later.';
  static const fullMessage = '$title. $message';

  static Future<bool> blocksWrite({bool includesAudit = false}) async {
    final uid = FirebaseAuth.instance.currentUser?.uid;
    if (uid == null) {
      return false;
    }
    final snapshot = await FirebaseFirestore.instance
        .doc('atlas_maintenance_status/state')
        .get(const GetOptions(source: Source.server))
        .timeout(const Duration(seconds: 8));
    if (FirebaseAuth.instance.currentUser?.uid != uid) {
      return false;
    }
    final data = snapshot.data();
    return data?['active'] == true &&
        (includesAudit || data?['scope'] != 'logs');
  }

  static Future<void> checkBeforeWrite({bool includesAudit = false}) async {
    if (await blocksWrite(includesAudit: includesAudit)) {
      throw StateError(fullMessage);
    }
  }
}
