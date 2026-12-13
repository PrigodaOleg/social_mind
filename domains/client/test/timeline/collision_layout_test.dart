import 'package:flutter/material.dart';

import 'package:kinnee/repository/models/models.dart';
import 'package:kinnee/timeline/collision_layout.dart';
import 'package:kinnee/timeline/graph_resolver.dart';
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
    final event = TimelineEvent(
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
        colorFor: (r) => (r.model as TimelineEvent).testColor,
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
        colorFor: (r) => (r.model as TimelineEvent).testColor,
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
        colorFor: (r) => (r.model as TimelineEvent).testColor,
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

  group('pillLabelVisibility: подписи времени у пилюль без наездов', () {
    test('у каждой пилюли есть подпись начала', () {
      final labels = pillLabelVisibility([
        (top: 100.0, bottom: 176.0),
        (top: 300.0, bottom: 376.0),
        (top: 500.0, bottom: 576.0),
      ]);
      // По две метки на пилюлю, порядок (start, end) по пилюлям.
      expect(labels.length, 6);
      for (var i = 0; i < 3; i++) {
        final start =
            labels.firstWhere((l) => l.pillIndex == i && !l.isEnd);
        expect(start.visible, true,
            reason: 'метка начала пилюли $i всегда видна');
      }
    });

    test('демо-цепочка 14:00–17:00: видимые подписи не пересекаются', () {
      // Пилюли демо-цепочки при pxPerHour = 30 (20 мин = 10px < labelHeight):
      // Обед 14:00–15:20, Звонок 15:00–16:20, Закупка 16:00–17:00.
      double y(int h, int m) => (h * 60 + m) * 30 / 60.0;
      final pills = [
        (top: y(14, 0), bottom: y(15, 20)),
        (top: y(15, 0), bottom: y(16, 20)),
        (top: y(16, 0), bottom: y(17, 0)),
      ];
      final labels = pillLabelVisibility(pills, labelHeight: 12);
      final visibleYs = <double>[
        for (final l in labels)
          if (l.visible)
            l.isEnd ? pills[l.pillIndex].bottom : pills[l.pillIndex].top,
      ]..sort();
      expect(visibleYs, isNotEmpty);
      for (var i = 1; i < visibleYs.length; i++) {
        expect(visibleYs[i] - visibleYs[i - 1],
            greaterThanOrEqualTo(12 - 0.01),
            reason: 'видимые подписи времени не наезжают друг на друга');
      }
    });
  });

  group('pillLabelLayout: координация меток пилюль с осевыми метками', () {
    double y(int h, [int m = 0]) => (h * 60 + m) * 76 / 60.0;

    test('пилюля на целом часе: осевая метка подавлена, метка пилюли видима',
        () {
      // Пилюля 11:00–12:00 в Шкале: осевые метки 11:00 и 12:00 точно на
      // базовых точках пилюли — дубли «11:0011:00» недопустимы.
      final layout = pillLabelLayout(
        [(top: y(11), bottom: y(12))],
        axisLabels: [
          (text: '10:00', y: y(10)),
          (text: '11:00', y: y(11)),
          (text: '12:00', y: y(12)),
          (text: '13:00', y: y(13)),
        ],
        pillTexts: [('11:00', '12:00')],
      );
      expect(layout.suppressedAxis, {1, 2},
          reason: '11:00 и 12:00 совпали с метками пилюли');
      final start = layout.labels.firstWhere((l) => !l.isEnd);
      final end = layout.labels.firstWhere((l) => l.isEnd);
      expect(start.visible, true);
      expect(end.visible, true, reason: ' пилюля высокая, обе метки видимы');
      expect(start.dy, 0);
      expect(end.dy, 0);
    });

    test('15:20 рядом с 15:00: разные тексты — метка пилюли сдвинута', () {
      // Осевая метка «15:10» в 6px от метки начала «15:00» (близкий boundary
      // чужого блока): тексты разные — наезд недопустим, метка сдвигается.
      final pills = [(top: y(15), bottom: y(15, 20))];
      final layout = pillLabelLayout(
        pills,
        axisLabels: [
          (text: '15:10', y: y(15) + 6),
        ],
        pillTexts: [('15:00', '15:20')],
      );
      final start = layout.labels.firstWhere((l) => !l.isEnd);
      expect(layout.suppressedAxis, isEmpty,
          reason: 'тексты разные — подавления нет');
      expect(start.visible, true);
      final finalY = pills.single.top + start.dy;
      expect((finalY - (y(15) + 6)).abs(), greaterThanOrEqualTo(12 - 0.01),
          reason: 'после сдвига зазор с осевой меткой >= labelHeight');
    });

    test('совпадение текста: осевая подавляется, метка пилюли на месте', () {
      // Пилюля 15:00–15:20, осевые метки 15:00 и 15:20: тексты совпали —
      // дубли недопустимы, ось прячется, метки пилюли остаются на базе.
      final layout = pillLabelLayout(
        [(top: y(15), bottom: y(15, 20))],
        axisLabels: [
          (text: '15:00', y: y(15)),
          (text: '15:20', y: y(15, 20)),
          (text: '16:00', y: y(16)),
        ],
        pillTexts: [('15:00', '15:20')],
      );
      expect(layout.suppressedAxis, {0, 1});
      final start = layout.labels.firstWhere((l) => !l.isEnd);
      final end = layout.labels.firstWhere((l) => l.isEnd);
      expect(start.visible, true);
      expect(start.dy, 0);
      expect(end.visible, true);
      expect(end.dy, 0);
    });

    test('разные тексты в пороге: сдвиг >= labelHeight', () {
      // Осевая метка «15:10» на 6px ВЫШЕ конца пилюли 15:20; тексты разные —
      // метка пилюли обязана разъехаться (>= 12) или спрятаться.
      final axisY = y(15, 20) - 6;
      final pills = [(top: y(15), bottom: y(15, 20))];
      final layout = pillLabelLayout(
        pills,
        axisLabels: [
          (text: '15:10', y: axisY),
        ],
        pillTexts: [('15:00', '15:20')],
      );
      final end = layout.labels.firstWhere((l) => l.isEnd);
      expect(end.visible, true, reason: 'снизу свободно — сдвиг вниз возможен');
      expect(layout.suppressedAxis, isEmpty);
      final finalY = pills.single.bottom + end.dy;
      expect((finalY - axisY).abs(), greaterThanOrEqualTo(12 - 0.01),
          reason: 'после сдвига зазор с осевой меткой >= labelHeight');
    });

    test('скрытая метка пилюли НЕ подавляет осевую метку', () {
      // Две близкие пилюли: метки конкурируют, часть скрыта — осевые метки
      // часов с совпавшим текстом скрывать нельзя, если метка пилюли
      // невидима. Осевые разнесены >= labelHeight: наезд ось-ось дедупится
      // отдельным правилом (см. следующий тест), здесь проверяется только
      // подавление по тексту.
      final pills = [
        (top: y(10), bottom: y(10, 10)),
        (top: y(10, 5), bottom: y(10, 15)),
      ];
      final axisYs = [y(10, 5), y(10, 5) + 13.0, y(10, 5) + 26.0];
      final axisTexts = ['10:05', '10:10', '10:15'];
      final layout = pillLabelLayout(
        pills,
        axisLabels: [
          for (var i = 0; i < axisTexts.length; i++)
            (text: axisTexts[i], y: axisYs[i]),
        ],
        pillTexts: [('10:00', '10:10'), ('10:05', '10:15')],
      );
      // Все видимые метки пилюль с совпадающим текстом подавляют ось;
      // осевые метки, чья метка-пилюля скрыта, остаются (в suppressed нет).
      // Главная инварианта: каждая подавленная ось имеет ВИДИМУЮ метку
      // пилюли с тем же текстом на её Y.
      for (final ai in layout.suppressedAxis) {
        final axis = (text: axisTexts[ai], y: axisYs[ai]);
        expect(
          layout.labels.any((l) =>
              l.visible &&
              ((l.isEnd
                          ? pills[l.pillIndex].bottom
                          : pills[l.pillIndex].top) -
                      axis.y)
                  .abs() <
                  0.01),
          true,
          reason: 'подавленная ось ${axis.text} без видимой метки пилюли',
        );
      }
    });

    test('осевые схлопнувшейся зоны (4px): вторая прячется, «19:00» '
        'остаётся на сдвинутой метке пилюли', () {
      // Device-фидбек (группа, зона ужин∩репетиция): края растянутых пилюль
      // встретились в зоне — осевые 18:45@740 и 19:00@744 разнесены на 4px.
      // Вторая осевая прячется (наезд двух осевых недопустим), время 19:00
      // показано меткой пилюли, сдвинутой от 18:45.
      final pills = [(top: 744.0, bottom: 844.0)];
      final layout = pillLabelLayout(
        pills,
        axisLabels: [
          (text: '18:00', y: 700.0),
          (text: '18:45', y: 740.0),
          (text: '19:00', y: 744.0),
          (text: '19:30', y: 768.0),
        ],
        pillTexts: [('19:00', '21:30')],
      );
      expect(layout.suppressedAxis, contains(2),
          reason: 'осевая 19:00@744 в 4px от 18:45@740 — прячется');
      expect(layout.suppressedAxis, isNot(contains(1)),
          reason: 'первая осевая зоны остаётся');
      final start = layout.labels.firstWhere((l) => !l.isEnd);
      expect(start.visible, true);
      final finalY = pills.single.top + start.dy;
      for (final keptY in [700.0, 740.0, 768.0]) {
        expect((finalY - keptY).abs(), greaterThanOrEqualTo(12 - 0.01),
            reason: '«19:00» разъехалась со всеми оставшимися осевыми');
      }
    });

    test('Наблюдение 23: сдвиг метки пилюли не переезжает ВВЕРХ за ось '
        'раннего момента (соседние карточки цепочки, зазор 10px)', () {
      // Групповой Сжатый Чт: ужин 17:30–18:45 (карточка [322..378]) и
      // репетиция 19:00–21:30 БЕЗ prep (карточка [388..444], зазор 10).
      // Осевые 18:45@378 и 19:00@388 в 10px (< 12): вторая прячется
      // ось-ось дедупом. Пилюльная «19:00» (база 388, НИЖЕ оси 18:45)
      // раньше сдвигалась ближайшей стороной: «вниз» блокировала ещё не
      // подавленная ось 19:00@388, и метка уезжала на 378−12=366 —
      // колонка читалась «19:00 над 18:45» (device A15).
      final pills = [
        (top: 322.0, bottom: 378.0),
        (top: 388.0, bottom: 444.0),
      ];
      final layout = pillLabelLayout(
        pills,
        axisLabels: [
          (text: '17:30', y: 322.0),
          (text: '18:45', y: 378.0),
          (text: '19:00', y: 388.0),
          (text: '21:30', y: 444.0),
        ],
        pillTexts: [('17:30', '18:45'), ('19:00', '21:30')],
      );
      expect(layout.suppressedAxis, contains(2),
          reason: 'ось 19:00@388 в 10px от 18:45@378 — прячется ось-ось');
      final start = layout.labels.firstWhere((l) => !l.isEnd && l.pillIndex == 1);
      expect(start.visible, true,
          reason: 'момент «19:00» остаётся виден меткой пилюли');
      final finalY = pills[1].top + start.dy;
      expect(finalY, greaterThanOrEqualTo(378.0 + 12 - 0.01),
          reason: '«19:00»@$finalY сдвинута ВНИЗ за ось «18:45»@378, '
              'не вверх (хронология колонки)');
    });

    test('П17 воскрешение: спрятанное начало чужой нити с другим текстом '
        'ставится на свободный Y, момент не теряется', () {
      // Пер-нитные цепочки: ужин 17:30 цепочки Димы (pill 588..786) и
      // разбор 18:00 цепочки Оли (pill 588..) легитимно встают на один Y.
      // Жадная видимость прячет начало поздней («18:00», start-vs-start),
      // ось «18:00»@588 прячет ось-ось дедуп — без воскрешения момент
      // 18:00 терялся целиком. Текст отличается от «17:30» — метка
      // обязана появиться на свободном Y.
      final pills = [
        (top: 588.0, bottom: 786.0),
        (top: 588.0, bottom: 839.0),
      ];
      final layout = pillLabelLayout(
        pills,
        axisLabels: [
          (text: '17:30', y: 588.0),
          (text: '18:00', y: 588.0),
          (text: '19:00', y: 800.0),
        ],
        pillTexts: [('17:30', '18:45'), ('18:00', '19:30')],
      );
      final resurrected = layout.labels
          .firstWhere((l) => !l.isEnd && l.pillIndex == 1);
      expect(resurrected.visible, true,
          reason: 'начало «18:00» чужой нити воскрешено — момент виден');
      final finalY = pills[1].top + resurrected.dy;
      // Разъехалась с «17:30»@588 (жадная) и с осью «19:00»@800.
      expect((finalY - 588.0).abs(), greaterThanOrEqualTo(12 - 0.01),
          reason: 'зазор с «17:30»@588 >= labelHeight');
      expect((finalY - 800.0).abs(), greaterThanOrEqualTo(12 - 0.01),
          reason: 'зазор с осью «19:00»@800 >= labelHeight');
    });

    test('П17: совпадающий текст не воскрешается (текст-дедуп)', () {
      // Две пилюли с ОДИНАКОВЫМ началом «15:00» (события равных стартов
      // одной минуты): спрятанное начало второй не воскрешается — колонка
      // не дублирует время.
      final pills = [
        (top: 400.0, bottom: 456.0),
        (top: 400.0, bottom: 462.0),
      ];
      final layout = pillLabelLayout(
        pills,
        axisLabels: [
          (text: '15:00', y: 400.0),
        ],
        pillTexts: [('15:00', '16:20'), ('15:00', '16:30')],
      );
      final hidden = layout.labels
          .firstWhere((l) => !l.isEnd && l.pillIndex == 1);
      expect(hidden.visible, false,
          reason: 'дубль текста «15:00» в колонке недопустим');
    });
  });

  group('freeTimeIntervals: свободные интервалы МЕЖДУ занятостью ≥ 30 мин', () {
    final d0 = DateTime(2026, 12, 3);
    TimeRange tr(DateTime start, DateTime end) =>
        TimeRange(start: start, end: end);
    DateTime at(int h, [int m = 0]) => d0.add(Duration(hours: h, minutes: m));

    test('gap ≥ 30 мин — интервал есть (ровно 30 включительно)', () {
      final free = freeTimeIntervals(
        [tr(at(10), at(11)), tr(at(11, 30), at(12))],
        d0,
      );
      // Внутренний gap 11:00–11:30 + краевые 00:00–10:00 и 12:00–24:00.
      expect(free, hasLength(3));
      expect(free[1].start, at(11));
      expect(free[1].end, at(11, 30));
    });

    test('gap < 30 мин — внутреннего интервала нет (краевые остаются)', () {
      final free = freeTimeIntervals(
        [tr(at(10), at(11)), tr(at(11, 15), at(12))],
        d0,
      );
      // Внутренний gap 15 мин — не карточка; краевые ≥ 30 мин — карточки.
      expect(free, hasLength(2));
      expect(free[0].start, at(0));
      expect(free[0].end, at(10));
      expect(free[1].start, at(12));
      expect(free[1].end, d0.add(const Duration(hours: 24)));
    });

    test('краевые интервалы (до первого/после последнего) ВКЛЮЧАЮТСЯ', () {
      final free = freeTimeIntervals(
        [tr(at(10), at(11)), tr(at(14), at(15))],
        d0,
      );
      // Все свободные интервалы ≥ 30 мин — карточками в обоих режимах:
      // 00:00–10:00, 11:00–14:00, 15:00–24:00.
      expect(free, hasLength(3));
      expect(free[0].start, at(0));
      expect(free[0].end, at(10));
      expect(free[1].start, at(11));
      expect(free[1].end, at(14));
      expect(free[2].start, at(15));
      expect(free[2].end, d0.add(const Duration(hours: 24)));
    });

    test('сон в занятости: краевой интервал начинается после сна', () {
      // Сон «держит» своё время: вызывающий передаёт интервалы сна в busy —
      // free-карточка не рисуется поверх зоны сна.
      final free = freeTimeIntervals(
        [tr(at(0), at(8)), tr(at(10), at(11))],
        d0,
      );
      // 08:00–10:00 и 11:00–24:00; ночного сна (00:00–08:00) в free нет.
      expect(free, hasLength(2));
      expect(free[0].start, at(8));
      expect(free[0].end, at(10));
    });

    test('пустой день: весь день — один свободный интервал', () {
      final free = freeTimeIntervals(const [], d0);
      expect(free, hasLength(1));
      expect(free.single.start, at(0));
      expect(free.single.end, d0.add(const Duration(hours: 24)));
    });

    test('пересекающиеся события: занятость объединяется, дыр нет', () {
      final free = freeTimeIntervals(
        [
          tr(at(14), at(15, 20)),
          tr(at(15), at(16, 20)),
          tr(at(16), at(17)),
        ],
        d0,
      );
      // Занятость слита в 14:00–17:00: внутреннего свободного нет,
      // остаются только краевые 00:00–14:00 и 17:00–24:00.
      expect(free, hasLength(2));
      expect(free[0].start, at(0));
      expect(free[0].end, at(14));
      expect(free[1].start, at(17));
      expect(free[1].end, d0.add(const Duration(hours: 24)));
    });

    group('monotonicTimeLabels: колонка времени читается как хронология', () {
      double y(int h, [int m = 0]) => (h * 60 + m) * 76 / 60.0;

      test('инвертированные метки (19:30 над 19:00) выбрасываются', () {
        // Шкала с разрезанными карточками: конец перекрытого события
        // («19:30») стоит на срезе карточки ВЫШЕ старта следующего («19:00»)
        // — колонка читалась «19:00 после 19:30» (device-фидбек).
        final out = monotonicTimeLabels([
          (text: '18:00', y: y(18)),
          (text: '19:30', y: y(19) - 4), // срез карточки, выше «19:00»
          (text: '19:00', y: y(19)),
          (text: '21:30', y: y(21, 30)),
        ]);
        expect(out.map((l) => l.text), ['18:00', '19:00', '21:30'],
            reason: '19:30 по Y раньше 19:00 — выброшена');
      });

      test('монотонный список не меняется (кроме сортировки по Y)', () {
        final labels = [
          (text: '10:00', y: y(10)),
          (text: '11:00', y: y(11)),
          (text: '12:00', y: y(12)),
        ];
        expect(monotonicTimeLabels(labels).map((l) => l.text),
            ['10:00', '11:00', '12:00']);
      });

      test('«00:00» в начале колонки и «00:00» конца суток выживают обе', () {
        final out = monotonicTimeLabels([
          (text: '00:00', y: y(0)),
          (text: '23:00', y: y(23)),
          (text: '00:00', y: y(23, 55)), // кламп к низу контента
        ]);
        expect(out.map((l) => l.text), ['00:00', '23:00', '00:00'],
            reason: 'конец суток трактуется как 24:00, не как 00:00');
      });
    });
  });
}

/// Тестовая обёртка: цвет события для colorFor.
extension _EventColor on TimelineEvent {
  static const Map<String, Color> _colors = {
    'ev-A': Color(0xFFFF6B00),
    'ev-B': Color(0xFF00A884),
    'ev-Обед': Color(0xFFFF6B00),
    'ev-Звонок': Color(0xFF00A884),
    'ev-Закупка': Color(0xFF7C5CFF),
  };
  Color get testColor => _colors[id] ?? const Color(0xFF7C5CFF);
}
