# ATLAS GPS stability update

## What changed

Online and offline acquisition now wait for at least three distinct, qualified
provider readings over at least two seconds, after a four-second settling period.
Repeated timestamps do not count. Readings from before this acquisition began,
future readings, mocked readings, invalid coordinates and readings failing the
configured uncertainty limit cannot approve capture. A 12-second rolling window
keeps up to five qualified samples. They must agree within a local consistency
limit of 10–30 m, depending on reported uncertainty. A drifting/outlier window
must settle before continuing. The returned coordinate is an actual qualified
provider fix, selected by accuracy, never an invented average.

Each retry starts a new window, including after granting permission or returning
from Location settings. Android retains its normal provider with a fallback
provider when no settled result is available (20 seconds then 40 seconds).
Providers are not independent proofs. We do not accept an arbitrary inside
outlier. Cancellation stops sampling subscriptions and timers.

Online capture still requires the selected coordinate to be inside the event
radius. A settled outside estimate whose reported uncertainty overlaps the
boundary now produces a location-not-confirmed retry message, not a definite
outside message. Uncertainty NEVER extends the acceptance radius. A clearly
outside estimate retains the map/direction guidance.

Offline capture still works without internet and does not require a cached event
geofence. The selected capture-time coordinate/accuracy is saved in the existing
request fields. Submission continues to check that saved coordinate against the
current server event pin and radius. No upload-time GPS replaces it. Borderline
saved coordinates get a specific explanation; the request stays saved. If the
event is still accepting a new capture, capture again farther inside. Otherwise
ask an administrator to review the event/record. No automatic review queue or
automatic acceptance was added. An admin can still review using the existing
manual attendance workflow.

This reduces avoidable first-fix errors but does not guarantee physical accuracy.
Several consistent readings can share the same systematic error. Test the event
pin/radius on-site, including the center, edges, outside points and indoor areas.
Editing an event or tightening policy after capture can still reject old requests.
Existing saved requests remain readable; they do not gain the new sampling checks
retroactively.

## Facial registration and attendance

The existing continuous live face-lighting checks, centered full-face outline,
3-second hold/countdown, captured-image containment checks, embedding model and
face thresholds are preserved byte-for-byte. Enrollment keeps its existing live
clarity check; recognition does not acquire a new sharpness gate. This update
does not add a backlight classifier or change enrollment embeddings. Test old
enrollments after the earlier face-outline crop update; use the existing approved
face-replacement workflow if a poor reference repeatedly fails under good light.
A 0.70 similarity threshold is not a 70-percent accuracy guarantee.

## Settings

The existing cached atlas_settings/location_policy document still provides
maximumAccuracyMeters (1–100, default 50) and maximumReadingAgeSeconds
(1–120, default 30). The new live acquisition additionally insists on newly
produced samples in its short settling window, even if configured maximum age
is 120 seconds. No configuration values are overwritten by this ZIP.

## Installation and required commands (Windows Command Prompt)

Merge the extracted lib and test folders into the existing C:\Capstone\atlas
project, replacing matching files. Keep its pubspec.yaml, Android/iOS folders,
assets, signing files and other local project files. The uploaded ZIP did not
contain a root pubspec.yaml or native app project; this download preserves all
uploaded files and does not invent those missing files.

    cd /d C:\Capstone\atlas
    flutter pub get
    flutter analyze
    flutter test test/atlas_gps_sampling_test.dart test/atlas_gps_policy_test.dart test/atlas_enrollment_preview_test.dart test/atlas_face_outline_test.dart test/atlas_face_policy_test.dart
    flutter build apk --release

Keep the same signing certificate as the installed app. Increase the +build
number in the existing pubspec.yaml for a new distributed release.

To install on a connected phone:

    "%LOCALAPPDATA%\Android\Sdk\platform-tools\adb.exe" devices
    "%LOCALAPPDATA%\Android\Sdk\platform-tools\adb.exe" install -r "C:\Capstone\atlas\build\app\outputs\flutter-apk\app-release.apk"

To publish the APK on the existing download site:

    cd /d C:\Capstone\atlas
    if not exist apk-downloads mkdir apk-downloads
    copy /Y "build\app\outputs\flutter-apk\app-release.apk" "apk-downloads\atlas.apk"
    firebase deploy --config firebase.apk-hosting.json --only hosting --project atlas-9b49e

The included firebase.apk-hosting.json targets atlas-9b49e-downloads. Keep this
APK site separate from the registration/email-return site.
Download URL: https://atlas-9b49e-downloads.web.app/atlas.apk

## Backend deployment

No functions, Firestore rules, indexes or Storage rules changed in this update.
Existing deployments are sufficient. No new Cloud Functions or shared writes
were introduced. If the earlier rules/functions have not been deployed, use:

    cd /d C:\Capstone\atlas
    firebase deploy --only firestore:rules,firestore:indexes,storage --project atlas-9b49e
    cd functions
    npm install
    cd ..
    set FUNCTIONS_DISCOVERY_TIMEOUT=120
    firebase deploy --only functions:loginAdminWithId,functions:createAdminAccount --project atlas-9b49e
    firebase deploy --only functions:manageAtlasTrash,functions:manageAtlasMaintenance --project atlas-9b49e
    firebase deploy --only functions:askAiAnalytics --project atlas-9b49e
    firebase functions:list --project atlas-9b49e

Enter N if asked to delete remote indexes you have not intentionally retired.
Targeted function deployment does not remove old deployed functions.

## Verification and phone acceptance checks

All Dart source/test files were syntax parsed and local imports resolved. A new
Flutter regression test covers duplicate fixes, stale/future timestamps, minimum
sampling, drift recovery, accuracy/age gates and boundary classification. A
separate reference model exercises these scenarios as a logic cross-check.
Flutter analyze/tests/APK build were NOT run here: Flutter/Dart SDK and the
complete native project are unavailable. No physical GPS, camera, liveness or
end-to-end Firebase test was run. This is not a claim of measured accuracy.

On several phones test: first-time precise permission grant; Location off/on;
permission denied; approximate permission; stationary inside/outside/near edge;
moving/drifting fixes; mock location; cancel; no Wi-Fi offline capture; leave
venue then submit saved request; event pin/radius edited before sync; weak
internet submission retry; and recognition against existing enrolled faces.
Confirm cancelled sampling stops and each saved offline request retains its
capture-time coordinates. Stable fixes should proceed after roughly 4–6 seconds;
poor GPS can use the longer provider budgets and then request retry.
