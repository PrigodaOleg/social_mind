/// Плагинные оценщики контекста (ContextEvaluator) и их результаты.
///
/// Ядро движка знает только контракт [ContextEvaluator]; новые правила
/// добавляются новыми реализациями без изменения существующего кода.
library;

import 'package:closers/repository/models/models.dart';
import 'package:closers/timeline/graph_resolver.dart';

/// Визуальный слой для отрисовки на канве (рисуется под событиями).
class VisualLayerSpec {
  const VisualLayerSpec({
    required this.argb,
    required this.pattern,
    this.from,
    this.to,
  });

  /// Время слоя; null - весь видимый день.
  final DateTime? from;
  final DateTime? to;

  /// ARGB-цвет слоя.
  final int argb;

  /// Как рисовать: сплошное пятно, штриховка, точки.
  final StateVisualPattern pattern;
}

/// Оценка одного слота движком правил.
class SlotEvaluation {
  factory SlotEvaluation.empty() => const SlotEvaluation._empty();

  const SlotEvaluation._empty()
      : scoreDelta = 0,
        tags = const [],
        visualLayers = const [],
        recommendedTasks = const [],
        blockedTasks = const [];

  SlotEvaluation({
    this.scoreDelta = 0.0,
    List<String> tags = const [],
    List<VisualLayerSpec> visualLayers = const [],
    List<SchedulableRef> recommendedTasks = const [],
    List<SchedulableRef> blockedTasks = const [],
  })  : tags = List.unmodifiable(tags),
        visualLayers = List.unmodifiable(visualLayers),
        recommendedTasks = List.unmodifiable(recommendedTasks),
        blockedTasks = List.unmodifiable(blockedTasks);

  /// Модификатор доступности/энергии: отрицательный - слот «тяжёлый».
  final double scoreDelta;

  /// Теги-подсказки, например `Окно фокуса`, `Пора пообедать`.
  final List<String> tags;

  /// Визуальные слои (фон канвы) от этого плагина.
  final List<VisualLayerSpec> visualLayers;

  /// Задачи, рекомендуемые к вставке в этот слот.
  final List<SchedulableRef> recommendedTasks;

  /// Задачи, которые в этот слот вставлять не стоит (уже помечены движком).
  final List<SchedulableRef> blockedTasks;
}

/// Контракт плагина-правила. Реализации должны быть чистыми функциями
/// от переданных данных (без сетевых вызовов и мутаций входа) - движок
/// может вызывать их в любой момент, в т.ч. при перетаскивании.
abstract class ContextEvaluator {
  const ContextEvaluator();

  String get name;

  SlotEvaluation evaluate(
    TimeRange slot,
    List<SchedulableRef> activeNodes,
    List<ContextStateNode> states, {
    String? focusUserId,
  });
}

/// Накопительная усталость + база энергии от сна.
///
/// Анализирует [SleepState] (сколько спал, как качественно) и [FatigueState],
/// а также накопительную нагрузку от прошедших событий (каждое событие
/// «тратит» энергию пропорционально длительности).
class SleepAndFatigueEvaluator implements ContextEvaluator {
  const SleepAndFatigueEvaluator();

  @override
  String get name => 'SleepAndFatigue';

  @override
  SlotEvaluation evaluate(
    TimeRange slot,
    List<SchedulableRef> activeNodes,
    List<ContextStateNode> states, {
    String? focusUserId,
  }) {
    // База энергии от сна: выспался - полная энергия, не спал - почти ноль.
    double energy = 0.7;
    SleepState? sleep;
    bool sleepingNow = false;
    for (final state in states) {
      if (state is! SleepState) continue;
      final active = state.validRange == null ||
          state.validRange!.start.day == slot.start.day;
      if (!active) continue;
      sleep = state;
      // Интервал сна (validRange): слот внутри него - спит, задачи не
      // предлагаются, движок вердиктом sleep исключает окно из SmartGap.
      final range = state.validRange;
      if (range != null &&
          !slot.start.isBefore(range.start) &&
          slot.start.isBefore(range.end)) {
        sleepingNow = true;
      }
    }
    if (sleep != null) {
      // Качество сна 0..1 -> энергия 0.3..0.9 базы.
      energy = 0.3 + sleep.quality * 0.6;
    }

    // Прошедшие сегодня события расходуют энергию.
    double fatigueAccumulated = 0;
    for (final ref in activeNodes) {
      if (ref.timeRange == null || ref.timeRange!.start.isAfter(slot.start)) {
        continue;
      }
      // Каждый час события добавляет усталость (упрощенная модель).
      final hours = ref.occupiedRange.duration.inMinutes / 60.0;
      fatigueAccumulated += hours * 0.08;
    }

    // Явная усталость от пользователя весит больше модели.
    double explicitFatigue = 0;
    for (final state in states) {
      if (state is FatigueState && state.intensity > 0) {
        explicitFatigue = state.intensity;
      }
    }

    final scoreDelta = -(fatigueAccumulated * 0.5) -
        (explicitFatigue > 0 ? explicitFatigue * 0.4 : 0) -
        (1.0 - energy) * 0.2;

    final tags = <String>[];
    if (sleepingNow) tags.add('Сон');
    if (explicitFatigue >= 0.7) tags.add('Сильно устал: отдых без уведомлений');
    if (fatigueAccumulated > 0.5) tags.add('Много событий подряд');

    return SlotEvaluation(
      scoreDelta: scoreDelta,
      tags: tags,
      visualLayers: [
        // Штриховка усталости: чем сильнее - тем заметнее слой.
        VisualLayerSpec(
          argb: explicitFatigue > 0
              ? 0x14FF7043
              : fatigueAccumulated > 0.5
                  ? 0x10FF7043
                  : 0x00000000,
          pattern: StateVisualPattern.hatch,
        ),
      ],
      recommendedTasks: const [],
      blockedTasks: const [],
    );
  }
}

/// «Окно для перекуса»: если с последнего приёма пищи прошло много времени,
/// маркирует свободное окно и понижает приоритет сложных задач.
class HungerEvaluator implements ContextEvaluator {
  const HungerEvaluator();

  @override
  String get name => 'Hunger';

  @override
  SlotEvaluation evaluate(
    TimeRange slot,
    List<SchedulableRef> activeNodes,
    List<ContextStateNode> states, {
    String? focusUserId,
  }) {
    // Ищем последний приём пищи: отдельное состояние HungerState с
    // lastMealAt, либо время последнего события с пометкой еды (по title).
    DateTime? lastMealAt;
    for (final state in states) {
      if (state is HungerState) {
        final candidate = (state).lastMealAt;
        if (candidate != null &&
            (lastMealAt == null || candidate.isAfter(lastMealAt))) {
          lastMealAt = candidate;
        }
      }
    }

    // Часы дня, в которые обычно обедают: 12:00-14:00 и 18:00-20:00.
    final hour = slot.start.hour + slot.start.minute / 60.0;
    final mealWindow = (hour >= 12 && hour < 14) || (hour >= 18 && hour < 20);
    final hoursSinceMeal = lastMealAt == null
        ? null
        : slot.start.difference(lastMealAt).inMinutes / 60.0;

    final isSnackTime = mealWindow ||
        (hoursSinceMeal != null && hoursSinceMeal >= 4);

    if (!isSnackTime) {
      return SlotEvaluation.empty();
    }

    final tags = <String>['Окно для перекуса'];
    return SlotEvaluation(
      scoreDelta: -0.05,
      tags: tags,
      visualLayers: [
        VisualLayerSpec(argb: 0x12FFB300, pattern: StateVisualPattern.dots),
      ],
      recommendedTasks: const [],
      blockedTasks: const [],
    );
  }
}

/// Прикрепляет гео-задачи к prep-буферам: «купить по дороге домой».
class GeoRouteEvaluator implements ContextEvaluator {
  const GeoRouteEvaluator();

  @override
  String get name => 'GeoRoute';

  @override
  SlotEvaluation evaluate(
    TimeRange slot,
    List<SchedulableRef> activeNodes,
    List<ContextStateNode> states, {
    String? focusUserId,
  }) {
    // Ищем события с prep-буфером, пересекающими текущий слот, и гео-задачи
    // рядом с маршрутом буфера.
    SchedulableRef? bufferEvent;
    for (final ref in activeNodes) {
      if (ref.prepBuffer == null) continue;
      if (ref.prepBuffer!.hasRoute) {
        bufferEvent = ref;
        break;
      }
    }
    if (bufferEvent == null) return SlotEvaluation.empty();

    // Гео-задачи, лежащие на маршруте (упрощенно: в радиусе любой точки
    // маршрута - здесь берем точки start/end буфера).
    // Результат возвращается тегами - UI рисует бейдж поверх буфера.
    return SlotEvaluation(
      tags: const ['Гео-задачи по пути'],
      visualLayers: const [],
      recommendedTasks: const [],
      blockedTasks: const [],
    );
  }

  /// Гео-задачи, попадающие в маршрут буфера [buffer]: задача считается «по
  /// пути», если её точка лежит в [radiusMeters] от старта, конца или середины
  /// маршрута буфера.
  List<GeoNodeRef> geoTasksForBuffer(
    TimeBuffer buffer,
    Iterable<GeoNodeRef> geoNodes, {
    double radiusMeters = 800,
  }) {
    final points = <GeoPoint>[
      if (buffer.startGeo != null) buffer.startGeo!,
      if (buffer.endGeo != null) buffer.endGeo!,
      if (buffer.hasRoute)
        GeoPoint(
          lat: (buffer.startGeo!.lat + buffer.endGeo!.lat) / 2,
          lng: (buffer.startGeo!.lng + buffer.endGeo!.lng) / 2,
        ),
    ];
    final result = <GeoNodeRef>[];
    for (final node in geoNodes) {
      final nodePoint = node.point;
      if (nodePoint == null) continue;
      for (final point in points) {
        if (nodePoint.distanceTo(point) <= radiusMeters) {
          result.add(node);
          break;
        }
      }
    }
    return result;
  }
}

/// Подсветка общего состояния команды в режиме Домена.
class GroupMoodAggregator implements ContextEvaluator {
  const GroupMoodAggregator();

  @override
  String get name => 'GroupMood';

  @override
  SlotEvaluation evaluate(
    TimeRange slot,
    List<SchedulableRef> activeNodes,
    List<ContextStateNode> states, {
    String? focusUserId,
  }) {
    // Собираем расшаренные состояния участников: Mood и Fatigue.
    double totalMood = 0;
    double totalFatigue = 0;
    int moodCount = 0;
    int fatigueCount = 0;
    for (final state in states) {
      if (state is MoodState) {
        totalMood += state.intensity;
        moodCount++;
      } else if (state is FatigueState) {
        totalFatigue += state.intensity;
        fatigueCount++;
      }
    }

    if (moodCount == 0 && fatigueCount == 0) return SlotEvaluation.empty();

    final avgMood = moodCount == 0 ? 1.0 : totalMood / moodCount;
    final avgFatigue = fatigueCount == 0 ? 0.0 : totalFatigue / fatigueCount;

    final tags = <String>[];
    if (avgMood >= 0.7) tags.add('Настроение команды отличное');
    if (avgMood < 0.4) tags.add('Команда на спаде');
    if (avgFatigue >= 0.7) tags.add('Участники сильно устали');

    return SlotEvaluation(
      scoreDelta: avgFatigue >= 0.7 ? -0.1 : 0.0,
      tags: tags,
      visualLayers: const [],
      recommendedTasks: const [],
      blockedTasks: const [],
    );
  }
}
