import 'package:closers/repository/models/models.dart';
import 'package:closers/timeline/context_evaluators.dart';
import 'package:closers/timeline/graph_resolver.dart';
import 'package:closers/timeline/schedule_engine.dart';
import 'package:flutter_test/flutter_test.dart';

DateTime _at(int hour, [int minute = 0]) =>
    DateTime(2026, 11, 29, hour, minute);

TimeRange _slot(int hour, [int minute = 0]) => TimeRange(
      start: _at(hour, minute),
      end: _at(hour, minute).add(const Duration(minutes: 15)),
    );

SchedulableRef _event(
  int startHour,
  double hours, {
  String ownerUserId = 'me',
  TimeBuffer? prepBuffer,
}) {
  final start = _at(startHour);
  final end = start.add(Duration(milliseconds: (hours * 3600000).round()));
  final event = DomainEvent(
    id: 'event-$startHour',
    title: 'Встреча $startHour',
    originatorId: ownerUserId,
    timeRange: TimeRange(start: start, end: end),
    prepBuffer: prepBuffer,
  );
  return SchedulableRef.of(event, ownerUserId: ownerUserId);
}

void main() {
  group('SleepAndFatigueEvaluator', () {
    const evaluator = SleepAndFatigueEvaluator();

    test('хороший сон без нагрузки - слот не тяжёлый', () {
      final evaluation = evaluator.evaluate(
        _slot(10),
        const [],
        [
          SleepState(id: 's1', ownerId: 'me', quality: 0.9),
        ],
      );
      expect(evaluation.scoreDelta, lessThanOrEqualTo(0));
      expect(evaluation.tags, isEmpty);
    });

    test('сильная усталость даёт тег и тяжёлый слот', () {
      final evaluation = evaluator.evaluate(
        _slot(15),
        const [],
        [FatigueState(id: 'f1', ownerId: 'me', intensity: 0.9)],
      );
      expect(evaluation.scoreDelta, lessThan(-0.15));
      expect(evaluation.tags, isNotEmpty);
      expect(evaluation.visualLayers, isNotEmpty);
    });

    test('прошедшие события накапливают усталость', () {
      final morning = evaluator.evaluate(_slot(9), const [], const []);
      final evening = evaluator.evaluate(
        _slot(18),
        [_event(10, 2), _event(13, 2)],
        const [],
      );
      expect(evening.scoreDelta, lessThan(morning.scoreDelta));
    });
  });

  group('HungerEvaluator', () {
    const evaluator = HungerEvaluator();

    test('обеденное окно помечается тегом', () {
      final evaluation = evaluator.evaluate(_slot(12, 30), const [], const []);
      expect(evaluation.tags, contains('Окно для перекуса'));
    });

    test('обычное время слот чистый', () {
      final evaluation = evaluator.evaluate(_slot(9), const [], const []);
      expect(evaluation.tags, isEmpty);
      expect(evaluation.scoreDelta, 0);
    });

    test('4 часа без еды - окно перекуса', () {
      final evaluation = evaluator.evaluate(
        _slot(15),
        const [],
        [HungerState(id: 'h1', ownerId: 'me', lastMealAt: _at(10, 30))],
      );
      expect(evaluation.tags, contains('Окно для перекуса'));
    });
  });

  group('GeoRouteEvaluator', () {
    const evaluator = GeoRouteEvaluator();

    test('нет буферов с маршрутом - пустая оценка', () {
      final evaluation = evaluator.evaluate(_slot(10), const [], const []);
      expect(evaluation.tags, isEmpty);
    });

    test('гео-задачи подбираются по близости к точкам маршрута', () {
      const home = GeoPoint(lat: 55.75, lng: 37.62);
      const far = GeoPoint(lat: 59.95, lng: 30.31);
      final buffer = TimeBuffer(
        duration: const Duration(minutes: 30),
        startGeo: home,
        endGeo: home,
      );
      final nearTask = Task(id: 't1', title: 'Хлеб', originatorId: 'me')
        ..geoPoint = home;
      final farTask = Task(id: 't2', title: 'Далеко', originatorId: 'me')
        ..geoPoint = far;
      final nearNode = GeoNodeRef(nearTask, ownerUserId: 'me');
      final farNode = GeoNodeRef(farTask, ownerUserId: 'me');

      final found = evaluator.geoTasksForBuffer(buffer, [nearNode, farNode]);
      expect(found, contains(nearNode));
      expect(found, isNot(contains(farNode)));
    });
  });

  group('GroupMoodAggregator', () {
    const evaluator = GroupMoodAggregator();

    test('хорошее настроение участников даёт тег', () {
      final evaluation = evaluator.evaluate(
        _slot(11),
        const [],
        [
          MoodState(id: 'm1', ownerId: 'u1', intensity: 0.9),
          MoodState(id: 'm2', ownerId: 'u2', intensity: 0.8),
        ],
      );
      expect(evaluation.tags, contains('Настроение команды отличное'));
    });

    test('высокая усталость команды снижает оценку', () {
      final evaluation = evaluator.evaluate(
        _slot(11),
        const [],
        [
          FatigueState(id: 'f1', ownerId: 'u1', intensity: 0.9),
          FatigueState(id: 'f2', ownerId: 'u2', intensity: 0.8),
        ],
      );
      expect(evaluation.scoreDelta, lessThan(0));
      expect(evaluation.tags, contains('Участники сильно устали'));
    });
  });

  group('PluggableScheduleEngine', () {
    test('96 слотов по 15 минут, занятость и свободные окна', () {
      final engine = PluggableScheduleEngine(evaluators: const []);
      final plan = engine.evaluateDay(
        day: _at(0),
        activeNodes: [_event(10, 1.5)],
        states: const [],
      );
      expect(plan.slots.length, 96);
      final busy = plan.slots.where((s) => s.busy).toList();
      expect(busy, isNotEmpty);
      final busyStart = busy.first.range.start;
      expect(busyStart.hour, 10);

      final gaps = plan.freeGaps(minLength: const Duration(minutes: 60));
      expect(gaps, isNotEmpty);
      // Слот события (10:00-10:15) не попадает ни в одно свободное окно.
      final eventSlot = _slot(10);
      for (final gap in gaps) {
        expect(gap.overlaps(eventSlot), isFalse);
      }
    });

    test('плагины суммируются в слотах', () {
      final engine = PluggableScheduleEngine(
        evaluators: [
          const SleepAndFatigueEvaluator(),
          const HungerEvaluator(),
        ],
      );
      final plan = engine.evaluateDay(
        day: _at(0),
        activeNodes: const [],
        states: [FatigueState(id: 'f1', ownerId: 'me', intensity: 0.9)],
      );
      // Обеденный слот получает теги обоих плагинов, если оба сработали.
      final lunch = plan.slots.firstWhere(
        (s) => s.range.start.hour == 12 && s.range.start.minute == 30,
      );
      expect(lunch.tags, contains('Окно для перекуса'));
      expect(lunch.isHeavy, isTrue);
    });

    test('tagCounts собирает теги по дню', () {
      final engine = PluggableScheduleEngine(evaluators: const [HungerEvaluator()]);
      final plan = engine.evaluateDay(
        day: _at(0),
        activeNodes: const [],
        states: const [],
      );
      expect(plan.tagCounts['Окно для перекуса'], greaterThan(0));
    });
  });

  group('GraphResolver', () {
    test('собирает schedulable-ноды и состояния из children пользователя', () {
      final event = DomainEvent(
        id: 'e1',
        title: 'Спортзал',
        originatorId: 'me',
        timeRange: TimeRange(start: _at(8), end: _at(9, 30)),
      );
      final state = FatigueState(id: 's1', ownerId: 'me', intensity: 0.5);
      final me = User(
        id: 'me',
        name: 'Я',
      )
        ..children[event.id] = event.id
        ..children[state.id] = state.id;

      final models = <String, Model>{'me': me, 'e1': event, 's1': state};
      final resolver = GraphResolver(<T extends Model>(String id) =>
          models[id] as T?);

      final context = resolver.resolve(
        mode: TimelineMode.personalFocus,
        focusUserId: 'me',
        window: TimeRange(start: _at(0), end: _at(23, 59)),
      );
      expect(context.schedulables, hasLength(1));
      expect(context.schedulables.first.timeRange!.start.hour, 8);
      expect(context.states, contains(state));
    });
  });
}
