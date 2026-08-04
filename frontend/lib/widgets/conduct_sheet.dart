/// The conduct-penalty flow, WSF Rule 15: warning, stroke, game, or match,
/// with an optional reason. Game and match awards are confirmed before they
/// are returned, since both are hard to reverse in front of a crowd.
library;

import 'package:flutter/material.dart';

import '../domain/match.dart';
import '../domain/rules.dart';
import '../domain/types.dart';
import '../theme/app_theme.dart';
import 'app_button.dart';
import 'decision_badge.dart';
import 'segmented_control.dart';

class ConductOutcome {
  const ConductOutcome({
    required this.against,
    required this.penalty,
    this.reason,
  });

  final Side against;
  final ConductPenalty penalty;
  final ConductReason? reason;
}

Future<ConductOutcome?> showConductSheet(
  BuildContext context,
  MatchState state,
) {
  return showModalBottomSheet<ConductOutcome>(
    context: context,
    isScrollControlled: true,
    useSafeArea: true,
    backgroundColor: context.colors.background,
    shape: const RoundedRectangleBorder(
      borderRadius: BorderRadius.vertical(top: Radius.circular(Radii.large)),
    ),
    builder: (context) => _ConductSheet(state: state),
  );
}

class _ConductSheet extends StatefulWidget {
  const _ConductSheet({required this.state});

  final MatchState state;

  @override
  State<_ConductSheet> createState() => _ConductSheetState();
}

class _ConductSheetState extends State<_ConductSheet> {
  Side? _against;
  ConductPenalty? _penalty;
  ConductReason? _reason;

  String _name(Side side) => playerFor(widget.state.setup, side).fullName;

  String _impact(ConductPenalty penalty, Side against) => switch (penalty) {
        ConductPenalty.warning => 'No score change',
        ConductPenalty.stroke => 'Point to ${_name(otherSide(against))}',
        ConductPenalty.game => 'Game to ${_name(otherSide(against))}',
        ConductPenalty.match => 'Match to ${_name(otherSide(against))}',
      };

  Future<void> _apply() async {
    final against = _against;
    final penalty = _penalty;
    if (against == null || penalty == null) return;

    // Awarding a game or the match is announced to the whole court —
    // make the official say it twice.
    if (penalty == ConductPenalty.game || penalty == ConductPenalty.match) {
      final confirmed = await showDialog<bool>(
        context: context,
        builder: (context) => AlertDialog(
          title: Text('${penalty.label}?'),
          content: Text(
            '${_impact(penalty, against)}. This is recorded against '
            '${_name(against)} and applied to the score immediately.',
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(context, false),
              child: const Text('Cancel'),
            ),
            TextButton(
              onPressed: () => Navigator.pop(context, true),
              child: Text(
                'Confirm',
                style: TextStyle(color: context.colors.danger),
              ),
            ),
          ],
        ),
      );
      if (confirmed != true || !mounted) return;
    }

    if (!mounted) return;
    Navigator.pop(
      context,
      ConductOutcome(against: against, penalty: penalty, reason: _reason),
    );
  }

  @override
  Widget build(BuildContext context) {
    final colors = context.colors;
    final against = _against;

    return Padding(
      padding: EdgeInsets.only(
        left: Spacing.three,
        right: Spacing.three,
        top: Spacing.three,
        bottom: Spacing.three + MediaQuery.viewInsetsOf(context).bottom,
      ),
      child: SingleChildScrollView(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Center(
              child: Container(
                width: 36,
                height: 4,
                decoration: BoxDecoration(
                  color: colors.border,
                  borderRadius: BorderRadius.circular(Radii.pill),
                ),
              ),
            ),
            const SizedBox(height: Spacing.three),
            Text(
              'Conduct penalty',
              style: AppText.subtitle.copyWith(color: colors.text),
            ),
            const SizedBox(height: Spacing.one),
            Text(
              'Against which player?',
              style: AppText.small.copyWith(color: colors.textSecondary),
            ),
            const SizedBox(height: Spacing.two),
            SegmentedControl<Side?>(
              value: _against,
              onChanged: (side) => setState(() => _against = side),
              options: [
                SegmentedOption(value: Side.a, label: _name(Side.a)),
                SegmentedOption(value: Side.b, label: _name(Side.b)),
              ],
            ),
            const SizedBox(height: Spacing.three),
            Text(
              'Penalty',
              style: AppText.smallBold.copyWith(color: colors.text),
            ),
            const SizedBox(height: Spacing.two),
            for (final penalty in ConductPenalty.values) ...[
              _PenaltyButton(
                penalty: penalty,
                caption: against == null
                    ? penalty.label
                    : _impact(penalty, against),
                selected: _penalty == penalty,
                onTap: () => setState(() => _penalty = penalty),
              ),
              const SizedBox(height: Spacing.two),
            ],
            Text(
              'Reason (optional)',
              style: AppText.smallBold.copyWith(color: colors.text),
            ),
            const SizedBox(height: Spacing.two),
            Wrap(
              spacing: Spacing.two,
              runSpacing: Spacing.two,
              children: [
                for (final reason in ConductReason.values)
                  ChoiceChip(
                    label: Text(reason.label),
                    selected: _reason == reason,
                    onSelected: (selected) =>
                        setState(() => _reason = selected ? reason : null),
                  ),
              ],
            ),
            const SizedBox(height: Spacing.four),
            AppButton(
              title: 'Record penalty',
              onPressed: _against == null || _penalty == null ? null : _apply,
            ),
            const SizedBox(height: Spacing.two),
            AppButton(
              title: 'Cancel',
              variant: AppButtonVariant.ghost,
              onPressed: () => Navigator.pop(context),
            ),
          ],
        ),
      ),
    );
  }
}

class _PenaltyButton extends StatelessWidget {
  const _PenaltyButton({
    required this.penalty,
    required this.caption,
    required this.selected,
    required this.onTap,
  });

  final ConductPenalty penalty;
  final String caption;
  final bool selected;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final colors = context.colors;
    final color = conductColor(penalty);

    return Semantics(
      button: true,
      selected: selected,
      label: '${penalty.label}. $caption',
      child: Material(
        color: selected ? color : colors.backgroundElement,
        borderRadius: BorderRadius.circular(Radii.medium),
        child: InkWell(
          onTap: onTap,
          borderRadius: BorderRadius.circular(Radii.medium),
          child: Container(
            constraints: const BoxConstraints(minHeight: 52),
            padding: const EdgeInsets.symmetric(
              horizontal: Spacing.three,
              vertical: Spacing.two,
            ),
            decoration: BoxDecoration(
              borderRadius: BorderRadius.circular(Radii.medium),
              border: Border.all(color: selected ? color : colors.border),
            ),
            child: Row(
              children: [
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    mainAxisAlignment: MainAxisAlignment.center,
                    children: [
                      Text(
                        penalty.label,
                        style: AppText.body.copyWith(
                          fontWeight: FontWeight.w700,
                          color: selected ? Colors.white : colors.text,
                        ),
                      ),
                      Text(
                        caption,
                        style: AppText.caption.copyWith(
                          color: selected
                              ? Colors.white.withValues(alpha: 0.85)
                              : colors.textSecondary,
                        ),
                      ),
                    ],
                  ),
                ),
                if (selected)
                  const Icon(Icons.check_circle, color: Colors.white),
              ],
            ),
          ),
        ),
      ),
    );
  }
}
