# ATLAS 27 update

## Included changes
- Previous location fix merged into the uploaded build: online takes one reading per attempt and tries up to three times with loading throughout; offline takes one fresh reading and accepts up to 100 m uncertainty. Mock locations, event radius and attendance times remain enforced. Location permission is requested at app startup.
- Maintenance -> Update students: CSV or XLSX preview, year/section updates, and a list of students missing from the file. All registered and unregistered students in the live roster are included. Missing students are permanently deleted only after explicit confirmation by a super admin.
- Kept students retain their identities, names, Auth accounts, face data, attendance and points. Their eligible-student year/section are updated too.
- Deleted students use the existing server cleanup for linked Auth accounts, profiles, ID mappings, face-change requests, attendance and related files. Previously trashed students are not selected by this live-roster upload.
- Preview changes are checked again before applying. If the roster changed, choose the file again. Interrupted work can be resumed from Maintenance. Normal writes are paused while a roster update is running or paused; resume it to finish.
- Account -> Register a face now opens the capture flow automatically, without the extra first-enrollment confirmation. Initial enrollment remains approval-free and immediately caches the saved face. Existing-face replacements keep their approval flow.
- Admin Student Details -> tap the Servicing Points card to clear/unclear a student. Clear saves cleared:true and removes uncleared; unclear saves uncleared:true and removes cleared. Clearing does not erase or zero points. The card becomes solid green with CLEARED, then returns to points/time when uncleared. Both actions are logged.
- New/touched feedback uses shared ATLAS components and concise wording. Actual connectivity failures show the weak/no internet message. Permission errors and slow servers are not automatically called internet failures.

## Update-file columns
StudentNo,Year,Section
26-12345,2,A

Include EVERY live student you want to keep. An omitted student will be permanently removed after confirmation. You can also use the eligible-student format with names: extra name columns are ignored. Export-style studentId/yearLevel/section headers are accepted. Students unknown to the roster must be added first. The app has a Download Template button.

## Deploy and build (Windows Command Prompt)
Apply these files to your existing C:\Capstone\atlas Flutter project. This archive preserves the upload's contents; the upload did not contain a root pubspec.yaml or native Android/iOS folders.

```bat
cd /d C:\Capstone\atlas
flutter analyze
cd functions
npm install
npm run lint
npm run build
cd ..
set FUNCTIONS_DISCOVERY_TIMEOUT=120
firebase deploy --only firestore:rules,functions:updateStudentRoster --project atlas-9b49e
flutter build apk --release
```

Only updateStudentRoster is a new callable. Storage rules and other functions were not changed. Deploy rules and this callable before using the new app. The existing delete/trash code is reused inside the new callable.

## Validation
- TypeScript compilation and ESLint checked.
- Firestore/Auth emulator tests passed for super-admin access, preview changes, confirmation, resume, registered/unregistered deletion, Auth cleanup, event attendance counters, protected kept students and idempotent completion. Storage cleanup was tested with a simulated bucket; no production data was accessed.
- Firestore rule tests passed for clearance permissions, mutually exclusive flags, unchanged points, maintenance blocking and super-admin-only update plans.
- Dart source parsing passed. The file parser and actual online GPS-check method passed standalone Dart tests with simulated providers.
- Full Flutter analysis/build, physical camera and GPS testing were not run here. Test the APK on a phone before distributing it.
