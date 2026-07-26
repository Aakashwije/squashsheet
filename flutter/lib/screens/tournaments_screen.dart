import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

import '../domain/match.dart';
import '../state/match_store.dart';
import '../theme/app_theme.dart';
import '../widgets/layout.dart';

class _Tournament {
  _Tournament(this.name);

  final String name;
  int matches = 0;
  int games = 0;
  int rallies = 0;

  /// Match wins per player, used to name the event's leader.
  final Map<String, int> wins = {};

  MapEntry<String, int>? get leader {
    if (wins.isEmpty) return null;
    final entries = wins.entries.toList()
      ..sort((a, b) => b.value.compareTo(a.value));
    return entries.first;
  }
}

class TournamentsScreen extends StatelessWidget {
  const TournamentsScreen({super.key});

  @override
  Widget build(BuildContext context) {
    final colors = context.colors;
    final store = context.watch<MatchStore>();

    final groups = <String, _Tournament>{};
    for (final match in store.history) {
      final state = projectMatch(match);
      final event = state.setup.event?.trim();
      final name = event == null || event.isEmpty ? 'Club matches' : event;

      final group = groups.putIfAbsent(name, () => _Tournament(name));
      group.matches += 1;
      group.games += state.completedGames.length;
      group.rallies += state.rallies.length;

      if (state.winner != null) {
        final winner = playerFor(state.setup, state.winner!).fullName;
        group.wins[winner] = (group.wins[winner] ?? 0) + 1;
      }
    }

    final tournaments = groups.values.toList()
      ..sort((a, b) => b.matches.compareTo(a.matches));

    return Scaffold(
      appBar: AppBar(title: const Text('Tournaments')),
      body: SafeArea(
        child: ContentWidth(
          child: ListView(
            padding: const EdgeInsets.all(Spacing.three),
            children: [
              Text(
                'Tournament records',
                style: AppText.subtitle.copyWith(color: colors.text),
              ),
              const SizedBox(height: Spacing.one),
              Text(
                'Event summaries generated from completed scorecards.',
                style: AppText.body.copyWith(color: colors.textSecondary),
              ),
              const SizedBox(height: Spacing.three),

              if (tournaments.isEmpty)
                SurfaceCard(
                  padding: const EdgeInsets.all(Spacing.four),
                  child: Column(
                    children: [
                      Text(
                        'No tournament records yet',
                        style: AppText.smallBold.copyWith(color: colors.text),
                      ),
                      const SizedBox(height: Spacing.one),
                      Text(
                        'Add an event name when starting a match.',
                        textAlign: TextAlign.center,
                        style: AppText.small
                            .copyWith(color: colors.textSecondary),
                      ),
                    ],
                  ),
                )
              else
                for (final tournament in tournaments)
                  Padding(
                    padding: const EdgeInsets.only(bottom: Spacing.two),
                    child: _TournamentCard(tournament: tournament),
                  ),
            ],
          ),
        ),
      ),
    );
  }
}

class _TournamentCard extends StatelessWidget {
  const _TournamentCard({required this.tournament});

  final _Tournament tournament;

  @override
  Widget build(BuildContext context) {
    final colors = context.colors;
    final leader = tournament.leader;

    return SurfaceCard(
      elevated: true,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Text(
                      tournament.name,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: AppText.smallBold.copyWith(color: colors.text),
                    ),
                    const SizedBox(height: Spacing.half),
                    Text(
                      '${tournament.matches} matches · '
                      '${tournament.games} games · '
                      '${tournament.rallies} rallies',
                      style: AppText.caption
                          .copyWith(color: colors.textSecondary),
                    ),
                  ],
                ),
              ),
              const SizedBox(width: Spacing.two),
              Container(
                padding: const EdgeInsets.symmetric(
                  horizontal: Spacing.two,
                  vertical: Spacing.one,
                ),
                decoration: BoxDecoration(
                  color: colors.backgroundSelected,
                  borderRadius: BorderRadius.circular(Radii.pill),
                ),
                child: Text(
                  'OFFICIAL',
                  style: AppText.caption.copyWith(color: colors.accent),
                ),
              ),
            ],
          ),
          const SizedBox(height: Spacing.three),
          Container(
            padding: const EdgeInsets.only(top: Spacing.two),
            decoration: BoxDecoration(
              border: Border(
                top: BorderSide(color: colors.border, width: hairline),
              ),
            ),
            child: Row(
              mainAxisAlignment: MainAxisAlignment.spaceBetween,
              children: [
                Text(
                  'Match leader',
                  style: AppText.caption
                      .copyWith(color: colors.textSecondary),
                ),
                Flexible(
                  child: Text(
                    leader?.key ?? '—',
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: AppText.smallBold.copyWith(color: colors.text),
                  ),
                ),
                Text(
                  '${leader?.value ?? 0} wins',
                  style: AppText.caption.copyWith(color: colors.accent),
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }
}
