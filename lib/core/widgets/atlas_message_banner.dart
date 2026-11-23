import 'package:flutter/material.dart';
import '../theme/atlas_design.dart';

enum AtlasMessageType { error, success, information }

class AtlasMessageBanner extends StatelessWidget {
  const AtlasMessageBanner({
    required this.message,
    required this.type,
    super.key,
  });
  final String message;
  final AtlasMessageType type;
  @override
  Widget build(BuildContext context) => AtlasFeedback(
    floating: false,
    title: switch (type) {
      AtlasMessageType.error => 'Please check your details',
      AtlasMessageType.success => 'Success',
      AtlasMessageType.information => 'Information',
    },
    icon: switch (type) {
      AtlasMessageType.error => AtlasIcons.error_outline_rounded,
      AtlasMessageType.success => AtlasIcons.check_circle_outline_rounded,
      AtlasMessageType.information => AtlasIcons.info_outline_rounded,
    },
    color: switch (type) {
      AtlasMessageType.error => AtlasColors.red,
      AtlasMessageType.success => AtlasColors.green,
      AtlasMessageType.information => AtlasColors.blue,
    },
    message: message,
  );
}
