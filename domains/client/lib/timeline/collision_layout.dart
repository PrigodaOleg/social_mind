/// Движок коллизий «Шкалы» (семантика пользователя):
///
/// - Карточки НИКОГДА не наезжают друг на друга — граница между двумя
///   коллидирующими карточками проходит по ЦЕНТРУ пересечения их пилюль.
/// - Пилюли при коллизиях остаются время-истинными и пересекаются: общая
///   область пересечения меняет цвет на контрастно противоположный.
/// - Карточки имеют минимальную и достаточную высоту для своего текста;
///   если центр пересечения даёт слишком узкий кусок, карточка
///   расширяется вниз (и толкает последующие).
/// - Иконка в головке пилюли не должна попадать в зону пересечения —
///   она спускается ниже неё (рисует пейнтер, см. LifeAxisPainter).
///
/// Чистые функции без Flutter-виджетов — тестируются юнит-тестами.
library;

import 'dart:math' as math;

import 'package:flutter/material.dart';

import 'package:closers/repository/models/models.dart';
import 'package:closers/timeline/coordinate_mapper.dart';
import 'package:closers/timeline/graph_resolver.dart';

/// Зона пересечения пилюль в Y-координатах канвы.
class CollisionZone {
  const CollisionZone({
    required this.top,
    required this.bottom,
    required this.width,
    required this.color,
    this.blend = const Color(0xFF7C5CFF),
    this.pillKeys = const [],
  });

  final double top;
  final double bottom;

  /// Ширина зоны = ширина самой узкой из пересёкшихся пилюль
  /// (событие 30px, prep-мини-капсула 24px).
  final double width;

  /// Инверсный цвет зоны ([collisionZoneColor]).
  final Color color;

  /// Средний цвет пилюль пары — к нему зона плавно переходит к краям:
  /// радиальный градиент «инверсия в центре → цвет пилюль на краю»,
  /// без каемки (device-фидбек: белая обводка зоны некрасива).
  final Color blend;

  /// Ключи событий ([TimelineCoordinateMapper.keyFor], CompressOrigin.event),
  /// чьи пилюли образовали зону (2+ ключей). Нужен тап-цели «!» —
  /// шторка разрешения коллизии получает id обоих событий; пейнтер по ним
  /// находит НАРИСОВАННЫЕ капсулы и рисует зону их честным пересечением.
  final List<String> pillKeys;
}

/// Раскладка одного события: кусок карточки (+ prep-карточка, если есть).
class CollisionEventLayout {
  const CollisionEventLayout({
    required this.cardTop,
    required this.cardHeight,
    required this.pillTop,
    required this.pillBottom,
    this.prepTop,
    this.prepHeight,
  });

  /// Верх/высота карточки события (кусок после разделения коллизий).
  final double cardTop;
  final double cardHeight;

  /// Время-истинный диапазон пилюли на оси (пилюли не режутся границами —
  /// только карточки; пересечение пилюль и показывает коллизию).
  final double pillTop;
  final double pillBottom;

  /// Prep-карточка (пунктирный буфер над событием); null — prep нет.
  final double? prepTop;
  final double? prepHeight;
}

/// Результат раскладки «Шкалы» с коллизиями.
class CollisionLayout {
  const CollisionLayout({
    required this.events,
    required this.zones,
    required this.extraHeight,
  });

  /// Раскладки по ключу [TimelineCoordinateMapper.keyFor] события.
  final Map<String, CollisionEventLayout> events;

  /// Зоны пересечения пилюль (для пейнтера оси).
  final List<CollisionZone> zones;

  /// На сколько минимальные высоты коллидирующих карточек вытолкнули
  /// раскладку за естественную высоту суток — добавить к высоте канвы.
  final double extraHeight;
}

/// Контрастно противоположный цвет зоны пересечения: средний цвет пилюль,
/// оттенок развёрнут на 180°, насыщенность усилена.
Color collisionZoneColor(List<Color> pillColors) {
  assert(pillColors.isNotEmpty);
  var r = 0.0, g = 0.0, b = 0.0;
  for (final c in pillColors) {
    r += c.r * 255;
    g += c.g * 255;
    b += c.b * 255;
  }
  final n = pillColors.length.toDouble();
  final hsl = HSLColor.fromColor(
    Color.fromARGB(255, (r / n).round(), (g / n).round(), (b / n).round()),
  );
  return hsl
      .withHue((hsl.hue + 180) % 360)
      .withSaturation(math.min(1.0, hsl.saturation + 0.3))
      .withLightness(
        hsl.lightness > 0.5
            ? math.max(0.35, hsl.lightness - 0.15)
            : math.min(0.65, hsl.lightness + 0.15),
      )
      .toColor();
}

/// Подпись времени у пилюли (старт/конец): видимость решает
/// [pillLabelVisibility].
class PillTimeLabel {
  PillTimeLabel({
    required this.pillIndex,
    required this.isEnd,
    required this.visible,
    this.dy = 0,
  });

  /// Индекс пилюли (в порядке времени).
  final int pillIndex;

  /// true — метка конца (низ пилюли), false — начала (верх).
  final bool isEnd;

  /// true — метку рисуем, false — НЕ рисуем (наезд на соседнюю подпись
  /// недопустим). Мутабельно: жадная раскладка [pillLabelVisibility] гасит
  /// видимость уже созданных меток.
  bool visible;

  /// Сдвиг по Y от базовой точки (верх/низ пилюли) после развоза с осевой
  /// меткой времени ([pillLabelLayout]); 0 — метка на базовой точке.
  double dy;
}

/// Правило видимости подписей времени пилюль: у КАЖДОЙ пилюли слева
/// подписаны начало и конец, но подписи близких пилюль наезжать не
/// могут. Раскладка жадная по Y (сверху вниз): метка, наезжающая на
/// последнюю размещённую, прячется. Приоритет: метки НАЧАЛА важнее —
/// если наезжают метка конца (верхней пилюли) и метка начала (нижней),
/// прячется КОНЕЦ; если наезжают две метки конца — прячется конец
/// нижней (поздней) пилюли; две метки начала наезжают только у
/// пилюль с почти равным началом — прячется начало поздней.
///
/// Чистая функция: [pills] — вертикальные диапазоны пилюль в Y канвы,
/// [labelHeight] — вертикальный размер подписи (шрифт 10px ≈ 12px).
/// Возвращает по одному элементу на каждую метку (start+end каждой
/// пилюли), в порядке (pillIndex, !isEnd).
List<PillTimeLabel> pillLabelVisibility(
  List<({double top, double bottom})> pills, {
  double labelHeight = 12,
}) {
  // Кандидаты: у пилюли с top≈bottom (пилюля почти точки) начало и
  // конец совпадают — конец всё равно прячется правилом ниже.
  final candidates = <_LabelCandidate>[
    for (var i = 0; i < pills.length; i++) ...[
      _LabelCandidate(pillIndex: i, y: pills[i].top, isEnd: false),
      _LabelCandidate(pillIndex: i, y: pills[i].bottom, isEnd: true),
    ],
  ]..sort((a, b) {
      final byY = a.y.compareTo(b.y);
      if (byY != 0) return byY;
      // Равные Y: метка начала имеет приоритет над меткой конца.
      return a.isEnd ? 1 : -1;
    });

  final visible = <_LabelCandidate>[];
  final result = <PillTimeLabel>[];
  for (final cand in candidates) {
    var hidden = false;
    // Наезд проверяем со всеми видимыми метками (не только последней):
    // после сокрытия промежуточной метки предыдущие остаются.
    while (true) {
      _LabelCandidate? collider;
      for (final placed in visible) {
        if ((cand.y - placed.y).abs() < labelHeight) {
          collider = placed;
          break;
        }
      }
      final hit = collider;
      if (hit == null) break;
      // Приоритет: конец прячется в пользу начала; из двух однотипных
      // прячется позднейшая (нижняя).
      if (!cand.isEnd && hit.isEnd) {
        // Метка конца верхней пилюли уступает место метке начала.
        visible.remove(hit);
        result.firstWhere((l) =>
                l.pillIndex == hit.pillIndex &&
                l.isEnd == hit.isEnd)
            .visible = false;
        continue; // перепроверить cand с новой последней видимой.
      }
      // cand прячется (конец против чего угодно, начало против начала).
      hidden = true;
      break;
    }
    if (!hidden) visible.add(cand);
    result.add(PillTimeLabel(
      pillIndex: cand.pillIndex,
      isEnd: cand.isEnd,
      visible: !hidden,
    ));
  }
  return result;
}

/// Итог раскладки меток пилюль с координацией с осевыми метками времени
/// (часы «Шкалы» / boundary-метки сжатого режима).
class PillLabelLayout {
  const PillLabelLayout({required this.labels, required this.suppressedAxis});

  /// Метки пилюль — тот же порядок, что вернёт [pillLabelVisibility].
  final List<PillTimeLabel> labels;

  /// Индексы осевых меток (в переданном списке [axisLabels]), подавленные
  /// метками пилюль с СОВПАВШИМ текстом: ось метку не рисует — иначе в
  /// колонке времени дубли («11:0011:00»). Метка пилюли всегда важнее.
  final Set<int> suppressedAxis;
}

/// Колонка меток времени читается сверху вниз как хронология (device-
/// фидбек «метки перемешиваются»: в Шкале разрезанные карточки движка
/// ставят конец перекрытого события ВЫШЕ начала следующего — «19:30» над
/// «19:00»). Метки сортируются по Y; инверсия (время метки не больше
/// времени предыдущей сохранённой) выбрасывает ПРЕДЫДУЩИЕ метки с
/// временем >= текущего и сохраняет текущую: позиция нижней метки —
/// настоящая граница карточки, верхняя — артефакт среза. «00:00»
/// трактуется как конец суток (1440), если это не первая метка колонки.
List<({String text, double y})> monotonicTimeLabels(
  List<({String text, double y})> labels,
) {
  int minutesOf(String text) {
    final parts = text.split(':');
    if (parts.length != 2) return -1;
    final h = int.tryParse(parts[0]);
    final m = int.tryParse(parts[1]);
    if (h == null || m == null || h < 0 || h > 23 || m < 0 || m > 59) {
      return -1;
    }
    return h * 60 + m;
  }

  final sorted = [...labels]..sort((a, b) => a.y.compareTo(b.y));
  final out = <({String text, double y})>[];
  final norms = <int>[];
  for (final l in sorted) {
    final t = minutesOf(l.text);
    if (t < 0) continue;
    final tNorm = (t == 0 && out.isNotEmpty) ? 24 * 60 : t;
    while (out.isNotEmpty && norms.last >= tNorm) {
      out.removeLast();
      norms.removeLast();
    }
    out.add(l);
    norms.add(tNorm);
  }
  return out;
}

/// Раскладка меток времени пилюль с учётом осевых меток (см. [PillLabelLayout]).
/// 1. Видимость внутри пилюль решает [pillLabelVisibility] (как раньше).
/// 2. Для каждой осевой метки ищем видимые метки пилюль в пороге
///    [labelHeight]:
///    - текст совпал («15:00» у пилюли и у оси) → осевая метка ПОДАВЛЯЕТСЯ,
///      метка пилюли рисуется на месте;
///    - тексты разные («15:20» рядом с «15:00») → метка пилюли сдвигается
///      к ближайшему свободному Y (кандидаты — на [labelHeight] выше/ниже
///      осевой); если свободного Y нет — метка пилюли прячется.
/// Сдвинутая/спрятанная метка НЕ подавляет осевую: подавление — только
/// совпадением текста на базовой точке.
PillLabelLayout pillLabelLayout(
  List<({double top, double bottom})> pills, {
  required List<({String text, double y})> axisLabels,
  required List<(String, String)> pillTexts,
  double labelHeight = 12,
}) {
  final labels = pillLabelVisibility(pills, labelHeight: labelHeight);
  final suppressed = <int>{};

  double baseY(PillTimeLabel l) =>
      l.isEnd ? pills[l.pillIndex].bottom : pills[l.pillIndex].top;

  String textOf(PillTimeLabel l) =>
      l.isEnd ? pillTexts[l.pillIndex].$2 : pillTexts[l.pillIndex].$1;

  // Осевая-осевая: границы сжатых зон схлопываются, когда края растянутых
  // пилюль встречаются в зоне коллизии (18:45@740 / 19:00@744 в 4px —
  // device-фидбек «наложения меток времени»). Вторая и далее в пороге
  // labelHeight прячется: момент времени остаётся виден сдвинутой меткой
  // пилюли рядом; наезд двух осевых недопустим.
  double? lastKeptAxisY;
  for (final (ai, axis) in axisLabels.indexed) {
    if (lastKeptAxisY != null &&
        (axis.y - lastKeptAxisY).abs() < labelHeight) {
      suppressed.add(ai);
      continue;
    }
    lastKeptAxisY = axis.y;
    final onAxis = [
      for (final l in labels)
        if (l.visible && (baseY(l) + l.dy - axis.y).abs() < labelHeight) l,
    ];
    if (onAxis.isEmpty) continue;

    // Совпадение текста: осевая метка подавляется меткой пилюли.
    if (onAxis.any((l) => textOf(l) == axis.text)) {
      suppressed.add(ai);
      continue;
    }

    // Разный текст: развозим по Y — наезд недопустим.
    for (final l in onAxis) {
      if (!l.visible) continue;
      final base = baseY(l);
      final candidates = [axis.y - labelHeight, axis.y + labelHeight]
        ..sort((p, q) => (p - base).abs().compareTo((q - base).abs()));
      double? moved;
      for (final c in candidates) {
        final clearOfPills = labels.every((other) =>
            identical(other, l) ||
            !other.visible ||
            (baseY(other) + other.dy - c).abs() >= labelHeight);
        final clearOfAxis = axisLabels.indexed.every((e) {
          final (j, other) = e;
          return j == ai ||
              suppressed.contains(j) ||
              (other.y - c).abs() >= labelHeight;
        });
        if (clearOfPills && clearOfAxis) {
          moved = c;
          break;
        }
      }
      if (moved == null) {
        // Сдвиг невозможен: метка пилюли прячется, осевая остаётся.
        l.visible = false;
      } else {
        l.dy = moved - base;
      }
    }
  }
  return PillLabelLayout(labels: labels, suppressedAxis: suppressed);
}

class _LabelCandidate {
  _LabelCandidate({
    required this.pillIndex,
    required this.y,
    required this.isEnd,
  });

  final int pillIndex;
  final double y;
  final bool isEnd;
}

/// Свободные интервалы занятости [busy] (объединение) — ВКЛЮЧАЯ краевые:
/// до первого события и после последнего (клип к дню). КРАЕВЫЕ больше НЕ
/// исключаются: все свободные интервалы ≥ [minFree] рисуются карточками
/// «Свободно …» в обоих режимах (баг «слоты-облака вместо карточек»).
/// Интервалы сна НЕ должны попадать в free (сон «держит» своё время):
/// вызывающий добавляет интервалы сна в [busy].
/// Занятость может пересекаться — объединяется. Чистая функция —
/// тестируется юнит-тестами.
List<TimeRange> freeTimeIntervals(
  List<TimeRange> busy,
  DateTime dayStart, {
  Duration minFree = const Duration(minutes: 30),
}) {
  final dayEnd = dayStart.add(const Duration(hours: 24));
  final sorted = [
    for (final r in busy)
      TimeRange(
        start: r.start.isBefore(dayStart) ? dayStart : r.start,
        end: r.end.isAfter(dayEnd) ? dayEnd : r.end,
      ),
  ]..sort((a, b) => a.start.compareTo(b.start));
  final merged = <TimeRange>[];
  for (final r in sorted) {
    if (r.duration <= Duration.zero) continue;
    if (merged.isNotEmpty && !r.start.isAfter(merged.last.end)) {
      final last = merged.removeLast();
      merged.add(TimeRange(
        start: last.start,
        end: r.end.isAfter(last.end) ? r.end : last.end,
      ));
    } else {
      merged.add(r);
    }
  }
  if (merged.isEmpty) {
    final whole = dayEnd.difference(dayStart);
    return whole >= minFree
        ? [TimeRange(start: dayStart, end: dayEnd)]
        : const [];
  }
  final free = <TimeRange>[];
  void addEdge(DateTime start, DateTime end) {
    if (end.isAfter(start) && end.difference(start) >= minFree) {
      free.add(TimeRange(start: start, end: end));
    }
  }

  // Краевой интервал до первого события.
  addEdge(dayStart, merged.first.start);
  for (var i = 1; i < merged.length; i++) {
    final gapStart = merged[i - 1].end;
    final gapEnd = merged[i].start;
    if (gapEnd.isAfter(gapStart) && gapEnd.difference(gapStart) >= minFree) {
      free.add(TimeRange(start: gapStart, end: gapEnd));
    }
  }
  // Краевой интервал после последнего события.
  addEdge(merged.last.end, dayEnd);
  return free;
}

/// Раскладка «Шкалы» (линейное время) с семантикой коллизий.
///
/// [refs] — события дня; [colorFor] — цвет пилюли события. [withPrepCards]
/// false — prep-буферы не участвуют (групповая колонка их не рисует).
CollisionLayout resolveScaledCollisions({
  required List<SchedulableRef> refs,
  required DateTime dayStart,
  required double pxPerHour,
  required Color Function(SchedulableRef ref) colorFor,
  bool withPrepCards = true,
  double eventMinHeight = 44,
  double prepMinHeight = TimelineBlockMetrics.prepMinHeight,
}) {
  final dayEnd = dayStart.add(const Duration(hours: 24));
  DateTime clamp(DateTime t) =>
      t.isBefore(dayStart) ? dayStart : (t.isAfter(dayEnd) ? dayEnd : t);
  double y(DateTime t) =>
      clamp(t).difference(dayStart).inMinutes / 60.0 * pxPerHour;

  // Ширины пилюль (зеркало TimelineGeometry из UI-слоя: движок чистый,
  // без Flutter-виджетов, и не может его импортировать).
  const eventPillWidth = 30.0;
  const prepPillWidth = 24.0;

  final events = <(SchedulableRef, TimeRange, TimeBuffer?)>[
    for (final ref in refs)
      if (ref.timeRange != null &&
          clamp(ref.timeRange!.end).isAfter(clamp(ref.timeRange!.start)))
        (ref, ref.timeRange!, withPrepCards ? ref.prepBuffer : null),
  ]..sort((a, b) => a.$2.start.compareTo(b.$2.start));

  // Пилюли: события (30px) + prep-мини-капсулы (24px), время-истинные.
  final pills = <_Pill>[];
  for (final (ref, tr, prep) in events) {
    final color = colorFor(ref);
    if (prep != null && prep.duration > Duration.zero) {
      pills.add(_Pill(
        range: TimeRange(
          start: clamp(tr.start.subtract(prep.duration)),
          end: tr.start,
        ),
        width: prepPillWidth,
        color: color,
        ref: ref,
        isPrep: true,
      ));
    }
    pills.add(_Pill(
      range: tr,
      width: eventPillWidth,
      color: color,
      ref: ref,
      isPrep: false,
    ));
  }

  // Зоны пересечения: пары пилюль с честным перекрытием по времени.
  final zones = <CollisionZone>[];
  final zonesByPill = <_Pill, List<CollisionZone>>{
    for (final p in pills) p: <CollisionZone>[],
  };
  // Range-ключ события (см. keyForRange): события с равными стартами
  // делили ключ keyFor(event, start), и зона приписывала капсулы чужому
  // событию (пейнтер искал капсулу по ключу — находил первую попавшуюся).
  String eventKeyOf(_Pill p) => TimelineCoordinateMapper.keyForRange(
        CompressOrigin.event,
        p.ref.timeRange!,
      );
  for (var i = 0; i < pills.length; i++) {
    for (var j = i + 1; j < pills.length; j++) {
      final a = pills[i];
      final b = pills[j];
      final zStart = a.range.start.isAfter(b.range.start)
          ? a.range.start
          : b.range.start;
      final zEnd = a.range.end.isBefore(b.range.end)
          ? a.range.end
          : b.range.end;
      if (!zEnd.isAfter(zStart)) continue;
      final zone = CollisionZone(
        top: y(zStart),
        bottom: y(zEnd),
        width: math.min(a.width, b.width),
        color: collisionZoneColor([a.color, b.color]),
        blend: Color.fromARGB(
          255,
          ((a.color.r + b.color.r) * 255 / 2).round(),
          ((a.color.g + b.color.g) * 255 / 2).round(),
          ((a.color.b + b.color.b) * 255 / 2).round(),
        ),
        // Для prep-пилюли ключ совпадает с её событием; дедуп — зона
        // prep-пилюли и события одного ref несёт один ключ.
        pillKeys: {eventKeyOf(a), eventKeyOf(b)}.toList(),
      );
      zones.add(zone);
      zonesByPill[a]!.add(zone);
      zonesByPill[b]!.add(zone);
    }
  }

  // Раскладка карточек: сверху вниз, граница коллизии = центр зоны.
  final cards = <_Card>[
    for (final p in pills)
      _Card(
        pill: p,
        top: y(p.range.start),
        bottom: y(p.range.end),
      ),
  ]..sort((a, b) => a.pill.range.start.compareTo(b.pill.range.start));

  final prepBounds = <String, (double, double)>{};
  final layouts = <String, CollisionEventLayout>{};
  double cursor = 0;
  double maxBottom = 0;
  for (final card in cards) {
    final naturalTop = y(card.pill.range.start);
    final naturalBottom = y(card.pill.range.end);
    var top = math.max(naturalTop, cursor);
    var bottom = naturalBottom;
    final cardZones = zonesByPill[card.pill]!;
    if (cardZones.isNotEmpty) {
      final pillCenter = (naturalTop + naturalBottom) / 2;
      for (final z in cardZones) {
        final mid = (z.top + z.bottom) / 2;
        // Другая пилюля выше центра этой — зона подтягивает верх;
        // ниже — режет низ карточки по центру пересечения.
        if (mid >= pillCenter) {
          bottom = math.min(bottom, mid);
        } else {
          top = math.max(top, mid);
        }
      }
      // Минимальная достаточная высота карточки для её текста.
      final minH =
          card.pill.isPrep ? prepMinHeight : eventMinHeight;
      bottom = math.max(bottom, top + minH);
    }
    cursor = bottom;
    maxBottom = math.max(maxBottom, bottom);
    // Range-ключ события (см. keyForRange): prep-карточка и её событие
    // делят ключ; события с равными стартами больше не коллизируют в map.
    final key = TimelineCoordinateMapper.keyForRange(
      CompressOrigin.event,
      card.pill.ref.timeRange!,
    );
    if (card.pill.isPrep) {
      prepBounds[key] = (top, bottom);
    } else {
      final prep = prepBounds[key];
      layouts[key] = CollisionEventLayout(
        cardTop: top,
        cardHeight: bottom - top,
        pillTop: naturalTop,
        pillBottom: naturalBottom,
        prepTop: prep?.$1,
        prepHeight: prep == null ? null : top - prep.$1,
      );
    }
  }

  final dayEndY = 24.0 * pxPerHour;
  return CollisionLayout(
    events: layouts,
    zones: zones,
    extraHeight: math.max(0.0, maxBottom - dayEndY),
  );
}

/// Внутренняя пилюля движка.
class _Pill {
  _Pill({
    required this.range,
    required this.width,
    required this.color,
    required this.ref,
    required this.isPrep,
  });

  final TimeRange range;
  final double width;
  final Color color;
  final SchedulableRef ref;
  final bool isPrep;
}

/// Внутренняя карточка (prep или событие) в раскладке.
class _Card {
  _Card({required this.pill, required this.top, required this.bottom});

  final _Pill pill;
  double top;
  double bottom;
}

/// ─── Осевой движок транзиентов (П4) ─────────────────────────────────
///
/// Транзиент = момент на вертикальной оси (старт события = верх пилюли И
/// карточки; конец пилюли и старт prep-буфера — тоже транзиенты). Все
/// транзиенты ВСЕХ нитей (колонок) раскладываются по ОДНОЙ оси: одна и та
/// же минута = один и тот же Y на всех нитях (инверсии «19:30 над 19:00»
/// невозможны по построению; общая задача начинается на всех нитях в одном
/// месте). Пилюля всегда время-истинна [pillTop..pillBottom] = [y(старт)..
/// y(конец)] — prep честно заходит в пересекаемую по времени пилюлю.
/// Карточка компактна: верх/низ — по центрам своих зон коллизий, иначе по
/// своим транзиентам; минимум высоты — [minHeight].
///
/// Чистая функция — тестируется юнит-тестами.

/// Входной блок оси: событие (с пилюлей и опциональным prep-буфером),
/// free-карточка или сон (фиксированная высота).
class TransientBlock {
  const TransientBlock({
    required this.key,
    required this.start,
    required this.end,
    this.prepStart,
    this.columns = const [0],
    this.hasPill = false,
    this.fixedHeight = false,
    this.minHeight = TimelineBlockMetrics.minCardHeight,
    this.prepMinHeight = TimelineBlockMetrics.prepMinHeight,
    this.rank = 2,
  });

  /// Стабильный ключ блока (range-ключ события / keyFor сна и free-гэпа).
  final String key;

  final DateTime start;
  final DateTime end;

  /// Старт prep-буфера (end буфера == [start]); null — prep нет.
  final DateTime? prepStart;

  /// Индексы нитей (колонок), где блок рисуется. Общая задача
  /// (participantIds) — несколько нитей; глобальные блоки (сон, free-гэпы
  /// плана) — пустой список: участвуют в оси, но не в последовательных
  /// ограничениях конкретной колонки.
  final List<int> columns;

  /// Рисуется ли пилюля на оси (события — да; free/сон — нет).
  final bool hasPill;

  /// Фиксированная высота (сон в Сжатом): низ = top + [minHeight],
  /// конец интервала рядом не растягивает блок.
  final bool fixedHeight;

  /// Минимальная высота карточки (события/free — minCardHeight, сон —
  /// своя фиксированная).
  final double minHeight;
  final double prepMinHeight;

  /// Стабильный tie-break при равных стартах: сон 0, free 1, событие 2.
  final int rank;
}

/// Раскладка одного блока оси.
class TransientAxisBlock {
  const TransientAxisBlock({
    required this.cardTop,
    required this.cardBottom,
    this.prepTop,
    this.prepPillTop,
    this.pillTop,
    this.pillBottom,
    this.flushBottom = false,
    this.collidesWithNext = false,
  });

  /// Верх/низ КАРТОЧКИ (по центрам зон коллизий либо по транзиентам).
  final double cardTop;
  final double cardBottom;
  double get cardHeight => cardBottom - cardTop;

  /// Верх prep-КАРТОЧКИ; null — prep нет. Низ prep == [cardTop].
  final double? prepTop;

  /// Время-истинный РЯД старта prep (для prep-пилюли: она заходит в
  /// пересекаемую по времени пилюлю, карточка prep — нет); null — нет.
  final double? prepPillTop;

  /// Время-истинный спан пилюли [y(старт)..y(конец)]; null — у блока
  /// нет пилюли (сон, free-карточки).
  final double? pillTop;
  final double? pillBottom;

  /// Стыковка с нижним соседом-коллайдером (убирает нижний margin 3px).
  final bool flushBottom;
  final bool collidesWithNext;
}

/// Зона пересечения пилюль пары цепочки (честный спан пересечения).
class TransientAxisZone {
  const TransientAxisZone({
    required this.aKey,
    required this.bKey,
    required this.top,
    required this.bottom,
    required this.prepCollision,
  });

  final String aKey;
  final String bKey;
  final double top;
  final double bottom;

  /// Prep-коллизия: события не пересекаются, prep B заходит в A (зона
  /// узкая — ширина prep-капсулы).
  final bool prepCollision;
}

/// Результат осевого движка.
class TransientAxis {
  const TransientAxis({
    required this.moments,
    required this.yFor,
    required this.blocks,
    required this.zones,
    required this.contentBottom,
  });

  /// Все транзиенты оси (для меток колонки времени).
  final List<DateTime> moments;

  /// Глобальная ось: момент → Y (строго монотонна).
  final Map<DateTime, double> yFor;

  /// Раскладки по ключу блока.
  final Map<String, TransientAxisBlock> blocks;

  final List<TransientAxisZone> zones;

  /// Нижняя граница контента (для прибавки к высоте канвы).
  final double contentBottom;
}

/// Раскладывает блоки всех нитей по одной оси транзиентов.
///
/// Алгоритм: (1) дедуп по ключу (общая задача приходит в нескольких
/// колонках — одна запись, колонки объединяются); (2) ряды = все
/// транзиенты, стартовый шаг между рядами — [pitch]; (3) фикс-пойнт:
/// последовательные ограничения колонок (зазоры, prep-минимумы) и
/// мин-высоты карточек с границами по центрам зон поднимают ряды вниз
/// (ряды только растут — цикл сходится); (4) раскладки и зоны по
/// сошедшимся рядам.
TransientAxis resolveTransientAxis(
  List<TransientBlock> input, {
  List<DateTime> extraMoments = const [],
  double blockGap = TimelineBlockMetrics.blockGap,
  double pitch = TimelineBlockMetrics.minCardHeight + TimelineBlockMetrics.blockGap,
}) {
  // 1. Дедуп по ключу: общая задача в нескольких колонках = один блок.
  final byKey = <String, TransientBlock>{};
  for (final b in input) {
    final ex = byKey[b.key];
    if (ex == null) {
      byKey[b.key] = b;
    } else {
      final cols = {...ex.columns, ...b.columns}.toList()..sort();
      byKey[b.key] = TransientBlock(
        key: ex.key,
        start: ex.start,
        end: ex.end,
        prepStart: ex.prepStart,
        columns: cols,
        hasPill: ex.hasPill,
        fixedHeight: ex.fixedHeight,
        minHeight: ex.minHeight,
        prepMinHeight: ex.prepMinHeight,
        rank: ex.rank,
      );
    }
  }
  final ordered = byKey.values.toList()
    ..sort((a, b) {
      final byStart = a.start.compareTo(b.start);
      if (byStart != 0) return byStart;
      final byRank = a.rank.compareTo(b.rank);
      if (byRank != 0) return byRank;
      return a.end.compareTo(b.end);
    });

  // 2. Ряды = все транзиенты (+ края дня), стартовый шаг — [pitch].
  final moments = <DateTime>{
    for (final b in ordered) ...[b.start, b.end, if (b.prepStart != null) b.prepStart!],
    ...extraMoments,
  }.toList()
    ..sort();
  final idx = <DateTime, int>{for (final (i, m) in moments.indexed) m: i};
  final y = [for (var i = 0; i < moments.length; i++) i * pitch];
  void lift(int fromIndex, double delta) {
    if (delta <= 0.001) return;
    for (var i = fromIndex; i < y.length; i++) {
      y[i] += delta;
    }
  }

  bool eventsOverlap(TransientBlock a, TransientBlock b) =>
      b.start.isBefore(a.end);

  bool collides(TransientBlock a, TransientBlock b) =>
      eventsOverlap(a, b) ||
      (b.prepStart != null && b.prepStart!.isBefore(a.end));

  /// Центр пересечения пилюльных спанов пары (i, i+1) цепочки.
  double boundary(int i) {
    final a = ordered[i];
    final b = ordered[i + 1];
    final eventsOverlap = b.start.isBefore(a.end);
    final top = eventsOverlap
        ? math.max(y[idx[a.start]!], y[idx[b.start]!])
        : y[idx[b.prepStart ?? b.start]!];
    final bottom = math.min(
      y[idx[a.end]!],
      eventsOverlap ? y[idx[b.end]!] : y[idx[b.start]!],
    );
    return (top + bottom) / 2;
  }

  // 3. Фикс-пойнт: ряды только поднимаются — цикл сходится.
  var changed = true;
  var guard = 0;
  while (changed && guard++ < 80) {
    changed = false;
    // 3a. Минимальный шаг между СОСЕДНИМИ рядами (решение П4: «минимум
    // между соседними транзиентами = высота карточки + зазор»). Один
    // проход: лифт ряда i+1 не сближает ряды (i-1, i).
    for (var i = 1; i < y.length; i++) {
      final d = y[i - 1] + pitch - y[i];
      if (d > 0.001) {
        lift(i, d);
        changed = true;
      }
    }
    // 3b. Цепочка карточек (единая для всех нитей и фоновых блоков — сон,
    // free-гэпы, события по времени старта): неколлайдеры держат blockGap
    // от дна ПРЕДЫДУЩЕЙ КАРТОЧКИ (компактный низ, шаг 4). Коллайдеров НЕ
    // толкаем: их верх/низ сажает шаг 4 на центры зон, а лифт старта
    // коллайдера тянет за собой конец предыдущего (общий ряд) — «беговая
    // дорожка» без сходимости (80×pitch монстра на демо-дне).
    TransientBlock? prev;
    var prevBottom = 0.0;
    for (var i = 0; i < ordered.length; i++) {
      final b = ordered[i];
      final hit = prev != null && collides(prev, b);
      final overlap = prev != null && eventsOverlap(prev, b);
      final pinned = hit && overlap; // верх посадит шаг 4 на центр зоны
      var cardTop = y[idx[b.start]!];
      if (!pinned && prev != null && !hit) {
        final req = prevBottom + blockGap;
        if (req > cardTop) {
          lift(idx[b.start]!, req - cardTop);
          cardTop = req;
          changed = true;
        }
      }
      double? prepCardTop;
      if (b.prepStart != null) {
        final prepRow = y[idx[b.prepStart]!];
        // Prep-карточка не наезжает на предыдущую: prep-коллизия — в
        // уровень её дна (центр зоны), иначе blockGap. Сам prep-РЯД
        // остаётся время-истинным (пилюляprep в шаге 4).
        prepCardTop = prev == null
            ? prepRow
            : math.max(prepRow, hit ? prevBottom : prevBottom + blockGap);
        if (!pinned) {
          final reqTop = prepCardTop + b.prepMinHeight;
          final topRow = y[idx[b.start]!];
          if (reqTop > topRow) {
            lift(idx[b.start]!, reqTop - topRow);
            cardTop = reqTop;
            changed = true;
          }
        }
      }
      // Низ карточки: у коллайдера — центр СВОЕЙ зоны (пункт 2 разбора),
      // иначе компактная высота (карточки Сжатого едины).
      var cardBottom = cardTop + b.minHeight;
      if (i + 1 < ordered.length && collides(b, ordered[i + 1])) {
        cardBottom = math.max(cardBottom, boundary(i));
      }
      prev = b;
      prevBottom = cardBottom;
    }
    // 3c. Мин-высоты карточек-коллайдеров: кусок «верх..центр зоны» уже
    // minHeight — зона растягивается: её нижний ряд лифтится на УДВОЕННЫЙ
    // дефицит (центр уезжает ровно на дефицит за один проход).
    for (var i = 0; i + 1 < ordered.length; i++) {
      final a = ordered[i];
      final b = ordered[i + 1];
      if (!collides(a, b)) continue;
      final c = boundary(i);
      var aTop = y[idx[a.start]!];
      if (i > 0 && collides(ordered[i - 1], a) && eventsOverlap(ordered[i - 1], a)) {
        aTop = boundary(i - 1);
      }
      final deficit = aTop + a.minHeight - c;
      if (deficit > 0.001) {
        final bottomIdx = eventsOverlap(a, b)
            ? math.min(idx[a.end]!, idx[b.end]!)
            : idx[a.end]!;
        lift(bottomIdx, deficit * 2);
        changed = true;
      }
    }
  }

  // 4. Раскладки по сошедшимся рядам. КАРТОЧКА компактная: у коллайдеров
  // верх/низ — центры их зон (пункты 2 разбора), у одиночек —
  // [y(старт), y(старт)+minHeight]. Пилюля ВСЕГДА время-истинна
  // [y(старт)..y(конец)] — prep-капсула честно заходит в пересекаемую по
  // времени пилюлю. Prep-карточка [prepTop..cardTop]; prep-РЯД —
  // prepPillTop (время-истинный старт пилюли prep).
  final out = <String, TransientAxisBlock>{};
  final zones = <TransientAxisZone>[];
  var contentBottom = 0.0;
  TransientBlock? prevB;
  var prevBottom = 0.0;
  for (var i = 0; i < ordered.length; i++) {
    final b = ordered[i];
    final hit = prevB != null && collides(prevB, b);
    final overlap = prevB != null && eventsOverlap(prevB, b);
    var top = y[idx[b.start]!];
    if (hit && overlap) {
      top = boundary(i - 1);
    } else if (prevB != null && !hit && prevBottom + blockGap > top) {
      // подстраховка после лифтов (ряд мог быть поднят соседней ветвью)
      top = prevBottom + blockGap;
    }
    double? prepTopCard;
    double? prepPillTop;
    if (b.prepStart != null) {
      prepPillTop = y[idx[b.prepStart]!];
      prepTopCard = prevB == null
          ? prepPillTop
          : math.max(prepPillTop, hit ? prevBottom : prevBottom + blockGap);
    }
    var bottom = top + b.minHeight;
    var flush = false;
    if (i + 1 < ordered.length && collides(b, ordered[i + 1])) {
      bottom = math.max(bottom, boundary(i));
      flush = true;
    }
    out[b.key] = TransientAxisBlock(
      cardTop: top,
      cardBottom: bottom,
      prepTop: prepTopCard,
      prepPillTop: prepPillTop,
      pillTop: b.hasPill ? y[idx[b.start]!] : null,
      pillBottom: b.hasPill ? y[idx[b.end]!] : null,
      flushBottom: flush,
      collidesWithNext: flush,
    );
    contentBottom = math.max(
      contentBottom,
      math.max(
        bottom,
        math.max(
          b.hasPill ? y[idx[b.end]!] : bottom,
          prepPillTop ?? bottom,
        ),
      ),
    );
    // Зона пары цепочки: честное пересечение пилюльных спанов.
    if (i + 1 < ordered.length && collides(b, ordered[i + 1])) {
      final n = ordered[i + 1];
      final prepColl = !n.start.isBefore(b.end);
      final zTop = prepColl
          ? y[idx[n.prepStart ?? n.start]!]
          : math.max(y[idx[b.start]!], y[idx[n.start]!]);
      final zBottom = prepColl
          ? y[idx[b.end]!]
          : math.min(y[idx[b.end]!], y[idx[n.end]!]);
      if (zBottom - zTop > 2) {
        zones.add(TransientAxisZone(
          aKey: b.key,
          bKey: n.key,
          top: zTop,
          bottom: zBottom,
          prepCollision: prepColl,
        ));
      }
    }
    prevB = b;
    prevBottom = bottom;
  }
  // Неп-смежные prep-коллизии (семантика пользователя «пересечение
  // prep-буфера события с предыдущим событием — ТОЖЕ коллизия»): цепочка
  // может вклинить третье событие (Разбор 18:00–19:30 между ужином и
  // репетицией), но prep-пилюля репетиции [18:20..19:00] честно пересекает
  // и пилюлю ужина. Зона = пересечение спанов prep-пилюли и пилюли a.
  for (final b in ordered) {
    if (b.prepStart == null) continue;
    for (final a in ordered) {
      if (identical(a, b) || !a.start.isBefore(b.prepStart!)) continue;
      if (!b.prepStart!.isBefore(a.end)) continue; // prep не доходит до a
      if (zones.any((z) =>
          (z.aKey == a.key && z.bKey == b.key) ||
          (z.aKey == b.key && z.bKey == a.key))) {
        continue; // уже есть (смежная пара цепочки)
      }
      final zTop = y[idx[b.prepStart]!];
      final zBottom = y[idx[a.end]!];
      if (zBottom - zTop > 2) {
        zones.add(TransientAxisZone(
          aKey: a.key,
          bKey: b.key,
          top: zTop,
          bottom: zBottom,
          prepCollision: true,
        ));
      }
    }
  }
  return TransientAxis(
    moments: moments,
    yFor: {for (final (i, m) in moments.indexed) m: y[i]},
    blocks: out,
    zones: zones,
    contentBottom: contentBottom,
  );
}
