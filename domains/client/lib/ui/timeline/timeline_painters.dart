/// Кастомные painters таймлайна Life & Energy. Каждый painter рисует один
/// слой канвы и знает только capability-типы моделей (Schedulable,
/// ContextStateNode) и value-объекты - не конкретные классы UI.
library;

import 'package:flutter/material.dart';

import 'package:closers/repository/models/models.dart';
import 'package:closers/timeline/graph_resolver.dart';
import 'package:closers/timeline/schedule_engine.dart';

/// Пересчёт времени в пиксели по вертикальной шкале.
double timeToY(DateTime dayStart, DateTime time, double pxPerHour) =>
    time.difference(dayStart).inMinutes / 60.0 * pxPerHour;

/// Градиент энергии дня: фон канвы, собранный из scoreDelta слотов.
/// Зелёное/тёплое - энергия есть, серое/красноватое - спад.
class EnergyGradientPainter extends CustomPainter {
  EnergyGradientPainter({
    required this.dayStart,
    required this.pxPerHour,
    required this.slots,
    required this.colorScheme,
  });

  final DateTime dayStart;
  final double pxPerHour;
  final List<TimelineSlot> slots;
  final ColorScheme colorScheme;

  @override
  void paint(Canvas canvas, Size size) {
    if (slots.isEmpty) return;
    final slotHeight = pxPerHour * 15 / 60;
    final paint = Paint();

    for (final slot in slots) {
      final top = timeToY(dayStart, slot.range.start, pxPerHour);
      // Нормализуем score: -1..0 -> тёплый спад, 0..1 -> бодрость.
      final score = slot.scoreDelta.clamp(-1.0, 1.0);
      final Color color;
      if (slot.busy) {
        color = colorScheme.primary.withOpacity(0.18);
      } else if (score >= 0) {
        color = Colors.teal.withOpacity(0.06 + score * 0.14);
      } else {
        color = Colors.deepOrange.withOpacity(0.04 + score.abs() * 0.12);
      }
      paint.color = color;
      canvas.drawRect(
        Rect.fromLTWH(0, top, size.width, slotHeight + 0.5),
        paint,
      );
    }
  }

  @override
  bool shouldRepaint(EnergyGradientPainter oldDelegate) =>
      dayStart != oldDelegate.dayStart ||
      pxPerHour != oldDelegate.pxPerHour ||
      !identical(slots, oldDelegate.slots);
}

/// Подсветка «умных» свободных окон (smart gaps), рекомендованных движком.
class SmartGapPainter extends CustomPainter {
  SmartGapPainter({
    required this.dayStart,
    required this.pxPerHour,
    required this.gaps,
    required this.colorScheme,
  });

  final DateTime dayStart;
  final double pxPerHour;
  final List<TimeRange> gaps;
  final ColorScheme colorScheme;

  @override
  void paint(Canvas canvas, Size size) {
    final paint = Paint()
      ..color = colorScheme.primary.withOpacity(0.07)
      ..style = PaintingStyle.fill;
    final border = Paint()
      ..color = colorScheme.primary.withOpacity(0.25)
      ..style = PaintingStyle.stroke
      ..strokeWidth = 1;

    for (final gap in gaps) {
      final top = timeToY(dayStart, gap.start, pxPerHour);
      final bottom = timeToY(dayStart, gap.end, pxPerHour);
      final rect = Rect.fromLTWH(6, top + 2, size.width - 12, bottom - top - 4);
      final rrect = RRect.fromRectAndRadius(rect, const Radius.circular(8));
      canvas.drawRRect(rrect, paint);
      canvas.drawRRect(rrect, border);
    }
  }

  @override
  bool shouldRepaint(SmartGapPainter oldDelegate) =>
      dayStart != oldDelegate.dayStart ||
      pxPerHour != oldDelegate.pxPerHour ||
      !identical(gaps, oldDelegate.gaps);
}

/// Prep-буферы: полоса «сборы/дорога» перед событием + recovery после.
class PrepBufferPainter extends CustomPainter {
  PrepBufferPainter({
    required this.dayStart,
    required this.pxPerHour,
    required this.nodes,
    required this.colorScheme,
  });

  final DateTime dayStart;
  final double pxPerHour;
  final List<SchedulableRef> nodes;
  final ColorScheme colorScheme;

  @override
  void paint(Canvas canvas, Size size) {
    final prepPaint = Paint()..color = colorScheme.tertiary.withOpacity(0.35);
    final recoveryPaint = Paint()
      ..color = colorScheme.secondary.withOpacity(0.25);

    for (final node in nodes) {
      final tr = node.timeRange;
      if (tr == null) continue;
      final eventTop = timeToY(dayStart, tr.start, pxPerHour);
      final eventBottom = timeToY(dayStart, tr.end, pxPerHour);

      final prep = node.prepBuffer;
      if (prep != null && prep.duration > Duration.zero) {
        final prepBottom = eventTop;
        final prepTop = prepBottom -
            prep.duration.inMinutes / 60.0 * pxPerHour;
        // Скруглённая полоса «сборы» с иконкой-меткой маршрута.
        final rect = Rect.fromLTWH(
            size.width - 10, prepTop, 6, prepBottom - prepTop);
        canvas.drawRRect(
          RRect.fromRectAndRadius(rect, const Radius.circular(3)),
          prepPaint,
        );
        if (prep.hasRoute) {
          // Точка-метка маршрута.
          canvas.drawCircle(
            Offset(size.width - 7, (prepTop + prepBottom) / 2),
            2.5,
            Paint()..color = colorScheme.tertiary,
          );
        }
      }

      if (node.recoveryDuration > Duration.zero) {
        final recTop = eventBottom;
        final recBottom =
            recTop + node.recoveryDuration.inMinutes / 60.0 * pxPerHour;
        final rect = Rect.fromLTWH(
            size.width - 10, recTop, 6, recBottom - recTop);
        canvas.drawRRect(
          RRect.fromRectAndRadius(rect, const Radius.circular(3)),
          recoveryPaint,
        );
      }
    }
  }

  @override
  bool shouldRepaint(PrepBufferPainter oldDelegate) =>
      dayStart != oldDelegate.dayStart ||
      pxPerHour != oldDelegate.pxPerHour ||
      !identical(nodes, oldDelegate.nodes);
}

/// Нити настроений: горизонтальные «нити» интенсивности состояний участников,
/// тянутся слева направо через занятые слоты.
class MoodThreadsPainter extends CustomPainter {
  MoodThreadsPainter({
    required this.dayStart,
    required this.pxPerHour,
    required this.states,
    required this.colorScheme,
  });

  final DateTime dayStart;
  final double pxPerHour;
  final List<ContextStateNode> states;
  final ColorScheme colorScheme;

  @override
  void paint(Canvas canvas, Size size) {
    var threadIndex = 0;
    for (final state in states) {
      if (state is! MoodState && state is! FatigueState) continue;
      final hint = state.visualHint;
      final paint = Paint()
        ..color = Color(hint.argb).withOpacity(0.55)
        ..strokeWidth = 2
        ..strokeCap = StrokeCap.round;

      DateTime? from = state.validRange?.start;
      DateTime? to = state.validRange?.end;
      final top = timeToY(dayStart, from ?? dayStart, pxPerHour);
      final bottom = timeToY(
          dayStart, to ?? dayStart.add(const Duration(days: 1)), pxPerHour);
      final y = top.clamp(0.0, size.height).toDouble();
      final yEnd = bottom.clamp(0.0, size.height).toDouble();

      final path = Path()
        ..moveTo(0, y)
        // Лёгкая волна - «нить настроения».
        ..cubicTo(
          size.width * 0.3, y - 3,
          size.width * 0.7, yEnd + 3,
          size.width, yEnd,
        );
      canvas.drawPath(path, paint);

      // Точка интенсивности в начале нити.
      canvas.drawCircle(
        Offset(4 + threadIndex * 4, y),
        2 + state.intensity * 2,
        Paint()..color = Color(hint.argb),
      );
      threadIndex++;
      from = null;
      to = null;
    }
  }

  @override
  bool shouldRepaint(MoodThreadsPainter oldDelegate) =>
      dayStart != oldDelegate.dayStart ||
      pxPerHour != oldDelegate.pxPerHour ||
      !identical(states, oldDelegate.states);
}

/// Карточки событий/задач поверх канвы (не painter - обычный стек виджетов,
/// но helper позиционирования используется экраном).
Rect cardRect(
  DateTime dayStart,
  SchedulableRef node,
  double pxPerHour,
  double left,
  double width,
) {
  final tr = node.timeRange;
  if (tr == null) return Rect.zero;
  final top = timeToY(dayStart, tr.start, pxPerHour);
  final bottom = timeToY(dayStart, tr.end, pxPerHour);
  return Rect.fromLTWH(left, top, width, (bottom - top).clamp(24.0, double.infinity));
}
