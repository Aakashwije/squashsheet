/// Courtside stoppage timers: warm-up, the between-games interval, injury,
/// blood, and equipment changes.
///
/// The referee picks a stoppage, the clock runs on a big readable face, and
/// the stoppage is written to the match record when it starts — so the report
/// shows that play was halted even if the app is closed before it resumes.
library;

import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../domain/types.dart';
import '../theme/app_theme.dart';
import '../util/format.dart';
import 'app_button.dart';

/// A stoppage the referee can time.
///
/// Durations follow WSF match conduct: five minutes of warm-up (Rule 3) and
/// ninety seconds between games (Rule 7). The injury and equipment defaults
/// are the common allowances — the clock is a stopwatch the referee controls,
/// not a rule the app enforces, so an official can always stop it early.
enum StoppageKind {
  warmUp('Warm-up', Duration(minutes: 5), null),
  interval('Interval', Duration(seconds: 90), null),
  injury('Injury', Duration(minutes: 3), MatchIncidentType.injury),
  bloodInjury(
    'Blood injury',
    Duration(minutes: 5),
    MatchIncidentType.bloodInjury,
  ),
  equipment(
    'Equipment change',
    Duration(seconds: 90),
    MatchIncidentType.equipmentChange,
  ),
  timeout('Timeout', Duration(minutes: 1), MatchIncidentType.timeout);

  const StoppageKind(this.label, this.duration, this.incident);

  final String label;
  final Duration duration;

  /// The incident written to the match record, or null for the routine
  /// stoppages that are part of every match and carry no report value.
  final MatchIncidentType? incident;
}

/// Reports a stoppage the moment its clock first starts.
///
/// A callback rather than the sheet's return value, because a referee who
/// starts an injury clock and then swipes the sheet away must still end up
/// with the stoppage on the record.
typedef StoppageStartedCallback = void Function(
  MatchIncidentType incident,
  Side? side,
);

Future<void> showTimerSheet(
  BuildContext context, {
  required String playerAName,
  required String playerBName,
  required StoppageStartedCallback onStarted,
}) {
  return showModalBottomSheet<void>(
    context: context,
    isScrollControlled: true,
    useSafeArea: true,
    backgroundColor: context.colors.background,
    shape: const RoundedRectangleBorder(
      borderRadius: BorderRadius.vertical(top: Radius.circular(Radii.large)),
    ),
    builder: (context) => _TimerSheet(
      playerAName: playerAName,
      playerBName: playerBName,
      onStarted: onStarted,
    ),
  );
}

class _TimerSheet extends StatefulWidget {
  const _TimerSheet({
    required this.playerAName,
    required this.playerBName,
    required this.onStarted,
  });

  final String playerAName;
  final String playerBName;
  final StoppageStartedCallback onStarted;

  @override
  State<_TimerSheet> createState() => _TimerSheetState();
}

class _TimerSheetState extends State<_TimerSheet> {
  StoppageKind? _kind;
  Side? _side;
  Timer? _clock;
  Duration _left = Duration.zero;
  bool _running = false;

  /// Reported to the caller once, when the clock first starts.
  bool _reported = false;

  @override
  void dispose() {
    _clock?.cancel();
    super.dispose();
  }

  void _select(StoppageKind kind) {
    _clock?.cancel();
    setState(() {
      _kind = kind;
      _left = kind.duration;
      _running = false;
      _reported = false;
      _side = null;
    });
  }

  void _toggle() {
    HapticFeedback.selectionClick();
    if (_running) {
      _clock?.cancel();
      setState(() => _running = false);
      return;
    }

    final incident = _kind?.incident;
    if (!_reported && incident != null) {
      _reported = true;
      widget.onStarted(incident, _side);
    }

    setState(() => _running = true);
    _clock = Timer.periodic(const Duration(seconds: 1), (_) {
      if (!mounted) return;
      setState(() {
        _left = _left - const Duration(seconds: 1);
        if (_left <= Duration.zero) {
          _left = Duration.zero;
          _running = false;
          _clock?.cancel();
          HapticFeedback.heavyImpact();
        }
      });
    });
  }

  @override
  Widget build(BuildContext context) {
    final colors = context.colors;
    final kind = _kind;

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
            Text(
              kind == null ? 'Stoppage' : kind.label,
              style: AppText.subtitle.copyWith(color: colors.text),
            ),
            const SizedBox(height: Spacing.three),
            if (kind == null) ...[
              for (final option in StoppageKind.values) ...[
                _StoppageButton(kind: option, onTap: () => _select(option)),
                const SizedBox(height: Spacing.two),
              ],
              AppButton(
                title: 'Cancel',
                variant: AppButtonVariant.ghost,
                onPressed: () => Navigator.pop(context),
              ),
            ] else
              ..._clockFace(colors, kind),
          ],
        ),
      ),
    );
  }

  List<Widget> _clockFace(AppColors colors, StoppageKind kind) {
    final expired = _left <= Duration.zero;

    return [
      Center(
        child: Text(
          formatClock(_left),
          style: TextStyle(
            fontSize: 72,
            height: 1.1,
            fontWeight: FontWeight.w700,
            letterSpacing: -2,
            color: expired ? colors.danger : colors.text,
            fontFeatures: const [FontFeature.tabularFigures()],
          ),
        ),
      ),
      const SizedBox(height: Spacing.one),
      Center(
        child: Text(
          expired
              ? 'Time — call the players back'
              : (_running ? 'Running' : 'Ready'),
          style: AppText.small.copyWith(
            color: expired ? colors.danger : colors.textSecondary,
          ),
        ),
      ),
      const SizedBox(height: Spacing.three),
      if (kind.incident != null) ...[
        Text(
          'For which player? (optional)',
          style: AppText.smallBold.copyWith(color: colors.text),
        ),
        const SizedBox(height: Spacing.two),
        Row(
          children: [
            for (final (side, name) in [
              (Side.a, widget.playerAName),
              (Side.b, widget.playerBName),
            ])
              Expanded(
                child: Padding(
                  padding: EdgeInsets.only(
                    right: side == Side.a ? Spacing.two : 0,
                  ),
                  child: ChoiceChip(
                    label: Text(name, overflow: TextOverflow.ellipsis),
                    selected: _side == side,
                    onSelected: (selected) =>
                        setState(() => _side = selected ? side : null),
                  ),
                ),
              ),
          ],
        ),
        const SizedBox(height: Spacing.three),
      ],
      Row(
        children: [
          Expanded(
            child: AppButton(
              title: _running ? 'Pause' : (expired ? 'Restart' : 'Start'),
              onPressed: () {
                if (expired && !_running) setState(() => _left = kind.duration);
                _toggle();
              },
            ),
          ),
          const SizedBox(width: Spacing.two),
          Expanded(
            child: AppButton(
              title: 'Change',
              variant: AppButtonVariant.secondary,
              onPressed: () {
                _clock?.cancel();
                setState(() {
                  _kind = null;
                  _running = false;
                });
              },
            ),
          ),
        ],
      ),
      const SizedBox(height: Spacing.two),
      AppButton(
        title: 'Done',
        variant: AppButtonVariant.secondary,
        onPressed: () => Navigator.pop(context),
      ),
    ];
  }
}

class _StoppageButton extends StatelessWidget {
  const _StoppageButton({required this.kind, required this.onTap});

  final StoppageKind kind;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final colors = context.colors;

    return Semantics(
      button: true,
      label: '${kind.label}, ${formatClock(kind.duration)}',
      child: Material(
        color: colors.backgroundElement,
        borderRadius: BorderRadius.circular(Radii.medium),
        child: InkWell(
          onTap: onTap,
          borderRadius: BorderRadius.circular(Radii.medium),
          child: Container(
            constraints: const BoxConstraints(minHeight: 52),
            padding: const EdgeInsets.symmetric(
              horizontal: Spacing.three,
              vertical: Spacing.two,
            ),
            decoration: BoxDecoration(
              borderRadius: BorderRadius.circular(Radii.medium),
              border: Border.all(color: colors.border),
            ),
            child: Row(
              mainAxisAlignment: MainAxisAlignment.spaceBetween,
              children: [
                Flexible(
                  child: Text(
                    kind.label,
                    style: AppText.body.copyWith(
                      fontWeight: FontWeight.w700,
                      color: colors.text,
                    ),
                  ),
                ),
                Text(
                  formatClock(kind.duration),
                  style: AppText.smallBold.copyWith(
                    color: colors.textSecondary,
                    fontFeatures: const [FontFeature.tabularFigures()],
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}
