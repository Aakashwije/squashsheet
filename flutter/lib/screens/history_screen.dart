import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:go_router/go_router.dart';
import 'package:provider/provider.dart';

import '../domain/match.dart';
import '../state/match_store.dart';
import '../theme/app_theme.dart';
import '../util/format.dart';
import '../widgets/app_button.dart';
import '../widgets/layout.dart';

class HistoryScreen extends StatelessWidget {
  const HistoryScreen({super.key});

  Future<void> _confirmClear(BuildContext context, int count) async {
    final store = context.read<MatchStore>();

    final clear = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        title: const Text('Clear match history?'),
        content: Text(
          'This permanently deletes $count stored '
          '${count == 1 ? 'match' : 'matches'}, and the player profiles built '
          'from them.',
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context, false),
            child: const Text('Cancel'),
          ),
          TextButton(
            onPressed: () => Navigator.pop(context, true),
            child: Text(
              'Clear',
              style: TextStyle(color: context.colors.danger),
            ),
          ),
        ],
      ),
    );

    if (clear == true) await store.clearHistory();
  }

  @override
  Widget build(BuildContext context) {
    final colors = context.colors;
    final store = context.watch<MatchStore>();
    final rows = [for (final match in store.history) summariseMatch(match)];

    if (store.isHydrated && rows.isEmpty) {
      return Scaffold(
        appBar: AppBar(title: const Text('Match history')),
        body: Center(
          child: Padding(
            padding: const EdgeInsets.all(Spacing.four),
            child: Column(
              mainAxisAlignment: MainAxisAlignment.center,
              children: [
                Text(
                  'No completed matches yet',
                  style: AppText.smallBold.copyWith(color: colors.text),
                ),
                const SizedBox(height: Spacing.two),
                Text(
                  'Matches are saved here automatically when the final rally '
                  'is scored.',
                  textAlign: TextAlign.center,
                  style: AppText.small.copyWith(color: colors.textSecondary),
                ),
              ],
            ),
          ),
        ),
      );
    }

    return Scaffold(
      appBar: AppBar(title: const Text('Match history')),
      body: SafeArea(
        child: ContentWidth(
          child: ListView.separated(
            padding: const EdgeInsets.all(Spacing.three),
            itemCount: rows.length + 1,
            separatorBuilder: (_, _) => const SizedBox(height: Spacing.two),
            itemBuilder: (context, index) {
              if (index == rows.length) {
                return Padding(
                  padding: const EdgeInsets.only(top: Spacing.three),
                  child: AppButton(
                    title: 'Clear history',
                    variant: AppButtonVariant.secondary,
                    onPressed: () => _confirmClear(context, rows.length),
                  ),
                );
              }

              final row = rows[index];
              return SurfaceCard(
                borderRadius: Spacing.three,
                onTap: () => context.push('/history/${row.matchId}'),
                child: Semantics(
                  button: true,
                  label: 'Scorecard for ${row.playerAName} versus '
                      '${row.playerBName}',
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Row(
                        mainAxisAlignment: MainAxisAlignment.spaceBetween,
                        children: [
                          Flexible(
                            child: Text(
                              formatDateTime(row.playedAt),
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: AppText.small
                                  .copyWith(color: colors.textSecondary),
                            ),
                          ),
                          const SizedBox(width: Spacing.two),
                          Text(
                            'Best of ${row.bestOf.games}',
                            style: AppText.small
                                .copyWith(color: colors.textSecondary),
                          ),
                        ],
                      ),
                      const SizedBox(height: Spacing.one),
                      Text(
                        '${row.playerAName} v ${row.playerBName}',
                        style: AppText.smallBold.copyWith(color: colors.text),
                      ),
                      const SizedBox(height: Spacing.one),
                      Row(
                        mainAxisAlignment: MainAxisAlignment.spaceBetween,
                        children: [
                          Flexible(
                            child: Text(
                              '${row.winnerName} won '
                              '${math.max(row.gamesWonA, row.gamesWonB)}-'
                              '${math.min(row.gamesWonA, row.gamesWonB)}',
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style:
                                  AppText.small.copyWith(color: colors.primary),
                            ),
                          ),
                          const SizedBox(width: Spacing.two),
                          Text(
                            '${row.rallyCount} rallies',
                            style: AppText.small
                                .copyWith(color: colors.textSecondary),
                          ),
                        ],
                      ),
                      const SizedBox(height: Spacing.one),
                      Text(
                        row.gameScores,
                        style: AppText.small
                            .copyWith(color: colors.textSecondary),
                      ),
                    ],
                  ),
                ),
              );
            },
          ),
        ),
      ),
    );
  }
}
