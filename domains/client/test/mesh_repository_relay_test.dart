// Интеграция mesh с репозиторием (шаг 51, PR 3): два Repository на
// memory-линке, у A - фейковое облако, B - устройство без интернета.
//
// Релея (D4): A подтверждает запись облаком -> объявляет головы -> B читает
// хвост и модели ИЗ A -> данные появляются у B без сети.
// Пересылка (D4): офлайн-правка B уходит пиру напрямую -> A принимает
// (состояние равно базе) -> облако A подтверждает.
// Приём пакета безопасными правилами v1: повтор/эхо отсекаются, расхождение
// с базой - отказ (правка доедет облаком от автора).
import 'package:flutter_test/flutter_test.dart';
import 'package:kinnee/repository/mesh/mesh.dart';
import 'package:kinnee/repository/repository.dart';
import 'package:kinnee/remote_storage/remote_storage.dart';

import 'testing/memory_local_storage.dart';

const _cfg = MeshStorageConfig(
  pushTimeout: Duration(seconds: 5),
  handshakeTimeout: Duration(seconds: 3),
  connectTimeout: Duration(seconds: 3),
  pairingApprovalTimeout: Duration(seconds: 5),
);

/// Фейковый облако-транспорт: сохраняет всё, что ему отдали (подтверждение
/// записи сервером), и отвечает на чтения.
class _FakeCloud extends RemoteStorage {
  final lastModels = <String, Model>{};
  final lastRegistries = <String, Registry>{};

  @override
  Future<int> saveItems(
    Map<String, dynamic> items, {
    Map<String, Map<String, Set<String>>> deletions = const {},
  }) async {
    for (final item in items.values) {
      if (item is Registry) {
        lastRegistries[item.id!] = item.copyWith();
      } else if (item is Model) {
        lastModels[item.id] = item;
      }
    }
    return items.length;
  }
}

class _SettingsMemoryStorage extends MemoryLocalStorage {
  final userSettings = <String, Map<String, dynamic>>{};

  @override
  Map<String, dynamic>? getUserSettings(String userId) => userSettings[userId];

  @override
  Future<void> setUserSettings(String userId, Map<String, dynamic> settings) async {
    userSettings[userId] = settings;
  }
}

class _RelayFixture {
  final net = MemoryMeshNetwork();
  final cloud = _FakeCloud();
  late final _SettingsMemoryStorage storageA;
  late final _SettingsMemoryStorage storageB;
  late final Repository repoA;
  late final Repository repoB;

  _RelayFixture() {
    final meshA = MeshStorage(
      link: net.bind('a'),
      config: _cfg,
      keyStore: MemoryMeshKeyStore(),
      peerStore: MemoryMeshPeerStore(),
    );
    final meshB = MeshStorage(
      link: net.bind('b'),
      config: _cfg,
      keyStore: MemoryMeshKeyStore(),
      peerStore: MemoryMeshPeerStore(),
    );
    storageA = _SettingsMemoryStorage();
    storageB = _SettingsMemoryStorage();
    // A - устройство с облаком, B - без интернета (нет remoteStorages).
    repoA = Repository(
      localStorage: storageA,
      remoteStorages: {'rs': cloud},
      mesh: meshA,
    );
    repoB = Repository(localStorage: storageB, mesh: meshB);
    repoA.knownRemoteStorages.clear();
    repoB.knownRemoteStorages.clear();
    final meA = User(id: 'u1', name: 'Маша');
    final meB = User(id: 'u1', name: 'Маша');
    storageA.modelsMap['u1'] = meA;
    storageB.modelsMap['u1'] = meB;
    repoA.myId = 'u1';
    repoB.myId = 'u1';
  }

  Future<void> pair() async {
    await repoA.setMeshEnabled(true);
    await repoB.setMeshEnabled(true);
    await _waitStarted(repoA.mesh!);
    await _waitStarted(repoB.mesh!);
    final offer = await repoA.mesh!.beginPairing(addressHost: 'a');
    final requestFuture = repoA.mesh!.pairingRequests.first;
    final confirmFuture = repoB.mesh!.confirmPairing(offer);
    final request = await requestFuture.timeout(const Duration(seconds: 5));
    await repoA.mesh!.approvePairing(request.device.deviceId);
    await confirmFuture.timeout(const Duration(seconds: 5));
    await _waitReady(repoA.mesh!);
    await _waitReady(repoB.mesh!);
  }

  Future<void> dispose() async {
    await repoA.mesh?.dispose();
    await repoB.mesh?.dispose();
  }
}

Future<void> _waitStarted(MeshStorage mesh) async {
  final deadline = DateTime.now().add(const Duration(seconds: 5));
  while (!mesh.isStarted) {
    if (DateTime.now().isAfter(deadline)) fail('mesh did not start');
    await Future<void>.delayed(const Duration(milliseconds: 10));
  }
}

Future<void> _waitReady(MeshStorage mesh) async {
  final deadline = DateTime.now().add(const Duration(seconds: 5));
  while (!mesh.hasReadyPeer) {
    if (DateTime.now().isAfter(deadline)) fail('peer did not become ready');
    await Future<void>.delayed(const Duration(milliseconds: 10));
  }
}

/// Ждёт [condition] до дедлайна (входящий конвейер асинхронный).
Future<void> _waitUntil(String reason, bool Function() condition) async {
  final deadline = DateTime.now().add(const Duration(seconds: 5));
  while (!condition()) {
    if (DateTime.now().isAfter(deadline)) fail(reason);
    await Future<void>.delayed(const Duration(milliseconds: 10));
  }
}

void main() {
  test('релея: подтверждённое облаком доезжает до пира без интернета',
      () async {
    final f = _RelayFixture();
    try {
      await f.pair();

      // A создаёт домен и подтверждает облаком.
      final meA = f.storageA.modelsMap['u1'] as User;
      final domain = Domain(
        id: 'dom',
        title: 'Семья',
        originatorId: 'u1',
        participantsIds: const ['u1'],
      );
      domain.link(from: meA);
      meA.link(to: domain);
      await f.repoA.saveModels([meA, domain], null, false);
      await f.repoA.runSyncForTest();
      expect(f.cloud.lastModels['dom'], isNotNull,
          reason: 'предусловие: облако подтвердило запись A');

      // Релея: B (без сети) получает хвост и модели из A по mesh.
      await _waitUntil(
        'B did not receive the domain over mesh',
        () => f.storageB.getItem(id: 'dom') is Domain,
      );
      final received = f.storageB.getItem(id: 'dom') as Domain;
      expect(received.title, 'Семья');
      // Строки реестра тоже приняты: голова B продолжает цепочку A.
      await _waitUntil(
        'B did not receive the registry rows',
        () => f.storageB.registriesMap.values
            .any((r) => r.parentId == 'u1'),
      );
      expect(f.storageB.registriesMap.values.where((r) => r.parentId == 'u1'),
          isNotEmpty);
    } finally {
      await f.dispose();
    }
  });

  test('пересылка: офлайн-правка B уходит пиру и подтверждается облаком A',
      () async {
    final f = _RelayFixture();
    try {
      await f.pair();

      // A создаёт домен и подтверждает облаком.
      final meA = f.storageA.modelsMap['u1'] as User;
      final domain = Domain(
        id: 'dom',
        title: 'Семья',
        originatorId: 'u1',
        participantsIds: const ['u1'],
      );
      domain.link(from: meA);
      meA.link(to: domain);
      await f.repoA.saveModels([meA, domain], null, false);
      await f.repoA.runSyncForTest();

      // B получает домен по релею (оба состояния теперь равны).
      await _waitUntil(
        'B did not receive the domain over mesh',
        () => f.storageB.getItem(id: 'dom') is Domain,
      );

      // B правит домен офлайн: очередь B не уходит в облако (его нет) -
      // правка уходит пиру напрямую.
      final localB = f.storageB.getItem(id: 'dom') as Domain;
      final renamed = localB.copyWith(title: 'Родня');
      await f.repoB.saveModel(renamed, null, false);
      await f.repoB.runSyncForTest();

      // A принимает пакет пересылки (состояние равно базе) и ставит в свою
      // очередь; облако подтверждает.
      await _waitUntil(
        'A did not accept the forwarded edit',
        () =>
            (f.storageA.getItem(id: 'dom') as Domain?)?.title == 'Родня',
      );
      expect(
        f.repoB.outgoingChanges.whereType<Domain>().any((d) => d.id == 'dom'),
        isTrue,
        reason: 'mesh не подтверждает: очередь B держит правку до облака (D4)',
      );
      await f.repoA.runSyncForTest();
      expect((f.cloud.lastModels['dom'] as Domain?)?.title, 'Родня',
          reason: 'облако подтверждает пересланную правку');
    } finally {
      await f.dispose();
    }
  });

  test('приём пакета: повтор и эхо отсекаются, очередь не дублируется',
      () async {
    final f = _RelayFixture();
    try {
      await f.pair();

      final meA = f.storageA.modelsMap['u1'] as User;
      final domain = Domain(
        id: 'dom',
        title: 'Семья',
        originatorId: 'u1',
        participantsIds: const ['u1'],
      );
      domain.link(from: meA);
      meA.link(to: domain);
      await f.repoA.saveModels([meA, domain], null, false);
      await f.repoA.runSyncForTest();
      await _waitUntil(
        'B did not receive the domain over mesh',
        () => f.storageB.getItem(id: 'dom') is Domain,
      );

      // B отправляет пакет с СОСТОЯНИЕМ, равным локальному у A (эхо):
      // пакет применяется без постановки в очередь.
      final localB = f.storageB.getItem(id: 'dom') as Domain;
      final beforeQueues =
          f.repoA.outgoingChanges.whereType<Domain>().length;
      final meshB = f.repoB.mesh!;
      await meshB.push(MeshPackageFrame(
        deviceId: meshB.ownDeviceId ?? 'b',
        seq: 1,
        ref: 'echo-1',
        edits: [
          {'model': localB.toJson()},
        ],
        deletes: const [],
      ));
      expect(
        f.repoA.outgoingChanges.whereType<Domain>().length,
        beforeQueues,
        reason: 'эхо не ставится в очередь',
      );

      // Повтор того же пакета (тот же ref) - дедуп по ref (2.5).
      await meshB.push(MeshPackageFrame(
        deviceId: meshB.ownDeviceId ?? 'b',
        seq: 1,
        ref: 'echo-1',
        edits: [
          {'model': localB.toJson()},
        ],
        deletes: const [],
      ));
      expect(
        f.repoA.outgoingChanges.whereType<Domain>().length,
        beforeQueues,
      );
    } finally {
      await f.dispose();
    }
  });

  test('приём пакета: расхождение с базой - отказ, очередь A не тронута',
      () async {
    final f = _RelayFixture();
    try {
      await f.pair();

      final meA = f.storageA.modelsMap['u1'] as User;
      final domain = Domain(
        id: 'dom',
        title: 'Семья',
        originatorId: 'u1',
        participantsIds: const ['u1'],
      );
      domain.link(from: meA);
      meA.link(to: domain);
      await f.repoA.saveModels([meA, domain], null, false);
      await f.repoA.runSyncForTest();
      await _waitUntil(
        'B did not receive the domain over mesh',
        () => f.storageB.getItem(id: 'dom') is Domain,
      );

      // A сам правит домен (локальная правка в очереди): пакет B с базой,
      // равной уже УСТАРЕВШЕМУ состоянию A, не применяется (правило 3).
      final localA = f.storageA.getItem(id: 'dom') as Domain;
      await f.repoA.saveModel(localA.copyWith(title: 'А-правка'), null, false);

      final localB = f.storageB.getItem(id: 'dom') as Domain;
      final meshB = f.repoB.mesh!;
      await expectLater(
        meshB.push(MeshPackageFrame(
          deviceId: meshB.ownDeviceId ?? 'b',
          seq: 2,
          ref: 'diverged-1',
          edits: [
            {
              'model': localB.copyWith(title: 'B-правка').toJson(),
              'base': localB.toJson(),
            },
          ],
          deletes: const [],
        )),
        throwsA(isA<MeshUnavailable>()),
        reason: 'у получателя своя правка - пакет не применяется (D3)',
      );
      expect(
        (f.storageA.getItem(id: 'dom') as Domain).title,
        'А-правка',
        reason: 'чужой пакет не перезаписал локальную правку',
      );
    } finally {
      await f.dispose();
    }
  });
}
