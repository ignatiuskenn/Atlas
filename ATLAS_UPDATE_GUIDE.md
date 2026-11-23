# ATLAS October 17 update

This update applies the eight items in Notes.docx and the agreed facial and
attendance changes. All original ZIP entries are included. The original upload
contains the Flutter lib folder and backend files, but no Android/iOS projects
or model assets. Merge the contents into your existing C:\Capstone\atlas project
and keep those existing folders. Your restored functions/src folder is retained.
The missing firebase.json is restored from the matching earlier project config.

## Commands to apply this update

Use Windows Command Prompt from your existing project:

```bat
cd /d C:\Capstone\atlas
flutter pub get
flutter analyze
flutter build apk --release
npm --prefix functions run build
set FUNCTIONS_DISCOVERY_TIMEOUT=120
firebase deploy --only firestore:rules --project atlas-9b49e
firebase deploy --only functions:deleteStudentAccount --project atlas-9b49e
```

Install the updated app on the pilot phones together with the new rules. Older
builds that update ongoing event counters do not follow these rules. The named
function deployment updates only the Auth-delete endpoint. Other deployed
functions are not changed by that command. Existing Storage rules, indexes and
email-return Hosting pages have no changes requiring deployment in this update.
If your existing firebase.json contains additional custom Hosting settings,
retain those settings when merging the restored configuration.

## Changes from the notes

1. Delete and processing feedback now uses the common floating surface with a
   clear action title, descriptive subtext, a progress bar and Cancel. Known
   roster/attendance counts and PDF bytes use measured progress. Steps whose
   completion percentage is unknown use an indeterminate bar and their actual
   phase. This avoids inventing a percentage for an opaque Firebase request.
2. Closed, deleting and finalizing events are excluded from the offline capture
   selector. The selector follows live event changes while connected. A fully
   offline phone can only know the most recently cached event state.
3. Registered-student deletion continues to use an Auth-only function, followed
   by direct client cleanup of attendance, profiles, mappings, face templates,
   requests and files. The function now supports legacy admin profiles whose
   role/isActive fields are absent while still requiring an active authoritative
   admin user, a deletion marker, an audit receipt and a non-admin target.
   Inactive or conflicting administrator roles are rejected. Interrupted cleanup
   remains resumable. Deploy deleteStudentAccount before testing this workflow.
4. Previously cached offline requests remain submittable after event closure.
   Valid captured times still replace absent records and correct student/event
   counters and servicing points. Network, permissions and temporary closing
   failures remain retryable. Permanent validation failures are retained locally
   in Rejected with their reason; no extra rejection document is uploaded.
5. Admin attendance tabs rebuild as soon as selection changes, refresh the
   selected data and listen for attendance changes. Loaded cards remain visible
   while refreshing. A changed query resets to its first page to avoid stale
   pagination cursors. Existing pagination size remains 10 records.
6. Rejecting an excuse letter requires a comment of 1–500 characters. It is
   stored in the existing reviewNote field and shown to the student and admin.
   Re-accepting a rejected letter clears its rejection note and applies the
   existing atomic excuse/summary/points logic.
7. Email changes use Firebase Auth's verified-email-change flow, preserving
   account identity and Auth email uniqueness. Collision errors are explicit
   when Firebase returns them. With email enumeration protection, Firebase may
   intentionally return no availability error and suppress an email for an
   already-used address. The app must not interpret that as proof an address is
   available; another account's address is not adopted. No public email lookup
   or new Cloud Function is introduced. Official behavior:
   https://docs.cloud.google.com/identity-platform/docs/admin/email-enumeration-protection
8. Offline cards include Delete. Deleting a locally pending/rejected request
   removes that saved request. Deleting server-side request history removes only
   that history, never already-recorded attendance or its points. Ownership is
   checked in Firestore rules. An already-sent attendance commit may still finish.

## Facial capture and matching

Both enrollment and recognition use the same real preview geometry and detected
face bounding box. The subject must be reasonably sized and centered inside the
outline continuously for at least 1.5 seconds. Moving outside it resets the hold.
There are no eye-open, head-angle or sharpness gates. Natural small movement is
allowed; slow preview processing has a bounded observation-gap tolerance.
Distant people outside the guide are ignored; two comparably large faces inside
it block capture.

Enrollment measures face-region brightness in the preview before taking a photo.
Too-dark, too-bright and positioning blockers appear in a centered red container.
There is no second post-capture brightness rejection. The captured image can
still fail local liveness or face extraction, which are separate checks.

Face matching is 0.70, defined in MobileFaceNetService.recognitionThreshold.
Offline validation and rules use the same floor. Passive liveness runs locally
for both enrollment and recognition at an initial 0.80 live-score cutoff in
atlas_liveness_service.dart. Scores are not displayed in error messages.
These are initial settings, not measured accuracy guarantees. Test genuine
faces, photos/spoofs and your actual phone/lighting combinations. Camera and
biometric computation use the phone; these checks do not call Cloud Run.

## Attendance and closing at the same time

After local verification, uploading first acknowledges a compact marker at:

```text
attendanceSubmissions/{eventId}__{studentId}__{action}
```

Its fields are identity, event, action, request ID, captured time, server-created
lease time and state. Each field is used for ownership, idempotency or closure.
Markers are separate from completed attendance, so they never inflate counts or
appear as a completed student attendance card.

The marker and the event phase are checked in a transaction. If the marker is
acknowledged first, closure sees it. If closure starts first, a new marker is
blocked and the verified request remains retryable after closure. A request
still on a disconnected phone cannot be known to the administrator.

Closure switches to finalizing, stops admission of new markers, and waits on one
live query for acknowledged pending uploads. An active marker may complete its
attendance during finalizing. Attendance, student totals and marker completion
are one atomic transaction. The event document is not written by these uploads.

A marker expires 120 seconds after its server timestamp. Retrying does not
extend an active marker. This prevents a dead battery, disconnected phone or
abandoned request from holding closure forever. After every active upload has
completed, cancelled or expired, the finalizer processes the active student
roster and builds event totals once. A cancelled closure can be resumed.

This adds a small per-attempt marker write and its completion update in exchange
for the requested closure protection. It does not reduce the number of writes
compared with the earlier two-document ongoing attendance transaction. It avoids
having 400 students update a single shared event document. Expired/unacknowledged
requests can still legitimately be marked absent initially; valid late uploads
then replace that record and correct the points.

During ongoing events, attendance updates the individual attendance record and
student summary. Event counters are calculated at closure. A valid late request
to a finalized closed event also updates event totals atomically. For a standard
two-signature event at 20 points/signature: absent contributes 40, inOnly/outOnly
20, present/excused 0. Existing no-sign-out event handling is retained.

## Upload reliability and cancellation

Verified requests are saved by UID/event/action with a stable request ID before
network work. In-flight duplicates share an attempt. Transient failures retry
with bounded backoff and check for a lost server acknowledgement. Local cache
cleanup failure cannot turn a confirmed commit into an upload failure. RETRY
reuses the verified request instead of requiring another face scan.

Unchanged attendance fields and redundant receipt fields are omitted. Required
identity, signature times, applied status/points, request IDs and rule fields
remain. No attendance photo is uploaded. These changes cannot guarantee delivery
over an unavailable network or demonstrate 400-user capacity without a load test.

Connection errors use the requested connection heading/subtext. Permission,
account, schedule, liveness and matching errors retain their own explanations.
Loading text describes the current client/Firebase phase; it does not claim to
measure internal server work that Firebase does not expose.

Cancel stops remaining client steps, retries and active PDF transfer tasks when
possible. It cannot undo an already-sent commit or stop an already-running
function. Pending markers expire and multi-step deletion/closure can be resumed.
Check the actual record before replaying a cancelled operation.

## Verification performed

- TypeScript backend compiled successfully.
- Full backend ESLint check passed.
- All 21 backend tests passed, including seven new Auth-deletion authorization,
  legacy-profile, idempotency and fixed-size/no-Firestore-write checks.
- Firestore emulator regressions passed for online sign-in/out, offline 0.70
  validation, late absent-to-inOnly-to-present points, registration and verified
  email mirrors.
- Twelve independent concurrent ongoing submissions passed without changing the
  shared event document. This is not a 400-device load test.
- Reservation tests passed for acknowledged uploads during finalizing and denial
  of unknown, expired, wrong-owner and non-atomic requests. History deletion
  preserves attendance; rejected excuses require a reason and matching audit.
- All 71 Dart files passed syntax parsing, relative-import checks and preservation
  of original public types. Shared widget call sites were checked against their
  constructor parameters, including recovery fields/buttons and progress APIs.
- Final ZIP integrity and preservation of every original archive entry checked.

Flutter/Dart analysis, Android compilation, rendered Flutter UI and real-camera
liveness were not available in this workspace. Run flutter analyze and the build
locally, then test these flows on the pilot phones before rollout.

## Phone checks

- Enrollment: move off-center, darken/overexpose the face, and confirm the red
  guidance blocks capture. Center for 1.5 seconds and test real-face liveness.
- Recognition: look away from the guide, return to center, and verify the hold
  restarts. Fail the network after verification and retry without another scan.
- Closure: upload from a student while another phone closes the event. Confirm an
  acknowledged marker is awaited and does not itself count as attendance. Repeat
  with an abandoned request, then submit a valid late request after closure.
- Offline: closed events are hidden for new capture; previously saved requests
  still submit. Check Pending/Accepted/Rejected and deletion of each type.
- Nora: delete a freshly registered student and verify Auth, profiles, face data,
  attendance and event totals. Interrupt cleanup and test Resume Delete.
- Ian: switch attendance tabs rapidly, edit a status and submit attendance from
  another phone; verify updates appear without pulling to refresh.
- Excuses: reject with an empty reason, reject with a reason, check the student's
  view, then re-accept and check counters and zero points.
- Email: attempt an already-used address and a new address. Confirm the former
  never changes account ownership and the latter changes only after verification.
