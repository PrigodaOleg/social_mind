import 'dart:async';
import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:hashlib/hashlib.dart';
import 'package:kinnee/remote_storage/firebase_realtime_database.dart';
import 'package:kinnee/remote_storage/remote_storage.dart';
import 'package:kinnee/repository/repository.dart';
import 'package:kinnee/repository/repository/invitations.dart';
import 'package:kinnee/repository/repository/storage_offer.dart';

import 'testing/memory_local_storage.dart';

const rtdb = 'FirebaseRealtimeDatabase';

/// In-memory LocalStorage с per-user боксами настроек и секретов
/// (connectStorage персистит подключение туда же, куда и логин).
class StorageConnectLocalStorage extends MemoryLocalStorage {
  final settingsByUser = <String, Map<String, dynamic>>{};
  final secretsByUser = <String, Map<String, dynamic>>{};

  @override
  Map<String, dynamic>? getUserSettings(String userId) => settingsByUser[userId];

  @override
  Future<void> setUserSettings(String userId, Map<String, dynamic> settings) async {
    settingsByUser[userId] = settings;
  }

  @override
  Map<String, dynamic>? getUserSecrets(String userId) => secretsByUser[userId];

  @override
  Future<void> setUserSecrets(String userId, Map<String, dynamic> secrets) async {
    secretsByUser[userId] = secrets;
  }
}

/// Трекинг-транспорт: фиксирует init/auth/create и записи; реестры - «на
/// сервере их нет» (canReadRegistries + readRegistry null), как у второго
/// инстанса до первого переезда.
class RecordingStorage extends RemoteStorage {
  int initCalls = 0;
  String? initInstance;
  Map<String, String>? initParams;
  String? initAppName;
  bool initResult = true;

  final authArgs = <(String, String)>[];
  bool authAfterCreateFails = false;

  final createArgs = <(String, String)>[];
  bool createThrowsAlreadyExists = false;
  bool createThrowsNetwork = false;

  final _connectionController = StreamController<bool>.broadcast();
  int connectionListenCount = 0;
  bool disposed = false;

  int saveItemsCalls = 0;
  final Map<String, dynamic> stored = {};
  int deleteItemsCalls = 0;

  // Модели «на сервере» (для входящих чтений) - отдаются КОПИЯМИ, чтобы
  // реаттач ссылки владельца не мутировал хранящийся экземпляр.
  final Map<String, Model> remoteModels = {};

  @override
  Future<bool> init(
    String instance, {
    String? anonKey,
    Map<String, String>? params,
    String? appName,
  }) async {
    initCalls++;
    initInstance = instance;
    initParams = params == null ? null : Map<String, String>.of(params);
    initAppName = appName;
    return initResult;
  }

  @override
  Future<bool> auth(String login, String password) async {
    authArgs.add((login, password));
    if (authAfterCreateFails) throw Exception('wrong password');
    return true;
  }

  @override
  Future<bool> createUserAndAuth(
    String login,
    String password, {
    String? claim,
  }) async {
    createArgs.add((login, password));
    if (createThrowsAlreadyExists) throw UserAlreadyExistException();
    if (createThrowsNetwork) throw Exception('network unavailable');
    return true;
  }

  @override
  Stream<bool> get connection {
    connectionListenCount++;
    return _connectionController.stream;
  }

  @override
  void dispose() => disposed = true;

  @override
  Future<Map<String, Model>> getItems(List ids) async => {
        for (final entry in remoteModels.entries)
          if (ids.contains(entry.key)) entry.key: _clone(entry.value),
      };

  @override
  Future<int> saveItems(
    Map<String, dynamic> items, {
    Map<String, Map<String, Set<String>>> deletions = const {},
  }) async {
    saveItemsCalls++;
    stored.addAll(items);
    return items.length;
  }

  @override
  Future<int> deleteItems(Map<String, dynamic> items) async {
    deleteItemsCalls++;
    for (final id in items.keys) {
      stored.remove(id);
    }
    return items.length;
  }

  @override
  bool get canReadRegistries => true;

  // Реестров на втором инстансе до переезда нет - «реестра нет» (null).
  @override
  Future<Registry?> readRegistry(String id, {int count = 1}) async => null;

  Model _clone(Model model) {
    final json = jsonDecode(jsonEncode(model.toJson())) as Map<String, dynamic>;
    final factory = FirebaseStorage().models[model.type]!;
    return factory(json);
  }
}

/// Репозиторий теста: фабрика RTDB-типа создаёт НОВЫЙ трекинг-транспорт на
/// каждый вызов (как FirebaseStorage() в проде); все созданные помнит.
/// Тесты с предустановленными отказами подменяют транспорт через
/// [nextFactory].
class StorageConnectTestRepository extends Repository {
  StorageConnectTestRepository({super.localStorage});

  final createdStorages = <RecordingStorage>[];
  RecordingStorage Function()? nextFactory;

  @override
  late final knownRemoteStorages = <String, Function()>{
    rtdb: () {
      final storage = nextFactory?.call() ?? RecordingStorage();
      createdStorages.add(storage);
      return storage;
    },
  };
}

StorageOffer partnerOffer({Map<String, String>? params}) => StorageOffer(
      storageType: rtdb,
      instance: 'partner-project',
      params: params ??
          const {
            'apiKey': 'AIza-partner',
            'appId': '1:123:android:partner',
            'messagingSenderId': '123',
            'databaseURL':
                'https://partner-project-default-rtdb.firebasedatabase.app',
          },
      originatorId: '00000000-0000-4000-8000-000000000001',
      originatorName: 'Олег',
    );

User sessionUser() {
  final user = User(id: 'me', name: 'me');
  Repository.applyHomeStorage(user, rtdb);
  user.secret = 'my-secret';
  return user;
}

void main() {
  group('deriveStoragePassword', () {
    test('matches the login derivation (dklen 32), not the 64-byte default',
        () {
      const secret = 's3cret';
      const salt = '${rtdb}closers-cd24f';
      expect(
        Repository.deriveStoragePassword(secret, salt),
        scrypt(utf8.encode(secret), utf8.encode(salt), dklen: 32).toString(),
      );
      expect(
        Repository.deriveStoragePassword(secret, salt),
        isNot(scrypt(utf8.encode(secret), utf8.encode(salt)).toString()),
      );
    });

    test('endpoint from the QR changes the password (salt includes endpoint)',
        () {
      const secret = 's3cret';
      final home = Repository.deriveStoragePassword(secret, '${rtdb}closers-cd24f');
      final forged = Repository.deriveStoragePassword(
        secret,
        '$rtdb@closers-cd24fclosers-cd24fhttps://evil.firebaseio.com',
      );
      expect(forged, isNot(home));
    });
  });

  group('StorageOffer QR', () {
    test('build + parse roundtrip and rejection of garbage', () {
      final payload = storageJoinQrPayload(
        storageType: rtdb,
        instance: 'partner-project',
        params: const {'apiKey': 'a', 'databaseURL': 'https://x.firebaseio.com'},
        originatorId: '00000000-0000-4000-8000-000000000001',
        originatorName: 'Олег',
      );
      final offer = parseStorageJoinQr(payload);
      expect(offer, isNotNull);
      expect(offer!.storageType, rtdb);
      expect(offer.instance, 'partner-project');
      expect(offer.params['databaseURL'], 'https://x.firebaseio.com');
      expect(offer.connectKey, '$rtdb@partner-project');
      expect(offer.originatorName, 'Олег');
      // Голый payload (без URL-обертки) - тоже принимается.
      final bare = Uri.parse(payload).queryParameters['d']!;
      expect(parseStorageJoinQr(bare)!.instance, 'partner-project');
      // Чужой тип (acquaintance) - null.
      expect(
        parseStorageJoinQr('$acquaintanceLinkBaseUrl?d=eyJ0eXBlIjoiYWNxdWFpbnRhbmNlIn0'),
        isNull,
      );
      expect(parseStorageJoinQr('мусор'), isNull);
      // Небезопасный instance - null (path injection).
      expect(
        parseStorageJoinQr(storageJoinQrPayload(storageType: rtdb, instance: 'a/b')),
        isNull,
      );
    });
  });

  group('connectStorage', () {
    test('declined confirmation: no transport, no settings, no storage calls',
        () async {
      final storage = StorageConnectLocalStorage();
      final repo = StorageConnectTestRepository(localStorage: storage);
      repo.me = sessionUser();

      // onConfirm нет (null) - fail-closed.
      expect(
        await repo.connectStorage(partnerOffer(), secret: 'my-secret'),
        isFalse,
      );
      // Явный отказ - то же.
      expect(
        await repo.connectStorage(
          partnerOffer(),
          secret: 'my-secret',
          onConfirm: (_) async => false,
        ),
        isFalse,
      );
      expect(repo.createdStorages, isEmpty);
      expect(repo.connectedStorages.containsKey('$rtdb@partner-project'), isFalse);
      expect(
        repo.me.settings.getDeep('remote_storages.$rtdb@partner-project'),
        isNull,
      );
      expect(
        storage.settingsByUser['me']
            ?.getDeep('remote_storages.$rtdb@partner-project'),
        isNull,
      );
    });

    test('empty secret is rejected before any transport call', () async {
      final repo = StorageConnectTestRepository(
        localStorage: StorageConnectLocalStorage(),
      );
      repo.me = sessionUser();
      expect(
        await repo.connectStorage(
          partnerOffer(),
          secret: '',
          onConfirm: (_) async => true,
        ),
        isFalse,
      );
      expect(repo.createdStorages, isEmpty);
    });

    test('known connectKey with different params is rejected', () async {
      final repo = StorageConnectTestRepository(
        localStorage: StorageConnectLocalStorage(),
      );
      repo.me = sessionUser();
      expect(
        await repo.connectStorage(
          partnerOffer(),
          secret: 'my-secret',
          onConfirm: (_) async => true,
        ),
        isTrue,
      );
      final created = repo.createdStorages.length;
      expect(
        await repo.connectStorage(
          partnerOffer(params: const {
            'apiKey': 'AIza-evil',
            'appId': '1:999:android:evil',
            'messagingSenderId': '999',
            'databaseURL': 'https://evil.firebaseio.com',
          }),
          secret: 'my-secret',
          onConfirm: (_) async => true,
        ),
        isFalse,
      );
      // Ни одного нового транспорта, креды не перетёрты.
      expect(repo.createdStorages.length, created);
      final transport =
          repo.connectedStorages['$rtdb@partner-project'] as RecordingStorage;
      expect(transport.initParams!['apiKey'], 'AIza-partner');
    });

    test('same endpoint in another slot of the type is rejected', () async {
      final repo = StorageConnectTestRepository(
        localStorage: StorageConnectLocalStorage(),
      );
      repo.me = sessionUser(); // дом - rtdb, instance closers-cd24f
      // Оффер с инстансом «дома» (другой connectKey, тот же endpoint):
      // подделка такого QR не должна выводить пароль «дома» (K6).
      expect(
        await repo.connectStorage(
          StorageOffer(
            storageType: rtdb,
            instance: 'closers-cd24f',
            params: const {
              'apiKey': 'AIza-x',
              'appId': '1:1:android:x',
              'messagingSenderId': '1',
              'databaseURL': 'https://closers-cd24f-default-rtdb.firebaseio.com',
            },
          ),
          secret: 'my-secret',
          onConfirm: (_) async => true,
        ),
        isFalse,
      );
      expect(repo.createdStorages, isEmpty);
    });

    test('success: named app with params, account, per-user persistence, watch',
        () async {
      final storage = StorageConnectLocalStorage();
      final repo = StorageConnectTestRepository(localStorage: storage);
      final user = sessionUser();
      repo.me = user;

      final offer = partnerOffer();
      final connectKey = offer.connectKey;
      expect(
        await repo.connectStorage(
          offer,
          secret: 'my-secret',
          onConfirm: (_) async => true,
        ),
        isTrue,
      );
      final transport = repo.connectedStorages[connectKey] as RecordingStorage;
      expect(transport.initCalls, 1);
      expect(transport.initInstance, 'partner-project');
      expect(transport.initParams, offer.params);
      // Именованное второе FirebaseApp - по ключу подключения, без фолбэка
      // на дефолт.
      expect(transport.initAppName, connectKey);
      final expectedPassword = Repository.deriveStoragePassword(
        'my-secret',
        '$connectKey${offer.instance}${offer.params['databaseURL']}',
      );
      expect(transport.createArgs.single, ('me', expectedPassword));
      // Подписка на соединение - в момент подключения (п. 8.5).
      expect(transport.connectionListenCount, 1);
      // Per-user боксы (перезапуск) и модель.
      expect(
        user.settings.getDeep('remote_storages.$connectKey.instance'),
        'partner-project',
      );
      expect(
        user.secrets.getDeep('remote_storages.$connectKey.hashed_password'),
        expectedPassword,
      );
      expect(
        storage.settingsByUser['me']
            ?.getDeep('remote_storages.$connectKey.instance'),
        'partner-project',
      );
      expect(
        storage.secretsByUser['me']
            ?.getDeep('remote_storages.$connectKey.hashed_password'),
        expectedPassword,
      );
      // Повторное сканирование того же оффера - подключено (без диалога).
      expect(repo.isStorageConnected(offer), isTrue);
    });

    test('account exists with another password: rollback of credentials',
        () async {
      final storage = StorageConnectLocalStorage();
      final repo = StorageConnectTestRepository(localStorage: storage);
      repo.me = sessionUser();
      final transport = RecordingStorage()
        ..createThrowsAlreadyExists = true
        ..authAfterCreateFails = true;
      repo.nextFactory = () => transport;
      expect(
        await repo.connectStorage(
          partnerOffer(),
          secret: 'my-secret',
          onConfirm: (_) async => true,
        ),
        isFalse,
      );
      expect(transport.disposed, isTrue);
      expect(
        repo.connectedStorages.containsKey('$rtdb@partner-project'),
        isFalse,
      );
      expect(
        repo.me.settings.getDeep('remote_storages.$rtdb@partner-project'),
        isNull,
      );
      expect(
        storage.settingsByUser['me']
            ?.getDeep('remote_storages.$rtdb@partner-project'),
        isNull,
      );
    });

    test('network failure keeps credentials for the self-heal', () async {
      final repo = StorageConnectTestRepository(
        localStorage: StorageConnectLocalStorage(),
      );
      repo.me = sessionUser();
      final transport = RecordingStorage()..createThrowsNetwork = true;
      repo.nextFactory = () => transport;
      // Сетевой отказ - не отказ подключения: креды персистены, слот
      // подключен, учетку создаст повтор авторизации при возврате сети.
      expect(
        await repo.connectStorage(
          partnerOffer(),
          secret: 'my-secret',
          onConfirm: (_) async => true,
        ),
        isTrue,
      );
      expect(
        repo.me.secrets
            .getDeep('remote_storages.$rtdb@partner-project.hashed_password'),
        isNotNull,
      );
      expect(
        repo.connectedStorages.containsKey('$rtdb@partner-project'),
        isTrue,
      );
    });
  });

  group('moveDomainToStorage and routing', () {
    /// Подключает «дом» и второй инстанс, синкает базовую копию домена в
    /// «дом», переезжает. Возвращает оба транспорта.
    Future<({RecordingStorage home, RecordingStorage second, String connectKey})>
        connectAndMove({
      required StorageConnectTestRepository repo,
      required User user,
      required Domain domain,
    }) async {
      // «Дом» подключен (как после логина).
      await repo.initRemoteStorages();
      final home = repo.connectedStorages[rtdb] as RecordingStorage;
      // Второй инстанс по QR.
      final offer = partnerOffer();
      expect(
        await repo.connectStorage(
          offer,
          secret: 'my-secret',
          onConfirm: (_) async => true,
        ),
        isTrue,
      );
      final second = repo.connectedStorages[offer.connectKey] as RecordingStorage;
      domain.link(from: user);
      user.domainsIds.add(domain.id);
      // Базовый синк: легаси-маршрут (карты еще нет) - кластер в «доме».
      await repo.saveModel(domain);
      await repo.runSyncForTest();
      expect(home.stored[domain.id], isNotNull);
      // Переезд.
      expect(await repo.moveDomainToStorage(domain, offer.connectKey), isTrue);
      expect(user.domainStorages[domain.id], offer.connectKey);
      return (home: home, second: second, connectKey: offer.connectKey);
    }

    test('move writes the map; cluster regenesis lands on the offered storage '
        'detached', () async {
      final repo = StorageConnectTestRepository(
        localStorage: StorageConnectLocalStorage(),
      );
      final user = sessionUser();
      repo.me = user;
      final domain = Domain(title: 'Общий', originatorId: 'me');
      final (:home, :second, :connectKey) = await connectAndMove(
        repo: repo,
        user: user,
        domain: domain,
      );
      expect(connectKey, isNotEmpty);

      // Сверка видит «реестра нет» на новом хранилище: сброс + переезд.
      await repo.runSyncForTest();
      final moved = second.stored[domain.id];
      expect(moved, isNotNull);
      // Детач: ссылки владельца в транспортной копии нет (K4)...
      expect(moved.parents.containsKey('me'), isFalse);
      // ...а локальный экземпляр ссылку сохранил.
      expect(
        (repo.localStorage.getItem(id: domain.id) as Domain).parents['me'],
        'User',
      );
      // Реестр домена (genesis) уехал туда же, а не в «дом».
      expect(
        second.stored.values.whereType<Registry>().any(
              (registry) => registry.parentId == domain.id,
            ),
        isTrue,
      );
      // Старая копия в «доме» не вычищается и не перезаписывается (дизайн
      // 2.4: уезжают правки с реестром; прежняя копия дормантна).
      expect(home.stored[domain.id], isNotNull);
    });

    test('unconnected map address: no rerouting home, cluster holds', () async {
      final storage = StorageConnectLocalStorage();
      final repo = StorageConnectTestRepository(localStorage: storage);
      final user = sessionUser();
      repo.me = user;
      await repo.initRemoteStorages();
      final home = repo.connectedStorages[rtdb] as RecordingStorage;
      final domain = Domain(title: 'Общий', originatorId: 'me');
      domain.link(from: user);
      user.domainsIds.add(domain.id);
      // Карта указывает на хранилище, которого нет в сессии (например,
      // новый день без повторного подключения по QR).
      user.domainStorages[domain.id] = '$rtdb@ghost';
      await repo.saveModel(domain);
      await repo.runSyncForTest();
      // В «дом» правка НЕ уехала (домой уехала бы правка в устаревшую копию).
      expect(home.stored[domain.id], isNull);
      // Правка осталась в очереди (не потеряна).
      expect(repo.pendingChangesCount, greaterThanOrEqualTo(1));

      // Удаление тоже не уходит в «дом» и не сносит модель локально.
      repo.deleteModel(domain);
      await repo.runSyncForTest();
      expect(home.deleteItemsCalls, 0);
      expect(storage.getItem(id: domain.id), isNotNull);
    });

    test('map entry pointing at the home slot keeps the owner link', () async {
      final repo = StorageConnectTestRepository(
        localStorage: StorageConnectLocalStorage(),
      );
      final user = sessionUser();
      repo.me = user;
      await repo.initRemoteStorages();
      final home = repo.connectedStorages[rtdb] as RecordingStorage;
      final domain = Domain(title: 'Знакомство', originatorId: 'me');
      domain.link(from: user);
      user.domainsIds.add(domain.id);
      // Как в createMutualDomain (шаг 11 PR 2): карта указывает на
      // ДОМАШНИЙ слот. Детач здесь не применяется - правило
      // domainsIds/$did требует бэклинк parents[$me] в той же пачке.
      user.domainStorages[domain.id] = rtdb;
      await repo.saveModel(domain);
      await repo.runSyncForTest();
      final stored = home.stored[domain.id] as Domain?;
      expect(stored, isNotNull);
      expect(stored!.parents['me'], 'User');
    });

    test('move refuses foreign domains and unconnected addresses', () async {
      final repo = StorageConnectTestRepository(
        localStorage: StorageConnectLocalStorage(),
      );
      final user = sessionUser();
      repo.me = user;
      final foreign = Domain(title: 'Чужой', originatorId: 'other');
      expect(await repo.moveDomainToStorage(foreign, '$rtdb@ghost'), isFalse);
      final mine = Domain(title: 'Мой', originatorId: 'me');
      user.domainsIds.add(mine.id);
      expect(await repo.moveDomainToStorage(mine, '$rtdb@ghost'), isFalse);
      expect(user.domainStorages.containsKey(mine.id), isFalse);
    });
  });

  group('incoming detached domain', () {
    test('owner link is restored for own domains only', () async {
      final storage = StorageConnectLocalStorage();
      final repo = StorageConnectTestRepository(localStorage: storage);
      final user = sessionUser();
      repo.me = user;
      final second = RecordingStorage();
      final moved = Domain(title: 'Мой переезд', originatorId: 'me')
        ..link(from: user);
      // Чужой домен (я участник, не владелец): локальная копия без линка.
      final foreign = Domain(title: 'Чужой', originatorId: 'other');
      storage.seed([moved, foreign]);
      // На втором инстансе оба - детач (без parents[me]).
      final detachedMoved =
          Domain.fromJson(jsonDecode(jsonEncode(moved.toJson())));
      detachedMoved.parents.remove('me');
      final detachedForeign =
          Domain.fromJson(jsonDecode(jsonEncode(foreign.toJson())));
      second.remoteModels[moved.id] = detachedMoved;
      second.remoteModels[foreign.id] = detachedForeign;

      final read = await repo.getFromAllRemoteStoragesForTest(
        [moved.id, foreign.id],
        storageById: {moved.id: second, foreign.id: second},
      );
      // Своему домену линк вернулся...
      expect((read.items[moved.id] as Domain).parents['me'], 'User');
      // ...чужому - нет (иначе его следующая пачка потребовала бы мою
      // User-модель на чужом сервере).
      expect(
        (read.items[foreign.id] as Domain).parents.containsKey('me'),
        isFalse,
      );
    });
  });

  group('second instance restart', () {
    test('initRemoteStorages restores the connected second instance', () async {
      final storage = StorageConnectLocalStorage();
      final repo = StorageConnectTestRepository(localStorage: storage);
      final user = sessionUser();
      repo.me = user;
      final offer = partnerOffer();
      final connectKey = offer.connectKey;
      expect(
        await repo.connectStorage(
          offer,
          secret: 'my-secret',
          onConfirm: (_) async => true,
        ),
        isTrue,
      );
      final expectedPassword = Repository.deriveStoragePassword(
        'my-secret',
        '$connectKey${offer.instance}${offer.params['databaseURL']}',
      );

      // «Перезапуск»: настройки из per-user боксов в новую модель, новый
      // репозиторий.
      final user2 = User(id: 'me', name: 'me')
        ..storageKey = rtdb
        ..settings = jsonDecode(jsonEncode(storage.settingsByUser['me']!))
            as Map<String, dynamic>
        ..secrets = jsonDecode(jsonEncode(storage.secretsByUser['me']!))
            as Map<String, dynamic>;
      final repo2 = StorageConnectTestRepository(localStorage: storage);
      repo2.me = user2;
      await repo2.initRemoteStorages();
      await repo2.authRemoteStorages();
      final restored = repo2.connectedStorages[connectKey] as RecordingStorage;
      expect(restored.initInstance, 'partner-project');
      expect(restored.initParams, offer.params);
      expect(restored.initAppName, connectKey);
      expect(restored.authArgs.last, ('me', expectedPassword));

      // Слот без сохранённых параметров не инициализируется (не уходит
      // молча в дефолтное приложение).
      user2.settings.setDeep('remote_storages.$rtdb@lost', {'instance': 'x'});
      final repo3 = StorageConnectTestRepository(localStorage: storage);
      repo3.me = user2;
      await repo3.initRemoteStorages();
      expect(repo3.connectedStorages.containsKey('$rtdb@lost'), isFalse);
    });
  });
}
