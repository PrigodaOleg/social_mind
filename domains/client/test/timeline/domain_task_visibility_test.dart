// Доменная задача в таймлайне: видимость в виде домена, нити группового
// вида и личный день (живая пара 23.12.2026: задача домена в списке
// рисовалась серым «Занят • Личное время»).
import 'package:kinnee/repository/models/models.dart';
import 'package:kinnee/repository/repository.dart';
import 'package:kinnee/timeline/graph_resolver.dart';
import 'package:kinnee/timeline/schedule_engine.dart';
import 'package:kinnee/ui/l10n/app_localizations.dart';
import 'package:kinnee/ui/timeline/life_timeline_screen.dart';
import 'package:kinnee/ui/timeline/timeline_painters.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

import '../testing/memory_local_storage.dart';

const _domainId = 'domain-1';
const _daughter = 'daughter';
const _yogaId = 'event-daughter-yoga';

String _copyIdOf() => Exposition.busyCopyId(_yogaId, _domainId);

/// Минимальный граф: домен «Семья» (мама + дочь), в домене — список с
/// задачами. Задачи создаются списком (Домен → Список → Задача): прямой
/// ссылки на домен у них нет.
List<Model> buildDomainTaskGraph(String meId, {required DateTime today}) {
  DateTime at(int hour) =>
      DateTime(today.year, today.month, today.day, hour);
  final me = User(id: meId, name: 'Мама');
  final domain = Domain(
    id: _domainId,
    title: 'Семья',
    originatorId: meId,
    participantsIds: [meId, _daughter],
  );
  domain.parents[meId] = 'User';
  me.children[_domainId] = 'Domain';
  // Чужая User-модель приватна: в домене лежит профиль участника (id + имя)
  // — карточка для нити группы.
  final profile = MemberProfile(
    id: Exposition.profileId(_daughter, _domainId),
    userId: _daughter,
    name: 'Дочь',
  )..parents[_domainId] = 'Domain';
  domain.children[profile.id] = 'MemberProfile';
  final list = TaskList(id: 'list-1', title: 'Дела');
  list.parents[_domainId] = 'Domain';
  domain.children['list-1'] = 'TaskList';

  // Задача дочери: исполнитель назначен (он всегда входит в участники).
  final flowers = Task(
    id: 'task-flowers',
    title: 'Полить цветы',
    originatorId: meId,
    executorId: _daughter,
    timeRange: TimeRange(start: at(9), end: at(10)),
    participantIds: const [_daughter],
  );
  // Задача без исполнителя — общая для домена.
  final tickets = Task(
    id: 'task-tickets',
    title: 'Купить билеты',
    originatorId: meId,
    timeRange: TimeRange(start: at(11), end: at(12)),
  );
  // Моя задача.
  final call = Task(
    id: 'task-call',
    title: 'Мой звонок',
    originatorId: meId,
    executorId: meId,
    timeRange: TimeRange(start: at(15), end: at(16)),
    participantIds: [meId],
  );
  // Как в проде (24.12.2026): создатель уже был исполнителем, потом задачу
  // переназначили — в участниках остались оба, исполнитель один.
  final homework = Task(
    id: 'task-homework',
    title: 'математика',
    originatorId: meId,
    executorId: _daughter,
    timeRange: TimeRange(start: at(17), end: at(18)),
    participantIds: [meId, _daughter],
  );
  // Общее дело без исполнителя: оба участника — «парные» пилюли.
  final shared = Task(
    id: 'task-shared',
    title: 'Убрать квартиру',
    originatorId: meId,
    timeRange: TimeRange(start: at(19), end: at(20)),
    participantIds: [meId, _daughter],
  );
  list
    ..addTask(flowers)
    ..addTask(tickets)
    ..addTask(call)
    ..addTask(homework)
    ..addTask(shared);

  // Личное дело дочери: в домене — маскированная копия «Занят».
  final yoga = TimelineEvent(
    id: _yogaId,
    title: 'Йога',
    originatorId: _daughter,
    timeRange: TimeRange(start: at(13), end: at(14)),
  );
  final copy = Exposition.maskedBusyCopy(
    yoga,
    copyId: Exposition.busyCopyId(yoga.id, _domainId),
    domainId: _domainId,
    ownerId: _daughter,
  );
  domain.children[copy.id] = copy.type;

  return [me, domain, profile, list, flowers, tickets, call, homework, shared, copy];
}

/// Фейковый Repository на памяти (как в life_timeline_screen_test.dart).
class FakeRepository extends Repository {
  FakeRepository.custom(MemoryLocalStorage store, User meUser)
      : super(localStorage: store, remoteStorages: const {}) {
    me = store.getItem(id: meUser.id) as User? ?? meUser;
  }
}

bool _inCurrentPage(Element el, double viewportW) {
  final box = el.renderObject;
  if (box is! RenderBox || !box.hasSize) return false;
  final left = box.localToGlobal(Offset.zero).dx;
  return left > -0.5 && left < viewportW - 0.5;
}

/// Пейнтеры ТЕКУЩЕЙ страницы пейджера (соседние страницы смонтированы и
/// попадают в глобальные finder'ы — docs/ai/10-timeline.md «Тест-гочи»).
List<T> pagePainters<T>(WidgetTester tester) {
  final viewportW =
      tester.view.physicalSize.width / tester.view.devicePixelRatio;
  return tester
      .elementList(find.byWidgetPredicate(
        (w) => w is CustomPaint && w.painter is T,
      ))
      .where((el) => _inCurrentPage(el, viewportW))
      .map((el) => (el.widget as CustomPaint).painter as T)
      .toList();
}

/// Тексты текущей страницы пейджера.
Iterable<String> pageTexts(WidgetTester tester) {
  final viewportW =
      tester.view.physicalSize.width / tester.view.devicePixelRatio;
  return tester
      .elementList(find.byType(Text))
      .where((el) => _inCurrentPage(el, viewportW))
      .map((el) => (el.widget as Text).data ?? '');
}

void main() {
  // День фиксирован относительно «сейчас»: у копии «Занят» срок действия -
  // конец дела плюс месяц, абсолютная дата однажды сделала бы её
  // просроченной.
  final realNow = DateTime.now();
  final fixedDay = DateTime(realNow.year, realNow.month, realNow.day);
  DateTime at(int hour) =>
      DateTime(fixedDay.year, fixedDay.month, fixedDay.day, hour);
  final flowersRange = TimeRange(start: at(9), end: at(10));

  GraphResolver resolverFor(Map<String, Model> graph) {
    T? get<T extends Model>(String id) =>
        graph[id] is T ? graph[id] as T : null;
    return GraphResolver(get);
  }

  ResolvedContext overview(Map<String, Model> graph) => resolverFor(graph)
      .resolve(
        mode: TimelineMode.domainOverview,
        focusUserId: 'me',
        domainId: _domainId,
      );

  Map<String, Model> fullGraph() => {
        for (final m in buildDomainTaskGraph('me', today: fixedDay)) m.id: m,
      };

  SchedulableRef refOf(ResolvedContext resolved, String id) =>
      resolved.schedulables.singleWhere((r) => r.model.id == id);

  group('видимость в виде домена (slotVisibilityFor)', () {
    test('домен → список → задача: домен-предок найден, полный показ', () {
      final ref = refOf(overview(fullGraph()), 'task-flowers');
      expect(ref.domainIds, {_domainId},
          reason: 'домен — предок задачи на два уровня');
      expect(slotVisibilityFor(ref, domainId: _domainId), SlotVisibility.full,
          reason: 'задача домена показывается участникам полностью');
    });

    test('задача другого домена — маска, как и раньше', () {
      final graph = fullGraph();
      final other = Domain(id: 'domain-2', title: 'Работа', originatorId: 'me')
        ..parents['me'] = 'User';
      final otherList = TaskList(id: 'list-2', title: 'Работа')
        ..parents['domain-2'] = 'Domain';
      final report = Task(
        id: 'task-report',
        title: 'Отчёт',
        originatorId: 'me',
        timeRange: flowersRange,
      )..categoryLabel = 'На работе';
      otherList.addTask(report);
      graph.addAll({
        other.id: other,
        otherList.id: otherList,
        report.id: report,
      });
      // Задача видна на странице семьи только как моя нода (children
      // пользователя): в кластере страницы её нет.
      (graph['me'] as User).children[report.id] = report.type;

      final ref = refOf(overview(graph), 'task-report');
      expect(ref.domainIds, {'domain-2'});
      expect(slotVisibilityFor(ref, domainId: _domainId),
          SlotVisibility.categoryOnly,
          reason: 'чужое для страницы дело показывается меткой категории');
    });

    test('список не пришёл с синком — маска (закрытый отказ)', () {
      final graph = fullGraph()..remove('list-1');
      // Задача видна только через прямую ссылку на пользователя.
      (graph['me'] as User).children['task-flowers'] = 'Task';

      final ref = refOf(overview(graph), 'task-flowers');
      expect(ref.domainIds, isEmpty);
      expect(slotVisibilityFor(ref, domainId: _domainId),
          SlotVisibility.busyOnly,
          reason: 'домен не найден — не раскрываем');
    });

    test('копия «Занят» маскируется, хотя её домен и есть родитель', () {
      final copy = refOf(overview(fullGraph()), _copyIdOf());
      expect(copy.domainIds, {_domainId});
      expect(slotVisibilityFor(copy, domainId: _domainId),
          SlotVisibility.busyOnly,
          reason: 'копия экспонирования — всегда маска');
      expect(busyMaskLabel(copy), 'Занят • Личное время');
    });
  });

  group('нити группового вида (SchedulableRef.onThread)', () {
    late ResolvedContext resolved;
    setUpAll(() {
      resolved = overview(fullGraph());
    });

    test('в виде домена собраны задачи списка и копия «Занят»', () {
      expect(
        resolved.schedulables.map((r) => r.model.id),
        containsAll(['task-flowers', 'task-tickets', 'task-call', _copyIdOf()]),
      );
    });

    test('назначенная задача домена — только на нити исполнителя', () {
      final ref = refOf(resolved, 'task-flowers');
      expect(ref.isAssigned, isTrue);
      expect(ref.onThread(_daughter), isTrue);
      expect(ref.onThread('me'), isFalse,
          reason: 'мама не занята задачей дочери');
      expect(ref.threadUserIds(), {_daughter});
    });

    test('задача без исполнителя — на нити зрителя, общая для всех', () {
      final ref = refOf(resolved, 'task-tickets');
      expect(ref.isAssigned, isFalse);
      expect(ref.onThread('me'), isTrue);
      expect(ref.onThread(_daughter), isFalse);
      expect(ref.threadUserIds(), {'me'});
    });

    test('своя нода в кластере домена остаётся своей («ужин», события «+»)',
        () {
      // Линкована в оба места: в children пользователя и в домен.
      final graph = fullGraph();
      final dinner = TimelineEvent(
        id: 'event-dinner',
        title: 'Ужин',
        originatorId: 'me',
        timeRange: TimeRange(start: at(18), end: at(19)),
        participantIds: const [_daughter],
      )..parents[_domainId] = 'Domain';
      graph[dinner.id] = dinner;
      (graph['me'] as User).children[dinner.id] = dinner.type;
      (graph[_domainId] as Domain).children[dinner.id] = dinner.type;

      final ref = refOf(overview(graph), 'event-dinner');
      expect(ref.fromDomainCluster, isFalse,
          reason: 'прямая связь с пользователем — своя нода');
      expect(ref.onThread('me'), isTrue,
          reason: 'создатель не занесён в участников, но ужинает');
      expect(ref.onThread(_daughter), isTrue);
    });

    test('исполнитель один — пилюля только на его нити, даже если прежний '
        'исполнитель остался в участниках', () {
      // Данные прода: «математика», создатель — мама, исполнитель — дочь,
      // в участниках обе. Исполнитель важнее списка участников.
      final ref = refOf(resolved, 'task-homework');
      expect(ref.participantIds, ['me', _daughter]);
      expect(ref.owners, [_daughter]);
      expect(ref.onThread(_daughter), isTrue);
      expect(ref.onThread('me'), isFalse,
          reason: 'создатель, уже не исполнитель, задачей не занят');
      expect(ref.threadUserIds(), {_daughter});
    });

    test('обратный кейс: без исполнителя участники дают «парные» пилюли', () {
      final ref = refOf(resolved, 'task-shared');
      expect(ref.executorId, '');
      expect(ref.isAssigned, isTrue);
      expect(ref.onThread('me'), isTrue);
      expect(ref.onThread(_daughter), isTrue);
      expect(ref.threadUserIds(), {'me', _daughter});
    });

    test('копия «Занят» — на нити своего владельца', () {
      final copy = refOf(resolved, _copyIdOf());
      expect(copy.onThread(_daughter), isTrue);
      expect(copy.onThread('me'), isFalse);
    });

    test('своя нода с участниками — на моей нити и на нитях участников', () {
      // Своя нода приходит из children пользователя (первое вхождение до
      // дедупликации) — правило прежнее, как у «ужина» демо-графа.
      final dinner = TimelineEvent(
        id: 'event-dinner',
        title: 'Ужин',
        originatorId: 'me',
        timeRange: TimeRange(start: at(18), end: at(19)),
        participantIds: const [_daughter],
      );
      final ref = SchedulableRef(dinner, ownerUserId: 'me');
      expect(ref.isAssigned, isFalse);
      expect(ref.onThread('me'), isTrue);
      expect(ref.onThread(_daughter), isTrue);
      expect(ref.threadUserIds(), {'me', _daughter});
    });
  });

  group('личный день — только свои дела', () {
    late Set<String> ids;
    setUpAll(() {
      ids = resolverFor(fullGraph())
          .resolve(mode: TimelineMode.personalFocus, focusUserId: 'me')
          .schedulables
          .map((r) => r.model.id)
          .toSet();
    });

    test('назначенная другим задача домена в личный день не входит', () {
      expect(ids, isNot(contains('task-flowers')),
          reason: 'задача дочери не занимает мамино время');
      expect(ids, isNot(contains(_copyIdOf())),
          reason: 'чужой занятости на личной странице нет');
    });

    test('своя задача и задача без исполнителя остаются', () {
      expect(ids, containsAll(['task-call', 'task-tickets']));
      // Задача дочери: мама — только бывший исполнитель в списке участников.
      expect(ids, isNot(contains('task-homework')));
      // Общее дело без исполнителя — на месте у обоих.
      expect(ids, contains('task-shared'));
    });
  });

  group('экран таймлайна', () {
    Future<void> pumpView(WidgetTester tester) async {
      tester.view.physicalSize = const Size(1080, 2340);
      tester.view.devicePixelRatio = 3.0;
      addTearDown(tester.view.reset);
      final previousHandler = FlutterError.onError;
      FlutterError.onError = FlutterError.dumpErrorToConsole;
      addTearDown(() => FlutterError.onError = previousHandler);
      final now = DateTime.now();
      final today = DateTime(now.year, now.month, now.day);
      final store = MemoryLocalStorage()
        ..seed(buildDomainTaskGraph('me', today: today));
      final repo = FakeRepository.custom(store, User(id: 'me', name: 'Мама'));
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

    /// Один свайп влево: «Лично» → страница единственного домена (узнаём
    /// по нитям группы). Серия конечных pump вместо pumpAndSettle.
    Future<void> openDomainPage(WidgetTester tester) async {
      bool onDomain() =>
          pagePainters<ParticipantThreadPainter>(tester).isNotEmpty;
      for (var swipe = 0; swipe < 3 && !onDomain(); swipe++) {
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
      expect(onDomain(), isTrue,
          reason: 'страница домена не открылась за 3 свайпа');
    }

    dynamic stateOf(WidgetTester tester) =>
        tester.state(find.byType(LifeTimelineView));

    testWidgets(
        'вид домена: задача домена — цветная пилюля на нити исполнителя и '
        'полная карточка; копия «Занят» — по-прежнему маска', (tester) async {
      await pumpView(tester);
      await openDomainPage(tester);
      final now = DateTime.now();
      DateTime todayAt(int hour) =>
          DateTime(now.year, now.month, now.day, hour);
      final flowersRange =
          TimeRange(start: todayAt(9), end: todayAt(10));
      final ticketsRange =
          TimeRange(start: todayAt(11), end: todayAt(12));
      final yogaRange = TimeRange(start: todayAt(13), end: todayAt(14));

      // Нити: мама первой, затем дочь.
      final threads = pagePainters<ParticipantThreadPainter>(tester);
      expect(threads.length, 2, reason: 'в домене две нити: мама и дочь');
      final mine = threads[0].capsules;
      final daughters = threads[1].capsules;
      final flowersPill =
          daughters.where((c) => c.$1 == flowersRange).toList();
      expect(flowersPill, hasLength(1),
          reason: 'пилюля задачи — на нити исполнителя');
      expect(flowersPill.single.$3, isFalse,
          reason: 'пилюля задачи домена не маскирована');
      expect(flowersPill.single.$2, domainColor(_domainId),
          reason: 'цвет пилюли — цвет домена');
      expect(mine.where((c) => c.$1 == flowersRange), isEmpty,
          reason: 'мама не занята задачей дочери');
      expect(
        mine.any((c) => c.$1 == ticketsRange && !c.$3),
        isTrue,
        reason: 'задача без исполнителя — общая, стоит на нити зрителя',
      );
      expect(
        daughters.any((c) => c.$1 == yogaRange && c.$3),
        isTrue,
        reason: 'копия «Занят» на нити дочери — маска',
      );
      expect(mine.any((c) => c.$1 == yogaRange), isFalse,
          reason: 'личное дело дочери не встаёт на маминою нить');

      // Как в проде: в участниках обе, исполнитель один (дочь) — пилюля
      // только на её нити.
      final homeworkRange =
          TimeRange(start: todayAt(17), end: todayAt(18));
      final sharedRange = TimeRange(start: todayAt(19), end: todayAt(20));
      expect(mine.any((c) => c.$1 == homeworkRange), isFalse,
          reason: 'мама — прежний исполнитель в списке участников, пилюли нет');
      expect(daughters.any((c) => c.$1 == homeworkRange && !c.$3), isTrue,
          reason: 'исполнитель — пилюля на его нити');
      expect(mine.any((c) => c.$1 == sharedRange), isTrue,
          reason: 'общее дело без исполнителя — на обеих нитях');
      expect(daughters.any((c) => c.$1 == sharedRange), isTrue,
          reason: 'общее дело без исполнителя — «парные» пилюли остаются');

      // Карточки: заголовок только на странице исполнителя.
      expect(pageTexts(tester), isNot(contains('Полить цветы')),
          reason: 'на странице мамы нет карточки задачи дочери');
      stateOf(tester).debugSetSelectedUser(_daughter);
      await tester.pump();
      await tester.pump(const Duration(seconds: 1));
      expect(pageTexts(tester), contains('Полить цветы'),
          reason: 'исполнителю задача видна полностью, с названием');
      expect(pageTexts(tester), contains('Занят • Личное время'),
          reason: 'личное дело дочери — маска даже на её странице');
      expect(
        pageTexts(tester),
        isNot(contains('Йога')),
        reason: 'название личного дела копия не раскрывает',
      );
    });

    testWidgets(
        'личная страница: чужой назначенной задачи нет, своя и общая '
        'на месте', (tester) async {
      await pumpView(tester);
      final texts = pageTexts(tester);
      expect(texts, isNot(contains('Полить цветы')),
          reason: 'задача дочери не занимает мамин личный день');
      expect(texts, contains('Купить билеты'),
          reason: 'задача без исполнителя — общая, остаётся');
      expect(texts, contains('Мой звонок'), reason: 'своя задача на месте');
      expect(texts, isNot(contains('математика')),
          reason: 'мама — прежний исполнитель в списке участников, не исполнитель');
      expect(texts, contains('Убрать квартиру'),
          reason: 'общее дело без исполнителя — на месте у обоих');
    });
  });
}
