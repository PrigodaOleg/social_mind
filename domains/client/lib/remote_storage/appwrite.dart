import 'dart:async';
import 'dart:convert';

import 'package:appwrite/appwrite.dart';
import 'package:hashlib/hashlib.dart';

import 'package:kinnee/repository/repository.dart';
import 'package:kinnee/remote_storage/remote_storage.dart';

/// Реализация RemoteStorage на Appwrite (TablesDB).
/// Структура таблиц (создается настройкой проекта, см. docs/ai/11-appwrite-setup.md):
///   kinnee.models                   (rowId = model.id, data: string - JSON)
///   kinnee.registries               (rowId = registry.id, parent_id, last_idx)
///   kinnee.registry_transactions    (rowId = md5("$registryId:$idx"), registry_id, idx, data: string - JSON)
///   kinnee.raw_storage              (rowId = md5(path), path, data: string - JSON)
///
/// Отличия от SupabaseStorage:
/// - TablesDB не умеет условный UPDATE по фильтру, поэтому коллизия головы
///   реестра детектируется чтением last_idx ДО записи (optimistic). Окно гонки
///   между чтением и записью закрывается серверной Appwrite Function - см.
///   docs/ai/11-appwrite-setup.md, раздел «Коллизии».
/// - JSON-поля хранятся как строки (jsonEncode/jsonDecode): string-атрибуты
///   есть во всех версиях Appwrite, json-атрибуты - только в свежих.
class AppwriteStorage extends RemoteStorage {
  AppwriteStorage();

  static const databaseId = 'kinnee';
  static const _emailSuffix = '@a.aa';

  Client? _client;
  TablesDB? _tables;
  Account? _account;
  Realtime? _realtime;
  bool _ready = false;

  Client get client {
    if (_client == null) {
      throw StateError('AppwriteStorage is not initialized');
    }
    return _client!;
  }

  TablesDB get tables {
    if (_tables == null) {
      throw StateError('AppwriteStorage is not initialized');
    }
    return _tables!;
  }

  Account get account {
    if (_account == null) {
      throw StateError('AppwriteStorage is not initialized');
    }
    return _account!;
  }

  @override
  Future<bool> init(String instance, {String? anonKey}) async {
    // instance - endpoint проекта Appwrite, например https://cloud.appwrite.io/v1
    // anonKey - ID проекта Appwrite (setProject).
    // Валидация instance: только https, без credentials в URL, host не пуст.
    // Защита от подключения к враждебному серверу по данным из QR.
    if (instance.isEmpty || instance.length > 256) {
      print('AppwriteStorage: invalid instance: $instance');
      return false;
    }
    final uri = Uri.tryParse(instance);
    if (uri == null ||
        !uri.hasScheme ||
        uri.scheme != 'https' ||
        uri.userInfo.isNotEmpty ||
        uri.host.isEmpty) {
      print('AppwriteStorage: instance must be a valid https URL: $instance');
      return false;
    }
    // ID проекта берется из явного аргумента или из окружения (--dart-define).
    final projectId = (anonKey != null && anonKey.isNotEmpty)
        ? anonKey
        : const String.fromEnvironment('APPWRITE_PROJECT_ID', defaultValue: '');
    if (projectId.isEmpty) {
      print(
        'AppwriteStorage: project id is not configured (APPWRITE_PROJECT_ID or remote_storages.Appwrite.anon_key)',
      );
      return false;
    }
    _client = Client(endPoint: instance).setProject(projectId);
    _tables = TablesDB(_client!);
    _account = Account(_client!);
    _realtime = Realtime(_client!);
    _ready = true;
    return true;
  }

  /// last_idx из Appwrite может прийти как int или как строка (сериализация).
  int? _toInt(dynamic value) {
    if (value is int) return value;
    if (value is num) return value.toInt();
    if (value is String) return int.tryParse(value);
    return null;
  }

  /// Декодирование JSON-поля (хранится строкой; терпимо и к готовой Map -
  /// если атрибут таблицы создан как json-тип, Appwrite вернет Map).
  Map<String, dynamic>? _decodeJsonField(dynamic value) {
    if (value is Map) return Map<String, dynamic>.from(value);
    if (value is String && value.isNotEmpty) {
      try {
        final decoded = jsonDecode(value);
        if (decoded is Map) return Map<String, dynamic>.from(decoded);
      } catch (e) {
        print('AppwriteStorage: failed to decode json field: $e');
      }
    }
    return null;
  }

  /// rowId для raw_storage/registry_transactions: пути и составные ключи
  /// не влезают в ограничения rowId Appwrite (36 символов, [a-zA-Z0-9-_]),
  /// поэтому rowId - md5-хеш от них (детерминированный => идемпотентный upsert).
  String _rowIdForKey(String key) => md5sum(key);

  /// Сопоставление ошибок Appwrite на коллизию записи (аналог RLS-отказа
  /// в SupabaseStorage и permission-denied в FirebaseStorage).
  bool _isAccessDenied(AppwriteException e) {
    if (e.code == 401 || e.code == 403) return true;
    final type = e.type ?? '';
    return type == 'general_access_forbidden' ||
        type == 'user_unauthorized' ||
        type == 'collection_forbidden' ||
        type == 'database_forbidden';
  }

  @override
  Future<bool> createUserAndAuth(String login, String password) async {
    if (!_ready) {
      print('AppwriteStorage: not initialized, createUserAndAuth skipped');
      return false;
    }
    final email = '$login$_emailSuffix';
    try {
      await account.create(userId: login, email: email, password: password);
    } on AppwriteException catch (e) {
      if (e.type == 'user_already_exists') {
        throw UserAlreadyExistException();
      }
      throw AuthNetworkException(e.message ?? e.type ?? e.toString());
    } catch (e) {
      throw AuthNetworkException(e.toString());
    }
    try {
      await account.createEmailPasswordSession(email: email, password: password);
      return true;
    } on AppwriteException catch (e) {
      throw AuthNetworkException(e.message ?? e.type ?? e.toString());
    } catch (e) {
      throw AuthNetworkException(e.toString());
    }
  }

  @override
  Future<bool> auth(String login, String password) async {
    if (!_ready) {
      print('AppwriteStorage: not initialized, auth skipped');
      return false;
    }
    try {
      final session = await account.createEmailPasswordSession(
        email: '$login$_emailSuffix',
        password: password,
      );
      return session.current;
    } on AppwriteException catch (e) {
      if (e.type == 'user_invalid_credentials' ||
          e.type == 'invalid_credentials' ||
          e.type == 'user_not_found') {
        throw InvalidCredentialException();
      }
      throw AuthNetworkException(e.message ?? e.type ?? e.toString());
    } catch (e) {
      throw AuthNetworkException(e.toString());
    }
  }

  @override
  Future<bool> updateUserPassword(
    String login,
    String oldPassword,
    String newPassword,
  ) async {
    if (!_ready) {
      print('AppwriteStorage: not initialized, updateUserPassword skipped');
      return false;
    }
    // Переавторизуемся со старым паролем и меняем его на новый.
    await account.createEmailPasswordSession(
      email: '$login$_emailSuffix',
      password: oldPassword,
    );
    await account.updatePassword(
      password: newPassword,
      oldPassword: oldPassword,
    );
    return true;
  }

  @override
  Future<dynamic> getItem({required String id}) async {
    if (!_ready) {
      print('AppwriteStorage: not initialized, getItem($id) skipped');
      return null;
    }
    try {
      final row = await tables.getRow(
        databaseId: databaseId,
        tableId: 'models',
        rowId: id,
      );
      final json = _decodeJsonField(row.data['data']);
      if (json == null || !json.containsKey('type')) return null;
      return models[json['type']]?.call(json);
    } on AppwriteException catch (e) {
      if (e.code != 404) print('AppwriteStorage getItem($id) error: $e');
    } catch (error) {
      print(error);
    }
    return null;
  }

  @override
  Future<Map<String, Model>> getItems(List ids) async {
    Map<String, Model> items = {};
    if (!_ready) {
      print('AppwriteStorage: not initialized, getItems(${ids.length}) skipped');
      return items;
    }
    for (final id in ids) {
      final item = await getItem(id: id);
      if (item != null) items[id.toString()] = item;
    }
    return items;
  }

  @override
  Future<int> saveItems(
    Map<String, dynamic> items, {
    Map<String, Map<String, Set<String>>> deletions = const {},
  }) async {
    if (!_ready) {
      print('AppwriteStorage: not initialized, saveItems skipped');
      return 0;
    }
    try {
      for (var entry in items.entries) {
        if (entry.value is Model) {
          final model = entry.value as Model;
          await tables.upsertRow(
            databaseId: databaseId,
            tableId: 'models',
            rowId: model.id,
            data: {'data': jsonEncode(model.toJson())},
          );
        }
        if (entry.value is Registry) {
          final registry = entry.value as Registry;
          await _saveRegistryTransactionally(registry);
        }
      }
    } on AppwriteException catch (e) {
      if (_isAccessDenied(e)) {
        throw RemoteStorageWriteCollision(e.message ?? e.type ?? '', 0);
      }
      print('Appwrite Error: ${e.type} (${e.code}) — ${e.message}');
    } catch (e) {
      final s = e.toString();
      if (s.contains('forbidden') ||
          s.contains('unauthorized') ||
          s.contains('permission')) {
        throw RemoteStorageWriteCollision(s, 0);
      }
      print('Unknown Appwrite Error: $e');
    }
    return items.length;
  }

  /// Запись транзакции реестра. Порядок:
  /// 0) чтение удаленной головы: если last_idx >= нашему - коллизия
  ///    (клиент сделает rebase);
  /// 1) идемпотентный upsert строки головы (last_idx);
  /// 2) идемпотентный upsert строки транзакции.
  /// Если процесс упадет между шагами - повторная попытка перезапишет те же
  /// строки (rowId детерминированные).
  ///
  /// ВАЖНО: TablesDB не поддерживает условный UPDATE, поэтому шаг 0 -
  /// optimistic-проверка. Параллельные писцы могут оба пройти проверку;
  /// строгая семантика требует серверной Function - см.
  /// docs/ai/11-appwrite-setup.md, раздел «Коллизии».
  Future<void> _saveRegistryTransactionally(Registry registry) async {
    final lastTransactionIndex = registry.transactions.keys.last;
    // 0. Читаем удаленную голову. Отсутствие строки - норма (реестра еще нет).
    int remoteIdx = -1;
    try {
      final head = await tables.getRow(
        databaseId: databaseId,
        tableId: 'registries',
        rowId: registry.id!,
      );
      remoteIdx = _toInt(head.data['last_idx']) ?? -1;
    } on AppwriteException catch (e) {
      if (e.code != 404) rethrow;
    }
    if (remoteIdx >= lastTransactionIndex) {
      // Удаленная голова ушла вперед - коллизия.
      throw RemoteStorageWriteCollision('registry head moved forward', 0);
    }
    // 1. Upsert головы.
    await tables.upsertRow(
      databaseId: databaseId,
      tableId: 'registries',
      rowId: registry.id!,
      data: {
        'parent_id': registry.parentId,
        'last_idx': lastTransactionIndex,
      },
    );
    // 2. Идемпотентный upsert транзакции (rowId = md5("$id:$idx")).
    await tables.upsertRow(
      databaseId: databaseId,
      tableId: 'registry_transactions',
      rowId: _rowIdForKey('${registry.id}:$lastTransactionIndex'),
      data: {
        'registry_id': registry.id,
        'idx': lastTransactionIndex,
        'data': jsonEncode(registry.transactions[lastTransactionIndex]!.toJson()),
      },
    );
  }

  @override
  Future<int> deleteItems(Map<String, dynamic> items) async {
    if (!_ready) {
      print('AppwriteStorage: not initialized, deleteItems skipped');
      return 0;
    }
    try {
      for (final id in items.keys) {
        await tables.deleteRow(
          databaseId: databaseId,
          tableId: 'models',
          rowId: id,
        );
      }
    } on AppwriteException catch (e) {
      if (_isAccessDenied(e)) {
        throw RemoteStorageWriteCollision(e.message ?? e.type ?? '', 0);
      }
      print('Appwrite Error: ${e.type} (${e.code}) — ${e.message}');
    }
    return items.length;
  }

  @override
  Future<Registry?> readRegistry(String id, {int count = 1}) async {
    if (!_ready) {
      print('AppwriteStorage: not initialized, readRegistry($id) skipped');
      return null;
    }
    try {
      final head = await tables.getRow(
        databaseId: databaseId,
        tableId: 'registries',
        rowId: id,
      );
      final lastIdx = _toInt(head.data['last_idx']) ?? -1;
      final rows = await tables.listRows(
        databaseId: databaseId,
        tableId: 'registry_transactions',
        queries: [
          Query.equal('registry_id', id),
          Query.greaterThanEqual('idx', lastIdx - count + 1),
          Query.orderAsc('idx'),
          Query.limit(count),
        ],
      );
      final transactions = <String, dynamic>{};
      for (final row in rows.rows) {
        final data = _decodeJsonField(row.data['data']);
        if (data == null) continue;
        final idx = _toInt(row.data['idx']);
        if (idx == null) continue;
        transactions[idx.toString()] = data;
      }
      return Registry.fromJson({
        'metadata': {'id': id, 'parentId': head.data['parent_id'] ?? ''},
        'transactions': transactions,
      });
    } on AppwriteException catch (e) {
      if (e.code != 404) print('AppwriteStorage readRegistry($id) error: $e');
    } catch (error) {
      print(error);
    }
    return null;
  }

  @override
  Future<Map<String, Registry>> readRegistries({
    List<String>? ids,
    List<(String id, int? count)>? idsCounts,
    int count = 1,
  }) async {
    final registries = <String, Registry>{};
    final requests = idsCounts ?? [for (final id in (ids ?? [])) (id, count)];
    for (final (id, c) in requests) {
      final registry = await readRegistry(id, count: c ?? count);
      if (registry != null) registries[id] = registry;
    }
    return registries;
  }

  @override
  Stream<RegistryChangeEvent> watchRegistries(List<String> ids) {
    final controller = StreamController<RegistryChangeEvent>();
    if (!_ready) {
      print('AppwriteStorage: not initialized, watchRegistries skipped');
      // Закрытый stream: подписчики не повиснут в ожидании событий.
      controller.close();
      return controller.stream;
    }
    final subscriptions = <RealtimeSubscription>[];
    for (final id in ids) {
      final table = Channel.tablesdb(databaseId).table('registries');
      final subscription = _realtime!.subscribe([
        table.row(id).create(),
        table.row(id).update(),
      ]);
      subscription.stream.listen((event) {
        final payload = event.payload;
        controller.add(RegistryChangeEvent(id, _toInt(payload['last_idx'])));
      });
      subscriptions.add(subscription);
    }
    controller.onCancel = () {
      for (final sub in subscriptions) {
        // unsubscribe снимает только подписку; сокет закрываем явно.
        sub.unsubscribe();
      }
      _realtime?.disconnect();
    };
    return controller.stream;
  }

  @override
  Future<bool> saveRaw(String path, Map<String, dynamic> json) async {
    if (!_ready) {
      print('AppwriteStorage: not initialized, saveRaw($path) skipped');
      return false;
    }
    try {
      await tables.upsertRow(
        databaseId: databaseId,
        tableId: 'raw_storage',
        rowId: _rowIdForKey(path),
        data: {'path': path, 'data': jsonEncode(json)},
      );
      return true;
    } catch (e) {
      print('saveRaw error: $e');
      return false;
    }
  }

  @override
  Future<bool> saveRawChild(String path, Object? value) async {
    if (!_ready) {
      print('AppwriteStorage: not initialized, saveRawChild($path) skipped');
      return false;
    }
    try {
      final segments = path.split('/');
      if (segments.isEmpty) return false;
      final key = segments.removeLast();
      final parentPath = segments.join('/');
      // Child-запись (голос/статус приглашения) мерджится в родительский
      // JSON: leaf-значений в TablesDB нет, путь хранится в атрибуте path.
      final parent = await readRaw(parentPath) ?? <String, dynamic>{};
      parent[key] = value;
      return await saveRaw(parentPath, parent);
    } catch (e) {
      print('saveRawChild error: $e');
      return false;
    }
  }

  @override
  Future<Map<String, dynamic>?> readRaw(String path) async {
    if (!_ready) {
      print('AppwriteStorage: not initialized, readRaw($path) skipped');
      return null;
    }
    try {
      final rows = await tables.listRows(
        databaseId: databaseId,
        tableId: 'raw_storage',
        queries: [Query.equal('path', path), Query.limit(1)],
      );
      if (rows.rows.isNotEmpty) {
        return _decodeJsonField(rows.rows.first.data['data']);
      }
    } catch (e) {
      print('readRaw error: $e');
    }
    return null;
  }

  @override
  Future<List<Map<String, dynamic>>> readRawPrefix(String pathPrefix) async {
    if (!_ready) {
      print('AppwriteStorage: not initialized, readRawPrefix($pathPrefix) skipped');
      return const [];
    }
    final result = <Map<String, dynamic>>[];
    try {
      final rows = await tables.listRows(
        databaseId: databaseId,
        tableId: 'raw_storage',
        queries: [Query.startsWith('path', pathPrefix), Query.limit(100)],
      );
      for (final row in rows.rows) {
        final json = _decodeJsonField(row.data['data']);
        if (json != null) result.add(json);
      }
    } catch (e) {
      print('readRawPrefix error: $e');
    }
    return result;
  }
}
