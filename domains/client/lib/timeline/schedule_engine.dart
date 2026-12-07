/// Плагинный движок таймлайна: собирает результаты [ContextEvaluator]-плагинов
/// в единую оценку слотов дня. Ядро ничего не знает о конкретных правилах -
/// новые плагины добавляются в список, не изменяя этот файл.
library;

import 'package:closers/repository/models/models.dart';
import 'package:closers/timeline/context_evaluators.dart';
import 'package:closers/timeline/graph_resolver.dart';

/// Одна строка в итоговом «плане» движка: слот и его совокупная оценка.
class TimelineSlot {
  TimelineSlot({
    required this.range,
    required this.scoreDelta,
    required this.tags,
    required this.visualLayers,
    required this.busy,
  });

  factory TimelineSlot.empty(TimeRange range) => TimelineSlot(
        range: range,
        scoreDelta: 0,
        tags: const [],
        visualLayers: const [],
        busy: false,
      );

  final TimeRange range;

  /// Сумма [SlotEvaluation.scoreDelta] всех плагинов.
  final double scoreDelta;

  /// Теги всех плагинов (порядок = порядок плагинов).
  final List<String> tags;

  /// Слои всех плагинов, в порядке плагинов.
  final List<VisualLayerSpec> visualLayers;

  /// Слот занят событием/задачей с timeRange.
  final bool busy;

  /// Слот с отрицательным итогом - «тяжёлый».
  bool get isHeavy => scoreDelta < -0.15;

  /// Слот, благоприятный для вставки задачи.
  bool get isGoodForScheduling => !busy && scoreDelta >= -0.05;
}

/// Движок: разбивает день на слоты шагом [slotStep], прогоняет каждый через
/// плагины и собирает результат в [TimelinePlan].
class PluggableScheduleEngine {
  PluggableScheduleEngine({
    required this.evaluators,
    this.slotStep = const Duration(minutes: 15),
  });

  /// Плагины-правила; порядок = порядок отрисовки слоёв и тегов.
  final List<ContextEvaluator> evaluators;

  final Duration slotStep;

  /// Полный план дня: слоты суток [day], каждый оценён всеми плагинами.
  ///
  /// [activeNodes] - занятые ноды (события и задачи с timeRange); [states] -
  /// видимые состояния; [geoNodes] - гео-ноды для GeoRoute-плагина.
  TimelinePlan evaluateDay({
    required DateTime day,
    required List<SchedulableRef> activeNodes,
    required List<ContextStateNode> states,
    List<GeoNodeRef> geoNodes = const [],
    String? focusUserId,
  }) {
    final dayStart = DateTime(day.year, day.month, day.day);
    final slotCount = Duration.minutesPerDay ~/ slotStep.inMinutes;

    final slots = <TimelineSlot>[];
    for (var i = 0; i < slotCount; i++) {
      final start = dayStart.add(slotStep * i);
      final range = TimeRange(start: start, end: start.add(slotStep));
      final busy = activeNodes.any((n) => n.overlapsWith(range));

      final evaluations = <SlotEvaluation>[];
      for (final evaluator in evaluators) {
        evaluations.add(evaluator.evaluate(
          range,
          activeNodes,
          states,
          focusUserId: focusUserId,
        ));
      }

      slots.add(_merge(range, busy, evaluations));
    }

    return TimelinePlan(slots: slots, geoNodes: geoNodes);
  }

  /// Складывает результаты плагинов по одному слоту.
  TimelineSlot _merge(
    TimeRange range,
    bool busy,
    List<SlotEvaluation> evaluations,
  ) {
    var scoreDelta = 0.0;
    final tags = <String>[];
    final layers = <VisualLayerSpec>[];
    for (final evaluation in evaluations) {
      scoreDelta += evaluation.scoreDelta;
      tags.addAll(evaluation.tags);
      layers.addAll(evaluation.visualLayers);
    }
    return TimelineSlot(
      range: range,
      scoreDelta: scoreDelta,
      tags: tags,
      visualLayers: layers,
      busy: busy,
    );
  }
}

/// Результат работы движка за день: слоты + подсказки для UI.
class TimelinePlan {
  TimelinePlan({required this.slots, this.geoNodes = const []});

  /// Слоты дня равного шага (по умолчанию 96 слотов по 15 минут).
  final List<TimelineSlot> slots;

  final List<GeoNodeRef> geoNodes;

  /// Теги, собранные по слотам дня (без дублей, с числом слотов).
  Map<String, int> get tagCounts {
    final counts = <String, int>{};
    for (final slot in slots) {
      for (final tag in slot.tags) {
        counts[tag] = (counts[tag] ?? 0) + 1;
      }
    }
    return counts;
  }

  /// Слияние соседних слотов с одинаковым вердиктом в непрерывные интервалы.
  ///
  /// UI не должен получать 96 одинаковых 15-минутных подсказок: подряд
  /// идущие занятые слоты схлопываются в один busy-интервал, свободные -
  /// в [SmartGap] с вердиктом («Окно высокой энергии», «Окно фокуса»...).
  List<SmartGap> get smartGaps {
    final gaps = <SmartGap>[];
    SmartGap? current;
    for (final slot in slots) {
      final (kind, title) = _verdictOf(slot);
      final endsAtSlotEnd = current != null &&
          current.kind == kind &&
          current.title == title &&
          current.end == slot.range.start;
      if (endsAtSlotEnd) {
        current = SmartGap(
          start: current.start,
          end: slot.range.end,
          kind: kind,
          title: title,
          scoreDelta: current.scoreDelta + slot.scoreDelta,
        );
      } else {
        if (current != null) gaps.add(current);
        current = SmartGap(
          start: slot.range.start,
          end: slot.range.end,
          kind: kind,
          title: title,
          scoreDelta: slot.scoreDelta,
        );
      }
    }
    if (current != null) gaps.add(current);
    return gaps;
  }

  /// Свободные окна длиной >= [minLength], пригодные для вставки задач.
  List<TimeRange> freeGaps({
    Duration minLength = const Duration(minutes: 30),
  }) {
    final gaps = <TimeRange>[];
    TimeRange? current;
    for (final slot in slots) {
      if (!slot.busy) {
        if (current == null) {
          current = slot.range;
        } else if (current.end == slot.range.start) {
          current = TimeRange(start: current.start, end: slot.range.end);
        }
      } else {
        if (current != null && current.duration >= minLength) {
          gaps.add(current);
        }
        current = null;
      }
    }
    if (current != null && current.duration >= minLength) {
      gaps.add(current);
    }
    return gaps;
  }

  /// Вердикт слота: занят / вердикт плагинов.
  static (SmartGapKind, String) _verdictOf(TimelineSlot slot) {
    if (slot.busy) return (SmartGapKind.busy, '');
    for (final tag in slot.tags) {
      if (tag == 'Сон') {
        return (SmartGapKind.sleep, 'Сон');
      }
      if (tag == 'Окно для перекуса') {
        return (SmartGapKind.meal, tag);
      }
    }
    if (slot.scoreDelta >= 0.05) {
      return (SmartGapKind.highEnergy, 'Окно высокой энергии');
    }
    if (slot.isHeavy) return (SmartGapKind.rest, 'Окно отдыха');
    return (SmartGapKind.focus, 'Окно фокуса');
  }
}

/// Слитый интервал слотов с одинаковым вердиктом (см. [TimelinePlan.smartGaps]).
class SmartGap {
  const SmartGap({
    required this.start,
    required this.end,
    required this.kind,
    required this.title,
    this.scoreDelta = 0,
  });

  final DateTime start;
  final DateTime end;
  final SmartGapKind kind;
  final String title;

  /// Средний scoreDelta интервала (сумма на слот / длина в слотах не хранится,
  /// поэтому число может превышать единичный слот - для UI хватает знака).
  final double scoreDelta;

  Duration get duration => end.difference(start);

  /// Свободно и пригодно для вставки задач: сон (sleep) так же недоступен,
  /// как busy - в окна сна задачи не предлагаются и бейдж «+ Задача» не
  /// рисуется.
  bool get isFree => kind != SmartGapKind.busy && kind != SmartGapKind.sleep;
}

/// Вердикт движка по интервалу дня.
enum SmartGapKind {
  /// Занято событием/задачей.
  busy,

  /// Сон (интервал SleepState): приглушённая штриховка, без подсказок задач.
  sleep,

  /// Свободно, высокая энергия - сложные задачи.
  highEnergy,

  /// Свободно, обычный уровень - рутинные задачи.
  focus,

  /// Свободно, но окно для перекуса.
  meal,

  /// Свободно, но накоплена усталость - отдых.
  rest,
}

// ---------------------------------------------------------------------------
// Приватность слотов (групповой вид) и сквозные окна синхронизации.
// ---------------------------------------------------------------------------

/// Видимость слота участника в групповом виде выбранного домена.
enum SlotVisibility {
  /// Событие текущего домена: показываем всё.
  full,

  /// Событие из другого домена с разрешённой меткой: «Занят • <категория>».
  categoryOnly,

  /// Полная приватность: «Занят • Личное время».
  busyOnly,
}

/// Вычисляет видимость [ref] для зрителя в контексте домена [domainId].
///
/// Полный показ - если событие прилинковано к выбранному домену (по
/// parents-ссылке события или children домена). Иначе: не пустая
/// [Schedulable.categoryLabel] - маскируем с категорией, пустая - busyOnly.
SlotVisibility slotVisibilityFor(
  SchedulableRef ref, {
  required String domainId,
}) {
  final model = ref.model;
  if (model.parents.containsKey(domainId)) return SlotVisibility.full;
  if (model.parents[domainId] != null) return SlotVisibility.full;
  final label = ref.asSchedulable.categoryLabel;
  return label.isEmpty ? SlotVisibility.busyOnly : SlotVisibility.categoryOnly;
}

/// Человекочитаемая маска занятости (бейдж на карточке/капсуле нити).
String busyMaskLabel(SchedulableRef ref) {
  final label = ref.asSchedulable.categoryLabel;
  return label.isEmpty ? 'Занят • Личное время' : 'Занят • $label';
}

/// Разрезает личные свободные интервалы [freeIntervals] по окнам
/// синхронизации [syncWindows]: кусок внутри окна — общий слот
/// (common: true), остаток — личный слот (common: false). Куски короче
/// [minFree] отбрасываются. Чистая функция — тестируется юнит-тестами.
List<(TimeRange, bool)> splitFreeBySyncWindows(
  List<TimeRange> freeIntervals,
  List<TimeRange> syncWindows, {
  Duration minFree = const Duration(minutes: 15),
}) {
  final windows = [...syncWindows]..sort((a, b) => a.start.compareTo(b.start));
  final pieces = <(TimeRange, bool)>[];
  for (final free in freeIntervals) {
    var cursor = free.start;
    for (final w in windows) {
      if (!w.end.isAfter(cursor) || !w.start.isBefore(free.end)) continue;
      final commonStart = w.start.isAfter(cursor) ? w.start : cursor;
      final commonEnd = w.end.isBefore(free.end) ? w.end : free.end;
      if (commonStart.isAfter(cursor)) {
        pieces.add((TimeRange(start: cursor, end: commonStart), false));
      }
      if (commonEnd.isAfter(commonStart)) {
        pieces.add((TimeRange(start: commonStart, end: commonEnd), true));
      }
      cursor = commonEnd;
    }
    if (free.end.isAfter(cursor)) {
      pieces.add((TimeRange(start: cursor, end: free.end), false));
    }
  }
  return [
    for (final p in pieces)
      if (p.$1.duration >= minFree) p,
  ];
}

/// Сквозные общие окна группы: интервалы, где у **всех** участников нет ни
/// занятости, ни сна. [busyByUser] - занятые/сонные интервалы каждого
/// участника; пересечение свободных остатков и даёт sync-окна.
List<TimeRange> groupSyncWindows(
  Map<String, List<TimeRange>> busyByUser, {
  required TimeRange window,
  Duration minDuration = const Duration(minutes: 30),
}) {
  if (busyByUser.isEmpty) return const [];
  var shared = <TimeRange>[window];
  for (final busy in busyByUser.values) {
    final next = <TimeRange>[];
    for (final free in shared) {
      next.addAll(_subtract(free, busy));
    }
    shared = next;
    if (shared.isEmpty) break;
  }
  return [
    for (final r in shared)
      if (r.duration >= minDuration) r,
  ];
}

/// Вычитает [busy] интервалы из [free].
List<TimeRange> _subtract(TimeRange free, List<TimeRange> busy) {
  var pieces = <TimeRange>[free];
  for (final b in busy) {
    final next = <TimeRange>[];
    for (final piece in pieces) {
      if (!piece.overlaps(b)) {
        next.add(piece);
        continue;
      }
      if (b.start.isAfter(piece.start)) {
        next.add(TimeRange(start: piece.start, end: b.start));
      }
      if (piece.end.isAfter(b.end)) {
        next.add(TimeRange(start: b.end, end: piece.end));
      }
    }
    pieces = next;
  }
  return pieces;
}
