// Platform-agnostic auth e2e scenarios shared by the web runner
// (test/e2e/auth_e2e_test.dart, `flutter test --platform chrome`) and the
// native runner (integration_test/auth_e2e_test.dart, iOS simulator /
// android emulator via `flutter test integration_test -d <device>`).
//
// The scenarios exercise the same flows the UI login page drives
// (lib/ui/pages/login.dart):
//   - new user creation + login
//   - existing user login
//   - blank user login
//   - repeated login/logout cycles
//   - negative scenarios (wrong secret, empty secret, unknown user)
//
// They talk to the Firebase Local Emulator Suite over TCP (Auth :9099,
// Realtime Database :9000) with the PRODUCTION security rules applied
// (database/database.rules.json, sanitized by
// tool/prepare_firebase_rules.py — see tool/run_auth_e2e_tests.sh).
library auth_e2e_scenarios;

import 'dart:typed_data';

import 'package:firebase_auth/firebase_auth.dart' as fb_auth;
import 'package:firebase_core/firebase_core.dart';
import 'package:flutter_test/flutter_test.dart';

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

// The default instance name used by User.settings
// ('remote_storages.FirebaseRealtimeDatabase.instance') — Repository.tryLogin
// calls Firebase.app(instance), so the app MUST be registered under this name.
const defaultInstance = 'closers-cd24f';

/// How the host test file registers a test: plain `test()` on the web,
/// `testWidgets()` under integration_test (so results are reported back to
/// the flutter tool by the integration test binding). [timeout] - для
/// долгих сценариев (реальный idle SDK): дефолт flutter_test (30 с) их
/// роняет ещё до первого assert'а. [skip] - булев гейт: ОСТОРОЖНО, брошенный
/// из тела `Skip` integration-раннер считает ОШИБКОЙ теста (run
/// 51635367997), годится только параметр skip:.
typedef RegisterTest = void Function(
  String description,
  Future<void> Function() body, {
  Timeout? timeout,
  dynamic skip,
});

/// Everything the scenarios need from the host file. The getters are lazy:
/// the host initializes Firebase in setUpAll / before the first test.
class AuthE2eContext {
  final FirebaseApp Function() app;
  final fb_auth.FirebaseAuth Function() auth;
  // Independent probe used to poll the emulator from the tests.
  final FirebaseStorage Function() probe;
  // Host where the Firebase emulators listen ('localhost' from the web runner
  // and the iOS simulator, '10.0.2.2' from the android emulator).
  final String emulatorHost;

  const AuthE2eContext({
    required this.app,
    required this.auth,
    required this.probe,
    this.emulatorHost = 'localhost',
  });
}

/// Minimal in-memory LocalStorage (same trick as
/// test/integration/firebase_emulator_test.dart) sufficient for Repository.
class MemoryLocalStorage extends LocalStorage {
  final modelsMap = <String, Model>{};
  final registriesMap = <String, Registry>{};
  final historyQueue = <String, Model>{};
  String? _userId;

  @override
  Uint8List? getImage(String id) => null;

  @override
  Future<int> storeItems(Map<String, dynamic> items) async {
    for (final item in items.values) {
      if (item is Model) {
        modelsMap[item.id] = item;
        historyQueue[item.id] = item;
      }
      if (item is Registry) registriesMap[item.id!] = item;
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
  void clearHistoryQueueHead() {}

  @override
  Future<void> storeItem(dynamic item) async {
    if (item is Model) {
      modelsMap[item.id] = item;
      historyQueue[item.id] = item;
    }
    if (item is Registry) registriesMap[item.id!] = item;
  }

  @override
  Future<void> deleteItem(String id) async {
    modelsMap.remove(id);
  }
}

class TestRepository extends Repository {
  TestRepository({super.localStorage, super.remoteStorages});

  @override
  late final knownRemoteStorages = <String, Function()>{
    'FirebaseRealtimeDatabase': () => FirebaseStorage(),
  };
}

void runAuthE2eScenarios({
  required AuthE2eContext Function() ctx,
  required RegisterTest registerTest,
}) {
  // Signs out on the Firebase side and forgets the local user —
  // the "logout" half of the login/logout cycle.
  Future<void> logout(TestRepository repository) async {
    await ctx().auth().signOut();
    repository.myId = null;
  }

  // The "New user"/"Blank user" UI flows (lib/ui/pages/login.dart):
  // repository.me = user -> initRemoteStorages() -> createUserRemoteStorages().
  // The model itself reaches the remote storage asynchronously (the delayed
  // sync timer), so we wait for it to appear before logging out.
  Future<void> createUserFlow(TestRepository repository, User user) async {
    // Initialize late fields (sync listeners, timer) like the real app does
    // in App.locateUser.
    await repository.init();

    repository.me = user;
    await repository.initRemoteStorages();
    expect(await repository.createUserRemoteStorages(user.secret), isTrue);
    expect(repository.myId, user.id);
    expect(ctx().auth().currentUser?.email, '${user.id}@a.aa');

    // Give the background delayed sync a short grace period, then force a
    // sync round explicitly (syncWithRemoteStorage is @visibleForTesting).
    for (var i = 0; i < 10; i++) {
      final remote = await ctx().probe().getItem(id: user.id);
      if (remote != null) return;
      await Future<void>.delayed(const Duration(seconds: 1));
    }
    final synced = await repository.syncWithRemoteStorage({user.id: user});
    expect(
      synced,
      greaterThan(0),
      reason: 'user ${user.id} must be pushed to the emulator',
    );
  }

  group('auth e2e (new / existing / blank user)', () {
    registerTest('new user: create, login, logout, login again', () async {
      final repository = TestRepository(localStorage: MemoryLocalStorage());
      final user = User(name: 'newbie_e2e');
      user.secret = 'top-secret-${DateTime.now().millisecondsSinceEpoch}';

      await createUserFlow(repository, user);

      // Logout and back in with the secret — the "Existing user" flow.
      await logout(repository);
      expect(ctx().auth().currentUser, isNull);
      expect(await repository.tryLogin(user.id, user.secret!), isTrue);
      expect(ctx().auth().currentUser?.email, '${user.id}@a.aa');
      final restored = await repository.getModelNow<User>(user.id);
      expect(restored, isNotNull);
      expect(restored!.name, 'newbie_e2e');
    });

    registerTest('existing user: login with correct secret', () async {
      final repository = TestRepository(localStorage: MemoryLocalStorage());
      final user = User(name: 'existing_e2e');
      user.secret = 'existing-secret';

      await createUserFlow(repository, user);
      await logout(repository);

      // Fresh repository — simulates a new app run / new device.
      final repository2 = TestRepository(localStorage: MemoryLocalStorage());
      expect(await repository2.tryLogin(user.id, user.secret!), isTrue);
      final restored = await repository2.getModelNow<User>(user.id);
      expect(restored, isNotNull);
      expect(restored!.name, 'existing_e2e');
    });

    registerTest('blank user: creates account with empty name', () async {
      final repository = TestRepository(localStorage: MemoryLocalStorage());
      // The "Blank user" flow on LoginPage.
      final blankUser = User(name: '');
      blankUser.secret = 'blank-secret';
      await createUserFlow(repository, blankUser);

      // The account is a full one: after logout it can be logged back into.
      await logout(repository);
      expect(
        await repository.tryLogin(blankUser.id, blankUser.secret!),
        isTrue,
      );
    });

    registerTest('repeated login/logout cycles (5x)', () async {
      final repository = TestRepository(localStorage: MemoryLocalStorage());
      final user = User(name: 'cycle_e2e');
      user.secret = 'cycle-secret';

      await createUserFlow(repository, user);

      for (var i = 1; i <= 5; i++) {
        await logout(repository);
        expect(
          ctx().auth().currentUser,
          isNull,
          reason: 'cycle $i: after logout',
        );
        expect(
          await repository.tryLogin(user.id, user.secret!),
          isTrue,
          reason: 'cycle $i: login must succeed',
        );
        expect(
          ctx().auth().currentUser?.email,
          '${user.id}@a.aa',
          reason: 'cycle $i: after login',
        );
      }
    });

    // Idle-reconnect: после выхода реестровые подписки сняты и SDK закрывает
    // RTDB-соединение за простой (~60 с, interrupt connection_idle), а
    // событие .info/connected после такого закрытия само не приходит -
    // goOnline() такой interrupt не снимает. Соединение будит проба-чтение
    // .info/connected в FirebaseStorage.goOnline, кик идёт из
    // authRemoteStorages (wakeRemoteStorages) после логина. Быстрый тест
    // «repeated login/logout cycles (5x)» эту дыру не видит: SDK не успевает
    // закрыть соединение. Прод-симптом: выход -> вход «не синхронизирует»
    // до перезапуска приложения.
    // Гейт сценария: в общий CI-сьют выключен. На CI-эмуляторе android
    // транспорт после idle не оживает даже listen-пробой (среда эмулятора:
    // локальная ферма с тем же кодом проходит), а его падение каскадит
    // хвост сьюта (runs 51419153108, 51630089994). Ферма и ручной прогон
    // включают: E2E_IDLE_RELOGIN=1 (харнесс проводит dart-define через
    // emulator_dart_defines). Прод-фикс оживления (listen-probe в goOnline +
    // безусловный кик) не гейтится и гоняется юнитами
    // (firebase_realtime_database_test, repository_test).
    const idleReloginEnabled = bool.fromEnvironment('E2E_IDLE_RELOGIN');
    registerTest(
      'relogin after idle (65s) revives the transport',
      () async {
        final repository = TestRepository(localStorage: MemoryLocalStorage());
        final user = User(name: 'idle_relogin_e2e');
        user.secret = 'idle-secret';

        // Упавший expect не должен травить сьюит: Firebase App один на
        // процесс, auth-сессия переживает тесты. Упавший expect оставлял
        // сессию idle_relogin_e2e залогиненной и репозиторий - с живым
        // таймером синка и сокетами RTDB; хвост сьюта каскадил
        // («negative: empty secret» видел чужого юзера, tearDownAll вис на
        // app.delete() с живыми сокетами; run 51419153108). Поэтому всё
        // тело - в try/finally: выход из сессии и гашение инстансов
        // выполняются и при падении, и на success (return из try).
        try {
          await createUserFlow(repository, user);
          await logout(repository);

          // Реальный idle-таймаут SDK (~60 с): соединение закрывается.
          await Future<void>.delayed(const Duration(seconds: 65));

          expect(await repository.tryLogin(user.id, user.secret!), isTrue);
          final restored = await repository.getModelNow<User>(user.id);
          expect(restored, isNotNull);
          // Полный логин-флоу UI: tryLogin -> asyncSetMe (init + auth + кик).
          await repository.asyncSetMe(restored!);

          // Транспорт оживает без перезапуска: isReady у всех хранилищ
          // (до фикса connected остаётся false навсегда). Окно щедрое:
          // реконнект RTDB-сокета после idle-закрытия на CI-эмуляторе
          // иногда занимает заметно больше 10 с (интермиттент
          // 23.12.2026, run 51419153108 - Expected true / Actual false
          // при рабочем фиксе).
          final deadline = DateTime.now().add(const Duration(seconds: 30));
          while (DateTime.now().isBefore(deadline) &&
              !repository.connectedStorages.values
                  .every((storage) => storage.isReady)) {
            await Future<void>.delayed(const Duration(milliseconds: 200));
          }
          expect(
            repository.connectedStorages.values
                .every((storage) => storage.isReady),
            isTrue,
            reason: 'transport must revive after relogin without app restart',
          );

          // Запись доезжает до remote: правка описания пользователя.
          restored.description =
              'relogged-${DateTime.now().millisecondsSinceEpoch}';
          await repository.saveModel(restored);
          for (var i = 0; i < 30; i++) {
            final remote = await ctx().probe().getItem(id: user.id);
            if (remote is User && remote.description == restored.description) {
              return;
            }
            await Future<void>.delayed(const Duration(seconds: 1));
          }
          fail('user model did not reach the emulator after idle relogin');
        } finally {
          try {
            await logout(repository);
          } catch (e) {
            print('idle-relogin teardown: logout failed: $e');
          }
          // Живые RTDB-сокеты инстансов мешают app.delete() в tearDownAll.
          for (final storage in repository.connectedStorages.values) {
            try {
              storage.dispose();
            } catch (_) {}
          }
        }
      },
      timeout: const Timeout(Duration(minutes: 4)),
      skip: idleReloginEnabled
          ? null
          : true, // reason в reports/42-e2e-relogin-cascade.md
    );

    registerTest('negative: wrong secret is rejected', () async {
      final repository = TestRepository(localStorage: MemoryLocalStorage());
      final user = User(name: 'negative_e2e');
      user.secret = 'right-secret';

      await createUserFlow(repository, user);
      await logout(repository);
      final result = await repository.tryLogin(user.id, 'wrong-secret');

      expect(result, isFalse);

      expect(ctx().auth().currentUser, isNull);
    });

    registerTest('negative: empty secret is rejected', () async {
      final repository = TestRepository(localStorage: MemoryLocalStorage());
      final user = User(name: 'empty_secret_e2e');
      user.secret = 'non-empty';

      await createUserFlow(repository, user);
      await logout(repository);

      final result = await repository.tryLogin(user.id, '');

      expect(result, isFalse);
      expect(ctx().auth().currentUser, isNull);
    });

    registerTest('negative: unknown user id is rejected', () async {
      final repository = TestRepository(localStorage: MemoryLocalStorage());
      await repository.init();

      final result = await repository.tryLogin(
        'no-such-user-${DateTime.now().millisecondsSinceEpoch}',
        'whatever',
      );

      expect(result, isFalse);
      expect(ctx().auth().currentUser, isNull);
    });

    registerTest(
      'existing user on a fresh device: login initializes remote storages',
      () async {
        // Another device created the user: the account and the user model
        // already exist in the remote storage.
        final bootstrap = TestRepository(localStorage: MemoryLocalStorage());
        final user = User(name: 'fresh_device_e2e');
        user.secret = 'fresh-device-secret';
        await createUserFlow(bootstrap, user);
        await logout(bootstrap);

        // Cold start on a fresh device: no local user, no connected storages.
        final fresh = TestRepository(localStorage: MemoryLocalStorage());
        await fresh.init();
        expect(
          fresh.connectedStorages,
          isEmpty,
          reason:
              'repository.init without a local user must not connect storages',
        );

        // The login page flow: enter id + secret, then the post-login step
        // (asyncSetMe instead of the fire-and-forget `set me`).
        expect(await fresh.tryLogin(user.id, user.secret!), isTrue);
        // The model is GUARANTEED to be in the emulator (createUserFlow polls
        // the probe or pushes it with an explicit sync round before logout),
        // but a single read can still come back empty on a loaded CI runner:
        // getItem swallows transport errors and returns null (timeout, or
        // permission after the signOut/signIn token swap on the shared
        // Firebase app). Poll instead of one read.
        User? tryingUser;
        for (var i = 0; i < 15; i++) {
          tryingUser = await fresh.getModelNow<User>(user.id);
          if (tryingUser != null) break;
          await Future<void>.delayed(const Duration(seconds: 1));
        }
        expect(
          tryingUser,
          isNotNull,
          reason: 'the user model must be readable from the remote storage '
              'after login (grep "FirebaseStorage: getItem" above if null)',
        );
        await fresh.asyncSetMe(tryingUser!);

        // /home prerequisites: me readable immediately, storages connected+authed.
        expect(fresh.myId, user.id);
        expect(
          fresh.me.id,
          user.id,
          reason: 'me must be readable right after set me (store/read race)',
        );
        expect(
          fresh.connectedStorages,
          isNotEmpty,
          reason: 'remote storages must be initialized after login',
        );
        expect(
          ctx().auth().currentUser?.email,
          '${user.id}@a.aa',
          reason: 'remote storages must be authenticated after login',
        );
      },
    );

    registerTest('fresh device: FirebaseStorage.init falls back to the default app', () async {
      // The real app (main.dart) registers Firebase under [DEFAULT] (no name),
      // NOT under the instance name from User.settings - mirror that here.
      // Regression: Firebase.app(instance) threw no-app, tryLogin crashed with
      // an unhandled exception and the login modal never closed (no /home
      // transition) on a real device.
      // On android the native [DEFAULT] already exists (google-services
      // auto-init): the first initializeApp registers it dart-side, and with
      // different options throws duplicate-app - the app is still usable.
      // (The web runner has no native auto-init; the catch is a no-op there.)
      late FirebaseApp defaultApp;
      try {
        defaultApp = await Firebase.initializeApp(
          options: FirebaseOptions(
            // iOS validates options natively (NSException -> crash), so
            // use the well-formed key/appId everywhere.
            apiKey: 'AIzaSyD-9tJkeQsLFVi_9NvNleKzLb42i9SBnPo',
            appId: '1:1234567890123:ios:abcdef0123456789abcdef',
            messagingSenderId: '1',
            projectId: project,
            databaseURL: 'http://${ctx().emulatorHost}:$dbPort/?ns=$project',
          ),
        );
      } on FirebaseException catch (e) {
        if (e.code != 'duplicate-app') rethrow;
        defaultApp = Firebase.app();
      }
      // ignore: unused_local_variable
      defaultApp;
      final storage = FirebaseStorage();
      expect(
        await storage.init('instance-without-app-name'),
        isTrue,
        reason: 'init must fall back to the default Firebase app',
      );
    });

    registerTest(
      'negative: correct secret for wrong user is rejected',
      () async {
        final repository = TestRepository(localStorage: MemoryLocalStorage());
        final user = User(name: 'pair_e2e');
        user.secret = 'pair-secret';

        await createUserFlow(repository, user);
        await logout(repository);

        final result = await repository.tryLogin(
          'other-user-${DateTime.now().millisecondsSinceEpoch}',
          user.secret!,
        );
        expect(result, isFalse);
        expect(ctx().auth().currentUser, isNull);
      },
    );
  });
}
