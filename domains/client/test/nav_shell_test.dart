// Шаг 32: каркас — нижний бар + история переходов с веткой «вперёд».
//
// AppRouterDelegate + MaterialApp.router (как в notification_tap_test),
// синтетические страницы. Сценарии дизайн-дока (§3): назад/вперёд с веткой,
// срез «вперёд», прыжок вкладкой (D9), диплинк на тёплом приложении (D8),
// холодное восстановление истории (включая старый формат без метки tab),
// выход (D3), окно монтирования k=4, лимиты 50/20, бар и крупный шрифт.
import 'package:flutter/material.dart';
import 'package:flutter/services.dart' show SystemChannels;
import 'package:flutter_test/flutter_test.dart';
import 'package:kinnee/repository/repository.dart';
import 'package:kinnee/ui/app_shell.dart';
import 'package:kinnee/ui/l10n/app_localizations.dart';
import 'package:kinnee/ui/navigation.dart';

import 'fake_local_storage.dart';

Repository _repo([FakeLocalStorage? storage]) {
  final repo = Repository(localStorage: storage ?? FakeLocalStorage());
  repo.knownRemoteStorages.clear();
  repo.late = false;
  repo.myId = 'u1';
  return repo;
}

AppRouterDelegate _delegate(Repository repo) {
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
      '/login': (Repository r) => const Text('login-page'),
      '/home': (Repository r) => const Text('home-page'),
      '/life-timeline': (Repository r) => const Text('timeline-page'),
      '/tasklists': (Repository r) => const Text('tasklists-page'),
      '/tasklist': (Repository r, {String? id}) => Text('tasklist-page:$id'),
    },
  );
  delegate.repository = repo;
  return delegate;
}

/// Подключение каркаса - как в app.dart: делегат строит AppShell сам.
Future<void> _pump(WidgetTester tester, AppRouterDelegate delegate) async {
  await tester.pumpWidget(MaterialApp.router(
    locale: const Locale('ru'),
    localizationsDelegates: AppLocalizations.localizationsDelegates,
    supportedLocales: AppLocalizations.supportedLocales,
    routerDelegate: delegate,
    routeInformationParser: AppRouteInformationParser(),
  ));
  await tester.pumpAndSettle();
}

void main() {
  group('История переходов: назад/вперёд', () {
    test('назад двигает курсор, запись уходит в ветку «вперёд»', () async {
      final delegate = _delegate(_repo());
      await delegate.pushNamed('/tasklists');
      await delegate.pushNamed('/tasklist/t1');
      expect(delegate.canGoBack, isTrue);
      expect(delegate.canGoForward, isFalse);

      delegate.historyBack();
      expect(delegate.navStack.last.path, '/tasklists');
      expect(delegate.canGoForward, isTrue);

      delegate.historyForward();
      expect(delegate.navStack.last.path, '/tasklist');
      expect(delegate.navStack.last.args['id'], 't1');
      expect(delegate.canGoForward, isFalse);
    });

    test('новое открытие срезает ветку «вперёд»', () async {
      final delegate = _delegate(_repo());
      await delegate.pushNamed('/tasklists');
      await delegate.pushNamed('/home');
      delegate.historyBack();

      expect(delegate.canGoForward, isTrue);
      await delegate.pushNamed('/life-timeline');
      expect(delegate.canGoForward, isFalse);
      expect(delegate.navStack.map((e) => e.path),
          ['/splash', '/tasklists', '/life-timeline']);
    });

    testWidgets('popRoute = история назад; в начале истории - выход (D3)',
        (tester) async {
      // SystemNavigator.pop уходит в platform-канал: подменяем обработчик,
      // чтобы вызов в начале истории гарантированно не ронял тест.
      tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
        SystemChannels.platform,
        (call) async => null,
      );
      addTearDown(() => tester.binding.defaultBinaryMessenger
          .setMockMethodCallHandler(SystemChannels.platform, null));

      final delegate = _delegate(_repo());
      await delegate.pushNamed('/home');

      // Системный «назад» при непустой истории - история назад.
      final handled = await delegate.popRoute();
      expect(handled, isTrue);
      expect(delegate.navStack.last.path, '/splash');
      expect(delegate.canGoForward, isTrue);

      // В начале истории back выходит из приложения: стек не меняется.
      expect(delegate.canGoBack, isFalse);
      await delegate.popRoute();
      expect(delegate.navStack.single.path, '/splash');

      // Флаш нулевых таймеров: setUserId репозитория шлёт запись с
      // Future.delayed(Duration.zero), а pump() без duration не двигает
      // fake-часы - инвариант биндинга видит незакрытый таймер.
      await tester.pump(const Duration(seconds: 1));
    });

    test('лимиты: 50 назад / 20 вперёд', () async {
      final delegate = _delegate(_repo());
      for (var i = 0; i < 55; i++) {
        await delegate.pushNamed('/tasklists');
      }
      // 50 записей позади курсора + текущая.
      expect(delegate.navStack.length, AppRouterDelegate.kMaxBackEntries + 1);

      for (var i = 0; i < 30; i++) {
        delegate.historyBack();
      }
      expect(delegate.forwardCount, AppRouterDelegate.kMaxForwardEntries);
      // 30 шагов назад: 20 ближайших живы в ветке «вперёд»,
      // navStack = 51 - 30.
      expect(delegate.navStack.length, 21);
    });
  });

  group('Прыжок вкладкой (D9)', () {
    test('чужая вкладка - последнее место, своё - корень', () async {
      final delegate = _delegate(_repo());
      await delegate.pushNamed('/life-timeline'); // вкладка timeline
      await delegate.pushNamed('/home'); // вкладка dashboard
      await delegate.pushNamed('/tasklists'); // наследует dashboard

      expect(delegate.currentTabId, 'dashboard');

      delegate.selectTab('timeline');
      // Последнее место вкладки timeline позади курсора.
      expect(delegate.navStack.last.path, '/life-timeline');
      expect(delegate.currentTabId, 'timeline');

      // Своя вкладка, курсор уже в корне - прыжок не спамит историю.
      final before = delegate.navStack.length;
      delegate.selectTab('timeline');
      expect(delegate.navStack.length, before);

      // Чужая вкладка (dashboard) - её последнее место позади курсора.
      delegate.selectTab('dashboard');
      expect(delegate.navStack.last.path, '/tasklists');
      expect(delegate.currentTabId, 'dashboard');

      // Своя вкладка с глубины - корень вкладки записью истории.
      delegate.selectTab('dashboard');
      expect(delegate.navStack.last.path, '/home');
      expect(delegate.currentTabId, 'dashboard');
    });

    test('«назад» отменяет прыжок, «вперёд» возвращает', () async {
      final delegate = _delegate(_repo());
      await delegate.pushNamed('/life-timeline');
      await delegate.pushNamed('/home');
      await delegate.pushNamed('/tasklists');

      delegate.selectTab('timeline');
      delegate.historyBack();
      expect(delegate.navStack.last.path, '/tasklists');
      expect(delegate.currentTabId, 'dashboard');

      delegate.historyForward();
      expect(delegate.navStack.last.path, '/life-timeline');
    });
  });

  group('Внешние цели (D8)', () {
    testWidgets('диплинк на тёплом приложении ложится поверх истории',
        (tester) async {
      final delegate = _delegate(_repo());
      await delegate.pushNamed('/home');
      await _pump(tester, delegate);

      await delegate.setNewRoutePath(Uri.parse('/tasklist/abc'));
      await tester.pumpAndSettle();

      expect(
        delegate.navStack.map((e) => e.path).toList(),
        ['/splash', '/home', '/tasklist'],
      );
      expect(find.text('tasklist-page:abc'), findsOneWidget);

      // «Назад» возвращает на страницу, что была в голове истории.
      delegate.historyBack();
      await tester.pumpAndSettle();
      expect(find.text('home-page'), findsOneWidget);
    });
  });

  group('Восстановление и миграция (§5)', () {
    testWidgets('холодное восстановление: курсор на голове, ветка «вперёд» '
        'из lastNavStackForward', (tester) async {
      final storage = FakeLocalStorage();
      final repo = _repo(storage);
      final delegate = _delegate(repo);

      // Сохранённая история прошлой сессии: ветка «назад» + «вперёд».
      await storage.storeOpItem('lastNavStack', [
        NavStackEntry('/splash', {}),
        NavStackEntry('/home', {}),
        NavStackEntry('/tasklists', {}),
      ]);
      await storage.storeOpItem('lastNavStackForward', [
        NavStackEntry('/life-timeline', {}, tab: 'timeline'),
      ]);

      // Цепочка splash: restoreNavigationStackAfterSplash + пустой
      // pushReplacementNamed (запрос навигации самого splash).
      delegate.restoreNavigationStackAfterSplash(repo.lastNavStack!);
      await delegate.pushReplacementNamed('');
      await _pump(tester, delegate);

      // /splash выброшен, курсор на голове ветки «назад».
      expect(delegate.navStack.map((e) => e.path), ['/home', '/tasklists']);
      expect(delegate.currentTabId, 'dashboard');
      expect(delegate.canGoForward, isTrue);
      expect(find.text('tasklists-page'), findsOneWidget);

      delegate.historyForward();
      await tester.pumpAndSettle();
      expect(find.text('timeline-page'), findsOneWidget);
      expect(delegate.currentTabId, 'timeline');
    });

    testWidgets('старый формат без метки tab: вкладка выводится из пути',
        (tester) async {
      final storage = FakeLocalStorage();
      final repo = _repo(storage);
      final delegate = _delegate(repo);

      await storage.storeOpItem('lastNavStack', [
        NavStackEntry('/splash', {}),
        NavStackEntry('/home', {}),
      ]);

      delegate.restoreNavigationStackAfterSplash(repo.lastNavStack!);
      await delegate.pushReplacementNamed('');
      await _pump(tester, delegate);

      // Бар каркаса показан, вкладка /home - «Сводка».
      final bar = tester.widget<NavTabBar>(find.byType(NavTabBar));
      expect(bar.selectedTabId, 'dashboard');
      expect(find.text('Сводка'), findsOneWidget);
      expect(find.text('Расписание'), findsOneWidget);
    });

    test('персистенция: ветки сохраняются, ключ type не появляется', () async {
      final storage = FakeLocalStorage();
      final delegate = _delegate(_repo(storage));

      await delegate.pushNamed('/home');
      await delegate.pushNamed('/tasklists');
      delegate.historyBack();

      final saved = storage.opItems['lastNavStack'] as List<NavStackEntry>;
      expect(saved.map((e) => e.path), ['/splash', '/home']);
      for (final entry in saved) {
        expect(entry.toJson().containsKey('type'), isFalse,
            reason: 'isar_storage трактует ключ type как тип модели');
      }
      expect(saved.last.tab, 'dashboard');

      final forward =
          storage.opItems['lastNavStackForward'] as List<NavStackEntry>;
      expect(forward.single.path, '/tasklists');
    });

    testWidgets('ссылка на холодном старте ложится поверх восстановленной '
        'истории', (tester) async {
      final storage = FakeLocalStorage();
      final repo = _repo(storage);
      final delegate = _delegate(repo);

      await storage.storeOpItem('lastNavStack', [
        NavStackEntry('/home', {}),
      ]);
      delegate.restoreNavigationStackAfterSplash(repo.lastNavStack!);

      // Ссылка пришла на холодном старте: репозиторий ещё не инициализирован
      // (splash выполняет locateUser).
      repo.late = true;
      await delegate.setNewRoutePath(Uri.parse('/tasklist/x1'));
      repo.late = false;

      await _pump(tester, delegate);
      await delegate.pushReplacementNamed('');
      await tester.pumpAndSettle();

      expect(delegate.navStack.map((e) => e.path), ['/home', '/tasklist']);
      expect(find.text('tasklist-page:x1'), findsOneWidget);
    });
  });

  group('Выход (D3)', () {
    test('история стёрта, сохранение очищено', () async {
      final storage = FakeLocalStorage();
      final repo = _repo(storage);
      final delegate = _delegate(repo);

      await delegate.pushNamed('/home');
      await delegate.pushNamed('/tasklists');
      delegate.historyBack();

      delegate.logout();

      expect(repo.myId, isNull);
      expect(delegate.navStack.single.path, '/login');
      expect(delegate.canGoBack, isFalse);
      expect(delegate.canGoForward, isFalse);
      expect(delegate.currentTabId, isNull);

      final saved = storage.opItems['lastNavStack'] as List<NavStackEntry>;
      expect(saved.single.path, '/login');
      expect(
        (storage.opItems['lastNavStackForward'] as List).isEmpty,
        isTrue,
      );
    });
  });

  group('Окно монтирования (k=4)', () {
    testWidgets('глубже окна страницы пересоздаются', (tester) async {
      final delegate = _delegate(_repo());
      await _pump(tester, delegate);

      // Старт: 1 страница (сплэш).
      expect(find.text('splash-page'), findsOneWidget);

      for (var i = 0; i < 6; i++) {
        await delegate.pushNamed('/tasklists');
      }
      await tester.pumpAndSettle();
      // Смонтированы только последние 4 записи: 4 страницы /tasklists,
      // сплэш глубже окна - размонтирован (в истории остаётся). Страницы
      // под непрозрачным верхним роутом - offstage: skipOffstage: false.
      expect(find.text('tasklists-page', skipOffstage: false),
          findsNWidgets(4));
      expect(find.text('splash-page', skipOffstage: false), findsNothing);
      expect(delegate.navStack.length, 7);

      // Возврат к глубокой записи: она всё ещё в истории, стек сжался,
      // сплэш пересоздан.
      for (var i = 0; i < 4; i++) {
        delegate.historyBack();
        await tester.pumpAndSettle();
      }
      expect(delegate.navStack.length, 3);
      expect(find.text('tasklists-page', skipOffstage: false),
          findsNWidgets(2));
      expect(find.text('splash-page', skipOffstage: false), findsOneWidget);
    });
  });

  group('Бар каркаса', () {
    testWidgets('на сплэше бара нет, на «Сводке» - есть', (tester) async {
      final delegate = _delegate(_repo());
      await _pump(tester, delegate);

      // Логин/сплэш - барьер: бар скрыт.
      expect(find.byType(NavTabBar), findsNothing);

      await delegate.pushNamed('/home');
      await tester.pumpAndSettle();
      expect(find.byType(NavTabBar), findsOneWidget);
      expect(
        tester.widget<NavTabBar>(find.byType(NavTabBar)).selectedTabId,
        'dashboard',
      );
      expect(tester.takeException(), isNull);
    });

    testWidgets('страница из вкладки наследует её бар', (tester) async {
      final delegate = _delegate(_repo());
      await delegate.pushNamed('/home');
      await _pump(tester, delegate);

      await delegate.pushNamed('/tasklist/t9');
      await tester.pumpAndSettle();

      // Нажатая страница остаётся на баре вкладки, с которой открыта.
      expect(
        tester.widget<NavTabBar>(find.byType(NavTabBar)).selectedTabId,
        'dashboard',
      );
      expect(tester.takeException(), isNull);
    });

    testWidgets('крупный шрифт: подписи бара не ломают раскладку',
        (tester) async {
      // Рецепт login_sheet_keyboard_test: ширина 800 + textScale 0.75.
      tester.view.physicalSize = const Size(800, 900);
      tester.view.devicePixelRatio = 1.0;
      tester.platformDispatcher.textScaleFactorTestValue = 0.75;
      addTearDown(tester.view.reset);
      addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);

      final delegate = _delegate(_repo());
      await delegate.pushNamed('/home');
      await _pump(tester, delegate);

      expect(find.byType(NavTabBar), findsOneWidget);
      expect(tester.takeException(), isNull);
    });
  });
}
