import 'package:flutter/material.dart';

import '../theme/app_theme.dart';

class SegmentedOption<T> {
  const SegmentedOption({
    required this.value,
    required this.label,
    this.semanticLabel,
  });

  final T value;
  final String label;
  final String? semanticLabel;
}

class SegmentedControl<T> extends StatelessWidget {
  const SegmentedControl({
    super.key,
    required this.options,
    required this.value,
    required this.onChanged,
    this.disabled = false,
  });

  final List<SegmentedOption<T>> options;
  final T value;
  final ValueChanged<T> onChanged;
  final bool disabled;

  @override
  Widget build(BuildContext context) {
    final colors = context.colors;

    return Opacity(
      opacity: disabled ? 0.5 : 1,
      child: Container(
        padding: const EdgeInsets.all(Spacing.one),
        decoration: BoxDecoration(
          color: colors.backgroundElement,
          borderRadius: BorderRadius.circular(Radii.medium),
        ),
        child: Row(
          children: [
            for (final (index, option) in options.indexed) ...[
              if (index > 0) const SizedBox(width: Spacing.one),
              Expanded(
                child: _Segment(
                  option: option,
                  selected: option.value == value,
                  disabled: disabled,
                  onTap: () => onChanged(option.value),
                ),
              ),
            ],
          ],
        ),
      ),
    );
  }
}

class _Segment<T> extends StatelessWidget {
  const _Segment({
    required this.option,
    required this.selected,
    required this.disabled,
    required this.onTap,
  });

  final SegmentedOption<T> option;
  final bool selected;
  final bool disabled;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final colors = context.colors;

    return Semantics(
      inMutuallyExclusiveGroup: true,
      selected: selected,
      enabled: !disabled,
      label: option.semanticLabel ?? option.label,
      child: Material(
        color: selected ? colors.accent : Colors.transparent,
        borderRadius: BorderRadius.circular(Radii.small),
        child: InkWell(
          onTap: disabled ? null : onTap,
          borderRadius: BorderRadius.circular(Radii.small),
          child: Padding(
            padding: const EdgeInsets.symmetric(
              vertical: Spacing.two + Spacing.one,
              horizontal: Spacing.one,
            ),
            // Long player names shrink to fit rather than wrapping or clipping.
            child: FittedBox(
              fit: BoxFit.scaleDown,
              child: Text(
                option.label,
                maxLines: 1,
                style: AppText.smallBold.copyWith(
                  color: selected ? colors.onPrimary : colors.text,
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }
}
