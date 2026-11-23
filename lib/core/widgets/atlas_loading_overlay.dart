import 'package:flutter/material.dart';
import '../theme/atlas_design.dart';

class AtlasLoadingOverlay extends StatefulWidget {
  const AtlasLoadingOverlay({
    required this.isLoading,
    required this.child,
    this.message = 'Processing…',
    super.key,
  });
  final bool isLoading;
  final Widget child;
  final String message;
  @override
  State<AtlasLoadingOverlay> createState() => _AtlasLoadingOverlayState();
}

class _AtlasLoadingOverlayState extends State<AtlasLoadingOverlay> {
  bool _hidden = false;
  @override
  void didUpdateWidget(AtlasLoadingOverlay oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.isLoading != widget.isLoading) {
      _hidden = false;
    }
  }

  @override
  Widget build(BuildContext context) => Stack(
    children: [
      // Operation state is preserved even if the progress presentation is hidden.
      AbsorbPointer(absorbing: widget.isLoading, child: widget.child),
      if (widget.isLoading && !_hidden)
        Positioned.fill(
          child: ColoredBox(
            color: Colors.black.withValues(alpha: .32),
            child: Center(
              child: AtlasFeedback(
                icon: AtlasIcons.hourglass_top_rounded,
                color: AtlasColors.primary,
                title: 'Please wait',
                message: widget.message,
                showProgress: true,
                onClose: () => setState(() => _hidden = true),
              ),
            ),
          ),
        ),
    ],
  );
}
