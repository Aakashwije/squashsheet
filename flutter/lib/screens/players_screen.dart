import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

import '../domain/match.dart';
import '../domain/types.dart';
import '../state/match_store.dart';
import '../theme/app_theme.dart';
import '../widgets/layout.dart';

class _PlayerRow {
  _PlayerRow({required this.name, this.club, this.country});

  final String name;
  final String? club;
  final String? country;
  int matches = 0;
  int wins = 0;
  int gamesWon = 0;

  int get winRate => matches == 0 ? 0 : (wins / matches * 100).round();

  /// `AW` — up to two initials for the avatar.
  String get initials {
    final letters = name
        .split(' ')
        .where((part) => part.isNotEmpty)
        .map((part) => part[0])
        .join()
        .toUpperCase();
    return letters.length <= 2 ? letters : letters.substring(0, 2);
  }
}

class PlayersScreen extends StatelessWidget {
  const PlayersScreen({super.key});

  @override
  Widget build(BuildContext context) {
    final colors = context.colors;
    final store = context.watch<MatchStore>();

    final rows = <String, _PlayerRow>{};
    for (final match in store.history) {
      final state = projectMatch(match);
      for (final side in Side.values) {
        final player = state.setup.player(side);
        final row = rows.putIfAbsent(
          player.fullName,
          () => _PlayerRow(
            name: player.fullName,
            club: player.club,
            country: player.country,
          ),
        );
        row.matches += 1;
        if (state.winner == side) row.wins += 1;
        row.gamesWon += side == Side.a ? state.gamesWonA : state.gamesWonB;
      }
    }

    final players = rows.values.toList()
      ..sort((a, b) {
        final byWins = b.wins.compareTo(a.wins);
        return byWins != 0 ? byWins : a.name.compareTo(b.name);
      });

    return Scaffold(
      appBar: AppBar(title: const Text('Players')),
      body: SafeArea(
        child: ContentWidth(
          child: ListView(
            padding: const EdgeInsets.all(Spacing.three),
            children: [
              Text(
                'Player directory',
                style: AppText.subtitle.copyWith(color: colors.text),
              ),
              const SizedBox(height: Spacing.one),
              Text(
                'Profiles derived from official match records.',
                style: AppText.body.copyWith(color: colors.textSecondary),
              ),
              const SizedBox(height: Spacing.three),

              if (players.isEmpty)
                SurfaceCard(
                  padding: const EdgeInsets.all(Spacing.four),
                  child: Column(
                    children: [
                      Text(
                        'No player records yet',
                        style: AppText.smallBold.copyWith(color: colors.text),
                      ),
                      const SizedBox(height: Spacing.one),
                      Text(
                        'Complete a match to create player profiles.',
                        textAlign: TextAlign.center,
                        style: AppText.small
                            .copyWith(color: colors.textSecondary),
                      ),
                    ],
                  ),
                )
              else
                for (final player in players)
                  Padding(
                    padding: const EdgeInsets.only(bottom: Spacing.two),
                    child: _PlayerCard(player: player),
                  ),
            ],
          ),
        ),
      ),
    );
  }
}

class _PlayerCard extends StatelessWidget {
  const _PlayerCard({required this.player});

  final _PlayerRow player;

  @override
  Widget build(BuildContext context) {
    final colors = context.colors;
    final detail = [player.country, player.club]
        .where((part) => part != null && part.trim().isNotEmpty)
        .join(' · ');

    return SurfaceCard(
      elevated: true,
      child: Row(
        children: [
          Container(
            width: 48,
            height: 48,
            alignment: Alignment.center,
            decoration: BoxDecoration(
              color: colors.backgroundSelected,
              shape: BoxShape.circle,
            ),
            child: Text(
              player.initials,
              style: AppText.smallBold.copyWith(color: colors.accent),
            ),
          ),
          const SizedBox(width: Spacing.three),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              mainAxisSize: MainAxisSize.min,
              children: [
                Text(
                  player.name,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: AppText.smallBold.copyWith(color: colors.text),
                ),
                const SizedBox(height: Spacing.half),
                Text(
                  detail.isEmpty ? 'Independent player' : detail,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: AppText.caption
                      .copyWith(color: colors.textSecondary),
                ),
              ],
            ),
          ),
          const SizedBox(width: Spacing.two),
          _Stat(value: '${player.matches}', label: 'Matches'),
          const SizedBox(width: Spacing.two),
          _Stat(value: '${player.wins}', label: 'Wins'),
          const SizedBox(width: Spacing.two),
          _Stat(
            value: '${player.winRate}%',
            label: 'Win rate',
            valueColor: colors.accent,
          ),
        ],
      ),
    );
  }
}

class _Stat extends StatelessWidget {
  const _Stat({required this.value, required this.label, this.valueColor});

  final String value;
  final String label;
  final Color? valueColor;

  @override
  Widget build(BuildContext context) {
    final colors = context.colors;

    return SizedBox(
      width: 54,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.end,
        mainAxisSize: MainAxisSize.min,
        children: [
          Text(
            value,
            style:
                AppText.smallBold.copyWith(color: valueColor ?? colors.text),
          ),
          Text(
            label,
            style: AppText.caption.copyWith(color: colors.textSecondary),
          ),
        ],
      ),
    );
  }
}
