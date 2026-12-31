// Фильтр «пир -> кластеры» (D8, PR 4): колбэки MeshEnvelopeProvider получают
// пира, поставщик решает, какие кластеры ему разрешены. v1 - все кластеры
// СВОИМ устройствам (пиры одного userId); чужой/неизвестный пир получает
// пустой хвост и отказ пакета. Контракт расширяемый: v2 сузит набор по
// participantsIds, не меняя сигнатур.
import 'package:flutter_test/flutter_test.dart';
import 'package:kinnee/repository/mesh/mesh.dart';
import 'package:kinnee/repository/repository/mesh_sync.dart';
import 'package:kinnee/repository/repository.dart';

import 'testing/memory_local_storage.dart';

/// Фикстура: mesh с ПРЕДЗАГРУЖЕННЫМ пиром (сопряжение не проводится).
/// userId пира задаёт тестируемую ветку фильтра.
class _Fixture {
  final net = MemoryMeshNetwork();
  late final MeshStorage mesh;
  late final Repository repo;
  late final MeshSync sync;

  /// Возвращает deviceId предзагруженного пира.
  Future<String> start({required String peerUserId}) async {
    mesh = MeshStorage(
      link: net.bind('a'),
      keyStore: MemoryMeshKeyStore(),
      peerStore: MemoryMeshPeerStore(),
    );
    final storage = MemoryLocalStorage();
    repo = Repository(localStorage: storage);
    repo.knownRemoteStorages.clear();
    repo.myId = 'u1';
    sync = MeshSync(repo, mesh)..attach();

    final identity = await MeshIdentity.generate();
    final peerKeys = await identity.publicKey;
    final store = mesh.peerStore as MemoryMeshPeerStore;
    await store.savePeers('u1', [
      MeshPeerRecord(keys: peerKeys, userId: peerUserId, name: 'peer'),
    ]);
    await mesh.start('u1');
    assert(mesh.peersSnapshot.any((p) => p.deviceId == peerKeys.deviceId),
        'предусловие: пир предзагружен');
    return peerKeys.deviceId;
  }
}

void main() {
  test('свой пир (тот же userId): кластеры разрешены', () async {
    final f = _Fixture();
    try {
      final deviceId = await f.start(peerUserId: 'u1');
      expect(f.sync.clustersAllowedFor(deviceId), isTrue);
      // helloHeads тоже фильтруются по пиру (D8, отправитель); реестров
      // нет - разрешённому пиру тоже пусто, но ветка разрешения та же.
      expect(f.sync.helloHeads(deviceId: deviceId), isEmpty);
    } finally {
      await f.mesh.dispose();
    }
  });

  test('чужой пир (другой userId): кластеры не отданы, пакет отклонён',
      () async {
    final f = _Fixture();
    try {
      final deviceId = await f.start(peerUserId: 'stranger');

      expect(f.sync.clustersAllowedFor(deviceId), isFalse);
      final tail = await f.sync.serveTail(
        deviceId,
        MeshTailRequestData(registryId: 'r1', from: 0, to: 5),
      );
      expect(tail.transactions, isEmpty,
          reason: 'чужому пиру хвост не отдаётся (D8)');
      expect(await f.sync.serveModels(deviceId, ['m1']), isEmpty);
      expect(f.sync.helloHeads(deviceId: deviceId), isEmpty,
          reason: 'головы чужому пиру не объявляются');
      await expectLater(
        f.sync.receivePackage(
          deviceId,
          MeshPackageFrame(
            deviceId: deviceId,
            seq: 1,
            ref: 'x-1',
            edits: const [],
            deletes: const [],
          ),
        ),
        throwsA(isA<MeshUnavailable>()),
        reason: 'пакет чужого пира отклоняется (D8, получатель)',
      );
    } finally {
      await f.mesh.dispose();
    }
  });

  test('неизвестный пир (нет записи) - запрет по умолчанию', () async {
    final f = _Fixture();
    try {
      await f.start(peerUserId: 'u1');
      expect(f.sync.clustersAllowedFor('unknown-device'), isFalse);
      expect(f.sync.helloHeads(deviceId: 'unknown-device'), isEmpty);
    } finally {
      await f.mesh.dispose();
    }
  });
}
