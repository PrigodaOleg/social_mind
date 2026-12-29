// Баг 30.12 (PR 3, серый экран mesh-страницы на устройстве): pushNamed
// зарегистрированного ВЛОЖЕННОГО маршрута ('/settings/mesh') сворачивался
// общей эвристикой «последний сегмент = id» (для '/tasklist/<id>') в
// NavStackEntry('/settings', {id: 'mesh'}) - Function.apply звал
// SettingsPage({id: 'mesh'}), у которой параметра id нет - NoSuchMethodError
// и ErrorWidget (серый экран в release) на каждом открытии.
//
// Фикс: зарегистрированный маршрут - самостоятельная страница (та же
// приоритетная ветка containsKey, что и в _entryFromUri); свёртка остаётся
// для незарегистрированных вложенных путей (диплинки '/tasklist/<id>').
import 'dart:async' show unawaited;

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:kinnee/repository/repository.dart';
import 'package:kinnee/ui/navigation.dart';

import 'testing/memory_local_storage.dart';

/// Локальное хранилище без Isar: пользователь известен (тёплое приложение).
class _StubLocalStorage extends MemoryLocalStorage {}

Repository _repo() {
  final repo = Repository(localStorage: _StubLocalStorage());
  repo.myId = 'u1';
  repo.late = false;
  return repo;
}

AppRouterDelegate _delegate() {
  return AppRouterDelegate(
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
      // Страница-источник с кнопкой - ровно как _MeshSection зовёт
      // Navigator.of(context).pushNamed(MeshPage.routeName).
      '/settings': (Repository r, {String? id}) => Builder(
            builder: (context) => TextButton(
              key: const Key('open-mesh'),
              onPressed: () =>
                  Navigator.of(context).pushNamed('/settings/mesh'),
              child: const Text('settings-page'),
            ),
          ),
      '/settings/mesh': (Repository r, {String? id}) =>
          Text('mesh-page${id == null ? '' : ' id=$id'}'),
      // Страница без именованных аргументов - как настоящий SettingsPage:
      // на ней ловится заживление stale-записи истории.
      '/rigid': (Repository r) => const Text('rigid-page'),
      '/tasklist': (Repository r, {String? id}) => Text('tasklist-page:$id'),
      '/login': (Repository r) => const Text('login-page'),
    },
  );
}

Future<void> _pump(WidgetTester tester, AppRouterDelegate delegate) async {
  await tester.pumpWidget(MaterialApp.router(
    routerDelegate: delegate,
    routeInformationParser: AppRouteInformationParser(),
  ));
  await tester.pumpAndSettle();
}

void main() {
  testWidgets('pushNamed зарегистрированного вложенного пути '
      '(/settings/mesh) не сворачивается в root + id', (tester) async {
    final delegate = _delegate();
    delegate.repository = _repo();
    await _pump(tester, delegate);

    // Тёплый переход на '/settings' - штатный путь делегата.
    await delegate.setNewRoutePath(Uri(path: '/settings'));
    await tester.pumpAndSettle();
    expect(find.text('settings-page'), findsOneWidget);

    // Сценарий бага: тап по плитке -> pushNamed('/settings/mesh').
    await tester.tap(find.byKey(const Key('open-mesh')));
    await tester.pumpAndSettle();

    expect(tester.takeException(), isNull,
        reason: 'серый экран на устройстве: NoSuchMethodError при сборке');
    expect(delegate.navStack.last.path, '/settings/mesh',
        reason: 'маршрут не сворачивается в /settings + id');
    expect(delegate.navStack.last.args.containsKey('id'), isFalse);
    // Страница mesh собралась БЕЗ id (SettingsPage({id: 'mesh'}) был краш).
    expect(find.text('mesh-page'), findsOneWidget);
    expect(find.text('mesh-page id=mesh'), findsNothing);
  });

  testWidgets('свёртка для НЕзарегистрированного вложенного пути '
      '(диплинки /tasklist/<id>) сохранена', (tester) async {
    final delegate = _delegate();
    delegate.repository = _repo();
    await _pump(tester, delegate);
    await delegate.setNewRoutePath(Uri(path: '/settings'));
    await tester.pumpAndSettle();

    // pushNamed незарегистрированного вложенного пути - поведение прежнее:
    // root + id (последний сегмент - идентификатор).
    final context = tester.element(find.text('settings-page'));
    unawaited(Navigator.of(context).pushNamed('/tasklist/t123'));
    await tester.pumpAndSettle();

    expect(delegate.navStack.last.path, '/tasklist');
    expect(delegate.navStack.last.args['id'], 't123');
    expect(find.text('tasklist-page:t123'), findsOneWidget);
  });

  testWidgets('stale-запись истории с аргументом, которого страница '
      'не принимает, заживляется сборкой без аргументов', (tester) async {
    // На устройстве пользователя в персистентном стеке уже лежит сломанная
    // запись ('/settings', {id: 'mesh'}) до фикса свёртки: без заживления
    // приложение падало бы при каждом старте, пока запись в истории.
    final delegate = _delegate();
    delegate.repository = _repo();
    await _pump(tester, delegate);

    delegate.replaceNavigationStack([
      NavStackEntry('/splash', {}),
      NavStackEntry('/rigid', {'id': 'mesh'}),
    ]);
    await tester.pumpAndSettle();

    expect(tester.takeException(), isNull,
        reason: 'NoSuchMethodError при сборке stale-записи');
    expect(find.text('rigid-page'), findsOneWidget);
  });
}
