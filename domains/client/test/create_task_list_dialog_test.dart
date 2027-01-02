// Регрессионный тест шторки «Новый список задач» (domain_content):
// «Создать» с пустым именем больше не закрывает диалог молча —
// под полем появляется ошибка, диалог остаётся открытым; с именем —
// создаётся список и происходит переход на него.
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:kinnee/repository/repository.dart';
import 'package:kinnee/ui/keys.dart';
import 'package:kinnee/ui/l10n/app_localizations.dart';
import 'package:kinnee/ui/navigation.dart';
import 'package:kinnee/ui/pages/domain_content.dart';
import 'package:kinnee/ui/pages/domain_list.dart';
import 'package:kinnee/ui/pages/home.dart';
import 'package:kinnee/ui/pages/login.dart';
import 'package:kinnee/ui/pages/splash_screen.dart';
import 'package:kinnee/ui/pages/task_list.dart';
import 'package:kinnee/ui/pages/task_lists.dart';
import 'package:kinnee/ui/pages/unknown_page.dart';

import 'fake_local_storage.dart';

(AppRouterDelegate, Repository) buildHarness() {
  final storage = FakeLocalStorage();
  final repo = Repository(localStorage: storage);
  repo.knownRemoteStorages.clear();
  Repository.instance = repo;

  final delegate = AppRouterDelegate(
    initialRoute: (
      path: SplashScreen.routeName,
      constructor: SplashScreen.new,
      args: {
        'nextRoute': LoginPage.routeName,
        'lottieAsset': 'assets/Lottie/Animation - 1719759862682.json',
        'backgroundTask': (Repository repository) async =>
            repository.lastNavStack,
      }
    ),
    unknownRoute: (
      path: UnknownPage.routeName,
      constructor: UnknownPage.new,
      args: {}
    ),
    routes: {
      LoginPage.routeName: LoginPage.new,
      HomePage.routeName: HomePage.new,
      TaskListsPage.routeName: TaskListsPage.new,
      TaskListPage.routeName: TaskListPage.new,
      DomainListPage.routeName: DomainListPage.new,
      DomainContentPage.routeName: DomainContentPage.new,
    },
  );
  delegate.repository = repo;
  return (delegate, repo);
}

Future<void> pumpHarness(WidgetTester tester, AppRouterDelegate delegate) async {
  await tester.pumpWidget(
    MaterialApp.router(
      localizationsDelegates: AppLocalizations.localizationsDelegates,
      supportedLocales: AppLocalizations.supportedLocales,
      routerDelegate: delegate,
      routeInformationParser: AppRouteInformationParser(),
    ),
  );
  // Splash: lottie animates forever - no pumpAndSettle here.
  await tester.pump(const Duration(milliseconds: 300));
  await tester.pump(const Duration(seconds: 2));
  await tester.pump();
}

/// Логин «Blank user» → домены → «New domain» → контент домена.
Future<void> loginAndOpenDomain(WidgetTester tester) async {
  final (delegate, _) = buildHarness();
  await pumpHarness(tester, delegate);

  await tester.tap(find.text('Try it out'));
  await tester.pumpAndSettle();
  await tester.tap(find.byKey(UiKeys.saveCredentialsConfirmCheckbox));
  await tester.pump();
  await tester.tap(find.byIcon(Icons.arrow_forward));
  await tester.pumpAndSettle();
  expect(find.byKey(HomePage.headerKey), findsOneWidget);

  await tester.tap(find.byKey(HomePage.allGroupsKey));
  await tester.pumpAndSettle();

  await tester.tap(find.byIcon(Icons.add));
  await tester.pumpAndSettle();
  // Шаг 25: имя домена вводится в диалоге. Вводим «New domain», чтобы
  // не менять последующие ожидания хелпера (после шага 32-PR2 заголовок
  // диалога - «New group», введённое имя домена - «New domain», поэтому
  // find.text('New domain') находит только тайл домена).
  await tester.enterText(find.byType(TextFormField), 'New domain');
  await tester.tap(find.text('Save'));
  await tester.pumpAndSettle();
  expect(find.text('New domain'), findsOneWidget);

  await tester.tap(find.text('New domain'));
  await tester.pumpAndSettle();
  expect(find.text('Task lists'), findsOneWidget);

  // На main добавление списка — IconButton playlist_add с тултипом.
  await tester.tap(find.byIcon(Icons.playlist_add));
  await tester.pumpAndSettle();
  expect(find.text('New task list'), findsOneWidget); // заголовок диалога
}

void main() {
  testWidgets('«Создать» с пустым именем: диалог остаётся открытым, ошибка видна',
      (tester) async {
    await loginAndOpenDomain(tester);

    await tester.tap(find.text('New task list'));
    await tester.pumpAndSettle();
    expect(find.text('Create'), findsOneWidget);

    // Пустое имя + «Создать»: диалог НЕ закрывается, показывается ошибка.
    await tester.tap(find.text('Create'));
    await tester.pumpAndSettle();
    expect(find.text('Enter a name'), findsOneWidget);
    expect(find.text('Create'), findsOneWidget,
        reason: 'диалог должен остаться открытым');

    // Повторный «Cancel» закрывает диалог, список не создаётся.
    await tester.tap(find.text('Cancel'));
    await tester.pumpAndSettle();
    expect(find.text('Create'), findsNothing);
    expect(find.text('Task lists'), findsOneWidget);
    expect(find.byType(TaskListPage), findsNothing);
  });

  testWidgets('С именем: список создаётся, переход на него', (tester) async {
    await loginAndOpenDomain(tester);

    await tester.tap(find.text('New task list'));
    await tester.pumpAndSettle();

    await tester.enterText(find.byType(TextFormField), 'My list');
    await tester.tap(find.text('Create'));
    await tester.pumpAndSettle();

    expect(find.text('Create'), findsNothing, reason: 'диалог закрылся');
    expect(find.byType(TaskListPage), findsOneWidget);
    expect(
      find.descendant(
          of: find.byType(AppBar), matching: find.text('My list')),
      findsOneWidget,
    );
  });

  testWidgets('Enter в поле с пустым именем: диалог остаётся открытым',
      (tester) async {
    await loginAndOpenDomain(tester);

    await tester.tap(find.text('New task list'));
    await tester.pumpAndSettle();

    await tester.enterText(find.byType(TextFormField), '   ');
    await tester.testTextInput.receiveAction(TextInputAction.done);
    await tester.pumpAndSettle();

    expect(find.text('Enter a name'), findsOneWidget);
    expect(find.byType(TaskListPage), findsNothing);
  });
}
