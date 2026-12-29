// Widget-тесты страницы «Обмен по локальной сети» (шаг 51, PR 3): тумблер
// с персистентностью и стартом сессии, health маяка, список сопряжённых
// устройств с отзывом, ручной ввод payload с ошибкой разбора.
//
// Кириллические подписи: ширина 800 + textScale 0.75, локаль ru (грабли
// AGENTS «Widget-тесты с кириллическими подписями»/«локаль раннера»).
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:kinnee/repository/mesh/mesh.dart';
import 'package:kinnee/repository/repository.dart';
import 'package:kinnee/ui/keys.dart';
import 'package:kinnee/ui/l10n/app_localizations.dart';
import 'package:kinnee/ui/pages/mesh_page.dart';
import 'package:kinnee/ui/theme/app_theme.dart';

import 'fake_local_storage.dart';

/// FakeLocalStorage с per-user настройками: тумблер mesh персистится
/// по-настоящему (applyMeshSettings читает getUserSettings).
class _SettingsFakeStorage extends FakeLocalStorage {
  final userSettings = <String, Map<String, dynamic>>{};
  @override
  Map<String, dynamic>? getUserSettings(String userId) => userSettings[userId];

  @override
  Future<void> setUserSettings(String userId, Map<String, dynamic> settings) async {
    userSettings[userId] = settings;
  }
}

class _PageFixture {
  final net = MemoryMeshNetwork();
  late final MeshStorage mesh;
  late final _SettingsFakeStorage storage;
  late final Repository repo;

  _PageFixture() {
    mesh = MeshStorage(
      link: net.bind('p'),
      keyStore: MemoryMeshKeyStore(),
      peerStore: MemoryMeshPeerStore(),
    );
    storage = _SettingsFakeStorage();
    repo = Repository(localStorage: storage, mesh: mesh);
    repo.knownRemoteStorages.clear();
    final user = User(id: 'u1', name: 'Маша');
    storage.storedModels['u1'] = user;
    repo.myId = 'u1';
  }

  /// Пир с закреплёнными ключами - для списка сопряжённых устройств.
  Future<MeshPeerRecord> seedPeer(String name) async {
    final identity = await MeshIdentity.generate();
    final keys = await identity.publicKey;
    final record = MeshPeerRecord(keys: keys, userId: 'u1', name: name);
    // start() читает пиры из стора - сеем до включения настройки.
    await mesh.peerStore.savePeers('u1', [record]);
    return record;
  }

  Future<void> dispose() async {
    await mesh.dispose();
  }
}

Future<void> _pumpMeshPage(WidgetTester tester, Repository repo) async {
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
    home: MeshPage(repo),
  ));
  await tester.pump();
}

void main() {
  testWidgets('тумблер включён - секции mesh появляются, сессия стартует',
      (tester) async {
    final f = _PageFixture();
    addTearDown(f.dispose);
    await _pumpMeshPage(tester, f.repo);

    // По умолчанию выключен: секций сопряжения нет.
    expect(find.byKey(UiKeys.meshEnabledSwitch), findsOneWidget);
    expect(find.byKey(UiKeys.meshShowQrButton), findsNothing);

    await tester.tap(find.byKey(UiKeys.meshEnabledSwitch));
    await tester.pumpAndSettle();

    // Сессия стартовала, страницы секций появились.
    expect(f.mesh.isStarted, isTrue);
    expect(find.byKey(UiKeys.meshShowQrButton), findsOneWidget);
    expect(find.byKey(UiKeys.meshScanQrButton), findsOneWidget);
    expect(find.byKey(UiKeys.meshPayloadField), findsOneWidget);
    // Настройка персистится.
    expect(f.storage.userSettings['u1']?['mesh']?['enabled'], isTrue);
  });

  testWidgets('сопряжённые устройства: пир в списке, «Забыть» убирает',
      (tester) async {
    final f = _PageFixture();
    addTearDown(f.dispose);
    final peer = await f.seedPeer('Планшет Оли');
    await f.repo.setMeshEnabled(true);
    await _pumpMeshPage(tester, f.repo);
    await tester.pumpAndSettle();

    final rowFinder = find.byKey(UiKeys.meshPeerRow(peer.keys.deviceId));
    expect(rowFinder, findsOneWidget);
    expect(find.text('Планшет Оли'), findsOneWidget);

    // Отзыв: «Забыть» -> подтверждение -> пир исчезает.
    await tester.tap(find.byKey(UiKeys.meshUnpairButton(peer.keys.deviceId)));
    await tester.pumpAndSettle();
    await tester.tap(find.widgetWithText(TextButton, 'Забыть').last);
    await tester.pumpAndSettle();

    expect(find.byKey(UiKeys.meshPeerRow(peer.keys.deviceId)), findsNothing);
    expect(f.mesh.peersSnapshot, isEmpty);
  });

  testWidgets('невалидный payload - ошибка сопряжения без сессии',
      (tester) async {
    final f = _PageFixture();
    addTearDown(f.dispose);
    await f.repo.setMeshEnabled(true);
    await _pumpMeshPage(tester, f.repo);
    await tester.pumpAndSettle();

    await tester.enterText(find.byKey(UiKeys.meshPayloadField), 'мусор');
    await tester.tap(find.byKey(UiKeys.meshConnectButton));
    await tester.pumpAndSettle();

    expect(find.text('Сопряжение не удалось'), findsOneWidget);
    // Сопряжений нет.
    expect(f.mesh.peersSnapshot, isEmpty);
  });
}
