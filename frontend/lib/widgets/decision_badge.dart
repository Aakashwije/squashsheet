import 'package:flutter/material.dart';

import '../domain/types.dart';
import '../theme/app_theme.dart';

/// Badge colours are fixed rather than themed: solid pills with white text
/// read correctly on both the light and OLED dark scoreboards, and a decision
/// should look identical wherever it appears — live feed, timeline, PDF.
Color decisionColor(RefereeDecision decision) => switch (decision) {
      RefereeDecision.noLet => const Color(0xFFB91C1C),
      RefereeDecision.yesLet => const Color(0xFF1D4ED8),
      RefereeDecision.stroke => const Color(0xFFB7791F),
    };

Color conductColor(ConductPenalty penalty) => switch (penalty) {
      ConductPenalty.warning => const Color(0xFFB45309),
      ConductPenalty.stroke => const Color(0xFFB91C1C),
      ConductPenalty.game => const Color(0xFF7F1D1D),
      ConductPenalty.match => const Color(0xFF450A0A),
    };

/// A solid pill label — decision badges, conduct badges, and the match phase
/// chip are all this shape.
class StatusPill extends StatelessWidget {
  const StatusPill({
    super.key,
    required this.label,
    required this.color,
    this.compact = false,
  });

  final String label;
  final Color color;
  final bool compact;

  @override
  Widget build(BuildContext context) {
    return Container(
      padding: EdgeInsets.symmetric(
        horizontal: compact ? Spacing.two : Spacing.three,
        vertical: compact ? Spacing.half : Spacing.one,
      ),
      decoration: BoxDecoration(
        color: color,
        borderRadius: BorderRadius.circular(Radii.pill),
      ),
      child: Text(
        label,
        style: (compact ? AppText.caption : AppText.smallBold).copyWith(
          color: Colors.white,
          fontWeight: FontWeight.w700,
          letterSpacing: 0.6,
        ),
      ),
    );
  }
}

class DecisionBadge extends StatelessWidget {
  const DecisionBadge({super.key, required this.decision, this.compact = false});

  final RefereeDecision decision;
  final bool compact;

  @override
  Widget build(BuildContext context) => StatusPill(
        label: decision.label.toUpperCase(),
        color: decisionColor(decision),
        compact: compact,
      );
}

class ConductBadge extends StatelessWidget {
  const ConductBadge({super.key, required this.penalty, this.compact = false});

  final ConductPenalty penalty;
  final bool compact;

  @override
  Widget build(BuildContext context) => StatusPill(
        label: penalty.label.toUpperCase(),
        color: conductColor(penalty),
        compact: compact,
      );
}
