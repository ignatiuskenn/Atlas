# ATLAS Firebase execution changes

## Client-side and notification changes

- Event creation, event detail edits, eligible-student edits and deletion now
  use the Firestore client SDK. The event form validates the schedule and
  coordinates locally; Firestore rules require an active administrator and
  constrain event creation and detail edits.
- The existing direct attendance/finalization paths remain on the device and
  use Firestore transactions and batches. Location and face comparisons remain
  on the device. They do not invoke Cloud Run or Cloud Functions.
- Push and in-app notifications have been removed from app startup, the
  retained excuse-review function, the exported Functions entry point, and
  Firestore notification rules. The notification Flutter dependencies were
  removed from `pubspec.yaml`.

## Functions still exported

`functions/src/index.ts` retains login, account deletion, AI analytics, and a
few operations that require privileged or multi-document backend access:

- `loginStudentWithId`, `loginAdminWithId`
- `deleteStudentAccount`, `deleteAdminAccount`
- `askAiAnalytics`
- `createAdminAccount`, `updateAdminDetails`
- `updateStudentDetails` (including Student ID remapping across identity and
  attendance records)
- `deleteEvent` (recursive deletion of nested records and counter shards)
- `reviewExcuseLetter` (attendance counter and student-summary reconciliation)
- `deleteStudentExcuseLetter`, `replaceStudentExcuseLetterFile` (ownership
  checks and coordinated Cloud Storage / Firestore changes)

These are retained to preserve authorization and data consistency. Removing
them would require replacing their trusted Authentication, Storage, and
multi-document transaction behavior and tightening rules for those workflows.
The standalone scheduled/offline attendance and notification handlers are not
exported.

## CPU and traffic

Direct Firestore operations execute serialization, networking, and UI work on
the handset. Firestore still performs and bills the reads/writes, and the
handset still uses its own CPU. Direct writes reduce Cloud Run/Functions work
for those migrated requests. The camera and geofence checks already run on the
handset, so removing backend functions does not reduce Cloud Run CPU for those
checks. The AI request and the retained privileged actions still use Functions.

Deploy Firestore rules and Functions before releasing the app. The updated
Functions exports remove old deployed endpoints; review the Firebase CLI
deletion prompt carefully. No production deploy was performed as part of this
source update.
