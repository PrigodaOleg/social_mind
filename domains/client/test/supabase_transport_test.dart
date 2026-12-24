// Unit-тесты контракта транспорта SupabaseStorage на подставном http.Client.
//
// SupabaseClient принимает httpClient в конструкторе и ведет через него ВЕСЬ
// трафик (REST/PostgREST и auth/GoTrue): подставной клиент возвращает
// заготовленные ответы, а builders и разбор ошибок SDK остаются настоящими.
// Реальный инстанс Supabase не нужен (CI гоняет эти тесты в общем
// `flutter test`; живая схема/RLS покрывается джобой supabase-tests против
// локального стека - test/supabase_storage_test.dart).
//
// По образцу test/appwrite_storage_test.dart (#117).
import 'dart:async';
import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http; // ignore: depend_on_referenced_packages
import 'package:supabase_flutter/supabase_flutter.dart' hide User;

import 'package:kinnee/repository/repository.dart'; // экспортирует и models
import 'package:kinnee/remote_storage/remote_storage.dart'; // export supabase.dart

// --- Подставной сервер -------------------------------------------------------

/// Фейковый http.Client: мини-PostgREST + mini-GoTrue над хеш-таблицами.
/// Понимает фильтры eq/in/gte/lt, order и limit - достаточно для запросов
/// транспорта (select-цепочки builders остаются настоящими).
class _FakeSupabaseHttp extends http.BaseClient {
  /// Строки таблиц: 'models' -> [{id, data}, ...] и т.д.
  final rest = <String, List<Map<String, dynamic>>>{};

  /// Аккаунты auth: email -> пароль.
  final authUsers = <String, String>{};

  /// Отказать в следующем auth неверными кредами (400 invalid_credentials).
  bool invalidCredentials = false;

  /// Текущий email сессии (заполняют signup/token).
  String? sessionEmail;

  /// Все запросы: (method, path) - для тестов goOnline/probe.
  final sent = <({String method, String path})>[];

  /// Ответ на СЛЕДУЮЩИЙ запрос (ошибка сети/сервера), после одного
  /// использования сбрасывается.
  ({int status, String body})? nextError;

  int get logoutCalls =>
      sent.where((s) => s.path.endsWith('/auth/v1/logout')).length;

  http.StreamedResponse _respond(int status, String body) {
    // request обязателен: postgrest._parseResponse читает response.request!
    // (метод и заголовок Accept), Response.fromStream переносит его из
    // StreamedResponse.
    return http.StreamedResponse(
      Stream.value(utf8.encode(body)),
      status,
      request: _currentRequest,
      headers: {
        'content-type': 'application/json',
        // Современная версия API: gotrue по этому заголовку выбирает поле
        // кода ошибки ('code' вместо легаси 'error_code') при разборе отказов.
        'x-supabase-api-version': '2024-01-01',
      },
    );
  }

  /// Запрос, обрабатываемый прямо сейчас (см. [_respond]).
  http.BaseRequest? _currentRequest;

  @override
  Future<http.StreamedResponse> send(http.BaseRequest request) async {
    final req = request as http.Request;
    final uri = req.url;
    final path = uri.path;
    sent.add((method: req.method, path: path));
    _currentRequest = req;
    final error = nextError;
    if (error != null) {
      nextError = null;
      return _respond(error.status, error.body);
    }
    if (path.startsWith('/auth/v1/')) return _auth(req, path, uri);
    if (path.startsWith('/rest/v1/')) {
      return _rest(req, path.substring('/rest/v1/'.length), uri);
    }
    return _respond(404, '{"message":"not found"}');
  }

  Map<String, dynamic> _session(String email) {
    final id = email.split('@').first;
    return {
      'access_token': 'at-$id',
      'token_type': 'bearer',
      'expires_in': 3600,
      'refresh_token': 'r-$id',
      'user': {
        'id': id,
        'email': email,
        'aud': 'authenticated',
        'role': 'authenticated',
        'app_metadata': <String, dynamic>{},
        'user_metadata': <String, dynamic>{},
      },
    };
  }

  Future<http.StreamedResponse> _auth(
    http.Request req,
    String path,
    Uri uri,
  ) async {
    final body =
        req.body.isEmpty ? <String, dynamic>{} : jsonDecode(req.body) as Map;
    switch (path) {
      case '/auth/v1/signup':
        final email = body['email'] as String;
        if (authUsers.containsKey(email)) {
          return _respond(422, '{"code":"user_already_exists","msg":"User already registered"}');
        }
        authUsers[email] = body['password'] as String;
        sessionEmail = email;
        return _respond(200, jsonEncode(_session(email)));
      case '/auth/v1/token':
        final email = body['email'] as String;
        // Фейковый сервер принимает любые креды (регистрацию в тестах
        // можно не проходить) - отказ включается явно.
        if (invalidCredentials) {
          return _respond(
            400,
            '{"code":"invalid_credentials","msg":"Invalid login credentials"}',
          );
        }
        sessionEmail = email;
        return _respond(200, jsonEncode(_session(email)));
      case '/auth/v1/user':
        // updateUser: пароль меняется у текущей сессии.
        return _respond(200, jsonEncode(_session(sessionEmail ?? '')));
      case '/auth/v1/logout':
        sessionEmail = null;
        return _respond(204, '');
    }
    return _respond(404, '{"message":"not found"}');
  }

  // --- мини-PostgREST --------------------------------------------------------

  bool _matches(Map<String, dynamic> row, Map<String, List<String>> filters) {
    for (final entry in filters.entries) {
      final a = row[entry.key];
      for (final v in entry.value) {
        if (v.startsWith('eq.')) {
          if (a != _coerce(a, v.substring(3))) {
            return false;
          }
        } else if (v.startsWith('gte.')) {
          final b = _coerce(a, v.substring(4));
          if (a is num && b is num && !(a >= b)) return false;
          if (a is String && b is String && !(a.compareTo(b) >= 0)) return false;
        } else if (v.startsWith('lt.')) {
          final b = _coerce(a, v.substring(3));
          if (a is num && b is num && !(a < b)) return false;
          if (a is String && b is String && !(a.compareTo(b) < 0)) return false;
        } else if (v.startsWith('in.(')) {
          final inner = v.substring(4, v.length - 1);
          final values = RegExp(r'"([^"]*)"')
              .allMatches(inner)
              .map((m) => m.group(1))
              .toList();
          if (!values.contains(a)) return false;
        }
      }
    }
    return true;
  }

  /// Значения фильтров приходят строками: сравниваем в типе значения строки.
  dynamic _coerce(dynamic sample, String raw) {
    if (sample is int) return int.tryParse(raw) ?? raw;
    return raw;
  }

  Future<http.StreamedResponse> _rest(
    http.Request req,
    String table,
    Uri uri,
  ) async {
    // select/order/limit - параметры запроса, фильтры - остальные ключи
    // (один ключ может нести несколько фильтров, напр. path=gte.X&path=lt.Y).
    final params = uri.queryParametersAll;
    final filters = <String, List<String>>{};
    params.forEach((key, values) {
      if (key != 'select' && key != 'order' && key != 'limit') {
        filters[key] = values;
      }
    });
    final rows = rest.putIfAbsent(table, () => []);
    switch (req.method) {
      case 'GET':
        var found = rows.where((r) => _matches(r, filters)).toList();
        final order = params['order']?.first;
        if (order != null) {
          final parts = order.split('.');
          final field = parts.first;
          final desc = parts.contains('desc');
          found.sort((a, b) {
            final av = a[field], bv = b[field];
            final cmp = (av is num && bv is num)
                ? av.compareTo(bv)
                : '$av'.compareTo('$bv');
            return desc ? -cmp : cmp;
          });
        }
        final limit = params['limit']?.first;
        if (limit != null) found = found.take(int.parse(limit)).toList();
        return _respond(200, jsonEncode(found));
      case 'POST':
        // Upsert: конфликт по PK - обновляются ТОЛЬКО колонки из тела
        // (ON CONFLICT DO UPDATE SET ...), остальная строка остается.
        // Дефолт колонок - как в миграции 0001_init.sql (registries.last_idx
        // default -1): генезис реестра (upsert головы без last_idx) обязан
        // проходить условный UPDATE с .lt(наш индекс).
        final decoded = jsonDecode(req.body);
        final bodies = decoded is List ? decoded : [decoded];
        for (final b in bodies) {
          final row = Map<String, dynamic>.from(b as Map);
          final pk = _pk(table, row);
          final existing = rows.indexWhere((r) => _pk(table, r) == pk);
          if (existing >= 0) {
            rows[existing] = {...rows[existing], ...row};
          } else {
            // Дефолт колонок - как в миграции 0001_init.sql
            // (registries.last_idx default -1), только на INSERT: конфликт
            // по PK колонки вне тела не трогает (ON CONFLICT DO UPDATE).
            // Генезис реестра (upsert головы без last_idx) обязан проходить
            // условный UPDATE с .lt(наш индекс).
            if (table == 'registries' && !row.containsKey('last_idx')) {
              row['last_idx'] = -1;
            }
            rows.add(row);
          }
        }
        return _respond(params.containsKey('select') ? 200 : 201,
            params.containsKey('select') ? '[]' : '');
      case 'PATCH':
        final body = jsonDecode(req.body) as Map;
        final updated = <Map<String, dynamic>>[];
        for (var i = 0; i < rows.length; i++) {
          if (!_matches(rows[i], filters)) continue;
          rows[i] = {...rows[i], ...Map<String, dynamic>.from(body)};
          updated.add(rows[i]);
        }
        return _respond(params.containsKey('select') ? 200 : 204,
            params.containsKey('select') ? jsonEncode(updated) : '');
      case 'DELETE':
        rows.removeWhere((r) => _matches(r, filters));
        return _respond(204, '');
    }
    return _respond(405, '{"message":"method not allowed"}');
  }

  String _pk(String table, Map<String, dynamic> row) {
    switch (table) {
      case 'registry_transactions':
        return '${row['registry_id']}:${row['idx']}';
      case 'raw_storage':
        return '${row['path']}';
      default:
        return '${row['id']}';
    }
  }
}

// --- Хелперы -----------------------------------------------------------------

SupabaseClient _client(_FakeSupabaseHttp fake) => SupabaseClient(
      'https://example.invalid',
      'test-anon-key',
      httpClient: fake,
      // Ретраи REST (503 и др. - retryableStatusCodes с retryCount 3) в
      // unit-тестах отключены: ошибка должна доходить до транспорта с
      // первого ответа фейка, без пауз бэкоффа.
      postgrestOptions: PostgrestClientOptions(retryEnabled: false),
      // Без PKCE (flowType implicit): signUp при pkce требует asyncStorage
      // (хранилище код-верификатора), которого у тестового клиента нет.
      authOptions: AuthClientOptions(
        autoRefreshToken: false,
        authFlowType: AuthFlowType.implicit,
      ),
    );

/// Хранилище, готовое к записям: клиент с фейковым http + авторизация user1.
Future<(SupabaseStorage, _FakeSupabaseHttp)> _authedStorage() async {
  final fake = _FakeSupabaseHttp();
  final storage = SupabaseStorage();
  storage.debugClient = _client(fake);
  await storage.auth('user1', 'secret');
  return (storage, fake);
}

Transaction _transaction(String modelId) => Transaction.zero(
      'user1',
      'test',
      'update',
      [modelId],
      'user1',
    );

void main() {
  group('SupabaseStorage contract: записи', () {
    test('saveItems до авторизации - not-authenticated, транспорт не тронут',
        () async {
      final fake = _FakeSupabaseHttp();
      final storage = SupabaseStorage();
      storage.debugClient = _client(fake);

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
      expect(fake.rest['models'], isNull);
    });

    test('saveItems: сетевая/серверная ошибка - RemoteStorageUnavailable',
        () async {
      final (storage, fake) = await _authedStorage();
      fake.nextError = (status: 500, body: '{"code":"500","message":"boom"}');

      await expectLater(
        storage.saveItems({'user1': User(id: 'user1', name: 'a')}),
        throwsA(
          isA<RemoteStorageUnavailable>()
              .having((e) => e.code, 'code', '500'),
        ),
      );
    });

    test('saveItems: отказ RLS (42501) - RemoteStorageWriteCollision',
        () async {
      final (storage, fake) = await _authedStorage();
      fake.nextError = (
        status: 403,
        body:
            '{"code":"42501","message":"new row violates row-level security policy for table \\"models\\""}',
      );

      await expectLater(
        storage.saveItems({'user1': User(id: 'user1', name: 'a')}),
        throwsA(isA<RemoteStorageWriteCollision>()),
      );
    });

    test(
        'запись: JWT-отказ сервера (PGRST301) - недоступность, не откат',
        () async {
      final (storage, fake) = await _authedStorage();
      // Токен, потерянный в полете: сервер отвечает отказом на запрос,
      // личность в транспорте еще стоит (гейт на стороне репозитория).
      // PGRST301 - не RLS: недоступность (пачка ждет авторизации), не откат.
      fake.nextError = (
        status: 401,
        body: '{"code":"PGRST301","message":"JWT expired"}',
      );

      await expectLater(
        storage.saveItems({'user1': User(id: 'user1', name: 'a')}),
        throwsA(
          isA<RemoteStorageUnavailable>()
              .having((e) => e.code, 'code', 'PGRST301'),
        ),
      );
    });

    test('deleteItems: контракт тот же; удаление отсутствующих - успех',
        () async {
      final (storage, fake) = await _authedStorage();

      expect(
        await storage.deleteItems({'m1': User(id: 'm1', name: 'a')}),
        1,
      );
      expect(fake.rest['models'], isEmpty);

      fake.nextError = (status: 503, body: '{"code":"503","message":"boom"}');
      await expectLater(
        storage.deleteItems({'m1': User(id: 'm1', name: 'a')}),
        throwsA(isA<RemoteStorageUnavailable>()),
      );
    });

    test('deleteItems: RLS-отказ - RemoteStorageWriteCollision', () async {
      final (storage, fake) = await _authedStorage();
      fake.nextError = (
        status: 403,
        body: '{"code":"42501","message":"row-level security"}',
      );
      await expectLater(
        storage.deleteItems({'m1': User(id: 'm1', name: 'a')}),
        throwsA(isA<RemoteStorageWriteCollision>()),
      );
    });

    test('saveItems реестра: удаленная голова впереди - коллизия', () async {
      final (storage, fake) = await _authedStorage();
      final registry = Registry(id: 'reg1', parentId: 'user1')
        ..addNewTransaction(_transaction('m1'));
      fake.rest['registries'] = [
        {'id': 'reg1', 'parent_id': 'user1', 'last_idx': 5},
      ];

      await expectLater(
        storage.saveItems({'reg1': registry}),
        throwsA(isA<RemoteStorageWriteCollision>()),
      );
      // Голова не сдвинулась.
      expect(fake.rest['registries']!.single['last_idx'], 5);
    });

    test('saveItems реестра: голова и транзакция пишутся вместе', () async {
      final (storage, fake) = await _authedStorage();
      final registry = Registry(id: 'reg1', parentId: 'user1')
        ..addNewTransaction(_transaction('m0'))
        ..addNewTransaction(_transaction('m1'));
      fake.rest['registries'] = [
        {'id': 'reg1', 'parent_id': 'user1', 'last_idx': 0},
      ];

      expect(await storage.saveItems({'reg1': registry}), 1);

      expect(fake.rest['registries']!.single['last_idx'], 1);
      final tx = fake.rest['registry_transactions']!.single;
      expect(tx['idx'], 1);
      expect((tx['data'] as Map)['changes'], isNotEmpty);
    });

    test('saveItems реестра: пустой реестр не пишет голову', () async {
      final (storage, fake) = await _authedStorage();
      final registry = Registry(id: 'reg1', parentId: 'user1');
      expect(await storage.saveItems({'reg1': registry}), 1);
      expect(fake.rest['registries'], isNull);
    });

    test('saveItems реестра: генезис (строки головы нет) - запись проходит',
        () async {
      final (storage, fake) = await _authedStorage();
      final registry = Registry(id: 'reg1', parentId: 'user1')
        ..addNewTransaction(_transaction('m0'));
      // Строки головы нет: upsert создает ее с дефолтом last_idx = -1
      // (константа миграции 0001_init.sql, эмулируется фейком) - условный
      // UPDATE с .lt(0) проходит, голова двигается.
      expect(await storage.saveItems({'reg1': registry}), 1);
      expect(fake.rest['registries']!.single['last_idx'], 0);
      expect(fake.rest['registry_transactions']!.single['idx'], 0);
    });
  });

  group('SupabaseStorage contract: чтения', () {
    test('getItem: нет строки - null, ошибка сервера - RemoteStorageUnavailable',
        () async {
      final (storage, fake) = await _authedStorage();

      expect(await storage.getItem(id: 'absent'), isNull);

      fake.nextError = (status: 503, body: '{"code":"503","message":"boom"}');
      await expectLater(
        storage.getItem(id: 'user1'),
        throwsA(isA<RemoteStorageUnavailable>()),
      );
    });

    test('getItem: пустой id не доходит до транспорта', () async {
      final (storage, fake) = await _authedStorage();
      expect(await storage.getItem(id: ''), isNull);
      expect(
        fake.sent.where((s) => s.path.contains('/rest/v1/models')),
        isEmpty,
      );
    });

    test('getItem: модель читается из нативного JSON (списки - списками)',
        () async {
      final (storage, fake) = await _authedStorage();
      final user = User(id: 'user1', name: 'Alice')..domainsIds = ['d1', 'd2'];
      fake.rest['models'] = [
        {'id': 'user1', 'data': user.toJson()},
      ];

      final model = await storage.getItem(id: 'user1') as User;
      expect(model.name, 'Alice');
      expect(model.domainsIds, ['d1', 'd2']);
    });

    test('getItems: пустые id отфильтровываются, ошибка роняет чтение',
        () async {
      final (storage, fake) = await _authedStorage();
      fake.rest['models'] = [
        {'id': 'user1', 'data': User(id: 'user1', name: 'A').toJson()},
      ];
      final items = await storage.getItems(['user1', '', 'user1']);
      expect(items.keys, ['user1']);

      fake.nextError = (status: 500, body: '{"code":"500","message":"boom"}');
      await expectLater(
        storage.getItems(['user1']),
        throwsA(isA<RemoteStorageUnavailable>()),
      );
    });

    test('readRegistry: не готово - RemoteStorageUnavailable, не null', () async {
      final fresh = SupabaseStorage();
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

      final storage = SupabaseStorage();
      storage.debugClient = _client(_FakeSupabaseHttp());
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

    test('readRegistry: нет строки - null (реестра нет), ошибка - throw',
        () async {
      final (storage, fake) = await _authedStorage();

      expect(await storage.readRegistry('reg1'), isNull);

      fake.nextError = (status: 500, body: '{"code":"500","message":"boom"}');
      await expectLater(
        storage.readRegistry('reg1'),
        throwsA(isA<RemoteStorageUnavailable>()),
      );
    });

    test('readRegistry: голова и транзакции читаются', () async {
      final (storage, fake) = await _authedStorage();
      fake.rest['registries'] = [
        {'id': 'reg1', 'parent_id': 'user1', 'last_idx': 2},
      ];
      fake.rest['registry_transactions'] = [
        {
          'registry_id': 'reg1',
          'idx': 1,
          'data': _transaction('m1').toJson(),
        },
        {
          'registry_id': 'reg1',
          'idx': 2,
          'data': _transaction('m2').toJson(),
        },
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
  });

  group('SupabaseStorage: deletions (tombstones map-полей)', () {
    test('удалённые ключи вычёркиваются из JSON перед upsert', () async {
      final (storage, fake) = await _authedStorage();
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

      final written =
          fake.rest['models']!.single['data'] as Map<String, dynamic>;
      expect((written['children'] as Map).keys, ['liveId']);
      // Сама модель транспорт не трогает (toJson отдал живой map - вычеркивание
      // шло по копии).
      expect(user.children.keys.toSet(), {'staleId', 'liveId'});
    });

    test('маркер-форма RTDB ({id: \'\'}) в JSON не пишется', () async {
      final (storage, fake) = await _authedStorage();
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

      final written =
          fake.rest['models']!.single['data'] as Map<String, dynamic>;
      expect((written['children'] as Map), isEmpty);
    });
  });

  group('SupabaseStorage: isReady/connection', () {
    test('после клиента без auth: isReady false, connection первый emit false',
        () async {
      final storage = SupabaseStorage();
      storage.debugClient = _client(_FakeSupabaseHttp());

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
      final fake = _FakeSupabaseHttp();
      final storage = SupabaseStorage();
      storage.debugClient = _client(fake);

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
      final storage = SupabaseStorage();
      storage.debugClient = _client(_FakeSupabaseHttp());
      expect(await storage.createUserAndAuth('user2', 'secret'), isTrue);
      expect(storage.isReady, isTrue);
      expect(storage.authLogin, 'user2');
    });

    test('неверные креды - InvalidCredentialException, личность не ставится',
        () async {
      final fake = _FakeSupabaseHttp();
      final storage = SupabaseStorage();
      storage.debugClient = _client(fake);
      fake.invalidCredentials = true;

      await expectLater(
        storage.auth('user1', 'wrong'),
        throwsA(isA<InvalidCredentialException>()),
      );
      expect(storage.isReady, isFalse);
    });

    test('signOut снимает личность и connection false; сессия удаляется',
        () async {
      final (storage, fake) = await _authedStorage();
      final events = <bool>[];
      final sub = storage.connection.listen(events.add);
      await Future<void>.delayed(Duration.zero);

      await storage.signOut();
      await Future<void>.delayed(Duration.zero);
      await sub.cancel();

      expect(storage.isAuthenticated, isFalse);
      expect(storage.authLogin, isNull);
      expect(storage.isReady, isFalse);
      expect(fake.logoutCalls, 1);
      expect(events, [true, false]);
    });

    test('auth при недоступном сервере - AuthNetworkException', () async {
      final fake = _FakeSupabaseHttp();
      final storage = SupabaseStorage();
      storage.debugClient = _client(fake);
      fake.nextError = (status: 500, body: '{"code":"500","message":"boom"}');
      await expectLater(
        storage.auth('user1', 'secret'),
        throwsA(isA<AuthNetworkException>()),
      );
      expect(storage.isReady, isFalse);
    });
  });

  group('SupabaseStorage: watchRegistries', () {
    test('не инициализированное хранилище - закрытый поток', () async {
      final fresh = SupabaseStorage();
      final events = <RegistryChangeEvent>[];
      final done = Completer<void>();
      fresh.watchRegistries(['reg1']).listen(
        events.add,
        onDone: done.complete,
      );
      await done.future;
      expect(events, isEmpty);
    });

    test('onCancel снимает каналы подписки', () async {
      final (storage, _) = await _authedStorage();
      final sub = storage.watchRegistries(['reg1']).listen((_) {});
      await Future<void>.delayed(Duration.zero);
      await sub.cancel();
      // Канал снят - в клиенте не осталось активных каналов.
      expect(storage.client.getChannels(), isEmpty);
    });
  });

  group('SupabaseStorage: goOnline', () {
    test('goOnline кикает realtime и делает проба-чтение', () async {
      final (storage, fake) = await _authedStorage();
      final before =
          fake.sent.where((s) => s.path.contains('/rest/v1/models')).length;
      storage.goOnline();
      // Кик и проба асинхронные (unawaited): даем им дойти.
      for (var i = 0; i < 20; i++) {
        await Future<void>.delayed(const Duration(milliseconds: 5));
        if (fake.sent.where((s) => s.path.contains('/rest/v1/models')).length >
            before) {
          break;
        }
      }
      expect(
        fake.sent.where((s) => s.path.contains('/rest/v1/models')).length,
        greaterThan(before),
      );
    });

    test('goOnline без init - тихий no-op', () async {
      final fresh = SupabaseStorage();
      expect(() => fresh.goOnline(), returnsNormally);
    });
  });

  group('SupabaseStorage: raw storage', () {
    test('saveRaw без личности - false, транспорта нет', () async {
      final fake = _FakeSupabaseHttp();
      final storage = SupabaseStorage();
      storage.debugClient = _client(fake);

      expect(await storage.saveRaw('invitations/x', {'a': 1}), isFalse);
      expect(fake.rest['raw_storage'], isNull);
    });

    test('saveRaw merge: соседние ключи выживают', () async {
      final (storage, fake) = await _authedStorage();
      fake.rest['raw_storage'] = [
        {
          'path': 'invitations/inv1',
          'data': {'payload': 'p', 'status': 'pending'},
        },
      ];

      final saved = await storage.saveRaw(
        'invitations/inv1',
        {'status': 'accepted'},
        merge: true,
      );

      expect(saved, isTrue);
      final written =
          fake.rest['raw_storage']!.single['data'] as Map<String, dynamic>;
      expect(written['payload'], 'p');
      expect(written['status'], 'accepted');
    });

    test('saveRaw merge: отказ чтения отменяет запись (без стирания)',
        () async {
      final (storage, fake) = await _authedStorage();
      fake.rest['raw_storage'] = [
        {
          'path': 'invitations/inv1',
          'data': {'payload': 'p', 'status': 'pending'},
        },
      ];
      fake.nextError = (status: 500, body: '{"code":"500","message":"boom"}');

      final saved = await storage.saveRaw(
        'invitations/inv1',
        {'status': 'accepted'},
        merge: true,
      );

      expect(saved, isFalse);
      expect(
        (fake.rest['raw_storage']!.single['data'] as Map)['status'],
        'pending',
      );
    });

    test('saveRawChild дописывает лист в JSON записи-предка (как в RTDB)',
        () async {
      final (storage, fake) = await _authedStorage();
      fake.rest['raw_storage'] = [
        {
          'path': 'invitations/inv1',
          'data': {'id': 'inv1', 'status': 'pending'},
        },
      ];

      // Голос едет по дочернему пути приглашения: в JSON записи inv1
      // появляется вложенный approvals, а не отдельная строка.
      final saved =
          await storage.saveRawChild('invitations/inv1/approvals/user1', true);

      expect(saved, isTrue);
      final rows = fake.rest['raw_storage']!;
      expect(rows, hasLength(1));
      final written = rows.single['data'] as Map<String, dynamic>;
      expect(written['id'], 'inv1');
      expect(written['status'], 'pending');
      expect(written['approvals']['user1'], isTrue);
    });

    test('saveRawChild без записи-предка создает родительскую запись',
        () async {
      final (storage, fake) = await _authedStorage();

      final saved = await storage.saveRawChild('fresh/leaf', 42);

      expect(saved, isTrue);
      final row = fake.rest['raw_storage']!.single;
      expect(row['path'], 'fresh');
      expect(row['data'], {'leaf': 42});
    });

    test('readRaw и readRawPrefix читают jsonb-строки', () async {
      final (storage, fake) = await _authedStorage();
      fake.rest['raw_storage'] = [
        {
          'path': 'invitations/a1',
          'data': {'id': 'a1'},
        },
        {
          'path': 'invitations/a2',
          'data': {'id': 'a2'},
        },
        {
          'path': 'push/x',
          'data': {'token': 't'},
        },
      ];

      expect((await storage.readRaw('invitations/a1'))?['id'], 'a1');
      expect(await storage.readRaw('absent'), isNull);
      final prefix = await storage.readRawPrefix('invitations/');
      expect(prefix, hasLength(2));
    });
  });
}
