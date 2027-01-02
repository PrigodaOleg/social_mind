// Integration tests (real device/emulator) exercising and verifying the
// "create" buttons on a fresh / offline user:
//   - TaskListsPage "add list" button (Icons.add) creating a list with
//     parentId = user, then opening it and adding a task via the FAB
//     (Icons.add_task) on the list page opened WITH an id.
//   - TaskListPage "rename list" flow: the AppBar settings button
//     (Icons.settings_outlined) opens a dialog whose Save button renames
//     the list (AppBar title updates, the rename persists across restart).
//   - DomainListPage "create new domain" button (Icons.add; FAB since
//     the domain list restyle - previously Icons.add_circle).
//
// NOTE: the test resets its own state at startup (deletes the Isar files
// from the app's documents directory), so NO `pm clear` / uninstall is
// required before a re-run: on iOS an uninstall+reinstall resets the
// developer-profile trust ("Untrusted Developer" again) and needs a
// manual Settings round-trip. Android `pm clear` in the runner stays as
// extra hygiene, but the test is resilient without it too.
//
// Uses the REAL IsarStorage() on-device (not FakeLocalStorage) to catch
// on-device storage issues; the test user is made fully offline by clearing
// knownRemoteStorages (mirrors test/e2e/startup_navigation_test.dart), so no
// Firebase/Supabase backend is required.
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:integration_test/integration_test.dart';

import 'dart:io';

import 'package:path_provider/path_provider.dart' as pp;

import 'package:kinnee/local_storage/local_storage.dart';
import 'package:kinnee/repository/repository.dart';
import 'package:kinnee/ui/l10n/app_localizations.dart';
import 'package:kinnee/ui/keys.dart';
import 'package:kinnee/ui/navigation.dart';
import 'package:kinnee/ui/pages/home.dart';
import 'package:kinnee/ui/pages/login.dart';
import 'package:kinnee/ui/pages/domain_list.dart';
import 'package:kinnee/ui/pages/domain_content.dart';
import 'package:kinnee/ui/pages/task_list.dart';
import 'package:kinnee/ui/pages/task_lists.dart';
import 'package:kinnee/ui/pages/splash_screen.dart';
import 'package:kinnee/ui/pages/unknown_page.dart';
import 'package:kinnee/ui/widgets/task_list_tile.dart';

// Builds the routes table mirroring lib/app.dart's App.build, for the
// subset of pages this test exercises (plus the unknown-route fallback).
AppRouterDelegate buildDelegate(
  Repository repo,
  Future<List<NavStackEntry>?> Function(Repository repository) backgroundTask,
) {
  final delegate = AppRouterDelegate(
    loginRoutePath: LoginPage.routeName,
    initialRoute: (
      path: SplashScreen.routeName,
      constructor: SplashScreen.new,
      args: {
        'nextRoute': LoginPage.routeName,
        'lottieAsset': 'assets/Lottie/Animation - 1719759862682.json',
        'backgroundTask': backgroundTask,
      }
    ),
    unknownRoute: (
      path: UnknownPage.routeName,
      constructor: UnknownPage.new,
      args: {}
    ),
    routes: {
      // На устройстве пуш-инициализация после входа не запускается:
      // системный диалог POST_NOTIFICATIONS заставляет Android пересоздать
      // MainActivity - движок с тестовым изолятом погибает (диагностика
      // e2e-android 16.12: wm_relaunch_activity после GrantPermissionsActivity).
      LoginPage.routeName: (Repository repo, {Key? key}) =>
          LoginPage(repo, key: key, onLoggedIn: (_) async {}),
      HomePage.routeName: HomePage.new,
      DomainListPage.routeName: DomainListPage.new,
      DomainContentPage.routeName: DomainContentPage.new,
      TaskListPage.routeName: TaskListPage.new,
      TaskListsPage.routeName: TaskListsPage.new,
    },
  );
  delegate.repository = repo;
  return delegate;
}

// Passes the splash screen (fixed pumps, NOT pumpAndSettle: the lottie
// animation on the splash can animate indefinitely) - mirrors
// test/e2e/startup_navigation_test.dart.
Future<void> passSplash(WidgetTester tester) async {
  await tester.pump(const Duration(milliseconds: 300));
  await tester.pump(const Duration(seconds: 2));
  await tester.pump();
}

// Тап по плитке «Сводки» (HomeView): плитки живут в ListView, ленивый
// sliver НЕ СТРОИТ строки ниже первого экрана — find.byKey возвращает
// 0 виджетов (инцидент 01.01.2027, краснота e2e-android после мержа
// #222: в сценарии B у дашборда на 2 строки групп больше, чем в A, и
// плитка «Списки задач» на CI-вьюпорте оказалась за фолдом; локально
// виджет-тест на том же AVD проходил — высота контента на границе).
// Диагностика падения печатает вьюпорт и стек навигации, тап -
// через scrollUntilVisible, как в patrol-конвенции «scrollTo перед тапом».
Future<void> tapDashboardTile(
  WidgetTester tester,
  AppRouterDelegate delegate,
  Key key,
) async {
  final finder = find.byKey(key);
  if (finder.evaluate().isEmpty) {
    debugPrint('create-buttons: tile $key not built (below the fold); '
        'physicalSize=${tester.view.physicalSize} '
        'dpr=${tester.view.devicePixelRatio} '
        'navStack=${delegate.navStack.map((e) => e.path).toList()}');
  }
  // Плитка бывает построена, но НЕ hit-testable: сразу после pageBack
  // ModalRoute ещё держит IgnorePointer (незавершённый FadeForwards-
  // переход на медленном раннере; инцидент 01.01.2027, в hit-цепочке
  // RenderOffstage/IgnorePointer). tester.tap такой тап молча
  // предупреждает и не доставляет — проверяем hit-test сами и ретраим
  // с прокачкой реального времени (живой биндинг интеграционного теста);
  // пустой finder (плитка ниже фолда, ленивый sliver) — скроллим.
  for (var attempt = 0; attempt < 6; attempt++) {
    if (finder.evaluate().isEmpty) {
      await tester.scrollUntilVisible(
        finder,
        200,
        scrollable: find.byType(Scrollable).first,
      );
    }
    final renderObject = finder.evaluate().single.renderObject;
    if (renderObject is RenderBox && renderObject.hasSize) {
      final center = renderObject.localToGlobal(
        renderObject.size.center(Offset.zero),
      );
      final result = tester.hitTestOnBinding(center);
      if (result.path.any((entry) => entry.target == renderObject)) {
        await tester.tap(finder, warnIfMissed: false);
        return;
      }
    }
    debugPrint('create-buttons: tile $key not hit-testable yet '
        '(attempt $attempt; navStack='
        '${delegate.navStack.map((e) => e.path).toList()})');
    await tester.pump(const Duration(milliseconds: 250));
    await tester.pump(const Duration(milliseconds: 250));
    await tester.pumpAndSettle();
  }
  // Последняя попытка - пусть падает с честной диагностикой.
  debugPrint('create-buttons: tile $key UNTAPPABLE after 6 attempts; '
      'navStack=${delegate.navStack.map((e) => e.path).toList()}');
  await tester.tap(finder);
}

// Шаг 25: FAB-создание домена диалоговое, и тайл появляется на emit bloc'а
// ДО завершения Isar-записи (`DomainListBloc._onCreation` эммитит раньше
// `await me.linkTo`; путь персистентности не менялся - это local-first).
// За созданием в сценарии A2 сразу следует teardown виджета и «рестарт»:
// завершение записи нужно ждать явно, иначе домен теряется и сценарий
// восстановления стека падает ('Found 0 widgets "New domain"').
Future<void> waitForDomainsStored(Repository repo, {required int count}) async {
  final deadline = DateTime.now().add(const Duration(seconds: 10));
  while (DateTime.now().isBefore(deadline)) {
    final ids = repo.me.domainsIds;
    if (ids.length >= count) {
      var allStored = true;
      for (final id in ids) {
        if (repo.getModel<Domain>(id) == null) {
          allStored = false;
          break;
        }
      }
      if (allStored) return;
    }
    await Future<void>.delayed(const Duration(milliseconds: 100));
  }
  fail('Domains were not persisted to Isar within 10s '
      '(me.domainsIds=${repo.me.domainsIds})');
}

// Deletes the Isar database files (db + lock/tmp) from the app's documents
// directory - the directory IsarStorage opens its default instance in
// (lib/local_storage/isar/isar_storage.dart). userId and every model live
// INSIDE Isar (OperationalBox 'userId' / ModelBox), so removing the files
// fully resets local state.
//
// WHY in-test: on iOS, uninstalling the app to reset state also resets the
// developer-profile trust -> the reinstall launches as "Untrusted Developer"
// and every subsequent run needs a manual Settings round-trip. Deleting the
// Isar files in-test keeps the app installed (trust intact) and makes the
// test self-resetting on every platform.
Future<void> resetIsarFiles() async {
  final docsPath = (await pp.getApplicationDocumentsDirectory()).path;
  final dir = Directory(docsPath);
  if (!dir.existsSync()) return;
  final isarFileRegExp = RegExp(r'^default\.(isar|lock)$|^default\.isar\.');
  await for (final f in dir.list()) {
    if (f is File && isarFileRegExp.hasMatch(f.path.split(Platform.pathSeparator).last)) {
      await f.delete();
    }
  }
}

void main() {
  IntegrationTestWidgetsFlutterBinding.ensureInitialized();

  testWidgets('create-task and create-domain buttons work end to end', (tester) async {
    await resetIsarFiles();

    final storage = IsarStorage();
    final repo = Repository(localStorage: storage);
    // No remote backend in this test: clearing the known-storage factories
    // keeps initRemoteStorages()/createUserRemoteStorages() no-ops (same
    // trick as test/e2e/startup_navigation_test.dart), so the repository
    // stays fully offline (local-first).
    repo.knownRemoteStorages.clear();

    // ---------------------------------------------------------------- A ----
    // Scenario A: fresh device, full real flow via the real splash
    // background task (mirrors App.locateUser minus push notifications).
    Future<List<NavStackEntry>?> freshBackgroundTask(Repository repository) async {
      await repository.init();
      return repository.lastNavStack;
    }

    var delegate = buildDelegate(repo, freshBackgroundTask);

    await tester.pumpWidget(
      MaterialApp.router(
        // Фиксируем локаль: тест ищет английские строки ('Hi there' и т.п.),
        // а физическое устройство может быть локализовано иначе (ru-RU у
        // Samsung Galaxy A15) — тогда все find.text() не находят виджеты.
        locale: const Locale('en'),
        localizationsDelegates: AppLocalizations.localizationsDelegates,
        supportedLocales: AppLocalizations.supportedLocales,
        routerDelegate: delegate,
        routeInformationParser: AppRouteInformationParser(),
      ),
    );

    await passSplash(tester);

    // Empty Isar -> no local user -> LoginPage.
    expect(find.text('Hi there'), findsOneWidget);
    expect(find.text('Try it out'), findsOneWidget);

    // "Try it out" (бывший «Blank user», шаг 52) -> SaveUserCredentialsPage modal
    await tester.tap(find.text('Try it out'));
    await tester.pumpAndSettle();
    expect(find.byIcon(Icons.arrow_forward), findsOneWidget);

    // Блокирующее подтверждение сохранения кредов (PR-C, RFC #010).
    await tester.tap(find.byKey(UiKeys.saveCredentialsConfirmCheckbox));
    await tester.pump();
    await tester.tap(find.byIcon(Icons.arrow_forward));
    await tester.pumpAndSettle();

    // Landed on the Summary dashboard (шаг 32-PR2): якорь — шапка,
    // серый UUID с главного экрана убран (D6, ID виден в профиле).
    expect(find.byKey(HomePage.headerKey), findsOneWidget);
    expect(find.text(repo.me.id), findsNothing);
    expect(tester.takeException(), isNull);

    // ------------------------------------------------------------- A1 -----
    // Summary: the task-lists row (keyed anchor since step 32-PR2, the
    // icon anchors of the old Доска are gone) opens the /tasklists
    // overview page.
    await tapDashboardTile(tester, delegate, HomePage.taskListsKey);
    await tester.pumpAndSettle();

    // Fresh user: the overview is empty, only the add control is present.
    expect(find.text('New task list'), findsNothing);

    // Add a new task list (parentId = user via me.linkTo; local-first:
    // the tile appears immediately).
    await tester.tap(find.byIcon(Icons.add));
    await tester.pumpAndSettle();
    expect(tester.takeException(), isNull);
    expect(
      find.text('New task list'),
      findsOneWidget,
      reason: 'the add-list button must create a visible list tile '
          '(TaskListsBloc._onCreation sets parentId via me.linkTo)',
    );

    // Open the created list (navigates to /tasklist/<id>) and add a task
    // via the FAB.
    await tester.tap(find.text('New task list'));
    await tester.pumpAndSettle();

    final tilesBeforeA1 = find.byType(TaskListTile).evaluate().length;
    await tester.tap(find.byIcon(Icons.add_task));
    await tester.pumpAndSettle();
    expect(tester.takeException(), isNull);
    final tilesAfterA1 = find.byType(TaskListTile).evaluate().length;
    expect(
      tilesAfterA1,
      tilesBeforeA1 + 1,
      reason: 'FAB on the task list opened with an id must add a visible '
          'task tile',
    );

    // Rename the list via the AppBar settings dialog.
    await tester.tap(find.byIcon(Icons.settings_outlined));
    await tester.pumpAndSettle();

    // The task tiles are editable too, so scope the finders to the dialog.
    final dialog = find.byType(AlertDialog);
    await tester.enterText(
        find.descendant(of: dialog, matching: find.byType(TextField)),
        'Renamed list');
    await tester.tap(find.descendant(
        of: dialog, matching: find.widgetWithText(FilledButton, 'Save')));
    await tester.pumpAndSettle();
    expect(tester.takeException(), isNull);

    // The AppBar title now shows the new name.
    expect(
      find.text('Renamed list'),
      findsOneWidget,
      reason: 'renaming the task list must update the AppBar title '
          '(TaskListBloc._onTitleChanged -> saveModel -> emit)',
    );

    // ------------------------------------------------------------- A2 -----
    // Back: tasklist/<id> -> tasklists overview -> Summary, then domain
    // creation via Summary -> «All groups» row (keyed anchor).
    await tester.pageBack();
    await tester.pumpAndSettle();
    expect(find.text('Task lists'), findsOneWidget);

    await tester.pageBack();
    await tester.pumpAndSettle();
    expect(find.byKey(HomePage.headerKey), findsOneWidget);

    await tapDashboardTile(tester, delegate, HomePage.allGroupsKey);
    await tester.pumpAndSettle();

    await tester.tap(find.byIcon(Icons.add));
    await tester.pumpAndSettle();
    expect(tester.takeException(), isNull);
    // Шаг 25: имя домена вводится в диалоге (domain_name_dialog). Без
    // ввода домен не создаётся (раньше FAB создавал 'New domain' сразу,
    // и expect ниже ловил заголовок открытого диалога вместо тайла).
    await tester.enterText(find.byType(TextFormField), 'New domain');
    await tester.tap(find.text('Save'));
    await tester.pumpAndSettle();
    expect(
      find.text('New domain'),
      findsOneWidget,
      reason: 'Domain creation dialog must add a visible '
          'domain tile (Bug 2: lib/state/domain_list/domain_list.dart '
          '_onCreation may throw before emit)',
    );
    // Домен обязан доехать до Isar до teardown'а: тайл рисуется на emit,
    // запись завершается позже (см. waitForDomainsStored).
    await waitForDomainsStored(repo, count: 1);

    // ---------------------------------------------------------------- B ----
    // Scenario B: restart with the restored nav stack (the user's actual
    // device scenario - app killed and relaunched with a saved nav stack).
    // Tear down the widget tree; the SAME repository (and its already-open
    // Isar instance) is reused - do NOT call init() again.
    await tester.pumpWidget(const SizedBox());
    await tester.pump();

    Future<List<NavStackEntry>?> restoreBackgroundTask(Repository repository) async {
      return repository.lastNavStack;
    }

    delegate = buildDelegate(repo, restoreBackgroundTask);

    await tester.pumpWidget(
      MaterialApp.router(
        // Фиксируем локаль: тест ищет английские строки ('Hi there' и т.п.),
        // а физическое устройство может быть локализовано иначе (ru-RU у
        // Samsung Galaxy A15) — тогда все find.text() не находят виджеты.
        locale: const Locale('en'),
        localizationsDelegates: AppLocalizations.localizationsDelegates,
        supportedLocales: AppLocalizations.supportedLocales,
        routerDelegate: delegate,
        routeInformationParser: AppRouteInformationParser(),
      ),
    );

    await passSplash(tester);

    // Список доменов - bloc-driven: после восстановления стека ждём первую
    // эмиссию bloc'а (splash в passSplash фиксированными пампами, не settle).
    await tester.pumpAndSettle();

    // Landed directly on the restored page (DomainListPage: navStack was
    // [home, domains] after scenario A2) - NOT back on LoginPage/HomePage.
    expect(find.text('New domain'), findsOneWidget);
    expect(tester.takeException(), isNull);

    // Create one more domain on the restored page.
    await tester.tap(find.byIcon(Icons.add));
    await tester.pumpAndSettle();
    expect(tester.takeException(), isNull);
    // Шаг 25: имя домена вводится в диалоге (domain_name_dialog).
    await tester.enterText(find.byType(TextFormField), 'New domain');
    await tester.tap(find.text('Save'));
    await tester.pumpAndSettle();
    expect(find.text('New domain'), findsNWidgets(2));

    // Back: domains -> Summary, then to the overview page: the list created
    // in A1 must be there (persisted with parentId = user), and adding one
    // more task to it must work after the restart-with-restored-stack.
    await tester.pageBack();
    await tester.pumpAndSettle();
    expect(find.byKey(HomePage.headerKey), findsOneWidget);

    await tapDashboardTile(tester, delegate, HomePage.taskListsKey);
    await tester.pumpAndSettle();

    expect(
      find.text('Renamed list'),
      findsOneWidget,
      reason: 'the task list created and renamed in A1 must survive the restart '
          '(persisted with parentId = user)',
    );
    await tester.tap(find.text('Renamed list'));
    await tester.pumpAndSettle();

    final tilesBeforeB = find.byType(TaskListTile).evaluate().length;
    expect(tilesBeforeB, greaterThanOrEqualTo(1));
    await tester.tap(find.byIcon(Icons.add_task));
    await tester.pumpAndSettle();
    expect(tester.takeException(), isNull);
    final tilesAfterB = find.byType(TaskListTile).evaluate().length;
    expect(tilesAfterB, tilesBeforeB + 1);
  });
}
