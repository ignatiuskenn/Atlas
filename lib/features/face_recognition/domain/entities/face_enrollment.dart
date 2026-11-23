import '../../../../core/services/atlas_face_model.dart';

class FaceEnrollment {
  const FaceEnrollment({
    required this.embedding,
    required this.modelName,
    required this.modelVersion,
    required this.consentAt,
  });

  final List<double> embedding;
  final String modelName;
  final String modelVersion;
  final DateTime consentAt;

  int get dimension => embedding.length;

  bool get isValid =>
      AtlasFaceModel.isCurrent(embedding, modelName, modelVersion);
}
