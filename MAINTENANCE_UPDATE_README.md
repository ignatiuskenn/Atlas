# ATLAS concurrency and maintenance update

This ZIP preserves every file supplied in atlas-17-2.zip, including unchanged files. New files and compiled function outputs are included. Merge the atlas-17-2 folder contents into C:\Capstone\atlas. Keep your existing pubspec.yaml, Android folder and firebase.json: those were not included in the uploaded archive.

## What changed

- Maintenance is hidden from ordinary admins and checks the super-admin role and active profile again when opened. Backend restore, purge and bulk operations independently enforce access.
- Maintenance provides Excel downloads for students, events, logs and servicing. There is NO delete-servicing button.
- Event exports retain the per-event worksheet convention. Student, event and servicing reports include both numeric points and a time equivalent (one point equals one minute). No time field is written to Firestore.
- Maintenance has permanent Delete all students, Delete all events, Delete all logs and Delete all data actions. Permanent actions use a solid red floating confirmation requiring the exact text `i understand`.
- Students, events and admins have trash/restore/permanent-delete controls. Normal admin deletion disables Authentication and archives the profile and child data. Self-deletion and deletion of super admins are blocked.
- Bulk student deletion includes active and trashed registered students and eligible student entries. Surviving event summaries are adjusted. Bulk event deletion includes active and trashed events and adjusts surviving student summaries and points.
- Delete all data removes application collections, arbitrary child collections, trash and Storage files. Live admin profiles, their user documents, ID mappings, Authentication accounts and their child collections are preserved. Trashed admins and their Authentication accounts are removed. Minimal resumable operation receipts are kept beneath the initiating admin's preserved document; these contain operation status rather than deleted student/event data.
- Excused points use half the absent penalty and round halves upward: 7.5 -> 8. New/recalculated attendance uses the rounded value. Existing historical fractional records are not silently bulk-rewritten; an excused record recalculated or restored uses the new rule.
- Function CPU settings for trash and maintenance remain fractional CPU, 256MiB, one instance and concurrency one.

## Deploy before installing the updated app

Use Windows Command Prompt:

```cmd
cd /d C:\Capstone\atlas
set FUNCTIONS_DISCOVERY_TIMEOUT=120
npm --prefix functions run build
npm --prefix functions run lint
firebase deploy --only firestore:rules,firestore:indexes,storage --project atlas-9b49e
firebase deploy --only functions:manageAtlasTrash --project atlas-9b49e
firebase deploy --only functions:manageAtlasMaintenance --project atlas-9b49e
firebase deploy --only functions:deleteStudentAccount --project atlas-9b49e
firebase deploy --only functions:deleteEvent --project atlas-9b49e
firebase deploy --only functions:deleteAdminAccount --project atlas-9b49e
firebase deploy --only functions:createAdminAccount --project atlas-9b49e
firebase deploy --only functions:updateStudentDetails --project atlas-9b49e
firebase deploy --only functions:updateAdminDetails --project atlas-9b49e
firebase deploy --only functions:reviewExcuseLetter --project atlas-9b49e
firebase deploy --only functions:loginStudentWithId --project atlas-9b49e
firebase deploy --only functions:askAiAnalytics --project atlas-9b49e
flutter analyze
flutter build apk --release
```

Functions are deployed individually to avoid simultaneous deployments. If Firebase asks whether to delete an index not in this file, select No until its purpose is checked. The actorUid/createdAt logs index has been included alongside existing indexes.

The updated deleteAdminAccount replaces the old Auth-only hard-delete endpoint. Older app versions requesting hard deletion receive an instruction to update. The new app uses manageAtlasTrash.

Do not add Storage lifecycle or Firestore TTL policies to the trash collections: no automatic removal is implemented.

## Interrupted permanent deletion

- Data deletion is intentionally permanent; it is not globally atomic across Firestore, Storage and Authentication.
- The server processes a bounded step and checkpoints its progress. The app continues the same operation until it finishes.
- Student/event/all-data deletion pauses new Firestore/Storage writes and server-side administrator mutation requests. Logs-only deletion keeps attendance and unrelated file writes available while blocking audit writes. Already-running supported administrator functions share the operation lock so bulk deletion waits for them to finish.
- The progress overlay can pause after the current server step. It does not undo completed deletions or cancel an already-sent server request.
- If the connection fails or the app closes, return to Maintenance and choose Resume deletion. A super admin can resume the saved operation, including an operation started by another super admin.
- Do not start a different permanent deletion while one is paused. The write barrier remains active until the original action finishes. A crashed function's lock can take up to ten minutes to expire.
- Restore operations interrupted before bulk deletion must be completed in Trash first. Error messages identify this prerequisite.
- Authentication must exist for ordinary restorable trash. Bulk permanent deletion also handles a student whose Auth account is already missing.
- Direct external Auth sign-ups and independently deployed old backend triggers are not controlled by Firestore rules. Retire unused deployed functions/triggers and avoid new sign-ups during Delete all data. This code does not modify your project's Authentication provider configuration.

## Validation performed

- TypeScript build and ESLint passed.
- 21 existing backend unit tests passed (unit mocks were updated for the new maintenance guard dependency).
- Auth, Firestore and Storage emulator integration checks passed for admin trash/restore/purge, student/event permanent bulk deletion, retained administrator accounts, interrupted jobs, missing checkpoint recovery, write barriers and deletion of arbitrary orphan child collections.
- Trash regression checks included archiving and restoring a 400-student event with exact counters and points.
- Firestore/Storage rules checks passed for permissions, rounded excused penalties, online/offline attendance, acknowledged closing reservations and verified registration. False email-verification attendance exceptions remain as previously configured.
- Changed Dart files were syntax-parsed and formatted; new icon references and relative imports were checked.
- A Flutter analyzer/APK build was NOT run here: this uploaded archive does not contain the complete Flutter build configuration, and Flutter is unavailable in this environment. Run the commands above in your complete local project before distributing the APK.
- No live project data was modified, and production quota exhaustion was not simulated.

## Quick app checks

1. Sign in as an ordinary admin: Maintenance must not appear. Opening its route directly must deny access.
2. Sign in as a super admin: verify all four downloads save usable XLSX files. Servicing must have only a download button.
3. Move an ordinary admin to trash, confirm login is disabled, then restore from Maintenance. Confirm the same credentials work. Your own account and super-admin accounts must not be deletable.
4. Trash and restore a student/event and confirm attendance, summaries and points agree. With a missing counterpart still in trash, shared attendance stays archived until both are restored.
5. On disposable test data, verify a permanent-delete button remains disabled until `i understand` is entered. Pause after a step and resume; verify the final counts and remaining admin access.
6. Verify 15 absent points produce 8 excused points when the half penalty is recalculated. Confirm 100 points exports as 1 Hour 40 mins while retaining the numeric 100 column.

## Attendance concurrency changes

- Attendance submissions no longer write the shared parent event counter document. Each writes its canonical attendance document, the corresponding student summary and its own receipt/reservation when applicable.
- The admin event-details page derives current totals from a single attendance listener. Parent event counters are closure-time snapshots; late attendance can make those stored snapshots stale. Event exports and attendance analytics use canonical attendance for current totals.
- The page displays 10 cards at a time. This is presentation pagination; its attendance listener reads the entire selected event initially, then receives changes. It does not repeatedly download all attendance on every update.
- Closure saves a fixed roster and cursor in attendanceClosures, renews an ownership lease, and fences a displaced owner. Another admin opening the event page can resume an interrupted closure. With no admin app open there is no background worker; another owner can recover after the three-minute lease expires.
- Definitively rejected saved attendance can be replaced with NEW SCAN. Requests with an unknown network outcome remain saved so retrying cannot silently duplicate attendance.
- Online and offline GPS use the same maximum 50-metre accuracy. Mock, stale and invalid coordinates remain rejected. Offline capture uses device location without requiring Wi-Fi or mobile data; satellite reception, precise-location permission and device settings still matter. Actual event location/time are validated when the saved request is submitted online.
- Face comparison remains 0.70 and liveness remains 0.10. Phone-side checks are retained as requested. Client-side checks are not proof against a modified client.
- Student dashboard event subscriptions are restricted to upcoming/ongoing events (20). Event paging avoids count aggregation on every unrelated detail update.

## Important rollout note

Deploy the rules, indexes and listed functions above, then rebuild and distribute the updated app to all users. Older builds that still try to update the parent event counters will be denied by these rules. Schedule a coordinated rollout before an attendance session. No production changes were deployed by this update.

Keep startScheduledEvents as requested. Targeted deployment does not remove old deployed triggers: inspect firebase functions:list and retire only functions you have confirmed are unused.

Existing student accounts sharing campus Wi-Fi do not consume the new-account-creation-per-IP allowance when submitting attendance. Authentication sign-in has separate protections and quotas.

## Additional validation

- 400 simultaneous late-attendance transactions committed in the Firestore emulator, with automatic retries; replayed request IDs did not duplicate counts. The shared event document remained unchanged. This is not a production latency or campus-network guarantee.
- Rules integration checks passed for ongoing/closed online and offline attendance, 50-metre GPS acceptance, unverified-token attendance exceptions, reservation completion, atomic student summaries, closure ownership and logs-only maintenance.
- Maintenance/trash recovery and permanent deletion regression checks passed. AI checks processed 500 student profiles, 50 events and 20,000 attendance records; the external AI API was mocked.
- TypeScript build, ESLint and 21 backend unit tests passed. The 13 changed/new Dart files were syntax-parsed and formatted. A full Flutter analyzer/build and real-device GPS/camera tests still need to run locally.
