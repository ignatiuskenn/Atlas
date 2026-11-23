# ATLAS FaceNet-128 migration

## Important existing-student behavior

Existing accounts, UID/Student-ID mappings, school profiles, attendance, points,
excuse letters and saved requests are not deleted or reset. Known old
MobileFaceNet 192-value profiles remain readable for login and session routing.
They are NEVER truncated or compared with a FaceNet-128 query. Facial attendance
on this updated app tells those students to open Account > Change facial data,
request approval, and complete a new capture. Each successful replacement uses
one approval, valid for24 hours. Future replacements still require new approvals.
The face write, request completion and audit remain atomic. New data replaces
the phone cache immediately; other connected phones receive the existing own-
profile listener update. Offline phones cannot obtain a new face until reconnecting.
Old profiles stay intact in Firestore until the approved replacement succeeds.
Keep a backup before a large rollout; no automatic re-enrollment can regenerate
new embeddings from the old vectors.

Login remains possible with the known legacy model so students can reach the
approval workflow. This does not make legacy vectors acceptable for new
registration or face comparison. Unknown/corrupt profiles still require review.
Old, valid pending registration drafts retain identity/email progress but require
a fresh FaceNet capture; passwords are not stored. New registration continues to
require the existing eligibility, ownership and verified-email checks.

## Model and preprocessing

Bundled file: assets/models/facenet.tflite (45,681,624 bytes)
Third-party FaceNet implementation, NOT an official Google-distributed binary.
Input: float32 [1,160,160,3] RGB; output: float32 [1,128].
Embedding identity: facenet128 / 1.0-box-rgb-prewhiten.
See assets/models/FACENET_MODEL_SOURCE.md for pinned source and checksum.

Both enrollment and recognition now use the same pipeline:
1. Correct the camera image's encoded orientation and write a lossless PNG.
2. Detect faces/landmarks on the unmasked image with existing ML Kit.
3. Confirm the selected face against the visible head outline.
4. Crop the detected face bounding rectangle from those same pixels.
5. Bilinearly resize to160x160 and preserve RGB order.
6. Standardize across all RGB values using (value-mean)/max(std,1/sqrt(N)).
7. Run the model, validate finite/nonzero output, L2-normalize and compare cosine.

This follows the pinned model implementation's resize/StandardizeOp recipe.
It does NOT blindly apply ArcFace's 112x112 five-landmark anchors, add gamma/edge
filters or invent new trained weights. It is not a five-point similarity warp.
Five-point alignment would be a different preprocessing version requiring
separate evaluation; it must not silently be substituted for this contract.

The UI face outline remains unchanged. It is a guide, not a mask applied before
recognition. Original face boundaries are no longer erased by a gray silhouette.
Pixels outside the detected face box do not go to the embedding model. Some hair,
ears or background inside that rectangle can remain; this is not semantic face
segmentation. The camera/detector temporarily see the original frame. Existing
finally blocks delete temporary photos/normalized files; facial images are not
uploaded or added to local persistent storage. Existing embedding cache remains
encrypted. Source filename/class MobileFaceNetService is retained for callers,
but the active model is FaceNet-128.

Live lighting/centering/hold checks and enrollment clarity checks are preserved.
Recognition does not gain a new sharpness gate. The three-second countdown,
optional liveness setting, progress/cancel and upload retry stages are preserved.
No liveness threshold is silently increased. No automatic backlight classifier
was added. Good face lighting and eye-level, neutral, stationary capture remain
necessary. The source recipe does not establish measured accuracy for ATLAS.

## Threshold and duplicate-check caveats

Existing cached Firestore policy remains in control: attendance starts at .70,
duplicate screening at .95 unless your deployed settings differ. These are
operator-selected starting values, NOT calibrated FaceNet accuracy guarantees.
Evaluate genuine and wrong-person scores before deployment. Model dimensions
alone do not predict accuracy; do not promise lower false rejection without tests.

Duplicate screening compares only the SAME model and preprocessing version.
It cannot compare a new128-D query against an old192-D template. During migration,
legacy-only students are outside that duplicate coverage until re-enrolled.
Existing client-side comparison/race limitations remain. No face-list initializer
is needed. The obsolete initializer command now prints guidance and performs no
writes. No new Cloud Function is introduced.

Previously saved offline requests keep their original capture/time/location and
submission behavior; they are not relabeled as newly FaceNet-verified. This ZIP
does not enforce an APK version on old installed clients. Updating all student
phones is necessary for uniform behavior. No extra attendance fields are added.
GPS sampling/uncertainty policies and all other attendance logic are unchanged.

## Install into the existing Flutter project

This ZIP includes ALL supplied entries, including unchanged files, plus the
model and validation files. Your supplied ZIP did not contain the root
pubspec.yaml or native Android/iOS project. Merge these files into the existing
C:\Capstone\atlas project; preserve its assets, pubspec, signing and native files.

Under the existing flutter/assets section of pubspec.yaml add:

    - assets/models/facenet.tflite

An existing assets/models/ directory declaration also covers this file. Do not
create duplicate flutter/assets sections or replace your whole pubspec with the
included fragment. Keep mobilefacenet.tflite for rollback if it is in your local
project, but the new pipeline does not load it.

Increase the +build number in your existing pubspec.yaml and retain the same
signing certificate as the installed APK. Because the embedding model is bundled,
no Cloud Run request or download is required for each face comparison.

## Commands: Windows Command Prompt

Back up current files/data before broad rollout. Test with a small group first.

    cd /d C:\Capstone\atlas
    flutter pub get
    flutter analyze
    flutter test test/atlas_facenet128_test.dart test/atlas_face_outline_test.dart test/atlas_enrollment_preview_test.dart test/atlas_face_policy_test.dart test/atlas_gps_sampling_test.dart test/atlas_gps_policy_test.dart
    flutter build apk --release

Deploy the NEW Firestore rules before using new enrollment/replacement:

    firebase deploy --only firestore:rules --project atlas-9b49e

No Functions, indexes, Storage-rule or email-return hosting changes are required.
New rules intentionally reject new192-D enrollments/replacements from old APKs.
Coordinate APK rollout and rules deployment to avoid a registration interruption.

Connected-phone installation:

    "%LOCALAPPDATA%\Android\Sdk\platform-tools\adb.exe" devices
    "%LOCALAPPDATA%\Android\Sdk\platform-tools\adb.exe" install -r "C:\Capstone\atlas\build\app\outputs\flutter-apk\app-release.apk"

Publish APK to the existing download site:

    cd /d C:\Capstone\atlas
    if not exist apk-downloads mkdir apk-downloads
    copy /Y "build\app\outputs\flutter-apk\app-release.apk" "apk-downloads\atlas.apk"
    firebase deploy --config firebase.apk-hosting.json --only hosting --project atlas-9b49e

Download URL: https://atlas-9b49e-downloads.web.app/atlas.apk

## Verification performed

- Dart source/tests syntax parsed and local imports resolved.
- Actual Dart crop, bilinear resize and per-image standardization executed using
  package:image. Verified finite160x160x3 input, zero mean/unit variance, RGB order,
  constant-image handling, current/legacy identity gates and legacy rejection for
  new enrollment. This is actual Dart execution, not a rewritten Python model.
- That Dart-produced tensor ran through the actual bundled TFLite model on CPU.
  Verified finite128-value output, unit norm after normalization, repeat stability
  and SHA-256. See validation/facenet128-inference-result.json.
- Firestore emulator passed verified new128-D registration, denial of unverified
  registration, account/Student-ID protection, approved legacy192-to128 migration,
  denial of wrong model/version/dimension, atomic completion/audit, approval reuse
  rejection, repeated replacements with fresh approvals, expiry and ownership.

Full Flutter analyze/test/release APK build and physical-camera/GPS/liveness tests
were NOT run here. Flutter SDK and the complete root/native project are absent.
Synthetic model tests prove execution, not genuine-versus-impostor performance.
Test existing accounts reaching their update request, admin approval, new
registration, repeat enrollment, online/offline capture, reconnect/cache refresh,
cancel, weak-network upload retry and student history preservation on phones.

## Optional repeatable local validation

The pure-Dart smoke script can run from the full Flutter project:

    dart run validation/facenet_preprocessing_smoke.dart

The emulator test scripts are optional developer validation only; they do not
change the production project. Install their test dependencies and run with the
Firebase CLI/Java available:

    npm --prefix validation install
    firebase emulators:exec --config validation/firebase.emulators.json --project demo-atlas-facenet128 --only firestore "npm --prefix validation run test:rules"

Expected PERMISSION_DENIED messages are emitted for negative rule tests; the
scripts must finish with a successful exit status. No production Firebase project
is contacted by these emulator tests.
