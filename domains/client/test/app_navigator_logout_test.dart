// Регресс краша логаута (home.dart: pushNamedAndRemoveUntil -> null-check):
//
// AppNavigatorState перекрывает только pushNamed/pushReplacementNamed.
// Штатный NavigatorState.pushNamedAndRemoveUntil уходил в _routeNamed и
// падал "Null check operator used on a null value" на widget.onGenerateRoute! -
// делегат строит страницы через pages: и onGenerateRoute не задаёт.
// Фикс: pushNamedAndRemoveUntil = полный replaceNavigationStack на целевую
// страницу (см. AppNavigatorState в lib/ui/navigation.dart).
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:kinnee/repository/repository.dart';
import 'package:kinnee/ui/l10n/app_localizations.dart';
import 'package:kinnee/ui/navigation.dart';

import 'fake_local_storage.dart';

// Репозиторий на фейковом хранилище: без Isar/Firebase, init пройден
// (repository.late == false), пользователь на месте (ветка «выйти» в home).
Repository _testRepository() {
  final repo = Repository(localStorage: FakeLocalStorage());
  repo.knownRemoteStorages.clear();
  repo.late = false;
  repo.myId = 'u1';
  return repo;
}

Widget _splashPageBuilder(Repository repository) => const Text('splash-page');
Widget _loginPageBuilder(Repository repository) => const Text('login-page');

// Домашний экран с кнопкой выхода - точная копия вызова home.dart:183
// (штатный Navigator.of(context).pushNamedAndRemoveUntil, а не метод делегата).
class _HomePageBuilder extends StatelessWidget {
  const _HomePageBuilder();

  @override
  Widget build(BuildContext context) {
    return ElevatedButton(
      key: const Key('logout'),
      onPressed: () {
        Navigator.of(context).pushNamedAndRemoveUntil('/login', (route) => false);
      },
      child: const Text('home-page'),
    );
  }
}

Future<AppRouterDelegate> _pumpApp(WidgetTester tester) async {
  final delegate = AppRouterDelegate(
    initialRoute: (path: '/splash', constructor: _splashPageBuilder, args: {}),
    unknownRoute: (path: '/unknown', constructor: _splashPageBuilder, args: {}),
    routes: {
      '/login': _loginPageBuilder,
      '/home': (Repository r) => const _HomePageBuilder(),
    },
  );
  delegate.repository = _testRepository();

  await tester.pumpWidget(MaterialApp.router(
    // Каркас (шаг 32): делегат строит AppShell, и на вкладке («/home» →
    // «Сводка») рендерится нижний бар с ARB-подписями - без делегатов
    // локализации кадр падает в AppLocalizations.of.
    localizationsDelegates: AppLocalizations.localizationsDelegates,
    supportedLocales: AppLocalizations.supportedLocales,
    routerDelegate: delegate,
    routeInformationParser: AppRouteInformationParser(),
  ));
  await tester.pumpAndSettle();
  return delegate;
}

void main() {
  testWidgets('логут: pushNamedAndRemoveUntil чистит стек до логина без исключений', (tester) async {
    final delegate = await _pumpApp(tester);

    // Домашний экран поверх сплеша: стек ['/splash', '/home'].
    await delegate.pushNamed('/home');
    await tester.pumpAndSettle();
    expect(find.text('home-page'), findsOneWidget);
    expect(delegate.navStack.map((e) => e.path), ['/splash', '/home']);

    // Выход (home.dart:183). До фикса штатный NavigatorState
    // .pushNamedAndRemoveUntil падал в _routeNamed на onGenerateRoute!.
    await tester.tap(find.byKey(const Key('logout')));
    await tester.pumpAndSettle();

    expect(tester.takeException(), isNull);
    // Весь стек заменен логином, история выхода не осталась.
    expect(delegate.navStack.map((e) => e.path), ['/login']);
    expect(delegate.currentConfiguration, Uri.parse('/login'));
    expect(find.text('login-page'), findsOneWidget);
  });

  testWidgets('pushNamed по-прежнему ходит через делегата (стек растёт)', (tester) async {
    final delegate = await _pumpApp(tester);

    await delegate.navigatorKey.currentState!.pushNamed('/home');
    await tester.pumpAndSettle();

    expect(tester.takeException(), isNull);
    expect(find.text('home-page'), findsOneWidget);
    // Именно push поверх сплеша, а не replace.
    expect(delegate.navStack.map((e) => e.path), ['/splash', '/home']);
  });
}
