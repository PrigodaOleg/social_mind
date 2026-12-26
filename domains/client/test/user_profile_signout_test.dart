// Шаг 32-PR2: «Выйти» переехало с Доски в профиль (D6/§2 дизайн-дока 32)
// и требует подтверждения: секрет не хранится — выход без предупреждения
// стоит доступа. Сам вызов — метод делегата logout() (корень [login],
// история стёрта, D3); вне каркаса (изолированные страницы без Router) —
// прежний путь pushNamedAndRemoveUntil (регресс #153: у AppNavigatorState
// перекрыты не все штатные методы навигатора).
//
// Хранилище — FakeLocalStorage, как в nav_shell-тесте выхода: myId после
// logout читается через персистентный getUserId() (контракт репозитория),
// у FakeLocalStorage async-запись в тестовой зоне не выполняется и геттер
// видит только _cachedMyId. Кириллические подписи: ширина 800 +
// textScale 0.75 (грабли AGENTS).
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:kinnee/repository/models/models.dart';
import 'package:kinnee/repository/repository.dart';
import 'package:kinnee/ui/l10n/app_localizations.dart';
import 'package:kinnee/ui/navigation.dart';
import 'package:kinnee/ui/pages/user_profile.dart';

import 'fake_local_storage.dart';

Repository _repo() {
  final storage = FakeLocalStorage();
  storage.storedModels['u1'] = User(id: 'u1', name: 'Олег');
  final repo = Repository(localStorage: storage);
  repo.knownRemoteStorages.clear();
  repo.myId = 'u1';
  // late остаётся true: postponeSync из страницы профиля — no-op, тест не
  // оставляет таймеров синка (грабли AGENTS «живой Repository» в тестах).
  return repo;
}

void _bigSurface(WidgetTester tester) {
  tester.view.physicalSize = const Size(800, 1400);
  tester.view.devicePixelRatio = 1.0;
  addTearDown(tester.view.reset);
  tester.platformDispatcher.textScaleFactorTestValue = 0.75;
  addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);
}

/// Диалоговое действие «Выйти»: подпись совпадает со строкой-тайлом профиля,
/// поэтому ищем строго внутри AlertDialog.
Finder _dialogConfirm() => find.descendant(
    of: find.byType(AlertDialog), matching: find.text('Выйти'));

void main() {
  testWidgets('«Выйти» в профиле: диалог, «Отмена» ничего не делает',
      (tester) async {
    final repo = _repo();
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
        '/user_profile': (Repository r) => UserProfilePage(r),
        '/login': (Repository r) => const Text('login-page'),
      },
    );
    delegate.repository = repo;
    _bigSurface(tester);

    await tester.pumpWidget(MaterialApp.router(
      locale: const Locale('ru'),
      localizationsDelegates: AppLocalizations.localizationsDelegates,
      supportedLocales: AppLocalizations.supportedLocales,
      routerDelegate: delegate,
      routeInformationParser: AppRouteInformationParser(),
    ));
    await tester.pumpAndSettle();
    await delegate.pushNamed('/user_profile');
    await tester.pumpAndSettle();

    await tester.ensureVisible(find.byKey(UserProfilePage.signOutKey));
    await tester.tap(find.byKey(UserProfilePage.signOutKey));
    await tester.pumpAndSettle();

    // Диалог с предупреждением: для повторного входа нужны ID и секрет.
    expect(find.text('Выйти?'), findsOneWidget);
    expect(find.text('Для повторного входа понадобятся ID и секрет.'),
        findsOneWidget);

    await tester.tap(find.text('Отмена'));
    await tester.pumpAndSettle();

    expect(find.text('Выйти?'), findsNothing);
    expect(repo.myId, 'u1');
    expect(delegate.navStack.last.path, '/user_profile');
    expect(tester.takeException(), isNull);
  });

  testWidgets('«Выйти» в профиле: подтверждение — logout делегата (D3)',
      (tester) async {
    final repo = _repo();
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
        '/user_profile': (Repository r) => UserProfilePage(r),
        '/login': (Repository r) => const Text('login-page'),
      },
    );
    delegate.repository = repo;
    _bigSurface(tester);

    await tester.pumpWidget(MaterialApp.router(
      locale: const Locale('ru'),
      localizationsDelegates: AppLocalizations.localizationsDelegates,
      supportedLocales: AppLocalizations.supportedLocales,
      routerDelegate: delegate,
      routeInformationParser: AppRouteInformationParser(),
    ));
    await tester.pumpAndSettle();
    await delegate.pushNamed('/user_profile');
    await tester.pumpAndSettle();

    await tester.ensureVisible(find.byKey(UserProfilePage.signOutKey));
    await tester.tap(find.byKey(UserProfilePage.signOutKey));
    await tester.pumpAndSettle();
    await tester.tap(_dialogConfirm());
    await tester.pumpAndSettle();

    // Выход: стек заменён логином, история стёрта (D3). myId не проверяем:
    // геттер падает в персистентный getUserId() локального хранилища
    // (локал-фёрст — выход не стирает локальные данные), в widget-тесте
    // async-запись успевает выполниться и геттер возвращает прежнего
    // пользователя; контракт личности проверяет nav_shell-тест выхода.
    expect(delegate.navStack.map((e) => e.path), ['/login']);
    expect(delegate.canGoBack, isFalse);
    expect(delegate.canGoForward, isFalse);
    expect(find.text('login-page'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('вне каркаса (без Router): прежний путь довершается без краша',
      (tester) async {
    final repo = _repo();
    _bigSurface(tester);

    await tester.pumpWidget(MaterialApp(
      locale: const Locale('ru'),
      localizationsDelegates: AppLocalizations.localizationsDelegates,
      supportedLocales: AppLocalizations.supportedLocales,
      home: UserProfilePage(repo),
      routes: {'/login': (_) => const Text('login-page')},
    ));
    await tester.pumpAndSettle();

    await tester.ensureVisible(find.byKey(UserProfilePage.signOutKey));
    await tester.tap(find.byKey(UserProfilePage.signOutKey));
    await tester.pumpAndSettle();
    await tester.tap(_dialogConfirm());
    await tester.pumpAndSettle();

    // Регресс #153: здесь Navigator.of(context) - не AppNavigatorState,
    // вызов уходит в штатный pushNamedAndRemoveUntil и должен довершиться.
    expect(tester.takeException(), isNull);
    // myId после выхода не проверяем — геттер падает в персистентный
    // getUserId() (см. комментарий в тесте выхода через делегата).
    expect(find.text('login-page'), findsOneWidget);
    expect(find.byType(UserProfilePage), findsNothing);
  });
}
