// Integration test for the capture layer (step 16) against the Firebase
// Local Emulator Suite (Auth + Realtime Database):
// «RawThought в контейнере личного домена синхронизируется между двумя
// Repository» - живое доказательство «новый тип = только клиент, БЕЗ
// передеплоя правил» на правилах main (дизайн 16, 8.3).
//
// Requires running emulators:
//   firebase emulators:start --only auth,database --project closers-test
// and runs on the web platform only (firebase plugins need a real platform):
//   flutter test --platform chrome test/integration/capture_emulator_test.dart \
//     --dart-define=RUN_EMULATOR_TESTS=true
//
// Conventions follow test/integration/collaboration_emulator_test.dart.

@TestOn('browser')
library capture_emulator_test;

import 'package:firebase_auth/firebase_auth.dart' as fb_auth;
import 'package:firebase_auth_web/firebase_auth_web.dart' as fb_auth_web;
import 'package:firebase_core/firebase_core.dart';
import 'package:firebase_core_web/firebase_core_web.dart' as fb_core_web;
import 'package:firebase_database/firebase_database.dart' as fb_db;
import 'package:firebase_database_web/firebase_database_web.dart' as fb_db_web;
import 'package:flutter_test/flutter_test.dart';
import 'package:flutter_web_plugins/flutter_web_plugins.dart';

import 'dart:typed_data';

import 'package:kinnee/local_storage/local_storage.dart';
import 'package:kinnee/remote_storage/remote_storage.dart';
import 'package:kinnee/repository/models/models.dart';
import 'package:kinnee/repository/repository.dart';

// Проект, порты и хост эмуляторов задаёт харнесс (tool/emulator_env.sh →
// emulator_dart_defines); умолчания равны значениям по умолчанию харнесса.
const project =
    String.fromEnvironment('EMULATOR_PROJECT', defaultValue: 'closers-test');
const authPort = int.fromEnvironment('EMULATOR_AUTH_PORT', defaultValue: 9099);
const dbPort = int.fromEnvironment('EMULATOR_DB_PORT', defaultValue: 9000);
const emulatorHost =
    String.fromEnvironment('EMULATOR_HOST', defaultValue: 'localhost');

// Minimal in-memory LocalStorage sufficient for Repository sync
// (зеркало collaboration_emulator_test.dart).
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
        historyQueue.putIfAbsent(item.id, () => modelsMap[item.id] ?? item);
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
      // Зеркало IsarStorage: реестр по СТРОКАМ (registryBox.parentId).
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
  Map<String, dynamic> getNextItemsFromHistoryQueue() =>
      Map<String, dynamic>.from(historyQueue);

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
  late fb_auth.FirebaseAuth auth;

  final deviceApps = <FirebaseApp>[];

  setUpAll(() async {
    app = await _initApp('capture-test');
    auth = fb_auth.FirebaseAuth.instanceFor(app: app);
    auth.useAuthEmulator(emulatorHost, authPort);
    db = fb_db.FirebaseDatabase.instanceFor(app: app);
    db.useDatabaseEmulator(emulatorHost, dbPort);
    // Чистку базы делает харнесс (REST с токеном владельца); попытка
    // остаётся на случай открытого корня.
    try {
      await auth.createUserWithEmailAndPassword(
          email: 'clean@a.aa', password: 'secret123');
    } catch (_) {
      await auth.signInWithEmailAndPassword(
          email: 'clean@a.aa', password: 'secret123');
    }
    try {
      await db.ref().set(null);
    } catch (_) {}
  });

  tearDownAll(() async {
    for (final deviceApp in deviceApps) {
      await deviceApp.delete();
    }
    await app.delete();
  });

  // Создаёт «устройство» пользователя userId: своё Firebase-приложение,
  // своя авторизация, хранилище пользователя = домашнее. [first] - первый
  // прибор пользователя регистрирует УЗ в эмуляторе (createUserAndAuth),
  // второй входит в неё (auth): одна УЗ - одно создание (R: иначе
  // UserAlreadyExistException).
  Future<(TestRepository, User)> createDevice(
    String userId, {
    required bool first,
  }) async {
    final deviceApp = await _initApp('capture-$userId-${first ? 'a' : 'b'}');
    deviceApps.add(deviceApp);
    fb_auth.FirebaseAuth.instanceFor(app: deviceApp)
        .useAuthEmulator(emulatorHost, authPort);
    fb_db.FirebaseDatabase.instanceFor(app: deviceApp)
        .useDatabaseEmulator(emulatorHost, dbPort);
    final localStorage = MemoryLocalStorage();
    final fs = FirebaseStorage();
    await fs.init(deviceApp.name);
    final repository = TestRepository(
      localStorage: localStorage,
      remoteStorages: {'FirebaseRealtimeDatabase': fs},
    );
    final user = User(
        id: userId, name: userId, storageKey: 'FirebaseRealtimeDatabase');
    await localStorage.storeItems({user.id: user});
    repository.myId = user.id;
    if (first) {
      await fs.createUserAndAuth(user.id, 'secret-$userId');
    } else {
      await fs.auth(user.id, 'secret-$userId');
    }
    user.settings['remote_storages'] = {
      'FirebaseRealtimeDatabase': {'instance': deviceApp.name}
    };
    user.secrets['remote_storages']['FirebaseRealtimeDatabase']
        ['hashed_password'] = 'secret-$userId';
    await repository.init();
    return (repository, user);
  }

  group('capture layer against emulator', () {
    test('RawThought в контейнере личного домена синхронизируется между '
        'двумя устройствами одного пользователя', () async {
      final stamp = DateTime.now().millisecondsSinceEpoch;
      final userId = 'cu$stamp';
      // Два устройства ОДНОГО пользователя: первое регистрирует УЗ,
      // второе входит в неё.
      final (repoA, userA) = await createDevice(userId, first: true);
      final (repoB, userB) = await createDevice(userId, first: false);
      expect(userA.id, userB.id);

      // Устройство A: первый захват - личный домен + контейнер + мысль
      // одной пачкой (ensurePersonalDomain), затем синк.
      Repository.instance = repoA;
      final thought = RawThought(
        source: RawThought.sourceVoice,
        status: RawThought.statusRawAudio,
        createdAt: DateTime.utc(2026, 12, 30, 14, 20),
        audioPath: 'thoughts/emulator.wav',
        durationMs: 92400,
        audioBytes: 2956844,
        markers: ['branch:12500', 'important:48210'],
      );
      final ensured = await repoA.ensurePersonalDomain(
        title: 'Личное',
        child: thought,
      );
      expect(ensured.createdDomain, isTrue);
      await repoA.runSyncForTest();

      // A: пачка [домен, контейнер, мысль, me] обязана доехать до сервера
      // (явный цикл синка закрыл дебаунс). Диагностика раскалывает «A не
      // записал» vs «B не прочитал»: если здесь пусто - проблема на A.
      final fsA = repoA.connectedStorages['FirebaseRealtimeDatabase']!;
      User? serverMe;
      var queueAfterSync = repoA.outgoingChanges.length;
      for (var i = 0; i < 50; i++) {
        final item = await fsA.getItem(id: userA.id);
        if (item is User && item.domainsIds.contains(ensured.domain.id)) {
          serverMe = item;
          break;
        }
        queueAfterSync = repoA.outgoingChanges.length;
        await Future<void>.delayed(const Duration(milliseconds: 200));
      }
      expect(serverMe, isNotNull, reason:
          'A: пачка ensurePersonalDomain не доехала до сервера; '
          'очередь после синка: $queueAfterSync');

      // Устройство B того же пользователя: читает сервер ПРЯМО (getItem).
      // getModelNow не годится - он лок-фёрст: локальный сид me (без
      // домена) вернулся бы сразу, сервер никогда не читался бы.
      Repository.instance = repoB;
      final remoteB = repoB.connectedStorages['FirebaseRealtimeDatabase']!;
      User? remoteMe;
      for (var i = 0; i < 50; i++) {
        final item = await remoteB.getItem(id: userB.id);
        if (item is User && item.domainsIds.contains(ensured.domain.id)) {
          remoteMe = item;
          break;
        }
        await Future<void>.delayed(const Duration(milliseconds: 200));
      }
      expect(remoteMe, isNotNull, reason: 'B должен увидеть me с «дома»');
      expect(remoteMe!.domainStorages[ensured.domain.id],
          'FirebaseRealtimeDatabase');
      // Кеш _cachedMe: инстанс из createDevice (без доменов) остался в кеше
      // репозитория при init (память «Repository.me кеширует экземпляр») -
      // обновляем сеттером, он же хранит документ в локальном хранилище.
      repoB.me = remoteMe;

      // B подтягивает кластер домена: домен + его реестр + контейнер +
      // мысли (маршрутизация синка B) - как в collaboration_emulator_test.
      final domainB = await repoB.getModelNow<Domain>(ensured.domain.id);
      expect(domainB, isNotNull, reason: 'B должен увидеть личный домен');
      expect(domainB!.isPersonal, isTrue);
      final domainRegistry = await remoteB.readRegistry(domainB.registryId);
      expect(domainRegistry, isNotNull, reason: 'B должен увидеть реестр');
      final pulled = <String, dynamic>{
        domainRegistry!.id!: domainRegistry,
        domainB.id: domainB,
      };
      final inboxId = domainB.children.entries
          .firstWhere((entry) => entry.value == 'ThoughtInbox')
          .key;
      final inboxServer =
          await repoB.getModelNow<ThoughtInbox>(inboxId) ??
              await remoteB.getItem(id: inboxId) as ThoughtInbox;
      expect(inboxServer.id, ThoughtInbox.idFor(ensured.domain.id),
          reason: 'контейнер не дублируется (v5 id)');
      pulled[inboxServer.id] = inboxServer;
      for (final thoughtId in inboxServer.children.keys) {
        final thoughtServer = await repoB.getModelNow<RawThought>(thoughtId) ??
            await remoteB.getItem(id: thoughtId) as RawThought;
        pulled[thoughtServer.id] = thoughtServer;
      }
      await repoB.localStorage.storeItems(pulled);

      // B собирает инбокс как «Мастерская»: personalDomain ->
      // thoughtInboxOf -> getModels<RawThought>.
      final personalB = repoB.personalDomain();
      expect(personalB, isNotNull);
      expect(personalB!.id, ensured.domain.id);
      final inboxB = repoB.thoughtInboxOf(personalB);
      expect(inboxB, isNotNull);
      expect(inboxB!.id, ThoughtInbox.idFor(ensured.domain.id));
      final thoughtsB = repoB.getModels<RawThought>(
        inboxB.children.keys.toList(),
      );
      expect(thoughtsB, containsPair(thought.id, isA<RawThought>()));
      final seen = thoughtsB[thought.id]!;
      expect(seen.status, RawThought.statusRawAudio);
      expect(seen.markers, ['branch:12500', 'important:48210']);
      expect(seen.durationMs, 92400);
      expect(seen.parents[ensured.inbox.id], 'ThoughtInbox');

      // Устройство B: второй захват (домен уже есть - контейнер-копия +
      // мысль, без пересоздания домена), синк, A дочитывает.
      final second = RawThought(
        source: RawThought.sourceText,
        status: RawThought.statusTranscribed,
        createdAt: DateTime.utc(2026, 12, 30, 15),
        text: 'Со второго устройства',
      );
      final ensured2 = await repoB.ensurePersonalDomain(
        title: 'Личное',
        child: second,
      );
      expect(ensured2.createdDomain, isFalse);
      expect(ensured2.domain.id, ensured.domain.id);
      await repoB.runSyncForTest();

      // A перечитывает мысль B с хранилища (пулл до приезда синка).
      final remoteA = repoA.connectedStorages['FirebaseRealtimeDatabase']!;
      Model? readBack;
      for (var i = 0; i < 100 && readBack is! RawThought; i++) {
        final item = await remoteA.getItem(id: second.id);
        if (item is RawThought) readBack = item;
        if (readBack is! RawThought) {
          await Future<void>.delayed(const Duration(milliseconds: 200));
        }
      }
      expect(readBack, isNotNull, reason: 'A должен увидеть мысль B');
      expect((readBack as RawThought).text, 'Со второго устройства');
      expect(readBack.parents[ensured.inbox.id], 'ThoughtInbox');
    });
  });
}
