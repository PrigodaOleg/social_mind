// RFC #191, этап 1: адаптивный каркас — точки раскладки (Compact/Medium/
// Expanded), NavigationRail на Expanded поверх реестра NavTabs, бенто
// «Сводки» (секции сеткой 2 колонки, на Expanded группы плитками).
//
// Кириллические подписи в widget-тестах: ширина 800 + textScale 0.75
// (грабли AGENTS «Widget-тесты с кириллическими подписями»); локаль ru —
// ARB-подписи.
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:kinnee/repository/repository.dart';
import 'package:kinnee/ui/adaptive.dart';
import 'package:kinnee/ui/app_shell.dart';
import 'package:kinnee/ui/l10n/app_localizations.dart';
import 'package:kinnee/ui/navigation.dart';
import 'package:kinnee/ui/pages/home.dart';

import 'testing/memory_local_storage.dart';

final List<Domain> _twoDomains = [
  Domain(id: 'd1', title: 'Семья', originatorId: 'me'),
  Domain(id: 'd2', title: 'Дом', originatorId: 'me'),
];

Repository _repo({List<Domain>? domains}) {
  final list = domains ?? _twoDomains;
  final storage = MemoryLocalStorage();
  storage.seed([
    User(id: 'me', name: 'Маша', domainsIds: [for (final d in list) d.id]),
    ...list,
  ]);
  final repo = Repository(localStorage: storage);
  repo.knownRemoteStorages.clear();
  repo.myId = 'me';
  // late остаётся true: postponeSync из getModels «Сводки» — no-op, тест не
  // оставляет таймеров синка (грабли AGENTS «живой Repository» в тестах).
  return repo;
}

Widget _stubPage(Repository r, {String? id}) => Text('page:${id ?? ''}');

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
      '/home': (Repository r) => HomePage(r),
      '/life-timeline': _stubPage,
      '/domains': _stubPage,
      '/domain': _stubPage,
      '/tasklists': _stubPage,
      '/invitations': _stubPage,
      '/user_profile': _stubPage,
    },
  );
  delegate.repository = repo;
  return delegate;
}

Future<void> _pumpShell(
  WidgetTester tester,
  AppRouterDelegate delegate, {
  Size size = const Size(800, 1400),
  bool goToDashboard = true,
}) async {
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
  if (goToDashboard) {
    await delegate.pushNamed('/home');
    await tester.pumpAndSettle();
  }
}

Future<AppRouterDelegate> _pumpDashboard(
  WidgetTester tester, {
  required Size size,
  List<Domain>? domains,
}) async {
  final delegate = _delegate(_repo(domains: domains));
  await _pumpShell(tester, delegate, size: size);
  return delegate;
}

Rect _rectOf(WidgetTester tester, Key key) =>
    tester.getRect(find.byKey(key));

void main() {
  group('Точки раскладки каркаса (RFC #191)', () {
    test('границы слотов принадлежат верхнему слоту', () {
      expect(AdaptiveBreakpoints.of(599), AdaptiveSlot.compact);
      expect(AdaptiveBreakpoints.of(600), AdaptiveSlot.medium);
      expect(AdaptiveBreakpoints.of(1023), AdaptiveSlot.medium);
      expect(AdaptiveBreakpoints.of(1024), AdaptiveSlot.expanded);
    });

    testWidgets('Compact: нижний бар, рельса нет', (tester) async {
      final delegate = _delegate(_repo(domains: const []));
      await _pumpShell(tester, delegate, size: const Size(500, 900));

      expect(find.byType(NavTabBar), findsOneWidget);
      expect(find.byType(NavTabRail), findsNothing);
      expect(find.byType(NavigationRail), findsNothing);
    });

    testWidgets('Medium: нижний бар, рельса нет', (tester) async {
      final delegate = _delegate(_repo(domains: const []));
      await _pumpShell(tester, delegate, size: const Size(800, 900));

      expect(find.byType(NavTabBar), findsOneWidget);
      expect(find.byType(NavTabRail), findsNothing);
    });

    testWidgets('Expanded: NavigationRail вместо бара, вкладки реестра',
        (tester) async {
      final delegate = _delegate(_repo(domains: const []));
      await _pumpShell(tester, delegate, size: const Size(1200, 900));

      expect(find.byType(NavTabRail), findsOneWidget);
      expect(find.byType(NavigationRail), findsOneWidget);
      expect(find.byType(NavTabBar), findsNothing);

      // Тот же реестр: обе видимые вкладки с подписями из ARB (ru).
      expect(
        find.descendant(
            of: find.byType(NavTabRail),
            matching: find.text('Расписание')),
        findsOneWidget,
      );
      expect(find.descendant(
          of: find.byType(NavTabRail),
          matching: find.text('Сводка')), findsOneWidget);
      expect(
        tester.widget<NavTabRail>(find.byType(NavTabRail)).selectedTabId,
        'dashboard',
      );
      expect(tester.takeException(), isNull);
    });

    testWidgets('Expanded: тап по пункту рельса — прыжок вкладкой (D9)',
        (tester) async {
      final delegate = _delegate(_repo(domains: const []));
      await _pumpShell(tester, delegate, size: const Size(1200, 900));

      await tester.tap(find.descendant(
          of: find.byType(NavTabRail),
          matching: find.text('Расписание')));
      await tester.pumpAndSettle();

      expect(delegate.navStack.last.path, '/life-timeline');
      expect(delegate.navStack.last.tab, 'timeline');
      expect(
        tester.widget<NavTabRail>(find.byType(NavTabRail)).selectedTabId,
        'timeline',
      );
    });

    testWidgets('Expanded: логин — барьер, ни бара, ни рельса',
        (tester) async {
      final delegate = _delegate(_repo(domains: const []));
      await _pumpShell(
        tester,
        delegate,
        size: const Size(1200, 900),
        goToDashboard: false,
      );

      expect(find.byType(NavTabBar), findsNothing);
      expect(find.byType(NavTabRail), findsNothing);
    });

    testWidgets('живой ресайз через 1024: бар ↔ рельс без исключений',
        (tester) async {
      final delegate = _delegate(_repo(domains: const []));
      await _pumpShell(tester, delegate, size: const Size(800, 900));
      expect(find.byType(NavTabBar), findsOneWidget);
      expect(find.byType(NavTabRail), findsNothing);

      // Расширение окна: репарентинг body (child → Row с рельсом) не роняет.
      tester.view.physicalSize = const Size(1200, 900);
      await tester.pumpAndSettle();
      expect(find.byType(NavTabRail), findsOneWidget);
      expect(find.byType(NavTabBar), findsNothing);

      // И обратно: рельс уходит, бар возвращается.
      tester.view.physicalSize = const Size(800, 900);
      await tester.pumpAndSettle();
      expect(find.byType(NavTabBar), findsOneWidget);
      expect(find.byType(NavTabRail), findsNothing);
      expect(tester.takeException(), isNull);
    });
  });

  group('Бенто «Сводки» (RFC #191)', () {
    testWidgets('Compact: секции столбцом', (tester) async {
      await _pumpDashboard(tester, size: const Size(500, 900));

      final groups = _rectOf(tester, HomePage.groupsSectionKey);
      final taskLists = _rectOf(tester, HomePage.taskListsKey);
      // «Списки задач» ниже «Групп», по всей ширине (в одной колонке).
      expect(taskLists.top, greaterThan(groups.bottom - 1));
      expect(taskLists.left, groups.left);
      expect(taskLists.right, groups.right);
    });

    testWidgets('Medium: секции сеткой 2 колонки (бенто)', (tester) async {
      await _pumpDashboard(tester, size: const Size(800, 1400));

      final groups = _rectOf(tester, HomePage.groupsSectionKey);
      final taskLists = _rectOf(tester, HomePage.taskListsKey);
      // «Группы» слева, «Списки задач» справа, в одном ряду бенто.
      expect(groups.right, lessThan(taskLists.left));
      expect(taskLists.top, greaterThan(groups.top - 1));
      expect(taskLists.top, lessThan(groups.bottom + 1));
    });

    testWidgets('Medium: строки групп и переходы сохранены', (tester) async {
      final delegate =
          await _pumpDashboard(tester, size: const Size(800, 1400));

      expect(find.text('Семья'), findsOneWidget);
      expect(find.text('Дом'), findsOneWidget);
      expect(find.byKey(HomePage.allGroupsKey), findsOneWidget);
      expect(find.byKey(HomePage.taskListsKey), findsOneWidget);

      await tester.tap(find.byKey(HomePage.groupKey('d1')));
      await tester.pumpAndSettle();
      expect(delegate.navStack.last.path, '/domain');
      expect(delegate.navStack.last.args['id'], 'd1');
    });

    testWidgets('Expanded: группы плитками сеткой 2 колонки', (tester) async {
      await _pumpDashboard(tester, size: const Size(1200, 900));

      final d1 = _rectOf(tester, HomePage.groupKey('d1'));
      final d2 = _rectOf(tester, HomePage.groupKey('d2'));
      // Две колонки: плитки в одном ряду, вторая правее первой.
      expect(d2.left, greaterThan(d1.right));
      expect(d2.top, closeTo(d1.top, 1));
      // И секции по-прежнему рядом (бенто).
      final groups = _rectOf(tester, HomePage.groupsSectionKey);
      final taskLists = _rectOf(tester, HomePage.taskListsKey);
      expect(groups.right, lessThan(taskLists.left));
    });

    testWidgets('Expanded: пустые группы — подсказка, бенто не падает',
        (tester) async {
      await _pumpDashboard(tester,
          size: const Size(1200, 900), domains: const []);

      expect(find.byKey(HomePage.emptyGroupsKey), findsOneWidget);
      expect(find.text('Групп пока нет — познакомьтесь по QR-коду'),
          findsOneWidget);
      expect(tester.takeException(), isNull);
    });

    testWidgets('Expanded: «Все группы» и «Списки задач» ведут на страницы',
        (tester) async {
      final delegate =
          await _pumpDashboard(tester, size: const Size(1200, 900));

      await tester.tap(find.byKey(HomePage.allGroupsKey));
      await tester.pumpAndSettle();
      expect(delegate.navStack.last.path, '/domains');

      delegate.historyBack();
      await tester.pumpAndSettle();

      await tester.tap(find.byKey(HomePage.taskListsKey));
      await tester.pumpAndSettle();
      expect(delegate.navStack.last.path, '/tasklists');
    });
  });
}
