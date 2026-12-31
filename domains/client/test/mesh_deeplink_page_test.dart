// Диплинк /meshPair (шаг 51 PR 4): страница mesh получает payload оффера
// из ссылки (kinnee://meshPair?d=<payload>) и заполняет поле ручного ввода.
// Подключения по диплинку нет: сопряжение подтверждается на втором
// устройстве, решение за пользователем (D6).
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:kinnee/repository/mesh/mesh.dart';
import 'package:kinnee/repository/repository.dart';
import 'package:kinnee/ui/keys.dart';
import 'package:kinnee/ui/l10n/app_localizations.dart';
import 'package:kinnee/ui/pages/mesh_page.dart';

import 'fake_local_storage.dart';

/// FakeLocalStorage с persist-ом настроек пользователя (базовый класс их
/// не хранит): без этого тумблер не «прилипает» и mesh не стартует.
class _SettingsFakeStorage extends FakeLocalStorage {
  final userSettings = <String, Map<String, dynamic>>{};

  @override
  Map<String, dynamic>? getUserSettings(String userId) => userSettings[userId];

  @override
  Future<void> setUserSettings(String userId, Map<String, dynamic> settings) async {
    userSettings[userId] = settings;
  }
}

void main() {
  testWidgets('диплинк /meshPair?d=<payload> заполняет поле ручного ввода',
      (tester) async {
    tester.view.physicalSize = const Size(800, 1400);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.reset);
    tester.platformDispatcher.textScaleFactorTestValue = 0.75;
    addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);
    tester.platformDispatcher.localesTestValue = const [Locale('ru')];
    addTearDown(tester.platformDispatcher.clearLocalesTestValue);

    final storage = _SettingsFakeStorage();
    final user = User(id: 'f0a1b2c3-user-uuid-0002', name: 'Маша');
    storage.storedModels[user.id] = user;
    final mesh = MeshStorage(
      link: MemoryMeshNetwork().bind('a'),
      keyStore: MemoryMeshKeyStore(),
      peerStore: MemoryMeshPeerStore(),
    );
    final repo = Repository(localStorage: storage, mesh: mesh);
    repo.knownRemoteStorages.clear();
    repo.myId = user.id;
    await repo.setMeshEnabled(true);
    await tester.runAsync(() async {
      final deadline = DateTime.now().add(const Duration(seconds: 5));
      while (!mesh.isStarted) {
        if (DateTime.now().isAfter(deadline)) break;
        await Future<void>.delayed(const Duration(milliseconds: 10));
      }
    });
    expect(mesh.isStarted, isTrue, reason: 'предусловие: mesh включён');

    await tester.pumpWidget(MaterialApp(
      locale: const Locale('ru'),
      localizationsDelegates: AppLocalizations.localizationsDelegates,
      supportedLocales: AppLocalizations.supportedLocales,
      home: MeshPage(repo, d: '{"type":"meshPair","userId":"x"}'),
    ));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 100));

    expect(tester.takeException(), isNull);
    final field = tester.widget<TextField>(
      find.byKey(UiKeys.meshPayloadField),
    );
    expect(field.controller!.text, '{"type":"meshPair","userId":"x"}',
        reason: 'payload из диплинка - в поле ручного ввода');
    // Подключение НЕ запускается само: пользователь жмёт «Подключить».
    expect(find.byKey(UiKeys.meshConnectButton), findsOneWidget);

    // Teardown: периодические таймеры маяка не переживают дерево.
    await tester.runAsync(() async {
      await repo.mesh?.dispose();
    });
  });
}
