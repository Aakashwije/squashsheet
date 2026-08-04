/// The palette, spacing scale, and text styles the app is built from.
///
/// Colours are exposed through [AppColors] as a [ThemeExtension] so widgets
/// read them off `Theme.of(context)` and follow the platform light/dark setting
/// without threading a scheme argument through every constructor.
library;

import 'package:flutter/material.dart';

@immutable
class AppColors extends ThemeExtension<AppColors> {
  const AppColors({
    required this.text,
    required this.background,
    required this.backgroundElement,
    required this.backgroundSelected,
    required this.textSecondary,
    required this.primary,
    required this.accent,
    required this.success,
    required this.warning,
    required this.danger,
    required this.border,
    required this.onPrimary,
    required this.playerA,
    required this.playerB,
  });

  final Color text;
  final Color background;
  final Color backgroundElement;
  final Color backgroundSelected;
  final Color textSecondary;
  final Color primary;
  final Color accent;
  final Color success;
  final Color warning;
  final Color danger;
  final Color border;
  final Color onPrimary;

  /// The two players' identity colours, used for their scores, serving glow,
  /// and score panels.
  ///
  /// Emerald against sky rather than two greens: the pair has to be told apart
  /// instantly from the referee's chair, and a green/blue split is the one
  /// that survives every form of colour blindness.
  final Color playerA;
  final Color playerB;

  static const AppColors light = AppColors(
    text: Color(0xFF0F172A),
    background: Color(0xFFF8FAFC),
    backgroundElement: Color(0xFFFFFFFF),
    backgroundSelected: Color(0xFFECFDF5),
    textSecondary: Color(0xFF475569),
    primary: Color(0xFF0F172A),
    accent: Color(0xFF10B981),
    success: Color(0xFF22C55E),
    warning: Color(0xFFB45309),
    danger: Color(0xFFDC2626),
    border: Color(0xFFE2E8F0),
    onPrimary: Color(0xFFFFFFFF),
    playerA: Color(0xFF047857),
    playerB: Color(0xFF0369A1),
  );

  static const AppColors dark = AppColors(
    text: Color(0xFFF8FAFC),
    background: Color(0xFF020617),
    backgroundElement: Color(0xFF111827),
    backgroundSelected: Color(0xFF064E3B),
    textSecondary: Color(0xFFCBD5E1),
    primary: Color(0xFF10B981),
    accent: Color(0xFF22C55E),
    success: Color(0xFF4ADE80),
    warning: Color(0xFFFBBF24),
    danger: Color(0xFFF87171),
    border: Color(0xFF1F2937),
    onPrimary: Color(0xFF020617),
    playerA: Color(0xFF10B981),
    playerB: Color(0xFF38BDF8),
  );

  @override
  AppColors copyWith({
    Color? text,
    Color? background,
    Color? backgroundElement,
    Color? backgroundSelected,
    Color? textSecondary,
    Color? primary,
    Color? accent,
    Color? success,
    Color? warning,
    Color? danger,
    Color? border,
    Color? onPrimary,
    Color? playerA,
    Color? playerB,
  }) {
    return AppColors(
      text: text ?? this.text,
      background: background ?? this.background,
      backgroundElement: backgroundElement ?? this.backgroundElement,
      backgroundSelected: backgroundSelected ?? this.backgroundSelected,
      textSecondary: textSecondary ?? this.textSecondary,
      primary: primary ?? this.primary,
      accent: accent ?? this.accent,
      success: success ?? this.success,
      warning: warning ?? this.warning,
      danger: danger ?? this.danger,
      border: border ?? this.border,
      onPrimary: onPrimary ?? this.onPrimary,
      playerA: playerA ?? this.playerA,
      playerB: playerB ?? this.playerB,
    );
  }

  @override
  AppColors lerp(covariant AppColors? other, double t) {
    if (other == null) return this;
    return AppColors(
      text: Color.lerp(text, other.text, t)!,
      background: Color.lerp(background, other.background, t)!,
      backgroundElement:
          Color.lerp(backgroundElement, other.backgroundElement, t)!,
      backgroundSelected:
          Color.lerp(backgroundSelected, other.backgroundSelected, t)!,
      textSecondary: Color.lerp(textSecondary, other.textSecondary, t)!,
      primary: Color.lerp(primary, other.primary, t)!,
      accent: Color.lerp(accent, other.accent, t)!,
      success: Color.lerp(success, other.success, t)!,
      warning: Color.lerp(warning, other.warning, t)!,
      danger: Color.lerp(danger, other.danger, t)!,
      border: Color.lerp(border, other.border, t)!,
      onPrimary: Color.lerp(onPrimary, other.onPrimary, t)!,
      playerA: Color.lerp(playerA, other.playerA, t)!,
      playerB: Color.lerp(playerB, other.playerB, t)!,
    );
  }
}

/// `Spacing.three` etc. mirror the scale the React Native app used, so the
/// two builds stay visually identical while both exist.
abstract final class Spacing {
  static const double half = 2;
  static const double one = 4;
  static const double two = 8;
  static const double three = 16;
  static const double four = 24;
  static const double five = 32;
  static const double six = 64;
}

abstract final class Radii {
  static const double small = 10;
  static const double medium = 16;
  static const double large = 20;
  static const double pill = 999;
}

const double maxContentWidth = 800;

/// Hairline dividers: one physical pixel, as `StyleSheet.hairlineWidth` gave.
const double hairline = 0.5;

List<BoxShadow> cardShadow(Brightness brightness) => brightness ==
        Brightness.dark
    ? const []
    : const [
        BoxShadow(
          color: Color(0x140F172A),
          offset: Offset(0, 8),
          blurRadius: 24,
        ),
      ];

/// Named text styles matching the `ThemedText` variants.
abstract final class AppText {
  static const TextStyle title = TextStyle(
    fontSize: 40,
    height: 46 / 40,
    fontWeight: FontWeight.w700,
    letterSpacing: -1.2,
  );

  static const TextStyle subtitle = TextStyle(
    fontSize: 28,
    height: 36 / 28,
    fontWeight: FontWeight.w700,
    letterSpacing: -0.6,
  );

  static const TextStyle body = TextStyle(
    fontSize: 16,
    height: 24 / 16,
    fontWeight: FontWeight.w500,
  );

  static const TextStyle small = TextStyle(
    fontSize: 14,
    height: 20 / 14,
    fontWeight: FontWeight.w500,
  );

  static const TextStyle smallBold = TextStyle(
    fontSize: 14,
    height: 20 / 14,
    fontWeight: FontWeight.w700,
  );

  static const TextStyle caption = TextStyle(
    fontSize: 12,
    height: 16 / 12,
    fontWeight: FontWeight.w500,
    letterSpacing: 0.2,
  );
}

ThemeData buildTheme(Brightness brightness) {
  final colors = brightness == Brightness.dark ? AppColors.dark : AppColors.light;

  return ThemeData(
    brightness: brightness,
    useMaterial3: true,
    scaffoldBackgroundColor: colors.background,
    colorScheme: ColorScheme.fromSeed(
      seedColor: colors.accent,
      brightness: brightness,
      surface: colors.background,
    ),
    extensions: [colors],
    appBarTheme: AppBarTheme(
      backgroundColor: colors.background,
      foregroundColor: colors.text,
      elevation: 0,
      scrolledUnderElevation: 0,
      titleTextStyle: AppText.body.copyWith(
        color: colors.text,
        fontWeight: FontWeight.w700,
      ),
    ),
    textTheme: TextTheme(
      displayLarge: AppText.title.copyWith(color: colors.text),
      titleLarge: AppText.subtitle.copyWith(color: colors.text),
      bodyLarge: AppText.body.copyWith(color: colors.text),
      bodyMedium: AppText.small.copyWith(color: colors.text),
      labelSmall: AppText.caption.copyWith(color: colors.textSecondary),
    ),
  );
}

/// `context.colors.accent` — the Flutter equivalent of the `useTheme()` hook.
extension AppThemeContext on BuildContext {
  AppColors get colors => Theme.of(this).extension<AppColors>()!;

  bool get isDark => Theme.of(this).brightness == Brightness.dark;
}
