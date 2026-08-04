import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:go_router/go_router.dart';
import 'package:provider/provider.dart';

import '../domain/match.dart';
import '../domain/referee.dart';
import '../domain/rules.dart';
import '../domain/types.dart';
import '../state/match_store.dart';
import '../theme/app_theme.dart';
import '../util/format.dart';
import '../widgets/app_button.dart';
import '../widgets/appeal_sheet.dart';
import '../widgets/conduct_sheet.dart';
import '../widgets/decision_badge.dart';
import '../widgets/layout.dart';
import '../widgets/score_panel.dart';
import '../widgets/segmented_control.dart';
import '../widgets/timer_sheet.dart';

/// Seconds of rest between games, WSF Rule 7 — drives the interval countdown.
const int intervalSeconds = 90;

BallState? _ballStateFor(MatchState state, Side side) {
  if (isMatchBall(state, side)) return BallState.match;
  if (isGameBall(state.currentGame.scoreA, state.currentGame.scoreB, side)) {
    return BallState.game;
  }
  return null;
}

/// Where the match stands, for the phase chip above the scoreboard.
enum MatchPhase { warmUp, inGame, interval, gameBall, matchBall, complete }

MatchPhase phaseOf(MatchState state) {
  if (state.isComplete) return MatchPhase.complete;
  if (state.rallies.isEmpty) return MatchPhase.warmUp;
  if (state.currentGame.rallies.isEmpty && state.games.length > 1) {
    return MatchPhase.interval;
  }
  if (isMatchBall(state, Side.a) || isMatchBall(state, Side.b)) {
    return MatchPhase.matchBall;
  }
  if (isGameBall(state.currentGame.scoreA, state.currentGame.scoreB, Side.a) ||
      isGameBall(state.currentGame.scoreA, state.currentGame.scoreB, Side.b)) {
    return MatchPhase.gameBall;
  }
  return MatchPhase.inGame;
}

/// Explains what the rules require of the next serve.
String _serveInstruction(MatchState state) {
  final server = playerFor(state.setup, state.server).fullName;

  if (state.currentGame.rallies.isEmpty) {
    return 'Game ${state.currentGame.gameNo} — $server to serve and choose a box';
  }
  if (state.boxChoiceOpen) {
    return 'Hand-out — $server to serve and choose a box';
  }
  return '$server to serve from the ${state.serviceBox.longName} box';
}

class ScoringScreen extends StatefulWidget {
  const ScoringScreen({super.key});

  @override
  State<ScoringScreen> createState() => _ScoringScreenState();
}

class _ScoringScreenState extends State<ScoringScreen> {
  /// Box the marker picked for the next serve, when the choice is theirs.
  ServiceBox? _boxOverride;
  Timer? _clock;
  DateTime _now = DateTime.now();

  /// Guards the appeal/conduct flows so a keyboard shortcut cannot open a
  /// second sheet over the first.
  bool _flowOpen = false;

  @override
  void initState() {
    super.initState();
    _clock = Timer.periodic(const Duration(seconds: 1), (_) {
      if (mounted) setState(() => _now = DateTime.now());
    });
  }

  @override
  void dispose() {
    _clock?.cancel();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final store = context.watch<MatchStore>();
    final state = store.state;

    if (!store.isHydrated || state == null) {
      return Scaffold(
        appBar: AppBar(title: const Text('Live scoring')),
        body: Center(
          child: Column(
            mainAxisAlignment: MainAxisAlignment.center,
            children: [
              Text(
                store.isHydrated ? 'No match in progress.' : 'Loading match…',
                style:
                    AppText.small.copyWith(color: context.colors.textSecondary),
              ),
              if (store.isHydrated) ...[
                const SizedBox(height: Spacing.three),
                AppButton(
                  title: 'Set up a match',
                  onPressed: () => context.go('/'),
                ),
              ],
            ],
          ),
        ),
      );
    }

    return Scaffold(
      appBar: AppBar(
        title: Text(
          state.setup.mode == MatchMode.regular
              ? 'Live scoring'
              : 'Live scoring · ${state.setup.mode.label}',
        ),
        actions: [
          if (!state.isComplete)
            IconButton(
              tooltip: 'Stoppage timers',
              icon: const Icon(Icons.timer_outlined),
              onPressed: () => _openTimers(store, state),
            ),
        ],
      ),
      body: Focus(
        autofocus: true,
        onKeyEvent: (node, event) => _handleShortcut(store, state, event),
        child: SafeArea(
          child: ContentWidth(
            child: LayoutBuilder(
              builder: (context, constraints) {
                // The panels take most of the screen when there is room, and
                // fall back to a usable minimum on short windows — the rest of
                // the controls scroll rather than overflowing.
                final panelHeight =
                    math.max(200.0, constraints.maxHeight * 0.45);

                return Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    Expanded(
                      child: SingleChildScrollView(
                        padding: const EdgeInsets.fromLTRB(
                          Spacing.three,
                          Spacing.three,
                          Spacing.three,
                          Spacing.three,
                        ),
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.stretch,
                          children: [
                            _StatusBar(state: state, now: _now),
                            const SizedBox(height: Spacing.two),
                            _PhaseRow(state: state, now: _now),
                            const SizedBox(height: Spacing.two),
                            if (state.isComplete)
                              _MatchResult(state: state)
                            else
                              _LiveScoring(
                                state: state,
                                panelHeight: panelHeight,
                                boxOverride: _boxOverride,
                                onBoxChanged: (box) =>
                                    setState(() => _boxOverride = box),
                                onRally: (winner) =>
                                    _handleRally(store, state, winner),
                              ),
                          ],
                        ),
                      ),
                    ),
                    // The action bar stays reachable no matter how far the
                    // log above has been scrolled.
                    Padding(
                      padding: const EdgeInsets.all(Spacing.three),
                      child: _ActionBar(
                        store: store,
                        isComplete: state.isComplete,
                        onAppeal: () => _openAppeal(store, state),
                        onConduct: () => _openConduct(store, state),
                        onUndo: () => _handleUndo(store),
                        onRedo: () => _handleRedo(store),
                      ),
                    ),
                  ],
                );
              },
            ),
          ),
        ),
      ),
    );
  }

  KeyEventResult _handleShortcut(
    MatchStore store,
    MatchState state,
    KeyEvent event,
  ) {
    if (event is! KeyDownEvent || _flowOpen) return KeyEventResult.ignored;

    if (event.logicalKey == LogicalKeyboardKey.keyU) {
      if (store.canUndo) _handleUndo(store);
      return KeyEventResult.handled;
    }
    if (event.logicalKey == LogicalKeyboardKey.keyR) {
      if (store.canRedo) _handleRedo(store);
      return KeyEventResult.handled;
    }
    if (state.isComplete) return KeyEventResult.ignored;

    if (event.logicalKey == LogicalKeyboardKey.digit1) {
      _handleRally(store, state, Side.a);
      return KeyEventResult.handled;
    }
    if (event.logicalKey == LogicalKeyboardKey.digit2) {
      _handleRally(store, state, Side.b);
      return KeyEventResult.handled;
    }
    if (event.logicalKey == LogicalKeyboardKey.keyA) {
      _openAppeal(store, state);
      return KeyEventResult.handled;
    }
    if (event.logicalKey == LogicalKeyboardKey.keyC) {
      _openConduct(store, state);
      return KeyEventResult.handled;
    }
    return KeyEventResult.ignored;
  }

  /// The box the next rally is actually served from — the marker's pick when
  /// the choice is open, otherwise the box the rules dictate.
  ServiceBox _servedFrom(MatchState state) => state.boxChoiceOpen
      ? (_boxOverride ?? state.serviceBox)
      : state.serviceBox;

  void _handleRally(MatchStore store, MatchState state, Side winner) {
    store.awardRallyTo(winner, _servedFrom(state));
    setState(() => _boxOverride = null);
    HapticFeedback.mediumImpact();
  }

  void _handleUndo(MatchStore store) {
    store.undo();
    setState(() => _boxOverride = null);
    HapticFeedback.selectionClick();
  }

  void _handleRedo(MatchStore store) {
    store.redo();
    setState(() => _boxOverride = null);
    HapticFeedback.selectionClick();
  }

  Future<void> _openAppeal(MatchStore store, MatchState state) async {
    if (_flowOpen || state.isComplete) return;
    _flowOpen = true;
    try {
      final outcome = await showAppealSheet(context, state);
      if (outcome == null || !mounted) return;

      store.recordAppealDecision(
        by: outcome.by,
        decision: outcome.decision,
        reason: outcome.reason,
        votes: outcome.votes,
        servedFrom: _servedFrom(state),
      );
      setState(() => _boxOverride = null);
      HapticFeedback.heavyImpact();

      final byName = playerFor(state.setup, outcome.by).fullName;
      final opponentName =
          playerFor(state.setup, otherSide(outcome.by)).fullName;
      await _announce(
        badge: DecisionBadge(decision: outcome.decision),
        headline: switch (outcome.decision) {
          RefereeDecision.stroke => 'Stroke to $byName',
          RefereeDecision.yesLet => 'Yes let',
          RefereeDecision.noLet => 'No let',
        },
        detail: switch (outcome.decision) {
          RefereeDecision.stroke => 'Point to $byName',
          RefereeDecision.yesLet => 'Rally replayed — no score change',
          RefereeDecision.noLet => 'Point to $opponentName',
        },
        explanation: state.setup.mode == MatchMode.training
            ? decisionExplanation(outcome.decision)
            : null,
      );
    } finally {
      _flowOpen = false;
    }
  }

  Future<void> _openConduct(MatchStore store, MatchState state) async {
    if (_flowOpen || state.isComplete) return;
    _flowOpen = true;
    try {
      final outcome = await showConductSheet(context, state);
      if (outcome == null || !mounted) return;

      store.recordConductPenalty(
        against: outcome.against,
        penalty: outcome.penalty,
        reason: outcome.reason,
      );
      HapticFeedback.heavyImpact();

      final againstName = playerFor(state.setup, outcome.against).fullName;
      final opponentName =
          playerFor(state.setup, otherSide(outcome.against)).fullName;
      await _announce(
        badge: ConductBadge(penalty: outcome.penalty),
        headline: '${outcome.penalty.label} — $againstName',
        detail: switch (outcome.penalty) {
          ConductPenalty.warning => 'No score change',
          ConductPenalty.stroke => 'Point to $opponentName',
          ConductPenalty.game => 'Game to $opponentName',
          ConductPenalty.match => 'Match to $opponentName',
        },
        explanation: outcome.reason?.label,
      );
    } finally {
      _flowOpen = false;
    }
  }

  Future<void> _announce({
    required Widget badge,
    required String headline,
    required String detail,
    String? explanation,
  }) {
    if (!mounted) return Future.value();
    return showDialog<void>(
      context: context,
      builder: (context) => _DecisionAnnouncement(
        badge: badge,
        headline: headline,
        detail: detail,
        explanation: explanation,
      ),
    );
  }

  Future<void> _openTimers(MatchStore store, MatchState state) async {
    if (_flowOpen || state.isComplete) return;
    _flowOpen = true;
    try {
      await showTimerSheet(
        context,
        playerAName: state.setup.playerA.fullName,
        playerBName: state.setup.playerB.fullName,
        onStarted: (incident, side) =>
            store.recordIncident(incident, side: side),
      );
    } finally {
      _flowOpen = false;
    }
  }
}

/// The final-decision overlay: what the crowd hears, nothing more. Dismisses
/// itself after a few seconds or on tap.
class _DecisionAnnouncement extends StatefulWidget {
  const _DecisionAnnouncement({
    required this.badge,
    required this.headline,
    required this.detail,
    this.explanation,
  });

  final Widget badge;
  final String headline;
  final String detail;
  final String? explanation;

  @override
  State<_DecisionAnnouncement> createState() => _DecisionAnnouncementState();
}

class _DecisionAnnouncementState extends State<_DecisionAnnouncement> {
  Timer? _dismiss;

  @override
  void initState() {
    super.initState();
    // Explanations (training mode) are for reading — leave them up.
    if (widget.explanation == null) {
      _dismiss = Timer(const Duration(milliseconds: 3200), () {
        if (mounted) Navigator.of(context).pop();
      });
    }
  }

  @override
  void dispose() {
    _dismiss?.cancel();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final colors = context.colors;

    return Dialog(
      backgroundColor: colors.backgroundElement,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(Radii.large),
      ),
      child: Padding(
        padding: const EdgeInsets.all(Spacing.four),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Text(
              'DECISION',
              style: AppText.caption.copyWith(
                color: colors.textSecondary,
                letterSpacing: 2.4,
              ),
            ),
            const SizedBox(height: Spacing.three),
            widget.badge,
            const SizedBox(height: Spacing.three),
            Semantics(
              liveRegion: true,
              child: Text(
                widget.headline,
                textAlign: TextAlign.center,
                style: AppText.subtitle.copyWith(color: colors.text),
              ),
            ),
            const SizedBox(height: Spacing.one),
            Text(
              widget.detail,
              textAlign: TextAlign.center,
              style: AppText.small.copyWith(color: colors.textSecondary),
            ),
            if (widget.explanation != null) ...[
              const SizedBox(height: Spacing.three),
              Container(
                padding: const EdgeInsets.all(Spacing.three),
                decoration: BoxDecoration(
                  border: Border.all(color: colors.border),
                  borderRadius: BorderRadius.circular(Radii.medium),
                ),
                child: Text(
                  widget.explanation!,
                  style: AppText.small.copyWith(color: colors.text),
                ),
              ),
            ],
            const SizedBox(height: Spacing.three),
            AppButton(
              title: 'Continue',
              compact: true,
              variant: AppButtonVariant.secondary,
              onPressed: () => Navigator.of(context).pop(),
            ),
          ],
        ),
      ),
    );
  }
}

class _StatusBar extends StatelessWidget {
  const _StatusBar({required this.state, required this.now});

  final MatchState state;
  final DateTime now;

  @override
  Widget build(BuildContext context) {
    final colors = context.colors;
    final start = state.startedAt ?? state.setup.createdAt;
    final end = state.endedAt ?? now;
    final elapsed = formatClock(end.difference(start));
    final tieBreak =
        isTieBreak(state.currentGame.scoreA, state.currentGame.scoreB) &&
            !state.isComplete;

    return Row(
      mainAxisAlignment: MainAxisAlignment.spaceBetween,
      children: [
        Flexible(
          child: Text(
            'Best of ${state.setup.bestOf.games} · '
            'Game ${state.currentGame.gameNo}${tieBreak ? ' · win by two' : ''}',
            style: AppText.small.copyWith(color: colors.textSecondary),
          ),
        ),
        const SizedBox(width: Spacing.two),
        Semantics(
          label: 'Elapsed time $elapsed',
          child: Text(
            elapsed,
            style: AppText.smallBold.copyWith(color: colors.text),
          ),
        ),
        if (state.completedGames.isNotEmpty) ...[
          const SizedBox(width: Spacing.two),
          Flexible(
            child: Text(
              formatGameSummary(state),
              textAlign: TextAlign.end,
              style: AppText.small.copyWith(color: colors.textSecondary),
            ),
          ),
        ],
      ],
    );
  }
}

/// The phase chip — WARM-UP / IN GAME / INTERVAL / GAME BALL / MATCH BALL /
/// COMPLETE — with the game clock beside it while a game is running.
class _PhaseRow extends StatelessWidget {
  const _PhaseRow({required this.state, required this.now});

  final MatchState state;
  final DateTime now;

  @override
  Widget build(BuildContext context) {
    final colors = context.colors;
    final phase = phaseOf(state);

    var label = switch (phase) {
      MatchPhase.warmUp => 'WARM-UP',
      MatchPhase.inGame => 'IN GAME',
      MatchPhase.interval => 'INTERVAL',
      MatchPhase.gameBall => 'GAME BALL',
      MatchPhase.matchBall => 'MATCH BALL',
      MatchPhase.complete => 'MATCH COMPLETE',
    };
    if (phase == MatchPhase.interval) {
      final restedSince = state.completedGames.last.endedAt;
      final remaining = restedSince == null
          ? null
          : Duration(seconds: intervalSeconds) - now.difference(restedSince);
      label = remaining == null || remaining.isNegative
          ? 'INTERVAL · RESUME'
          : 'INTERVAL · ${formatClock(remaining)}';
    }

    final color = switch (phase) {
      MatchPhase.warmUp => colors.textSecondary,
      MatchPhase.inGame => colors.primary,
      MatchPhase.interval => const Color(0xFF1D4ED8),
      MatchPhase.gameBall => const Color(0xFFB7791F),
      MatchPhase.matchBall => const Color(0xFFB91C1C),
      MatchPhase.complete => colors.primary,
    };

    final gameStart = state.currentGame.startedAt;
    final showGameClock = !state.isComplete &&
        phase != MatchPhase.interval &&
        gameStart != null;

    return Row(
      mainAxisAlignment: MainAxisAlignment.center,
      children: [
        StatusPill(label: label, color: color, compact: true),
        if (showGameClock) ...[
          const SizedBox(width: Spacing.two),
          Text(
            'Game ${formatClock(now.difference(gameStart))}',
            style: AppText.caption.copyWith(color: colors.textSecondary),
          ),
        ],
      ],
    );
  }
}

class _LiveScoring extends StatelessWidget {
  const _LiveScoring({
    required this.state,
    required this.panelHeight,
    required this.boxOverride,
    required this.onBoxChanged,
    required this.onRally,
  });

  final MatchState state;
  final double panelHeight;
  final ServiceBox? boxOverride;
  final ValueChanged<ServiceBox> onBoxChanged;
  final ValueChanged<Side> onRally;

  @override
  Widget build(BuildContext context) {
    final colors = context.colors;
    final servedFrom = state.boxChoiceOpen
        ? (boxOverride ?? state.serviceBox)
        : state.serviceBox;

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Text(
          _serveInstruction(state),
          textAlign: TextAlign.center,
          style: AppText.smallBold.copyWith(color: colors.text),
        ),
        const SizedBox(height: Spacing.three),
        SizedBox(
          height: panelHeight,
          child: Row(
            children: [
              Expanded(
                child: ScorePanel(
                  name: state.setup.playerA.fullName,
                  score: state.currentGame.scoreA,
                  gamesWon: state.gamesWonA,
                  color: colors.playerA,
                  isServing: state.server == Side.a,
                  serviceBox: servedFrom,
                  ballState: _ballStateFor(state, Side.a),
                  onPressed: () => onRally(Side.a),
                ),
              ),
              const SizedBox(width: Spacing.three),
              Expanded(
                child: ScorePanel(
                  name: state.setup.playerB.fullName,
                  score: state.currentGame.scoreB,
                  gamesWon: state.gamesWonB,
                  color: colors.playerB,
                  isServing: state.server == Side.b,
                  serviceBox: servedFrom,
                  ballState: _ballStateFor(state, Side.b),
                  onPressed: () => onRally(Side.b),
                ),
              ),
            ],
          ),
        ),
        const SizedBox(height: Spacing.three),
        Text(
          state.boxChoiceOpen
              ? 'Service box — the incoming server chooses'
              : 'Service box — alternates while the server keeps the serve',
          style: AppText.small.copyWith(color: colors.textSecondary),
        ),
        const SizedBox(height: Spacing.two),
        SegmentedControl<ServiceBox>(
          value: servedFrom,
          onChanged: onBoxChanged,
          disabled: !state.boxChoiceOpen,
          options: const [
            SegmentedOption(value: ServiceBox.left, label: 'Left'),
            SegmentedOption(value: ServiceBox.right, label: 'Right'),
          ],
        ),
        const SizedBox(height: Spacing.three),
        _MatchLog(state: state),
      ],
    );
  }
}

/// The last few log entries, newest first, with decision and conduct badges.
class _MatchLog extends StatelessWidget {
  const _MatchLog({required this.state});

  final MatchState state;

  @override
  Widget build(BuildContext context) {
    final colors = context.colors;
    final recent = state.rallies.reversed.take(5).toList();

    return Container(
      padding: const EdgeInsets.all(Spacing.two),
      decoration: BoxDecoration(
        border: Border.all(color: colors.border, width: hairline),
        borderRadius: BorderRadius.circular(Radii.medium),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        mainAxisSize: MainAxisSize.min,
        children: [
          Text(
            'Match log',
            style: AppText.smallBold.copyWith(color: colors.text),
          ),
          const SizedBox(height: Spacing.half),
          if (recent.isEmpty)
            Text(
              'Waiting for the first rally.',
              style: AppText.caption.copyWith(color: colors.textSecondary),
            )
          else
            for (final record in recent)
              Padding(
                padding: const EdgeInsets.only(top: Spacing.one),
                child: _MatchLogRow(record: record, setup: state.setup),
              ),
        ],
      ),
    );
  }
}

class _MatchLogRow extends StatelessWidget {
  const _MatchLogRow({required this.record, required this.setup});

  final RallyRecord record;
  final MatchSetup setup;

  @override
  Widget build(BuildContext context) {
    final colors = context.colors;
    final score = '${record.scoreA}–${record.scoreB}';
    final appeal = record.appeal;
    final conduct = record.conduct;

    if (appeal != null) {
      return Row(
        children: [
          DecisionBadge(decision: appeal.decision, compact: true),
          const SizedBox(width: Spacing.two),
          Expanded(
            child: Text(
              '${playerFor(setup, appeal.by).fullName} appealed · $score',
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: AppText.caption.copyWith(color: colors.textSecondary),
            ),
          ),
        ],
      );
    }

    if (conduct != null) {
      return Row(
        children: [
          ConductBadge(penalty: conduct.penalty, compact: true),
          const SizedBox(width: Spacing.two),
          Expanded(
            child: Text(
              '${playerFor(setup, conduct.against).fullName} · $score',
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: AppText.caption.copyWith(color: colors.textSecondary),
            ),
          ),
        ],
      );
    }

    return Text(
      'G${record.gameNo}.${record.rallyNo} · '
      '${playerFor(setup, record.winner!).fullName} · $score',
      style: AppText.caption.copyWith(color: colors.textSecondary),
    );
  }
}

/// Bottom action bar: appeal and conduct on top where thumbs land, with the
/// undo/redo/navigation row beneath.
class _ActionBar extends StatelessWidget {
  const _ActionBar({
    required this.store,
    required this.isComplete,
    required this.onAppeal,
    required this.onConduct,
    required this.onUndo,
    required this.onRedo,
  });

  final MatchStore store;
  final bool isComplete;
  final VoidCallback onAppeal;
  final VoidCallback onConduct;
  final VoidCallback onUndo;
  final VoidCallback onRedo;

  @override
  Widget build(BuildContext context) {
    return Column(
      mainAxisSize: MainAxisSize.min,
      children: [
        if (!isComplete) ...[
          Row(
            children: [
              Expanded(
                flex: 3,
                child: AppButton(
                  title: 'Appeal · Let',
                  semanticLabel: 'Record a let appeal',
                  onPressed: onAppeal,
                ),
              ),
              const SizedBox(width: Spacing.two),
              Expanded(
                flex: 2,
                child: AppButton(
                  title: 'Conduct',
                  semanticLabel: 'Record a conduct penalty',
                  variant: AppButtonVariant.secondary,
                  onPressed: onConduct,
                ),
              ),
            ],
          ),
          const SizedBox(height: Spacing.two),
        ],
        Row(
          children: [
            Expanded(
              child: AppButton(
                title: 'Undo',
                semanticLabel: 'Undo last rally',
                variant: AppButtonVariant.secondary,
                onPressed: store.canUndo ? onUndo : null,
              ),
            ),
            const SizedBox(width: Spacing.two),
            Expanded(
              child: AppButton(
                title: 'Redo',
                semanticLabel: 'Redo the rally that was undone',
                variant: AppButtonVariant.secondary,
                onPressed: store.canRedo ? onRedo : null,
              ),
            ),
            const SizedBox(width: Spacing.two),
            Expanded(
              child: AppButton(
                title: isComplete ? 'New match' : 'Setup',
                variant: isComplete
                    ? AppButtonVariant.primary
                    : AppButtonVariant.secondary,
                onPressed: () => context.go('/'),
              ),
            ),
          ],
        ),
      ],
    );
  }
}

class _MatchResult extends StatelessWidget {
  const _MatchResult({required this.state});

  final MatchState state;

  @override
  Widget build(BuildContext context) {
    final colors = context.colors;
    final winner =
        state.winner == null ? null : playerFor(state.setup, state.winner!);

    final points = state.rallies.where((rally) => rally.isPoint).toList();
    final pointsA = points.where((rally) => rally.winner == Side.a).length;
    final pointsB = points.length - pointsA;
    final servesA =
        points.where((rally) => rally.server == Side.a).length;
    final servesB = points.length - servesA;
    final serviceWinsA = points
        .where((rally) => rally.server == Side.a && rally.winner == Side.a)
        .length;
    final serviceWinsB = points
        .where((rally) => rally.server == Side.b && rally.winner == Side.b)
        .length;
    final servicePctA = servesA == 0 ? 0 : (serviceWinsA / servesA * 100).round();
    final servicePctB = servesB == 0 ? 0 : (serviceWinsB / servesB * 100).round();

    final appeals = state.rallies.where((rally) => rally.appeal != null);
    final appealsA = appeals.where((rally) => rally.appeal!.by == Side.a).length;
    final appealsB = appeals.length - appealsA;
    final conductCount =
        state.rallies.where((rally) => rally.conduct != null).length;

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        SurfaceCard(
          borderColor: colors.primary,
          borderRadius: Spacing.three,
          child: Column(
            children: [
              Text(
                'Match complete',
                style: AppText.small.copyWith(color: colors.textSecondary),
              ),
              const SizedBox(height: Spacing.one),
              Semantics(
                liveRegion: true,
                child: Text(
                  winner?.fullName ?? '',
                  textAlign: TextAlign.center,
                  style: AppText.subtitle.copyWith(
                    color: state.winner == Side.b
                        ? colors.playerB
                        : colors.playerA,
                  ),
                ),
              ),
              const SizedBox(height: Spacing.one),
              Text(
                '${state.gamesWonA}-${state.gamesWonB} '
                '(${formatGameSummary(state)})',
                style: AppText.body.copyWith(color: colors.text),
              ),
            ],
          ),
        ),
        const SizedBox(height: Spacing.three),
        Text('Games', style: AppText.smallBold.copyWith(color: colors.text)),
        for (final game in state.completedGames)
          Container(
            padding: const EdgeInsets.symmetric(vertical: Spacing.two),
            decoration: BoxDecoration(
              border: Border(
                bottom: BorderSide(color: colors.border, width: hairline),
              ),
            ),
            child: Row(
              mainAxisAlignment: MainAxisAlignment.spaceBetween,
              children: [
                Text(
                  'Game ${game.gameNo}',
                  style: AppText.small.copyWith(color: colors.text),
                ),
                Text(
                  '${game.scoreA}-${game.scoreB}',
                  style: AppText.smallBold.copyWith(color: colors.text),
                ),
                Text(
                  playerFor(state.setup, game.winner!).fullName,
                  style: AppText.small.copyWith(color: colors.textSecondary),
                ),
              ],
            ),
          ),
        const SizedBox(height: Spacing.three),
        // IntrinsicHeight gives the tiles a shared height without demanding
        // an unbounded one from the surrounding list.
        IntrinsicHeight(
          child: Row(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Expanded(
                child: MetricTile(
                  label: 'Points won',
                  value: '$pointsA–$pointsB',
                ),
              ),
              const SizedBox(width: Spacing.two),
              Expanded(
                child: MetricTile(
                  label: 'Service win %',
                  value: '$servicePctA%–$servicePctB%',
                ),
              ),
            ],
          ),
        ),
        const SizedBox(height: Spacing.two),
        IntrinsicHeight(
          child: Row(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Expanded(
                child: MetricTile(
                  label: 'Appeals',
                  value: '$appealsA–$appealsB',
                ),
              ),
              const SizedBox(width: Spacing.two),
              Expanded(
                child: MetricTile(
                  label: 'Conduct penalties',
                  value: '$conductCount',
                ),
              ),
            ],
          ),
        ),
        const SizedBox(height: Spacing.three),
        Text(
          '${points.length} rallies recorded, including server and service '
          'box for each. This is the record the PDF scorecard will be built '
          'from.',
          style: AppText.small.copyWith(color: colors.textSecondary),
        ),
      ],
    );
  }
}
