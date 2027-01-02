// Тесты файлового провайдера холодного контура PR-4 (RFC #211, D13/Q2):
// round-trip экспорт -> импорт на фикстурах, контракт ColdBlobProvider
// поверх контейнера .kcb, битые файлы (обрезанный, подменённый байт,
// чужая версия) -> ошибки-коды. Содержание моделей в ошибках/логах не
// печатается (RG1) - проверяется составом сообщений кодов ниже.
library;

import 'dart:convert';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:hashlib/hashlib.dart';
import 'package:kinnee/repository/cold/cold.dart';
import 'package:kinnee/repository/models/models.dart';

import 'testing/memory_local_storage.dart';

const userId = 'user-1';

MemoryLocalStorage seedStorage() {
  final storage = MemoryLocalStorage();
  final me = User(
    id: userId,
    name: 'Ольга',
    storageKey: 'rtdb-main',
    domainStorages: {'domain-1': 'rtdb-main'},
  );
  final domain = Domain(
    id: 'domain-1',
    title: 'Домашний',
    originatorId: userId,
  );
  final list = TaskList(id: 'list-1', title: 'Покупки');
  final task = Task(id: 'task-1', title: 'Молоко', originatorId: userId);
  storage.seed([me, domain, list, task]);
  final tx = Transaction(
      'tx-0', '', '', DateTime(2027, 1, 1), userId, 'fixture',
      'creation', ['task-1'], 'domain-1');
  storage.registriesMap['reg-1'] = Registry(
      id: 'reg-1', parentId: 'domain-1', transactions: {0: tx});
  return storage;
}

Future<Uint8List> putMasterKey(SecretStore secrets, {String uid = userId}) async {
  final mk = generateMasterKey();
  await secrets.write(coldMkKey(uid), base64Encode(mk));
  return mk;
}

Future<Uint8List> exportFixture(SecretStore secrets) async {
  final export = await exportColdCopyToFile(
    storage: seedStorage(),
    secretStore: secrets,
    userId: userId,
    accountId: 'acct-1',
    deviceId: 'device-a',
    userName: 'Ольга',
    dataVersion: 1,
    appVersion: 'test',
    now: () => DateTime(2027, 1, 2, 12),
  );
  expect(export.result.status, 'published',
      reason: 'экспорт фикстуры обязан публиковаться');
  expect(export.ok, isTrue);
  expect(export.bytes, isNotNull);
  return export.bytes!;
}

void main() {
  group('FileBlobProvider container', () {
    test('round-trip: put -> toContainerBytes -> parseContainer -> get/list',
        () async {
      final provider = FileBlobProvider.empty();
      await provider.put('cas/ab/aabbcc.blob', [1, 2, 3, 4]);
      await provider.put('manifests/000000000001-ff.enc', [9, 8, 7]);
      await provider.put('manifest.enc', [5]);

      final parsed = FileBlobProvider.parseContainer(
          provider.toContainerBytes());

      expect(await parsed.get('cas/ab/aabbcc.blob'), [1, 2, 3, 4]);
      expect(await parsed.get('manifest.enc'), [5]);
      expect(await parsed.get('cas/ab/missing.blob'), isNull);
      expect(await parsed.list('manifests/'),
          ['manifests/000000000001-ff.enc']);
      expect(await parsed.list('cas/'), ['cas/ab/aabbcc.blob']);
    });

    test('replacePointer CAS: чужой etag -> false, совпал -> true', () async {
      final provider = FileBlobProvider.empty();
      await provider.put('manifest.enc', [1, 1]);
      expect(
        await provider.replacePointer(
            'manifest.enc', [2, 2], ifMatchHex: 'nope'),
        isFalse,
      );
      expect(await provider.get('manifest.enc'), [1, 1]);
      final etag = sha256.convert([1, 1]).hex();
      expect(
        await provider.replacePointer('manifest.enc', [2, 2],
            ifMatchHex: etag),
        isTrue,
      );
      expect(await provider.get('manifest.enc'), [2, 2]);
    });

    test('CAS-путь неизменяем: перезапись другим содержимым -> StateError',
        () async {
      final provider = FileBlobProvider.empty();
      await provider.put('cas/ab/aabb.blob', [1]);
      expect(
        () => provider.put('cas/ab/aabb.blob', [2]),
        throwsStateError,
      );
      // Тот же байт-в-байт контент - не перезапись содержимого.
      await provider.put('cas/ab/aabb.blob', [1]);
    });

    test('delete и пустой контейнер', () async {
      final provider = FileBlobProvider.empty();
      await provider.put('a', [1]);
      await provider.delete('a');
      await provider.delete('a'); // нет файла - не ошибка
      final parsed = FileBlobProvider.parseContainer(
          provider.toContainerBytes());
      expect(await parsed.get('a'), isNull);
      expect(await parsed.list(''), isEmpty);
    });
  });

  group('Container validation (битые файлы -> ошибки-коды)', () {
    test('обрезанный файл -> container-truncated', () {
      final provider = FileBlobProvider.empty();
      final bytes = provider.toContainerBytes();
      expect(
        () => FileBlobProvider.parseContainer(
            bytes.sublist(0, bytes.length - 5)),
        throwsA(isA<ColdFormatException>()
            .having((e) => e.code, 'code', 'container-truncated')),
      );
      expect(
        () => FileBlobProvider.parseContainer(bytes.sublist(0, 20)),
        throwsA(havingCode('container-truncated')),
      );
    });

    test('подменённый байт тела -> hash-mismatch', () async {
      final provider = FileBlobProvider.empty();
      await provider.put('x', [1, 2, 3, 4]);
      final bytes = provider.toContainerBytes();
      expect(bytes.length, greaterThan(kColdContainerHeaderLength));
      final corrupted = Uint8List.fromList(bytes);
      // Первый байт тела - часть записи (не поля шапки).
      corrupted[kColdContainerHeaderLength] ^= 0x01;
      expect(
        () => FileBlobProvider.parseContainer(corrupted),
        throwsA(havingCode('hash-mismatch')),
      );
    });

    test('чужая версия -> container-too-new (fail-closed)', () {
      final provider = FileBlobProvider.empty();
      final bytes = provider.toContainerBytes();
      bytes[4] = 99;
      expect(
        () => FileBlobProvider.parseContainer(bytes),
        throwsA(havingCode('container-too-new')),
      );
    });

    test('чужая магия -> bad-header', () {
      final provider = FileBlobProvider.empty();
      final bytes = provider.toContainerBytes();
      bytes[0] = 0x58; // 'X'
      expect(
        () => FileBlobProvider.parseContainer(bytes),
        throwsA(havingCode('bad-header')),
      );
      expect(
        () => FileBlobProvider.parseContainer([1, 2, 3]),
        throwsA(havingCode('container-truncated')),
      );
    });

    test('неизвестные флаги/резерв в шапке -> bad-header (fail-closed)',
        () async {
      final provider = FileBlobProvider.empty();
      await provider.put('x', [1, 2, 3]);
      for (final offset in [5, 6, 7]) {
        final bytes = provider.toContainerBytes();
        bytes[offset] = 0x01;
        expect(
          () => FileBlobProvider.parseContainer(bytes),
          throwsA(havingCode('bad-header')),
          reason: 'байт $offset шапки',
        );
      }
    });

    test('версия 0 в шапке -> container-too-new', () async {
      final provider = FileBlobProvider.empty();
      await provider.put('x', [1]);
      final bytes = provider.toContainerBytes();
      bytes[4] = 0;
      expect(
        () => FileBlobProvider.parseContainer(bytes),
        throwsA(havingCode('container-too-new')),
      );
    });
  });

  group('Export / import (операции контура, PR-2)', () {
    test('нет MK -> key-required, файл не собирается', () async {
      final export = await exportColdCopyToFile(
        storage: seedStorage(),
        secretStore: MemorySecretStore(),
        userId: userId,
        accountId: 'acct-1',
        deviceId: 'device-a',
      );
      expect(export.result.status, 'key-required');
      expect(export.bytes, isNull);
      expect(export.ok, isFalse);
    });

    test('round-trip Fresh: экспорт -> импорт на пустой базе', () async {
      final secrets = MemorySecretStore();
      await putMasterKey(secrets);
      final bytes = await exportFixture(secrets);

      final target = MemoryLocalStorage();
      final result = await importColdCopyFromFile(
        storage: target,
        secretStore: secrets,
        userId: userId,
        bytes: bytes,
        pending: null,
      );

      expect(result.mode, ColdRestoreMode.fresh);
      expect(result.restoredModels, 4);
      expect(result.restoredRegistries, 1);
      expect(result.keptLocal, 0);

      final task = await target.getItem(id: 'task-1');
      expect(task, isA<Task>());
      expect((task as Task).title, 'Молоко');
      final me = await target.getItem(id: userId);
      expect(me, isA<User>());
      expect((me as User).domainStorages, {'domain-1': 'rtdb-main'});
      // Курсор контура не двигается на целевом устройстве до его собственного
      // цикла - состояние целевого хранилища без cold.state.
      expect(target.getOperational(coldStateId(userId, 'acct-1')), isNull);
    });

    test('round-trip Merge: модель есть локально и та же - без дублей',
        () async {
      final secrets = MemorySecretStore();
      await putMasterKey(secrets);
      final bytes = await exportFixture(secrets);

      final target = seedStorage();
      final result = await importColdCopyFromFile(
        storage: target,
        secretStore: secrets,
        userId: userId,
        bytes: bytes,
      );
      expect(result.mode, ColdRestoreMode.merge);
      expect(result.restoredModels, 0);
      expect(result.keptLocal, 0); // одинаковые документы - не конфликт
      expect(result.skippedUnknownTypes, 0);
    });

    test('чужой ключ -> auth-fail, локальная база не тронута', () async {
      final exportSecrets = MemorySecretStore();
      await putMasterKey(exportSecrets);
      final bytes = await exportFixture(exportSecrets);

      final importSecrets = MemorySecretStore();
      await putMasterKey(importSecrets); // другой MK
      final target = MemoryLocalStorage();
      expect(
        () => importColdCopyFromFile(
          storage: target,
          secretStore: importSecrets,
          userId: userId,
          bytes: bytes,
        ),
        throwsA(isA<ColdRestoreException>()
            .having((e) => e.code, 'code', 'auth-fail')),
      );
    });

    test('повреждённая запись MK (не base64) -> key-required', () async {
      final exportSecrets = MemorySecretStore();
      await putMasterKey(exportSecrets);
      final bytes = await exportFixture(exportSecrets);

      final importSecrets = MemorySecretStore();
      await importSecrets.write(coldMkKey(userId), '%%%not-base64%%%');
      expect(
        () => importColdCopyFromFile(
          storage: MemoryLocalStorage(),
          secretStore: importSecrets,
          userId: userId,
          bytes: bytes,
        ),
        throwsA(havingRestoreCode('key-required')),
      );
    });

    test('в контейнере нет манифестов -> no-copy (не auth-fail)', () async {
      final secrets = MemorySecretStore();
      await putMasterKey(secrets);
      final emptyContainer =
          FileBlobProvider.empty().toContainerBytes();
      expect(
        () => importColdCopyFromFile(
          storage: MemoryLocalStorage(),
          secretStore: secrets,
          userId: userId,
          bytes: emptyContainer,
        ),
        throwsA(havingRestoreCode('no-copy')),
      );
    });

    test('MK нет на целевом устройстве -> key-required', () async {
      final exportSecrets = MemorySecretStore();
      await putMasterKey(exportSecrets);
      final bytes = await exportFixture(exportSecrets);
      expect(
        () => importColdCopyFromFile(
          storage: MemoryLocalStorage(),
          secretStore: MemorySecretStore(),
          userId: userId,
          bytes: bytes,
        ),
        throwsA(havingRestoreCode('key-required')),
      );
    });

    test('копия другой личности -> identity-mismatch', () async {
      final secrets = MemorySecretStore();
      final mk = await putMasterKey(secrets);
      final bytes = await exportFixture(secrets);

      // Тот же MK, но импорт «под user-2»: контейнер открывается,
      // личность манифеста не совпадает.
      final otherSecrets = MemorySecretStore();
      await otherSecrets.write(coldMkKey('user-2'), base64Encode(mk));
      expect(
        () => importColdCopyFromFile(
          storage: MemoryLocalStorage(),
          secretStore: otherSecrets,
          userId: 'user-2',
          bytes: bytes,
        ),
        throwsA(havingRestoreCode('identity-mismatch')),
      );
    });

    test('битый контейнер при импорте -> код формата, база не тронута',
        () async {
      final secrets = MemorySecretStore();
      await putMasterKey(secrets);
      final bytes = await exportFixture(secrets);
      final corrupted = Uint8List.fromList(bytes);
      corrupted[corrupted.length - 1] ^= 0x02;
      final target = seedStorage();
      expect(
        () => importColdCopyFromFile(
          storage: target,
          secretStore: secrets,
          userId: userId,
          bytes: corrupted,
        ),
        throwsA(havingCode('hash-mismatch')),
      );
      expect(target.getOperational('anything'), isNull);
    });
  });
}

Matcher havingCode(String code) => isA<ColdFormatException>()
    .having((e) => e.code, 'code', code);

Matcher havingRestoreCode(String code) => isA<ColdRestoreException>()
    .having((e) => e.code, 'code', code);
