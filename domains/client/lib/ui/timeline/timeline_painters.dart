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

import 'package:flutter/material.dart';

import 'package:closers/repository/models/models.dart';
import 'package:closers/timeline/coordinate_mapper.dart';
import 'package:closers/timeline/graph_resolver.dart';
import 'package:closers/timeline/schedule_engine.dart';

/// Геометрические константы канвы таймлайна.
abstract final class TimelineGeometry {
  /// Ширина колонки времени (часовые подписи).
  static const double timeColWidth = 52;

  /// X вертикальной оси жизни.
  static const double axisX = 58;

  /// Единая ширина оси времени: пустой отступ слева в шапке аватаров и
  /// точка отсчёта колонок нитей (плашки «Все свободны» начинаются правее).
  static const double timeAxisWidth = 54;

  /// Ширина колонки одной нити участника (в режиме «День»).
  static const double trackColumnWidth = 32;

  /// Плотная ширина колонки нити в недельном режиме (пучок струн).
  static const double trackColumnWidthWeek = 14;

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
    this.mapper,
  });

  final DateTime dayStart;
  final double pxPerHour;
  final List<TimelineSlot> slots;
  final Color borderColor;

  /// Сжатая раскладка дня: Y-координаты через маппер.
  final TimelineCoordinateMapper? mapper;

  @override
  void paint(Canvas canvas, Size size) {
    if (slots.isEmpty) return;
    final left = TimelineGeometry.bgLeft;
    final width = size.width - left;
    if (width <= 0) return;
    final slotHeight = pxPerHour * 15 / 60;
    final fill = Paint()..style = PaintingStyle.fill;

    for (final slot in slots) {
      final top = mapper?.yFor(slot.range.start) ??
          timeToY(dayStart, slot.range.start, pxPerHour);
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
      !identical(mapper, oldDelegate.mapper) ||
      !identical(slots, oldDelegate.slots);
}

/// Часовые линии (stroke от x = 64) и подписи колонки времени с табличными
/// цифрами. Поддерживает [TimelineCoordinateMapper]: в сжатом режиме часовые
/// линии рисуются внутри часовых сегментов, а сжатые блоки (сон, долгие
/// события) - компактным блоком с бейджем реальной длительности.
class HoursPainter extends CustomPainter {
  HoursPainter({
    required this.dayStart,
    required this.pxPerHour,
    required this.lineColor,
    required this.labelColor,
    this.mapper,
    this.showLabels = true,
    this.drawCompressed = const {
      CompressOrigin.sleep,
      CompressOrigin.event,
      CompressOrigin.freeGap,
    },
    this.hatchColor,
    this.showHourLines = true,
    this.boundaryLabels = const <DateTime>[],
  });

  final DateTime dayStart;
  final double pxPerHour;
  final Color lineColor;
  final Color labelColor;

  /// Сжатая раскладка дня; null - линейная шкала 24 * pxPerHour.
  final TimelineCoordinateMapper? mapper;
  final bool showLabels;

  /// Какие происхождения сжатых блоков рисовать (блоки freeGap в личном
  /// режиме рисует сам _SmartGapBlock, чтобы не дублировать плашку).
  final Set<CompressOrigin> drawCompressed;
  final Color? hatchColor;

  /// Скрыть регулярную часовую сетку (умный сжатый режим: транзиентные
  /// метки вместо сетки).
  final bool showHourLines;

  /// Моменты границ блоков: слева от нити рисуется мелкая метка времени
  /// (транзиентные метки вместо регулярной сетки часов).
  final List<DateTime> boundaryLabels;

  @override
  void paint(Canvas canvas, Size size) {
    final m = mapper;
    if (m == null) {
      _paintLinear(canvas, size);
      return;
    }
    for (final seg in m.segments()) {
      final top = m.yFor(seg.start);
      final height = seg is CompressedSegment && !seg.expanded
          ? seg.height
          : m.heightForRange(from: seg.start, to: seg.end);
      if (seg is CompressedSegment && !seg.expanded) {
        if (drawCompressed.contains(seg.origin)) {
          _paintCompressedBlock(canvas, size, seg, top, height);
        }
        continue;
      }
      if (showHourLines) {
        _paintHourLines(canvas, size, seg.start, seg.end, top, height);
      }
    }
    _paintBoundaryLabels(canvas, size, m);
  }

  /// Транзитные метки времени: мелкие (10px, табличные цифры) подписи слева
  /// от нити только на границах блоков (начало/конец сжатых интервалов).
  void _paintBoundaryLabels(Canvas canvas, Size size, TimelineCoordinateMapper m) {
    if (boundaryLabels.isEmpty) return;
    final textPainter = TextPainter(textDirection: TextDirection.ltr);
    for (final moment in boundaryLabels) {
      final y = m.yFor(moment);
      if (y < -4 || y > size.height + 4) continue;
      textPainter.text = TextSpan(
        text: '${moment.hour.toString().padLeft(2, '0')}:'
            '${moment.minute.toString().padLeft(2, '0')}',
        style: TextStyle(
          fontSize: 10,
          color: labelColor,
          fontFeatures: const [FontFeature.tabularFigures()],
        ),
      );
      textPainter.layout(maxWidth: TimelineGeometry.timeColWidth - 2);
      textPainter.paint(canvas, Offset(0, y - 6));
    }
  }

  void _paintHourLines(
    Canvas canvas,
    Size size,
    DateTime from,
    DateTime to,
    double segTop,
    double segHeight,
  ) {
    final line = Paint()
      ..style = PaintingStyle.stroke
      ..strokeWidth = 1
      ..color = lineColor;
    final textPainter = TextPainter(textDirection: TextDirection.ltr);

    var hour = DateTime(from.year, from.month, from.day, from.hour);
    if (hour.isBefore(from)) hour = hour.add(const Duration(hours: 1));
    while (hour.isBefore(to)) {
      final y = segTop + hour.difference(from).inMinutes / 60.0 * pxPerHour;
      if (hour.hour > 0) {
        canvas.drawLine(Offset(TimelineGeometry.bgLeft, y), Offset(size.width, y), line);
      }
      if (showLabels) {
        textPainter.text = TextSpan(
          text: '${hour.hour.toString().padLeft(2, '0')}:00',
          style: TextStyle(
            fontSize: 11,
            color: labelColor,
            fontFeatures: const [FontFeature.tabularFigures()],
          ),
        );
        textPainter.layout();
        textPainter.paint(canvas, Offset(0, y - 7));
      }
      hour = hour.add(const Duration(hours: 1));
    }
  }

  void _paintCompressedBlock(
    Canvas canvas,
    Size size,
    CompressedSegment seg,
    double top,
    double height,
  ) {
    final rect = Rect.fromLTWH(
      TimelineGeometry.bgLeft,
      top + 2,
      size.width - TimelineGeometry.bgLeft,
      (height - 4).clamp(8.0, double.infinity),
    );
    final rrect = RRect.fromRectAndRadius(rect, const Radius.circular(12));
    final fill = Paint()
      ..style = PaintingStyle.fill
      ..color = (hatchColor ?? labelColor).withValues(alpha: 0.06);
    canvas.drawRRect(rrect, fill);
    final line = Paint()
      ..style = PaintingStyle.stroke
      ..strokeWidth = 1
      ..color = (hatchColor ?? labelColor).withValues(alpha: 0.28);
    canvas.drawRRect(rrect, line);
    DiagonalHatchPainter(
      color: (hatchColor ?? labelColor).withValues(alpha: 0.10),
      gap: 9,
      radius: 12,
    ).paint(canvas, rect.size, offset: rect.topLeft);

    final minutes = seg.duration.inMinutes;
    final hours = minutes ~/ 60;
    final mins = minutes % 60;
    final durLabel = hours > 0
        ? (mins > 0 ? '$hours ч $mins мин' : '$hours ч')
        : '$mins мин';
    final textPainter = TextPainter(textDirection: TextDirection.ltr)
      ..text = TextSpan(
        text: '${seg.label} · $durLabel',
        style: TextStyle(
          fontSize: 11,
          fontWeight: FontWeight.w600,
          color: labelColor,
          fontFeatures: const [FontFeature.tabularFigures()],
        ),
      )
      ..layout();
    textPainter.paint(
      canvas,
      Offset(rect.left + 14, rect.top + 6),
    );
  }

  void _paintLinear(Canvas canvas, Size size) {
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
      if (showLabels) {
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
  }

  @override
  bool shouldRepaint(HoursPainter oldDelegate) =>
      pxPerHour != oldDelegate.pxPerHour ||
      dayStart != oldDelegate.dayStart ||
      lineColor != oldDelegate.lineColor ||
      labelColor != oldDelegate.labelColor ||
      showLabels != oldDelegate.showLabels ||
      mapper != oldDelegate.mapper ||
      !identical(mapper, oldDelegate.mapper);
}

/// Вертикальная «ось жизни»: линия 2px на x = 58, цвет плавно меняется
/// от уровня энергии в течение суток (шейдер с часовыми стопами).
class LifeAxisPainter extends CustomPainter {
  final DateTime dayStart;
  final double pxPerHour;
  final List<TimelineSlot> slots;

  /// Сжатая раскладка дня: Y через маппер.
  final TimelineCoordinateMapper? mapper;

  /// Толщина нити: свободное состояние / слот занятости.
  final double widthFree;
  final double widthBusy;

  LifeAxisPainter({
    required this.dayStart,
    required this.pxPerHour,
    required this.slots,
    this.mapper,
    this.widthFree = 5.0,
    this.widthBusy = 9.0,
  });

  @override
  void paint(Canvas canvas, Size size) {
    if (slots.isEmpty) return;
    const x = TimelineGeometry.axisX;
    final height = mapper?.heightForRange() ?? 24 * pxPerHour;

    // Градиент по уровню энергии; толщина зависит от занятости слота:
    // свободно - widthFree, занято - widthBusy.
    final shaderColors = <Color>[
      for (final slot in slots) energyColor(energyOf(slot)),
    ];
    final paint = Paint()
      ..style = PaintingStyle.stroke
      ..strokeCap = StrokeCap.butt
      ..shader = LinearGradient(
        begin: Alignment.topCenter,
        end: Alignment.bottomCenter,
        colors: shaderColors,
      ).createShader(Rect.fromLTWH(x, 0, widthBusy, height));

    for (final slot in slots) {
      final top = mapper?.yFor(slot.range.start) ??
          timeToY(dayStart, slot.range.start, pxPerHour);
      final bottom = mapper?.yFor(slot.range.end) ??
          timeToY(dayStart, slot.range.end, pxPerHour);
      if (bottom - top <= 0) continue;
      paint.strokeWidth = slot.busy ? widthBusy : widthFree;
      canvas.drawLine(Offset(x, top), Offset(x, bottom), paint);
    }
  }

  @override
  bool shouldRepaint(LifeAxisPainter oldDelegate) =>
      pxPerHour != oldDelegate.pxPerHour ||
      dayStart != oldDelegate.dayStart ||
      widthFree != oldDelegate.widthFree ||
      widthBusy != oldDelegate.widthBusy ||
      !identical(mapper, oldDelegate.mapper) ||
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

  /// [offset] — смещение прямоугольника в координатах канвы: пейнтер рисует
  /// от (0,0), поэтому без него штриховка уезжает в левый верхний угол.
  @override
  void paint(Canvas canvas, Size size, {Offset offset = Offset.zero}) {
    canvas.save();
    canvas.translate(offset.dx, offset.dy);
    final rrect = RRect.fromRectAndRadius(
      Offset.zero & size,
      Radius.circular(radius),
    );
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
///
/// Граница «Факт/Прогноз»: до [nowMoment] нить сплошная (opacity 1.0),
/// после - пунктир с opacity 0.55; в точке [nowMoment] - яркая точка-маячок.
class ParticipantThreadPainter extends CustomPainter {
  ParticipantThreadPainter({
    required this.dayStart,
    required this.pxPerHour,
    required this.stops,
    required this.capsules,
    this.hatchColor,
    this.nowMoment,
    this.mapper,
    this.columnCenterX = 0,
    this.widthFree = 3.0,
    this.widthBusy = 6.0,
  });

  final DateTime dayStart;
  final double pxPerHour;

  /// Остановки градиента по часам; последний hour=24 завершает сутки.
  final List<ThreadStop> stops;

  /// Капсулы занятости: интервал + цвет; маскированные рисуются штриховкой,
  /// если задан [hatchColor].
  final List<(TimeRange, Color, bool masked)> capsules;
  final Color? hatchColor;

  /// Момент «сейчас»: до него нить сплошная (факт), после - пунктир
  /// (прогноз). null - рисуется целиком сплошной.
  final DateTime? nowMoment;

  /// Сжатая раскладка: нить рисуется по сегментам маппера.
  final TimelineCoordinateMapper? mapper;

  /// X центра колонки нити внутри зоны нитей (для синхронизации с шапкой).
  final double columnCenterX;

  /// Толщина нити в свободном состоянии (градиент).
  final double widthFree;

  /// Толщина капсулы занятости.
  final double widthBusy;

  @override
  void paint(Canvas canvas, Size size) {
    final height = mapper?.heightForRange() ?? 24 * pxPerHour;
    final x = columnCenterX;

    if (mapper != null) {
      _paintMapped(canvas, x, height);
    } else {
      _paintGradient(canvas, x, height, 0, height);
    }

    // Капсулы занятости поверх нити.
    final capsule = Paint()..style = PaintingStyle.fill;
    for (final (range, color, masked) in capsules) {
      final top = mapper?.yFor(range.start) ?? timeToY(dayStart, range.start, pxPerHour);
      final bottom = mapper?.yFor(range.end) ?? timeToY(dayStart, range.end, pxPerHour);
      final rect = Rect.fromLTWH(
      x - widthBusy / 2,
      top,
      widthBusy,
      (bottom - top).clamp(4.0, double.infinity),
    );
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
        ).paint(canvas, rect.size, offset: rect.topLeft);
      }
    }

    // Маячок «сейчас»: яркая точка на нити.
    final now = nowMoment;
    if (now != null) {
      final y = mapper?.yFor(now) ?? timeToY(dayStart, now, pxPerHour);
      if (y >= 0 && y <= height) {
        final dot = Paint()..style = PaintingStyle.fill;
        dot.color = const Color(0xFFFF375F);
        canvas.drawCircle(Offset(x, y), 4, dot);
        dot.color = Colors.white;
        canvas.drawCircle(Offset(x, y), 1.8, dot);
      }
    }
  }

  void _paintMapped(Canvas canvas, double x, double totalHeight) {
    final m = mapper!;
    final nowY = nowMoment == null ? null : m.yFor(nowMoment!);
    for (final seg in m.segments()) {
      final top = m.yFor(seg.start);
      final bottom = m.yFor(seg.end);
      if (seg is CompressedSegment && !seg.expanded) {
        final dashed = nowY != null && seg.start.isAfter(nowMoment!);
        _paintGradient(canvas, x, bottom - top, top, bottom, dashed: dashed);
      } else if (nowY != null && nowY > top && nowY < bottom) {
        // Честный сегмент, разрезаемый линией «сейчас» на факт/прогноз.
        _paintGradient(canvas, x, nowY - top, top, nowY, dashed: false);
        _paintGradient(canvas, x, bottom - nowY, nowY, bottom, dashed: true);
      } else {
        final dashed = nowY != null && top >= nowY;
        _paintGradient(canvas, x, bottom - top, top, bottom, dashed: dashed);
      }
    }
  }

  /// Рисует градиентную нить на участке [top]..[bottom]; [dashed] - пунктир
  /// с пониженной прозрачностью (прогноз будущего).
  void _paintGradient(
    Canvas canvas,
    double x,
    double height,
    double top,
    double bottom, {
    bool dashed = false,
  }) {
    if (height <= 0 || stops.length < 2) return;
    final colors = stops.map((s) => s.color).toList();
    // Градиент нормирован на участок: цвет верхней границы участка = цвет
    // соответствующего часа (остановки равномерны по суткам 0..24).
    final w = widthFree;
    final paint = Paint()
      ..style = PaintingStyle.fill
      ..shader = LinearGradient(
        begin: Alignment.topCenter,
        end: Alignment.bottomCenter,
        colors: colors,
      ).createShader(Rect.fromLTWH(x - w / 2, top, w, bottom - top));
    final rect = Rect.fromLTWH(x - w / 2, top, w, bottom - top);
    final rrect = RRect.fromRectAndRadius(rect, Radius.circular(w / 2));

    if (dashed) {
      // Пунктир прогноза: полоски 5px с шагом 9px, прозрачность 0.55.
      canvas.save();
      canvas.clipRRect(rrect);
      final faded = Paint()
        ..style = PaintingStyle.fill
        ..shader = LinearGradient(
          begin: Alignment.topCenter,
          end: Alignment.bottomCenter,
          colors: [for (final c in colors) c.withValues(alpha: c.a * 0.55)],
        ).createShader(rect);
      var y = top;
      while (y < bottom) {
        final end = (y + 5).clamp(0.0, bottom);
        canvas.drawRect(Rect.fromLTWH(x - w / 2, y, w, end - y), faded);
        y += 9;
      }
      canvas.restore();
      return;
    }
    canvas.drawRRect(rrect, paint);
  }

  @override
  bool shouldRepaint(ParticipantThreadPainter oldDelegate) =>
      pxPerHour != oldDelegate.pxPerHour ||
      dayStart != oldDelegate.dayStart ||
      nowMoment != oldDelegate.nowMoment ||
      columnCenterX != oldDelegate.columnCenterX ||
      widthFree != oldDelegate.widthFree ||
      widthBusy != oldDelegate.widthBusy ||
      !identical(stops, oldDelegate.stops) ||
      !identical(capsules, oldDelegate.capsules) ||
      !identical(mapper, oldDelegate.mapper);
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

/// Одна колонка дня в недельном режиме: тонкая сетка слотов энергии, блоки
/// событий. Личный режим - один поток карточек; групповой - пучок нитей
/// участников ([threadWidth] px на участника), факт до «сейчас», пунктир после.
class WeekDayPainter extends CustomPainter {
  WeekDayPainter({
    required this.dayStart,
    required this.pxPerHour,
    required this.slots,
    required this.schedulables,
    required this.participants,
    this.threadWidth,
    this.nowMoment,
  });

  final DateTime dayStart;
  final double pxPerHour;
  final List<TimelineSlot> slots;
  final List<SchedulableRef> schedulables;

  /// Групповой режим: участники и ширина нити; null - личный поток.
  final List<User> participants;
  final double? threadWidth;

  /// Момент «сейчас» (для текущего дня): граница факт/прогноз.
  final DateTime? nowMoment;

  @override
  void paint(Canvas canvas, Size size) {
    final axisLeft = TimelineGeometry.timeAxisWidth * 0.4;
    final width = size.width - axisLeft - 4;

    // Тонкая фоновая тонировка слотов энергии.
    final fill = Paint()..style = PaintingStyle.fill;
    for (final slot in slots) {
      if (slot.busy) continue;
      final energy = energyOf(slot);
      fill.color = energyColor(energy).withValues(alpha: 0.05 + energy * 0.08);
      canvas.drawRect(
        Rect.fromLTWH(
          axisLeft,
          timeToY(dayStart, slot.range.start, pxPerHour),
          width,
          pxPerHour * 15 / 60,
        ),
        fill,
      );
    }

    if (threadWidth != null && participants.isNotEmpty) {
      // Групповой пучок: нить каждого участника - компактная вертикальная
      // полоса занятости.
      final thread = Paint()..style = PaintingStyle.fill;
      for (var i = 0; i < participants.length; i++) {
        final x = axisLeft + 4 + i * threadWidth!;
        for (final ref in schedulables) {
          final tr = ref.timeRange;
          if (tr == null) continue;
          final owner = ref.ownerUserId == participants[i].id ||
              ref.model.parents[participants[i].id] != null;
          if (!owner) continue;
          thread.color = const Color(0xFF7C5CFF).withValues(alpha: 0.55);
          canvas.drawRRect(
            RRect.fromRectAndRadius(
              Rect.fromLTWH(
                x,
                timeToY(dayStart, tr.start, pxPerHour),
                (threadWidth! - 3).clamp(2.0, double.infinity),
                timeToY(dayStart, tr.end, pxPerHour) -
                    timeToY(dayStart, tr.start, pxPerHour),
              ),
              const Radius.circular(2),
            ),
            thread,
          );
        }
      }
    } else {
      // Личный режим: блоки событий на всю ширину колонки.
      final block = Paint()..style = PaintingStyle.fill;
      for (final ref in schedulables) {
        final tr = ref.timeRange;
        if (tr == null) continue;
        block.color = const Color(0xFF7C5CFF).withValues(alpha: 0.28);
        final top = timeToY(dayStart, tr.start, pxPerHour);
        canvas.drawRRect(
          RRect.fromRectAndRadius(
            Rect.fromLTWH(
              axisLeft + 2,
              top,
              width - 2,
              (timeToY(dayStart, tr.end, pxPerHour) - top)
                  .clamp(3.0, double.infinity),
            ),
            const Radius.circular(4),
          ),
          block,
        );
      }
    }

    // Линия «сейчас» для текущего дня.
    final now = nowMoment;
    if (now != null) {
      final y = timeToY(dayStart, now, pxPerHour);
      final line = Paint()
        ..style = PaintingStyle.stroke
        ..strokeWidth = 1.4
        ..color = const Color(0xFFFF375F);
      canvas.drawLine(Offset(axisLeft, y), Offset(size.width, y), line);
    }
  }

  @override
  bool shouldRepaint(WeekDayPainter oldDelegate) =>
      pxPerHour != oldDelegate.pxPerHour ||
      dayStart != oldDelegate.dayStart ||
      nowMoment != oldDelegate.nowMoment ||
      !identical(slots, oldDelegate.slots) ||
      !identical(schedulables, oldDelegate.schedulables);
}
