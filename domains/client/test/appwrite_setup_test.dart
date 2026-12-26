// Создает структуру TablesDB для AppwriteStorage на реальном инстансе
// (docs/ai/13-appwrite-setup.md, раздел «Таблицы»).
//
// Управляющие REST-методы (создание баз/таблиц/колонок/индексов) в dart SDK 29
// сервисами не экспонированы - вызываются через общий Client.call того же
// пакета appwrite. Сам скрипт оформлен flutter-тестом: пакет appwrite зависит
// от Flutter SDK, чистым `dart run` его не собрать (flutter-фреймворк не
// компилируется вне flutter-тулчейна), а `flutter test` принимает креды
// через --dart-define. Скрипт идемпотентный: существующее не пересоздается,
// недостающее дописывается, асинхронные колонки/индексы дожидаются статуса
// available.
//
// Запуск (значения - из окружения сеанса, не из репозитория):
//   flutter test test/appwrite_setup_test.dart \
//     --dart-define=APPWRITE_ENDPOINT=https://fra.cloud.appwrite.io/v1 \
//     --dart-define=APPWRITE_PROJECT_ID=<project id> \
//     --dart-define=APPWRITE_API_KEY=<api key>
//
// API key обязан иметь скоупы databases.* (чтение и запись баз, таблиц,
// колонок, индексов); о нехватке скоупа сообщает сам Appwrite в message
// ошибки - тест падает со списком всех таких отказов.
// ignore_for_file: avoid_print
import 'dart:io';

import 'package:appwrite/appwrite.dart';
// SDK не экспортирует ни HttpMethod (src/enums.dart), ни setKey в 29:
// ключ API ставится общим addHeader('x-appwrite-key', ...).
import 'package:appwrite/src/enums.dart' show HttpMethod;
import 'package:flutter_test/flutter_test.dart';
import 'package:path_provider_platform_interface/path_provider_platform_interface.dart';

const endpoint = String.fromEnvironment(
    'APPWRITE_ENDPOINT',
    defaultValue: 'https://fra.cloud.appwrite.io/v1');
const projectId = String.fromEnvironment('APPWRITE_PROJECT_ID', defaultValue: '');
const apiKey = String.fromEnvironment('APPWRITE_API_KEY', defaultValue: '');

const databaseId = 'kinnee';

class _Spec {
  final String tableId;
  final String name;
  final List<Map<String, dynamic>> columns;
  final List<Map<String, dynamic>> indexes;
  const _Spec(this.tableId, this.name, this.columns, this.indexes);
}

// Колонки/индексы - по таблице из docs/ai/13-appwrite-setup.md: JSON хранится
// строками (string 65536), составные rowId - md5 (ограничение rowId 36
// символов), индексы - под запросы транспорта (equal+gte+orderAsc по
// (registry_id, idx), startsWith по path). JSON-колонка называется `json`:
// ответы строк 2.8 плоские, и имя `data` на верхнем уровне занято оберткой
// атрибутов строки SDK (Row.fromMap) - колонка `data` роняет разбор ответа.
const specs = <_Spec>[
  _Spec('models', 'Models', [
    {'key': 'json', 'type': 'string', 'size': 65536, 'required': true},
  ], []),
  _Spec('registries', 'Registries', [
    {'key': 'parent_id', 'type': 'string', 'size': 256, 'required': true},
    {
      'key': 'last_idx',
      'type': 'integer',
      'required': true,
      'min': -2147483648,
      'max': 2147483647,
    },
  ], []),
  _Spec('registry_transactions', 'Registry transactions', [
    {'key': 'registry_id', 'type': 'string', 'size': 128, 'required': true},
    {
      'key': 'idx',
      'type': 'integer',
      'required': true,
      'min': -2147483648,
      'max': 2147483647,
    },
    {'key': 'json', 'type': 'string', 'size': 65536, 'required': true},
  ], [
    {
      'key': 'registry_idx',
      'type': 'key',
      'attributes': ['registry_id', 'idx'],
      'orders': ['ASC', 'ASC'],
    },
  ]),
  _Spec('raw_storage', 'Raw storage', [
    {'key': 'path', 'type': 'string', 'size': 512, 'required': true},
    {'key': 'json', 'type': 'string', 'size': 65536, 'required': true},
  ], [
    {
      'key': 'path_unique',
      'type': 'unique',
      'attributes': ['path'],
    },
  ]),
];

/// ClientIO при первом вызове кладет cookie jar в documents dir
/// (path_provider): подставляем временный каталог ДО всякого клиента.
/// Биндинг НЕ инициализируем: TestWidgetsFlutterBinding перехватывает весь
/// HTTP (все ответы 400 без сети), а настоящий инстанс здесь - вся суть.
/// Переопределение PathProviderPlatform.instance канала не требует, поэтому
/// ServicesBinding не нужен; device-info в SDK init обернут try/catch.
class _TempPathProvider extends PathProviderPlatform {
  @override
  Future<String?> getApplicationDocumentsPath() async =>
      (await Directory.systemTemp.createTemp('appwrite_setup')).path;
}

void main() {
  // ClientIO при первом вызове кладет cookie jar в documents dir
  // (path_provider): подставляем временный каталог ДО всякого клиента.
  // Биндинг НЕ инициализируем: TestWidgetsFlutterBinding перехватывает весь
  // HTTP (все ответы 400 без сети), а настоящий инстанс здесь - вся суть.
  // Переопределение PathProviderPlatform.instance канала не требует, поэтому
  // ServicesBinding не нужен; device-info в SDK init обернут try/catch.
  PathProviderPlatform.instance = _TempPathProvider();

  final configured = projectId.isNotEmpty && apiKey.isNotEmpty;
  const skipReason = 'Requires real Appwrite instance: '
      'flutter test --dart-define=APPWRITE_PROJECT_ID=... '
      '--dart-define=APPWRITE_API_KEY=... '
      '[--dart-define=APPWRITE_ENDPOINT=...]';

  test('appwrite tablesdb structure is ready',
      timeout: const Timeout(Duration(minutes: 5)),
      skip: configured ? false : skipReason, () async {
    final client = Client(endPoint: endpoint)
        .setProject(projectId)
      ..addHeader('x-appwrite-key', apiKey);
    final failures = <String>[];

    Future<Map<String, dynamic>?> call(String method, String path,
        {Map<String, dynamic> params = const {}, bool optional = false}) async {
      final httpMethod = switch (method) {
        'GET' => HttpMethod.get,
        'POST' => HttpMethod.post,
        'PUT' => HttpMethod.put,
        'DELETE' => HttpMethod.delete,
        _ => HttpMethod.patch,
      };
      try {
        // SDK 29: X-Appwrite-Project в Client.call не подставляется (его
        // добавляет каждый сервис-метод своим apiHeaders) - голый call без
        // заголовков уходит анонимным. Ключ тоже передаем явно (setKey в 29
        // нет).
        final response = await client.call(httpMethod, path: path, params: params,
            headers: {
              'X-Appwrite-Project': projectId,
              'x-appwrite-key': apiKey,
            });
        final data = response.data;
        return data is Map
            ? Map<String, dynamic>.from(data)
            : const <String, dynamic>{};
      } on AppwriteException catch (e) {
        final notFound = e.code == 404 || e.type == 'row_not_found';
        if (optional && notFound) return null;
        // В message Appwrite называет недостающий скоуп; ключ и project id
        // не печатаются.
        failures
            .add('$method $path -> ${e.code ?? 0} ${e.type ?? ''}: ${e.message ?? ''}');
        return null;
      }
    }

    Future<Map<String, dynamic>?> get(String path) =>
        call('GET', path, optional: true);

    Future<void> waitFor(
      Future<Map<String, dynamic>?> Function() fetch,
      bool Function(Map) done,
      String what,
    ) async {
      final deadline = DateTime.now().add(const Duration(seconds: 120));
      while (DateTime.now().isBefore(deadline)) {
        final result = await fetch();
        if (result != null && done(result)) return;
        await Future<void>.delayed(const Duration(seconds: 2));
      }
      failures.add('timeout waiting for $what');
    }

    List<Map<String, dynamic>> listOf(dynamic raw) => (raw as List? ?? [])
        .whereType<Map>()
        .map(Map<String, dynamic>.from)
        .toList();

    // Готовность ресурса: у 2.x поля status может не быть; у базы -
    // 'ready' (не 'available'), у колонок/индексов - 'available'.
    bool ready(Map resource) {
      final status = resource['status'];
      return status == null || status == 'available' || status == 'ready';
    }

    String tablePath(String tableId) => '/tablesdb/$databaseId/tables/$tableId';

    Future<void> ensureTable(_Spec spec) async {
      // 1. Таблица: создать, если нет; permissions - любой authenticated
      // пользователь на все действия (персональные политики - последующая
      // задача, docs/ai/13-appwrite-setup.md).
      var table = await get(tablePath(spec.tableId));
      if (table == null) {
        final permissions = [
          Permission.read(Role.users()),
          Permission.create(Role.users()),
          Permission.update(Role.users()),
          Permission.delete(Role.users()),
        ];
        table = await call('POST', '/tablesdb/$databaseId/tables', params: {
          'tableId': spec.tableId,
          'name': spec.name,
          'permissions': permissions,
          'rowSecurity': false,
        });
        if (table == null) return;
        print('table ${spec.tableId}: created');
      } else {
        print('table ${spec.tableId}: exists');
      }

      // 2. Колонки: дописать недостающие (создание асинхронное).
      final columns = listOf(table['columns'] ?? table['attributes']);
      var createdAny = false;
      for (final column in spec.columns) {
        final key = column['key'] as String;
        if (columns.any((c) => c['key'] == key)) {
          print('  column $key: exists');
          continue;
        }
        final params = Map<String, dynamic>.from(column)..remove('type');
        final created = await call(
          'POST',
          '${tablePath(spec.tableId)}/columns/${column['type']}',
          params: params,
        );
        if (created == null) continue;
        createdAny = true;
        print('  column $key: created (${column['type']})');
      }
      if (createdAny) {
        // Дождаться готовности у всех целевых колонок, прежде чем строить
        // индексы: индекс по processing-колонке отклоняется.
        await waitFor(
          () => get(tablePath(spec.tableId)),
          (t) => spec.columns.every((c) => listOf(t['columns'] ?? t['attributes'])
              .any((col) => col['key'] == c['key'] && ready(col))),
          'columns available in ${spec.tableId}',
        );
      }

      // 3. Индексы: создать недостающие и дождаться available.
      final fresh = await get(tablePath(spec.tableId));
      final indexes = listOf(fresh?['indexes']);
      var indexCreated = false;
      for (final index in spec.indexes) {
        final key = index['key'] as String;
        if (indexes.any((i) => i['key'] == key)) {
          print('  index $key: exists');
          continue;
        }
        // 2.x переименовал attributes -> columns и в индексах.
      final Map<String, dynamic> indexParams = {
        ...index,
        'columns': index['attributes'],
      }..remove('attributes');
      final created = await call('POST', '${tablePath(spec.tableId)}/indexes',
          params: indexParams);
        if (created == null) continue;
        indexCreated = true;
        print('  index $key: created (${index['type']})');
      }
      if (indexCreated) {
        await waitFor(
          () => get(tablePath(spec.tableId)),
          (t) => spec.indexes.every((i) =>
              listOf(t['indexes']).any((idx) => idx['key'] == i['key'] && ready(idx))),
          'indexes available in ${spec.tableId}',
        );
      }
    }

    // База: создать, если нет, дождаться готовности (у 2.x у базы поля status
    // может не быть - готовность = отсутствие поля или available).
    var database = await get('/tablesdb/$databaseId');
    if (database == null) {
      database = await call('POST', '/tablesdb', params: {
        'databaseId': databaseId,
        'name': 'Kinnee',
      });
      if (database == null) {
        throw StateError('Failed to create database (see failures below).\n'
            '${failures.join('\n')}');
      }
      print('database $databaseId: created');
    } else {
      print('database $databaseId: exists');
    }
    await waitFor(
      () => get('/tablesdb/$databaseId'),
      ready,
      'database $databaseId available',
    );

    // Таблицы: колонки создаются последовательно (каждая - асинхронная
    // операция сервера), поэтому спеки обрабатываются по одной.
    for (final spec in specs) {
      await ensureTable(spec);
    }

    expect(failures, isEmpty, reason: 'Appwrite rejected some operations; '
        '"missing scope (...)" in the reason names the exact API-key scopes '
        'to add (databases.*/tables.*/columns.*/indexes.*).\n'
        '${failures.join('\n')}');
  });
}
