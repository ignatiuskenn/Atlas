import 'package:cloud_firestore/cloud_firestore.dart';

/// Retain fields needed for identity, rules, idempotency and summary repair;
/// omit unchanged primitive values from merge writes.
class AtlasWritePatch {
  static Map<String, dynamic> changed(
    Map<String, dynamic> current,
    Map<String, dynamic> changes,
  ) => Map<String, dynamic>.fromEntries(
    changes.entries.where((entry) {
      if (entry.value is FieldValue) {
        return true;
      }
      return !current.containsKey(entry.key) ||
          current[entry.key] != entry.value;
    }),
  );
}
