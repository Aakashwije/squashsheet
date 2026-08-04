import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:go_router/go_router.dart';
import 'package:provider/provider.dart';

import '../domain/match.dart';
import '../domain/types.dart';
import '../state/match_store.dart';
import '../theme/app_theme.dart';
import '../util/export_data.dart';
import '../util/format.dart';
import '../util/scorecard_export.dart';
import '../widgets/app_button.dart';
import '../widgets/decision_badge.dart';
import '../widgets/layout.dart';

/// Timeline filters — every entry, points only, appeals only, or conduct.
enum _TimelineFilter {
  all('All'),
  points('Points'),
  appeals('Appeals'),
  conduct('Conduct');

  const _TimelineFilter(this.label);

  final String label;

  bool matches(RallyRecord record) => switch (this) {
        _TimelineFilter.all => true,
        _TimelineFilter.points => record.isPoint,
        _TimelineFilter.appeals => record.appeal != null,
        _TimelineFilter.conduct => record.conduct != null,
      };
}

class ScorecardScreen extends StatefulWidget {
  const ScorecardScreen({super.key, required this.matchId});

  final String matchId;

  @override
  State<ScorecardScreen> createState() => _ScorecardScreenState();
}

class _ScorecardScreenState extends State<ScorecardScreen> {
  bool _isExporting = false;
  _TimelineFilter _filter = _TimelineFilter.all;

  Future<void> _copyExport(String label, String payload) async {
    await Clipboard.setData(ClipboardData(text: payload));
    if (!mounted) return;
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(content: Text('$label copied to clipboard')),
    );
  }

  Future<void> _handleExport(Match match) async {
    if (_isExporting) return;
    setState(() => _isExporting = true);

    try {
      await exportScorecard(match);
    } catch (_) {
      if (mounted) {
        await showDialog<void>(
          context: context,
          builder: (context) => AlertDialog(
            title: const Text('Export unavailable'),
            content: const Text(
              'The scorecard could not be generated on this device.',
            ),
            actions: [
              TextButton(
                onPressed: () => Navigator.pop(context),
                child: const Text('OK'),
              ),
            ],
          ),
        );
      }
    } finally {
      if (mounted) setState(() => _isExporting = false);
    }
  }

  Future<void> _confirmDelete() async {
    final store = context.read<MatchStore>();
    final router = GoRouter.of(context);

    final remove = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        title: const Text('Delete this scorecard?'),
        content: const Text('The match record is removed from this device.'),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context, false),
            child: const Text('Cancel'),
          ),
          TextButton(
            onPressed: () => Navigator.pop(context, true),
            child: Text(
              'Delete',
              style: TextStyle(color: context.colors.danger),
            ),
          ),
        ],
      ),
    );

    if (remove != true) return;
    await store.deleteFromHistory(widget.matchId);
    if (mounted) router.pop();
  }

  @override
  Widget build(BuildContext context) {
    final colors = context.colors;
    final store = context.watch<MatchStore>();

    if (!store.isHydrated) {
      return Scaffold(
        appBar: AppBar(title: const Text('Scorecard')),
        body: Center(
          child: Text(
            'Loading scorecard…',
            style: AppText.small.copyWith(color: colors.textSecondary),
          ),
        ),
      );
    }

    Match? match;
    for (final entry in store.history) {
      if (entry.setup.matchId == widget.matchId) {
        match = entry;
        break;
      }
    }

    if (match == null) {
      return Scaffold(
        appBar: AppBar(title: const Text('Scorecard')),
        body: Center(
          child: Column(
            mainAxisAlignment: MainAxisAlignment.center,
            children: [
              Text(
                'Scorecard not found',
                style: AppText.smallBold.copyWith(color: colors.text),
              ),
              const SizedBox(height: Spacing.three),
              AppButton(
                title: 'Back to history',
                onPressed: () => context.pop(),
              ),
            ],
          ),
        ),
      );
    }

    final resolved = match;
    final state = projectMatch(resolved);
    final summary = summariseMatch(resolved);
    final duration = formatDuration(summary.startedAt, summary.endedAt);

    return Scaffold(
      appBar: AppBar(title: const Text('Scorecard')),
      body: SafeArea(
        child: ContentWidth(
          child: ListView(
            padding: const EdgeInsets.all(Spacing.three),
            children: [
              SurfaceCard(
                borderColor: colors.primary,
                borderRadius: Spacing.three,
                child: Column(
                  children: [
                    Text(
                      formatDateTime(summary.playedAt),
                      style:
                          AppText.small.copyWith(color: colors.textSecondary),
                    ),
                    const SizedBox(height: Spacing.one),
                    Text(
                      summary.winnerName ?? '',
                      textAlign: TextAlign.center,
                      style: AppText.subtitle.copyWith(color: colors.primary),
                    ),
                    const SizedBox(height: Spacing.one),
                    Text(
                      '${summary.playerAName} ${summary.gamesWonA}-'
                      '${summary.gamesWonB} ${summary.playerBName}',
                      textAlign: TextAlign.center,
                      style: AppText.body.copyWith(color: colors.text),
                    ),
                    const SizedBox(height: Spacing.one),
                    Text(
                      summary.gameScores,
                      style:
                          AppText.small.copyWith(color: colors.textSecondary),
                    ),
                  ],
                ),
              ),
              const SizedBox(height: Spacing.three),

              ResponsiveGrid(
                minTileWidth: 140,
                children: [
                  _MetaCell(
                    label: 'Format',
                    value: 'Best of ${summary.bestOf.games}',
                  ),
                  _MetaCell(
                    label: 'Rallies',
                    value: '${summary.rallyCount}',
                  ),
                  _MetaCell(label: 'Length', value: duration ?? '—'),
                  _MetaCell(
                    label: 'First serve',
                    value:
                        '${playerFor(state.setup, state.setup.firstServer).fullName}'
                        ' · ${state.setup.firstServiceBox.wire}',
                  ),
                ],
              ),
              const SizedBox(height: Spacing.three),

              if (resolved.incidents.isNotEmpty) ...[
                Text(
                  'Official decisions',
                  style: AppText.smallBold.copyWith(color: colors.text),
                ),
                for (final incident in resolved.incidents)
                  _Row(
                    children: [
                      Expanded(
                        flex: 2,
                        child: Text(
                          incident.type.label,
                          style: AppText.caption.copyWith(color: colors.text),
                        ),
                      ),
                      Expanded(
                        flex: 3,
                        child: Text(
                          incident.side == null
                              ? 'Match'
                              : playerFor(state.setup, incident.side!).fullName,
                          style: AppText.small.copyWith(color: colors.text),
                        ),
                      ),
                      Text(
                        formatDateTime(incident.at),
                        style: AppText.caption
                            .copyWith(color: colors.textSecondary),
                      ),
                    ],
                  ),
                const SizedBox(height: Spacing.three),
              ],

              Text(
                'Games',
                style: AppText.smallBold.copyWith(color: colors.text),
              ),
              for (final game in state.completedGames)
                _Row(
                  children: [
                    Expanded(
                      flex: 2,
                      child: Text(
                        'Game ${game.gameNo}',
                        style: AppText.small.copyWith(color: colors.text),
                      ),
                    ),
                    SizedBox(
                      width: 52,
                      child: Text(
                        '${game.scoreA}-${game.scoreB}',
                        textAlign: TextAlign.right,
                        style: AppText.smallBold.copyWith(color: colors.text),
                      ),
                    ),
                    const SizedBox(width: Spacing.two),
                    Expanded(
                      flex: 3,
                      child: Text(
                        playerFor(state.setup, game.winner!).fullName,
                        style: AppText.small
                            .copyWith(color: colors.textSecondary),
                      ),
                    ),
                    SizedBox(
                      width: 56,
                      child: Text(
                        formatDuration(game.startedAt, game.endedAt) ?? '—',
                        textAlign: TextAlign.right,
                        style: AppText.small
                            .copyWith(color: colors.textSecondary),
                      ),
                    ),
                  ],
                ),
              const SizedBox(height: Spacing.three),

              _DecisionSummary(state: state),

              Text(
                'Match timeline',
                style: AppText.smallBold.copyWith(color: colors.text),
              ),
              const SizedBox(height: Spacing.two),
              Text(
                'Server, service box, and every decision — the record the PDF '
                'scorecard is built from.',
                style: AppText.small.copyWith(color: colors.textSecondary),
              ),
              const SizedBox(height: Spacing.two),
              Wrap(
                spacing: Spacing.two,
                runSpacing: Spacing.two,
                children: [
                  for (final filter in _TimelineFilter.values)
                    ChoiceChip(
                      label: Text(filter.label),
                      selected: _filter == filter,
                      onSelected: (_) => setState(() => _filter = filter),
                    ),
                ],
              ),
              const SizedBox(height: Spacing.two),
              _RallyHeader(),
              for (final rally in state.rallies)
                if (_filter.matches(rally))
                  _RallyRow(rally: rally, setup: state.setup),

              const SizedBox(height: Spacing.four),
              Text(
                'Bold names mark a hand-out — the rally that changed the serve.',
                style: AppText.small.copyWith(color: colors.textSecondary),
              ),
              const SizedBox(height: Spacing.three),
              AppButton(
                title: _isExporting ? 'Preparing PDF…' : 'Export official PDF',
                onPressed:
                    _isExporting ? null : () => _handleExport(resolved),
              ),
              const SizedBox(height: Spacing.two),
              Row(
                children: [
                  Expanded(
                    child: AppButton(
                      title: 'Copy JSON',
                      variant: AppButtonVariant.secondary,
                      onPressed: () =>
                          _copyExport('Match JSON', matchToJson(resolved)),
                    ),
                  ),
                  const SizedBox(width: Spacing.two),
                  Expanded(
                    child: AppButton(
                      title: 'Copy CSV',
                      variant: AppButtonVariant.secondary,
                      onPressed: () =>
                          _copyExport('Timeline CSV', matchToCsv(resolved)),
                    ),
                  ),
                ],
              ),
              const SizedBox(height: Spacing.three),
              AppButton(
                title: 'Delete scorecard',
                variant: AppButtonVariant.secondary,
                onPressed: _confirmDelete,
              ),
            ],
          ),
        ),
      ),
    );
  }
}

class _MetaCell extends StatelessWidget {
  const _MetaCell({required this.label, required this.value});

  final String label;
  final String value;

  @override
  Widget build(BuildContext context) {
    final colors = context.colors;

    return SurfaceCard(
      padding: const EdgeInsets.all(Spacing.two),
      borderRadius: Spacing.two,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        mainAxisSize: MainAxisSize.min,
        children: [
          Text(
            label,
            style: AppText.small.copyWith(color: colors.textSecondary),
          ),
          const SizedBox(height: Spacing.half),
          Text(
            value,
            maxLines: 2,
            overflow: TextOverflow.ellipsis,
            style: AppText.smallBold.copyWith(color: colors.text),
          ),
        ],
      ),
    );
  }
}

/// A table row with the hairline underline used across the scorecard.
class _Row extends StatelessWidget {
  const _Row({required this.children, this.emphasised = false});

  final List<Widget> children;
  final bool emphasised;

  @override
  Widget build(BuildContext context) {
    final colors = context.colors;

    return Container(
      padding: const EdgeInsets.symmetric(vertical: Spacing.two),
      decoration: BoxDecoration(
        border: Border(
          bottom: BorderSide(
            color: colors.border,
            width: emphasised ? 1 : hairline,
          ),
        ),
      ),
      child: Row(children: children),
    );
  }
}

class _RallyHeader extends StatelessWidget {
  @override
  Widget build(BuildContext context) {
    final colors = context.colors;
    final style = AppText.small.copyWith(color: colors.textSecondary);

    return _Row(
      emphasised: true,
      children: [
        SizedBox(width: 44, child: Text('G.R', style: style)),
        Expanded(flex: 3, child: Text('Server', style: style)),
        SizedBox(
          width: 28,
          child: Text('Box', textAlign: TextAlign.center, style: style),
        ),
        Expanded(flex: 3, child: Text('Won by', style: style)),
        SizedBox(
          width: 52,
          child: Text('Score', textAlign: TextAlign.right, style: style),
        ),
      ],
    );
  }
}

class _RallyRow extends StatelessWidget {
  const _RallyRow({required this.rally, required this.setup});

  final RallyRecord rally;
  final MatchSetup setup;

  @override
  Widget build(BuildContext context) {
    final colors = context.colors;
    final appeal = rally.appeal;
    final conduct = rally.conduct;

    // Appeals and conduct penalties take the whole width: the badge carries
    // the outcome, so the server/box columns would only add noise.
    if (appeal != null || conduct != null) {
      return _Row(
        children: [
          SizedBox(
            width: 44,
            child: Text(
              '${rally.gameNo}.${rally.rallyNo}',
              style: AppText.small.copyWith(color: colors.textSecondary),
            ),
          ),
          if (appeal != null)
            DecisionBadge(decision: appeal.decision, compact: true)
          else
            ConductBadge(penalty: conduct!.penalty, compact: true),
          const SizedBox(width: Spacing.two),
          Expanded(
            child: Text(
              appeal != null
                  ? '${playerFor(setup, appeal.by).fullName} appealed'
                      '${appeal.reason == null ? '' : ' · ${appeal.reason!.label}'}'
                  : '${playerFor(setup, conduct!.against).fullName}'
                      '${conduct.reason == null ? '' : ' · ${conduct.reason!.label}'}',
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: AppText.caption.copyWith(color: colors.textSecondary),
            ),
          ),
          SizedBox(
            width: 52,
            child: Text(
              '${rally.scoreA}-${rally.scoreB}',
              textAlign: TextAlign.right,
              style: AppText.small.copyWith(color: colors.text),
            ),
          ),
        ],
      );
    }

    return _Row(
      children: [
        SizedBox(
          width: 44,
          child: Text(
            '${rally.gameNo}.${rally.rallyNo}',
            style: AppText.small.copyWith(color: colors.text),
          ),
        ),
        Expanded(
          flex: 3,
          child: Text(
            playerFor(setup, rally.server).fullName,
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: AppText.small.copyWith(color: colors.text),
          ),
        ),
        SizedBox(
          width: 28,
          child: Text(
            rally.servedFrom.wire,
            textAlign: TextAlign.center,
            style: AppText.small.copyWith(color: colors.text),
          ),
        ),
        Expanded(
          flex: 3,
          child: Text(
            playerFor(setup, rally.winner!).fullName,
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: (rally.handOut ? AppText.smallBold : AppText.small)
                .copyWith(color: rally.handOut ? colors.accent : colors.text),
          ),
        ),
        SizedBox(
          width: 52,
          child: Text(
            '${rally.scoreA}-${rally.scoreB}',
            textAlign: TextAlign.right,
            style: AppText.small.copyWith(color: colors.text),
          ),
        ),
      ],
    );
  }
}

/// Counts of each decision type across the match, shown above the timeline
/// so a coach or referee assessor sees the shape of the match at a glance.
class _DecisionSummary extends StatelessWidget {
  const _DecisionSummary({required this.state});

  final MatchState state;

  @override
  Widget build(BuildContext context) {
    final colors = context.colors;
    final appeals =
        state.rallies.where((rally) => rally.appeal != null).toList();
    final conduct =
        state.rallies.where((rally) => rally.conduct != null).toList();

    if (appeals.isEmpty && conduct.isEmpty) return const SizedBox.shrink();

    int decided(RefereeDecision decision) =>
        appeals.where((rally) => rally.appeal!.decision == decision).length;

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Text(
          'Decisions',
          style: AppText.smallBold.copyWith(color: colors.text),
        ),
        const SizedBox(height: Spacing.two),
        ResponsiveGrid(
          minTileWidth: 120,
          children: [
            for (final decision in RefereeDecision.values)
              _MetaCell(
                label: decision.label,
                value: '${decided(decision)}',
              ),
            _MetaCell(label: 'Conduct', value: '${conduct.length}'),
          ],
        ),
        const SizedBox(height: Spacing.three),
      ],
    );
  }
}
