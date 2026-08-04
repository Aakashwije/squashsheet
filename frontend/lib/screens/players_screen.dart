import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

import '../domain/match.dart';
import '../domain/types.dart';
import '../state/match_store.dart';
import '../theme/app_theme.dart';
import '../widgets/app_button.dart';
import '../widgets/layout.dart';

class _PlayerRow {
  _PlayerRow({
    required this.key,
    required this.name,
    this.playerId,
    this.club,
    this.country,
  });

  /// Registry id when the player is registered, otherwise a normalised-name
  /// key so unregistered history still groups sensibly.
  final String key;
  final String name;

  /// Null for a player who exists only inside old match records.
  final String? playerId;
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

  /// Aggregates history through the registry, so every spelling that has been
  /// merged into one player lands in one row.
  List<_PlayerRow> _rows(MatchStore store) {
    final directory = store.directory;
    final rows = <String, _PlayerRow>{};

    for (final match in store.history) {
      final state = projectMatch(match);
      for (final side in Side.values) {
        final ref = state.setup.player(side);
        final resolved = directory.resolve(ref);
        final key = directory.keyFor(ref);

        final row = rows.putIfAbsent(
          key,
          () => _PlayerRow(
            key: key,
            name: resolved?.fullName ?? ref.fullName,
            playerId: resolved?.id,
            club: resolved?.club ?? ref.club,
            country: resolved?.country ?? ref.country,
          ),
        );
        row.matches += 1;
        if (state.winner == side) row.wins += 1;
        row.gamesWon += side == Side.a ? state.gamesWonA : state.gamesWonB;
      }
    }

    // Registered players with no completed match yet still belong in the
    // directory — they were entered, they just have no record.
    for (final player in directory.players) {
      rows.putIfAbsent(
        player.id,
        () => _PlayerRow(
          key: player.id,
          name: player.fullName,
          playerId: player.id,
          club: player.club,
          country: player.country,
        ),
      );
    }

    final list = rows.values.toList()
      ..sort((a, b) {
        final byWins = b.wins.compareTo(a.wins);
        if (byWins != 0) return byWins;
        final byMatches = b.matches.compareTo(a.matches);
        if (byMatches != 0) return byMatches;
        return a.name.toLowerCase().compareTo(b.name.toLowerCase());
      });
    return list;
  }

  Future<void> _mergeInto(
    BuildContext context,
    _PlayerRow duplicate,
    List<_PlayerRow> all,
  ) async {
    final store = context.read<MatchStore>();
    final candidates = [
      for (final row in all)
        if (row.playerId != null && row.playerId != duplicate.playerId) row,
    ];

    if (candidates.isEmpty) return;

    final target = await showDialog<_PlayerRow>(
      context: context,
      builder: (context) => SimpleDialog(
        title: Text('Merge ${duplicate.name} into…'),
        children: [
          Padding(
            padding: const EdgeInsets.fromLTRB(
              Spacing.four,
              0,
              Spacing.four,
              Spacing.two,
            ),
            child: Text(
              'Their ${duplicate.matches} '
              '${duplicate.matches == 1 ? 'match' : 'matches'} move across. '
              'Scorecards are not changed.',
              style: AppText.small
                  .copyWith(color: context.colors.textSecondary),
            ),
          ),
          for (final candidate in candidates)
            SimpleDialogOption(
              onPressed: () => Navigator.pop(context, candidate),
              child: Text(
                '${candidate.name}  ·  ${candidate.matches} '
                '${candidate.matches == 1 ? 'match' : 'matches'}',
              ),
            ),
          SimpleDialogOption(
            onPressed: () => Navigator.pop(context),
            child: const Text('Cancel'),
          ),
        ],
      ),
    );

    if (target?.playerId == null || duplicate.playerId == null) return;
    await store.mergePlayers(
      fromId: duplicate.playerId!,
      intoId: target!.playerId!,
    );
  }

  @override
  Widget build(BuildContext context) {
    final colors = context.colors;
    final store = context.watch<MatchStore>();
    final players = _rows(store);
    final mergeable = players.where((row) => row.playerId != null).length > 1;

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
                    child: _PlayerCard(
                      player: player,
                      canMerge: mergeable && player.playerId != null,
                      onMerge: () => _mergeInto(context, player, players),
                    ),
                  ),
            ],
          ),
        ),
      ),
    );
  }
}

class _PlayerCard extends StatelessWidget {
  const _PlayerCard({
    required this.player,
    required this.canMerge,
    required this.onMerge,
  });

  final _PlayerRow player;
  final bool canMerge;
  final VoidCallback onMerge;

  @override
  Widget build(BuildContext context) {
    final colors = context.colors;
    final detail = [player.country, player.club]
        .where((part) => part != null && part.trim().isNotEmpty)
        .join(' · ');

    return SurfaceCard(
      elevated: true,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        mainAxisSize: MainAxisSize.min,
        children: [
          Row(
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
          if (canMerge) ...[
            const SizedBox(height: Spacing.two),
            Align(
              alignment: Alignment.centerRight,
              child: AppButton(
                title: 'Merge duplicate',
                compact: true,
                variant: AppButtonVariant.ghost,
                semanticLabel: 'Merge ${player.name} into another player',
                onPressed: onMerge,
              ),
            ),
          ],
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
