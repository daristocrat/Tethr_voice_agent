import 'package:flutter/material.dart';
import 'package:google_fonts/google_fonts.dart';

/// Design tokens from the Tethr AI Interface design (warm-black & orange-red).
class TethrColors {
  static const bg = Color(0xFF100C0A);
  static const bgDeep = Color(0xFF141110);
  static const headerTop = Color(0xFF1C1411);
  static const headerBottom = Color(0xFF140F0C);

  static const brandOrange = Color(0xFFFF7A32);
  static const brandRed = Color(0xFFF0261C);
  static const accent = Color(0xFFFF7A45);
  static const orbLight = Color(0xFFFFC08A);
  static const orbMid = Color(0xFFFF6A2C);
  static const orbDeep = Color(0xFFE0201A);

  static const textPrimary = Color(0xFFF4EEE7);
  static const textBody = Color(0xFFEDE4DA);
  static const textSecondary = Color(0xFF9C8F84);
  static const textHint = Color(0xFF8A7D72);
  static const textFaint = Color(0xFF7A6E63);

  static const brandGradient = LinearGradient(
    begin: Alignment.topLeft,
    end: Alignment.bottomRight,
    colors: [brandOrange, brandRed],
  );

  static Color surface(double opacity) => Colors.white.withValues(alpha: opacity);
  static Color border([double opacity = .08]) => Colors.white.withValues(alpha: opacity);
  static Color orangeBorder([double opacity = .14]) =>
      const Color(0xFFFF965A).withValues(alpha: opacity);
}

ThemeData tethrTheme() {
  final base = ThemeData(brightness: Brightness.dark, useMaterial3: true);
  return base.copyWith(
    scaffoldBackgroundColor: TethrColors.bg,
    textTheme: GoogleFonts.poppinsTextTheme(base.textTheme).apply(
      bodyColor: TethrColors.textBody,
      displayColor: TethrColors.textPrimary,
    ),
    colorScheme: base.colorScheme.copyWith(
      primary: TethrColors.brandOrange,
      secondary: TethrColors.brandRed,
      surface: TethrColors.bg,
    ),
  );
}
