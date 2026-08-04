import 'package:flutter/material.dart';
import 'package:go_router/go_router.dart';
import 'package:provider/provider.dart';

import '../domain/match.dart';
import '../domain/types.dart';
import '../state/match_store.dart';
import '../theme/app_theme.dart';
import '../util/format.dart';
import '../widgets/app_button.dart';
import '../widgets/brand_logo.dart';
import '../widgets/layout.dart';

class DashboardScreen extends StatelessWidget {
  const DashboardScreen({super.key});

  @override
  Widget build(BuildContext context) {
    final colors = context.colors;
    final store = context.watch<MatchStore>();
    final history = store.history;
    final projected = [for (final match in history) projectMatch(match)];

    final matches = projected.length;
    final games = projected.fold<int>(
      0,
      (sum, state) => sum + state.completedGames.length,
    );
    final rallies = projected.fold<int>(
      0,
      (sum, state) => sum + state.rallies.length,
    );
    final tournaments = projected
        .map((state) => state.setup.event)
        .where((event) => event != null && event.trim().isNotEmpty)
        .toSet()
        .length;

    final live = store.isHydrated &&
            store.state != null &&
            !store.state!.isComplete
        ? store.state!
        : null;

    return Scaffold(
      appBar: AppBar(title: const Text('Squash Score Sheet')),
      body: SafeArea(
        child: ContentWidth(
          child: ListView(
            padding: const EdgeInsets.fromLTRB(
              Spacing.three,
              Spacing.three,
              Spacing.three,
              Spacing.six,
            ),
            children: [
              const BrandLogo(),
              const SizedBox(height: Spacing.four),

              Text(
                'TOURNAMENT DESK',
                style: AppText.caption.copyWith(color: colors.accent),
              ),
              const SizedBox(height: Spacing.one),
              Text(
                'Every rally. Officially recorded.',
                style: AppText.title.copyWith(color: colors.text),
              ),
              const SizedBox(height: Spacing.two),
              Text(
                'Fast, auditable squash scoring built for referees, clubs, '
                'and competition.',
                style: AppText.body.copyWith(color: colors.textSecondary),
              ),
              const SizedBox(height: Spacing.three),
              AppButton(
                title: 'New match',
                onPressed: () => context.push('/new-match'),
              ),
              const SizedBox(height: Spacing.four),

              if (live != null) ...[
                Material(
                  color: colors.primary,
                  borderRadius: BorderRadius.circular(Radii.large),
                  child: InkWell(
                    onTap: () => context.push('/scoring'),
                    borderRadius: BorderRadius.circular(Radii.large),
                    child: Semantics(
                      button: true,
                      label: 'Resume ${live.setup.playerA.fullName} versus '
                          '${live.setup.playerB.fullName}',
                      child: Container(
                        constraints: const BoxConstraints(minHeight: 76),
                        padding: const EdgeInsets.all(Spacing.three),
                        child: Row(
                          children: [
                            Container(
                              width: 10,
                              height: 10,
                              decoration: BoxDecoration(
                                color: colors.success,
                                shape: BoxShape.circle,
                              ),
                            ),
                            const SizedBox(width: Spacing.two),
                            Expanded(
                              child: Column(
                                crossAxisAlignment: CrossAxisAlignment.start,
                                mainAxisSize: MainAxisSize.min,
                                children: [
                                  Text(
                                    'LIVE · GAME ${live.currentGame.gameNo}',
                                    style: AppText.caption.copyWith(
                                      color: const Color(0xFFA7F3D0),
                                    ),
                                  ),
                                  const SizedBox(height: Spacing.half),
                                  Text(
                                    '${live.setup.playerA.fullName} '
                                    '${live.currentGame.scoreA}–'
                                    '${live.currentGame.scoreB} '
                                    '${live.setup.playerB.fullName}',
                                    style: AppText.smallBold
                                        .copyWith(color: Colors.white),
                                  ),
                                ],
                              ),
                            ),
                            const SizedBox(width: Spacing.two),
                            Text(
                              'Resume →',
                              style: AppText.smallBold
                                  .copyWith(color: Colors.white),
                            ),
                          ],
                        ),
                      ),
                    ),
                  ),
                ),
                const SizedBox(height: Spacing.four),
              ],

              ResponsiveGrid(
                minTileWidth: 140,
                children: [
                  MetricTile(label: 'Matches', value: '$matches'),
                  MetricTile(label: 'Games played', value: '$games'),
                  MetricTile(label: 'Rallies logged', value: '$rallies'),
                  MetricTile(label: 'Tournaments', value: '$tournaments'),
                ],
              ),
              const SizedBox(height: Spacing.four),

              Text(
                'Quick actions',
                style: AppText.subtitle.copyWith(color: colors.text),
              ),
              const SizedBox(height: Spacing.two),
              ResponsiveGrid(
                children: [
                  _ActionCard(
                    title: 'Match history',
                    copy: 'Official rally-by-rally scorecards',
                    onTap: () => context.push('/history'),
                  ),
                  _ActionCard(
                    title: 'Players',
                    copy: 'Profiles and win records',
                    onTap: () => context.push('/players'),
                  ),
                  _ActionCard(
                    title: 'Statistics',
                    copy: 'Performance and match trends',
                    onTap: () => context.push('/statistics'),
                  ),
                  _ActionCard(
                    title: 'Tournaments',
                    copy: 'Event records and champions',
                    onTap: () => context.push('/tournaments'),
                  ),
                ],
              ),
              const SizedBox(height: Spacing.four),

              Row(
                mainAxisAlignment: MainAxisAlignment.spaceBetween,
                children: [
                  Text(
                    'Recent matches',
                    style: AppText.subtitle.copyWith(color: colors.text),
                  ),
                  if (history.isNotEmpty)
                    AppButton(
                      title: 'View all',
                      compact: true,
                      variant: AppButtonVariant.ghost,
                      onPressed: () => context.push('/history'),
                    ),
                ],
              ),
              const SizedBox(height: Spacing.two),

              if (history.isEmpty)
                SurfaceCard(
                  padding: const EdgeInsets.all(Spacing.four),
                  child: Column(
                    children: [
                      Text(
                        'No completed matches yet',
                        style: AppText.smallBold.copyWith(color: colors.text),
                      ),
                      const SizedBox(height: Spacing.one),
                      Text(
                        'Your first official scorecard will appear here '
                        'automatically.',
                        textAlign: TextAlign.center,
                        style: AppText.small
                            .copyWith(color: colors.textSecondary),
                      ),
                    ],
                  ),
                )
              else
                for (final match in history.take(3))
                  _RecentMatchRow(match: match),
            ],
          ),
        ),
      ),
    );
  }
}

class _ActionCard extends StatelessWidget {
  const _ActionCard({
    required this.title,
    required this.copy,
    required this.onTap,
  });

  final String title;
  final String copy;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final colors = context.colors;

    return SurfaceCard(
      elevated: true,
      onTap: onTap,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        mainAxisSize: MainAxisSize.min,
        children: [
          Container(
            width: 36,
            height: 36,
            alignment: Alignment.center,
            decoration: BoxDecoration(
              color: colors.backgroundSelected,
              borderRadius: BorderRadius.circular(12),
            ),
            child: Text(
              title.substring(0, 1),
              style: AppText.smallBold.copyWith(color: colors.accent),
            ),
          ),
          const SizedBox(height: Spacing.one),
          Text(title, style: AppText.smallBold.copyWith(color: colors.text)),
          const SizedBox(height: Spacing.one),
          Text(
            copy,
            style: AppText.caption.copyWith(color: colors.textSecondary),
          ),
        ],
      ),
    );
  }
}

class _RecentMatchRow extends StatelessWidget {
  const _RecentMatchRow({required this.match});

  final Match match;

  @override
  Widget build(BuildContext context) {
    final colors = context.colors;
    final state = projectMatch(match);

    return InkWell(
      onTap: () => context.push('/history/${match.setup.matchId}'),
      child: Container(
        padding: const EdgeInsets.symmetric(vertical: Spacing.three),
        decoration: BoxDecoration(
          border: Border(
            bottom: BorderSide(color: colors.border, width: hairline),
          ),
        ),
        child: Row(
          children: [
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                mainAxisSize: MainAxisSize.min,
                children: [
                  Text(
                    '${match.setup.playerA.fullName} vs '
                    '${match.setup.playerB.fullName}',
                    style: AppText.smallBold.copyWith(color: colors.text),
                  ),
                  const SizedBox(height: Spacing.half),
                  Text(
                    formatDateTime(match.setup.createdAt),
                    style: AppText.caption
                        .copyWith(color: colors.textSecondary),
                  ),
                ],
              ),
            ),
            const SizedBox(width: Spacing.two),
            Text(
              '${state.gamesWonA}–${state.gamesWonB}',
              style: AppText.smallBold.copyWith(color: colors.accent),
            ),
            const SizedBox(width: Spacing.two),
            Text(
              formatGameSummary(state),
              style: AppText.caption.copyWith(color: colors.textSecondary),
            ),
          ],
        ),
      ),
    );
  }
}
