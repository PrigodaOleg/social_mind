import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:kinnee/repository/repository.dart';
import 'package:kinnee/remote_storage/remote_storage.dart';
import 'package:kinnee/ui/keys.dart';
import 'package:kinnee/ui/l10n/app_localizations.dart';
import 'package:kinnee/ui/pages/login_user_existing.dart';

import 'fake_local_storage.dart';

// FakeLocalStorage + per-user settings/secrets в памяти (как в
// storage_home_picker_test.dart): настройки экрана логина и выбор «дома»
// персистятся per-user box.
class FakeLocalStorageWithSettings extends FakeLocalStorage {
  final Map<String, Map<String, dynamic>> settingsByUser = {};
  final Map<String, Map<String, dynamic>> secretsByUser = {};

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

// Трекинг-заглушка удаленного хранилища (по образцу TrackingRemoteStorage
// из repository_test.dart): init/auth управляемы, записи/удаления и модели
// на сервере запоминаются.
class HomeTrackingStorage extends RemoteStorage {
  String? initInstance;
  bool initResult = true;
  bool throwOnInit = false;
  // Ветка «нет конфигурации сборки»: init отвечает false и выставляет
  // initUnconfigured (как реальные транспорты).
  bool initUnconfiguredResult = false;

  bool authResult = true;
  bool authInvalidCredential = false;
  bool createThrowsAlreadyExists = false;

  // Модели «на сервере» - их отдаёт getItem/getItems.
  final Map<String, Model> remoteModels = {};

  // Что дошло до хранилища.
  int saveItemsCalls = 0;
  int deleteItemsCalls = 0;
  final Map<String, Model> stored = {};

  @override
  Future<bool> init(
    String instance, {
    String? anonKey,
    Map<String, String>? params,
    String? appName,
  }) async {
    if (throwOnInit) throw Exception('init failed');
    initInstance = instance;
    initUnconfigured = !initResult && initUnconfiguredResult;
    return initResult;
  }

  @override
  Future<bool> auth(String login, String password) async {
    if (authInvalidCredential) throw InvalidCredentialException();
    return authResult;
  }

  @override
  Future<bool> createUserAndAuth(String login, String password) async {
    if (createThrowsAlreadyExists) throw UserAlreadyExistException();
    return true;
  }

  @override
  Future<dynamic> getItem({required String id}) async => remoteModels[id];

  @override
  Future<Map<String, Model>> getItems(List ids) async => Map.fromEntries(
        remoteModels.entries.where((e) => ids.contains(e.key)),
      );

  @override
  Future<int> saveItems(
    Map<String, dynamic> items, {
    Map<String, Map<String, Set<String>>> deletions = const {},
  }) async {
    saveItemsCalls++;
    for (final item in items.values) {
      if (item is Model) stored[item.id] = item;
    }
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
}

// Репозиторий с фабрикой только RTDB-типа, возвращающей НАШ инстанс
// (tryLogin пересобирает сессию через фабрики - так тесты держат инстанс).
class HomeTestRepository extends Repository {
  HomeTestRepository({
    super.localStorage,
    super.remoteStorages,
    this.appwriteStorage,
  }) : testStorage = remoteStorages?['FirebaseRealtimeDatabase']
          as HomeTrackingStorage? ??
          HomeTrackingStorage();

  final HomeTrackingStorage testStorage;

  /// Отдельный инстанс для типа Appwrite: подключается записью в настройки
  /// пользователя (изол home-unavailable, шаг 57 Q4) - фабрика возвращает
  /// НАШ инстанс, как RTDB.
  final HomeTrackingStorage? appwriteStorage;

  @override
  late final knownRemoteStorages = <String, Function()>{
    'FirebaseRealtimeDatabase': () => testStorage,
    if (appwriteStorage != null) 'Appwrite': () => appwriteStorage!,
  };
}

const rtdb = 'FirebaseRealtimeDatabase';

User _homeUser(String id) {
  final user = User(id: id, name: id);
  Repository.applyHomeStorage(user, rtdb);
  return user;
}

void main() {
  group('Home resolver', () {
    test('legacy user with empty storageKey routes to the first connected', () async {
      final other = HomeTrackingStorage();
      final repo = HomeTestRepository(
        localStorage: FakeLocalStorage(),
        remoteStorages: {'Appwrite': other},
      );
      final user = User(id: 'me', name: 'me'); // легаси: storageKey пустой
      repo.me = user;

      // Резолвер «дома» легаси - первое подключённое.
      expect(repo.homeStorageKeyOrEmpty(), 'Appwrite');
      expect(repo.homeStorage(), same(other));

      // Запись легаси уходит в первое подключённое (как раньше).
      await repo.saveModel(user);
      await repo.runSyncForTest();
      expect(other.saveItemsCalls, greaterThanOrEqualTo(1));
      expect(other.stored['me'], isNotNull);
      expect(repo.syncBlockedCode, isNull);
    });

    test('explicit unconnected home: writes and deletes hold, no transfer', () async {
      final other = HomeTrackingStorage();
      final storage = FakeLocalStorage();
      final repo = HomeTestRepository(
        localStorage: storage,
        remoteStorages: {'Appwrite': other},
      );
      final user = _homeUser('me');
      repo.me = user;
      await repo.saveModel(user);

      // Цикл с неподключенным «домом»: кластер ждёт, код выставлен.
      await repo.runSyncForTest();
      expect(repo.syncBlockedCode, 'home-unavailable');
      // Переброса нет: в другое хранилище ничего не ушло, очередь на месте.
      expect(other.saveItemsCalls, 0);
      expect(repo.pendingChangesCount, greaterThanOrEqualTo(1));

      // Удаление тоже не уходит в другое хранилище и не сносит модель
      // локально: она ещё жива на сервере «дома».
      repo.deleteModel(user);
      await repo.runSyncForTest();
      expect(other.deleteItemsCalls, 0);
      expect(repo.syncBlockedCode, 'home-unavailable');
      expect(storage.storedModels['me'], isNotNull);
      expect(repo.pendingChangesCount, greaterThanOrEqualTo(1));

      // «Дом» подключается: удержанное удаление подтверждается его
      // хранилищем, код снимается.
      await repo.selectLoginHomeStorage('me', rtdb);
      expect(repo.homeStorage(), same(repo.testStorage));
      await repo.runSyncForTest();
      expect(repo.testStorage.deleteItemsCalls, 1);
      expect(storage.storedModels['me'], isNull);
      expect(repo.syncBlockedCode, isNull);

      // Правка уезжает в «дом».
      await repo.saveModel(user);
      await repo.runSyncForTest();
      expect(repo.testStorage.saveItemsCalls, 1);
      expect(repo.testStorage.stored['me'], isNotNull);
      expect(repo.syncBlockedCode, isNull);
    });
  // Изоляция home-unavailable (шаг 57 follow-up Q4, #206): раньше holdHome
  // удерживал ВСЁ окно записи - правки чужих маршрутов застревали вместе
  // с «домом». Теперь маршрутируемые уходят частичным окном (partialHome),
  // кластер «дома» ждёт подключения.
  group('home-unavailable isolation', () {
    test('models routed to a connected storage sync while home holds', () async {
      final other = HomeTrackingStorage();
      final repo = HomeTestRepository(
        localStorage: FakeLocalStorage(),
        remoteStorages: {'Appwrite': other},
        appwriteStorage: other,
      );
      final user = _homeUser('me'); // «дом» RTDB - НЕ подключен
      // Appwrite в настройках и секретах: транспорт готов и авторизован,
      // маршрутируемые в него модели уезжают даже при недоступном «доме».
      user.settings = {
        'remote_storages': {
          'FirebaseRealtimeDatabase': {'instance': 'closers-cd24f', 'enabled': false},
          'Appwrite': {'instance': 'kinnee', 'enabled': true},
        },
      };
      user.secrets = {
        'remote_storages': {
          'Appwrite': {'hashed_password': 'pw1'},
        },
      };
      final domain = Domain(
        title: 'elsewhere',
        originatorId: 'me',
        id: 'dom-x',
      );
      // Маршрут домена - подключённое хранилище (карта пользователя, шаг 11).
      user.domainStorages[domain.id] = 'Appwrite';
      repo.me = user;
      await repo.initRemoteStorages();
      await repo.authRemoteStorages();
      await repo.saveModels([user, domain]);

      await repo.runSyncForTest();
      // Изоляция: домен ушёл в подключённое хранилище, User «дома» держится.
      expect(other.saveItemsCalls, greaterThanOrEqualTo(1),
          reason: 'routed model must not be held by the disconnected home');
      expect(other.stored[domain.id], isNotNull);
      expect(repo.testStorage.saveItemsCalls, 0,
          reason: 'home cluster stays queued');
      expect(repo.pendingChangesCount, greaterThanOrEqualTo(1));
      expect(repo.syncBlockedCode, 'home-unavailable');

      // «Дом» подключается: удержанный User уезжает, код снимается.
      await repo.selectLoginHomeStorage('me', rtdb);
      await repo.runSyncForTest();
      expect(repo.testStorage.stored['me'], isNotNull);
      expect(repo.syncBlockedCode, isNull);
    });
  });

    test('empty session with explicit home still reports home-unavailable', () async {
      final repo = HomeTestRepository(localStorage: FakeLocalStorage());
      repo.me = _homeUser('me');
      await repo.runSyncForTest();
      expect(repo.syncBlockedCode, 'home-unavailable');
    });

    test('homeStorageKeyOrEmpty: explicit key wins even if unconnected', () {
      final repo = HomeTestRepository(
        localStorage: FakeLocalStorage(),
        remoteStorages: {'Appwrite': HomeTrackingStorage()},
      );
      repo.me = _homeUser('me');
      // Явный «дом» возвращается как есть (QR знакомства несёт его адрес),
      // даже если в сессии сейчас другое хранилище.
      expect(repo.homeStorageKeyOrEmpty(), rtdb);
      expect(repo.homeStorage(), isNull);
    });

    test('defaultSettings contains only RTDB, no collaborator Appwrite', () {
      final settings = User.defaultSettings();
      final storages = settings.getDeep('remote_storages') as Map;
      expect(storages.keys, [rtdb]);
      expect(storages['Appwrite'], isNull);
    });

    test('getModelNow reads from the home only', () async {
      final home = HomeTrackingStorage()
        ..remoteModels['remote-user'] = User(id: 'remote-user', name: 'remote');
      final other = HomeTrackingStorage()
        ..remoteModels['other-user'] = User(id: 'other-user', name: 'other');
      final repo = HomeTestRepository(
        localStorage: FakeLocalStorage(),
        remoteStorages: {rtdb: home, 'Appwrite': other},
      );
      repo.me = _homeUser('me');

      // Модель из «дома» читается.
      final fromHome = await repo.getModelNow<User>('remote-user');
      expect(fromHome?.id, 'remote-user');

      // Модель, живущая в другом хранилище, НЕ читается (переброса нет).
      final fromOther = await repo.getModelNow<User>('other-user');
      expect(fromOther, isNull);
    });
  });

  group('attemptLogin', () {
    test('success: locally known user resolves from the local copy', () async {
      final storage = FakeLocalStorage();
      storage.storedModels['u1'] = User(id: 'u1', name: 'Ann');
      final repo = HomeTestRepository(localStorage: storage);

      final attempt = await repo.attemptLogin(
        'u1',
        'secret',
        homeStorageKey: rtdb,
      );

      expect(attempt.outcome, LoginOutcome.success);
      expect(attempt.user?.id, 'u1');
    });

    test('success: model is read from the home when unknown locally', () async {
      final repo = HomeTestRepository(localStorage: FakeLocalStorage());
      repo.testStorage.remoteModels['u1'] = User(id: 'u1', name: 'Server copy');

      final attempt = await repo.attemptLogin(
        'u1',
        'secret',
        homeStorageKey: rtdb,
      );

      expect(attempt.outcome, LoginOutcome.success);
      expect(attempt.user?.id, 'u1');
      expect(attempt.user?.name, 'Server copy');
    });

    test('storage unavailable: model cannot be read after auth', () async {
      final repo = HomeTestRepository(localStorage: FakeLocalStorage());

      final attempt = await repo.attemptLogin(
        'u1',
        'secret',
        homeStorageKey: rtdb,
      );

      // auth прошел (заглушка), но модель ни локально, ни на сервере:
      // вход не завершен - недоступно, ничего молчаливого.
      expect(attempt.outcome, LoginOutcome.storageUnavailable);
      expect(attempt.user, isNull);
    });

    test('invalid credentials: unknown id is rejected', () async {
      final repo = HomeTestRepository(localStorage: FakeLocalStorage());
      repo.testStorage.authInvalidCredential = true;

      final attempt = await repo.attemptLogin(
        'stranger',
        'secret',
        homeStorageKey: rtdb,
      );

      // Неизвестный локально id позднюю регистрацию не получает.
      expect(attempt.outcome, LoginOutcome.invalidCredentials);
      expect(repo.testStorage.stored, isEmpty);
    });

    test('invalid credentials: wrong secret for a known user', () async {
      final storage = FakeLocalStorage();
      storage.storedModels['u1'] = User(id: 'u1', name: 'Ann');
      final repo = HomeTestRepository(localStorage: storage);
      repo.testStorage.authInvalidCredential = true;
      repo.testStorage.createThrowsAlreadyExists = true;

      final attempt = await repo.attemptLogin(
        'u1',
        'wrong-secret',
        homeStorageKey: rtdb,
      );

      expect(attempt.outcome, LoginOutcome.invalidCredentials);
    });

    test('storage unavailable: init fails (network/broken settings)', () async {
      final repo = HomeTestRepository(localStorage: FakeLocalStorage());
      repo.testStorage.initResult = false;

      final attempt = await repo.attemptLogin(
        'u1',
        'secret',
        homeStorageKey: rtdb,
      );

      expect(attempt.outcome, LoginOutcome.storageUnavailable);
    });

    test('storage not configured: build lacks the dart-define', () async {
      final repo = HomeTestRepository(localStorage: FakeLocalStorage());
      repo.testStorage
        ..initResult = false
        ..initUnconfiguredResult = true;

      final attempt = await repo.attemptLogin(
        'u1',
        'secret',
        homeStorageKey: rtdb,
      );

      expect(attempt.outcome, LoginOutcome.storageNotConfigured);
    });

    test('missing instance in user settings is unavailable, not build config', () async {
      // Ревью #206: нет instance в настройках ПОЛЬЗОВАТЕЛЯ - это не «не
      // настроено в этой сборке» (вводит диагностику не туда), а
      // недоступность хранилища.
      final storage = FakeLocalStorageWithSettings();
      await storage.setUserSettings('u1', {
        'remote_storages': <String, dynamic>{
          'FirebaseRealtimeDatabase': <String, dynamic>{},
        },
      });
      final repo = HomeTestRepository(localStorage: storage);

      final attempt = await repo.attemptLogin(
        'u1',
        'secret',
        homeStorageKey: rtdb,
      );

      expect(attempt.outcome, LoginOutcome.storageUnavailable);
    });

    test('tryLogin keeps the bool contract over the classified core', () async {
      final repo = HomeTestRepository(localStorage: FakeLocalStorage());
      expect(await repo.tryLogin('u1', 'secret'), isTrue);

      final failing = HomeTestRepository(localStorage: FakeLocalStorage());
      failing.testStorage.authResult = false;
      expect(await failing.tryLogin('u1', 'secret'), isFalse);
    });
  });

  group('Login screen outcomes (D8)', () {
    Future<void> submit(WidgetTester tester, String id, String secret) async {
      await tester.enterText(find.byType(TextField).first, id);
      await tester.pump();
      await tester.enterText(find.byType(TextField).last, secret);
      await tester.pump();
      final button = find.byKey(UiKeys.loginExistingSubmitButton);
      await tester.ensureVisible(button);
      await tester.pump();
      await tester.tap(button);
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 300));
    }

    testWidgets('invalid credentials shows a message, nothing silent', (tester) async {
      final storage = FakeLocalStorageWithSettings();
      final repo = HomeTestRepository(localStorage: storage);
      repo.testStorage.authInvalidCredential = true;
      ({String? userId})? poppedUserId;
      await tester.pumpWidget(
        MaterialApp(
          localizationsDelegates: AppLocalizations.localizationsDelegates,
          supportedLocales: AppLocalizations.supportedLocales,
          home: Builder(
            builder: (context) => TextButton(
              onPressed: () async {
                final result =
                    await Navigator.of(context).push<({User user, String? mergeFromUserId})>(
                  MaterialPageRoute(builder: (_) => LoginUserExistingPage(repo)),
                );
                poppedUserId = (userId: result?.user.id);
              },
              child: const Text('open'),
            ),
          ),
        ),
      );
      await tester.tap(find.text('open'));
      await tester.pumpAndSettle();

      await submit(tester, 'stranger', 'pw');

      expect(
        find.text('Wrong ID or secret — check them and the storage'),
        findsOneWidget,
      );
      expect(poppedUserId, isNull);
    });

    testWidgets('unavailable storage shows a message', (tester) async {
      final storage = FakeLocalStorageWithSettings();
      final repo = HomeTestRepository(localStorage: storage);
      repo.testStorage.throwOnInit = true;
      await tester.pumpWidget(
        MaterialApp(
          localizationsDelegates: AppLocalizations.localizationsDelegates,
          supportedLocales: AppLocalizations.supportedLocales,
          home: Builder(
            builder: (context) => TextButton(
              onPressed: () => Navigator.of(context).push<({User user, String? mergeFromUserId})>(
                MaterialPageRoute(builder: (_) => LoginUserExistingPage(repo)),
              ),
              child: const Text('open'),
            ),
          ),
        ),
      );
      await tester.tap(find.text('open'));
      await tester.pumpAndSettle();

      await submit(tester, 'u1', 'pw');

      expect(
        find.text('Storage is unavailable — check the network and try again'),
        findsOneWidget,
      );
    });

    testWidgets('not-configured storage shows a message', (tester) async {
      final storage = FakeLocalStorageWithSettings();
      final repo = HomeTestRepository(localStorage: storage);
      repo.testStorage
        ..initResult = false
        ..initUnconfiguredResult = true;
      await tester.pumpWidget(
        MaterialApp(
          localizationsDelegates: AppLocalizations.localizationsDelegates,
          supportedLocales: AppLocalizations.supportedLocales,
          home: Builder(
            builder: (context) => TextButton(
              onPressed: () => Navigator.of(context).push<({User user, String? mergeFromUserId})>(
                MaterialPageRoute(builder: (_) => LoginUserExistingPage(repo)),
              ),
              child: const Text('open'),
            ),
          ),
        ),
      );
      await tester.tap(find.text('open'));
      await tester.pumpAndSettle();

      await submit(tester, 'u1', 'pw');

      expect(
        find.text('Storage is not configured in this build'),
        findsOneWidget,
      );
    });

    testWidgets('success pops with the user model', (tester) async {
      final storage = FakeLocalStorageWithSettings();
      storage.storedModels['u1'] = User(id: 'u1', name: 'Ann');
      final repo = HomeTestRepository(localStorage: storage);
      ({String? userId})? popped;
      await tester.pumpWidget(
        MaterialApp(
          localizationsDelegates: AppLocalizations.localizationsDelegates,
          supportedLocales: AppLocalizations.supportedLocales,
          home: Builder(
            builder: (context) => TextButton(
              onPressed: () async {
                final result =
                    await Navigator.of(context).push<({User user, String? mergeFromUserId})>(
                  MaterialPageRoute(builder: (_) => LoginUserExistingPage(repo)),
                );
                popped = (userId: result?.user.id);
              },
              child: const Text('open'),
            ),
          ),
        ),
      );
      await tester.tap(find.text('open'));
      await tester.pumpAndSettle();

      await submit(tester, 'u1', 'pw');
      await tester.pumpAndSettle();

      expect(popped?.userId, 'u1');
      expect(find.byType(LoginUserExistingPage), findsNothing);
    });

    testWidgets('home row is a radio without a checkbox; error clears on typing', (tester) async {
      final storage = FakeLocalStorageWithSettings();
      final repo = HomeTestRepository(localStorage: storage);
      repo.testStorage.authResult = false;
      await tester.pumpWidget(
        MaterialApp(
          localizationsDelegates: AppLocalizations.localizationsDelegates,
          supportedLocales: AppLocalizations.supportedLocales,
          home: LoginUserExistingPage(repo),
        ),
      );
      await tester.enterText(find.byType(TextField).first, 'u1');
      await tester.pump();

      // Строка «дома» - радио (галочки нет, D4): RTDB выбран по умолчанию.
      final firebase = find.widgetWithText(RadioListTile<String>, 'Firebase');
      expect(firebase, findsOneWidget);
      expect(
        tester.widget<RadioListTile<String>>(firebase).groupValue,
        rtdb,
      );

      await submit(tester, 'u1', 'pw');
      expect(
        find.text('Wrong ID or secret — check them and the storage'),
        findsOneWidget,
      );

      // Новое сообщение не дублируется при повторной попытке; ввод ID
      // ошибку гасит.
      await tester.enterText(find.byType(TextField).first, 'u2');
      await tester.pump();
      expect(
        find.text('Wrong ID or secret — check them and the storage'),
        findsNothing,
      );
    });
  });
}
