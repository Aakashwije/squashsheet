/// The let-request flow, opened from the scoring screen's Appeal button.
///
/// Regular mode: pick the appealing player, optionally a reason, then the
/// referee's decision — three taps in the common case.
///
/// Elite finals mode: the same request step, then a private ballot. The device
/// is handed to each referee in turn; a selection stays hidden behind a
/// hand-over screen and is locked in with Submit. The majority decides, and
/// three different answers resolve to a yes let. Only the final decision is
/// announced — individual votes go to the admin record.
///
/// Training mode: the decision step shows the WSF Rule 8 rationale before the
/// choice is applied, so the flow doubles as referee practice.
library;

import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../domain/match.dart';
import '../domain/referee.dart';
import '../domain/rules.dart';
import '../domain/types.dart';
import '../theme/app_theme.dart';
import 'app_button.dart';
import 'decision_badge.dart';
import 'segmented_control.dart';

/// Seconds each referee has to submit before the timer shows overdue. The
/// timer keeps the match moving; it never blocks a submission.
const int decisionTimerSeconds = 15;

class AppealOutcome {
  const AppealOutcome({
    required this.by,
    required this.decision,
    this.reason,
    this.votes,
  });

  final Side by;
  final RefereeDecision decision;
  final AppealReason? reason;

  /// Individual panel votes, elite finals only. Admin record — not announced.
  final List<RefereeDecision>? votes;
}

Future<AppealOutcome?> showAppealSheet(BuildContext context, MatchState state) {
  return showModalBottomSheet<AppealOutcome>(
    context: context,
    isScrollControlled: true,
    useSafeArea: true,
    backgroundColor: context.colors.background,
    shape: const RoundedRectangleBorder(
      borderRadius: BorderRadius.vertical(top: Radius.circular(Radii.large)),
    ),
    builder: (context) => _AppealSheet(state: state),
  );
}

class _AppealSheet extends StatefulWidget {
  const _AppealSheet({required this.state});

  final MatchState state;

  @override
  State<_AppealSheet> createState() => _AppealSheetState();
}

class _AppealSheetState extends State<_AppealSheet> {
  Side? _by;
  AppealReason? _reason;
  bool _deciding = false;

  // Elite panel ballot.
  final List<RefereeDecision> _votes = [];
  RefereeDecision? _pendingVote;
  bool _handedOver = false;
  Timer? _ballotClock;
  int _secondsLeft = decisionTimerSeconds;

  // Training mode holds the choice so the explanation can be read first.
  RefereeDecision? _trainingChoice;

  MatchMode get _mode => widget.state.setup.mode;

  String _name(Side side) => playerFor(widget.state.setup, side).fullName;

  @override
  void dispose() {
    _ballotClock?.cancel();
    super.dispose();
  }

  void _startBallotClock() {
    _ballotClock?.cancel();
    _secondsLeft = decisionTimerSeconds;
    _ballotClock = Timer.periodic(const Duration(seconds: 1), (_) {
      if (!mounted) return;
      setState(() => _secondsLeft = _secondsLeft - 1);
    });
  }

  void _submitVote() {
    final vote = _pendingVote;
    if (vote == null) return;
    HapticFeedback.selectionClick();

    _ballotClock?.cancel();
    _votes.add(vote);
    _pendingVote = null;
    _handedOver = false;

    if (_votes.length == panelRoles.length) {
      Navigator.pop(
        context,
        AppealOutcome(
          by: _by!,
          decision: resolvePanelDecision(_votes),
          reason: _reason,
          votes: List.of(_votes),
        ),
      );
      return;
    }
    setState(() {});
  }

  void _finish(RefereeDecision decision) {
    Navigator.pop(
      context,
      AppealOutcome(by: _by!, decision: decision, reason: _reason),
    );
  }

  @override
  Widget build(BuildContext context) {
    final colors = context.colors;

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
            if (!_deciding) _buildRequest(colors) else _buildDecision(colors),
          ],
        ),
      ),
    );
  }

  Widget _buildRequest(AppColors colors) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Text('Let request', style: AppText.subtitle.copyWith(color: colors.text)),
        const SizedBox(height: Spacing.one),
        Text(
          'Who is appealing?',
          style: AppText.small.copyWith(color: colors.textSecondary),
        ),
        const SizedBox(height: Spacing.two),
        SegmentedControl<Side?>(
          value: _by,
          onChanged: (side) => setState(() => _by = side),
          options: [
            SegmentedOption(value: Side.a, label: _name(Side.a)),
            SegmentedOption(value: Side.b, label: _name(Side.b)),
          ],
        ),
        const SizedBox(height: Spacing.three),
        Text(
          'Reason (optional)',
          style: AppText.smallBold.copyWith(color: colors.text),
        ),
        const SizedBox(height: Spacing.two),
        Wrap(
          spacing: Spacing.two,
          runSpacing: Spacing.two,
          children: [
            for (final reason in AppealReason.values)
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
          title: _mode == MatchMode.eliteFinals
              ? 'Open referee ballot'
              : 'Referee decision',
          onPressed: _by == null
              ? null
              : () => setState(() => _deciding = true),
        ),
        const SizedBox(height: Spacing.two),
        AppButton(
          title: 'Cancel',
          variant: AppButtonVariant.ghost,
          onPressed: () => Navigator.pop(context),
        ),
      ],
    );
  }

  Widget _buildDecision(AppColors colors) {
    return switch (_mode) {
      MatchMode.eliteFinals => _buildBallot(colors),
      MatchMode.training => _buildTraining(colors),
      MatchMode.regular => _buildRegular(colors),
    };
  }

  Widget _buildRegular(AppColors colors) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Text('Decision', style: AppText.subtitle.copyWith(color: colors.text)),
        const SizedBox(height: Spacing.one),
        Text(
          '${_name(_by!)} asks for a let.',
          style: AppText.small.copyWith(color: colors.textSecondary),
        ),
        const SizedBox(height: Spacing.three),
        for (final decision in RefereeDecision.values) ...[
          _DecisionButton(
            decision: decision,
            caption: _impactCaption(decision),
            selected: false,
            onTap: () => _finish(decision),
          ),
          const SizedBox(height: Spacing.two),
        ],
        AppButton(
          title: 'Cancel',
          variant: AppButtonVariant.ghost,
          onPressed: () => Navigator.pop(context),
        ),
      ],
    );
  }

  Widget _buildTraining(AppColors colors) {
    final choice = _trainingChoice;

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Text(
          'Practice decision',
          style: AppText.subtitle.copyWith(color: colors.text),
        ),
        const SizedBox(height: Spacing.one),
        Text(
          '${_name(_by!)} asks for a let. Choose, then check the rationale.',
          style: AppText.small.copyWith(color: colors.textSecondary),
        ),
        const SizedBox(height: Spacing.three),
        for (final decision in RefereeDecision.values) ...[
          _DecisionButton(
            decision: decision,
            caption: _impactCaption(decision),
            selected: choice == decision,
            onTap: () => setState(() => _trainingChoice = decision),
          ),
          const SizedBox(height: Spacing.two),
        ],
        if (choice != null) ...[
          Container(
            padding: const EdgeInsets.all(Spacing.three),
            decoration: BoxDecoration(
              border: Border.all(color: decisionColor(choice)),
              borderRadius: BorderRadius.circular(Radii.medium),
            ),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                DecisionBadge(decision: choice, compact: true),
                const SizedBox(height: Spacing.two),
                Text(
                  decisionExplanation(choice),
                  style: AppText.small.copyWith(color: colors.text),
                ),
              ],
            ),
          ),
          const SizedBox(height: Spacing.three),
          AppButton(
            title: 'Apply ${choice.label.toLowerCase()}',
            onPressed: () => _finish(choice),
          ),
          const SizedBox(height: Spacing.two),
        ],
        AppButton(
          title: 'Cancel',
          variant: AppButtonVariant.ghost,
          onPressed: () => Navigator.pop(context),
        ),
      ],
    );
  }

  Widget _buildBallot(AppColors colors) {
    final role = panelRoles[_votes.length];

    if (!_handedOver) {
      return Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Text(
            'Referee ballot',
            style: AppText.subtitle.copyWith(color: colors.text),
          ),
          const SizedBox(height: Spacing.one),
          Text(
            '${_name(_by!)} asks for a let. Hand the device to the $role. '
            'Selections stay hidden until all three have submitted.',
            style: AppText.small.copyWith(color: colors.textSecondary),
          ),
          const SizedBox(height: Spacing.three),
          _BallotProgress(submitted: _votes.length),
          const SizedBox(height: Spacing.four),
          AppButton(
            title: 'I am the $role',
            onPressed: () {
              _startBallotClock();
              setState(() => _handedOver = true);
            },
          ),
          const SizedBox(height: Spacing.two),
          AppButton(
            title: 'Cancel appeal',
            variant: AppButtonVariant.ghost,
            onPressed: () => Navigator.pop(context),
          ),
        ],
      );
    }

    final overdue = _secondsLeft <= 0;

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Row(
          mainAxisAlignment: MainAxisAlignment.spaceBetween,
          children: [
            Flexible(
              child: Text(
                role,
                style: AppText.subtitle.copyWith(color: colors.text),
              ),
            ),
            StatusPill(
              label: overdue ? 'TIME' : '0:${_secondsLeft.toString().padLeft(2, '0')}',
              color: overdue ? colors.danger : colors.primary,
              compact: true,
            ),
          ],
        ),
        const SizedBox(height: Spacing.one),
        Text(
          'Your decision is private. Submit to pass the device on.',
          style: AppText.small.copyWith(color: colors.textSecondary),
        ),
        const SizedBox(height: Spacing.three),
        for (final decision in RefereeDecision.values) ...[
          _DecisionButton(
            decision: decision,
            caption: _impactCaption(decision),
            selected: _pendingVote == decision,
            onTap: () => setState(() => _pendingVote = decision),
          ),
          const SizedBox(height: Spacing.two),
        ],
        AppButton(
          title: 'Submit decision',
          onPressed: _pendingVote == null ? null : _submitVote,
        ),
        const SizedBox(height: Spacing.two),
        AppButton(
          title: 'Cancel appeal',
          variant: AppButtonVariant.ghost,
          onPressed: () => Navigator.pop(context),
        ),
      ],
    );
  }

  String _impactCaption(RefereeDecision decision) => switch (decision) {
        RefereeDecision.noLet => 'Point to ${_name(otherSide(_by!))}',
        RefereeDecision.yesLet => 'Rally is replayed',
        RefereeDecision.stroke => 'Point to ${_name(_by!)}',
      };
}

class _BallotProgress extends StatelessWidget {
  const _BallotProgress({required this.submitted});

  final int submitted;

  @override
  Widget build(BuildContext context) {
    final colors = context.colors;

    return Row(
      children: [
        for (final (index, role) in panelRoles.indexed) ...[
          if (index > 0) const SizedBox(width: Spacing.two),
          Expanded(
            child: Container(
              padding: const EdgeInsets.symmetric(vertical: Spacing.two),
              decoration: BoxDecoration(
                color: index < submitted
                    ? colors.backgroundSelected
                    : colors.backgroundElement,
                border: Border.all(
                  color: index < submitted ? colors.accent : colors.border,
                ),
                borderRadius: BorderRadius.circular(Radii.small),
              ),
              child: Text(
                index < submitted ? 'Submitted' : role,
                textAlign: TextAlign.center,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: AppText.caption.copyWith(
                  color: index < submitted ? colors.accent : colors.textSecondary,
                ),
              ),
            ),
          ),
        ],
      ],
    );
  }
}

class _DecisionButton extends StatelessWidget {
  const _DecisionButton({
    required this.decision,
    required this.caption,
    required this.selected,
    required this.onTap,
  });

  final RefereeDecision decision;
  final String caption;
  final bool selected;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final colors = context.colors;
    final color = decisionColor(decision);

    return Semantics(
      button: true,
      selected: selected,
      label: '${decision.label}. $caption',
      child: Material(
        color: selected ? color : colors.backgroundElement,
        borderRadius: BorderRadius.circular(Radii.medium),
        child: InkWell(
          onTap: onTap,
          borderRadius: BorderRadius.circular(Radii.medium),
          child: Container(
            constraints: const BoxConstraints(minHeight: 56),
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
                        decision.label,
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
