import 'package:flutter/material.dart';

/// As cores do app: o azul gradeado e as letras dos vídeos dele, sobre um fundo
/// marinho escuro.
abstract final class Palette {
  static const background = Color(0xFF0D1322);
  static const surface = Color(0xFF18213A);
  static const line = Color(0xFF2B3758);
  static const track = Color(0xFF111931);
  static const stage = Color(0xFF080C17);
  static const blue = Color(0xFF93C4F7);
  static const red = Color(0xFFDC2430);
  static const navy = Color(0xFF16275C);
  static const paper = Color(0xFFF3F6FC);
  static const muted = Color(0xFF9AA7C7);

  static const caption = Color(0xFFFFD23F);
  static const voice = Color(0xFF3FCF8E);
  static const voiceDark = Color(0xFF14523F);
  static const music = Color(0xFF6FA8FF);
  static const musicDark = Color(0xFF213F78);
  static const effect = Color(0xFFC79BFF);
  static const effectInk = Color(0xFF2A1247);
  static const layer = Color(0xFFFF9166);

  static ThemeData get theme {
    final scheme = ColorScheme.fromSeed(seedColor: const Color(0xFF3F6BD8), brightness: Brightness.dark).copyWith(
      primary: red, onPrimary: Colors.white, primaryContainer: const Color(0xFF7A1420), onPrimaryContainer: paper,
      secondary: blue, onSecondary: navy, secondaryContainer: const Color(0xFF2A4180), onSecondaryContainer: paper,
      tertiary: caption, onTertiary: const Color(0xFF3A2E00),
      surface: background, onSurface: paper, onSurfaceVariant: muted, outline: const Color(0xFF55617F),
      outlineVariant: line, surfaceContainerLowest: stage, surfaceContainerLow: track, surfaceContainer: surface,
      surfaceContainerHigh: surface, surfaceContainerHighest: line, error: const Color(0xFFFF8A8A));
    return ThemeData(
      colorScheme: scheme, scaffoldBackgroundColor: background, useMaterial3: true,
      appBarTheme: const AppBarTheme(backgroundColor: background, foregroundColor: paper, scrolledUnderElevation: 0),
      // O vermelho em letra fina fica ruim de ler no fundo escuro.
      textButtonTheme: TextButtonThemeData(style: TextButton.styleFrom(foregroundColor: blue)),
      outlinedButtonTheme: OutlinedButtonThemeData(style: OutlinedButton.styleFrom(foregroundColor: blue)),
      progressIndicatorTheme: const ProgressIndicatorThemeData(color: red, linearTrackColor: line),
    );
  }
}
