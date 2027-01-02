import 'dart:convert';
import 'dart:io';

import 'package:archive/archive.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:kinnee/repository/repository.dart';
import 'package:kinnee/repository/repository/diagnostics.dart';

import 'testing/memory_local_storage.dart';

/// PR-C «Выгрузить диагностику» (RFC #010): ZIP без личных данных.
void main() {
  group('collectDiagnostics', () {
    test('содержит версии схем, транспорты и коды синка; без личных данных',
        () async {
      final storage = MemoryLocalStorage();
      final repo = Repository(localStorage: storage);

      final snapshot = collectDiagnostics(repo);

      expect(snapshot['app'], containsPair('version', kAppVersion));
      final schema = snapshot['schema'] as Map<String, Object?>;
      expect(
        schema,
        containsPair('storageProtocolVersion', kStorageProtocolVersion),
      );
      expect(schema.keys, containsAll(['currentDataVersion', 'dataMigrationsJournal']));

      final transports = snapshot['transports'] as List;
      for (final t in transports.cast<Map<String, Object?>>()) {
        expect(t.keys.toSet(), {'type', 'ready', 'connected'});
        // Адресов и ключей подключения в снимке нет.
        expect(t.keys, isNot(contains('instance')));
        expect(t.keys, isNot(contains('password')));
      }

      final sync = snapshot['sync'] as Map<String, Object?>;
      expect(sync, containsPair('pendingChanges', 0));
      expect(sync.keys, contains('blockedCode'));
    });

    test('снимок не содержит секреты и содержание моделей (строковая проверка)',
        () async {
      final storage = MemoryLocalStorage();
      final user = User(id: 'u1', name: 'Секретное Имя');
      user.secrets = {
        'remote_storages': {
          'FirebaseRealtimeDatabase': {'hashed_password': 'supersecret'},
        },
      };
      await storage.storeItem(user);
      await storage.setUserId('u1');
      final repo = Repository(localStorage: storage);

      final json = jsonEncode(collectDiagnostics(repo));
      expect(json, isNot(contains('supersecret')));
      expect(json, isNot(contains('Секретное Имя')));
      expect(json, isNot(contains('u1')));
    });
  });

  group('writeDiagnosticsZip', () {
    test('пишет валидный ZIP с diagnostics.json в указанный каталог',
        () async {
      final dir =
          await Directory.systemTemp.createTemp('kinnee-diag-test-');
      addTearDown(() => dir.delete(recursive: true));
      final repo = Repository(localStorage: MemoryLocalStorage());

      final file = await writeDiagnosticsZip(repo, to: dir);
      expect(await file.exists(), isTrue);
      expect(file.path.endsWith('.zip'), isTrue);

      final archive =
          ZipDecoder().decodeBytes(await file.readAsBytes());
      final entry = archive.findFile('diagnostics.json');
      expect(entry, isNotNull);
      final decoded = jsonDecode(utf8.decode(entry!.content as List<int>));
      expect(decoded, isA<Map<String, dynamic>>());
      expect((decoded as Map<String, dynamic>).keys,
          containsAll(['app', 'schema', 'transports', 'sync']));
    });
  });
}
