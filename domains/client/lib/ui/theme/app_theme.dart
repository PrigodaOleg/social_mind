/// Общая палитра и темы приложения в стиле таймлайна (Structured/Linear):
/// нейтральные поверхности, тонкие рамки вместо теней, фиолетовый акцент.
///
/// Источник правды — [TimelinePalette] (переехал из life_timeline_screen.dart):
/// канва таймлайна читает его напрямую, остальные экраны получают те же
/// токены через `AppTheme.light()` / `AppTheme.dark()` в MaterialApp
/// (app.dart, themeMode: system — тёмная тема включается по системе).
library;

import 'package:flutter/material.dart';

/// Палитра и рамки в стиле Structured (Linear-like): без сиреневой
/// тонировки Material и без теней - только тонкие рамки.
class TimelinePalette {
  const TimelinePalette({
    required this.background,
    required this.card,
    required this.border,
    required this.textPrimary,
    required this.textSecondary,
    required this.chipBg,
  });

  final Color background;
  final Color card;
  final Color border;
  final Color textPrimary;
  final Color textSecondary;
  final Color chipBg;

  /// Акцент приложения (кнопки, выделение, активные точки).
  static const Color accent = Color(0xFF7C5CFF);

  /// Цвет ошибки (совпадает с акцентной точкой «!» таймлайна).
  static const Color error = Color(0xFFFF375F);

  /// Статусные цвета человека (нить/капсулы/ось): индиго — сон,
  /// изумруд — бодрость, янтарь — голод, коралл — усталость.
  static const Color statusSleep = Color(0xFF5C6BC0);
  static const Color statusAwake = Color(0xFF30D158);
  static const Color statusHunger = Color(0xFFFF9F0A);
  static const Color statusFatigue = Color(0xFFFF7043);

  static TimelinePalette of(Brightness brightness) =>
      brightness == Brightness.dark
          ? const TimelinePalette(
              background: Color(0xFF111215),
              card: Color(0xFF1A1C22),
              border: Color(0x14FFFFFF), // white 8%
              textPrimary: Color(0xFFF5F5F7),
              textSecondary: Color(0xFF9BA0AA),
              chipBg: Color(0xFF22252D),
            )
          : const TimelinePalette(
              background: Color(0xFFF6F7F9),
              card: Color(0xFFFFFFFF),
              border: Color(0x14000000), // black 8%
              textPrimary: Color(0xFF1C1E22),
              textSecondary: Color(0xFF7A8090),
              chipBg: Color(0xFFEEF0F4),
            );
}

/// Темы MaterialApp в стиле таймлайна: нейтральные поверхности из
/// [TimelinePalette] вместо сиреневого `ColorScheme.fromSeed`, плоские
/// AppBar, шторки радиусом 20, тонкие рамки вместо теней.
class AppTheme {
  AppTheme._();

  static ThemeData light() => _build(Brightness.light);

  static ThemeData dark() => _build(Brightness.dark);

  static ThemeData _build(Brightness brightness) {
    final p = TimelinePalette.of(brightness);
    final scheme = ColorScheme.fromSeed(
      seedColor: TimelinePalette.accent,
      brightness: brightness,
    ).copyWith(
      primary: TimelinePalette.accent,
      onPrimary: Colors.white,
      secondary: TimelinePalette.accent,
      onSecondary: Colors.white,
      surface: p.card,
      onSurface: p.textPrimary,
      onSurfaceVariant: p.textSecondary,
      surfaceContainerLowest: p.background,
      surfaceContainerLow: p.card,
      surfaceContainer: p.card,
      surfaceContainerHigh: p.chipBg,
      surfaceContainerHighest: p.chipBg,
      surfaceTint: Colors.transparent,
      outline: p.border,
      outlineVariant: p.border,
      error: TimelinePalette.error,
    );
    return ThemeData(
      useMaterial3: true,
      colorScheme: scheme,
      scaffoldBackgroundColor: p.background,
      canvasColor: p.background,
      cardColor: p.card,
      dividerColor: p.border,
      appBarTheme: AppBarTheme(
        backgroundColor: p.background,
        foregroundColor: p.textPrimary,
        elevation: 0,
        scrolledUnderElevation: 0,
        titleTextStyle: TextStyle(
          color: p.textPrimary,
          fontSize: 17,
          fontWeight: FontWeight.w600,
        ),
      ),
      cardTheme: CardThemeData(
        color: p.card,
        elevation: 0,
        surfaceTintColor: Colors.transparent,
        margin: EdgeInsets.zero,
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(14),
          side: BorderSide(color: p.border),
        ),
      ),
      listTileTheme: ListTileThemeData(
        iconColor: p.textSecondary,
        titleTextStyle: TextStyle(
          color: p.textPrimary,
          fontSize: 15,
          fontWeight: FontWeight.w600,
        ),
        subtitleTextStyle: TextStyle(
          color: p.textSecondary,
          fontSize: 12,
        ),
      ),
      iconTheme: IconThemeData(color: p.textPrimary),
      floatingActionButtonTheme: FloatingActionButtonThemeData(
        backgroundColor: TimelinePalette.accent,
        foregroundColor: Colors.white,
        elevation: 0,
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(16)),
      ),
      bottomSheetTheme: BottomSheetThemeData(
        backgroundColor: p.card,
        modalBackgroundColor: p.card,
        surfaceTintColor: Colors.transparent,
        shape: const RoundedRectangleBorder(
          borderRadius: BorderRadius.vertical(top: Radius.circular(20)),
        ),
      ),
      dialogTheme: DialogThemeData(
        backgroundColor: p.card,
        surfaceTintColor: Colors.transparent,
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(20)),
        titleTextStyle: TextStyle(
          color: p.textPrimary,
          fontSize: 17,
          fontWeight: FontWeight.w600,
        ),
        contentTextStyle: TextStyle(color: p.textSecondary, fontSize: 14),
      ),
      chipTheme: ChipThemeData(
        backgroundColor: p.chipBg,
        side: BorderSide(color: p.border),
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(8)),
        labelStyle: TextStyle(color: p.textPrimary),
      ),
      inputDecorationTheme: InputDecorationTheme(
        filled: true,
        fillColor: p.chipBg,
        border: OutlineInputBorder(
          borderRadius: BorderRadius.circular(12),
          borderSide: BorderSide(color: p.border),
        ),
        enabledBorder: OutlineInputBorder(
          borderRadius: BorderRadius.circular(12),
          borderSide: BorderSide(color: p.border),
        ),
        focusedBorder: const OutlineInputBorder(
          borderRadius: BorderRadius.all(Radius.circular(12)),
          borderSide: BorderSide(color: TimelinePalette.accent, width: 1.4),
        ),
      ),
      snackBarTheme: const SnackBarThemeData(behavior: SnackBarBehavior.floating),
    );
  }
}
