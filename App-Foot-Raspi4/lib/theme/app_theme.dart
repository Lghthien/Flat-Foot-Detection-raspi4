import 'package:flutter/material.dart';

/// Colours shared with the Pi FootScan web page.
class AppColors {
  static const Color canvas = Color(0xFFF6F8F7);
  static const Color surface = Colors.white;
  static const Color surfaceAlt = Color(0xFFFBFCFB);
  static const Color line = Color(0xFFE4EAE6);
  static const Color ink = Color(0xFF17231F);
  static const Color muted = Color(0xFF74807A);
  static const Color green = Color(0xFF237B61);
  static const Color greenDark = Color(0xFF175C49);
  static const Color mint = Color(0xFFEAF5EF);
  static const Color danger = Color(0xFFB42318);
  static const Color dangerBg = Color(0xFFFEF3F2);
  static const Color warn = Color(0xFF9A5B00);
  static const Color warnBg = Color(0xFFFFF8E6);
  static const Color preview = Color(0xFF101614);

  /// Verdict colours: high arch, normal, flat foot.
  static const Color high = Color(0xFFD97706);
  static const Color normal = Color(0xFF12A150);
  static const Color flat = Color(0xFFD92D20);

  static Color verdict(String? code) => switch (code) {
    'high' => high,
    'normal' => normal,
    'flat' => flat,
    _ => muted,
  };
}

class AppTheme {
  static ThemeData get light {
    final scheme = ColorScheme.fromSeed(
      seedColor: AppColors.green,
      primary: AppColors.green,
      surface: AppColors.surface,
      error: AppColors.danger,
    );
    final rounded = RoundedRectangleBorder(
      borderRadius: BorderRadius.circular(12),
    );
    return ThemeData(
      useMaterial3: true,
      colorScheme: scheme,
      scaffoldBackgroundColor: AppColors.canvas,
      appBarTheme: const AppBarTheme(
        backgroundColor: AppColors.surface,
        foregroundColor: AppColors.ink,
        surfaceTintColor: Colors.transparent,
        elevation: 0,
        scrolledUnderElevation: 0.5,
        centerTitle: false,
        titleTextStyle: TextStyle(
          fontSize: 19,
          fontWeight: FontWeight.w800,
          color: AppColors.ink,
          letterSpacing: -0.3,
        ),
      ),
      cardTheme: CardThemeData(
        color: AppColors.surface,
        surfaceTintColor: Colors.transparent,
        elevation: 0,
        margin: EdgeInsets.zero,
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(20),
          side: const BorderSide(color: AppColors.line),
        ),
      ),
      filledButtonTheme: FilledButtonThemeData(
        style: FilledButton.styleFrom(
          backgroundColor: AppColors.green,
          foregroundColor: Colors.white,
          minimumSize: const Size(0, 46),
          padding: const EdgeInsets.symmetric(horizontal: 18, vertical: 12),
          shape: rounded,
          textStyle: const TextStyle(fontSize: 15, fontWeight: FontWeight.w700),
        ),
      ),
      outlinedButtonTheme: OutlinedButtonThemeData(
        style: OutlinedButton.styleFrom(
          foregroundColor: AppColors.ink,
          minimumSize: const Size(0, 46),
          side: const BorderSide(color: AppColors.line),
          padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 12),
          shape: rounded,
          textStyle: const TextStyle(fontSize: 14, fontWeight: FontWeight.w600),
        ),
      ),
      inputDecorationTheme: InputDecorationTheme(
        filled: true,
        fillColor: AppColors.surface,
        border: OutlineInputBorder(
          borderRadius: BorderRadius.circular(12),
          borderSide: const BorderSide(color: AppColors.line),
        ),
        enabledBorder: OutlineInputBorder(
          borderRadius: BorderRadius.circular(12),
          borderSide: const BorderSide(color: AppColors.line),
        ),
        focusedBorder: OutlineInputBorder(
          borderRadius: BorderRadius.circular(12),
          borderSide: const BorderSide(color: AppColors.green, width: 2),
        ),
      ),
      dividerTheme: const DividerThemeData(color: AppColors.line, space: 1),
    );
  }
}
