import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

import '../domain/match.dart';
import '../domain/types.dart';
import '../state/match_store.dart';
import '../theme/app_theme.dart';
import '../widgets/layout.dart';

class StatisticsScreen extends StatelessWidget {
  const StatisticsScreen({super.key});

  @override
  Widget build(BuildContext context) {
    final colors = context.colors;
    final store = context.watch<MatchStore>();

    final states = [for (final match in store.history) projectMatch(match)];
    final completedGames = [
      for (final state in states) ...state.completedGames,
    ];

    final durations = <int>[
      for (final state in states)
        if (state.startedAt != null && state.endedAt != null)
          state.endedAt!.difference(state.startedAt!).inMilliseconds,
    ].where((ms) => ms > 0).toList();

    final avgMinutes = durations.isEmpty
        ? 0
        : (durations.reduce((a, b) => a + b) / durations.length / 60000).round();

    // Appeals and conduct penalties share the log with rallies, so a rally
    // count has to ask for the entries that actually scored a point.
    int ralliesIn(MatchState state) =>
        state.rallies.where((rally) => rally.isPoint).length;

    final totalRallies =
        states.fold<int>(0, (sum, state) => sum + ralliesIn(state));
    final maxRallies = states.isEmpty
        ? 1
        : math.max(1, states.map(ralliesIn).reduce((a, b) => a > b ? a : b));

    final appeals = [
      for (final state in states)
        for (final rally in state.rallies)
          if (rally.appeal != null) rally.appeal!,
    ];
    final conductCount = states.fold<int>(
      0,
      (sum, state) =>
          sum + state.rallies.where((rally) => rally.conduct != null).length,
    );

    return Scaffold(
      appBar: AppBar(title: const Text('Statistics')),
      body: SafeArea(
        child: ContentWidth(
          child: ListView(
            padding: const EdgeInsets.all(Spacing.three),
            children: [
              Text(
                'Match intelligence',
                style: AppText.subtitle.copyWith(color: colors.text),
              ),
              const SizedBox(height: Spacing.one),
              Text(
                'Performance trends from verified scorecards.',
                style: AppText.body.copyWith(color: colors.textSecondary),
              ),
              const SizedBox(height: Spacing.four),

              ResponsiveGrid(
                minTileWidth: 140,
                children: [
                  MetricTile(label: 'Matches', value: '${states.length}'),
                  MetricTile(
                    label: 'Games played',
                    value: '${completedGames.length}',
                  ),
                  MetricTile(
                    label: 'Average duration',
                    value: '${avgMinutes}m',
                  ),
                  MetricTile(label: 'Total rallies', value: '$totalRallies'),
                ],
              ),
              const SizedBox(height: Spacing.four),

              if (appeals.isNotEmpty || conductCount > 0) ...[
                Text(
                  'Decisions',
                  style: AppText.smallBold.copyWith(color: colors.text),
                ),
                const SizedBox(height: Spacing.two),
                ResponsiveGrid(
                  minTileWidth: 140,
                  children: [
                    for (final decision in RefereeDecision.values)
                      MetricTile(
                        label: decision.label,
                        value: '${appeals.where(
                              (appeal) => appeal.decision == decision,
                            ).length}',
                      ),
                    MetricTile(
                      label: 'Conduct penalties',
                      value: '$conductCount',
                    ),
                  ],
                ),
                const SizedBox(height: Spacing.four),
              ],

              SurfaceCard(
                elevated: true,
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      'Rallies per match',
                      style: AppText.smallBold.copyWith(color: colors.text),
                    ),
                    const SizedBox(height: Spacing.three),
                    if (states.isEmpty)
                      Text(
                        'Complete matches to reveal performance trends.',
                        style: AppText.small
                            .copyWith(color: colors.textSecondary),
                      )
                    else
                      for (final (index, state)
                          in states.take(10).toList().reversed.indexed)
                        _BarRow(
                          label: 'M${index + 1}',
                          value: state.rallies.length,
                          fraction: state.rallies.length / maxRallies,
                        ),
                  ],
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

class _BarRow extends StatelessWidget {
  const _BarRow({
    required this.label,
    required this.value,
    required this.fraction,
  });

  final String label;
  final int value;

  /// Share of the busiest match, so bars are comparable across the list.
  final double fraction;

  @override
  Widget build(BuildContext context) {
    final colors = context.colors;

    return Padding(
      padding: const EdgeInsets.only(bottom: Spacing.three),
      child: Row(
        children: [
          SizedBox(
            width: 28,
            child: Text(
              label,
              style: AppText.caption.copyWith(color: colors.textSecondary),
            ),
          ),
          const SizedBox(width: Spacing.two),
          Expanded(
            child: ClipRRect(
              borderRadius: BorderRadius.circular(6),
              child: Container(
                height: 12,
                color: colors.backgroundSelected,
                child: FractionallySizedBox(
                  alignment: Alignment.centerLeft,
                  // A floor keeps a one-rally match visible on the chart.
                  widthFactor: math.max(0.05, fraction).clamp(0.0, 1.0),
                  child: Container(color: colors.accent),
                ),
              ),
            ),
          ),
          const SizedBox(width: Spacing.two),
          Text('$value', style: AppText.caption.copyWith(color: colors.text)),
        ],
      ),
    );
  }
}
