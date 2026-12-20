
// Integration tests for RemoteStorage (FirebaseStorage) and Repository against
// the Firebase Local Emulator Suite (Auth + Realtime Database).
//
// These tests require running emulators:
//   firebase emulators:start --only auth,database --project closers-test
// (see firebase.json in the project root)
//
// They run on the web platform only (firebase plugins need a real platform):
//   flutter test --platform chrome test_integration
//
// The Realtime Database rules under test are the production ones:
//   database/database.rules.json

@TestOn('browser')
library firebase_emulator_test;

import 'dart:async';
import 'dart:typed_data';

import 'package:firebase_auth/firebase_auth.dart' as fb_auth;
import 'package:firebase_core/firebase_core.dart';
import 'package:firebase_database/firebase_database.dart' as fb_db;
import 'package:firebase_auth_web/firebase_auth_web.dart' as fb_auth_web;
import 'package:firebase_core_web/firebase_core_web.dart' as fb_core_web;
import 'package:firebase_database_web/firebase_database_web.dart' as fb_db_web;
import 'package:flutter_test/flutter_test.dart';
import 'package:flutter_web_plugins/flutter_web_plugins.dart';

import 'package:kinnee/local_storage/local_storage.dart';
import 'package:kinnee/remote_storage/remote_storage.dart';
import 'package:kinnee/repository/models/models.dart';
import 'package:kinnee/repository/repository/repository.dart';

// Проект, порты и хост эмуляторов задаёт харнесс (tool/emulator_env.sh →
// emulator_dart_defines); умолчания равны значениям по умолчанию харнесса.
const project = String.fromEnvironment('EMULATOR_PROJECT', defaultValue: 'closers-test');
const authPort = int.fromEnvironment('EMULATOR_AUTH_PORT', defaultValue: 9099);
const dbPort = int.fromEnvironment('EMULATOR_DB_PORT', defaultValue: 9000);
const emulatorHost = String.fromEnvironment('EMULATOR_HOST', defaultValue: 'localhost');

// Minimal in-memory LocalStorage sufficient for Repository.syncWithRemoteStorage.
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
      return registriesMap[(modelsMap[parentId] as User?)?.registryId];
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

// Repository that builds a real FirebaseStorage for the well-known key.
class TestRepository extends Repository {
  TestRepository({super.localStorage, super.remoteStorages});

  @override
  late final knownRemoteStorages = <String, Function()>{
    'FirebaseRealtimeDatabase': () => FirebaseStorage(),
  };
}

Future<FirebaseApp> _initApp(String name) async {
  return Firebase.initializeApp(
    name: name,
    options: const FirebaseOptions(
      apiKey: 'test-api-key',
      appId: '1:1:web:1',
      messagingSenderId: '1',
      projectId: project,
      databaseURL: 'http://$emulatorHost:$dbPort/?ns=$project',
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

  late FirebaseApp app;
  late fb_db.FirebaseDatabase db;
  late FirebaseStorage storage;

  // Модель пользователя пишет только её владелец (правила доступа RTDB,
  // models/\$mid): перед записью User-модели транспорт входит её аккаунтом.
  // Аккаунты переживают очистку базы между прогонами - поэтому create, а при
  // «уже есть» - вход.
  Future<void> signInAs(String userId) async {
    try {
      await storage.createUserAndAuth(userId, 'secret123');
    } on Exception {
      await storage.auth(userId, 'secret123');
    }
  }

  setUpAll(() async {
    app = await _initApp('integration-test');
    fb_auth.FirebaseAuth.instanceFor(app: app)
        .useAuthEmulator(emulatorHost, authPort);
    db = fb_db.FirebaseDatabase.instanceFor(app: app);
    db.useDatabaseEmulator(emulatorHost, dbPort);
    storage = FirebaseStorage();
    await storage.init(app.name);
    // Clean the database from previous runs (requires an authenticated user).
    final auth = fb_auth.FirebaseAuth.instanceFor(app: app);
    try {
      await auth.createUserWithEmailAndPassword(
          email: 'clean@a.aa', password: 'secret123');
    } catch (_) {
      await auth.signInWithEmailAndPassword(
          email: 'clean@a.aa', password: 'secret123');
    }
    // Запись в корень закрыта правилами доступа (16.12.2026): базу между
    // сьютами чистит харнесс (tool/run_emulator_tests.sh - REST эмулятора с
    // токеном владельца). Попытка остаётся на случай открытого корня.
    try {
      await db.ref().set(null);
    } catch (_) {}
  });

  tearDownAll(() async {
    await app.delete();
  });

  group('FirebaseStorage against emulator', () {
    final login = 'user${DateTime.now().millisecondsSinceEpoch}';

    test('createUserAndAuth + auth', () async {
      expect(await storage.createUserAndAuth(login, 'secret123'), true);
      // Already signed in after creation; sign out and sign in again.
      await fb_auth.FirebaseAuth.instanceFor(app: app).signOut();
      expect(await storage.auth(login, 'secret123'), true);
      expect(fb_auth.FirebaseAuth.instanceFor(app: app).currentUser?.email, '$login@a.aa');
    });

    test('saveItems, getItem, getItems roundtrip for User + Registry', () async {
      await signInAs('u1');
      final user = User(id: 'u1', name: 'alice');
      final registry = Registry(id: 'r1', parentId: user.id);
      user.registryId = registry.id!;
      registry.transactions[0] = Transaction.zero(
        user.id,
        'test',
        'create',
        [user.id],
        '/',
      );

      final saved = await storage.saveItems({'u1': user, 'r1': registry});
      expect(saved, 2);

      final loaded = await storage.getItem(id: 'u1');
      expect(loaded, isA<User>());
      final loadedUser = loaded as User;
      expect(loadedUser.id, 'u1');
      expect(loadedUser.name, 'alice');
      expect(loadedUser.registryId, registry.id);

      final items = await storage.getItems(['u1', 'missing']);
      expect(items.keys, ['u1']);
      expect(items['u1'], isA<User>());
    });

    test('readRegistry returns metadata and transactions', () async {
      final registry = await storage.readRegistry('r1');
      expect(registry, isNotNull);
      expect(registry!.metadata.id, 'r1');
      expect(registry.metadata.parentId, 'u1');
      expect(registry.transactions.keys, contains(0));
      expect(registry.transactions[0]!.changes, contains('u1'));
    });

    test('saveItems appends transactions sequentially (lastIdx)', () async {
      // Правила допускают только продолжение цепочки: prevId новой
      // транзакции обязан ссылаться на id текущей головы (см.
      // database.rules.json, transactions/$tidx). Строим транзакцию
      // от прочитанной головы, а не с нуля.
      final head = await storage.readRegistry('r1');
      final newIndex = head!.lastTransactionIndex! + 1;
      final registry = Registry(id: 'r1', parentId: 'u1');
      registry.transactions[newIndex] = Transaction.fromPrev(
        head.lastTransaction!,
        'u1',
        'test',
        'update',
        ['u1'],
        '/',
      );
      expect(await storage.saveItems({'r1': registry}), 1);

      final snapshot = await db.ref('registries/r1/lastIdx').get();
      expect(snapshot.value, newIndex);
    });

    test('rules reject transaction with wrong index', () async {
      // lastIdx = head+1 (двинут предыдущим тестом), поэтому индекс 5
      // отвергается правилами: 5 != lastIdx+1 и реестр не пуст.
      expect(
        () => db.ref('registries/r1/transactions/5/id').set('bad'),
        throwsA(anyOf(
          isA<Exception>(),
          isA<Exception>(),
        )),
      );
    });

    test('deleteItems removes models', () async {
      await signInAs('u2');
      final user = User(id: 'u2', name: 'bob');
      // Rules require a model to be referenced by its registry transaction.
      final registry = Registry(id: 'r2', parentId: user.id);
      user.registryId = registry.id!;
      registry.transactions[0] = Transaction.zero(
        user.id,
        'test',
        'create',
        [user.id],
        '/',
      );
      expect(await storage.saveItems({'u2': user, 'r2': registry}), 2);
      expect(await storage.getItem(id: 'u2'), isNotNull);
      expect(await storage.deleteItems({'u2': user}), 1);
      expect(await storage.getItem(id: 'u2'), isNull);
    });

    test('deep model field edit (no parent change) is accepted', () async {
      // Правка поля модели в глубине иерархии (Domain -> TaskList -> Task),
      // без изменения парентов: запись идет одной пачкой с транзакцией
      // реестра родителя-контейнера (Domain) - правило models/$mid для
      // дочерней модели требует только parents.hasChildren(), сама транзакция
      // продолжает цепочку реестра. Deep-правка НЕ отвергается.
      final domain = Domain(id: 'd9', title: 'D9', originatorId: 'u1');
      final taskList = TaskList(id: 'tl9', title: 'TL9');
      final task = Task(id: 't9', title: 'T9', originatorId: 'u1');
      // Цепочка связей: d9.children[tl9], tl9.parents[d9], tl9.children[t9],
      // t9.parents[tl9].
      domain.link(to: taskList);
      taskList.link(from: domain);
      taskList.link(to: task);
      task.link(from: taskList);
      final user = await storage.getItem(id: 'u1') as User;
      // Контейнер иерархии - домен (реестр u1 по бизнес-правилу контейнеров:
      // реестры есть у User/Domain; транзакции детей фиксируются в реестре
      // домена-родителя, у домена свой реестр rd9).
      final rd9 = Registry(id: 'rd9', parentId: 'd9');
      domain.registryId = 'rd9';
      rd9.transactions[0] = Transaction.zero(
        'd9',
        'test',
        'create',
        ['d9', 'tl9', 't9'],
        '/',
      );
      expect(
        await storage.saveItems({'d9': domain, 'tl9': taskList, 't9': task, 'rd9': rd9}),
        4,
      );
      // Глубокая правка поля task без изменения парентов.
      final head = await storage.readRegistry('rd9');
      final nextIdx = head!.lastTransactionIndex! + 1;
      final tx = Transaction.fromPrev(
        head.lastTransaction!,
        'u1',
        'test',
        'update',
        ['t9'],
        '/',
      );
      final updatedTask = task.copyWith(title: 'T9 edited');
      final regHead = Registry(id: 'rd9', parentId: 'd9');
      regHead.transactions[nextIdx] = tx;
      expect(await storage.saveItems({'t9': updatedTask, 'rd9': regHead}), 2);
      expect((await storage.getItem(id: 't9') as Task).title, 'T9 edited');
    });

    test('rules reject lastIdx jump over +1', () async {
      // Инвариант lastIdx: строго +1 за запись (ревью PR #78). Голова после
      // предыдущего теста >= 1: прыжок на +2 отвергается.
      final head = await storage.readRegistry('rd9');
      final jumped = head!.lastTransactionIndex! + 2;
      expect(
        () => db.ref('registries/rd9/lastIdx').set(jumped),
        throwsA(isA<Exception>()),
      );
    });
  });

  group('Repository + FirebaseStorage integration', () {
    test('syncWithRemoteStorage persists user and registry to emulator',
        () async {
      final localStorage = MemoryLocalStorage();
      final me = User(id: 'me', name: 'me');
      await localStorage.storeItems({me.id: me});
      final fs = FirebaseStorage();
      await fs.init(app.name);
      final repository = TestRepository(
        localStorage: localStorage,
        remoteStorages: {'FirebaseRealtimeDatabase': fs},
      );
      repository.myId = 'me';

      await signInAs('sync_user');
      // Каждый экземпляр транспорта доказывает личность сам (гейт
      // not-authenticated, PR #122): signInAs авторизовал общий storage,
      // а этот fs под его сессией - унаследованная, записи закрыты.
      await fs.auth('sync_user', 'secret123');
      final user = User(id: 'sync_user', name: 'sync_user');
      final saved = await repository.syncWithRemoteStorage({user.id: user});
      expect(saved, 1);

      // Local side got the registry with the first transaction.
      final localRegistry = localStorage.registriesMap[user.registryId]!;
      expect(localRegistry.lastTransactionIndex, 0);
      expect(localStorage.clearHistoryQueueHeadCallCount, 1);

      // Remote side: model and registry are readable through FirebaseStorage.
      final remote = fs;
      final loadedUser = await remote.getItem(id: user.id);
      expect(loadedUser, isA<User>());
      expect((loadedUser as User).name, 'sync_user');
      expect((loadedUser as User).registryId, user.registryId);

      final remoteRegistry = await remote.readRegistry(user.registryId);
      expect(remoteRegistry, isNotNull);
      expect(remoteRegistry!.lastTransactionIndex, 0);
      expect(remoteRegistry.transactions[0]!.changes, contains(user.id));
    });

    test('second sync appends the next transaction', () async {
      final localStorage = MemoryLocalStorage();
      final me = User(id: 'me', name: 'me');
      await localStorage.storeItems({me.id: me});
      final fs = FirebaseStorage();
      await fs.init(app.name);
      final repository = TestRepository(
        localStorage: localStorage,
        remoteStorages: {'FirebaseRealtimeDatabase': fs},
      );
      repository.myId = 'me';

      await signInAs('sync_user2');
      // Каждый экземпляр транспорта доказывает личность сам (см. sync_user).
      await fs.auth('sync_user2', 'secret123');
      var user = User(id: 'sync_user2', name: 'sync_user2');
      await repository.syncWithRemoteStorage({user.id: user});
      user = user.copyWith(name: 'sync_user2_renamed');
      await repository.syncWithRemoteStorage({user.id: user});

      final remote = fs;
      final remoteRegistry = await remote.readRegistry(user.registryId);
      expect(remoteRegistry!.lastTransactionIndex, 1);

      final loadedUser = await remote.getItem(id: user.id) as User;
      expect(loadedUser.name, 'sync_user2_renamed');
    });
  });
}
