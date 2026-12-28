// Пульс-подсветка тайла задачи после тапа по уведомлению (шаг 36): окно
// пульса считается только на переднем плане и после дотяжки списка
// (user-scenario #190, F2: на iPhone подсветки не было видно — страница
// строилась ещё во время системного перехода на передний план, и настенные
// 2,5 с сгорали за переходом маршрута и прокруткой; на Android успевала).
//
// Тап имитируется как в notification_tap_test.dart (handleNotificationTap с
// собранным NotificationResponse, штатный AppRouterDelegate с реальной
// страницей списка на In-memory хранилище). Состояния жизненного цикла
// выставляются биндингу: inactive — приложение ещё ведётся на передний
// план (кадры идут, как на iOS в момент прихода тапа), paused — скрыто.
import 'dart:async' show unawaited;
import 'dart:convert' show jsonEncode;
import 'package:flutter/material.dart';
import 'package:flutter_local_notifications/flutter_local_notifications.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:kinnee/notifications/push_notification_service.dart';
import 'package:kinnee/repository/models/models.dart';
import 'package:kinnee/repository/repository.dart';
import 'package:kinnee/ui/keys.dart';
import 'package:kinnee/ui/l10n/app_localizations.dart';
import 'package:kinnee/ui/navigation.dart';
import 'package:kinnee/ui/pages/task_list.dart';

import 'testing/memory_local_storage.dart';

Repository _repoWithTasks(List<Task> tasks) {
  final me = User(id: 'me', name: 'Я');
  final store = MemoryLocalStorage();
  final list = TaskList(id: 'list-1', title: 'Дела')..parents['me'] = 'User';
  for (final task in tasks) {
    list.addTask(task);
  }
  store.seed([me, list, ...tasks]);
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

/// Подключение маршрутизатора - ровно как в app.dart.
void _connectHook(AppRouterDelegate delegate) {
  PushNotificationService.onNotificationTap = (Uri routeUri) {
    unawaited(delegate.setNewRoutePath(routeUri));
  };
}

void _tapTask(String taskId) {
  PushNotificationService.handleNotificationTap(NotificationResponse(
    notificationResponseType: NotificationResponseType.selectedNotification,
    payload: jsonEncode({
      'type': 'task_assigned',
      'modelId': taskId,
      'taskListId': 'list-1',
    }),
  ));
}

/// Кадры страницы после тапа: стек перестроен, блок инициализирован, тайл
/// построен (без pumpAndSettle: пульс бесконечен, пока идёт окно).
Future<void> _pumpOpenedPage(WidgetTester tester) async {
  await tester.pump();
  await tester.pump();
  await tester.pump();
  await tester.pump();
}

Finder get _highlight => find.byKey(UiKeys.taskTileHighlight);

/// Реальные переходы жизненного цикла (AppLifecycleListener в дереве
/// проверяет допустимость): на передний план - hidden → inactive → resumed.
void _goToForeground(WidgetTester tester) {
  for (final state in [
    AppLifecycleState.hidden,
    AppLifecycleState.inactive,
    AppLifecycleState.resumed,
  ]) {
    tester.binding.handleAppLifecycleStateChanged(state);
  }
}

/// В фон: inactive → hidden → paused.
void _goToBackground(WidgetTester tester) {
  for (final state in [
    AppLifecycleState.inactive,
    AppLifecycleState.hidden,
    AppLifecycleState.paused,
  ]) {
    tester.binding.handleAppLifecycleStateChanged(state);
  }
}

/// Вести кадры (по 50 мс) до появления подсветки: страницу запускает её
/// пост-кадром, когда тайл стоит на месте и приложение на переднем плане -
/// на 1-2 кадра позже постройки тайла.
Future<bool> _pumpUntilLit(WidgetTester tester) async {
  for (var i = 0; i < 40; i++) {
    if (_highlight.evaluate().isNotEmpty) return true;
    await tester.pump(const Duration(milliseconds: 50));
  }
  return _highlight.evaluate().isNotEmpty;
}

void main() {
  tearDown(() {
    PushNotificationService.onNotificationTap = null;
  });

  group('пульс подсветки: начало и длительность', () {
    testWidgets(
        'тап пришёл, пока приложение ещё ведётся на передний план: пульс не '
        'сгорает до возврата', (tester) async {
      final repo = _repoWithTasks([
        Task(id: 'task-1', title: 'Купить хлеб', originatorId: 'me'),
      ]);
      await repo.init();
      final delegate = _pageDelegate(repo);
      _connectHook(delegate);
      await _pumpRouter(tester, delegate);

      // iOS в момент тапа: приложение inactive (переход на передний план),
      // кадры идут - страница строится и ставит тайл на место.
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
      addTearDown(
          () => tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed));

      _tapTask('task-1');
      await _pumpOpenedPage(tester);
      expect(find.text('Купить хлеб'), findsOneWidget);
      expect(_highlight, findsNothing,
          reason: 'пока приложение не на переднем плане, пульс не начинается');

      await tester.pump(const Duration(seconds: 1));
      expect(_highlight, findsNothing,
          reason: 'настенное время скрытого перехода не расходует окно пульса');

      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
      await tester.pump();
      expect(_highlight, findsOneWidget,
          reason: 'пульс начинается с возвратом на передний план');

      await tester.pump(const Duration(seconds: 2));
      expect(_highlight, findsOneWidget, reason: 'окно 2,5 с отсчитывается от начала пульса');
      await tester.pump(const Duration(seconds: 1));
      expect(_highlight, findsNothing, reason: 'снимается по истечении окна');

      // Гигиена teardown: отсчёт таймера синка, запущенный getModel.
      await tester.pump(const Duration(seconds: 5));
    });

    testWidgets(
        'задача ниже первого экрана: пульс начинается после дотяжки и идёт '
        'полные 2,5 с', (tester) async {
      final tasks = [
        for (var i = 0; i < 30; i++)
          Task(id: 'task-$i', title: 'Задача $i', originatorId: 'me'),
      ];
      final repo = _repoWithTasks(tasks);
      await repo.init();
      final delegate = _pageDelegate(repo);
      _connectHook(delegate);
      await _pumpRouter(tester, delegate);

      _tapTask('task-25');
      await tester.pump();
      await tester.pump();
      // Кадр с прыжком к тайлу; дотяжка ещё не завершилась.
      await tester.pump(const Duration(milliseconds: 100));
      expect(find.text('Задача 25'), findsOneWidget);
      expect(_highlight, findsNothing,
          reason: 'во время дотяжки пульс ещё не горит');

      // Дотяжка идёт кадрами (300 мс); пульс стартует вслед за ней.
      var lit = false;
      for (var i = 0; i < 8 && !lit; i++) {
        await tester.pump(const Duration(milliseconds: 100));
        lit = _highlight.evaluate().isNotEmpty;
      }
      expect(lit, isTrue, reason: 'пульс начинается после дотяжки');

      // Тайл остаётся на экране: ничто не прокручивает список назад (раньше
      // фокус поля первой задачи стягивал список к началу).
      expect(find.text('Задача 25'), findsOneWidget,
          reason: 'подсвеченный тайл остаётся в окне');

      // t = 0,9 + 1,9 с: окно ещё открыто (по-старому тайл построился бы на
      // прыжке, и окно закрылось бы к 2,5 с от постройки).
      await tester.pump(const Duration(milliseconds: 1900));
      expect(_highlight, findsOneWidget,
          reason: 'окно отсчитывается от начала пульса, а не от постройки тайла; '
              'state=${(tester.state(find.byType(TaskListView)) as dynamic).debugHighlight}');
      await tester.pump(const Duration(milliseconds: 600));
      expect(_highlight, findsNothing, reason: 'снимается по истечении окна');

      await tester.pump(const Duration(seconds: 5));
    });

    testWidgets(
        'уход с переднего плана во время пульса: оставшееся время '
        'доигрывается после возврата', (tester) async {
      final repo = _repoWithTasks([
        Task(id: 'task-1', title: 'Купить хлеб', originatorId: 'me'),
      ]);
      await repo.init();
      final delegate = _pageDelegate(repo);
      _connectHook(delegate);
      await _pumpRouter(tester, delegate);

      _tapTask('task-1');
      await _pumpOpenedPage(tester);
      expect(await _pumpUntilLit(tester), isTrue, reason: 'пульс идёт');
      await tester.pump(const Duration(seconds: 1));

      // Приложение скрыли через секунду пульса - и держали 3 с.
      _goToBackground(tester);
      addTearDown(() => _goToForeground(tester));
      await tester.pump(const Duration(seconds: 3));

      _goToForeground(tester);
      await tester.pump();
      expect(_highlight, findsOneWidget,
          reason: 'после возврата пульс продолжается, а не снят таймером');
      await tester.pump(const Duration(seconds: 1));
      expect(_highlight, findsOneWidget, reason: 'осталось ~1,5 с окна');
      await tester.pump(const Duration(seconds: 1));
      expect(_highlight, findsNothing, reason: 'окно закрылось на глазах у пользователя');

      await tester.pump(const Duration(seconds: 5));
    });
  });
}
