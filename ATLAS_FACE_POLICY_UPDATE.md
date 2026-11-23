> Historical note for the previous face/registration update. The current face-outline/GPS behavior and complete setup are documented in ATLAS_CURRENT_BEHAVIOR_AND_SETUP.md.

# ATLAS: enrollment quality, cached face policy, and pending registration

This update starts from the uploaded atlas-19-fixed(1).zip. Every original ZIP
entry is retained. Unrelated original entries are preserved byte-for-byte.
No Cloud Function, Storage rule, GPS acceptance rule, attendance scoring, import
implementation, or profile/attendance schema is changed by this update.

## What changed

- Enrollment alone uses tighter guide alignment: horizontal tolerance 7% of guide
  width, vertical tolerance 8% of guide height, at least 90% bounding-box overlap,
  and a reasonable minimum face size. Attendance guide limits are unchanged.
- Enrollment checks face-region exposure and clarity in the live camera buffer.
  Too-dark, too-bright, blur, and centering messages use the existing central red
  floating notice. Any failure resets the 3-second hold countdown.
- Enrollment requires at least six observations over that hold and resets when
  the face position/size drifts materially. The captured crop is rechecked for
  centering before its embedding is accepted.
- Preview sharpness uses a conservative Laplacian-variance floor of 25. This is
  an image-quality heuristic, not a guarantee against every blurred image or a
  photograph. Tune on actual pilot phones if needed. Liveness remains off by
  default; this update does not silently turn it on.
- All existing face-score thresholds read from one cached Firestore policy.
- Email verification includes Back to form (keep attempt), Save and finish later,
  and Cancel registration, with confirmation and success/error feedback.
- Back from registration prompts to save or discard an existing pending attempt.
- Discard checks for a completed users document and refuses to delete a completed
  account. It deletes only the pending Auth identity, then clears the saved scan.
  It requires internet and recent sign-in; failure keeps the draft for retry.
- A recently checked Auth user is reused during email sending to avoid an
  immediate duplicate reload. No background verification polling was added.

## Firestore face policy setup

Deploy the included firestore.rules FIRST:

    cd /d C:\Capstone\atlas
    firebase deploy --only firestore:rules --project atlas-9b49e

In Firebase Console > Firestore Database > Data, create:

    Collection: atlas_settings
    Document: face_policy

Add these fields as Number values, NOT strings:

| Field | Default |
| --- | --- |
| attendanceMatchThreshold | 0.70 |
| duplicateFaceThreshold | 0.95 |
| livenessThreshold | 0.0 |
| enrollmentConsistencyThreshold | 0.75 |
| liveSampleConsistencyThreshold | 0.75 |

A matching JSON reference is included as face-policy.defaults.json. This is a
reference object, not a Firebase CLI database import file.

- Each threshold is a 0..1 model score, not a calibrated probability.
- Matching/duplicate/consistency values must be >0 and <=1. Liveness permits 0
  (disabled); a positive value enables the existing detector in BOTH enrollment
  and attendance. Higher matching/liveness minima are stricter. A higher
  duplicate threshold flags fewer faces as duplicates.
- The two consistency values control the existing multi-sample helper methods;
  the current single-capture UI does not suddenly collect multiple samples.
- The app loads its encrypted local policy before its first screen and attaches
  one Firestore listener. A server update, including a Console edit, updates the
  in-memory values and saved cache. No Cloud Function is involved.
- An offline/disconnected/background-suspended phone cannot receive an immediate
  remote update. It retains its saved policy and catches up on reconnect/resume.
- If the document/field is missing or invalid, the shipped default is used. The
  server uses the same attendance fallback. Do not enter percentages or strings.
- The exact numeric document is publicly readable so the first registration
  camera can use it; it must contain no names, emails, or biometric data.
  Client writes are restricted to superAdmin and blocked during maintenance.
- Offline receipt rules enforce the CURRENT server match threshold in the same
  atomic transaction as attendance. A request captured under an older, lower
  threshold may require a new scan if its score is below a newly raised minimum.
  A modified client cannot bypass that rule by changing its local cache.
- A new policy affects rebuilt apps only. Existing installed builds must update
  to use the listener. Settings do not travel to older APKs automatically.

## Online location versus offline location: findings from this ZIP

Online CheckLocationPage requests one bestForNavigation position, with a
25-second timeout. It rejects invalid/mock/old/inaccurate fixes (shared policy:
accuracy <=50 m and age <=2 minutes), then compares the measured distance with
the current event radius. Outside students are stopped and shown directions.

Offline request creation listens to improving positions: normal Android provider
for up to20 seconds, then LocationManager fallback up to40 seconds if needed.
It requires a fresh fix (<=30 seconds old, at most5 seconds in the future),
accuracy <=50 m, valid coordinates and no mock location. It does not enforce a
possibly stale event radius or opening time while creating the request. On
submission, the saved capture is validated against current server event details,
actual windows/location/radius, ownership, face score, and atomic student totals.

Thus offline is not inherently more accurate: it has a more patient acquisition
strategy and fewer creation-time gates. The online single fix can be less settled.
GPS remains usable without Wi-Fi/data, but uploading needs an internet connection.
Both policies permit up to50 m uncertainty, which is not guaranteed precise
positioning at a tight venue boundary. This update leaves both GPS flows intact.

## Email verification: findings and behavior

Delivery delay cannot be diagnosed from source alone. The sequence includes Auth
requests, eligibility checks, email sending, then Auth reload/token refresh,
duplicate-face comparison and profile saving when the user returns. In this ZIP,
duplicate comparison happens at completion AFTER email verification; it does not
run before sending the email. Inbox/spam filtering and network/server latency can
also contribute, but no particular cause is confirmed without logs.

- The existing draft store keeps identity and face embedding encrypted for up to
  24 hours; passwords and camera photographs are not stored.
- Save and finish later keeps that draft and signs the pending account out. On
  return, the form/scan are restored; enter password and confirmation to resume.
- Closing verification returns to the form while preserving the attempt.
- Cancel registration is explicit. The account must not already have a completed
  users document. The roster and school attendance data are not deleted.
- If a signed-out draft needs cancellation, enter its password in the restored
  form or resume it first. Firebase may require recent authentication.
- Existing email links can verify a retained pending account; verified status
  alone does not complete ATLAS registration until the app commits the profile.
- Deleting a pending Auth identity invalidates that identity's verification flow.
- Expiring/removing the device draft is not a server-side scheduled deletion of
  a pending Auth account. A later attempt can sign in to that pending identity
  after proving its password and rerunning eligibility/enrollment checks.
- The system/device clock still governs the existing local draft expiry.

## Imports and unregistered students

Yes: the current attendance import resolves student_ids/{StudentID} to a permanent
studentRecordId. It does not require the roster student to have an Auth account.
Prepare the eligible roster first, import events, then import attendance with the
academic Student ID and EVT event code. Attendance imports require a finalized
closed event and valid record details. The student remains Unregistered, with
history and points, until registration links Auth to that same permanent record.
An event-only import does not create attendance/absences for every student.
Unregistered roster students cannot personally log in or submit attendance.

## Local validation and rollout

Completed here: Dart syntax parsing; Firebase Firestore emulator checks for policy
permissions/defaults and attendance rules; 400 overlapping sign-ins and400
sign-outs, idempotent request IDs, late offline updates and atomic student totals.
The tests exercise rules/transactions; they are not physical phone/GPS/camera tests.

A Flutter/Dart SDK is not installed here. Full flutter analyze, Flutter unit tests,
release compilation, and actual camera/email UX testing must run on your machine:

    flutter pub get
    flutter analyze
    flutter test test/atlas_face_policy_test.dart test/atlas_enrollment_preview_test.dart
    flutter build apk --release

Test on at least one low-end and one newer phone: off-center, motion, blur, dark,
glare, successful3-second countdown; offline restart retaining thresholds; manual
Firestore threshold changes; resume verified pending registration; cancel pending
registration with/without internet. Never uninstall with unsent offline requests.

No Functions deployment or new index deployment is required for this update.
Rebuild/distribute the APK; copying Dart files does not change installed apps.
