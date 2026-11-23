import 'package:flutter/material.dart';

import '../theme/atlas_design.dart';

/// Presentation only: the original field/controller/validators remain intact.
class AtlasFieldShell extends StatefulWidget {
  const AtlasFieldShell({required this.child, super.key});
  final Widget child;
  @override
  State<AtlasFieldShell> createState() => _AtlasFieldShellState();
}

class _AtlasFieldShellState extends State<AtlasFieldShell> {
  bool _focused = false;
  @override
  Widget build(BuildContext context) => Focus(
    canRequestFocus: false,
    onFocusChange: (value) {
      if (mounted) {
        setState(() => _focused = value);
      }
    },
    child: AnimatedContainer(
      duration: const Duration(milliseconds: 160),
      decoration: BoxDecoration(
        color: Colors.white,
        borderRadius: BorderRadius.circular(12),
        boxShadow: _focused ? const [AtlasShadows.focus] : const [],
      ),
      child: widget.child,
    ),
  );
}

class AtlasActionShell extends StatelessWidget {
  const AtlasActionShell({required this.child, super.key});
  final Widget child;
  @override
  Widget build(BuildContext context) {
    final control = child;
    if (control is! ButtonStyleButton || control.onPressed == null) {
      return child;
    }
    final color =
        control.style?.backgroundColor?.resolve(<WidgetState>{}) ??
        AtlasColors.primary;
    return Container(
      decoration: BoxDecoration(
        borderRadius: BorderRadius.circular(12),
        boxShadow: [AtlasShadows.accent(color)],
      ),
      child: child,
    );
  }
}

/// Reserves space for a light upper shadow, clipping side and bottom overflow.
/// Draws the navigation shadow over the page without adding extra height.
class AtlasNavigationSurface extends StatelessWidget {
  const AtlasNavigationSurface({required this.child, super.key});

  final Widget child;

  @override
  Widget build(BuildContext context) {
    return ClipRect(
      clipper: const _AtlasNavigationShadowClipper(),
      child: DecoratedBox(
        decoration: const BoxDecoration(
          color: Colors.white,
          boxShadow: [AtlasShadows.navigation],
        ),
        child: child,
      ),
    );
  }
}

class _AtlasNavigationShadowClipper extends CustomClipper<Rect> {
  const _AtlasNavigationShadowClipper();

  @override
  Rect getClip(Size size) {
    return Rect.fromLTRB(0, -24, size.width, size.height);
  }

  @override
  bool shouldReclip(_AtlasNavigationShadowClipper oldClipper) => false;
}
