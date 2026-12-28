// Доменная задача в таймлайне: видимость в виде домена, нити группового
// вида и личный день (живая пара 23.12.2026: задача домена в списке
// рисовалась серым «Занят • Личное время»).
import 'package:kinnee/repository/models/models.dart';
import 'package:kinnee/repository/repository.dart';
import 'package:kinnee/timeline/coordinate_mapper.dart';
import 'package:kinnee/timeline/graph_resolver.dart';
import 'package:kinnee/timeline/schedule_engine.dart';
import 'package:kinnee/ui/l10n/app_localizations.dart';
import 'package:kinnee/ui/theme/app_theme.dart' show TimelinePalette;
import 'package:kinnee/ui/timeline/life_timeline_screen.dart';
import 'package:kinnee/ui/timeline/timeline_painters.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

import '../testing/memory_local_storage.dart';

// Цвет домена по id (`domainColor`): id подобран так, чтобы цвет не
// совпадал с янтарём статусной палитры (0xFFFF9F0A — он же оранжевый в
// палитре доменов): иначе проверки «броской» пилюли по цвету проходили бы
// случайно. Для оранжевых доменов пилюлю «нужен исполнитель» отличают
// ореол, значок и рамка карточки.
const _domainId = 'dom-home';
const _daughter = 'daughter';
const _yogaId = 'event-daughter-yoga';

String _copyIdOf() => Exposition.busyCopyId(_yogaId, _domainId);

/// Минимальный граф: домен «Семья» (мама + дочь), в домене — список с
/// задачами. Задачи создаются списком (Домен → Список → Задача): прямой
/// ссылки на домен у них нет.
///
/// [meId] - тот, чьи это данные (модель «я» устройства), [partnerId] -
/// второй участник. Зеркальный граф для взгляда второго участника:
/// `buildDomainTaskGraph('daughter', today: ..., partnerId: 'me')` - роли
/// задач те же, меняется только точка зрения.
List<Model> buildDomainTaskGraph(
  String meId, {
  required DateTime today,
  String partnerId = _daughter,
}) {
  DateTime at(int hour) =>
      DateTime(today.year, today.month, today.day, hour);
  final me = User(id: meId, name: 'Мама');
  final domain = Domain(
    id: _domainId,
    title: 'Семья',
    originatorId: meId,
    participantsIds: [meId, partnerId],
  );
  domain.parents[meId] = 'User';
  me.children[_domainId] = 'Domain';
  // Чужая User-модель приватна: в домене лежит профиль участника (id + имя)
  // — карточка для нити группы.
  final profile = MemberProfile(
    id: Exposition.profileId(partnerId, _domainId),
    userId: partnerId,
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
    executorId: partnerId,
    timeRange: TimeRange(start: at(9), end: at(10)),
    participantIds: [partnerId],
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
    executorId: partnerId,
    timeRange: TimeRange(start: at(17), end: at(18)),
    participantIds: [meId, partnerId],
  );
  // Общее дело без исполнителя: оба участника — «парные» пилюли.
  final shared = Task(
    id: 'task-shared',
    title: 'Убрать квартиру',
    originatorId: meId,
    timeRange: TimeRange(start: at(19), end: at(20)),
    participantIds: [meId, partnerId],
  );
  // Необработанная: ни исполнителя, ни времени - на таймлайне её нет.
  final raw = Task(id: 'task-raw', title: 'Черновик', originatorId: meId);
  // Назначенная, но без времени: ждёт своего окна, на таймлайне её нет.
  final later = Task(
    id: 'task-later',
    title: 'Позвонить завтра',
    originatorId: meId,
    executorId: partnerId,
    participantIds: [partnerId],
  );
  // Общее событие «+» (у событий исполнителя нет): «парные» пилюли по
  // участникам, без «нужен исполнитель».
  final walk = TimelineEvent(
    id: 'event-walk',
    title: 'Прогулка',
    originatorId: partnerId,
    timeRange: TimeRange(start: at(20), end: at(21)),
    participantIds: [meId, partnerId],
  )..parents[_domainId] = 'Domain';
  domain.children[walk.id] = walk.type;
  list
    ..addTask(raw)
    ..addTask(later)
    ..addTask(flowers)
    ..addTask(tickets)
    ..addTask(call)
    ..addTask(homework)
    ..addTask(shared);

  // Личное дело дочери: в домене — маскированная копия «Занят».
  final yoga = TimelineEvent(
    id: _yogaId,
    title: 'Йога',
    originatorId: partnerId,
    timeRange: TimeRange(start: at(13), end: at(14)),
  );
  final copy = Exposition.maskedBusyCopy(
    yoga,
    copyId: Exposition.busyCopyId(yoga.id, _domainId),
    domainId: _domainId,
    ownerId: partnerId,
  );
  domain.children[copy.id] = copy.type;

  return [
    me,
    domain,
    profile,
    list,
    flowers,
    tickets,
    call,
    homework,
    shared,
    raw,
    later,
    walk,
    copy,
  ];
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

/// Виджеты типа [T] на текущей странице пейджера.
List<T> pageWidgets<T extends Widget>(WidgetTester tester) {
  final viewportW =
      tester.view.physicalSize.width / tester.view.devicePixelRatio;
  return tester
      .elementList(find.byType(T))
      .where((el) => _inCurrentPage(el, viewportW))
      .map((el) => el.widget as T)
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

  group('три состояния дела на таймлайне', () {
    late ResolvedContext group;
    late ResolvedContext personal;
    setUpAll(() {
      group = overview(fullGraph());
      personal = resolverFor(fullGraph())
          .resolve(mode: TimelineMode.personalFocus, focusUserId: 'me');
    });
    Set<String> ids(ResolvedContext r) =>
        r.schedulables.map((x) => x.model.id).toSet();

    test('исполнитель назван — его нить, не «нужен исполнитель»', () {
      final ref = refOf(group, 'task-flowers');
      expect(ref.needsExecutor, isFalse);
      expect(ref.onThread(_daughter), isTrue);
      expect(ref.onThread('me'), isFalse);
    });

    test('исполнителя нет, время стоит, участников нет — «нужен '
        'исполнитель» на нити зрителя', () {
      final ref = refOf(group, 'task-tickets');
      expect(ref.needsExecutor, isTrue);
      expect(ref.onThread('me'), isTrue);
      expect(ref.onThread(_daughter), isFalse);
    });

    test('исполнителя нет, время и участники есть — «нужен исполнитель» '
        'на нитях участников', () {
      final ref = refOf(group, 'task-shared');
      expect(ref.needsExecutor, isTrue);
      expect(ref.onThread('me'), isTrue);
      expect(ref.onThread(_daughter), isTrue);
    });

    test('исполнителя нет и времени нет — необработанная, на таймлайне '
        'её нет (в любом режиме и без окна)', () {
      expect(ids(group), isNot(contains('task-raw')));
      expect(ids(personal), isNot(contains('task-raw')));
    });

    test('назначенная без времени тоже не на таймлайне', () {
      expect(ids(group), isNot(contains('task-later')));
      expect(ids(personal), isNot(contains('task-later')));
    });

    test('личный день: «нужен исполнитель» приходит и туда', () {
      expect(refOf(personal, 'task-tickets').needsExecutor, isTrue);
      expect(refOf(personal, 'task-shared').needsExecutor, isTrue);
    });

    test('обратные: копия «Занят», событие «+», своё дело — без «нужен '
        'исполнитель»', () {
      // У копии исполнитель стёрт маскировкой — она остаётся маской.
      final copy = refOf(group, _copyIdOf());
      expect(copy.executorId, '');
      expect(copy.needsExecutor, isFalse);
      expect(slotVisibilityFor(copy, domainId: _domainId),
          SlotVisibility.busyOnly);
      // Событие «+» с участниками и без исполнителя — «парные» пилюли.
      final walk = refOf(group, 'event-walk');
      expect(walk.needsExecutor, isFalse);
      expect(walk.onThread('me'), isTrue);
      expect(walk.onThread(_daughter), isTrue);
      // Своя задача без исполнителя (личный список) — не «нужен
      // исполнитель»: она моя по построению.
      final mine = SchedulableRef(
        Task(
          id: 'task-mine',
          title: 'Своё',
          originatorId: 'me',
          timeRange: TimeRange(start: at(12), end: at(13)),
        ),
        ownerUserId: 'me',
      );
      expect(mine.needsExecutor, isFalse);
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
    /// [viewerId] — чьи это данные; по умолчанию мама, зеркальный взгляд
    /// дочери — `viewerId: _daughter, partnerId: 'me'`.
    Future<void> pumpView(
      WidgetTester tester, {
      String viewerId = 'me',
      String partnerId = _daughter,
    }) async {
      tester.view.physicalSize = const Size(1080, 2340);
      tester.view.devicePixelRatio = 3.0;
      addTearDown(tester.view.reset);
      final previousHandler = FlutterError.onError;
      FlutterError.onError = FlutterError.dumpErrorToConsole;
      addTearDown(() => FlutterError.onError = previousHandler);
      final now = DateTime.now();
      final today = DateTime(now.year, now.month, now.day);
      final store = MemoryLocalStorage()
        ..seed(buildDomainTaskGraph(viewerId,
            today: today, partnerId: partnerId));
      final repo = FakeRepository.custom(
          store, User(id: viewerId, name: viewerId == 'me' ? 'Мама' : 'Дочь'));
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
        'вид домена: задачи домена — цветные пилюли на нитях хозяев, '
        'карточки видны всем; копия «Занят» — по-прежнему маска',
        (tester) async {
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

      // «Нужен исполнитель» (время стоит, исполнитель не назван): янтарь
      // статусной палитры, ореол и значок поручения вместо иконки события.
      final ticketsCapsule = mine.firstWhere((c) => c.$1 == ticketsRange);
      expect(ticketsCapsule.$2, TimelinePalette.statusHunger,
          reason: 'броская пилюля — янтарь, новых цветов нет');
      final ticketsKey = TimelineCoordinateMapper.keyForRange(
          CompressOrigin.event, ticketsRange);
      expect(threads[0].attentionKeys, contains(ticketsKey),
          reason: 'вокруг пилюли — ореол');
      expect(threads[0].icons[mine.indexOf(ticketsCapsule)],
          Icons.assignment_ind_outlined);
      final flowersKey = TimelineCoordinateMapper.keyForRange(
          CompressOrigin.event, flowersRange);
      expect(threads[1].attentionKeys, isNot(contains(flowersKey)),
          reason: 'у задачи с исполнителем ореола нет');
      expect(flowersPill.single.$2, isNot(TimelinePalette.statusHunger));
      // Карточка на моей странице (общая задача стоит на моей нити):
      // значок поручения справа.
      expect(
        pageWidgets<Icon>(tester).any((w) => w.icon == Icons.assignment_ind_outlined),
        isTrue,
        reason: 'карточка «нужен исполнитель» подчёркнута значком поручения',
      );

      // Карточки — каноническая семантика (26.12.2026): задачи домена видны
      // ВСЕМ участникам всегда, полной карточкой и без выделения нити.
      // Мама (нить выделена по умолчанию) читает и свою задачу, и дочкину.
      expect(pageTexts(tester), contains('Полить цветы'),
          reason: 'задача дочери видна маме полной карточкой без выделения');
      expect(pageTexts(tester), contains('Мой звонок'),
          reason: 'своя задача — полная карточка');
      expect(pageTexts(tester), contains('Занят • Личное время'),
          reason: 'личное дело дочери — маска: приватность по настройкам копии');
      expect(
        pageTexts(tester),
        isNot(contains('Йога')),
        reason: 'название личного дела копия не раскрывает',
      );
      // Выделение нити ничего не прячет и не добавляет: карточки те же.
      final before = pageTexts(tester).where((t) => t.isNotEmpty).toList()
        ..sort();
      stateOf(tester).debugSetSelectedUser(_daughter);
      await tester.pump();
      await tester.pump(const Duration(seconds: 1));
      final after = pageTexts(tester).where((t) => t.isNotEmpty).toList()
        ..sort();
      expect(after, before, reason: 'выделение нити набор карточек не меняет');
    });

    testWidgets(
        'вид домена глазами дочери: обе задачи домена видны без выделения, '
        'своя — в своей колонке, мамина — в маминой', (tester) async {
      await pumpView(tester, viewerId: _daughter, partnerId: 'me');
      await openDomainPage(tester);
      final now = DateTime.now();
      DateTime todayAt(int hour) =>
          DateTime(now.year, now.month, now.day, hour);
      final flowersRange =
          TimeRange(start: todayAt(9), end: todayAt(10));
      final callRange = TimeRange(start: todayAt(15), end: todayAt(16));

      // Нити: дочь первой (она «я» устройства), затем мама. В зеркальном
      // графе «Полить цветы» назначена партнёру (маме), «Мой звонок» —
      // самой дочери.
      final threads = pagePainters<ParticipantThreadPainter>(tester);
      expect(threads.length, 2, reason: 'в домене две нити: дочь и мама');
      final mine = threads[0].capsules;
      final moms = threads[1].capsules;
      expect(mine.any((c) => c.$1 == callRange && !c.$3), isTrue,
          reason: 'своя задача — пилюля в своей колонке');
      expect(moms.any((c) => c.$1 == callRange), isFalse);
      expect(moms.any((c) => c.$1 == flowersRange && !c.$3), isTrue,
          reason: 'мамина задача — пилюля в маминой колонке');
      expect(mine.any((c) => c.$1 == flowersRange), isFalse);

      // Карточки обеих задач дочь читает без выделения маминой нити.
      final texts = pageTexts(tester);
      expect(texts, contains('Мой звонок'), reason: 'своя задача');
      expect(texts, contains('Полить цветы'),
          reason: 'мамина задача видна дочери полной карточкой');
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
      expect(texts, isNot(contains('Черновик')),
          reason: 'необработанная задача (нет времени) — не на таймлайне');
      // «Нужен исполнитель» и в личном дне: янтарь, значок поручения, ореол.
      final now = DateTime.now();
      final ticketsRange = TimeRange(
          start: DateTime(now.year, now.month, now.day, 11),
          end: DateTime(now.year, now.month, now.day, 12));
      final axis = pagePainters<LifeAxisPainter>(tester).first;
      final pill = axis.pills.firstWhere((p) => p.$1 == ticketsRange);
      expect(pill.$2, TimelinePalette.statusHunger);
      expect(pill.$3, Icons.assignment_ind_outlined);
      expect(
        axis.attentionKeys,
        contains(TimelineCoordinateMapper.keyForRange(
            CompressOrigin.event, ticketsRange)),
      );
      expect(
        pageWidgets<Icon>(tester).any((w) => w.icon == Icons.assignment_ind_outlined),
        isTrue,
      );
    });
  });
}
