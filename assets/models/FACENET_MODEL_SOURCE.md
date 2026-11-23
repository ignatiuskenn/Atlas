# Bundled FaceNet-128 model provenance

File: facenet.tflite
Size: 45,681,624 bytes
SHA-256: 6c0c04cc395609ad1b12932592cb506879bb78ff1a8fc7efe2e64c51216507ea
Git blob SHA-1: 5bbc349b2110e2b49d6af7595d3629a67328eac4
Input: float32 [1,160,160,3] RGB
Output: float32 [1,128]; normalize output before cosine comparison.

Third-party source (not an official Google-published binary):
https://github.com/shubham0204/OnDevice-Face-Recognition-Android/blob/9d48d505b0f1cadba2e6b6993906ef6833690cb7/app/src/main/assets/facenet.tflite

Source conversion recipe:
https://github.com/shubham0204/OnDevice-Face-Recognition-Android/tree/e8d51c97aff6edd2c3d10acc6850617b3385d499

That source documents DeepFace.build_model("Facenet") conversion to TFLite.
The corresponding FaceNet.kt uses bilinear resize to160 and StandardizeOp:
(x-mean)/max(stddev,1/sqrt(pixel_count)), calculated over all RGB values.
https://github.com/shubham0204/OnDevice-Face-Recognition-Android/blob/e8d51c97aff6edd2c3d10acc6850617b3385d499/app/src/main/java/com/ml/shubham0204/facenet_android/domain/embeddings/FaceNet.kt

The repository's source-code license is Apache-2.0; do not assume that a
repository code license settles all upstream model-weight/data rights. Retain
these provenance links and verify applicable upstream terms before distribution.
No Google certification, verified deployment accuracy or security certification
is claimed. The bundled binary was checksum checked and executed on CPU with
synthetic input; real student matching and Android camera behavior need testing.
