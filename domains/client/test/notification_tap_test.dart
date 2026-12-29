// Тап по уведомлению -> навигация к задаче/списку (шаг 28).
//
// Без реальных пушей: тап имитируется вызовом
// PushNotificationService.handleNotificationTap с собранным
// NotificationResponse; навигация - штатный AppRouterDelegate с
// подставными страницами и In-memory локальным хранилищем.
import 'dart:async' show unawaited;
import 'dart:convert' show jsonEncode;
import 'dart:typed_data' show Uint8List;

import 'package:flutter/material.dart';
import 'package:flutter_local_notifications/flutter_local_notifications.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:kinnee/local_storage/local_storage.dart' show LocalStorage;
import 'package:kinnee/notifications/notification_navigation.dart';
import 'package:kinnee/notifications/notification_payload.dart';
import 'package:kinnee/notifications/push_notification_service.dart';
import 'package:kinnee/repository/models/models.dart';
import 'package:kinnee/repository/repository.dart';
import 'package:kinnee/ui/l10n/app_localizations.dart';
import 'package:kinnee/ui/navigation.dart';
import 'package:kinnee/ui/keys.dart';
import 'package:kinnee/ui/pages/task_list.dart';

import 'testing/memory_local_storage.dart';

/// Локальное хранилище без Isar: известен только id пользователя
/// (Repository.myId для ветки «пользователь есть» в setNewRoutePath).
class _StubLocalStorage extends LocalStorage {
  _StubLocalStorage(this.userId);

  final String? userId;

  @override
  String? getUserId() => userId;

  @override
  Uint8List? getImage(String id) => null;
}

AppRouterDelegate _delegate() {
  return AppRouterDelegate(
    loginRoutePath: '/login',
    initialRoute: (path: '/splash', constructor: (Repository r) => const Text('splash-page'), args: {}),
    unknownRoute: (path: '/unknown', constructor: (Repository r) => const Text('unknown-page'), args: {}),
    routes: {
      // highlightTaskId - query-параметр маршрута тапа (шаг 36): делегат
      // раскладывает query-параметры в именованные аргументы страницы.
      '/tasklist': (Repository r, {String? id, String? highlightTaskId}) =>
          Text('tasklist-page:$id${highlightTaskId == null ? '' : ' highlight=$highlightTaskId'}'),
      '/tasklists': (Repository r) => const Text('tasklists-page'),
      '/login': (Repository r) => const Text('login-page'),
    },
  );
}

/// Подключение маршрутизатора - ровно как в app.dart.
void _connectHook(AppRouterDelegate delegate) {
  PushNotificationService.onNotificationTap = (Uri routeUri) {
    unawaited(delegate.setNewRoutePath(routeUri));
  };
}

void _tap(String? payload) {
  PushNotificationService.handleNotificationTap(NotificationResponse(
    notificationResponseType: NotificationResponseType.selectedNotification,
    payload: payload,
  ));
}

void main() {
  tearDown(() {
    PushNotificationService.onNotificationTap = null;
  });

  group('Payload уведомления: парсинг', () {
    test('валидный payload со всеми полями', () {
      final p = parseNotificationPayload(
          '{"type":"task_assigned","modelId":"m1","domainId":"d1","actorId":"a1","taskListId":"l1"}');
      expect(p, isNotNull);
      expect(p!.type, 'task_assigned');
      expect(p.modelId, 'm1');
      expect(p.domainId, 'd1');
      expect(p.actorId, 'a1');
      expect(p.taskListId, 'l1');
    });

    test('незнакомые поля игнорируются, недостающие дают \'\' (аддитивный протокол)', () {
      final p = parseNotificationPayload('{"type":"task_completed","futureField":123}');
      expect(p, isNotNull);
      expect(p!.type, 'task_completed');
      expect(p.modelId, '');
      expect(p.taskListId, '');
    });

    test('мусор / пусто / null дают null', () {
      expect(parseNotificationPayload(null), isNull);
      expect(parseNotificationPayload(''), isNull);
      expect(parseNotificationPayload('not json'), isNull);
      expect(parseNotificationPayload('{'), isNull);
      expect(parseNotificationPayload('42'), isNull); // JSON, но не объект
      expect(parseNotificationPayload('[]'), isNull);
      expect(parseNotificationPayload('null'), isNull);
    });

    test('encode -> parse roundtrip', () {
      const source = NotificationPayload(
        type: 'task_completed',
        modelId: 'm2',
        domainId: 'd2',
        actorId: 'a2',
        taskListId: 'l2',
      );
      final p = parseNotificationPayload(encodeNotificationPayload(source))!;
      expect(p.type, source.type);
      expect(p.modelId, source.modelId);
      expect(p.domainId, source.domainId);
      expect(p.actorId, source.actorId);
      expect(p.taskListId, source.taskListId);
    });

    test('payloadFromPushData читает data-карту интента релея', () {
      final p = payloadFromPushData({
        'kind': 'task_completed',
        'title': 'Заголовок',
        'body': 'Текст',
        'modelId': 'm3',
        'domainId': 'd3',
        'actorId': 'a3',
      });
      expect(p.type, 'task_completed');
      expect(p.modelId, 'm3');
      expect(p.domainId, 'd3');
      expect(p.actorId, 'a3');
      expect(p.taskListId, '');
    });
  });

  group('encodePushDataPayload', () {
    test('в пуше есть событие - JSON-строка с полями', () {
      final raw = PushNotificationService.encodePushDataPayload({'kind': 'task_assigned', 'modelId': 'm1'});
      expect(raw, isNotNull);
      final p = parseNotificationPayload(raw);
      expect(p!.type, 'task_assigned');
      expect(p.modelId, 'm1');
    });

    test('в пуше нет события - null', () {
      expect(PushNotificationService.encodePushDataPayload({}), isNull);
      expect(PushNotificationService.encodePushDataPayload({'title': 'привет'}), isNull);
    });
  });

  group('Выбор маршрута по типу события', () {
    test('task_assigned со списком -> список задач с подсветкой задачи', () {
      final p = const NotificationPayload(type: 'task_assigned', modelId: 'm1');
      expect(
        notificationTapRouteUri(p, taskListId: 'l1'),
        Uri.parse('/tasklist/l1?highlightTaskId=m1'),
      );
    });

    test('задача без id (неожиданно) -> список задач без query-параметра', () {
      final p = const NotificationPayload(type: 'task_assigned');
      expect(notificationTapRouteUri(p, taskListId: 'l1'), Uri(path: '/tasklist/l1'));
    });

    test('task_completed без списка -> все списки задач', () {
      final p = const NotificationPayload(type: 'task_completed', modelId: 'm1');
      expect(notificationTapRouteUri(p, taskListId: ''), Uri(path: '/tasklists'));
    });

    test('неизвестный тип события -> навигации нет', () {
      final p = const NotificationPayload(type: 'invitation', modelId: 'm1');
      expect(notificationTapRouteUri(p, taskListId: 'l1'), isNull);
    });

    test('null payload -> навигации нет', () {
      expect(notificationTapRouteUri(null, taskListId: 'l1'), isNull);
    });
  });

  group('resolveNotificationTapRoute (обратный поиск предка)', () {
    test('taskListId из payload - lookup не зовётся, тап ведёт в список с подсветкой', () {
      var lookupCalled = false;
      final uri = resolveNotificationTapRoute(
        jsonEncode({'type': 'task_assigned', 'modelId': 'm1', 'taskListId': 'l1'}),
        taskListLookup: (taskId) {
          lookupCalled = true;
          return 'other';
        },
      );
      expect(lookupCalled, isFalse);
      expect(uri, Uri.parse('/tasklist/l1?highlightTaskId=m1'));
    });

    test('без taskListId - обратный поиск предка по задаче', () {
      final uri = resolveNotificationTapRoute(
        jsonEncode({'type': 'task_assigned', 'modelId': 'm1'}),
        taskListLookup: (taskId) {
          expect(taskId, 'm1');
          return 'found-list';
        },
      );
      expect(uri, Uri.parse('/tasklist/found-list?highlightTaskId=m1'));
    });

    test('модель не подгружена (lookup вернул null) -> fallback /tasklists', () {
      final uri = resolveNotificationTapRoute(
        jsonEncode({'type': 'task_completed', 'modelId': 'm1'}),
        taskListLookup: (taskId) => null,
      );
      expect(uri, Uri(path: '/tasklists'));
    });

    test('lookup упал (репозиторий не готов) -> fallback /tasklists, тап не роняется', () {
      final uri = resolveNotificationTapRoute(
        jsonEncode({'type': 'task_assigned', 'modelId': 'm1'}),
        taskListLookup: (taskId) => throw StateError('no repository'),
      );
      expect(uri, Uri(path: '/tasklists'));
    });

    test('мусорный payload -> навигации нет, lookup не зовётся', () {
      var lookupCalled = false;
      final uri = resolveNotificationTapRoute(
        'garbage',
        taskListLookup: (taskId) {
          lookupCalled = true;
          return 'l1';
        },
      );
      expect(lookupCalled, isFalse);
      expect(uri, isNull);
    });
  });

  group('Тап по уведомлению: навигация', () {
    testWidgets('тёплый старт: тап открывает список задач', (tester) async {
      final delegate = _delegate();
      delegate.repository = Repository(localStorage: _StubLocalStorage('me'), remoteStorages: {})..late = false;
      _connectHook(delegate);

      await tester.pumpWidget(MaterialApp.router(
        routerDelegate: delegate,
        routeInformationParser: AppRouteInformationParser(),
      ));
      await tester.pumpAndSettle();
      expect(find.text('splash-page'), findsOneWidget);

      _tap(jsonEncode({
        'type': 'task_assigned',
        'modelId': 't1',
        'domainId': 'd1',
        'actorId': 'a1',
        'taskListId': 'abc',
      }));
      await tester.pumpAndSettle();

      // Делегат перестроил стек: цель ложится поверх головы истории (D8,
      // шаг 32); корневой маршрут с id списка и подсветкой в аргументах.
      // Голова до тапа - стартовый сплэш.
      expect(
        delegate.navStack.map((e) => e.path).toList(),
        ['/splash', '/tasklist'],
        reason: 'navStack после тапа',
      );
      expect(delegate.navStack.last.args['id'], 'abc');
      expect(delegate.navStack.last.args['highlightTaskId'], 't1');

      expect(find.text('tasklist-page:abc highlight=t1'), findsOneWidget);
      expect(find.text('splash-page'), findsNothing);
    });

    testWidgets('холодный старт: тап до готовности репозитория не теряется - применяется вместе со splash-restore', (tester) async {
      final delegate = _delegate();
      // Репозиторий ещё не инициализирован (splash выполняет locateUser).
      delegate.repository = Repository(localStorage: _StubLocalStorage('me'), remoteStorages: {});
      expect(delegate.repository.late, isTrue);
      _connectHook(delegate);

      await tester.pumpWidget(MaterialApp.router(
        routerDelegate: delegate,
        routeInformationParser: AppRouteInformationParser(),
      ));
      await tester.pumpAndSettle();

      _tap(jsonEncode({
        'type': 'task_completed',
        'modelId': 't1',
        'taskListId': 'abc',
      }));
      await tester.pumpAndSettle();

      // Цель отложена, стек не тронут.
      expect(find.text('tasklist-page:abc'), findsNothing);
      expect(find.text('splash-page'), findsOneWidget);

      // Splash завершился: репозиторий готов, стек восстановлен - отложенная
      // цель применяется поверх восстановленного стека.
      delegate.repository.late = false;
      delegate.replaceNavigationStack([NavStackEntry('/tasklists', {})]);
      await tester.pumpAndSettle();

      // Делегат хранит корневой маршрут, id списка - в аргументах записи,
      // подсветка задачи - в query-аргументе.
      expect(delegate.navStack.last.path, '/tasklist',
          reason: 'navStack после splash-restore');
      expect(delegate.navStack.last.args['id'], 'abc');
      expect(delegate.navStack.last.args['highlightTaskId'], 't1');
      expect(find.text('tasklist-page:abc highlight=t1'), findsOneWidget);
    });

    testWidgets('мусорный payload: тап не навигирует и не роняет приложение', (tester) async {
      final delegate = _delegate();
      delegate.repository = Repository(localStorage: _StubLocalStorage('me'), remoteStorages: {})..late = false;
      _connectHook(delegate);

      await tester.pumpWidget(MaterialApp.router(
        routerDelegate: delegate,
        routeInformationParser: AppRouteInformationParser(),
      ));
      await tester.pumpAndSettle();

      _tap('not a json');
      _tap(jsonEncode({'type': 'invitation', 'modelId': 'i1'})); // не задачный тип
      await tester.pumpAndSettle();

      expect(find.text('splash-page'), findsOneWidget);
      expect(find.text('tasklist-page'), findsNothing);
      expect(delegate.navStack.single.path, '/splash');
    });

    test('нет маршрутизатора (роутер ещё не подключен) - тап молча игнорируется', () {
      expect(
        () => _tap('{"type":"task_assigned","modelId":"m1","taskListId":"l1"}'),
        returnsNormally,
      );
    });
  });

  // Шаг 36: тап ведёт в реальную страницу списка с подсветкой тайла задачи;
  // когда списка ещё нет локально - честное пустое состояние вместо хаба.
  group('Тап по уведомлению: страница списка с подсветкой', () {
    Repository _repoWithTaskList({List<Task> tasks = const [], bool seedList = true}) {
      final me = User(id: 'me', name: 'Я');
      final store = MemoryLocalStorage();
      final models = <Model>[me];
      if (seedList) {
        final list = TaskList(id: 'list-1', title: 'Дела')..parents['me'] = 'User';
        for (final task in tasks) {
          list.addTask(task);
        }
        models.add(list);
        models.addAll(tasks);
      }
      store.seed(models);
      final repo = Repository(localStorage: store, remoteStorages: {});
      repo.me = me;
      return repo;
    }

    AppRouterDelegate _pageDelegate(Repository repository) {
      final delegate = AppRouterDelegate(
        loginRoutePath: '/login',
        initialRoute: (path: '/splash', constructor: (Repository r) => const Text('splash-page'), args: {}),
        unknownRoute: (path: '/unknown', constructor: (Repository r) => const Text('unknown-page'), args: {}),
        routes: {
          // Реальная страница списка: подсветка и честное пустое состояние.
          '/tasklist': (Repository r, {String? id, String? highlightTaskId}) =>
              TaskListPage(r, id: id, highlightTaskId: highlightTaskId),
          '/tasklists': (Repository r) => const Text('tasklists-page'),
          '/login': (Repository r) => const Text('login-page'),
        },
      );
      delegate.repository = repository;
      return delegate;
    }

    Future<void> _pumpRouter(WidgetTester tester, AppRouterDelegate delegate) async {
      await tester.pumpWidget(MaterialApp.router(
        routerDelegate: delegate,
        routeInformationParser: AppRouteInformationParser(),
        localizationsDelegates: AppLocalizations.localizationsDelegates,
        supportedLocales: AppLocalizations.supportedLocales,
      ));
      await tester.pumpAndSettle();
    }

    testWidgets('задача в списке: тайл подсвечен, подсветка снимается по таймеру', (tester) async {
      final repo = _repoWithTaskList(tasks: [
        Task(id: 'task-1', title: 'Купить хлеб', originatorId: 'me'),
      ]);
      // Полный init (без remote-хранилищ): тёплый тап требует late == false,
      // а она честно ставится вместе с таймером синка (без него postponeSync
      // из getModel падает LateInitializationError).
      await repo.init();
      final delegate = _pageDelegate(repo);
      _connectHook(delegate);
      await _pumpRouter(tester, delegate);

      _tap(jsonEncode({
        'type': 'task_assigned',
        'modelId': 'task-1',
        'taskListId': 'list-1',
      }));
      // Без pumpAndSettle: анимация подсветки бесконечно повторяется, пока
      // не сработает таймер снятия (грабли AGENTS - ждём кадры явно).
      await tester.pump(); // стек перестроен, страница построена
      await tester.pump(); // init блока: задача в state
      // Пульс начинает страница пост-кадром, когда тайл стоит на месте и
      // приложение на переднем плане: подсветка появляется на 1-2 кадра
      // позже постройки тайла - ведём кадры до неё.
      var lit = false;
      for (var i = 0; i < 40 && !lit; i++) {
        await tester.pump(const Duration(milliseconds: 50));
        lit = find.byKey(UiKeys.taskTileHighlight).evaluate().isNotEmpty;
      }

      expect(find.text('Купить хлеб'), findsOneWidget);
      expect(lit, isTrue, reason: 'тайл подсвечен');
      // D8 (шаг 32): тап ложится поверх головы истории (сплэш остаётся под ним).
      expect(delegate.navStack.last.args['highlightTaskId'], 'task-1');

      await tester.pump(const Duration(seconds: 3));
      expect(find.byKey(UiKeys.taskTileHighlight), findsNothing,
          reason: 'подсветка снимается таймером (~2.5 с)');

      // Гигиена teardown (FakeAsync: все таймеры должны истечь): 5 тиков
      // завершают и отсчёт таймера синка, запущенный getModel при открытии.
      await tester.pump(const Duration(seconds: 5));
    });

    testWidgets('списка нет локально: честное «подтянется при синке», не голый хаб', (tester) async {
      final repo = _repoWithTaskList(seedList: false);
      await repo.init();
      final delegate = _pageDelegate(repo);
      _connectHook(delegate);
      await _pumpRouter(tester, delegate);

      _tap(jsonEncode({
        'type': 'task_assigned',
        'modelId': 'task-1',
        'taskListId': 'list-1',
      }));
      await tester.pump();
      await tester.pump();

      // Порог подсказки (600 мс) ещё не прошёл - экран пустой.
      expect(
        find.text('This list is not on this device yet — it will arrive with sync'),
        findsNothing,
      );
      await tester.pump(const Duration(milliseconds: 700));

      // Честное состояние вместо голого хаба: страница списка, ждущая синк.
      expect(
        find.text('This list is not on this device yet — it will arrive with sync'),
        findsOneWidget,
      );
      expect(find.text('tasklists-page'), findsNothing);
      // D8 (шаг 32): цель поверх головы истории, сплэш остаётся под ней.
      expect(delegate.navStack.last.path, '/tasklist');

      // Гигиена teardown: 5 тиков истягивают отсчёт таймера синка
      // (FakeAsync требует отсутствия висящих таймеров после теста).
      await tester.pump(const Duration(seconds: 5));
    });

    testWidgets('задача приехала синком позже: подсветка и прокрутка откладываются до её появления', (tester) async {
      final store = MemoryLocalStorage();
      final me = User(id: 'me', name: 'Я');
      final list = TaskList(id: 'list-1', title: 'Дела')..parents['me'] = 'User';
      store.seed([me, list]);
      final repo = Repository(localStorage: store, remoteStorages: {});
      repo.me = me;
      await repo.init();
      final delegate = _pageDelegate(repo);
      _connectHook(delegate);
      await _pumpRouter(tester, delegate);

      _tap(jsonEncode({
        'type': 'task_assigned',
        'modelId': 'task-late',
        'taskListId': 'list-1',
      }));
      await tester.pump();
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 700));

      // Список есть, задачи нет: подсказка о синке, подсветки ещё нет.
      expect(
        find.text('This list is not on this device yet — it will arrive with sync'),
        findsOneWidget,
      );
      expect(find.byKey(UiKeys.taskTileHighlight), findsNothing);

      // Задача доехала: тайл строится, подсветка начинается с этого момента.
      final task = Task(id: 'task-late', title: 'Позвонить', originatorId: 'me');
      list.addTask(task);
      store.seed([task]);
      // Приезд задачи имитируем синк-событием: слушатели репозитория
      // (в т.ч. подписка страницы) получают модель, блок перестраивает state.
      for (final listener in repo.syncListeners.values) {
        listener('task-late', task);
      }
      await tester.pump();
      await tester.pump();
      // Пульс начинается с этого момента (страница ставит тайл пост-кадром).
      var lit = false;
      for (var i = 0; i < 40 && !lit; i++) {
        await tester.pump(const Duration(milliseconds: 50));
        lit = find.byKey(UiKeys.taskTileHighlight).evaluate().isNotEmpty;
      }

      expect(find.text('Позвонить'), findsOneWidget);
      expect(lit, isTrue, reason: 'тайл подсвечен');

      // Гигиена teardown: 5 тиков истягивают и подсветку (2.5 с), и отсчёт
      // таймера синка от getModel реинициализации (FakeAsync invariant).
      await tester.pump(const Duration(seconds: 5));
    });
  });
}
