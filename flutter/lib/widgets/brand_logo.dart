import 'package:flutter/material.dart';

import '../theme/app_theme.dart';

class BrandLogo extends StatelessWidget {
  const BrandLogo({super.key, this.compact = false});

  final bool compact;

  @override
  Widget build(BuildContext context) {
    final colors = context.colors;
    final size = compact ? 36.0 : 48.0;

    return Semantics(
      header: true,
      child: Row(
        children: [
          Image.asset(
            'assets/brand/logo-flat.png',
            width: size,
            height: size,
            fit: BoxFit.contain,
            semanticLabel: 'Squash Score Sheet logo',
          ),
          if (!compact) ...[
            const SizedBox(width: Spacing.two),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    'SQUASH SCORE SHEET',
                    style: AppText.smallBold.copyWith(color: colors.text),
                  ),
                  const SizedBox(height: 2),
                  Text(
                    'Professional Match Scoring. Simplified.',
                    style: AppText.caption.copyWith(color: colors.textSecondary),
                  ),
                ],
              ),
            ),
          ],
        ],
      ),
    );
  }
}
