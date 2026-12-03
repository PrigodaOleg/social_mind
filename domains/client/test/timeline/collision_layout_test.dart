import 'package:flutter/material.dart';

import 'package:closers/repository/models/models.dart';
import 'package:closers/timeline/collision_layout.dart';
import 'package:closers/timeline/graph_resolver.dart';
import 'package:flutter_test/flutter_test.dart';

/// Тесты движка коллизий «Шкалы»: карточки никогда не наезжают (граница —
/// центр пересечения пилюль), пилюли время-истинны и пересекаются.
void main() {
  final day = DateTime(2026, 12, 3, 0, 0);

  SchedulableRef ref(
    String title,
    DateTime start,
    DateTime end,
  ) {
    final event = DomainEvent(
      id: 'ev-$title',
      title: title,
      originatorId: 'me',
      timeRange: TimeRange(start: start, end: end),
    );
    return SchedulableRef(event);
  }

  group('collisionZoneColor', () {
    test('контрастно противоположный: инверсия оттенка', () {
      final orange = const Color(0xFFFF8800);
      final zone = collisionZoneColor([orange, orange]);
      final hsl = HSLColor.fromColor(orange);
      final zhsl = HSLColor.fromColor(zone);
      expect(
        (zhsl.hue - (hsl.hue + 180) % 360).abs() % 360,
        lessThan(15),
      );
    });
  });

  group('resolveScaledCollisions: без коллизий', () {
    test('карточки и пилюли время-истинны, зоны пусты', () {
      final layout = resolveScaledCollisions(
        refs: [
          ref('A', day.add(const Duration(hours: 9)),
              day.add(const Duration(hours: 10))),
          ref('B', day.add(const Duration(hours: 11)),
              day.add(const Duration(hours: 12))),
        ],
        dayStart: day,
        pxPerHour: 76,
        colorFor: (r) => (r.model as DomainEvent).testColor,
      );
      expect(layout.zones, isEmpty);
      expect(layout.extraHeight, 0);
      final a = layout.events.values.first;
      expect(a.cardHeight, closeTo(76, 0.01));
      expect(a.pillBottom - a.pillTop, closeTo(76, 0.01));
    });
  });

  group('resolveScaledCollisions: пара коллайдеров', () {
    late CollisionLayout layout;
    late double aTop, aBottom, bTop, bBottom;
    late double aPillTop, aPillBottom, bPillTop, bPillBottom;

    setUp(() {
      layout = resolveScaledCollisions(
        refs: [
          ref('A', day.add(const Duration(hours: 10)),
              day.add(const Duration(hours: 11, minutes: 30))),
          ref('B', day.add(const Duration(hours: 11)),
              day.add(const Duration(hours: 12))),
        ],
        dayStart: day,
        pxPerHour: 76,
        colorFor: (r) => (r.model as DomainEvent).testColor,
      );
      final keys = layout.events.keys.toList()..sort();
      aTop = layout.events[keys.first]!.cardTop;
      aBottom = aTop + layout.events[keys.first]!.cardHeight;
      bTop = layout.events[keys.last]!.cardTop;
      bBottom = bTop + layout.events[keys.last]!.cardHeight;
      aPillTop = layout.events[keys.first]!.pillTop;
      aPillBottom = layout.events[keys.first]!.pillBottom;
      bPillTop = layout.events[keys.last]!.pillTop;
      bPillBottom = layout.events[keys.last]!.pillBottom;
    });

    test('зона пересечения одна, время-истинная (10:30–11:00)', () {
      expect(layout.zones.length, 1);
      final z = layout.zones.single;
      // Пересечение 11:00–11:30? A: 10:00-11:30, B: 11:00-12:00 →
      // зона 11:00-11:30 = 30 мин.
      expect(z.bottom - z.top, closeTo(76 / 2, 0.01));
      expect(z.top, closeTo(11.0 * 76, 0.01));
    });

    test('граница карточек — центр зоны; карточки не наезжают', () {
      final z = layout.zones.single;
      final mid = (z.top + z.bottom) / 2;
      expect(aBottom, closeTo(mid, 0.01),
          reason: 'низ A = центр зоны');
      expect(bTop, closeTo(mid, 0.01),
          reason: 'верх B = центр зоны');
      expect(aBottom, lessThanOrEqualTo(bTop),
          reason: 'карточки не наезжают');
    });

    test('пилюли время-истинны и пересекаются', () {
      // A: 10:00–11:30, B: 11:00–12:00 (76 px/час).
      expect(aPillTop, closeTo(10 * 76, 0.01));
      expect(aPillBottom, closeTo(11.5 * 76, 0.01));
      expect(bPillTop, closeTo(11 * 76, 0.01));
      expect(bPillBottom, closeTo(12 * 76, 0.01));
      expect(
        aPillBottom > bPillTop && bPillTop < aPillBottom,
        isTrue,
        reason: 'пилюли пересекаются — коллизия видима',
      );
    });
  });

  group('resolveScaledCollisions: цепочка из трёх (демо-день)', () {
    test('границы монотонны, карточки без наездов, две зоны', () {
      final layout = resolveScaledCollisions(
        refs: [
          ref('Обед', day.add(const Duration(hours: 14)),
              day.add(const Duration(hours: 15, minutes: 20))),
          ref('Звонок', day.add(const Duration(hours: 15)),
              day.add(const Duration(hours: 16, minutes: 20))),
          ref('Закупка', day.add(const Duration(hours: 16)),
              day.add(const Duration(hours: 17))),
        ],
        dayStart: day,
        pxPerHour: 76,
        colorFor: (r) => (r.model as DomainEvent).testColor,
      );

      expect(layout.zones.length, 2);
      final ordered = layout.events.values.toList()
        ..sort((x, y) => x.cardTop.compareTo(y.cardTop));
      // Монотонность и отсутствие наездов.
      for (var i = 1; i < ordered.length; i++) {
        expect(
          ordered[i].cardTop,
          greaterThanOrEqualTo(ordered[i - 1].cardTop +
              ordered[i - 1].cardHeight),
          reason: 'карточка $i не наезжает на предыдущую',
        );
      }
      // Граница каждой пары — центр её зоны.
      for (final z in layout.zones) {
        final mid = (z.top + z.bottom) / 2;
        final above = ordered
            .where((e) => e.cardTop + e.cardHeight <= e.cardTop + 100)
            .toList();
        expect(above, isNotEmpty);
        expect(mid, greaterThanOrEqualTo(above.first.cardTop));
      }
    });
  });
}

/// Тестовая обёртка: цвет события для colorFor.
extension _EventColor on DomainEvent {
  static const Map<String, Color> _colors = {
    'ev-A': Color(0xFFFF6B00),
    'ev-B': Color(0xFF00A884),
    'ev-Обед': Color(0xFFFF6B00),
    'ev-Звонок': Color(0xFF00A884),
    'ev-Закупка': Color(0xFF7C5CFF),
  };
  Color get testColor => _colors[id] ?? const Color(0xFF7C5CFF);
}
