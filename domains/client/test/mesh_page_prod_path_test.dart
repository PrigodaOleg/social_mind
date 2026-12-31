// Воспроизведение бага устройства (серый экран mesh-страницы): прод-путь
// БЕЗ инжекции mesh (mesh == null, реальный репозиторий) в каркасе как в
// app.dart (builder с SyncActivityIndicator/MeshPairingListener), оба
// состояния тумблера.
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:kinnee/repository/repository.dart';
import 'package:kinnee/ui/keys.dart';
import 'package:kinnee/ui/l10n/app_localizations.dart';
import 'package:kinnee/ui/pages/mesh_page.dart';
import 'package:kinnee/ui/widgets/mesh_pairing_listener.dart';
import 'package:kinnee/ui/theme/app_theme.dart';

import 'fake_local_storage.dart';

/// FakeLocalStorage с РЕАЛИСТИЧНОЙ картой настроек (как у пользователя на
/// устройстве после логина: remote_storages и пр.), mesh-ключа нет.
class _RealSettingsFakeStorage extends FakeLocalStorage {
  final userSettings = <String, Map<String, dynamic>>{};

  @override
  Map<String, dynamic>? getUserSettings(String userId) => userSettings[userId];

  @override
  Future<void> setUserSettings(String userId, Map<String, dynamic> settings) async {
    userSettings[userId] = settings;
  }
}

Repository _repo(_RealSettingsFakeStorage storage) {
  final user = User(id: 'f0a1b2c3-user-uuid-0001', name: 'Маша');
  user.settings['remote_storages'] = <String, dynamic>{
    'FirebaseRealtimeDatabase': <String, dynamic>{'instance': 'closers-cd24f'},
  };
  storage.storedModels[user.id] = user;
  storage.userSettings[user.id] = Map<String, dynamic>.from(user.settings);
  final repo = Repository(localStorage: storage);
  repo.knownRemoteStorages.clear();
  repo.myId = user.id;
  return repo;
}

Future<void> _pumpLikeApp(WidgetTester tester, Repository repo) async {
  tester.view.physicalSize = const Size(800, 1400);
  tester.view.devicePixelRatio = 1.0;
  addTearDown(tester.view.reset);
  tester.platformDispatcher.textScaleFactorTestValue = 0.75;
  addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);
  tester.platformDispatcher.localesTestValue = const [Locale('ru')];
  addTearDown(tester.platformDispatcher.clearLocalesTestValue);
  await tester.pumpWidget(MaterialApp(
    theme: AppTheme.light(),
    locale: const Locale('ru'),
    localizationsDelegates: AppLocalizations.localizationsDelegates,
    supportedLocales: AppLocalizations.supportedLocales,
    // Как в app.dart: builder с индикатором синка и слушателем сопряжений.
    builder: (context, child) => Stack(
      children: [
        child ?? const SizedBox.shrink(),
        MeshPairingListener(repository: repo),
      ],
    ),
    home: MeshPage(repo),
  ));
  await tester.pump();
  await tester.pump(const Duration(milliseconds: 100));
}

void main() {
  testWidgets('прод-путь: mesh == null, тумблер выключен - страница '
      'рендерится без исключения', (tester) async {
    final storage = _RealSettingsFakeStorage();
    final repo = _repo(storage);
    await _pumpLikeApp(tester, repo);

    expect(tester.takeException(), isNull,
        reason: 'серый экран на устройстве: исключение при сборке страницы');
    expect(find.byKey(UiKeys.meshEnabledSwitch), findsOneWidget);
    expect(find.byKey(UiKeys.meshShowQrButton), findsNothing,
        reason: 'секции сопряжения при выключенном mesh нет');
  });

  testWidgets('прод-путь: тумблер включают на странице без mesh-инстанса - '
      'сборка не падает', (tester) async {
    final storage = _RealSettingsFakeStorage();
    final repo = _repo(storage);
    await _pumpLikeApp(tester, repo);

    await tester.tap(find.byKey(UiKeys.meshEnabledSwitch));
    await tester.pump(const Duration(milliseconds: 300));

    // Прод создаёт дефолтный инстанс (LAN+маяк) и стартует его; в тестовой
    // среде I/O может быть недоступен - сборка страницы обязана пережить
    // оба исхода (секции есть, если mesh != null, или тумблер остался).
    expect(tester.takeException(), isNull);
    final sections = find.byKey(UiKeys.meshShowQrButton);
    if (sections.evaluate().isNotEmpty) {
      expect(sections, findsOneWidget);
    }
    expect(find.byKey(UiKeys.meshEnabledSwitch), findsOneWidget);

    // Teardown: останавливаем mesh - периодические таймеры маяка и меток
    // не должны переживать дерево (инвариант flutter_test). stop() ждёт
    // РЕАЛЬНОГО закрытия UDP/TCP-сокетов - в fake-async зоне они не
    // наступают (Future.delayed там висит, реальный I/O не доставляется):
    // эскейп в реальный event loop через runAsync.
    await tester.runAsync(() async {
      repo.myId = null;
      final deadline = DateTime.now().add(const Duration(seconds: 5));
      while (repo.mesh?.isStarted ?? false) {
        if (DateTime.now().isAfter(deadline)) break;
        await Future<void>.delayed(const Duration(milliseconds: 20));
      }
    });
    await tester.pump(const Duration(milliseconds: 50));
    expect(repo.mesh?.isStarted ?? false, isFalse,
        reason: 'mesh не остановился на выходе из сессии');
  });
}
