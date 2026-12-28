import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:kinnee/remote_storage/remote_storage.dart';
import 'package:kinnee/repository/repository.dart';
import 'package:kinnee/repository/models/models.dart';

import 'testing/memory_local_storage.dart';

// Замок схемы хранилища (шаг 10, дизайн - 10-schema-lock-design.md 3.3):
// маркер schema/version читается до записи и подписок; «слишком новое»
// хранилище ставится на паузу целиком (чтение, запись, подписки) - кластеры
// отфильтровываются до отправки, без отката, остальные хранилища работают
// (изоляция по-хранилищно); маркер вернулся вниз - работа возобновилась,
// очередь никто не чистил. Без маркера - легаси: пишем как сегодня, маркер
// поднимается лениво (один раз за сессию).

/// Транспорт с картой raw-документов и протоколом записей.
class _SchemaRemote extends RemoteStorage {
  _SchemaRemote();

  /// Raw-документы хранилища ('schema' - маркер).
  final Map<String, dynamic> doc = {};

  bool ready = true;
  bool hangMarkerRead = false;
  int markerReads = 0;
  int markerWrites = 0;
  final List<Map<String, dynamic>> savedBatches = [];
  final List<Map<String, dynamic>> deletedBatches = [];

  @override
  bool get isReady => ready;

  @override
  Future<Map<String, dynamic>?> readRaw(String path) async {
    if (path == kSchemaMarkerPath) markerReads++;
    if (hangMarkerRead) {
      // Никогда не завершается: таймаут читает репозиторий.
      return Completer<Map<String, dynamic>?>().future;
    }
    return doc[path];
  }

  @override
  Future<bool> saveRaw(
    String path,
    Map<String, dynamic> json, {
    bool merge = false,
  }) async {
    if (path == kSchemaMarkerPath) markerWrites++;
    doc[path] = merge ? {...(doc[path] ?? const {}), ...json} : json;
    return true;
  }

  @override
  Future<int> saveItems(
    Map<String, dynamic> items, {
    Map<String, Map<String, Set<String>>> deletions = const {},
  }) async {
    savedBatches.add(items);
    return items.length;
  }

  @override
  Future<int> deleteItems(Map<String, dynamic> items) async {
    deletedBatches.add(items);
    return items.length;
  }
}

Repository _repository(Map<String, _SchemaRemote> storages) {
  final repo = Repository(
    localStorage: MemoryLocalStorage()
      ..seed([User(id: 'me', name: 'me')..storageKey = storages.keys.first]),
    remoteStorages: {
      for (final entry in storages.entries) entry.key: entry.value,
    },
  )..myId = 'me';
  repo.knownRemoteStorages.clear();
  // Тестам не нужно ждать 10 с таймаута чтения маркера.
  repo.schemaMarkerTimeout = const Duration(milliseconds: 200);
  return repo;
}

void main() {
  test('no marker - legacy: models go out, marker is raised once', () async {
    final remote = _SchemaRemote();
    final repo = _repository({'a': remote});
    await repo.saveModel(User(id: 'me', name: 'me-1'));
    await repo.runSyncForTest();

    // Модель уехала, маркер поднят до текущей версии.
    expect(remote.savedBatches, hasLength(1));
    expect(remote.markerWrites, 1);
    expect(remote.doc['schema']?['version'], kStorageProtocolVersion);
    expect(repo.outgoingChanges, isEmpty);
    expect(repo.syncBlockedCode, isNull);

    // Повторный цикл маркер не переписывает (один раз за сессию).
    await repo.saveModel(User(id: 'me', name: 'me-2'));
    await repo.runSyncForTest();
    expect(remote.markerWrites, 1);
    expect(remote.markerReads, 1);
  });

  test('marker of this version - compatible: work as usual, no marker write',
      () async {
    final remote = _SchemaRemote();
    remote.doc[kSchemaMarkerPath] = {'version': kStorageProtocolVersion};
    final repo = _repository({'a': remote});
    await repo.saveModel(User(id: 'me', name: 'me-1'));
    await repo.runSyncForTest();

    expect(remote.savedBatches, hasLength(1));
    expect(remote.markerWrites, 0);
    expect(repo.outgoingChanges, isEmpty);
    expect(repo.syncBlockedCode, isNull);
  });

  test('too-new marker: other storage works, locked cluster is held', () async {
    final home = _SchemaRemote(); // домашнее хранилище 'me', маркера нет
    final other = _SchemaRemote(); // доменное хранилище, маркер новее
    other.doc[kSchemaMarkerPath] = {'version': kStorageProtocolVersion + 1};
    final repo = _repository({'a': home, 'b': other});
    final domain = Domain(id: 'd1', title: 'D', originatorId: 'me')
      ..storageKey = 'b';
    await repo.saveModels([domain]);
    await repo.runSyncForTest();

    // Домен маршрутизирован в залоченное 'b': туда не уходит НИ ОДНОГО
    // вызова записи, модель остаётся в очереди, локально не откатывается.
    expect(other.savedBatches, isEmpty);
    expect(other.markerWrites, 0, reason: 'в залоченное маркер не пишется');
    expect(repo.outgoingChanges.map((m) => m.id), ['d1']);
    expect((repo.getModel<Domain>('d1') ?? domain).title, 'D');

    // Баннер замка.
    expect(repo.syncBlockedCode, kSyncBlockedSchemaTooNew);

    // Правка залоченной модели копится в очереди.
    await repo.saveModel(
      Domain(id: 'd1', title: 'D2', originatorId: 'me')..storageKey = 'b',
    );
    await repo.runSyncForTest();
    expect(other.savedBatches, isEmpty);
    expect(repo.outgoingChanges.map((m) => m.id), ['d1', 'd1']);

    // Изоляция по-хранилищно: правка в ДОМАШНЕЕ хранилище уходит как обычно,
    // залоченное её не удерживает.
    await repo.saveModel(User(id: 'me', name: 'me-1'));
    await repo.runSyncForTest();
    expect(home.savedBatches, isNotEmpty);
    expect(repo.syncBlockedCode, kSyncBlockedSchemaTooNew);
    expect(repo.outgoingChanges.map((m) => m.id), everyElement('d1'));
  });

  test('marker returns down: held cluster goes out, banner is cleared',
      () async {
    final home = _SchemaRemote();
    final other = _SchemaRemote();
    other.doc[kSchemaMarkerPath] = {'version': kStorageProtocolVersion + 1};
    final repo = _repository({'a': home, 'b': other});
    final domain = Domain(id: 'd1', title: 'D', originatorId: 'me')
      ..storageKey = 'b';
    await repo.saveModels([domain]);
    await repo.runSyncForTest();
    expect(other.savedBatches, isEmpty);
    expect(repo.syncBlockedCode, kSyncBlockedSchemaTooNew);

    // Маркер вернулся вниз (владелец сбросил / приложение обновили):
    // перечитывание - по событию.
    other.doc[kSchemaMarkerPath] = {'version': kStorageProtocolVersion};
    repo.wakeRemoteStorages();
    await repo.runSyncForTest();

    // Очередь никто не чистил - кластер уехал сам.
    expect(other.savedBatches, isNotEmpty);
    expect(other.savedBatches.last.keys, contains('d1'));
    expect(repo.outgoingChanges, isEmpty);
    expect(repo.syncBlockedCode, isNull);
    // Совместимый маркер той же версии не переписывается.
    expect(other.markerWrites, 0);
  });

  test('unreadable marker - fail-open for the session', () async {
    final remote = _SchemaRemote()..hangMarkerRead = true;
    final repo = _repository({'a': remote});
    await repo.saveModel(User(id: 'me', name: 'me-1'));
    await repo.runSyncForTest();

    // Таймаут чтения: совместимо на эту сессию (fail-open), работа как
    // обычно, баннера нет; попытка маркера не предпринимается.
    expect(remote.savedBatches, hasLength(1));
    expect(repo.outgoingChanges, isEmpty);
    expect(repo.syncBlockedCode, isNull);
    expect(remote.markerWrites, 0);
  });

  test('all outgoing models locked: cycle is quiet (no activity, no retry)',
      () async {
    final other = _SchemaRemote();
    other.doc[kSchemaMarkerPath] = {'version': kStorageProtocolVersion + 1};
    final repo = _repository({'a': other});
    await repo.saveModel(
      Domain(id: 'd1', title: 'D', originatorId: 'me')..storageKey = 'a',
    );
    await repo.runSyncForTest();

    expect(other.savedBatches, isEmpty);
    expect(repo.outgoingChanges, hasLength(1));
    expect(repo.syncBlockedCode, kSyncBlockedSchemaTooNew);
    // Цикл не делает вид, что идёт работа: syncing без исхода гасится в
    // idle (индикатор скрыт), статус «отложено по сети» не ставится.
    expect(repo.syncActivity.phase, SyncActivityPhase.idle);
    expect(repo.lastOfflineBackoff, isNull,
        reason: 'ретрай по расписанию не нужен');
  });

  test('classifySchemaMarker', () {
    expect(classifySchemaMarker(null).kind, StorageSchemaKind.legacy);
    expect(
      classifySchemaMarker({'version': 'x'}).kind,
      StorageSchemaKind.legacy,
      reason: 'незнакомая форма - как «маркера нет» (аддитивная совместимость)',
    );
    expect(
      classifySchemaMarker({'version': 1}).kind,
      StorageSchemaKind.compatible,
    );
    final locked = classifySchemaMarker({'version': 99});
    expect(locked.kind, StorageSchemaKind.locked);
    expect(locked.isLocked, isTrue);
    expect(locked.version, 99);
    expect(kSyncBlockedSchemaTooNew, 'schema-too-new');
  });
}
