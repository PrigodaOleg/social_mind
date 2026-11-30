import 'dart:typed_data';

import 'package:closers/local_storage/local_storage.dart';
import 'package:closers/repository/models/models.dart';
import 'package:closers/repository/repository.dart';
import 'package:closers/timeline/context_evaluators.dart';
import 'package:closers/timeline/graph_resolver.dart';
import 'package:closers/timeline/schedule_engine.dart';
import 'package:closers/ui/l10n/app_localizations.dart';
import 'package:closers/ui/timeline/life_timeline_screen.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

/// Фейковый Repository: таймлайн-экран в демо работает на моковом графе,
/// достаточно чтобы me.id существовал и init не требовался.
class FakeRepository extends Repository {
  FakeRepository(User meUser)
      : super(
          localStorage: _EmptyLocalStorage(),
          remoteStorages: const {},
        ) {
    me = meUser;
  }
}

class _EmptyLocalStorage extends LocalStorage {
  @override
  Future<void> init() async {}

  @override
  String? getUserId() => null;

  @override
  Future<void> setUserId(String id) async {}

  @override
  String? getOperational(String key) => null;

  @override
  Future<void> setOperational(String key, String value) async {}

  @override
  Uint8List? getImage(String id) => null;

  @override
  Future<void> storeImage(String id, Uint8List imageBytes) async {}

  @override
  dynamic getOpItem(String id) => null;

  @override
  Future<void> storeOpItem(String id, dynamic item) async {}

  @override
  Model? getItem({required String id}) => null;

  @override
  Future<void> storeItem(dynamic item) => super.storeItem(item);

  @override
  Future<void> deleteItem(String id) => super.deleteItem(id);
}

void main() {
  test('мок-граф строится и содержит семью, группу и состояния', () {
    final models = buildDemoGraph('me');
    final ids = models.map((m) => m.id).toSet();
    expect(ids, containsAll([
      'domain-family',
      'domain-music',
      'event-gym',
      'event-rehearsal',
      'task-bread',
      'state-sleep-me',
      'state-mood-me',
    ]));
    final me = models.firstWhere((m) => m.id == 'me') as User;
    // Все дочерние ноды присутствуют в графе.
    for (final childId in me.children.keys) {
      expect(ids, contains(childId));
    }
  });

  test('snap 15 минут: 7 -> 0, 22 -> 15, 38 -> 45', () {
    int snap(int raw) => (raw / 15).round() * 15;
    expect(snap(7), 0);
    expect(snap(22), 15);
    expect(snap(38), 45);
  });

  group('smartGaps: слияние соседних слотов', () {
    TimelinePlan planFor(List<SchedulableRef> events) {
      final engine = PluggableScheduleEngine(evaluators: const []);
      return engine.evaluateDay(day: DateTime(2026, 11, 29), activeNodes: events, states: const []);
    }

    test('одно событие - ровно 3 интервала (до, событие, после), не 96', () {
      final start = DateTime(2026, 11, 29, 10);
      final event = DomainEvent(
        id: 'e1',
        title: 'Встреча',
        originatorId: 'me',
        timeRange: TimeRange(start: start, end: start.add(const Duration(hours: 2))),
      );
      final plan = planFor([SchedulableRef.of(event, ownerUserId: 'me')]);
      final gaps = plan.smartGaps;
      // 0:00-10:00 free, 10:00-12:00 busy, 12:00-24:00 free.
      expect(gaps.length, 3);
      expect(gaps.every((g) => g.duration.inMinutes % 15 == 0), isTrue);
      expect(gaps[1].kind, SmartGapKind.busy);
      expect(gaps[0].end, start);
      expect(gaps[2].start, start.add(const Duration(hours: 2)));
    });

    test('busy-интервал не дробится на 8 пятнадцатиминуток', () {
      final start = DateTime(2026, 11, 29, 19);
      final event = DomainEvent(
        id: 'e2',
        title: 'Репетиция',
        originatorId: 'me',
        timeRange: TimeRange(start: start, end: start.add(const Duration(minutes: 120))),
      );
      final plan = planFor([SchedulableRef.of(event, ownerUserId: 'me')]);
      final busy = plan.smartGaps.where((g) => g.kind == SmartGapKind.busy).toList();
      expect(busy.length, 1);
      expect(busy.single.duration, const Duration(hours: 2));
    });
  });

  group('stateLabel: человекочитаемые подписи вместо runtimeType', () {
    test('усталость 75% -> «Устал (75%)»', () {
      expect(
        stateLabel(FatigueState(id: 'f', ownerId: 'me', intensity: 0.75)),
        'Устал (75%)',
      );
    });

    test('хорошее настроение -> «Отличное настроение»', () {
      expect(
        stateLabel(MoodState(id: 'm', ownerId: 'me', intensity: 0.9)),
        'Отличное настроение',
      );
    });

    test('сон указывает часы и качество', () {
      final label = stateLabel(SleepState(
        id: 's',
        ownerId: 'me',
        minutesAsleep: 480,
        quality: 0.85,
      ));
      expect(label, contains('8ч'));
      expect(label, contains('отличный'));
    });
  });

  group('isPredicted: сериализация прогнозных состояний', () {
    test('roundtrip: isPredicted=true сохраняется в JSON и читается', () {
      final state = FatigueState(
        id: 'f1',
        ownerId: 'me',
        intensity: 0.8,
        isPredicted: true,
        validRange: TimeRange(
          start: DateTime(2026, 11, 30, 18),
          end: DateTime(2026, 11, 30, 22),
        ),
      );
      expect(state.isPredicted, isTrue);

      final json = state.toJson();
      expect(json['isPredicted'], isTrue);

      final restored = FatigueState.fromJson(
        Map<String, dynamic>.from(json),
      );
      expect(restored.isPredicted, isTrue);
      expect(restored.intensity, 0.8);
    });

    test('по умолчанию isPredicted=false и в JSON не пишется как true', () {
      final state = FatigueState(id: 'f2', ownerId: 'me', intensity: 0.3);
      expect(state.isPredicted, isFalse);
      final json = state.toJson();
      expect(json['isPredicted'], isFalse);

      final restored = FatigueState.fromJson(
        Map<String, dynamic>.from(json),
      );
      expect(restored.isPredicted, isFalse);
    });

    test('старый JSON без поля isPredicted читается как false', () {
      final restored = FatigueState.fromJson({
        'id': 'f3',
        'type': 'fatigue',
        'ownerId': 'me',
        'intensity': 0.5,
      });
      expect(restored.isPredicted, isFalse);
    });
  });

  test('GeoRouteEvaluator: 3 покупки у студии подхватываются буфером репетиции', () {
    final models = buildDemoGraph('me');
    final byId = {for (final m in models) m.id: m};
    final rehearsal = byId['event-rehearsal'] as DomainEvent;
    final evaluator = const GeoRouteEvaluator();
    final geoNodes = [
      GeoNodeRef(byId['task-bread'] as Task, ownerUserId: 'me'),
      GeoNodeRef(byId['task-milk'] as Task, ownerUserId: 'me'),
      GeoNodeRef(byId['task-cheese'] as Task, ownerUserId: 'me'),
      GeoNodeRef(byId['task-grandma'] as Task, ownerUserId: 'me'),
    ];
    final found = evaluator.geoTasksForBuffer(rehearsal.prepBuffer!, geoNodes);
    // Хлеб/молоко/сыр лежат у студии, «Позвонить бабушке» - без гео.
    expect(found.map((n) => n.model.id), containsAll(['task-bread', 'task-milk', 'task-cheese']));
    expect(found.map((n) => n.model.id), isNot(contains('task-grandma')));
  });

  group('экран таймлайна: переключение «Сжатый» не ломает слой канвы', () {
    // Регрессия: Positioned внутри GestureDetector в _SleepZoneBlock падал
    // с «ParentData is not a subtype of StackParentData» при монтировании,
    // ломая слой канвы в release-сборке (серый оверлей). Positioned обязан
    // оборачивать GestureDetector, а не наоборот.
    Future<void> pumpView(WidgetTester tester) async {
      tester.view.physicalSize = const Size(1080, 2340);
      tester.view.devicePixelRatio = 3.0;
      addTearDown(tester.view.reset);
      final repo = FakeRepository(User(id: 'me', name: 'Дима'));
      await tester.pumpWidget(
        MaterialApp(
          localizationsDelegates: AppLocalizations.localizationsDelegates,
          supportedLocales: AppLocalizations.supportedLocales,
          home: Scaffold(
            body: SafeArea(child: LifeTimelineView(repository: repo)),
          ),
        ),
      );
      await tester.pump(const Duration(seconds: 1));
      await tester.pump(const Duration(seconds: 1));
    }

    testWidgets('переход Шкала -> Сжатый -> Шкала без исключений', (tester) async {
      // Ловим ошибки фреймворка: регрессия ParentData должна провалить тест.
      // Прочие ошибки (косметические overflow узких экранов) фиксируем,
      // но не утверждаем - здесь проверяем только слой канвы.
      final errors = <FlutterErrorDetails>[];
      final previousHandler = FlutterError.onError;
      FlutterError.onError = (details) => errors.add(details);
      try {
        await pumpView(tester);

        final compressed = find.text('Сжатый').first;
        expect(compressed, findsOneWidget);
        await tester.tap(compressed);
        await tester.pump(const Duration(seconds: 1));
        await tester.pump(const Duration(seconds: 1));

        // Блок сна в сжатом режиме отрисован и тапабелен: тап разворачивает
        // сжатый блок (контент дня уезжает вниз).
        final sleepBlock = find.textContaining('Сон ·');
        expect(sleepBlock, findsWidgets);
        final gymBefore = tester.getTopRight(find.text('Спортзал')).dy;
        await tester.tap(sleepBlock.first);
        await tester.pump(const Duration(seconds: 1));
        await tester.pump(const Duration(seconds: 1));
        final gymAfter = tester.getTopRight(find.text('Спортзал')).dy;
        expect(gymAfter, greaterThan(gymBefore),
            reason: 'тап по сжатому блоку сна должен разворачивать его');

        // Обратно в «Шкалу» - тоже без исключений.
        final scaled = find.text('Шкала').first;
        expect(scaled, findsOneWidget);
        await tester.tap(scaled);
        await tester.pump(const Duration(seconds: 1));
        await tester.pump(const Duration(seconds: 1));
      } finally {
        FlutterError.onError = previousHandler;
      }

      final parentDataErrors = errors
          .where((e) => '${e.exception}'.contains('StackParentData'))
          .toList();
      expect(parentDataErrors, isEmpty,
          reason: 'Positioned внутри GestureDetector ломает слой канвы');
    });
  });
}
