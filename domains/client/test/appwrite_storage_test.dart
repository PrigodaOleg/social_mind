import 'dart:async';
import 'dart:convert';

import 'package:appwrite/appwrite.dart';
// SDK не экспортирует models.dart - типы Row/RowList/Session для фейков.
import 'package:appwrite/models.dart' as models;
import 'package:flutter_test/flutter_test.dart';
import 'package:hashlib/hashlib.dart';

import 'package:kinnee/repository/repository.dart'; // экспортирует и models
import 'package:kinnee/remote_storage/remote_storage.dart'; // export appwrite.dart

// Фейки сервисов SDK: реальный инстанс Appwrite не нужен (CI Appwrite-джобу
// не исполняет). Фейки наследуют конкретные классы SDK - переопределяются
// только методы, которые вызывает транспорт.
class FakeTablesDB extends TablesDB {
  FakeTablesDB() : super(_stubClient);

  final upserts = <({String tableId, String rowId, Map data})>[];
  final deletes = <({String tableId, String rowId})>[];

  /// Строки по таблицам: listRows игнорирует queries - каждый тест кладет
  /// ровно те строки, которые должен увидеть транспорт.
  final tableRows = <String, List<models.Row>>{};

  /// Строки по адресам для getRow: '$tableId/$rowId'.
  final rows = <String, models.Row>{};

  Object? getRowError;
  Object? upsertRowError;
  Object? deleteRowError;
  Object? listRowsError;

  models.Row putRow(String tableId, String rowId, Map<String, dynamic> data) {
    final row = _row(tableId, rowId, data);
    rows['$tableId/$rowId'] = row;
    // listRows читает из tableRows (getRow - из rows): кладем в оба,
    // как настоящий upsert.
    tableRows.putIfAbsent(tableId, () => []).add(row);
    return row;
  }

  models.Row _row(String tableId, String rowId, Map<String, dynamic> data) =>
      models.Row(
        $id: rowId,
        $sequence: '1',
        $tableId: tableId,
        $databaseId: AppwriteStorage.databaseId,
        $createdAt: '',
        $updatedAt: '',
        $permissions: const [],
        data: data,
      );

  @override
  Future<models.Row> getRow({
    required String databaseId,
    required String tableId,
    required String rowId,
    List<String>? queries,
    String? transactionId,
  }) async {
    if (getRowError != null) throw getRowError!;
    final row = rows['$tableId/$rowId'];
    if (row == null) {
      throw AppwriteException('Row not found', 404, 'row_not_found');
    }
    return row;
  }

  @override
  Future<models.Row> upsertRow({
    required String databaseId,
    required String tableId,
    required String rowId,
    Map? data,
    List<String>? permissions,
    String? transactionId,
  }) async {
    if (upsertRowError != null) throw upsertRowError!;
    final payload = Map<String, dynamic>.from(data ?? {});
    upserts.add((tableId: tableId, rowId: rowId, data: payload));
    final row = _row(tableId, rowId, payload);
    rows['$tableId/$rowId'] = row;
    tableRows.putIfAbsent(tableId, () => []).add(row);
    return row;
  }

  @override
  Future<models.RowList> listRows({
    required String databaseId,
    required String tableId,
    List<String>? queries,
    String? transactionId,
    bool? total,
    int? ttl,
  }) async {
    if (listRowsError != null) throw listRowsError!;
    var list = List<models.Row>.of(tableRows[tableId] ?? const <models.Row>[]);
    // Запросы SDK - JSON-строки Query вида {"method":..., "attribute":...,
    // "values":[...]}: разбираем equal/startsWith/gte/orderAsc/limit
    // (достаточно для транспорта), чтобы проба пути в saveRawChild и окно
    // readRegistry работали как на настоящем сервере.
    for (final q in queries ?? const <String>[]) {
      final decoded = jsonDecode(q) as Map<String, dynamic>;
      final method = decoded['method'];
      final attribute = decoded['attribute'] as String?;
      final rawValues = decoded['values'];
      final value = rawValues is List && rawValues.isNotEmpty
          ? rawValues.first
          : null;
      if (attribute == 'path' && method == 'equal') {
        list = list.where((r) => r.data['path'] == value).toList();
      } else if (attribute == 'path' && method == 'startsWith') {
        list = list
            .where(
              (r) =>
                  (r.data['path'] as String).startsWith(value as String),
            )
            .toList();
      } else if (attribute == 'registry_id' && method == 'equal') {
        list = list.where((r) => r.data['registry_id'] == value).toList();
      } else if (attribute == 'idx' && method == 'greaterThanEqual') {
        list = list
            .where((r) => (r.data['idx'] as int) >= (value as int))
            .toList();
      } else if (method == 'orderAsc') {
        list.sort(
          (a, b) =>
              (a.data[attribute] as int).compareTo(b.data[attribute] as int),
        );
      } else if (method == 'limit') {
        list = list.take(value as int).toList();
      }
    }
    return models.RowList(total: list.length, rows: list);
  }

  @override
  Future deleteRow({
    required String databaseId,
    required String tableId,
    required String rowId,
    String? transactionId,
  }) async {
    if (deleteRowError != null) throw deleteRowError!;
    deletes.add((tableId: tableId, rowId: rowId));
    rows.remove('$tableId/$rowId');
  }
}

class FakeAccount extends Account {
  FakeAccount() : super(_stubClient);

  int createCalls = 0;
  int sessionCalls = 0;
  int deleteSessionCalls = 0;
  Object? createError;
  Object? sessionError;

  @override
  Future<models.User> create({
    required String userId,
    required String email,
    required String password,
    String? name,
  }) async {
    createCalls++;
    if (createError != null) throw createError!;
    return models.User.fromMap({'\$id': userId, 'email': email});
  }

  @override
  Future<models.Session> createEmailPasswordSession({
    required String email,
    required String password,
    int? duration,
  }) async {
    sessionCalls++;
    if (sessionError != null) throw sessionError!;
    return models.Session.fromMap({'current': true});
  }

  @override
  Future deleteSession({required String sessionId}) async {
    deleteSessionCalls++;
  }
}

class FakeSubscription {
  final StreamController<RealtimeMessage> controller;
  bool closed = false;
  late final RealtimeSubscription subscription;
  final void Function(FakeSubscription) _onRemoved;

  FakeSubscription(this._onRemoved)
      : controller = StreamController<RealtimeMessage>() {
    subscription = RealtimeSubscription(
      controller: controller,
      channels: const [],
      queries: const [],
      // Семантика SDK 29: unsubscribe снимает подписку (сокет открыт),
      // close() снимает подписку и закрывает сокет, только когда активных
      // подписок не осталось - ровно то, на что рассчитывает onCancel.
      unsubscribe: () async => _removed(),
      close: () async {
        _removed();
        if (_owner.active.isEmpty) await _owner.disconnect();
      },
      update: ({List<Object>? channels, List<String>? queries}) async {},
    );
  }

  late FakeRealtime _owner;

  void _removed() {
    closed = true;
    _onRemoved(this);
  }
}

class FakeRealtime implements Realtime {
  final active = <FakeSubscription>[];
  int disconnects = 0;

  FakeRealtime push(RealtimeMessage message) {
    for (final sub in List.of(active)) {
      sub.controller.add(message);
    }
    return this;
  }

  @override
  RealtimeSubscription subscribe(
    List<Object> channels, {
    List<String> queries = const [],
  }) {
    final sub = FakeSubscription((s) => active.remove(s)).._owner = this;
    active.add(sub);
    return sub.subscription;
  }

  @override
  Future<void> disconnect() async => disconnects++;

  @override
  void upsertPresence({
    required String status,
    required String presenceId,
    List<String>? permissions,
    Map<String, dynamic>? metadata,
  }) {}

  @override
  int? get closeCode => null;

  @override
  Client get client => _stubClient;
}

final Client _stubClient = Client(endPoint: 'https://example.invalid/v1');

/// Хранилище, готовое к записям: init + фейки + авторизация user1.
Future<(AppwriteStorage, FakeTablesDB, FakeAccount)> _authedStorage() async {
  final tables = FakeTablesDB();
  final account = FakeAccount();
  final storage = AppwriteStorage();
  await storage.init('https://example.invalid/v1', anonKey: 'test-project');
  storage
    ..debugTables = tables
    ..debugAccount = account
    ..debugRealtime = FakeRealtime();
  await storage.auth('user1', 'secret');
  return (storage, tables, account);
}

Transaction _transaction(String modelId) => Transaction.zero(
      'user1',
      'test',
      'update',
      [modelId],
      'user1',
    );

void main() {
  group('AppwriteStorage contract: записи', () {
    test('saveItems до авторизации - not-authenticated, транспорт не тронут',
        () async {
      final tables = FakeTablesDB();
      final account = FakeAccount();
      final storage = AppwriteStorage();
      await storage.init('https://example.invalid/v1', anonKey: 'test-project');
      storage
        ..debugTables = tables
        ..debugAccount = account
        ..debugRealtime = FakeRealtime();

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
      expect(tables.upserts, isEmpty);
    });

    test('saveItems: сетевая/серверная ошибка - RemoteStorageUnavailable',
        () async {
      final (storage, tables, _) = await _authedStorage();
      tables.upsertRowError = AppwriteException('boom', 500, 'server_error');

      await expectLater(
        storage.saveItems({'user1': User(id: 'user1', name: 'a')}),
        throwsA(
          isA<RemoteStorageUnavailable>()
              .having((e) => e.code, 'code', '500'),
        ),
      );
    });

    test('saveItems: отказ доступа - RemoteStorageWriteCollision', () async {
      final (storage, tables, _) = await _authedStorage();
      tables.upsertRowError = AppwriteException('forbidden', 403, null);

      await expectLater(
        storage.saveItems({'user1': User(id: 'user1', name: 'a')}),
        throwsA(isA<RemoteStorageWriteCollision>()),
      );
    });

    test(
        'saveItems: отказ по типу ошибки без HTTP-кода - тоже коллизия',
        () async {
      final (storage, tables, _) = await _authedStorage();
      tables.upsertRowError = AppwriteException('denied', null,
          'general_access_forbidden');

      await expectLater(
        storage.saveItems({'user1': User(id: 'user1', name: 'a')}),
        throwsA(isA<RemoteStorageWriteCollision>()),
      );
    });

    test('deleteItems: контракт тот же, 404 - модель уже удалена (успех)',
        () async {
      final (storage, tables, _) = await _authedStorage();
      tables.deleteRowError = AppwriteException('gone', 404, 'row_not_found');

      expect(await storage.deleteItems({'m1': User(id: 'm1', name: 'a')}), 1);

      tables.deleteRowError = AppwriteException('boom', 503, 'server_error');
      await expectLater(
        storage.deleteItems({'m1': User(id: 'm1', name: 'a')}),
        throwsA(isA<RemoteStorageUnavailable>()),
      );
    });

    test('saveItems реестра: удаленная голова впереди - коллизия', () async {
      final (storage, tables, _) = await _authedStorage();
      final registry = Registry(id: 'reg1', parentId: 'user1')
        ..addNewTransaction(_transaction('m1'));
      tables.putRow('registries', 'reg1', {'parent_id': 'user1', 'last_idx': 5});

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
    });

    test('saveItems реестра: голова пишется вместе с транзакцией', () async {
      final (storage, tables, _) = await _authedStorage();
      final registry = Registry(id: 'reg1', parentId: 'user1')
        ..addNewTransaction(_transaction('m0'))
        ..addNewTransaction(_transaction('m1'));
      tables.putRow('registries', 'reg1', {'parent_id': 'user1', 'last_idx': 0});

      expect(await storage.saveItems({'reg1': registry}), 1);

      final head = tables.upserts
          .firstWhere((u) => u.tableId == 'registries' && u.rowId == 'reg1');
      expect(head.data['last_idx'], 1);
      final transaction = tables.upserts
          .firstWhere((u) => u.tableId == 'registry_transactions');
      expect(transaction.data['idx'], 1);
    });
  });

  group('AppwriteStorage contract: чтения', () {
    test('getItem: 404 - null, прочая ошибка - RemoteStorageUnavailable',
        () async {
      final (storage, tables, _) = await _authedStorage();

      expect(await storage.getItem(id: 'absent'), isNull);

      tables.getRowError = AppwriteException('boom', 503, 'server_error');
      await expectLater(
        storage.getItem(id: 'user1'),
        throwsA(isA<RemoteStorageUnavailable>()),
      );
    });

    test('getItem: пустой id не доходит до транспорта', () async {
      final (storage, tables, _) = await _authedStorage();
      expect(await storage.getItem(id: ''), isNull);
      expect(tables.rows, isEmpty);
    });

    test('getItem: модель читается из нативного JSON (списки - списками)',
        () async {
      final (storage, tables, _) = await _authedStorage();
      final user = User(id: 'user1', name: 'Alice')..domainsIds = ['d1', 'd2'];
      // Схема таблицы models: JSON модели - в строковом атрибуте data.
      tables.putRow('models', 'user1', {'data': jsonEncode(user.toJson())});

      final model = await storage.getItem(id: 'user1') as User;
      expect(model.name, 'Alice');
      expect(model.domainsIds, ['d1', 'd2']);
    });

    test('readRegistry: не готово - RemoteStorageUnavailable, не null',
        () async {
      final fresh = AppwriteStorage();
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

      final tables = FakeTablesDB();
      final storage = AppwriteStorage();
      await storage.init('https://example.invalid/v1', anonKey: 'test-project');
      storage
        ..debugTables = tables
        ..debugAccount = FakeAccount()
        ..debugRealtime = FakeRealtime();
      await expectLater(
        storage.readRegistry('reg1'),
        throwsA(
          isA<RemoteStorageUnavailable>().having(
            (e) => e.code,
            'code',
            'not-authenticated',
          ),
        ),
      );
    });

    test('readRegistry: 404 - null (реестра нет), 5xx - ошибка', () async {
      final (storage, tables, _) = await _authedStorage();

      expect(await storage.readRegistry('reg1'), isNull);

      tables.getRowError = AppwriteException('boom', 500, 'server_error');
      await expectLater(
        storage.readRegistry('reg1'),
        throwsA(isA<RemoteStorageUnavailable>()),
      );
    });

    test('readRegistry: голова и транзакции читаются', () async {
      final (storage, tables, _) = await _authedStorage();
      tables.putRow('registries', 'reg1', {
        'parent_id': 'user1',
        'last_idx': 2,
      });
      tables.tableRows['registry_transactions'] = [
        tables.putRow('registry_transactions', 'r1', {
          'registry_id': 'reg1',
          'idx': 1,
          'data': jsonEncode(_transaction('m1').toJson()),
        }),
        tables.putRow('registry_transactions', 'r2', {
          'registry_id': 'reg1',
          'idx': 2,
          'data': jsonEncode(_transaction('m2').toJson()),
        }),
      ];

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

    test('readRegistry: транзакции с битым JSON пропускаются (не краш)',
        () async {
      final (storage, tables, _) = await _authedStorage();
      tables.putRow('registries', 'reg1', {'parent_id': 'user1', 'last_idx': 1});
      tables.tableRows['registry_transactions'] = [
        tables.putRow('registry_transactions', 'r1', {
          'registry_id': 'reg1',
          'idx': 1,
          'data': 'not-a-json{',
        }),
      ];

      final registry = await storage.readRegistry('reg1');
      expect(registry, isNotNull);
      expect(registry!.transactions, isEmpty);
    });
  });

  group('AppwriteStorage: deletions (tombstones map-полей)', () {
    test('удалённые ключи вычёркиваются из JSON перед upsert', () async {
      final (storage, tables, _) = await _authedStorage();
      final user = User(id: 'user1', name: 'Alice')
        ..children['staleId'] = 'Task'
        ..children['liveId'] = 'Task';

      await storage.saveItems(
        {'user1': user},
        deletions: {'user1': {'children': {'staleId'}}},
      );

      final written =
          jsonDecode(tables.upserts.single.data['data'] as String)
              as Map<String, dynamic>;
      expect((written['children'] as Map).keys, ['liveId']);
    });

    test('ключи не из deletions и чужие модели не трогаются', () async {
      final (storage, tables, _) = await _authedStorage();
      final user = User(id: 'user1', name: 'Alice')
        ..children['a'] = 'Task';
      final other = User(id: 'other', name: 'Bob')..children['b'] = 'Task';

      await storage.saveItems(
        {'user1': user, 'other': other},
        deletions: {'user1': {'children': {'zzz'}}},
      );

      expect(tables.upserts.length, 2);
      final otherWritten = tables.upserts
          .firstWhere((u) => u.rowId == 'other')
          .data['data'] as String;
      expect(otherWritten, contains('"b":"Task"'));
    });

    test('маркер-форма RTDB ({id: \'\'}) в JSON не пишется', () async {
      final (storage, tables, _) = await _authedStorage();
      final user = User(id: 'user1', name: 'Alice')
        ..children['staleId'] = 'Task';

      await storage.saveItems(
        {'user1': user},
        deletions: {'user1': {'children': {'staleId'}}},
      );

      final written =
          jsonDecode(tables.upserts.single.data['data'] as String)
              as Map<String, dynamic>;
      expect((written['children'] as Map), isEmpty);
    });
  });

  group('AppwriteStorage: isReady/connection', () {
    test('после init без auth: isReady false, connection первый emit false',
        () async {
      final storage = AppwriteStorage();
      await storage.init('https://example.invalid/v1', anonKey: 'test-project');
      storage
        ..debugTables = FakeTablesDB()
        ..debugAccount = FakeAccount()
        ..debugRealtime = FakeRealtime();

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

    test('auth подтверждает личность: isReady true, connection true',
        () async {
      final tables = FakeTablesDB();
      final account = FakeAccount();
      final storage = AppwriteStorage();
      await storage.init('https://example.invalid/v1', anonKey: 'test-project');
      storage
        ..debugTables = tables
        ..debugAccount = account
        ..debugRealtime = FakeRealtime();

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
      // Подписка до auth: false (текущее состояние), затем true (переход).
      expect(events, [false, true]);
    });

    test('createUserAndAuth подтверждает личность', () async {
      final account = FakeAccount();
      final fresh = AppwriteStorage();
      await fresh.init('https://example.invalid/v1', anonKey: 'test-project');
      fresh
        ..debugTables = FakeTablesDB()
        ..debugAccount = account
        ..debugRealtime = FakeRealtime();
      expect(await fresh.createUserAndAuth('user2', 'secret'), isTrue);
      expect(fresh.isReady, isTrue);
      expect(fresh.authLogin, 'user2');
    });

    test('неверные креды - InvalidCredentialException, личность не ставится',
        () async {
      final tables = FakeTablesDB();
      final account = FakeAccount()..sessionError =
          AppwriteException('invalid', 401, 'user_invalid_credentials');
      final storage = AppwriteStorage();
      await storage.init('https://example.invalid/v1', anonKey: 'test-project');
      storage
        ..debugTables = tables
        ..debugAccount = account
        ..debugRealtime = FakeRealtime();

      await expectLater(
        storage.auth('user1', 'wrong'),
        throwsA(isA<InvalidCredentialException>()),
      );
      expect(storage.isReady, isFalse);
    });

    test('signOut снимает личность и connection false; сессия удаляется',
        () async {
      final (storage, _, account) = await _authedStorage();
      final events = <bool>[];
      final sub = storage.connection.listen(events.add);
      await Future<void>.delayed(Duration.zero);

      await storage.signOut();
      await Future<void>.delayed(Duration.zero);
      await sub.cancel();

      expect(storage.isAuthenticated, isFalse);
      expect(storage.authLogin, isNull);
      expect(storage.isReady, isFalse);
      expect(account.deleteSessionCalls, 1);
      expect(events, [true, false]);
    });
  });

  group('AppwriteStorage: watchRegistries и общий сокет', () {
    test('onCancel снимает только свою подписку, сокет жив', () async {
      final (storage, _, _) = await _authedStorage();
      final realtime = FakeRealtime();
      storage.debugRealtime = realtime;

      final events1 = <RegistryChangeEvent>[];
      final events2 = <RegistryChangeEvent>[];
      final s1 = storage.watchRegistries(['reg1']).listen(events1.add);
      final s2 = storage.watchRegistries(['reg2']).listen(events2.add);
      expect(realtime.active.length, 2);

      await s1.cancel();
      expect(realtime.disconnects, 0); // сокет общего назначения жив
      expect(realtime.active.length, 1);

      await s2.cancel();
      // Последняя подписка снята - сокет закрыт.
      expect(realtime.disconnects, 1);
      expect(realtime.active, isEmpty);
    });

    test('события реестра доходят подписчику', () async {
      final (storage, _, _) = await _authedStorage();
      final realtime = FakeRealtime();
      storage.debugRealtime = realtime;

      final events = <RegistryChangeEvent>[];
      final sub = storage.watchRegistries(['reg1']).listen(events.add);
      realtime.push(RealtimeMessage(
        events: const [],
        payload: {'last_idx': 3},
        channels: const [],
        timestamp: '',
      ));
      await Future<void>.delayed(Duration.zero);
      await sub.cancel();

      expect(events.single.registryId, 'reg1');
      expect(events.single.lastIndex, 3);
    });

    test('не инициализированное хранилище - закрытый поток', () async {
      final fresh = AppwriteStorage();
      final events = <RegistryChangeEvent>[];
      final done = Completer<void>();
      fresh.watchRegistries(['reg1']).listen(
        events.add,
        onDone: done.complete,
      );
      await done.future;
      expect(events, isEmpty);
    });
  });

  group('AppwriteStorage: raw storage', () {
    test('saveRaw без личности - false, транспорта нет', () async {
      final tables = FakeTablesDB();
      final storage = AppwriteStorage();
      await storage.init('https://example.invalid/v1', anonKey: 'test-project');
      storage
        ..debugTables = tables
        ..debugAccount = FakeAccount()
        ..debugRealtime = FakeRealtime();

      expect(await storage.saveRaw('invitations/x', {'a': 1}), isFalse);
      expect(tables.upserts, isEmpty);
    });

    test('saveRaw merge: соседние ключи выживают', () async {
      final (storage, tables, _) = await _authedStorage();
      final path = 'invitations/inv1';
      tables.putRow('raw_storage', md5sum(path), {
        'path': path,
        'data': jsonEncode({'payload': 'p', 'status': 'pending'}),
      });

      final saved = await storage.saveRaw(
        path,
        {'status': 'accepted'},
        merge: true,
      );

      expect(saved, isTrue);
      final written =
          jsonDecode(tables.upserts.single.data['data'] as String)
              as Map<String, dynamic>;
      expect(written['payload'], 'p');
      expect(written['status'], 'accepted');
    });

    test('saveRaw merge: отказ чтения отменяет запись (без стирания)',
        () async {
      final (storage, tables, _) = await _authedStorage();
      tables.listRowsError = AppwriteException('boom', 500, 'server_error');

      final saved = await storage.saveRaw(
        'invitations/inv1',
        {'status': 'accepted'},
        merge: true,
      );

      expect(saved, isFalse);
      expect(tables.upserts, isEmpty);
    });

    test('saveRawChild дописывает лист в JSON записи-предка (как в RTDB)',
        () async {
      final (storage, tables, _) = await _authedStorage();
      final path = 'invitations/inv1';
      tables.putRow('raw_storage', md5sum(path), {
        'path': path,
        'data': jsonEncode({'id': 'inv1', 'status': 'pending'}),
      });

      // Голос едет по дочернему пути приглашения: в JSON записи inv1
      // появляется вложенный approvals, а не отдельная строка.
      final saved =
          await storage.saveRawChild('$path/approvals/user1', true);

      expect(saved, isTrue);
      final voteUpsert = tables.upserts.single;
      expect(voteUpsert.rowId, md5sum(path));
      final written =
          jsonDecode(voteUpsert.data['data'] as String) as Map<String, dynamic>;
      expect(written['id'], 'inv1');
      expect(written['status'], 'pending');
      expect(written['approvals']['user1'], isTrue);
    });

    test('saveRawChild без записи-предка создает родительскую запись',
        () async {
      final (storage, tables, _) = await _authedStorage();

      final saved = await storage.saveRawChild('fresh/leaf', 42);

      expect(saved, isTrue);
      final upsert = tables.upserts.single;
      expect(upsert.rowId, md5sum('fresh'));
      expect(
        jsonDecode(upsert.data['data'] as String),
        {'leaf': 42},
      );
    });
  });

  group('AppwriteStorage: init', () {
    test('невалидный instance отклоняется', () async {
      final storage = AppwriteStorage();
      expect(
        await storage.init('http://insecure.example', anonKey: 'p'),
        isFalse,
      );
      expect(
        await storage.init('https://user:pass@evil.example/v1', anonKey: 'p'),
        isFalse,
      );
      expect(storage.isReady, isFalse);
      // Поврежденные настройки - не «нет конфигурации сборки»: такой отказ
      // вали логин, как раньше.
      expect(storage.initUnconfigured, isFalse);
    });

    test('без project id - false (не подключаемся наугад)', () async {
      final storage = AppwriteStorage();
      expect(
        await storage.init('https://example.invalid/v1', anonKey: ''),
        isFalse,
      );
      // Это «нет конфигурации сборки» (initUnconfigured): tryLogin пропустит
      // хранилище, не валив логин.
      expect(storage.initUnconfigured, isTrue);
      // Повторный init с валидной конфигурацией сбрасывает пометку.
      expect(
        await storage.init(
          'https://example.invalid/v1',
          anonKey: 'test-project',
        ),
        isTrue,
      );
      expect(storage.initUnconfigured, isFalse);
    });
  });
}
