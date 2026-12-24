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

import 'dart:math' as math;

import 'package:flutter/material.dart';

import 'package:kinnee/repository/models/models.dart';
import 'package:kinnee/timeline/collision_layout.dart';
import 'package:kinnee/timeline/coordinate_mapper.dart';
import 'package:kinnee/timeline/graph_resolver.dart';
import 'package:kinnee/timeline/schedule_engine.dart';

import '../theme/app_theme.dart';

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
  static const double trackColumnWidthWeek = 12;

  /// Ширина вытянутой капсулы-«пилюли» события на оси (стиль Structured).
  static const double pillWidth = 30;

  /// Скругление капсулы-пилюли (полный stadium).
  static const double pillRadius = 16;

  /// Минимальная высота капсулы-пилюли события.
  static const double pillMinHeight = 30;

  /// Ширина мини-капсулы prep-буфера на оси.
  static const double prepPillWidth = 24;

  /// Левая граница фоновых слоёв (строго правее колонки времени).
  static const double bgLeft = 64;

  /// Левая граница контента (карточки, окна).
  static const double contentLeft = 82;

  /// Правый отступ контента.
  static const double contentRight = 16;

  /// Метки времени (часовые, boundary, пилюльные) ставятся ровно ПО
  /// ЦЕНТРУ между краем экрана (x=0) и левой границей пилюли
  /// (axisX - pillWidth/2 = 43): «метки наезжают на пилюли — ставить их
  /// ровно по центру между краем экрана и границей пилюли» (device-фидбек
  /// итерации 5). Правый край метки при этом не доходит до пилюли —
  /// пересечения физически нет, во всех режимах метки в одной колонке.
  static double get timeLabelCenterX => (axisX - pillWidth / 2) / 2;

  /// X левого края метки ширины [labelWidth], центрированной в колонке.
  static double timeLabelX(double labelWidth) =>
      math.max(0, timeLabelCenterX - labelWidth / 2);

  /// Размер круглого бейджа события на оси.
  static const double badgeSize = 32;
}

/// Пересчёт времени в пиксели по вертикальной шкале.
double timeToY(DateTime dayStart, DateTime time, double pxPerHour) =>
    time.difference(dayStart).inMinutes / 60.0 * pxPerHour;

/// Энергия слота 0..1: scoreDelta -0.3..+0.3 -> 0..1.
double energyOf(TimelineSlot slot) =>
    (0.55 + slot.scoreDelta * 1.5).clamp(0.0, 1.0);

/// Диапазоны НАРИСОВАННЫХ пилюль (кламп высоты и упаковщик коллизий
/// учтены) — единая геометрия пейнтера и экрана: пейнтер рисует по ней
/// капсулы, экран считает метки времени ([pillLabelLayout]). Без этой
/// общей функции раскладка меток и рисование расходятся пикселями.
List<({double top, double bottom})> drawnPillSpans({
  required TimelineCoordinateMapper? mapper,
  required DateTime dayStart,
  required double pxPerHour,
  required List<TimeRange> ranges,
}) {
  final spans = <({double top, double bottom})>[];
  for (final range in ranges) {
    double top;
    double height;
    if (mapper != null) {
      final layout = mapper.layoutForRange(range);
      top = layout.pillTopY;
      height = layout.pillBottomY - top;
      if (mapper.mode == TimelineScaleMode.compressed) {
        // По умолчанию пилюля = карточке; упаковщик коллизий может
        // растянуть пилюлю навстречу соседней (pillTop/pillBottom).
        height = layout.pillBottomY - layout.pillTopY;
        top = layout.pillTopY;
      }
    } else {
      top = timeToY(dayStart, range.start, pxPerHour);
      height = timeToY(dayStart, range.end, pxPerHour) - top;
    }
    height = height.clamp(
      TimelineGeometry.pillMinHeight,
      double.infinity,
    );
    spans.add((top: top, bottom: top + height));
  }
  return spans;
}

/// Y центра иконки в головке пилюли (правило движка коллизий: иконка
/// не попадает в общую область): при пересечении пилюли с зонами
/// иконка спускается ниже нижней границы зоны. Используется личным
/// [LifeAxisPainter._paintPill] и групповым [ParticipantThreadPainter].
double pillIconCenterY({
  required double top,
  required double height,
  required List<CollisionZone> zones,
}) {
  final headRadius = TimelineGeometry.pillMinHeight / 2;
  var iconCenter = top + TimelineGeometry.pillMinHeight / 2;
  for (final zone in zones) {
    final zoneBottom = zone.bottom;
    if (iconCenter + headRadius > zone.top &&
        iconCenter - headRadius < zoneBottom) {
      iconCenter = zoneBottom + headRadius;
    }
  }
  return math.min(
    math.max(iconCenter, top + headRadius),
    top + height - 13,
  );
}

/// Зона коллизии — ЧЕСТНОЕ пересечение двух НАРИСОВАННЫХ капсул: пейнтер
/// знает реальную геометрию каждой пилюли (стянутый top/bottom, ширина 30/
/// 24, радиус), ключи зоны указывают на события. Синтетическая линза
/// ([lensPath] из одинаковых капсул) не совпадала с капсулами пиксель-в-
/// пиксель — выглядывали каёмки, а при капсулах РАЗНЫХ ширин (пилюля 30 +
/// prep 24, «Дорога в студию») вырождалась в КРУГ (device-фидбек).
/// Пересечение реальных RRect капсул решает обе проблемы: форма и края
/// совпадают с капсулами ровно, круг невозможен по построению.
Path collisionZonePath(
  Rect zoneRect,
  Iterable<RRect> pills,
) {
  final capsules = pills.toList();
  Path? acc;
  if (capsules.length >= 2) {
    for (final r in capsules) {
      final p = Path()..addRRect(r);
      acc = acc == null ? p : Path.combine(PathOperation.intersect, acc, p);
    }
  }
  // Страховка: капсулы не заданы (<2) или не пересекаются — прежняя линза
  // (одиночная капсула без пары перекрасила бы себя целиком цветом зоны).
  if (acc == null || !acc.getBounds().overlaps(zoneRect)) {
    return _fallbackLens(zoneRect);
  }
  return acc;
}

/// Прежняя линза одинаковых капсул — только как страховка пустого
/// пересечения (капсулы не заданы/не пересекаются).
Path _fallbackLens(Rect rect) {
  final w = rect.width;
  final h = rect.height;
  final cap = Radius.circular(w / 2);
  final topCapsule = RRect.fromRectAndRadius(
    Rect.fromLTWH(rect.left, rect.top, w, h + w),
    cap,
  );
  final bottomCapsule = RRect.fromRectAndRadius(
    Rect.fromLTWH(rect.left, rect.top - w, w, h + w),
    cap,
  );
  return Path.combine(
    PathOperation.intersect,
    Path()..addRRect(topCapsule),
    Path()..addRRect(bottomCapsule),
  );
}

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
    this.suppressRanges = const <TimeRange>[],
    this.paintLimit,
  });

  final DateTime dayStart;
  final double pxPerHour;
  final List<TimelineSlot> slots;
  final Color borderColor;

  /// Сжатая раскладка дня: Y-координаты через маппер.
  final TimelineCoordinateMapper? mapper;

  /// Интервалы, покрытые free-карточками: тонировка свободных слотов внутри
  /// них не рисуется вовсе — сквозь полупрозрачную карточку и правее её края
  /// была видна расплывчатая полоса энергии («бежевая полоса»).
  final List<TimeRange> suppressRanges;

  /// Нижняя граница контента дня: тонировка ниже не рисуется. null — без
  /// ограничения.
  final double? paintLimit;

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
      if (paintLimit != null && top > paintLimit!) continue;
      // Слот покрыт free-карточкой — тонировка не рисуется вообще
      // (полупрозрачная карточка и край канвы её не перекрывают).
      final mid = slot.range.start.add(Duration(
        seconds: slot.range.end.difference(slot.range.start).inSeconds ~/ 2,
      ));
      if (suppressRanges
          .any((r) => !mid.isBefore(r.start) && mid.isBefore(r.end))) {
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
      !identical(slots, oldDelegate.slots) ||
      !identical(suppressRanges, oldDelegate.suppressRanges);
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
    this.boundaryLabels = const <({String text, double y})>[],
    this.hideHourLabelsAt = const <double>[],
    this.paintLimit,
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
  final List<({String text, double y})> boundaryLabels;

  /// Y-координаты часовых меток, ПОДАВЛЕННЫХ метками пилюль с совпадающим
  /// текстом (дедупликация колонки времени): линия часа рисуется, метка —
  /// нет (порог 6px, полвысоты шрифта).
  final List<double> hideHourLabelsAt;

  /// Нижняя граница контента дня: линии/метки ниже не рисуются — канва
  /// заканчивается вместе с последним контентом, тянуть сетку в пустоту
  /// нельзя (device-фидбек: «метки тянутся в пустоту до конца экрана»).
  /// null — без ограничения.
  final double? paintLimit;

  bool _hourLabelHidden(double y) =>
      hideHourLabelsAt.any((v) => (v - y).abs() < 6);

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

  /// Транзитные метки времени: подписи слева от нити только на границах
  /// блоков (начало/конец сжатых интервалов). Готовые (текст, y): в Сжатом
  /// упаковщик сдвигает блоки вниз, сеточный mapper.yFor расходится с
  /// нарисованными пилюлями — экран считает позиции по упакованным блокам
  /// и раздаёт их сюда (иначе осевая «19:00» рисовалась на сеточном месте,
  /// а метка конца дня «00:00» клампилась к контенту и терялась за
  /// paintLimit). Типографика ЕДИНАЯ с часовыми метками и метками пилюль
  /// (item 2, iter. 4): fontSize 10, табличные цифры, центр колонки меток
  /// (timeLabelX), якорь y-6 — переключение режима не двигает метки.
  void _paintBoundaryLabels(
      Canvas canvas, Size size, TimelineCoordinateMapper m) {
    if (boundaryLabels.isEmpty) return;
    final textPainter = TextPainter(textDirection: TextDirection.ltr);
    for (final label in boundaryLabels) {
      final y = label.y;
      if (y < -4 || y > size.height + 4) continue;
      if (paintLimit != null && y > paintLimit! + 4) continue;
      textPainter.text = TextSpan(
        text: label.text,
        style: TextStyle(
          fontSize: 10,
          color: labelColor,
          fontFeatures: const [FontFeature.tabularFigures()],
        ),
      );
      textPainter.layout(maxWidth: TimelineGeometry.timeColWidth - 6);
      textPainter.paint(
        canvas,
        Offset(
          TimelineGeometry.timeLabelX(textPainter.width),
          y - 6,
        ),
      );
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
      if (paintLimit != null && y > paintLimit! + 1) break;
      if (hour.hour > 0) {
        canvas.drawLine(
            Offset(TimelineGeometry.bgLeft, y), Offset(size.width, y), line);
      }
      if (showLabels && !_hourLabelHidden(y)) {
        // Типографика едина с метками пилюль/boundary (item 2, iter. 4):
        // fontSize 10, центр колонки меток (timeLabelX), якорь y-6.
        textPainter.text = TextSpan(
          text: '${hour.hour.toString().padLeft(2, '0')}:00',
          style: TextStyle(
            fontSize: 10,
            color: labelColor,
            fontFeatures: const [FontFeature.tabularFigures()],
          ),
        );
        textPainter.layout(maxWidth: TimelineGeometry.timeColWidth - 6);
        textPainter.paint(
          canvas,
          Offset(
            TimelineGeometry.timeLabelX(textPainter.width),
            y - 6,
          ),
        );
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
      if (showLabels && !_hourLabelHidden(y)) {
        // Типографика едина с метками пилюль/boundary (item 2, iter. 4).
        textPainter.text = TextSpan(
          text: '${hour.toString().padLeft(2, '0')}:00',
          style: TextStyle(
            fontSize: 10,
            color: labelColor,
            fontFeatures: const [FontFeature.tabularFigures()],
          ),
        );
        textPainter.layout(maxWidth: TimelineGeometry.timeColWidth - 6);
        textPainter.paint(
          canvas,
          Offset(
            TimelineGeometry.timeLabelX(textPainter.width),
            y - 6,
          ),
        );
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
      !identical(mapper, oldDelegate.mapper) ||
      !identical(hideHourLabelsAt, oldDelegate.hideHourLabelsAt);
}

/// Вертикальная «ось жизни»: линия 2px на x = 58, цвет плавно меняется
/// от уровня энергии в течение суток (шейдер с часовыми стопами).
class LifeAxisPainter extends CustomPainter {
  LifeAxisPainter({
    required this.dayStart,
    required this.pxPerHour,
    required this.slots,
    this.mapper,
    // Ровная нить: одинаковая толщина по всей высоте дня (см. AGENTS.md
    // «ровная линия в личном режиме»); занятость подчёркивается пилюлями
    // [pills], а не утолщением.
    this.widthFree = 5.0,
    this.widthBusy = 5.0,
    this.pills = const [],
    this.attentionKeys = const {},
    this.prepPills = const [],
    this.threadStops = const [],
    this.collisionZones = const [],
    this.labelColor,
    this.timeLabels,
    this.threadBottom,
    this.nowMoment,
  });

  final DateTime dayStart;
  final double pxPerHour;
  final List<TimelineSlot> slots;

  /// Сжатая раскладка дня: Y через маппер.
  final TimelineCoordinateMapper? mapper;

  /// Толщина нити: свободное состояние / слот занятости.
  final double widthFree;
  final double widthBusy;

  /// Пилюли событий на оси (Pill Nodes, стиль Structured): диапазон, цвет
  /// и иконка события — рисуется в верхней «головке» капсулы.
  final List<(TimeRange, Color, IconData?)> pills;

  /// Range-ключи пилюль «нужен исполнитель» (время стоит, исполнитель не
  /// назван): вокруг такой пилюли — янтарный ореол статусной палитры.
  final Set<String> attentionKeys;

  /// Мини-капсулы prep-буферов на оси (ширина 24, обводка без заливки):
  /// (диапазон prep, диапазон СОБЫТИЯ, цвет). Диапазон события нужен для
  /// range-ключа раскладки (keyForRange) — prep-капсула читает упакованную
  /// геометрию своего события по полному диапазону, keyFor(start)
  /// коллизировал при равных стартах.
  final List<(TimeRange, TimeRange, Color)> prepPills;

  /// Многоцветный градиент нити по состояниям (сон/бодрость/усталость/
  /// голод): остановки [ThreadStop] на каждый час. Пустой список — старое
  /// поведение: градиент по уровню энергии слотов.
  final List<ThreadStop> threadStops;

  /// Зоны пересечения пилюль (движок коллизий): общая область коллизии
  /// рисуется контрастно противоположным цветом поверх пилюль.
  final List<CollisionZone> collisionZones;

  /// Цвет подписей времени пилюль (старт/конец слева от оси); null —
  /// подписи не рисуются (в групповом режиме).
  final Color? labelColor;

  /// Готовая раскладка меток времени пилюль от экрана (движок
  /// [pillLabelLayout] из collision_layout.dart, координация с осевыми
  /// метками часов: дубли подавлены, «15:20» развезён с «15:00»). Non-null —
  /// рисуется как задано; null — старый внутренний расчёт видимости.
  final List<({String text, double y})>? timeLabels;

  /// Нижняя граница нити (низ последнего контента дня): нить не тянется по
  /// пустому хвосту дня. null — вся высота.
  final double? threadBottom;

  /// Момент «сейчас»: до него нить сплошная (факт — известное прошлое),
  /// после — пунктир 0.55 (прогноз: будущее мы знаем только по введённым
  /// статусам, device-фидбек «линию состояния пунктиром от сейчас вниз»).
  /// null — нить целиком сплошная.
  final DateTime? nowMoment;

  @override
  void paint(Canvas canvas, Size size) {
    if (slots.isEmpty) return;
    const x = TimelineGeometry.axisX;
    final height = mapper?.heightForRange() ?? 24 * pxPerHour;

    // Градиент нити: по состояниям ([threadStops], часовые остановки) или,
    // если они не заданы, по уровню энергии слотов. Толщина постоянна.
    final shaderColors = threadStops.isEmpty
        ? <Color>[for (final slot in slots) energyColor(energyOf(slot))]
        : <Color>[for (final stop in threadStops) stop.color];
    // Остановки градиента — в координатах канвы: в сжатой раскладке часовые
    // метки должны ехать через mapper.yFor, иначе цвет нити расходится с
    // карточками (device-фидбек: «синий тянется далеко после карточки сна»).
    // Дубли stop'ов дают резкую смену цвета на границе сжатого сегмента.
    final List<double>? shaderStops;
    if (threadStops.isEmpty) {
      shaderStops = null;
    } else {
      double yForHour(int hour) =>
          mapper?.yFor(dayStart.add(Duration(hours: hour))) ?? hour * pxPerHour;
      final stops = [
        for (final stop in threadStops)
          (yForHour(stop.hour) / height).clamp(0.0, 1.0),
      ];
      stops[0] = 0.0;
      stops[stops.length - 1] = 1.0;
      shaderStops = stops;
    }
    final paint = Paint()
      ..style = PaintingStyle.stroke
      ..strokeCap = StrokeCap.round
      ..shader = LinearGradient(
        begin: Alignment.topCenter,
        end: Alignment.bottomCenter,
        colors: shaderColors,
        stops: shaderStops,
      ).createShader(Rect.fromLTWH(x, 0, widthFree, height));

    // Нить обрывается на нижней границе последнего контента ([threadBottom]).
    final threadLimit = threadBottom ?? height;
    // Граница факт/прогноз: всё ниже «сейчас» — пунктир (будущее неизвестно,
    // мы его только предсказываем), выше — сплошная нить.
    final nowY = nowMoment == null
        ? null
        : mapper?.yFor(nowMoment!) ?? timeToY(dayStart, nowMoment!, pxPerHour);
    // Пунктир прогноза: полоски 5px с шагом 9px, прозрачность 0.55 —
    // тот же градиент (остановки выровнены по мапперу), затемнённый.
    Paint? fadedPaint;
    if (nowY != null) {
      fadedPaint = Paint()
        ..style = PaintingStyle.fill
        ..shader = LinearGradient(
          begin: Alignment.topCenter,
          end: Alignment.bottomCenter,
          colors: [
            for (final c in shaderColors) c.withValues(alpha: c.a * 0.55)
          ],
          stops: shaderStops,
        ).createShader(Rect.fromLTWH(x, 0, widthFree, height));
    }
    void paintDashed(double from, double to) {
      var y = from;
      while (y < to) {
        final end = math.min(y + 5, to);
        canvas.drawRect(
          Rect.fromLTWH(x - widthFree / 2, y, widthFree, end - y),
          fadedPaint!,
        );
        y += 9;
      }
    }

    for (final slot in slots) {
      final top = mapper?.yFor(slot.range.start) ??
          timeToY(dayStart, slot.range.start, pxPerHour);
      final bottom = mapper?.yFor(slot.range.end) ??
          timeToY(dayStart, slot.range.end, pxPerHour);
      if (top >= threadLimit) continue;
      final segBottom = math.min(bottom, threadLimit);
      if (segBottom - top <= 0) continue;
      paint.strokeWidth = widthFree;
      if (nowY == null || segBottom <= nowY) {
        // Целиком факт (или «сейчас» ниже сегмента).
        canvas.drawLine(Offset(x, top), Offset(x, segBottom), paint);
      } else if (nowY <= top) {
        // Целиком прогноз.
        paintDashed(top, segBottom);
      } else {
        // Честный сегмент, разрезанный «сейчас» на факт/прогноз.
        canvas.drawLine(Offset(x, top), Offset(x, nowY), paint);
        paintDashed(nowY, segBottom);
      }
    }

    // Мини-капсулы prep-буферов: узкая обводка без заливки над пилюлей.
    // В сжатом режиме буфер — фиксированная полоса prepMinHeight, примыкающая
    // к верхней границе события (единая геометрия с карточкой, см.
    // TimelineCoordinateMapper.layoutForRange); в линейном — пропорционально
    // времени. Геометрия собирается заранее: контур рисуется до пилюль
    // событий и повторно внутри зон пересечения (см. ниже).
    final compressed =
        mapper != null && mapper!.mode == TimelineScaleMode.compressed;
    final prepStroke = Paint()
      ..style = PaintingStyle.stroke
      ..strokeWidth = 1.1;
    final prepRects = <(RRect, Color)>[];
    // Ключи событий ([TimelineCoordinateMapper.keyFor], CompressOrigin.event)
    // → нарисованная капсула: зоны коллизий пересекают РЕАЛЬНЫЕ капсулы
    // (форма зоны = честное пересечение, без синтетических дуг).
    final prepRectByKey = <String, RRect>{};
    for (final (range, evRange, color) in prepPills) {
      double top;
      double bottom;
      if (mapper == null) {
        top = timeToY(dayStart, range.start, pxPerHour);
        bottom = timeToY(dayStart, range.end, pxPerHour);
      } else if (compressed) {
        // Единая геометрия с prep-карточкой: раскладка берётся из
        // layoutForRange события по его ПОЛНОМУ диапазону (range-key,
        // keyForRange) — упаковка сдвигает мини-капсулу вместе с карточкой.
        // Классическая prep-коллизия: prep-пилюля время-истинна
        // (prepPillTop/Bottom — головка «18:20» честная, хвост на головке
        // своей пилюли), карточка цепочки не отражает её время.
        final evLayout = mapper!.layoutForRange(evRange);
        top = evLayout.prepPillTop ??
            evLayout.prepTop ??
            mapper!.yFor(range.end) - TimelineBlockMetrics.prepMinHeight;
        bottom = evLayout.prepPillBottom ??
            top + (evLayout.prepHeight ?? TimelineBlockMetrics.prepMinHeight);
      } else {
        top = mapper!.yFor(range.start);
        bottom = mapper!.yFor(range.end);
      }
      if (bottom - top < 10) continue;
      // Prep-коллизия (Сжатый): prep-пилюля начинается ровно на границе
      // блоков (bc) — пересечение с растянутой пилюлёй A всего ~11px,
      // иконка «!» не влезала (device-фидбек «удлинить пилюлю»). Удлиняем
      // ПИЛЮЛЮ вверх до верха зоны (карточка остаётся на месте — карточки
      // пакованы вплотную и не наезжают): пересечение становится полным
      // зоном [zoneTop, zoneBottom], иконка влезает.
      final key = TimelineCoordinateMapper.keyForRange(
        CompressOrigin.event,
        evRange,
      );
      for (final zone in collisionZones) {
        if (zone.width == TimelineGeometry.prepPillWidth &&
            zone.pillKeys.contains(key) &&
            zone.bottom > top + 1 &&
            zone.top < top) {
          top = zone.top;
        }
      }
      final rect = Rect.fromLTWH(
        x - TimelineGeometry.prepPillWidth / 2,
        top + 1,
        TimelineGeometry.prepPillWidth,
        bottom - top - 2,
      );
      final rrect = RRect.fromRectAndRadius(
        rect,
        const Radius.circular(TimelineGeometry.prepPillWidth / 2),
      );
      prepRects.add((rrect, color));
      // Prep-капсула принадлежит своему событию: ключ — range-ключ события
      // (тот же, что у его пилюли и зоны).
      prepRectByKey[key] = rrect;
      prepStroke.color = color.withValues(alpha: 0.5);
      canvas.drawRRect(rrect, prepStroke);
    }

    // Пилюли событий (Pill Nodes): капсула 30px с полным скруглением.
    // Геометрия берётся из mapper.layoutForRange — та же, что у карточки
    // справа, поэтому верхний/нижний края капсулы и карточки совпадают
    // пиксель-в-пиксель. В «Шкале» с коллизиями карточки режутся границами
    // (layout.pillTop/pillBottom), а пилюли остаются время-истинными:
    // пересечение пилюль и есть видимая коллизия. Капсула полностью
    // непрозрачная (solid), цвет тот же, что линия/активность на участке;
    // контрастная белая иконка в верхней круглой «головке» капсулы.
    final pillFill = Paint()..style = PaintingStyle.fill;
    final pillStroke = Paint()
      ..style = PaintingStyle.stroke
      ..strokeWidth = 1.5;
    final iconPainter = TextPainter(textDirection: TextDirection.ltr);
    final pillRectByKey = <String, RRect>{};
    final drawnPills = drawnPillSpans(
      mapper: mapper,
      dayStart: dayStart,
      pxPerHour: pxPerHour,
      ranges: [for (final (range, _, _) in pills) range],
    );
    for (final (i, (range, color, icon)) in pills.indexed) {
      final top = drawnPills[i].top;
      final height = drawnPills[i].bottom - top;
      pillRectByKey[TimelineCoordinateMapper.keyForRange(
        CompressOrigin.event,
        range,
      )] = RRect.fromRectAndRadius(
        Rect.fromLTWH(
          TimelineGeometry.axisX - TimelineGeometry.pillWidth / 2,
          top,
          TimelineGeometry.pillWidth,
          height,
        ),
        const Radius.circular(TimelineGeometry.pillRadius),
      );
      // Зоны пересечения внутри этой пилюли: иконка в головке не должна
      // попадать в зону — спускается ниже неё.
      final ownZones = [
        for (final z in collisionZones)
          if (z.top >= top - 0.5 && z.bottom <= top + height + 0.5) z,
      ];
      _paintPill(
        canvas,
        iconPainter,
        pillFill,
        pillStroke,
        top: top,
        height: height,
        color: color,
        icon: icon,
        zones: ownZones,
      );
      // «Нужен исполнитель»: ореол вокруг пилюли — броско и без новых
      // цветов (янтарь статусной палитры = нужно действие).
      final pillKey = TimelineCoordinateMapper.keyForRange(
        CompressOrigin.event,
        range,
      );
      if (attentionKeys.contains(pillKey)) {
        final halo = Paint()
          ..style = PaintingStyle.stroke
          ..strokeWidth = 1.5
          ..color = TimelinePalette.statusHunger.withValues(alpha: 0.6);
        canvas.drawRRect(pillRectByKey[pillKey]!.inflate(3), halo);
      }
      // Диапазон НАРИСОВАННОЙ пилюли (клампы учтены) — для меток времени.
      drawnPills.add((top: top, bottom: top + height));
    }

    // Подписи времени у пилюль: слева (в колонке времени) начало на верхней
    // кромке и конец на нижней. Раскладка берётся ИЗВНЕ ([timeLabels] от
    // экрана: движок [pillLabelLayout] разрулил видимость, дубли с осевыми
    // метками часов подавлены, близкие разные тексты развезены по Y).
    // Fallback (null) — старый внутренний расчёт [pillLabelVisibility]:
    // подписи близких пилюль наезжать не могут — у нижней прячется конец.
    final lc = labelColor;
    if (lc != null) {
      final planned = timeLabels;
      final labelPainter = TextPainter(textDirection: TextDirection.ltr);
      if (planned != null) {
        for (final label in planned) {
          final y = label.y;
          if (y < -4 || y > height + 4) continue;
          labelPainter.text = TextSpan(
            text: label.text,
            style: TextStyle(
              fontSize: 10,
              color: lc,
              fontFeatures: const [FontFeature.tabularFigures()],
            ),
          );
          labelPainter.layout(maxWidth: TimelineGeometry.timeColWidth - 6);
          labelPainter.paint(
            canvas,
            Offset(
              TimelineGeometry.timeLabelX(labelPainter.width),
              y - 6,
            ),
          );
        }
      } else if (drawnPills.isNotEmpty) {
        final visibility = pillLabelVisibility(drawnPills);
        // Данные пилюль по индексу — те же pills (порядок совпадает).
        final timeTexts = <(String, String)>[
          for (final (range, _, _) in pills)
            (_hhmm(range.start), _hhmm(range.end)),
        ];
        for (final label in visibility) {
          if (!label.visible) continue;
          final y = label.isEnd
              ? drawnPills[label.pillIndex].bottom
              : drawnPills[label.pillIndex].top;
          if (y < -4 || y > height + 4) continue;
          final timeText = timeTexts[label.pillIndex];
          labelPainter.text = TextSpan(
            text: label.isEnd ? timeText.$2 : timeText.$1,
            style: TextStyle(
              fontSize: 10,
              color: lc,
              fontFeatures: const [FontFeature.tabularFigures()],
            ),
          );
          labelPainter.layout(maxWidth: TimelineGeometry.timeColWidth - 6);
          labelPainter.paint(
            canvas,
            Offset(
              TimelineGeometry.timeLabelX(labelPainter.width),
              y - 6,
            ),
          );
        }
      }
    }

    // Зоны пересечения пилюль: общая область коллизии — контрастно
    // противоположный цвет поверх обеих капсул. ФОРМА — ЧЕСТНОЕ пересечение
    // НАРИСОВАННЫХ капсул по ключам зоны ([collisionZonePath]): совпадает
    // с капсулами пиксель-в-пиксель (нет выглядывающих каёмок) и не
    // вырождается в круг при капсулах разных ширин (пилюля 30 + prep 24).
    // Цвет — инверсия цвета капсулы ([collisionZoneColor], движок);
    // потерянная строка zoneFill.color давала ЧЁРНУЮ зону (device-фидбек).
    final zoneFill = Paint()..style = PaintingStyle.fill;
    final zoneIcon = TextPainter(textDirection: TextDirection.ltr);
    for (final zone in collisionZones) {
      final h = zone.bottom - zone.top;
      if (h <= 1) continue;
      final rect = Rect.fromLTWH(
        x - zone.width / 2,
        zone.top,
        zone.width,
        h,
      );
      // Капсулы зоны: обе пилюли (или пилюля + prep-капсула) по ключам.
      // Строгий допуск 0.5px: prep-капсула B и событие B касаются зоны
      // КРАЕМ (prep.bottom == event.top == граница зоны) — не включать,
      // иначе пересечение выродится в линию.
      final zonePills = <RRect>[];
      for (final key in zone.pillKeys) {
        for (final pill in [pillRectByKey[key], prepRectByKey[key]]) {
          if (pill != null &&
              pill.top < zone.bottom - 0.5 &&
              pill.bottom > zone.top + 0.5) {
            zonePills.add(pill);
          }
        }
      }
      zoneFill.color = zone.color;
      final zonePath = collisionZonePath(rect, zonePills);
      canvas.drawPath(zonePath, zoneFill);
      // Иконка «!» внутри ФАКТИЧЕСКОГО пересечения капсул (центр границ
      // пути, не зоны: у prep-коллизии пересечение уже зоны — иконка на
      // зоне вылезала за дуги, device-фидбек). ТОЛЬКО рисование: тап-цель —
      // отдельный Positioned + GestureDetector в _buildPersonalCanvas
      // (AGENTS.md §8: CustomPainter не делает хит-тесты).
      final pathBounds = zonePath.getBounds();
      final pathH = pathBounds.height;
      if (pathH >= 10) {
        const glyph = '!';
        zoneIcon.text = TextSpan(
          text: glyph,
          style: TextStyle(
            // Размер вписан в высоту пересечения (кап 16), цвет контрастен
            // зоне: контрастный цвет зоны тёмный/яркий — белый на обоих.
            fontSize: math.min(14.0, pathH - 3).clamp(9.0, 16.0),
            fontWeight: FontWeight.w900,
            color: Colors.white,
          ),
        );
        zoneIcon.layout();
        zoneIcon.paint(
          canvas,
          Offset(
            pathBounds.center.dx - zoneIcon.width / 2,
            pathBounds.center.dy - zoneIcon.height / 2,
          ),
        );
      }
    }
    // Контур prep-мини-капсулы читается сквозь зону пересечения:
    // перерисовываем обводку, ограниченную зонами.
    for (final (rrect, color) in prepRects) {
      final ownZones = [
        for (final zone in collisionZones)
          if (zone.top >= rrect.top - 0.5 && zone.bottom <= rrect.bottom + 0.5)
            zone,
      ];
      if (ownZones.isEmpty) continue;
      prepStroke.color = color.withValues(alpha: 0.5);
      for (final zone in ownZones) {
        canvas.save();
        canvas.clipRect(Rect.fromLTWH(
          x - TimelineGeometry.prepPillWidth / 2 - 2,
          zone.top,
          TimelineGeometry.prepPillWidth + 4,
          zone.bottom - zone.top,
        ));
        canvas.drawRRect(rrect, prepStroke);
        canvas.restore();
      }
    }
  }

  /// Рисует одну пилюлю события на оси: непрозрачная заливка + обводка 1.5px,
  /// белая иконка в верхней «головке». [zones] — зоны пересечения этой пилюли
  /// с другими (движок коллизий): головка с иконкой не должна попадать в
  /// зону — иконка спускается ниже неё.
  void _paintPill(
    Canvas canvas,
    TextPainter iconPainter,
    Paint pillFill,
    Paint pillStroke, {
    required double top,
    required double height,
    required Color color,
    required IconData? icon,
    List<CollisionZone> zones = const [],
  }) {
    if (height <= 0) return;
    final rect = Rect.fromLTWH(
      TimelineGeometry.axisX - TimelineGeometry.pillWidth / 2,
      top,
      TimelineGeometry.pillWidth,
      height,
    );
    final rrect = RRect.fromRectAndRadius(
      rect,
      const Radius.circular(TimelineGeometry.pillRadius),
    );
    // Капсула полностью непрозрачная (solid), цвет «свой» у капсулы
    // (в будущем — категория задачи: важность/невозможность сдвига);
    // контрастная белая иконка в верхней круглой «головке» капсулы.
    pillFill.color = color;
    canvas.drawRRect(rrect, pillFill);
    pillStroke.color = color.withValues(alpha: 0.85);
    canvas.drawRRect(rrect, pillStroke);
    if (icon != null) {
      // Центр иконки в головке (верхние 30px капсулы); при пересечении
      // пилюль иконка спускается ниже зоны пересечения (правило движка
      // коллизий: иконка не попадает в общую область).
      final iconCenter = pillIconCenterY(
        top: top,
        height: height,
        zones: zones,
      );
      iconPainter.text = TextSpan(
        text: String.fromCharCode(icon.codePoint),
        style: TextStyle(
          fontSize: 16,
          fontFamily: icon.fontFamily,
          package: icon.fontPackage,
          color: Colors.white,
        ),
      );
      iconPainter.layout();
      iconPainter.paint(
        canvas,
        Offset(
          TimelineGeometry.axisX - iconPainter.width / 2,
          iconCenter - iconPainter.height / 2,
        ),
      );
    }
  }

  @override
  bool shouldRepaint(LifeAxisPainter oldDelegate) =>
      pxPerHour != oldDelegate.pxPerHour ||
      dayStart != oldDelegate.dayStart ||
      nowMoment != oldDelegate.nowMoment ||
      widthFree != oldDelegate.widthFree ||
      widthBusy != oldDelegate.widthBusy ||
      labelColor != oldDelegate.labelColor ||
      !identical(pills, oldDelegate.pills) ||
      !identical(prepPills, oldDelegate.prepPills) ||
      !identical(threadStops, oldDelegate.threadStops) ||
      !identical(mapper, oldDelegate.mapper) ||
      !identical(slots, oldDelegate.slots) ||
      !identical(timeLabels, oldDelegate.timeLabels) ||
      attentionKeys.length != oldDelegate.attentionKeys.length ||
      !attentionKeys.containsAll(oldDelegate.attentionKeys);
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
      color != oldDelegate.color ||
      gap != oldDelegate.gap ||
      radius != oldDelegate.radius;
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
  bool shouldRepaint(SleepZonePainter oldDelegate) =>
      color != oldDelegate.color;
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
    this.attentionKeys = const {},
    this.nowMoment,
    this.mapper,
    this.columnCenterX = 0,
    this.widthFree = 3.0,
    this.widthBusy = 6.0,
    this.pillWidth = 0.0,
    this.icons = const <IconData?>[],
    this.prepCapsules = const <(TimeRange, TimeRange, Color, bool, String)>[],
    this.maskedColor,
    this.collisionZones = const <CollisionZone>[],
    this.threadBottom,
  });

  final DateTime dayStart;
  final double pxPerHour;

  /// Остановки градиента по часам; последний hour=24 завершает сутки.
  final List<ThreadStop> stops;

  /// Капсулы занятости: интервал + цвет + маскировка + ключ события
  /// (range-ключ [keyForRange] — события могут начинаться в одну минуту,
  /// keyFor(start) коллизировал). Маскированные рисуются штриховкой,
  /// если задан [hatchColor].
  final List<(TimeRange, Color, bool masked, String key)> capsules;
  final Color? hatchColor;

  /// Range-ключи пилюль «нужен исполнитель» (время стоит, исполнитель не
  /// назван): вокруг такой пилюли — янтарный ореол статусной палитры.
  final Set<String> attentionKeys;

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

  /// Ширина «пилюли» события (Pill Nodes, стиль Structured): 0 - пилюли
  /// не рисуются (невыделенная нить: только узкие капсулы widthBusy).
  final double pillWidth;

  /// Иконки событий, параллельно [capsules]: null - капсула без иконки.
  final List<IconData?> icons;

  /// Mini-капсулы prep-буферов: диапазон + цвет + ключ события
  /// (пунктирная зона дороги).
  final List<(TimeRange, TimeRange, Color, bool, String)> prepCapsules;

  /// Цвет пилюли СКРЫТОГО события (device-фидбек «серым с косой штриховкой»):
  /// null — маскированные капсулы рисуются как раньше (узкие полосы 0.25).
  /// Задан — маскированные события выделенной нити рисуются полными пилюлями
  /// (pillWidth), но серыми с диагональной штриховкой, без иконки.
  final Color? maskedColor;

  /// Зоны пересечения пилюль этой нити с пилюлями/prep соседних нитей
  /// (координаты — канвы зоны нитей): рисуются контрастной заливкой с «!»,
  /// иконки пилюль спускаются ниже зоны (device-фидбек «сдвинуть иконку
  /// ниже пересечения»).
  final List<CollisionZone> collisionZones;

  /// Низ контента дня: нить обрезается вместе с ним, как на личной канве
  /// ([LifeAxisPainter] получает тот же клип) — device-фидбек A15 «нить
  /// группы не должна уходить ниже карточек». null — клипа нет (24:00).
  final double? threadBottom;

  @override
  void paint(Canvas canvas, Size size) {
    final height = mapper?.heightForRange() ?? 24 * pxPerHour;
    final x = columnCenterX;

    if (mapper != null) {
      _paintMapped(canvas, x, height);
    } else {
      // Без сжатой раскладки: нить целиком, остановки градиента равномерны
      // по суткам (24 часа), факт/прогноз не разделяется.
      final w = widthFree;
      final colors = [for (final s in stops) s.color];
      if (colors.length >= 2) {
        final paint = Paint()
          ..style = PaintingStyle.fill
          ..shader = LinearGradient(
            begin: Alignment.topCenter,
            end: Alignment.bottomCenter,
            colors: colors,
          ).createShader(Rect.fromLTWH(x - w / 2, 0, w, height));
        canvas.drawRRect(
          RRect.fromRectAndRadius(
            Rect.fromLTWH(x - w / 2, 0, w, height),
            Radius.circular(w / 2),
          ),
          paint,
        );
      }
    }

    // Mini-капсулы prep-буферов: пунктирный контур, ширина prepPillWidth.
    // ЕДИНАЯ геометрия с prep-карточкой (device-фидбек «выравнивание»):
    // в Сжатом раскладка берётся из layoutForRange события (range.end ==
    // начало события) — упаковка сдвигает мини-капсулу вместе с карточкой;
    // в Шкале — время-истинные Y. Ключи и зоны — как в личном пейнтере.
    final compressedMode =
        mapper != null && mapper!.mode == TimelineScaleMode.compressed;
    final pillRectByKey = <String, RRect>{};
    final prepRectByKey = <String, RRect>{};
    if (pillWidth > 0 && prepCapsules.isNotEmpty) {
      final prepPaint = Paint()
        ..style = PaintingStyle.stroke
        ..strokeWidth = 1.1;
      // (диапазон prep, диапазон СОБЫТИЯ, цвет, ключ события): раскладка
      // prep-капсулы читается по полному диапазону события (range-key,
      // keyForRange) — keyFor(start) коллизировал при равных стартах.
      for (final (range, evRange, color, masked, key) in prepCapsules) {
        double top;
        double bottom;
        if (mapper == null) {
          top = timeToY(dayStart, range.start, pxPerHour);
          bottom = timeToY(dayStart, range.end, pxPerHour);
        } else if (compressedMode) {
          // Классическая prep-коллизия: prep-пилюля время-истинна
          // (prepPillTop/Bottom), иначе — упакованная prep-карточка.
          final evLayout = mapper!.layoutForRange(evRange);
          top = evLayout.prepPillTop ??
              evLayout.prepTop ??
              mapper!.yFor(range.end) - TimelineBlockMetrics.prepMinHeight;
          bottom = evLayout.prepPillBottom ??
              top + (evLayout.prepHeight ?? TimelineBlockMetrics.prepMinHeight);
        } else {
          top = mapper!.yFor(range.start);
          bottom = mapper!.yFor(range.end);
        }
        if (bottom - top < 10) continue;
        // Prep-коллизия: prep-пилюля удлиняется ВВЕРХ до верха зоны —
        // пересечение с пилюлей A становится полным зоном, «!» влезает
        // (гоч §8, личный пейнтер делает то же).
        for (final zone in collisionZones) {
          if (zone.width == TimelineGeometry.prepPillWidth &&
              zone.pillKeys.contains(key) &&
              zone.bottom > top + 1 &&
              zone.top < top) {
            top = zone.top;
          }
        }
        final rect = Rect.fromLTWH(
          x - TimelineGeometry.prepPillWidth / 2,
          top + 1,
          TimelineGeometry.prepPillWidth,
          bottom - top - 2,
        );
        final rrect = RRect.fromRectAndRadius(
          rect,
          const Radius.circular(TimelineGeometry.prepPillWidth / 2),
        );
        // Скрытое событие — серая prep-капсула (маскированный стиль
        // пилюли), открытое — цветом домена: prep-пилюли на всех нитях
        // не светят приватность.
        prepPaint.color = masked
            ? (maskedColor ?? const Color(0xFF9E9E9E)).withValues(alpha: 0.5)
            : color.withValues(alpha: 0.5);
        canvas.drawRRect(rrect, prepPaint);
        // Prep-капсула принадлежит своему событию (ключ передаётся в
        // кортеже — range-ключ события, как у его пилюли).
        prepRectByKey[key] = rrect;
      }
    }

    // Капсулы занятости поверх нити. Геометрия пилюль — [drawnPillSpans]
    // (layoutForRange + pillTop/pillBottom + кламп минимальной высоты), та
    // же функция, что рисует личную ось и считает метки: карточки выбранного
    // и пилюли нитей совпадают пиксель-в-пиксель (device-фидбек «карточки
    // не выровнены по пилюлям»). На выделенной нити (pillWidth > 0) —
    // вытянутые вертикальные «пилюли» с иконкой в голове; на невыделенных -
    // узкие капсулы Radius 4 без иконок.
    final capsule = Paint()..style = PaintingStyle.fill;
    final pillSpans = drawnPillSpans(
      mapper: mapper,
      dayStart: dayStart,
      pxPerHour: pxPerHour,
      ranges: [for (final (range, _, _, _) in capsules) range],
    );
    for (var i = 0; i < capsules.length; i++) {
      final (range, color, masked, key) = capsules[i];

      if (pillWidth > 0 && (!masked || maskedColor != null)) {
        // Пилюля: та же геометрия и стиль, что на личном экране
        // (LifeAxisPainter._paintPill): непрозрачная заливка цветом
        // события, обводка 1.5px, белая иконка в верхней «головке».
        // СКРЫТАЯ ([maskedColor] задан) — та же геометрия, но серым
        // с диагональной штриховкой и иконкой «скрыто/недоступно»
        // (device-фидбек: «пилюли, про которые пользователь не дал
        // информации — серым с косой штриховкой, нужна иконка»).
        final top = pillSpans[i].top;
        final pillH = pillSpans[i].bottom - top;
        final rect = Rect.fromLTWH(
          x - pillWidth / 2,
          top,
          pillWidth,
          pillH,
        );
        final rrect = RRect.fromRectAndRadius(
          rect,
          const Radius.circular(TimelineGeometry.pillRadius),
        );
        pillRectByKey[key] = rrect;
        final icon = i < icons.length ? icons[i] : null;
        // Зоны пересечения внутри этой пилюли: иконка в головке не должна
        // попадать в зону — спускается ниже неё (как на личном экране,
        // device-фидбек «сдвинуть иконку ниже пересечения»).
        final ownZones = [
          for (final z in collisionZones)
            if (z.top >= top - 0.5 && z.bottom <= top + pillH + 0.5) z,
        ];
        if (masked) {
          final gray = maskedColor!;
          capsule.color = gray.withValues(alpha: 0.12);
          canvas.drawRRect(rrect, capsule);
          capsule.style = PaintingStyle.stroke;
          capsule.strokeWidth = 1.5;
          capsule.color = gray.withValues(alpha: 0.45);
          canvas.drawRRect(rrect, capsule);
          capsule.style = PaintingStyle.fill;
          DiagonalHatchPainter(
            color: gray.withValues(alpha: 0.28),
            gap: 5,
            radius: TimelineGeometry.pillRadius,
          ).paint(canvas, rect.size, offset: rect.topLeft);
        } else {
          capsule.color = color;
          canvas.drawRRect(rrect, capsule);
          capsule.style = PaintingStyle.stroke;
          capsule.strokeWidth = 1.5;
          capsule.color = color.withValues(alpha: 0.85);
          canvas.drawRRect(rrect, capsule);
          capsule.style = PaintingStyle.fill;
          if (attentionKeys.contains(key)) {
            // «Нужен исполнитель»: ореол вокруг пилюли — броско и без
            // новых цветов (янтарь статусной палитры = нужно действие).
            capsule.style = PaintingStyle.stroke;
            capsule.strokeWidth = 1.5;
            capsule.color =
                TimelinePalette.statusHunger.withValues(alpha: 0.6);
            canvas.drawRRect(rrect.inflate(3), capsule);
            capsule.style = PaintingStyle.fill;
          }
        }
        // Иконка в верхней «головке» пилюли: у обычной — белая иконка
        // активности, у скрытой — серая «глаз закрыт» (скрыто/недоступно).
        if (icon != null) {
          final painter = TextPainter(textDirection: TextDirection.ltr)
            ..text = TextSpan(
              text: String.fromCharCode(icon.codePoint),
              style: TextStyle(
                fontSize: 16,
                fontFamily: icon.fontFamily,
                package: icon.fontPackage,
                color: masked ? maskedColor : Colors.white,
              ),
            )
            ..layout();
          final iconCenter = pillIconCenterY(
            top: top,
            height: pillH,
            zones: ownZones,
          );
          painter.paint(
            canvas,
            Offset(
              x - painter.width / 2,
              iconCenter - painter.height / 2,
            ),
          );
        }
      } else {
        final top = mapper?.yFor(range.start) ??
            timeToY(dayStart, range.start, pxPerHour);
        final bottom =
            mapper?.yFor(range.end) ?? timeToY(dayStart, range.end, pxPerHour);
        final h = (bottom - top).clamp(4.0, double.infinity);
        final rect = Rect.fromLTWH(x - widthBusy / 2, top, widthBusy, h);
        capsule.color = masked ? color.withValues(alpha: 0.25) : color;
        canvas.drawRRect(
          RRect.fromRectAndRadius(rect, const Radius.circular(4)),
          capsule,
        );
        if (masked && hatchColor != null) {
          DiagonalHatchPainter(
            color: hatchColor!,
            gap: 5,
            radius: 4,
          ).paint(canvas, rect.size, offset: rect.topLeft);
        }
      }
    }

    // Зоны пересечения пилюль этой нити: общая область коллизии —
    // контрастно противоположный цвет поверх обеих капсул, форма — ЧЕСТНОЕ
    // пересечение НАРИСОВАННЫХ капсул по ключам зоны ([collisionZonePath]),
    // «!» в центре пересечения (device-фидбек «показывать коллизии между
    // пилюлями как в личном режиме»). Тап-цель — отдельный Positioned +
    // GestureDetector в _buildGroupCanvas (CustomPainter не делает хиты).
    final zoneFill = Paint()..style = PaintingStyle.fill;
    final zoneIcon = TextPainter(textDirection: TextDirection.ltr);
    for (final zone in collisionZones) {
      final h = zone.bottom - zone.top;
      if (h <= 1) continue;
      final rect = Rect.fromLTWH(
        x - zone.width / 2,
        zone.top,
        zone.width,
        h,
      );
      final zonePills = <RRect>[];
      for (final key in zone.pillKeys) {
        for (final pill in [pillRectByKey[key], prepRectByKey[key]]) {
          if (pill != null &&
              pill.top < zone.bottom - 0.5 &&
              pill.bottom > zone.top + 0.5) {
            zonePills.add(pill);
          }
        }
      }
      zoneFill.color = zone.color;
      final zonePath = collisionZonePath(rect, zonePills);
      canvas.drawPath(zonePath, zoneFill);
      final pathBounds = zonePath.getBounds();
      final pathH = pathBounds.height;
      if (pathH >= 10) {
        zoneIcon.text = TextSpan(
          text: '!',
          style: TextStyle(
            fontSize: math.min(14.0, pathH - 3).clamp(9.0, 16.0),
            fontWeight: FontWeight.w900,
            color: Colors.white,
          ),
        );
        zoneIcon.layout();
        zoneIcon.paint(
          canvas,
          Offset(
            pathBounds.center.dx - zoneIcon.width / 2,
            pathBounds.center.dy - zoneIcon.height / 2,
          ),
        );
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
    // Клип по контенту дня (device-фидбек A15 «нить ниже карточек»):
    // нить заканчивается вместе с последним контентом, не тянется до 24:00.
    final h = threadBottom == null
        ? totalHeight
        : threadBottom!.clamp(0.0, totalHeight);
    final nowY = nowMoment == null ? null : m.yFor(nowMoment!);
    // Градиент нити — ОДИН на сутки, с остановками, выровненными через
    // mapper.yFor: в сжатой раскладке часовые stop'ы едут по сегментам, и
    // цвет синхронен карточкам (device-фидбек: «синий тянется далеко после
    // карточки сна»). Дубли stop'ов дают резкую смену цвета на границе.
    final w = widthFree;
    final colors = [for (final s in stops) s.color];
    final aligned = [
      for (final s in stops)
        (m.yFor(dayStart.add(Duration(hours: s.hour))) / h).clamp(0.0, 1.0),
    ];
    aligned[0] = 0.0;
    aligned[aligned.length - 1] = 1.0;
    final shader = LinearGradient(
      begin: Alignment.topCenter,
      end: Alignment.bottomCenter,
      colors: colors,
      stops: aligned,
    ).createShader(Rect.fromLTWH(x - w / 2, 0, w, h));
    final paint = Paint()
      ..style = PaintingStyle.fill
      ..shader = shader;
    final faded = Paint()
      ..style = PaintingStyle.fill
      ..shader = LinearGradient(
        begin: Alignment.topCenter,
        end: Alignment.bottomCenter,
        colors: [for (final c in colors) c.withValues(alpha: c.a * 0.55)],
        stops: aligned,
      ).createShader(Rect.fromLTWH(x - w / 2, 0, w, h));

    void paintDashed(RRect clip, double from) {
      // Пунктир прогноза: полоски 5px с шагом 9px, прозрачность 0.55.
      canvas.save();
      canvas.clipRRect(clip);
      var y = from;
      while (y < clip.bottom) {
        final end = (y + 5).clamp(0.0, clip.bottom);
        canvas.drawRect(Rect.fromLTWH(x - w / 2, y, w, end - y), faded);
        y += 9;
      }
      canvas.restore();
    }

    // ГЛАДКАЯ нить (device-фидбек «вертикальные линии разбиты на части»):
    // ОДИН прямоугольник на весь день вместо RRect на каждый сегмент —
    // стыки сегментных капсул читались как разрывы линии. Сегменты важны
    // только для выравнивания остановок градиента (выше), геометрия нити
    // непрерывна: скруглены только торцы, факт — сплошной до «сейчас»,
    // ниже — пунктир (прогноз) клипом к тому же контуру.
    final full = RRect.fromRectAndRadius(
      Rect.fromLTWH(x - w / 2, 0, w, h),
      Radius.circular(w / 2),
    );
    if (nowY == null || nowY <= 0) {
      if (nowY == null) {
        canvas.drawRRect(full, paint);
      } else {
        paintDashed(full, 0);
      }
      return;
    }
    final solid = nowY.clamp(0.0, h);
    canvas.drawRRect(
      RRect.fromRectAndRadius(
        Rect.fromLTWH(x - w / 2, 0, w, solid),
        Radius.circular(w / 2),
      ),
      paint,
    );
    if (solid < h) {
      paintDashed(full, solid);
    }
  }

  @override
  bool shouldRepaint(ParticipantThreadPainter oldDelegate) =>
      pxPerHour != oldDelegate.pxPerHour ||
      dayStart != oldDelegate.dayStart ||
      nowMoment != oldDelegate.nowMoment ||
      columnCenterX != oldDelegate.columnCenterX ||
      widthFree != oldDelegate.widthFree ||
      widthBusy != oldDelegate.widthBusy ||
      pillWidth != oldDelegate.pillWidth ||
      !identical(icons, oldDelegate.icons) ||
      !identical(prepCapsules, oldDelegate.prepCapsules) ||
      !identical(stops, oldDelegate.stops) ||
      !identical(capsules, oldDelegate.capsules) ||
      !identical(mapper, oldDelegate.mapper) ||
      !identical(collisionZones, oldDelegate.collisionZones) ||
      threadBottom != oldDelegate.threadBottom ||
      maskedColor != oldDelegate.maskedColor ||
      attentionKeys.length != oldDelegate.attentionKeys.length ||
      !attentionKeys.containsAll(oldDelegate.attentionKeys);
}

/// Горизонтальная связка пилюль ОДНОГО общего события (participantIds > 1)
/// на соседних нитях группового вида: тонкая линия на «шее» пилюль
/// (pillMinHeight от верха), цвет события (скрытое — серым).
/// Рисуется ПОСЛЕ нитей: связка читается как «одна задача у всех».
class ThreadLinksPainter extends CustomPainter {
  ThreadLinksPainter({required this.links});

  final List<ThreadPillLink> links;

  @override
  void paint(Canvas canvas, Size size) {
    final paint = Paint()
      ..style = PaintingStyle.stroke
      ..strokeWidth = 2
      ..strokeCap = StrokeCap.round;
    for (final link in links) {
      paint.color = link.color;
      canvas.drawLine(
        Offset(link.fromX, link.y),
        Offset(link.toX, link.y),
        paint,
      );
    }
  }

  @override
  bool shouldRepaint(ThreadLinksPainter oldDelegate) =>
      !identical(links, oldDelegate.links);
}

/// Связка пилюль общего события между двумя соседними нитями.
class ThreadPillLink {
  const ThreadPillLink({
    required this.fromX,
    required this.toX,
    required this.y,
    required this.color,
  });

  final double fromX;
  final double toX;
  final double y;
  final Color color;
}

/// Ссылка на ноду для позиционирования карточек/бейджей.
class TimelineEntry {
  TimelineEntry({required this.node, required this.domainColor});

  final SchedulableRef node;
  final Color domainColor;
}

/// Выбор домена для ноды: сначала домены-предки ноды на любой глубине
/// ([SchedulableRef.domainIds] - «Домен → Список → Задача»), затем первый
/// домен, чей children содержит модель.
Color domainColorFor(
  Model model,
  Map<String, Domain> domainsById,
  Color fallback, {
  Set<String> domainIds = const {},
}) {
  for (final id in domainIds) {
    if (domainsById.containsKey(id)) return domainColor(id);
  }
  for (final domain in domainsById.values) {
    if (domain.children.containsKey(model.id)) return domainColor(domain.id);
  }
  return fallback;
}

/// Стабильные цвета доменов по id (палитра Linear-ish).
Color domainColor(String domainId) {
  const palette = [
    Color(0xFF30D158), // зелёный
    TimelinePalette.accent, // фиолетовый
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
  if (title.contains('спорт') ||
      title.contains('зал') ||
      title.contains('gym')) {
    return Icons.fitness_center;
  }
  if (title.contains('репетиц') ||
      title.contains('музык') ||
      title.contains('band')) {
    return Icons.music_note;
  }
  if (title.contains('ужин') ||
      title.contains('обед') ||
      title.contains('обед') ||
      title.contains('кухн')) {
    return Icons.dinner_dining;
  }
  if (title.contains('стендап') ||
      title.contains('встреча') ||
      title.contains('митинг')) {
    return Icons.groups_2;
  }
  if (title.contains('врач') || title.contains('клиник')) {
    return Icons.medical_services_outlined;
  }
  return Icons.event_outlined;
}

/// Одна колонка дня в недельном режиме. Личный режим: слева тонкая нить
/// энергии (3px), цветные блоки событий с названием и временем. Групповой:
/// плотный пучок многоцветных нитей участников, факт до «сейчас», пунктир
/// после.
class WeekDayPainter extends CustomPainter {
  WeekDayPainter({
    required this.dayStart,
    required this.pxPerHour,
    required this.slots,
    required this.schedulables,
    required this.participants,
    this.threadWidth,
    this.nowMoment,
    this.labelColor,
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

  /// Цвет вторичного текста подписей в блоках событий.
  final Color? labelColor;

  @override
  void paint(Canvas canvas, Size size) {
    final axisLeft = TimelineGeometry.timeAxisWidth * 0.4;

    if (threadWidth != null && participants.isNotEmpty) {
      // Общие окна «все свободны»: инверсия объединённой занятости всех
      // участников — зелёные зоны синхронизации поперёк колонки дня.
      final busy = <TimeRange>[];
      // Нода домена с хозяевами занимает их нити — как дневные пилюли
      // (SchedulableRef.onThread: исполнитель, если назван, иначе
      // участники); прочие ноды — как раньше: нить владельца контекста или
      // прямая связь.
      bool onStrip(SchedulableRef ref, String userId) => ref.isAssigned
          ? ref.owners.contains(userId)
          : ref.ownerUserId == userId || ref.model.parents[userId] != null;
      for (final ref in schedulables) {
        if (ref.timeRange == null) continue;
        final involved = participants.any((u) => onStrip(ref, u.id));
        if (involved) busy.add(ref.timeRange!);
      }
      busy.sort((a, b) => a.start.compareTo(b.start));
      final merged = <TimeRange>[];
      for (final range in busy) {
        if (merged.isNotEmpty && !range.start.isAfter(merged.last.end)) {
          final last = merged.removeLast();
          merged.add(TimeRange(
            start: last.start,
            end: range.end.isAfter(last.end) ? range.end : last.end,
          ));
        } else {
          merged.add(range);
        }
      }
      final dayEnd = dayStart.add(const Duration(hours: 24));
      final green = Paint()..style = PaintingStyle.fill;
      var cursor = dayStart;
      for (final range in merged) {
        if (range.start.isAfter(cursor)) {
          green.color = const Color(0xFF30D158).withValues(alpha: 0.14);
          canvas.drawRRect(
            RRect.fromRectAndRadius(
              Rect.fromLTWH(
                axisLeft,
                timeToY(dayStart, cursor, pxPerHour),
                threadWidth! * participants.length,
                timeToY(dayStart, range.start, pxPerHour) -
                    timeToY(dayStart, cursor, pxPerHour),
              ),
              const Radius.circular(2),
            ),
            green,
          );
        }
        if (range.end.isAfter(cursor)) cursor = range.end;
      }
      if (cursor.isBefore(dayEnd)) {
        green.color = const Color(0xFF30D158).withValues(alpha: 0.14);
        canvas.drawRRect(
          RRect.fromRectAndRadius(
            Rect.fromLTWH(
              axisLeft,
              timeToY(dayStart, cursor, pxPerHour),
              threadWidth! * participants.length,
              timeToY(dayStart, dayEnd, pxPerHour) -
                  timeToY(dayStart, cursor, pxPerHour),
            ),
            const Radius.circular(2),
          ),
          green,
        );
      }

      // Бейдж количества общих событий дня (задействованы все участники).
      final commonCount = schedulables.where((ref) {
        final tr = ref.timeRange;
        if (tr == null) return false;
        return participants.every((u) => onStrip(ref, u.id));
      }).length;
      if (commonCount > 0) {
        final badgePainter = TextPainter(textDirection: TextDirection.ltr)
          ..text = TextSpan(
            text: '$commonCount',
            style: const TextStyle(
              color: Color(0xFF30D158),
              fontSize: 10,
              fontWeight: FontWeight.w700,
              fontFeatures: [FontFeature.tabularFigures()],
            ),
          )
          ..layout();
        final badgeRect = Rect.fromLTWH(
          axisLeft + threadWidth! * participants.length / 2 - 9,
          2,
          18,
          14,
        );
        green.color = const Color(0xFF30D158).withValues(alpha: 0.2);
        canvas.drawRRect(
          RRect.fromRectAndRadius(badgeRect, const Radius.circular(7)),
          green,
        );
        badgePainter.paint(
          canvas,
          Offset(
            badgeRect.center.dx - badgePainter.width / 2,
            badgeRect.center.dy - badgePainter.height / 2,
          ),
        );
      }

      // Групповой пучок: нить каждого участника - компактная вертикальная
      // полоса занятости, цвет по участнику.
      final thread = Paint()..style = PaintingStyle.fill;
      for (var i = 0; i < participants.length; i++) {
        final x = axisLeft + 4 + i * threadWidth!;
        final userColor = domainColor(participants[i].id);
        for (final ref in schedulables) {
          final tr = ref.timeRange;
          if (tr == null) continue;
          if (!onStrip(ref, participants[i].id)) continue;
          thread.color = userColor.withValues(alpha: 0.55);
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
      // Личный режим: слева нить энергии дня (3px) + блоки событий с
      // названием и временем внутри.
      final threadPaint = Paint()..style = PaintingStyle.fill;
      for (final slot in slots) {
        final energy = energyOf(slot);
        threadPaint.color = energyColor(energy);
        canvas.drawRRect(
          RRect.fromRectAndRadius(
            Rect.fromLTWH(
              axisLeft,
              timeToY(dayStart, slot.range.start, pxPerHour),
              3,
              pxPerHour * 15 / 60 + 0.5,
            ),
            const Radius.circular(1.5),
          ),
          threadPaint,
        );
      }

      final block = Paint()..style = PaintingStyle.fill;
      final textPainter = TextPainter(textDirection: TextDirection.ltr);
      final blocksLeft = axisLeft + 8;
      final blocksWidth = size.width - blocksLeft - 2;
      for (final ref in schedulables) {
        final tr = ref.timeRange;
        if (tr == null) continue;
        final top = timeToY(dayStart, tr.start, pxPerHour);
        final h = (timeToY(dayStart, tr.end, pxPerHour) - top)
            .clamp(3.0, double.infinity);
        // «Нужен исполнитель» заметно и в недельном виде: янтарь
        // статусной палитры вместо цвета блока.
        final color = ref.needsExecutor
            ? TimelinePalette.statusHunger
            : domainColor(ref.model.id);
        block.color = color.withValues(alpha: 0.30);
        canvas.drawRRect(
          RRect.fromRectAndRadius(
            Rect.fromLTWH(blocksLeft, top, blocksWidth, h),
            const Radius.circular(4),
          ),
          block,
        );
        // Подписи внутри блока: название (2 строки) + время, если влезает.
        if (h >= 26 && blocksWidth > 60) {
          textPainter.text = TextSpan(
            children: [
              TextSpan(
                text: ref.model.title,
                style: TextStyle(
                  color: (labelColor ?? const Color(0xFFF5F5F7)),
                  fontSize: 11,
                  fontWeight: FontWeight.w600,
                ),
              ),
              TextSpan(
                text: '\n${_hhmm(tr.start)}',
                style: TextStyle(
                  color: labelColor ??
                      const Color(0xFFF5F5F7).withValues(alpha: 0.7),
                  fontSize: 10,
                  fontFeatures: const [FontFeature.tabularFigures()],
                ),
              ),
            ],
          );
          textPainter.layout(maxWidth: blocksWidth - 6);
          if (textPainter.height <= h - 4) {
            textPainter.paint(canvas, Offset(blocksLeft + 4, top + 3));
          }
        }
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
      threadWidth != oldDelegate.threadWidth ||
      labelColor != oldDelegate.labelColor ||
      !identical(slots, oldDelegate.slots) ||
      !identical(schedulables, oldDelegate.schedulables) ||
      !identical(participants, oldDelegate.participants);
}

String _hhmm(DateTime t) =>
    '${t.hour.toString().padLeft(2, '0')}:${t.minute.toString().padLeft(2, '0')}';
