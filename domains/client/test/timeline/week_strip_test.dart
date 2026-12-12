import 'package:closers/timeline/week_strip.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  group('weekStartFor', () {
    test('неделя от понедельника: среда -> понедельник той же недели', () {
      // 2026-12-09 - среда.
      expect(weekStartFor(DateTime(2026, 12, 9), DateTime.monday),
          DateTime(2026, 12, 7));
    });

    test('воскресенье не уезжает в следующую неделю', () {
      // 2026-12-13 - воскресенье.
      expect(weekStartFor(DateTime(2026, 12, 13), DateTime.monday),
          DateTime(2026, 12, 7));
    });

    test('неделя от воскресенья: суббота -> воскресенье предыдущего дня', () {
      // 2026-12-12 - суббота; неделя стартует в вс 2026-12-06.
      expect(weekStartFor(DateTime(2026, 12, 12), DateTime.sunday),
          DateTime(2026, 12, 6));
    });

    test('первый день недели - сам начало недели', () {
      expect(weekStartFor(DateTime(2026, 12, 7), DateTime.monday),
          DateTime(2026, 12, 7));
      expect(weekStartFor(DateTime(2026, 12, 6), DateTime.sunday),
          DateTime(2026, 12, 6));
    });

    test('граница года: 1 янв 2026 (чт) -> 29 дек 2025 (пн)', () {
      expect(weekStartFor(DateTime(2026, 1, 1), DateTime.monday),
          DateTime(2025, 12, 29));
    });

    test('время отбрасывается до полуночи', () {
      final ws = weekStartFor(DateTime(2026, 12, 9, 18, 30), DateTime.monday);
      expect(ws, DateTime(2026, 12, 7));
      expect(ws.hour, 0);
      expect(ws.minute, 0);
    });
  });

  group('weekDaySlot', () {
    test('слот + weekStart восстанавливают день при любом первом дне недели',
        () {
      for (var fdow = 1; fdow <= 7; fdow++) {
        for (var i = 1; i <= 7; i++) {
          final day = DateTime(2026, 12, i); // 1..7 дек 2026
          final ws = weekStartFor(day, fdow);
          expect(
            ws.add(Duration(days: weekDaySlot(day, fdow))),
            day,
            reason: 'fdow=$fdow, day=${day.toIso8601String()}',
          );
        }
      }
    });
  });

  group('shortWeekdayLabel', () {
    test('ру: «сб» без точки', () {
      // 2026-12-12 - суббота.
      expect(shortWeekdayLabel(DateTime(2026, 12, 12), 'ru'), 'сб');
    });

    test('en: Sat', () {
      expect(shortWeekdayLabel(DateTime(2026, 12, 12), 'en'), 'Sat');
    });

    test('все 7 дней недели дают разные подписи', () {
      final labels = [
        for (var i = 7; i <= 13; i++) shortWeekdayLabel(DateTime(2026, 12, i), 'ru'),
      ];
      expect(labels.toSet().length, 7);
    });
  });
}
