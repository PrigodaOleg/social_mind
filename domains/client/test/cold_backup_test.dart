// Тесты холодного контура PR-2 (RFC #211): контур round-trip
// (бэкап -> restore на чистой базе), Merge-семантика, pending-пак,
// гонка устройств на указателе манифеста, приватность RG1.
// Провайдеры замоканы портом ColdBlobProvider (MemoryColdBlobProvider) -
// реальные WebDAV/S3 - PR-3.
library;

import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:kinnee/local_storage/local_storage.dart';
import 'package:kinnee/repository/cold/cold.dart';
import 'package:kinnee/repository/models/models.dart';

import 'testing/memory_local_storage.dart';

/// Фикстура: пользователь с доменом, списком и задачей + реестр домена.
/// (KCB1-фикстуры формата/ключей/манифеста - в cold_format/keys/manifest
/// тестах PR-1; здесь - контур.)
MemoryLocalStorage seedStorage() {
  final storage = MemoryLocalStorage();
  final me = User(
    id: 'user-1',
    name: 'Ольга',
    storageKey: 'rtdb-main',
    domainStorages: {'domain-1': 'rtdb-main'},
  );
  final domain = Domain(
    id: 'domain-1',
    title: 'Домашний',
    originatorId: 'user-1',
  );
  final list = TaskList(id: 'list-1', title: 'Покупки');
  final task = Task(id: 'task-1', title: 'Молоко', originatorId: 'user-1');
  storage.seed([me, domain, list, task]);
  final tx = Transaction(
      'tx-0', '', '', DateTime(2027, 1, 1), 'user-1', 'fixture',
      'creation', ['task-1'], 'domain-1');
  storage.registriesMap['reg-1'] = Registry(
      id: 'reg-1', parentId: 'domain-1', transactions: {0: tx});
  return storage;
}

const userId = 'user-1';

/// MK в base64 в MemorySecretStore + подключи.
Future<ColdSubkeys> setupKeys(SecretStore secrets) async {
  final mk = generateMasterKey();
  await secrets.write(coldMkKey(userId), base64Encode(mk));
  return deriveSubkeys(mk);
}

/// Координатор бэкапа фикстуры.
ColdBackup makeBackup(
  LocalStorage storage,
  ColdBlobProvider provider,
  SecretStore secrets, {
  String deviceId = 'device-a',
}) {
  return ColdBackup(
    storage: storage,
    provider: provider,
    secretStore: secrets,
    userId: userId,
    accountId: 'acct-1',
    deviceId: deviceId,
    userName: 'Ольга',
    dataVersion: 1,
    appVersion: 'test',
  );
}

void main() {
  group('Cold backup contour', () {
    test('no master key -> key-required (authRequired), облако не тронуто',
        () async {
      final storage = seedStorage();
      final provider = MemoryColdBlobProvider();
      final backup = makeBackup(
          storage, provider, MemorySecretStore()); // секретов нет
      final result = await backup.run();
      expect(result.status, 'key-required');
      expect(provider.files, isEmpty); // RG1/I9: ничего не записано
    });

    test('paused -> no-op', () async {
      final storage = seedStorage();
      final provider = MemoryColdBlobProvider();
      final secrets = MemorySecretStore();
      await setupKeys(secrets);
      final result = await makeBackup(storage, provider, secrets)
          .run(paused: true);
      expect(result.status, 'paused');
      expect(provider.files, isEmpty);
    });

    test('round-trip: бэкап -> Fresh restore на чистой базе даёт состояние',
        () async {
      final source = seedStorage();
      final provider = MemoryColdBlobProvider();
      final secrets = MemorySecretStore();
      final subkeys = await setupKeys(secrets);
      final result = await makeBackup(source, provider, secrets).run();
      expect(result.status, 'published');
      expect(result.snapshotModels, 4);
      expect(result.pendingModels, 0); // очередь истории пуста (seed мимо неё)
      expect(result.seq, 1);
      expect(provider.files.keys.any((p) => p.startsWith('cas/')), isTrue);
      expect(provider.files.keys.any((p) => p.startsWith('manifests/')), isTrue);

      // Курсоры (I2) и op-записи записаны ТОЛЬКО после публикации.
      final state = ColdLoopState.read(
          source, coldStateId(userId, 'acct-1'));
      expect(state.lastSeq, 1);
      expect(state.packedTo['reg-1'], 0);
      final entries = source.opItems.values.whereType<ColdStorageEntry>();
      expect(entries, isNotEmpty);

      // Fresh restore на чистой базе.
      final target = MemoryLocalStorage();
      final manifest = (await discoverColdManifest(provider,
          dataKey: subkeys.dataKey))!;
      final restored = await restoreColdCopy(
        target,
        provider: provider,
        manifest: manifest,
        dataKey: subkeys.dataKey,
        pending: () async {},
      );
      expect(restored.mode, ColdRestoreMode.fresh);
      expect(restored.restoredModels, 4);
      expect(restored.restoredRegistries, 1);
      expect(restored.skippedUnknownTypes, 0);

      // Документы байт-в-байт совпадают (модели едут строками как хранятся).
      final srcDocs = readCurrentDocuments(source);
      final dstDocs = readCurrentDocuments(target);
      expect(dstDocs.keys.toSet(), srcDocs.keys.toSet());
      for (final id in srcDocs.keys) {
        expect(dstDocs[id], srcDocs[id], reason: 'model $id');
      }
      // Реестр восстановлен: голова и транзакция.
      final registry = target.getRegistry(id: 'reg-1');
      expect(registry, isNotNull);
      expect(registry!.metadata.parentId, 'domain-1');
      expect(registry.transactions[0]!.changes, ['task-1']);
      // Карта «домен -> хранилище» в манифесте (2.2).
      expect(manifest.domainStorages, {'domain-1': 'rtdb-main'});
    });

    test('CAS-дедуп: повторный цикл без правок не перезаливает корзины (D6)',
        () async {
      final source = seedStorage();
      final provider = MemoryColdBlobProvider();
      final secrets = MemorySecretStore();
      await setupKeys(secrets);
      final backup = makeBackup(source, provider, secrets);
      final first = await backup.run();
      expect(first.status, 'published');
      final casAfterFirst = provider.files.keys
          .where((p) => p.startsWith('cas/'))
          .toSet();
      final second = await backup.run();
      expect(second.status, 'published');
      expect(second.seq, 2);
      expect(second.uploadedBlobs, 0); // весь снапшот дедупирован
      expect(second.skippedBlobs, first.uploadedBlobs + first.skippedBlobs);
      expect(
        provider.files.keys.where((p) => p.startsWith('cas/')).toSet(),
        casAfterFirst,
      );
    });

    test('pending-пак (Q5): правки в очереди истории включаются в снапшот',
        () async {
      final source = seedStorage();
      final provider = MemoryColdBlobProvider();
      final secrets = MemorySecretStore();
      final subkeys = await setupKeys(secrets);
      // Правка через storeItems: окно истории получает базу и модель -
      // historyWindowIds() непуст (Ф15: неподтверждённые правки).
      final edited = source.getItem(id: 'task-1') as Task;
      final renamed = Task(
          id: edited.id, title: 'Хлеб', originatorId: edited.originatorId);
      await source.storeItems({renamed.id: renamed});
      expect(source.historyWindowIds(), contains('task-1'));

      final result = await makeBackup(source, provider, secrets).run();
      expect(result.status, 'published');
      expect(result.pendingModels, greaterThanOrEqualTo(1));

      // Fresh restore на чистой базе: pending-блок доезжает вместе со
      // снапшотом - актуальное (переименованное) состояние.
      final target = MemoryLocalStorage();
      final manifest = (await discoverColdManifest(provider,
          dataKey: subkeys.dataKey))!;
      expect(manifest.pending, hasLength(1));
      await restoreColdCopy(
        target,
        provider: provider,
        manifest: manifest,
        dataKey: subkeys.dataKey,
        pending: () async {},
      );
      final task = target.getItem(id: 'task-1') as Task;
      expect(task.title, 'Хлеб');
    });

    test('гонка устройств: конфликт указателя -> слияние, чужой pending '
        'сохранён (I6/D10)', () async {
      final deviceA = seedStorage();
      final deviceB = seedStorage();
      final provider = MemoryColdBlobProvider();
      final secrets = MemorySecretStore();
      final subkeys = await setupKeys(secrets);

      final a = makeBackup(deviceA, provider, secrets, deviceId: 'device-a');
      final b = makeBackup(deviceB, provider, secrets, deviceId: 'device-b');
      expect((await a.run()).status, 'published');

      // B правит задачу (pending-пак) и публикует при устаревшем указателе:
      // MemoryColdBlobProvider возвращает false на один replacePointer.
      final editedB = deviceB.getItem(id: 'task-1') as Task;
      await deviceB.storeItems({
        editedB.id: Task(id: editedB.id, title: 'Хлеб',
            originatorId: editedB.originatorId),
      });
      provider.failNextPointerReplace = true;
      final resultB = await b.run();
      // Перечитал, слился, повторил - опубликовано со seq+1.
      expect(resultB.status, 'published');
      expect(resultB.seq, 2);

      // A правит ту же задачу иначе и публикует снова: pending-записи
      // обоих устройств сохраняются при слиянии.
      final editedA = deviceA.getItem(id: 'task-1') as Task;
      await deviceA.storeItems({
        editedA.id: Task(id: editedA.id, title: 'Крупа',
            originatorId: editedA.originatorId),
      });
      expect((await a.run()).status, 'published');
      final manifest = (await discoverColdManifest(provider,
          dataKey: subkeys.dataKey))!;
      expect(manifest.seq, 3);
      expect(manifest.pending.map((p) => p.by).toSet(),
          {'device-a', 'device-b'});
      // Раскладка D4: иммутабельные манифесты (сирота от неудачной
      // попытки B остаётся до GC; чтение берёт максимальный seq).
      expect(provider.files.keys.where((p) => p.startsWith('manifests/')),
          hasLength(4));
    });

    test('RG1/I9: в облаке нет plaintext - ни модели, ни заголовка',
        () async {
      final source = seedStorage();
      final provider = MemoryColdBlobProvider();
      final secrets = MemorySecretStore();
      await setupKeys(secrets);
      await makeBackup(source, provider, secrets).run();
      final secretsOfUser = utf8.encode('Ольга');
      final taskTitle = utf8.encode('Молоко');
      for (final entry in provider.files.entries) {
        final bytes = entry.value;
        expect(_contains(bytes, secretsOfUser), isFalse,
            reason: 'plaintext в ${entry.key}');
        expect(_contains(bytes, taskTitle), isFalse,
            reason: 'plaintext в ${entry.key}');
      }
    });

    test('RG1/I3: неверный ключ не расшифровывает копию (fail-closed)',
        () async {
      final source = seedStorage();
      final provider = MemoryColdBlobProvider();
      final secrets = MemorySecretStore();
      await setupKeys(secrets);
      await makeBackup(source, provider, secrets).run();

      final wrongKeys = await deriveSubkeys(generateMasterKey());
      final discovered = await discoverColdManifest(
          provider, dataKey: wrongKeys.dataKey);
      expect(discovered, isNull); // манифест не открылся - копии «нет»
    });

    test('Merge (Q4): аддитивно, локальное не трогается, конфликты посчитаны',
        () async {
      final source = seedStorage();
      final provider = MemoryColdBlobProvider();
      final secrets = MemorySecretStore();
      final subkeys = await setupKeys(secrets);
      await makeBackup(source, provider, secrets).run();

      // У получателя уже есть данные личности (та же me), своя версия
      // задачи с тем же id и локальная модель, которой нет в копии.
      final target = MemoryLocalStorage();
      final me = User(
        id: 'user-1',
        name: 'Ольга',
        storageKey: 'rtdb-main',
        domainStorages: {'domain-1': 'rtdb-main'},
      );
      final conflicted = Task(
          id: 'task-1', title: 'Своё', originatorId: 'user-1');
      await target.storeItems({me.id: me, conflicted.id: conflicted});

      final manifest = (await discoverColdManifest(provider,
          dataKey: subkeys.dataKey))!;
      final result = await restoreColdCopy(
        target,
        provider: provider,
        manifest: manifest,
        dataKey: subkeys.dataKey,
        pending: () async {},
      );
      expect(result.mode, ColdRestoreMode.merge);
      // Локальное осталось (Q4 - деструктивной замены нет).
      final task = target.getItem(id: 'task-1') as Task;
      expect(task.title, 'Своё');
      expect(result.keptLocal, 1);
      // Отсутствующие добавлены аддитивно.
      expect(result.restoredModels, 2); // domain, list (me совпала)
      expect(target.getItem(id: 'list-1') as TaskList, isNotNull);
      expect((target.getItem(id: 'list-1') as TaskList).title, 'Покупки');
      // Реестры Merge не трогает.
      expect(result.restoredRegistries, 0);
    });

    test('модели новых типов пропускаются фабрикой и считаются (D12)',
        () async {
      final source = seedStorage();
      final provider = MemoryColdBlobProvider();
      final secrets = MemorySecretStore();
      final subkeys = await setupKeys(secrets);
      await makeBackup(source, provider, secrets).run();

      // Подложить в облако блок с моделью «из будущего»: старая фабрика
      // вернёт null - restore считает её и доедет повторным Merge.
      final futureLine =
          jsonEncode({'id': 'model-future', 'type': 'FutureThing', 'title': ''});
      final futureBlob = await sealColdBlock(
        kind: kColdKindSnapshotBucket,
        plaintext: utf8.encode(futureLine),
        dataKey: subkeys.dataKey,
        nonceKey: subkeys.nonceKey,
      );
      final hash = coldBlobName(futureBlob);
      await provider.put(ColdCloudLayout.casPath(hash), futureBlob);

      final manifest = (await discoverColdManifest(provider,
          dataKey: subkeys.dataKey))!;
      manifest.snapshot.blobs.add(hash); // прямая сборка цепочки для теста

      final target = MemoryLocalStorage();
      final result = await restoreColdCopy(
        target,
        provider: provider,
        manifest: manifest,
        dataKey: subkeys.dataKey,
        pending: () async {},
      );
      expect(result.skippedUnknownTypes, 1);
      expect(result.restoredModels, 4);
      expect(target.getItem(id: 'model-future'), isNull);
    });

    test('I5: сбой блока до записи не трогает локальное хранилище',
        () async {
      final source = seedStorage();
      final provider = MemoryColdBlobProvider();
      final secrets = MemorySecretStore();
      final subkeys = await setupKeys(secrets);
      await makeBackup(source, provider, secrets).run();
      final manifest = (await discoverColdManifest(provider,
          dataKey: subkeys.dataKey))!;

      // Блок снапшота пропал (GC-гонка/битый провайдер).
      final firstCas = provider.files.keys.firstWhere((p) => p.startsWith('cas/'));
      provider.files.remove(firstCas);
      final target = MemoryLocalStorage();
      await expectLater(
        restoreColdCopy(
          target,
          provider: provider,
          manifest: manifest,
          dataKey: subkeys.dataKey,
          pending: () async {},
        ),
        throwsA(isA<ColdRestoreException>()),
      );
      expect(target.modelsMap, isEmpty); // частичного импорта нет
    });
  });
}

bool _contains(List<int> haystack, List<int> needle) {
  if (needle.isEmpty || haystack.length < needle.length) return false;
  outer:
  for (var i = 0; i <= haystack.length - needle.length; i++) {
    for (var j = 0; j < needle.length; j++) {
      if (haystack[i + j] != needle[j]) continue outer;
    }
    return true;
  }
  return false;
}
