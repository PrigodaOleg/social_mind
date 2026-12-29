import 'dart:math' as math;
import 'dart:typed_data';

import 'package:kinnee/local_storage/local_storage.dart';
import 'package:kinnee/repository/models/models.dart';
import 'package:kinnee/repository/repository.dart';
import '../testing/memory_local_storage.dart';
import 'package:kinnee/timeline/coordinate_mapper.dart'
    show TimelineBlockMetrics, TimelineScaleMode;
import 'package:kinnee/timeline/context_evaluators.dart';
import '../testing/demo_graph.dart';
import 'package:kinnee/timeline/graph_resolver.dart';
import 'package:kinnee/timeline/schedule_engine.dart';
import 'package:kinnee/ui/l10n/app_localizations.dart';
import 'package:kinnee/timeline/collision_layout.dart';
import 'package:kinnee/timeline/coordinate_mapper.dart';
import 'package:kinnee/timeline/week_strip.dart';
import 'package:kinnee/ui/timeline/life_timeline_screen.dart';
import 'package:kinnee/ui/timeline/timeline_painters.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart' show RenderIgnorePointer, RenderObject;
import 'package:flutter_test/flutter_test.dart';

/// Фейковый Repository: локальное хранилище в памяти с сеем демо-графа —
/// источник моделей TimelineBloc. me берётся ИЗ графа: отдельный пустой
/// User в set me перезаписал бы сеянного (без children).
class FakeRepository extends Repository {
  factory FakeRepository(User meUser) {
    final store = MemoryLocalStorage()..seed(buildDemoGraph(meUser.id));
    final repo = FakeRepository._(store);
    repo.me = store.getItem(id: meUser.id) as User? ?? meUser;
    return repo;
  }

  /// Вариант с собственным графом (минимальные графы под конкретный тест,
  /// чтобы демо-граф богатого дня не мешал инвариантам).
  FakeRepository.custom(MemoryLocalStorage store, User meUser)
      : _store = store,
        super(
          localStorage: store,
          remoteStorages: const {},
        ) {
    me = store.getItem(id: meUser.id) as User? ?? meUser;
  }

  FakeRepository._(MemoryLocalStorage store)
      : _store = store,
        super(
          localStorage: store,
          remoteStorages: const {},
        );

  final MemoryLocalStorage _store;

  /// Чтение сохранённой модели (проверки мутаций в тестах).
  Model? item(String id) => _store.getItem(id: id);
}

/// Пейнтеры ТЕКУЩЕЙ страницы пейджера.
///
/// Соседние страницы PageView остаются смонтированными (allowImplicitScrolling
/// — свайп без «пустой» половины), и их виджеты попадают во все finder'ы
/// (docs/ai/10-timeline.md «Тест-гочи»): глобальный подсчёт пейнтеров врёт —
/// на странице группы в дереве и нити семьи (5 вместо 3), а детект «страницы
/// группы по трём нитям» срабатывает уже на соседней. Скоупим по положению
/// бокса в вьюпорте: страница занимает ровно его ширину.
List<T> pagePainters<T>(WidgetTester tester) {
  final viewportW =
      tester.view.physicalSize.width / tester.view.devicePixelRatio;
  // Прямоугольник — из renderObject ЭЛЕМЕНТА, не через getRect(byWidget):
  // константный виджет канонизируется в один инстанс, который на
  // не-сегодняшнем дне смонтирован несколько раз, и byWidget-файндер
  // бросил бы StateError «ambiguously found» (замечание ревью PR #123).
  bool inPage(Element el) {
    final box = el.renderObject;
    if (box is! RenderBox || !box.hasSize) return false;
    final left = box.localToGlobal(Offset.zero).dx;
    return left > -0.5 && left < viewportW - 0.5;
  }

  return tester
      .elementList(find.byWidgetPredicate(
        (w) => w is CustomPaint && w.painter is T,
      ))
      .where(inPage)
      .map((el) => (el.widget as CustomPaint).painter as T)
      .toList();
}

/// Виджеты типа [T] на текущей странице пейджера (см. [pagePainters]).
List<T> pageWidgets<T extends Widget>(WidgetTester tester) {
  final viewportW =
      tester.view.physicalSize.width / tester.view.devicePixelRatio;
  bool inPage(Element el) {
    final box = el.renderObject;
    if (box is! RenderBox || !box.hasSize) return false;
    final left = box.localToGlobal(Offset.zero).dx;
    return left > -0.5 && left < viewportW - 0.5;
  }

  return tester
      .elementList(find.byType(T))
      .where(inPage)
      .map((el) => el.widget as T)
      .toList();
}

/// Ждёт ФАКТИЧЕСКОГО закрытия шторки «Вставить в окно» (конечная серия
/// pump: pumpAndSettle на канве виснет). После закрытия тексты шторки в
/// дереве не остаются — подсчёт карточек страницы честный.
Future<void> settleSheetClosed(WidgetTester tester) async {
  for (var k = 0;
      k < 20 && find.textContaining('Вставить в окно').evaluate().isNotEmpty;
      k++) {
    await tester.pump(const Duration(milliseconds: 300));
  }
  expect(find.textContaining('Вставить в окно'), findsNothing,
      reason: 'шторка «Вставить в окно» не закрылась');
  // Пересборка канвы после мутации идёт следующим кадром (bloc → rebuild).
  await tester.pump(const Duration(milliseconds: 300));
  await tester.pump(const Duration(milliseconds: 300));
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
      final event = TimelineEvent(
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
      final event = TimelineEvent(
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
    final rehearsal = byId['event-rehearsal'] as TimelineEvent;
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
      FlutterError.onError = (details) {
        errors.add(details);
        // Диагностика (гоча: expect при переопределённом onError виснет
        // 10 минут — реальная ошибка невидима): дампим сразу.
        FlutterError.dumpErrorToConsole(details);
      };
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
      FlutterError.onError = (details) {
        errors.add(details);
        // Диагностика (гоча: expect при переопределённом onError виснет
        // 10 минут — реальная ошибка невидима): дампим сразу.
        FlutterError.dumpErrorToConsole(details);
      };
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
      FlutterError.onError = (details) {
        errors.add(details);
        // Диагностика (гоча: expect при переопределённом onError виснет
        // 10 минут — реальная ошибка невидима): дампим сразу.
        FlutterError.dumpErrorToConsole(details);
      };
      try {
        await pumpView(tester);

        // Смотрим день из будущего: линия Now обязана не рисоваться.
        // Соседний день В ПРЕДЕЛАХ демо-недели (граф сеется на Пн..Вс
        // текущей недели): +1 день, а из воскресенья — назад. Фиксированный
        // today+N уезжает за неделю, когда «сегодня» поздно (в пятницу
        // +3 — уже понедельник следующей недели, день пустой).
        final nowDay = DateTime.now();
        final todayMid = DateTime(nowDay.year, nowDay.month, nowDay.day);
        final targetDay = todayMid.weekday < DateTime.sunday
            ? todayMid.add(const Duration(days: 1))
            : todayMid.subtract(const Duration(days: 1));
        stateOf(tester).debugSetViewedDay(targetDay);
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
      FlutterError.onError = (details) {
        errors.add(details);
        // Диагностика (гоча: expect при переопределённом onError виснет
        // 10 минут — реальная ошибка невидима): дампим сразу.
        FlutterError.dumpErrorToConsole(details);
      };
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

    testWidgets('медленная тяга под-пиксельными дельтами коммитит день '
        'через границу недели (A15-регрессия мёртвой зоны)', (tester) async {
      // Регрессия «медленная тяга ничего не делает»: трение Bouncing за
      // границей на A15 даёт 0.5–0.9 px за событие; мёртвая зона
      // `delta.abs() >= 1` отбрасывала ВСЕ события такого жеста —
      // аккумулятор стоял на нуле. Недельного гарда больше нет: порог
      // дня (60px) достижим и у края недели — смена уходит В СОСЕДНЮЮ
      // неделю.
      await pumpView(tester);
      final s = stateOf(tester);
      expect(s.debugScaleMode, TimelineScaleMode.compressed);
      // Якорь — воскресенье: «вверх» = понедельник СЛЕДУЮЩЕЙ недели.
      final nowMid = _todayMid();
      final sunday = nowMid.add(Duration(days: 7 - nowMid.weekday));
      s.debugSetViewedDay(sunday);
      await tester.pump(const Duration(seconds: 1));

      // 300 событий по 0.6px = 180px накопления > 60 (порог дня).
      s.debugPullOverscroll(List.filled(300, -0.6));
      await tester.pump(const Duration(seconds: 1));
      expect(
        s.debugViewedDay,
        DateTime(sunday.year, sunday.month, sunday.day + 1),
        reason: 'под-пиксельные дельты своего направления обязаны '
            'копиться и коммитить соседний день — в том числе через '
            'границу недели',
      );
      expect(s.debugScaleMode, TimelineScaleMode.compressed,
          reason: 'смена дня (60px) съедает жест первым — режим не тронут');

      s.debugPullEnd();
      await tester.pumpAndSettle();
    });

    testWidgets('под-пиксельный шум назад не сбрасывает накопление упора',
        (tester) async {
      // Исходная причина мёртвой зоны (2025-12): одиночный шум +0.5px
      // против тяги менял знак аккумулятора и обнулял накопление. Фильтр
      // шума игнорирует его, накопление продолжается — и доезжает до
      // смены дня (у края недели — в соседнюю неделю).
      await pumpView(tester);
      final s = stateOf(tester);
      final nowMid = _todayMid();
      final sunday = nowMid.add(Duration(days: 7 - nowMid.weekday));
      s.debugSetViewedDay(sunday);
      await tester.pump(const Duration(seconds: 1));

      // 100 × -0.6 (=60 → смена дня) + шум назад +0.5×2 (игнорируется)
      // + 140 × -0.6 (=84, копится дальше — день уже сменён).
      final deltas = <double>[
        ...List.filled(100, -0.6),
        0.5,
        0.5,
        ...List.filled(140, -0.6),
      ];
      s.debugPullOverscroll(deltas);
      await tester.pump(const Duration(seconds: 1));
      expect(
        s.debugViewedDay,
        DateTime(sunday.year, sunday.month, sunday.day + 1),
        reason: 'шум назад обязан игнорироваться: накопление дожило до '
            'порога дня, понедельник следующей недели закоммичен',
      );
      expect(s.debugScaleMode, TimelineScaleMode.compressed,
          reason: 'одно действие на жест: день сменился первым');

      s.debugPullEnd();
      await tester.pumpAndSettle();
    });

    testWidgets('медленный живой драг под-пиксельными дельтами коммитит день',
        (tester) async {
      // Живой драг за границу дня без своей мёртвой зоны: медленная тяга
      // (0.6px/событие) копит порог 60 и коммитит день на отпускании.
      await pumpView(tester);
      final s = stateOf(tester);
      // Якорь — середина недели: у «вверх» есть сосед.
      final nowMid = _todayMid();
      final wednesday = nowMid.add(Duration(days: 3 - nowMid.weekday));
      s.debugSetViewedDay(wednesday);
      await tester.pump(const Duration(seconds: 1));
      final today = s.debugViewedDay;

      // Позиция на нижней границе: тяга сразу выходит за диапазон
      // (гейт pixels вне [min, max] в _handleDayPull).
      s.debugScrollToBoundary();
      await tester.pump(const Duration(seconds: 1));

      // Живой драг: slop-шаг -24, затем 120 шажков по -0.6 (=72).
      final gesture = await tester.startGesture(
        tester.getCenter(find.byType(LifeTimelineView)),
      );
      await gesture.moveBy(const Offset(0, -24));
      await tester.pump();
      for (var i = 0; i < 120; i++) {
        await gesture.moveBy(const Offset(0, -0.6));
        await tester.pump(const Duration(milliseconds: 16));
      }
      // ScrollEnd в fake_async не приходит (гоч §8) — отпускание =
      // debugPullEnd (тот же _settleDayDrag, что и на устройстве).
      await gesture.up();
      s.debugPullEnd();
      await tester.pump(const Duration(seconds: 1));
      await tester.pump(const Duration(seconds: 1));

      expect(
        s.debugViewedDay,
        DateTime(today.year, today.month, today.day + 1),
        reason: '24 + 72px = 96 > 60 — день обязан коммититься',
      );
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

    testWidgets('направление упора: вверх = следующий день, вниз = '
        'предыдущий (семантика календаря)', (tester) async {
      // Бизнес-логика пользователя (финальная): упор ВВЕРХ листает
      // календарь на следующий день, упор ВНИЗ — на предыдущий.
      // Слайд-анимация стартует вместе со сменой дня (direction =
      // направлению жеста); debugViewedDay читается мгновенно.
      await pumpView(tester);
      final s = stateOf(tester);
      // Якорь — середина недели: у обоих направлений есть сосед. Тест
      // писался на Сб и в Вс падал: «вверх» у края недели отказывает
      // гард _switchDayTo (Пн за границей).
      final nowMid = _todayMid();
      final wednesday = nowMid.add(Duration(days: 3 - nowMid.weekday));
      s.debugSetViewedDay(wednesday);
      await tester.pump(const Duration(seconds: 1));
      final today = s.debugViewedDay;

      // Упор вверх: следующий день.
      s.debugPullOverscroll(List.filled(12, -8.0)); // 96px > 60
      await tester.pump(const Duration(seconds: 1));
      expect(
        s.debugViewedDay,
        DateTime(today.year, today.month, today.day + 1),
        reason: 'упор вверх = следующий день',
      );
      // Анимация слайда обязана завершаться: pumpAndSettle проходит.
      await tester.pumpAndSettle();
      s.debugPullEnd();

      // Упор вниз: предыдущий день.
      s.debugSetViewedDay(today);
      await tester.pump(const Duration(seconds: 1));
      s.debugPullOverscroll(List.filled(12, 8.0)); // 96px
      await tester.pump(const Duration(seconds: 1));
      expect(
        s.debugViewedDay,
        DateTime(today.year, today.month, today.day - 1),
        reason: 'упор вниз = предыдущий день',
      );
      await tester.pumpAndSettle();
      s.debugPullEnd();

      // Через границу недели (фидбек: свайпы обязаны работать между
      // ЛЮБЫМИ соседними днями): из Пн «вниз» = Вс ПРЕДЫДУЩЕЙ недели,
      // из Вс «вверх» = Пн СЛЕДУЮЩЕЙ.
      final monday = DateTime(today.year, today.month, today.day)
          .subtract(Duration(days: today.weekday - 1));
      s.debugSetViewedDay(monday);
      await tester.pump(const Duration(seconds: 1));
      s.debugPullOverscroll(List.filled(12, 8.0)); // 96px > 60
      await tester.pump(const Duration(seconds: 1));
      expect(
        s.debugViewedDay,
        monday.subtract(const Duration(days: 1)),
        reason: 'упор вниз от понедельника = воскресенье предыдущей недели',
      );
      await tester.pumpAndSettle();
      s.debugPullEnd();

      s.debugSetViewedDay(monday.add(const Duration(days: 6)));
      await tester.pump(const Duration(seconds: 1));
      s.debugPullOverscroll(List.filled(12, -8.0)); // 96px > 60
      await tester.pump(const Duration(seconds: 1));
      expect(
        s.debugViewedDay,
        monday.add(const Duration(days: 7)),
        reason: 'упор вверх от воскресенья = понедельник следующей недели',
      );
      await tester.pumpAndSettle();
      s.debugPullEnd();
    });

    testWidgets('тап по соседнему дню скраббера: слайд + день меняется; '
        'тап по текущему — ничего', (tester) async {
      // Скраббер внизу: тап по соседнему дню — тот же слайд, что у упора,
      // в сторону тапа (день правее = следующий → слайд «вверх»).
      await pumpView(tester);
      final s = stateOf(tester);
      final today = s.debugViewedDay;
      final todayMid = DateTime(today.year, today.month, today.day);

      // Дни скраббера: неделя просматриваемого дня от первого дня недели
      // по локали (в тестах en → воскресенье, firstDayOfWeekIndex = 0).
      final fdowIdx = MaterialLocalizations.of(
              tester.element(find.byType(LifeTimelineView)))
          .firstDayOfWeekIndex;
      final fdow = fdowIdx == 0 ? DateTime.sunday : fdowIdx;
      final wsViewed = weekStartFor(todayMid, fdow);
      final scrubberDays =
          List.generate(7, (i) => wsViewed.add(Duration(days: i)));
      final next = todayMid.add(const Duration(days: 1));
      final prev = todayMid.subtract(const Duration(days: 1));
      // Если завтра не в скраббере (сегодня воскресенье) — тапаем вчера
      // (слайд «вниз»), иначе — завтра (слайд «вверх»).
      final target = scrubberDays.contains(next) ? next : prev;
      final direction = target == next ? 'up' : 'down';

      // Тап по метке дня скраббера «Вт 3» (label 'weekday day') —
      // подписи локализованы (shortWeekdayLabel), в тестовой en-локали.
      final locale = AppLocalizations.of(
          tester.element(find.byType(LifeTimelineView))).localeName;
      final label =
          '${shortWeekdayLabel(target, locale)} ${target.day}';
      await tester.tap(find.text(label));
      await tester.pump(const Duration(milliseconds: 100));
      await tester.pump(const Duration(seconds: 1));

      expect(
        s.debugViewedDay,
        target,
        reason: 'тап по соседнему дню скраббера меняет debugViewedDay',
      );
      // Слайд-анимация обязана завершаться (pumpAndSettle не виснет).
      await tester.pumpAndSettle();
      expect(
        s.debugViewedDay,
        target,
        reason: 'после слайда день остаётся $target ($direction)',
      );

      // Тап по текущему дню — ничего.
      s.debugSetViewedDay(target);
      await tester.pump(const Duration(seconds: 1));
      await tester.tap(find.text(label));
      await tester.pump(const Duration(seconds: 1));
      expect(s.debugViewedDay, target,
          reason: 'тап по текущему дню ничего не делает');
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

      // Направление с местом для соседа: «вверх» у края недели отказывает
      // гард _switchDayTo (тест писался на Сб, в Вс падал) — в Вс тянем
      // вниз. Части 2–3 (Сб→Вс, затем край недели) якорим на Сб явно.
      final todayMid = _todayMid();
      final dragUp = todayMid.weekday != DateTime.sunday;
      final dy = dragUp ? -10.0 : 10.0;

      // Пользователь дотянул скролл до границы по направлению тяги.
      s.debugScrollToBoundary(bottom: dragUp);
      await tester.pump(const Duration(milliseconds: 100));

      // Живой драг 400px (40 кадров по 10px — как медленная тяга).
      // Первые 60px упора = соседний день (семантика календаря —
      // финальная). Смена дня запускает слайд: старый скроллбл уходит из
      // дерева, живой драг умирает вместе с ним — до порога режима в том
      // же жесте не дотянуть (слайд «съедает» жест); режим — отдельной тягой.
      final gesture = await tester.startGesture(const Offset(180, 250));
      for (var i = 0; i < 40; i++) {
        await gesture.moveBy(Offset(0, dy));
        await tester.pump(const Duration(milliseconds: 16));
      }
      await gesture.up();
      // Отпускание (fake_async: ScrollEnd после up() не приходит —
      // баллистика без velocity не стартует): тот же _settleDayDrag, что
      // и ScrollEnd-ветка; за порогом 60px — коммит дня слайдом.
      s.debugPullEnd();
      await tester.pump(const Duration(milliseconds: 800));

      expect(find.textContaining('Сегодня'), findsNothing,
          reason: 'первые 60px упора = соседний день (день сменился)');
      expect(s.debugScaleMode, TimelineScaleMode.compressed,
          reason: 'слайд дня уходит из дерева вместе с драгом — '
              'режим в этом же жесте не переключается');
      expectNoLayerErrors();

      // Части 2–3: якорь Сб — у «вверх» есть сосед (Вс), после него
      // граница недели: Вс → Пн СЛЕДУЮЩЕЙ недели (недельного гарда
      // больше нет — свайпы работают между любыми соседними днями).
      final monday = todayMid.subtract(Duration(days: todayMid.weekday - 1));
      s.debugSetViewedDay(monday.add(const Duration(days: 5)));
      await tester.pump(const Duration(milliseconds: 100));

      // Отдельная тяга: тестовый вход упора — смена дня (Сб→Вс, слайд;
      // одно действие за тягу — режим в ней не переключается).
      s.debugPullOverscroll([for (var i = 0; i < 20; i++) -10.0]);
      s.debugPullEnd();
      await tester.pump(const Duration(milliseconds: 100));

      // Ещё одна тяга: viewed = Вс, «вверх» = Пн следующей недели —
      // день коммитится и через границу недели, режим не трогается.
      s.debugPullOverscroll([for (var i = 0; i < 20; i++) -10.0]);
      s.debugPullEnd();
      await tester.pumpAndSettle();
      expect(
        s.debugViewedDay,
        DateTime(monday.year, monday.month, monday.day + 7),
        reason: 'упор от воскресенья переходит в понедельник следующей '
            'недели (свайпы между любыми соседними днями)',
      );
      expect(s.debugScaleMode, TimelineScaleMode.compressed,
          reason: 'смена дня съедает жест первым — режим не переключается');
      expectNoLayerErrors();
    });

    testWidgets('откат пружины после отпускания не коммитит и не '
        'переключает обратно (dragDetails gate)', (tester) async {
      // КОРЕНЬ №2 «режим не переключается на устройстве»: после
      // отпускания пальца пружина Bouncing-физики возвращает позицию в
      // диапазон — её обратные дельты копились тем же механизмом и
      // успевали набрать порог, переключая режим ОБРАТНО (на устройстве
      // это выглядело как «упор не работает вовсе»). Обновления без
      // dragDetails (баллистика/пружина) упором не считаются.
      //
      // Якорь — воскресенье, тяга вверх: сосед — Пн СЛЕДУЮЩЕЙ недели
      // (недельного гарда нет). Отпускание коммитит день слайдом; кадры
      // отката пружины после этого ничего не меняют.
      await pumpView(tester);
      final s = stateOf(tester);
      expect(s.debugScaleMode, TimelineScaleMode.compressed);

      final nowDay = DateTime.now();
      final todayMid = DateTime(nowDay.year, nowDay.month, nowDay.day);
      final sunday =
          todayMid.add(Duration(days: DateTime.sunday - todayMid.weekday));
      s.debugSetViewedDay(sunday);
      await tester.pump(const Duration(seconds: 1));

      s.debugScrollToBoundary(bottom: true);
      await tester.pump(const Duration(milliseconds: 100));

      // Тяга вверх за нижнюю границу (живой драг, 400px), отпускание —
      // fake_async ScrollEnd не приходит, тот же _settleDayDrag.
      final gesture = await tester.startGesture(const Offset(180, 250));
      for (var i = 0; i < 40; i++) {
        await gesture.moveBy(const Offset(0, -10));
        await tester.pump(const Duration(milliseconds: 16));
      }
      await gesture.up();
      s.debugPullEnd();
      await tester.pump(const Duration(milliseconds: 800));
      expect(
        s.debugViewedDay,
        DateTime(sunday.year, sunday.month, sunday.day + 1),
        reason: 'живой драг за порогом коммитит соседний день — '
            'в том числе через границу недели',
      );
      expect(s.debugScaleMode, TimelineScaleMode.compressed,
          reason: 'смена дня (60px) съедает жест — режим остаётся «Сжатым»');

      // Прогоняем ещё кадры после отката пружины: день и режим обязаны
      // остаться на месте (обратные дельты без dragDetails не считаются).
      await tester.pump(const Duration(seconds: 1));
      await tester.pump(const Duration(seconds: 1));
      expect(
        s.debugViewedDay,
        DateTime(sunday.year, sunday.month, sunday.day + 1),
        reason: 'откат пружины — не замысел пользователя',
      );
      expect(s.debugScaleMode, TimelineScaleMode.compressed,
          reason: 'откат пружины не переключает режим обратно');
      expectNoLayerErrors();
    });
  });

  group('конфликт-иконка «!» и шторка разрешения коллизии', () {
    dynamic stateOf(WidgetTester tester) =>
        tester.state(find.byType(LifeTimelineView));

    /// Тап-цель зоны коллизии «!» (Positioned + GestureDetector, гоч §8).
    Finder conflictZoneFinder() =>
        find.byKey(const ValueKey('conflict-zone-0'));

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

    testWidgets('тап по «!» открывает шторку с 4 заглушками, тап по '
        'варианту — SnackBar «Скоро»', (tester) async {
      await pumpView(tester);
      final s = stateOf(tester);

      // «Шкала»: зоны коллизий рисует движок (цепочка 14:00–17:00).
      s.debugApplyPinchScale(1.3);
      await tester.pump(const Duration(seconds: 1));
      await tester.pump(const Duration(seconds: 1));
      await tester.pump(const Duration(seconds: 1));

      // Зона ~14:00 ниже вьюпорта — подскролль к ней (внутри диапазона:
      // упор-логика не срабатывает).
      // Подскролль к зоне 15:00 через ensureVisible: drag/fling уходит за
      // границу скролла и срабатывает упор-смена дня со слайдом — день
      // становится завтрашним, зоны коллизий исчезают.
      await tester.ensureVisible(conflictZoneFinder());
      await tester.pump(const Duration(seconds: 1));

      // Тап-цель зоны существует (Positioned + GestureDetector поверх
      // карточек) и кликабельна.
      expect(conflictZoneFinder(), findsOneWidget);
      await tester.tap(conflictZoneFinder(), warnIfMissed: false);
      await tester.pumpAndSettle();

      expect(find.text('Разрешить коллизию'), findsOneWidget);
      expect(find.text('Развести события'), findsOneWidget);
      expect(find.text('Двигать события'), findsOneWidget);
      expect(find.text('Отменить событие'), findsOneWidget);
      expect(find.text('Разбить событие'), findsOneWidget);

      // Тап по варианту-заглушке: шторка закрывается + SnackBar «Скоро».
      await tester.tap(find.text('Развести события'));
      await tester.pumpAndSettle();
      expect(find.text('Скоро'), findsOneWidget);
      expect(find.text('Разрешить коллизию'), findsNothing,
          reason: 'шторка закрылась после выбора варианта');
    });
  });

  group('Сжатый режим: единая высота карточек + free-карточки', () {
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

    /// Высота карточки события: ближайший Container-предок текста названия.
    double cardHeightOf(WidgetTester tester, String title) {
      final container = tester.widget<Container>(
        find.ancestor(
          of: find.text(title),
          matching: find.byType(Container),
        ).first,
      );
      final margin = container.margin is EdgeInsets
          ? (container.margin as EdgeInsets).vertical
          : 0.0;
      final size = tester.getSize(find.ancestor(
        of: find.text(title),
        matching: find.byType(Container),
      ).first);
      return size.height + margin;
    }

    testWidgets('карточки не тоньше 2 строк (П1), равные длительности — '
        'равные карточки', (tester) async {
      await pumpView(tester);

      // Демо-события сегодняшнего дня в Сжатом (дефолтный режим).
      // Правило П1: минимальная высота карточки — 2 строки (56px):
      // регресс «тонкой карточки разбора» (зажим старым П18-пост-проходом
      // до 16px) удалён. События в Сжатом — сжатые сегменты: карточки
      // компактны (не растягиваются на реальный масштаб), но НЕ ниже
      // минимума; равные длительности — равные карточки.
      final hFocus = cardHeightOf(tester, 'Фокус-блок: демо трека'); // 120 мин
      final hLunch = cardHeightOf(tester, 'Обед с Аней'); // 80 мин
      final hCall = cardHeightOf(tester, 'Звонок с продюсером'); // 80 мин
      final hDinner = cardHeightOf(tester, 'Семейный ужин'); // 75 мин
      final hRehearsal = cardHeightOf(tester, 'Репетиция группы'); // 150 мин
      final heights = <double>[
        hFocus,
        hLunch,
        hCall,
        hDinner,
        hRehearsal,
      ];

      for (final h in heights) {
        expect(h, greaterThanOrEqualTo(TimelineBlockMetrics.minCardHeight),
            reason: 'минимум карточки — 2 строки (56px)');
      }
      expect(hLunch, closeTo(hCall, 0.5),
          reason: 'равные 80 мин — равные карточки');

      // Free-карточка на gap 13:00–14:00 (60 мин) существует.
      final freeFinder = find.textContaining('Свободно');
      expect(freeFinder, findsWidgets,
          reason: 'gap ≥ 30 мин рисуется free-карточкой');
      var freeSeen = false;
      for (final element in freeFinder.evaluate()) {
        final data = (element.widget as Text).data ?? '';
        if (!data.startsWith('Свободно')) {
          // «• Свободно …» — смарт-плашка, не free-карточка.
          continue;
        }
        freeSeen = true;
      }
      expect(freeSeen, isTrue);
    });

    testWidgets('gap < 30 мин не даёт free-карточки', (tester) async {
      await pumpView(tester);

      // Между «Семейный ужин» (конец 18:45) и prep «Репетиции группы»
      // (18:20, пересекается с ужином) свободного времени нет —
      // free-карточек с длительностью < 30 мин быть не должно.
      // «• Свободно …» — смарт-плашка, не free-карточка: берём только
      // тексты, начинающиеся с «Свободно».
      final freeLabels = <String>[];
      for (final element in find.textContaining('Свободно').evaluate()) {
        final label = (element.widget as Text).data ?? '';
        if (label.startsWith('Свободно')) freeLabels.add(label);
      }
      expect(freeLabels, isNotEmpty);
      for (final label in freeLabels) {
        var minutes = 0;
        final h = RegExp(r'(\d+) ч').firstMatch(label);
        if (h != null) minutes += int.parse(h.group(1)!) * 60;
        final m = RegExp(r'(\d+) мин').firstMatch(label);
        if (m != null) minutes += int.parse(m.group(1)!);
        expect(minutes, greaterThanOrEqualTo(30),
            reason: 'free-карточка короче 30 мин недопустима: $label');
      }
    });

    testWidgets('free-карточка выровнена с карточками событий '
        '(не наезжает на нить состояний)', (tester) async {
      await pumpView(tester);

      double visualLeftOf(Finder labelFinder) {
        // Визуальный край карточки: первый Container-предок текста
        // (у карточек внутренний container-margin 12px).
        final container = find.ancestor(
          of: labelFinder,
          matching: find.byType(Container),
        ).first;
        return tester.getRect(container).left;
      }

      final eventLeft = visualLeftOf(find.text('Фокус-блок: демо трека'));
      final freeLeft = visualLeftOf(find.textContaining('Свободно').first);
      expect(freeLeft, closeTo(eventLeft, 1.0),
          reason: 'free-карточка стоит на одной линии с карточками событий, '
              'а не наезжает на нить (ось x=$eventLeft, было левее)');
    });

    testWidgets('free-карточка показывает временной интервал', (tester) async {
      await pumpView(tester);

      // Вторая строка карточки — интервал «09:50–11:00», как у событий.
      final intervals = find.byWidgetPredicate(
        (w) =>
            w is Text &&
            (w.data != null) &&
            RegExp(r'^\d{2}:\d{2}–\d{2}:\d{2}$').hasMatch(w.data!),
      );
      expect(intervals, findsWidgets,
          reason: 'на free-карточках нужен интервал времени');
    });

    testWidgets('зона сна в Сжатом заштрихована (как в Шкале)', (tester) async {
      await pumpView(tester);

      // Сжатый — дефолтный режим: блок сна обязан нести штриховку
      // (DiagonalHatchPainter foregroundPainter'ом, единый язык с Шкалой).
      final hatched = find.byWidgetPredicate(
        (w) =>
            w is CustomPaint &&
            w.foregroundPainter is DiagonalHatchPainter,
      );
      expect(hatched, findsWidgets,
          reason: 'штриховка сна есть и в Сжатом, не только в Шкале');
    });
  });

  group('prep-карточка не раскрывает событие-родителя', () {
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

    double rehearsalCardHeight(WidgetTester tester) {
      final finder = find.ancestor(
        of: find.text('Репетиция группы'),
        matching: find.byType(Container),
      ).first;
      return tester.getSize(finder).height;
    }

    testWidgets('тап по «Дорога в студию» не меняет expanded события',
        (tester) async {
      await pumpView(tester);

      // Prep-карточка «Дорога в студию · 40 мин» существует (сегодня) —
      // подскролль к ней (внутри диапазона: упор не срабатывает).
      final prepFinder = find.textContaining('Дорога в студию');
      expect(prepFinder, findsOneWidget);
      await tester.ensureVisible(prepFinder);
      await tester.pump(const Duration(seconds: 1));
      final before = rehearsalCardHeight(tester);

      // Тап по prep-карточке: высота карточки события НЕ меняется
      // (expanded не togglится, детали события не открываются).
      await tester.tap(prepFinder);
      await tester.pumpAndSettle();
      expect(rehearsalCardHeight(tester), before,
          reason: 'prep-карточка не раскрывает событие-родителя');
      expect(find.textContaining('Ответственный'), findsNothing,
          reason: 'детали события по тапу на prep не открываются');

      // Тап по САМОЙ карточке события открывает шторку деталей — карточку
      // по тапу НЕ удлинять (device-фидбек: разворачивалась только
      // «Репетиция группы», у остальных была шторка, и это правильно).
      final cardFinder = find.text('Репетиция группы');
      await tester.ensureVisible(cardFinder);
      await tester.pump(const Duration(seconds: 1));
      await tester.tap(cardFinder);
      await tester.pumpAndSettle();
      expect(rehearsalCardHeight(tester), before,
          reason: 'тап по карточке не удлиняет её');
      expect(find.textContaining('Ответственный'), findsOneWidget,
          reason: 'тап по карточке открывает шторку деталей');
    });
  });

  group('итерация 4: инвариант зоны, жесты после пинча, бесшовный лист', () {
    final errors = <FlutterErrorDetails>[];

    dynamic stateOf(WidgetTester tester) =>
        tester.state(find.byType(LifeTimelineView));

    Future<void> pumpView(WidgetTester tester) async {
      tester.view.physicalSize = const Size(1080, 2340);
      tester.view.devicePixelRatio = 3.0;
      addTearDown(tester.view.reset);
      final previousHandler = FlutterError.onError;
      FlutterError.onError = (details) {
        errors.add(details);
        // Диагностика (гоча: expect при переопределённом onError виснет
        // 10 минут — реальная ошибка невидима): дампим сразу.
        FlutterError.dumpErrorToConsole(details);
      };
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

    Finder eventCardFinder() => find.byWidgetPredicate(
          (w) => '${w.runtimeType}' == '_EventBlock',
        );

    Finder freeCardFinder() => find.byWidgetPredicate(
          (w) => '${w.runtimeType}' == '_FreeTimeCard',
        );

    testWidgets('item 1: в Сжатом граница карточек == центр зоны коллизии',
        (tester) async {
      await pumpView(tester);
      final s = stateOf(tester);
      expect(s.debugScaleMode, TimelineScaleMode.compressed);
      await tester.pump(const Duration(seconds: 1));

      final zones = s.debugLastZones as List;
      expect(zones, isNotEmpty,
          reason: 'в демо-дне Сжатого есть зоны коллизий');
      final rects = eventCardFinder()
          .evaluate()
          .map((e) => tester.getRect(find.byWidget(e.widget)))
          .toList();
      expect(rects.length, greaterThanOrEqualTo(2));

      // Зоны в координатах канвы, карточки — глобальные: дельта
      // (граница - центр зоны) обязана быть ОДНОЙ для всех зон
      // (граница == центр зоны у каждой), иначе зона съехала.
      final deltas = <double>[];
      for (final zone in zones) {
        // Время-истинная зона (классическая prep-коллизия, П16): центр —
        // середина пересечения пилюль [18:20..18:45], карточки компактные —
        // инвариант «граница == центр» на неё не распространяется.
        if (zone.timeTrue == true) continue;
        final c = (zone.top as double) + (zone.bottom as double);
        double? best;
        for (final r in rects) {
          for (final edge in [r.top, r.bottom]) {
            final d = edge - c / 2;
            if (best == null || d.abs() < best.abs()) best = d;
          }
        }
        expect(best, isNotNull,
            reason: 'у каждой зоны есть граница карточек рядом с центром');
        deltas.add(best!);
      }
      for (final d in deltas) {
        expect(d, closeTo(deltas.first, 0.5),
            reason: 'граница карточек == центр нарисованной зоны '
                '(было $deltas — зона съехала с границы)');
      }
    });

    testWidgets('итерация 7: prep-коллизия «ужин ↔ дорога в студию» — '
        'пилюля репетиции НЕ растянута в зону', (tester) async {
      await pumpView(tester);
      final s = stateOf(tester);
      expect(s.debugScaleMode, TimelineScaleMode.compressed);
      await tester.pump(const Duration(seconds: 1));

      final day = _todayMid();
      // Range-ключи событий (keyForRange): равные старты больше не делят
      // keyFor(start), зоны несут полный диапазон события.
      final rehearsalKey = TimelineCoordinateMapper.keyForRange(
        CompressOrigin.event,
        TimeRange(
          start: day.add(const Duration(hours: 19)),
          end: day.add(const Duration(hours: 21, minutes: 30)),
        ),
      );
      final dinnerKey = TimelineCoordinateMapper.keyForRange(
        CompressOrigin.event,
        TimeRange(
          start: day.add(const Duration(hours: 17, minutes: 30)),
          end: day.add(const Duration(hours: 18, minutes: 45)),
        ),
      );
      final zone = (s.debugLastZones as List<CollisionZone>).firstWhere(
        (z) => z.pillKeys.contains(rehearsalKey),
        orElse: () => fail('зоны ужин↔репетиция нет — коллизия замаскирована'),
      );
      final layouts = s.debugPillLayouts;
      final rehearsal = layouts[rehearsalKey]!;
      final dinner = layouts[dinnerKey]!;

      // Прежде пилюля репетиции растягивалась вверх до bc-overlap и
      // накрывала prep-пилюлю «Дорога в студию» — коллизия выглядела как
      // «Репетиция ∩ Ужин» (device-фидбек). Теперь при prep-коллизии
      // (события не пересекаются, prep B заходит в A) пилюля B не
      // растягивается: с ужином встречается время-истинная prep-пилюля.
      expect(rehearsal.pillTop, isNull,
          reason: 'пилюля репетиции не растягивается вверх в зону');
      // П16 (упакованные координаты): низ пилюли ужина = верх линзы + 24px
      // — выступ ниже компактной карточки пропорционален стопке, «18:45» —
      // честный транзиент нижнего края пилюли; prep-пилюля —
      // [prep-карточка..головка красной], хвост ровно на головке красной.
      expect(dinner.pillTimeTrue, isTrue,
          reason: 'пилюля ужина время-истинна: низ = конец события');
      expect(dinner.pillBottom, closeTo(zone.bottom, 0.5),
          reason: 'низ пилюли ужина = низ зоны (честное пересечение)');
      // Зона = честная линза [верх prep-пилюли .. низ серой пилюли]:
      // верх — транзиент «18:20», низ — «18:45».
      expect(zone.top, closeTo(rehearsal.prepPillTop!, 0.5),
          reason: 'верх зоны = верх prep-пилюли (транзиент «18:20»)');
      expect(zone.bottom, closeTo(dinner.pillBottom, 0.5),
          reason: 'низ зоны = низ серой пилюли (транзиент «18:45»)');
      // Хвост prep-пилюли = головка красной (стык; карточки компактны,
      // головка красной стоит на упакованной позиции цепочки).
      expect(rehearsal.prepPillBottom, closeTo(rehearsal.pillTopY, 0.5),
          reason: 'prep-пилюля встык с красной: хвост = её головка');
      // Карточка события начинается ровно на хвосте prep-пилюли,
      // prep-карточка встык с красной карточкой (без blockGap).
      expect(rehearsal.top, closeTo(rehearsal.prepPillBottom!, 0.5),
          reason: 'красная карточка начинается ровно на хвосте prep-пилюли');
      expect(rehearsal.prepTop! + rehearsal.prepHeight!,
          closeTo(rehearsal.top, 0.5),
          reason: 'prep-карточка встык с красной карточкой');
      expect(rehearsal.prepTop, greaterThanOrEqualTo(zone.top),
          reason: 'prep-карточка — от середины зоны, не выше prep-пилюли');
      // Зона симметрична вокруг стыка карточек (низ серой == верх
      // prep-карточки == центр зоны); prep-карточка == середина зоны
      // (правило П16), prep-пилюля начинается на ползоны выше стыка —
      // видимый хвост ниже зоны ≈ размеру самой зоны (фидбек «prep пилюля
      // стала слишком короткой, хвост едва виден»).
      final styk = dinner.top + dinner.height;
      expect((zone.top + zone.bottom) / 2, closeTo(styk, 0.5),
          reason: 'центр зоны = стыку карточек ужин/prep');
      expect(rehearsal.prepTop!, closeTo(styk, 0.5),
          reason: 'prep-карточка — с середины зоны коллизии');
      expect(rehearsal.prepPillTop!, closeTo(styk - 12, 0.5),
          reason: 'prep-пилюля начинается на ползоны (12px) выше стыка');
      final visibleTail = rehearsal.prepPillBottom! - zone.bottom;
      expect(visibleTail, closeTo(rehearsal.prepHeight! - 12, 0.5),
          reason: 'видимый хвост prep = prepMin − 12');
      expect(visibleTail, greaterThanOrEqualTo(20),
          reason: 'хвост prep-пилюли виден (размером с зону ~24px)');
      // Хронология 4 транзиентов по Y: верх серой < верх prep («18:20»)
      // < низ серой («18:45») < головка красной (= хвост prep, «19:00»).
      expect(dinner.pillTopY, lessThan(rehearsal.prepPillTop!));
      expect(rehearsal.prepPillTop!, lessThan(dinner.pillBottom!));
      expect(dinner.pillBottom!, lessThan(rehearsal.pillTopY));
      // Ширина зоны = ширина самой узкой пилюли пары: prep-мини-капсула
      // 24px (device-фидбек «зона шире пилюли дороги»).
      expect(zone.width, TimelineGeometry.prepPillWidth);
    });

    testWidgets('item 1b: коллайдеры вплотную — верх следующей карточки == '
        'низ предыдущей, щель > 0.5px запрещена', (tester) async {
      await pumpView(tester);
      final s = stateOf(tester);
      expect(s.debugScaleMode, TimelineScaleMode.compressed);
      await tester.pump(const Duration(seconds: 1));

      // Прямоугольники карточек событий (глобальные), сортировка по top.
      final rects = eventCardFinder()
          .evaluate()
          .map((e) => tester.getRect(find.byWidget(e.widget)))
          .toList()
        ..sort((a, b) => a.top.compareTo(b.top));
      expect(rects.length, greaterThanOrEqualTo(2));

      // Пары «визуально сомкнутых» карточек (стык без блочного зазора):
      // если следующая начинается ровно на нижней границе предыдущей
      // (допуск 0.5px) — это коллайдер-стык, зазор обязан быть нулевым
      // (без container-щели 3px, bug «слишком большое расстояние»).
      for (var i = 0; i + 1 < rects.length; i++) {
        final gap = rects[i + 1].top - rects[i].bottom;
        if (gap > 0.5 && gap < TimelineBlockMetrics.blockGap - 0.5) {
          fail('карточки $i и ${i + 1} имеют щель $gap px: коллайдеры '
              'обязаны быть вплотную (0 px), неколлайдеры — blockGap '
              '${TimelineBlockMetrics.blockGap} px');
        }
      }
    });

    testWidgets('item 3: после пинча жесты живы — драг двигает скролл',
        (tester) async {
      await pumpView(tester);

      // Настоящий двухпальцевый пинч (Listener-путь, не debug-вход):
      // два пальца вниз, раздвиг, оба вверх.
      final g1 = await tester.startGesture(const Offset(200, 500));
      final g2 = await tester.startGesture(const Offset(200, 640));
      await tester.pump();
      await g1.moveBy(const Offset(0, -80));
      await g2.moveBy(const Offset(0, 80));
      await tester.pump();
      await g1.moveBy(const Offset(0, -40));
      await g2.moveBy(const Offset(0, 40));
      await tester.pump();
      await g1.up();
      await g2.up();
      await tester.pump(const Duration(milliseconds: 100));

      // Позиция ScrollableState: первый Scrollable с ВЕРТИКАЛЬНОЙ осью
      // (PageView горизонтальный и стоит первым — драг по нему мёртв).
      final scrollable = tester.state<ScrollableState>(
        find.byWidget(
          tester
              .widgetList<Scrollable>(find.byType(Scrollable))
              .firstWhere((w) => w.axisDirection == AxisDirection.down),
        ),
      );
      final before = scrollable.position.pixels;

      final drag = await tester.startGesture(const Offset(200, 400));
      for (var i = 0; i < 5; i++) {
        await drag.moveBy(const Offset(0, -30));
        await tester.pump(const Duration(milliseconds: 16));
      }
      await drag.up();
      await tester.pump(const Duration(milliseconds: 100));

      final after = scrollable.position.pixels;
      expect(after, isNot(closeTo(before, 0.5)),
          reason: 'после пинча драг обязан двигать скролл '
                  '(физика застревала в NeverScrollable без пересборки)');
    });

    testWidgets('item 5: серия жестов — карточки не наезжают на чужие зоны',
        (tester) async {
      await pumpView(tester);
      final s = stateOf(tester);

      // Серия жестов: скролл, смена режима, скролл, возврат — раскладка
      // после них обязана быть консистентной (stale-кэш переживал смену).
      final drag = await tester.startGesture(const Offset(200, 400));
      for (var i = 0; i < 4; i++) {
        await drag.moveBy(const Offset(0, -40));
        await tester.pump(const Duration(milliseconds: 16));
      }
      await drag.up();
      await tester.pump(const Duration(milliseconds: 200));

      s.debugApplyPinchScale(1.3);
      await tester.pump(const Duration(seconds: 1));
      final drag2 = await tester.startGesture(const Offset(200, 500));
      await drag2.moveBy(const Offset(0, 60));
      await tester.pump(const Duration(milliseconds: 16));
      await drag2.up();
      await tester.pump(const Duration(seconds: 1));
      s.debugApplyPinchScale(0.8);
      await tester.pump(const Duration(seconds: 1));
      await tester.pump(const Duration(seconds: 1));

      // Карточки событий попарно не пересекаются; free-карточки тоже
      // не накрывают события.
      Rect rectOf(Element e) => tester.getRect(find.byWidget(e.widget));
      final eventRects =
          eventCardFinder().evaluate().map(rectOf).toList();
      final freeRects = freeCardFinder().evaluate().map(rectOf).toList();
      bool overlap(Rect a, Rect b) =>
          a.left < b.right - 1 &&
          b.left < a.right - 1 &&
          a.top < b.bottom - 1 &&
          b.top < a.bottom - 1;
      for (var i = 0; i < eventRects.length; i++) {
        for (var j = i + 1; j < eventRects.length; j++) {
          expect(overlap(eventRects[i], eventRects[j]), isFalse,
              reason: 'карточки $i и $j наехали друг на друга');
        }
        for (final f in freeRects) {
          expect(overlap(eventRects[i], f), isFalse,
              reason: 'free-карточка наехала на событие $i');
        }
      }
    });

    testWidgets('item 7: упор — обе канвы следуют за пальцем, коммит дня '
        'на отпускании (рывка постфактум нет)', (tester) async {
      await pumpView(tester);
      final s = stateOf(tester);
      final todayMid = _todayMid();
      // В воскресенье «следующего» дня нет — упор вниз (предыдущий).
      final upIsNext = todayMid.weekday != DateTime.sunday;

      s.debugScrollToBoundary(bottom: !upIsNext ? false : true);
      await tester.pump(const Duration(milliseconds: 100));

      final dayBefore = s.debugViewedDay as DateTime;
      // Нормализация до полуночи: _viewedDay хранится нормализованным
      // (DateTime.now() в поле — с временем; все коммиты — через
      // DateTime(y, m, d)).
      final dayBeforeMid =
          DateTime(dayBefore.year, dayBefore.month, dayBefore.day);
      // Живой драг за границу: 140px порога, серией живых дельт.
      final dy = upIsNext ? -10.0 : 10.0;
      final step = Offset(0, dy);
      final gesture = await tester.startGesture(const Offset(200, 500));
      for (var i = 0; i < 14; i++) {
        await gesture.moveBy(step);
        await tester.pump(const Duration(milliseconds: 16));
        // ПОСРЕДИ жеста день НЕ сменяется (старый путь коммитил на пороге
        // 60px — рывок); канва следует за пальцем, день ждёт отпускания.
        expect(s.debugViewedDay, dayBefore,
            reason: 'коммит дня посреди живого драга запрещён (item 7)');
      }
      await gesture.up();
      // Отпускание пальца: ScrollEnd в fake_async после up() НЕ приходит
      // (баллистика без velocity не стартует) — как debugPullEnd (тот же
      // _settleDayDrag, что и ScrollEnd-ветка).
      s.debugPullEnd();
      // Доседживание easeOutCubic ~300ms + коммит.
      await tester.pump(const Duration(milliseconds: 400));
      await tester.pump(const Duration(seconds: 1));

      final expected = upIsNext
          ? dayBeforeMid.add(const Duration(days: 1))
          : dayBeforeMid.subtract(const Duration(days: 1));
      expect(s.debugViewedDay, expected,
          reason: 'после отпускания за порогом день доседживается и '
              'коммитится в момент доседживания');
    });

    testWidgets('итерация 7: переход к предыдущему дню открывает его КОНЕЦ '
        'в обоих режимах', (tester) async {
      await pumpView(tester);
      final s = stateOf(tester);
      // Якорь на середину недели: оба соседа существуют (гоч §8).
      final today = _todayMid();
      final wed = today.subtract(Duration(days: today.weekday - 4));
      s.debugSetViewedDay(wed);
      await tester.pump(const Duration(seconds: 1));

      Future<double> scrollOffsetOf() async {
        final c =
            (s._verticalControllers as Map)['personal'] as ScrollController;
        return c.offset;
      }

      Future<void> pullPrevDay() async {
        // Живой драг ВНИЗ у ВЕРХНЕЙ границы → предыдущий день (упор):
        // у нижней границы тягой вниз позиция уходит ВНУТРЬ диапазона,
        // а не за границу (overscroll = только за min/max).
        s.debugScrollToBoundary(bottom: false);
        await tester.pump(const Duration(milliseconds: 100));
        final gesture = await tester.startGesture(const Offset(200, 500));
        for (var i = 0; i < 14; i++) {
          await gesture.moveBy(const Offset(0, 10));
          await tester.pump(const Duration(milliseconds: 16));
        }
        await gesture.up();
        s.debugPullEnd();
        await tester.pump(const Duration(milliseconds: 400));
        await tester.pump(const Duration(seconds: 1));
      }

      // Сжатый (дефолт): конец дня у нижней границы вьюпорта. Полировка 7:
      // offset = max ставится СИНХРОННО в _startDaySlide (до первого кадра
      // слайда — без кадра-вспышки «кусок страницы») и уточняется
      // постфреймом. Короткий день: max ≈ 0 — примагничен верхом.
      await pullPrevDay();
      expect(s.debugViewedDay, wed.subtract(const Duration(days: 1)),
          reason: 'упор коммитит предыдущий день');
      ScrollController c() => s.debugPersonalScrollController as ScrollController;
      expect(c().offset, closeTo(c().position.maxScrollExtent, 2.0),
          reason: 'Сжатый: конец дня виден (низ примагничен к низу; '
              'короткий день — max≈0, примагничен верхом)');

      // Шкала: то же самое (device-фидбек — в Шкале открывалось НАЧАЛО дня).
      s.debugSetViewedDay(wed);
      await tester.pump(const Duration(seconds: 1));
      s.debugSwitchScaleModeByPull(-1);
      await tester.pump(const Duration(seconds: 1));
      expect(s.debugScaleMode, TimelineScaleMode.scaled);
      await pullPrevDay();
      expect(s.debugViewedDay, wed.subtract(const Duration(days: 1)));
      expect(c().offset, closeTo(c().position.maxScrollExtent, 2.0),
          reason: 'Шкала: конец дня виден, как и в Сжатом');
    });
    testWidgets('итерация 6: свободный слот 30–90 мин сжат — после карточки '
        'сразу следующее событие', (tester) async {
      await pumpView(tester);
      final s = stateOf(tester);
      expect(s.debugScaleMode, TimelineScaleMode.compressed);
      await tester.pump(const Duration(seconds: 1));

      // Предки по тексту: в дне несколько free-карточек и _EventBlock —
      // голые .first по runtimeType ловят не ту пару (07:00–08:00 и
      // Спортзал). Предок вернёт ближайший: текст → сама карточка.
      Rect rectOfCard(String text, String type) => tester.getRect(
              find.ancestor(
                of: find.text(text),
                matching: find.byWidgetPredicate(
                  (w) => '${w.runtimeType}' == type,
                ),
              )
                  .first);
      final free = rectOfCard('Свободно 1 ч 10 мин', '_FreeTimeCard');
      final next = rectOfCard('Фокус-блок: демо трека', '_EventBlock');
      // Слот 70 мин в реальном масштабе оставлял после карточки 56px
      // пустоту (остаток слота); сжатый сегмент стыкуется с blockGap:
      // зазор = 10 (pack) + 3 (margin) ≈ 13px.
      final gap = next.top - free.bottom;
      expect(gap, lessThan(20.0),
          reason: 'free-слот 30–90 мин обязан подчиняться сжатию: после '
              'карточки сразу blockGap и следующее событие (было $gap — '
              'слот рисовался в реальном масштабе)');
    });

    testWidgets('итерация 6: день коммитится СРАЗУ на отпускании пальца '
        '(не после отката пружины)', (tester) async {
      await pumpView(tester);
      final s = stateOf(tester);
      final todayMid = _todayMid();
      final upIsNext = todayMid.weekday != DateTime.sunday;

      s.debugScrollToBoundary(bottom: !upIsNext ? false : true);
      await tester.pump(const Duration(milliseconds: 100));

      final dayBefore = s.debugViewedDay as DateTime;
      final dayBeforeMid =
          DateTime(dayBefore.year, dayBefore.month, dayBefore.day);
      final dy = upIsNext ? -10.0 : 10.0;
      final gesture = await tester.startGesture(const Offset(200, 500));
      for (var i = 0; i < 14; i++) {
        await gesture.moveBy(Offset(0, dy));
        await tester.pump(const Duration(milliseconds: 16));
      }
      // Отпускание пальца: коммит обязан произойти на onPointerUp, ДО
      // баллистики/отката пружины (ScrollEnd в fake_async не приходит —
      // раньше день «возвращался на место и только потом выезжал»).
      await gesture.up();
      await tester.pump(const Duration(milliseconds: 32));

      final expected = upIsNext
          ? dayBeforeMid.add(const Duration(days: 1))
          : dayBeforeMid.subtract(const Duration(days: 1));
      expect(s.debugViewedDay, expected,
          reason: 'день коммитится сразу на отпускании пальца — слайд '
              'стартует в тот же кадр, без ожидания ScrollEnd');
    });
  });

  group('Улучшение 3: сингл-пальцевый свайп вкладок коммитит вкладку', () {
    // Регрессия: onPointerUp вызывал _settleOverscrolledControllers на
    // КАЖДОМ отпускании; его постфрейм-снап animateTo(ближайшая страница)
    // убивал баллистику _TabSnapPhysics — коммит по порогу 60px умирал в
    // тот же кадр, свайп снова требовал пол-экрана (device-фидбек A15:
    // свайп 100px вкладку не менял). Сеттл остаётся только после пинча.
    dynamic stateOf(WidgetTester tester) =>
        tester.state(find.byType(LifeTimelineView));

    Future<void> pumpView(WidgetTester tester) async {
      tester.view.physicalSize = const Size(1080, 2340);
      tester.view.devicePixelRatio = 3.0;
      addTearDown(tester.view.reset);
      // Косметические overflow узкой тестовой раскладки не утверждаем:
      // проверяем только коммит вкладки (см. соседнюю группу).
      final previousHandler = FlutterError.onError;
      FlutterError.onError = (details) => FlutterError.dumpErrorToConsole(details);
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

    testWidgets('свайп 100px по порогу меняет вкладку', (tester) async {
      await pumpView(tester);
      final pageView = tester.widget<PageView>(find.byType(PageView).first);
      final pos = pageView.controller!.position;

      // Горизонтальный свайп посреди канвы. Гоча арены: горизонтальный
      // распознаватель пейджера принимает драг только после slop (~18px) и
      // теряет ходы, сделанные до решения арены, — свайп пальцем 140px
      // даёт ~100px отслеженных, уверенно выше порога 60 (свайп 100px —
      // на грани, ~52–66px отслеженных).
      final gesture = await tester.startGesture(const Offset(180, 300));
      for (var i = 0; i < 8; i++) {
        await gesture.moveBy(const Offset(-17, 0));
        await tester.pump(const Duration(milliseconds: 16));
      }
      await gesture.up();
      await tester.pumpAndSettle(const Duration(milliseconds: 100));

      expect(pos.pixels, pos.viewportDimension,
          reason: 'свайп коммитит соседнюю вкладку: сеттл-хук '
              'не обрывает баллистику физики пейджера');
    });
  });

  group('Улучшение 4: зоны коллизий на нитях группы, связи общих задач, '
      'шторка согласования', () {
    Future<void> pumpView(WidgetTester tester) async {
      tester.view.physicalSize = const Size(1080, 2340);
      tester.view.devicePixelRatio = 3.0;
      addTearDown(tester.view.reset);
      final previousHandler = FlutterError.onError;
      FlutterError.onError = (details) =>
          FlutterError.dumpErrorToConsole(details);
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

    /// Свайпы влево до страницы «Музыкальная группа» (узнаём её по трём
    /// нитям и связкам общих задач: репетиция на 3 нитях — 2 линии).
    /// Счёт — только по текущей странице: соседние страницы пейджера
    /// смонтированы и их пейнтеры попадают в глобальные finder'ы
    /// (pagePainters), а порядок страниц зависит от активности доменов
    /// (числа children; экспонирование добавляет копии и меняет его).
    Future<void> openBandPage(WidgetTester tester) async {
      bool onBand() =>
          pagePainters<ParticipantThreadPainter>(tester).length >= 3 &&
          pagePainters<ThreadLinksPainter>(tester)
              .any((p) => p.links.length >= 2);
      for (var swipe = 0; swipe < 3; swipe++) {
        if (onBand()) return;
        final gesture = await tester.startGesture(const Offset(180, 300));
        for (var i = 0; i < 9; i++) {
          await gesture.moveBy(const Offset(-17, 0));
          await tester.pump(const Duration(milliseconds: 16));
        }
        await gesture.up();
        // Баллистика свайпа вкладок: конечная серия pump вместо
        // pumpAndSettle (гоч: бесконечные источники кадров вешают сеттл).
        for (var k = 0; k < 14; k++) {
          await tester.pump(const Duration(milliseconds: 100));
        }
      }
      expect(onBand(), isTrue,
          reason: 'страница «Музыкальная группа» не открылась за 3 свайпа');
    }

    testWidgets('общая задача — пилюля на нити каждого участника + связка '
        'на «шеях» пилюль', (tester) async {
      await pumpView(tester);
      await openBandPage(tester);

      final n = DateTime.now();
      final today = DateTime(n.year, n.month, n.day);
      final rehearsal = TimeRange(
        start: today.add(const Duration(hours: 19)),
        end: today.add(const Duration(hours: 21, minutes: 30)),
      );
      final threadPainters = pagePainters<ParticipantThreadPainter>(tester);
      expect(threadPainters.length, 3,
          reason: 'в группе «Музыкальная группа» 3 нити');
      // Пилюля общей репетиции (participantIds: Оля, Лёв) — на нити КАЖДОГО
      // участника (device-фидбек «общие задачи — пилюли на нескольких
      // нитях»).
      for (final painter in threadPainters) {
        expect(
          painter.capsules.any((c) => c.$1 == rehearsal),
          isTrue,
          reason: 'репетиция видна на нити каждого из 3 участников',
        );
      }
      // Связка: тонкие линии на «шеях» пилюль между соседними нитями.
      final bandLinks = pagePainters<ThreadLinksPainter>(tester)
          .expand((p) => p.links)
          .where((l) => l.toX - l.fromX > 20)
          .toList();
      expect(bandLinks.length, 2,
          reason: 'репетиция на 3 нитях — 2 связки между соседними');
      expect(bandLinks.first.y, bandLinks.last.y,
          reason: 'обе связки на одной «шее» пилюль');
    });

    testWidgets('коллизия пилюль на нити: «!» + шторка согласования со '
        'всеми участниками', (tester) async {
      await pumpView(tester);
      await openBandPage(tester);

      // Зоны коллизий считаются из пилюль нитей: у выбранного (Дима) свои
      // пересечения (Обед∩Звонок∩Закупка), у Оли — Разбор записи ∩ общая
      // репетиция. Тапаем по целям по очереди, пока не откроется шторка
      // зоны репетиции (device-фидбек «в группе — согласование со всеми
      // участниками»).
      // Тап-цели — только ТЕКУЩЕЙ страницы: зоны семьи (тоже групповой
      // страницы) в дереве рядом (pageWidgets).
      final targets = pageWidgets<Positioned>(tester)
          .where((w) =>
              w.key is ValueKey<String> &&
              (w.key as ValueKey<String>).value
                  .startsWith('group-conflict-zone-'))
          .toList();
      final count = targets.length;
      expect(count, greaterThanOrEqualTo(1),
          reason: 'на странице группы есть тап-цели «!» зон коллизий');
      var openedRehearsalSheet = false;
      for (var i = 0; i < count && !openedRehearsalSheet; i++) {
        await tester.ensureVisible(find.byWidget(targets[i]));
        await tester.pump(const Duration(seconds: 1));
        await tester.tap(find.byWidget(targets[i]), warnIfMissed: false);
        await tester.pump(const Duration(milliseconds: 300));
        await tester.pump(const Duration(milliseconds: 300));
        // Ищем ИМЕННО зону Оли (её личное дело ∩ Репетиция): зоны Димы
        // тоже могут содержать репетицию (его Закупка пересекает её), но
        // не содержат дела Оли. Личное дело Оли лежит в домене
        // маскированной копией «Занят» (экспонирование): и на канве, и в
        // шторке - только маска; строка шторки = маска + владелец.
        if (find
            .textContaining('Занят • Личное время · Оля')
            .evaluate()
            .isNotEmpty) {
          openedRehearsalSheet = true;
        } else {
          // Не та зона: закрываем шторку Navigator.pop — тап по барьеру
          // в тесте не dismissing (closed: false в diag). Ждём
          // ФАКТИЧЕСКОГО закрытия, иначе тап по следующей цели попадает
          // в барьер закрывающейся шторки.
          tester.state<NavigatorState>(find.byType(Navigator).first).pop();
          for (var k = 0; k < 10 && find.text('Разрешить коллизию')
              .evaluate().isNotEmpty; k++) {
            await tester.pump(const Duration(milliseconds: 100));
          }
          // Шторка обязана закрыться до следующего тапа, иначе тап по
          // следующей цели попадает в барьер закрывающейся шторки (diag:
          // закрытие тапом по барьеру в тесте ненадёжно).
          expect(find.text('Разрешить коллизию').evaluate().isEmpty, isTrue);
        }
      }
      expect(openedRehearsalSheet, isTrue,
          reason: 'шторка зоны «личное дело Оли ∩ Репетиция группы» открылась');

      expect(find.text('Разрешить коллизию'), findsOneWidget);
      expect(find.textContaining('согласовать со всеми'), findsOneWidget,
          reason: 'в группе разведение нужно согласовать со всеми '
              'участниками');
      expect(find.textContaining('Занят • Личное время · Оля'), findsOneWidget,
          reason: 'шторка показывает, ЧТО пересекается - маской: личное дело '
              'Оли лежит в домене копией «Занят», названия в ней нет');
      // findsWidgets: «Репетиция группы» есть и в шторке, и на карточке
      // канвы (репетиция — событие Димы, выбранного участника).
      expect(find.textContaining('Репетиция группы'), findsWidgets,
          reason: 'вторая сторона коллизии — общая репетиция');
      // Варианты-заглушки те же.
      expect(find.text('Развести события'), findsOneWidget);
    });

    testWidgets('геометрия канвы не зависит от выделенной нити: пилюли и ось '
        'стоят одинаково при смене выбора (фидбек A15: «если выбрана соседняя '
        'линия, пилюли стоят другим образом»)', (tester) async {
      await pumpView(tester);
      await openBandPage(tester);

      List<ParticipantThreadPainter> painters() =>
          pagePainters<ParticipantThreadPainter>(tester);

      // Снимок УПАКОВАННОЙ геометрии: top пилюли каждого события
      // (layoutForRange — позиции цепочки упаковщика, а не сетки) + осевые
      // метки (границы нарисованных блоков с упакованными Y).
      List<String> geometrySnapshot() {
        final lines = <String>[];
        for (final p in painters()) {
          for (final c in p.capsules) {
            final top = p.mapper?.layoutForRange(c.$1).top;
            lines.add('${c.$1.start}:${(top ?? -1).toStringAsFixed(1)}');
          }
        }
        // Осевые метки — только ОСНОВНОЙ канвы: оверлей соседа (после свайпа
        // вкладок) рисует свой HoursPainter с неполным набором меток, который
        // исчезает при любой пересборке (в геометрию дня не входит).
        final hoursPainters = tester
            .widgetList<CustomPaint>(find.byWidgetPredicate(
                (w) => w is CustomPaint && w.painter is HoursPainter))
            .map((w) => w.painter as HoursPainter)
            .toList();
        final mainHours = hoursPainters.reduce((a, b) =>
            (a.boundaryLabels ?? const []).length >=
                    (b.boundaryLabels ?? const []).length
                ? a
                : b);
        for (final l in mainHours.boundaryLabels ?? const <({String text, double y})>[]) {
          lines.add('axis ${l.text}@${l.y.toStringAsFixed(1)}');
        }
        return lines;
      }

      final before = geometrySnapshot();
      expect(before, isNotEmpty);

      // Тестовый вход выделения (тап по аватару в шапке в тестах ненадёжен:
      // шапка поверх канвы, геометрия хрупкая). Вторая нить = Оля.
      final state = tester.state(find.byType(LifeTimelineView)) as dynamic;
      state.debugSetSelectedUser('user-olya');
      for (var k = 0; k < 5; k++) {
        await tester.pump(const Duration(milliseconds: 100));
      }

      // Выделение переехало: толстая busy-линия теперь у второй нити.
      expect(painters()[1].widthBusy, 9.0, reason: 'выделена вторая нить');
      expect(painters()[0].widthBusy, 5.0,
          reason: 'первая нить больше не выделена');

      // Геометрия — та же, что при выделенном Диме: ни пилюля, ни осевая
      // метка не сдвинулись.
      final after = geometrySnapshot();
      expect(after.length, before.length);
      for (var i = 0; i < before.length; i++) {
        expect(after[i], before[i],
            reason: 'геометрия сместилась при смене выделенной нити: $i '
                '(${before[i]} -> ${after[i]})');
      }
    });
  });

  group('Полировка 10: групповой вид = личный рендер (range-ключи, общие '
      'карточки, метки)', () {
    Future<void> pumpView(WidgetTester tester) async {
      tester.view.physicalSize = const Size(1080, 2340);
      tester.view.devicePixelRatio = 3.0;
      addTearDown(tester.view.reset);
      final previousHandler = FlutterError.onError;
      FlutterError.onError = (details) =>
          FlutterError.dumpErrorToConsole(details);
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

    /// Свайпы влево до страницы «Музыкальная группа» (3 нити + связки
    /// общих задач, см. соседнюю группу).
    Future<void> openBandPage(WidgetTester tester) async {
      // Страницу группы узнаём по ТРЁМ нитям (в семье их две) - почему
      // признака «>= 2 связки» мало, см. соседнюю группу.
      bool onBand() =>
          pagePainters<ParticipantThreadPainter>(tester).length >= 3 &&
          pagePainters<ThreadLinksPainter>(tester)
              .any((p) => p.links.length >= 2);
      for (var swipe = 0; swipe < 3; swipe++) {
        if (onBand()) return;
        final gesture = await tester.startGesture(const Offset(180, 300));
        for (var i = 0; i < 9; i++) {
          await gesture.moveBy(const Offset(-17, 0));
          await tester.pump(const Duration(milliseconds: 16));
        }
        await gesture.up();
        for (var k = 0; k < 14; k++) {
          await tester.pump(const Duration(milliseconds: 100));
        }
      }
      expect(onBand(), isTrue,
          reason: 'страница «Музыкальная группа» не открылась за 3 свайпа');
    }

    List<ParticipantThreadPainter> threadPainters(WidgetTester tester) =>
        pagePainters<ParticipantThreadPainter>(tester);

    testWidgets('равные старты (Звонок 15:00 / Сведение 15:00): у каждого '
        'события своя карточка и своя пилюля (range-ключи)', (tester) async {
      await pumpView(tester);
      await openBandPage(tester);

      final n = DateTime.now();
      final today = DateTime(n.year, n.month, n.day);
      final producer = TimeRange(
        start: today.add(const Duration(hours: 15)),
        end: today.add(const Duration(hours: 16, minutes: 20)),
      );
      final mastering = TimeRange(
        start: today.add(const Duration(hours: 15)),
        end: today.add(const Duration(hours: 16, minutes: 30)),
      );
      final painters = threadPainters(tester);
      // Раньше: один keyFor(event, 15:00) на оба события — одна запись
      // layoutOverrides, карточка звонка читала раскладку сведения (дыра),
      // растяжка пары писала в тот же ключ (пилюля «не по правилу сжатия»).
      // Range-ключи дают ДВЕ отдельные записи. Карточки всех нитей идут
      // одним столбцом (каноническая семантика): равные старты — сведение
      // вплотную под звонком, обе карточки видны, наезда нет (записи при
      // этом независимы). Читаем ОБЩУЮ карту раскладок (tail/pair-проходы
      // пишут в неё; порядок пейнтеров не гарантирует «first = Дима»).
      final state = tester.state(find.byType(LifeTimelineView)) as dynamic;
      final layouts = state.debugPillLayouts as Map<dynamic, dynamic>;
      final producerKey =
          TimelineCoordinateMapper.keyForRange(CompressOrigin.event, producer);
      final masteringKey =
          TimelineCoordinateMapper.keyForRange(CompressOrigin.event, mastering);
      expect(layouts.containsKey(producerKey), isTrue,
          reason: 'своя запись раскладки для звонка (range-ключ)');
      expect(layouts.containsKey(masteringKey), isTrue,
          reason: 'своя запись раскладки для сведения (range-ключ)');
      final producerL = layouts[producerKey]!;
      final masteringL = layouts[masteringKey]!;
      expect((masteringL.top as num).toDouble(),
          closeTo((producerL.top as num) + (producerL.height as num), 0.5),
          reason: 'равные старты — карточки одного столбца вплотную: обе '
              'видны, наезда нет (записи при этом независимы)');
      expect(painters, isNotEmpty);
      // Пилюля сведения: чужой парой (звонок ∩ закупка на нити Димы) НЕ
      // растягивается по верху. Хвост П7: сведение заканчивается в 16:30
      // позже звонка (16:20) — его низ строго ниже. В одном столбце
      // карточки равных стартов уже стоят вплотную (сведение под
      // звонком), поэтому низ сведения ниже низа звонка и без растяжки.
      expect(masteringL.pillTop, isNull,
          reason: 'пилюля сведения растянута парой сквозь участников');
      final masteringBottom =
          (masteringL.pillBottom ?? masteringL.pillBottomY) as num;
      final producerBottom =
          (producerL.pillBottom ?? producerL.pillBottomY) as num;
      expect(masteringBottom, greaterThan(producerBottom + 12.0),
          reason: 'П7: поздний конец — низ строго ниже (низ звонка '
              '$producerBottom, низ сведения $masteringBottom)');
    });

    testWidgets('общая задача — карточка на странице КАЖДОГО участника '
        '(не только владельца)', (tester) async {
      await pumpView(tester);
      await openBandPage(tester);

      // Репетиция (participantIds: Оля, Лёв) — карточка у владельца (Дима).
      expect(find.text('Репетиция группы'), findsWidgets);

      // Выделение Оли: карточка общей репетиции + её prep на ЕЁ странице.
      final state = tester.state(find.byType(LifeTimelineView)) as dynamic;
      state.debugSetSelectedUser('user-olya');
      for (var k = 0; k < 5; k++) {
        await tester.pump(const Duration(milliseconds: 100));
      }
      expect(find.text('Репетиция группы'), findsWidgets,
          reason: 'общее событие — карточка у каждого участника '
              '(device-фидбек)');
      expect(find.textContaining('Дорога в студию'), findsWidgets,
          reason: 'prep-буфер общего события тоже на странице участника');
      // Каноническая семантика (26.12.2026): задачи домена видны ВСЕМ
      // участникам полной карточкой, выделение нити их не фильтрует —
      // «Звонок с продюсером» (личное дело Димы в этом домене) читается и
      // на странице Оли. Маскировка — только у экспонированных копий.
      expect(find.text('Звонок с продюсером'), findsWidgets,
          reason: 'задача домена другого участника видна полной карточкой '
              'без выделения его нити');
    });

    testWidgets('метки времени колонки не дублируются и не наезжают '
        '(pillLabelLayout как на личной)', (tester) async {
      await pumpView(tester);
      await openBandPage(tester);

      final hoursPainters = tester
          .widgetList<CustomPaint>(find.byWidgetPredicate(
              (w) => w is CustomPaint && w.painter is HoursPainter))
          .map((w) => w.painter as HoursPainter)
          .toList();
      final main = hoursPainters.reduce((a, b) =>
          (a.boundaryLabels ?? const []).length >=
                  (b.boundaryLabels ?? const []).length
              ? a
              : b);
      final labels = main.boundaryLabels ?? const [];
      expect(labels.length, greaterThanOrEqualTo(10),
          reason: 'метки дня присутствуют');
      for (var i = 0; i < labels.length; i++) {
        for (var j = i + 1; j < labels.length; j++) {
          final a = labels[i];
          final b = labels[j];
          if ((a.y - b.y).abs() < 12) {
            expect(a.text, isNot(b.text),
                reason: 'дубль текста «${a.text}» в пороге 12px '
                    '(${a.y}/${b.y}) — дедуп не сработал');
          }
        }
      }
      // Любые две метки (в т.ч. разные тексты — осевые схлопнувшихся зон
      // 18:45@740/19:00@744, device-фидбек) не наезжают друг на друга.
      for (var i = 0; i < labels.length; i++) {
        for (var j = i + 1; j < labels.length; j++) {
          final a = labels[i];
          final b = labels[j];
          expect((a.y - b.y).abs(), greaterThanOrEqualTo(12 - 0.01),
              reason: 'метки «${a.text}»@${a.y} и «${b.text}»@${b.y} '
                  'наезжают друг на друга');
        }
      }
    });
  });

  group('фидбек A15: пилюли только за рассматриваемый день, сон на цепочке '
      'упаковки', () {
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

    /// Свайпы влево до страницы «Семья» (2 нити): на ней — подсон
    /// «07:30–08:00» после йоги, на котором воспроизводился наезд.
    /// Счёт — только по текущей странице (pagePainters): нити соседней
    /// страницы в дереве рядом.
    Future<void> openFamilyPage(WidgetTester tester) async {
      bool hasFamily() =>
          pagePainters<ParticipantThreadPainter>(tester).length == 2;
      for (var swipe = 0; swipe < 4; swipe++) {
        if (hasFamily()) return;
        final gesture = await tester.startGesture(const Offset(180, 300));
        for (var i = 0; i < 9; i++) {
          await gesture.moveBy(const Offset(-17, 0));
          await tester.pump(const Duration(milliseconds: 16));
        }
        await gesture.up();
        for (var k = 0; k < 14; k++) {
          await tester.pump(const Duration(milliseconds: 100));
        }
      }
      expect(hasFamily(), isTrue,
          reason: 'страница «Семья» (2 нити) не открылась за 4 свайпа');
    }

    List<ParticipantThreadPainter> threadPainters(WidgetTester tester) =>
        pagePainters<ParticipantThreadPainter>(tester);

    testWidgets('пилюля события соседнего дня не рисуется на канве дня',
        (tester) async {
      await pumpView(tester);
      await openFamilyPage(tester);

      // Вторник: окно резолвера (день −4ч..+28ч) шире суток, и без фильтра
      // дня понедельникская репетиция рисовалась пилюлей на y≈0 поверх сна
      // (device-фидбек «пилюли неконтролируемо болтаются, положение пилюль
      // не соответствует карточкам»).
      final n = DateTime.now();
      final monday = DateTime(n.year, n.month, n.day)
          .subtract(Duration(days: n.weekday - 1));
      final tuesday = monday.add(const Duration(days: 1));
      final state = tester.state(find.byType(LifeTimelineView)) as dynamic;
      state.debugSetViewedDay(tuesday);
      for (var k = 0; k < 6; k++) {
        await tester.pump(const Duration(milliseconds: 100));
      }

      final dayStart = DateTime(tuesday.year, tuesday.month, tuesday.day);
      final dayEnd = dayStart.add(const Duration(hours: 24));
      for (final painter in threadPainters(tester)) {
        for (final (range, _, _, _) in painter.capsules) {
          expect(
            !range.end.isBefore(dayStart) && !range.start.isAfter(dayEnd),
            isTrue,
            reason: 'капсула ${range.start}-${range.end} вне рассматриваемого '
                'дня не должна рисоваться на нити',
          );
        }
      }
    });

    testWidgets('карточка сна стоит на цепочке упаковки и не наезжает на '
        'free-карточки', (tester) async {
      await pumpView(tester);
      await openFamilyPage(tester);

      final n = DateTime.now();
      final monday = DateTime(n.year, n.month, n.day)
          .subtract(Duration(days: n.weekday - 1));
      final tuesday = monday.add(const Duration(days: 1));
      final state = tester.state(find.byType(LifeTimelineView)) as dynamic;
      state.debugSetViewedDay(tuesday);
      for (var k = 0; k < 6; k++) {
        await tester.pump(const Duration(milliseconds: 100));
      }

      // Прямоугольники подписей карточек (подпись внутри карточки, у
      // _SleepZoneBlock и free-карточек паддинг ≥ 6px, поэтому учитываем
      // запас 8px).
      Rect textRect(String of, int i) {
        final r = tester.getRect(find.textContaining(of).at(i));
        return r.inflate(8);
      }

      final sleepRects = <Rect>[];
      final sleepCount = find.textContaining('Сон ·').evaluate().length;
      expect(sleepCount, greaterThanOrEqualTo(1),
          reason: 'в Сжатом у дня есть тапабельные блоки сна');
      for (var i = 0; i < sleepCount; i++) {
        sleepRects.add(textRect('Сон ·', i));
      }
      final freeRects = <Rect>[];
      for (final pattern in ['Все свободны', 'Свободно']) {
        final count = find.textContaining(pattern).evaluate().length;
        for (var i = 0; i < count; i++) {
          freeRects.add(textRect(pattern, i));
        }
      }
      expect(freeRects, isNotEmpty, reason: 'на вторнике есть free-карточки');
      // Прежде карточка сна стояла на СЕТОЧНОЙ позиции, а соседние карточки
      // — на УПАКОВАННЫХ (курсор): «Сон 30 мин (07:30–08:00)» ложилась
      // поверх «Все свободны 3 ч 30 мин» (device-фидбек «карточки
      // накладываются друг на друга»). Сон — полноправный блок цепочки
      // упаковки: наложений быть не должно.
      for (final s in sleepRects) {
        for (final f in freeRects) {
          expect(
            s.overlaps(f),
            isFalse,
            reason: 'карточка сна $s наезжает на свободную карточку $f',
          );
        }
      }
    });
  });

  group('Полировка 11: фидбек A15 (нить по контент, отступ нитей, '
      'порядок меток)', () {
    Future<void> pumpView(WidgetTester tester) async {
      tester.view.physicalSize = const Size(1080, 2340);
      tester.view.devicePixelRatio = 3.0;
      addTearDown(tester.view.reset);
      final previousHandler = FlutterError.onError;
      FlutterError.onError = (details) =>
          FlutterError.dumpErrorToConsole(details);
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

    /// Свайпы влево до страницы «Музыкальная группа» (по трём нитям и
    /// связкам общих задач — см. соседнюю группу; счёт только по текущей
    /// странице — pagePainters).
    Future<void> openBandPage(WidgetTester tester) async {
      bool onBand() =>
          pagePainters<ParticipantThreadPainter>(tester).length >= 3 &&
          pagePainters<ThreadLinksPainter>(tester)
              .any((p) => p.links.length >= 2);
      for (var swipe = 0; swipe < 3; swipe++) {
        if (onBand()) return;
        final gesture = await tester.startGesture(const Offset(180, 300));
        for (var i = 0; i < 9; i++) {
          await gesture.moveBy(const Offset(-17, 0));
          await tester.pump(const Duration(milliseconds: 16));
        }
        await gesture.up();
        for (var k = 0; k < 14; k++) {
          await tester.pump(const Duration(milliseconds: 100));
        }
      }
      expect(onBand(), isTrue,
          reason: 'страница «Музыкальная группа» не открылась за 3 свайпа');
    }

    List<ParticipantThreadPainter> threadPainters(WidgetTester tester) =>
        pagePainters<ParticipantThreadPainter>(tester);

    testWidgets('крайняя нить группы — на отступе личной пилюли '
        '(фидбек A15: «крайняя левая линия группы на том же отступе '
        'от края, что личная»)', (tester) async {
      await pumpView(tester);
      await openBandPage(tester);

      // Колонки нитей: Positioned.left по порядку участников.
      final lefts = <double>[];
      for (final p in threadPainters(tester)) {
        final positioned = tester.widget<Positioned>(find.ancestor(
          of: find.byWidget(
            tester.widgetList<CustomPaint>(find.byWidgetPredicate(
                    (w) => w is CustomPaint && w.painter == p))
                .first,
          ),
          matching: find.byWidgetPredicate(
              (w) => w is Positioned && w.left != null),
        ).first);
        lefts.add(positioned.left!);
      }
      expect(lefts, isNotEmpty);
      lefts.sort();
      // Центр крайней нити = axisX → левый край её ПИЛЮЛИ внутри колонки:
      // left + trackColumnWidth/2 − pillWidth/2 = axisX − pillWidth/2 = 43 —
      // ровно как левый край личной пилюли (axisX − pillWidth/2).
      expect(lefts.first,
          closeTo(TimelineGeometry.axisX - TimelineGeometry.trackColumnWidth / 2,
              0.5));
      // Колонки идут с шагом trackColumnWidth (сетка нитей не разъехалась).
      for (var i = 1; i < lefts.length; i++) {
        expect(lefts[i] - lefts[i - 1],
            closeTo(TimelineGeometry.trackColumnWidth, 0.5));
      }
    });

    testWidgets('нить группы обрезана по контентному низу дня '
        '(фидбек A15: «нити группы не должны уходить ниже карточек»)',
        (tester) async {
      await pumpView(tester);
      await openBandPage(tester);

      final painters = threadPainters(tester);
      expect(painters, isNotEmpty);
      for (final p in painters) {
        expect(p.threadBottom, isNotNull,
            reason: 'в демо-дне есть контент — нить обязана получить клип');
        expect(p.threadBottom!, lessThanOrEqualTo(p.mapper!.heightForRange()));
        // Клип покрывает весь контент нити (низ последней карточки).
        var maxBottom = 0.0;
        for (final c in p.capsules) {
          final l = p.mapper!.layoutForRange(c.$1);
          maxBottom = math.max(maxBottom, l.top + l.height);
        }
        expect(p.threadBottom!, greaterThanOrEqualTo(maxBottom - 0.5),
            reason: 'клип нити не должен резать контент');
      }
    });

    testWidgets('метки времени личной канвы в хронологическом порядке по Y '
        '(фидбек A15: «порядок меток нарушен: 18:45 после 19:00»)',
        (tester) async {
      await pumpView(tester); // личная страница, Сжатый по умолчанию
      // Якорь на СЕГОДНЯ: богатый данными день — только он (isToday):
      // спортзал, цепочка коллизий «Обед ∩ Звонок ∩ Закупка» и репетиция
      // с prep-буфером (растяжка пилюли ужина — исходный баг «18:45 после
      // 19:00»). Якорь «вторник» работал, только пока today WAS вторник:
      // в любой другой день недели на вторнике остаются 2 события
      // (Фокус-блок, Ужин) — 4 пилюльные метки вместо 8.
      final n = DateTime.now();
      final today = DateTime(n.year, n.month, n.day);
      final state = tester.state(find.byType(LifeTimelineView)) as dynamic;
      state.debugSetViewedDay(today);
      for (var k = 0; k < 6; k++) {
        await tester.pump(const Duration(milliseconds: 100));
      }

      // Осевые метки (HoursPainter.boundaryLabels) + пилюльные
      // (LifeAxisPainter.timeLabels) личной канвы: в хронологическом
      // порядке их Y обязаны не убывать. Раньше осевая метка КОНЦА
      // события брала низ растянутой в зоне коллизии пилюли (ужин
      // ∩ prep репетиции) и уезжала ниже метки старта следующего.
      // Инвариант БЕЗ сортировки: оба списка строятся из хронологических
      // последовательностей моментов — Y обязаны не убывать в исходном
      // порядке. Осевые метки, момент которых покрыт пилюльной меткой,
      // легитимно подавлены (текст-дедуп) — их может быть мало; порядок
      // проверяем и в метках пилюль (LifeAxisPainter.timeLabels): именно
      // они наследуют позиции растянутых пилюль.
      final labels = <({String text, double y})>[];
      for (final w in tester.widgetList<CustomPaint>(
          find.byWidgetPredicate(
              (w) => w is CustomPaint && w.painter is HoursPainter))) {
        if (w.painter is HoursPainter) {
          labels.addAll((w.painter as HoursPainter).boundaryLabels);
        }
      }
      expect(labels, isNotEmpty,
          reason: 'в демо-дне есть осевые метки');
      final pillLabels = <({String text, double y})>[];
      for (final w in tester.widgetList<CustomPaint>(
          find.byWidgetPredicate(
              (w) => w is CustomPaint && w.painter is LifeAxisPainter))) {
        final tl = (w.painter as LifeAxisPainter).timeLabels;
        if (tl != null) pillLabels.addAll(tl);
      }
      expect(pillLabels.length, greaterThanOrEqualTo(8),
          reason: 'в демо-дне есть события с пилюльными метками');
      for (final list in [labels, pillLabels]) {
        for (var i = 1; i < list.length; i++) {
          expect(list[i].y, greaterThanOrEqualTo(list[i - 1].y - 0.5),
              reason: '${list[i - 1].text}@${list[i - 1].y.toStringAsFixed(1)} '
                  'должно быть не ниже '
                  '${list[i].text}@${list[i].y.toStringAsFixed(1)} '
                  '(метки хронологичны, порядок Y нарушен)');
        }
      }
    });

    testWidgets('метки времени колонки группы в хронологическом порядке '
        'по Y (фидбек A15: личная + группа)', (tester) async {
      await pumpView(tester);
      await openBandPage(tester);
      // «Сегодня» — по той же причине, что в личном тесте выше (богатый
      // isToday-день), а не фиксированный будний день.
      final n = DateTime.now();
      final today = DateTime(n.year, n.month, n.day);
      final state = tester.state(find.byType(LifeTimelineView)) as dynamic;
      state.debugSetViewedDay(today);
      for (var k = 0; k < 6; k++) {
        await tester.pump(const Duration(milliseconds: 100));
      }

      // Основной HoursPainter канвы: оверлей соседа (после свайпа вкладок)
      // рисует свой с неполным набором меток (гоч §8).
      final hoursPainters = tester
          .widgetList<CustomPaint>(find.byWidgetPredicate(
              (w) => w is CustomPaint && w.painter is HoursPainter))
          .map((w) => w.painter as HoursPainter)
          .toList();
      final mainHours = hoursPainters.reduce((a, b) =>
          a.boundaryLabels.length >= b.boundaryLabels.length ? a : b);
      // Инвариант БЕЗ сортировки: метки приходят в хронологическом порядке
      // моментов, Y обязаны не убывать (дубли «00:00» делают сортировку по
      // тексту неоднозначной — см. личный тест выше).
      for (var i = 1; i < mainHours.boundaryLabels.length; i++) {
        expect(mainHours.boundaryLabels[i].y,
            greaterThanOrEqualTo(mainHours.boundaryLabels[i - 1].y - 0.5),
            reason: '${mainHours.boundaryLabels[i - 1].text}@'
                '${mainHours.boundaryLabels[i - 1].y.toStringAsFixed(1)} '
                'должно быть не ниже '
                '${mainHours.boundaryLabels[i].text}@'
                '${mainHours.boundaryLabels[i].y.toStringAsFixed(1)}');
      }
    });
  });


group('Полировка 13: групповой Сжатый = личные правила (masked-коллизия, '
    '«Занят»-карточки со временем)', () {
  Future<void> pumpView(WidgetTester tester) async {
    tester.view.physicalSize = const Size(1080, 2340);
    tester.view.devicePixelRatio = 3.0;
    addTearDown(tester.view.reset);
    final previousHandler = FlutterError.onError;
    FlutterError.onError = (details) =>
        FlutterError.dumpErrorToConsole(details);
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

  /// Свайпы влево до страницы «Музыкальная группа». Детект — по ТРЁМ
  /// нитям ТЕКУЩЕЙ страницы (pagePainters): пейнтер связок есть и у семьи
  /// («Обед с Аней», «Семейный ужин»), а порядок страниц зависит от
  /// активности доменов (числа children; после #112 семья первая) —
  /// детект по факту пейнтера связок останавливался на семье, где ужин
  /// Димы — СВОЙ (полный, не masked), и ассерты серой пилюли падали.
  Future<void> openBandPage(WidgetTester tester) async {
    bool onBand() =>
        pagePainters<ParticipantThreadPainter>(tester).length >= 3;
    for (var swipe = 0; swipe < 3; swipe++) {
      if (onBand()) return;
      final gesture = await tester.startGesture(const Offset(180, 300));
      for (var i = 0; i < 9; i++) {
        await gesture.moveBy(const Offset(-17, 0));
        await tester.pump(const Duration(milliseconds: 16));
      }
      await gesture.up();
      for (var k = 0; k < 14; k++) {
        await tester.pump(const Duration(milliseconds: 100));
      }
    }
    expect(onBand(), isTrue,
        reason: 'страница «Музыкальная группа» не открылась за 3 свайпа');
  }

  List<ParticipantThreadPainter> threadPainters(WidgetTester tester) =>
      pagePainters<ParticipantThreadPainter>(tester);

  /// Прямоугольник ПЕРВОГО элемента finder'а на ТЕКУЩЕЙ странице пейджера:
  /// соседние страницы смонтированы, и глобальный `.first` приводит к
  /// карточке соседней страницы (prep «Дорога в студию» есть и на «Лично»).
  Rect pageRectOf(WidgetTester tester, Finder finder) {
    final viewportW =
        tester.view.physicalSize.width / tester.view.devicePixelRatio;
    for (final el in finder.evaluate()) {
      final box = el.renderObject;
      if (box is RenderBox && box.hasSize) {
        final left = box.localToGlobal(Offset.zero).dx;
        if (left > -0.5 && left < viewportW - 0.5) {
          return box.localToGlobal(Offset.zero) & box.size;
        }
      }
    }
    fail('на текущей странице нет элемента $finder');
  }

  testWidgets('коллизия «серая пилюля ∩ prep» на своей нити рендерится '
      'как в личном: время-истинные пилюли + зона prep-ширины '
      '(фидбек: «в Сжатом отображаются раздельно, хотя должны как в '
      'личном режиме»)', (tester) async {
    await pumpView(tester);
    await openBandPage(tester);
    final state = tester.state(find.byType(LifeTimelineView)) as dynamic;
    state.debugSetSelectedUser('me');
    for (var k = 0; k < 5; k++) {
      await tester.pump(const Duration(milliseconds: 100));
    }

    final day = _todayMid();
    final dinnerKey = TimelineCoordinateMapper.keyForRange(
      CompressOrigin.event,
      TimeRange(
        start: day.add(const Duration(hours: 17, minutes: 30)),
        end: day.add(const Duration(hours: 18, minutes: 45)),
      ),
    );
    final rehearsalKey = TimelineCoordinateMapper.keyForRange(
      CompressOrigin.event,
      TimeRange(
        start: day.add(const Duration(hours: 19)),
        end: day.add(const Duration(hours: 21, minutes: 30)),
      ),
    );
    // Нить Димы: капсулы содержат его «Семейный ужин» (на странице группы
    // он серый/masked — домен «Семья» не прилинкован к группе).
    final dimaPainter = threadPainters(tester).firstWhere(
      (p) => p.capsules.any((c) => c.$4 == dinnerKey),
      orElse: () => fail('нить Димы не найдена'),
    );
    // В группе «Семейный ужин» masked — приватность не тронута.
    final dinnerCapsule =
        dimaPainter.capsules.firstWhere((c) => c.$4 == dinnerKey);
    expect(dinnerCapsule.$3, isTrue, reason: 'ужин чужого домена masked');

    // 1) Время-истинная пилюля ужина: низ = yFor(18:45), честный транзиент
    //    (П16: растяжек нет, стопка время-истинна на КАЖДОЙ нити).
    final dinnerLayout = dimaPainter.mapper?.layoutForRange(
      TimeRange(
        start: day.add(const Duration(hours: 17, minutes: 30)),
        end: day.add(const Duration(hours: 18, minutes: 45)),
      ),
    );
    expect(dinnerLayout, isNotNull);
    expect(dinnerLayout!.pillBottom, isNotNull,
        reason: 'пилюля ужина не время-истинна: низ должен быть yFor(18:45)');
    expect(dinnerLayout.pillTimeTrue, isTrue,
        reason: 'пилюля ужина время-истинна (низ ниже компактной карточки)');

    // 2) Зона prep-коллизии живёт на нити Димы (prep «Дорога в студию»).
    final zone = dimaPainter.collisionZones.firstWhere(
      (z) => z.pillKeys.contains(rehearsalKey),
      orElse: () => fail('зоны «ужин ∩ Дорога в студию» нет на нити Димы'),
    );
    expect(zone.width, TimelineGeometry.prepPillWidth,
        reason: 'prep-коллизия — зона ширины prep-пилюли');
    // 3) Синхронность: prep-пилюля репетиции время-истинна и на ЧУЖОЙ
    //    нити (геометрия в общей карте — Д/О/Л головки/хвосты одно время).
    final rehearsalLayout = dimaPainter.mapper?.layoutForRange(
      TimeRange(
        start: day.add(const Duration(hours: 19)),
        end: day.add(const Duration(hours: 21, minutes: 30)),
      ),
    );
    expect(rehearsalLayout!.prepPillTop, isNotNull,
        reason: 'prep-пилюля время-истинна');
    expect(zone.top, closeTo(rehearsalLayout.prepPillTop!, 0.5),
        reason: 'верх зоны = верх prep-пилюли («18:20»)');
    expect(zone.bottom, closeTo(dinnerLayout.pillBottom!, 0.5),
        reason: 'низ зоны = низ серой пилюли («18:45»)');
    // 4) Стопка «серая → prep → красная» (семантика «А», как в личном
    //    дне): карточки всех нитей идут одним столбцом, репетиция САМА
    //    пересекается с разбором — между карточкой «Занят · Личное
    //    время» (18:00–19:30) и prep-карточкой стандартный зазор blockGap
    //    (коллизию показывают пилюли и зоны, а не растяжка карточек).
    //    Ужин при этом вплотную над разбором: обе карточки видны, наезда
    //    нет.
    final layouts = (tester.state(find.byType(LifeTimelineView)) as dynamic)
        .debugPillLayouts as Map<dynamic, dynamic>;
    final breakdownLayout = layouts[TimelineCoordinateMapper.keyForRange(
      CompressOrigin.event,
      TimeRange(
        start: day.add(const Duration(hours: 18)),
        end: day.add(const Duration(hours: 19, minutes: 30)),
      ),
    )];
    expect(breakdownLayout, isNotNull,
        reason: 'карточка «Занят · Личное время» в общей карте');
    expect(rehearsalLayout.prepTop,
        closeTo(
            breakdownLayout.top +
                breakdownLayout.height +
                TimelineBlockMetrics.blockGap,
            0.5),
        reason: 'prep-карточка через blockGap ПОД карточкой «Занят · '
            'Личное время» (стопка «А», как в личном дне)');
    expect(breakdownLayout.top, closeTo(dinnerLayout.bottom, 0.5),
        reason: 'ужин и разбор пересекаются — карточки столбца вплотную, '
            'наезда нет');
    // Серая пилюля тянется до низа зоны (стык S + 12): пересечение с
    // prep-пилюлей остаётся честным и после раздвижки. Прежний инвариант
    // «выступ не глубже 24px» действовал только без растяжки.
    expect(dinnerLayout.pillBottom!,
        closeTo(rehearsalLayout.prepTop! + 12, 0.5),
        reason: 'серая пилюля доходит до низа зоны (S+12)');
    // Зона симметрична вокруг СТЫКА prep-карточки с карточкой над ней
    // (инвариант «граница == центр» — стык теперь под карточкой Оли).
    expect((zone.top + zone.bottom) / 2,
        closeTo(rehearsalLayout.prepTop!, 0.5),
        reason: 'центр зоны = стыку карточек «Занят»/prep');
    expect(
        dinnerLayout.pillBottom! - dinnerLayout.top - dinnerLayout.height,
        closeTo(zone.bottom - dinnerLayout.bottom, 0.5),
        reason: 'выступ серой пилюли ниже карточки = низ зоны');
    expect(rehearsalLayout.prepPillTop,
        closeTo(rehearsalLayout.prepTop! - 12, 0.5),
        reason: 'prep-пилюля начинается на 12px выше стыка (верх линзы); '
            'старый ассерт «prep-пилюля = prep-карточка» давал хвост 14px '
            '(фидбек «prep пилюля стала слишком короткой»)');
  });

  testWidgets('prep-стопка «Разбор записи ∩ Репетиция» (события '
      'пересекаются): головка честна, серая пилюля заходит в красную на 24px '
      '(стандартная линза), prep-пилюля целиком в зонном цвете, карточки '
      'одним столбцом, метки всех транзиентов', (tester) async {
    await pumpView(tester);
    await openBandPage(tester);

    final day = _todayMid();
    final breakdownRange = TimeRange(
      start: day.add(const Duration(hours: 18)),
      end: day.add(const Duration(hours: 19, minutes: 30)),
    );
    final rehearsalRange = TimeRange(
      start: day.add(const Duration(hours: 19)),
      end: day.add(const Duration(hours: 21, minutes: 30)),
    );
    final breakdownKey = TimelineCoordinateMapper.keyForRange(
      CompressOrigin.event,
      breakdownRange,
    );
    final painters = pagePainters<ParticipantThreadPainter>(tester);
    // Нить Оли: у неё «Разбор записи» 18:00–19:30, пересекающийся с общей
    // репетицией 19:00–21:30 (prep 18:20–19:00).
    final olya = painters.firstWhere(
      (p) => p.capsules.any((c) => c.$4 == breakdownKey),
      orElse: () => fail('нить с «Разбор записи» не найдена'),
    );
    final b = olya.mapper!.layoutForRange(breakdownRange);
    final r = olya.mapper!.layoutForRange(rehearsalRange);

    // 1) Головка репетиции честна по времени: 19:00, не тянется вверх
    //    (совпадает с головками на соседних нитях).
    expect(r.pillTop, isNull,
        reason: 'головка репетиции с prep-буфером всегда честна');
    expect(r.top, closeTo(r.pillTopY, 0.5),
        reason: 'красная карточка = вся красная пилюля (от головки)');
    // 2) Серая пилюля продолжается вниз ВНУТРЬ красной на 24px — линза
    //    пересечения выглядит как стандартная одинарная коллизия.
    expect(b.pillBottom, isNotNull,
        reason: 'серая пилюля растянута вниз в красную');
    expect(b.pillBottom!, closeTo(r.pillTopY + 24, 0.5),
        reason: 'заход серой пилюли в красную = 24px (стандартная линза)');
    // 3) Линза-коллизия: зона ровно [головка, головка+24], ширина пилюли.
    final lens = olya.collisionZones.firstWhere(
      (z) =>
          z.pillKeys.contains(breakdownKey) &&
          (z.top - r.pillTopY).abs() < 0.5,
      orElse: () => fail('линзы «Разбор ∩ Репетиция» нет'),
    );
    expect(lens.width, TimelineGeometry.pillWidth,
        reason: 'линза пересечения — ширина обычной коллизии');
    // 4) Prep-зона: вся prep-пилюля целиком, ширины prep-капсулы.
    final prepZone = olya.collisionZones.firstWhere(
      (z) =>
          z.pillKeys.contains(breakdownKey) && z.width ==
              TimelineGeometry.prepPillWidth,
      orElse: () => fail('prep-зоны (вся prep-пилюля в зонном цвете) нет'),
    );
    expect(prepZone.top, closeTo(r.prepTop!, 0.5));
    expect(prepZone.bottom, closeTo(r.prepTop! + r.prepHeight!, 0.5));
    // 5) Один столбец (каноническая семантика): карточки всех нитей
    //    делят правую панель — ужин, разбор и репетиция с prep упакованы
    //    последовательно, как события личного дня. Стопка «А» (репетиция
    //    сама пересекается с разбором): prep-карточка через blockGap над
    //    красной карточкой.
    expect(r.top - (r.prepTop! + r.prepHeight!),
        closeTo(TimelineBlockMetrics.blockGap, 0.5),
        reason: 'стопка «А»: prep-карточка через blockGap над красной');
    expect(b.top, lessThan(r.top),
        reason: 'карточка разбора в столбце стоит выше красной');
    // 6) Порядок в столбце (хронология стартов): ужин (17:30) — выше,
    //    разбор (18:00) — ниже, вплотную под ужином (пересекаются по
    //    времени); головки пилюль при этом время-истинны на своих нитях.
    final dinnerRange = TimeRange(
      start: day.add(const Duration(hours: 17, minutes: 30)),
      end: day.add(const Duration(hours: 18, minutes: 45)),
    );
    final dinnerKey = TimelineCoordinateMapper.keyForRange(
      CompressOrigin.event,
      dinnerRange,
    );
    final dima = painters.firstWhere(
      (p) => p.capsules.any((c) => c.$4 == dinnerKey),
      orElse: () => fail('нить Димы с «Семейным ужином» не найдена'),
    );
    final dinnerL = dima.mapper!.layoutForRange(dinnerRange)!;
    expect(b.top, greaterThan(dinnerL.pillTopY),
        reason: 'ужин (17:30) начинается выше разбора (18:00)');
    expect(b.top, closeTo(dinnerL.top + dinnerL.height, 0.5),
        reason: 'карточка разбора вплотную под карточкой ужина: обе видны '
            'в одном столбце, наезда нет');
    // Стопка: карточка разбора остаётся минимальной в 2 строки (56px),
    // prep-карточка репетиции — через blockGap под ней, пилюля (стопка
    // «А») продолжается ниже карточки.
    expect(b.height, greaterThanOrEqualTo(TimelineBlockMetrics.minCardHeight),
        reason: 'карточка НЕ сжимается — минимум 2 строки (П19)');
    expect(b.top + b.height,
        closeTo(r.prepTop! - TimelineBlockMetrics.blockGap, 0.5),
        reason: 'низ карточки ${b.top + b.height} через blockGap над '
            'prep-карточкой ${r.prepTop} — наезда нет');
    // Весь столбец: ужин → (вплотную) разбор → (blockGap) prep.
    expect(r.prepTop!,
        closeTo(dinnerL.bottom + b.height + TimelineBlockMetrics.blockGap, 0.5),
        reason: 'столбец: ужин, разбор вплотную, prep через blockGap');
    expect(b.pillBottom!, greaterThan(b.top + b.height),
        reason: 'пилюля продолжается ниже карточки: размер несёт '
            'пилюля на нити');
    // 7) Метки оси — КАЖДЫЙ транзиент: 18:00, 18:20 (верх prep), 19:00,
    //    19:30 (низ серой), 21:30; колонка монотонна по Y.
    final hoursPainters = tester
        .widgetList<CustomPaint>(find.byWidgetPredicate(
            (w) => w is CustomPaint && w.painter is HoursPainter))
        .map((p) => p.painter as HoursPainter)
        .toList();
    expect(hoursPainters, isNotEmpty);
    // Основной HoursPainter (макс. число boundaryLabels): оверлей соседа
    // после свайпа вкладок добавляет неполный набор (гоч §8).
    final main = hoursPainters.reduce((a, b2) =>
        a.boundaryLabels.length >= b2.boundaryLabels.length ? a : b2);
    final texts = [for (final l in main.boundaryLabels) l.text];
    for (final t in ['18:00', '18:20', '19:00', '19:30', '21:30']) {
      expect(texts, contains(t),
          reason: 'метка транзиента $t в колонке времени');
    }
    var prevY = double.negativeInfinity;
    for (final l in main.boundaryLabels) {
      expect(l.y, greaterThanOrEqualTo(prevY - 0.5),
          reason: 'колонка меток монотонна по Y (${l.text}@${l.y})');
      prevY = l.y;
    }
  });

  testWidgets('П19: карточка «Занят · Личное время» упирается в '
      'prep-карточку «Дорога в студию» ВПЛОТНУЮ, без наезда (фидбек '
      'сборки 34 с A15)', (tester) async {
    await pumpView(tester);
    await openBandPage(tester);
    // Карточки видны для ВСЕХ нитей (каноническая семантика); выделение
    // Оли оставлено как в исходном сценарии (вид Оли).
    final state = tester.state(find.byType(LifeTimelineView)) as dynamic;
    state.debugSetSelectedUser('user-olya');
    for (var k = 0; k < 6; k++) {
      await tester.pump(const Duration(milliseconds: 100));
    }
    // Prep-карточек на странице две (спортзал Димы и репетиция видны
    // одновременно), а «Дорога в студию» есть и на соседней «Лично» —
    // берём репетиционную на ТЕКУЩЕЙ странице.
    final prepRect = pageRectOf(
      tester,
      find.ancestor(
        of: find.textContaining('Дорога в студию'),
        matching: find.byWidgetPredicate(
            (w) => w.runtimeType.toString() == '_PrepCard'),
      ),
    );
    // Карточка в 2 строки — строка времени на месте (раздвижка, не сжатие).
    expect(find.text('18:00–19:30'), findsWidgets,
        reason: 'карточка «Занят · Личное время» показывает интервал '
            '(минимум 2 строки, П19)');
    // Карточки — только ТЕКУЩЕЙ страницы (соседняя смонтирована и её
    // карточки попадают в глобальные finder'ы).
    final viewportW =
        tester.view.physicalSize.width / tester.view.devicePixelRatio;
    bool inPage(Element el) {
      final box = el.renderObject;
      if (box is! RenderBox || !box.hasSize) return false;
      final left = box.localToGlobal(Offset.zero).dx;
      return left > -0.5 && left < viewportW - 0.5;
    }

    final cardRects = tester
        .elementList(find.byWidgetPredicate((w) =>
            w.runtimeType.toString() == '_MaskedEventCard' ||
            w.runtimeType.toString() == '_EventCard'))
        .where(inPage)
        .map((el) {
      final box = el.renderObject as RenderBox;
      return box.localToGlobal(Offset.zero) & box.size;
    })
        .toList();
    expect(cardRects, isNotEmpty);
    // Никакая карточка не наезжает на prep-карточку по вертикали.
    for (final r in cardRects) {
      final clear = r.bottom <= prepRect.top + 0.5 ||
          r.top >= prepRect.bottom - 0.5;
      expect(clear, isTrue,
          reason: 'карточка $r наезжает на prep-карточку $prepRect '
              '(наезд сборки 34: низ 768.4 > верх prep 746)');
    }
    // Стопка «А» (репетиция сама пересекается с разбором): prep-карточка
    // прилипает к своей красной карточке, а зазор стопки blockGap с обеих
    // сторон оказывается над ней — между карточкой разбора и prep ровно
    // два blockGap, без наезда и без лишней дыры.
    final above = cardRects
        .where((r) => r.bottom <= prepRect.top + 0.5)
        .reduce((a, b) => a.bottom > b.bottom ? a : b);
    expect(above.bottom,
        closeTo(prepRect.top - 2 * TimelineBlockMetrics.blockGap, 0.5),
        reason: 'карточка над prep — через два blockGap (стопка «А», как '
            'в личном дне): ${above.bottom} vs ${prepRect.top}');
  });

  testWidgets('«Занят»-карточка показывает интервал времени, как обычные '
      'карточки (фидбек: «на карточках типа "занят" нужно писать '
      'временной промежуток»)', (tester) async {
    await pumpView(tester);
    await openBandPage(tester);
    // «Занят • …» — masked-карточки; у «Семейного ужина» 17:30–18:45
    // карточка обязана нести строку времени.
    expect(find.textContaining('Занят'), findsWidgets);
    expect(find.text('17:30–18:45'), findsWidgets,
        reason: 'masked-карточка без строки времени');
  });

  testWidgets('столбец: «Занят · Семейные дела» вплотную над «Разбором '
      'записи», prep «Дорога в студию» — через зазор стопки (дефект '
      '«оторвалась от дороги в студию» закрыт по построению)',
      (tester) async {
    await pumpView(tester);
    await openBandPage(tester);
    // Карточки всех нитей видны одновременно и идут одним столбцом. Между
    // ужином и prep-карточкой репетиции честно стоит карточка «Разбор
    // записи» (18:00–19:30): дефект «оторвалась от дороги в студию»
    // (зазор над prep при невидимой карточке между ними) невозможен по
    // построению — ужин вплотную над разбором, разбор — через два blockGap
    // под prep (стопка «А»: prep-карточка прилипает к своей красной).
    // Стык S ПИЛЮЛЬ (серая пилюля ужина дорисована до центра зоны) живёт
    // на нити Димы — его проверяет тест «серая пилюля ∩ prep».
    final masked = find.byWidgetPredicate(
        (w) => w.runtimeType.toString() == '_MaskedEventCard');
    final prepCard = find.byWidgetPredicate(
        (w) => w.runtimeType.toString() == '_PrepCard');
    final dinnerRect = pageRectOf(
        tester, find.ancestor(of: find.text('17:30–18:45'), matching: masked));
    final breakdownRect = pageRectOf(
        tester, find.ancestor(of: find.text('18:00–19:30'), matching: masked));
    final prepRect = pageRectOf(tester,
        find.ancestor(of: find.textContaining('Дорога в студию'), matching: prepCard));
    expect(dinnerRect.bottom, closeTo(breakdownRect.top, 0.5),
        reason: 'ужин вплотную над разбором: наезда и зазора нет '
            '(${dinnerRect.bottom} vs ${breakdownRect.top})');
    expect(prepRect.top - breakdownRect.bottom,
        closeTo(2 * TimelineBlockMetrics.blockGap, 0.5),
        reason: 'prep-карточка через зазор стопки над разбором: '
            '${breakdownRect.bottom} vs ${prepRect.top}');
  });

  testWidgets('окна «Все свободны» — ОДИНАРНЫЕ карточки с общим промежутком '
      '(дефект: пары «13:00–14:00 + 14:00–17:30» от план-гэпов meal/rest)',
      (tester) async {
    await pumpView(tester);
    final state = tester.state(find.byType(LifeTimelineView)) as dynamic;
    // Пятница текущей недели: известный состав занятости (спортзал,
    // фокус-блок, ужин — без репетиции). Демо-граф строится относительно
    // СЕГОДНЯ (demo_graph.dart, ветки isToday) и на «сегодня» добавляет
    // коллизии 14:00–17:00 (обед/звонок/закупка) и репетицию с дорогой
    // 18:20–21:30 — когда пятница и есть сегодня (тест падал по пятницам),
    // смотрим СРЕДУ той же недели: состав в демо-графе тот же, но день
    // не сегодняшний. Детали — docs/ai/10-timeline.md, «Тест-гочи».
    final now = DateTime.now();
    final today = DateTime(now.year, now.month, now.day);
    final monday = today.subtract(Duration(days: today.weekday - 1));
    final viewed = today.weekday == DateTime.friday
        ? monday.add(const Duration(days: 2))
        : monday.add(const Duration(days: 4));
    state.debugSetViewedDay(viewed);
    await openBandPage(tester);
    // Дать баллистике свайпов дойти до idle: пока Scrollable isScrolling,
    // ЖИВАЯ канва тоже под IgnorePointer(ignoring), и фильтр «тапабельного»
    // ниже отдал бы 0 (гоч: после свайпов 12×500ms pump; тот же порядок,
    // что в соседнем «+»-тесте, где фильтр доказанно работает).
    for (var k = 0; k < 12; k++) {
      await tester.pump(const Duration(milliseconds: 500));
    }
    final List<({TimeRange range, bool common})> slots = state.debugFreeSlots;
    final common = slots.where((s) => s.common).map((s) => s.range).toList();
    final gray = slots.where((s) => !s.common).map((s) => s.range).toList();
    debugPrint('DBG-SLOTS common=$common gray=$gray');
    // Общие окна = дополнение к объединению занятости ВСЕХ нитей:
    // 9:50–11:00 (спортзал+recovery Димы), 13:00–17:30 (фокус-блок),
    // 18:45–24:00 (ужин). Ночь до 9:50 занята сном/залом у кого-то.
    TimeRange tr(double h1, double h2) => TimeRange(
          start: viewed.add(Duration(minutes: (h1 * 60).round())),
          end: viewed.add(Duration(minutes: (h2 * 60).round())),
        );
    expect(common.map((r) => (r.start, r.end)), [
      (tr(9 + 50 / 60, 11).start, tr(9 + 50 / 60, 11).end),
      (tr(13, 17.5).start, tr(13, 17.5).end),
      (tr(18.75, 24).start, tr(18.75, 24).end),
    ], reason: 'общие окна должны быть слитными одинарными');
    // Дима (выбран по умолчанию) свободен ровно в общих окнах — серых нет.
    expect(gray, isEmpty, reason: 'у Димы на Пт нет личной свободы вне общих');
    // Рендер: зелёных карточек столько же, сколько общих окон, и границы
    // соседних зелёных не совпадают (нет искусственного разреза).
    // Считаем только ЖИВУЮ канву: оверлей слайда дня (pageKey 'slide-out')
    // несёт СВОЙ набор зелёных карточек под IgnorePointer(ignoring) —
    // слепой widgetList насчитывал 6 вместо 3 (фильтр — как в соседнем
    // «+»-тесте, где он доказанно отделяет оверлей).
    bool touchable(Element el) {
      RenderObject? cur = el.renderObject;
      while (cur != null) {
        if (cur is RenderIgnorePointer && cur.ignoring) return false;
        cur = cur.parent;
      }
      return true;
    }

    final commonCards = tester
        .elementList(find.byWidgetPredicate(
            (w) => w.runtimeType.toString() == '_CommonFreeCard'))
        .where(touchable)
        .toList();
    expect(commonCards.length, common.length);
  });

  testWidgets('«+» на карточке «Все свободны» открывает шторку создания '
      'общей задачи; созданное событие встаёт в окно', (tester) async {
    await pumpView(tester);
    final state = tester.state(find.byType(LifeTimelineView)) as dynamic;
    final now = DateTime.now();
    final today = DateTime(now.year, now.month, now.day);
    final monday = today.subtract(Duration(days: today.weekday - 1));
    state.debugSetViewedDay(monday.add(const Duration(days: 4)));
    await openBandPage(tester);
    // Дать баллистике пейджера/скролла ДОйти до idle: Scrollable держит
    // IgnorePointer(ignoring) пока isScrolling — тапы по контенту мертвы.
    for (var k = 0; k < 12; k++) {
      await tester.pump(const Duration(milliseconds: 500));
    }
    final plusFinder = find.descendant(
      of: find.byWidgetPredicate(
          (w) => w.runtimeType.toString() == '_CommonFreeCard'),
      matching: find.byIcon(Icons.add),
    );
    expect(plusFinder, findsWidgets,
        reason: 'на зелёных карточках нет кнопки «+»');
    // Оверлей соседнего дня (pageKey 'slide-out') несёт СВОЙ набор зелёных
    // карточек под IgnorePointer — тап по такому «+» уходит мимо кнопки.
    // Тапабелен только значок живой канвы (нет ignoring-IgnorePointer в
    // ancestry render-объекта). Const-иконка — ОДИН инстанс на обе канвы,
    // поэтому фильтр по ЭЛЕМЕНТАМ, не по виджетам.
    bool touchable(Element el) {
      RenderObject? cur = el.renderObject;
      while (cur != null) {
        if (cur is RenderIgnorePointer && cur.ignoring) return false;
        cur = cur.parent;
      }
      return true;
    }

    final touchableIcons = plusFinder
        .evaluate()
        .where(touchable)
        .toList();
    expect(touchableIcons, isNotEmpty,
        reason: 'на живой канве нет тапабельного «+»');
    await tester.tap(find.byElementPredicate(
        (el) => touchableIcons.contains(el)).first);
    for (var k = 0; k < 8; k++) {
      await tester.pump(const Duration(milliseconds: 100));
    }
    expect(find.text('Новая общая задача'), findsOneWidget);
    // Участники группы — чипы Оли и Лёва.
    expect(find.text('Оля'), findsWidgets);
    expect(find.text('Лёв'), findsWidgets);
    await tester.enterText(find.byType(TextField), 'Совместная прогулка');
    await tester.pump(const Duration(milliseconds: 100));
    await tester.tap(find.text('Создать'));
    for (var k = 0; k < 10; k++) {
      await tester.pump(const Duration(milliseconds: 100));
    }
    expect(find.text('Новая общая задача'), findsNothing,
        reason: 'шторка не закрылась после создания');
    // Событие встало пилюлей в окно на общей карте раскладок канвы.
    // Text-карточки заголовков показывает ТОЛЬКО панель выбранного
    // участника («карточки справа — только его»), а создатель в
    // participants не входит (чипы шторки — только другие участники),
    // поэтому find.text здесь не годится: на групповой странице без
    // выделения нет ни одного Text с заголовком события (санити зонда:
    // «Репетиция группы» = 0 текстов). Длительность по умолчанию — 1 ч,
    // но допускам любой из вариантов шторки, чтобы не зависеть от
    // дефолта.
    final windowStart =
        monday.add(const Duration(days: 4, hours: 9, minutes: 50));
    final windowEnd = monday.add(const Duration(days: 4, hours: 11));
    final pillKeys = (state.debugPillLayouts as Map).keys.toSet();
    final createdKeys = <String>{
      for (final d in [
        const Duration(minutes: 30),
        const Duration(hours: 1),
        const Duration(hours: 2),
        windowEnd.difference(windowStart),
      ])
        TimelineCoordinateMapper.keyForRange(
          CompressOrigin.event,
          TimeRange(start: windowStart, end: windowStart.add(d)),
        ),
    };
    expect(pillKeys.intersection(createdKeys), isNotEmpty,
        reason: 'созданное событие не встало пилюлей в окно 09:50–11:00');
  });

  testWidgets('Наблюдение 23: групповой Сжатый Чт (репетиция БЕЗ prep) — '
      'дедуп-сдвиг не уводит «19:00» выше «18:45» (device: «19:00 над '
      '18:45»)', (tester) async {
    await pumpView(tester);
    await openBandPage(tester);
    // Четверг текущей недели: ужин 17:30–18:45 + репетиция 19:00–21:30
    // без prep-буфера (prep — только на «сегодня»). Соседние карточки
    // цепочки (зазор 10px < labelHeight 12) заводили дедуп в сценарий
    // «разный текст»: сдвиг ближайшей стороной уезжал ВВЕРХ за ось
    // «18:45» — колонка читалась «19:00 над 18:45».
    final n = DateTime.now();
    final today = DateTime(n.year, n.month, n.day);
    final thursday = today.subtract(Duration(days: today.weekday - 4));
    final state = tester.state(find.byType(LifeTimelineView)) as dynamic;
    state.debugSetViewedDay(thursday);
    for (var k = 0; k < 6; k++) {
      await tester.pump(const Duration(milliseconds: 100));
    }
    // Основной HoursPainter канвы (оверлей соседа даёт неполный набор).
    final hoursPainters = tester
        .widgetList<CustomPaint>(find.byWidgetPredicate(
            (w) => w is CustomPaint && w.painter is HoursPainter))
        .map((w) => w.painter as HoursPainter)
        .toList();
    final main = hoursPainters.reduce((a, b2) =>
        a.boundaryLabels.length >= b2.boundaryLabels.length ? a : b2);
    final labels = main.boundaryLabels;
    // Моменты присутствуют (текст-дедуп мог спрятать осевую, но метка
    // пилюли обязана представлять момент).
    final texts = [for (final l in labels) l.text];
    expect(texts, contains('18:45'), reason: 'транзиент «18:45» в колонке');
    expect(texts, contains('19:00'), reason: 'транзиент «19:00» в колонке');
    // Хронология: «19:00» (поздний момент) НИЖЕ «18:45» (ранний).
    double yOf(String t) => labels.firstWhere((l) => l.text == t).y;
    expect(yOf('19:00'), greaterThanOrEqualTo(yOf('18:45') + 0.5),
        reason: '«19:00»@${yOf('19:00')} ниже «18:45»@${yOf('18:45')}');
    // И вся колонка монотонна по Y (без сортировки — инвариант порядка).
    var prevY = double.negativeInfinity;
    for (final l in labels) {
      expect(l.y, greaterThanOrEqualTo(prevY - 0.5),
          reason: 'колонка меток монотонна по Y (${l.text}@${l.y})');
      prevY = l.y;
    }
  });

  testWidgets('карточки разных нитей упаковываются одним столбцом: '
      'пересекающиеся ужин ∩ «Разбор записи» — вплотную, обе видны '
      '(прежде чужая карточка была невидимой и резервировала место)',
      (tester) async {
    // Групповой Сжатый, сегодня: ужин (17:30–18:45, masked на нити Димы)
    // и разбор записи Оли (18:00–19:30, masked на её нити) пересекаются
    // по времени. Прежде цепочки нитей были независимы, а карточка была
    // видна только у выделенного — резервирование места под невидимую
    // считалось дефектом («карточки раздвинуты, хотя не конфликтуют»).
    // Каноническая семантика (26.12.2026): задачи домена видны всем,
    // карточки всех нитей идут одним столбцом — пересекающиеся карточки
    // разных нитей стоят вплотную, как события одного человека в личном
    // дне.
    await pumpView(tester);
    await openBandPage(tester);
    final layouts = (tester.state(find.byType(LifeTimelineView)) as dynamic)
        .debugPillLayouts as Map<dynamic, dynamic>;
    expect(layouts.length, greaterThanOrEqualTo(2),
        reason: 'раскладки событий дня');
    final keys = layouts.keys.cast<String>().toList();
    // Range-ключи: ужин 17:30–18:45 и разбор 18:00–19:30 (сегодня) —
    // строим тем же keyForRange, что упаковщик.
    final n = DateTime.now();
    final day = DateTime(n.year, n.month, n.day);
    final dinnerKey = TimelineCoordinateMapper.keyForRange(
      CompressOrigin.event,
      TimeRange(
        start: day.add(const Duration(hours: 17, minutes: 30)),
        end: day.add(const Duration(hours: 18, minutes: 45)),
      ),
    );
    final breakdownKey = TimelineCoordinateMapper.keyForRange(
      CompressOrigin.event,
      TimeRange(
        start: day.add(const Duration(hours: 18)),
        end: day.add(const Duration(hours: 19, minutes: 30)),
      ),
    );
    expect(keys, contains(dinnerKey), reason: 'ужин в раскладке');
    expect(keys, contains(breakdownKey), reason: 'разбор в раскладке');
    final dinner = layouts[dinnerKey] as dynamic;
    final breakdown = layouts[breakdownKey] as dynamic;
    final dinnerBottom = (dinner.top as num) + (dinner.height as num);
    final breakdownTop = breakdown.top as num;
    expect(breakdownTop, closeTo(dinnerBottom, 0.5),
        reason: 'ужин и разбор пересекаются — карточки одного столбца '
            'стоят вплотную, обе видны (наезда и резерва нет)');
  });

  group('Правила пилюль П5–П7: хронология головок в общем столбце', () {
    Future<void> pumpGroup(WidgetTester tester) async {
      tester.view.physicalSize = const Size(1080, 2340);
      tester.view.devicePixelRatio = 3.0;
      addTearDown(tester.view.reset);
      final previousHandler = FlutterError.onError;
      FlutterError.onError = (details) =>
          FlutterError.dumpErrorToConsole(details);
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
      // Групповая страница «Музыкальная группа» (детект по пейнтерам
      // ТЕКУЩЕЙ страницы — pagePainters: соседи в дереве рядом; по ТРЁМ
      // нитям — у страницы семьи их две, и её связки-пейнтеры тоже есть).
      for (var swipe = 0; swipe < 3; swipe++) {
        if (pagePainters<ParticipantThreadPainter>(tester).length >= 3) {
          return;
        }
        final gesture = await tester.startGesture(const Offset(180, 300));
        for (var i = 0; i < 9; i++) {
          await gesture.moveBy(const Offset(-17, 0));
          await tester.pump(const Duration(milliseconds: 16));
        }
        await gesture.up();
        for (var k = 0; k < 14; k++) {
          await tester.pump(const Duration(milliseconds: 100));
        }
      }
      fail('страница «Музыкальная группа» не открылась за 3 свайпа');
    }

    TimeRange tr(int h1, int m1, int h2, int m2) => TimeRange(
          start: _todayMid().add(Duration(hours: h1, minutes: m1)),
          end: _todayMid().add(Duration(hours: h2, minutes: m2)),
        );

    String keyOf(TimeRange r) =>
        TimelineCoordinateMapper.keyForRange(CompressOrigin.event, r);

    testWidgets('головки упорядочены по старту; равные старты (звонок и '
        'сведение 15:00) — карточки одного столбца вплотную; более поздний '
        'старт строго ниже', (tester) async {
      await pumpGroup(tester);
      await tester.pump(const Duration(seconds: 1));
      final layouts =
          (tester.state(find.byType(LifeTimelineView)) as dynamic)
              .debugPillLayouts as Map<dynamic, dynamic>;

      // Демо-пятница: обед 14:00, звонок 15:00 (Дима), сведение 15:00
      // (Оля), закупка 16:00, ужин 17:30, разбор 18:00 (Оля),
      // репетиция 19:00. Хронология головок = хронология стартов.
      final order = <(String, dynamic)>[
        ('обед', layouts[keyOf(tr(14, 0, 15, 20))]),
        ('звонок', layouts[keyOf(tr(15, 0, 16, 20))]),
        ('сведение', layouts[keyOf(tr(15, 0, 16, 30))]),
        ('закупка', layouts[keyOf(tr(16, 0, 17, 0))]),
        ('ужин', layouts[keyOf(tr(17, 30, 18, 45))]),
        ('разбор', layouts[keyOf(tr(18, 0, 19, 30))]),
        ('репетиция', layouts[keyOf(tr(19, 0, 21, 30))]),
      ];
      for (final (name, lay) in order) {
        expect(lay, isNotNull, reason: 'раскладка «$name» найдена');
      }

      // Равные старты (звонок Димы и сведение Оли, оба 15:00): карточки
      // всех нитей делят правую панель и упаковываются одним столбцом —
      // сечение вплотную под звонком, обе видны (как события одного
      // человека в личном дне). Прежняя П5 «головки на одном Y» была
      // нужна независимым цепочкам с одной видимой карточкой: в общем
      // столбце она клала две карточки на один прямоугольник.
      final callTop = (order[1].$2.top as num).toDouble();
      final callHeight = (order[1].$2.height as num).toDouble();
      final mixTop = (order[2].$2.top as num).toDouble();
      expect(mixTop, closeTo(callTop + callHeight, 0.5),
          reason: 'звонок и сведение (оба 15:00) — вплотную друг под '
              'другом, наезда нет');

      // П7: более поздний старт — головка строго ниже предыдущей.
      for (var i = 0; i < order.length - 1; i++) {
        final a = (order[i].$2.top as num).toDouble();
        final b = (order[i + 1].$2.top as num).toDouble();
        final equalStart = i == 1; // звонок/сведение
        if (equalStart) continue;
        expect(b, greaterThan(a + 0.5),
            reason: 'головка «${order[i + 1].$1}» ниже «${order[i].$1}» '
                '(${order[i].$1}@$a, ${order[i + 1].$1}@$b)');
      }
    });

    testWidgets('низы пилюль — время-истинные и хронологичные: сведение '
        '(конец 16:30) заканчивается ниже звонка (16:20); пилюля не короче '
        'карточки', (tester) async {
      await pumpGroup(tester);
      await tester.pump(const Duration(seconds: 1));
      final layouts =
          (tester.state(find.byType(LifeTimelineView)) as dynamic)
              .debugPillLayouts as Map<dynamic, dynamic>;

      // По возрастанию времени конца (П3+П6+П7): низы упорядочены.
      // Йога Ани (семья, не участник группы) на канве группы отсутствует.
      final order = <(String, dynamic)>[
        ('обед', layouts[keyOf(tr(14, 0, 15, 20))]),
        ('звонок', layouts[keyOf(tr(15, 0, 16, 20))]),
        ('сведение', layouts[keyOf(tr(15, 0, 16, 30))]),
        ('закупка', layouts[keyOf(tr(16, 0, 17, 0))]),
        ('ужин', layouts[keyOf(tr(17, 30, 18, 45))]),
        ('разбор', layouts[keyOf(tr(18, 0, 19, 30))]),
        ('репетиция', layouts[keyOf(tr(19, 0, 21, 30))]),
      ];
      for (final (name, lay) in order) {
        expect(lay, isNotNull, reason: 'раскладка «$name» найдена');
        // П3: пилюля не короче своей карточки.
        final pillBottom = (lay.pillBottomY as num).toDouble();
        final cardBottom =
            (lay.top as num).toDouble() + (lay.height as num).toDouble();
        expect(pillBottom, greaterThanOrEqualTo(cardBottom - 0.5),
            reason: 'пилюля «$name» не короче карточки');
      }
      // П7-хвосты: поздний конец — низ строго ниже (шаг ≥ 12), у пары
      // «звонок 16:20 / сведение 16:30» именно тот дефект, что дал фидбек.
      for (var i = 0; i < order.length - 1; i++) {
        final a = (order[i].$2.pillBottomY as num).toDouble();
        final b = (order[i + 1].$2.pillBottomY as num).toDouble();
        expect(b, greaterThan(a + 0.5),
            reason: 'низ «${order[i + 1].$1}» ниже низа «${order[i].$1}» '
                '(${order[i].$1}@$a, ${order[i + 1].$1}@$b)');
      }
    });
  });

  group('док: недельный скраббер и лента доменов', () {
    // Доступ к приватному State — через dynamic (только
    // @visibleForTesting-хелперы debugEventCountForDay/debugSetViewedDay/
    // debugViewedDay).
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

    DateTime todayMid() => _todayMid();

    testWidgets(
        'точки скраббера честные: события вне окна «день−4ч..+28ч» считаются',
        (tester) async {
      await pumpView(tester);
      final today = todayMid();
      final monday =
          today.subtract(Duration(days: today.weekday - DateTime.monday));
      // Демо-граф заполняет всю текущую неделю (спортзал/фокус/ужин на Пн).
      // Старый подсчёт считал по снапшоту резолвера с окном просматриваемого
      // дня — для Пн, отстоящего от «сегодня» дальше ±4ч/28ч, давал 0
      // (device-фидбек: «точки то появляются, то пропадают»).
      expect(stateOf(tester).debugEventCountForDay(monday), greaterThan(0),
          reason: 'события Пн недели считаются из полного графа');
    });

    testWidgets('свайп ленты назад: минус неделя, слот дня сохраняется',
        (tester) async {
      await pumpView(tester);
      final wednesday = todayMid()
          .add(Duration(days: DateTime.wednesday - todayMid().weekday));
      stateOf(tester).debugSetViewedDay(wednesday);
      // Два pump: лента стартует animateToPage к неделе дня на первом
      // кадре и доезжает на втором — ячейка целевой недели должна быть
      // на ВИДИМОЙ странице до драга.
      await tester.pump(const Duration(milliseconds: 300));
      await tester.pump(const Duration(milliseconds: 300));

      // Свайп вправо по ячейке дня — коммит предыдущей недели. Драг 140px:
      // отслеженные ~122px лежат в окне коммита физики [60, w/2]
      // (больше 220px отскакивает обратно — delta от перевёрнутой базы
      // превышает порог, см. _TabSnapPhysics).
      final cell = find.text('Wed ${wednesday.day}').first;
      await tester.dragFrom(tester.getCenter(cell), const Offset(140, 0));
      await tester.pump(const Duration(milliseconds: 400));
      await tester.pump(const Duration(milliseconds: 400));

      expect(stateOf(tester).debugViewedDay as DateTime,
          wednesday.subtract(const Duration(days: 7)),
          reason: 'свайп ленты = прыжок на неделю, канва едет слайдом');
    });

    testWidgets('свайп ленты вперёд: плюс неделя', (tester) async {
      await pumpView(tester);
      final wednesday = todayMid()
          .add(Duration(days: DateTime.wednesday - todayMid().weekday));
      stateOf(tester).debugSetViewedDay(wednesday);
      // Два pump: лента стартует animateToPage к неделе дня на первом
      // кадре и доезжает на втором — ячейка целевой недели должна быть
      // на ВИДИМОЙ странице до драга.
      await tester.pump(const Duration(milliseconds: 300));
      await tester.pump(const Duration(milliseconds: 300));

      final cell = find.text('Wed ${wednesday.day}').first;
      await tester.dragFrom(tester.getCenter(cell), const Offset(-140, 0));
      await tester.pump(const Duration(milliseconds: 400));
      await tester.pump(const Duration(milliseconds: 400));

      expect(stateOf(tester).debugViewedDay as DateTime,
          wednesday.add(const Duration(days: 7)),
          reason: 'свайп ленты вперёд = следующая неделя');
    });

    testWidgets('тап по дню скраббера — слайд на этот день', (tester) async {
      await pumpView(tester);
      final wednesday = todayMid()
          .add(Duration(days: DateTime.wednesday - todayMid().weekday));
      stateOf(tester).debugSetViewedDay(wednesday);
      await tester.pump(const Duration(milliseconds: 300));

      final monday = wednesday.subtract(const Duration(days: 2));
      // Два pump: первый строит кадр (лента стартует animateToPage к неделе
      // целевого дня), второй завершает слайд — тап по дню соседней недели
      // требует уже построенной страницы. Один pump не двигает ленту:
      // тикер анимации стартует только со следующего кадра.
      await tester.pump(const Duration(milliseconds: 300));
      await tester.pump(const Duration(milliseconds: 300));
      await tester.tap(find.text('Mon ${monday.day}').first);
      await tester.pump(const Duration(milliseconds: 400));
      await tester.pump(const Duration(milliseconds: 400));

      expect(stateOf(tester).debugViewedDay as DateTime, monday,
          reason: 'тап по дню смотрит этот день');
    });

    testWidgets('долгий тап по кнопке недели открывает календарь',
        (tester) async {
      await pumpView(tester);
      await tester.longPress(find.byIcon(Icons.calendar_view_week_rounded));
      await tester.pump(const Duration(milliseconds: 600));
      expect(find.byType(DatePickerDialog), findsOneWidget,
          reason: 'долгий тап — попап-календарь (месяц/год)');

      // Закрываем диалог через Navigator (тап по Cancel ненадёжен
      // в разных локалях); закрытие анимировано — оседаем.
      tester.state<NavigatorState>(find.byType(Navigator).first).pop();
      await tester.pumpAndSettle();
      expect(find.byType(DatePickerDialog), findsNothing);
    });

    testWidgets('лента доменов: «Лично» первый, домены по алфавиту',
        (tester) async {
      await pumpView(tester);
      final tabTexts = tester
          .widgetList<Text>(
            find.descendant(
              of: find.byWidgetPredicate(
                  (w) => w.runtimeType.toString() == '_DockTab'),
              matching: find.byType(Text),
            ),
          )
          .map((t) => t.data ?? '')
          .toList();
      expect(tabTexts, isNotEmpty);
      expect(tabTexts.first, 'Personal', reason: '«Лично» всегда слева');
      final domains = tabTexts.sublist(1).toList();
      domains.sort((a, b) =>
          a.toLowerCase().compareTo(b.toLowerCase()));
      expect(tabTexts.sublist(1), domains,
          reason: 'домены по алфавиту, порядок фиксирован');
    });
  });

  group('шторка свободного окна: все задачи бэклога и исполнитель', () {
    // Минимальный граф: домен с двумя участниками и списком из двух
    // задач без времени (бэклог). Пустой день -> карточка «Свободно …»,
    // тап открывает шторку «Вставить в окно».
    List<Model> buildBacklogGraph(String meId) {
      final me = User(id: meId, name: 'Дима');
      final domain = Domain(
        id: 'domain-1',
        title: 'Дом',
        originatorId: meId,
        participantsIds: [meId, 'u2'],
      );
      domain.parents[meId] = 'User';
      me.children['domain-1'] = 'Domain';
      // Чужая User-модель приватна (экспонирование): в домене лежит её
      // маскированная копия - профиль участника (id + имя), карточка для
      // пикера исполнителя и нити группы.
      final olyaProfile = MemberProfile(
        id: Exposition.profileId('u2', domain.id),
        userId: 'u2',
        name: 'Оля',
      )..parents[domain.id] = 'Domain';
      domain.children[olyaProfile.id] = 'MemberProfile';
      final list = TaskList(id: 'list-1', title: 'Дела');
      list.parents['domain-1'] = 'Domain';
      domain.children['list-1'] = 'TaskList';
      final bread =
          Task(id: 'task-bread', title: 'Купить хлеб', originatorId: meId);
      final grandma = Task(
          id: 'task-grandma',
          title: 'Позвонить бабушке',
          originatorId: meId);
      list
        ..addTask(bread)
        ..addTask(grandma);
      return [me, domain, list, bread, grandma, olyaProfile];
    }

    Future<FakeRepository> pumpBacklogView(WidgetTester tester) async {
      tester.view.physicalSize = const Size(1080, 2340);
      tester.view.devicePixelRatio = 3.0;
      addTearDown(tester.view.reset);
      final store =
          MemoryLocalStorage()..seed(buildBacklogGraph('me'));
      final repo = FakeRepository.custom(store, User(id: 'me', name: 'Дима'));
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
      return repo;
    }

    testWidgets(
        'в шторке ОБЕ задачи бэклога; исполнитель сохраняется и попадает '
        'в участники; постановка в окно чужой задачи не рисует её в моём дне',
        (tester) async {
      final repo = await pumpBacklogView(tester);

      // Шторка свободного окна: обе задачи бэклога (раньше показывалась
      // только первая подходящая).
      await tester.tap(find.textContaining('Свободно').first);
      await tester.pump(const Duration(milliseconds: 400));
      await tester.pump(const Duration(milliseconds: 400));
      expect(find.text('Купить хлеб'), findsWidgets);
      expect(find.text('Позвонить бабушке'), findsWidgets);

      // Чип исполнителя первой строки -> пикер -> Оля. Сохранение прямое
      // (Repository + TimelineInit), исполнитель попадает в participantIds.
      await tester.tap(find.text('Назначить').first);
      await tester.pump(const Duration(milliseconds: 400));
      await tester.pump(const Duration(milliseconds: 400));
      await tester.tap(find.text('Оля'));
      await tester.pump(const Duration(milliseconds: 400));
      await tester.pump(const Duration(milliseconds: 400));
      final saved = repo.item('task-bread') as Task;
      expect(saved.executorId, 'u2',
          reason: 'исполнитель записан в модель задачи');
      expect(saved.participantIds, contains('u2'),
          reason: 'исполнитель попадает в участников: карточка на его нити');

      // Постановка в окно: тап по строке задачи -> timeRange в модели
      // (мутация через TimelineEventRescheduled). Задача назначена Оле -
      // на МОЁМ личном дне она не рисуется и моё время не занимает
      // (личный таймлайн - только свои дела); её день открывается
      // выделением нити Оли на странице домена.
      await tester.tap(find.textContaining('Свободно').first);
      await tester.pump(const Duration(milliseconds: 400));
      await tester.pump(const Duration(milliseconds: 400));
      await tester.tap(find.text('Купить хлеб').first);
      await settleSheetClosed(tester);
      final after = repo.item('task-bread') as Task;
      expect(after.timeRange, isNotNull,
          reason: 'постановка в окно записала timeRange в модель');
      expect(
        pageWidgets<Text>(tester).map((t) => t.data ?? ''),
        isNot(contains('Купить хлеб')),
        reason: 'задача Оли не стоит в моём личном дне',
      );
    });

    testWidgets(
        'своя задача (исполнитель — я) встаёт в окно и рисуется карточкой '
        'на личном дне', (tester) async {
      final repo = await pumpBacklogView(tester);

      await tester.tap(find.textContaining('Свободно').first);
      await tester.pump(const Duration(milliseconds: 400));
      await tester.pump(const Duration(milliseconds: 400));
      await tester.tap(find.text('Назначить').first);
      await tester.pump(const Duration(milliseconds: 400));
      await tester.pump(const Duration(milliseconds: 400));
      await tester.tap(find.text('Дима'));
      await tester.pump(const Duration(milliseconds: 400));
      await tester.pump(const Duration(milliseconds: 400));
      final saved = repo.item('task-bread') as Task;
      expect(saved.executorId, 'me');

      await tester.tap(find.textContaining('Свободно').first);
      await tester.pump(const Duration(milliseconds: 400));
      await tester.pump(const Duration(milliseconds: 400));
      await tester.tap(find.text('Купить хлеб').first);
      await settleSheetClosed(tester);
      final after = repo.item('task-bread') as Task;
      expect(after.timeRange, isNotNull,
          reason: 'постановка в окно записала timeRange в модель');
      expect(
        pageWidgets<Text>(tester).map((t) => t.data ?? ''),
        contains('Купить хлеб'),
        reason: 'своя задача встала в окно и нарисована карточкой',
      );
    });

    testWidgets('переназначение убирает прежнего исполнителя из участников, '
        '«Никто» — обе записи', (tester) async {
      final repo = await pumpBacklogView(tester);
      Future<void> openSheet() async {
        await tester.tap(find.textContaining('Свободно').first);
        await tester.pump(const Duration(milliseconds: 400));
        await tester.pump(const Duration(milliseconds: 400));
      }

      Future<void> pick(String chipLabel) async {
        await tester.tap(find.text(chipLabel).first);
        await tester.pump(const Duration(milliseconds: 400));
        await tester.pump(const Duration(milliseconds: 400));
      }

      // Оля → Дима: прежде новый исполнитель добавлялся к прежнему, и
      // задача с одним исполнителем стояла «парной» в двух колонках.
      await openSheet();
      await pick('Назначить');
      await pick('Оля');
      await openSheet();
      // Чип строки показывает текущего исполнителя.
      await pick('Оля');
      await pick('Дима');
      var saved = repo.item('task-bread') as Task;
      expect(saved.executorId, 'me');
      expect(saved.participantIds, ['me']);

      await openSheet();
      await pick('Дима');
      await pick('Никто');
      saved = repo.item('task-bread') as Task;
      expect(saved.executorId, '');
      expect(saved.participantIds, isEmpty);
    });
  });

  group('Навигация: выход с таймлайна', () {
    // База + таймлайн поверх: нужен непустой стек маршрутов, иначе
    // maybePop нечему выталкивать.
    Future<void> pumpTimelineOverBoard(WidgetTester tester) async {
      tester.view.physicalSize = const Size(1080, 2340);
      tester.view.devicePixelRatio = 3.0;
      addTearDown(tester.view.reset);
      final repo = FakeRepository(User(id: 'me', name: 'Дима'));
      await tester.pumpWidget(
        MaterialApp(
          localizationsDelegates: AppLocalizations.localizationsDelegates,
          supportedLocales: AppLocalizations.supportedLocales,
          home: const Scaffold(
            body: Center(child: Text('доска')),
          ),
        ),
      );
      Navigator.of(tester.element(find.text('доска'))).push(
        MaterialPageRoute<void>(
          builder: (_) => LifeTimelineView(repository: repo),
        ),
      );
      await tester.pump();
      await tester.pump(const Duration(seconds: 1));
      await tester.pump(const Duration(seconds: 1));
    }

    testWidgets('iOS: шеврон назад в шапке, тап возвращает на доску',
        (tester) async {
      debugDefaultTargetPlatformOverride = TargetPlatform.iOS;
      addTearDown(() => debugDefaultTargetPlatformOverride = null);
      await pumpTimelineOverBoard(tester);

      expect(find.byIcon(Icons.arrow_back_ios_new), findsOneWidget);
      await tester.tap(find.byIcon(Icons.arrow_back_ios_new));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 600));
      expect(find.byIcon(Icons.arrow_back_ios_new), findsNothing);
      expect(find.text('доска'), findsOneWidget);
    });

    testWidgets('Android: шеврона нет — системный back есть всегда',
        (tester) async {
      await pumpTimelineOverBoard(tester);
      expect(find.byIcon(Icons.arrow_back_ios_new), findsNothing);
    });

    testWidgets('упор влево на «Лично»: свайп вправо за порогом — назад',
        (tester) async {
      await pumpTimelineOverBoard(tester);
      // Ширина страницы 360 лог. px: порог = clamp(72, 90, 160) = 90.
      // Свайп вправо на 200 px (после touchSlop ~150) — за порогом.
      await tester.dragFrom(const Offset(300, 300), const Offset(200, 0));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 600));
      expect(find.byIcon(Icons.calendar_view_week_rounded), findsNothing,
          reason: 'таймлайн вытолкнут упор-свайпом');
      expect(find.text('доска'), findsOneWidget);
    });

    testWidgets('упор влево на «Лично»: малый свайп остаётся на таймлайне',
        (tester) async {
      await pumpTimelineOverBoard(tester);
      // 60 px после touchSlop ~42 — до порога 90.
      await tester.dragFrom(const Offset(300, 300), const Offset(60, 0));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 600));
      expect(find.byIcon(Icons.calendar_view_week_rounded), findsOneWidget);
      expect(find.text('доска'), findsNothing);
    });
  });

  group('страницы свайпа: список доменов не зависит от активной страницы', () {
    // Регрессия F5 (#190): свайп с «Лично» на страницу домена переводит
    // экран в domainOverview, а резолвер в этом режиме отдаёт domainsById
    // ТОЛЬКО активный домен. Список страниц пейджера и вкладок дока
    // собирался из этого же (mode-coupled) resolved — после первого свайпа
    // из пейджера и дока пропадали все домены, кроме активного
    // (пользователь: «на таймлайне недоступно более одного домена»).
    Future<void> pumpView(WidgetTester tester) async {
      tester.view.physicalSize = const Size(1080, 2340);
      tester.view.devicePixelRatio = 3.0;
      addTearDown(tester.view.reset);
      // FlutterError.onError НЕ переопределяем: переопределённый обработчик
      // при падении expect уводит тест в 10-минутный TimeoutException
      // («_pendingExceptionDetails != null», гоч flutter_test). Косметических
      // overflow на этой раскладке нет (прогон сьюта 28.12: 0 вхождений).
      final store = MemoryLocalStorage()..seed(buildDemoGraph('me'));
      final me = store.getItem(id: 'me') as User;
      // РЕАЛЬНАЯ топология: домены в me.domainsIds (User.link — UI-создание
      // кладёт домен только туда), НЕ в children. Демо-граф сеет их в
      // children — а корневой обход резолвера ре-добавляет любой Domain из
      // children в domainsById В ЛЮБОМ режиме, сужения до активного домена
      // в domainOverview не происходит и баг F5 в тесте маскируется
      // (RED5 28.12: тест зелёный без фикса на демо-топологии).
      for (final id in ['domain-family', 'domain-music']) {
        me.children.remove(id);
        me.domainsIds.add(id);
      }
      final repo = FakeRepository.custom(store, me);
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

    /// Горизонтальный свайп в тесте не используется: физика пейджера
    /// страницу коммитит, но событие `onPageChanged` из-под тестовых жестов
    /// (TestGesture + флинг) не доезжает — режим не переключается и баг F5
    /// не воспроизводится (диагностика RED3/GREEN3 28.12: page ≈ 2, dock
    /// domains без изменений в обеих фазах). Коммит подаётся тестовому
    /// хелперу `debugCommitPage` — прецедент: debugApplyPinchScale.

    /// Пейджер «Лично + домены» — первый PageView дерева (недельный
    /// скраббер дока стоит позже по DFS).
    PageView pager(WidgetTester tester) =>
        tester.widget<PageView>(find.byType(PageView).first);

    /// Страницы PageView, построенного списком `children` (экран строит
    /// пейджер дефолтным SliverChildListDelegate).
    List<Widget>? pagerPages(WidgetTester tester) {
      final p = pager(tester);
      return p.childrenDelegate is SliverChildListDelegate
          ? (p.childrenDelegate as SliverChildListDelegate).children
          : null;
    }

    /// Домены, переданные в док (лента «Лично + домены»): поле `domains`
    /// приватного класса читается динамически (публичное поле). НЕ зависит
    /// от ленивого построения вкладок ListView: в тестовом вьюпорте 360px
    /// последняя вкладка («Семья» — после «Музыкальная группа» по алфавиту)
    /// за краем и не строится — по построенным вкладкам список не
    /// проверяется (диагностика 28.12: dock tabs pre = [Personal,
    /// Музыкальная группа] при обоих доменах в списке дока).
    List<String> dockDomains(WidgetTester tester) {
      final dock = tester.widget(find.byWidgetPredicate(
          (w) => w.runtimeType.toString() == '_BottomControlDock'));
      return [
        for (final d in (dock as dynamic).domains as Iterable<Domain>) d.title,
      ];
    }

    /// Коммит страницы через видимый для тестов хелпер состояния + pump
    /// на пересборку (dynamic — приватный State, метод public).
    Future<void> commitPage(WidgetTester tester, int index) async {
      final dynamic state = tester.state(find.byType(LifeTimelineView));
      state.debugCommitPage(index);
      await tester.pump(const Duration(milliseconds: 300));
      await tester.pump(const Duration(milliseconds: 300));
    }

    testWidgets('после свайпов между доменами доступны все домены',
        (tester) async {
      await pumpView(tester);
      debugPrint('F5 dock domains (pre): ${dockDomains(tester)}');

      // Демо-граф: два домена + «Лично» = 3 страницы; в доке оба домена.
      expect(pagerPages(tester)!.length, 3,
          reason: '«Лично» + домены «Семья» и «Музыкальная группа»');
      expect(dockDomains(tester), containsAll(['Семья', 'Музыкальная группа']),
          reason: 'вкладки обоих доменов в доке до свайпов');

      // Свайп на первый домен (коммит страницы) — страницы НЕ схлопываются
      // до двух.
      await commitPage(tester, 1);
      debugPrint('F5 dock domains (swipe 1): ${dockDomains(tester)}');
      expect(pagerPages(tester)!.length, 3,
          reason: 'после свайпа на домен страницы прочих доменов остаются');
      expect(dockDomains(tester), containsAll(['Семья', 'Музыкальная группа']),
          reason: 'вкладки доменов не пропадают из дока после свайпа');

      // Свайп дальше — второй домен доступен без возврата на «Лично».
      await commitPage(tester, 2);
      debugPrint('F5 dock domains (swipe 2): ${dockDomains(tester)}');
      expect(pagerPages(tester)!.length, 3);
      expect(dockDomains(tester), containsAll(['Семья', 'Музыкальная группа']),
          reason: 'второй домен остаётся в доке и на второй странице');
    });
  });

  group('недельная лента: целая ширина страницы (регрессия точности)', () {
    // Регрессия CI рана #202 (28.12): на ширинах экрана с повторяющейся
    // десятичной дробью (pixel_5 440dpi: логическая 392.72727…dp → страница
    // ленты 328.72727…) прыжок ленты в центр (страница 2600, offset
    // ~854 691 px) ловил debug-ассерт точности SliverFixedExtentBoxAdaptor
    // и убивал приложение при открытии таймлайна. Починка: ширина страницы
    // целая (floor), остаток до 1px — в симметричные боковые отступы.
    Future<void> pumpAtWidth(WidgetTester tester, double logicalWidth) async {
      tester.view.devicePixelRatio = 3.0;
      tester.view.physicalSize = Size(logicalWidth * 3, 800 * 3);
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

    testWidgets('ширина 392.72727…: прыжок ленты в центр без '
        'precision-ассерта', (tester) async {
      final errors = <FlutterErrorDetails>[];
      final previousHandler = FlutterError.onError;
      FlutterError.onError = errors.add;

      // 4320/11 = 392.72727272727275 — ширина pixel_5 (440dpi), у которой
      // страница ленты без починки равна 328.72727… (та же дробь).
      await pumpAtWidth(tester, 4320 / 11);

      // Гоча: expect под overridden FlutterError.onError висит до таймаута —
      // штатный хендлер вернуть ДО ассертов (docs 10-timeline, тест-гочи).
      FlutterError.onError = previousHandler;

      final precision = errors
          .where((d) => d.toString().contains('even multiple'))
          .toList();
      expect(precision, isEmpty,
          reason: 'прыжок недельной ленты в центр не должен ловить '
              'debug-ассерт точности SliverFixedExtentBoxAdaptor');
      // Лента построилась: PageView ленты + канва страницы «Лично».
      expect(find.byType(PageView), findsWidgets);
    });
  });

  group('док таймлайна: центрирование вкладок на первом старте', () {
    // Регрессия предсуществующего краша первого старта таймлайна (5
    // повторов на устройстве): _centerActiveTab пост-фреймом читал
    // position.viewportDimension/maxScrollExtent — в SDK суть null-check'и,
    // и до первой разметки вьюпорта они нуллы («Null check operator used
    // on a null value» в ScrollPosition.viewportDimension). Фикс: гвард
    // hasPixels/hasContentDimensions + defer до кадра с применёнными
    // размерами; центрирование не теряется и математика не менялась.
    //
    // (flutter_test не умеет разрезать кадр на build/layout/пост-фрейм —
    // pumpWidget всегда доводит разметку — поэтому сюда попадает
    // нормальный путь гварда; defer-ветка рассчитана на реальный тайминг
    // первого кадра устройства, её инвариант — тест 2: центрирование
    // доезжает после гварда.)
    Future<void> pumpView(WidgetTester tester) async {
      tester.view.physicalSize = const Size(1080, 2340);
      tester.view.devicePixelRatio = 3.0;
      addTearDown(tester.view.reset);
      // 4 домена + «Лично» = 5 вкладок по 112px: лента скроллится
      // (maxScrollExtent > 0) и центрирование даёт ненулевой offset.
      final store = MemoryLocalStorage()
        ..seed([
          ...buildDemoGraph('me'),
          Domain(id: 'domain-extra-1', title: 'Дом А', originatorId: 'me'),
          Domain(id: 'domain-extra-2', title: 'Дом Б', originatorId: 'me'),
        ]);
      final me = store.getItem(id: 'me') as User;
      // Реальная топология (см. группу F5): домены в me.domainsIds.
      for (final id in [
        'domain-family',
        'domain-music',
        'domain-extra-1',
        'domain-extra-2',
      ]) {
        me.children.remove(id);
        me.domainsIds.add(id);
      }
      final repo = FakeRepository.custom(store, me);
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

    /// Позиция ленты вкладок дока (единственный ListView в поддереве дока).
    ScrollPosition dockTabsPosition(WidgetTester tester) {
      final dock = tester.widget(find.byWidgetPredicate(
          (w) => w.runtimeType.toString() == '_BottomControlDock'));
      return tester
          .widget<ListView>(find.descendant(
              of: find.byWidget(dock), matching: find.byType(ListView)))
          .controller!
          .position;
    }

    /// Публичные поля приватного виджета дока — через dynamic.
    dynamic dockOf(WidgetTester tester) => tester.widget(find.byWidgetPredicate(
        (w) => w.runtimeType.toString() == '_BottomControlDock'));

    testWidgets('первый build таймлайна — без исключений null-check',
        (tester) async {
      final errors = <FlutterErrorDetails>[];
      final previousHandler = FlutterError.onError;
      FlutterError.onError = (details) {
        errors.add(details);
        // Диагностика (гоча: expect при переопределённом onError виснет
        // 10 минут): дампим сразу.
        FlutterError.dumpErrorToConsole(details);
      };
      try {
        await pumpView(tester);
      } finally {
        FlutterError.onError = previousHandler;
      }

      expect(
        errors.where((d) => '${d.exception}'.contains('Null check')).toList(),
        isEmpty,
        reason: 'первый кадр таймлайна не должен ловить null-check '
            'ScrollPosition.viewportDimension при центрировании вкладок',
      );

      // Активная вкладка «Лично» (индекс 0): центрирование держит ленту
      // в начале диапазона; размеры позиции применены (гвард прошёл).
      final position = dockTabsPosition(tester);
      expect(position.hasPixels, isTrue);
      expect(position.hasContentDimensions, isTrue);
      expect(position.pixels, 0.0);
    });

    testWidgets('активный домен центрируется после гварда '
        '(математика центрирования не менялась)', (tester) async {
      await pumpView(tester);

      // Тап по последней вкладке домена — штатный путь
      // onDomainSelect -> didUpdateWidget дока -> пост-фрейм _centerActiveTab.
      final domains = (dockOf(tester).domains as Iterable<Domain>).toList();
      final last = domains.last;
      dockOf(tester).onDomainSelect(last.id);
      // Центрирование стартует пост-фреймом didUpdateWidget и едет 260 мс;
      // каждый tester.pump - один кадр, поэтому качаем до конца анимации
      // (bounded: фиксируем по isScrollingNotifier, максимум ~10 кадров).
      for (var i = 0; i < 10; i++) {
        await tester.pump(const Duration(milliseconds: 100));
        if (!dockTabsPosition(tester).isScrollingNotifier.value) break;
      }

      // Ожидание — тот же расчёт, что в _centerActiveTab: вкладка активного
      // домена по центру вьюпорта, clamp в диапазон ленты.
      final position = dockTabsPosition(tester);
      final domainsNow = (dockOf(tester).domains as Iterable<Domain>).toList();
      final dockIndex = domainsNow.indexWhere((d) => d.id == last.id) + 1;
      final target = (dockIndex * 112.0 +
              112.0 / 2 -
              position.viewportDimension / 2)
          .clamp(0.0, position.maxScrollExtent);
      expect(position.pixels, moreOrLessEquals(target, epsilon: 1.0),
          reason: 'вкладка «${last.title}» центрирована лентой вкладок дока');
    });
  });
});
}


DateTime _todayMid() {
  final n = DateTime.now();
  return DateTime(n.year, n.month, n.day);
}

