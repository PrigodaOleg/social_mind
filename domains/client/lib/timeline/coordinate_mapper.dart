/// Маппер координат таймлайна: честная шкала («Шкала») vs сжатие длинных
/// интервалов («Сжатый»).
///
/// В сжатом режиме любой непрерывный интервал длиннее [compressThreshold]
/// (сон, долгая работа, длинное пустое окно) занимает фиксированную высоту
/// [compressedHeight] с бейджем реальной длительности; остальные отрезки дня
/// масштабируются пропорционально. Сжатый блок по тапу локально разворачивается
/// в реальный масштаб.
///
/// Маппер чистый (без Flutter-импортов) - переиспользуется личным, групповым
/// и недельным режимами и тестируется юнит-тестами.
library;

import 'dart:math' as math;

import 'package:closers/repository/models/models.dart';

/// Режим отображения шкалы времени.
enum TimelineScaleMode {
  /// Честная пропорциональная шкала: 1 час = pxPerHour.
  scaled,

  /// Длинные интервалы (> [TimelineCoordinateMapper.compressThreshold])
  /// сжаты до фиксированной высоты.
  compressed,
}

/// Происхождение сжимаемого интервала (для стабильных ключей разворота).
enum CompressOrigin {
  /// Интервал SleepState (сон).
  sleep,

  /// Событие/задача с timeRange.
  event,

  /// Длинное свободное окно.
  freeGap,
}

/// Сегмент сжатого дня.
sealed class MappedSegment {
  MappedSegment({required this.start, required this.end});

  final DateTime start;
  final DateTime end;

  Duration get duration => end.difference(start);

  /// Высота сегмента в пикселях.
  double get height;
}

/// Часовой (масштабируемый) сегмент: рисуется пропорционально времени.
class HourSegment extends MappedSegment {
  HourSegment({
    required super.start,
    required super.end,
    required this.pxPerHour,
  });

  final double pxPerHour;

  @override
  double get height => duration.inMinutes / 60.0 * pxPerHour;
}

/// Сжатый блок: сон / долгое событие / длинное пустое окно.
class CompressedSegment extends MappedSegment {
  CompressedSegment({
    required super.start,
    required super.end,
    required this.origin,
    required this.label,
    required this.expanded,
    required this.pxPerHour,
    required this.compressedHeight,
  });

  final CompressOrigin origin;

  /// Человекочитаемая подпись («Сон», «Репетиция группы», «Окно фокуса»).
  final String label;

  /// Развёрнут ли блок (сжатые разворачиваются по тапу).
  final bool expanded;

  final double pxPerHour;
  final double compressedHeight;

  /// Развёрнутый блок рисуется в честном масштабе.
  @override
  double get height =>
      expanded ? duration.inMinutes / 60.0 * pxPerHour : compressedHeight;

  /// Ключ разворота (стабилен между пересборками маппера).
  String get key => TimelineCoordinateMapper.keyFor(origin, start);
}

/// Метрики вёрстки сжатого режима. Единый источник для виджетов и пейнтеров,
/// чтобы края капсулы на оси и карточки справа совпадали пиксель-в-пиксель.
abstract final class TimelineBlockMetrics {
  /// Вертикальный зазор между карточками в сжатом режиме.
  static const double blockGap = 10.0;

  /// Минимальная высота карточки события в сжатом режиме.
  static const double minCardHeight = 56.0;

  /// Фиксированная высота буфера дороги (prep) в сжатом режиме —
  /// текст «Дорога в зал · 40 мин» не обрезается.
  static const double prepMinHeight = 32.0;
}

/// Единая структура геометрии блока (карточка события + prep-буфер).
/// И виджеты, и пейнтеры обязаны брать координаты отсюда
/// ([TimelineCoordinateMapper.layoutForRange]), а не считать их по-своему —
/// иначе капсула на оси и карточка расходятся краями.
class TimelineBlockLayout {
  const TimelineBlockLayout({
    required this.top,
    required this.height,
    this.prepTop,
    this.prepHeight,
    this.prepPillTop,
    this.prepPillBottom,
    this.pillTop,
    this.pillBottom,
    this.flushBottom = false,
    this.pillExtended = false,
    this.pillTimeTrue = false,
  });

  /// Y верхней границы карточки (без prep-буфера).
  final double top;

  /// Высота карточки (уже с учётом минимальной высоты режима).
  final double height;

  /// Y верхней границы prep-буфера; null — буфер не задан или в линейном
  /// режиме считается пропорционально с учётом столкновений (виджетом).
  final double? prepTop;

  /// Высота prep-буфера (в сжатом режиме фиксированная).
  final double? prepHeight;

  /// Время-истинная геометрия prep-ПИЛЮЛИ на оси (классическая prep-
  /// коллизия: события не пересекаются, prep-буфер заходит в предыдущее
  /// событие). Головка = yFor(старт prep) — честный транзиент «18:20»,
  /// хвост = yFor(старт события) — ровно на головке своей пилюли (стык).
  /// null — prep-пилюля рисуется по prep-карточке цепочки (prepTop/
  /// prepHeight). Пишутся ТОЛЬКО парой.
  final double? prepPillTop;
  final double? prepPillBottom;

  /// Y-геометрия ПИЛЮЛИ на оси, если она не совпадает с карточкой:
  /// в «Шкале» с коллизиями карточки режутся границами по центру
  /// пересечения пилюль, а пилюли остаются время-истинными (пересечение
  /// пилюль и показывает коллизию). null — пилюля = карточка.
  final double? pillTop;
  final double? pillBottom;

  /// Визуальная стыковка с НИЖНИМ соседом: карточка убирает нижний margin,
  /// иначе container-щель 3px разрывает стык коллайдеров («в Сжатом
  /// расстояние между карточками при коллизиях должно быть вплотную»).
  /// Геометрическая стыковка (top == prev.bottom) — уже у упаковщика,
  /// флаг убирает последнюю визуальную щель.
  final bool flushBottom;

  /// Пилюля продолжается НИЖЕ карточки, внутри пилюли следующего события
  /// (prep-стопка «Разбор ∩ Репетиция», семантика «А»): конец события
  /// в колонке меток ставится к низу ПИЛЮЛИ (расширенной), а не карточки —
  /// метка 19:30 честно стоит на конце серой пилюли. Кламп меток к
  /// карточным границам (§8) для таких событий не применяется: время
  /// остаётся монотонным по Y (19:30 ниже 19:00).
  final bool pillExtended;

  /// Пилюля время-истинна ДО КОНЦА события: pillBottom = yFor(конец
  /// события) и может выступать ниже компактной карточки (классическая
  /// prep-коллизия: низ серой пилюли — честный транзиент «18:45», метка
  /// встаёт на пилюлю, кламп к карточным границам не применяется).
  final bool pillTimeTrue;

  double get pillTopY => pillTop ?? top;
  double get pillBottomY => pillBottom ?? bottom;

  /// Нижняя граница карточки.
  double get bottom => top + height;
}

/// Геометрия доезда слайда дня — «жёсткий лист» (бесшовный переход по
/// вертикальным упорам): обе канвы (уходящая и въезжающая) едут ОДНО
/// расстояние [travel], старт въезжающей [inStart] — ровно на шве уходящей
/// канвы в момент старта слайда, поэтому шов между ними не расходится весь
/// слайд, в конце въезжающая встаёт на 0, уходящая уезжает ровно в ноль.
///
/// Контекст device-бага: слайд перезапускал движение с нуля — въезжающая
/// канва «исчезала и приезжала с противоположной стороны». Теперь слайд
/// продолжает движение пальца: шов = нижняя граница уходящей канвы (motion >
/// 0) или её верхняя (motion < 0) на момент отпускания.
///
/// [motion] — направление контента (+1 — уходит вверх = следующий день,
/// −1 — уходит вниз = предыдущий). [slideFrom] — scroll-смещение в момент
/// старта слайда: за границей дня (rubber-band) при живом драге, любое
/// внутри дня при тапе по скрабберу. [outHeight]/[inHeight] — высоты канв
/// уходящего/въезжающего дня. [minTravel] — минимальный пробег: при малом
/// шве (мелкий упор / тап в начале дня) слайд со швом-пробегом оставлял
/// уходящую канву ВНУТРИ вьюпорта — она исчезала резко на конце слайда, а
/// въезжающая появлялась скачком у границы (device-фидбек). Пробег не
/// меньше вьюпорта/канвы: уходящая уезжает ЦЕЛИКОМ за границу экрана,
/// въезжающая стартует за экраном и доезжает до 0; канвы едут одним
/// расстоянием с одной скоростью — «едут вместе».
({double travel, double inStart, double travel2}) daySheetSlideGeometry({
  required int motion,
  required double slideFrom,
  required double outHeight,
  required double inHeight,
  required double viewportH,
  double minTravel = 0,
}) {
  // motion > 0 (жест ВВЕРХ, следующий день выезжает СНИЗУ, обе едут
  // ВВЕРХ): шов = низ уходящей = outHeight - slideFrom; финал — верх
  // въезжающей у верха экрана (offset 0). Одна фаза.
  // motion < 0 (жест ВНИЗ, предыдущий день выезжает СВЕРХУ, обе едут
  // ВНИЗ): шов = верх уходящей = -slideFrom (slideFrom ≤ 0 — rubber-band
  // за верхнюю границу); въезжающая стартует низом на шве: inStart =
  // motion * travel. Финал фазы 1 — верх въезжающей у ВЕРХА экрана
  // (top = 0): при inHeight ≥ вьюпорта внутри бокса-вьюпорта стоит
  // offset = max (низ контента у низа — низ примагничен), при inHeight <
  // вьюпорта offset = 0 (весь день у верха — верх примагничен).
  // Фаза 2 (только короткая въезжающая): старая страница, видимая ниже
  // шва, плавно уезжает вниз при стоящей новой: travel2 = вьюпорт −
  // высота новой (верх уходящей доедет до низа экрана).
  final travel = math.max(
    motion > 0 ? outHeight - slideFrom : inHeight + slideFrom,
    1.0,
  );
  final travel2 = motion < 0 ? math.max(0.0, viewportH - inHeight) : 0.0;
  final t = math.max(travel, minTravel);
  return (travel: t, inStart: motion * t, travel2: travel2);
}

/// Пересчёт времени дня в Y-координаты канвы с учётом сжатия.
class TimelineCoordinateMapper {
  TimelineCoordinateMapper({
    required this.mode,
    required this.dayStart,
    required this.pxPerHour,
    List<TimeRange> compressible = const [],
    Map<CompressOrigin, List<TimeRange>>? typed,
    this.labelsByKey = const {},
    this.expandedKeys = const {},
    this.compressedHeight = 48,
    this.compressThreshold = const Duration(minutes: 90),
    this.segmentGap = 0.0,
    this.layoutOverrides = const {},
  })  : _typed = typed ??
            {
              for (final origin in CompressOrigin.values)
                origin: [for (final r in compressible) r],
            },
        assert(
          compressible.isEmpty || typed == null,
          'Задайте либо compressible (origin freeGap), либо typed',
        );

  final TimelineScaleMode mode;
  final DateTime dayStart;
  final double pxPerHour;

  /// Сжимаемые интервалы по происхождению.
  final Map<CompressOrigin, List<TimeRange>> _typed;

  /// Метки блоков по ключу разворота («Сон», «Репетиция группы»).
  final Map<String, String> labelsByKey;

  /// Ключи развёрнутых блоков.
  final Set<String> expandedKeys;

  /// Высота сжатого блока.
  final double compressedHeight;

  /// Порог сжатия.
  final Duration compressThreshold;

  /// Зазор между сегментами в сжатом режиме (последовательная вёрстка без
  /// наложений: высота дня = сумма высот сегментов + зазоры).
  final double segmentGap;

  /// Ручные раскладки блоков по ключу [keyFor] (origin event, начало события):
  /// последовательная упаковка карточек личного сжатого режима сдвигает блок
  /// ниже предыдущего, когда сегментной сетки не хватает. И пейнтер капсул,
  /// и карточка берут геометрию только через [layoutForRange], поэтому капсула
  /// на оси и карточка остаются совпадающими границами пиксель-в-пиксель.
  final Map<String, TimelineBlockLayout> layoutOverrides;

  /// Копия маппера с ручными раскладками блоков (последовательная упаковка
  /// карточек): [layoutOverrides] заполняет экран-владелец до построения
  /// виджетов и пейнтеров.
  TimelineCoordinateMapper withLayoutOverrides(
    Map<String, TimelineBlockLayout> overrides,
  ) =>
      TimelineCoordinateMapper(
        mode: mode,
        dayStart: dayStart,
        pxPerHour: pxPerHour,
        typed: _typed,
        labelsByKey: labelsByKey,
        expandedKeys: expandedKeys,
        compressedHeight: compressedHeight,
        compressThreshold: compressThreshold,
        segmentGap: segmentGap,
        layoutOverrides: overrides,
      );

  /// Стабильный ключ блока: origin + минуты от фиксированной эпохи.
  static String keyFor(CompressOrigin origin, DateTime start) {
    final minutes = start.difference(_epoch).inMinutes;
    return '${origin.name}-$minutes';
  }

  /// Ключ события по ПОЛНОМУ диапазону (старт+конец). События с равными
  /// стартами (Звонок 15:00–16:20 / Сведение 15:00–16:30) получали один
  /// keyFor(event, start): одна запись layoutOverrides — карточка второго
  /// читала раскладку первого (дыра на канве), растяжка пилюль пары писала
  /// в тот же ключ (пилюля «не по правилу сжатия»). Range-ключ уникален
  /// для каждого события; сон и free-гэпы остаются на [keyFor] — их старта
  /// достаточно (равные старты разных снов/окон не встречаются).
  static String keyForRange(CompressOrigin origin, TimeRange range) {
    final s = range.start.difference(_epoch).inMinutes;
    final e = range.end.difference(_epoch).inMinutes;
    return '${origin.name}-$s-$e';
  }

  static final DateTime _epoch = DateTime(2020);

  /// Высота сжатого блока по умолчанию (для виджетов поверх канвы).
  static const double compressedHeightDefault = 48;

  /// Все сжимаемые интервалы (порог уже применён при вызове).
  List<(TimeRange, CompressOrigin)> get _candidates => [
        for (final entry in _typed.entries)
          for (final r in entry.value) (r, entry.key),
      ];

  /// Разбивает сутки [from]..[to] на сегменты: сжатые блоки на своих местах,
  /// остальное - часовые сегменты.
  List<MappedSegment> segments({DateTime? from, DateTime? to}) {
    final start = from ?? dayStart;
    final end = to ?? dayStart.add(const Duration(hours: 24));
    if (mode == TimelineScaleMode.scaled) {
      return [
        HourSegment(start: start, end: end, pxPerHour: pxPerHour),
      ];
    }

    final compressed = [
      ..._candidates.where((c) =>
          c.$1.duration > compressThreshold &&
          !c.$1.end.isBefore(start) &&
          !c.$1.start.isAfter(end)),
    ]..sort((a, b) {
        // Детерминированный порядок: по началу, при равных стартах — по
        // происхождению (sleep > event > freeGap): List.sort в Dart не
        // стабилен, а без tie-break порядок кандидатов зависел бы от порядка
        // итерации Map.
        final byStart = a.$1.start.compareTo(b.$1.start);
        if (byStart != 0) return byStart;
        return a.$2.index.compareTo(b.$2.index);
      });

    final result = <MappedSegment>[];
    var cursor = start;
    for (final (range, origin) in compressed) {
      // Клип к курсору: блок, начинающийся внутри/ровно на границе
      // предыдущего сжатого блока, рисуется строго после него. Без клипа
      // yFor отдаёт для такого старта позицию до конца предыдущего блока,
      // и виджет/пейнтер рисуют блок поверх соседа (наложение «Репетиция
      // поверх Сна»).
      var segStart = range.start.isBefore(cursor) ? cursor : range.start;
      if (segStart.isBefore(start)) segStart = start;
      final segEnd = range.end.isAfter(end) ? end : range.end;
      if (!segEnd.isAfter(segStart)) {
        // Полностью поглощён предыдущим блоком.
        continue;
      }
      if (segStart.isAfter(cursor)) {
        // Честный зазор до блока.
        result.add(
            HourSegment(start: cursor, end: segStart, pxPerHour: pxPerHour));
      }
      result.add(CompressedSegment(
        start: segStart,
        end: segEnd,
        origin: origin,
        // Событие — по range-ключу (см. [keyForRange]); writer
        // (_makeMapper) кладёт подпись под тем же ключом клипнутого
        // диапазона. Сон и free-гэп — по старту, как раньше.
        label: labelsByKey[origin == CompressOrigin.event
                ? keyForRange(origin, range)
                : keyFor(origin, range.start)] ??
            switch (origin) {
              CompressOrigin.sleep => 'Сон',
              CompressOrigin.event => 'Событие',
              CompressOrigin.freeGap => 'Свободно',
            },
        expanded: expandedKeys.contains(
          origin == CompressOrigin.event
              ? keyForRange(origin, range)
              : keyFor(origin, range.start),
        ),
        pxPerHour: pxPerHour,
        // Событие и free-слот занимают блок не ниже minCardHeight:
        // карточка клампится в ту же высоту (layoutForRange / упаковщик),
        // иначе она вылезает за свой сегмент и наползает на соседний
        // блок. Сон остаётся 48px — карточки у него нет.
        compressedHeight: (origin == CompressOrigin.event ||
                    origin == CompressOrigin.freeGap) &&
                compressedHeight < TimelineBlockMetrics.minCardHeight
            ? TimelineBlockMetrics.minCardHeight
            : compressedHeight,
      ));
      cursor = segEnd;
    }
    if (cursor.isBefore(end)) {
      result.add(HourSegment(start: cursor, end: end, pxPerHour: pxPerHour));
    }
    return result;
  }

  /// Полная высота диапазона в пикселях (с учётом зазоров [segmentGap]).
  double heightForRange({DateTime? from, DateTime? to}) {
    final segs = segments(from: from, to: to);
    var sum = 0.0;
    for (var i = 0; i < segs.length; i++) {
      sum += segs[i].height;
      if (segmentGap > 0 && i < segs.length - 1) sum += segmentGap;
    }
    return sum;
  }

  /// Y-координата момента [time] относительно начала дня.
  double yFor(DateTime time) {
    var y = 0.0;
    final segs = segments();
    for (var i = 0; i < segs.length; i++) {
      final seg = segs[i];
      if (!time.isAfter(seg.end)) {
        if (time.isBefore(seg.start)) return y;
        if (seg is CompressedSegment && !seg.expanded) {
          final total = seg.duration.inMinutes.clamp(1, 1 << 31);
          final frac = time.difference(seg.start).inMinutes / total;
          return y + frac * seg.height;
        }
        return y + time.difference(seg.start).inMinutes / 60.0 * pxPerHour;
      }
      y += seg.height;
      if (segmentGap > 0 && i < segs.length - 1) y += segmentGap;
    }
    return y;
  }

  /// Обратный пересчёт: время по Y (для тапов/драга). Внутри сжатого блока
  /// возвращает пропорциональное время, но движок драга его отбрасывает
  /// (блок неразрывен).
  DateTime timeFor(double y) {
    var acc = 0.0;
    final segs = segments();
    for (var i = 0; i < segs.length; i++) {
      final seg = segs[i];
      final h = seg.height;
      final isLast = i == segs.length - 1;
      if (y < acc + h || isLast) {
        final local = (y - acc).clamp(0.0, h);
        if (seg is CompressedSegment && !seg.expanded) {
          final frac = (local / h).clamp(0.0, 1.0);
          return seg.start.add(Duration(
            minutes: (frac * seg.duration.inMinutes).round(),
          ));
        }
        final minutes = (local / pxPerHour * 60).round();
        return seg.start.add(Duration(
          minutes: minutes.clamp(0, seg.duration.inMinutes),
        ));
      }
      acc += h;
      if (segmentGap > 0 && i < segs.length - 1) acc += segmentGap;
    }
    return dayStart;
  }

  /// Сегмент, содержащий Y (для тапов по сжатым блокам).
  MappedSegment? segmentAt(double y) {
    var acc = 0.0;
    final segs = segments();
    for (var i = 0; i < segs.length; i++) {
      final seg = segs[i];
      final h = seg.height;
      if (y < acc + h) return seg;
      acc += h;
      if (segmentGap > 0 && i < segs.length - 1) acc += segmentGap;
    }
    return segs.isEmpty ? null : segs.last;
  }

  /// Единая геометрия блока события для виджетов и пейнтеров: карточка и
  /// prep-буфер с учётом минимальных высот режима.
  ///
  /// Сжатый режим: prep-буфер имеет фиксированную высоту
  /// [TimelineBlockMetrics.prepMinHeight] и примыкает к карточке сверху
  /// (prepTop = top - prepHeight); в линейном режиме prepTop/prepHeight
  /// равны null — виджет считает их сам (учёт столкновений с соседями).
  TimelineBlockLayout layoutForRange(TimeRange range) {
    // Ручная раскладка последовательной упаковки: капсула на оси и карточка
    // обязаны получить одну и ту же геометрию блока. Событие — по
    // range-ключу ([keyForRange]): события с равными стартами делили один
    // ключ и читали чужую раскладку.
    final override = layoutOverrides[keyForRange(CompressOrigin.event, range)];
    if (override != null) return override;
    final top = yFor(range.start);
    final rawHeight = heightForRange(from: range.start, to: range.end);
    if (mode != TimelineScaleMode.compressed) {
      return TimelineBlockLayout(
        top: top,
        height: rawHeight,
      );
    }
    final height = rawHeight.clamp(
      TimelineBlockMetrics.minCardHeight,
      double.infinity,
    );
    final prepMin = TimelineBlockMetrics.prepMinHeight;
    return TimelineBlockLayout(
      top: top,
      height: height,
      prepTop: top - prepMin,
      prepHeight: prepMin,
    );
  }
}
