# ATLAS — recovery, dialogs and direct imports

This update is based on the supplied `atlas-18-2-fixed (2).zip`. Every original archive entry is retained, including unchanged files. Existing school records, Firebase Auth accounts, attendance, facial data, thresholds and GPS rules are not reset. The archive does not include your root pubspec.yaml or Android/iOS platform projects; keep those local files.

## Changes

- Edit Administrator, Edit Student, Edit Event and the administrator Change Password form retain their own header X; the extra upper X supplied by AtlasDialog is disabled only for those forms. Single-X dialogs retain their close control. AtlasDialog now honors its supplied surface settings.
- Student Change Password loading says Changing password while saving, and Logging out only while signing out.
- Personal Forgot Password and Change Email buttons appear on an ordinary administrator's own Admin Account and Admin Details pages. They do not appear for superAdmins or on another administrator's details. The action rechecks ownership, role and account state against server data. The email-reset field is locked to the owner's Auth email. Email changes reauthenticate that same owner and verify the new email before mirroring it. Admin recovery returns to Admin Login when a new login is required, including a cold app restart after the reset link.
- Event/attendance import templates, preview, confirmation, progress, cancellation and source spreadsheet row numbers remain. Imports now use direct Firestore transactions, with one row per transaction. No callable/Cloud Run importer is used. A sent transaction can still complete after cancellation; identical completed rows are safely skipped on retry.
- Attendance imports support registered and unregistered profiles. Attendance and student/event summary deltas and audit logging save atomically. Supplied times are checked against actual event windows; unknown historical signature times may remain blank. No-sign-out In Only becomes Present with zero points; excused points are half the absence charge rounded to the nearest whole point.
- Preview records the attendance version, permanent student link and relevant event policy. Apply rejects a conflicting intervening edit and requests a new preview. Unrelated student/event summary updates do not invalidate every preview. If another action already produced exactly the desired attendance result, it is left unchanged.
- Event import keys preserve the previous server importer's SHA-256 document IDs. Existing identical events are skipped; an import key cannot overwrite an existing event with different details or bypass its trash record. EVT sequence, event, code mapping and audit save together. A closed historical import does not automatically generate absences for today's roster; import the known historical attendance rows separately.
- Normal history uses bounded loading and shared event metadata. Aggregates detect older attendance missing eventId or parent events missing date/startTime; only affected histories use the full-category compatibility fallback, fetched in bounded queries and paginated in the UI. Search continues to cover the whole selected tab. No historical records are silently rewritten by viewing a page.
- Eligible-student forms show actionable roster validation errors and explain that an interrupted bulk upload may already have saved earlier rows.

As explicitly requested, the existing broad administrator users-document update policy and duplicate-face access to student_private (including its email fields) are unchanged. No separate biometric collection or new activation restriction was introduced.

## Functions

The current index exports only:

1. loginAdminWithId — retains ADMIN-001 compatibility.
2. createAdminAccount — privileged administrator provisioning.
3. manageAtlasTrash — archive/restore/purge, including Auth disable/delete.
4. manageAtlasMaintenance — privileged bulk cleanup including Auth.
5. askAiAnalytics — protects the Gemini secret and server processing.

The Flutter code no longer calls loginStudentWithId, updateStudentDetails, updateAdminDetails, reviewExcuseLetter, deleteStudentAccount, deleteEvent, deleteAdminAccount, or manageAtlasImport. These have been removed from the index exports. Original source/generated legacy files remain in the ZIP to preserve all supplied files; their presence is not an active function export. Compiled JavaScript has been regenerated from TypeScript.

Removing an export does not by itself delete an already-deployed endpoint. If you never deployed manageAtlasImport, there is nothing to delete for that name. Do not deploy it with this version.

## Deployment — Windows CMD

Copy the actual project contents from `atlas-18-2-fixed/atlas-18-2/` into `C:\Capstone\atlas`. Keep your root pubspec, platform folders, Firebase app configuration and signing files.

Required rules and app update:

```bat
cd /d C:\Capstone\atlas
firebase deploy --only firestore:rules,firestore:indexes --project atlas-9b49e
flutter pub get
flutter analyze
flutter build apk --release
```

If Firebase offers to delete an index that is not present locally, select No unless you have separately confirmed it is unused. Wait for required indexes to become ready. No new package dependency or new Hosting return URL is required by this update. Existing Firebase email-action/return Hosting and Android deep-link setup must remain configured; test both email flows on a phone.

If the roster/trash/analytics backend changes from the earlier ZIP have not yet been deployed, build and update the five retained functions, two at a time:

```bat
cd /d C:\Capstone\atlas\functions
npm ci
npm run lint
npm run build
cd ..
set FUNCTIONS_DISCOVERY_TIMEOUT=120
firebase deploy --only functions:manageAtlasTrash,functions:manageAtlasMaintenance --project atlas-9b49e
firebase deploy --only functions:createAdminAccount,functions:loginAdminWithId --project atlas-9b49e
firebase deploy --only functions:askAiAnalytics --project atlas-9b49e
```

Use targeted deployment commands; an unrestricted functions deployment can offer to delete other production functions not represented by this ZIP.

### Optional cleanup of endpoints that are actually deployed

First check:

```bat
firebase functions:list --project atlas-9b49e
```

After all relevant phones use the updated app and you have checked external scripts/older clients, these are the unused-endpoint cleanup commands. Run only commands for functions that are present in your deployed list. The CLI prompts before deletion; no --force is used.

```bat
firebase functions:delete loginStudentWithId updateStudentDetails --region asia-southeast1 --project atlas-9b49e
firebase functions:delete updateAdminDetails reviewExcuseLetter --region asia-southeast1 --project atlas-9b49e
firebase functions:delete deleteStudentAccount deleteEvent --region asia-southeast1 --project atlas-9b49e
firebase functions:delete deleteAdminAccount --region asia-southeast1 --project atlas-9b49e
```

Deleting the old updateAdminDetails endpoint closes its legacy ability to change another administrator's Auth email. Hiding buttons in the new app cannot disable a previously deployed old endpoint. If manageAtlasImport was actually deployed despite the earlier plan, delete that endpoint separately only after switching the app to direct imports.

## First use

- Existing registered students must not register again. If not already done after the previous roster update, run Maintenance -> Prepare Existing Student Roster once and confirm the registered/unregistered directory.
- Install the new APK before testing direct imports. Test one event and two attendance rows (one registered, one unregistered) before a large historical upload.
- Imports remain foreground, online operations. Cancellation stops remaining rows, not a transaction already sent to Firestore. After interruption, review the result and retry the same file; completed identical rows are skipped. If an intervening edit conflicts with the preview, use REFRESH PREVIEW to review the latest rows rather than forcing an overwrite.

## Validation

- Functions TypeScript compilation and lint were run; all relative Dart imports and Dart syntax were checked.
- Firebase Emulator checks covered direct event/attendance import authorization, atomic summaries and logs, invalid times/points, no-sign-out conversion, point rounding, preview conflicts, existing manual edits, admin email ownership, and legacy history visibility.
- Regression checks covered registration/Auth login and offline cache, facial requests, maintenance, excuse handling, closure leases, 400 overlapping sign-ins/sign-outs and the 400-student closure write pattern. The closure fixture was updated to include the current Student ID mappings and createdAt fields.
- A focused roster claim test verifies that registration preserves an unregistered student's prior absence and points without rewriting UID-null attendance history.
- Flutter/Dart SDKs are unavailable here. Dart parsing is not Flutter type analysis or widget/device testing. Run flutter analyze and the release build locally, then check camera/GPS, email-return links, floating dialog placement and both administrator recovery routes on a real phone.

No production deployment, function deletion or production data changes were performed while preparing this ZIP.
