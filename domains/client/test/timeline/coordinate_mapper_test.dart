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
      // Итог: 48 (сон) + 2ч (0..7 -> 9) честного + 56 (событие: не ниже
      // minCardHeight, чтобы карточка не вылезала за сегмент) + 6ч честного.
      final expected = 48 + 2 * 76 + TimelineBlockMetrics.minCardHeight + 6 * 76;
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

  group('TimelineBlockMetrics и layoutForRange: единая геометрия блока', () {
    final dayStart = _day(0);
    final sleep = TimeRange(start: dayStart, end: _day(7));

    TimelineCoordinateMapper mapperFor(TimelineScaleMode mode) =>
        TimelineCoordinateMapper(
          mode: mode,
          dayStart: dayStart,
          pxPerHour: 76,
          typed: {
            CompressOrigin.sleep: [sleep],
          },
          segmentGap: mode == TimelineScaleMode.compressed
              ? TimelineBlockMetrics.blockGap
              : 0.0,
        );

    test('метрики: blockGap 10, minCardHeight 56, prepMinHeight 32', () {
      expect(TimelineBlockMetrics.blockGap, 10.0);
      expect(TimelineBlockMetrics.minCardHeight, 56.0);
      expect(TimelineBlockMetrics.prepMinHeight, 32.0);
    });

    test('линейный режим: честная геометрия, prep не задан', () {
      final m = mapperFor(TimelineScaleMode.scaled);
      final layout = m.layoutForRange(
        TimeRange(start: _day(10), end: _day(11, 30)),
      );
      expect(layout.top, 10 * 76.0);
      expect(layout.height, 1.5 * 76.0);
      expect(layout.prepTop, isNull);
      expect(layout.prepHeight, isNull);
      expect(layout.bottom, layout.top + layout.height);
    });

    test('сжатый режим: высота клампится в minCardHeight, prep фиксирован', () {
      final m = mapperFor(TimelineScaleMode.compressed);
      // Короткое событие (30 мин честных = 38px < 56px min).
      final layout = m.layoutForRange(
        TimeRange(start: _day(10), end: _day(10, 30)),
      );
      expect(layout.height, TimelineBlockMetrics.minCardHeight,
          reason: 'короткая карточка дотягивается до 56px');
      expect(layout.prepHeight, TimelineBlockMetrics.prepMinHeight);
      expect(layout.prepTop, layout.top - TimelineBlockMetrics.prepMinHeight,
          reason: 'prep примыкает к карточке сверху');
      // Длинное событие сохраняет честную (сжатую) высоту, не клампится.
      final long = m.layoutForRange(
        TimeRange(start: _day(12), end: _day(18)),
      );
      expect(long.height, greaterThan(TimelineBlockMetrics.minCardHeight));
    });

    test('сжатый режим: блок на границе сна рисуется строго после сна', () {
      // Регрессия «Репетиция поверх Сна»: событие, стартующее ровно на
      // границе сжатого блока (или внутри него), не должно отбирать Y у
      // соседа — cursor-клип в segments().
      final event = TimeRange(start: _day(7), end: _day(9)); // старт = конец сна
      final m = TimelineCoordinateMapper(
        mode: TimelineScaleMode.compressed,
        dayStart: dayStart,
        pxPerHour: 76,
        typed: {
          CompressOrigin.sleep: [sleep],
          CompressOrigin.event: [event],
        },
        segmentGap: TimelineBlockMetrics.blockGap,
      );
      final segs = m.segments();
      final sleepSeg = segs.whereType<CompressedSegment>().first;
      final ySleepStart = m.yFor(sleepSeg.start);
      final yEventStart = m.yFor(event.start);
      // Y события ≥ конец блока сна: наложение исключено.
      expect(
        yEventStart,
        greaterThanOrEqualTo(ySleepStart + sleepSeg.height),
        reason: 'событие на границе сна не рисуется поверх сна',
      );
    });

    test('взаимоисключение sleep/event: overlap отсекается детерминированно', () {
      // Событие, пересекающее сон: сон имеет приоритет (tie-break по origin),
      // событие клипится к концу сна (cursor-clip) — перекрытое время
      // не дублируется вторым блоком.
      final overlap = TimeRange(start: _day(6), end: _day(9));
      final m = TimelineCoordinateMapper(
        mode: TimelineScaleMode.compressed,
        dayStart: dayStart,
        pxPerHour: 76,
        typed: {
          CompressOrigin.sleep: [sleep],
          CompressOrigin.event: [overlap],
        },
        segmentGap: TimelineBlockMetrics.blockGap,
      );
      final compressedSegs = m.segments().whereType<CompressedSegment>().toList();
      expect(compressedSegs.map((s) => s.origin),
          [CompressOrigin.sleep, CompressOrigin.event]);
      // Сон сжимает 0:00–7:00; событие рисуется строго после сна
      // (клип к курсору), а не с 6:00.
      expect(compressedSegs[0].end, _day(7));
      expect(compressedSegs[1].start, _day(7));
      // Сегменты монотонны и не перекрываются.
      DateTime? prevEnd;
      for (final seg in m.segments()) {
        if (prevEnd != null) {
          expect(
            seg.start.isAfter(prevEnd) || seg.start.isAtSameMomentAs(prevEnd),
            isTrue,
            reason: 'сегменты идут последовательно, без наложений',
          );
        }
        prevEnd = seg.end;
      }
    });
  });

  group('daySheetSlideGeometry: бесшовный доезд слайда дня', () {
    test('motion > 0: travel = outHeight - slideFrom, шов = низ уходящей',
        () {
      final g = daySheetSlideGeometry(
        motion: 1,
        slideFrom: 40,
        outHeight: 2000,
        inHeight: 1800,
viewportH: 800,
      );
      expect(g.travel, 1960);
      // Въезжающая стартует ровно на шве — travel от финальной позиции 0.
      expect(g.inStart, 1960);
    });

    test('motion < 0: travel = inHeight + slideFrom, шов = верх уходящей',
        () {
      final g = daySheetSlideGeometry(
        motion: -1,
        slideFrom: -40,
        outHeight: 2000,
        inHeight: 1800,
viewportH: 800,
      );
      expect(g.travel, 1760);
      // Въезжающая стартует своим низом на шве: inStart = -travel.
      expect(g.inStart, -1760);
    });

    test('жёсткость листа: |inStart| == travel в обоих направлениях', () {
      const cases = [
        (1, 0.0),
        (1, 200.0),
        (1, -150.0),
        (-1, 0.0),
        (-1, -120.0),
        (-1, 90.0),
      ];
      for (final (motion, slideFrom) in cases) {
        final g = daySheetSlideGeometry(
          motion: motion,
          slideFrom: slideFrom,
          outHeight: 2000,
          inHeight: 1840,
viewportH: 800,
        );
        expect(g.travel, greaterThan(0));
        expect(g.inStart.abs(), g.travel,
            reason: 'шов жёсткий: старт въезжающей == travel от финальной '
                'позиции (motion $motion, slideFrom $slideFrom)');
      }
    });

    test('minTravel: малый шов — уходящая уезжает за границу экрана, '
        'въезжающая стартует за экраном (device-фидбек «страница резко '
        'исчезает / появляется скачком»)', () {
      // Мелкий упор при короткой канве (Сжатый): шов 430px, вьюпорт 800.
      // Без minTravel пробег 430 — уходящая остаётся ВНУТРИ вьюпорта и
      // исчезает резко, въезжающая появляется скачком у границы.
      final g = daySheetSlideGeometry(
        motion: -1,
        slideFrom: -30,
        outHeight: 500,
        inHeight: 460,
        minTravel: 800,
viewportH: 800,
      );
      expect(g.travel, 800,
          reason: 'пробег не меньше вьюпорта: уходящая уезжает целиком');
      expect(g.inStart, -800,
          reason: 'въезжающая стартует своим низом за верхней границей');
      // Большой шов — берётся шов (продолжение движения пальца).
      final g2 = daySheetSlideGeometry(
        motion: 1,
        slideFrom: 40,
        outHeight: 2000,
        inHeight: 1800,
        minTravel: 800,
viewportH: 800,
      );
      expect(g2.travel, 1960);
    });
  });
}
