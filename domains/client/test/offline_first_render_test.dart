import 'package:kinnee/local_storage/local_storage.dart';
import 'package:kinnee/remote_storage/remote_storage.dart';
import 'package:kinnee/repository/repository.dart';
import 'package:flutter_test/flutter_test.dart';

import 'fake_local_storage.dart';

/// Удалённое хранилище, недоступное из сети (авиарежим): любая сетевая
/// операция падает (таймаут/ошибка соединения).
class OfflineRemoteStorage extends RemoteStorage {
  @override
  Future<bool> init(String instance, {String? anonKey}) async {
    throw const NetworkInaccessibleException('airplane mode');
  }

  @override
  Future<bool> auth(String login, String password) async {
    throw const NetworkInaccessibleException('airplane mode');
  }

  @override
  Future<dynamic> getItem({required String id}) async {
    throw const NetworkInaccessibleException('airplane mode');
  }
}

/// Заглушка сетевой ошибки: UI-изоляту и логам должен доезжать только
/// код/тип, не сырой Exception.toString().
class NetworkInaccessibleException implements Exception {
  const NetworkInaccessibleException(this.code);
  final String code;

  @override
  String toString() => 'NetworkInaccessibleException($code)';
}

Repository _repositoryWithStorage(LocalStorage localStorage, RemoteStorage storage) {
  return _TestRepository(localStorage: localStorage, testStorage: storage);
}

// Аналог TestRepository из repository_test.dart: фабрика knownRemoteStorages
// возвращает тестовое хранилище вместо реального Firebase.
class _TestRepository extends Repository {
  _TestRepository({
    super.localStorage,
    super.remoteStorages,
    required this.testStorage,
  });

  final RemoteStorage testStorage;

  @override
  late final knownRemoteStorages = <String, Function()>{
    'FirebaseRealtimeDatabase': () => testStorage,
  };
}

/// PR-A RG2: старт в авиарежиме не даёт бесконечного Loading.
/// Первый рендер должен прийти из локального хранилища (Isar), пока сеть
/// недоступна: Repository.init обязан завершиться и переключить late == false.
void main() {
  group('Offline first render (airplane mode startup)', () {
    test('init completes offline and keeps local data readable (user exists)', () async {
      final localStorage = FakeLocalStorage();
      final user = User(id: 'me', name: 'me');
      user.secrets = {
        'remote_storages': {
          'FirebaseRealtimeDatabase': {'hashed_password': 'storedpw'},
        },
      };
      await localStorage.storeItem(user);
      await localStorage.setUserId('me');
      // Локально сохранённая модель, которую UI должен показать сразу.
      final domain = Domain(id: 'domain-1', originatorId: 'me');
      await localStorage.storeItem(domain);

      final r = _repositoryWithStorage(localStorage, OfflineRemoteStorage());

      // init не должен ни зависнуть, ни уронить старт: таймаут ловит
      // «бесконечный Loading», исключение из сети — падение приложения.
      await r.init().timeout(const Duration(seconds: 5));

      expect(r.late, false, reason: 'пост-инициализация обязана завершиться офлайн');
      expect(Repository.instance, same(r));
      // Первый рендер из Isar: локальные модели читаются без сети.
      expect(localStorage.getItem(id: 'domain-1'), same(domain));
      expect(localStorage.getItem(id: 'me'), same(user));
    });

    test('fresh install in airplane mode: init completes without user', () async {
      final localStorage = FakeLocalStorage();
      final r = _repositoryWithStorage(localStorage, OfflineRemoteStorage());

      await r.init().timeout(const Duration(seconds: 5));

      expect(r.late, false);
      expect(r.myId, isNull);
      expect(Repository.instance, same(r));
    });

    test('offline init leaves no pending sync and does not schedule network work before late', () async {
      final localStorage = FakeLocalStorage();
      final user = User(id: 'me', name: 'me');
      user.secrets = {
        'remote_storages': {
          'FirebaseRealtimeDatabase': {'hashed_password': 'storedpw'},
        },
      };
      await localStorage.storeItem(user);
      await localStorage.setUserId('me');

      final r = _repositoryWithStorage(localStorage, OfflineRemoteStorage());
      await r.init().timeout(const Duration(seconds: 5));

      // После офлайн-инициализации приложение продолжает работать локально:
      // исходящая очередь пуста, подписки живы, состояние «синк отложен»
      // безопасно для первого рендера.
      expect(r.outgoingChanges, isEmpty);
      expect(r.late, false);
    });
  });
}
