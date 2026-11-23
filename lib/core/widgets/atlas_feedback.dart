import 'dart:async';

import '../services/atlas_operation.dart';
import '../services/atlas_maintenance_status.dart';

import 'package:flutter/material.dart';

import '../theme/atlas_design.dart';

abstract interface class AtlasFeedbackPresentation {
  bool get showProgress;
  String get message;
}

/// Dismisses only the visible layer. It never changes business-operation flags.
class AtlasDismissibleLayer extends StatefulWidget {
  const AtlasDismissibleLayer({
    required this.child,
    this.presentation,
    super.key,
  });
  final Widget child;
  final Object? presentation;
  @override
  State<AtlasDismissibleLayer> createState() => _AtlasDismissibleLayerState();
}

class _AtlasDismissibleLayerState extends State<AtlasDismissibleLayer> {
  bool _hidden = false;
  @override
  void didUpdateWidget(AtlasDismissibleLayer oldWidget) {
    super.didUpdateWidget(oldWidget);
    final before = oldWidget.presentation, after = widget.presentation;
    if (before is AtlasFeedbackPresentation &&
        after is AtlasFeedbackPresentation &&
        (before.showProgress != after.showProgress ||
            (!after.showProgress && before.message != after.message))) {
      _hidden = false;
    }
  }

  @override
  Widget build(BuildContext context) => _hidden
      ? Positioned(
          bottom: 16,
          right: 16,
          child: OutlinedButton.icon(
            onPressed: () => setState(() => _hidden = false),
            icon: const AtlasIcon(AtlasIcons.info_outline_rounded, size: 18),
            label: const Text('Show status'),
          ),
        )
      : _DismissScope(
          hide: () => setState(() => _hidden = true),
          child: widget.child,
        );
}

class _DismissScope extends InheritedWidget {
  const _DismissScope({required this.hide, required super.child});
  final VoidCallback hide;
  @override
  bool updateShouldNotify(_DismissScope oldWidget) => false;
}

/// Shared close container for dialogs, banners, progress and camera feedback.
class AtlasMessageClose extends StatelessWidget {
  const AtlasMessageClose({
    required this.onPressed,
    this.loading = false,
    super.key,
  });
  final VoidCallback onPressed;
  final bool loading;
  @override
  Widget build(BuildContext context) => Tooltip(
    message: loading ? 'Cancel attempt' : 'Close message',
    child: Semantics(
      button: true,
      label: loading ? 'Cancel attempt' : 'Close message',
      child: Material(
        color: AtlasColors.greyFill,
        borderRadius: BorderRadius.circular(10),
        child: InkWell(
          onTap: onPressed,
          borderRadius: BorderRadius.circular(10),
          child: const SizedBox(
            width: 36,
            height: 36,
            child: Center(
              child: AtlasIcon(
                AtlasIcons.close_rounded,
                size: 18,
                color: AtlasColors.muted,
              ),
            ),
          ),
        ),
      ),
    ),
  );
}

/// Same floating surface for all feedback. Callbacks and operation state stay
/// with the caller. Cancel stops remaining work, without undoing sent writes.
class AtlasFeedback extends StatefulWidget
    implements AtlasFeedbackPresentation {
  const AtlasFeedback({
    required this.icon,
    required this.color,
    required this.title,
    required this.message,
    this.primaryLabel,
    this.secondaryLabel,
    this.primaryColor,
    this.onPrimary,
    this.onSecondary,
    this.onClose,
    this.onCancel,
    this.progressValue,
    this.progressText,
    this.actions,
    this.showProgress = false,
    this.floating = true,
    super.key,
  });
  final IconData icon;
  final Color color;
  final String title;
  @override
  final String message;
  final String? primaryLabel, secondaryLabel;
  final Color? primaryColor;
  final VoidCallback? onPrimary, onSecondary, onClose, onCancel;
  final double? progressValue;
  final String? progressText;
  @override
  final bool showProgress;
  final bool floating;
  final List<Widget>? actions;
  @override
  State<AtlasFeedback> createState() => _AtlasFeedbackState();
}

class _AtlasFeedbackState extends State<AtlasFeedback> {
  StreamSubscription<AtlasProgress>? _progressSubscription;
  AtlasProgress? _operationProgress;
  bool _maintenanceBlocked = false;
  int _maintenanceCheck = 0;
  @override
  void initState() {
    super.initState();
    unawaited(_checkMaintenanceMessage());
    _operationProgress = widget.showProgress
        ? AtlasOperation.latestProgress
        : null;
    _progressSubscription = AtlasOperation.progress.listen((progress) {
      if (mounted && widget.showProgress) {
        setState(() => _operationProgress = progress);
      }
    });
  }

  @override
  void dispose() {
    unawaited(_progressSubscription?.cancel());
    super.dispose();
  }

  bool _hidden = false;
  @override
  void didUpdateWidget(AtlasFeedback oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.title != widget.title ||
        oldWidget.message != widget.message ||
        oldWidget.showProgress != widget.showProgress) {
      unawaited(_checkMaintenanceMessage());
    }
    if (oldWidget.showProgress != widget.showProgress ||
        (!widget.showProgress &&
            (oldWidget.title != widget.title ||
                oldWidget.message != widget.message))) {
      _hidden = false;
      _operationProgress = widget.showProgress
          ? AtlasOperation.latestProgress
          : null;
    }
  }

  Future<void> _checkMaintenanceMessage() async {
    final check = ++_maintenanceCheck;
    final text = '${widget.title} ${widget.message}'.toLowerCase();
    _maintenanceBlocked =
        !widget.showProgress &&
        (text.contains('app is under maintenance') ||
            text.contains('maintenance is in progress'));
    if (_maintenanceBlocked ||
        widget.showProgress ||
        !RegExp(
          r'permission|access rules|access denied|firestore denied|unauthorized|not authorized|not authorised',
        ).hasMatch(text)) {
      return;
    }
    try {
      final blocked = await AtlasMaintenanceStatus.blocksWrite(
        includesAudit: text.contains('audit') || text.contains('logs'),
      );
      if (mounted && check == _maintenanceCheck && blocked) {
        setState(() => _maintenanceBlocked = true);
      }
    } catch (_) {
      // Offline/unauthorized status reads cannot prove maintenance is active.
    }
  }

  void _cancel() {
    if (widget.onCancel != null) {
      widget.onCancel!();
      return;
    }
    AtlasOperation.cancelAll();
    _dismissOnly();
  }

  void _close() {
    if (widget.showProgress) {
      _cancel();
    } else {
      _dismissOnly();
    }
  }

  void _dismissOnly() {
    if (widget.onClose != null) {
      widget.onClose!();
      return;
    }
    final route = ModalRoute.of(context);
    // Remove only this popup; never pop an underlying page for inline feedback.
    if (widget.floating && route is PopupRoute && route.isCurrent) {
      Navigator.of(context).removeRoute(route);
      return;
    }
    final scope = context.dependOnInheritedWidgetOfExactType<_DismissScope>();
    if (scope != null) {
      scope.hide();
      return;
    }
    setState(() => _hidden = true);
  }

  @override
  Widget build(BuildContext context) {
    if (_hidden) {
      return const SizedBox.shrink();
    }
    final destructive =
        widget.color == AtlasColors.red ||
        widget.title.toLowerCase().contains('delete') ||
        widget.title.toLowerCase().contains('log out');
    final accent = widget.showProgress
        ? AtlasColors.primary
        : destructive
        ? AtlasColors.red
        : widget.color == AtlasColors.green
        ? AtlasColors.green
        : AtlasColors.primary;
    final rawMessage = widget.showProgress
        ? (_operationProgress?.message ?? widget.message)
        : widget.message;
    final lower = rawMessage.toLowerCase();
    final cancelled =
        lower.startsWith('cancelled.') ||
        lower.contains('atlascancelled') ||
        lower.contains('[firebase_storage/canceled]');
    final uncertain =
        !widget.showProgress &&
        !cancelled &&
        (lower.contains('deadline-exceeded') ||
            lower.contains('timed out') ||
            lower.contains('took too long') ||
            lower.contains('could not confirm submission') ||
            lower.contains('[cloud_firestore/unavailable]') ||
            lower.contains('server is currently unavailable') ||
            lower.contains('[firebase_storage/retry-limit-exceeded]'));
    final network =
        !widget.showProgress &&
        !cancelled &&
        !lower.contains('permission-denied') &&
        !lower.contains('unauthenticated') &&
        (lower.contains('network-request-failed') ||
            lower.contains('socketexception') ||
            lower.contains('failed host lookup') ||
            lower.contains('no internet connection') ||
            lower.contains('weak or no internet') ||
            lower.contains('client is offline') ||
            lower.contains('check your connection'));
    final heading = _maintenanceBlocked
        ? AtlasMaintenanceStatus.title
        : cancelled
        ? 'Cancelled'
        : uncertain
        ? 'Could not confirm submission'
        : network
        ? 'Weak or no internet connection'
        : widget.showProgress
        ? (_operationProgress?.title ?? widget.title)
        : widget.title;
    final subtext = _maintenanceBlocked
        ? AtlasMaintenanceStatus.message
        : cancelled
        ? 'Remaining steps were stopped. Already saved changes remain.'
        : uncertain &&
              (lower.contains('exception') ||
                  lower.contains('[cloud_firestore/'))
        ? 'The server may be busy or unreachable. Check the result and retry shortly.'
        : network
        ? 'Make sure you are connected to the internet.'
        : rawMessage;
    final surface = Container(
      width: double.infinity,
      padding: const EdgeInsets.all(24),
      decoration: BoxDecoration(
        color: Colors.white,
        borderRadius: BorderRadius.circular(22),
        boxShadow: const [AtlasShadows.surface],
      ),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          Align(
            alignment: Alignment.topRight,
            child: AtlasMessageClose(
              onPressed: _close,
              loading: widget.showProgress,
            ),
          ),
          const SizedBox(height: 6),
          Container(
            width: 64,
            height: 64,
            alignment: Alignment.center,
            decoration: BoxDecoration(
              color: AtlasColors.fill(accent),
              borderRadius: BorderRadius.circular(18),
              boxShadow: [AtlasShadows.accent(accent)],
            ),
            child: AtlasIcon(widget.icon, color: accent, size: 28),
          ),
          const SizedBox(height: 18),
          Text(
            heading,
            textAlign: TextAlign.center,
            style: AtlasText.outfit(fontSize: 22),
          ),
          const SizedBox(height: 9),
          Text(
            subtext,
            textAlign: TextAlign.center,
            style: AtlasText.poppins(fontSize: 13, color: AtlasColors.muted),
          ),
          if (widget.showProgress) ...[
            const SizedBox(height: 20),
            LinearProgressIndicator(
              value: widget.progressValue ?? _operationProgress?.fraction,
              minHeight: 6,
              color: accent,
              backgroundColor: AtlasColors.lightBlue.withValues(alpha: .25),
            ),
            const SizedBox(height: 10),
            Text(
              widget.progressText ??
                  _operationProgress?.message ??
                  'Working on your request…',
              textAlign: TextAlign.center,
              style: AtlasText.poppins(
                color: AtlasColors.muted,
                fontSize: 11.5,
              ),
            ),
            const SizedBox(height: 5),
            Text(
              'Cancel stops remaining steps. A request already sent may finish.',
              textAlign: TextAlign.center,
              style: AtlasText.poppins(color: AtlasColors.muted, fontSize: 10),
            ),
            if (widget.secondaryLabel?.toUpperCase() != 'CANCEL' &&
                widget.primaryLabel?.toUpperCase() != 'CANCEL')
              TextButton(onPressed: _cancel, child: const Text('CANCEL')),
          ],
          if (widget.actions != null && widget.actions!.isNotEmpty) ...[
            const SizedBox(height: 22),
            Wrap(
              alignment: WrapAlignment.center,
              spacing: 10,
              runSpacing: 10,
              children: widget.actions!,
            ),
          ],
          if (widget.primaryLabel != null || widget.secondaryLabel != null) ...[
            const SizedBox(height: 22),
            Wrap(
              alignment: WrapAlignment.center,
              spacing: 10,
              runSpacing: 10,
              children: [
                if (widget.secondaryLabel != null)
                  OutlinedButton(
                    onPressed:
                        widget.showProgress &&
                            widget.secondaryLabel?.toUpperCase() == 'CANCEL'
                        ? _cancel
                        : widget.onSecondary,
                    child: Text(widget.secondaryLabel!),
                  ),
                if (widget.primaryLabel != null)
                  FilledButton(
                    onPressed:
                        widget.showProgress &&
                            widget.primaryLabel?.toUpperCase() == 'CANCEL'
                        ? _cancel
                        : widget.onPrimary,
                    style: FilledButton.styleFrom(
                      backgroundColor: destructive
                          ? AtlasColors.red
                          : widget.primaryColor ?? AtlasColors.primary,
                    ),
                    child: Text(widget.primaryLabel!),
                  ),
              ],
            ),
          ],
        ],
      ),
    );
    if (!widget.floating) {
      return surface;
    }
    return Dialog(
      backgroundColor: Colors.transparent,
      elevation: 0,
      insetPadding: const EdgeInsets.symmetric(horizontal: 24, vertical: 24),
      child: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: 360),
        child: SingleChildScrollView(child: surface),
      ),
    );
  }
}

/// Forms and custom dialogs keep their original content and validation, while
/// sharing the surface, corners, inset and top-right close container.
class AtlasDialog extends StatelessWidget {
  const AtlasDialog({
    this.child,
    this.showCloseButton = true,
    this.backgroundColor,
    this.surfaceTintColor,
    this.shape,
    this.elevation,
    this.insetPadding,
    super.key,
  });
  final Widget? child;
  final bool showCloseButton;
  final Color? backgroundColor, surfaceTintColor;
  final ShapeBorder? shape;
  final double? elevation;
  final EdgeInsets? insetPadding;
  @override
  Widget build(BuildContext context) => Dialog(
    backgroundColor: backgroundColor ?? Colors.white,
    elevation: elevation ?? 0,
    surfaceTintColor: surfaceTintColor ?? Colors.transparent,
    insetPadding: insetPadding ?? const EdgeInsets.all(24),
    shape:
        shape ??
        RoundedRectangleBorder(borderRadius: BorderRadius.circular(22)),
    child: Stack(
      children: [
        Padding(
          padding: EdgeInsets.only(top: showCloseButton ? 32 : 0),
          child: child,
        ),
        if (showCloseButton)
          Positioned(
            top: 8,
            right: 8,
            child: AtlasMessageClose(
              onPressed: () {
                final route = ModalRoute.of(context);
                if (route is PopupRoute && route.isCurrent) {
                  Navigator.of(context).removeRoute(route);
                }
              },
            ),
          ),
      ],
    ),
  );
}

class AtlasAlertDialog extends StatelessWidget {
  const AtlasAlertDialog({
    this.title,
    this.content,
    this.actions,
    this.icon,
    this.backgroundColor,
    this.surfaceTintColor,
    this.shape,
    this.actionsAlignment,
    this.actionsPadding,
    super.key,
  });
  final Widget? title, content, icon;
  final List<Widget>? actions;
  final Color? backgroundColor, surfaceTintColor;
  final ShapeBorder? shape;
  final MainAxisAlignment? actionsAlignment;
  final EdgeInsets? actionsPadding;
  @override
  Widget build(BuildContext context) {
    if (content is Text && title != null) {
      final heading = _feedbackText(title!);
      final titleIcon = icon is AtlasIcon
          ? icon as AtlasIcon
          : _feedbackIcon(title!);
      final destructive =
          heading.toLowerCase().contains('delete') ||
          heading.toLowerCase().contains('log out');
      final words = heading.toLowerCase();
      final failed = RegExp(
        r'unable|failed|error|invalid|denied',
      ).hasMatch(words);
      final succeeded = RegExp(
        r'success|saved|updated|sent|completed|created',
      ).hasMatch(words);
      final accent = destructive || failed
          ? AtlasColors.red
          : succeeded
          ? AtlasColors.green
          : titleIcon?.color ?? AtlasColors.primary;
      return AtlasFeedback(
        icon:
            titleIcon?.icon ??
            (accent == AtlasColors.red
                ? AtlasIcons.error_outline_rounded
                : accent == AtlasColors.green
                ? AtlasIcons.check_circle_outline_rounded
                : AtlasIcons.help_outline_rounded),
        color: accent,
        title: heading,
        message: _feedbackText(content!),
        actions: actions,
      );
    }
    return AtlasDialog(
      child: ConstrainedBox(
        constraints: BoxConstraints(
          maxWidth: 360,
          maxHeight: MediaQuery.sizeOf(context).height * .8,
        ),
        child: Padding(
          padding: const EdgeInsets.fromLTRB(24, 0, 24, 24),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              if (icon != null) ...[icon!, const SizedBox(height: 16)],
              if (title != null)
                DefaultTextStyle(
                  style: AtlasText.outfit(fontSize: 22),
                  textAlign: TextAlign.center,
                  child: title!,
                ),
              if (content != null) ...[
                const SizedBox(height: 12),
                Flexible(
                  child: SingleChildScrollView(
                    child: DefaultTextStyle(
                      style: AtlasText.poppins(color: AtlasColors.muted),
                      child: content!,
                    ),
                  ),
                ),
              ],
              if (actions != null && actions!.isNotEmpty) ...[
                const SizedBox(height: 22),
                Wrap(
                  alignment: WrapAlignment.center,
                  spacing: 10,
                  runSpacing: 10,
                  children: actions!,
                ),
              ],
            ],
          ),
        ),
      ),
    );
  }
}

String _feedbackText(Widget widget) {
  if (widget is Text) {
    return widget.data ?? widget.textSpan?.toPlainText() ?? '';
  }
  if (widget is Flex) {
    return widget.children
        .map(_feedbackText)
        .where((s) => s.isNotEmpty)
        .join(' ');
  }
  if (widget is SingleChildRenderObjectWidget && widget.child != null) {
    return _feedbackText(widget.child!);
  }
  return '';
}

/// Preserves ScaffoldMessenger timing/dismissal while using the shared surface.
SnackBar atlasSnackBar({
  required Widget content,
  Color? backgroundColor,
  SnackBarBehavior? behavior,
  double? elevation,
  ShapeBorder? shape,
  EdgeInsetsGeometry? margin,
  Duration duration = const Duration(seconds: 4),
}) {
  final accent = backgroundColor == AtlasColors.red
      ? AtlasColors.red
      : backgroundColor == AtlasColors.green
      ? AtlasColors.green
      : AtlasColors.primary;
  return SnackBar(
    backgroundColor: Colors.transparent,
    elevation: 0,
    behavior: SnackBarBehavior.floating,
    margin: margin ?? const EdgeInsets.all(16),
    padding: EdgeInsets.zero,
    duration: duration,
    content: Builder(
      builder: (context) => AtlasFeedback(
        floating: false,
        color: accent,
        icon: accent == AtlasColors.red
            ? AtlasIcons.error_outline_rounded
            : accent == AtlasColors.green
            ? AtlasIcons.check_circle_outline_rounded
            : AtlasIcons.info_outline_rounded,
        title: accent == AtlasColors.red
            ? 'Unable to continue'
            : accent == AtlasColors.green
            ? 'Success'
            : 'Information',
        message: _feedbackText(content),
        onClose: () => ScaffoldMessenger.of(context).hideCurrentSnackBar(),
      ),
    ),
  );
}

AtlasIcon? _feedbackIcon(Widget widget) {
  if (widget is AtlasIcon) {
    return widget;
  }
  if (widget is Flex) {
    for (final child in widget.children) {
      final found = _feedbackIcon(child);
      if (found != null) {
        return found;
      }
    }
  }
  if (widget is SingleChildRenderObjectWidget && widget.child != null) {
    return _feedbackIcon(widget.child!);
  }
  return null;
}
