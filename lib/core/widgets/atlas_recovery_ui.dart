import '../services/atlas_operation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:heroicons/heroicons.dart';

import '../theme/atlas_design.dart';

/// Account recovery surfaces use the reviewed maintenance-page design.
class AtlasRecoveryNotice {
  const AtlasRecoveryNotice({
    required this.title,
    required this.message,
    this.color = AtlasColors.primary,
    this.icon = HeroIcons.envelope,
  });
  final String title;
  final String message;
  final Color color;
  final HeroIcons icon;
}

class AtlasRecoveryPage extends StatefulWidget {
  const AtlasRecoveryPage({
    required this.title,
    required this.subtitle,
    required this.onBack,
    required this.busy,
    required this.child,
    this.loadingMessage = 'Please wait.',
    this.notice,
    this.onCloseNotice,
    this.onNoticePrimary,
    this.noticePrimaryLabel = 'OK',
    super.key,
  });
  final String title;
  final String subtitle;
  final VoidCallback onBack;
  final bool busy;
  final String loadingMessage;
  final AtlasRecoveryNotice? notice;
  final VoidCallback? onCloseNotice;
  final VoidCallback? onNoticePrimary;
  final String noticePrimaryLabel;
  final Widget child;

  @override
  State<AtlasRecoveryPage> createState() => _AtlasRecoveryPageState();
}

class _AtlasRecoveryPageState extends State<AtlasRecoveryPage> {
  bool _hideProgress = false;

  @override
  void didUpdateWidget(AtlasRecoveryPage oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.busy != widget.busy) {
      _hideProgress = false;
    }
  }

  @override
  Widget build(BuildContext context) {
    final notice = widget.notice;
    return AnnotatedRegion<SystemUiOverlayStyle>(
      value: const SystemUiOverlayStyle(
        statusBarColor: Colors.transparent,
        statusBarIconBrightness: Brightness.light,
        statusBarBrightness: Brightness.dark,
        systemNavigationBarColor: Colors.white,
        systemNavigationBarIconBrightness: Brightness.dark,
        systemNavigationBarDividerColor: Colors.transparent,
        systemNavigationBarContrastEnforced: false,
      ),
      child: PopScope(
        canPop: !widget.busy,
        child: Scaffold(
          backgroundColor: AtlasColors.background,
          appBar: AppBar(
            automaticallyImplyLeading: false,
            backgroundColor: AtlasColors.primary,
            foregroundColor: Colors.white,
            surfaceTintColor: Colors.transparent,
            elevation: 0,
            scrolledUnderElevation: 0,
            toolbarHeight: 88,
            leading: IconButton(
              tooltip: 'Back',
              onPressed: widget.busy ? null : widget.onBack,
              icon: const HeroIcon(
                HeroIcons.arrowLeft,
                color: Colors.white,
                style: HeroIconStyle.outline,
                size: 22,
              ),
            ),
            titleSpacing: 0,
            title: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  'ATLAS',
                  style: AtlasText.outfit(color: Colors.white, fontSize: 24),
                ),
                const SizedBox(height: 5),
                Text(
                  widget.title,
                  style: AtlasText.poppins(
                    color: AtlasColors.lightBlue,
                    fontSize: 12,
                  ),
                ),
              ],
            ),
          ),
          body: Stack(
            fit: StackFit.expand,
            children: [
              AbsorbPointer(
                absorbing: widget.busy,
                child: SafeArea(
                  top: false,
                  child: SingleChildScrollView(
                    keyboardDismissBehavior:
                        ScrollViewKeyboardDismissBehavior.onDrag,
                    padding: const EdgeInsets.all(24),
                    child: Center(
                      child: ConstrainedBox(
                        constraints: const BoxConstraints(maxWidth: 520),
                        child: Container(
                          padding: const EdgeInsets.all(24),
                          decoration: BoxDecoration(
                            color: Colors.white,
                            borderRadius: BorderRadius.circular(20),
                            boxShadow: const [AtlasShadows.surface],
                          ),
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.stretch,
                            children: [
                              Text(
                                widget.title,
                                style: AtlasText.outfit(
                                  color: AtlasColors.primary,
                                  fontSize: 24,
                                ),
                              ),
                              const SizedBox(height: 8),
                              Text(
                                widget.subtitle,
                                style: AtlasText.poppins(
                                  color: AtlasColors.muted,
                                  height: 1.6,
                                ),
                              ),
                              const SizedBox(height: 24),
                              widget.child,
                            ],
                          ),
                        ),
                      ),
                    ),
                  ),
                ),
              ),
              if (widget.busy && !_hideProgress)
                _RecoveryMessage(
                  notice: AtlasRecoveryNotice(
                    title: 'Please wait',
                    message: widget.loadingMessage,
                    icon: HeroIcons.arrowPath,
                  ),
                  loading: true,
                  onClose: () => setState(() => _hideProgress = true),
                ),
              if (!widget.busy && notice != null)
                _RecoveryMessage(
                  notice: notice,
                  onClose: widget.onCloseNotice ?? () {},
                  onPrimary: widget.onNoticePrimary ?? widget.onCloseNotice,
                  primaryLabel: widget.noticePrimaryLabel,
                ),
            ],
          ),
        ),
      ),
    );
  }
}

class _RecoveryMessage extends StatelessWidget {
  const _RecoveryMessage({
    required this.notice,
    required this.onClose,
    this.onPrimary,
    this.primaryLabel = 'OK',
    this.loading = false,
  });
  final AtlasRecoveryNotice notice;
  final VoidCallback onClose;
  final VoidCallback? onPrimary;
  final String primaryLabel;
  final bool loading;

  @override
  Widget build(BuildContext context) => Positioned.fill(
    child: ColoredBox(
      color: Colors.black.withValues(alpha: .32),
      child: SafeArea(
        child: Center(
          child: AtlasFeedback(
            icon: loading
                ? AtlasIcons.hourglass_top_rounded
                : notice.color == AtlasColors.red
                ? AtlasIcons.error_outline_rounded
                : notice.color == AtlasColors.green
                ? AtlasIcons.check_circle_outline_rounded
                : AtlasIcons.info_outline_rounded,
            color: notice.color,
            title: notice.title,
            message: notice.message,
            showProgress: loading,
            onClose: onClose,
            onCancel: loading
                ? () {
                    AtlasOperation.cancelAll();
                    onClose();
                  }
                : null,
            primaryLabel: loading ? null : primaryLabel,
            onPrimary: onPrimary ?? onClose,
          ),
        ),
      ),
    ),
  );
}

class AtlasRecoveryButton extends StatelessWidget {
  const AtlasRecoveryButton({
    required this.label,
    required this.onPressed,
    this.outlined = false,
    this.color = AtlasColors.primary,
    super.key,
  });
  final String label;
  final VoidCallback? onPressed;
  final bool outlined;
  final Color color;

  @override
  Widget build(BuildContext context) => SizedBox(
    width: double.infinity,
    child: FilledButton(
      onPressed: onPressed,
      style: FilledButton.styleFrom(
        backgroundColor: outlined ? Colors.white : color,
        foregroundColor: outlined ? color : Colors.white,
        disabledBackgroundColor: AtlasColors.disabled,
        disabledForegroundColor: AtlasColors.muted,
        elevation: 0,
        minimumSize: const Size(0, 48),
        padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 13),
        side: outlined
            ? BorderSide(color: color.withValues(alpha: .24))
            : BorderSide.none,
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(12)),
      ),
      child: Text(
        label,
        style: AtlasText.outfit(
          color: onPressed == null
              ? AtlasColors.muted
              : outlined
              ? color
              : Colors.white,
          fontSize: 13,
        ),
      ),
    ),
  );
}

class AtlasRecoveryField extends StatefulWidget {
  const AtlasRecoveryField({
    required this.label,
    required this.controller,
    this.hint,
    this.password = false,
    this.readOnly = false,
    this.enabled = true,
    this.validator,
    super.key,
  });
  final String label;
  final TextEditingController controller;
  final String? hint;
  final bool password;
  final bool readOnly;
  final bool enabled;
  final String? Function(String?)? validator;

  @override
  State<AtlasRecoveryField> createState() => _AtlasRecoveryFieldState();
}

class _AtlasRecoveryFieldState extends State<AtlasRecoveryField> {
  bool _hidePassword = true;

  OutlineInputBorder _border(Color color, [double width = 1]) =>
      OutlineInputBorder(
        borderRadius: BorderRadius.circular(12),
        borderSide: BorderSide(color: color, width: width),
      );

  @override
  Widget build(BuildContext context) => Padding(
    padding: const EdgeInsets.only(bottom: 16),
    child: Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text(
          widget.label.toUpperCase(),
          style: AtlasText.outfit(
            color: AtlasColors.primary,
            fontSize: 11,
            letterSpacing: .6,
          ),
        ),
        const SizedBox(height: 7),
        AtlasFieldShell(
          child: TextFormField(
            controller: widget.controller,
            validator: widget.validator,
            readOnly: widget.readOnly,
            enabled: widget.enabled,
            obscureText: widget.password && _hidePassword,
            autocorrect: false,
            enableSuggestions: false,
            cursorColor: AtlasColors.primary,
            keyboardType: widget.password
                ? TextInputType.visiblePassword
                : TextInputType.emailAddress,
            style: AtlasText.poppins(color: AtlasColors.text),
            decoration: InputDecoration(
              filled: true,
              fillColor: Colors.white,
              hintText: widget.hint,
              hintStyle: AtlasText.poppins(color: AtlasColors.muted),
              contentPadding: const EdgeInsets.symmetric(
                horizontal: 14,
                vertical: 15,
              ),
              prefixIcon: HeroIcon(
                widget.password ? HeroIcons.lockClosed : HeroIcons.envelope,
                color: AtlasColors.primary,
                size: 20,
              ),
              suffixIcon: widget.password
                  ? IconButton(
                      tooltip: _hidePassword
                          ? 'Show password'
                          : 'Hide password',
                      onPressed: widget.enabled
                          ? () => setState(() => _hidePassword = !_hidePassword)
                          : null,
                      icon: HeroIcon(
                        _hidePassword ? HeroIcons.eyeSlash : HeroIcons.eye,
                        color: AtlasColors.muted,
                        size: 20,
                      ),
                    )
                  : null,
              border: _border(AtlasColors.border),
              enabledBorder: _border(AtlasColors.border),
              focusedBorder: _border(AtlasColors.lightBlue, 1.6),
              errorBorder: _border(AtlasColors.red),
              focusedErrorBorder: _border(AtlasColors.red, 1.6),
            ),
          ),
        ),
      ],
    ),
  );
}
