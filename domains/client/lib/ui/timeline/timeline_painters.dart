/// Painters таймлайна Life & Energy в стиле Structured/Linear.
///
/// Геометрия канвы (слева направо):
///   0..52    - колонка времени (часы 08:00, табличные цифры);
///   x = 58   - вертикальная «ось жизни» (2px), цвет = уровень энергии;
///   x >= 64  - фоновые заливки и часовые линии (строго правее колонки);
///   82..W-16 - контентная область: prep-буферы, карточки, smart-окна.
///
/// Все painter'ы явно задают PaintingStyle: stroke для линий, fill для
/// заливок - никаких дефолтных блобов.
library;

import 'dart:ui' show FontFeature;

import 'package:flutter/material.dart';

import 'package:closers/repository/models/models.dart';
import 'package:closers/timeline/graph_resolver.dart';
import 'package:closers/timeline/schedule_engine.dart';

/// Геометрические константы канвы таймлайна.
abstract final class TimelineGeometry {
  /// Ширина колонки времени (часовые подписи).
  static const double timeColWidth = 52;

  /// X вертикальной оси жизни.
  static const double axisX = 58;

  /// Левая граница фоновых слоёв (строго правее колонки времени).
  static const double bgLeft = 64;

  /// Левая граница контента (карточки, окна).
  static const double contentLeft = 82;

  /// Правый отступ контента.
  static const double contentRight = 16;

  /// Размер круглого бейджа события на оси.
  static const double badgeSize = 32;
}

/// Пересчёт времени в пиксели по вертикальной шкале.
double timeToY(DateTime dayStart, DateTime time, double pxPerHour) =>
    time.difference(dayStart).inMinutes / 60.0 * pxPerHour;

/// Энергия слота 0..1: scoreDelta -0.3..+0.3 -> 0..1.
double energyOf(TimelineSlot slot) =>
    (0.55 + slot.scoreDelta * 1.5).clamp(0.0, 1.0);

/// Цвет энергии: оранжевый (спад) -> зелёный (подъём).
Color energyColor(double energy) => Color.lerp(
      const Color(0xFFFF9F0A),
      const Color(0xFF30D158),
      energy.clamp(0.0, 1.0),
    )!;

/// Фоновая подложка энергии дня: мягкие горизонтальные полосы от x = 64.
class EnergyBackgroundPainter extends CustomPainter {
  EnergyBackgroundPainter({
    required this.dayStart,
    required this.pxPerHour,
    required this.slots,
    required this.borderColor,
  });

  final DateTime dayStart;
  final double pxPerHour;
  final List<TimelineSlot> slots;
  final Color borderColor;

  @override
  void paint(Canvas canvas, Size size) {
    if (slots.isEmpty) return;
    final left = TimelineGeometry.bgLeft;
    final width = size.width - left;
    if (width <= 0) return;
    final slotHeight = pxPerHour * 15 / 60;
    final fill = Paint()..style = PaintingStyle.fill;

    for (final slot in slots) {
      final top = timeToY(dayStart, slot.range.start, pxPerHour);
      if (slot.busy) {
        // Занятые слоты не тонируем: карточки несут свой цвет.
        continue;
      }
      final energy = energyOf(slot);
      // Достаточно заметно для «высокой энергии», тихо для обычных окон.
      final alpha = 0.05 + energy * 0.10;
      fill.color = energyColor(energy).withValues(alpha: alpha);
      canvas.drawRect(Rect.fromLTWH(left, top, width, slotHeight + 0.5), fill);
    }
  }

  @override
  bool shouldRepaint(EnergyBackgroundPainter oldDelegate) =>
      dayStart != oldDelegate.dayStart ||
      pxPerHour != oldDelegate.pxPerHour ||
      !identical(slots, oldDelegate.slots);
}

/// Часовые линии (stroke от x = 64) и подписи колонки времени с табличными
/// цифрами.
class HoursPainter extends CustomPainter {
  HoursPainter({
    required this.dayStart,
    required this.pxPerHour,
    required this.lineColor,
    required this.labelColor,
  });

  final DateTime dayStart;
  final double pxPerHour;
  final Color lineColor;
  final Color labelColor;

  @override
  void paint(Canvas canvas, Size size) {
    final line = Paint()
      ..style = PaintingStyle.stroke
      ..strokeWidth = 1
      ..color = lineColor;

    final textPainter = TextPainter(textDirection: TextDirection.ltr);

    for (var hour = 0; hour <= 24; hour++) {
      final y = hour * pxPerHour;
      if (hour > 0 && hour < 24) {
        canvas.drawLine(
          Offset(TimelineGeometry.bgLeft, y),
          Offset(size.width, y),
          line,
        );
      }
      if (hour == 24) break;
      textPainter.text = TextSpan(
        text: '${hour.toString().padLeft(2, '0')}:00',
        style: TextStyle(
          fontSize: 11,
          color: labelColor,
          fontFeatures: const [FontFeature.tabularFigures()],
        ),
      );
      textPainter.layout();
      textPainter.paint(canvas, Offset(0, y - 7));
    }
  }

  @override
  bool shouldRepaint(HoursPainter oldDelegate) =>
      pxPerHour != oldDelegate.pxPerHour ||
      dayStart != oldDelegate.dayStart ||
      lineColor != oldDelegate.lineColor ||
      labelColor != oldDelegate.labelColor;
}

/// Вертикальная «ось жизни»: линия 2px на x = 58, цвет плавно меняется
/// от уровня энергии в течение суток (шейдер с часовыми стопами).
class LifeAxisPainter extends CustomPainter {
  LifeAxisPainter({
    required this.dayStart,
    required this.pxPerHour,
    required this.slots,
  });

  final DateTime dayStart;
  final double pxPerHour;
  final List<TimelineSlot> slots;

  @override
  void paint(Canvas canvas, Size size) {
    if (slots.isEmpty) return;
    const x = TimelineGeometry.axisX - 1;
    final height = 24 * pxPerHour;

    // Цвет на каждый час: берём энергию первого слота часа.
    final colors = <Color>[];
    for (var hour = 0; hour < 24; hour++) {
      final slotIndex = hour * 4;
      final slot = slotIndex < slots.length ? slots[slotIndex] : null;
      colors.add(
        slot == null
            ? const Color(0xFF8E8E93)
            : energyColor(energyOf(slot)),
      );
    }

    final paint = Paint()
      ..style = PaintingStyle.stroke
      ..strokeWidth = 2
      ..strokeCap = StrokeCap.round
      ..shader = LinearGradient(
        begin: Alignment.topCenter,
        end: Alignment.bottomCenter,
        colors: [colors.first, ...colors, colors.first],
        stops: [
          0.0,
          for (var i = 0; i < colors.length; i++) (i + 0.5) / 24,
          1.0,
        ],
      ).createShader(Rect.fromLTWH(x, 0, 2, height));

    canvas.drawLine(
      Offset(TimelineGeometry.axisX, 0),
      Offset(TimelineGeometry.axisX, height),
      paint,
    );
  }

  @override
  bool shouldRepaint(LifeAxisPainter oldDelegate) =>
      pxPerHour != oldDelegate.pxPerHour ||
      dayStart != oldDelegate.dayStart ||
      !identical(slots, oldDelegate.slots);
}

/// Пунктирная рамка (prep-буферы, тихие плашки).
class DashedBorderPainter extends CustomPainter {
  DashedBorderPainter({required this.color, this.radius = 14});

  final Color color;
  final double radius;

  @override
  void paint(Canvas canvas, Size size) {
    final rrect = RRect.fromRectAndRadius(
      Offset.zero & size,
      Radius.circular(radius),
    );
    final path = Path()..addRRect(rrect);
    final paint = Paint()
      ..style = PaintingStyle.stroke
      ..strokeWidth = 1.2
      ..color = color;

    const dashLen = 5.0;
    const gapLen = 4.0;
    for (final metric in path.computeMetrics()) {
      var dist = 0.0;
      while (dist < metric.length) {
        final next = (dist + dashLen).clamp(0.0, metric.length);
        canvas.drawPath(metric.extractPath(dist, next), paint);
        dist = next + gapLen;
      }
    }
  }

  @override
  bool shouldRepaint(DashedBorderPainter oldDelegate) =>
      color != oldDelegate.color || radius != oldDelegate.radius;
}

/// Диагональная штриховка: зона сна и замаскированные (приватные) слоты.
/// Тонкие линии 45°, альфа задаётся цветом.
class DiagonalHatchPainter extends CustomPainter {
  DiagonalHatchPainter({required this.color, this.gap = 7, this.radius = 16});

  final Color color;
  final double gap;
  final double radius;

  @override
  void paint(Canvas canvas, Size size) {
    final rrect = RRect.fromRectAndRadius(
      Offset.zero & size,
      Radius.circular(radius),
    );
    canvas.save();
    canvas.clipRRect(rrect);
    final paint = Paint()
      ..style = PaintingStyle.stroke
      ..strokeWidth = 1.1
      ..color = color;
    // Линии 45°: смещаемся по горизонтали, рисуем диагональ через весь rect
    // с запасом по высоте.
    final maxY = size.height + size.width;
    for (var x = -size.height; x < size.width; x += gap) {
      canvas.drawLine(Offset(x, 0), Offset(x + maxY, maxY), paint);
    }
    canvas.restore();
  }

  @override
  bool shouldRepaint(DiagonalHatchPainter oldDelegate) =>
      color != oldDelegate.color || gap != oldDelegate.gap || radius != oldDelegate.radius;
}

/// Зона сна: мягкая диагональная штриховка индиго на всю ширину контента.
class SleepZonePainter extends CustomPainter {
  SleepZonePainter({required this.color});

  final Color color;

  @override
  void paint(Canvas canvas, Size size) {
    DiagonalHatchPainter(
      color: color,
      gap: 10,
      radius: 18,
    ).paint(canvas, size);
    final line = Paint()
      ..style = PaintingStyle.stroke
      ..strokeWidth = 1
      ..color = color.withValues(alpha: 0.35);
    canvas.drawRRect(
      RRect.fromRectAndRadius(Offset.zero & size, const Radius.circular(18)),
      line,
    );
  }

  @override
  bool shouldRepaint(SleepZonePainter oldDelegate) => color != oldDelegate.color;
}

/// Один сегмент градиента нити участника: час -> цвет.
class ThreadStop {
  const ThreadStop(this.hour, this.color);

  /// Час дня 0..24 (верхняя граница сегмента).
  final int hour;
  final Color color;
}

/// Вертикальная нить участника: узкая колонка с `LinearGradient` по 24 часам
/// (динамические stops из ContextStateNode), поверх - капсулы занятости
/// (width 6px), у маскированных слотов капсула со штриховкой.
class ParticipantThreadPainter extends CustomPainter {
  ParticipantThreadPainter({
    required this.dayStart,
    required this.pxPerHour,
    required this.stops,
    required this.capsules,
    this.hatchColor,
  });

  final DateTime dayStart;
  final double pxPerHour;

  /// Остановки градиента по часам; последний hour=24 завершает сутки.
  final List<ThreadStop> stops;

  /// Капсулы занятости: интервал + цвет; маскированные рисуются штриховкой,
  /// если задан [hatchColor].
  final List<(TimeRange, Color, bool masked)> capsules;
  final Color? hatchColor;

  @override
  void paint(Canvas canvas, Size size) {
    final height = 24 * pxPerHour;
    if (stops.length >= 2) {
      final colors = stops.map((s) => s.color).toList();
      final span = stops.last.hour - stops.first.hour;
      final gradientStops = <double>[
        for (final s in stops)
          span <= 0 ? 0.0 : ((s.hour - stops.first.hour) / span).clamp(0.0, 1.0),
      ];
      final paint = Paint()
        ..style = PaintingStyle.fill
        ..shader = LinearGradient(
          begin: Alignment.topCenter,
          end: Alignment.bottomCenter,
          colors: colors,
          stops: gradientStops,
        ).createShader(Rect.fromLTWH(0, 0, 3, height));
      canvas.drawRRect(
        RRect.fromRectAndRadius(
          Rect.fromLTWH(0, 0, 3, height),
          const Radius.circular(2),
        ),
        paint,
      );
    }

    // Капсулы занятости поверх нити.
    final capsule = Paint()..style = PaintingStyle.fill;
    for (final (range, color, masked) in capsules) {
      final top = timeToY(dayStart, range.start, pxPerHour);
      final bottom = timeToY(dayStart, range.end, pxPerHour);
      final rect = Rect.fromLTWH(-1.5, top, 6, (bottom - top).clamp(4.0, double.infinity));
      capsule.color = masked ? color.withValues(alpha: 0.25) : color;
      canvas.drawRRect(
        RRect.fromRectAndRadius(rect, const Radius.circular(3)),
        capsule,
      );
      if (masked && hatchColor != null) {
        DiagonalHatchPainter(
          color: hatchColor!,
          gap: 5,
          radius: 3,
        ).paint(canvas, rect.size);
      }
    }
  }

  @override
  bool shouldRepaint(ParticipantThreadPainter oldDelegate) =>
      pxPerHour != oldDelegate.pxPerHour ||
      dayStart != oldDelegate.dayStart ||
      !identical(stops, oldDelegate.stops) ||
      !identical(capsules, oldDelegate.capsules);
}

/// Ссылка на ноду для позиционирования карточек/бейджей.
class TimelineEntry {
  TimelineEntry({required this.node, required this.domainColor});

  final SchedulableRef node;
  final Color domainColor;
}

/// Выбор домена для ноды: первый домен, чей children содержит модель.
Color domainColorFor(
  Model model,
  Map<String, Domain> domainsById,
  Color fallback,
) {
  for (final domain in domainsById.values) {
    if (domain.children.containsKey(model.id)) return domainColor(domain.id);
  }
  return fallback;
}

/// Стабильные цвета доменов по id (палитра Linear-ish).
Color domainColor(String domainId) {
  const palette = [
    Color(0xFF30D158), // зелёный
    Color(0xFF7C5CFF), // фиолетовый
    Color(0xFFFF9F0A), // оранжевый
    Color(0xFF64D2FF), // голубой
    Color(0xFFFF375F), // розовый
  ];
  var hash = 0;
  for (final code in domainId.codeUnits) {
    hash = (hash * 31 + code) & 0x7fffffff;
  }
  return palette[hash % palette.length];
}

/// Иконка бейджа события по смыслу (seed-заголовки + общий fallback).
IconData badgeIconFor(Model model) {
  final title = model.title.toLowerCase();
  if (title.contains('спорт') || title.contains('зал') || title.contains('gym')) {
    return Icons.fitness_center;
  }
  if (title.contains('репетиц') || title.contains('музык') || title.contains('band')) {
    return Icons.music_note;
  }
  if (title.contains('ужин') || title.contains('обед') || title.contains('обед') || title.contains('кухн')) {
    return Icons.dinner_dining;
  }
  if (title.contains('стендап') || title.contains('встреча') || title.contains('митинг')) {
    return Icons.groups_2;
  }
  if (title.contains('врач') || title.contains('клиник')) {
    return Icons.medical_services_outlined;
  }
  return Icons.event_outlined;
}
