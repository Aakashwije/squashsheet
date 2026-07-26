import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:go_router/go_router.dart';
import 'package:provider/provider.dart';

import '../domain/match.dart';
import '../domain/rules.dart';
import '../domain/types.dart';
import '../state/match_store.dart';
import '../theme/app_theme.dart';
import '../util/format.dart';
import '../widgets/app_button.dart';
import '../widgets/layout.dart';
import '../widgets/score_panel.dart';
import '../widgets/segmented_control.dart';

BallState? _ballStateFor(MatchState state, Side side) {
  if (isMatchBall(state, side)) return BallState.match;
  if (isGameBall(state.currentGame.scoreA, state.currentGame.scoreB, side)) {
    return BallState.game;
  }
  return null;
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
      appBar: AppBar(title: const Text('Live scoring')),
      body: SafeArea(
        child: ContentWidth(
          child: LayoutBuilder(
            builder: (context, constraints) {
              // The panels take most of the screen when there is room, and
              // fall back to a usable minimum on short windows — the rest of
              // the controls scroll rather than overflowing.
              final panelHeight = math.max(200.0, constraints.maxHeight * 0.45);

              return Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  Expanded(
                    child: SingleChildScrollView(
                      padding: const EdgeInsets.fromLTRB(
                        Spacing.three,
                        Spacing.three,
                        Spacing.three,
                        0,
                      ),
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.stretch,
                        children: [
                          _StatusBar(state: state, now: _now),
                          const SizedBox(height: Spacing.three),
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
                              onIncident: (type) =>
                                  _officialDecision(state, type),
                            ),
                        ],
                      ),
                    ),
                  ),
                  // Undo and redo stay reachable no matter how far the log
                  // above has been scrolled.
                  Padding(
                    padding: const EdgeInsets.all(Spacing.three),
                    child: _Footer(
                      store: store,
                      isComplete: state.isComplete,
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
    );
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

  Future<void> _officialDecision(
    MatchState state,
    MatchIncidentType type,
  ) async {
    final store = context.read<MatchStore>();

    final side = await showDialog<Side>(
      context: context,
      builder: (context) => AlertDialog(
        title: const Text('Record official decision'),
        content: Text(type.label),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context, Side.a),
            child: Text(state.setup.playerA.fullName),
          ),
          TextButton(
            onPressed: () => Navigator.pop(context, Side.b),
            child: Text(state.setup.playerB.fullName),
          ),
          TextButton(
            onPressed: () => Navigator.pop(context),
            child: const Text('Cancel'),
          ),
        ],
      ),
    );

    if (side != null) store.recordIncident(type, side: side);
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

class _LiveScoring extends StatelessWidget {
  const _LiveScoring({
    required this.state,
    required this.panelHeight,
    required this.boxOverride,
    required this.onBoxChanged,
    required this.onRally,
    required this.onIncident,
  });

  final MatchState state;
  final double panelHeight;
  final ServiceBox? boxOverride;
  final ValueChanged<ServiceBox> onBoxChanged;
  final ValueChanged<Side> onRally;
  final ValueChanged<MatchIncidentType> onIncident;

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
                  color: colors.primary,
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
                  color: colors.accent,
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
        _RecentRallies(state: state),
        const SizedBox(height: Spacing.three),
        SingleChildScrollView(
          scrollDirection: Axis.horizontal,
          child: Row(
            children: [
              for (final (index, entry) in const [
                (MatchIncidentType.timeout, 'Timeout'),
                (MatchIncidentType.let, 'Let'),
                (MatchIncidentType.noLet, 'No let'),
                (MatchIncidentType.stroke, 'Stroke'),
                (MatchIncidentType.conductWarning, 'Warning'),
                (MatchIncidentType.yellowCard, 'Yellow'),
                (MatchIncidentType.redCard, 'Red'),
              ].indexed) ...[
                if (index > 0) const SizedBox(width: Spacing.two),
                AppButton(
                  title: entry.$2,
                  compact: true,
                  variant: entry.$1 == MatchIncidentType.redCard
                      ? AppButtonVariant.danger
                      : AppButtonVariant.secondary,
                  onPressed: () => onIncident(entry.$1),
                ),
              ],
            ],
          ),
        ),
      ],
    );
  }
}

class _RecentRallies extends StatelessWidget {
  const _RecentRallies({required this.state});

  final MatchState state;

  @override
  Widget build(BuildContext context) {
    final colors = context.colors;
    final recent = state.rallies.reversed.take(4).toList();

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
            'Recent rallies',
            style: AppText.smallBold.copyWith(color: colors.text),
          ),
          const SizedBox(height: Spacing.half),
          if (recent.isEmpty)
            Text(
              'Waiting for the first rally.',
              style: AppText.caption.copyWith(color: colors.textSecondary),
            )
          else
            for (final rally in recent)
              Padding(
                padding: const EdgeInsets.only(top: Spacing.half),
                child: Text(
                  'G${rally.gameNo}.${rally.rallyNo} · '
                  '${playerFor(state.setup, rally.winner).fullName} · '
                  '${rally.scoreA}–${rally.scoreB}',
                  style: AppText.caption.copyWith(color: colors.textSecondary),
                ),
              ),
        ],
      ),
    );
  }
}

class _Footer extends StatelessWidget {
  const _Footer({
    required this.store,
    required this.isComplete,
    required this.onUndo,
    required this.onRedo,
  });

  final MatchStore store;
  final bool isComplete;
  final VoidCallback onUndo;
  final VoidCallback onRedo;

  @override
  Widget build(BuildContext context) {
    return Row(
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

    final pointsA =
        state.rallies.where((rally) => rally.winner == Side.a).length;
    final pointsB = state.rallies.length - pointsA;
    final servesA =
        state.rallies.where((rally) => rally.server == Side.a).length;
    final servesB =
        state.rallies.where((rally) => rally.server == Side.b).length;
    final serviceWinsA = state.rallies
        .where((rally) => rally.server == Side.a && rally.winner == Side.a)
        .length;
    final serviceWinsB = state.rallies
        .where((rally) => rally.server == Side.b && rally.winner == Side.b)
        .length;
    final servicePctA = servesA == 0 ? 0 : (serviceWinsA / servesA * 100).round();
    final servicePctB = servesB == 0 ? 0 : (serviceWinsB / servesB * 100).round();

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
                  style: AppText.subtitle.copyWith(color: colors.accent),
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
        // IntrinsicHeight gives the two tiles a shared height without
        // demanding an unbounded one from the surrounding list.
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
        const SizedBox(height: Spacing.three),
        Text(
          '${state.rallies.length} rallies recorded, including server and '
          'service box for each. This is the record the PDF scorecard will be '
          'built from.',
          style: AppText.small.copyWith(color: colors.textSecondary),
        ),
      ],
    );
  }
}
