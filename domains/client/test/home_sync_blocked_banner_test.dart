import 'dart:async' show unawaited;

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:kinnee/remote_storage/remote_storage.dart';
import 'package:kinnee/repository/repository.dart';
import 'package:kinnee/ui/app_shell.dart';
import 'package:kinnee/ui/l10n/app_localizations.dart';
import 'package:kinnee/ui/pages/home.dart';

import 'testing/memory_local_storage.dart';

// Баннер блокировки синхронизации живёт в каркасе (AppShell, шаг 32): когда
// правки не синхронизируются из-за отсутствия аккаунта (неверный секрет,
// учетка не восстанавливается), репозиторий молча печатал бы «Sync deferred
// (not-authenticated)» на каждом цикле, а пользователь не знал, что
// изменения остались на устройстве. Один слушатель на каркас - баннер виден
// на любой вкладке и не дублируется.

/// Транспорт без аккаунта при живом соединении: запись не подтверждается.
class _NoAccountRemoteStorage extends RemoteStorage {
  bool blocked = true;

  @override
  bool isConnected = true;

  @override
  Future<int> saveItems(
    Map<String, dynamic> items, {
    Map<String, Map<String, Set<String>>> deletions = const {},
  }) async {
    if (blocked) throw const RemoteStorageUnavailable('not-authenticated');
    return items.length;
  }
}

/// Транспорт с картой raw-документов: маркер schema/version читает
/// репозиторий (замок схемы, шаг 10).
class _SchemaStorage extends RemoteStorage {
  final Map<String, dynamic> doc = {};

  @override
  Future<Map<String, dynamic>?> readRaw(String path) async => doc[path];

  @override
  Future<bool> saveRaw(
    String path,
    Map<String, dynamic> json, {
    bool merge = false,
  }) async {
    doc[path] = merge ? {...(doc[path] ?? const {}), ...json} : json;
    return true;
  }

  @override
  Future<int> saveItems(
    Map<String, dynamic> items, {
    Map<String, Map<String, Set<String>>> deletions = const {},
  }) async {
    return items.length;
  }
}

const _title = 'Изменения не синхронизируются';
const _dismiss = 'Скрыть';

/// Репозиторий с вошедшим пользователем и транспортом без аккаунта.
Repository _repository(_NoAccountRemoteStorage remote) {
  final repo = Repository(
    localStorage: MemoryLocalStorage()..seed([User(id: 'me', name: 'me')]),
    remoteStorages: {'rs': remote},
  )..myId = 'me';
  repo.knownRemoteStorages.clear();
  return repo;
}

Future<void> _pumpHome(WidgetTester tester, Repository repo) async {
  await tester.pumpWidget(
    MaterialApp(
      locale: const Locale('ru'),
      localizationsDelegates: AppLocalizations.localizationsDelegates,
      supportedLocales: AppLocalizations.supportedLocales,
      // Баннер слушает каркас: страница дома внутри - временное содержимое
      // «Сводки» (PR1), без собственного слушателя.
      home: AppShell(repository: repo, child: HomePage(repo)),
    ),
  );
  await tester.pumpAndSettle();
}

/// Правка сохранена локально, цикл синхронизации выполнен.
Future<void> _editAndSync(Repository repo) async {
  await repo.saveModel(User(id: 'me', name: 'me'), null, false);
  await repo.runSyncForTest();
}

void main() {
  testWidgets('a blocked sync shows a banner until the next confirmed cycle',
      (tester) async {
    final remote = _NoAccountRemoteStorage();
    final repo = _repository(remote);
    await _pumpHome(tester, repo);
    // Серый UUID убран с главного экрана (D6): якорь — шапка «Сводки».
    expect(find.byKey(HomePage.headerKey), findsOneWidget);
    expect(find.byType(MaterialBanner), findsNothing);

    // Правка сохранена локально (local-first), транспорт её не подтвердил.
    await _editAndSync(repo);
    await tester.pumpAndSettle();
    expect(find.text(_title), findsOneWidget);
    expect(find.textContaining('не удалось войти в удалённое хранилище'), findsOneWidget);
    expect(repo.outgoingChanges, hasLength(1));

    // Повторные отложенные циклы не дублируют баннер.
    await _editAndSync(repo);
    await tester.pumpAndSettle();
    expect(find.text(_title), findsOneWidget);

    // Закрытие действует до следующей блокировки: пока циклы откладываются
    // с тем же кодом, баннер не возвращается.
    await tester.tap(find.text(_dismiss));
    await tester.pumpAndSettle();
    expect(find.byType(MaterialBanner), findsNothing);
    await _editAndSync(repo);
    await tester.pumpAndSettle();
    expect(find.byType(MaterialBanner), findsNothing);

    // Аккаунт появился: цикл подтверждён сервером, очередь уехала.
    remote.blocked = false;
    await repo.runSyncForTest();
    expect(repo.outgoingChanges, isEmpty);

    // Следующая блокировка показывает баннер снова.
    remote.blocked = true;
    await _editAndSync(repo);
    await tester.pumpAndSettle();
    expect(find.text(_title), findsOneWidget);

    // Открытый баннер уходит сам, когда блокировка снята.
    remote.blocked = false;
    await repo.runSyncForTest();
    await tester.pumpAndSettle();
    expect(find.byType(MaterialBanner), findsNothing);
    expect(tester.takeException(), isNull);
  });

  testWidgets('no banner while the transport is offline', (tester) async {
    // Транспорт без проверки соединения отвечает not-authenticated и офлайн:
    // правки уедут сами при возврате сети, предупреждать не о чем.
    final remote = _NoAccountRemoteStorage()..isConnected = false;
    final repo = _repository(remote);
    await _pumpHome(tester, repo);

    await _editAndSync(repo);
    await tester.pumpAndSettle();

    expect(find.byType(MaterialBanner), findsNothing);
    expect(repo.outgoingChanges, hasLength(1));
  });

  testWidgets('schema-too-new shows its own banner until the marker is compatible',
      (tester) async {
    // Замок схемы (шаг 10): маркер новее сборки - хранилище на паузе,
    // свой текст баннера (обновить приложение).
    final remote = _SchemaStorage()
      ..doc[kSchemaMarkerPath] = {'version': kStorageProtocolVersion + 1};
    final repo = Repository(
      localStorage: MemoryLocalStorage()..seed([User(id: 'me', name: 'me')]),
      remoteStorages: {'rs': remote},
    )..myId = 'me';
    repo.knownRemoteStorages.clear();
    await _pumpHome(tester, repo);
    expect(find.byType(MaterialBanner), findsNothing);

    await _editAndSync(repo);
    await tester.pumpAndSettle();
    expect(find.text(_title), findsOneWidget);
    expect(find.textContaining('обновлено новой версией'), findsOneWidget);
    expect(repo.syncBlockedCode, kSyncBlockedSchemaTooNew);
    expect(repo.outgoingChanges, hasLength(1));

    // Закрытие действует до следующей блокировки.
    await tester.tap(find.text(_dismiss));
    await tester.pumpAndSettle();
    expect(find.byType(MaterialBanner), findsNothing);

    // Маркер вернулся вниз: правки уезжают, баннер уходит сам.
    remote.doc[kSchemaMarkerPath] = {'version': kStorageProtocolVersion};
    repo.wakeRemoteStorages();
    await repo.runSyncForTest();
    await tester.pumpAndSettle();
    expect(find.byType(MaterialBanner), findsNothing);
    expect(repo.outgoingChanges, isEmpty);
    expect(tester.takeException(), isNull);
  });

  testWidgets('a page stack over the shell shows a single banner',
      (tester) async {
    // Один слушатель на каркас: сколько бы страниц ни было смонтировано,
    // баннер один (раньше страницы дома держали общий слушатель).
    final remote = _NoAccountRemoteStorage();
    final repo = _repository(remote);
    final navigatorKey = GlobalKey<NavigatorState>();
    await tester.pumpWidget(
      MaterialApp(
        navigatorKey: navigatorKey,
        locale: const Locale('ru'),
        localizationsDelegates: AppLocalizations.localizationsDelegates,
        supportedLocales: AppLocalizations.supportedLocales,
        home: AppShell(repository: repo, child: HomePage(repo)),
      ),
    );
    await tester.pumpAndSettle();
    unawaited(
      navigatorKey.currentState!.push<void>(
        MaterialPageRoute<void>(builder: (_) => HomePage(repo)),
      ),
    );
    await tester.pumpAndSettle();
    expect(find.byType(HomePage, skipOffstage: false), findsNWidgets(2));

    await _editAndSync(repo);
    await tester.pumpAndSettle();
    expect(find.text(_title), findsOneWidget);

    // Одного закрытия хватает: второй баннер не выстроился в очередь.
    await tester.tap(find.text(_dismiss));
    await tester.pumpAndSettle();
    expect(find.byType(MaterialBanner), findsNothing);
    expect(tester.takeException(), isNull);
  });
}
