// Unit-тесты контракта транспорта CloudFirestoreStorage на подставных
// платформенных классах SDK (FirebaseFirestorePlatform / FirebaseAuthPlatform /
// пиджон-моки firebase_core). Реальный проект Firestore не нужен: CI гоняет
// эти тесты в общем `flutter test`.
//
// По образцу test/appwrite_storage_test.dart (#117) и пиджон-моков
// test/firebase_realtime_database_test.dart.
import 'dart:async';

import 'package:cloud_firestore/cloud_firestore.dart' hide Transaction, TransactionHandler;
import 'package:cloud_firestore_platform_interface/cloud_firestore_platform_interface.dart';
import 'package:firebase_auth_platform_interface/firebase_auth_platform_interface.dart';
import 'package:firebase_core/firebase_core.dart';
import 'package:firebase_core_platform_interface/firebase_core_platform_interface.dart';
import 'package:firebase_core_platform_interface/test.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:kinnee/repository/repository.dart'; // экспортирует и models
import 'package:kinnee/remote_storage/remote_storage.dart'; // export cloud_firestore.dart

// --- Firebase core mocks (как в firebase_realtime_database_test.dart) --------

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

// --- Auth mocks (как в firebase_realtime_database_test.dart) -----------------

class TestFirebaseAuthPlatform extends FirebaseAuthPlatform {
  TestFirebaseAuthPlatform() : super();

  final List<String> createdUsers = [];
  final List<String> signedInUsers = [];
  final List<String> signedOutCalls = [];
  String? currentUserUid = 'user-1';
  // Когда задан, следующий createUser/signIn бросает FirebaseAuthException
  // с этим кодом.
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
    currentUserUid = email.split('@').first;
    return _TestUserCredential(auth: this);
  }

  @override
  Future<UserCredentialPlatform> signInWithEmailAndPassword(
      String email, String password) async {
    if (signInErrorCode != null) {
      throw FirebaseAuthException(code: signInErrorCode!);
    }
    signedInUsers.add(email);
    currentUserUid = email.split('@').first;
    return _TestUserCredential(auth: this);
  }

  @override
  Future<void> signOut() async {
    signedOutCalls.add(currentUserUid ?? '');
    currentUserUid = null;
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
}

class _NoopMultiFactor extends MultiFactorPlatform {
  _NoopMultiFactor(FirebaseAuthPlatform auth) : super(auth);
}

// --- Firestore platform fake -------------------------------------------------

/// Подставной FirebaseFirestorePlatform: хеш-таблица путей -> документов.
/// Транзакции атомарны (handler бросил - записей нет), батчи применяются
/// в commit(), читатели видят ровно то, что транспорт записал.
class _FakeFirestore extends FirebaseFirestorePlatform {
  /// Полные пути документов: 'models/user1',
  /// 'registries/reg1/transactions/0000000000000001'.
  final store = <String, Map<String, dynamic>>{};

  /// Потоки doc-снапшотов для watchRegistries: путь -> контроллеры.
  final _snapshotStreams =
      <String, List<StreamController<DocumentSnapshotPlatform>>>{};

  /// Ошибка следующего get() (любого).
  Object? getError;

  /// Ошибка следующего commit() (батч) или подтверждения транзакции.
  Object? commitError;

  int enableNetworkCalls = 0;
  int transactionWrites = 0;

  void put(String path, Map<String, dynamic> data) => store[path] = data;

  DocumentSnapshotPlatform snap(String path) => DocumentSnapshotPlatform(
        this,
        path,
        store[path] == null
            ? null
            : Map<String, dynamic>.from(store[path]!),
        InternalSnapshotMetadata(hasPendingWrites: false, isFromCache: false),
      );

  void emit(String path) {
    for (final controller in _snapshotStreams[path] ?? const []) {
      controller.add(snap(path));
    }
  }

  void _applySet(String path, Map<String, dynamic> data, bool merge) {
    if (merge) {
      store[path] = {...store[path] ?? <String, dynamic>{}, ...data};
    } else {
      store[path] = Map<String, dynamic>.from(data);
    }
  }

  @override
  FirebaseFirestorePlatform delegateFor(
      {required FirebaseApp app, required String databaseId}) {
    return this;
  }

  @override
  CollectionReferencePlatform collection(String collectionPath) =>
      _FakeCollection(this, collectionPath);

  @override
  DocumentReferencePlatform doc(String documentPath) =>
      _FakeDoc(this, documentPath);

  @override
  WriteBatchPlatform batch() => _FakeBatch(this);

  @override
  Future<T?> runTransaction<T>(
    TransactionHandler<T> transactionHandler, {
    Duration timeout = const Duration(seconds: 30),
    int maxAttempts = 5,
  }) async {
    final tx = _FakeTransaction(this);
    // Исключение из handler (коллизия головы) распространяется как есть -
    // записи не применяются (атомарность).
    final result = await transactionHandler(tx);
    final error = commitError;
    if (error != null) {
      commitError = null;
      throw error;
    }
    for (final w in tx.sets) {
      _applySet(w.path, w.data, w.merge);
      transactionWrites++;
    }
    return result;
  }

  @override
  Future<void> enableNetwork() async {
    enableNetworkCalls++;
  }

  @override
  Future<void> disableNetwork() async {}
}

class _FakeCollection extends CollectionReferencePlatform {
  final _FakeFirestore f;
  static int _autoIds = 0;
  _FakeCollection(this.f, String path) : super(f, path) {
    // CollectionReferencePlatform жестко передает пустую карту параметров,
    // а app-facing orderBy/where читают keys 'orderBy'/'where' из нее:
    // заполняем дефолтной формой параметров запроса (как _initialParameters
    // у QueryPlatform).
    parameters
      ..clear()
      ..addAll(<String, dynamic>{
        'where': <List<dynamic>>[],
        'orderBy': <List<dynamic>>[],
        'startAt': null,
        'startAfter': null,
        'endAt': null,
        'endBefore': null,
        'limit': null,
        'limitToLast': null,
      });
  }

  @override
  DocumentReferencePlatform doc([String? path]) =>
      _FakeDoc(f, '${this.path}/${path ?? 'auto-${_autoIds++}'}');

  @override
  QueryPlatform where(List<List<dynamic>> conditions) =>
      _FakeQuery(f, this.path, conditions: conditions);

  @override
  QueryPlatform orderBy(Iterable<List<dynamic>> orders) =>
      _FakeQuery(f, this.path, orders: orders.toList());

  @override
  QueryPlatform limit(int limit) => _FakeQuery(f, this.path, limit: limit);

  @override
  QueryPlatform startAt(Iterable<dynamic> fields) =>
      _FakeQuery(f, this.path, startAt: fields.toList());

  @override
  QueryPlatform endAt(Iterable<dynamic> fields) =>
      _FakeQuery(f, this.path, endAt: fields.toList());
}

class _FakeQuery extends QueryPlatform {
  final _FakeFirestore f;
  final String collectionPath;
  final List<List<dynamic>> conditions;
  final List<List<dynamic>> orders;
  final int? limitN;
  final List<dynamic>? startAtValues;
  final List<dynamic>? endAtValues;

  _FakeQuery(
    this.f,
    this.collectionPath, {
    List<List<dynamic>>? conditions,
    List<List<dynamic>>? orders,
    int? limit,
    List<dynamic>? startAt,
    List<dynamic>? endAt,
  })  : conditions = conditions ?? const [],
        orders = orders ?? const [],
        limitN = limit,
        startAtValues = startAt,
        endAtValues = endAt,
        // null -> стандартные _initialParameters ('where'/'orderBy' - пустые
        // списки): app-facing orderBy/where читают их перед вызовом делегата.
        super(f, null);

  _FakeQuery _copy({
    List<List<dynamic>>? conditions,
    List<List<dynamic>>? orders,
    int? limit,
    List<dynamic>? startAt,
    List<dynamic>? endAt,
  }) =>
      _FakeQuery(
        f,
        collectionPath,
        conditions: conditions ?? this.conditions,
        orders: orders ?? this.orders,
        limit: limit ?? limitN,
        startAt: startAt ?? startAtValues,
        endAt: endAt ?? endAtValues,
      );

  @override
  QueryPlatform where(List<List<dynamic>> conditions) =>
      _copy(conditions: [...this.conditions, ...conditions]);

  @override
  QueryPlatform orderBy(Iterable<List<dynamic>> orders) =>
      _copy(orders: [...this.orders, ...orders]);

  @override
  QueryPlatform limit(int limit) => _copy(limit: limit);

  @override
  QueryPlatform startAt(Iterable<dynamic> fields) =>
      _copy(startAt: fields.toList());

  @override
  QueryPlatform endAt(Iterable<dynamic> fields) =>
      _copy(endAt: fields.toList());

  List<DocumentSnapshotPlatform> _matching() {
    final segCount = collectionPath.split('/').length;
    var docs = f.store.entries
        .where((e) =>
            e.key.startsWith('$collectionPath/') &&
            e.key.split('/').length == segCount + 1)
        .map((e) => f.snap(e.key))
        .toList();
    for (final condition in conditions) {
      final field = condition[0];
      final op = condition[1] as String;
      final value = condition[2];
      final isDocId = field == FieldPath.documentId;
      final key = isDocId
          ? null
          : field is FieldPath
              ? field.components.join('.')
              : field as String;
      bool test(DocumentSnapshotPlatform d) {
        final actual = isDocId ? d.id : d.data()?[key];
        if (op == '==') return actual == value;
        if (op == 'in') return (value as List).contains(actual);
        return false;
      }

      docs = docs.where(test).toList();
    }
    for (final order in orders) {
      final field = order[0];
      final desc = order[1] == true;
      final isDocId = field == FieldPath.documentId;
      final key = isDocId
          ? null
          : field is FieldPath
              ? field.components.join('.')
              : field as String;
      docs.sort((a, b) {
        final av = isDocId ? a.id : a.data()?[key];
        final bv = isDocId ? b.id : b.data()?[key];
        final cmp = av is num && bv is num
            ? av.compareTo(bv)
            : '$av'.compareTo('$bv');
        return desc ? -cmp : cmp;
      });
    }
    if (startAtValues != null && startAtValues!.isNotEmpty) {
      final bound = '${startAtValues!.first}';
      docs = docs
          .where((d) => '${d.id}'.compareTo(bound) >= 0)
          .toList();
    }
    if (endAtValues != null && endAtValues!.isNotEmpty) {
      final bound = '${endAtValues!.first}';
      docs = docs
          .where((d) => '${d.id}'.compareTo(bound) <= 0)
          .toList();
    }
    if (limitN != null) docs = docs.take(limitN!).toList();
    return docs;
  }

  @override
  Future<QuerySnapshotPlatform> get(
      [GetOptions options = const GetOptions()]) async {
    final error = f.getError;
    if (error != null) {
      f.getError = null;
      throw error;
    }
    final docs = _matching();
    return QuerySnapshotPlatform(
      docs,
      const <DocumentChangePlatform>[],
      SnapshotMetadataPlatform(false, false),
    );
  }
}

class _FakeDoc extends DocumentReferencePlatform {
  final _FakeFirestore f;
  final String path;
  _FakeDoc(this.f, this.path) : super(f, path);

  @override
  CollectionReferencePlatform collection(String collectionPath) =>
      _FakeCollection(f, '$path/$collectionPath');

  @override
  Future<DocumentSnapshotPlatform> get(
      [GetOptions options = const GetOptions()]) async {
    final error = f.getError;
    if (error != null) {
      f.getError = null;
      throw error;
    }
    return f.snap(path);
  }

  @override
  Stream<DocumentSnapshotPlatform> snapshots({
    bool includeMetadataChanges = false,
    required ListenSource listenSource,
  }) {
    final controller = StreamController<DocumentSnapshotPlatform>();
    // SDK отдает первый снапшот сразу (даже «документа нет»).
    controller.add(f.snap(path));
    f._snapshotStreams.putIfAbsent(path, () => []).add(controller);
    controller.onCancel = () {
      f._snapshotStreams[path]?.remove(controller);
    };
    return controller.stream;
  }

  @override
  Future<void> set(Map<String, dynamic> data, [SetOptions? options]) async {
    final error = f.commitError;
    if (error != null) {
      f.commitError = null;
      throw error;
    }
    f._applySet(path, data, options?.merge == true);
  }
}

class _FakeBatch extends WriteBatchPlatform {
  final _FakeFirestore f;
  final sets = <({String path, Map<String, dynamic> data, bool merge})>[];
  final deletes = <String>[];

  _FakeBatch(this.f);

  @override
  void set(String documentPath, Map<String, dynamic> data,
      [SetOptions? options]) {
    sets.add((
      path: documentPath,
      data: Map<String, dynamic>.from(data),
      merge: options?.merge == true,
    ));
  }

  @override
  void delete(String documentPath) {
    deletes.add(documentPath);
  }

  @override
  Future<void> commit() async {
    final error = f.commitError;
    if (error != null) {
      f.commitError = null;
      throw error;
    }
    for (final s in sets) {
      f._applySet(s.path, s.data, s.merge);
    }
    for (final d in deletes) {
      f.store.remove(d);
    }
    sets.clear();
    deletes.clear();
  }
}

class _FakeTransaction extends TransactionPlatform {
  final _FakeFirestore f;
  final sets = <({String path, Map<String, dynamic> data, bool merge})>[];

  _FakeTransaction(this.f);

  @override
  Future<DocumentSnapshotPlatform> get(String documentPath) async {
    final error = f.getError;
    if (error != null) {
      f.getError = null;
      throw error;
    }
    return f.snap(documentPath);
  }

  @override
  TransactionPlatform set(String documentPath, Map<String, dynamic> data,
      [SetOptions? options]) {
    sets.add((
      path: documentPath,
      data: Map<String, dynamic>.from(data),
      merge: options?.merge == true,
    ));
    return this;
  }
}

// --- Хелперы -----------------------------------------------------------------

Transaction _transaction(String modelId) => Transaction.zero(
      'user1',
      'test',
      'update',
      [modelId],
      'user1',
    );

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  late FirebaseApp app;
  late TestFirebaseAuthPlatform mockAuth;
  // Обёртка FirebaseFirestore в cloud_firestore кешируется по имени приложения
  // НАВСЕГДА (app.registerService не регистрируется) - подставная платформа
  // создается один раз, состояние сбрасывается в setUp (как mockDb в
  // firebase_realtime_database_test.dart).
  final mockFirestore = _FakeFirestore();
  late CloudFirestoreStorage storage;

  setUpAll(() {
    TestFirebaseCoreHostApi.setUp(MockFirebaseCoreHostApi());
    TestFirebaseAppHostApi.setUp(MockFirebaseAppHostApi());
    // Подставная платформа ставится до первого instanceFor: обёртка
    // cloud_firestore создастся ровно одна и будет указывать на нее.
    FirebaseFirestorePlatform.instance = mockFirestore;
  });

  setUp(() async {
    FirebaseAuthPlatform.instance = mockAuth = TestFirebaseAuthPlatform();
    mockFirestore
      ..store.clear()
      .._snapshotStreams.clear()
      ..getError = null
      ..commitError = null
      ..enableNetworkCalls = 0
      ..transactionWrites = 0;
    app = await Firebase.initializeApp(
      name: 'testApp',
      options: const FirebaseOptions(
        appId: '1:1234567890:android:42424242424242',
        apiKey: '123',
        projectId: '123',
        messagingSenderId: '1234567890',
      ),
    );
    storage = CloudFirestoreStorage();
    expect(await storage.init('testApp'), isTrue);
  });

  tearDown(() async {
    await app.delete();
  });

  /// Хранилище, готовое к записям: init + авторизация user1.
  Future<void> authAsUser1() async {
    await storage.auth('user1', 'secret');
  }

  group('CloudFirestoreStorage contract: записи', () {
    test('saveItems до авторизации - not-authenticated, транспорт не тронут',
        () async {
      await expectLater(
        storage.saveItems({'user1': User(id: 'user1', name: 'a')}),
        throwsA(
          isA<RemoteStorageUnavailable>().having(
            (e) => e.code,
            'code',
            'not-authenticated',
          ),
        ),
      );
      expect(mockFirestore.store, isEmpty);
    });

    test('saveItems: ошибка commit - RemoteStorageUnavailable', () async {
      await authAsUser1();
      mockFirestore.commitError = FirebaseException(
        plugin: 'cloud_firestore',
        code: 'unavailable',
        message: 'server unavailable',
      );

      await expectLater(
        storage.saveItems({'user1': User(id: 'user1', name: 'a')}),
        throwsA(
          isA<RemoteStorageUnavailable>()
              .having((e) => e.code, 'code', 'unavailable'),
        ),
      );
      expect(mockFirestore.store, isEmpty);
    });

    test('saveItems: permission-denied - RemoteStorageWriteCollision',
        () async {
      await authAsUser1();
      mockFirestore.commitError = FirebaseException(
        plugin: 'cloud_firestore',
        code: 'permission-denied',
        message: 'missing or insufficient permissions',
      );

      await expectLater(
        storage.saveItems({'user1': User(id: 'user1', name: 'a')}),
        throwsA(isA<RemoteStorageWriteCollision>()),
      );
    });

    test('deleteItems: контракт тот же; отсутствие модели - успех', () async {
      await authAsUser1();

      expect(
        await storage.deleteItems({'m1': User(id: 'm1', name: 'a')}),
        1,
      );
      expect(mockFirestore.store, isEmpty);

      mockFirestore.commitError = FirebaseException(
        plugin: 'cloud_firestore',
        code: 'unavailable',
        message: 'server unavailable',
      );
      await expectLater(
        storage.deleteItems({'m1': User(id: 'm1', name: 'a')}),
        throwsA(isA<RemoteStorageUnavailable>()),
      );
    });

    test('saveItems реестра: удаленная голова впереди - коллизия, записей нет',
        () async {
      await authAsUser1();
      final registry = Registry(id: 'reg1', parentId: 'user1')
        ..addNewTransaction(_transaction('m1'));
      mockFirestore.put('registries/reg1', {
        'metadata': {'id': 'reg1', 'parentId': 'user1'},
        'lastIdx': 5,
      });

      await expectLater(
        storage.saveItems({'reg1': registry}),
        throwsA(
          isA<RemoteStorageWriteCollision>().having(
            (e) => e.message,
            'message',
            'registry head moved forward',
          ),
        ),
      );
      // Атомарность: транзакция и голова не записаны.
      expect(mockFirestore.transactionWrites, 0);
      expect(mockFirestore.store['registries/reg1']!['lastIdx'], 5);
    });

    test('saveItems реестра: голова и транзакция пишутся вместе', () async {
      await authAsUser1();
      final registry = Registry(id: 'reg1', parentId: 'user1')
        ..addNewTransaction(_transaction('m0'))
        ..addNewTransaction(_transaction('m1'));
      mockFirestore.put('registries/reg1', {
        'metadata': {'id': 'reg1', 'parentId': 'user1'},
        'lastIdx': 0,
      });

      expect(await storage.saveItems({'reg1': registry}), 1);

      expect(mockFirestore.store['registries/reg1']!['lastIdx'], 1);
      final txPath =
          'registries/reg1/transactions/${'1'.padLeft(15, '0')}';
      expect(mockFirestore.store[txPath], isNotNull);
      expect(mockFirestore.store[txPath]!['idx'], 1);
    });

    test('saveItems: модели и реестр одной пачкой доезжают', () async {
      await authAsUser1();
      final registry = Registry(id: 'reg1', parentId: 'user1')
        ..addNewTransaction(_transaction('user1'));

      expect(
        await storage.saveItems({
          'user1': User(id: 'user1', name: 'Alice'),
          'reg1': registry,
        }),
        2,
      );
      expect(
        (mockFirestore.store['models/user1'] as Map)['name'],
        'Alice',
      );
      expect(mockFirestore.store['registries/reg1']!['lastIdx'], 0);
    });
  });

  group('CloudFirestoreStorage contract: чтения', () {
    test('getItem: нет документа - null, ошибка чтения - RemoteStorageUnavailable',
        () async {
      await authAsUser1();

      expect(await storage.getItem(id: 'absent'), isNull);

      mockFirestore.getError = FirebaseException(
        plugin: 'cloud_firestore',
        code: 'unavailable',
      );
      await expectLater(
        storage.getItem(id: 'user1'),
        throwsA(isA<RemoteStorageUnavailable>()),
      );
    });

    test('getItem: пустой id не доходит до транспорта', () async {
      await authAsUser1();
      expect(await storage.getItem(id: ''), isNull);
      expect(mockFirestore.store, isEmpty);
    });

    test('getItem: модель читается из нативного JSON (списки - списками)',
        () async {
      await authAsUser1();
      final user = User(id: 'user1', name: 'Alice')..domainsIds = ['d1', 'd2'];
      mockFirestore.put('models/user1', user.toJson());

      final model = await storage.getItem(id: 'user1') as User;
      expect(model.name, 'Alice');
      expect(model.domainsIds, ['d1', 'd2']);
    });

    test('getItems: батч по whereIn, пустые id отфильтровываются', () async {
      await authAsUser1();
      mockFirestore.put('models/user1', User(id: 'user1', name: 'A').toJson());
      mockFirestore.put('models/user2', User(id: 'user2', name: 'B').toJson());

      final items = await storage.getItems(['user1', '', 'user2']);
      expect(items.keys.toSet(), {'user1', 'user2'});

      // Ошибка чтения роняет чтение целиком (не «частичная выдача»).
      mockFirestore.getError = FirebaseException(
        plugin: 'cloud_firestore',
        code: 'unavailable',
      );
      await expectLater(
        storage.getItems(['user1']),
        throwsA(isA<RemoteStorageUnavailable>()),
      );
    });

    test('readRegistry: не готово - RemoteStorageUnavailable, не null',
        () async {
      final fresh = CloudFirestoreStorage();
      await expectLater(
        fresh.readRegistry('reg1'),
        throwsA(
          isA<RemoteStorageUnavailable>().having(
            (e) => e.code,
            'code',
            'not-initialized',
          ),
        ),
      );

      final noAuth = CloudFirestoreStorage();
      expect(await noAuth.init('testApp'), isTrue);
      await expectLater(
        noAuth.readRegistry('reg1'),
        throwsA(
          isA<RemoteStorageUnavailable>().having(
            (e) => e.code,
            'code',
            'not-authenticated',
          ),
        ),
      );
    });

    test('readRegistry: нет документа - null (реестра нет)', () async {
      await authAsUser1();
      expect(await storage.readRegistry('reg1'), isNull);
    });

    test('readRegistry: голова и транзакции читаются', () async {
      await authAsUser1();
      mockFirestore.put('registries/reg1', {
        'metadata': {'id': 'reg1', 'parentId': 'user1'},
        'lastIdx': 2,
      });
      mockFirestore.put('registries/reg1/transactions/${'1'.padLeft(15, '0')}', {
        ..._transaction('m1').toJson(),
        'idx': 1,
      });
      mockFirestore.put('registries/reg1/transactions/${'2'.padLeft(15, '0')}', {
        ..._transaction('m2').toJson(),
        'idx': 2,
      });

      final registry = await storage.readRegistry('reg1', count: 2);
      expect(registry, isNotNull);
      expect(registry!.metadata.parentId, 'user1');
      expect(registry.lastTransactionIndex, 2);
      expect(registry.transactions.length, 2);
      expect(
        registry.transactions[1]!.changes,
        _transaction('m1').changes,
      );
    });
  });

  group('CloudFirestoreStorage: deletions (tombstones map-полей)', () {
    test('удалённые ключи вычёркиваются из JSON перед set', () async {
      await authAsUser1();
      final user = User(id: 'user1', name: 'Alice')
        ..children['staleId'] = 'Task'
        ..children['liveId'] = 'Task';

      await storage.saveItems(
        {'user1': user},
        deletions: {
          'user1': {
            'children': {'staleId'},
          },
        },
      );

      final written = mockFirestore.store['models/user1']!;
      expect((written['children'] as Map).keys, ['liveId']);
      // Сама модель транспорт не трогает (toJson отдал живой map - вычеркивание
      // шло по копии).
      expect(user.children.keys.toSet(), {'staleId', 'liveId'});
    });

    test('маркер-форма RTDB ({id: \'\'}) в JSON не пишется', () async {
      await authAsUser1();
      final user = User(id: 'user1', name: 'Alice')
        ..children['staleId'] = 'Task';

      await storage.saveItems(
        {'user1': user},
        deletions: {
          'user1': {
            'children': {'staleId'},
          },
        },
      );

      final written = mockFirestore.store['models/user1']!;
      expect((written['children'] as Map), isEmpty);
    });
  });

  group('CloudFirestoreStorage: isReady/connection', () {
    test('после init без auth: isReady false, connection первый emit false',
        () async {
      expect(storage.isConnected, isTrue);
      expect(storage.isAuthenticated, isFalse);
      expect(storage.authLogin, isNull);
      expect(storage.isReady, isFalse);
      expect(storage.canReadRegistries, isFalse);

      final events = <bool>[];
      final sub = storage.connection.listen(events.add);
      await Future<void>.delayed(Duration.zero);
      await sub.cancel();
      expect(events, [false]);
    });

    test('auth подтверждает личность: isReady true, connection true', () async {
      final events = <bool>[];
      final sub = storage.connection.listen(events.add);
      await Future<void>.delayed(Duration.zero);

      expect(await storage.auth('user1', 'secret'), isTrue);
      await Future<void>.delayed(Duration.zero);
      await sub.cancel();

      expect(storage.isAuthenticated, isTrue);
      expect(storage.authLogin, 'user1');
      expect(storage.isReady, isTrue);
      expect(storage.canReadRegistries, isTrue);
      expect(events, [false, true]);
    });

    test('createUserAndAuth подтверждает личность', () async {
      expect(await storage.createUserAndAuth('user2', 'secret'), isTrue);
      expect(storage.isReady, isTrue);
      expect(storage.authLogin, 'user2');
    });

    test('неверные креды - InvalidCredentialException, личность не ставится',
        () async {
      mockAuth.signInErrorCode = 'invalid-credential';
      await expectLater(
        storage.auth('user1', 'wrong'),
        throwsA(isA<InvalidCredentialException>()),
      );
      expect(storage.isReady, isFalse);
    });

    test('signOut снимает личность и connection false', () async {
      await authAsUser1();
      final events = <bool>[];
      final sub = storage.connection.listen(events.add);
      await Future<void>.delayed(Duration.zero);

      await storage.signOut();
      await Future<void>.delayed(Duration.zero);
      await sub.cancel();

      expect(storage.isAuthenticated, isFalse);
      expect(storage.authLogin, isNull);
      expect(storage.isReady, isFalse);
      expect(mockAuth.signedOutCalls, hasLength(1));
      expect(events, [true, false]);
    });
  });

  group('CloudFirestoreStorage: watchRegistries', () {
    test('не инициализированное хранилище - закрытый поток', () async {
      final fresh = CloudFirestoreStorage();
      final events = <RegistryChangeEvent>[];
      final done = Completer<void>();
      fresh.watchRegistries(['reg1']).listen(
        events.add,
        onDone: done.complete,
      );
      await done.future;
      expect(events, isEmpty);
    });

    test('события реестра доходят подписчику, cancel снимает подписку',
        () async {
      await authAsUser1();
      mockFirestore.put('registries/reg1', {'lastIdx': 3});

      final events = <RegistryChangeEvent>[];
      final sub = storage.watchRegistries(['reg1']).listen(events.add);
      await Future<void>.delayed(Duration.zero);

      // SDK отдал первый снапшот сразу (текущее состояние реестра).
      expect(events, isNotEmpty);
      expect(events.last.registryId, 'reg1');

      // Изменение реестра на «сервере» - событие с новым lastIdx.
      mockFirestore.put('registries/reg1', {'lastIdx': 4});
      mockFirestore.emit('registries/reg1');
      await Future<void>.delayed(Duration.zero);
      expect(events.last.lastIndex, 4);

      await sub.cancel();
      await Future<void>.delayed(Duration.zero);
      expect(mockFirestore._snapshotStreams['registries/reg1'], isEmpty);
    });
  });

  group('CloudFirestoreStorage: goOnline', () {
    test('goOnline кикает enableNetwork и делает проба-чтение', () async {
      await authAsUser1();
      expect(mockFirestore.enableNetworkCalls, 0);
      storage.goOnline();
      // Кик и проба асинхронные (unawaited): даем им дойти.
      await Future<void>.delayed(Duration.zero);
      await Future<void>.delayed(Duration.zero);
      expect(mockFirestore.enableNetworkCalls, 1);
    });

    test('goOnline без init - тихий no-op', () async {
      final fresh = CloudFirestoreStorage();
      expect(() => fresh.goOnline(), returnsNormally);
      expect(mockFirestore.enableNetworkCalls, 0);
    });
  });

  group('CloudFirestoreStorage: raw storage', () {
    test('saveRaw без личности - false, транспорта нет', () async {
      expect(await storage.saveRaw('invitations/x', {'a': 1}), isFalse);
      expect(mockFirestore.store, isEmpty);
    });

    test('saveRaw merge: соседние ключи выживают', () async {
      await authAsUser1();
      mockFirestore.put('invitations/inv1', {
        'payload': 'p',
        'status': 'pending',
      });

      final saved = await storage.saveRaw(
        'invitations/inv1',
        {'status': 'accepted'},
        merge: true,
      );

      expect(saved, isTrue);
      final written = mockFirestore.store['invitations/inv1']!;
      expect(written['payload'], 'p');
      expect(written['status'], 'accepted');
    });

    test('saveRaw merge: отказ чтения отменяет запись (без стирания)',
        () async {
      await authAsUser1();
      mockFirestore.put('invitations/inv1', {
        'payload': 'p',
        'status': 'pending',
      });
      mockFirestore.getError = FirebaseException(
        plugin: 'cloud_firestore',
        code: 'unavailable',
      );

      final saved = await storage.saveRaw(
        'invitations/inv1',
        {'status': 'accepted'},
        merge: true,
      );

      expect(saved, isFalse);
      expect(mockFirestore.store['invitations/inv1']!['status'], 'pending');
    });

    test('saveRawChild дописывает лист в JSON записи-предка (как в RTDB)',
        () async {
      await authAsUser1();
      mockFirestore.put('invitations/inv1', {
        'id': 'inv1',
        'status': 'pending',
      });

      final saved =
          await storage.saveRawChild('invitations/inv1/approvals/user1', true);

      expect(saved, isTrue);
      // Отдельного документа для дочернего пути не появилось.
      expect(mockFirestore.store.keys
          .where((k) => k.startsWith('invitations/inv1__')), isEmpty);
      final written = mockFirestore.store['invitations/inv1']!;
      expect(written['id'], 'inv1');
      expect(written['status'], 'pending');
      expect(written['approvals']['user1'], isTrue);
    });

    test('saveRawChild без записи-предка создает родительскую запись',
        () async {
      await authAsUser1();

      // Родитель 'a/b' адресуем (коллекция 'a' + документ 'b'); родитель из
      // одного сегмента в Firestore-раскладке не адресуем (нет id документа).
      final saved = await storage.saveRawChild('a/b/leaf', 42);

      expect(saved, isTrue);
      expect(mockFirestore.store['a/b'], {'leaf': 42});
    });

    test('readRaw и readRawPrefix читают записи', () async {
      await authAsUser1();
      mockFirestore.put('invitations/a1', {'id': 'a1'});
      mockFirestore.put('invitations/a2', {'id': 'a2'});
      mockFirestore.put('push/x', {'token': 't'});

      expect((await storage.readRaw('invitations/a1'))?['id'], 'a1');
      expect(await storage.readRaw('absent'), isNull);
      final prefix = await storage.readRawPrefix('invitations/');
      expect(prefix.map((m) => m['id']), unorderedEquals(['a1', 'a2']));
    });
  });
}
