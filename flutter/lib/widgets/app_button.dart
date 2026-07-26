import 'package:flutter/material.dart';

import '../theme/app_theme.dart';

enum AppButtonVariant { primary, secondary, danger, ghost }

class AppButton extends StatelessWidget {
  const AppButton({
    super.key,
    required this.title,
    this.onPressed,
    this.variant = AppButtonVariant.primary,
    this.compact = false,
    this.semanticLabel,
  });

  final String title;

  /// A null callback renders the button disabled.
  final VoidCallback? onPressed;
  final AppButtonVariant variant;
  final bool compact;
  final String? semanticLabel;

  @override
  Widget build(BuildContext context) {
    final colors = context.colors;
    final disabled = onPressed == null;

    final background = switch (variant) {
      AppButtonVariant.primary => colors.accent,
      AppButtonVariant.danger => colors.danger,
      AppButtonVariant.ghost => Colors.transparent,
      AppButtonVariant.secondary => colors.backgroundElement,
    };
    final foreground =
        variant == AppButtonVariant.primary || variant == AppButtonVariant.danger
            ? colors.onPrimary
            : colors.text;

    return Semantics(
      button: true,
      enabled: !disabled,
      label: semanticLabel,
      // A supplied label replaces the visible text rather than being read
      // alongside it.
      excludeSemantics: semanticLabel != null,
      child: Opacity(
        opacity: disabled ? 0.4 : 1,
        child: Material(
          color: background,
          borderRadius: BorderRadius.circular(Radii.medium),
          child: InkWell(
            onTap: onPressed,
            borderRadius: BorderRadius.circular(Radii.medium),
            child: Container(
              constraints: BoxConstraints(minHeight: compact ? 40 : 48),
              padding: EdgeInsets.symmetric(
                vertical: compact ? Spacing.two : Spacing.three,
                horizontal: compact ? Spacing.three : Spacing.four,
              ),
              decoration: BoxDecoration(
                borderRadius: BorderRadius.circular(Radii.medium),
                border: Border.all(
                  color: variant == AppButtonVariant.ghost
                      ? Colors.transparent
                      : background,
                  width: hairline,
                ),
              ),
              alignment: Alignment.center,
              child: Text(
                title,
                textAlign: TextAlign.center,
                style: AppText.smallBold.copyWith(color: foreground),
              ),
            ),
          ),
        ),
      ),
    );
  }
}
