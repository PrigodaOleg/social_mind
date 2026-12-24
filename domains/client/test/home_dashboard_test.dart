// Шаг 32-PR2: «Сводка» вместо «Доски» — шапка (профиль + меню ⋮), секция
// «Группы» (строки моих групп, «Все группы», пустое состояние) и «Списки
// задач» (дизайн-док 32, §2).
//
// Якоря — Key + семантика из ARB: иконки Доски и серый UUID заменены (D6).
// Кириллические подписи в widget-тестах: ширина 800 + textScale 0.75
// (грабли AGENTS «Widget-тесты с кириллическими подписями»).
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:kinnee/repository/models/models.dart';
import 'package:kinnee/repository/repository.dart';
import 'package:kinnee/ui/l10n/app_localizations.dart';
import 'package:kinnee/ui/navigation.dart';
import 'package:kinnee/ui/pages/home.dart';

import 'testing/memory_local_storage.dart';

Repository _repo({String name = 'Маша', List<Domain> domains = const []}) {
  final storage = MemoryLocalStorage();
  storage.seed([
    User(id: 'me', name: name, domainsIds: [for (final d in domains) d.id]),
    ...domains,
  ]);
  final repo = Repository(localStorage: storage);
  repo.knownRemoteStorages.clear();
  repo.myId = 'me';
  // late остаётся true: postponeSync из getModels «Сводки» — no-op, тест не
  // оставляет таймеров синка (грабли AGENTS «живой Repository» в тестах).
  return repo;
}

Widget _stubPage(Repository r, {String? id}) => Text('page:${id ?? ''}');

Future<AppRouterDelegate> _pump(WidgetTester tester, Repository repo) async {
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
      '/domains': _stubPage,
      '/domain': _stubPage,
      '/tasklists': _stubPage,
      '/contacts': _stubPage,
      '/invitations': _stubPage,
      '/notifications': _stubPage,
      '/user_profile': _stubPage,
    },
  );
  delegate.repository = repo;

  tester.view.physicalSize = const Size(800, 1400);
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
  // Открываем «Сводку»: стартовый стек — сплэш-заглушка.
  await delegate.pushNamed('/home');
  await tester.pumpAndSettle();
  return delegate;
}

void main() {
  testWidgets('«Сводка»: шапка с именем, секции групп и списков задач',
      (tester) async {
    final repo = _repo(domains: [
      Domain(id: 'd1', title: 'Семья', originatorId: 'me'),
      Domain(id: 'd2', title: 'Дом', originatorId: 'me'),
    ]);
    final delegate = await _pump(tester, repo);

    // Шапка: аватар + имя (серого UUID на «Сводке» больше нет — D6).
    expect(find.byKey(HomePage.headerKey), findsOneWidget);
    expect(find.text('Маша'), findsOneWidget);
    expect(find.text(repo.me.id), findsNothing);

    // Секция «Группы»: строки моих групп + «Все группы»; «Списки задач».
    expect(find.byKey(HomePage.groupsSectionKey), findsOneWidget);
    expect(find.byKey(HomePage.groupKey('d1')), findsOneWidget);
    expect(find.byKey(HomePage.groupKey('d2')), findsOneWidget);
    expect(find.text('Семья'), findsOneWidget);
    expect(find.text('Дом'), findsOneWidget);
    expect(find.byKey(HomePage.allGroupsKey), findsOneWidget);
    expect(find.byKey(HomePage.taskListsKey), findsOneWidget);
    expect(find.text('Все группы'), findsOneWidget);
    expect(find.text('Списки задач'), findsOneWidget);
    expect(delegate.navStack.last.path, '/home');
  });

  testWidgets('строка группы открывает домен', (tester) async {
    final repo = _repo(domains: [
      Domain(id: 'd1', title: 'Семья', originatorId: 'me'),
    ]);
    final delegate = await _pump(tester, repo);

    await tester.tap(find.byKey(HomePage.groupKey('d1')));
    await tester.pumpAndSettle();

    expect(delegate.navStack.last.path, '/domain');
    expect(delegate.navStack.last.args['id'], 'd1');
    expect(find.text('page:d1'), findsOneWidget);
  });

  testWidgets('«Все группы» и «Списки задач» ведут на свои страницы',
      (tester) async {
    final repo = _repo(domains: [
      Domain(id: 'd1', title: 'Семья', originatorId: 'me'),
    ]);
    var delegate = await _pump(tester, repo);

    await tester.tap(find.byKey(HomePage.allGroupsKey));
    await tester.pumpAndSettle();
    expect(delegate.navStack.last.path, '/domains');

    // Возврат по истории — снова «Сводка».
    delegate.historyBack();
    await tester.pumpAndSettle();
    expect(delegate.navStack.last.path, '/home');

    await tester.tap(find.byKey(HomePage.taskListsKey));
    await tester.pumpAndSettle();
    expect(delegate.navStack.last.path, '/tasklists');
  });

  testWidgets('пустые группы: подсказка ведёт к знакомствам', (tester) async {
    final repo = _repo();
    var delegate = await _pump(tester, repo);

    // Строк групп нет, есть подсказка с призывом познакомиться по QR.
    expect(find.byKey(HomePage.groupKey('d1')), findsNothing);
    expect(find.byKey(HomePage.emptyGroupsKey), findsOneWidget);
    expect(find.text('Групп пока нет — познакомьтесь по QR-коду'),
        findsOneWidget);
    expect(find.text('Все группы'), findsOneWidget);

    await tester.tap(find.byKey(HomePage.emptyGroupsKey));
    await tester.pumpAndSettle();
    expect(delegate.navStack.last.path, '/invitations');
  });

  testWidgets('шапка открывает профиль', (tester) async {
    final repo = _repo();
    final delegate = await _pump(tester, repo);

    await tester.tap(find.byKey(HomePage.headerKey));
    await tester.pumpAndSettle();
    expect(delegate.navStack.last.path, '/user_profile');
  });

  testWidgets('меню ⋮: контакты, приглашения, правила уведомлений, профиль',
      (tester) async {
    final repo = _repo();
    final delegate = await _pump(tester, repo);

    await tester.tap(find.byKey(HomePage.moreMenuKey));
    await tester.pumpAndSettle();

    // Пункты меню — редкие действия вглубь (реш. №3, №5).
    expect(find.text('Контакты'), findsOneWidget);
    expect(find.text('Приглашения и знакомства'), findsOneWidget);
    expect(find.text('Правила уведомлений'), findsOneWidget);
    expect(find.text('Профиль пользователя'), findsOneWidget);

    // Модальный барьер открытого меню: повторный тап мимо пунктов (точная
    // координата ⋮ на ферме) закрывает меню БЕЗ навигации — синтетический
    // driver тоглит «открыто/закрыто», а не «меню не открывается»
    // (замечание фермы к сборке 5a9a640).
    await tester.tapAt(const Offset(40, 300));
    await tester.pumpAndSettle();
    expect(find.text('Контакты'), findsNothing);
    expect(delegate.navStack.last.path, '/home');

    // Меню переоткрывается, пункт ведёт на свою страницу.
    await tester.tap(find.byKey(HomePage.moreMenuKey));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Контакты'));
    await tester.pumpAndSettle();
    expect(delegate.navStack.last.path, '/contacts');
  });

  testWidgets('пустое имя: в шапке слово страницы, не destination',
      (tester) async {
    final repo = _repo(name: '');
    await _pump(tester, repo);

    // §2: шапка = «аватар + имя»; при пустом имени (Blank user) — слово
    // страницы «Сводка», а не название destination «Профиль»
    // (замечание фермы к сборке 5a9a640). Ярлык «Сводка» есть и в нижнем
    // баре — ищем строго внутри шапки.
    expect(find.descendant(
        of: find.byKey(HomePage.headerKey),
        matching: find.text('Сводка')), findsOneWidget);
    expect(find.descendant(
        of: find.byKey(HomePage.headerKey),
        matching: find.text('Профиль пользователя')), findsNothing);
  });
}
