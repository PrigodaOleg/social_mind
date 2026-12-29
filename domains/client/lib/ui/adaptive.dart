/// Точки адаптивной раскладки (RFC #191, этап 1): окно/экран делится на
/// три слота — телефон, планшет, десктоп. Слот выбирается по ширине
/// через [LayoutBuilder] в тех местах, где раскладка ветвится
/// (каркас [AppShell], «Сводка» [HomePage]); значения — dp логических
/// пикселей, как в Material-гайдах (window class breakpoints).
library;

import 'package:flutter/material.dart';

/// Слот адаптивной раскладки.
enum AdaptiveSlot {
  /// Телефон (< 600dp): нижний бар, секции «Сводки» столбцом.
  compact,

  /// Планшет/узкое окно (600–1024dp): нижний бар, «Сводка» — бенто
  /// (секции сеткой 2 колонки).
  medium,

  /// Десктоп (> 1024dp): NavigationRail, «Сводка» — бенто с плитками
  /// групп сеткой 2 колонки.
  expanded,
}

/// Границы слотов. Граница принадлежит верхнему слоту: 600dp — уже
/// medium, 1024dp — уже expanded (сравнение `width < граница`).
class AdaptiveBreakpoints {
  AdaptiveBreakpoints._();

  /// Нижняя граница medium (планшет/узкое окно).
  static const double medium = 600;

  /// Нижняя граница expanded (десктоп).
  static const double expanded = 1024;

  /// Слот по ширине. На входе — ширина из `LayoutBuilder` (constraints
  /// каркаса/страницы), а не `MediaQuery`: раскладка должна следовать за
  /// окном (desktop-ресайз), а не только за экраном устройства.
  static AdaptiveSlot of(double width) {
    if (width < medium) return AdaptiveSlot.compact;
    if (width < expanded) return AdaptiveSlot.medium;
    return AdaptiveSlot.expanded;
  }
}
