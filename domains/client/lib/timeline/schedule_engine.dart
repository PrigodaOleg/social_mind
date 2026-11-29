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
}
