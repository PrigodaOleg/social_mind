import 'dart:convert';
import 'dart:io';

import 'package:archive/archive.dart';
import 'package:path_provider/path_provider.dart';

import 'package:kinnee/local_storage/migrations.dart';

import 'package:kinnee/repository/repository/storage_schema.dart';

import 'repository.dart';

/// PR-C «Выгрузить диагностику» (RFC #009/010, Документ 4).
///
/// ZIP **без личных данных**: только версии схем, журнал применённых
/// миграций, статусы транспортов (готовность/соединение — БЕЗ секретов,
/// адресов и ключей) и коды синк-состояния. Никакого содержания моделей:
/// ни текстов мыслей, ни названий задач, ни имён пользователей.
///
/// Все значения — скаляры и коды; файл пишется в Application Support,
/// отправка — share-шторкой (UI: settings_page.dart).

/// Снимок диагностики — чистая функция от состояния репозитория
/// (тестируется без файловой системы, test/alpha_diagnostics_test.dart).
Map<String, Object?> collectDiagnostics(Repository repo) {
  return <String, Object?>{
    'app': <String, Object?>{
      'version': kAppVersion,
    },
    'schema': <String, Object?>{
      // Версия контракта хранилища (замок схемы) и формы данных.
      'storageProtocolVersion': kStorageProtocolVersion,
      'currentDataVersion': kCurrentDataVersion,
      // Журнал применённых миграций: версии, не данные.
      'dataMigrationsJournal':
          repo.localStorage.getOperational(kDataMigrationsJournalKey),
    },
    'transports': <Map<String, Object?>>[
      for (final t in repo.transportDiagnostics)
        <String, Object?>{
          // Ключ подключения (тип хранилища из настроек), не инстанс и не URL.
          'type': t.type,
          'ready': t.ready,
          'connected': t.connected,
        },
    ],
    'sync': <String, Object?>{
      // Код блокировки синка (offline/home-unavailable/schema-too-new/...),
      // не текст и не содержание.
      'blockedCode': repo.syncBlockedCode,
      'pendingChanges': repo.pendingChangesCount,
    },
  };
}

/// Собирает ZIP диагностики и пишет его в Application Support
/// (или в [to] — для тестов). Возвращает путь к файлу.
Future<File> writeDiagnosticsZip(Repository repo, {Directory? to}) async {
  final dir = to ?? await getApplicationSupportDirectory();
  final snapshot = collectDiagnostics(repo);
  final jsonBytes = utf8.encode(const JsonEncoder.withIndent('  ').convert(snapshot));

  // Штамп вручную (без intl: DateFormat вне таймлайна требует
  // initializeDateFormatting — грабли AGENTS).
  final now = DateTime.now();
  String two(int v) => v.toString().padLeft(2, '0');
  final stamp =
      '${now.year}${two(now.month)}${two(now.day)}-${two(now.hour)}${two(now.minute)}${two(now.second)}';
  final file = File('${dir.path}/kinnee-diagnostics-$stamp.zip');
  final archive = Archive()
    ..addFile(ArchiveFile('diagnostics.json', jsonBytes.length, jsonBytes));
  await file.writeAsBytes(ZipEncoder().encode(archive) ?? <int>[]);
  return file;
}
