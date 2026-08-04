import 'package:flutter/material.dart';

import '../domain/types.dart';
import '../theme/app_theme.dart';

/// Whether the next rally decides the game or the whole match.
enum BallState { game, match }

/// The tap target that awards a rally. The score pulses on every change so the
/// marker gets confirmation without looking away from the court.
class ScorePanel extends StatefulWidget {
  const ScorePanel({
    super.key,
    required this.name,
    required this.score,
    required this.gamesWon,
    required this.color,
    required this.isServing,
    required this.serviceBox,
    required this.onPressed,
    this.ballState,
    this.disabled = false,
  });

  final String name;
  final int score;
  final int gamesWon;
  final Color color;
  final bool isServing;
  final ServiceBox serviceBox;
  final BallState? ballState;
  final bool disabled;
  final VoidCallback onPressed;

  @override
  State<ScorePanel> createState() => _ScorePanelState();
}

class _ScorePanelState extends State<ScorePanel>
    with SingleTickerProviderStateMixin {
  late final AnimationController _controller = AnimationController(
    vsync: this,
    duration: const Duration(milliseconds: 260),
  );

  late final Animation<double> _pulse = TweenSequence<double>([
    TweenSequenceItem(
      tween: Tween(begin: 1.0, end: 1.12)
          .chain(CurveTween(curve: Curves.easeOutBack)),
      weight: 45,
    ),
    TweenSequenceItem(
      tween: Tween(begin: 1.12, end: 1.0)
          .chain(CurveTween(curve: Curves.easeOut)),
      weight: 55,
    ),
  ]).animate(_controller);

  @override
  void didUpdateWidget(ScorePanel oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.score != widget.score) {
      _controller.forward(from: 0);
    }
  }

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final colors = context.colors;

    return Semantics(
      button: true,
      enabled: !widget.disabled,
      label:
          'Point to ${widget.name}. Score ${widget.score}, ${widget.gamesWon} games won.',
      hint: 'Awards the rally to this player',
      child: Opacity(
        opacity: widget.disabled ? 0.6 : 1,
        child: Material(
          color: colors.backgroundElement,
          borderRadius: BorderRadius.circular(Spacing.four),
          child: InkWell(
            onTap: widget.disabled ? null : widget.onPressed,
            borderRadius: BorderRadius.circular(Spacing.four),
            child: Container(
              padding: const EdgeInsets.all(Spacing.three),
              decoration: BoxDecoration(
                borderRadius: BorderRadius.circular(Spacing.four),
                border: Border.all(
                  color: widget.isServing ? widget.color : colors.border,
                  width: widget.isServing ? 3 : hairline,
                ),
              ),
              child: Column(
                mainAxisAlignment: MainAxisAlignment.spaceBetween,
                crossAxisAlignment: CrossAxisAlignment.center,
                children: [
                  _Header(
                    name: widget.name,
                    isServing: widget.isServing,
                    serviceBox: widget.serviceBox,
                    color: widget.color,
                  ),
                  // The score scales down rather than overflowing when the
                  // panel is short — landscape, split screen, small phones.
                  Expanded(
                    child: Center(
                      child: FittedBox(
                        fit: BoxFit.scaleDown,
                        child: Column(
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            if (widget.ballState != null)
                              Text(
                                widget.ballState == BallState.match
                                    ? 'MATCH BALL'
                                    : 'GAME BALL',
                                textAlign: TextAlign.center,
                                style: AppText.smallBold
                                    .copyWith(color: widget.color),
                              ),
                            const SizedBox(height: Spacing.one),
                            ScaleTransition(
                              scale: _pulse,
                              child: Text(
                                '${widget.score}',
                                style: TextStyle(
                                  fontSize: 88,
                                  height: 96 / 88,
                                  fontWeight: FontWeight.w700,
                                  color: widget.color,
                                  fontFeatures: const [
                                    FontFeature.tabularFigures(),
                                  ],
                                ),
                              ),
                            ),
                          ],
                        ),
                      ),
                    ),
                  ),
                  Text(
                    'Games won: ${widget.gamesWon}',
                    style: AppText.small.copyWith(color: colors.textSecondary),
                  ),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }
}

class _Header extends StatelessWidget {
  const _Header({
    required this.name,
    required this.isServing,
    required this.serviceBox,
    required this.color,
  });

  final String name;
  final bool isServing;
  final ServiceBox serviceBox;
  final Color color;

  @override
  Widget build(BuildContext context) {
    final colors = context.colors;

    return Column(
      mainAxisSize: MainAxisSize.min,
      children: [
        Text(
          name,
          textAlign: TextAlign.center,
          maxLines: 2,
          overflow: TextOverflow.ellipsis,
          style: AppText.smallBold.copyWith(color: colors.text),
        ),
        const SizedBox(height: Spacing.one),
        if (isServing)
          Container(
            padding: const EdgeInsets.symmetric(
              horizontal: Spacing.two,
              vertical: Spacing.half,
            ),
            decoration: BoxDecoration(
              color: color,
              borderRadius: BorderRadius.circular(Spacing.two),
            ),
            child: Text(
              'Serving · ${serviceBox.wire}',
              style: AppText.small.copyWith(
                color: colors.onPrimary,
                fontWeight: FontWeight.w700,
              ),
            ),
          )
        else
          Text(
            'Receiving',
            style: AppText.small.copyWith(color: colors.textSecondary),
          ),
      ],
    );
  }
}
