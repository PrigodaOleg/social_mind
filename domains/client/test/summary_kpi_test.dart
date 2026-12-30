// RFC #191, этап 2: KPI-виджеты «Сводки» — панель «Что происходит»
// (Просрочено / Входящие / Необработанные) и панель «Сегодня» (задачи с
// дедлайном, тайлы #168).
//
// Кириллические подписи в widget-тестах: ширина 800 + textScale 0.75,
// локаль ru (грабли AGENTS «Widget-тесты с кириллическими подписями»).
// Границы слотов бенто — по прямоугольникам панелей (как в
// adaptive_layout_test.dart).
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:kinnee/repository/repository.dart';
import 'package:kinnee/state/state.dart';
import 'package:kinnee/ui/l10n/app_localizations.dart';
import 'package:kinnee/ui/navigation.dart';
import 'package:kinnee/ui/pages/home.dart';

import 'invitation_feedback_test.dart';
import 'testing/memory_local_storage.dart';

/// Фиксированное «сейчас»: 30.12.2026 12:00 — дедлайны сидов считаются от
/// него (тот же приём, что TaskListTile.now).
DateTime _fixedNow() => DateTime(2026, 12, 30, 12);

DateTime _todayAt(int hour) =>
    DateTime(2026, 12, 30, hour);

/// Репозиторий с задачами: личный список l1 (t1 сегодня, t2 вчера —
/// просрочено) и список домена d1 — l2 (t3 сегодня, исполнитель «я»).
Repository _repoWithTasks({
  List<Model>? instead,
}) {
  final models = instead ?? _seedWithTasks();
  final storage = MemoryLocalStorage();
  storage.seed(models);
  final repo = Repository(localStorage: storage);
  repo.knownRemoteStorages.clear();
  repo.myId = 'me';
  // late остаётся true: postponeSync из чтений «Сводки» — no-op, тест не
  // оставляет таймеров синка (грабли AGENTS «живой Repository» в тестах).
  return repo;
}

/// Сид с задачами: связи children у моделей проставляются мутацией после
/// конструктора (User/Domain не принимают children параметром).
List<Model> _seedWithTasks() {
  final me = User(id: 'me', name: 'Маша', domainsIds: ['d1']);
  me.children['l1'] = 'TaskList';
  final family = Domain(id: 'd1', title: 'Семья', originatorId: 'me');
  family.children['l2'] = 'TaskList';
  return [
    me,
    family,
    TaskList(
      id: 'l1',
      title: 'Личное',
      tasks: {'t1': 'Task', 't2': 'Task'},
    ),
    TaskList(
      id: 'l2',
      title: 'Семейное',
      tasks: {'t3': 'Task'},
    ),
    Task(
      id: 't1',
      title: 'Полить цветы',
      originatorId: 'me',
      dueAt: _todayAt(18),
    ),
    Task(
      id: 't2',
      title: 'Позвонить бабушке',
      originatorId: 'me',
      dueAt: DateTime(2026, 12, 29, 10),
    ),
    Task(
      id: 't3',
      title: 'Купить хлеб',
      originatorId: 'me',
      executorId: 'me',
      dueAt: _todayAt(9),
    ),
  ];
}

/// Обработка событий bloc'а без pump'а (plain test): два нулевых таймера
/// гарантированно выплёскивают очередь микротасков события.
Future<void> _settle() async {
  await Future<void>.delayed(Duration.zero);
  await Future<void>.delayed(Duration.zero);
}

/// Сид «просрочка в двух списках»: связи children — мутацией (User/Domain
/// не принимают children параметром).
User _multiListUser() {
  final me = User(id: 'me', name: 'Маша', domainsIds: ['d1']);
  me.children['l1'] = 'TaskList';
  return me;
}

Domain _multiListDomain() {
  final family = Domain(id: 'd1', title: 'Семья', originatorId: 'me');
  family.children['l2'] = 'TaskList';
  return family;
}

Widget _stubPage(Repository r, {String? id}) => Text('page:${id ?? ''}');

Future<AppRouterDelegate> _pump(
  WidgetTester tester,
  Repository repo, {
  Size size = const Size(800, 1400),
}) async {
  final delegate = AppRouterDelegate(
    loginRoutePath: '/login',
    initialRoute: (
      path: '/splash',
      constructor: (Repository r) => const Text('splash-page'),
      args: {},
    ),
    unknownRoute: (
      path: '/unknown',
      constructor: (Repository r) => const Text('unknown-page'),
      args: {},
    ),
    routes: {
      '/home': (Repository r) => HomePage(r, summaryNow: _fixedNow),
      '/tasklist': _stubPage,
      '/tasklists': _stubPage,
      '/invitations': _stubPage,
      '/life-timeline': _stubPage,
      '/domains': _stubPage,
      '/domain': _stubPage,
      '/contacts': _stubPage,
      '/notifications': _stubPage,
      '/user_profile': _stubPage,
    },
  );
  delegate.repository = repo;

  tester.view.physicalSize = size;
  tester.view.devicePixelRatio = 1.0;
  addTearDown(tester.view.reset);
  tester.platformDispatcher.textScaleFactorTestValue = 0.75;
  addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);

  await tester.pumpWidget(MaterialApp.router(
    locale: const Locale('ru'),
    localizationsDelegates: AppLocalizations.localizationsDelegates,
    supportedLocales: AppLocalizations.supportedLocales,
    routerDelegate: delegate,
    routeInformationParser: AppRouteInformationParser(),
  ));
  await tester.pumpAndSettle();
  await delegate.pushNamed('/home');
  await tester.pumpAndSettle();
  return delegate;
}

Rect _rectOf(WidgetTester tester, Key key) => tester.getRect(find.byKey(key));

void main() {
  group('SummaryBloc: отбор «сегодня/просрочено» (локальный расчёт)', () {
    test('дедлайны попадают в свои секции, завершённые — никуда', () async {
      final repo = _repoWithTasks();
      final bloc = SummaryBloc(repository: repo, nowSource: _fixedNow);
      bloc.add(const SummaryStateInitRequested());
      await _settle();
      final state = bloc.state;

      // «Сегодня»: t1 и t3; порядок — по спискам (l1 раньше l2).
      expect(
        [for (final e in state.today) e.task.id],
        ['t1', 't3'],
      );
      // «Просрочено»: t2 (вчера).
      expect([for (final e in state.overdue) e.task.id], ['t2']);
      // Каждая запись помнит свой список — тап ведёт на страницу списка.
      expect(state.today.first.listId, 'l1');
      expect(state.today.last.listId, 'l2');

      // «Необработанные» = бэклог таймлайна (collectBacklog): у всех трёх
      // задач время (timeRange) ещё не стоит — все три в выборке.
      expect(state.backlogCount, 3);

      await bloc.close();
    });

    test('границы суток: полночь сегодня — «сегодня», полночь вчера — '
        '«просрочено», завтра — ни туда ни сюда', () async {
      final boundaryUser =
          User(id: 'me', name: 'Маша');
      boundaryUser.children['l1'] = 'TaskList';
      final models = [
        boundaryUser,
        TaskList(id: 'l1', title: 'Личное', tasks: {
          'tMidnight': 'Task',
          'tBefore': 'Task',
          'tTomorrow': 'Task',
        }),
        Task(
          id: 'tMidnight',
          title: 'Ровно в полночь',
          originatorId: 'me',
          dueAt: DateTime(2026, 12, 30),
        ),
        Task(
          id: 'tBefore',
          title: 'Перед полночью',
          originatorId: 'me',
          dueAt: DateTime(2026, 12, 29, 23, 59, 59, 999),
        ),
        Task(
          id: 'tTomorrow',
          title: 'Завтра',
          originatorId: 'me',
          dueAt: DateTime(2026, 12, 31, 9),
        ),
      ];
      final repo = _repoWithTasks(instead: models);
      final bloc = SummaryBloc(repository: repo, nowSource: _fixedNow);
      bloc.add(const SummaryStateInitRequested());
      await _settle();

      expect([for (final e in bloc.state.today) e.task.id], ['tMidnight']);
      expect([for (final e in bloc.state.overdue) e.task.id], ['tBefore']);

      await bloc.close();
    });

    test('чекбокс с «Сводки» завершает задачу (семантика списка задач)',
        () async {
      final repo = _repoWithTasks();
      final bloc = SummaryBloc(repository: repo, nowSource: _fixedNow);
      bloc.add(const SummaryStateInitRequested());
      await _settle();

      final t1 = bloc.state.today.first.task;
      bloc.add(SummaryTaskCompletionRequested(t1, true));
      await _settle();

      expect(
        [for (final e in bloc.state.today) e.task.id],
        ['t3'],
      );
      // Сохранение прошло локально (local-first, как в TaskListBloc).
      final stored = repo.localStorage.getItem(id: 't1') as Task;
      expect(stored.isCompleted, isTrue);
      expect(stored.completedAt, isNotNull);

      await bloc.close();
    });
  });

  group('SummaryBloc: счётчик «Входящих» (сервисный предикат #201, без '
      'периодики)', () {
    test('готовый транспорт: счёт actionable-приглашений инбокса',
        () async {
      final storage = MemoryLocalStorage();
      storage.seed([User(id: 'me', name: 'Маша')]);
      final remote = ControllableRemoteStorage();
      final repo = Repository(
          localStorage: storage, remoteStorages: {'rs': remote});
      repo.myId = 'me';
      await remote.saveRaw(
        'invitations/by-user/me/inv1',
        Invitation(
          id: 'inv1',
          originatorId: 'user2',
          inviteeId: 'me',
          title: 'Знакомство с Аней',
        ).toJson(),
      );
      await remote.saveRaw(
        'invitations/by-user/me/inv2',
        Invitation(
          id: 'inv2',
          originatorId: 'user3',
          inviteeId: 'me',
          title: 'Знакомство с Борей',
        ).toJson(),
      );

      final bloc = SummaryBloc(repository: repo, nowSource: _fixedNow);
      bloc.add(const SummaryStateInitRequested());
      await _settle();

      expect(bloc.state.incomingCount, 2);

      await bloc.close();
      await remote.connectionController.close();
    });

    test('транспорт не готов: счётчик не читается; готовность пришла — '
        'перечитка по событию соединения, не по таймеру', () async {
      final storage = MemoryLocalStorage();
      storage.seed([User(id: 'me', name: 'Маша')]);
      final remote = ControllableRemoteStorage();
      final repo = Repository(
          localStorage: storage, remoteStorages: {'rs': remote});
      repo.myId = 'me';
      await remote.saveRaw(
        'invitations/by-user/me/inv1',
        Invitation(
          id: 'inv1',
          originatorId: 'user2',
          inviteeId: 'me',
          title: 'Знакомство с Аней',
        ).toJson(),
      );

      // Старт офлайн: счётчик честный ноль, чтения нет.
      remote.ready = false;
      final bloc = SummaryBloc(repository: repo, nowSource: _fixedNow);
      bloc.add(const SummaryStateInitRequested());
      await _settle();
      expect(bloc.state.incomingCount, 0);

      // Транспорт ожил и соединение вспыхнуло — событийная перечитка.
      remote.ready = true;
      remote.connectionController.add(true);
      await _settle();
      await _settle();
      expect(bloc.state.incomingCount, 1);

      await bloc.close();
      await remote.connectionController.close();
    });
  });

  group('KPI-панель и «Сегодня» (widget)', () {
    testWidgets('счётчики из данных: Просрочено 1, задача в «Сегодня» с '
        'дедлайном и исполнителем «Вы»', (tester) async {
      final repo = _repoWithTasks();
      await _pump(tester, repo);

      // Заголовок «Сегодня» со счётчиком.
      expect(find.text('Сегодня · 2'), findsOneWidget);
      // Плитки задач с дедлайнами — переиспользованный тайл #168.
      expect(find.byKey(HomePage.todayTaskKey('t1')), findsOneWidget);
      expect(find.byKey(HomePage.todayTaskKey('t3')), findsOneWidget);
      // Подпись исполнителя: свой — «Вы» (taskTileYou).
      expect(find.descendant(
          of: find.byKey(HomePage.todayTaskKey('t3')),
          matching: find.text('Вы')), findsOneWidget);
      // KPI: просрочка 1 (t2), входящие 0, необработанные 3.
      expect(find.descendant(
          of: find.byKey(HomePage.kpiOverdueKey),
          matching: find.text('1')), findsOneWidget);
      expect(find.descendant(
          of: find.byKey(HomePage.kpiIncomingKey),
          matching: find.text('0')), findsOneWidget);
      expect(find.descendant(
          of: find.byKey(HomePage.kpiBacklogKey),
          matching: find.text('3')), findsOneWidget);
    });

    testWidgets('пустые состояния — данные, не заглушки: «На сегодня всё '
        'чисто», нули в KPI', (tester) async {
      final repo = _repoWithTasks(instead: [
        User(id: 'me', name: 'Маша', domainsIds: ['d1']),
        Domain(id: 'd1', title: 'Семья', originatorId: 'me'),
      ]);
      await _pump(tester, repo);

      expect(find.byKey(HomePage.todayEmptyKey), findsOneWidget);
      expect(find.text('На сегодня всё чисто'), findsOneWidget);
      expect(find.descendant(
          of: find.byKey(HomePage.kpiOverdueKey),
          matching: find.text('0')), findsOneWidget);
      // Ноль просрочки — без перехода (шеврона нет).
      expect(find.descendant(
          of: find.byKey(HomePage.kpiOverdueKey),
          matching: find.byIcon(Icons.chevron_right)), findsNothing);
    });

    testWidgets('тап по задаче ведёт на страницу её списка', (tester) async {
      final repo = _repoWithTasks();
      final delegate = await _pump(tester, repo);

      await tester.tap(find.byKey(HomePage.todayTaskKey('t3')));
      await tester.pumpAndSettle();

      // Список задачи l2 — корень пути '/tasklist', id в args.
      expect(delegate.navStack.last.path, '/tasklist');
      expect(delegate.navStack.last.args['id'], 'l2');
    });

    testWidgets('Просрочено в одном списке: тап открывает этот список',
        (tester) async {
      final repo = _repoWithTasks();
      final delegate = await _pump(tester, repo);

      await tester.tap(find.byKey(HomePage.kpiOverdueKey));
      await tester.pumpAndSettle();

      expect(delegate.navStack.last.path, '/tasklist');
      expect(delegate.navStack.last.args['id'], 'l1');
    });

    testWidgets('Просрочено в нескольких списках: тап открывает обзор '
        'списков', (tester) async {
      final now = _fixedNow();
      final repo = _repoWithTasks(instead: [
        _multiListUser(),
        _multiListDomain(),
        TaskList(id: 'l1', title: 'Личное', tasks: {'t2': 'Task'}),
        TaskList(id: 'l2', title: 'Семейное', tasks: {'t4': 'Task'}),
        Task(
          id: 't2',
          title: 'Позвонить бабушке',
          originatorId: 'me',
          dueAt: DateTime(2026, 12, 29, 10),
        ),
        Task(
          id: 't4',
          title: 'Отнести посылку',
          originatorId: 'me',
          dueAt: now.subtract(const Duration(hours: 30)),
        ),
      ]);
      final delegate = await _pump(tester, repo);

      await tester.tap(find.byKey(HomePage.kpiOverdueKey));
      await tester.pumpAndSettle();

      expect(delegate.navStack.last.path, '/tasklists');
    });

    testWidgets('Входящие и Необработанные ведут в инбокс и на Расписание',
        (tester) async {
      final repo = _repoWithTasks();
      final delegate = await _pump(tester, repo);

      await tester.tap(find.byKey(HomePage.kpiIncomingKey));
      await tester.pumpAndSettle();
      expect(delegate.navStack.last.path, '/invitations');

      delegate.historyBack();
      await tester.pumpAndSettle();

      await tester.tap(find.byKey(HomePage.kpiBacklogKey));
      await tester.pumpAndSettle();
      expect(delegate.navStack.last.path, '/life-timeline');
    });

    testWidgets('чекбокс с «Сводки»: задача уходит из «Сегодня»',
        (tester) async {
      final repo = _repoWithTasks();
      await _pump(tester, repo);

      await tester.tap(find.descendant(
        of: find.byKey(HomePage.todayTaskKey('t1')),
        matching: find.byType(Checkbox),
      ));
      await tester.pumpAndSettle();

      expect(find.byKey(HomePage.todayTaskKey('t1')), findsNothing);
      expect(find.text('Сегодня · 1'), findsOneWidget);
    });
  });

  group('Адаптация KPI-панелей по слотам', () {
    testWidgets('Compact: KPI над «Сегодня», обе на всю ширину',
        (tester) async {
      final repo = _repoWithTasks();
      await _pump(tester, repo, size: const Size(500, 1400));

      final kpi = _rectOf(tester, HomePage.kpiSectionKey);
      final today = _rectOf(tester, HomePage.todaySectionKey);
      expect(kpi.top, lessThan(today.top));
      expect(kpi.left, today.left);
      expect(kpi.right, today.right);
    });

    testWidgets('Medium: бенто-ряд «Сегодня» (2/3) + KPI (1/3), панели '
        'одной высоты', (tester) async {
      final repo = _repoWithTasks();
      await _pump(tester, repo, size: const Size(800, 1400));

      final kpi = _rectOf(tester, HomePage.kpiSectionKey);
      final today = _rectOf(tester, HomePage.todaySectionKey);
      // Ряд: «Сегодня» слева, KPI справа.
      expect(today.right, lessThan(kpi.left));
      // Панели ряда одной высоты (IntrinsicHeight + stretch).
      expect(today.top, closeTo(kpi.top, 1));
      expect(today.bottom, closeTo(kpi.bottom, 1));
    });

    testWidgets('Expanded: тот же ряд KPI на 1200dp, «Сегодня» шире KPI',
        (tester) async {
      final repo = _repoWithTasks();
      await _pump(tester, repo, size: const Size(1200, 1400));

      final kpi = _rectOf(tester, HomePage.kpiSectionKey);
      final today = _rectOf(tester, HomePage.todaySectionKey);
      expect(today.left, lessThan(kpi.left));
      expect(today.right, lessThan(kpi.left));
      expect(today.top, closeTo(kpi.top, 1));
      expect(today.bottom, closeTo(kpi.bottom, 1));
      // Ряд «Группы/Списки задач» этапа 1 не пострадал.
      expect(find.byKey(HomePage.groupsSectionKey), findsOneWidget);
      expect(find.byKey(HomePage.taskListsKey), findsOneWidget);
      expect(tester.takeException(), isNull);
    });
  });
}
