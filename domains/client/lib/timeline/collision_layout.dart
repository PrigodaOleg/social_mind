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
  });

  final double top;
  final double bottom;

  /// Ширина зоны = ширина самой узкой из пересёкшихся пилюль
  /// (событие 30px, prep-мини-капсула 24px).
  final double width;
  final Color color;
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
    final key = TimelineCoordinateMapper.keyFor(
      CompressOrigin.event,
      card.pill.ref.timeRange!.start,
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
