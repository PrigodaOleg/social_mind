import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:kinnee/repository/repository.dart';
import 'package:kinnee/ui/l10n/app_localizations.dart';
import 'package:kinnee/ui/navigation.dart';
import 'package:kinnee/ui/pages/splash_screen.dart';

import '../fake_local_storage.dart';

// Холодный старт вошедшего пользователя: splash восстанавливает сохранённый
// стек навигации (locateUser -> lastNavStack). Пакет сплеша после фоновой
// задачи ждёт ещё `duration` и зовёт навигацию (pushReplacementNamed с пустым
// именем) на собственном context. Мгновенная замена стека размонтировала
// splash, запрос приходил на мёртвый context, и в лог уходило
// "AnimatedSplashScreen -> error in jump to next screen ... Null check
// operator used on a null value" - стек при этом был уже восстановлен.
// Пакет глотает исключение и только печатает его, поэтому тест собирает
// вывод print.

// Синтетические страницы: рендерят путь маршрута текстом (без l10n/lottie).
Widget Function(Repository repository, {dynamic args}) _textPage(String path) {
  Widget page(Repository repository, {dynamic args}) => Text(path);
  return page;
}

/// Задача старта, возвращающая [stack], с типом как у `App.locateUser`:
/// будущее объявлено явно как nullable. У замыкания-литерала тип выводится из
/// тела (`Future<List<NavStackEntry>>` без `?`) - это отдельный сценарий.
Future<List<NavStackEntry>?> Function(Repository repository) _savedStack(
  List<NavStackEntry>? stack,
) {
  Future<List<NavStackEntry>?> task(Repository repository) async => stack;
  return task;
}

AppRouterDelegate _delegate(
  Repository repo,
  Future<List<NavStackEntry>?> Function(Repository repository) backgroundTask,
) {
  final delegate = AppRouterDelegate(
    loginRoutePath: '/login',
    initialRoute: (
      path: SplashScreen.routeName,
      constructor: SplashScreen.new,
      args: {
        'nextRoute': '/login',
        'lottieAsset': 'assets/Lottie/Animation - 1719759862682.json',
        'backgroundTask': backgroundTask,
      },
    ),
    unknownRoute: (path: '/unknown', constructor: _textPage('/unknown'), args: {}),
    routes: {
      '/login': _textPage('/login'),
      '/home': _textPage('/home'),
      '/tasks': _textPage('/tasks'),
    },
  );
  delegate.repository = repo;
  return delegate;
}

Repository _repository() =>
    Repository(localStorage: FakeLocalStorage())..knownRemoteStorages.clear();

/// Прогоняет [body], собирая всё, что напечатано через print.
Future<List<String>> _capturingPrints(
  Future<void> Function() body,
) async {
  final printed = <String>[];
  await runZoned(
    body,
    zoneSpecification: ZoneSpecification(
      print: (_, _, _, line) => printed.add(line),
    ),
  );
  return printed;
}

Future<void> _pumpApp(WidgetTester tester, AppRouterDelegate delegate) async {
  await tester.pumpWidget(
    MaterialApp.router(
      // Каркас (шаг 32): делегат строит AppShell — на вкладке («/home» →
      // «Сводка») рендерится нижний бар с ARB-подписями, без делегатов
      // локализации кадр падает в AppLocalizations.of.
      localizationsDelegates: AppLocalizations.localizationsDelegates,
      supportedLocales: AppLocalizations.supportedLocales,
      routerDelegate: delegate,
      routeInformationParser: AppRouteInformationParser(),
    ),
  );
}

/// Проходит splash от старта до восстановленной страницы: анимация (200ms),
/// фоновая задача, отложенная пакетом навигация (1000ms) и выход старого
/// маршрута. pumpAndSettle не используем: lottie может анимироваться
/// бесконечно. [beforeTask] выполняется после первого кадра, пока идёт
/// анимация и фоновая задача ещё не завершена. Возвращает всё напечатанное.
Future<List<String>> _passSplash(
  WidgetTester tester,
  AppRouterDelegate delegate, {
  Future<void> Function()? beforeTask,
}) {
  return _capturingPrints(() async {
    await _pumpApp(tester, delegate);
    await tester.pump(const Duration(milliseconds: 100));
    await beforeTask?.call();
    // Анимация закончилась, задача выполнена.
    await tester.pump(const Duration(milliseconds: 200));
    // Кадры между завершением задачи и отложенной навигацией пакета - в
    // реальном приложении они идут непрерывно.
    for (var i = 0; i < 6; i++) {
      await tester.pump(const Duration(milliseconds: 100));
    }
    await tester.pump(const Duration(seconds: 1));
    await tester.pump();
    // Выход старого маршрута splash из стека.
    await tester.pump(const Duration(milliseconds: 500));
    await tester.pump();
  });
}

void main() {
  testWidgets('a saved stack is restored without a navigation error',
      (tester) async {
    final delegate = _delegate(_repository(), _savedStack([NavStackEntry('/home', {})]));

    final printed = await _passSplash(tester, delegate);

    // Оказались на восстановленной странице, а не на логине.
    expect(find.text('/home'), findsOneWidget);
    expect(find.text('/login'), findsNothing);
    expect(find.byType(SplashScreen), findsNothing);
    expect(delegate.navStack.map((e) => e.path), ['/home']);
    expect(delegate.currentConfiguration.path, '/home');
    expect(tester.takeException(), isNull);
    // Задача не «падала», и пакет сплеша не споткнулся о размонтированный
    // context: в логе нет ни ошибки задачи, ни ошибки навигации.
    expect(
      printed.where((line) => line.contains('Splash background task failed')),
      isEmpty,
    );
    expect(
      printed.where((line) => line.contains('error in jump to next screen')),
      isEmpty,
      reason: 'the splash package must navigate while its state is mounted',
    );
  });

  testWidgets('the saved stack is applied by the splash navigation request',
      (tester) async {
    // Стек не подменяется в момент завершения фоновой задачи: splash остаётся
    // в дереве до собственного запроса навигации пакета.
    final delegate = _delegate(
      _repository(),
      _savedStack([NavStackEntry('/home', {}), NavStackEntry('/tasks', {})]),
    );
    await _capturingPrints(() async {
      await _pumpApp(tester, delegate);
      // Анимация (200ms) закончилась, задача выполнена - стек ещё не тронут.
      await tester.pump(const Duration(milliseconds: 300));
      expect(find.byType(SplashScreen), findsOneWidget);
      expect(delegate.navStack.map((e) => e.path), ['/splash']);
      await tester.pump(const Duration(milliseconds: 600));
      expect(find.byType(SplashScreen), findsOneWidget);
      expect(delegate.navStack.map((e) => e.path), ['/splash']);
      // Отложенная пакетом навигация: 1000ms после задачи.
      await tester.pump(const Duration(milliseconds: 500));
      expect(delegate.navStack.map((e) => e.path), ['/home', '/tasks']);
      await tester.pump();
      expect(find.text('/tasks'), findsOneWidget);
      // Выход старого маршрута splash из стека.
      await tester.pump(const Duration(milliseconds: 500));
      await tester.pump();
    });
    expect(find.byType(SplashScreen), findsNothing);
    expect(find.text('/tasks'), findsOneWidget);
    expect(delegate.navStack.map((e) => e.path), ['/home', '/tasks']);
    expect(tester.takeException(), isNull);
  });

  testWidgets('a task typed as a non-nullable list restores the stack too',
      (tester) async {
    // У замыкания-литерала будущее выводится как Future<List<NavStackEntry>>
    // (без ?). Проверка аргумента onTimeout по фактическому типу будущего
    // падала TypeError: задача «падала», и вошедший пользователь попадал на
    // логин вместо восстановленного стека.
    final delegate = _delegate(
      _repository(),
      (Repository repository) async => [NavStackEntry('/home', {})],
    );

    final printed = await _passSplash(tester, delegate);

    expect(find.text('/home'), findsOneWidget);
    expect(find.text('/login'), findsNothing);
    expect(
      printed.where((line) => line.contains('Splash background task failed')),
      isEmpty,
    );
    expect(
      printed.where((line) => line.contains('error in jump to next screen')),
      isEmpty,
    );
    expect(tester.takeException(), isNull);
  });

  testWidgets('a cold-start link is applied on top of the restored stack',
      (tester) async {
    // Стек восстанавливается только вошедшему пользователю, а ссылка на
    // холодном старте приходит, пока репозиторий ещё не инициализирован
    // (init() идёт внутри фоновой задачи).
    final repo = _repository()..myId = 'me';
    final delegate = _delegate(repo, _savedStack([NavStackEntry('/home', {})]));

    final printed = await _passSplash(
      tester,
      delegate,
      beforeTask: () => delegate.setNewRoutePath(Uri.parse('/tasks')),
    );

    expect(find.text('/tasks'), findsOneWidget);
    expect(delegate.navStack.map((e) => e.path), ['/home', '/tasks']);
    expect(tester.takeException(), isNull);
    expect(
      printed.where((line) => line.contains('error in jump to next screen')),
      isEmpty,
    );
  });

  testWidgets('a link after init applies on top of the pending restored stack (D8)',
      (tester) async {
    final repo = _repository();
    final delegate = _delegate(repo, _savedStack([NavStackEntry('/home', {})]));

    await _capturingPrints(() async {
      await _pumpApp(tester, delegate);
      await tester.pump(const Duration(milliseconds: 300));
      // Ссылка пришла, пока splash ещё не применил восстановленный стек:
      // она применяется поверх него самой заменой стека (D8, шаг 32).
      repo.late = false;
      repo.myId = 'me';
      await delegate.setNewRoutePath(Uri.parse('/tasks'));
      await tester.pump();
      await tester.pump(const Duration(seconds: 2));
      await tester.pump();
    });

    expect(find.text('/tasks'), findsOneWidget);
    // Ссылка поверх головы истории: '/home' остаётся в стеке (под окном
    // страниц он offstage), «назад» вернёт на него.
    expect(find.text('/home'), findsNothing);
    expect(delegate.navStack.map((e) => e.path), ['/home', '/tasks']);
    expect(tester.takeException(), isNull);
  });

  testWidgets(
      'a start task that never finishes does not log out a local user',
      (tester) async {
    // Fold 7 (сборка test7): на медленной сети Repository.init() не уложился
    // в 30 с - таймаут отдавал страницу логина залогиненному пользователю
    // («сплэш завис → логин»). Таймаут открывает сохранённый стек:
    // приложение local-first, удалённые хранилища доедут позже.
    final hang = Completer<List<NavStackEntry>?>();
    Future<List<NavStackEntry>?> task(Repository repository) => hang.future;
    final repo = _repository()..myId = 'me';
    // late == true (init не завершён) - сеттер стека no-op, пишем в хранилище.
    repo.localStorage.storeOpItem(
      'lastNavStack',
      [NavStackEntry('/home', {}), NavStackEntry('/tasks', {})],
    );
    final delegate = _delegate(repo, task);

    await _capturingPrints(() async {
      await _pumpApp(tester, delegate);
      await tester.pump(const Duration(milliseconds: 100));
      expect(find.byType(SplashScreen), findsOneWidget);
      // Кадр, закрывающий анимацию сплэша (200 мс): только кадром тикер
      // доигрывает - отсюда пакет зовёт задачу старта и её таймаут (30 с).
      await tester.pump(const Duration(milliseconds: 300));
      expect(find.byType(SplashScreen), findsOneWidget);
      // Таймаут задачи старта: задача всё ещё висит, приложение на сплэше.
      await tester.pump(const Duration(seconds: 30, milliseconds: 200));
      expect(find.byType(SplashScreen), findsOneWidget);
      // Отложенная пакетом навигация (1 с) и выход маршрута splash.
      await tester.pump(const Duration(seconds: 1));
      await tester.pump(const Duration(milliseconds: 500));
      await tester.pump();
    });

    expect(find.text('/tasks'), findsOneWidget);
    expect(find.text('/login'), findsNothing);
    expect(find.byType(SplashScreen), findsNothing);
    expect(delegate.navStack.map((e) => e.path), ['/home', '/tasks']);
    expect(tester.takeException(), isNull);
  });

  testWidgets('a start task that never finishes sends a userless device to login',
      (tester) async {
    final hang = Completer<List<NavStackEntry>?>();
    Future<List<NavStackEntry>?> task(Repository repository) => hang.future;
    final delegate = _delegate(_repository(), task);

    await _capturingPrints(() async {
      await _pumpApp(tester, delegate);
      await tester.pump(const Duration(milliseconds: 100));
      await tester.pump(const Duration(milliseconds: 300));
      expect(find.byType(SplashScreen), findsOneWidget);
      await tester.pump(const Duration(seconds: 30, milliseconds: 200));
      expect(find.byType(SplashScreen), findsOneWidget);
      await tester.pump(const Duration(seconds: 1));
      await tester.pump(const Duration(milliseconds: 500));
      await tester.pump();
    });

    expect(find.text('/login'), findsOneWidget);
    expect(find.byType(SplashScreen), findsNothing);
    expect(tester.takeException(), isNull);
  });
}
