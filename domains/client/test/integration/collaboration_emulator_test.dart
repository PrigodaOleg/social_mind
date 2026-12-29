// Integration test for the two-user collaboration scenario against the
// Firebase Local Emulator Suite (Auth + Realtime Database).
//
// Requires running emulators:
//   firebase emulators:start --only auth,database --project closers-test
// and runs on the web platform only (firebase plugins need a real platform):
//   flutter test --platform chrome test/integration/collaboration_emulator_test.dart \
//     --dart-define=RUN_EMULATOR_TESTS=true
//
// Conventions follow test/integration/firebase_emulator_test.dart.

@TestOn('browser')
library collaboration_emulator_test;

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
import 'package:kinnee/timeline/graph_resolver.dart';

// Проект, порты и хост эмуляторов задаёт харнесс (tool/emulator_env.sh →
// emulator_dart_defines); умолчания равны значениям по умолчанию харнесса.
const project = String.fromEnvironment('EMULATOR_PROJECT', defaultValue: 'closers-test');
const authPort = int.fromEnvironment('EMULATOR_AUTH_PORT', defaultValue: 9099);
const dbPort = int.fromEnvironment('EMULATOR_DB_PORT', defaultValue: 9000);
const emulatorHost = String.fromEnvironment('EMULATOR_HOST', defaultValue: 'localhost');

// Minimal in-memory LocalStorage sufficient for Repository.syncWithRemoteStorage.
// Same as in firebase_emulator_test.dart.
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
      // Зеркало IsarStorage (см. test/testing/memory_local_storage.dart):
      // реестр ищется по СТРОКАМ (registryBox.parentId), а не по полю
      // registryId модели. Экземпляры контейнера без registryId - штатная
      // ситуация (linkTo/экспонирование пишут копии, синк ставит id только
      // на отправляемый экземпляр); field-based resolution вилку реестра
      // маскировал: пачка уходила в новый реестр, транзакции которого никто
      // не смотрит (шаг 37, список задач не доезжал до партнёра).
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

// MemoryLocalStorage с per-user ящиками настроек и секретов (зеркало
// IsarStorage) и с ОЧЕРЕДЬЮ ИСТОРИИ (базой ребейза): встроенный MemoryLocalStorage
// очереди не ведет (tombstones удаленных ключей map-полей не считаются -
// _buildMapDeletions по пустой базе не находит старое состояние). Сценарию
// слияния нужны оба: вход существующим (tryLogin берет настройки из box) и
// tombstone снятия ссылки на временного пользователя (parents/<temp> = null).
class MergeLocalStorage extends MemoryLocalStorage {
  final settingsByUser = <String, Map<String, dynamic>>{};
  final secretsByUser = <String, Map<String, dynamic>>{};
  final historyQueue = <String, Model>{};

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

  @override
  Future<int> storeItems(Map<String, dynamic> items) async {
    // База для 3-way ребейза (зеркало test/testing/memory_local_storage.dart
    // и IsarStorage): состояние ДО изменения, putIfAbsent - повторные записи
    // в окне базу не затирают.
    for (final id in items.keys) {
      final item = items[id];
      if (item is Model) {
        historyQueue.putIfAbsent(id, () => modelsMap[id] ?? item);
      }
    }
    return super.storeItems(items);
  }

  @override
  Map<String, dynamic> getNextItemsFromHistoryQueue() {
    // Неразрушающее чтение head-пакета (как в IsarStorage).
    return Map<String, dynamic>.from(historyQueue);
  }

  @override
  void clearHistoryQueueHead() {
    // Слитое/отправленное состояние становится базой следующего окна.
    for (final id in modelsMap.keys) {
      final model = modelsMap[id];
      if (model != null) historyQueue[id] = model;
    }
  }

  @override
  void confirmHistoryQueueHead(Iterable<String> modelIds) {
    // Зеркало IsarStorage/test/testing (шаг 57): pend -> base только для
    // перечисленных id; без копии - строка снимается. Собственная очередь
    // (поле затеняет родительский) - иначе родительский confirm писал бы в
    // чужой map и база здесь оставалась замороженной (баг #199).
    for (final id in modelIds.toSet()) {
      final cur = modelsMap[id];
      if (cur != null) {
        historyQueue[id] = cur;
      } else {
        historyQueue.remove(id);
      }
    }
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

  // Firebase-приложения «устройств» (по одному на пользователя).
  final deviceApps = <FirebaseApp>[];

  setUpAll(() async {
    app = await _initApp('collaboration-test');
    auth = fb_auth.FirebaseAuth.instanceFor(app: app);
    auth.useAuthEmulator(emulatorHost, authPort);
    db = fb_db.FirebaseDatabase.instanceFor(app: app);
    db.useDatabaseEmulator(emulatorHost, dbPort);
    // Clean the database from previous runs (requires an authenticated user).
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
    for (final deviceApp in deviceApps) {
      await deviceApp.delete();
    }
    await app.delete();
  });

  // Creates a repository for a "device" of the given user, registered in the
  // emulator with a stable secret. Uses createUserAndAuth with secrets.
  //
  // Каждое «устройство» - своё Firebase-приложение со своей авторизацией.
  // Правила доступа персонифицированы (16.12.2026): модель пользователя
  // пишет и свой инбокс читает только владелец, поэтому два пользователя в
  // одном приложении (одна авторизация - последний вошедший) не изображают
  // два устройства.
  Future<(TestRepository, User)> createUserAndRepo(String userId) async {
    final deviceApp = await _initApp('collab-$userId');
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
    // user.storageKey must point to the connected storage so the repository
    // routes user- and domain-scoped models to it.
    final user = User(id: userId, name: userId, storageKey: 'FirebaseRealtimeDatabase');
    await localStorage.storeItems({user.id: user});
    repository.myId = user.id;
    // Register the user in the remote storage with a derived password.
    await fs.createUserAndAuth(user.id, 'secret-$userId');
    // Point the user's default remote storage at the already-initialized
    // Firebase app of this test, then start the sync timer. Without init()
    // the repository stays in the pre-init state and debounced (non-immediate)
    // saves never reach remote.
    user.settings['remote_storages'] = {
      'FirebaseRealtimeDatabase': {'instance': deviceApp.name}
    };
    user.secrets['remote_storages']['FirebaseRealtimeDatabase']['hashed_password'] = 'secret-$userId';
    await repository.init();
    return (repository, user);
  }

  group('two-user collaboration against emulator', () {
    test('task created by A assigned to B becomes visible and completable by B',
        () async {
      final (repoA, userA) = await createUserAndRepo(
          'ua${DateTime.now().millisecondsSinceEpoch}');
      final (repoB, userB) = await createUserAndRepo(
          'ub${DateTime.now().millisecondsSinceEpoch}');

      // Model.linkTo/linkFrom сохраняют модели через статический
      // Repository.instance - в приложении репозиторий один, в этом тесте
      // два. Перед действиями актёра синглтон обязан указывать на его
      // репозиторий, иначе его модели попадают в чужую очередь, и чужая
      // авторизация пишет чужую User-модель (правила доступа такое
      // отвергают - и правильно).
      Repository.instance = repoA;
      // A creates a domain with participants [A, B].
      final domain = Domain(
        originatorId: userA.id,
        title: 'collab',
        storageKey: 'FirebaseRealtimeDatabase',
      );
      domain.participantsIds.addAll([userA.id, userB.id]);
      await repoA.saveModels([domain, userA], null, true);

      // A saves a Task assigned to B inside the domain.
      final task = Task(
        title: 'shared task',
        originatorId: userA.id,
        executorId: userB.id,
      );
      task.link(from: domain);
      domain.link(to: task);
      await repoA.saveModels([task, domain], null, true);
      // immediate-запись будит таймер синхронизации, но не ждет ее: без
      // явного прогона чтение B гонится с асинхронным _delayedSync.
      await repoA.runSyncForTest();

      // B syncs and sees the task (deterministic pull, not realtime streams).
      final seen = await repoB.getModelNow<Task>(task.id);
      expect(seen, isNotNull, reason: 'B must see the task created by A');
      expect(seen!.executorId, userB.id);
      expect(seen.isCompleted, isFalse);

      // B pulls the task's parent domain (and its registry) into local
      // storage: without them the repository cannot route the task to the
      // domain's remote storage and would fork a new registry instead of
      // appending to A's chain.
      final remoteB0 = repoB.connectedStorages['FirebaseRealtimeDatabase']!;
      final parentDomainId = seen.parents.keys.first;
      final parentDomain = await repoB.getModelNow<Domain>(parentDomainId);
      expect(parentDomain, isNotNull, reason: 'B must see the parent domain');
      final domainRegistry =
          await remoteB0.readRegistry(parentDomain!.registryId);
      expect(domainRegistry, isNotNull,
          reason: 'B must see the domain registry');
      await repoB.localStorage.storeItems({
        domainRegistry!.id!: domainRegistry,
        parentDomain.id: parentDomain,
      });

      Repository.instance = repoB;
      // B updates the task: isCompleted = true.
      final updated = seen.copyWith(isCompleted: true);
      updated.link(from: parentDomain);
      parentDomain.link(to: updated);
      await repoB.saveModels([updated, parentDomain], null, true);

      // A reads and sees completion. A has its own (stale, local-first) copy,
      // so verify the completion through the remote storage, polling until
      // B's debounced sync lands.
      final remoteA = repoA.connectedStorages['FirebaseRealtimeDatabase']!;
      Model? readBack;
      for (var i = 0; i < 100 && readBack is! Task; i++) {
        final item = await remoteA.getItem(id: task.id);
        if (item is Task && item.isCompleted) readBack = item;
        if (readBack is! Task) {
          await Future.delayed(const Duration(milliseconds: 200));
        }
      }
      expect(readBack, isNotNull, reason: 'A must see the task completed by B');
      expect((readBack as Task).isCompleted, isTrue);
    });

    test('InvitationService acquaintance round trip between two repositories',
        () async {
      final (repoA, userA) = await createUserAndRepo(
          'ia${DateTime.now().millisecondsSinceEpoch}');
      final (repoB, userB) = await createUserAndRepo(
          'ib${DateTime.now().millisecondsSinceEpoch}');

      final serviceA = InvitationService(repoA);
      final serviceB = InvitationService(repoB);

      // Синглтон для Model.linkTo: см. комментарий в первом сценарии.
      Repository.instance = repoB;
      // B scans A's QR and sends an acquaintance invitation to A.
      final send = await serviceB.sendAcquaintanceInvitation(
        initiatorId: userA.id,
        initiatorName: userA.name,
        storageKey: 'FirebaseRealtimeDatabase',
        storageInstance: project,
      );
      // Честный исход (P0-8): запись подтверждена эмулятором - отправлено.
      expect(send.sent, isTrue, reason: 'emulator storage is ready, the write must be confirmed');
      expect(send.confirmed, isNotEmpty);
      final invitation = send.invitation;
      expect(invitation.inviteeId, userA.id);

      Repository.instance = repoA;
      // A accepts incoming invitations: a mutual domain must be created.
      final domains = await serviceA.acceptAcquaintanceInvitations();
      expect(domains, isNotEmpty,
          reason: 'A must accept the invitation sent by B');
      final domain = domains.first;
      expect(domain.participantsIds, containsAll([userA.id, userB.id]));
      // createMutualDomain зовет saveModels(immediate: true), но immediate
      // лишь будит таймер синхронизации, не ждет ее - прогоняем явно.
      await repoA.runSyncForTest();

      // B sees the shared domain too. The domain lands in the remote storage
      // asynchronously (debounced sync), so poll for it.
      final remoteB = repoB.connectedStorages['FirebaseRealtimeDatabase']!;
      Domain? seen;
      for (var i = 0; i < 100 && seen == null; i++) {
        final item = await remoteB.getItem(id: domain.id);
        if (item is Domain) seen = item;
        if (seen == null) {
          await Future.delayed(const Duration(milliseconds: 200));
        }
      }
      expect(seen, isNotNull, reason: 'B must see the shared domain');
      expect(seen!.participantsIds, containsAll([userA.id, userB.id]));

      // A renames the shared domain; B must see the new title through the
      // remote model. rename идет через copyWith (продуктовый путь) - копия
      // обязана нести parents/children, иначе запись теряет маршрутизацию.
      final renamed = domain.copyWith(title: 'renamed-by-test');
      await repoA.saveModels([renamed], null, true);
      await repoA.runSyncForTest();
      String? remoteTitle;
      for (var i = 0; i < 100 && remoteTitle != 'renamed-by-test'; i++) {
        final item = await remoteB.getItem(id: domain.id) as Domain?;
        remoteTitle = item?.title;
        if (remoteTitle != 'renamed-by-test') {
          await Future.delayed(const Duration(milliseconds: 200));
        }
      }
      expect(remoteTitle, 'renamed-by-test',
          reason: 'B must see the domain rename');
    });
    test('domain invite: A invites C, B approves, C joins the existing domain',
        () async {
      final stamp = DateTime.now().millisecondsSinceEpoch;
      final (repoA, userA) = await createUserAndRepo('ga$stamp');
      final (repoB, userB) = await createUserAndRepo('gb$stamp');
      final (repoC, userC) = await createUserAndRepo('gc$stamp');

      final serviceA = InvitationService(repoA);
      final serviceB = InvitationService(repoB);
      final serviceC = InvitationService(repoC);

      // Парный домен A+B (как после знакомства)
      Repository.instance = repoA;
      final (:domain, :created) = await serviceA.createMutualDomain(
          otherUserId: userB.id, otherUserName: userB.name);
      expect(created, isTrue);
      await repoA.runSyncForTest();

      // A приглашает C: кворум пары («все согласны») требует голоса B -
      // предложение pending, в инбоксе C ещё ничего нет
      final sent = await serviceA.inviteToDomain(
        domain: domain,
        contact: Contact(userId: userC.id, name: userC.name),
      );
      expect(sent.sent, isTrue,
          reason: 'emulator storage is ready, the write must be confirmed');
      expect(sent.invitation.status, InvitationStatus.pending);

      // B видит предложение по индексу и соглашается - закрывает кворум
      // и доставляет приглашение в инбокс C
      Repository.instance = repoB;
      final remoteB = repoB.connectedStorages['FirebaseRealtimeDatabase']!;
      Domain? domainB;
      for (var i = 0; i < 100 && domainB == null; i++) {
        domainB = await remoteB.getItem(id: domain.id) as Domain?;
        if (domainB == null) {
          await Future.delayed(const Duration(milliseconds: 200));
        }
      }
      expect(domainB, isNotNull);
      final proposals = await serviceB.readDomainProposals(domain.id);
      expect(proposals.length, 1);
      expect(proposals.first.authoredByMe, isFalse);
      final voted = await serviceB.voteOnDomainProposal(proposals.first, domainB!);
      expect(voted, isTrue);

      // C: приглашение в инбоксе - уже approved; «Принять» = присоединение
      Repository.instance = repoC;
      final incoming = await serviceC.readIncomingInvitations();
      expect(incoming.length, 1);
      expect(incoming.first.status, InvitationStatus.approved);
      final joined = await serviceC.acceptIncomingInvitation(incoming.first.id);
      expect(joined, isNotNull);
      final canonicalJson = await repoC.connectedStorages['FirebaseRealtimeDatabase']!
          .readRaw('invitations/${incoming.first.id}');
      expect(Invitation.fromJson(canonicalJson!).status, InvitationStatus.accepted);
      await repoC.runSyncForTest();

      // Домен на сервере получил C в participantsIds (пачка присоединения)
      final remoteA = repoA.connectedStorages['FirebaseRealtimeDatabase']!;
      Domain? seen;
      for (var i = 0; i < 100 && seen == null; i++) {
        final item = await remoteA.getItem(id: domain.id) as Domain?;
        if (item != null && item.participantsIds.contains(userC.id)) {
          seen = item;
        } else {
          await Future.delayed(const Duration(milliseconds: 200));
        }
      }
      expect(seen, isNotNull,
          reason: 'C must appear in the domain participants after joining');
      // Каноническая запись - accepted (MemoryLocalStorage харнесса не умеет
      // operational-хранилище исходящих, поэтому статус сверяем по raw-записи)
      final authorCanonicalJson =
          await remoteA.readRaw('invitations/${incoming.first.id}');
      expect(Invitation.fromJson(authorCanonicalJson!).status,
          InvitationStatus.accepted);
      // Контакт C на пригласившего создан (решение 23.12.2026)
      expect(serviceC.contactNameFor(userA.id), userA.name);
    });
    test('TaskList created by A in the shared domain reaches B without any task',
        () async {
      final (repoA, userA) = await createUserAndRepo(
          'la${DateTime.now().millisecondsSinceEpoch}');
      final (repoB, userB) = await createUserAndRepo(
          'lb${DateTime.now().millisecondsSinceEpoch}');

      // A creates the shared domain with participants [A, B].
      Repository.instance = repoA;
      final domain = Domain(
        originatorId: userA.id,
        title: 'pair',
        storageKey: 'FirebaseRealtimeDatabase',
      );
      domain.participantsIds.addAll([userA.id, userB.id]);
      final meA = repoA.me;
      domain.link(from: meA);
      meA.link(to: domain);
      await repoA.saveModels([domain, meA], null, true);
      await repoA.runSyncForTest();

      // B joins the domain (acceptDomainInvitation path): reads the domain
      // and its registry from remote, links itself and saves [domain, meB],
      // then updates the registry watches - exactly like the product code.
      Repository.instance = repoB;
      final remoteB = repoB.connectedStorages['FirebaseRealtimeDatabase']!;
      final domainB = await remoteB.getItem(id: domain.id) as Domain;
      expect(domainB.registryId, isNotEmpty,
          reason: 'A must have synced the domain before B joins');
      final registryB = await remoteB.readRegistry(domainB.registryId);
      expect(registryB, isNotNull, reason: 'B must read the domain registry');
      await repoB.localStorage.storeItems({registryB!.id!: registryB});
      final meB = repoB.me;
      meB.domainsIds.add(domain.id);
      domainB.link(from: meB);
      meB.link(to: domainB);
      await repoB.saveModels([domainB, meB], null, true);
      await repoB.updateRegistryWatches();
      await repoB.runSyncForTest();

      // The prod mechanism of the missed delivery (step 37): a domain
      // instance WITHOUT registryId overwrites the stored one. In the app
      // this is routine - the UI and linkTo/exposition save copies taken
      // before a sync cycle put the registry id only on the SENT instance
      // of the batch. Simulate exactly such an instance: links and
      // storageKey in place, registryId empty.
      await repoB.localStorage.storeItems({
        domain.id: domainB.copyWith(registryId: ''),
      });

      // App restart: registry watch subscriptions live in the process
      // memory and are rebuilt from the stored state on login/reconnect.
      await repoB.stopWatchingRegistries();
      await repoB.updateRegistryWatches();

      // A creates a TaskList in the shared domain
      // (DomainContentView._createTaskList: domain.linkTo(list)).
      Repository.instance = repoA;
      final list = TaskList(title: 'shopping');
      await domain.linkTo(list);
      await repoA.runSyncForTest();

      // B creates nothing and pulls nothing: the domain registry watch
      // (onRemoteRegistryChange) must bring the new list and the updated
      // domain.children in. Poll B's local storage, not the remote.
      TaskList? seenList;
      for (var i = 0; i < 100 && seenList == null; i++) {
        seenList = repoB.localStorage.getItem(id: list.id) as TaskList?;
        if (seenList == null) {
          await Future.delayed(const Duration(milliseconds: 200));
        }
      }
      final seenDomain = repoB.localStorage.getItem(id: domain.id) as Domain?;
      expect(seenList, isNotNull,
          reason: 'B must receive the TaskList created by A before any task '
              'exists in it (domain registry watch)');
      expect(seenDomain?.children.keys, contains(list.id),
          reason: 'B must see the new list in domain.children');

      // Control: A adds a task to the list. The reported prod symptom is
      // that THIS transaction finally delivers both the list and the task.
      final task = Task(title: 'milk', originatorId: userA.id);
      list.addTask(task);
      task.link(from: list);
      list.link(to: task);
      await repoA.saveModels([task, list], null, true);
      await repoA.runSyncForTest();
      Task? seenTask;
      for (var i = 0; i < 100 && seenTask == null; i++) {
        seenTask = repoB.localStorage.getItem(id: task.id) as Task?;
        if (seenTask == null) {
          await Future.delayed(const Duration(milliseconds: 200));
        }
      }
      expect(seenTask, isNotNull, reason: 'B must receive the task created by A');
      expect(repoB.localStorage.getItem(id: list.id), isNotNull,
          reason: 'the list must stay in B local storage after the task');
    });

    test('exposition: A keeps originals, B receives only masked copies',
        () async {
      final (repoA, userA) = await createUserAndRepo(
          'xa${DateTime.now().millisecondsSinceEpoch}');
      final (repoB, userB) = await createUserAndRepo(
          'xb${DateTime.now().millisecondsSinceEpoch}');

      // A creates a shared domain with participants [A, B] and joins it
      // (domainsIds is what the exposition reads).
      final domain = Domain(
        originatorId: userA.id,
        title: 'expo',
        storageKey: 'FirebaseRealtimeDatabase',
      );
      domain.participantsIds.addAll([userA.id, userB.id]);
      final meA = repoA.me;
      // Как в приложении (createMutualDomain): ссылка domainsIds у
      // пользователя требует у домена parents/<user> - иначе правила
      // отвергают весь батч.
      domain.link(from: meA);
      meA.link(to: domain);
      await repoA.saveModels([domain, meA], null, true);

      // A's personal task: a list under the user, the task in the list.
      final list = TaskList(title: 'personal');
      list.link(from: meA);
      meA.link(to: list);
      // Даты - по часам: горизонт «Занят» считается от DateTime.now().
      final today = DateTime.now();
      final start =
          DateTime(today.year, today.month, today.day + 3, 10);
      final task = Task(
        title: 'secret personal task',
        originatorId: userA.id,
        timeRange: TimeRange(start: start, end: start.add(const Duration(hours: 1))),
      )..categoryLabel = 'Work';
      list.addTask(task);
      task.link(from: list);
      list.link(to: task);
      await repoA.saveModels([list, task, meA], null, true);

      // A's state, shared with the domain.
      final sleep = SleepState(
        title: 'secret state title',
        description: 'secret state details',
        ownerId: userA.id,
      )..sharedDomainIds.add(domain.id);
      sleep.link(from: meA);
      meA.link(to: sleep);
      await repoA.saveModels([sleep, meA], null, true);

      // The exposition hooks run in microtasks after each save: let them
      // write the copies, then flush everything A has queued. A rejected
      // batch (permission-denied) would leave nothing for B to read.
      await Future<void>.delayed(Duration.zero);
      await repoA.runSyncForTest();

      final profileId = Exposition.profileId(userA.id, domain.id);
      final busyId = Exposition.busyCopyId(task.id, domain.id);
      final stateCopyId = Exposition.stateCopyId(sleep.id, domain.id);

      // B reads A's domain cluster: separate masked models, not originals.
      final profile = await repoB.getModelNow<MemberProfile>(profileId);
      expect(profile, isNotNull, reason: 'B must receive the member profile');
      expect(profile!.userId, userA.id);
      expect(profile.parents.keys.toList(), [domain.id]);

      final busy = await repoB.getModelNow<Task>(busyId);
      expect(busy, isNotNull, reason: 'B must receive the busy copy');
      expect(busy!.isExpositionCopy, isTrue);
      expect(busy.sourceId, task.id);
      expect(busy.title, isEmpty); // masked: no title
      expect(busy.participantIds, [userA.id]);
      expect(busy.timeRange?.start, start);
      expect(busy.categoryLabel, 'Work');

      final stateCopy = await repoB.getModelNow<SleepState>(stateCopyId);
      expect(stateCopy, isNotNull, reason: 'B must receive the state copy');
      expect(stateCopy!.isExpositionCopy, isTrue);
      expect(stateCopy.title, isEmpty);
      expect(stateCopy.description, isEmpty);
      expect(stateCopy.ownerId, userA.id);

      final seenDomain = await repoB.getModelNow<Domain>(domain.id);
      expect(seenDomain?.children.keys,
          containsAll([profileId, busyId, stateCopyId]));
      // That B cannot read A's originals is enforced by the RTDB access
      // rules, not by the client; the emulator runs the sanitized production
      // rules, whose root is still open.
    });

    test('temporary user merge: clusters re-parent to the existing account '
        'and reach the partner device', () async {
      final stamp = DateTime.now().millisecondsSinceEpoch;

      // Устройство A: временный пользователь («Попробовать»). Локальное
      // хранилище - с per-user ящиками настроек (как IsarStorage): вход
      // существующим со слиянием берет настройки из box (tryLogin).
      final appA = await _initApp('collab-mt$stamp');
      deviceApps.add(appA);
      fb_auth.FirebaseAuth.instanceFor(app: appA)
          .useAuthEmulator(emulatorHost, authPort);
      fb_db.FirebaseDatabase.instanceFor(app: appA)
          .useDatabaseEmulator(emulatorHost, dbPort);
      final storageA = MergeLocalStorage();
      final fsA = FirebaseStorage();
      await fsA.init(appA.name);
      final repoTemp = TestRepository(
        localStorage: storageA,
        remoteStorages: {'FirebaseRealtimeDatabase': fsA},
      );
      final tempUser = User(
        id: 'mt$stamp',
        name: '',
        storageKey: 'FirebaseRealtimeDatabase',
      );
      await storageA.storeItems({tempUser.id: tempUser});
      repoTemp.myId = tempUser.id;
      await fsA.createUserAndAuth(tempUser.id, 'secret-${tempUser.id}');
      tempUser.settings['remote_storages'] = {
        'FirebaseRealtimeDatabase': {'instance': appA.name},
      };
      tempUser.secrets['remote_storages']['FirebaseRealtimeDatabase']
          ['hashed_password'] = 'secret-${tempUser.id}';
      await repoTemp.init();

      // Устройство B: существующий пользователь. Учетка создается продуктовым
      // путем (поздняя регистрация при первом логине) - пароль выводится
      // scrypt из секрета и ИНСТАНСА. Инстанс у обоих устройств - проект
      // эмулятора (в проде один инстанс на тип), поэтому вывод пароля
      // совпадает и tryLogin устройства A подходит к этой учетке.
      final appB = await _initApp('collab-me$stamp');
      deviceApps.add(appB);
      fb_auth.FirebaseAuth.instanceFor(app: appB)
          .useAuthEmulator(emulatorHost, authPort);
      fb_db.FirebaseDatabase.instanceFor(app: appB)
          .useDatabaseEmulator(emulatorHost, dbPort);
      final storageB = MergeLocalStorage();
      final fsB = FirebaseStorage();
      await fsB.init(appB.name);
      final repoB = TestRepository(
        localStorage: storageB,
        remoteStorages: {'FirebaseRealtimeDatabase': fsB},
      );
      final userB = User(
        id: 'me$stamp',
        name: 'Existing',
        storageKey: 'FirebaseRealtimeDatabase',
      );
      await storageB.storeItems({userB.id: userB});
      repoB.myId = userB.id;
      await storageB.setUserSettings(userB.id, {
        'remote_storages': {
          'FirebaseRealtimeDatabase': {'instance': project},
        },
      });
      Repository.instance = repoB;
      expect(await repoB.tryLogin(userB.id, 'secret-${userB.id}'), isTrue,
          reason: 'поздняя регистрация создает учетку с продуктовым паролем');
      await repoB.asyncSetMe(userB);
      // Модель существующего - на сервере (слиянию есть что принимать),
      // подписка на свой реестр - установлена.
      await repoB.saveModels([userB], null, true);
      await repoB.runSyncForTest();
      await repoB.updateRegistryWatches();

      // Временный пользователь создал домен (он участник), личный список
      // задач с задачей - как в сценарии шага 52 - и список В ДОМЕНЕ с
      // задачей, назначенной себе (F3 из user-scenario #190: после слияния
      // такие задачи пропадали с личного дня вошедшего).
      Repository.instance = repoTemp;
      final domain = Domain(
        originatorId: tempUser.id,
        title: 'Гости',
        storageKey: 'FirebaseRealtimeDatabase',
        participantsIds: [tempUser.id],
      );
      // Как в продукте: User.link(to: Domain) кладет домен в domainsIds.
      domain.link(from: tempUser);
      tempUser.link(to: domain);
      final list = TaskList(title: 'Покупки');
      list.link(from: tempUser);
      tempUser.link(to: list);
      final task = Task(originatorId: tempUser.id, title: 'Чай');
      list.addTask(task);
      task.link(from: list);
      list.link(to: task);
      // Список домена (domain.linkTo(list)) с задачей, назначенной себе.
      final lessons = TaskList(title: 'Уроки');
      lessons.link(from: domain);
      domain.link(to: lessons);
      final homework = Task(
        originatorId: tempUser.id,
        title: 'Домашка',
        executorId: tempUser.id,
        participantIds: [tempUser.id],
        timeRange: TimeRange(
          start: DateTime(2030, 1, 2, 15),
          end: DateTime(2030, 1, 2, 16),
        ),
      );
      lessons.addTask(homework);
      homework.link(from: lessons);
      lessons.link(to: homework);
      await repoTemp.saveModels(
          [domain, list, task, lessons, homework, tempUser], null, true);
      await repoTemp.runSyncForTest();

      // Данные временного на сервере под его учеткой.
      final remoteB = repoB.connectedStorages['FirebaseRealtimeDatabase']!;
      Domain? tempDomainOnServer;
      for (var i = 0; i < 100 && tempDomainOnServer == null; i++) {
        tempDomainOnServer = await remoteB.getItem(id: domain.id) as Domain?;
        if (tempDomainOnServer == null) {
          await Future.delayed(const Duration(milliseconds: 200));
        }
      }
      expect(tempDomainOnServer, isNotNull,
          reason: 'данные временного синхронизированы под его учеткой');
      expect(tempDomainOnServer!.parents.containsKey(tempUser.id), isTrue);

      // Логин существующим со слиянием на устройстве A: настройки
      // существующего из per-user box (инстанс - проект эмулятора), личность
      // хранилищ - вошедший (asyncSetMe), затем слияние - как в приложении.
      await storageA.setUserSettings(userB.id, {
        'remote_storages': {
          'FirebaseRealtimeDatabase': {'instance': project},
        },
      });
      Repository.instance = repoTemp;
      expect(await repoTemp.tryLogin(userB.id, 'secret-${userB.id}'), isTrue,
          reason: 'пароль выводится из секрета и инстанса - совпадает с учеткой');
      final existingOnA = await repoTemp.getModelNow<User>(userB.id);
      expect(existingOnA, isNotNull,
          reason: 'модель существующего приехала с сервера');
      await repoTemp.asyncSetMe(existingOnA!);

      expect(await repoTemp.mergeLocalUserData(tempUser.id), isTrue,
          reason: 'у временного есть свои кластеры');
      await repoTemp.runSyncForTest();

      // Сервер: домен переродитель в кластер существующего - ссылка на
      // временного заменена (модель User пишет только владелец, в пачке
      // слияния ее быть не могло).
      Domain? mergedOnServer;
      for (var i = 0; i < 100 && mergedOnServer == null; i++) {
        final item = await remoteB.getItem(id: domain.id) as Domain?;
        if (item != null && item.parents.containsKey(userB.id)) {
          mergedOnServer = item;
        } else {
          await Future.delayed(const Duration(milliseconds: 200));
        }
      }
      expect(mergedOnServer, isNotNull,
          reason: 'домен временного переродитель в кластер существующего');
      expect(mergedOnServer!.parents.containsKey(tempUser.id), isFalse,
          reason: 'ссылка на временного заменена ссылкой на вошедшего');

      // F3: ссылки на временного ВНУТРИ кластера перепривязаны на вошедшего
      // - локально и на сервере.
      final mergedTaskA = storageA.getItem(id: homework.id) as Task;
      expect(mergedTaskA.executorId, userB.id,
          reason: 'задача, назначенная временному, стала задачей вошедшего');
      expect(mergedTaskA.participantIds, [userB.id]);
      expect(mergedTaskA.originatorId, userB.id);
      final mergedDomainA = storageA.getItem(id: domain.id) as Domain;
      expect(mergedDomainA.participantsIds, [userB.id],
          reason: 'в домене не остаётся участник-фантом прежнего id');
      Task? reboundOnServer;
      for (var i = 0; i < 100 && reboundOnServer == null; i++) {
        final item = await remoteB.getItem(id: homework.id) as Task?;
        if (item != null && item.executorId == userB.id) {
          reboundOnServer = item;
        } else {
          await Future.delayed(const Duration(milliseconds: 200));
        }
      }
      expect(reboundOnServer, isNotNull,
          reason: 'перепривязанная задача уехала на сервер той же пачкой');
      expect(reboundOnServer!.participantIds, [userB.id]);

      // Видимость на личном таймлайне вошедшего (устройство A): граф
      // собирается как в TimelineBloc - me, его домены и кластеры.
      final graphA = <String, Model>{};
      void collectA(Model model, int depth) {
        if (graphA.containsKey(model.id)) return;
        graphA[model.id] = model;
        if (depth > 4) return;
        for (final childId in <String>[
          ...model.children.keys,
          if (model is TaskList) ...model.tasks.keys,
        ]) {
          final child = storageA.getItem(id: childId);
          if (child is Model) collectA(child, depth + 1);
        }
      }

      collectA(repoTemp.me, 0);
      // Домены пользователя — как в TimelineBloc: в children их нет
      // (User.link(to: Domain) кладёт только domainsIds).
      final meA = repoTemp.me;
      final domainIdsA = <String>{
        ...meA.domainsIds,
        for (final m in graphA.values)
          if (m is Domain) m.id,
      };
      for (final id in domainIdsA) {
        final d = storageA.getItem(id: id);
        if (d is Model) collectA(d, 0);
      }
      T? getA<T extends Model>(String id) =>
          graphA[id] is T ? graphA[id] as T : null;
      final personalA = GraphResolver(getA).resolve(
        mode: TimelineMode.personalFocus,
        focusUserId: userB.id,
      );
      final mineA = personalA.schedulables
          .where((r) => r.model.id == homework.id)
          .toList();
      expect(mineA, hasLength(1),
          reason: 'своя задача после слияния видна на личном таймлайне');
      expect(mineA.single.onThread(userB.id), isTrue);

      // Партнер (устройство B существующего): транзакция слияния доезжает
      // по подписке на реестр пользователя, переехавший кластер дочитывается
      // по domainsIds - как в приложении (bloc'и читают getModels по списку).
      User? delivered;
      for (var i = 0; i < 100; i++) {
        delivered = repoB.localStorage.getItem(id: userB.id) as User?;
        if (delivered != null && delivered.domainsIds.contains(domain.id)) {
          break;
        }
        await Future.delayed(const Duration(milliseconds: 200));
      }
      expect(delivered!.domainsIds, contains(domain.id),
          reason: 'транзакция слияния доставлена партнеру по подписке реестра');
      final seenList = await repoB.getModelNow<TaskList>(list.id);
      expect(seenList, isNotNull, reason: 'список временного дочитан партнером');
      expect(seenList!.parents, contains(userB.id));
      expect(seenList.parents, isNot(contains(tempUser.id)));
      final seenTask = await repoB.getModelNow<Task>(task.id);
      expect(seenTask, isNotNull, reason: 'задача временного дочитана партнером');
      final seenHomework = await repoB.getModelNow<Task>(homework.id);
      expect(seenHomework, isNotNull,
          reason: 'задача из списка домена дочитана партнёром');
      expect(seenHomework!.executorId, userB.id,
          reason: 'партнёр видит задачу уже назначенной вошедшему');
    });
  });
}
