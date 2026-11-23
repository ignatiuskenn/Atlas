/// Identity of the bundled, checksum-pinned FaceNet-128 model and preprocessing.
/// The older 192-D identity is readable for account/session migration only.
class AtlasFaceModel {
  static const asset = 'assets/models/facenet.tflite';
  static const name = 'facenet128';
  static const version = '1.0-box-rgb-prewhiten';
  static const inputSize = 160;
  static const dimension = 128;
  static const sha256 =
      '6c0c04cc395609ad1b12932592cb506879bb78ff1a8fc7efe2e64c51216507ea';
  static const migrationMessage =
      'Your face needs an update for the new recognition model. '
      'Open Account > Change facial data, request administrator approval, then scan again. '
      'Your account and attendance history are kept.';

  static bool validVector(List<dynamic> values, int dimension) {
    if (values.length != dimension) {
      return false;
    }
    var energy = 0.0;
    for (final value in values) {
      if (value is! num || !value.isFinite) {
        return false;
      }
      energy += value.toDouble() * value.toDouble();
    }
    return energy.isFinite && energy > 1e-12;
  }

  static bool isCurrent(
    List<dynamic> values,
    String? model,
    String? revision,
  ) => model == name && revision == version && validVector(values, dimension);

  static bool readable(List<dynamic> values, String? model, String? revision) =>
      isCurrent(values, model, revision) ||
      (model == 'mobilefacenet' &&
          revision != null &&
          revision.isNotEmpty &&
          validVector(values, 192));
}
