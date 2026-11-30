// Тесты TimelineCoordinateMapper: честная шкала vs сжатие (> 90 мин),
// разворот по тапу, yFor/timeFor roundtrip.
import 'package:closers/repository/models/models.dart';
import 'package:closers/timeline/coordinate_mapper.dart';
import 'package:flutter_test/flutter_test.dart';

DateTime _day(int hour, [int minute = 0]) =>
    DateTime(2026, 11, 30, hour, minute);

void main() {
  group('TimelineCoordinateMapper: линейный режим', () {
    test('высота дня = 24 * pxPerHour', () {
      final m = TimelineCoordinateMapper(
        mode: TimelineScaleMode.scaled,
        dayStart: _day(0),
        pxPerHour: 76,
      );
      expect(m.heightForRange(), 24 * 76);
    });

    test('yFor: час за часом без сжатия', () {
      final m = TimelineCoordinateMapper(
        mode: TimelineScaleMode.scaled,
        dayStart: _day(0),
        pxPerHour: 76,
      );
      expect(m.yFor(_day(0)), 0);
      expect(m.yFor(_day(6)), 6 * 76);
      expect(m.yFor(_day(12, 30)), 12.5 * 76);
    });

    test('timeFor: обратный пересчёт', () {
      final m = TimelineCoordinateMapper(
        mode: TimelineScaleMode.scaled,
        dayStart: _day(0),
        pxPerHour: 76,
      );
      expect(m.timeFor(6 * 76), _day(6));
      expect(m.timeFor(12.5 * 76), _day(12, 30));
    });

    test('yFor/timeFor roundtrip по всему дню', () {
      final m = TimelineCoordinateMapper(
        mode: TimelineScaleMode.scaled,
        dayStart: _day(0),
        pxPerHour: 60,
      );
      for (var minutes = 0; minutes < 24 * 60; minutes += 30) {
        final t = _day(0).add(Duration(minutes: minutes));
        final y = m.yFor(t);
        expect(m.timeFor(y).difference(t).inMinutes.abs(), lessThanOrEqualTo(1),
            reason: 'roundtrip для $t');
      }
    });
  });

  group('TimelineCoordinateMapper: сжатый режим', () {
    final dayStart = _day(0);
    final sleep = TimeRange(start: _day(0), end: _day(7)); // 7ч > 90м

    test('сон > 90 мин сжимается до compressedHeight', () {
      final m = TimelineCoordinateMapper(
        mode: TimelineScaleMode.compressed,
        dayStart: dayStart,
        pxPerHour: 76,
        typed: {
          CompressOrigin.sleep: [sleep],
        },
        labelsByKey: {
          TimelineCoordinateMapper.keyFor(CompressOrigin.sleep, sleep.start):
              'Сон',
        },
      );
      expect(m.heightForRange(), 24 * 76 - 7 * 76 + 48);
      final segs = m.segments();
      final compressed = segs.whereType<CompressedSegment>().toList();
      expect(compressed, hasLength(1));
      expect(compressed.first.label, 'Сон');
      expect(compressed.first.height, 48);
      expect(compressed.first.duration, const Duration(hours: 7));
    });

    test('интервал <= 90 мин не сжимается', () {
      final m = TimelineCoordinateMapper(
        mode: TimelineScaleMode.compressed,
        dayStart: dayStart,
        pxPerHour: 76,
        typed: {
          CompressOrigin.event: [
            TimeRange(start: _day(10), end: _day(11, 30)), // ровно 90м
          ],
        },
      );
      expect(
        m.segments().whereType<CompressedSegment>(),
        isEmpty,
      );
      expect(m.heightForRange(), 24 * 76);
    });

    test('yFor внутри сжатого блока пропорционален, границы сохранены', () {
      final m = TimelineCoordinateMapper(
        mode: TimelineScaleMode.compressed,
        dayStart: dayStart,
        pxPerHour: 76,
        typed: {
          CompressOrigin.sleep: [sleep],
        },
      );
      // До блока - линейно.
      expect(m.yFor(_day(0)), 0);
      // Начало блока.
      expect(m.yFor(_day(0)), 0);
      // Середина сна - примерно половина 48px.
      final midY = m.yFor(_day(3, 30));
      expect(midY, closeTo(24, 1));
      // Конец сна - 48px.
      expect(m.yFor(_day(7)), 48);
      // После блока - снова линейно.
      expect(m.yFor(_day(8)), 48 + 76);
    });

    test('timeFor в сжатом блоке возвращает пропорциональное время', () {
      final m = TimelineCoordinateMapper(
        mode: TimelineScaleMode.compressed,
        dayStart: dayStart,
        pxPerHour: 76,
        typed: {
          CompressOrigin.sleep: [sleep],
        },
      );
      // Y = 24 (середина блока) -> примерно 3ч30м.
      final t = m.timeFor(24);
      expect(t.hour, anyOf(3, 4));
      expect(m.timeFor(48), _day(7));
      // После блока - честный пересчёт.
      expect(m.timeFor(48 + 76), _day(8));
    });

    test('разворот по тапу: expanded-блок в честном масштабе', () {
      final key = TimelineCoordinateMapper.keyFor(CompressOrigin.sleep,
          sleep.start);
      final collapsed = TimelineCoordinateMapper(
        mode: TimelineScaleMode.compressed,
        dayStart: dayStart,
        pxPerHour: 76,
        typed: {
          CompressOrigin.sleep: [sleep],
        },
      );
      final expanded = TimelineCoordinateMapper(
        mode: TimelineScaleMode.compressed,
        dayStart: dayStart,
        pxPerHour: 76,
        typed: {
          CompressOrigin.sleep: [sleep],
        },
        expandedKeys: {key},
      );
      expect(collapsed.heightForRange(), 24 * 76 - 7 * 76 + 48);
      expect(expanded.heightForRange(), 24 * 76); // честная высота
      expect(expanded.yFor(_day(7)), 7 * 76);
    });

    test('два блока подряд: сон + долгое событие', () {
      final event = TimeRange(start: _day(9), end: _day(18)); // 9ч
      final m = TimelineCoordinateMapper(
        mode: TimelineScaleMode.compressed,
        dayStart: dayStart,
        pxPerHour: 76,
        typed: {
          CompressOrigin.sleep: [sleep],
          CompressOrigin.event: [event],
        },
      );
      // Итог: 48 (сон) + 2ч (0..7 -> 9) честного + 48 (событие) + 6ч честного.
      final expected = 48 + 2 * 76 + 48 + 6 * 76;
      expect(m.heightForRange(), expected);
      final segs = m.segments().whereType<CompressedSegment>().toList();
      expect(segs, hasLength(2));
      expect(segs[0].origin, CompressOrigin.sleep);
      expect(segs[1].origin, CompressOrigin.event);
    });

    test('уровень перерасчёта: сжатие не ломает сортировку сегментов', () {
      final m = TimelineCoordinateMapper(
        mode: TimelineScaleMode.compressed,
        dayStart: dayStart,
        pxPerHour: 76,
        typed: {
          CompressOrigin.freeGap: [
            TimeRange(start: _day(22), end: _day(23, 30)),
            TimeRange(start: _day(1), end: _day(2, 30)),
          ],
        },
      );
      final segs = m.segments();
      final starts = [for (final s in segs) s.start];
      expect(starts, starts.map((s) => s).toList()..sort());
    });
  });

  group('keyFor', () {
    test('стабилен между вызовами', () {
      final a = TimelineCoordinateMapper.keyFor(
          CompressOrigin.event, DateTime(2026, 11, 30, 9));
      final b = TimelineCoordinateMapper.keyFor(
          CompressOrigin.event, DateTime(2026, 11, 30, 9));
      expect(a, b);
    });

    test('различает origin и время', () {
      final a = TimelineCoordinateMapper.keyFor(
          CompressOrigin.event, DateTime(2026, 11, 30, 9));
      final b = TimelineCoordinateMapper.keyFor(
          CompressOrigin.sleep, DateTime(2026, 11, 30, 9));
      final c = TimelineCoordinateMapper.keyFor(
          CompressOrigin.event, DateTime(2026, 11, 30, 10));
      expect(a, isNot(b));
      expect(a, isNot(c));
    });
  });
  group('segmentGap: зазор 6px между сегментами (умный сжатый)', () {
    List<TimeRange> sleepFor(DateTime day) => [
          TimeRange(start: day, end: day.add(const Duration(hours: 7, minutes: 30))),
        ];

    TimelineCoordinateMapper mapperFor(TimelineScaleMode mode, double gap) {
      final day = _day(0);
      return TimelineCoordinateMapper(
        mode: mode,
        dayStart: day,
        pxPerHour: 76,
        typed: {
          CompressOrigin.sleep: sleepFor(day),
          CompressOrigin.event: const <TimeRange>[],
          CompressOrigin.freeGap: const <TimeRange>[],
        },
        segmentGap: gap,
      );
    }

    test('высота дня = сумма сегментов + зазоры', () {
      final m = mapperFor(TimelineScaleMode.compressed, 6.0);
      // 2 сегмента: сжатый 48px + честный (16.5ч); зазор один - между ними.
      final sleep = 48.0, rest = 16.5 * 76;
      expect(m.heightForRange(), closeTo(sleep + 6.0 + rest, 0.01));
    });

    test('без зазора высота прежняя', () {
      final m0 = mapperFor(TimelineScaleMode.compressed, 0.0);
      final m6 = mapperFor(TimelineScaleMode.compressed, 6.0);
      expect(m6.heightForRange(), m0.heightForRange() + 6.0);
    });

    test('yFor стыкует сегменты с зазором (без наложений)', () {
      final m = mapperFor(TimelineScaleMode.compressed, 6.0);
      final sleepEnd = _day(7, 30);
      // Первый сегмент начинается с 0 (зазоры - только между сегментами).
      expect(m.yFor(sleepEnd), closeTo(48.0, 0.01));
      // Внутри честного сегмента время идёт с pxPerHour; скачок через
      // границу включает межсегментный зазор (6px).
      expect(m.yFor(_day(8, 30)) - m.yFor(sleepEnd), closeTo(6.0 + 76.0, 0.01));
    });

    test('линейный режим зазор не применяет', () {
      final m = mapperFor(TimelineScaleMode.scaled, 6.0);
      expect(m.heightForRange(), 24 * 76.0);
      expect(m.yFor(_day(12)), closeTo(12 * 76.0, 0.01));
    });
  });
}
