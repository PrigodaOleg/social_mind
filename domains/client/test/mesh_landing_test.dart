// Посадка MeshStorage в Repository (шаг 51, PR 3) — D10: жизненный цикл
// привязан к пользователю. Выключенный mesh (по умолчанию) - полный no-op:
// ни линка, ни маяка, ни потоков; включение настройки стартует сессию,
// выход останавливает, повторный вход запускает снова.
import 'package:flutter_test/flutter_test.dart';
import 'package:kinnee/repository/mesh/mesh.dart';
import 'package:kinnee/repository/repository.dart';

import 'testing/memory_local_storage.dart';

/// MemoryLocalStorage с per-user настройками (тумблер mesh персистится
/// по-настоящему: applyMeshSettings читает getUserSettings).
class _SettingsMemoryStorage extends MemoryLocalStorage {
  final userSettings = <String, Map<String, dynamic>>{};
  final userSecrets = <String, Map<String, dynamic>>{};
  @override
  Map<String, dynamic>? getUserSettings(String userId) => userSettings[userId];

  @override
  Future<void> setUserSettings(String userId, Map<String, dynamic> settings) async {
    userSettings[userId] = settings;
  }

  @override
  Map<String, dynamic>? getUserSecrets(String userId) => userSecrets[userId];

  @override
  Future<void> setUserSecrets(String userId, Map<String, dynamic> secrets) async {
    userSecrets[userId] = secrets;
  }
}

/// Адаптер per-user секретов над тестовым стором (зеркало
/// _LocalStorageMeshSecrets из repository.dart).
class _TestMeshSecrets implements MeshUserSecrets {
  _TestMeshSecrets(this._storage);

  final _SettingsMemoryStorage _storage;

  @override
  Map<String, dynamic>? load(String userId) =>
      _storage.getUserSecrets(userId);

  @override
  Future<void> save(String userId, Map<String, dynamic> secrets) =>
      _storage.setUserSecrets(userId, secrets);
}

class _LandingFixture {
  final net = MemoryMeshNetwork();
  late final MeshStorage mesh;
  late final Repository repo;
  late final _SettingsMemoryStorage storage;

  _LandingFixture() {
    storage = _SettingsMemoryStorage();
    mesh = MeshStorage(
      link: net.bind('r'),
      // Прод-посадка сторов: ключи и пиры в per-user секретах (D6).
      keyStore: UserSecretsMeshKeyStore(_TestMeshSecrets(storage)),
      peerStore: UserSecretsMeshPeerStore(_TestMeshSecrets(storage)),
    );
    repo = Repository(localStorage: storage, mesh: mesh);
    repo.knownRemoteStorages.clear();
    final user = User(id: 'u1', name: 'Маша');
    storage.modelsMap['u1'] = user;
    repo.myId = 'u1';
  }

  Future<void> waitMeshStarted(bool started) async {
    final deadline = DateTime.now().add(const Duration(seconds: 5));
    while (mesh.isStarted != started) {
      if (DateTime.now().isAfter(deadline)) {
        fail('mesh did not reach started=$started');
      }
      await Future<void>.delayed(const Duration(milliseconds: 10));
    }
  }

  Future<void> dispose() async {
    await mesh.dispose();
  }
}

void main() {
  group('посадка mesh (D10)', () {
    test('mesh выключен по умолчанию - сессия не стартует (посадка no-op)',
        () async {
      final f = _LandingFixture();
      try {
        // Логин (myId) без включённой настройки: applyMeshSettings не
        // стартует mesh.
        await Future<void>.delayed(const Duration(milliseconds: 50));
        expect(f.mesh.isStarted, isFalse);
        expect(Repository.isMeshEnabled(f.repo.me.settings), isFalse);
      } finally {
        await f.dispose();
      }
    });

    test('включение настройки стартует mesh; ключи - в per-user секретах',
        () async {
      final f = _LandingFixture();
      try {
        await f.repo.setMeshEnabled(true);
        await f.waitMeshStarted(true);
        expect(f.mesh.isStarted, isTrue);
        expect(f.mesh.ownUserId, 'u1');
        // Сид идентичности сохранился в per-user бокс (D6).
        expect(f.storage.userSecrets['u1']?['mesh.identity'], isNotNull);
      } finally {
        await f.dispose();
      }
    });

    test('выход останавливает mesh, повторный вход запускает снова', () async {
      final f = _LandingFixture();
      try {
        await f.repo.setMeshEnabled(true);
        await f.waitMeshStarted(true);

        f.repo.myId = null; // выход
        await f.waitMeshStarted(false);
        // Состояние сессии вычищено (D10): сессия не переживает выход.
        expect(f.mesh.ownUserId, isNull);

        f.repo.myId = 'u1'; // повторный вход
        await f.waitMeshStarted(true);
        expect(f.mesh.ownUserId, 'u1');
      } finally {
        await f.dispose();
      }
    });

    test('выключение настройки останавливает работающий mesh', () async {
      final f = _LandingFixture();
      try {
        await f.repo.setMeshEnabled(true);
        await f.waitMeshStarted(true);
        await f.repo.setMeshEnabled(false);
        await f.waitMeshStarted(false);
      } finally {
        await f.dispose();
      }
    });
  });
}
