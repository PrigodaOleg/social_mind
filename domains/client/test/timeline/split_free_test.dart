import 'package:flutter_test/flutter_test.dart';
import 'package:closers/repository/repository.dart';
import 'package:closers/timeline/schedule_engine.dart';

void main() {
  group('splitFreeBySyncWindows', () {
    final day = DateTime(2026, 12, 7);
    TimeRange range(int startH, int startM, int endH, int endM) => TimeRange(
          start: day.add(Duration(hours: startH, minutes: startM)),
          end: day.add(Duration(hours: endH, minutes: endM)),
        );

    test('свободный интервал внутри окна — целиком общий слот', () {
      final pieces = splitFreeBySyncWindows(
        [range(10, 0, 12, 0)],
        [range(10, 0, 12, 0)],
      );
      expect(pieces, hasLength(1));
      expect(pieces.first.$2, isTrue);
      expect(pieces.first.$1.start, day.add(const Duration(hours: 10)));
      expect(pieces.first.$1.end, day.add(const Duration(hours: 12)));
    });

    test('пересечение режет карточку: общий кусок + два личных', () {
      final pieces = splitFreeBySyncWindows(
        [range(9, 0, 13, 0)],
        [range(10, 0, 12, 0)],
      );
      expect(pieces.map((p) => p.$2), [false, true, false]);
      expect(pieces[0].$1.start, day.add(const Duration(hours: 9)));
      expect(pieces[0].$1.end, day.add(const Duration(hours: 10)));
      expect(pieces[1].$1.start, day.add(const Duration(hours: 10)));
      expect(pieces[1].$1.end, day.add(const Duration(hours: 12)));
      expect(pieces[2].$1.start, day.add(const Duration(hours: 12)));
      expect(pieces[2].$1.end, day.add(const Duration(hours: 13)));
    });

    test('окно за пределами свободного интервала не режет его', () {
      final pieces = splitFreeBySyncWindows(
        [range(9, 0, 10, 0)],
        [range(14, 0, 15, 0)],
      );
      expect(pieces, hasLength(1));
      expect(pieces.first.$2, isFalse);
    });

    test('кусок короче 15 минут отбрасывается', () {
      // Окно съедает почти весь интервал, личный огрызок 5 мин — долой.
      final pieces = splitFreeBySyncWindows(
        [range(9, 0, 10, 5)],
        [range(9, 5, 12, 0)],
      );
      expect(pieces.map((p) => p.$2), [true]);
    });
  });
}
