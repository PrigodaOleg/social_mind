// Регрессия бага фермы 31.12.2026 (шаг 51, PR 4): MeshPairingListener в
// builder'е MaterialApp.router живёт НАД Router'ом, у его context нет
// предка-Navigator - showDialog бросал «context that does not include a
// Navigator», запрос сопряжения терялся, _dialogOpen залипал, обе стороны
// висели до 120-секундного таймаута одобрения. Диалог показывается через
// navigatorKey делегата; сбой показа не залипает в очереди.
//
// Вся mesh-инфраструктура создаётся в tester.runAsync (реальная зона):
// изоляты CPU-воркера и broadcast-контроллеры memory-линка теряют кадры
// в FakeAsync (hs1 не доезжал до ответчика - он ждал весь таймаут).
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:kinnee/repository/mesh/mesh.dart';
import 'package:kinnee/repository/repository.dart';
import 'package:kinnee/ui/keys.dart';
import 'package:kinnee/ui/l10n/app_localizations.dart';
import 'package:kinnee/ui/widgets/mesh_pairing_listener.dart';

import 'testing/memory_local_storage.dart';

class _SettingsStorage extends MemoryLocalStorage {
  final userSettings = <String, Map<String, dynamic>>{};
  final userSecrets = <String, Map<String, dynamic>>{};

  @override
  Map<String, dynamic>? getUserSettings(String userId) => userSettings[userId];

  @override
  Future<void> setUserSettings(String userId, Map<String, dynamic> s) async {
    userSettings[userId] = s;
  }

  @override
  Map<String, dynamic>? getUserSecrets(String userId) => userSecrets[userId];

  @override
  Future<void> setUserSecrets(String userId, Map<String, dynamic> s) async {
    userSecrets[userId] = s;
  }
}

/// Per-user mesh-секреты над тестовым хранилищем (как прод UserSecrets*).
class _TestSecrets implements MeshUserSecrets {
  _TestSecrets(this._s);

  final _SettingsStorage _s;

  @override
  Map<String, dynamic>? load(String userId) => _s.getUserSecrets(userId);

  @override
  Future<void> save(String userId, Map<String, dynamic> secrets) =>
      _s.setUserSecrets(userId, secrets);
}

/// Минимальный router-делегат с НАСТОЯЩИМ Navigator'ом под ключом: дерево
/// как в app.dart (слушатель в builder - НАД Navigator'ом).
class _Delegate extends RouterDelegate<Object> with ChangeNotifier {
  final key = GlobalKey<NavigatorState>();

  @override
  Widget build(BuildContext context) => Navigator(
        key: key,
        pages: const [MaterialPage(child: Scaffold(body: Text('page')))],
        onPopPage: (_, __) => true,
      );

  @override
  Future<void> setNewRoutePath(Object configuration) async {}

  @override
  Future<bool> popRoute() async => false;
}

class _Parser extends RouteInformationParser<Object> {
  @override
  Future<Object> parseRouteInformation(RouteInformation routeInformation) async =>
      Object();

  @override
  RouteInformation? restoreRouteInformation(Object configuration) => null;
}

void main() {
  testWidgets(
      'запрос сопряжения: диалог одобрения показывается через navigatorKey '
      'делегата, approve завершает сопряжение, очередь не залипает',
      (tester) async {
    late MeshStorage meshApp;
    late MeshStorage meshOther;
    late Repository repo;

    await tester.runAsync(() async {
      final net = MemoryMeshNetwork();
      final storage = _SettingsStorage();
      meshApp = MeshStorage(
        link: net.bind('a'),
        keyStore: UserSecretsMeshKeyStore(_TestSecrets(storage)),
        peerStore: UserSecretsMeshPeerStore(_TestSecrets(storage)),
        // Короткий таймаут одобрения: незакрытый запрос не должен
        // держать тест (регрессия ловится наличием диалога, не таймаутом).
        config: const MeshStorageConfig(
            pairingApprovalTimeout: Duration(seconds: 3)),
      );
      meshOther = MeshStorage(
        link: net.bind('b'),
        keyStore: MemoryMeshKeyStore(),
        peerStore: MemoryMeshPeerStore(),
      );
      repo = Repository(localStorage: storage, mesh: meshApp);
      repo.knownRemoteStorages.clear();
      storage.modelsMap['u1'] = User(id: 'u1', name: 'Маша');
      repo.myId = 'u1';
      await meshOther.start('u1');
      // applyMeshSettings -> _forwardPairingRequests: запрос дойдёт до слушателя.
      await repo.setMeshEnabled(true);
    });

    final delegate = _Delegate();
    await tester.pumpWidget(MaterialApp.router(
      localizationsDelegates: AppLocalizations.localizationsDelegates,
      supportedLocales: AppLocalizations.supportedLocales,
      // Ровно как в app.dart: слушатель НАД Navigator'ом.
      builder: (context, child) => Stack(children: [
        child ?? const SizedBox.shrink(),
        MeshPairingListener(
          repository: repo,
          navigatorKey: delegate.key,
        ),
      ]),
      routerDelegate: delegate,
      routeInformationParser: _Parser(),
    ));
    await tester.pump();

    Future<MeshPeerInfo>? confirm1;
    await tester.runAsync(() async {
      final offer = await meshApp.beginPairing(addressHost: 'a');
      confirm1 = meshOther.confirmPairing(offer);
      // pairRequest доезжает и попадает в слушателя.
      await Future<void>.delayed(const Duration(milliseconds: 1500));
    });
    // Доставка запроса подписчику (подписка в FakeAsync) + построение диалога.
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 500));

    // Баг фермы: здесь было исключение showDialog и кнопки не было.
    expect(tester.takeException(), isNull);
    expect(find.byKey(UiKeys.meshApprovePairingButton), findsOneWidget,
        reason: 'диалог одобрения обязан появиться над Navigator'
            ' (navigatorKey делегата)');

    await tester.tap(find.byKey(UiKeys.meshApprovePairingButton));
    await tester.pump();
    MeshPeerInfo? peer1;
    await tester.runAsync(() async {
      peer1 = await confirm1!.timeout(const Duration(seconds: 10));
      await Future<void>.delayed(const Duration(milliseconds: 200));
    });
    expect(peer1, isNotNull);
    expect(peer1!.userId, 'u1');
    await tester.pump(const Duration(milliseconds: 300));
    expect(find.byKey(UiKeys.meshApprovePairingButton), findsNothing);

    // Попытка 2: очередь не залипла (баг: _dialogOpen оставался true после
    // исключения - следующие запросы молча копились). «Забыть» с обеих
    // сторон и новый запрос -> диалог снова.
    await tester.runAsync(() async {
      await meshApp.unpair(meshOther.ownDeviceId!);
      await meshOther.unpair(meshApp.ownDeviceId!);
      await Future<void>.delayed(const Duration(milliseconds: 200));
    });
    Future<MeshPeerInfo>? confirm2;
    await tester.runAsync(() async {
      final offer2 = await meshApp.beginPairing(addressHost: 'a');
      confirm2 = meshOther.confirmPairing(offer2);
      await Future<void>.delayed(const Duration(milliseconds: 1500));
    });
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 500));
    expect(find.byKey(UiKeys.meshApprovePairingButton), findsOneWidget,
        reason: 'флаг диалога не залип после первого запроса');

    await tester.tap(find.byKey(UiKeys.meshRejectPairingButton));
    await tester.pump();
    Object? confirm2Error;
    await tester.runAsync(() async {
      try {
        await confirm2!.timeout(const Duration(seconds: 10));
      } on Object catch (e) {
        confirm2Error = e;
      }
      await Future<void>.delayed(const Duration(milliseconds: 300));
    });
    expect(confirm2Error, isA<MeshUnavailable>(),
        reason: 'отказ в диалоге доходит пиру как rejected');
    expect(tester.takeException(), isNull);

    // Teardown: периодические таймеры маяка/сессий не переживают дерево.
    await tester.runAsync(() async {
      await repo.mesh?.dispose();
      await meshOther.dispose();
    });
  }, timeout: const Timeout(Duration(seconds: 60)));
}
