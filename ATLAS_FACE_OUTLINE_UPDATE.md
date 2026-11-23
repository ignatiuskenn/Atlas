> Historical outline update. The visual outline remains, but the subsequent
> FaceNet-128 migration removes the silhouette mask from model processing.
> Read ATLAS_FACENET128_MIGRATION.md for the current pipeline and deployment.

# Face-outline-only capture update

Applied to BOTH facial registration (including approved face replacement) and
facial attendance (including offline face verification).

- Removed the outer oval and the internal eye, nose and mouth guide marks.
- Replaced both with a single larger head-shaped outline.
- Kept the outline white, turning green when preview requirements pass.
- Used the same contour for preview clipping, subject containment and image masking.
- Requires one face inside the outline, suitable face size, centering, almost-full
  bounding-box containment, detected facial landmarks inside the contour, and the
  existing countdown. Other face/liveness/lighting settings remain as configured.
- Rechecks the actual cropped image for a suitable contained subject before using
  it for enrollment or attendance comparison.
- Retains a lossless RGB PNG with all pixels outside the contour set to neutral
  gray. A fresh RGB image avoids copying source EXIF, thumbnails or location metadata.
- Original sensor photos/normalized intermediates are temporary and cleaned up by
  the existing finally blocks. No new photo upload/storage or Firestore field is added.

## What “only inside the guide” means

The retained processing crop has no original scene pixels outside the guide.
The camera sensor still supplies rectangular frames for preview/detection and a
native temporary full-frame photo. This change cannot make the hardware camera
capture only a nonrectangular region. It also is not semantic segmentation: a
background object already inside the guide can still be present, so fill the
outline with your face. It is not a new anti-spoofing guarantee.

The model file,192-dimensional embedding format,model version and thresholds
remain unchanged; no forced student re-registration is added. Changing framing
and surrounding pixels can affect scores against older enrolled templates or
optional liveness. Validate on your real enrolled students/phones before rollout;
we cannot establish recognition accuracy from syntax/geometry checks alone.

## Deployment and validation

No rules, Functions, indexes or Hosting-page changes are needed for this visual/
local-crop update. Existing policy documents remain in effect.

    cd /d C:\Capstone\atlas
    flutter analyze
    flutter test test/atlas_face_outline_test.dart test/atlas_enrollment_preview_test.dart test/atlas_face_policy_test.dart test/atlas_gps_policy_test.dart
    flutter build apk --release

For your existing APK Hosting setup:

    copy /Y "build\app\outputs\flutter-apk\app-release.apk" "apk-download\atlas.apk"
    firebase deploy --config firebase.apk-hosting.json --only hosting --project atlas-9b49e

The Flutter SDK is not available in the editing environment. Dart syntax and
relative imports were checked, but these Flutter tests, release build, physical
camera/crop alignment and real matching/liveness must run locally.

All original ZIP files, including the previous face/location policy changes,
remain included. Read ATLAS_CURRENT_BEHAVIOR_AND_SETUP.md for the full app guide.
