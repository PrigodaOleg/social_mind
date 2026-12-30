import 'dart:async' show Completer, StreamController, unawaited;
import 'dart:io';

import 'package:kinnee/local_storage/local_storage.dart';
import 'package:kinnee/remote_storage/remote_storage.dart';
import 'package:kinnee/repository/repository.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:isar_plus/isar_plus.dart';

import 'testing/memory_local_storage.dart';

class MockLocalStorage extends LocalStorage {
  Map<String, Model> lastModels = {};
  Map<String, Registry> lastRegistries = {};
  Map<String, dynamic> get lastItems => {...lastModels, ...lastRegistries};
  Map<String, Model> oldModels = {};
  int clearHistoryQueueHeadCallCount = 0;
  int deleteItemCallCount = 0;

  @override
  Future<void> deleteItem(String id) async {
    deleteItemCallCount++;
  }

  //do we need real testing?
  @override
  Uint8List? getImage(String id) => null;

  @override
  Future<int> storeItems(Map<String, dynamic> items) async {
    for (final item in items.values) {
      if (item is Model) {
        if (lastModels.containsKey(item.id)) {
          oldModels[item.id] = models[item.type]!(
            lastModels[item.id]!.toJson(),
          );
        }
        lastModels[item.id] = item;
      }
      if (item is Registry) {
        if (lastRegistries.containsKey(item.id)) {
          lastRegistries[item.id!]?.transactions.addAll(item.transactions);
        } else {
          lastRegistries[item.id!] = item;
        }
      }
    }
    return items.length;
  }

  @override
  String? getUserId() {
    return 'me';
  }

  @override
  dynamic getItem({required String id}) {
    if (id == 'me') return User(id: 'me', name: 'me');
  }

  @override
  Registry? getRegistry({String? id, String? parentId, int count = 5}) {
    if (id != null) return lastRegistries[id];
    if (parentId != null) {
      // Контейнер - User или Domain (реестры есть только у них, шаг 11):
      // зеркало IsarStorage - поле registryId контейнера, не только User.
      final parent = lastModels[parentId];
      final registryId = switch (parent) {
        User() => parent.registryId,
        Domain() => parent.registryId,
        _ => null,
      };
      return registryId == null || registryId.isEmpty
          ? null
          : lastRegistries[registryId];
    }
    return null;
  }

  Map<String, dynamic> getNextItemsFromHistoryQueue() {
    return oldModels..clear();
  }

  @override
  void clearHistoryQueueHead() {
    clearHistoryQueueHeadCallCount++;
  }
}


/// Хранилище, которое на каждое чтение отдаёт НОВЫЙ экземпляр (как Isar), а
/// не тот, что лежит в нём; реестр ищет по родителю (строки реестра есть,
/// даже если id в JSON контейнера пуст).
class _FreshReadLocalStorage extends MockLocalStorage {
  @override
  dynamic getItem({required String id}) {
    if (id == 'me') return User(id: 'me', name: 'me'); // как в MockLocalStorage
    final item = lastModels[id];
    if (item is User) return item.copyWith();
    if (item is Domain) return item.copyWith();
    return item;
  }

  /// Родителя синк разрешает через getItems (базовый LocalStorage отдаёт
  /// пустой словарь): как Isar - свежий экземпляр на каждое чтение.
  @override
  Map<String, T> getItems<T>(List<String> ids) {
    final items = <String, T>{};
    for (final id in ids) {
      final item = getItem(id: id);
      if (item is T) items[id] = item;
    }
    return items;
  }

  @override
  Registry? getRegistry({String? id, String? parentId, int count = 5}) {
    if (id != null) return lastRegistries[id];
    if (parentId != null) {
      for (final registry in lastRegistries.values) {
        if (registry.parentId == parentId) return registry;
      }
    }
    return null;
  }
}

class MockRemoteStorage extends RemoteStorage {
  Map<String, Model> lastModels = {};
  Map<String, Registry> lastRegistries = {};
  Map<String, dynamic> get lastItems => {...lastModels, ...lastRegistries};

  int goOnlineCalls = 0;

  @override
  void goOnline() {
    goOnlineCalls++;
  }

  @override
  Future<int> saveItems(
    Map<String, dynamic> items, {
    Map<String, Map<String, Set<String>>> deletions = const {},
  }) async {
    for (final item in items.values.toList().reversed) {
      if (item is Registry) {
        if ((item.lastTransactionIndex ?? -1) <=
            (lastRegistries[item.id]?.lastTransactionIndex ?? -1)) {
          throw RemoteStorageWriteCollision('message', -1);
        }
        if (lastRegistries.containsKey(item.id)) {
          lastRegistries[item.id!]?.transactions.addAll(item.transactions);
        } else {
          lastRegistries[item.id!] = item.copyWith();
        }
      }
      if (item is Model)
        lastModels[item.id] = models[item.type]!(
          item.toJson(),
        ); // ignore: avoid-async-in-sync-methods
    }
    return items.length;
  }

  @override
  Future<Map<String, Registry>> readRegistries({
    List<String>? ids,
    List<(String id, int? count)>? idsCounts,
    int count = 1,
  }) async {
    if (ids != null)
      return Map.fromEntries(
        lastRegistries.entries
            .where((e) => ids.contains(e.key))
            .map((e) => MapEntry(e.key, e.value.copyWith())),
      );
    if (idsCounts != null)
      return Map.fromEntries(
        idsCounts.map(
          (rec) => MapEntry(
            lastRegistries[rec.$1]!.id!,
            lastRegistries[rec.$1]!.copyWith(),
          ),
        ),
      );
    return {};
  }

  @override
  Future<Map<String, Model>> getItems(List ids) async {
    return Map.fromEntries(
      lastModels.entries
          .where((e) => ids.contains(e.key))
          .map((e) => MapEntry(e.key, models[e.value.type]!(e.value.toJson()))),
    );
  }

  void externalChange(Map<String, Model> items) {
    items.forEach((id, item) {
      lastRegistries.values.last.addNewTransaction(
        Transaction.next(
          lastRegistries.values.last.lastTransaction,
          id,
          'changeDetails',
          'changeType',
          [id],
          'path',
        ),
      );
      saveItems({id: item});
    });
  }
}

class DenyingRemoteStorage extends MockRemoteStorage {
  bool deny = false;

  @override
  Future<int> saveItems(
    Map<String, dynamic> items, {
    Map<String, Map<String, Set<String>>> deletions = const {},
  }) async {
    if (deny) {
      throw RemoteStorageWriteCollision('access denied', 403);
    }
    return super.saveItems(items);
  }
}

// Records the arguments passed to init/auth/createUserAndAuth so tests can assert on them,
// and lets tests force each call to succeed or fail.
class TrackingRemoteStorage extends RemoteStorage {
  String? initInstance;
  bool initResult = true;
  bool throwOnInit = false;
  // Заданный двойнику исход init «нет конфигурации сборки» (ветка
  // отсутствующего dart-define/ключа реальных транспортов): init отвечает
  // false и выставляет RemoteStorage.initUnconfigured. При initResult=true
  // пометка не выставляется никогда.
  bool initUnconfiguredResult = false;

  @override
  String? authLogin;
  String? authPassword;
  bool authResult = true;
  // Если задано - auth() бросает исключение с этим текстом (код ошибки
  // Firebase в квадратных скобках, как в FirebaseAuthException.toString()).
  String? authError;
  // Если задано - auth() бросает InvalidCredentialException (типизированный
  // аналог invalid-credential, как реальные транспорты отдают в tryLogin).
  bool authInvalidCredential = false;
  // Первые N вызовов auth бросают InvalidCredentialException - сценарий
  // гонки логина (#190): первый auth падает на еще не созданной учетке,
  // повторный после AlreadyExists - успешен. 0 = не бросают.
  int authInvalidCredentialFirstCalls = 0;

  // Счетчики auth для тестов поздней регистрации (#190): личность реальный
  // FirebaseStorage доказывает только успешным auth - успех считаем отдельно.
  int authCalls = 0;
  int authSuccesses = 0;

  String? createLogin;
  String? createPassword;
  bool throwOnCreate = false;
  // Создание аккаунта отвечает UserAlreadyExistException (типизированный
  // аналог email-already-in-use).
  bool createThrowsAlreadyExists = false;

  // accountExists: null = не проверялось/не умеет, false = учетки нет,
  // true = учетка есть. По умолчанию null (поведение базового класса).

  // Models served by getItem (simulates data stored in the remote storage).
  final Map<String, Model> remoteModels = {};

  @override
  Future<bool> init(
    String instance, {
    String? anonKey,
    Map<String, String>? params,
    String? appName,
  }) async {
    if (throwOnInit) {
      throw Exception('init failed');
    }
    initInstance = instance;
    // Как реальные транспорты: сброс при каждом init, пометка - только на
    // ветке «нет конфигурации» при ответе false.
    initUnconfigured = !initResult && initUnconfiguredResult;
    return initResult;
  }

  @override
  Future<dynamic> getItem({required String id}) async => remoteModels[id];

  @override
  Future<bool> auth(String login, String password) async {
    authCalls++;
    // authLogin здесь - шпион «auth вызывался с этим логином», ставится до
    // броска; реальный FirebaseStorage ставит личность ТОЛЬКО на успехе.
    authLogin = login;
    authPassword = password;
    if (authInvalidCredential || authCalls <= authInvalidCredentialFirstCalls) {
      throw InvalidCredentialException();
    }
    if (authError != null) throw Exception(authError);
    authSuccesses++;
    return authResult;
  }

  @override
  Future<bool> createUserAndAuth(String login, String password) async {
    if (throwOnCreate) {
      throw Exception('createUserAndAuth failed');
    }
    createLogin = login;
    createPassword = password;
    if (createThrowsAlreadyExists) throw UserAlreadyExistException();
    authLogin = login;
    return true;
  }

  bool signedOut = false;

  @override
  Future<void> signOut() async {
    signedOut = true;
    authLogin = null;
  }
}

/// Транспорт с независимой готовностью для per-storage тестов: отдаёт
/// [remoteModels] через getItems (со счётчиком и инъекцией отказа), считает
/// подписки реестров; готовность - по флагу.
class ReadinessRemoteStorage extends TrackingRemoteStorage {
  ReadinessRemoteStorage({this.ready = true});

  /// Готовность (соединение + авторизация) - по флагу.
  bool ready;

  int getItemsCalls = 0;
  final List<List<String>> getItemsBatches = [];
  Object? getItemsError;

  int watchCalls = 0;
  final controllers = <StreamController<RegistryChangeEvent>>[];

  // Реестры для маршрутизированных чтений (onRemoteRegistryChange и ребейз).
  final remoteRegistries = <String, Registry>{};

  @override
  bool get isReady => ready;

  @override
  Future<Map<String, Model>> getItems(List ids) async {
    getItemsCalls++;
    getItemsBatches.add(List<String>.from(ids));
    if (getItemsError != null) throw getItemsError!;
    return Map.fromEntries(
      remoteModels.entries
          .where((e) => ids.contains(e.key))
          .map((e) => MapEntry(e.key, models[e.value.type]!(e.value.toJson()))),
    );
  }

  @override
  Future<Map<String, Registry>> readRegistries({
    List<String>? ids,
    List<(String id, int? count)>? idsCounts,
    int count = 1,
  }) async {
    final requested = idsCounts?.map((r) => r.$1).toList() ?? ids ?? [];
    return Map.fromEntries(
      remoteRegistries.entries
          .where((e) => requested.contains(e.key))
          .map((e) => MapEntry(e.key, e.value.copyWith())),
    );
  }

  @override
  Stream<RegistryChangeEvent> watchRegistries(List<String> ids) {
    watchCalls++;
    final controller = StreamController<RegistryChangeEvent>();
    controllers.add(controller);
    return controller.stream;
  }
}

/// MockRemoteStorage с независимой готовностью: неготовый транспорт не
/// подтверждает запись сервером (контракт исходящих не меняется).
class ReadinessMockStorage extends MockRemoteStorage {
  ReadinessMockStorage({this.ready = true});

  bool ready;

  @override
  bool get isReady => ready;

  @override
  Future<int> saveItems(
    Map<String, dynamic> items, {
    Map<String, Map<String, Set<String>>> deletions = const {},
  }) async {
    if (!ready) throw const RemoteStorageUnavailable('offline');
    return super.saveItems(items, deletions: deletions);
  }
}

// Фейковый «SDK» и транспорт поверх него для сценария «выход -> вход без
// перезапуска». Соединение, сессия авторизации и число реестровых подписок
// принадлежат SDK (как Firebase App), а не инстансу транспорта; фабрика
// репозитория создаёт НОВЫЙ экземпляр на каждый логин - как FirebaseStorage.
// Семантика как у реального транспорта: connection отдаёт текущее значение
// первым событием, goOnline будит соединение, закрытое за простой (проба
// FirebaseStorage.goOnline), запись без соединения отклоняется кодом offline.
class _FakeSdkState {
  bool connected = true;
  String? sessionLogin;
  int watchCalls = 0;
  final Map<String, Registry> registries = {};
  final Map<String, Model> models = {};
  final List<void Function(bool)> _listeners = [];

  /// SDK закрыл соединение за простой (interrupt connection_idle): событие
  /// слушателям уходит, само соединение не вернётся - будит только goOnline.
  void idleTimeout() => _setConnected(false);

  /// Возврат соединения после простоя: событие слушателям (аналог
  /// .info/connected после reconnect SDK).
  void reconnect() => _setConnected(true);

  void _setConnected(bool value) {
    if (connected == value) return;
    connected = value;
    for (final listener in List.of(_listeners)) {
      listener(value);
    }
  }
}

class _FakeSdkStorage extends RemoteStorage {
  _FakeSdkStorage(this.state);

  final _FakeSdkState state;

  /// Личность, доказанная этим экземпляром (аналог FirebaseStorage._authLogin).
  @override
  String? authLogin;

  bool disposed = false;

  @override
  Future<bool> init(
    String instance, {
    String? anonKey,
    Map<String, String>? params,
    String? appName,
  }) async => true;

  @override
  bool get isConnected => state.connected;

  @override
  bool get isAuthenticated => state.sessionLogin != null;

  @override
  bool get isReady => super.isReady && authLogin != null;

  @override
  bool get canReadRegistries => isReady;

  @override
  Future<bool> auth(String login, String password) async {
    state.sessionLogin = login;
    authLogin = login;
    return true;
  }

  @override
  Future<bool> createUserAndAuth(String login, String password) async {
    state.sessionLogin = login;
    authLogin = login;
    return true;
  }

  @override
  Future<void> signOut() async {
    state.sessionLogin = null;
    authLogin = null;
  }

  @override
  Stream<bool> get connection => Stream<bool>.multi((controller) {
        // SDK отвечает текущим значением сразу при подписке (.info/connected).
        controller.add(state.connected);
        void listener(bool value) => controller.add(value);
        state._listeners.add(listener);
        controller.onCancel = () => state._listeners.remove(listener);
      }, isBroadcast: true);

  @override
  void goOnline() {
    // Аналог пробы в FirebaseStorage.goOnline: будит соединение, закрытое
    // за простой, и приносит событие .info/connected.
    state._setConnected(true);
  }

  @override
  Future<int> saveItems(
    Map<String, dynamic> items, {
    Map<String, Map<String, Set<String>>> deletions = const {},
  }) async {
    // Запись подтверждается только соединённым клиентом (контракт транспорта).
    if (!state.connected) throw const RemoteStorageUnavailable('offline');
    for (final item in items.values) {
      if (item is Registry) {
        final existing = state.registries[item.id];
        if (existing == null) {
          state.registries[item.id!] = item.copyWith();
        } else {
          existing.transactions.addAll(item.transactions);
        }
      }
      if (item is Model) state.models[item.id] = item;
    }
    return items.length;
  }

  @override
  Future<Registry?> readRegistry(String id, {int count = 1}) async =>
      state.registries[id]?.copyWith();

  @override
  Stream<RegistryChangeEvent> watchRegistries(List<String> ids) {
    state.watchCalls++;
    return const Stream<RegistryChangeEvent>.empty();
  }

  @override
  void dispose() => disposed = true;
}

/// Репозиторий с фабрикой транспорта «новый экземпляр на логин» поверх
/// общего фейкового SDK.
class _FakeSdkRepository extends Repository {
  _FakeSdkRepository({required super.localStorage, required this.sdk});

  final _FakeSdkState sdk;

  @override
  late final knownRemoteStorages = <String, Function()>{
    'FirebaseRealtimeDatabase': () => _FakeSdkStorage(sdk),
  };
}

/// Локальное хранилище, отдающее lastModels из getItem: нужно для
/// маршрутизации чтения по storageKey (MockLocalStorage знает только me).
class RoutingLocalStorage extends MockLocalStorage {
  @override
  dynamic getItem({required String id}) {
    final item = lastModels[id];
    if (item != null) return item;
    return super.getItem(id: id);
  }
}

// A minimal LocalStorage that lets tests directly set the "logged in" local user (or none at all).
class ConfigurableLocalStorage extends LocalStorage {
  User? meUser;
  bool initCalled = false;

  //do we need real testing?
  @override
  Uint8List? getImage(String id) => null;

  @override
  Future<void> init() async {
    initCalled = true;
  }

  @override
  String? getUserId() => meUser?.id;

  @override
  dynamic getItem({required String id}) {
    if (meUser != null && id == meUser!.id) return meUser;
    return null;
  }
}

// initRemoteStorages/tryLogin build remote storages from a hardcoded 'FirebaseRealtimeDatabase' key
// via knownRemoteStorages, which normally constructs a real FirebaseStorage. This subclass swaps that
// factory for a TrackingRemoteStorage so tests never touch Firebase.
class TestRepository extends Repository {
  TestRepository({
    super.localStorage,
    super.remoteStorages,
    required this.testStorage,
    this.appwriteStorage,
  });

  final RemoteStorage testStorage;

  // Отдельный инстанс для типа Appwrite: фабрика tryLogin создает свежие
  // инстансы, а настройка «неконфигурированного» ответа требует доступа к
  // инстансу до логина.
  final TrackingRemoteStorage? appwriteStorage;

  @override
  late final knownRemoteStorages = <String, Function()>{
    'FirebaseRealtimeDatabase': () => testStorage,
    // Дефолтные настройки пользователя (User.defaultSettings, шаг 40 v1)
    // включают только RTDB; Appwrite/Supabase подключаются явной записью
    // в настройки - в тестах обе заглушки (никогда не касаются сети).
    'Appwrite': () => appwriteStorage ?? TrackingRemoteStorage(),
    'Supabase': () => TrackingRemoteStorage(),
  };
}

void main() {
  group('Repository init', () {
    test('init initializes local storage', () async {
      final localStorage = ConfigurableLocalStorage();
      final r = TestRepository(
        localStorage: localStorage,
        testStorage: TrackingRemoteStorage(),
      );
      await r.init();
      expect(localStorage.initCalled, true);
      expect(r.late, false);
    });

    test(
      'init skips remote storage init/auth when no local user is set',
      () async {
        final localStorage = ConfigurableLocalStorage();
        final tracking = TrackingRemoteStorage();
        final r = TestRepository(
          localStorage: localStorage,
          testStorage: tracking,
        );
        await r.init();
        expect(tracking.initInstance, null);
        expect(tracking.authLogin, null);
        expect(r.syncListeners.containsKey(r.defaultSyncSubscriber), true);
      },
    );

    test('init initializes and authenticates remote storages when local user exists', () async {
      final localStorage = ConfigurableLocalStorage();
      final tracking = TrackingRemoteStorage();
      final user = User(id: 'me', name: 'me');
      user.secrets = {
        'remote_storages': {
          'FirebaseRealtimeDatabase': {'hashed_password': 'storedpw'},
        },
      };
      localStorage.meUser = user;
      final r = TestRepository(
        localStorage: localStorage,
        testStorage: tracking,
      );
      await r.init();
      expect(
        tracking.initInstance,
        'closers-cd24f',
      ); // default instance from User.settings
      expect(tracking.authLogin, 'me');
      expect(tracking.authPassword, 'storedpw');
    });
  });

  group('Repository initRemoteStorages', () {
    test(
      'initializes configured remote storage with instance from settings',
      () async {
        final localStorage = ConfigurableLocalStorage()
          ..meUser = User(id: 'me', name: 'me');
        final tracking = TrackingRemoteStorage();
        final r = TestRepository(
          localStorage: localStorage,
          testStorage: tracking,
        );
        await r.initRemoteStorages();
        expect(tracking.initInstance, 'closers-cd24f');
      },
    );

    test('does not call init when instance setting is missing', () async {
      final user = User(id: 'me', name: 'me');
      user.settings = {
        'remote_storages': {'FirebaseRealtimeDatabase': <String, dynamic>{}},
      };
      final localStorage = ConfigurableLocalStorage()..meUser = user;
      final tracking = TrackingRemoteStorage();
      final r = TestRepository(
        localStorage: localStorage,
        testStorage: tracking,
      );
      await r.initRemoteStorages();
      expect(tracking.initInstance, null);
    });

    test('skips storage disabled via enabled=false', () async {
      final user = User(id: 'me', name: 'me');
      user.settings = {
        'remote_storages': {
          'FirebaseRealtimeDatabase': {
            'instance': 'closers-cd24f',
            'enabled': false,
          },
        },
      };
      final localStorage = ConfigurableLocalStorage()..meUser = user;
      final tracking = TrackingRemoteStorage();
      final r = TestRepository(
        localStorage: localStorage,
        testStorage: tracking,
      );

      await r.initRemoteStorages();

      // Не подключено и не инициализировано - приложение работает локально.
      expect(r.connectedStorages, isEmpty);
      expect(tracking.initInstance, null);
    });

    test('skips storage disabled via enabled=false', () async {
      final user = User(id: 'me', name: 'me');
      user.settings = {'remote_storages': {'FirebaseRealtimeDatabase': {'instance': 'closers-cd24f', 'enabled': false}}};
      final localStorage = ConfigurableLocalStorage()..meUser = user;
      final tracking = TrackingRemoteStorage();
      final r = TestRepository(localStorage: localStorage, testStorage: tracking);

      await r.initRemoteStorages();

      // Не подключено и не инициализировано - приложение работает локально.
      expect(r.connectedStorages, isEmpty);
      expect(tracking.initInstance, null);
    });
  });

  group('Repository authRemoteStorages', () {
    test('authenticates using stored hashed password', () async {
      final user = User(id: 'me', name: 'me');
      user.secrets = {
        'remote_storages': {
          'MockStorage': {'hashed_password': 'pw1'},
        },
      };
      final localStorage = ConfigurableLocalStorage()..meUser = user;
      final tracking = TrackingRemoteStorage();
      final r = Repository(
        localStorage: localStorage,
        remoteStorages: {'MockStorage': tracking},
      );
      await r.authRemoteStorages();
      expect(tracking.authLogin, 'me');
      expect(tracking.authPassword, 'pw1');
    });

    test('skips auth when no password is stored', () async {
      final user = User(id: 'me', name: 'me');
      user.secrets = {
        'remote_storages': {'MockStorage': <String, dynamic>{}},
      };
      final localStorage = ConfigurableLocalStorage()..meUser = user;
      final tracking = TrackingRemoteStorage();
      final r = Repository(
        localStorage: localStorage,
        remoteStorages: {'MockStorage': tracking},
      );
      await r.authRemoteStorages();
      expect(tracking.authLogin, null);
    });

    // Офлайн-первый логин: регистрация в Firebase Auth не прошла (нет сети),
    // пароль уже персистится. После появления сети auth() для несуществующего
    // аккаунта должен привести к createUserAndAuth тем же паролем.
    Repository offlineFirstLogin(TrackingRemoteStorage tracking) {
      final user = User(id: 'me', name: 'me');
      user.secrets = {
        'remote_storages': {
          'MockStorage': {'hashed_password': 'pw1'},
        },
      };
      final localStorage = ConfigurableLocalStorage()..meUser = user;
      return Repository(
        localStorage: localStorage,
        remoteStorages: {'MockStorage': tracking},
      );
    }

    test('creates the account when auth fails with invalid-credential (email enumeration protection)', () async {
      // prod (A15, 15.12): Firebase отвечает invalid-credential, а не
      // user-not-found - ветка самовосстановления не срабатывала.
      final tracking = TrackingRemoteStorage()
        ..authError =
            '[firebase_auth/invalid-credential] The supplied auth credential is incorrect, malformed or has expired.';
      final r = offlineFirstLogin(tracking);
      await r.authRemoteStorages();
      expect(tracking.createLogin, 'me');
      expect(tracking.createPassword, 'pw1');
    });

    test('creates the account when auth fails with user-not-found', () async {
      final tracking = TrackingRemoteStorage()
        ..authError =
            '[firebase_auth/user-not-found] There is no user record corresponding to this identifier.';
      final r = offlineFirstLogin(tracking);
      await r.authRemoteStorages();
      expect(tracking.createLogin, 'me');
      expect(tracking.createPassword, 'pw1');
    });

    test('creates the account when the transport throws InvalidCredentialException', () async {
      // Транспорт после типизации auth (InvalidCredentialException вместо
      // строки с кодом): строковой проверки больше недостаточно.
      final tracking = TrackingRemoteStorage()..authInvalidCredential = true;
      final r = offlineFirstLogin(tracking);
      await r.authRemoteStorages();
      expect(tracking.createLogin, 'me');
      expect(tracking.createPassword, 'pw1');
    });

    test('does not re-queue the user when the late creation hits an existing account', () async {
      // Учетка есть с другим паролем: это отказ, а не созданный аккаунт.
      final tracking = TrackingRemoteStorage()
        ..authInvalidCredential = true
        ..createThrowsAlreadyExists = true;
      final r = offlineFirstLogin(tracking);
      await r.authRemoteStorages();
      expect(tracking.createLogin, 'me');
      expect(r.outgoingChanges.where((m) => m is User && m.id == 'me'), isEmpty);
    });

    test('login race: retry auth succeeds quietly, same password (#190)', () async {
      // Гонка логина (диагностика F1, issue #190): параллельный путь логина
      // (createUserRemoteStorages) создал учетку ТЕМ ЖЕ паролем, наш auth
      // поймал invalid-credential в момент создания. createUser отвечает
      // AlreadyExists - повторный auth проходит: это НЕ mismatch, гонка
      // гасится без тревожного «account already exists with another
      // password» (прежний print вводил триаж в заблуждение).
      final tracking = TrackingRemoteStorage()
        ..authInvalidCredentialFirstCalls = 1
        ..createThrowsAlreadyExists = true;
      final r = offlineFirstLogin(tracking);
      await r.authRemoteStorages();
      // Первый auth упал, createUser отклонен как AlreadyExists,
      // повторный auth с тем же паролем - успешен.
      expect(tracking.authCalls, 2);
      expect(tracking.createLogin, 'me');
      expect(tracking.createPassword, 'pw1');
      expect(tracking.authSuccesses, 1, reason: 'повторный auth доказал личность - не mismatch');
      // Модель пользователя не дублируется в очередь: ее поставил
      // параллельный путь логина.
      expect(r.outgoingChanges.where((m) => m is User && m.id == 'me'), isEmpty);
    });

    test('real mismatch: retry auth fails again, nothing changed (#190)', () async {
      // Учетка под другим паролем: повторный auth снова invalid-credential -
      // это настоящий mismatch (не гонка). Личность не доказана, модель
      // пользователя в очередь не ставится, локальные данные не тронуты.
      final tracking = TrackingRemoteStorage()
        ..authInvalidCredential = true
        ..createThrowsAlreadyExists = true;
      final r = offlineFirstLogin(tracking);
      await r.authRemoteStorages();
      expect(tracking.authCalls, 2, reason: 'различение требует одного повторного auth');
      expect(tracking.authSuccesses, 0, reason: 'повторный auth не доказал личность - mismatch');
      expect(r.outgoingChanges.where((m) => m is User && m.id == 'me'), isEmpty);
    });

    test('does not create the account on other auth errors', () async {
      final tracking = TrackingRemoteStorage()
        ..authError =
            '[firebase_auth/network-request-failed] A network error has occurred.';
      final r = offlineFirstLogin(tracking);
      await r.authRemoteStorages();
      expect(tracking.createLogin, null);
    });

    test('late account creation re-queues the user model for sync', () async {
      // Офлайн-запись модели пользователя «подтвердилась» из кэша SDK и до
      // сервера не дошла; после поздней регистрации модель нужно отправить
      // заново - иначе аккаунт есть, а модели пользователя в remote нет.
      final tracking = TrackingRemoteStorage()
        ..authError =
            '[firebase_auth/invalid-credential] The supplied auth credential is incorrect, malformed or has expired.';
      final r = offlineFirstLogin(tracking);
      await r.authRemoteStorages();
      expect(
        r.outgoingChanges.where((m) => m is User && m.id == 'me').length,
        1,
      );
    });

    test('no re-queue when auth succeeds normally', () async {
      final tracking = TrackingRemoteStorage();
      final r = offlineFirstLogin(tracking);
      await r.authRemoteStorages();
      expect(tracking.createLogin, null);
      expect(r.outgoingChanges.where((m) => m is User), isEmpty);
    });
  });

  group('Repository me cache', () {
    // prod (AYYA, 15.12.2026): правка профиля сохраняет КОПИЮ пользователя
    // (copyWithList), кеш me оставался старым экземпляром - и следующая запись
    // me (me.linkTo при отправке знакомства) откатывала имя и локально, и в
    // remote.
    Repository withMe(ConfigurableLocalStorage localStorage, User user) {
      final r = Repository(localStorage: localStorage, remoteStorages: {});
      Repository.instance = r;
      r.me = user;
      return r;
    }

    test('saving a copy of the current user makes it me', () async {
      final localStorage = ConfigurableLocalStorage()
        ..meUser = User(id: 'me', name: 'Old');
      final r = withMe(localStorage, localStorage.meUser!);
      await r.saveModel(r.me.copyWith(name: 'New'));
      expect(r.me.name, 'New');
    });

    test('incoming synced model of the current user makes it me', () async {
      final localStorage = ConfigurableLocalStorage()
        ..meUser = User(id: 'me', name: 'Old');
      final r = withMe(localStorage, localStorage.meUser!);
      r.syncListeners[r.defaultSyncSubscriber]!(
        'me',
        User(id: 'me', name: 'From remote'),
      );
      await Future<void>.delayed(Duration.zero);
      expect(r.me.name, 'From remote');
    });

    test('saving the cached me itself keeps identity and settings', () async {
      final localStorage = ConfigurableLocalStorage()
        ..meUser = User(id: 'me', name: 'Old');
      final r = withMe(localStorage, localStorage.meUser!);
      final before = r.me;
      before.settings['marker'] = 'kept';
      await r.saveModel(before);
      expect(identical(r.me, before), isTrue);
      await r.saveModel(before.copyWith(name: 'New'));
      expect(r.me.name, 'New');
      // Настройки/секреты не сериализуются с моделью - переносятся из кеша
      expect(r.me.settings['marker'], 'kept');
    });

    test('adopt carries secrets and the typed-in secret', () async {
      // Из User.secret выводится пароль при подключении хранилища по
      // приглашению (invitations.dart: scrypt(me.secret)) - потерять его
      // значит вывести пароль из пустой строки.
      final localStorage = ConfigurableLocalStorage()
        ..meUser = User(id: 'me', name: 'Old');
      final r = withMe(localStorage, localStorage.meUser!);
      r.me.secrets['remote_storages.rs.hashed_password'] = 'pw';
      r.me.secret = 'typed-secret';
      await r.saveModel(r.me.copyWith(name: 'New'));
      expect(r.me.name, 'New');
      expect(r.me.secrets['remote_storages.rs.hashed_password'], 'pw');
      expect(r.me.secret, 'typed-secret');
    });

    test('read-back does not roll the cache back while a newer me write is pending', () async {
      // Эхо с remote более раннего состояния не должно затирать сохраненную
      // правку, которая еще ждет отправки (иначе me.linkTo в этом окне
      // откатил бы правку - тот же симптом, что чинит adopt).
      final localStorage = ConfigurableLocalStorage()
        ..meUser = User(id: 'me', name: 'Old');
      final r = withMe(localStorage, localStorage.meUser!);
      await r.saveModel(r.me.copyWith(name: 'New'));
      r.syncListeners[r.defaultSyncSubscriber]!(
        'me',
        User(id: 'me', name: 'Old'),
      );
      await Future<void>.delayed(Duration.zero);
      expect(r.me.name, 'New');
    });

    test('other users saved or synced do not touch me', () async {
      final localStorage = ConfigurableLocalStorage()
        ..meUser = User(id: 'me', name: 'Old');
      final r = withMe(localStorage, localStorage.meUser!);
      await r.saveModel(User(id: 'someone-else', name: 'X'));
      r.syncListeners[r.defaultSyncSubscriber]!(
        'someone-else',
        User(id: 'someone-else', name: 'Y'),
      );
      await Future<void>.delayed(Duration.zero);
      expect(r.me.name, 'Old');
    });
  });

  group('Repository createUserRemoteStorages', () {
    test('throws when local user is not initialized', () async {
      final localStorage =
          ConfigurableLocalStorage(); // no meUser -> myId is null
      final r = Repository(localStorage: localStorage, remoteStorages: {});
      expect(() => r.createUserRemoteStorages('secret'), throwsException);
    });

    test('derives and stores a new password when none exists', () async {
      final user = User(id: 'me', name: 'me');
      user.settings = {
        'remote_storages': {
          'MockStorage': {'instance': 'inst1'},
        },
      };
      user.secrets = {
        'remote_storages': {'MockStorage': <String, dynamic>{}},
      };
      final localStorage = ConfigurableLocalStorage()..meUser = user;
      final tracking = TrackingRemoteStorage();
      final r = Repository(
        localStorage: localStorage,
        remoteStorages: {'MockStorage': tracking},
      );

      final success = await r.createUserRemoteStorages('mysecret');

      expect(success, true);
      expect(tracking.createLogin, 'me');
      expect(tracking.createPassword, isNotNull);
      expect(
        user.secrets.getDeep('remote_storages.MockStorage.hashed_password'),
        tracking.createPassword,
      );
    });

    test('throws when secret is not provided and no password exists', () async {
      final user = User(id: 'me', name: 'me');
      user.secrets = {
        'remote_storages': {'MockStorage': <String, dynamic>{}},
      };
      final localStorage = ConfigurableLocalStorage()..meUser = user;
      final r = Repository(
        localStorage: localStorage,
        remoteStorages: {'MockStorage': TrackingRemoteStorage()},
      );
      expect(r.createUserRemoteStorages(null), throwsException);
    });

    test('reuses existing password and reports failure when createUserAndAuth throws', () async {
      final user = User(id: 'me', name: 'me');
      user.secrets = {
        'remote_storages': {
          'MockStorage': {'hashed_password': 'existingpw'},
        },
      };
      final localStorage = ConfigurableLocalStorage()..meUser = user;
      final tracking = TrackingRemoteStorage()..throwOnCreate = true;
      final r = Repository(
        localStorage: localStorage,
        remoteStorages: {'MockStorage': tracking},
      );

      final success = await r.createUserRemoteStorages(null);

      expect(success, false);
    });

    // set me и createUserRemoteStorages писали модель только локально: на
    // сервере пользователь появлялся лишь после первого изменения (правка
    // профиля, linkTo) - контакты и домены не видели нового пользователя.
    test('queues the user model for sync once the account exists', () async {
      final user = User(id: 'me', name: 'me');
      user.settings = {'remote_storages': {'MockStorage': {'instance': 'inst1'}}};
      user.secrets = {'remote_storages': {'MockStorage': {'hashed_password': 'pw'}}};
      final localStorage = ConfigurableLocalStorage()..meUser = user;
      final tracking = TrackingRemoteStorage();
      final r = Repository(localStorage: localStorage, remoteStorages: {'MockStorage': tracking});

      final success = await r.createUserRemoteStorages(null);

      expect(success, isTrue);
      expect(r.outgoingChanges.where((m) => m is User && m.id == 'me').length, 1);
      expect(r.reconcilePendingForTest, isTrue);
    });

    test('still queues the user model and does not throw when account creation fails offline', () async {
      // Первый логин офлайн: регистрация падает по сети, пароль уже сохранён.
      // Раньше исключение рвало настройку логина, и модель пользователя
      // не попадала в очередь до перезапуска.
      final user = User(id: 'me', name: 'me');
      user.settings = {'remote_storages': {'MockStorage': {'instance': 'inst1'}}};
      final localStorage = ConfigurableLocalStorage()..meUser = user;
      final tracking = TrackingRemoteStorage()..throwOnCreate = true;
      final r = Repository(localStorage: localStorage, remoteStorages: {'MockStorage': tracking});

      final success = await r.createUserRemoteStorages('mysecret');

      expect(success, isFalse);
      expect(r.outgoingChanges.where((m) => m is User && m.id == 'me').length, 1);
    });
  });

  group('Repository tryLogin', () {
    test('succeeds and authenticates the configured storage', () async {
      final localStorage = ConfigurableLocalStorage();
      final tracking = TrackingRemoteStorage();
      final r = TestRepository(
        localStorage: localStorage,
        testStorage: tracking,
      );

      final success = await r.tryLogin('user123', 'mysecret');

      expect(success, true);
      expect(tracking.initInstance, 'closers-cd24f');
      expect(tracking.authLogin, 'user123');
      expect(tracking.authPassword, isNotNull);
      expect(tracking.authPassword, isNotEmpty);
    });

    test('returns false when remote storage init fails', () async {
      final localStorage = ConfigurableLocalStorage();
      final tracking = TrackingRemoteStorage()..initResult = false;
      final r = TestRepository(
        localStorage: localStorage,
        testStorage: tracking,
      );

      final success = await r.tryLogin('user123', 'mysecret');

      expect(success, false);
      expect(
        tracking.authLogin,
        'user123',
      ); // auth is still attempted after a failed init
    });

    test('returns false when remote storage auth fails', () async {
      final localStorage = ConfigurableLocalStorage();
      final tracking = TrackingRemoteStorage()..authResult = false;
      final r = TestRepository(
        localStorage: localStorage,
        testStorage: tracking,
      );

      final success = await r.tryLogin('user123', 'mysecret');

      expect(success, false);
      expect(tracking.initInstance, 'closers-cd24f');
    });

    test('returns false instead of throwing when storage init throws', () async {
      // Реальный случай (свежее устройство): Firebase.app(instance) кидал
      // no-app, исключение не ловилось и модальное окно логина не закрывалось.
      final localStorage = ConfigurableLocalStorage();
      final tracking = TrackingRemoteStorage()..throwOnInit = true;
      final r = TestRepository(
        localStorage: localStorage,
        testStorage: tracking,
      );

      final success = await r.tryLogin('user123', 'mysecret');

      expect(success, false);
    });

    test('auto-creates the account for a locally known user on invalid credentials', () async {
      // Офлайн-созданный пользователь впервые логинится онлайн: auth()
      // отвечает invalid-credential (учетки в удаленном хранилище еще нет),
      // но пользователь известен локально - учетка создается тем же
      // выведенным из секрета паролем (self-heal офлайн-логина).
      final localStorage = ConfigurableLocalStorage()
        ..meUser = User(id: 'user123', name: 'offline user');
      final tracking = TrackingRemoteStorage()..authInvalidCredential = true;
      final r = TestRepository(
        localStorage: localStorage,
        testStorage: tracking,
      );

      final success = await r.tryLogin('user123', 'mysecret');

      expect(success, true);
      expect(tracking.authLogin, 'user123'); // auth вызывался до create
      expect(tracking.createLogin, 'user123');
      // Создание тем же выведенным из секрета паролем.
      expect(tracking.createPassword, tracking.authPassword);
      // Пароль доезжает до переавторизации хранилищ после логина.
      expect(
        r.derivedLoginPasswords['FirebaseRealtimeDatabase'],
        tracking.createPassword,
      );
    });

    test('does not auto-create an account for an unknown user id', () async {
      // Логин произвольным id+secret не должен создавать учетку в удаленном
      // хранилище: иначе любой желающий занимает чужой id (ломает e2e
      // 'negative: unknown user id is rejected').
      final tracking = TrackingRemoteStorage()..authInvalidCredential = true;
      final r = TestRepository(
        localStorage: ConfigurableLocalStorage(),
        testStorage: tracking,
      );

      final success = await r.tryLogin('no-such-user', 'whatever');

      expect(success, false);
      expect(tracking.authLogin, 'no-such-user'); // auth вызывался...
      expect(tracking.createLogin, isNull); // ...а автосоздание - нет
    });

    test('succeeds when settings reference an unknown storage type', () async {
      // Типа хранилища нет в knownRemoteStorages (настройки от другой
      // версии клиента, известны только часть типов). Раньше tryLogin
      // отвечал false - валился весь логин, хотя остальные хранилища
      // инициализируются и аутентифицируются (e2e 'blank user' падал на
      // дефолтных настройках с Appwrite/Supabase, которых нет в харнессе).
      // Ожидание: неизвестный тип пропускается, логин успешен.
      final tracking = TrackingRemoteStorage();
      final r = TestRepository(
        localStorage: ConfigurableLocalStorage(),
        testStorage: tracking,
      );
      r.loadUserSettings('user123');
      r.loginSettings!.setDeep(
        'remote_storages.StorageFromNewerBuild',
        {'instance': 'https://example.invalid'},
      );

      final success = await r.tryLogin('user123', 'mysecret');

      expect(success, true);
      // Известное хранилище подключено и аутентифицировано как обычно.
      expect(tracking.initInstance, 'closers-cd24f');
      expect(tracking.authLogin, 'user123');
    });

    test('login succeeds fully locally when storage is disabled', () async {
      // Отключенное пользователем хранилище (enabled=false) не подключается:
      // логин проходит локально, init/auth не вызываются, учетка в удаленном
      // хранилище не создается.
      final localStorage = ConfigurableLocalStorage();
      final tracking = TrackingRemoteStorage();
      final r = TestRepository(
        localStorage: localStorage,
        testStorage: tracking,
      );
      r.loadUserSettings('user123');
      // Выключаем то, что есть в настройках (дефолт содержит не все известные
      // типы; несконфигурированный toggle отвечает false - и не нужен).
      final configuredTypes =
          (r.loginSettings!.getDeep('remote_storages') as Map)
              .keys
              .cast<String>()
              .toList();
      for (final storageType in configuredTypes) {
        expect(
          await r.setLoginRemoteStorageEnabled(
            'user123',
            storageType,
            enabled: false,
          ),
          isTrue,
        );
      }

      final success = await r.tryLogin('user123', 'mysecret');

      expect(success, true);
      expect(r.connectedStorages, isEmpty);
      expect(tracking.initInstance, null);
      expect(tracking.authLogin, null);
      expect(tracking.createLogin, null);
    });

    test('succeeds when a known storage is enabled but unconfigured (init returns false)', () async {
      // Сборка без конфигурации хранилища (нет dart-define/ключа): init
      // отвечает false по причине «нет конфигурации» (initUnconfigured), а не
      // ошибки сети/кредов. Хранилище недоступно в этой сборке - пропускается,
      // и логин успешен (прод-баг #117: дефолтные настройки включают Appwrite,
      // CI-сборки без APPWRITE_PROJECT_ID получали success=false - вход
      // существующего пользователя валился молча). Остальные хранилища
      // инициализируются и аутентифицируются как обычно.
      final appwrite = TrackingRemoteStorage()
        ..initResult = false
        ..initUnconfiguredResult = true;
      final tracking = TrackingRemoteStorage();
      final r = TestRepository(
        localStorage: ConfigurableLocalStorage(),
        testStorage: tracking,
        appwriteStorage: appwrite,
      );
      r.loadUserSettings('user123');
      // Appwrite включен (enabled по умолчанию) и настроен в настройках
      // пользователя - сборка лишь не знает его APPWRITE_PROJECT_ID.
      r.loginSettings!.setDeep('remote_storages.Appwrite', {
        'instance': 'https://fra.cloud.appwrite.io/v1',
      });

      final success = await r.tryLogin('user123', 'mysecret');

      expect(success, true);
      // init вызван (хранилище включено и настроено), но без конфигурации
      // сборки оно не аутентифицируется и выбрасывается из сессии.
      expect(appwrite.initInstance, 'https://fra.cloud.appwrite.io/v1');
      expect(appwrite.authLogin, isNull);
      expect(appwrite.createLogin, isNull);
      expect(r.connectedStorages['Appwrite'], isNull);
      // Рабочее хранилище проходит логин как обычно.
      expect(tracking.initInstance, 'closers-cd24f');
      expect(tracking.authLogin, 'user123');
    });

    test(
      'existing-user login initializes storages and returns the user',
      () async {
        // Свежее устройство: локального пользователя нет, remoteStorages пусты;
        // данные пользователя есть в удаленном хранилище.
        final localStorage = ConfigurableLocalStorage();
        final tracking = TrackingRemoteStorage();
        final storedUser = User(id: 'user123', name: 'remote user');
        tracking.remoteModels['user123'] = storedUser;
        final r = TestRepository(
          localStorage: localStorage,
          testStorage: tracking,
        );
        expect(r.connectedStorages, isEmpty);

        final success = await r.tryLogin('user123', 'mysecret');

        expect(success, true);
        expect(r.connectedStorages, isNotEmpty); // tryLogin подключил хранилище
        final restored = await r.getModelNow<User>('user123');
        expect(restored, isNotNull);
        expect(restored!.name, 'remote user');
      },
    );
  });

  group('Repository setLoginRemoteStorageEnabled', () {
    test(
      'disabling keeps credentials but removes storage from the session',
      () async {
        final localStorage = ConfigurableLocalStorage();
        final tracking = TrackingRemoteStorage();
        final r = TestRepository(
          localStorage: localStorage,
          testStorage: tracking,
        );

        expect(
          await r.setLoginRemoteStorageEnabled(
            'user123',
            'FirebaseRealtimeDatabase',
            enabled: false,
          ),
          isTrue,
        );

        // Креды в настройках сохранены, флаг записан, сессия хранилище забыла.
        expect(
          r.loginSettings!.getDeep(
            'remote_storages.FirebaseRealtimeDatabase.instance',
          ),
          'closers-cd24f',
        );
        expect(
          Repository.isRemoteStorageEnabled(
            r.loginSettings!,
            'FirebaseRealtimeDatabase',
          ),
          isFalse,
        );
        expect(r.connectedStorages, isEmpty);
      },
    );

    test(
      're-enabling restores storage into the session and keeps credentials',
      () async {
        final localStorage = ConfigurableLocalStorage();
        final tracking = TrackingRemoteStorage();
        final r = TestRepository(
          localStorage: localStorage,
          testStorage: tracking,
        );
        await r.setLoginRemoteStorageEnabled(
          'user123',
          'FirebaseRealtimeDatabase',
          enabled: false,
        );

        expect(
          await r.setLoginRemoteStorageEnabled(
            'user123',
            'FirebaseRealtimeDatabase',
            enabled: true,
          ),
          isTrue,
        );

        expect(
          Repository.isRemoteStorageEnabled(
            r.loginSettings!,
            'FirebaseRealtimeDatabase',
          ),
          isTrue,
        );
        expect(r.connectedStorages.keys, contains('FirebaseRealtimeDatabase'));
        // tryLogin инициализирует заново включенное хранилище.
        expect(await r.tryLogin('user123', 'mysecret'), isTrue);
        expect(tracking.initInstance, 'closers-cd24f');
      },
    );

    test('rejects unknown storage type', () async {
      final r = TestRepository(
        localStorage: ConfigurableLocalStorage(),
        testStorage: TrackingRemoteStorage(),
      );

      expect(
        await r.setLoginRemoteStorageEnabled(
          'user123',
          'NoSuchStorage',
          enabled: false,
        ),
        isFalse,
      );
    });
  });

  group('Repository asyncSetMe after login', () {
    test('initializes and authenticates storages with the derived password', () async {
      final localStorage = ConfigurableLocalStorage();
      final tracking = TrackingRemoteStorage();
      final r = TestRepository(
        localStorage: localStorage,
        testStorage: tracking,
      );
      expect(await r.tryLogin('user123', 'mysecret'), isTrue);

      final user = User(id: 'user123', name: 'u');
      await r.asyncSetMe(user);

      expect(r.myId, 'user123');
      expect(tracking.initInstance, 'closers-cd24f');
      // Пароль, выведенный tryLogin из секрета, доезжает до authRemoteStorages
      expect(tracking.authLogin, 'user123');
      expect(tracking.authPassword, isNotNull);
      // и сохраняется в secrets пользователя (в памяти сессии)
      expect(
        user.secrets.getDeep(
          'remote_storages.FirebaseRealtimeDatabase.hashed_password',
        ),
        isNotNull,
      );
    });
  });

  group('Repository me store/read race', () {
    test('me getter works immediately after set me', () async {
      final localStorage = ConfigurableLocalStorage();
      final r = Repository(localStorage: localStorage, remoteStorages: {});
      final user = User(id: 'race-user', name: 'race');

      r.me = user;

      // storeItem еще не обязан завершиться, а me уже должен работать
      expect(r.me.id, 'race-user');
      expect(r.me.name, 'race');
    });

    test('logout (myId = null) clears the cached me', () async {
      final localStorage = ConfigurableLocalStorage();
      final r = Repository(localStorage: localStorage, remoteStorages: {});
      r.me = User(id: 'race-user', name: 'race');
      expect(r.me.id, 'race-user');

      r.myId = null;

      expect(() => r.me, throwsStateError);
    });
  });

  group('Repository', () {


    test('syncWithRemoteStorage: registryId встаёт на ОТПРАВЛЯЕМЫЙ экземплял '
        'контейнера', () async {
      // Хранилище на каждое чтение отдаёт новый экземпляр (как Isar), а в
      // очереди первым стоит ребёнок: синк находит реестр через СВОЙ
      // экземпляр родителя из хранилища, а в remote должен уйти id на
      // экземпляре из очереди - иначе контейнер едет с пустым registryId,
      // правила RTDB отвергают батч, и синк зацикливается.
      final localStorage = _FreshReadLocalStorage();
      final remoteStorage = MockRemoteStorage();
      final r = Repository(
          localStorage: localStorage, remoteStorages: {'rs': remoteStorage});
      final user = User(name: 'test_user');
      final list = TaskList(id: 'list-1', title: 'Дела')
        ..parents[user.id] = 'User';
      final queuedUser = user.copyWith(); // не тот экземпляр, что в хранилище
      localStorage.lastModels[user.id] = user.copyWith();
      // Строк реестра локально ещё нет: контейнер синхронизируется впервые.

      await r.syncWithRemoteStorage({list.id: list, user.id: queuedUser});

      final sent = remoteStorage.lastModels[user.id] as User?;
      expect(sent, isNotNull);
      expect(sent!.registryId, isNotEmpty);
      // Id - тот самый реестр, что едет в этом же батче.
      expect(remoteStorage.lastRegistries.keys, contains(sent.registryId));
      expect(localStorage.lastRegistries.keys, contains(sent.registryId));
    });


    test('syncWithRemoteStorage: контейнер с известным registryId не получает '
        'вторую цепочку', () async {
      // Домен/пользователь приехал с удалённого (в JSON уже есть id
      // реестра), но строк реестра локально ещё нет. Новым реестром синк
      // молча создал бы вторую цепочку: батч согласован, правила его
      // принимают, а другие устройства смотрят старую цепочку и перестают
      // видеть транзакции этого.
      final localStorage = _FreshReadLocalStorage();
      final remoteStorage = MockRemoteStorage();
      final r = Repository(
          localStorage: localStorage, remoteStorages: {'rs': remoteStorage});
      final user = User(name: 'test_user');
      final known = user.copyWith()..registryId = 'registry-from-remote';
      localStorage.lastModels[user.id] = known.copyWith();

      await r.syncWithRemoteStorage({user.id: known.copyWith()});

      expect(remoteStorage.lastRegistries.keys, ['registry-from-remote']);
      expect(
          (remoteStorage.lastModels[user.id] as User?)?.registryId,
          'registry-from-remote');
    });

    test('syncWithRemoteStorage simple', () async {
      final localStorage = MockLocalStorage();
      final remoteStorage = MockRemoteStorage();
      final r = Repository(
        localStorage: localStorage,
        remoteStorages: {'rs': remoteStorage},
      );
      final user = User(name: 'test_user');
      await r.syncWithRemoteStorage({user.id: user});
      expect(localStorage.lastItems.length, 2);
      expect(
        localStorage.lastRegistries[user.registryId]?.lastTransaction?.changes
            .contains(user.id),
        true,
      );
      expect(remoteStorage.lastItems.length, 2);
      expect(
        remoteStorage.lastRegistries[user.registryId]?.lastTransaction?.changes
            .contains(user.id),
        true,
      );
      // Успешная транзакция должна вычистить обработанный хвост истории
      expect(localStorage.clearHistoryQueueHeadCallCount, 1);
    });

    test('syncWithRemoteStorage re-simple', () async {
      final localStorage = MockLocalStorage();
      final remoteStorage = MockRemoteStorage();
      final r = Repository(
        localStorage: localStorage,
        remoteStorages: {'rs': remoteStorage},
      );
      final user = User(name: 'test_user');
      await r.syncWithRemoteStorage({user.id: user});
      expect(
        localStorage.lastRegistries[user.registryId]?.lastTransactionIndex,
        0,
      );
      expect(
        remoteStorage.lastRegistries[user.registryId]?.lastTransactionIndex,
        0,
      );
      await r.syncWithRemoteStorage({user.id: user});
      expect(
        localStorage.lastRegistries[user.registryId]?.lastTransactionIndex,
        1,
      );
      expect(
        remoteStorage.lastRegistries[user.registryId]?.lastTransactionIndex,
        1,
      );
    });

    test('syncWithRemoteStorage collision', () async {
      final localStorage = MockLocalStorage();
      final remoteStorage = MockRemoteStorage();
      final r = Repository(
        localStorage: localStorage,
        remoteStorages: {'rs': remoteStorage},
      );
      final user = User(name: 'test_user');
      await r.syncWithRemoteStorage({user.id: user});
      remoteStorage.externalChange({user.id: user});
      expect(
        localStorage.lastRegistries[user.registryId]?.lastTransactionIndex,
        0,
      );
      expect(
        remoteStorage.lastRegistries[user.registryId]?.lastTransactionIndex,
        1,
      );
      await r.syncWithRemoteStorage({user.id: user});
      expect(
        localStorage.lastRegistries[user.registryId]?.lastTransactionIndex,
        2,
      );
      expect(
        remoteStorage.lastRegistries[user.registryId]?.lastTransactionIndex,
        2,
      );
    });

    test('syncWithRemoteStorage no changes', () async {
      final localStorage = MockLocalStorage();
      final remoteStorage = MockRemoteStorage();
      final r = Repository(
        localStorage: localStorage,
        remoteStorages: {'rs': remoteStorage},
      );
      await r.syncWithRemoteStorage({});
      expect(localStorage.lastRegistries.length, 0);
      expect(remoteStorage.lastRegistries.length, 0);
    });

    test('syncWithRemoteStorage rebase', () async {
      final localStorage = MockLocalStorage();
      final remoteStorage = MockRemoteStorage();
      final r = Repository(
        localStorage: localStorage,
        remoteStorages: {'rs': remoteStorage},
      );
      var user = User(name: 'test_user', domainsIds: ['domain1']);
      await r.syncWithRemoteStorage({user.id: user});
      user = user.copyWith(
        name: 'test_user_2',
        domainsIds: [...user.domainsIds, 'domain2'],
      );
      remoteStorage.externalChange({user.id: user});
      user = user.copyWith(domainsIds: ['domain3']);
      await r.syncWithRemoteStorage({user.id: user});
      expect((remoteStorage.lastModels[user.id] as User?)?.name, 'test_user_2');
      expect(
        (remoteStorage.lastModels[user.id] as User?)?.domainsIds.contains(
          'domain1',
        ),
        true,
      );
      expect(
        (remoteStorage.lastModels[user.id] as User?)?.domainsIds.contains(
          'domain2',
        ),
        true,
      );
      expect(
        (remoteStorage.lastModels[user.id] as User?)?.domainsIds.contains(
          'domain3',
        ),
        true,
      );
    });

    test('syncWithRemoteStorage rebase with conflict', () async {
      final localStorage = MockLocalStorage();
      final remoteStorage = MockRemoteStorage();
      final r = Repository(
        localStorage: localStorage,
        remoteStorages: {'rs': remoteStorage},
      );
      User? localConflictUser;
      User? remoteConflictUser;
      final listenerId = r.addSyncListener(
        (id, syncedItem) => print(syncedItem),
        (localChanges, remoteChanges) {
          if (localChanges.isNotEmpty && remoteChanges.isNotEmpty) {
            localConflictUser = localChanges.values.first as User?;
            remoteConflictUser = remoteChanges.values.first as User?;
          }
        },
      );
      final user1 = User(name: 'test_user');
      r.subscribeToSync(user1.id, listenerId);
      await r.syncWithRemoteStorage({user1.id: user1});
      final user2 = user1.copyWith(name: 'test_user_2');
      remoteStorage.externalChange({user2.id: user2});
      final user3 = user1.copyWith(name: 'test_user_3');
      await r.syncWithRemoteStorage({user3.id: user3});
      expect(
        (localStorage.lastModels[user1.id] as User?)?.name,
        'test_user',
      ); // the local changes have been cancelled
      expect(
        (remoteStorage.lastModels[user1.id] as User?)?.name,
        'test_user_2',
      );
      expect(localConflictUser?.name, 'test_user_3');
      expect(remoteConflictUser?.name, 'test_user_2');
      // Конфликт слияния тоже должен вычищать обработанный хвост истории, а не копить его
      expect(
        localStorage.clearHistoryQueueHeadCallCount,
        2,
      ); // первый успешный sync + конфликтующий sync
    });

    test('syncWithRemoteStorage access denied', () async {
      final localStorage = MockLocalStorage();
      final remoteStorage = DenyingRemoteStorage();
      final r = Repository(
        localStorage: localStorage,
        remoteStorages: {'rs': remoteStorage},
      );

      Map<String, dynamic>? deniedItemsForSubscriber;
      final subscriberId = r.addSyncListener(
        (id, syncedItem) => print(syncedItem),
        (localChanges, remoteChanges) {},
        (items) {
          deniedItemsForSubscriber = items;
        },
      );
      // Слушатель, не подписанный на изменяемую модель, не должен получать колбэк
      Map<String, dynamic>? deniedItemsForUnrelatedSubscriber;
      r.addSyncListener(
        (id, syncedItem) => print(syncedItem),
        (localChanges, remoteChanges) {},
        (items) {
          deniedItemsForUnrelatedSubscriber = items;
        },
      );

      var user = User(name: 'test_user');
      r.subscribeToSync(user.id, subscriberId);
      await r.syncWithRemoteStorage({user.id: user});
      expect(deniedItemsForSubscriber, null);
      expect(deniedItemsForUnrelatedSubscriber, null);
      expect(
        localStorage.clearHistoryQueueHeadCallCount,
        1,
      ); // первый успешный sync

      remoteStorage.deny = true;
      user = user.copyWith(name: 'test_user_2');
      final result = await r.syncWithRemoteStorage({user.id: user});

      expect(result, 0);
      expect(deniedItemsForSubscriber, isNotNull);
      expect(deniedItemsForSubscriber?.containsKey(user.id), true);
      expect(
        (deniedItemsForSubscriber?[user.id] as User?)?.name,
        'test_user_2',
      );
      // Не подписанный слушатель не должен быть оповещен
      expect(deniedItemsForUnrelatedSubscriber, null);
      // Локальные изменения должны быть откачены, так как запись была отклонена
      expect((localStorage.lastModels[user.id] as User?)?.name, 'test_user');
      // Отказ в доступе тоже должен вычищать обработанный хвост истории, а не копить его
      expect(localStorage.clearHistoryQueueHeadCallCount, 2);
    });
  });
  group('Timer postpone restarts countdown', () {
    test('postpone restarts the countdown from zero', () async {
      var doneCalls = 0;
      final t = Timer(() => doneCalls++);
      final sw = Stopwatch()..start();
      t.start(2, 1);
      // Активное действие пользователя через ~0.5s: postpone перезапускает
      // отсчет, done должен приехать ~2s ПОСЛЕ postpone, а не после start.
      await Future.delayed(const Duration(milliseconds: 500));
      final elapsedAtPostpone = sw.elapsedMilliseconds;
      t.postpone();
      // Ждем до 4.5s от старта с запасом: если бы postpone НЕ перезапускал,
      // done пришел бы ~2s от старта (раньше 3s); при перезапуске - ~2.5s
      // от старта (+ допуски на планировщик).
      while (doneCalls == 0 && sw.elapsedMilliseconds < 4500) {
        await Future.delayed(const Duration(milliseconds: 50));
      }
      final total = sw.elapsedMilliseconds;
      final sincePostpone = total - elapsedAtPostpone;
      expect(doneCalls, 1);
      // done сработал ~2s ПОСЛЕ postpone (а не через оставшиеся ~1.5s от
      // исходного отсчета): отсчет был перезапущен postpone.
      expect(sincePostpone, greaterThan(1800));
      // Но не слишком поздно: отсчет идет ~2s после postpone с допуском.
      expect(sincePostpone, lessThan(3500));
      expect(t.lastActualtime, 2);
    });
  });

  group('Timer sync error resilience', () {
    test(
      'a sync error does not kill the timer: repeated sync cycles survive',
      () async {
        final localStorage = MockLocalStorage();
        final remote = ThrowingSaveRemoteStorage();
        final r = Repository(
          localStorage: localStorage,
          remoteStorages: {'rs': remote},
        );
        final user = User(id: 'me', name: 'me');
        // Постановка в очередь без немедленной синхронизации - как в local-first потоке.
        await r.saveModel(user, null, false);
        expect(r.outgoingChanges, isNotEmpty);
        // Ошибка сохранения в удаленном хранилище не должна вылетать наружу
        // (иначе подписка таймера умирает по cancelOnError и sync больше не
        // запускается до конца сессии).
        await r.runSyncForTest();
        // Таймер "жив": следующий цикл запускается и завершается (мьютекс
        // освобожден, исключение не накопилось).
        await r.runSyncForTest();
        // Незасинхронизированные изменения остаются в очереди для следующего цикла.
        expect(r.outgoingChanges, isNotEmpty);
      },
    );
  });

  group('Repository network wake', () {
    test(
      'event on injected systemWake kicks offline transports and a sync cycle delivers the queue',
      () async {
        final localStorage = MockLocalStorage();
        // Транспорт «спит» (собственный трекер сети SDK не заметил возврат
        // сети, .info/connected молчит): системный сигнал обязан кикнуть
        // его goOnline.
        final remote =
            UnavailableRemoteStorage()
              ..connected = false
              ..unavailable = true;
        final wake = StreamController<void>();
        final r = Repository(
          localStorage: localStorage,
          remoteStorages: {'rs': remote},
          systemWake: wake.stream,
        );
        await r.init();
        await r.saveModel(User(id: 'me', name: 'me'), null, false);
        // Логин сам кикает незасоединённые транспорты (wakeRemoteStorages
        // в authRemoteStorages: соединение, закрытое SDK за простой, само
        // не оживает). Тестируем именно системный сигнал - сбрасываем
        // счётчик после init.
        remote.goOnlineCalls = 0;
        expect(remote.goOnlineCalls, 0);
        wake.add(null);
        await _waitFor(
          () => remote.goOnlineCalls > 0,
          because: 'wake kicks the offline transport',
        );
        // SDK «переустановил соединение» - буденный wake-ом цикл синка
        // подтверждает запись сервером.
        remote
          ..connected = true
          ..unavailable = false;
        wake.add(null);
        await _waitFor(
          () => remote.lastModels.containsKey('me'),
          because: 'wake runs a sync cycle that delivers the queued model',
          timeout: 9000,
        );
        await wake.close();
      },
    );

    test('offline deferral retries with backoff 5, then 10', () async {
      final remote = UnavailableRemoteStorage()..unavailable = true;
      final r = Repository(
        localStorage: MockLocalStorage(),
        remoteStorages: {'rs': remote},
      );
      await r.saveModel(User(id: 'me', name: 'me'), null, false);
      // Первый цикл: saveItems не подтверждён сервером (offline) -> ретрай
      // через 5 с (бэкофф с начала).
      await r.runSyncForTest();
      expect(r.lastOfflineBackoff, 5);
      // Ретрай-цикл: снова offline -> бэкофф растёт до 10 с.
      await r.runSyncForTest();
      expect(r.lastOfflineBackoff, 10);
    });

    test('a server-confirmed cycle resets the offline backoff', () async {
      final remote = UnavailableRemoteStorage()..unavailable = true;
      final r = Repository(
        localStorage: MockLocalStorage(),
        remoteStorages: {'rs': remote},
      );
      await r.saveModel(User(id: 'me', name: 'me'), null, false);
      await r.runSyncForTest();
      await r.runSyncForTest();
      expect(r.lastOfflineBackoff, 10); // бэкофф рос: 5 -> 10
      // Цикл подтверждён сервером - счётчик бэкоффа с начала.
      remote.unavailable = false;
      await r.runSyncForTest();
      expect(remote.lastModels.containsKey('me'), true);
      // Следующий offline-ретрай снова 5, а не 20 (без сброса счётчик
      // продолжился бы с третьей ступени).
      remote.unavailable = true;
      await r.saveModel(User(id: 'me', name: 'me3'), null, false);
      await r.runSyncForTest();
      expect(r.lastOfflineBackoff, 5);
    });
  });

  group('Repository full sync scenario', () {
    // Полный сценарий локальной работы с синхронизацией на реальном IsarStorage:
    // A) базовая синхронизация домена; B) правки во время синхронизации встают
    // в очередь и доезжают только следующим циклом (правки НЕ теряются);
    // D) отказ в доступе -> accessDenied-колбэк, откат локальных правок,
    // восстановление после снятия флага; C) неразрешимая коллизия слияния ->
    // mergeConflict-колбэк. Порядок D перед C: после merge-конфликта локальная
    // база откатывается к remote-версии, и последующая правка без пул-обновления
    // (реестровые подписки в тесте неактивны) ушла бы в конфликт вместо deny.
    late IsarStorage storage;

    // Уникальный temp-каталог на группу: local_database_test.dart гоняется
    // параллельно в изоляте того же процесса, и общий путь ('.' ->
    // default.isar) даёт гонку открытия/удаления БД между изолятами ->
    // MDBX_CORRUPTED на open и null вместо данных дальше (CI 21.12).
    late Directory isarDir;

    Future<IsarStorage> freshStorage() async {
      try {
        storage.isar.close(deleteFromDisk: true);
      } catch (_) {}
      final fresh = IsarStorage();
      await fresh.init();
      storage = fresh; // tearDownAll закрывает актуальный инстанс
      return fresh;
    }

    setUpAll(() async {
      isarDir = await Directory.systemTemp.createTemp('kinnee_repo_test');
      TestWidgetsFlutterBinding.ensureInitialized();
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(
            const MethodChannel('plugins.flutter.io/path_provider'),
            (MethodCall methodCall) async {
              if (methodCall.method == 'getApplicationDocumentsDirectory') {
                return isarDir.path;
              }
              return null;
            },
          );
      // https://github.com/ahmtydn/isar_plus/releases?q=1.2.6&expanded=true
      if (Platform.isWindows)
        await Isar.initialize('test/isar_windows_x64.dll');
      if (Platform.isLinux) await Isar.initialize('test/libisar_linux_x64.so');
      if (Platform.isMacOS) await Isar.initialize('test/libisar_macos.dylib');
      storage = IsarStorage();
      await storage.init();
    });

    tearDownAll(() async {
      // close() синхронный (возвращает bool), см. isar_plus 1.2.6.
      storage.isar.close(deleteFromDisk: true);
      isarDir.deleteSync(recursive: true);
    });

    Future<void> waitFor(
      bool Function() condition, {
      String because = 'condition',
    }) async {
      final sw = Stopwatch()..start();
      while (!condition() && sw.elapsedMilliseconds < 10000) {
        await Future.delayed(const Duration(milliseconds: 10));
      }
      expect(condition(), isTrue, reason: 'Timed out waiting: $because');
    }

    test('edits made during a sync stay queued and sync after it completes; conflict and access denied callbacks fire', () async {
      final localStorage = await freshStorage();
      final remote = GatedRemoteStorage();
      final r = Repository(
        localStorage: localStorage,
        remoteStorages: {'rs': remote},
      );
      // Без init() таймера нет (late == true): saveModel(immediate: true)
      // синхронизирует напрямую, immediate: false - только очередь,
      // а runSyncForTest() запускает цикл вручную.
      r.me = User(id: 'me', name: 'me');

      // set me подписывает 'me' на дефолтного слушателя; снимаем эту подписку,
      // чтобы колбэки получал только адресный слушатель task1.
      r.removeSyncListener(r.defaultSyncSubscriber);

      final localConflicts = <Map<String, Model>>[];
      final remoteConflicts = <Map<String, Model>>[];
      final accessDenied = <Map<String, dynamic>>[];
      final listenerId = r.addSyncListener(
        (id, syncedItem) {},
        (localChanges, remoteChanges) {
          localConflicts.add(localChanges);
          remoteConflicts.add(remoteChanges);
        },
        (items) {
          accessDenied.add(items);
        },
      );

      // Фаза A: базовая синхронизация домена и задачи.
      final domain = Domain(
        id: 'domain1',
        title: 'Domain 1',
        originatorId: 'me',
      );
      final task = Task(id: 'task1', title: 'Task 1', originatorId: 'me');
      // Родитель задачи - домен: у задачи children=[domain1], у домена
      // parents=[task1] - _getParent идет по parents вверх до домена.
      task.link(from: domain);
      domain.link(to: task);
      // task3 создается заранее и удаляется во время синхронизации (фаза B).
      final task3 = Task(id: 'task3', title: 'Task 3', originatorId: 'me');
      task3.link(from: domain);
      domain.link(to: task3);
      r.me.domainsIds.add('domain1');
      // Немедленная отправка не должна блокировать UI (local-first).
      // Базовые модели едут без подписки на колбэки (subscriberId null);
      // task1 подписана на адресного слушателя - только его колбэки и ловим.
      await r.saveModels([r.me, domain, task3], null, true);
      await r.saveModel(task, listenerId, true);
      expect((remote.lastModels['task1'] as Task?)?.title, 'Task 1');
      expect((remote.lastModels['task3'] as Task?)?.title, 'Task 3');
      expect(r.outgoingChanges, isEmpty);
      expect(r.outgoingDeletes, isEmpty);

      // Фаза B: правка задачи начинает синхронизироваться и застревает на
      // шлюзе - очередь непуста, второй правки в remote еще нет.
      remote.closeGate();
      final syncDone = Completer<void>();
      // Правка в очередь, sync стартует и застревает: не ждем его (saveModel
      // с immediate дожидался бы синхронизации - в тесте без init() это
      // дедлок на шлюзе).
      await r.saveModel(
        (remote.lastModels['task1'] as Task).copyWith(title: 'Task 1 v2'),
        listenerId,
      );
      unawaited(r.runSyncForTest().whenComplete(syncDone.complete));
      await waitFor(
        () => remote.saveItemsCalls.any(
          (batch) => (batch['task1'] as Task?)?.title == 'Task 1 v2',
        ),
        because: 'first edit sync reached the gate',
      );
      // Правка в полете: она еще в очереди (очистка после отправки).
      expect(r.outgoingChanges, hasLength(1));
      expect(syncDone.isCompleted, false); // sync еще в полете

      // Следующие правки во время синхронизации: новая модель и удаление.
      final task2 = Task(id: 'task2', title: 'Task 2', originatorId: 'me');
      task2.link(from: domain);
      domain.link(to: task2);
      await r.saveModel(task2, listenerId);
      expect(r.outgoingChanges, isNotEmpty); // правки ждут окончания sync
      expect(remote.lastModels['task2'], isNull); // и еще не уехали в remote
      r.deleteModel(task3);
      expect(r.outgoingDeletes, isNotEmpty);
      // Открываем шлюз: застрявшая пачка дотекает, правки из очереди остаются.
      remote.openGate();
      await syncDone.future; // sync с застрявшей правкой завершается
      // Застрявший цикл увозит только свой снапшот (правку task1): правки,
      // добавленные во время синхронизации, остаются в очереди.
      expect(r.outgoingChanges, hasLength(1)); // только task2
      expect(remote.lastModels['task2'], isNull); // task2 еще не уехал
      expect(remote.deleteItemsCalls, isEmpty); // удаление task3 еще не уехало
      expect(remote.lastModels['task3'], isNotNull); // task3 еще не удален

      // Следующий цикл: правки из очереди и удаления доезжают до remote.
      await r.runSyncForTest();
      expect(r.outgoingChanges, isEmpty);
      expect(r.outgoingDeletes, isEmpty);
      expect((remote.lastModels['task2'] as Task?)?.title, 'Task 2');
      expect(remote.deleteItemsCalls, hasLength(1));
      expect(remote.deleteItemsCalls.last.containsKey('task3'), isTrue);
      expect(remote.lastModels['task3'], isNull); // удалена в remote

      // Фаза D: пользователь исключен из домена - транспорт отвечает 403.
      remote.deny = true;
      await r.saveModel(
        (remote.lastModels['task1'] as Task).copyWith(title: 'Task 1 v3'),
        listenerId,
        true,
      );
      expect(accessDenied, hasLength(1));
      expect(accessDenied.last['task1'], isA<Task>());
      // Локальные изменения откачены к последней закоммиченной базе.
      final rolledBack = await r.getModelNow<Task>('task1');
      expect(rolledBack?.title, 'Task 1 v2');

      // Восстановление: флаг снят - та же правка проходит без конфликта.
      remote.deny = false;
      await r.saveModel(
        (await r.getModelNow<Task>('task1'))!.copyWith(title: 'Task 1 v3'),
        listenerId,
        true,
      );
      expect(accessDenied, hasLength(1));
      expect((remote.lastModels['task1'] as Task?)?.title, 'Task 1 v3');

      // Фаза C: вторая сторона меняет тот же скаляр (title) - неразрешимая
      // коллизия слияния -> mergeConflict-колбэк.
      // Чужая транзакция в реестре домена: индекс 5 в remote занят внешним
      // изменением, локальная транзакция 5 столкнется с ней.
      remote.lastRegistries[domain.registryId]!.addNewTransaction(
        Transaction.next(
          remote.lastRegistries[domain.registryId]!.lastTransaction,
          'task1',
          'changeDetails',
          'changeType',
          ['task1'],
          'path',
        ),
      );
      remote.lastModels['task1'] = (remote.lastModels['task1'] as Task)
          .copyWith(title: 'Remote edit');
      await r.saveModel(
        (remote.lastModels['task1'] as Task).copyWith(title: 'Local edit'),
        listenerId,
        true,
      );
      expect(localConflicts, hasLength(1));
      expect((localConflicts.last['task1'] as Task?)?.title, 'Local edit');
      expect((remoteConflicts.last['task1'] as Task?)?.title, 'Remote edit');
      // Локальная правка откачена к последней закоммиченной базе; у второй
      // стороны осталась ее версия.
      expect((await r.getModelNow<Task>('task1'))?.title, 'Task 1 v3');
      expect((remote.lastModels['task1'] as Task?)?.title, 'Remote edit');
    });
  });

  // Транспорт не подтвердил запись сервером (нет сети, нет аккаунта): пачка
  // и удаления остаются в очереди, локальный реестр не «подтверждается»,
  // push-интерты не публикуются. Проглоченная transport-ошибка раньше чистила
  // очередь - до сервера запись не доходила и повторно не отправлялась.
  group('Sync deferred by transport', () {
    test('an unavailable save keeps the batch queued and unconfirmed', () async {
      final localStorage = MockLocalStorage();
      final remote = UnavailableRemoteStorage()..unavailable = true;
      final r = Repository(localStorage: localStorage, remoteStorages: {'rs': remote});
      final notified = <List<Model>>[];
      r.addOutgoingSyncListener(notified.add);
      final user = User(id: 'me', name: 'me');
      await r.saveModel(user, null, false);
      await r.runSyncForTest();
      expect(r.outgoingChanges, hasLength(1));
      expect(localStorage.lastRegistries, isEmpty);
      expect(localStorage.clearHistoryQueueHeadCallCount, 0);
      expect(remote.lastItems, isEmpty);
      expect(notified, isEmpty);
      // Транспорт восстановился - следующий цикл отправляет и чистит очередь.
      remote.unavailable = false;
      await r.runSyncForTest();
      expect(r.outgoingChanges, isEmpty);
      expect(remote.lastRegistries[user.registryId]?.lastTransactionIndex, 0);
      expect(localStorage.lastRegistries[user.registryId]?.lastTransactionIndex, 0);
      expect(localStorage.clearHistoryQueueHeadCallCount, 1);
      expect(notified, hasLength(1));
    });

    test('an unavailable deletion stays queued and keeps the local model', () async {
      final localStorage = MockLocalStorage();
      final remote = UnavailableRemoteStorage()..unavailable = true;
      final r = Repository(localStorage: localStorage, remoteStorages: {'rs': remote});
      r.deleteModel(User(id: 'me', name: 'me'));
      await r.runSyncForTest();
      expect(r.outgoingDeletes, hasLength(1));
      expect(localStorage.deleteItemCallCount, 0);
      remote.unavailable = false;
      await r.runSyncForTest();
      expect(r.outgoingDeletes, isEmpty);
      expect(localStorage.deleteItemCallCount, 1);
    });

    test('a pending save of a deleted model does not resurrect it', () async {
      // Правка и удаление в одном окне: синк удалил бы модель и тут же
      // перезаписал ожидающей отправки правкой.
      final localStorage = MockLocalStorage();
      final remote = MockRemoteStorage();
      final r = Repository(localStorage: localStorage, remoteStorages: {'rs': remote});
      final model = User(id: 'gone', name: 'gone');
      await r.saveModel(model, null, false);
      r.deleteModel(model);
      await r.runSyncForTest();
      expect(remote.lastModels['gone'], isNull);
      expect(r.outgoingChanges, isEmpty);
      expect(r.outgoingDeletes, isEmpty);
    });
  });

  // Цикл отложен транспортом: нет аккаунта при живом соединении (неверный
  // секрет, учетка не восстанавливается). Правки остаются на устройстве, а в
  // логе на каждом цикле только «Sync deferred (not-authenticated)». Слушатель
  // узнаёт о блокировке один раз и о снятии - после подтверждённого сервером
  // цикла.
  group('Sync blocked signal', () {
    late UnavailableRemoteStorage remote;
    late Repository r;
    late List<String?> events;

    setUp(() {
      remote = UnavailableRemoteStorage()..unavailable = true;
      r = Repository(
        localStorage: MockLocalStorage(),
        remoteStorages: {'rs': remote},
      );
      events = <String?>[];
      r.addSyncBlockedListener(events.add);
    });

    test('logout clears the blocked code', () async {
      remote.code = 'not-authenticated';
      await r.saveModel(User(id: 'me', name: 'me'), null, false);
      await r.runSyncForTest();
      expect(events, ['not-authenticated']);

      r.myId = null;
      expect(r.syncBlockedCode, isNull);
      expect(events, ['not-authenticated', null]);
    });

    test('a queue emptied without confirmation clears the blocked code', () async {
      // Откат по отказу правил снимает пачку из очереди без подтверждения:
      // блокировки больше нет, и следующая должна сообщиться заново, а не
      // глушиться дедупом.
      remote.code = 'not-authenticated';
      await r.saveModel(User(id: 'me', name: 'me'), null, false);
      await r.runSyncForTest();
      expect(events, ['not-authenticated']);

      r.outgoingChanges.clear();
      await r.runSyncForTest();
      expect(events, ['not-authenticated', null]);
      expect(r.syncBlockedCode, isNull);

      await r.saveModel(User(id: 'me', name: 'me'), null, false);
      await r.runSyncForTest();
      expect(events, ['not-authenticated', null, 'not-authenticated']);
    });

    test('a missing account on a live connection is reported once', () async {
      remote.code = 'not-authenticated';
      await r.saveModel(User(id: 'me', name: 'me'), null, false);
      await r.runSyncForTest();
      expect(r.outgoingChanges, hasLength(1));
      expect(events, ['not-authenticated']);
      expect(r.syncBlockedCode, 'not-authenticated');

      // Каждый следующий цикл откладывается с тем же кодом - без спама.
      await r.runSyncForTest();
      await r.saveModel(User(id: 'me', name: 'me'), null, false);
      await r.runSyncForTest();
      expect(events, ['not-authenticated']);

      // Транспорт подтвердил запись сервером - блокировка снята.
      remote.unavailable = false;
      await r.runSyncForTest();
      expect(r.outgoingChanges, isEmpty);
      expect(events, ['not-authenticated', null]);
      expect(r.syncBlockedCode, isNull);

      // Новая блокировка сообщается заново.
      remote.unavailable = true;
      await r.saveModel(User(id: 'me', name: 'me'), null, false);
      await r.runSyncForTest();
      expect(events, ['not-authenticated', null, 'not-authenticated']);
    });

    test('the same code without a connection is not an account block', () async {
      // Транспорт без проверки соединения отвечает not-authenticated и офлайн:
      // правки уедут сами при возврате сети, предупреждать пользователя
      // не о чем.
      remote.code = 'not-authenticated';
      remote.connected = false;
      await r.saveModel(User(id: 'me', name: 'me'), null, false);
      await r.runSyncForTest();
      expect(r.outgoingChanges, hasLength(1));
      expect(events, isEmpty);
      expect(r.syncBlockedCode, isNull);

      // Сеть вернулась, аккаунта нет - теперь это блокировка.
      remote.connected = true;
      await r.runSyncForTest();
      expect(events, ['not-authenticated']);
    });

    test('offline and transient server codes are not reported', () async {
      // Пачка остаётся в очереди, а цикл откладывается с каждым кодом.
      var i = 0;
      for (final code in ['offline', 'unavailable', 'network-error', 'not-initialized']) {
        remote.code = code;
        await r.saveModel(User(id: 'me', name: 'me'), null, false);
        await r.runSyncForTest();
        i++;
        expect(r.outgoingChanges, hasLength(i), reason: code);
      }
      expect(events, isEmpty);
      expect(r.syncBlockedCode, isNull);
    });

    test('a blocked deletion is cleared by the confirmed one', () async {
      remote.code = 'not-authenticated';
      r.deleteModel(User(id: 'me', name: 'me'));
      await r.runSyncForTest();
      expect(r.outgoingDeletes, hasLength(1));
      expect(events, ['not-authenticated']);
      // Удаления подтверждены сервером - при пустой очереди правок.
      remote.unavailable = false;
      await r.runSyncForTest();
      expect(r.outgoingDeletes, isEmpty);
      expect(events, ['not-authenticated', null]);
    });

    test('a failing listener does not break the cycle and other listeners', () async {
      remote.code = 'not-authenticated';
      r.addSyncBlockedListener((_) => throw StateError('listener failed'));
      final other = <String?>[];
      final id = r.addSyncBlockedListener(other.add);
      await r.saveModel(User(id: 'me', name: 'me'), null, false);
      await r.runSyncForTest();
      expect(events, ['not-authenticated']);
      expect(other, ['not-authenticated']);
      expect(r.syncBlockedCode, 'not-authenticated');

      r.removeSyncBlockedListener(id);
      remote.unavailable = false;
      await r.runSyncForTest();
      expect(events, ['not-authenticated', null]);
      expect(other, ['not-authenticated']);
    });
  });

  // Активность синка и счётчик неподтверждённых правок: сигналы для
  // амбиентного индикатора (docs/ai/11-ui-background-work.md). Цикл
  // сообщается как есть: syncing при работе, deferred при отложенном
  // ретрае, error при таймауте и откате - уведомление только при изменении.
  group('Sync activity and pending changes signal', () {
    late UnavailableRemoteStorage remote;
    late Repository r;
    late List<SyncActivity> events;

    setUp(() {
      remote = UnavailableRemoteStorage()..unavailable = false;
      r = Repository(
        localStorage: MockLocalStorage(),
        remoteStorages: {'rs': remote},
      );
      events = <SyncActivity>[];
      r.addSyncActivityListener(events.add);
    });

    test('an idle cycle does not flicker the activity', () async {
      // Очередь пуста - циклу нечего сообщать.
      await r.runSyncForTest();
      expect(events, isEmpty);
      expect(r.syncActivity, const SyncActivity.idle());
    });

    test('deferral is reported once per cycle and resolved by a confirmed one', () async {
      remote.unavailable = true;
      remote.code = 'offline';
      await r.saveModel(User(id: 'me', name: 'me'), null, false);
      await r.runSyncForTest();
      expect(events, [
        const SyncActivity.syncing(),
        const SyncActivity.deferred('offline'),
      ]);
      expect(r.pendingChangesCount, 1);

      // Ретрай с тем же кодом: syncing и deferred повторяются как смены
      // состояния, но никогда двумя одинаковыми событиями подряд.
      await r.runSyncForTest();
      expect(events, [
        const SyncActivity.syncing(),
        const SyncActivity.deferred('offline'),
        const SyncActivity.syncing(),
        const SyncActivity.deferred('offline'),
      ]);

      // Подтверждённый цикл возвращает idle и обнуляет счётчик.
      remote.unavailable = false;
      await r.runSyncForTest();
      expect(events.last, const SyncActivity.idle());
      expect(r.pendingChangesCount, 0);
    });

    test('a watchdog timeout is an error, not a deferral', () async {
      // Запись висит - цикл прерывается watchdog'ом (#126): исход
      // неизвестен, и это error, а не deferred.
      final rr = Repository(
        localStorage: MockLocalStorage(),
        remoteStorages: {'rs': HangingRemoteStorage()},
      );
      final cycleEvents = <SyncActivity>[];
      rr.addSyncActivityListener(cycleEvents.add);
      rr.syncCycleWatchdog = const Duration(milliseconds: 50);

      await rr.saveModel(User(id: 'me', name: 'me'), null, false);
      await rr.runSyncForTest();
      expect(cycleEvents, [
        const SyncActivity.syncing(),
        const SyncActivity.error('watchdog'),
      ]);
      // Пачка осталась в очереди - следующий цикл повторит её.
      expect(rr.pendingChangesCount, 1);
    });

    test('a denied batch is reported as error(rollback)', () async {
      final rr = Repository(
        localStorage: MockLocalStorage(),
        remoteStorages: {'rs': DenyingRemoteStorage()..deny = true},
      );
      final cycleEvents = <SyncActivity>[];
      rr.addSyncActivityListener(cycleEvents.add);

      await rr.saveModel(User(id: 'me', name: 'me'), null, false);
      await rr.runSyncForTest();
      expect(
        cycleEvents.where((e) => e.phase == SyncActivityPhase.error),
        [const SyncActivity.error('rollback')],
      );
      // Правки откачены: очередь пуста, счётчик сообщил ноль. error не
      // гасится при опустошении очереди - исход «правка откатилась»
      // остаётся видимым до следующей активности.
      expect(rr.syncActivity, const SyncActivity.error('rollback'));
      expect(rr.pendingChangesCount, 0);
      expect(rr.outgoingChanges, isEmpty);
    });

    test('pending changes counter tracks save, confirm and delete', () async {
      final counts = <int>[];
      r.addPendingChangesListener(counts.add);
      expect(r.pendingChangesCount, 0);
      expect(r.pendingChangeIds, isEmpty);

      await r.saveModel(User(id: 'a', name: 'a'), null, false);
      expect(r.pendingChangesCount, 1);
      expect(counts, [1]);

      await r.saveModel(User(id: 'b', name: 'b'), null, false);
      expect(counts, [1, 2]);

      // Повторная правка той же модели: в очереди две строки, но id один -
      // метка «не подтверждено» не дублируется.
      await r.saveModel(User(id: 'a', name: 'a2'), null, false);
      expect(r.pendingChangesCount, 3);
      expect(r.pendingChangeIds, {'a', 'b'});

      // Подтверждение сервером опустошает очередь.
      remote.unavailable = false;
      await r.runSyncForTest();
      expect(r.pendingChangesCount, 0);
      expect(counts, [1, 2, 3, 0]);

      // Очередь удалений считается тем же счётчиком.
      r.deleteModel(User(id: 'a', name: 'a'));
      expect(r.pendingChangesCount, 1);
      expect(counts, [1, 2, 3, 0, 1]);
      expect(r.pendingChangeIds, {'a'});
    });
  });

  // Первый логин офлайн: createUserAndAuth упал, пароль уже сохранен. Без
  // повтора при возврате сети пользователь оставался без аккаунта до
  // перезапуска, а таймер синхронизации одноразовый - очередь сама не ехала.
  group('Reconnect after offline first login', () {
    late ReconnectingRemoteStorage tracking;
    late ConfigurableLocalStorage localStorage;
    late Repository r;

    setUp(() {
      tracking = ReconnectingRemoteStorage();
      final user = User(id: 'me', name: 'me');
      user.secrets = {
        'remote_storages': {'MockStorage': {'hashed_password': 'pw1'}}
      };
      localStorage = ConfigurableLocalStorage()..meUser = user;
      r = Repository(localStorage: localStorage, remoteStorages: {'MockStorage': tracking});
    });

    test('creates the pending account, re-queues the user and wakes the sync', () async {
      // Первый цикл подключает слушателя соединения.
      await r.runSyncForTest();
      // Сеть вернулась, учетки ещё нет.
      tracking.isAuthenticated = false;
      tracking.authInvalidCredential = true;
      tracking.connectionController.add(true);
      await _waitFor(() => tracking.createLogin != null, because: 'late account creation');
      expect(tracking.createPassword, 'pw1');
      expect(r.outgoingChanges.where((m) => m is User && m.id == 'me').length, 1);
      expect(r.reconcilePendingForTest, isTrue);
    });

    test('a reconnect does not touch an authorized storage', () async {
      await r.runSyncForTest();
      tracking.connectionController.add(true);
      await Future<void>.delayed(const Duration(milliseconds: 100));
      expect(tracking.authLogin, isNull);
      expect(r.outgoingChanges, isEmpty);
    });

    test('a reconnect re-authenticates a session left by another user', () async {
      // Сессия транспорта персистентна (Firebase Auth) и после выхода
      // остаётся от предыдущего пользователя устройства: isAuthenticated
      // истинен, но личность чужая. Раньше ретрай авторизации пропускался -
      // поздняя регистрация офлайн-учётки не шла, синк писал под чужой
      // сессией, и правила «User пишет только владелец» отвергали батч
      // (prod: POCO/P20/A15/AYYA, сценарий C офлайн -> онлайн, 17.12.2026).
      await r.runSyncForTest();
      tracking.isAuthenticated = true;
      tracking.authLogin = 'previous-user';
      tracking.connectionController.add(true);
      await _waitFor(() => tracking.authLogin == 'me', because: 'identity re-auth');
      // Учетка 'me' существует: signIn, а не создание.
      expect(tracking.createLogin, isNull);
    });
  });

  // Зомби-репозиторий (флак auth-e2e негативов, 30.12.2026): выход не убивает
  // экземпляр - таймер синка и подписка соединения остаются живы, а myId
  // падает в персистентный getUserId() прежнего пользователя. Отложенный цикл
  // или reconnect-событие после выхода реавторизовали прежнего пользователя
  // и писали под его сессией - permission-denied на негативах.
  group('Zombie repository after logout', () {
    test('a pending sync cycle after logout does nothing', () async {
      final sdk = _FakeSdkState();
      final r = _FakeSdkRepository(
        localStorage: ConfigurableLocalStorage(),
        sdk: sdk,
      );
      final me = User(id: 'u1', name: 'u1')
        ..registryId = 'r-u1'
        ..secrets = {
          'remote_storages': {
            'FirebaseRealtimeDatabase': {'hashed_password': 'pw1'},
          },
        };
      await r.asyncSetMe(me);
      await r.runSyncForTest();

      // Выход: сессия закрыта, транспорт сигнаутен.
      r.myId = null;
      await _waitFor(() => sdk.sessionLogin == null, because: 'signed out');
      sdk.models.clear();

      // Зомби: отложенный цикл таймера, переживший выход, стартует уже в
      // «следующем тесте». Guard обязан выйти молча - ни авторизации, ни
      // записей, ни реавторизации прежней личности (myId после выхода
      // падает в персистентный getUserId() и НЕ равен null).
      await r.runSyncForTest();
      expect(sdk.sessionLogin, isNull, reason: 'no re-auth after logout');
      expect(sdk.models, isEmpty, reason: 'no writes to remote');
    });

    test('a reconnect event after logout is ignored', () async {
      final sdk = _FakeSdkState();
      final r = _FakeSdkRepository(
        localStorage: ConfigurableLocalStorage(),
        sdk: sdk,
      );
      final me = User(id: 'u1', name: 'u1')
        ..registryId = 'r-u1'
        ..secrets = {
          'remote_storages': {
            'FirebaseRealtimeDatabase': {'hashed_password': 'pw1'},
          },
        };
      await r.asyncSetMe(me);
      await r.runSyncForTest();
      r.myId = null;
      await _waitFor(() => sdk.sessionLogin == null, because: 'signed out');

      // .info/connected приходит в живую подписку соединения уже после
      // выхода: _onRemoteConnected обязан выйти по guard'у до реавторизации
      // и перевставки подписок реестров.
      sdk.idleTimeout();
      sdk.reconnect();
      await Future<void>.delayed(const Duration(milliseconds: 100));
      expect(sdk.sessionLogin, isNull, reason: 'no re-auth after logout');
      expect(sdk.watchCalls, 1, reason: 'registry watches not re-installed');
    });
  });

  // Выход закрывает сессии транспортов и забывает реестровое состояние:
  // персистентная сессия Firebase Auth иначе переживает logout, следующий
  // (особенно офлайн) логин наследует личность прежнего пользователя
  // устройства, а watch-список дозаполняется чужими реестрами
  // (prod: POCO/P20/A15 17.12.2026, сценарий C).
  group('Logout resets remote sessions', () {
    test('signs out storages and forgets accumulated registry watches', () async {
      final remote = FailingWatchRemoteStorage();
      final r = Repository(localStorage: MockLocalStorage(), remoteStorages: {'rs': remote});
      final me = User(id: 'me', name: 'me');
      me.registryId = 'r-me';
      r.me = me;

      await r.updateRegistryWatches();
      expect(remote.watchCalls, 1);

      r.myId = null;
      await _waitFor(() => remote.signedOut, because: 'storages signed out');

      // Состояние подписок забыто: ре-логин ставит их заново с чистого
      // листа, а не молчит по накопленному списку прежнего пользователя.
      // me после logout перечитывается из хранилища без registryId -
      // возвращаем в кеш экземпляр с реестром (в продукте его приносит
      // логин), как это делает настоящий вход.
      r.myId = 'me';
      r.me = me;
      await r.updateRegistryWatches();
      expect(remote.watchCalls, 2);

      await r.stopWatchingRegistries();
      for (final controller in remote.controllers) {
        await controller.close();
      }
    });
  });

  // Выход -> вход без перезапуска процесса: SDK закрывает соединение за
  // простой (connection_idle), и событие .info/connected после такого
  // закрытия само не придёт - транспорт оставался isConnected == false
  // навсегда (goOnline такой interrupt не снимает, а после логина никто
  // соединение не будил). Прод: выход -> вход «не синхронизирует» до
  // перезапуска приложения. Лечится пробой-чтением .info/connected в
  // goOnline (FirebaseStorage.goOnline) и киком wakeRemoteStorages после
  // авторизации (authRemoteStorages).
  group('Re-login without restart', () {
    test('transport revives after an idle-closed connection', () async {
      final sdk = _FakeSdkState();
      final r = _FakeSdkRepository(
        localStorage: ConfigurableLocalStorage(),
        sdk: sdk,
      );
      final me = User(id: 'u1', name: 'u1')
        ..registryId = 'r-u1'
        ..secrets = {
          'remote_storages': {
            'FirebaseRealtimeDatabase': {'hashed_password': 'pw1'},
          },
        };

      // Вход: хранилище готово, подписка реестров поставлена.
      await r.asyncSetMe(me);
      final _FakeSdkStorage first = r.connectedStorages['FirebaseRealtimeDatabase'] as _FakeSdkStorage;
      expect(sdk.watchCalls, 1, reason: 'registry watch installed on login');
      expect(first.isReady, isTrue);

      // Выход: сессии транспортов закрываются.
      r.myId = null;
      await _waitFor(
        () => sdk.sessionLogin == null,
        because: 'storages signed out',
      );

      // SDK закрыл соединение за простой: событие .info/connected ушло,
      // само соединение не вернётся.
      sdk.idleTimeout();

      // Вход без перезапуска: инстансы транспорта пересозданы, прежние
      // освобождены.
      await r.asyncSetMe(me);
      final _FakeSdkStorage second = r.connectedStorages['FirebaseRealtimeDatabase'] as _FakeSdkStorage;
      expect(
        identical(first, second),
        isFalse,
        reason: 'storage instances rebuilt on re-login',
      );
      expect(first.disposed, isTrue, reason: 'replaced storage disposed');
      expect(
        second.isReady,
        isTrue,
        reason: 'transport ready without app restart',
      );

      // Кик из authRemoteStorages оживил соединение (goOnline -> connected);
      // подписка реестров перевставляется событием соединения на цикле.
      await r.runSyncForTest();
      await _waitFor(
        () => sdk.watchCalls == 2,
        because: 'registry watch reinstalled after re-login',
      );

      // Правка уезжает в remote без перезапуска приложения.
      await r.saveModel(me);
      await r.runSyncForTest();
      await _waitFor(
        () => r.outgoingChanges.isEmpty,
        because: 'user model synced after re-login',
      );
      expect(r.syncActivity.phase, SyncActivityPhase.idle);
      expect(
        sdk.models.containsKey('u1'),
        isTrue,
        reason: 'user model reached the remote storage',
      );
    });
  });

  // Синк не читает удаленное хранилище без готовности транспорта (нет сети
  // или аккаунта): доступ к моделям закрыт для анонимов правилами RTDB, и
  // каждый цикл после выхода превращался в отказ сервера.
  group('Reads without an account', () {
    test('a sync cycle skips a storage that is not ready', () async {
      final remote = CountingRemoteStorage()..ready = false;
      final r = Repository(localStorage: MockLocalStorage(), remoteStorages: {'rs': remote});
      final listenerId = r.addSyncListener((id, item) {}, (local, remoteItems) {});
      // Первый цикл - без аккаунта: чтения нет, и объект НЕ помечается
      // синхронизированным (иначе после появления аккаунта он не дочитается).
      r.subscribeToSync(User(id: 'me', name: 'me').id, listenerId);
      await r.runSyncForTest();
      expect(remote.getItemsCalls, 0);
      // Второй - транспорт готов: объект дочитывается (пачка входящих и
      // отдельное чтение для уведомления слушателя - как всегда в цикле).
      remote.ready = true;
      await r.runSyncForTest();
      expect(remote.getItemsCalls, 2);
      // Третий - объект уже синхронизирован в этой сессии, повторного чтения нет.
      await r.runSyncForTest();
      expect(remote.getItemsCalls, 2);
    });
  });

  // Готовность по-хранилищно: один неготовый транспорт (нет сети или
  // аккаунта) раньше глушил входящее чтение целиком, включая готовые
  // хранилища. Теперь готовое читается сразу; объекты неготового остаются
  // запрошенными и дочитываются, когда оно станет готовым (пробуждение -
  // событие соединения, в тесте - прямой вызов цикла).
  group('Per-storage readiness: reads', () {
    test(
      'a ready storage is read while another is not, deferred object is read later',
      () async {
        final local = RoutingLocalStorage();
        final readyS = ReadinessRemoteStorage();
        final offlineS = ReadinessRemoteStorage(ready: false);
        final r = Repository(
          localStorage: local,
          remoteStorages: {'main': readyS, 'second': offlineS},
        );
        // Объекты маршрутизируются по storageKey: u-main живет в 'main',
        // u-second - в неготовом 'second'.
        local.lastModels['u-main'] =
            User(id: 'u-main', name: 'main-old')..storageKey = 'main';
        local.lastModels['u-second'] =
            User(id: 'u-second', name: 'second-old')..storageKey = 'second';
        readyS.remoteModels['u-main'] =
            User(id: 'u-main', name: 'main-new')..storageKey = 'main';
        offlineS.remoteModels['u-second'] =
            User(id: 'u-second', name: 'second-new')..storageKey = 'second';

        final listenerId = r.addSyncListener((id, item) {}, (l, rr) {});
        r.subscribeToSync('u-main', listenerId);
        r.subscribeToSync('u-second', listenerId);

        // Цикл при неготовом 'second': 'u-main' читается из готового и
        // помечается, 'u-second' остается запрошенным, неготовый транспорт
        // не читается вовсе.
        await r.runSyncForTest();
        expect(readyS.getItemsCalls, 2); // пачка входящих + чтение слушателю
        expect(offlineS.getItemsCalls, 0);
        expect(
          readyS.getItemsBatches.any((b) => b.contains('u-second')),
          isFalse,
        );
        expect(r.syncedThisTime.contains('u-main'), isTrue);
        expect(r.syncedThisTime.contains('u-second'), isFalse);
        expect((local.lastModels['u-main'] as User?)?.name, 'main-new');

        // 'second' стал готов: объект дочитан и помечен, уже помеченный
        // 'u-main' повторно не читается.
        offlineS.ready = true;
        await r.runSyncForTest();
        expect(offlineS.getItemsCalls, 2);
        expect(readyS.getItemsCalls, 2);
        expect(r.syncedThisTime.contains('u-second'), isTrue);
        expect((local.lastModels['u-second'] as User?)?.name, 'second-new');
      },
    );

    // Отказ готового хранилища при чтении: объект не помечается (иначе он
    // никогда не дочитался бы) и будет перечитан; отказ не роняет цикл.
    test(
      'a read error from a ready storage keeps the object unmarked and re-read',
      () async {
        final local = RoutingLocalStorage();
        final readyS = ReadinessRemoteStorage();
        final offlineS = ReadinessRemoteStorage(ready: false);
        readyS.getItemsError = Exception('storage read failed');
        final r = Repository(
          localStorage: local,
          remoteStorages: {'main': readyS, 'second': offlineS},
        );
        local.lastModels['u-main'] =
            User(id: 'u-main', name: 'old')..storageKey = 'main';
        final listenerId = r.addSyncListener((id, item) {}, (l, rr) {});
        r.subscribeToSync('u-main', listenerId);

        await r.runSyncForTest();
        expect(readyS.getItemsCalls, 2); // читалось, но бросило
        expect(r.syncedThisTime.contains('u-main'), isFalse);

        readyS.getItemsError = null;
        readyS.remoteModels['u-main'] =
            User(id: 'u-main', name: 'new')..storageKey = 'main';
        await r.runSyncForTest();
        expect(readyS.getItemsCalls, 4); // объект перечитан
        expect(r.syncedThisTime.contains('u-main'), isTrue);
        expect((local.lastModels['u-main'] as User?)?.name, 'new');
      },
    );

    // Исходящие не меняются: неготовое хранилище не подтверждает запись
    // сервером - пачка остается в очереди и уезжает, когда транспорт готов.
    test(
      'outgoing to a not-ready storage stays queued and is delivered later',
      () async {
        final offlineS = ReadinessMockStorage(ready: false);
        final r = Repository(
          localStorage: RoutingLocalStorage(),
          remoteStorages: {'main': MockRemoteStorage(), 'second': offlineS},
        );
        final friend = User(id: 'friend', name: 'friend')
          ..storageKey = 'second';
        // Постановка в очередь без немедленной синхронизации.
        await r.saveModel(friend, null, false);
        expect(r.outgoingChanges, isNotEmpty);

        await r.runSyncForTest();
        // Запись не подтверждена сервером: в очереди, в хранилище не доехала.
        expect(r.outgoingChanges, isNotEmpty);
        expect(offlineS.lastModels.containsKey('friend'), isFalse);

        offlineS.ready = true;
        await r.runSyncForTest();
        expect(r.outgoingChanges, isEmpty);
        expect(offlineS.lastModels.containsKey('friend'), isTrue);
      },
    );

    // Недочитанные модели реестрового конвейера остаются запрошенными и
    // дочитываются ближайшим циклом (раньше помечались синхронизированными
    // и терялись до следующего события реестра).
    test(
      'unread registry-pipeline models are re-queued and read by the next cycle',
      () async {
        final local = RoutingLocalStorage();
        final readyS = ReadinessRemoteStorage();
        final r = Repository(
          localStorage: local,
          remoteStorages: {'main': readyS},
        );
        // Локальный реестр без транзакций, удалённый - с одной (u-main).
        final remoteRegistry = Registry(parentId: 'u-main');
        remoteRegistry.addNewTransaction(
          Transaction.zero('other', 'details', 'creation', ['u-main'], 'path'),
        );
        readyS.remoteRegistries['r-1'] = remoteRegistry;
        local.lastRegistries['r-1'] = Registry(parentId: 'u-main');
        local.lastModels['u-main'] =
            User(id: 'u-main', name: 'old')..storageKey = 'main';
        readyS.getItemsError = Exception('storage read failed');

        await r.onRemoteRegistryChange('r-1', remoteLastIdx: 0);
        // Модель не дочитана: остаётся запрошенной, не помеченной.
        expect(r.incomingSyncIds.containsKey('u-main'), isTrue);
        expect(r.syncedThisTime.contains('u-main'), isFalse);
        expect((local.lastModels['u-main'] as User?)?.name, 'old');

        // Хранилище ответило: ближайший цикл дочитывает и помечает.
        readyS.getItemsError = null;
        readyS.remoteModels['u-main'] =
            User(id: 'u-main', name: 'new')..storageKey = 'main';
        await r.runSyncForTest();
        expect(r.syncedThisTime.contains('u-main'), isTrue);
        expect((local.lastModels['u-main'] as User?)?.name, 'new');
      },
    );
  });

  // Подписки реестров по-хранилищно: один неготовый транспорт раньше
  // отменял подписки во всех хранилищах - готовые оставались без подписок,
  // пока не готово неготовое.
  group('Per-storage readiness: registry watches', () {
    test('watches are established only on ready storages', () async {
      final readyS = ReadinessRemoteStorage();
      final offlineS = ReadinessRemoteStorage(ready: false);
      final r = Repository(
        localStorage: MockLocalStorage(),
        remoteStorages: {'main': readyS, 'second': offlineS},
      );
      final me = User(id: 'me', name: 'me')..registryId = 'r-me';
      r.me = me;

      await r.updateRegistryWatches();
      expect(readyS.watchCalls, 1);
      expect(offlineS.watchCalls, 0);

      await r.stopWatchingRegistries();
      for (final controller in [
        ...readyS.controllers,
        ...offlineS.controllers,
      ]) {
        await controller.close();
      }
    });

    // Хранилище стало готовым - подписка появляется на нём (с полным его
    // набором реестров), живая подписка готового не пересоздается.
    test(
      'a storage that becomes ready subscribes without touching the other',
      () async {
        final readyS = ReadinessRemoteStorage();
        final offlineS = ReadinessRemoteStorage(ready: false);
        final r = Repository(
          localStorage: MockLocalStorage(),
          remoteStorages: {'main': readyS, 'second': offlineS},
        );
        final me = User(id: 'me', name: 'me')..registryId = 'r-me';
        r.me = me;

        await r.updateRegistryWatches();
        expect(readyS.watchCalls, 1);
        expect(offlineS.watchCalls, 0);

        offlineS.ready = true;
        await r.updateRegistryWatches();
        expect(offlineS.watchCalls, 1); // подписался
        expect(readyS.watchCalls, 1); // без дубля на первом

        await r.updateRegistryWatches();
        expect(readyS.watchCalls, 1);
        expect(offlineS.watchCalls, 1); // и на втором без дубля

        await r.stopWatchingRegistries();
        for (final controller in [
          ...readyS.controllers,
          ...offlineS.controllers,
        ]) {
          await controller.close();
        }
      },
    );
  });

  // Подписка на реестры после отказа мертва (например, выход: реестры
  // закрыты анонимам, сервер отменяет слушатель). Следующее обновление -
  // после авторизации или реконнекта - должно поставить её заново.
  group('Registry watch recovery', () {
    test('a rejected registry watch is re-established by the next update',
        () async {
      final remote = FailingWatchRemoteStorage();
      final r = Repository(localStorage: MockLocalStorage(), remoteStorages: {'rs': remote});
      final me = User(id: 'me', name: 'me');
      me.registryId = 'r-me';
      r.me = me;

      await r.updateRegistryWatches();
      expect(remote.watchCalls, 1);
      // Без изменений подписка не дублируется.
      await r.updateRegistryWatches();
      expect(remote.watchCalls, 1);

      // Сервер отменяет подписку с ошибкой.
      remote.controllers.last.addError(Exception('permission-denied'));
      await Future<void>.delayed(Duration.zero);

      // Следующее обновление ставит подписку заново - и тоже без дублей.
      await r.updateRegistryWatches();
      expect(remote.watchCalls, 2);
      await r.updateRegistryWatches();
      expect(remote.watchCalls, 2);

      await r.stopWatchingRegistries();
      for (final controller in remote.controllers) {
        await controller.close();
      }
    });

    // Гонка одновременных вызовов (логин и реконнект почти одновременно):
    // без сериализации оба снимали прежнюю подписку (карта пуста) и оба
    // ждали свой await; присваивание второго затирало подписку первого без
    // отмены - живой слушатель оставался вне карты: stopWatchingRegistries
    // его не снимал, _dropRegistryWatch не видел.
    test('two racing watchRegistries calls leave no orphan subscription',
        () async {
      final remote = FailingWatchRemoteStorage();
      final r = SpyRegistryRepository(
        localStorage: MockLocalStorage(),
        remoteStorages: {'rs': remote},
      );

      // Оба вызова стартуют без ожидания между ними.
      final futureA = r.watchRegistries({'a'});
      final futureB = r.watchRegistries({'b'});
      await Future.wait([futureA, futureB]);

      // Событие до остановки доходит до обработки - шпион работает.
      remote.controllers.last.add(RegistryChangeEvent('b', 1));
      await Future<void>.delayed(Duration.zero);
      expect(r.processedRegistryIds, ['b']);

      await r.stopWatchingRegistries();
      // Ни одного живого слушателя: подписка-сирота (на main - подписка A)
      // осталась бы слушать вне карты.
      for (final controller in remote.controllers) {
        expect(controller.hasListener, isFalse);
      }
      // События после остановки не обрабатываются.
      remote.controllers.first.add(RegistryChangeEvent('a', 2));
      await Future<void>.delayed(Duration.zero);
      expect(r.processedRegistryIds, ['b']);

      for (final controller in remote.controllers) {
        await controller.close();
      }
    });

    // Без гонки подписка по-прежнему одна на хранилище: новая установка
    // снимает прежнюю, дубликатов нет.
    test('sequential updates keep a single subscription per storage',
        () async {
      final remote = FailingWatchRemoteStorage();
      final r = SpyRegistryRepository(
        localStorage: MockLocalStorage(),
        remoteStorages: {'rs': remote},
      );

      await r.watchRegistries({'a'});
      expect(remote.watchCalls, 1);
      // Новые реестры - переустановка той же единственной подписки.
      await r.watchRegistries({'b'});
      expect(remote.watchCalls, 2);
      // Новых реестров нет - дубликата нет.
      await r.watchRegistries({'a', 'b'});
      expect(remote.watchCalls, 2);

      await r.stopWatchingRegistries();
      for (final controller in remote.controllers) {
        expect(controller.hasListener, isFalse);
      }

      for (final controller in remote.controllers) {
        await controller.close();
      }
    });
  });

  // Карта «домен → хранилище» (шаг 11 ред. 2): me.domainStorages задаёт
  // адрес кластера домена, нет записи - легаси-маршрут (Domain.storageKey,
  // пустой - первый подключенный слот), кластер пользователя всегда в
  // домашнем хранилище.
  group('Domain storage map', () {
    // Адрес второго инстанса - формат ключа подключения «тип@инстанс».
    const secondAddress = 'FirebaseRealtimeDatabase@e2';

    test('a domain declared in the map is written to the mapped storage', () async {
      final local = RoutingLocalStorage();
      final home = MockRemoteStorage();
      final second = MockRemoteStorage();
      final r = Repository(
        localStorage: local,
        remoteStorages: {'main': home, secondAddress: second},
      );
      final me = User(id: 'me', name: 'me', storageKey: 'main')
        ..domainStorages['d1'] = secondAddress;
      local.lastModels['me'] = me;
      // Легаси-ключ домена смотрит в 'main' - карту карта перебивает.
      final domain = Domain(
        id: 'd1',
        title: 'D',
        originatorId: 'me',
        storageKey: 'main',
      );
      local.lastModels['d1'] = domain;

      await r.saveModel(domain, null, false);
      await r.runSyncForTest();

      expect(second.lastModels['d1'], isA<Domain>());
      // Реестр домена едет в том же хранилище, что и кластер.
      expect(second.lastRegistries.values.where((e) => e.parentId == 'd1'),
          isNotEmpty);
      expect(home.lastModels.containsKey('d1'), isFalse);
      expect(home.lastRegistries, isEmpty);
    });

    test('a domain declared in the map is read from the mapped storage', () async {
      final local = RoutingLocalStorage();
      final home = MockRemoteStorage();
      final second = MockRemoteStorage();
      final r = Repository(
        localStorage: local,
        remoteStorages: {'main': home, secondAddress: second},
      );
      final me = User(id: 'me', name: 'me', storageKey: 'main')
        ..domainStorages['d1'] = secondAddress;
      local.lastModels['me'] = me;
      // Локальная (устаревшая) копия есть - маршрутизация чтения решает по
      // ней: карта уводит чтение во второй инстанс.
      local.lastModels['d1'] =
          Domain(id: 'd1', title: 'OLD', originatorId: 'me');
      // В обоих хранилищах лежит «домен с тем же id»: читаться должен
      // только экземпляр из хранилища по карте.
      home.lastModels['d1'] =
          Domain(id: 'd1', title: 'FROM-HOME', originatorId: 'me');
      second.lastModels['d1'] =
          Domain(id: 'd1', title: 'FROM-SECOND', originatorId: 'me');

      final listenerId = r.addSyncListener((id, item) {}, (l, rr) {});
      r.subscribeToSync('d1', listenerId);
      await r.runSyncForTest();

      expect((local.lastModels['d1'] as Domain?)?.title, 'FROM-SECOND');
    });

    test('a domain without a map entry keeps the legacy route', () async {
      final local = RoutingLocalStorage();
      final home = MockRemoteStorage();
      final second = MockRemoteStorage();
      final r = Repository(
        localStorage: local,
        remoteStorages: {'main': home, secondAddress: second},
      );
      // Карты нет ни у пользователя, ни у домена (легаси storageKey='main').
      local.lastModels['me'] = User(id: 'me', name: 'me', storageKey: 'main');
      final domain = Domain(
        id: 'd1',
        title: 'D',
        originatorId: 'me',
        storageKey: 'main',
      );
      local.lastModels['d1'] = domain;

      await r.saveModel(domain, null, false);
      await r.runSyncForTest();

      expect(home.lastModels['d1'], isA<Domain>());
      expect(second.lastModels, isEmpty);
      expect(second.lastRegistries, isEmpty);
    });

    test('the user cluster stays in the home storage despite the map', () async {
      final local = RoutingLocalStorage();
      final home = MockRemoteStorage();
      final second = MockRemoteStorage();
      final r = Repository(
        localStorage: local,
        remoteStorages: {'main': home, secondAddress: second},
      );
      final me = User(id: 'me', name: 'me', storageKey: 'main')
        ..domainStorages['d1'] = secondAddress;
      local.lastModels['me'] = me;

      await r.saveModel(me, null, false);
      await r.runSyncForTest();

      // Кластер пользователя (User-модель и её реестр) - всегда дом,
      // карта доменов его не перетягивает во второй инстанс.
      expect(home.lastModels['me'], isA<User>());
      expect(second.lastModels, isEmpty);
      expect(second.lastRegistries, isEmpty);
    });

    test('a registry of a mapped domain is read from the mapped storage', () async {
      final local = RoutingLocalStorage();
      final home = MockRemoteStorage();
      final second = MockRemoteStorage();
      final r = Repository(
        localStorage: local,
        remoteStorages: {'main': home, secondAddress: second},
      );
      final me = User(id: 'me', name: 'me', storageKey: 'main',
          domainsIds: ['d1'])
        ..domainStorages['d1'] = secondAddress;
      local.lastModels['me'] = me;
      final domain = Domain(
        id: 'd1',
        title: 'D',
        originatorId: 'me',
        registryId: 'r-d1',
      );
      local.lastModels['d1'] = domain;
      final localRegistry = Registry(id: 'r-d1', parentId: 'd1');
      localRegistry.addNewTransaction(
          Transaction.zero('me', 'details', 'creation', ['d1'], 'path'));
      local.lastRegistries['r-d1'] = localRegistry;
      await r.updateRegistryWatches();

      // Продвинутый реестр лежит ТОЛЬКО во втором хранилище: если чтение
      // ушло в 'main' (легаси-маршрут), дельта не дочитается вовсе.
      final advanced = Registry(id: 'r-d1', parentId: 'd1');
      advanced.addNewTransaction(
          Transaction.zero('me', 'details', 'creation', ['d1'], 'path'));
      advanced.addNewTransaction(
          Transaction.zero('me', 'details', 'creation', ['d1'], 'path'));
      second.lastRegistries['r-d1'] = advanced;

      await r.onRemoteRegistryChange('r-d1', remoteLastIdx: 1);

      expect(local.lastRegistries['r-d1']?.lastTransactionIndex, 1);
    });
  });

  // Локальный реестр «впереди» удалённого или реестра нет на сервере; или
  // контейнер вообще ни разу не подтверждён синком (создан офлайн, а очередь
  // жила только в памяти процесса). Сверка ставит кластер в очередь, чтобы он
  // уехал от реальной головы сервера (диагностика прод-сборки: POCO, A15).
  group('Registry reconcile', () {
    late MemoryLocalStorage localStorage;
    late ReconcileRemoteStorage remote;
    late Repository r;
    late User user;

    setUp(() {
      localStorage = MemoryLocalStorage();
      remote = ReconcileRemoteStorage();
      r = Repository(localStorage: localStorage, remoteStorages: {'rs': remote});
      Repository.instance = r;
      user = User(id: 'me', name: 'me');
    });

    // Офлайн-созданный домен: модель в хранилище, реестра нет ни локально, ни
    // на сервере, в очереди её тоже нет - так выглядит устройство после
    // перезапуска. Любая запись пользователя отвергалась правилом
    // domainsIds/$did (домен обязан быть в той же пачке).
    Future<Domain> seedOfflineDomain() async {
      final domain = Domain(id: 'domain1', title: 'Domain 1', originatorId: 'me');
      domain.link(from: user);
      user.link(to: domain);
      r.me = user;
      await localStorage.storeItem(domain);
      return domain;
    }

    Future<Registry> confirmLocally(Domain domain) async {
      final registry = Registry(parentId: domain.id);
      registry.addNewTransaction(Transaction.zero('me', 'details', 'creation', [domain.id], 'path'));
      domain.registryId = registry.id!;
      await localStorage.storeItem(domain);
      await localStorage.storeItem(registry);
      return registry;
    }

    test('an offline-created container with no registry is re-queued and uploaded', () async {
      final domain = await seedOfflineDomain();
      expect(r.outgoingChanges, isEmpty);
      r.requestRegistryReconcile();
      await r.runSyncForTest();
      expect(r.reconcilePendingForTest, isFalse);
      expect(r.outgoingChanges, isEmpty);
      expect(remote.lastModels['domain1'], isA<Domain>());
      expect(remote.lastModels['me'], isA<User>());
      expect(remote.lastRegistries[user.registryId]?.lastTransactionIndex, 0);
      expect(remote.lastRegistries[domain.registryId]?.lastTransactionIndex, 0);
    });

    test('a locally confirmed registry missing on the server is reset and re-queued', () async {
      final domain = await seedOfflineDomain();
      final stale = await confirmLocally(domain);
      r.requestRegistryReconcile();
      await r.runSyncForTest();
      expect(localStorage.registriesMap.containsKey(stale.id), isFalse);
      expect(domain.registryId, isNot(stale.id));
      // Новая genesis-транзакция от реальной (пустой) головы сервера.
      expect(remote.lastRegistries[domain.registryId]?.lastTransactionIndex, 0);
      expect(localStorage.registriesMap[domain.registryId]?.lastTransactionIndex, 0);
    });

    test('a local registry ahead of the server is reset to the server head', () async {
      final domain = await seedOfflineDomain();
      final registry = Registry(parentId: domain.id);
      registry.addNewTransaction(Transaction.zero('me', 'details', 'creation', [domain.id], 'path'));
      registry.addNewTransaction(Transaction.zero('me', 'details', 'creation', [domain.id], 'path'));
      domain.registryId = registry.id!;
      await localStorage.storeItem(domain);
      await localStorage.storeItem(registry);
      // Сервер знает только genesis (0); локально «подтверждена» ещё и 1.
      remote.lastRegistries[registry.id!] = registry.copyWith(transactions: {0: registry.transactions[0]!});
      r.requestRegistryReconcile();
      await r.runSyncForTest();
      expect(remote.lastRegistries[registry.id]?.lastTransactionIndex, 1);
      expect(localStorage.registriesMap[registry.id]?.lastTransactionIndex, 1);
    });

    test('a failed remote read leaves the local registry alone', () async {
      final domain = await seedOfflineDomain();
      final stale = await confirmLocally(domain);
      remote.readError = Exception('unavailable');
      r.requestRegistryReconcile();
      await r.runSyncForTest();
      expect(remote.reads, [stale.id]);
      expect(localStorage.registriesMap.containsKey(stale.id), isTrue);
      // Домен не переотправлен: его реестр не сброшен.
      expect(remote.lastModels['domain1'], isNull);
    });

    test('reconcile waits for a ready transport', () async {
      await seedOfflineDomain();
      remote.ready = false;
      r.requestRegistryReconcile();
      await r.runSyncForTest();
      expect(remote.reads, isEmpty);
      expect(r.reconcilePendingForTest, isTrue);
      remote.ready = true;
      await r.runSyncForTest();
      expect(r.reconcilePendingForTest, isFalse);
      expect(remote.lastModels['domain1'], isA<Domain>());
    });

    test('a registry in sync with the server is left alone', () async {
      r.me = user;
      final registry = Registry(parentId: user.id);
      registry.addNewTransaction(Transaction.zero('me', 'details', 'creation', [user.id], 'path'));
      user.registryId = registry.id!;
      await localStorage.storeItem(registry);
      remote.lastRegistries[registry.id!] = registry.copyWith();
      r.requestRegistryReconcile();
      await r.runSyncForTest();
      expect(remote.reads, [registry.id]);
      expect(r.outgoingChanges, isEmpty);
      expect(remote.lastModels, isEmpty);
    });

    test('storages that cannot read registries are skipped', () async {
      r.me = user;
      final registry = Registry(parentId: user.id);
      registry.addNewTransaction(Transaction.zero('me', 'details', 'creation', [user.id], 'path'));
      user.registryId = registry.id!;
      await localStorage.storeItem(registry);
      final plain = Repository(localStorage: localStorage, remoteStorages: {'rs': MockRemoteStorage()});
      plain.requestRegistryReconcile();
      await plain.runSyncForTest();
      expect(localStorage.registriesMap.containsKey(registry.id), isTrue);
      expect(plain.outgoingChanges, isEmpty);
    });

    test('a registry known only on the server is adopted instead of forked', () async {
      // Вошли с другого устройства: реестр пользователя уже на сервере, а
      // локальной копии ещё нет. Без принятия первая запись создала бы
      // вторую голову того же контейнера.
      r.me = user;
      final registry = Registry(parentId: user.id);
      registry.addNewTransaction(Transaction.zero('me', 'details', 'creation', [user.id], 'path'));
      user.registryId = registry.id!;
      remote.lastRegistries[registry.id!] = registry.copyWith();
      r.requestRegistryReconcile();
      await r.runSyncForTest();
      expect(localStorage.registriesMap[registry.id]?.lastTransactionIndex, 0);
      expect(r.outgoingChanges, isEmpty);
      expect(remote.reads, [registry.id]);
    });

    test('a container whose storage is not connected is skipped', () async {
      // Непустой storageKey, но хранилище не подключено: чтение «не того»
      // хранилища вернуло бы «реестра нет» и сбросило исправный реестр.
      final domain = await seedOfflineDomain();
      final stale = await confirmLocally(domain);
      domain.storageKey = 'other';
      r.requestRegistryReconcile();
      await r.runSyncForTest();
      expect(remote.reads, isEmpty);
      expect(localStorage.registriesMap.containsKey(stale.id), isTrue);
    });

    test('a container mapped to a storage that is not connected is skipped', () async {
      // Адрес из карты domainStorages (шаг 11 ред. 2), хранилище не
      // подключено: тот же skip, что для легаси storageKey - иначе сверка
      // «реестра нет» в домашнем хранилище сбросила бы подтверждённые
      // строки кластера, живущего во втором инстансе.
      final domain = await seedOfflineDomain();
      final stale = await confirmLocally(domain);
      user.domainStorages[domain.id] = 'FirebaseRealtimeDatabase@e2';
      r.requestRegistryReconcile();
      await r.runSyncForTest();
      expect(remote.reads, isEmpty);
      expect(localStorage.registriesMap.containsKey(stale.id), isTrue);
    });

    test('models pending deletion are not resurrected by the reconcile', () async {
      // Создано и удалено офлайн: модель ещё лежит в хранилище до подтверждения
      // удаления - сверка не должна ставить её в очередь заново.
      final domain = await seedOfflineDomain();
      r.deleteModel(domain);
      r.requestRegistryReconcile();
      await r.runSyncForTest();
      expect(remote.lastModels['domain1'], isNull);
      expect(r.outgoingDeletes, isEmpty);
    });

    test('the cluster is collected by children links without scanning the storage', () async {
      // Кластер собирается обходом по связям от контейнера: читаются только
      // его модели, а не всё хранилище (на большой базе полный обход с
      // декодированием каждой модели был бы дорогим).
      final domain = await seedOfflineDomain();
      final list = TaskList(id: 'list1', title: 'List 1');
      list.link(from: domain);
      domain.link(to: list);
      final task = Task(id: 'task1', title: 'Task 1', originatorId: 'me');
      task.link(from: list);
      list.link(to: task);
      // Чужая модель в хранилище сверку не касается.
      final stranger = User(id: 'stranger', name: 'Stranger');
      await localStorage.storeItems({'domain1': domain, 'list1': list, 'task1': task, 'stranger': stranger});
      r.requestRegistryReconcile();
      await r.runSyncForTest();
      expect(remote.lastModels.keys, containsAll(['me', 'domain1', 'list1', 'task1']));
      expect(remote.lastModels.containsKey('stranger'), isFalse);
    });

    // Прод-инцидент 17.12.2026 (POCO): задача связана со списком list-полем
    // tasks и parents задачи, но НЕ в children списка - requeue её не видел,
    // и после сброса реестра задача выпала из кластера.
    test('tasks reachable only through TaskList.tasks are re-queued with the cluster', () async {
      final domain = await seedOfflineDomain();
      final registry = Registry(parentId: domain.id);
      registry.addNewTransaction(Transaction.zero('me', 'details', 'creation', [domain.id], 'path'));
      registry.addNewTransaction(Transaction.zero('me', 'details', 'creation', [domain.id], 'path'));
      domain.registryId = registry.id!;
      final taskList = TaskList(id: 'list1', title: 'B');
      final task = Task(id: 'task1', title: 'T1', originatorId: 'me');
      // Обе стороны связи домен-список (как в приложении), но задача связана
      // со списком ТОЛЬКО list-полем tasks и parents задачи - в children
      // списка её нет, ровно как в прод-инциденте POCO.
      domain.children[taskList.id] = taskList.type;
      taskList.parents[domain.id] = domain.type;
      taskList.tasks[task.id] = task.type;
      task.parents[taskList.id] = taskList.type;
      await localStorage.storeItems({'domain1': domain, 'list1': taskList, 'task1': task});
      await localStorage.storeItem(registry);
      // Сервер знает только genesis (0), локально подтверждена ещё и 1:
      // reset + requeue должны донести список И задачу.
      remote.lastRegistries[registry.id!] = registry.copyWith(transactions: {0: registry.transactions[0]!});
      r.requestRegistryReconcile();
      await r.runSyncForTest();
      expect(remote.lastModels['list1'], isA<TaskList>());
      expect(remote.lastModels['task1'], isA<Task>());
    });

    test('a remote registry of another container does not reset the local rows', () async {
      final domain = await seedOfflineDomain();
      final registry = await confirmLocally(domain);
      // Локально подтверждена ещё и 1: головы различаются, и код без
      // проверки принадлежности уходил бы в деструктивный «ahead» -
      // на origin/main этот тест красный.
      registry.addNewTransaction(Transaction.zero('me', 'details', 'creation', [domain.id], 'path'));
      await localStorage.storeItem(registry);
      // Битый маршрут / чужой реестр под этим id: принадлежность не та -
      // сброс невозможен, локальные строки не трогаем, запись не уходит.
      final foreign = Registry(parentId: 'me');
      foreign.addNewTransaction(Transaction.zero('me', 'details', 'creation', ['me'], 'path'));
      remote.lastRegistries[registry.id!] = foreign;
      r.requestRegistryReconcile();
      await r.runSyncForTest();
      expect(remote.reads, [registry.id]);
      expect(localStorage.registriesMap.containsKey(registry.id), isTrue);
      expect(localStorage.registriesMap[registry.id]?.lastTransactionIndex, 1);
      expect(remote.lastModels['domain1'], isNull);
    });

    test('an echo of our own write is not read back from the server', () async {
      // Собственная запись бампает lastIdx и возвращает событие подписки:
      // дельта нулевая, чтение реестра не выполняется вовсе (метаданные +
      // lastIdx + транзакция экономятся на каждом собственном изменении).
      final domain = await seedOfflineDomain();
      final registry = await confirmLocally(domain);
      remote.lastRegistries[registry.id!] = registry.copyWith();
      await r.onRemoteRegistryChange(registry.id!, remoteLastIdx: 0);
      expect(remote.reads, isEmpty);
    });

    test('a watch event ahead of the local head reads the delta', () async {
      final domain = await seedOfflineDomain();
      final registry = await confirmLocally(domain);
      // Сервер ушёл вперёд на одну транзакцию: дельта читается и доезжает
      // до локальных строк.
      final advanced = Registry(id: registry.id!, parentId: domain.id);
      advanced.addNewTransaction(Transaction.zero('me', 'details', 'creation', [domain.id], 'path'));
      advanced.addNewTransaction(Transaction.zero('me', 'details', 'creation', [domain.id], 'path'));
      remote.lastRegistries[registry.id!] = advanced;
      await r.onRemoteRegistryChange(registry.id!, remoteLastIdx: 1);
      expect(remote.reads, [registry.id]);
      expect(localStorage.registriesMap[registry.id]?.lastTransactionIndex, 1);
    });
  });

  // Удаление отвергнуто правилами: локально модель не трогаем, удаление из
  // очереди убираем - иначе оно навсегда блокировало бы исходящие записи.
  group('Deletion rejected', () {
    test('a rejected deletion does not block outgoing saves', () async {
      final localStorage = MockLocalStorage();
      final remote = RejectingDeleteRemoteStorage();
      final r = Repository(localStorage: localStorage, remoteStorages: {'rs': remote});
      Map<String, dynamic>? denied;
      final listenerId = r.addSyncListener((id, item) {}, (local, remoteItems) {}, (items) => denied = items);
      final user = User(id: 'me', name: 'me');
      final gone = User(id: 'gone', name: 'gone');
      r.subscribeToSync(gone.id, listenerId);
      await r.saveModel(user, null, false);
      r.deleteModel(gone);
      await r.runSyncForTest();
      expect(r.outgoingDeletes, isEmpty);
      expect(localStorage.deleteItemCallCount, 0); // «нет прав на удаление - нельзя удалять локально»
      expect(denied, isNotNull);
      expect(denied!.keys, ['gone']);
      expect(remote.lastModels['me'], isNotNull); // запись уехала в том же цикле
      expect(r.outgoingChanges, isEmpty);
    });
  });

  // Отказ первой записи нового контейнера: удалённого реестра ещё нет, и
  // сравнение голов по длине не распознавало отказ - каждая итерация строила
  // новый registryId и снова получала permission-denied (шторм в logcat,
  // синк навсегда висел на мьютексе).
  group('Write denied for a new container', () {
    test('rolls back once instead of looping on permission-denied', () async {
      final localStorage = MockLocalStorage();
      final remote = DenyingRemoteStorage()..deny = true;
      final r = Repository(localStorage: localStorage, remoteStorages: {'rs': remote});
      var deniedCalls = 0;
      final listenerId = r.addSyncListener((id, item) {}, (local, remoteItems) {}, (items) => deniedCalls++);
      final user = User(id: 'me', name: 'me');
      r.subscribeToSync(user.id, listenerId);
      final result = await r.syncWithRemoteStorage({user.id: user});
      expect(result, 0);
      expect(deniedCalls, 1);
      expect(localStorage.clearHistoryQueueHeadCallCount, 1);
    });

    test('a denied batch publishes no push intents', () async {
      // Откатанные правки не «уехали в облако»: исходящие слушатели
      // (push-интерты) и sync-слушатели не вызываются.
      final localStorage = MockLocalStorage();
      final remote = DenyingRemoteStorage()..deny = true;
      final r = Repository(localStorage: localStorage, remoteStorages: {'rs': remote});
      final notified = <List<Model>>[];
      r.addOutgoingSyncListener(notified.add);
      await r.saveModel(User(id: 'me', name: 'me'), null, false);
      await r.runSyncForTest();
      expect(notified, isEmpty);
      expect(r.outgoingChanges, isEmpty);
    });

    test('a local registry ahead of the server requests a reconcile instead of a rollback', () async {
      final localStorage = MockLocalStorage();
      final remote = StaleDenyingRemoteStorage();
      final r = Repository(localStorage: localStorage, remoteStorages: {'rs': remote});
      var deniedCalls = 0;
      final listenerId = r.addSyncListener((id, item) {}, (local, remoteItems) {}, (items) => deniedCalls++);
      final user = User(id: 'me', name: 'me');
      // Локально «подтверждён» реестр, которого на сервере нет: транзакция
      // строится поверх несуществующей головы и отвергается правилами.
      final registry = Registry(parentId: user.id);
      registry.addNewTransaction(Transaction.zero('me', 'details', 'creation', [user.id], 'path'));
      user.registryId = registry.id!;
      localStorage.lastModels[user.id] = user;
      localStorage.lastRegistries[registry.id!] = registry;
      r.subscribeToSync(user.id, listenerId);
      await expectLater(
        r.syncWithRemoteStorage({user.id: user}),
        throwsA(isA<RemoteStorageUnavailable>().having((e) => e.code, 'code', 'stale-local-registry')),
      );
      // Отката нет: правки на месте, пачка ждёт сверки в следующем цикле.
      expect(deniedCalls, 0);
      expect(localStorage.clearHistoryQueueHeadCallCount, 0);
      expect((localStorage.lastModels[user.id] as User?)?.registryId, registry.id);
      expect(r.reconcilePendingForTest, isTrue);
    });
  });
}

Future<void> _waitFor(
  bool Function() condition, {
  String because = 'condition',
  int timeout = 5000,
}) async {
  final sw = Stopwatch()..start();
  while (!condition() && sw.elapsedMilliseconds < timeout) {
    await Future<void>.delayed(const Duration(milliseconds: 10));
  }
  expect(condition(), isTrue, reason: 'Timed out waiting: $because');
}

/// Транспорт, который по флагу «не подтверждает» запись: нет сети, нет аккаунта.
class UnavailableRemoteStorage extends MockRemoteStorage {
  bool unavailable = false;

  /// Код RemoteStorageUnavailable, которым транспорт отвечает на запись.
  String code = 'offline';

  /// Есть ли соединение с сервером (по умолчанию моки «в сети»).
  bool connected = true;

  @override
  bool get isConnected => connected;

  @override
  Future<int> saveItems(Map<String, dynamic> items, {Map<String, Map<String, Set<String>>> deletions = const {}}) async {
    if (unavailable) throw RemoteStorageUnavailable(code);
    return super.saveItems(items, deletions: deletions);
  }

  @override
  Future<int> deleteItems(Map<String, dynamic> items) async {
    if (unavailable) throw RemoteStorageUnavailable(code);
    return super.deleteItems(items);
  }
}

/// Транспорт, запись которого не отвечает: для теста watchdog-таймаута.
class HangingRemoteStorage extends MockRemoteStorage {
  @override
  Future<int> saveItems(
    Map<String, dynamic> items, {
    Map<String, Map<String, Set<String>>> deletions = const {},
  }) async {
    await Completer<int>().future;
    return items.length;
  }
}

/// Транспорт с управляемым состоянием соединения/авторизации.
class ReconnectingRemoteStorage extends TrackingRemoteStorage {
  final connectionController = StreamController<bool>.broadcast();

  @override
  bool isAuthenticated = true;

  @override
  bool get isReady => isAuthenticated;

  @override
  Stream<bool> get connection => connectionController.stream;
}

/// Транспорт со счётчиком чтений и управляемой готовностью.
class CountingRemoteStorage extends TrackingRemoteStorage {
  bool ready = true;
  int getItemsCalls = 0;

  @override
  bool get isReady => ready;

  @override
  Future<Map<String, Model>> getItems(List ids) async {
    getItemsCalls++;
    return {};
  }
}

/// Транспорт с управляемой подпиской на реестры: отказ - по команде теста.
class FailingWatchRemoteStorage extends TrackingRemoteStorage {
  final controllers = <StreamController<RegistryChangeEvent>>[];
  int watchCalls = 0;

  @override
  bool isAuthenticated = true;

  @override
  bool get isReady => true;

  @override
  Stream<RegistryChangeEvent> watchRegistries(List<String> ids) {
    watchCalls++;
    final controller = StreamController<RegistryChangeEvent>();
    controllers.add(controller);
    return controller.stream;
  }
}

/// Репозиторий-шпион: записывает вызовы [Repository.onRemoteRegistryChange] -
/// тест проверяет, что события после остановки подписок не обрабатываются.
class SpyRegistryRepository extends Repository {
  SpyRegistryRepository({super.localStorage, super.remoteStorages});

  final processedRegistryIds = <String>[];

  @override
  Future<void> onRemoteRegistryChange(
    String registryId, {
    int? remoteLastIdx,
    String? meshDeviceId,
  }) async {
    processedRegistryIds.add(registryId);
    await super.onRemoteRegistryChange(
      registryId,
      remoteLastIdx: remoteLastIdx,
      meshDeviceId: meshDeviceId,
    );
  }
}

/// Транспорт, умеющий отвечать на одиночное чтение реестра.
class ReconcileRemoteStorage extends MockRemoteStorage {
  bool ready = true;
  Object? readError;
  final reads = <String>[];

  @override
  bool get isReady => ready;

  @override
  bool get canReadRegistries => true;

  @override
  Future<Registry?> readRegistry(String id, {int count = 1}) async {
    reads.add(id);
    if (readError != null) throw readError!;
    return lastRegistries[id]?.copyWith();
  }

  @override
  Future<Map<String, Registry>> readRegistries({
    List<String>? ids,
    List<(String id, int? count)>? idsCounts,
    int count = 1,
  }) async {
    // Зеркало транспорта: readRegistries маршрутизируется через readRegistry
    // (там же фиксируются reads - иначе routed-чтения невидимы для тестов).
    final registries = <String, Registry>{};
    final requests =
        idsCounts ?? [for (final id in (ids ?? [])) (id, count)];
    for (final (id, c) in requests) {
      final registry = await readRegistry(id, count: c ?? count);
      if (registry != null) registries[id] = registry;
    }
    return registries;
  }
}

/// Сервер отвергает любую запись (несуществующая голова реестра).
class StaleDenyingRemoteStorage extends MockRemoteStorage {
  @override
  Future<int> saveItems(Map<String, dynamic> items, {Map<String, Map<String, Set<String>>> deletions = const {}}) async {
    throw RemoteStorageWriteCollision('permission-denied', 403);
  }
}

/// Сервер отвергает удаления правилами, записи принимает.
class RejectingDeleteRemoteStorage extends MockRemoteStorage {
  @override
  Future<int> deleteItems(Map<String, dynamic> items) async {
    throw RemoteStorageWriteCollision('permission-denied', 403);
  }
}

class ThrowingSaveRemoteStorage extends TrackingRemoteStorage {
  @override
  Future<int> saveItems(
    Map<String, dynamic> items, {
    Map<String, Map<String, Set<String>>> deletions = const {},
  }) async {
    throw Exception('saveItems failed');
  }
}

/// Транспорт для сценария полной синхронизации: обычный MockRemoteStorage,
/// но пока шлюз [gate] закрыт (closeGate), каждый saveItems висит на нем -
/// тест держит синхронизацию mid-flight; флаг [deny] эмулирует отказ
/// в доступе (пользователь исключен из домена). Все вызовы saveItems
/// записываются.
class GatedRemoteStorage extends DenyingRemoteStorage {
  /// Изначально открыт: базовая синхронизация проходит свободно.
  Completer<void> gate = Completer<void>()..complete();

  void closeGate() {
    gate = Completer<void>();
  }

  void openGate() {
    if (!gate.isCompleted) gate.complete();
  }

  final List<Map<String, dynamic>> saveItemsCalls = [];

  @override
  Future<int> saveItems(
    Map<String, dynamic> items, {
    Map<String, Map<String, Set<String>>> deletions = const {},
  }) async {
    saveItemsCalls.add(Map<String, dynamic>.from(items));
    await gate.future;
    return super.saveItems(items, deletions: deletions);
  }

  final List<Map<String, dynamic>> deleteItemsCalls = [];

  @override
  Future<int> deleteItems(Map<String, dynamic> items) async {
    deleteItemsCalls.add(Map<String, dynamic>.from(items));
    for (final id in items.keys) {
      lastModels.remove(id);
    }
    return items.length;
  }
}
