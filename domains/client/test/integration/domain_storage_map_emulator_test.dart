// Integration test for the domain -> storage map (шаг 11 ред. 2) against
// the Firebase Local Emulator Suite (Auth + Realtime Database).
//
// The map (User.domainStorages) routes a domain cluster to a SECOND transport
// while the user cluster stays in the home storage: writes and reads of the
// mapped domain land on the second RTDB namespace, the User model (with the
// map itself) travels through the home one.
//
// Requires running emulators:
//   firebase emulators:start --only auth,database --project closers-test
// and runs on the web platform only (firebase plugins need a real platform):
//   flutter test --platform chrome test/integration/domain_storage_map_emulator_test.dart \
//     --dart-define=RUN_EMULATOR_TESTS=true \
//     --dart-define=EMULATOR_PROJECT2=closers-test-map2
//
// Conventions follow test/integration/collaboration_emulator_test.dart.

@TestOn('browser')
library domain_storage_map_emulator_test;

import 'dart:typed_data';

import 'package:firebase_auth/firebase_auth.dart' as fb_auth;
import 'package:firebase_auth_web/firebase_auth_web.dart' as fb_auth_web;
import 'package:firebase_core/firebase_core.dart';
import 'package:firebase_core_web/firebase_core_web.dart' as fb_core_web;
import 'package:firebase_database/firebase_database.dart' as fb_db;
import 'package:firebase_database_web/firebase_database_web.dart' as fb_db_web;
import 'package:flutter_test/flutter_test.dart';
import 'package:flutter_web_plugins/flutter_web_plugins.dart';

import 'package:kinnee/local_storage/local_storage.dart';
import 'package:kinnee/remote_storage/remote_storage.dart';
import 'package:kinnee/repository/repository.dart';

// Проект, порты и хост эмуляторов задаёт харнесс (tool/emulator_env.sh →
// emulator_dart_defines); EMULATOR_PROJECT2 - второй namespace той же базы.
const project = String.fromEnvironment('EMULATOR_PROJECT', defaultValue: 'closers-test');
const project2 = String.fromEnvironment('EMULATOR_PROJECT2', defaultValue: 'closers-test-map2');
const authPort = int.fromEnvironment('EMULATOR_AUTH_PORT', defaultValue: 9099);
const dbPort = int.fromEnvironment('EMULATOR_DB_PORT', defaultValue: 9000);
const emulatorHost = String.fromEnvironment('EMULATOR_HOST', defaultValue: 'localhost');

// Ключ подключения второго инстанса - формат «тип@инстанс» (шаг 11 ред. 2).
const secondAddress = 'FirebaseRealtimeDatabase@$project2';

// Minimal in-memory LocalStorage sufficient for Repository.syncWithRemoteStorage.
// Same as in collaboration_emulator_test.dart.
class MemoryLocalStorage extends LocalStorage {
  final modelsMap = <String, Model>{};
  final registriesMap = <String, Registry>{};
  final historyQueue = <String, Model>{};
  int clearHistoryQueueHeadCallCount = 0;
  String? _userId;

  @override
  Uint8List? getImage(String id) => null;

  @override
  Future<int> storeItems(Map<String, dynamic> items) async {
    for (final item in items.values) {
      if (item is Model) {
        modelsMap[item.id] = item;
      }
      if (item is Registry) {
        final existing = registriesMap[item.id!];
        if (existing != null) {
          existing.transactions.addAll(item.transactions);
        } else {
          registriesMap[item.id!] = item;
        }
      }
    }
    return items.length;
  }

  @override
  String? getUserId() => _userId;

  @override
  Future<void> setUserId(String userId) async {
    _userId = userId;
  }

  @override
  dynamic getItem({required String id}) => modelsMap[id];

  @override
  Map<String, T> getItems<T>(List<String> ids) {
    final items = <String, T>{};
    for (final id in ids) {
      final item = modelsMap[id];
      if (item is T) items[id] = item as T;
    }
    return items;
  }

  @override
  Registry? getRegistry({String? id, String? parentId, int count = 5}) {
    if (id != null) return registriesMap[id];
    if (parentId != null) {
      // Зеркало IsarStorage: реестр ищется по СТРОКАМ (см. collaboration-сьют).
      for (final registry in registriesMap.values) {
        if (registry.parentId == parentId) return registry;
      }
      final parent = modelsMap[parentId];
      final registryId = switch (parent) {
        User() => parent.registryId,
        Domain() => parent.registryId,
        _ => null,
      };
      return registryId == null || registryId.isEmpty
          ? null
          : registriesMap[registryId];
    }
    return null;
  }

  @override
  Map<String, dynamic> getNextItemsFromHistoryQueue() {
    final items = Map<String, dynamic>.from(historyQueue);
    historyQueue.clear();
    return items;
  }

  @override
  void clearHistoryQueueHead() {
    clearHistoryQueueHeadCallCount++;
  }
}

Future<FirebaseApp> _initApp(String name, String namespace) async {
  return Firebase.initializeApp(
    name: name,
    options: FirebaseOptions(
      apiKey: 'test-api-key',
      appId: '1:1:web:1',
      messagingSenderId: '1',
      projectId: project,
      databaseURL: 'http://$emulatorHost:$dbPort/?ns=$namespace',
    ),
  );
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  // These tests need the Firebase Local Emulator Suite and only work on the
  // web platform. Skip on the default VM platform (plain `flutter test`).
  if (!const bool.fromEnvironment('RUN_EMULATOR_TESTS')) {
    throw Skip('Requires Firebase emulator: '
        'flutter test --platform chrome --dart-define=RUN_EMULATOR_TESTS=true');
  }

  final registrar = Registrar();
  fb_core_web.FirebaseCoreWeb.registerWith(registrar);
  fb_auth_web.FirebaseAuthWeb.registerWith(registrar);
  fb_db_web.FirebaseDatabaseWeb.registerWith(registrar);

  late FirebaseApp app1;
  late FirebaseApp app2;
  late fb_db.FirebaseDatabase db1;
  late fb_db.FirebaseDatabase db2;
  late fb_auth.FirebaseAuth auth1;
  late fb_auth.FirebaseAuth auth2;

  setUpAll(() async {
    app1 = await _initApp('map-test-home', project);
    app2 = await _initApp('map-test-second', project2);
    auth1 = fb_auth.FirebaseAuth.instanceFor(app: app1);
    auth1.useAuthEmulator(emulatorHost, authPort);
    db1 = fb_db.FirebaseDatabase.instanceFor(app: app1);
    db1.useDatabaseEmulator(emulatorHost, dbPort);
    auth2 = fb_auth.FirebaseAuth.instanceFor(app: app2);
    auth2.useAuthEmulator(emulatorHost, authPort);
    db2 = fb_db.FirebaseDatabase.instanceFor(app: app2);
    db2.useDatabaseEmulator(emulatorHost, dbPort);
    // Один Auth-эмулятор на оба namespace (общий проект): пользователь,
    // созданный в «доме», авторизуется и во втором транспорте.
    try {
      await auth1.createUserWithEmailAndPassword(
          email: 'clean@a.aa', password: 'secret123');
    } catch (_) {}
    try {
      await auth1.signInWithEmailAndPassword(
          email: 'clean@a.aa', password: 'secret123');
    } catch (_) {}
    // Базу между сьютами чистит харнесс (REST с токеном владельца, по
    // namespace); попытка остаётся на случай открытого корня.
    try {
      await db1.ref().set(null);
    } catch (_) {}
    try {
      await db2.ref().set(null);
    } catch (_) {}
    await auth1.signOut();
  });

  tearDownAll(() async {
    await app1.delete();
    await app2.delete();
  });

  // Репозиторий «устройства» пользователя: домашнее хранилище (namespace
  // проекта) и второй инстанс того же типа (ключ подключения тип@инстанс).
  // [createUser] - регистрация пользователя в Auth «дома» (второй инстанс -
  // тот же Auth-проект, auth() входит без создания).
  Future<(Repository, MemoryLocalStorage, User)> createUserAndRepo(
    String userId, {
    bool createUser = true,
  }) async {
    final localStorage = MemoryLocalStorage();
    // Свежие транспорты над теми же приложениями: как на другом устройстве.
    final fs1 = FirebaseStorage();
    await fs1.init(app1.name);
    final fs2 = FirebaseStorage();
    await fs2.init(app2.name);
    final repository = Repository(
      localStorage: localStorage,
      remoteStorages: {
        'FirebaseRealtimeDatabase': fs1,
        secondAddress: fs2,
      },
    );
    final user = User(id: userId, name: userId, storageKey: 'FirebaseRealtimeDatabase');
    // Настройки и пароли per-user: логин - после init (authRemoteStorages).
    user.settings['remote_storages'] = {
      'FirebaseRealtimeDatabase': {'instance': app1.name}
    };
    user.secrets['remote_storages']['FirebaseRealtimeDatabase']['hashed_password'] =
        'secret-$userId';
    user.secrets.setDeep(
        'remote_storages.$secondAddress.hashed_password', 'secret-$userId');
    await localStorage.storeItems({user.id: user});
    repository.myId = user.id;
    if (createUser) {
      await fs1.createUserAndAuth(user.id, 'secret-$userId');
    }
    await repository.init();
    return (repository, localStorage, user);
  }

  test('mapped domain cluster is written to and read from the second transport',
      () async {
    final stamp = DateTime.now().millisecondsSinceEpoch;
    final (repoA, _, userA) = await createUserAndRepo('ua$stamp');

    // Домен НЕ в domainsIds: правило domainsIds/$did требует домен в той же
    // записи, оговорка про карту - следующий PR (правила не трогаем). Кластер
    // маршрутизируется картой пользователя.
    final domain = Domain(originatorId: userA.id, title: 'map2', id: 'd$stamp');
    userA.domainStorages[domain.id] = secondAddress;
    final taskList = TaskList(id: 'l$stamp', title: 'List');
    domain.children[taskList.id] = taskList.type;
    taskList.parents[domain.id] = domain.type;
    final task = Task(id: 't$stamp', title: 'shared task', originatorId: userA.id);
    taskList.tasks[task.id] = task.type;
    taskList.children[task.id] = task.type;
    task.parents[taskList.id] = taskList.type;
    domain.children[taskList.id] = taskList.type;

    Repository.instance = repoA;
    // Немедленная отправка после init() - fire-and-forget (_sync.now()):
    // ждём появления кластера во втором транспорте перед чтениями.
    await repoA.saveModels([domain, taskList, task], null, true);
    for (var i = 0; i < 50; i++) {
      if ((await db2.ref().child('models/${domain.id}').get()).exists) break;
      await Future<void>.delayed(const Duration(milliseconds: 20));
    }

    // Кластер домена - во втором транспорте, в домашнем его нет.
    final homeSnap = await db1.ref().child('models/${domain.id}').get();
    expect(homeSnap.exists, isFalse, reason: 'domain must not land on the home storage');
    final secondSnap = await db2.ref().child('models/${domain.id}').get();
    expect(secondSnap.exists, isTrue, reason: 'domain must land on the mapped storage');
    final listSnap = await db2.ref().child('models/${taskList.id}').get();
    expect(listSnap.exists, isTrue);
    // Реестр домена - тоже во втором транспорте.
    final domainRegistryId =
        (await db2.ref().child('models/${domain.id}/registryId').get()).value as String?;
    expect(domainRegistryId, isNotNull);
    expect(
      (await db1.ref().child('registries/$domainRegistryId').get()).exists,
      isFalse,
    );
    expect(
      (await db2.ref().child('registries/$domainRegistryId').get()).exists,
      isTrue,
    );
    // Карта уехала с записью пользователя в домашнее хранилище.
    final storedAddress =
        (await db1.ref().child('models/${userA.id}/domainStorages/${domain.id}').get())
            .value as String?;
    expect(storedAddress, secondAddress);

    // Второе устройство того же пользователя - «перезапуск без карты» (R2):
    // локальная копия me знает свой реестр (без него перезапуск поставил бы
    // me в очередь с генезисом - форк цепочки на доме), карту приносит
    // запись пользователя с домашнего хранилища.
    final (repoB, localB, _) = await createUserAndRepo(
      'ua$stamp',
      createUser: false,
    );
    final homeReader = repoB.connectedStorages['FirebaseRealtimeDatabase']!;
    final e1RegistryId =
        (await db1.ref().child('models/${userA.id}/registryId').get()).value
            as String?;
    if (e1RegistryId != null && e1RegistryId.isNotEmpty) {
      final storedMe = localB.modelsMap[userA.id] as User;
      storedMe.registryId = e1RegistryId;
      final meRegistry = await homeReader.readRegistry(e1RegistryId);
      if (meRegistry != null) {
        await localB.storeItems({meRegistry.id!: meRegistry});
      }
    }
    final listenerId = repoB.addSyncListener((id, item) {}, (l, rr) {});
    // Как в продукте (set me -> _syncModel): me подписан на дефолтный
    // слушатель - приехавшая с дома запись хранится и СТАНОВИТСЯ КЕШЕМ
    // (_adoptMeIfMine); без этого карта доехала бы только в хранилище,
    // а маршрутизация читает кеш - правка ушла бы в дом по легаси-фолбэку.
    repoB.subscribeToSync(userA.id, repoB.defaultSyncSubscriber);
    repoB.subscribeToSync(userA.id, listenerId);
    await repoB.runSyncForTest();
    // Карта приехала с записью пользователя через домашнее хранилище.
    final arrivedMe = localB.modelsMap[userA.id] as User?;
    expect(arrivedMe?.domainStorages[domain.id], secondAddress);
    // Доставка слушателю асинхронна (_findAndCallListeners не awaited):
    // ждём, пока приехавший me станет кешем, иначе маршрутизация правки
    // ниже читает карту старого кеша.
    for (var i = 0;
        i < 50 &&
            (localB.modelsMap[userA.id] == null ||
                !identical(repoB.me, localB.modelsMap[userA.id]));
        i++) {
      await Future<void>.delayed(const Duration(milliseconds: 20));
    }
    expect(repoB.me.domainStorages[domain.id], secondAddress);

    // Устройство B локально получает домен и РЕЕСТР (как при вступлении по
    // приглашению - acceptDomainInvitation читает реестр до сохранения),
    // затем правит задачу: запись и цепочка реестра - во втором транспорте.
    // RTDB отдаёт list-поля словарями - читаем через фабрику транспорта
    // (нормализация до fromJson, как в getItems).
    final domainJson = secondSnap.value as Map;
    final factories = FirebaseStorage().models;
    final domainFactory = factories['Domain']!;
    final domainB = domainFactory(
      normalizeRemoteLists(
        Map<String, dynamic>.from(domainJson),
        domainFactory.jsonListPaths,
      ),
    ) as Domain;
    final taskFactory = factories['Task']!;
    final taskJson =
        (await db2.ref().child('models/${task.id}').get()).value as Map;
    final taskB = taskFactory(
      normalizeRemoteLists(
        Map<String, dynamic>.from(taskJson),
        taskFactory.jsonListPaths,
      ),
    ) as Task;
    // Локально - весь кластер домена (как при вступлении): без списка
    // _getParent не дойдёт до домена и правка ушла бы в дом по фолбэку.
    final listFactory = factories['TaskList']!;
    final listJson =
        (await db2.ref().child('models/${taskList.id}').get()).value as Map;
    final listB = listFactory(
      normalizeRemoteLists(
        Map<String, dynamic>.from(listJson),
        listFactory.jsonListPaths,
      ),
    ) as TaskList;
    // Реестр читаем транспортом устройства B: контракт личности требует
    // доказанной в этом процессе авторизации (свежий безлогинный ридер
    // получил бы not-authenticated).
    final registryB = await repoB.connectedStorages[secondAddress]!
        .readRegistry(domainRegistryId!);
    await localB.storeItems({
      domainB.id: domainB,
      listB.id: listB,
      taskB.id: taskB,
      if (registryB != null) registryB.id!: registryB,
    });
    // title у модели финальный - правим копией (как продукт в шторке задачи).
    final taskEdit = taskB.copyWith(title: 'edited on device B');
    taskEdit.parents[taskList.id] = taskList.type;
    Repository.instance = repoB;
    // Немедленная отправка после init() - fire-and-forget (_sync.now()):
    // ждём подтверждение записи во втором транспорте.
    await repoB.saveModel(taskEdit, null, true);
    for (var i = 0; i < 50; i++) {
      final value =
          (await db2.ref().child('models/${task.id}/title').get()).value;
      if (value == 'edited on device B') break;
      await Future<void>.delayed(const Duration(milliseconds: 20));
    }

    final editedSnap = await db2.ref().child('models/${task.id}/title').get();
    expect(editedSnap.value, 'edited on device B');
    expect(
      (await db1.ref().child('models/${task.id}').get()).exists,
      isFalse,
      reason: 'task edit must not land on the home storage',
    );
  });
}
