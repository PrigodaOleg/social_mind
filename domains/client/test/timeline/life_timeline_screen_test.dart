import 'dart:typed_data';

import 'package:closers/local_storage/local_storage.dart';
import 'package:closers/repository/models/models.dart';
import 'package:closers/repository/repository.dart';
import 'package:closers/timeline/coordinate_mapper.dart'
    show TimelineScaleMode;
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
    //
    // Доступ к приватному State — через dynamic: вызываем только
    // @visibleForTesting-хелпер debugApplyPinchScale.
    dynamic stateOf(WidgetTester tester) =>
        tester.state(find.byType(LifeTimelineView));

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

    testWidgets('переход Сжатый -> Шкала -> Сжатый без исключений', (tester) async {
      // Ловим ошибки фреймворка: регрессия ParentData должна провалить тест.
      // Прочие ошибки (косметические overflow узких экранов) фиксируем,
      // но не утверждаем - здесь проверяем только слой канвы.
      //
      // Переключение режимов через пинч-хелпер состояния экрана
      // (debugApplyPinchScale, @visibleForTesting): двухпальцевый pinch во
      // flutter_test капризен, а логика переключения (пороги scale, переходы
      // режимов) живёт именно в хелпере — жесты только подают ему span.
      final errors = <FlutterErrorDetails>[];
      final previousHandler = FlutterError.onError;
      FlutterError.onError = (details) => errors.add(details);
      try {
        await pumpView(tester);

        // Дефолт режима — «Сжатый»: блок сна компактный («Сон · 7 ч…»),
        // а не линейный («😴 Сон (00:00…»).
        expect(find.textContaining('Сон ·'), findsWidgets,
            reason: 'дефолтный режим - сжатый');

        // Pinch-out: scale > 1.2 → «Шкала». Ассерты через блок сна: в
        // «Шкале» зона сна линейная («😴 Сон (…»), «Сон ·» исчезает.
        stateOf(tester).debugApplyPinchScale(1.3);
        await tester.pump(const Duration(seconds: 1));
        await tester.pump(const Duration(seconds: 1));

        expect(find.textContaining('😴 Сон ('), findsWidgets,
            reason: 'после pinch-out режим - линейная «Шкала»');
        expect(find.textContaining('Сон ·'), findsNothing,
            reason: 'сжатая метка сна не рисуется в «Шкале»');

        // Pinch-in: scale < 0.8 → снова «Сжатый», без исключений.
        stateOf(tester).debugApplyPinchScale(0.7);
        await tester.pump(const Duration(seconds: 1));
        await tester.pump(const Duration(seconds: 1));

        expect(find.textContaining('Сон ·'), findsWidgets,
            reason: 'после pinch-in режим - «Сжатый»');
      } finally {
        FlutterError.onError = previousHandler;
      }

      final parentDataErrors = errors
          .where((e) => '${e.exception}'.contains('StackParentData'))
          .toList();
      expect(parentDataErrors, isEmpty,
          reason: 'Positioned внутри GestureDetector ломает слой канвы');
    });

    testWidgets('pinch не оставляет PageView застрявшим в overscroll',
        (tester) async {
      // Регрессия: первый палец успевает начать горизонтальный драг PageView,
      // второй палец переключает физику на NeverScrollable — активность
      // обрывалась и позиция застревала за границей диапазона (контент
      // уезжал вправо на пол-страницы). После отпускания обоих пальцев
      // позиция обязана вернуться в диапазон (сеттл-хук пинча).
      // Косметические overflow узкого вьюпорта теста не утверждаем
      // (см. комментарий соседнего теста).
      final errors = <FlutterErrorDetails>[];
      final previousHandler = FlutterError.onError;
      FlutterError.onError = (details) => errors.add(details);
      late ScrollPosition pagePosition;
      try {
        await pumpView(tester);

        final pageView =
            tester.widget<PageView>(find.byType(PageView).first);
        pagePosition = pageView.controller!.position;

        // Свайп на страницу 1 (домены).
        await tester.dragFrom(const Offset(300, 300), const Offset(-400, 0));
        await tester.pumpAndSettle(const Duration(milliseconds: 300));
        expect(pagePosition.pixels, pagePosition.viewportDimension);

        // Пинч: первый палец тащит PageView ОБРАТНО к странице 0 и обрывается
        // посреди страницы (позиция в пределах диапазона, но не кратна
        // вьюпорту) — именно так застревало на устройстве.
        final g1 = await tester.startGesture(const Offset(150, 300));
        for (var i = 0; i < 6; i++) {
          await g1.moveBy(const Offset(25, 0));
          await tester.pump();
        }

        // Второй палец: физика переключается на NeverScrollable в полёте.
        final g2 = await tester.startGesture(const Offset(230, 500));
        await tester.pump();
        // Палец B двигается — как на устройстве: сдвиг span запускает
        // _applyPinchScale -> setState -> rebuild c NeverScrollable
        // посреди активного драга первого пальца.
        await g2.moveBy(const Offset(-10, 30));
        await tester.pump();
        await g2.moveBy(const Offset(-10, 30));
        await tester.pump();

        await g1.up();
        await tester.pump();
        await g2.up();
        await tester.pump();

        // Сеттл-хук примагничивает PageView к ближайшей странице —
        // в том числе когда позиция застряла ПОСРЕДИ страницы (в пределах
        // диапазона, но не кратна ширине вьюпорта: канва уехала вправо).
        await tester.pumpAndSettle(const Duration(milliseconds: 100));
      } finally {
        FlutterError.onError = previousHandler;
      }
      // Позиция могла замениться на пересборках (смена режима) — берём
      // свежую у живого PageView, а не захваченную в начале.
      final viewport = pagePosition.viewportDimension;
      final settled =
          tester.widget<PageView>(find.byType(PageView).first)
              .controller!
              .position
              .pixels;
      expect(settled, anyOf(closeTo(0, 1), closeTo(viewport, 1)),
          reason:
              'PageView должен примагничиваться к странице после pinch, '
              'не застревать посреди страницы (было $settled из $viewport)');
    });

    testWidgets('канва держит полную ширину на дне ≠ сегодня',
        (tester) async {
      // Регрессия «канва уезжает на пол-экрана»: линия Now на дне ≠ сегодня
      // возвращала bare SizedBox.shrink() — non-positioned ребёнок канвы
      // Stack. RenderStack при наличии non-positioned детей меняет размер
      // с constraints.biggest на max(ширины non-positioned детей) —
      // нулевая ширина — и Column центрировал канву: весь контент
      // (Positioned, Clip.none) рисовался от центра вправо. На устройстве
      // воспроизводилось одним тапом по дню в скраббере (и «пинчем» —
      // вторым таким же возвратом в _SmartGapBlock).
      //
      // Косметические overflow при пересборке дня не утверждаем — только
      // ширина канвы и отсутствие ParentData-ошибок (как в соседних тестах).
      final errors = <FlutterErrorDetails>[];
      final previousHandler = FlutterError.onError;
      FlutterError.onError = (details) => errors.add(details);
      try {
        await pumpView(tester);

        // Смотрим день из будущего: линия Now обязана не рисоваться.
        stateOf(tester)
            .debugSetViewedDay(DateTime.now().add(const Duration(days: 3)));
        await tester.pump(const Duration(seconds: 1));
        await tester.pump(const Duration(seconds: 1));

        // Вертикальный скролл канвы обязан занимать всю ширину вьюпорта.
        // При регрессии его ширина схлопывалась в 0 (объект центрировался,
        // контент уезжал вправо на пол-экрана).
        final viewport =
            tester.getSize(find.byType(PageView).first).width;
        Finder canvasScrollFinder() => find.ancestor(
              of: find.textContaining('Сон'),
              matching: find.byType(SingleChildScrollView),
            ).first;
        final canvasWidth = tester.getSize(canvasScrollFinder()).width;
        expect(canvasWidth, closeTo(viewport, 1),
            reason:
                'канва обязана занимать всю ширину страницы '
                '(было $canvasWidth из $viewport — схлопнулась в 0');

        // И после смены режима: пустые блоки (_SmartGapBlock с высотой
        // < 40 px) тоже обязаны оставаться Positioned-детьми Stack'а.
        stateOf(tester).debugApplyPinchScale(1.3);
        await tester.pump(const Duration(seconds: 1));
        await tester.pump(const Duration(seconds: 1));
        final canvasWidthScaled = tester.getSize(canvasScrollFinder()).width;
        expect(canvasWidthScaled, closeTo(viewport, 1),
            reason: 'канва в «Шкале» обязана держать ширину страницы');
      } finally {
        FlutterError.onError = previousHandler;
      }
      final parentDataErrors = errors
          .where((e) => '${e.exception}'.contains('StackParentData'))
          .toList();
      expect(parentDataErrors, isEmpty,
          reason: 'пустые блоки канвы не должны ломать слой Stack');
    });
  });

  group('пинч и упор: якорные переходы «Сжатый <-> Шкала»', () {
    dynamic stateOf(WidgetTester tester) =>
        tester.state(find.byType(LifeTimelineView));

    // Косметические overflow узкого тестового вьюпорта собираем, но не
    // утверждаем (конвенция соседней группы); слой канвы страхуем
    // проверкой на StackParentData (kill-ошибка слоя).
    final errors = <FlutterErrorDetails>[];

    Future<void> pumpView(WidgetTester tester) async {
      tester.view.physicalSize = const Size(1080, 2340);
      tester.view.devicePixelRatio = 3.0;
      addTearDown(tester.view.reset);
      final previousHandler = FlutterError.onError;
      FlutterError.onError = (details) => errors.add(details);
      addTearDown(() => FlutterError.onError = previousHandler);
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

    void expectNoLayerErrors() {
      final parentDataErrors = errors
          .where((e) => '${e.exception}'.contains('StackParentData'))
          .toList();
      expect(parentDataErrors, isEmpty,
          reason: 'переходы режима не должны ломать слой канвы');
    }

    testWidgets(
        'пинч в «Сжатом» не масштабирует сжатый день (только переключает режим)',
        (tester) async {
      await pumpView(tester);
      final s = stateOf(tester);
      expect(s.debugScaleMode, TimelineScaleMode.compressed);

      // Мелкий пинч (не дотянул до порога 1.2): зум не меняется, режим тоже.
      s.debugApplyPinchScale(1.1);
      await tester.pump(const Duration(seconds: 1));
      expect(s.debugPxPerHour, 76.0, reason: 'Сжатый — фиксированный масштаб');
      expect(s.debugScaleMode, TimelineScaleMode.compressed);

      // Сильный пинч: режим сменился, зум = дефолтный.
      s.debugApplyPinchScale(1.3);
      await tester.pump(const Duration(seconds: 1));
      expect(s.debugScaleMode, TimelineScaleMode.scaled);
      expect(s.debugPxPerHour, 76.0);
      expectNoLayerErrors();
    });

    testWidgets(
        'возврат в «Сжатый» сбрасывает зум к дефолту (сжатый день не остаётся растянутым)',
        (tester) async {
      await pumpView(tester);
      final s = stateOf(tester);

      // В «Шкалу» и зум до ~110 px/ч.
      s.debugApplyPinchScale(1.3);
      await tester.pump(const Duration(seconds: 1));
      s.debugApplyPinchScale(1.45);
      await tester.pump(const Duration(seconds: 1));
      expect(s.debugPxPerHour, closeTo(110.5, 0.5),
          reason: 'зум Шкалы: 76 * 1.45 (от точки перехода)');
      expect(s.debugScaleMode, TimelineScaleMode.scaled);

      // Обратный pinch-in: режим «Сжатый», зум сброшен к дефолту — сжатый
      // день обязан быть фиксированного масштаба, не растянутым.
      s.debugApplyPinchScale(0.7);
      await tester.pump(const Duration(seconds: 1));
      expect(s.debugScaleMode, TimelineScaleMode.compressed);
      expect(s.debugPxPerHour, 76.0,
          reason: 'возврат в Сжатый сбрасывает зум к дефолту');
      expectNoLayerErrors();
    });

    testWidgets('упор-переход в «Шкалу» без пинча: дефолтный зум',
        (tester) async {
      await pumpView(tester);
      final s = stateOf(tester);
      expect(s.debugScaleMode, TimelineScaleMode.compressed);

      s.debugSwitchScaleModeByPull(-1);
      await tester.pump(const Duration(seconds: 1));
      await tester.pump(const Duration(seconds: 1));

      expect(s.debugScaleMode, TimelineScaleMode.scaled);
      expect(s.debugPxPerHour, 76.0,
          reason: 'Шкала стартует от дефолтного зума');
      expectNoLayerErrors();
    });

    testWidgets('упор-переход в «Сжатый» без пинча: зум сбрасывается',
        (tester) async {
      await pumpView(tester);
      final s = stateOf(tester);

      s.debugSwitchScaleModeByPull(-1);
      await tester.pump(const Duration(seconds: 1));
      await tester.pump(const Duration(seconds: 1));
      s.debugApplyPinchScale(1.45);
      await tester.pump(const Duration(seconds: 1));
      expect(s.debugScaleMode, TimelineScaleMode.scaled);

      s.debugSwitchScaleModeByPull(1);
      await tester.pump(const Duration(seconds: 1));
      await tester.pump(const Duration(seconds: 1));
      expect(s.debugScaleMode, TimelineScaleMode.compressed);
      expect(s.debugPxPerHour, 76.0,
          reason: 'упор в Сжатый сбрасывает зум к дефолту');
      expectNoLayerErrors();
    });

    testWidgets('упор накапливается серией мелких дельт (живая тяга)',
        (tester) async {
      // Регрессия: OverscrollNotification приносит ДЕЛЬТУ за кадр — медленная
      // тяга мелкими шажками никогда не набирала порог 140px одной дельтой,
      // и режим по упору не переключался вовсе (плюс _pinching вставал на
      // ПЕРВОМ пальце и убивал _handleDayPull на любое касание).
      await pumpView(tester);
      final s = stateOf(tester);
      expect(s.debugScaleMode, TimelineScaleMode.compressed);

      // Живая тяга вверх: 20 кадров по 12px = 240px накопленного упора,
      // каждая дельта меньше порога 140.
      s.debugPullOverscroll(List.filled(20, -12.0));
      await tester.pump(const Duration(seconds: 1));
      await tester.pump(const Duration(seconds: 1));
      expect(s.debugScaleMode, TimelineScaleMode.scaled,
          reason: 'упор 240px серией по 12px обязан переключить режим');

      s.debugPullEnd();
    });

    testWidgets('смена дня по упору съедает жест: режим не переключается',
        (tester) async {
      // Тяга вниз на сегодняшнем дне (есть завтра — середина недели): день
      // переключается на 60px, режим требует новую тягу.
      await pumpView(tester);
      final s = stateOf(tester);

      s.debugPullOverscroll(List.filled(12, 8.0)); // 96px > 60
      await tester.pump(const Duration(seconds: 1));
      expect(s.debugScaleMode, TimelineScaleMode.compressed,
          reason: 'смена дня съела жест — режим не трогается');
      // Продолжаем тянуть в том же жесте: день уже сменился, но новый порог
      // стартует с нуля (_pullAccum обнулён) — 140 не наберётся остатком.
      s.debugPullOverscroll(List.filled(6, 8.0)); // +48 < 140
      await tester.pump(const Duration(seconds: 1));
      expect(s.debugScaleMode, TimelineScaleMode.compressed);

      s.debugPullEnd();
    });

    testWidgets('направление упора: вниз = следующий день, вверх = '
        'предыдущий (семантика календаря)', (tester) async {
      // Бизнес-логика пользователя: упор ВНИЗ листает календарь на
      // следующий день, упор ВВЕРХ — на предыдущий (конец дня тянешь
      // вниз → завтра; начало дня тянешь вверх → вчера).
      await pumpView(tester);
      final s = stateOf(tester);
      final today = s.debugViewedDay;

      // Упор вниз: следующий день.
      s.debugPullOverscroll(List.filled(12, 8.0)); // 96px > 60
      await tester.pump(const Duration(seconds: 1));
      expect(
        s.debugViewedDay,
        DateTime(today.year, today.month, today.day + 1),
        reason: 'упор вниз = следующий день',
      );
      s.debugPullEnd();

      // Упор вверх: предыдущий день.
      s.debugSetViewedDay(today);
      await tester.pump(const Duration(seconds: 1));
      s.debugPullOverscroll(List.filled(12, -8.0)); // -96px
      await tester.pump(const Duration(seconds: 1));
      expect(
        s.debugViewedDay,
        DateTime(today.year, today.month, today.day - 1),
        reason: 'упор вверх = предыдущий день',
      );
      s.debugPullEnd();
    });

    testWidgets('живой драг за границу: Bouncing не шлёт Overscroll — упор '
        'копится в ScrollUpdate', (tester) async {
      // КОРЕНЬ «упор не работает»: при BouncingScrollPhysics при драге
      // OverscrollNotification НЕ приходит вовсе (позиция свободно выходит
      // за границу, applyBoundaryConditions == 0) — слушатель был мёртв на
      // весь упор-флоу на устройстве. Упор обязан копиться в
      // ScrollUpdateNotification, пока pixels вне диапазона.
      await pumpView(tester);
      final s = stateOf(tester);
      expect(s.debugScaleMode, TimelineScaleMode.compressed);

      // Пользователь дотянул скролл до нижней границы.
      s.debugScrollToBoundary(bottom: true);
      await tester.pump(const Duration(milliseconds: 100));

      // Живой драг вверх 400px (40 кадров по 10px — как медленная тяга).
      final gesture = await tester.startGesture(const Offset(180, 250));
      for (var i = 0; i < 40; i++) {
        await gesture.moveBy(const Offset(0, -10));
        await tester.pump(const Duration(milliseconds: 16));
      }
      await gesture.up();
      await tester.pump(const Duration(milliseconds: 800));

      expect(find.textContaining('Сегодня'), findsNothing,
          reason: 'первые 60px упора вверх = предыдущий день');
      expect(s.debugScaleMode, TimelineScaleMode.scaled,
          reason: 'далее 140px упора в том же жесте = «Шкала»');
      expectNoLayerErrors();
    });

    testWidgets('откат пружины после отпускания не переключает режим '
        'обратно (dragDetails gate)', (tester) async {
      // КОРЕНЬ №2 «режим не переключается на устройстве»: после
      // отпускания пальца пружина Bouncing-физики возвращает позицию в
      // диапазон — её обратные дельты копились тем же механизмом и
      // успевали набрать порог, переключая режим ОБРАТНО (на устройстве
      // это выглядело как «упор не работает вовсе»). Обновления без
      // dragDetails (баллистика/пружина) упором не считаются.
      await pumpView(tester);
      final s = stateOf(tester);
      expect(s.debugScaleMode, TimelineScaleMode.compressed);

      s.debugScrollToBoundary(bottom: true);
      await tester.pump(const Duration(milliseconds: 100));

      // Тяга вверх с порогом режима, затем отпускание — пружина отката
      // пойдёт в обратную сторону и НЕ должна ничего переключить.
      final gesture = await tester.startGesture(const Offset(180, 250));
      for (var i = 0; i < 40; i++) {
        await gesture.moveBy(const Offset(0, -10));
        await tester.pump(const Duration(milliseconds: 16));
      }
      await gesture.up();
      await tester.pump(const Duration(milliseconds: 800));
      expect(s.debugScaleMode, TimelineScaleMode.scaled);

      // Прогоняем ещё кадры после отката: режим обязан остаться «Шкалой».
      await tester.pump(const Duration(seconds: 1));
      await tester.pump(const Duration(seconds: 1));
      expect(s.debugScaleMode, TimelineScaleMode.scaled,
          reason: 'откат пружины — не замысел пользователя');
      expectNoLayerErrors();
    });
  });
}
