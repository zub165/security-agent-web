import 'package:flutter/material.dart';

const appBackground = Color(0xFF0A0E14);
const panelColor = Color(0xFF111925);
const panelRaised = Color(0xFF151F2C);
const cardBorder = Color(0xFF1E2A38);
const accentColor = Color(0xFF22D3EE);
const mutedText = Color(0xFF8B98A9);

const statusColors = <String, Color>{
  'online': Color(0xFF34D399),
  'degraded': Color(0xFFFBBF24),
  'offline': Color(0xFFF87171),
  'unknown': Color(0xFF64748B),
};

ThemeData buildSecurityTheme() {
  final scheme = ColorScheme.fromSeed(
    seedColor: accentColor,
    brightness: Brightness.dark,
  ).copyWith(
    surface: panelColor,
    primary: accentColor,
    secondary: const Color(0xFF34D399),
    error: const Color(0xFFF87171),
  );

  return ThemeData(
    useMaterial3: true,
    colorScheme: scheme,
    scaffoldBackgroundColor: appBackground,
    textTheme: const TextTheme(
      displaySmall: TextStyle(
        fontSize: 30,
        fontWeight: FontWeight.w700,
        letterSpacing: -0.6,
      ),
      titleMedium: TextStyle(fontWeight: FontWeight.w600),
      bodyMedium: TextStyle(height: 1.45),
      labelSmall: TextStyle(letterSpacing: 0.8, fontWeight: FontWeight.w600),
    ),
    snackBarTheme: const SnackBarThemeData(
      behavior: SnackBarBehavior.floating,
      backgroundColor: Color(0xFF1B2533),
      contentTextStyle: TextStyle(color: Color(0xFFE6EDF3)),
    ),
    tooltipTheme: const TooltipThemeData(waitDuration: Duration(milliseconds: 400)),
    dialogTheme: const DialogThemeData(backgroundColor: panelColor),
    sliderTheme: const SliderThemeData(
      activeTrackColor: accentColor,
      thumbColor: accentColor,
      overlayColor: Color(0x3322D3EE),
    ),
  );
}
