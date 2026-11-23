> Current model migration: see ATLAS_FACENET128_MIGRATION.md. FaceNet-128
> replaces MobileFaceNet for new inference. Model input is an unmasked detected
> face crop, not the earlier silhouette-masked guide crop. Model migration
> instructions below supersede older model/dimension notes in this document.

# ATLAS current behavior and setup

This guide describes the source in this ZIP, including the previous enrollment,
face-policy and registration update. It does not establish which APK, rules or
functions are currently deployed to your live Firebase project.

## 1. This update

- GPS quality limits are stored in Firestore and cached encrypted on the phone.
- Both online and offline capture use the shared quality policy and acquisition
  helper. Mock locations remain prohibited; no setting disables that check.
- Online location listens for fresh, accurate fixes rather than taking one fix
  and immediately declaring failure. Android uses the normal provider for up to
  20 seconds, then LocationManager for up to40 seconds if no usable fix arrives.
- An acceptable first fix outside the event radius gets up to8 seconds of further
  sampling before the outside result. An acceptable inside fix can finish early.
- The online page shows actual acquisition/checking stages, an indeterminate
  progress bar, and a cancel button. Cancellation/disposal releases its stream
  and timers. Moving the online page to the background cancels acquisition.
- Online re-reads current server event coordinates, radius and attendance phase
  after GPS acquisition, then checks distance against those latest values.
- Offline capture does not enforce a stale event radius or schedule. Submission
  continues to validate the saved request against the current actual event.
- Firestore's completed-offline-receipt rule uses the configured accuracy limit.
- Service-point calculations, event closure, imports, excuse reviews, existing
  record identities and Cloud Function source are otherwise unchanged.

## 2. Deploy and configure

Extract the project root over your working project, preserving your own signing
keys/configuration. From C:\Capstone\atlas run:

    firebase deploy --only firestore:rules --project atlas-9b49e

No new function, Storage rule or index deployment is needed for this update.

In Firebase Console > Firestore Database > Data create:

    Collection: atlas_settings
    Document: location_policy

| Field | Type | Default | Allowed |
| --- | --- | ---: | --- |
| maximumAccuracyMeters | Integer Number | 50 | 1..100 |
| maximumReadingAgeSeconds | Integer Number | 30 | 1..120 |

Use whole integers, not strings or floating-point typed numbers. The included
location-policy.defaults.json is a reference object, not a Firestore CLI import.
A missing/invalid field falls back to50 m or30 seconds. Deleting the document
restores defaults when connected phones receive the deletion.

These are public numeric configuration documents: do not place personal data
inside them. The app may GET the exact document before registration; client writes
require superAdmin and are blocked during maintenance. Console/IAM administrators
can edit it directly, so the app and rules also validate values defensively.

Then run locally:

    flutter pub get
    flutter analyze
    flutter test test/atlas_face_policy_test.dart test/atlas_enrollment_preview_test.dart test/atlas_gps_policy_test.dart
    flutter build apk --release

Distribute the newly built APK. Older installed APKs do not acquire new behavior
just because rules or configuration change. Keep your existing signing identity
for compatible updates. Do not uninstall while offline requests remain unsent.

If continuing to use your separate APK Hosting site:

    copy /Y "build\app\outputs\flutter-apk\app-release.apk" "apk-download\atlas.apk"
    firebase deploy --config firebase.apk-hosting.json --only hosting --project atlas-9b49e

Those commands assume your previously created apk-download folder and separate
Hosting configuration still exist locally. This ZIP does not deploy anything.

## 3. What accuracy and age mean

Accuracy is the phone's estimate of horizontal uncertainty. A reading reporting
15 m is accepted with a50 m limit; a reading reporting80 m is not. That estimate
is not a guarantee of actual error and is not extra attendance distance.

The event radius is a separate per-event value. A radius of30 m still means the
measured coordinates must be within30 m of the event coordinates. The50 m quality
limit never expands that radius. Near boundaries, GPS can still misclassify a
student; try an open area and let GPS settle rather than loosening radius silently.

Age is how long ago the position was measured, checked when acquiring GPS. Default:
no older than30 seconds and no more than5 seconds into the future. The5-second
clock allowance is fixed. Implausible future timestamps fail; use automatic time.
Lowering the maximum age or uncertainty makes acquisition stricter and can make
some phones wait longer or fail to obtain a suitable fix.

Offline request age is different from GPS age. A fresh GPS reading can be saved
with a face scan today and submitted later. Its eventual upload is compared with
the event's actual capture windows, not rejected simply for waiting in the queue.
The reading-age setting controls acquisition in the app, not a retroactive
expiry for already saved offline requests.

## 4. Cached settings and remote changes

The app restores encrypted face/location settings before its first screen, then
keeps one Firestore listener for each policy document. When a server snapshot
arrives, memory and the local cache change. No Cloud Function handles this.

An offline, suspended or disconnected phone cannot receive an instant remote
change. It uses saved values and catches up when connected/active again. There
is no network-only dependency for launching facial or GPS checks with a valid
existing local student profile. A first install has safe defaults.

Offline submissions are checked against current server score/accuracy limits.
Tightening limits can reject an older queued request whose recorded evidence no
longer qualifies. A new capture may help if the event's valid window is still
open; otherwise an administrator may need to review the attendance. Do not assume
changing a setting retroactively makes every queued request valid.

## 5. Face thresholds

Firestore document: atlas_settings/face_policy.

| Field | Default | Effect |
| --- | ---: | --- |
| attendanceMatchThreshold | 0.70 | Minimum attendance cosine similarity |
| duplicateFaceThreshold | 0.95 | Similarity at/above this flags another profile as duplicate |
| livenessThreshold | 0.0 | Zero bypasses detector; positive values enable it |
| enrollmentConsistencyThreshold | 0.75 | Existing multi-sample enrollment helper |
| liveSampleConsistencyThreshold | 0.75 | Existing multi-sample consistency setting |

These are model scores, not calibrated percentage probabilities. Thresholds are
numeric >0..1, except liveness permits0. Raising matching/liveness is stricter;
raising the duplicate threshold flags fewer faces. Current enrollment uses one
capture, so exposing consistency helper settings does not add extra captures.

The face model remains the supplied192-dimensional MobileFaceNet, model version
3.0. The embedding pipeline/model is not replaced by the GPS update.

## 6. Roster and registration

Administrators add eligible students individually or by CSV. Each eligible student
has a permanent students record and student_ids mapping before creating an Auth
account. An unregistered student can accumulate school attendance and penalties,
but cannot log in or personally submit attendance until registration completes.

Registration checks Student ID format, approved eligibility/identity, existing
claims and face enrollment. It creates/resumes a pending Firebase Auth account,
sends email verification, and saves a short-lived encrypted device draft.

After email verification, the app refreshes Auth and completes eligibility,
duplicate-face comparison and the atomic account/profile claim. In this source,
the full duplicate comparison is at completion, after verification. Registration
links Auth to the permanent roster profile; existing history and totals are not
reset. Existing registered students are not required to register again.

The numerical duplicate comparison reads compatible stored embeddings directly.
It needs no initialized face-list function. Screening happens in client code;
Firestore rules do not execute cosine comparison over all other students.

## 7. Enrollment camera

The live preview checks face alignment, usable exposure, clarity and steady
positioning. It needs a face of suitable size, near the visible guide center,
with sufficient overlap; nearby competing faces are rejected.

Both capture pages now use a larger head-shaped contour only, with no outer oval
or drawn eye/nose/mouth markers. The preview is clipped to that contour. A valid
subject must fill enough of the guide, remain centered, have at least98% bounding
box overlap with the guide bounds, and keep detected landmarks within its contour.
Only one detected face centered within the guide is allowed. Enrollment minimum
size is68% of guide width and72% of height; attendance is60% and65%. Enrollment
horizontal tolerance remains7% and vertical8%; attendance retains10% and12%.
Exposure limits remain
70..195 normalized preview luminance. Preview sharpness floor25 is a conservative
heuristic needing physical-phone calibration, not proof against every blur/photo.

The3-second countdown resets on a blocking preview check or significant motion.
Enrollment requires at least six observations. Slow phones can therefore take
longer than3 seconds. The actual crop is checked again for centering before its
embedding is accepted. Attendance also rechecks the actual crop before matching.
The retained crop is a lossless PNG: outside-contour pixels are neutral gray and
source metadata/thumbnails are not copied. The sensor and live detector still
receive full frames and the shutter temporarily produces a full image; those
original files are removed by the capture cleanup. A background object already
inside the contour is not semantically segmented out. The app stores embeddings,
not the cropped photo, in the normal registration/attendance flow.

A valid captured scan can then be confirmed and returned to registration.
Thresholds, model file/dimensions and existing student templates are unchanged.
Framing/masking can affect recognition or optional liveness scores, so test both
new enrollment and already-enrolled accounts on actual phones before rollout.

Liveness stays OFF at the default0.0. Centering/clarity and face detection do not
by themselves reliably distinguish a real person from a photograph.

## 8. Pause, resume or cancel verification

- Back to form keeps the attempt and lets the student review fields.
- Save and finish later retains the encrypted draft for up to24 hours and signs
  out the unfinished Auth session. Resume from Registration with the password.
- Passwords are not saved; identity fields and the face embedding are restored.
- Cancel registration asks for confirmation, checks that the users account is
  not completed, deletes the unfinished Auth identity, and clears the draft.
- Cancellation requires internet/recent authentication. On failure the draft is
  kept, so retry or resume with the password. It does not delete school history.
- Expiring a device draft does not automatically purge the pending Auth account.
- Email verification is still required for new completed student registration.

Delivery latency is not diagnosed by code inspection. Network/Auth operations,
mail filtering and return/finalization can all contribute. A redundant immediate
Auth reload was removed; the app cannot guarantee a particular delivery time.

## 9. Login, session and account security

Students sign in by email/password using Firebase Auth directly. The role is
checked before the email-verification prompt. An admin entered at Student Login
is directed to Admin Login. Existing active-account and mapping requirements
remain; this update does not remove them.

Student face data is cached encrypted after login. Firebase manages persisted
Auth state. The app can reuse a valid local session and face cache offline;
server refresh/revocation checks require connectivity. Logging out clears the
current student's cached face and signs out. Do not promise instant revocation
on a disconnected phone.

Admins normally sign in by email/password. The ADMIN-001 input retains the
legacy ID-login callable. Role/profile/mapping checks still apply.

Forgot Password sends a reset link; the configured return service reports a
completed reset. Change Password uses the existing authenticated flow. Change
Email verifies ownership and the new email before mirroring the Auth identity
into Firestore; this update does not bypass Firebase email uniqueness.
Ordinary admins have owner-only recovery actions; a superAdmin viewing another
admin does not acquire owner email/password controls.

## 10. Online attendance

Select an ongoing event with the appropriate sign-in/sign-out phase open. The
location page checks physical-device/permissions/services/precise location,
acquires a non-mocked fresh fix, re-reads event location/phase and checks radius.
Outside students see the map/directions and can recheck.

A successful location check opens facial attendance. The existing face guide,
3-second capture hold, optional liveness and cached embedding comparison apply.
Face matching and uploading are separate stages. If uploading is unconfirmed,
the student can retry that attendance attempt without automatically rescanning
while its verified data remains available in that flow.

Each student's attendance is stored at events/{eventDocumentId}/attendance/{StudentID}.
The student summary is updated atomically with the record. Normal student writes
do not keep incrementing a shared parent event document. Stable request IDs and
transaction checks prevent retry counts from being added twice.

A compact expiring reservation can protect a verified upload during closure.
It is not completed attendance, does not reserve a place indefinitely, and cannot
protect a request that has never reached the server. Finalization can wait for
live uploads; expired/cancelled markers do not hold closure forever.

## 11. Offline attendance

A logged-in student with the cached face profile can type an EVT event code and
create a request without internet. The local flow still needs camera permission,
phone GPS, a usable non-mocked fresh reading, and face comparison. GPS satellites
do not require Wi-Fi/data, although obtaining a fix can take longer offline.

Request creation does not trust a cached radius or scheduled start time as final
eligibility. It records the scan/capture evidence and saves it on the phone.

Once online, submission resolves the event code and validates the current actual
event, action windows, location/radius, face score, identity/mapping and duplicate
state. A request outside those rules is rejected with the relevant available
reason. Pending requests stay local until submitted; do not clear app storage or
uninstall before they are handled. Cards retain submit controls while collapsed.

Late accepted submissions can replace a closure-time absence and atomically
correct the student's status/points. Displayed event totals derive from current
attendance records; parent counters remain closure snapshots.

## 12. Events, closure and statuses

Event creation atomically assigns human-readable EVT-001, EVT-002, etc., separately
from the Firestore document ID. The event-code mapping supports typed offline
requests, browsing/search and exports. Only upcoming events can be edited in the
normal UI. Location presets/custom coordinates remain important even when their
latitude/longitude fields are not visible inputs.

Admin controls manage attendance phases. Closure uses a lease/checkpoint and the
active permanent roster, including unregistered students. Students added after
the recorded closure cutoff are excluded from that closure roster. Eligible
students already prepared in the roster can receive absent records before
registration. Historical missed events are not automatically backfilled by roster
preparation; use the historical import when needed.

Normal statuses: Absent, In Only, Out Only, Present, Excused. For an event closed
without sign-out, an In Only student becomes Present without a fabricated timeOut
and with no service penalty. Other event policies continue to apply.

This ZIP's source exports no startScheduledEvents function. A previously deployed
scheduler may still exist separately. Do not infer automated event start behavior
from this ZIP or assume removing an export deletes a deployed endpoint.

## 13. Service points and duration

These are servicing/attendance-penalty points, not a reward for being present.
While an event is ongoing, final service penalties may not yet be assigned.
For finalized events, P = pointsPerSignature:

| Status | Normal event | Event without sign-out |
| --- | ---: | ---: |
| Present | 0 | 0 |
| Absent | 2P | P |
| Excused | P | round(P/2) |
| In Only | P | Becomes Present, 0 |
| Out Only | P | Not a normal no-sign-out capture path |

Half-point excuse results round to the nearest whole number; for nonnegative
values a .5 rounds up (7.5 ->8). The stored points remain numeric. One point is
one minute:100 points shows1 Hour40 mins as subtext. The duration is calculated
in code and exports rather than stored as a second Firestore total.

## 14. Excuse letters

Students submit a PDF for an allowed event/eligibility state. Storage rules limit
PDFs to5 MB and enforce permitted paths/metadata. Letters and attendance ownership
are linked to the student identity. Pending/accepted submissions block conflicting
attendance/excuse actions; rejection reopens eligible actions unless attendance
or another applicable condition already blocks them.

Admins accept/reject through direct Firestore transactions. Acceptance/review
updates the attendance/student consequences according to event state and points
policy. Letters can be resubmitted after rejection, subject to current checks.
The cards support collapsed details and View letter.

The existing excuse-specific verification/active-account exceptions remain as
encoded in the supplied rules; this GPS update does not broaden other access.
A PDF upload is separate from the Firestore attendance transaction.

## 15. Manual edits, browsing and exports

Admins can change permitted attendance statuses, including on unregistered roster
profiles. The record and student totals/points update together. Event display
counts use actual attendance. Admin event/student histories have All and status
tabs, selected-tab search and10-card pages; Absent initially loads in admin detail
history. Search can read an entire selected category. Compatibility loading can
also read more records for malformed older event/attendance metadata.

Profiles, event details and reports follow the existing ATLAS design. Exports
include relevant identity/event/status/points fields and servicing time conversion.
Opening student history no longer rebuilds the student's summary automatically.

## 16. Facial-data change requests

Students can request a facial-data change from account security. Admins approve
or reject. An approval lasts24 hours and authorizes one successful replacement.
The student can change again, but must obtain a new approval each time. Completion
and the new embedding save atomically; the new embedding replaces the phone's
cache. A connected second phone refreshes its cache from the private profile;
a disconnected phone retains its last cache until reconnecting.

The duplicate-face check is applied on replacement and registration completion.
Client-side duplicate screening cannot fully eliminate simultaneous-enrollment
races or forged behavior from a modified client.

## 17. Trash and maintenance

Normal student/event/admin deletion moves data to trash through manageAtlasTrash.
Registered identities can have Auth disabled, rather than immediately erased;
unregistered roster profiles have no Auth user to disable. Attendance and totals
are adjusted through the existing archive/reversal process. No automatic trash
purge is added. SuperAdmin restores or permanently purges through Maintenance.
Approval restoration does not extend its original expiry period.

Maintenance is restricted to superAdmin and groups trash, roster preparation,
historical uploads, downloads and permanent deletion. Exports include students,
events, audit logs and servicing reports. There is no Delete servicing action.
Destructive operations require the existing red confirmation and typed phrase.
Delete-all preserves the specified active admin/superAdmin identities and protected
admin collections according to the existing backend implementation.

Write blocking depends on the active maintenance control/job and its scope, not
merely on viewing the Maintenance screen. Messages distinguish active maintenance
from other access failures where the app can confirm the control state.

## 18. Historical imports

Imports are direct Firestore transactions, not manageAtlasImport calls. Prepare
the roster first, upload events, then upload attendance. Download the templates
from each import screen. Event import creates event metadata; it does not invent
attendance for everyone in today's roster.

Attendance rows resolve academic Student ID to a permanent record, so registered
AND unregistered students are supported. Their linked imported event must be
finalized/closed with valid policy/windows. Preview checks the rows; apply checks
again and rejects an intervening change that invalidates the approved preview.
The record, student totals, imported event counter delta and audit save together.
Repeated identical rows can skip rather than duplicate. Source spreadsheet row
numbers are preserved for errors. No registration-history reset is needed.

## 19. Analytics, AI and logs

Normal analytics/reports read Firestore data. AI Analytics uses askAiAnalytics,
a session lease allowing one admin/superAdmin at a time, and owner-scoped chats.
The source data builder caps at500 student profiles,50 events and20,000 attendance
records and constructs bounded relevant context. These are software caps, not a
promise of complete results beyond the caps or a measured latency guarantee.

Administrative audit logs record actor identity, time and detailed actions for
covered operations. Admin detail views can show the target administrator's logs
with appropriate permissions/indexes. Filters, pagination and current rules still
matter; not every UI click creates an audit entry.

## 20. Cloud use and important limits

Current source exports five functions:

| Function | Purpose |
| --- | --- |
| loginAdminWithId | Legacy ADMIN-001 sign-in |
| createAdminAccount | Privileged Auth/admin creation |
| manageAtlasTrash | Archive, restore and permanent trash handling |
| manageAtlasMaintenance | Privileged bulk maintenance/deletion |
| askAiAnalytics | AI analytics request |

Normal student email login, face matching, GPS sampling, event creation/editing,
student/admin profile editing, excuse review, attendance submission/finalization,
imports, audit writes and policy listeners use the direct SDK/client paths in
this source. They are not therefore zero-cost: Auth, Firestore, Storage, network
and device processing remain separate services/resources. Old deployed functions
are not deleted merely by replacing this source ZIP.

Rules enforce ownership, roles, atomic consistency and field constraints, but do
not run the camera/ML model or authenticate physical GPS satellite signals. A
phone-reported mock flag is useful, not proof against every rooted/spoofed device.
Face liveness is off by default. Location is checked before face capture, not a
continuous guarantee of where the student stays afterward.

Offline caches and local drafts are device data. Server-side account disable or
policy edits cannot instantly reach a disconnected phone. Firestore transaction
success does not prove every export/UI/cache is refreshed immediately.

## 21. Validation performed and still needed

Completed in the Firestore emulator for this update:
- Policy reads/writes, authorization and invalid/default handling.
- Face minima0.80/0.60 and GPS accuracy limits20/80 m enforced on submission.
- Low face scores, bad accuracy, missing atomic receipt/summary and invalid times
  denied; a delayed offline request with valid historical capture still accepted.
-400 overlapping sign-ins and400 sign-outs, stable-request retry idempotency,
  late offline updates and independent records without shared event writes.

Dart source syntax was parsed. The environment has no Flutter/Dart SDK, so full
Flutter analysis, unit-test execution and APK compilation were NOT run here.
The supplied Flutter tests cover policy parsing, mock/freshness limits, enrollment
preview quality and capture-hold behavior; run them locally with the commands above.

Emulator concurrency results are not a live Firebase quota/network benchmark or a
physical camera/GPS/installation test. Test on multiple phones, inside/outside the
venue and near its boundary, with Wi-Fi on/off, mock locations, denied permissions,
app cancellation/backgrounding, weak internet, queued uploads and manual policy
changes. A release build and current backend deployment must both be verified.
