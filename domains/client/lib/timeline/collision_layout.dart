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
    this.pillKeys = const [],
    this.timeTrue = false,
  });

  final double top;
  final double bottom;

  /// Ширина зоны = ширина самой узкой из пересёкшихся пилюль
  /// (событие 30px, prep-мини-капсула 24px).
  final double width;
  final Color color;

  /// Ключи событий ([TimelineCoordinateMapper.keyFor], CompressOrigin.event),
  /// чьи пилюли образовали зону (2+ ключей). Нужен тап-цели «!» —
  /// шторка разрешения коллизии получает id обоих событий; пейнтер по ним
  /// находит НАРИСОВАННЫЕ капсулы и рисует зону их честным пересечением.
  final List<String> pillKeys;

  /// Зона честного ВРЕМЕННОГО пересечения время-истинных пилюль
  /// (классическая prep-коллизия, П16): центр зоны — середина пересечения
  /// [верх prep-пилюли .. низ серой пилюли] и НЕ обязан совпадать с
  /// границей карточек (карточки компактные, пилюли время-истинны).
  /// Инвариант «граница карточек == центр зоны» на такие зоны не
  /// распространяется.
  final bool timeTrue;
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
  //
  // Этот проход ЗАВЕРШАЕТСЯ целиком до развоза меток пилюль: иначе ещё
  // не подавленная ось блокировала «вниз»-кандидата метки пилюли
  // (clearOfAxis), и метка уезжала ВВЕРХ за предыдущую ось — колонка
  // читалась «19:00 над 18:45» (Наблюдение 23, групповой Сжатый Чт:
  // ужин 17:30–18:45 + репетиция 19:00–21:30 без prep; device + тест).
  double? lastKeptAxisY;
  for (final (ai, axis) in axisLabels.indexed) {
    if (lastKeptAxisY != null &&
        (axis.y - lastKeptAxisY).abs() < labelHeight) {
      suppressed.add(ai);
      continue;
    }
    lastKeptAxisY = axis.y;
  }

  // Метки пилюль против осевых: совпадение текста подавляет осевую,
  // разный текст развозит по Y — наезд недопустим. Кандидат сдвига
  // ТОЛЬКО с хронологически-согласной стороны: база ниже оси — метка
  // позднего момента, сдвиг вниз (за ось); база выше — сдвиг вверх.
  // Ближайшая сторона давала инверсию: метка «19:00» (база 388, ниже
  // оси «18:45»@378) уезжала на 366 — ВЫШЕ оси предыдущего момента.
  for (final (ai, axis) in axisLabels.indexed) {
    if (suppressed.contains(ai)) continue;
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

    // Разный текст: развозим по Y (одна согласная сторона).
    for (final l in onAxis) {
      if (!l.visible) continue;
      final base = baseY(l);
      final candidates = [
        base >= axis.y ? axis.y + labelHeight : axis.y - labelHeight,
      ];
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

  // Воскрешение спрятанных меток НАЧАЛА (П17, пер-нитные цепочки):
  // разные нити упаковывают карточки независимо — пилюли разных нитей
  // легитимно встают на один Y с РАЗНЫМИ моментами (ужин 17:30 цепочки
  // Димы и разбор 18:00 цепочки Оли на одной строке канвы). Жадная
  // видимость прячет начало поздней в списке (start-vs-start), а ось
  // того же Y прячет ось-ось дедуп — момент терялся целиком (device/
  // тест «18:00 пропала из колонки»). Если текст спрятанного начала
  // отличается от текстов всех видимых меток в пороге — ставим его на
  // свободный Y ниже/выше (хронологически согласная сторона); конец не
  // воскрешаем (момент конца уже прикрыт осевой или видимой меткой
  // начала — прежнее поведение, до П17); совпадающий текст не
  // воскрешаем (текст-дедуп: колонка не должна дублировать время).
  int momentOf(String text) {
    final parts = text.split(':');
    if (parts.length != 2) return -1;
    final h = int.tryParse(parts[0]);
    final m = int.tryParse(parts[1]);
    if (h == null || m == null) return -1;
    return h * 60 + m;
  }

  for (final l in labels) {
    if (l.visible || l.isEnd) continue;
    final base = baseY(l);
    final text = textOf(l);
    final near = [
      for (final other in labels)
        if (!identical(other, l) &&
            other.visible &&
            (baseY(other) + other.dy - base).abs() < labelHeight)
          other,
    ];
    if (near.isEmpty) continue;
    if (near.any((o) => textOf(o) == text)) continue;
    // Момент уже показан удержанной осевой с тем же текстом рядом?
    final axisSameText = axisLabels.indexed.any((e) {
      final (j, a) = e;
      return !suppressed.contains(j) &&
          a.text == text &&
          (a.y - base).abs() < labelHeight;
    });
    if (axisSameText) continue;
    final lm = momentOf(text);
    var maxCollider = near.first;
    for (final o in near.skip(1)) {
      if (momentOf(textOf(o)) > momentOf(textOf(maxCollider))) {
        maxCollider = o;
      }
    }
    final dir =
        lm >= momentOf(textOf(maxCollider)) ? 1 : -1;
    for (var step = 1; step <= 3; step++) {
      final c = base + dir * labelHeight * step;
      final clearOfPills = labels.every((other) =>
          identical(other, l) ||
          !other.visible ||
          (baseY(other) + other.dy - c).abs() >= labelHeight);
      final clearOfAxis = axisLabels.indexed.every((e) {
        final (j, other) = e;
        return suppressed.contains(j) || (other.y - c).abs() >= labelHeight;
      });
      if (clearOfPills && clearOfAxis) {
        l.visible = true;
        l.dy = c - base;
        break;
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
