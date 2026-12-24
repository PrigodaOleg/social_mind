

import 'dart:async';

import 'package:firebase_auth_platform_interface/firebase_auth_platform_interface.dart';
import 'package:firebase_core/firebase_core.dart';
import 'package:firebase_core_platform_interface/firebase_core_platform_interface.dart';
import 'package:firebase_core_platform_interface/test.dart';
import 'package:firebase_database_platform_interface/src/pigeon/messages.pigeon.dart'
    as pigeon;
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:kinnee/remote_storage/remote_storage.dart' as rs;
import 'package:kinnee/repository/repository.dart' as repo;
import 'package:kinnee/repository/models/models.dart' as models;

/// Модель только для теста: list-поле, о котором транспорт не знает.
/// `Model` - sealed, поэтому наследуемся от конкретной модели.
// ignore: must_be_immutable
class _TaggedContact extends models.Contact {
  static const typeId = '_TaggedContact';
  static const jsonListPaths = ['tags'];

  _TaggedContact.fromJson(super.json)
      : tags = List<String>.from(json['tags'] ?? []),
        super.fromJson();

  @override
  // ignore: overridden_fields
  final String type = typeId;

  List<String> tags;

  @override
  Map<String, dynamic> toJson() => super.toJson()..addAll({'tags': tags});
}

// --- Firebase core mocks ----------------------------------------------------

class MockFirebaseCoreHostApi implements TestFirebaseCoreHostApi {
  @override
  Future<CoreInitializeResponse> initializeApp(
    String appName,
    CoreFirebaseOptions initializeAppRequest,
  ) async {
    return CoreInitializeResponse(
      name: appName,
      options: CoreFirebaseOptions(
        apiKey: '123',
        projectId: '123',
        appId: '123',
        messagingSenderId: '123',
      ),
      pluginConstants: {},
    );
  }

  @override
  Future<List<CoreInitializeResponse>> initializeCore() async {
    return [
      CoreInitializeResponse(
        name: defaultFirebaseAppName,
        options: CoreFirebaseOptions(
          apiKey: '123',
          projectId: '123',
          appId: '123',
          messagingSenderId: '123',
        ),
        pluginConstants: {},
      ),
    ];
  }

  @override
  Future<CoreFirebaseOptions> optionsFromResource() async {
    return CoreFirebaseOptions(
      apiKey: '123',
      projectId: '123',
      appId: '123',
      messagingSenderId: '123',
    );
  }
}

class MockFirebaseAppHostApi implements TestFirebaseAppHostApi {
  @override
  Future<void> delete(String appName) async {}

  @override
  Future<void> setAutomaticDataCollectionEnabled(
      String appName, bool enabled) async {}

  @override
  Future<void> setAutomaticResourceManagementEnabled(
      String appName, bool enabled) async {}
}

// --- Auth mocks -------------------------------------------------------------

class TestFirebaseAuthPlatform extends FirebaseAuthPlatform {
  TestFirebaseAuthPlatform() : super();

  final List<String> createdUsers = [];
  final List<String> signedInUsers = [];
  final List<bool> tokenRequests = [];
  final List<String?> displayNames = [];
  String? currentUserUid = 'user-1';
  // When set, the next createUser/signIn throws FirebaseAuthException with this code.
  String? createUserErrorCode;
  String? signInErrorCode;

  @override
  FirebaseAuthPlatform delegateFor(
          {FirebaseApp? app, Persistence? persistenceType}) =>
      this;

  @override
  FirebaseAuthPlatform setInitialValues(
      {InternalUserDetails? currentUser, String? languageCode}) {
    return this;
  }

  @override
  UserPlatform? get currentUser => currentUserUid == null
      ? null
      : TestUserPlatform(this, currentUserUid!);

  @override
  Future<UserCredentialPlatform> createUserWithEmailAndPassword(
      String email, String password) async {
    if (createUserErrorCode != null) {
      throw FirebaseAuthException(code: createUserErrorCode!);
    }
    createdUsers.add(email);
    return _TestUserCredential(auth: this);
  }

  @override
  Future<UserCredentialPlatform> signInWithEmailAndPassword(
      String email, String password) async {
    if (signInErrorCode != null) {
      throw FirebaseAuthException(code: signInErrorCode!);
    }
    signedInUsers.add(email);
    return _TestUserCredential(auth: this);
  }

  @override
  Future<String?> getIdToken(bool forceRefresh) async {
    tokenRequests.add(forceRefresh);
    return 'token';
  }

  @override
  Future<void> updateDisplayName(String? displayName) async {
    displayNames.add(displayName);
  }
}

class _TestUserCredential extends UserCredentialPlatform {
  _TestUserCredential({required FirebaseAuthPlatform auth})
      : super(
          auth: auth,
          user: TestUserPlatform(
            auth,
            (auth as TestFirebaseAuthPlatform).currentUserUid ?? 'user-1',
          ),
        );
}


class TestUserPlatform extends UserPlatform {
  TestUserPlatform(FirebaseAuthPlatform auth, String uid)
      : super(
          auth,
          _NoopMultiFactor(auth),
          InternalUserDetails(
            userInfo: InternalUserInfo(
              uid: uid,
              isAnonymous: false,
              isEmailVerified: true,
            ),
            providerData: [],
          ),
        );

  @override
  @override
  Future<String> getIdToken(bool forceRefresh, {bool? tokenOnly}) async {
    (auth as TestFirebaseAuthPlatform).tokenRequests.add(forceRefresh);
    return 'test-token';
  }

  @override
  Future<void> updateProfile(Map<String, String?> profile) async {
    print('DEBUG updateProfile: $profile, auth type: ${auth.runtimeType}');
    if (profile['displayName'] != null) {
      final m = auth as TestFirebaseAuthPlatform;
      m.displayNames.add(profile['displayName']!);
    }
  }
}

class _NoopMultiFactor extends MultiFactorPlatform {
  _NoopMultiFactor(FirebaseAuthPlatform auth) : super(auth);
}

// --- Database pigeon mock ---------------------------------------------------

class MockDatabaseApi {
  final List<Map<String, dynamic>> log = [];
  Map<String, Object?> getModelValue = {};
  Map<String, Object?> registryTransactions = {};
  Map<String, Object?> registryMetadata = {};
  Map<String, Object?> registryLastIdx = {};
  PlatformException? updateError;

  static const _prefix =
      'dev.flutter.pigeon.firebase_database_platform_interface.FirebaseDatabaseHostApi.';

  void setUp() {
    void register(String method, Future<Object?> Function(List<Object?>) h) {
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockDecodedMessageHandler<Object?>(
        BasicMessageChannel<Object?>('$_prefix$method',
            pigeon.FirebaseDatabaseHostApi.pigeonChannelCodec),
        (Object? message) async =>
            <Object?>[await h(message! as List<Object?>)],
      );
    }

    register('goOnline', (_) async {
      log.add({'method': 'goOnline'});
      return null;
    });
    register('goOffline', (_) async => null);
    register('setPersistenceEnabled', (_) async => null);
    register('setPersistenceCacheSizeBytes', (_) async => null);
    register('setLoggingEnabled', (_) async => null);
    register('useDatabaseEmulator', (_) async => null);
    register('ref', (args) async {
      final a = args[0]! as pigeon.DatabasePigeonFirebaseApp;
      return pigeon.DatabaseReferencePlatform(path: a.databaseURL ?? '');
    });
    register('refFromURL', (args) async =>
        pigeon.DatabaseReferencePlatform(path: ''));
    register('purgeOutstandingWrites', (_) async => null);

    register('databaseReferenceSet', (_) async => null);
    register('databaseReferenceSetWithPriority', (_) async => null);
    register('databaseReferenceSetPriority', (_) async => null);
    register('databaseReferenceRunTransaction', (_) async => null);
    register('databaseReferenceGetTransactionResult', (_) async => null);
    register('databaseReferenceUpdate', (args) async {
      final request = args[1]! as pigeon.UpdateRequest;
      log.add({'method': 'update', 'value': request.value});
      if (updateError != null) throw updateError!;
      return null;
    });

    register('onDisconnectSet', (_) async => null);
    register('onDisconnectSetWithPriority', (_) async => null);
    register('onDisconnectUpdate', (_) async => null);
    register('onDisconnectCancel', (_) async => null);

    register('queryObserve', (args) async {
      final request = args[1]! as pigeon.QueryRequest;
      log.add({'method': 'queryObserve', 'path': request.path});
      return 'handle-1';
    });
    register('queryKeepSynced', (_) async => null);
    register('queryGet', (args) async {
      final request = args[1]! as pigeon.QueryRequest;
      final path = request.path ?? '';
      log.add({'method': 'queryGet', 'path': path});
      if (path.startsWith('registries/') && path.endsWith('/lastIdx')) {
        final value = registryLastIdx[path.split('/')[1]];
        if (value == null) return <String, Object?>{};
        return {
          'snapshot': {
            'key': 'lastIdx',
            'value': value,
            'priority': null,
            'childKeys': <String>[],
          }
        };
      }
      final txByIndex =
          RegExp(r'^registries/([^/]+)/transactions/(\d+)$').firstMatch(path);
      if (txByIndex != null) {
        // Адресное чтение транзакции readRegistry: путь возвращает ровно ту
        // запись, что стоит под этим индексом.
        final value = registryTransactions[txByIndex.group(2)];
        if (value == null) return <String, Object?>{};
        return {
          'snapshot': {
            'key': txByIndex.group(2),
            'value': value,
            'priority': null,
            'childKeys': value is Map ? value.keys.toList() : <String>[],
          }
        };
      }
      if (path.startsWith('registries/') && path.endsWith('/transactions')) {
        return {
          'snapshot': {
            'key': 'transactions',
            'value': registryTransactions,
            'priority': null,
            'childKeys': registryTransactions.keys.toList(),
          }
        };
      }
      if (path.startsWith('registries/') && path.endsWith('/metadata')) {
        final value = registryMetadata;
        if (value.isEmpty) return <String, Object?>{};
        return {
          'snapshot': {
            'key': 'metadata',
            'value': value,
            'priority': null,
            'childKeys': value.keys.toList(),
          }
        };
      }
      final value = getModelValue[path];
      if (value == null) return <String, Object?>{};
      return {
        'snapshot': {
          'key': path.split('/').last,
          'value': value,
          'priority': null,
          'childKeys': value is Map ? value.keys.toList() : <String>[],
        }
      };
    });
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  late FirebaseApp app;
  late MockDatabaseApi mockDb;
  late TestFirebaseAuthPlatform mockAuth;
  late rs.FirebaseStorage storage;

  setUpAll(() {
    TestFirebaseCoreHostApi.setUp(MockFirebaseCoreHostApi());
    TestFirebaseAppHostApi.setUp(MockFirebaseAppHostApi());
    mockDb = MockDatabaseApi();
    mockDb.setUp();
  });

  setUp(() async {
    FirebaseAuthPlatform.instance = mockAuth = TestFirebaseAuthPlatform();
    mockDb.log.clear();
    mockDb.getModelValue = {};
    mockDb.registryTransactions = {};
    mockDb.registryMetadata = {};
    mockDb.registryLastIdx = {};
    mockDb.updateError = null;
    mockAuth.createUserErrorCode = null;
    mockAuth.signInErrorCode = null;
    app = await Firebase.initializeApp(
      name: 'testApp',
      options: const FirebaseOptions(
        appId: '1:1234567890:android:42424242424242',
        apiKey: '123',
        projectId: '123',
        messagingSenderId: '1234567890',
      ),
    );
    storage = rs.FirebaseStorage();
    await storage.init('testApp');
    // Гейты записи требуют личность, доказанную в этом процессе (сессия
    // Firebase Auth персистентна и может остаться от другого пользователя
    // устройства) - тестовое доказательство без вызова auth(): он попортил
    // бы счётчики мока (signedInUsers).
    storage.debugAuthLogin = 'user-1';
  });

  tearDown(() async {
    await app.delete();
  });

  group('FirebaseStorage init', () {
    test('init sets up database', () async {
      expect(storage.app, app);
    });
  });

  group('FirebaseStorage goOnline', () {
    test('goOnline reaches the platform channel after init', () async {
      expect(mockDb.log.where((e) => e['method'] == 'goOnline'), isEmpty);
      storage.goOnline();
      expect(mockDb.log.where((e) => e['method'] == 'goOnline').length, 1);
    });

    test('goOnline without init is a silent no-op', () async {
      final fresh = rs.FirebaseStorage();
      expect(() => fresh.goOnline(), returnsNormally);
      expect(mockDb.log.where((e) => e['method'] == 'goOnline'), isEmpty);
    });

    test('goOnline schedules a reconnect probe listen on a real path', () async {
      // Соединение, закрытое SDK за простой (connection_idle): goOnline SDK
      // такой interrupt не снимает. Проба - ЛИСТЕН на реальный путь: get() на
      // .info/connected отвечает локально и сокет не открывает (run
      // 51419153108: офлайн-циклы кикали goOnline+get многократно без
      // единого resume). Листен - операция, требующая сервера.
      storage.debugConnected = false;
      storage.goOnline();
      // Проба асинхронная: даём ей дойти до канала.
      bool probeLogged() => mockDb.log.any(
        (e) =>
            e['method'] == 'queryObserve' &&
            e['path'] == 'models/__connection_probe__',
      );
      for (var i = 0; i < 20 && !probeLogged(); i++) {
        await Future<void>.delayed(const Duration(milliseconds: 5));
      }
      // Листен требует сервера: SDK снимает idle-интеррапт и открывает
      // сокет; ответ (пусто или permission-denied анониму) не важен.
      expect(probeLogged(), isTrue);
    });
  });

  group('FirebaseStorage createUserAndAuth / auth', () {
    test('createUserAndAuth calls createUserWithEmailAndPassword', () async {
      final result = await storage.createUserAndAuth('vasya', 'pwd');
      expect(result, isTrue);
      expect(mockAuth.createdUsers, ['vasya@a.aa']);
    });

    test('createUserAndAuth with claim updates display name and token',
        () async {
      final result =
          await storage.createUserAndAuth('vasya', 'pwd', claim: 'claim-1');
      expect(result, isTrue);
      expect(mockAuth.createdUsers, ['vasya@a.aa']);
      expect(mockAuth.displayNames, ['claim-1']);
      expect(mockAuth.tokenRequests, isNotEmpty);
    });

    test('auth calls signInWithEmailAndPassword', () async {
      final result = await storage.auth('petya', 'pwd');
      expect(result, isTrue);
      expect(mockAuth.signedInUsers, ['petya@a.aa']);
    });

    test('createUserAndAuth with existing email throws UserAlreadyExistException',
        () async {
      mockAuth.createUserErrorCode = 'email-already-in-use';
      await expectLater(
        storage.createUserAndAuth('vasya', 'pwd'),
        throwsA(isA<repo.UserAlreadyExistException>()),
      );
      // failure happens before user registration bookkeeping
      expect(mockAuth.createdUsers, isEmpty);
    });

    test(
        'createUserAndAuth with other FirebaseAuthException throws AuthNetworkException',
        () async {
      mockAuth.createUserErrorCode = 'weak-password';
      await expectLater(
        storage.createUserAndAuth('vasya', 'pwd'),
        throwsA(isA<repo.AuthNetworkException>()
            .having((e) => e.message, 'message', contains('weak-password'))),
      );
    });

    test('createUserAndAuth with unexpected error throws AuthNetworkException',
        () async {
      mockAuth.createUserErrorCode = 'weird-code';
      await expectLater(
        storage.createUserAndAuth('vasya', 'pwd'),
        throwsA(isA<repo.AuthNetworkException>()),
      );
    });

    test('auth with wrong credentials throws InvalidCredentialException',
        () async {
      mockAuth.signInErrorCode = 'invalid-credential';
      await expectLater(
        storage.auth('petya', 'pwd'),
        throwsA(isA<repo.InvalidCredentialException>()),
      );
      expect(mockAuth.signedInUsers, isEmpty);
    });

    test('auth with wrong-password code throws InvalidCredentialException',
        () async {
      mockAuth.signInErrorCode = 'wrong-password';
      await expectLater(
        storage.auth('petya', 'pwd'),
        throwsA(isA<repo.InvalidCredentialException>()),
      );
    });

    test('auth with user-not-found code throws InvalidCredentialException',
        () async {
      mockAuth.signInErrorCode = 'user-not-found';
      await expectLater(
        storage.auth('petya', 'pwd'),
        throwsA(isA<repo.InvalidCredentialException>()),
      );
    });

    test('auth with other FirebaseAuthException throws AuthNetworkException',
        () async {
      mockAuth.signInErrorCode = 'too-many-requests';
      await expectLater(
        storage.auth('petya', 'pwd'),
        throwsA(isA<repo.AuthNetworkException>()
            .having((e) => e.message, 'message', contains('too-many-requests'))),
      );
    });
  });

  group('FirebaseStorage getItem', () {
    test('returns deserialized model by type', () async {
      mockDb.getModelValue['models/task-1'] = {
        'type': 'Task',
        'id': 'task-1',
        'title': 'do it',
        'originatorId': 'user-1',
        'executorId': 'user-2',
      };
      final item = await storage.getItem(id: 'task-1');
      expect(item, isA<models.Task>());
      expect((item as models.Task).id, 'task-1');
    });

    test('returns null when snapshot has no type key', () async {
      mockDb.getModelValue['models/x-1'] = {'id': 'x-1'};
      final item = await storage.getItem(id: 'x-1');
      expect(item, isNull);
    });

    test('returns null for unknown model type', () async {
      mockDb.getModelValue['models/x-2'] = {'type': 'Unknown', 'id': 'x-2'};
      final item = await storage.getItem(id: 'x-2');
      expect(item, isNull);
    });

    test('reads a new list field declared by the model alone - no transport edit',
        () async {
      // Модель с list-полем, о котором транспорт не знает: путь объявлен
      // только у класса (ModelFactory.jsonListPaths).
      storage.models[_TaggedContact.typeId] = models.ModelFactory(
        _TaggedContact.fromJson,
        _TaggedContact.jsonListPaths,
      );
      mockDb.getModelValue['models/tagged-1'] = {
        'type': _TaggedContact.typeId,
        'id': 'tagged-1',
        'userId': 'u1',
        'tags': {'a': '', 'b': ''},
      };
      final item = await storage.getItem(id: 'tagged-1');
      expect((item as _TaggedContact).tags, ['a', 'b']);
    });

    test('returns null when nothing exists', () async {
      final item = await storage.getItem(id: 'nope');
      expect(item, isNull);
    });
  });

  group('FirebaseStorage getItems', () {
    // init() подписывается на .info/connected - это не подписка на модели.
    Iterable<Map<String, dynamic>> modelObservers() => mockDb.log.where(
          (e) =>
              e['method'] == 'queryObserve' &&
              (e['path'] as String? ?? '').startsWith('models/'),
        );

    test('collects existing items and skips missing', () async {
      mockDb.getModelValue['models/t-1'] = {
        'type': 'Task',
        'id': 't-1',
        'title': 'one',
        'originatorId': 'u-1',
        'executorId': 'u-2',
      };
      final items = await storage.getItems(['t-1', 't-2']);
      expect(items.keys, ['t-1']);
      expect(items['t-1'], isA<models.Task>());
      // Чтение не оставляет подписок на модели: отладочная onChildChanged
      // слушала models/<первый id> вечно и на каждый вызов.
      expect(modelObservers(), isEmpty);
    });

    test('empty ids list does not observe', () async {
      final items = await storage.getItems(<String>[]);
      expect(items, isEmpty);
      expect(modelObservers(), isEmpty);
    });

    test('repeated reads do not accumulate observers', () async {
      for (var i = 0; i < 3; i++) {
        await storage.getItems(['t-1', 't-2']);
      }
      // В логе только get() по каждому id - ни одного queryObserve.
      expect(
        mockDb.log.where((e) => e['method'] == 'queryGet').length,
        6,
      );
      expect(modelObservers(), isEmpty);
    });
  });

  models.Task task(String id) =>
      models.Task(id: id, title: 'x', originatorId: 'u');

  group('FirebaseStorage saveItems', () {
    test('saves model fields and list fields flattened', () async {
      final count = await storage.saveItems({'t-9': task('t-9')});
      expect(count, 1);
      final update = mockDb.log.firstWhere((e) => e['method'] == 'update');
      final updates = update['value'] as Map<String, Object?>;
      expect(updates['models/t-9/id'], 't-9');
      expect(updates['models/t-9/title'], 'x');
    });

    test('saves registry metadata and last transaction', () async {
      final registry = models.Registry(id: 'r-1', parentId: 'p-1');
      registry.addNewTransaction(models.Transaction(
        'tr-1',
        'prev-hash',
        'prev-id',
        DateTime.now(),
        'user-1',
        'details',
        'create',
        <String>['t-1'],
        'path',
      ));
      final count = await storage.saveItems({'r-1': registry});
      expect(count, 1);
      final update = mockDb.log.firstWhere((e) => e['method'] == 'update');
      final updates = update['value'] as Map<String, Object?>;
      expect(updates['registries/r-1/lastIdx'], 0);
      expect(updates['registries/r-1/metadata'], registry.metadata.toJson());
    });

    test('rethrows write collision on permission-denied', () async {
      mockDb.updateError = PlatformException(
        code: 'firebase_database',
        message: 'denied',
        details: {'code': 'permission-denied', 'message': 'denied'},
      );
      expect(
        () => storage.saveItems({'t-err': task('t-err')}),
        throwsA(isA<rs.RemoteStorageWriteCollision>()),
      );
    });

    test('throws RemoteStorageUnavailable on network and service errors', () async {
      // Проглоченная ошибка возвращала items.length: репозиторий считал
      // транзакцию залитой и чистил очередь, а до сервера запись не доходила
      // и повторно не отправлялась.
      for (final code in ['unavailable', 'network-error', 'disconnected']) {
        mockDb.updateError = PlatformException(
          code: 'firebase_database',
          message: code,
          details: {'code': code, 'message': 'down'},
        );
        await expectLater(
          storage.saveItems({'t-$code': task('t-$code')}),
          throwsA(isA<rs.RemoteStorageUnavailable>()
              .having((e) => e.code, 'code', code)),
        );
      }
    });

    test('throws RemoteStorageUnavailable with the code of any other error', () async {
      // Плагин превращает любую PlatformException в FirebaseException с тем же
      // кодом - до сервера запись не дошла, что бы ни произошло.
      mockDb.updateError = PlatformException(code: 'weird', message: '?');
      await expectLater(
        storage.saveItems({'t-err3': task('t-err3')}),
        throwsA(isA<rs.RemoteStorageUnavailable>()
            .having((e) => e.code, 'code', 'weird')),
      );
    });

    test('permission-denied without an authenticated user is not a rights denial', () async {
      // Первый логин офлайн: аккаунта нет, правила RTDB отвечают отказом.
      // Для репозитория это «запись не подтверждена» (ждёт регистрации), а не
      // коллизия с откатом правок.
      mockAuth.currentUserUid = null;
      mockDb.updateError = PlatformException(
        code: 'firebase_database',
        message: 'denied',
        details: {'code': 'permission-denied', 'message': 'denied'},
      );
      await expectLater(
        storage.saveItems({'t-err4': task('t-err4')}),
        throwsA(isA<rs.RemoteStorageUnavailable>()
            .having((e) => e.code, 'code', 'not-authenticated')),
      );
    });

    test('does not write while offline, unauthenticated or uninitialized', () async {
      final updatesBefore = mockDb.log.where((e) => e['method'] == 'update').length;
      storage.debugConnected = false;
      await expectLater(
        storage.saveItems({'t-off': task('t-off')}),
        throwsA(isA<rs.RemoteStorageUnavailable>().having((e) => e.code, 'code', 'offline')),
      );
      await expectLater(
        storage.deleteItems({'t-off': task('t-off')}),
        throwsA(isA<rs.RemoteStorageUnavailable>().having((e) => e.code, 'code', 'offline')),
      );
      storage.debugConnected = true;
      mockAuth.currentUserUid = null;
      await expectLater(
        storage.saveItems({'t-noauth': task('t-noauth')}),
        throwsA(isA<rs.RemoteStorageUnavailable>().having((e) => e.code, 'code', 'not-authenticated')),
      );
      // Ни один обречённый запрос не дошёл до канала: в логе нет permission-denied.
      expect(mockDb.log.where((e) => e['method'] == 'update').length, updatesBefore);
      mockAuth.currentUserUid = 'user-1';
      final fresh = rs.FirebaseStorage();
      await expectLater(
        fresh.saveItems({'t-ni': task('t-ni')}),
        throwsA(isA<rs.RemoteStorageUnavailable>().having((e) => e.code, 'code', 'not-initialized')),
      );
    });

    test('writes tombstone deletions as null (unlink reaches RTDB)', () async {
      // Blocker 1: unlink/removeTask убирает ключ из map-поля; repository
      // считает tombstones по базе ребейза и передаёт готовые удаления -
      // транспорт доносит их как null, не зная прежнего состояния.
      final list = models.TaskList(
        id: 'tl-1',
        title: 'list',
        parents: {'u1': 'User'},
      );
      list.tasks['t-1'] = 't-1';
      await storage.saveItems(
        {'tl-1': list},
        deletions: {'tl-1': {'tasks': {'t-gone'}, 'parents': {'u2'}}},
      );
      final updates = (mockDb.log.lastWhere((e) => e['method'] == 'update'))['value'] as Map<String, Object?>;
      expect(updates['models/tl-1/tasks/t-gone'], isNull);
      expect(updates['models/tl-1/parents/u2'], isNull);
      expect(updates['models/tl-1/tasks/t-1'], 't-1');
      expect(updates['models/tl-1/parents/u1'], 'User');
    });

    test('empty map is written per-key only, tombstones carry deletions', () async {
      // Пустой map после unlink последней связи: поле не пишется узлом
      // (update() превратил бы {} в null и стёр узел), удаления едут
      // tombstones.
      final list = models.TaskList(id: 'tl-2', title: 'l2');
      await storage.saveItems(
        {'tl-2': list},
        deletions: {'tl-2': {'tasks': {'t-gone'}}},
      );
      final updates = (mockDb.log.lastWhere((e) => e['method'] == 'update'))['value'] as Map<String, Object?>;
      expect(updates['models/tl-2/tasks/t-gone'], isNull);
      expect(updates.keys.where((k) => k.startsWith('models/tl-2/tasks')), ['models/tl-2/tasks/t-gone']);
    });
  });

  group('FirebaseStorage deleteItems', () {
    test('nulls out model paths', () async {
      final count = await storage.deleteItems({'t-del': task('t-del')});
      expect(count, 1);
      final update = mockDb.log.firstWhere((e) => e['method'] == 'update');
      expect((update['value'] as Map)['models/t-del'], isNull);
    });

    test('awaits the write and reports transport failures like saveItems', () async {
      // Раньше update() не ожидался: удаление офлайн «проходило» мгновенно.
      mockDb.updateError = PlatformException(
        code: 'firebase_database',
        message: 'unavailable',
        details: {'code': 'unavailable', 'message': 'down'},
      );
      await expectLater(
        storage.deleteItems({'t-del': task('t-del')}),
        throwsA(isA<rs.RemoteStorageUnavailable>().having((e) => e.code, 'code', 'unavailable')),
      );
      storage.debugConnected = false;
      await expectLater(
        storage.deleteItems({'t-del': task('t-del')}),
        throwsA(isA<rs.RemoteStorageUnavailable>().having((e) => e.code, 'code', 'offline')),
      );
    });
  });

  group('FirebaseStorage readiness', () {
    test('isReady needs connection and an authenticated user', () {
      // До первого события .info/connected соединение считается есть
      // (SDK присылает текущее значение сразу при подписке).
      expect(storage.isReady, isTrue);
      expect(storage.connection, isNotNull);
      storage.debugConnected = false;
      expect(storage.isConnected, isFalse);
      expect(storage.isReady, isFalse);
      storage.debugConnected = true;
      mockAuth.currentUserUid = null;
      expect(storage.isAuthenticated, isFalse);
      expect(storage.isReady, isFalse);
      mockAuth.currentUserUid = 'user-1';
      expect(storage.isReady, isTrue);
      // Чтение реестров разрешено только при ПОДТВЕРЖДЁННОМ соединении
      // (.info/connected): «неизвестно = готово» (isConnected _connected ?? true)
      // осталось только для записи, а сверка реестров на неподтверждённом
      // соединении получила бы отказ, неотличимый от «реестра нет».
      storage.debugConnected = false;
      expect(storage.canReadRegistries, isFalse);
      storage.debugConnected = true;
      expect(storage.canReadRegistries, isTrue);
    });

    test('an inherited session is not authenticated until proven in-process', () async {
      // Ядро фикса наследованной auth-сессии (PR #122): currentUser есть
      // (персистентность Firebase Auth), но личность в этом процессе не
      // доказана - записи недопустимы, хотя isAuthenticated истинен.
      // Реальный путь (ферма 4/4): офлайн-логин нового пользователя после
      // logout наследовал сессию прежнего - синк писал User-модель
      // не-владельцем, правила отвергали батч с разрушительным откатом.
      expect(storage.isAuthenticated, isTrue);
      storage.debugAuthLogin = null;
      expect(storage.isReady, isFalse);
      await expectLater(
        storage.saveItems({'t-inh': task('t-inh')}),
        throwsA(isA<rs.RemoteStorageUnavailable>().having((e) => e.code, 'code', 'not-authenticated')),
      );
      expect(await storage.saveRaw('push_tokens/u1/d1', {'token': 't'}), isFalse);
      // Личность доказана - гейты открыты.
      storage.debugAuthLogin = 'user-1';
      expect(storage.isReady, isTrue);
    });

    test('readRegistry of an uninitialized storage is an error, not absence', () async {
      // Сверка реестров различает «реестра нет» (null) и «чтение не удалось».
      final fresh = rs.FirebaseStorage();
      await expectLater(
        fresh.readRegistry('reg-x'),
        throwsA(isA<rs.RemoteStorageUnavailable>().having((e) => e.code, 'code', 'not-initialized')),
      );
    });

    test('saveRaw and saveRawChild are not written without an authenticated user', () async {
      // push_tokens/приглашения: без аккаунта запрос обречён, а повтора у
      // raw-записей нет. Офлайн с аккаунтом - как раньше: запись уходит в
      // очередь SDK (set() висит до переподключения), true означает лишь
      // «отправлено».
      expect(await storage.saveRaw('push_tokens/u1/d1', {'token': 't'}), isTrue);
      expect(await storage.saveRawChild('invitations/i1/status', 'accepted'), isTrue);
      storage.debugConnected = false;
      expect(await storage.saveRaw('push_tokens/u1/d1', {'token': 't'}), isTrue);
      storage.debugConnected = true;
      mockAuth.currentUserUid = null;
      expect(await storage.saveRaw('push_tokens/u1/d1', {'token': 't'}), isFalse);
      expect(await storage.saveRawChild('invitations/i1/status', 'accepted'), isFalse);
    });
  });

  group('FirebaseStorage readRegistry', () {
    Map<String, Object?> tx(String id) => {
          'id': id,
          'prevHash': '',
          'prevId': '',
          'timeStamp': DateTime.now().toIso8601String(),
          'originatorId': 'u-1',
          'changeDetails': 'details',
          'changeType': 'create',
          'changes': <String>['t-1'],
          'path': 'path',
        };

    test('reads metadata and last transactions', () async {
      mockDb.registryMetadata = {'id': 'reg-1', 'parentId': 'p-1'};
      mockDb.registryLastIdx['reg-1'] = 0;
      mockDb.registryTransactions = {'0': tx('tr-0')};
      final registry = await storage.readRegistry('reg-1');
      expect(registry, isNotNull);
      expect(registry!.metadata.id, 'reg-1');
      expect(registry.transactions[0], isA<models.Transaction>());
    });

    // Транспорт пишет changes словарём {id: ''} (правила читают его по
    // ключу): readRegistry нормализует до строгого Transaction.fromJson.
    test('changes stored as a dict reads as a list', () async {
      mockDb.registryMetadata = {'id': 'reg-1', 'parentId': 'p-1'};
      mockDb.registryLastIdx['reg-1'] = 0;
      mockDb.registryTransactions = {
        '0': tx('tr-0')..['changes'] = {'t-1': ''},
      };
      final registry = await storage.readRegistry('reg-1');
      expect(registry!.transactions[0]!.changes, ['t-1']);
    });

    // Прод-инцидент 17.12.2026 (POCO): голова выводилась из ключа ребёнка
    // limitToLast(1) над transactions-узлом; узел хранится RTDB-массивом,
    // ограниченная выборка приходит позиционно, и ключ ребёнка ("0") не
    // обязан равняться индексу последней транзакции (2). Ложный "ahead"
    // сверки -> деструктивный сброс -> отказ батча правилами -> откат правок.
    test('head comes from the lastIdx scalar, transactions are read by index',
        () async {
      mockDb.registryMetadata = {'id': 'reg-1', 'parentId': 'p-1'};
      mockDb.registryLastIdx['reg-1'] = 2;
      mockDb.registryTransactions = {
        '0': tx('tr-0'),
        '1': tx('tr-1'),
        '2': tx('tr-2'),
      };
      final registry = await storage.readRegistry('reg-1');
      expect(registry, isNotNull);
      expect(registry!.lastTransactionIndex, 2);
      expect(registry.lastTransaction!.id, 'tr-2');
      // count = 1 (по умолчанию): читается ровно одна, последняя транзакция.
      expect(registry.transactions.keys.toList(), [2]);
      // Чтение обращалось и к lastIdx, и к последней транзакции адресно:
      // старая реализация ни то, ни другое не делала.
      final paths = mockDb.log
          .where((entry) => entry['method'] == 'queryGet')
          .map((entry) => entry['path'])
          .toList();
      expect(paths, containsAll(<String>[
        'registries/reg-1/lastIdx',
        'registries/reg-1/transactions/2',
      ]));
      expect(paths, isNot(contains('registries/reg-1/transactions')));
    });

    test('count > 1 loads the trailing transactions by their true indices',
        () async {
      mockDb.registryMetadata = {'id': 'reg-1', 'parentId': 'p-1'};
      mockDb.registryLastIdx['reg-1'] = 2;
      mockDb.registryTransactions = {
        '0': tx('tr-0'),
        '1': tx('tr-1'),
        '2': tx('tr-2'),
      };
      final registry = await storage.readRegistry('reg-1', count: 3);
      expect(registry!.lastTransactionIndex, 2);
      expect(
        registry.transactions.values.map((t) => t.id),
        ['tr-0', 'tr-1', 'tr-2'],
      );
    });

    test('a window wider than the chain clamps to the first transaction',
        () async {
      // Потолок окна readRegistry: count больше длины цепочки читает её
      // целиком с первого индекса (from не уходит в минус).
      mockDb.registryMetadata = {'id': 'reg-1', 'parentId': 'p-1'};
      mockDb.registryLastIdx['reg-1'] = 2;
      mockDb.registryTransactions = {
        '0': tx('tr-0'),
        '1': tx('tr-1'),
        '2': tx('tr-2'),
      };
      final registry = await storage.readRegistry('reg-1', count: 5);
      expect(registry!.lastTransactionIndex, 2);
      expect(
        registry.transactions.values.map((t) => t.id),
        ['tr-0', 'tr-1', 'tr-2'],
      );
    });

    test('a registry without lastIdx reads as an empty chain', () async {
      mockDb.registryMetadata = {'id': 'reg-1', 'parentId': 'p-1'};
      final registry = await storage.readRegistry('reg-1');
      expect(registry, isNotNull);
      expect(registry!.transactions, isEmpty);
      expect(registry.lastTransactionIndex, isNull);
    });
  });

  // Пустые id (list-поля с дефолтом '', подписки с id ?? '') превращались
  // в чтение УЗЛА /models целиком - путь запрещён правилами, и каждый цикл
  // отвечал permission-denied (A15, прод 17.12.2026).
  group('FirebaseStorage empty-id guards', () {
    test('getItem with an empty id reads nothing, not the /models node',
        () async {
      expect(await storage.getItem(id: ''), isNull);
      final paths = mockDb.log
          .where((entry) => entry['method'] == 'queryGet')
          .map((entry) => entry['path'])
          .toList();
      expect(paths.where((p) => (p as String).startsWith('models')), isEmpty);
    });

    test('watchRegistries skips empty ids', () async {
      final events = <dynamic>[];
      final sub = storage.watchRegistries(['', 'reg-1']).listen(events.add);
      await Future<void>.delayed(const Duration(milliseconds: 20));
      expect(events, isEmpty);
      await sub.cancel();
      final paths = mockDb.log
          .where((entry) => entry['method'] == 'queryObserve')
          .map((entry) => entry['path'])
          .toList();
      expect(paths, isNot(contains('registries//lastIdx')));
    });
  });

  // Списки-словари RTDB нормализует транспорт (ревью PR #109), а какие пути -
  // списки, ему говорит фабрика модели (ModelFactory.jsonListPaths): перечня
  // имён полей в транспорте нет. Полнота деклараций по всем типам -
  // test/model_json_shape_test.dart.
  group('normalizeRemoteLists', () {
    test('marker maps become key lists on the declared paths', () {
      final normalized = rs.normalizeRemoteLists({
        'participantsIds': {'a': '', 'b': true},
        'observersIds': {'c': null},
      }, ['participantsIds', 'observersIds']);
      expect(normalized['participantsIds'], ['a', 'b']);
      expect(normalized['observersIds'], ['c']);
    });

    test('nested paths are normalized through dotted paths', () {
      final normalized = rs.normalizeRemoteLists({
        'notificationPolicy': {
          'allowedDomainIds': {'d1': ''},
          'allowedUserIds': {'u1': ''},
          'mute': true,
        },
      }, [
        'notificationPolicy.allowedDomainIds',
        'notificationPolicy.allowedUserIds',
      ]);
      final policy = normalized['notificationPolicy'] as Map<String, dynamic>;
      expect(policy['allowedDomainIds'], ['d1']);
      expect(policy['allowedUserIds'], ['u1']);
      expect(policy['mute'], isTrue);
    });

    test('holed array form (numeric keys, real values) keeps its values in order', () {
      // Вложенные list-поля транспорт пишет массивами; после удалений RTDB
      // читает их словарём с числовыми ключами. Фильтр «только маркеры»
      // опустошил бы такой список.
      final normalized = rs.normalizeRemoteLists({
        'notificationPolicy': {
          'allowedDomainIds': {'0': 'd1', '2': 'd3'},
        },
        'participantIds': {'0': 'u1', '1': 'u2'},
      }, [
        'notificationPolicy.allowedDomainIds',
        'participantIds',
      ]);
      final policy = normalized['notificationPolicy'] as Map<String, dynamic>;
      expect(policy['allowedDomainIds'], ['d1', 'd3']);
      expect(normalized['participantIds'], ['u1', 'u2']);
    });

    test('a map with mixed numeric and non-numeric keys is a real dictionary, not a list', () {
      final source = <String, dynamic>{
        'participantIds': {'0': 'u1', 'x': 'u2'},
      };
      final normalized = rs.normalizeRemoteLists(source, ['participantIds']);
      expect(normalized['participantIds'], {'0': 'u1', 'x': 'u2'});
    });

    test('undeclared paths, arrays and real maps are untouched', () {
      // contactList - list-поле другой модели: для этого типа путь не объявлен.
      // approvals - настоящий словарь: путь не объявлен, значения не трогаются.
      final normalized = rs.normalizeRemoteLists({
        'participantsIds': ['x'],
        'contactList': {'k1': ''},
        'children': {'id1': 'TaskList'},
        'parents': {'id2': 'User'},
        'approvals': {'voter': true},
        'models': {'id3': 'Task'},
      }, ['participantsIds']);
      expect(normalized['participantsIds'], ['x']);
      expect(normalized['contactList'], {'k1': ''});
      expect(normalized['children'], {'id1': 'TaskList'});
      expect(normalized['parents'], {'id2': 'User'});
      expect(normalized['approvals'], {'voter': true});
      expect(normalized['models'], {'id3': 'Task'});
    });

    test('paths missing from the json are skipped', () {
      final source = <String, dynamic>{'id': 'x', 'participantIds': ['u1']};
      final normalized = rs.normalizeRemoteLists(source, [
        'observersIds',
        'notificationPolicy.allowedUserIds',
        'participantIds',
      ]);
      expect(identical(normalized, source), isTrue);
    });

    test('models deserialize from an RTDB-shaped json (the prod failure)', () {
      final factories = rs.FirebaseStorage().models;
      final taskJson = models.Task(title: 'T', originatorId: 'u1', participantIds: ['u1', 'u2']).toJson()
        ..['participantIds'] = {'u1': '', 'u2': ''};
      final task = factories['Task']!(
        rs.normalizeRemoteLists(taskJson, factories['Task']!.jsonListPaths),
      ) as models.Task;
      expect(task.participantIds, ['u1', 'u2']);

      final domainJson = models.Domain(originatorId: 'u1').toJson()
        ..['participantsIds'] = {'u1': '', 'u2': ''}
        ..['observersIds'] = {'u3': ''};
      final domain = factories['Domain']!(
        rs.normalizeRemoteLists(domainJson, factories['Domain']!.jsonListPaths),
      ) as models.Domain;
      expect(domain.participantsIds, ['u1', 'u2']);
      expect(domain.observersIds, ['u3']);
    });

    test('registry transactions: changes comes as a dict and parses strictly', () {
      final json = models.Transaction.zero('u1', '', 'update', ['m1', 'm2'], '')
          .toJson()
        ..['changes'] = {'m1': '', 'm2': ''};
      final restored = models.Transaction.fromJson(
        rs.normalizeRemoteLists(json, models.Transaction.jsonListPaths),
      );
      expect(restored.changes, ['m1', 'm2']);
    });

    test('input json is not mutated', () {
      final source = <String, dynamic>{
        'participantIds': {'u1': ''},
        'notificationPolicy': {
          'allowedDomainIds': {'d1': ''},
        },
      };
      rs.normalizeRemoteLists(source, [
        'participantIds',
        'notificationPolicy.allowedDomainIds',
      ]);
      expect(source['participantIds'], {'u1': ''});
      expect(source['notificationPolicy'], {
        'allowedDomainIds': {'d1': ''},
      });
    });
  });
}

