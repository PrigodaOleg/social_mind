import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:kinnee/notifications/push_intent_publisher.dart';
import 'package:kinnee/remote_storage/remote_storage.dart';
import 'package:kinnee/repository/repository.dart';
import 'package:kinnee/repository/models/models.dart';
import 'package:kinnee/state/notifications/notifications.dart';

import 'testing/memory_local_storage.dart';

// Замок схемы хранилища (шаг 10, дизайн - 10-schema-lock-design.md 3.3,
// доработка по ревью #199): маркер schema/version читается до записи и
// подписок; «слишком новое» хранилище ставится на паузу целиком (чтение,
// запись, подписки). Шаг 57 (изоляция частичной отправки): окно записи при
// залоченном кластере больше не удерживается целиком - отправляемые
// кластеры уходят частичным окном (partial: confirmHistoryQueueHead
// закрывает окно только для отправленной пачки), залоченные остаются в
// очереди; guard кросс-ссылок (blockedByRef) и home-unavailable (#206)
// удерживают окно целиком как fallback. Удаления и не-модели фильтруются
// по-хранилищно. Маркер вернулся вниз - удержанные уезжают сами, правки не
// теряются. Без маркера - легаси: пишем как сегодня, маркер поднимается
// лениво (раз за сессию).

/// Транспорт с картой raw-документов и протоколом записей (зеркало очереди
/// истории - [MemoryLocalStorage]).
class _SchemaRemote extends RemoteStorage {
  _SchemaRemote();

  /// Raw-документы хранилища ('schema' - маркер).
  final Map<String, dynamic> doc = {};

  bool ready = true;
  bool hangMarkerRead = false;

  /// Страж «запись сюда не доходит»: hold обязан молчать (ревью #199).
  RemoteStorageWriteCollision? throwOnSave;

  /// Страж «сети нет»: RemoteStorageUnavailable — контракт транспорта
  /// (очередь и база на месте, deferred); под hold — материал для
  /// stale-activity (ревью #199, follow-up 2; C6 шага 57).
  RemoteStorageUnavailable? throwUnavailable;

  int markerReads = 0;
  int markerWrites = 0;
  int getItemsCalls = 0;
  final List<List<String>> watchCalls = [];
  final List<Map<String, dynamic>> savedBatches = [];
  final List<Map<String, Map<String, Set<String>>>> savedDeletions = [];
  final List<Map<String, dynamic>> deletedBatches = [];

  /// «Серверная» сторона (шаг 57, C2/C4/C5): реестры и модели, видимые
  /// чтением. saveItems кладёт сюда; тесты досеивают чужие транзакции.
  final registries = <String, Registry>{};
  final modelsById = <String, Model>{};

  /// Условная запись по голове реестра (как прод-транспорты): входящая
  /// цепочка обязана продолжать хранящуюся (append-only); равная или
  /// отстающая голова - коллизия записи. Выключено по умолчанию - старые
  /// тесты не меняют поведения.
  bool checkRegistryHead = false;

  /// Хук «модель уезжает на транспорт»: тест успевает дописать правку между
  /// снапшотом пачки и success-path (S12, C7).
  Future<void> Function()? hookDuringSave;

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
  Future<bool> saveRawChild(String path, Object? value) async {
    // Как в ControllableRemoteStorage (invitation_feedback_test): значение -
    // к ближайшему существующему родительскому пути; без родителей путь
    // хранится под полным ключом (readRaw того же пути читает обратно).
    final segments = path.split('/');
    for (var depth = segments.length - 1; depth > 0; depth--) {
      final parent = doc[segments.sublist(0, depth).join('/')];
      if (parent is! Map) continue;
      Map<dynamic, dynamic> node = parent;
      for (final key in segments.sublist(depth, segments.length - 1)) {
        final child = node[key];
        node = child is Map ? child : (node[key] = <String, dynamic>{});
      }
      node[segments.last] = value;
      return true;
    }
    doc[path] = value;
    return true;
  }

  @override
  Future<Map<String, Model>> getItems(List ids) async {
    getItemsCalls++;
    return {
      for (final id in ids)
        if (modelsById[id] != null) id as String: modelsById[id]!,
    };
  }

  @override
  Future<Map<String, Registry>> readRegistries({
    List<String>? ids,
    List<(String id, int? count)>? idsCounts,
    int count = 1,
  }) async {
    // Счётчик чтений #210 (его тесты (а)-(д) считают и пакетные чтения):
    // после удаления дубля эта реализация - единственная.
    readRegistryCalls++;
    final wanted = <String, int?>{
      for (final id in ids ?? const <String>[]) id: null,
    };
    if (idsCounts != null) {
      for (final entry in idsCounts) {
        wanted[entry.$1] = entry.$2;
      }
    }
    final result = <String, Registry>{};
    for (final entry in wanted.entries) {
      final stored = registries[entry.key];
      if (stored == null) continue;
      final limit = entry.value ?? count;
      final sorted = stored.transactions.entries.toList()
        ..sort((a, b) => b.key.compareTo(a.key));
      result[entry.key] = Registry(
        id: stored.id,
        parentId: stored.parentId,
        transactions: {
          for (final t in sorted.take(limit)) t.key: t.value.copyWith(),
        },
      );
    }
    return result;
  }

  @override
  Stream<RegistryChangeEvent> watchRegistries(List<String> ids) {
    // Синхронная запись при вызове (как в фейке repository_test): тело
    // async*-генератора стартует микрозадачей и может отстать от expect'а.
    watchCalls.add(List<String>.from(ids));
    // Живой режим: подписка не завершается, пока тест не проверит её снятие
    // (кейс «подписка была до замка»).
    return watchController?.stream ?? const Stream<RegistryChangeEvent>.empty();
  }

  /// Живая подписка: ставится тестом, чтобы переход в locked можно было
  /// проверить по факту отписки (hasListener), а не по косвенным признакам.
  StreamController<RegistryChangeEvent>? watchController;

  /// Сверка реестров: счётчик чтений и консервированный ответ (голова,
  /// равная локальной - сверка ничего не сбрасывает).
  int readRegistryCalls = 0;
  Registry? readRegistryResult;

  // readRegistry нужен сверки реестров (базовый RemoteStorage отвечает
  // canReadRegistries == false, и сверка не доходит ни до какого хранилища).
  @override
  bool get canReadRegistries => true;

  @override
  Future<Registry?> readRegistry(String id, {int count = 1}) async {
    readRegistryCalls++;
    return readRegistryResult;
  }

  @override
  Future<int> saveItems(
    Map<String, dynamic> items, {
    Map<String, Map<String, Set<String>>> deletions = const {},
  }) async {
    final denied = throwOnSave;
    if (denied != null) throw denied;
    final unavailable = throwUnavailable;
    if (unavailable != null) throw unavailable;
    final hook = hookDuringSave;
    if (hook != null) await hook();
    if (checkRegistryHead) {
      for (final entry in items.entries) {
        final incoming = entry.value;
        if (incoming is! Registry) continue;
        final stored = registries[entry.key];
        final lastStored = stored?.lastTransactionIndex ?? -1;
        final lastIncoming = incoming.lastTransactionIndex ?? -1;
        // Голова входящей цепочки должна быть СТРОГО впереди хранящейся:
        // перезапись чужой/своей головы - коллизия (условный UPDATE).
        if (stored != null && lastIncoming <= lastStored) {
          throw RemoteStorageWriteCollision('denied', 409);
        }
      }
    }
    for (final entry in items.entries) {
      final value = entry.value;
      if (value is Registry) registries[entry.key] = value;
      if (value is Model) modelsById[entry.key] = value;
    }
    savedBatches.add(items);
    savedDeletions.add(deletions);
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

  test('too-new marker: unlocked clusters go out, locked are held (C1)', () async {
    final home = _SchemaRemote(); // домашнее хранилище 'me', маркера нет
    final other = _SchemaRemote(); // доменное хранилище, маркер новее
    other.doc[kSchemaMarkerPath] = {'version': kStorageProtocolVersion + 1};
    final repo = _repository({'a': home, 'b': other});
    final domain = Domain(id: 'd1', title: 'D', originatorId: 'me')
      ..storageKey = 'b';
    await repo.saveModels([domain]);
    await repo.runSyncForTest();

    // Залоченный кластер: в 'b' не уходит НИ ОДНОГО вызова записи, модель
    // остаётся в очереди, локально не откатывается.
    expect(other.savedBatches, isEmpty);
    expect(other.markerWrites, 0, reason: 'в залоченное маркер не пишется');
    expect(repo.outgoingChanges.map((m) => m.id), ['d1']);
    expect((repo.getModel<Domain>('d1') ?? domain).title, 'D');

    // Баннер замка.
    expect(repo.syncBlockedCode, kSyncBlockedSchemaTooNew);

    // Изоляция (шаг 57): правка в исправное 'a' уезжает ЧАСТИЧНЫМ окном,
    // залоченный кластер остаётся в очереди (база его правки свежа -
    // confirmHistoryQueueHead закрывает окно только для отправленных).
    await repo.saveModel(User(id: 'me', name: 'me-1'));
    await repo.runSyncForTest();
    expect(home.savedBatches, hasLength(1));
    expect(home.savedBatches.last.keys, contains('me'),
        reason: 'частичное окно: me уезжает, реестр - с ней же');
    expect(home.savedBatches.last.keys, isNot(contains('d1')));
    expect(repo.outgoingChanges.map((m) => m.id), ['d1']);
    expect(repo.syncBlockedCode, kSyncBlockedSchemaTooNew,
        reason: 'частичный успех баннер замка не снимает (_schemaLockedSeen непуст)');

    // Цикл не делает вид, что идёт работа: индикатор не крутится.
    expect(repo.syncActivity.phase, SyncActivityPhase.idle);
    expect(repo.lastOfflineBackoff, isNull,
        reason: 'ретрай по расписанию не нужен');
  });

  test('hold clears stale deferred(offline) to idle (#199 follow-up 2)',
      () async {
    // Сценарий ревью #199: прошлый цикл кончился deferred(offline) (сети не
    // было), сеть вернулась, но хранилище стало «слишком новым» - hold.
    // Исхода у hold нет (индикатор не должен показывать «отложено: сеть»
    // при живой сети; баннер schema-too-new горит отдельно).
    final other = _SchemaRemote();
    other.doc[kSchemaMarkerPath] = {'version': kStorageProtocolVersion};
    final repo = _repository({'a': other});
    other.throwUnavailable = const RemoteStorageUnavailable('offline');
    await repo.saveModel(
      Domain(id: 'd1', title: 'D', originatorId: 'me')..storageKey = 'a',
    );
    await repo.runSyncForTest();

    // Прежний цикл: транспорт не подтвердил запись - «отложено: offline».
    expect(repo.syncActivity.phase, SyncActivityPhase.deferred);
    expect(repo.outgoingChanges.map((m) => m.id), ['d1']);

    // Сеть жива (страж снят), маркер ушёл вперёд - hold обязан удержать
    // окно молча и погасить stale deferred.
    other.throwUnavailable = null;
    other.doc[kSchemaMarkerPath] = {'version': kStorageProtocolVersion + 1};
    repo.wakeRemoteStorages();
    await repo.runSyncForTest();

    expect(other.savedBatches, isEmpty, reason: 'hold не пишет в залоченное');
    expect(repo.outgoingChanges.map((m) => m.id), ['d1'],
        reason: 'окно удержано в очереди');
    expect(repo.syncActivity.phase, SyncActivityPhase.idle,
        reason: 'stale deferred(offline) под hold гасится: у hold исхода нет');
    expect(repo.syncBlockedCode, kSyncBlockedSchemaTooNew);
  });

  test('hold keeps the base fresh: edits survive, tombstones reach the server',
      () async {
    // Ревью #199 (блокер частичной отправки) на РЕАЛЬНОЙ очереди истории
    // стаба: «добавили в окне - убрали» обязано доехать tombstone'ом после
    // снятия замка; правки не теряются.
    final home = _SchemaRemote();
    final other = _SchemaRemote();
    other.doc[kSchemaMarkerPath] = {'version': kStorageProtocolVersion + 1};
    final repo = _repository({'a': home, 'b': other});

    // Окно с залоченным кластером: правка домена дважды - ключ детей
    // добавлен и убран.
    final withChild = Domain(id: 'd1', title: 'D', originatorId: 'me')
      ..storageKey = 'b'
      ..children['c1'] = 'TaskList';
    await repo.saveModels([withChild]);
    await repo.saveModel(
      Domain(id: 'd1', title: 'D2', originatorId: 'me')..storageKey = 'b',
    );
    await repo.runSyncForTest();
    await repo.runSyncForTest();

    // (в) Отката нет (ветка hold не пишет и не чистит голову): локальное
    // состояние - последняя правка; база окна - исходное состояние.
    expect((repo.getModel<Domain>('d1') ?? withChild).title, 'D2');
    final storage = repo.localStorage as MemoryLocalStorage;
    expect(storage.historyQueue['d1']?.title, 'D',
        reason: 'база ребейза окна - состояние ДО правок');
    expect(other.savedBatches, isEmpty);

    // Маркер вернулся вниз (владелец сбросил / приложение обновили) -
    // перечитывание по событию: окно уезжает целиком.
    other.doc[kSchemaMarkerPath] = {'version': kStorageProtocolVersion};
    repo.wakeRemoteStorages();
    await repo.runSyncForTest();

    // (а) Правки не потеряны: последнее состояние уехало и локально.
    expect(other.savedBatches, isNotEmpty);
    expect(other.savedBatches.last.keys, contains('d1'));
    final sent = other.savedBatches.last['d1'] as Domain;
    expect(sent.title, 'D2');
    expect(sent.children.containsKey('c1'), isFalse);
    expect((repo.getModel<Domain>('d1') ?? withChild).title, 'D2');
    expect(repo.outgoingChanges, isEmpty);
    expect(repo.syncBlockedCode, isNull);
    expect(repo.syncActivity.phase, isNot(SyncActivityPhase.error));

    // (б) Tombstone «добавили в окне - убрали» доехал: базой ребейза был
    // head-пакет с исходным состоянием (children с c1).
    final deletions = other.savedDeletions.last;
    expect(deletions['d1']?['children'], contains('c1'));
    // Совместимый маркер той же версии не переписывается.
    expect(other.markerWrites, 0);
  });

  test('denied on the unlocked storage rolls back only the sent model (C2)',
      () async {
    // (в) ревью #199, изоляция шага 57: залоченный сосед не попадает в пачку,
    // отказ прав исправного хранилища откатывает и теряет только отправленную
    // модель - правки залоченного кластера не тронуты.
    final home = _SchemaRemote();
    final other = _SchemaRemote()
      ..doc[kSchemaMarkerPath] = {'version': kStorageProtocolVersion + 1};
    final repo = _repository({'a': home, 'b': other});
    await repo.saveModel(
      Domain(id: 'd1', title: 'D', originatorId: 'me')..storageKey = 'b',
    );
    await repo.runSyncForTest();

    // Отказ прав на исправном 'a' (правки 'me'): частичное окно - отката
    // залоченного соседа нет и быть не может (его в пачке не было).
    home.throwOnSave = RemoteStorageWriteCollision('denied', 403);
    await repo.saveModel(User(id: 'me', name: 'me-1'));
    await repo.runSyncForTest();

    expect(home.savedBatches, isEmpty,
        reason: 'запись отвергнута - сервер ничего не принял');
    expect(repo.outgoingChanges.map((m) => m.id), ['d1'],
        reason: 'me покинула очередь (откачена), d1 осталась');
    expect(repo.syncActivity.phase, SyncActivityPhase.error,
        reason: 'отказ прав - error(rollback), не тихий hold');
    // Правка залоченного кластера жива - и её база ребейза не тронута.
    expect((repo.getModel<Domain>('d1'))?.title, 'D');
    final storage = repo.localStorage as MemoryLocalStorage;
    expect(storage.historyQueue['d1']?.title, 'D',
        reason: 'база ребейза удержанной правки не тронута');

    // Снятие замка: d1 уезжает (правки не потеряны откатом соседа).
    home.throwOnSave = null;
    other.doc[kSchemaMarkerPath] = {'version': kStorageProtocolVersion};
    repo.wakeRemoteStorages();
    await repo.runSyncForTest();
    expect(other.savedBatches, isNotEmpty);
    expect(other.savedBatches.last.keys, contains('d1'));
    expect(repo.outgoingChanges, isEmpty);
    expect(repo.syncBlockedCode, isNull);
  });

  test('marker returns down: held clusters go out, banner is cleared',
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

    // Маркер вернулся вниз: перечитывание - по событию.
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

  test('(г) unlock reinstalls registry watches of the released storage',
      () async {
    final home = _SchemaRemote();
    final other = _SchemaRemote();
    final repo = Repository(
      localStorage: MemoryLocalStorage()
        ..seed([
          User(id: 'me', name: 'me')
            ..storageKey = 'a'
            ..domainsIds.add('d1'),
        ]),
      remoteStorages: {'a': home, 'b': other},
    )..myId = 'me';
    repo.knownRemoteStorages.clear();
    repo.schemaMarkerTimeout = const Duration(milliseconds: 200);
    final domain = Domain(id: 'd1', title: 'D', originatorId: 'me')
      ..storageKey = 'b';
    // Кластер синкился ДО замка (прод-сценарий ревью #199: замок встанет на
    // СУЩЕСТВУЮЩИЙ кластер, когда другое устройство поднимет маркер) - при
    // снятии замка переустановке есть что переустанавливать: реестр d1
    // известен локально.
    await repo.saveModels([domain]);
    await repo.runSyncForTest();
    expect(other.savedBatches, isNotEmpty,
        reason: 'предыстория: кластер уехал при совместимом хранилище');
    final callsBeforeLock = other.watchCalls.length;
    final batchesBeforeLock = other.savedBatches.length;

    // Замок: другое устройство подняло маркер; правка ждёт в очереди.
    other.doc[kSchemaMarkerPath] = {'version': kStorageProtocolVersion + 1};
    await repo.saveModel(
      Domain(id: 'd1', title: 'D2', originatorId: 'me')..storageKey = 'b',
    );
    repo.wakeRemoteStorages();
    await repo.runSyncForTest();

    expect(other.watchCalls.length, callsBeforeLock,
        reason: 'залоченное подписку не ставит');
    expect(other.savedBatches.length, batchesBeforeLock,
        reason: 'hold не пишет в залоченное');
    expect(repo.syncBlockedCode, kSyncBlockedSchemaTooNew);
    expect(repo.outgoingChanges.map((m) => m.id), contains('d1'),
        reason: 'правка удержана в очереди');

    // Явный updateRegistryWatches под замком тоже не ставит подписку
    // (гвард _watchRegistries) - и потому НЕ маскирует следующий ассерт.
    await repo.updateRegistryWatches();
    expect(other.watchCalls.length, callsBeforeLock);

    // Маркер вернулся вниз: перечитывание - по событию.
    other.doc[kSchemaMarkerPath] = {'version': kStorageProtocolVersion};
    repo.wakeRemoteStorages();
    await repo.runSyncForTest(); // окно уезжает

    // Ревью #199 (follow-up 3): переустановка подписок обязана случиться
    // АВТОМАТИЧЕСКИ из _refreshSchemaStates при снятии замка; явный
    // updateRegistryWatches после цикла маскировал бы её отсутствие -
    // здесь явного вызова НЕТ.
    expect(other.watchCalls.length, greaterThan(callsBeforeLock),
        reason: '_refreshSchemaStates переустанавливает подписки сама '
            'при переходе locked -> released');
    expect(other.watchCalls.last, isNotEmpty);
    expect(other.savedBatches.length, greaterThan(batchesBeforeLock),
        reason: 'удержанное окно уехало');
    expect(repo.syncBlockedCode, isNull);
  });

  test('(д) incoming reads of a locked storage are paused', () async {
    final other = _SchemaRemote();
    other.doc[kSchemaMarkerPath] = {'version': kStorageProtocolVersion + 1};
    final repo = _repository({'a': other});
    await repo.saveModel(
      Domain(id: 'd1', title: 'D', originatorId: 'me')..storageKey = 'a',
    );
    await repo.runSyncForTest();

    // Запрос чтения чужой модели, маршрутизированной в залоченное: чтений нет
    // (subscriberId обязателен - без него подписка не попадает в очередь
    // чтений incomingSyncIds).
    repo.getModel<Domain>('d1', 1);
    await repo.runSyncForTest();
    expect(other.getItemsCalls, 0);

    other.doc[kSchemaMarkerPath] = {'version': kStorageProtocolVersion};
    repo.wakeRemoteStorages();
    await repo.runSyncForTest();
    expect(other.getItemsCalls, greaterThan(0),
        reason: 'после снятия замка отложенные чтения доезжают');
  });

  test('(е) deletions of unlocked clusters go out while models are held',
      () async {
    final home = _SchemaRemote();
    final other = _SchemaRemote();
    other.doc[kSchemaMarkerPath] = {'version': kStorageProtocolVersion + 1};
    final repo = _repository({'a': home, 'b': other});
    await repo.saveModel(
      Domain(id: 'd1', title: 'D', originatorId: 'me')..storageKey = 'b',
    );
    await repo.runSyncForTest();

    // Удаление модели исправного хранилища: фильтр удалений - по-хранилищно,
    // залоченные МОДЕЛИ окно не держат.
    repo.deleteModel(User(id: 'me', name: 'me'));
    await repo.runSyncForTest();

    expect(home.deletedBatches, hasLength(1));
    expect(home.deletedBatches.last.keys, contains('me'));
    expect(other.deletedBatches, isEmpty,
        reason: 'в залоченное удаления не пишутся');
    expect(repo.outgoingChanges.map((m) => m.id), ['d1'],
        reason: 'залоченные модели остались в очереди');
    expect(repo.outgoingDeletes, isEmpty);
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

  test('C3: partial window - re-edit of a sent task arrives with tombstone',
      () async {
    // Суть фикса (S11): отправленная в частичном окне модель редактируется
    // ещё раз при живом замке - tombstone (X → Y) считается от СВЕЖЕЙ базы
    // (подтверждённое состояние окна 1) и доезжает.
    final home = _SchemaRemote();
    final other = _SchemaRemote();
    other.doc[kSchemaMarkerPath] = {'version': kStorageProtocolVersion + 1};
    final me = User(id: 'me', name: 'me')..storageKey = 'a';
    final list = TaskList(id: 'l1', title: 'L');
    me.link(to: list);
    list.link(from: me);
    final repo = _repository({'a': home, 'b': other});
    (repo.localStorage as MemoryLocalStorage).seed([me, list]);
    await repo.saveModels([Domain(id: 'd1', title: 'D', originatorId: 'me')
      ..storageKey = 'b']);
    await repo.runSyncForTest(); // d1 - hold (sendable пуст)

    // Окно 1 (частичное): задача с исполнителем X уезжает.
    final taskX = Task(
      id: 't1',
      title: 'T',
      originatorId: 'me',
      executorId: 'X',
      participantIds: ['X'],
    )..link(from: list);
    await repo.saveModel(taskX);
    await repo.runSyncForTest();
    expect(home.savedBatches, hasLength(1));
    expect(repo.outgoingChanges.map((m) => m.id), ['d1']);

    // Окно 2 (частичное): смена исполнителя X → Y. База ребейза - состояние
    // окна 1 (X), tombstone X доезжает.
    final taskY = Task(
      id: 't1',
      title: 'T',
      originatorId: 'me',
      executorId: 'Y',
      participantIds: ['Y'],
    )..link(from: list);
    await repo.saveModel(taskY);
    await repo.runSyncForTest();

    expect(home.savedBatches, hasLength(2));
    expect(home.savedDeletions.last['t1']?['participantIds'], {'X'},
        reason: 'tombstone прежнего исполнителя считается от свежей базы');
    final sent = home.savedBatches.last['t1'] as Task;
    expect(sent.executorId, 'Y');
    expect(sent.participantIds, ['Y']);
    expect(repo.outgoingChanges.map((m) => m.id), ['d1'],
        reason: 'залоченный кластер по-прежнему в очереди');
  });

  test('C4: partial window - remote change of a window-1 field rebases cleanly',
      () async {
    // Ревью #199 (а): поле, изменённое нами в окне 1 и не тронутое в окне 2,
    // поменял remote - ребейз от СВЕЖЕЙ базы (confirm окна 1) проходит без
    // конфликта: берём имя remote, правку окна 2 оставляем локально.
    final home = _SchemaRemote()..checkRegistryHead = true;
    final other = _SchemaRemote();
    other.doc[kSchemaMarkerPath] = {'version': kStorageProtocolVersion + 1};
    final repo = _repository({'a': home, 'b': other});
    await repo.saveModels([Domain(id: 'd1', title: 'D', originatorId: 'me')
      ..storageKey = 'b']);
    await repo.runSyncForTest();

    // Окно 1 (частичное): me-1 уезжает и подтверждается (base := me-1).
    await repo.saveModel(User(id: 'me', name: 'me-1'));
    await repo.runSyncForTest();
    final registryId = home.registries.keys.single;

    // Remote меняет имя (поле окна 1) поверх окна 1.
    final remoteHead = home.registries[registryId]!;
    final remoteTx = Transaction.next(
      remoteHead.lastTransaction,
      'other-session',
      'remote change of the window-1 field',
      'change',
      ['me'],
      'path',
    );
    remoteHead.addNewTransaction(remoteTx);
    home.modelsById['me'] = User(id: 'me', name: 'remote-name')
      ..registryId = registryId;

    // Окно 2 (частичное): правка ДРУГОГО поля - описания.
    await repo.saveModel(
      User.fromJson((repo.getModel<User>('me')!).toJson())
          .copyWith(description: 'x'),
    );
    await repo.runSyncForTest();

    // Ребейз без конфликта: вторая запись ушла (не откатилась).
    expect(home.savedBatches, hasLength(2));
    final sent = home.savedBatches.last['me'] as User;
    expect(sent.description, 'x', reason: 'локальная правка окна 2 сохранена');
    expect(sent.name, 'remote-name', reason: 'поле окна 1 взято у remote');
    expect(repo.outgoingChanges.map((m) => m.id), ['d1']);
    expect(repo.syncActivity.phase, isNot(SyncActivityPhase.error));
    // Локально слитое состояние, база следующего окна - оно же.
    final local = repo.getModel<User>('me')!;
    expect(local.name, 'remote-name');
    expect(local.description, 'x');
    final storage = repo.localStorage as MemoryLocalStorage;
    expect((storage.historyQueue['me'] as User?)?.name, 'remote-name');
    expect((storage.historyQueue['me'] as User?)?.description, 'x');
  });

  test('C5: partial window - insoluble merge conflict rolls back the sent model',
      () async {
    final home = _SchemaRemote()..checkRegistryHead = true;
    final other = _SchemaRemote();
    other.doc[kSchemaMarkerPath] = {'version': kStorageProtocolVersion + 1};
    final repo = _repository({'a': home, 'b': other});
    await repo.saveModels([Domain(id: 'd1', title: 'D', originatorId: 'me')
      ..storageKey = 'b']);
    await repo.runSyncForTest();

    await repo.saveModel(User(id: 'me', name: 'me-1'));
    await repo.runSyncForTest();
    final registryId = home.registries.keys.single;

    // Remote меняет ТО ЖЕ поле (имя) поверх окна 1 - в окне 2 мы тоже меняем
    // имя: неразрешимый конфликт.
    final remoteHead = home.registries[registryId]!;
    remoteHead.addNewTransaction(Transaction.next(
      remoteHead.lastTransaction,
      'other-session',
      'remote change of the same field',
      'change',
      ['me'],
      'path',
    ));
    home.modelsById['me'] = User(id: 'me', name: 'remote-name');

    var conflictLocal = <String, Model>{};
    var conflictRemote = <String, Model>{};
    final listenerId = repo.addSyncListener((_, __) {}, (local, remote) {
      conflictLocal = local;
      conflictRemote = remote;
    });
    // Слушателю конфликта нужен подписчик на модель (incomingSyncIds).
    repo.getModel<User>('me', listenerId);

    await repo.saveModel(User(id: 'me', name: 'me-2'));
    await repo.runSyncForTest();

    // Откат только отправленной: имя восстановлено, очередь - d1, слушатель
    // конфликта получил конфликт.
    expect(conflictLocal.keys, ['me']);
    expect(conflictRemote.keys, ['me']);
    expect(repo.getModel<User>('me')!.name, 'me-1',
        reason: 'правка окна 2 откатилась к базе окна 1');
    expect(repo.outgoingChanges.map((m) => m.id), ['d1']);
    expect(repo.syncActivity.phase, SyncActivityPhase.error);
    final storage = repo.localStorage as MemoryLocalStorage;
    expect((storage.historyQueue['me'] as User?)?.name, 'me-1',
        reason: 'confirm после отката делает восстановленное базой');
    // d1 и её база не тронуты откатом.
    expect(storage.historyQueue['d1']?.title, 'D');
    repo.removeSyncListener(listenerId);
  });

  test('C6: transport unavailable in a partial window defers without changes',
      () async {
    final home = _SchemaRemote();
    final other = _SchemaRemote();
    other.doc[kSchemaMarkerPath] = {'version': kStorageProtocolVersion + 1};
    final repo = _repository({'a': home, 'b': other});
    await repo.saveModels([Domain(id: 'd1', title: 'D', originatorId: 'me')
      ..storageKey = 'b']);
    await repo.runSyncForTest();

    home.throwUnavailable = const RemoteStorageUnavailable('unavailable');
    await repo.saveModel(User(id: 'me', name: 'me-1'));
    await repo.runSyncForTest();

    // Очередь и база на месте, deferred, баннер замка не потерян.
    expect(repo.outgoingChanges.map((m) => m.id).toSet(), {'d1', 'me'});
    final storage = repo.localStorage as MemoryLocalStorage;
    expect((storage.historyQueue['me'] as User?)?.name, 'me',
        reason: 'база окна - состояние ДО правки');
    expect(repo.syncActivity.phase, SyncActivityPhase.deferred);
    home.throwUnavailable = null;
    await repo.runSyncForTest();
    expect(home.savedBatches, hasLength(1));
    expect(repo.outgoingChanges.map((m) => m.id), ['d1']);
  });

  test('C7: late edit during the cycle stays queued and goes out next window',
      () async {
    // S12: правка отправленной модели между снапшотом пачки и success-path -
    // существующая гонка: слитое состояние перезаписывает строки, поздняя
    // правка остаётся в очереди объектом и уезжает следующим окном от
    // правильной базы.
    final home = _SchemaRemote();
    final other = _SchemaRemote();
    other.doc[kSchemaMarkerPath] = {'version': kStorageProtocolVersion + 1};
    final repo = _repository({'a': home, 'b': other});
    await repo.saveModels([Domain(id: 'd1', title: 'D', originatorId: 'me')
      ..storageKey = 'b']);
    await repo.runSyncForTest();

    // Пачка уходит, но ещё едет на транспорте - тест успевает дописать
    // правку той же модели.
    home.hookDuringSave = () =>
        repo.saveModel(User(id: 'me', name: 'me-late'));
    await repo.saveModel(User(id: 'me', name: 'me-1'));
    await repo.runSyncForTest();
    home.hookDuringSave = null;

    // Окно 1 подтверждено, поздняя правка осталась в очереди.
    expect(home.savedBatches, hasLength(1));
    expect((home.savedBatches.last['me'] as User).name, 'me-1');
    expect(repo.outgoingChanges.map((m) => m.id), ['d1', 'me']);
    final storage = repo.localStorage as MemoryLocalStorage;
    expect((storage.historyQueue['me'] as User?)?.name, 'me-1',
        reason: 'база - слитое/отправленное состояние окна 1, не поздняя правка');

    // Окно 2: поздняя правка уезжает от правильной базы.
    await repo.runSyncForTest();
    expect(home.savedBatches, hasLength(2));
    expect((home.savedBatches.last['me'] as User).name, 'me-late');
    expect(repo.outgoingChanges.map((m) => m.id), ['d1']);
  });

  test('C8: deletion of an unlocked model drops its window rows, held stay',
      () async {
    // S9/I8: подтверждённое удаление снимает строки окна модели; удержанные
    // модели (залоченный кластер) и их удаления не тронуты.
    final home = _SchemaRemote();
    final other = _SchemaRemote();
    other.doc[kSchemaMarkerPath] = {'version': kStorageProtocolVersion + 1};
    final repo = _repository({'a': home, 'b': other});
    await repo.saveModels([
      Domain(id: 'd1', title: 'D', originatorId: 'me')..storageKey = 'b',
      Domain(id: 'd2', title: 'D2', originatorId: 'me')..storageKey = 'a',
    ]);
    await repo.runSyncForTest();
    // d2 уехала частичным окном, d1 удержана.
    expect(home.savedBatches, hasLength(1));
    expect(repo.outgoingChanges.map((m) => m.id), ['d1']);
    final storage = repo.localStorage as MemoryLocalStorage;
    expect(storage.historyQueue.containsKey('d2'), isTrue);

    // Удаление незалоченной d2: строки окна снимаются подтверждением.
    repo.deleteModel(Domain(id: 'd2', title: 'D2', originatorId: 'me')
      ..storageKey = 'a');
    await repo.runSyncForTest();

    expect(home.deletedBatches, hasLength(1));
    expect(home.deletedBatches.last.keys, contains('d2'));
    expect(storage.historyQueue.containsKey('d2'), isFalse,
        reason: 'I8: строки окна удалённой модели сняты');
    expect(storage.historyQueue['d1']?.title, 'D',
        reason: 'база удержанной правки не тронута');
    expect(repo.outgoingDeletes, isEmpty);
    expect(repo.outgoingChanges.map((m) => m.id), ['d1']);
  });

  test('C9: me referencing a locked unsynced domain is held without map entry',
      () async {
    // Guard кросс-ссылок (шаг 57, R5/Q1): запись me с domainsIds на
    // непросинканный залоченный домен без записи в карте хранилищ была бы
    // отвергнута правилами (domainsIds/$did требует домен в дереве) - hold
    // целиком; с записью в карте - me уезжает частичным окном.
    final home = _SchemaRemote();
    final other = _SchemaRemote();
    other.doc[kSchemaMarkerPath] = {'version': kStorageProtocolVersion + 1};
    final repo = Repository(
      localStorage: MemoryLocalStorage()
        ..seed([
          User(id: 'me', name: 'me')
            ..storageKey = 'a'
            ..domainsIds.add('d1'),
        ]),
      remoteStorages: {'a': home, 'b': other},
    )..myId = 'me';
    repo.knownRemoteStorages.clear();
    repo.schemaMarkerTimeout = const Duration(milliseconds: 200);
    await repo.saveModels([Domain(id: 'd1', title: 'D', originatorId: 'me')
      ..storageKey = 'b']);
    await repo.runSyncForTest();

    // Без записи в карте: hold целиком - в 'a' не пишется ничего.
    await repo.saveModel(
      User.fromJson((repo.getModel<User>('me')!).toJson()).copyWith(name: 'me-1'),
    );
    await repo.runSyncForTest();
    expect(home.savedBatches, isEmpty,
        reason: 'guard: запись me без домена в той же пачке была бы denied');
    expect(repo.outgoingChanges.map((m) => m.id).toSet(), {'d1', 'me'});
    expect(repo.syncActivity.phase, SyncActivityPhase.idle,
        reason: 'hold - тихий исход');

    // С записью в карте: правила пропускают ссылку - me уезжает частичным
    // окном, d1 остаётся.
    final currentMe = repo.getModel<User>('me')!;
    final withMap = User.fromJson(currentMe.toJson()).copyWith(
      name: 'me-2',
      domainStorages: {...currentMe.domainStorages, 'd1': 'b'},
    );
    await repo.saveModel(withMap);
    await repo.runSyncForTest();
    expect(home.savedBatches, hasLength(1));
    expect(home.savedBatches.last.keys, contains('me'));
    expect((home.savedBatches.last['me'] as User).domainStorages['d1'], 'b');
    expect(repo.outgoingChanges.map((m) => m.id), ['d1']);
  });

  test('C11: partial window with several edits and models closes once', () async {
    // S2/R10: несколько правок одной модели и несколько моделей в пачке -
    // confirm закрывает окно один раз для всех отправленных id; реестр в
    // пачке содержит изменения только отправленных.
    final home = _SchemaRemote();
    final other = _SchemaRemote();
    other.doc[kSchemaMarkerPath] = {'version': kStorageProtocolVersion + 1};
    final repo = _repository({'a': home, 'b': other});
    await repo.saveModels([Domain(id: 'd1', title: 'D', originatorId: 'me')
      ..storageKey = 'b']);
    await repo.runSyncForTest();

    await repo.saveModel(User(id: 'me', name: 'me-1'));
    await repo.saveModel(User(id: 'me', name: 'me-2'));
    await repo.saveModel(User(id: 'p1', name: 'p1'));
    await repo.runSyncForTest();

    // Одна запись на хранилище (пачка), обе модели, реестры - только родители
    // отправленной пачки.
    expect(home.savedBatches, hasLength(1));
    final batch = home.savedBatches.last;
    expect(batch.keys, containsAll(['me', 'p1']));
    expect((batch['me'] as User).name, 'me-2',
        reason: 'последнее состояние модели в пачке');
    final registriesInBatch =
        batch.values.whereType<Registry>().toList();
    expect(registriesInBatch, hasLength(2));
    expect(registriesInBatch.map((r) => r.parentId).toSet(), {'me', 'p1'},
        reason: 'R10: реестры только родителей отправленной пачки');
    // Очередь: только залоченный кластер; база обеих отправленных - свежая.
    expect(repo.outgoingChanges.map((m) => m.id), ['d1']);
    final storage = repo.localStorage as MemoryLocalStorage;
    expect((storage.historyQueue['me'] as User?)?.name, 'me-2');
    expect((storage.historyQueue['p1'] as User?)?.name, 'p1');
    expect(storage.historyQueue['d1']?.title, 'D');
  });

  test('C13: full-window denied rollback restores only the batch (Q2/R4)',
      () async {
    // Универсальный фильтр oldItems (шаг 57): откат восстанавливает ТОЛЬКО
    // пачку. Два положительных эффекта без регресс-теста (ревью #215):
    // (а) входящая с remote модель того же окна не откатывается к дооконному
    // снимку; (б) удалённая модель не воскресает по мёртвой строке базы
    // (storeItems при cur == null идёт по ветке новой модели).
    final home = _SchemaRemote();
    final repo = _repository({'a': home});
    final storage = repo.localStorage as MemoryLocalStorage;

    // Входящая с remote X: head-строка X1 (дооконный снимок), cur X2 -
    // X в очереди не состоит.
    await storage.storeItem(User(id: 'x', name: 'x1'));
    await storage.storeItem(User(id: 'x', name: 'x2'));
    // Мёртвая строка: d записана (head-строка + cur), затем удалена.
    await storage.storeItem(User(id: 'd', name: 'd0'));
    await storage.deleteItem('d');

    // Отказ прав на полном окне (me): denied -> откат.
    home.throwOnSave = RemoteStorageWriteCollision('denied', 403);
    await repo.saveModel(User(id: 'me', name: 'me-1'));
    await repo.runSyncForTest();

    // Пачка откатана, остальные не тронуты.
    expect(repo.outgoingChanges, isEmpty,
        reason: 'me покинула очередь (откачена)');
    expect((storage.modelsMap['me'] as User).name, 'me',
        reason: 'правка me восстановлена к базе');
    expect((storage.modelsMap['x'] as User).name, 'x2',
        reason: '(а) входящая с remote не откатилась к дооконному X1');
    expect(storage.modelsMap.containsKey('d'), isFalse,
        reason: '(б) удалённая модель не воскресла по мёртвой строке');
    // Голова после clear согласована: базой X стало её pend-состояние.
    expect((storage.historyQueue['x'] as User).name, 'x2');
    expect(repo.syncActivity.phase, SyncActivityPhase.error);
  });

  test('C9b: guard hold clears stale deferred(offline) to idle', () async {
    // Расширение семантики follow-up 2 #199 на guard-ветку (9108c5a):
    // у тихого hold исхода нет - stale deferred(offline) прежнего цикла
    // гасится до idle, как в S1.
    final home = _SchemaRemote();
    final other = _SchemaRemote();
    // Замок с самого старта: 'b' залочено до первого цикла.
    other.doc[kSchemaMarkerPath] = {'version': kStorageProtocolVersion + 1};
    final repo = Repository(
      localStorage: MemoryLocalStorage()
        ..seed([
          User(id: 'me', name: 'me')
            ..storageKey = 'a'
            ..domainsIds.add('d1'),
        ]),
      remoteStorages: {'a': home, 'b': other},
    )..myId = 'me';
    repo.knownRemoteStorages.clear();
    repo.schemaMarkerTimeout = const Duration(milliseconds: 200);

    // Цикл 1: транспорт не подтвердил запись me - deferred(offline).
    home.throwUnavailable = const RemoteStorageUnavailable('offline');
    await repo.saveModel(
      User.fromJson((repo.getModel<User>('me')!).toJson()).copyWith(name: 'me-1'),
    );
    await repo.runSyncForTest();
    expect(repo.syncActivity.phase, SyncActivityPhase.deferred);
    expect(repo.outgoingChanges.map((m) => m.id), ['me']);

    // Цикл 2: d1 встаёт в очередь залоченного хранилища, me ссылается на
    // него без записи в карте - guard hold; stale deferred гасится.
    await repo.saveModels([Domain(id: 'd1', title: 'D', originatorId: 'me')
      ..storageKey = 'b']);
    home.throwUnavailable = null;
    await repo.runSyncForTest();

    expect(home.savedBatches, isEmpty,
        reason: 'guard: запись me без домена в пачке была бы denied');
    expect(repo.outgoingChanges.map((m) => m.id).toSet(), {'me', 'd1'});
    expect(repo.syncActivity.phase, SyncActivityPhase.idle,
        reason: 'stale deferred(offline) под guard hold гасится');
    expect(repo.syncBlockedCode, kSyncBlockedSchemaTooNew);
  });

  test('C14: guard reads the map of the sent instance, not the me cache (a)',
      () async {
    final home = _SchemaRemote();
    final other = _SchemaRemote();
    other.doc[kSchemaMarkerPath] = {'version': kStorageProtocolVersion + 1};
    final repo = Repository(
      localStorage: MemoryLocalStorage()
        ..seed([
          User(id: 'me', name: 'me')
            ..storageKey = 'a'
            ..domainsIds.add('d1'),
          Domain(id: 'd1', title: 'D', originatorId: 'me')..storageKey = 'b',
        ]),
      remoteStorages: {'a': home, 'b': other},
    )..myId = 'me';
    repo.knownRemoteStorages.clear();
    repo.schemaMarkerTimeout = const Duration(milliseconds: 200);

    // d1 в очереди залоченного хранилища; me с записью карты у
    // ОТПРАВЛЯЕМОГО экземпляра - частичное окно: me уезжает, d1 держится.
    await repo.saveModels([
      Domain(id: 'd1', title: 'D', originatorId: 'me')..storageKey = 'b',
      User(id: 'me', name: 'me-1')
        ..storageKey = 'a'
        ..domainsIds.add('d1')
        ..domainStorages['d1'] = 'b',
    ]);
    await repo.runSyncForTest();
    expect(home.savedBatches, hasLength(1),
        reason: 'запись в карте отправляемого экземпляра пропускает ссылку');
    expect((home.savedBatches.single['me'] as User).name, 'me-1');
    expect(repo.outgoingChanges.map((m) => m.id), ['d1']);

    // (а): правка БЕЗ записи в карте - победитель пачки без карты -
    // hold. Пачку пишет последний экземпляр id; его карта пуста,
    // ссылка на залоченный непросинканный домен не доказана.
    await repo.saveModel(
      User(id: 'me', name: 'me-2')
        ..storageKey = 'a'
        ..domainsIds.add('d1'),
    );
    await repo.runSyncForTest();
    expect(home.savedBatches, hasLength(1),
        reason: 'карта отправляемого экземпляра пуста - ссылка не доказана');
    expect(repo.outgoingChanges.map((m) => m.id).toSet(), {'d1', 'me'});

    // Победитель С записью в карте - правила пропускают ссылку, окно
    // уезжает частичным (состыковано с C9).
    await repo.saveModel(
      User(id: 'me', name: 'me-3')
        ..storageKey = 'a'
        ..domainsIds.add('d1')
        ..domainStorages['d1'] = 'b',
    );
    await repo.runSyncForTest();
    expect(home.savedBatches, hasLength(2));
    expect((home.savedBatches.last['me'] as User).name, 'me-3');
    expect(repo.outgoingChanges.map((m) => m.id), ['d1']);
  });

  test('C15: guard holds on a legacy children reference (в)', () async {
    // Легаси: домен в children (domainsIds пуст) - правило children/$chid
    // то же, что domainsIds/$did: ссылка на залоченный непросинканный
    // домен без записи карты удерживает me.
    final home = _SchemaRemote();
    final other = _SchemaRemote();
    other.doc[kSchemaMarkerPath] = {'version': kStorageProtocolVersion + 1};
    final repo = Repository(
      localStorage: MemoryLocalStorage()
        ..seed([
          User(id: 'me', name: 'me')..storageKey = 'a',
          Domain(id: 'd1', title: 'D', originatorId: 'me')..storageKey = 'b',
        ]),
      remoteStorages: {'a': home, 'b': other},
    )..myId = 'me';
    repo.knownRemoteStorages.clear();
    repo.schemaMarkerTimeout = const Duration(milliseconds: 200);

    await repo.saveModels([
      Domain(id: 'd1', title: 'D', originatorId: 'me')..storageKey = 'b',
      User(id: 'me', name: 'me-1')
        ..storageKey = 'a'
        ..children['d1'] = 'Domain',
    ]);
    await repo.runSyncForTest();
    expect(home.savedBatches, isEmpty,
        reason: 'легаси-ссылка на залоченный непросинканный домен - hold');
    expect(repo.outgoingChanges.map((m) => m.id).toSet(), {'d1', 'me'});
  });

  test('C16: guard checks the domain route outside the queue (г, R8)',
      () async {
    final home = _SchemaRemote();
    final other = _SchemaRemote();
    other.doc[kSchemaMarkerPath] = {'version': kStorageProtocolVersion + 1};
    final repo = Repository(
      localStorage: MemoryLocalStorage()
        ..seed([
          User(id: 'me', name: 'me')
            ..storageKey = 'a'
            ..domainsIds.add('d1'),
          Domain(id: 'd1', title: 'D', originatorId: 'me')..storageKey = 'b',
        ]),
      remoteStorages: {'a': home, 'b': other},
    )..myId = 'me';
    repo.knownRemoteStorages.clear();
    repo.schemaMarkerTimeout = const Duration(milliseconds: 200);

    // R8: после перезапуска под замком d1 в очереди НЕТ (очередь в
    // памяти), но маршрут d1 залочен - me удерживается независимо от
    // очереди: его запись без домена получила бы denied-откат.
    await repo.saveModel(
      User(id: 'me', name: 'me-1')
        ..storageKey = 'a'
        ..domainsIds.add('d1'),
    );
    await repo.runSyncForTest();
    expect(home.savedBatches, isEmpty,
        reason: 'маршрут d1 залочен - me удержан независимо от очереди');
    expect(repo.outgoingChanges.map((m) => m.id), ['me']);

    // Замок снят (перечитывание - по событию wake): me уезжает.
    other.doc[kSchemaMarkerPath] = {'version': kStorageProtocolVersion};
    repo.wakeRemoteStorages();
    await repo.runSyncForTest();
    expect(home.savedBatches, hasLength(1));
    expect(repo.outgoingChanges, isEmpty);
  });

  test('C17: unknown domain holds only under a locked window (б)', () async {
    // dX нет ни локально, ни в очереди. При замке в очереди ссылка me не
    // доказуема - hold; в разблокированном полном окне - штатный переход
    // «домен ещё доезжает»: hold без дела задерживал бы правки профиля
    // на каждом свежем устройстве.
    final home = _SchemaRemote();
    final other = _SchemaRemote();
    other.doc[kSchemaMarkerPath] = {'version': kStorageProtocolVersion + 1};
    final repo = Repository(
      localStorage: MemoryLocalStorage()
        ..seed([
          User(id: 'me', name: 'me')
            ..storageKey = 'a'
            ..domainsIds.add('dX'),
          Domain(id: 'd1', title: 'D', originatorId: 'me')..storageKey = 'b',
        ]),
      remoteStorages: {'a': home, 'b': other},
    )..myId = 'me';
    repo.knownRemoteStorages.clear();
    repo.schemaMarkerTimeout = const Duration(milliseconds: 200);

    // d1 (замок) в очереди + правка me со ссылкой на неизвестный dX.
    await repo.saveModels([
      Domain(id: 'd1', title: 'D', originatorId: 'me')..storageKey = 'b',
      User(id: 'me', name: 'me-1')
        ..storageKey = 'a'
        ..domainsIds.add('dX'),
    ]);
    await repo.runSyncForTest();
    expect(home.savedBatches, isEmpty,
        reason: 'ссылка на неизвестный домен при замке в очереди - hold');
    expect(repo.outgoingChanges.map((m) => m.id).toSet(), {'d1', 'me'});

    // Замок снят: полное окно уезжает, dX никуда не делся.
    other.doc[kSchemaMarkerPath] = {'version': kStorageProtocolVersion};
    repo.wakeRemoteStorages();
    await repo.runSyncForTest();
    expect(home.savedBatches, hasLength(1));
    expect(repo.outgoingChanges, isEmpty);
  });

  test('C18: success supplements the sent state for ids outside localUpdates '
      '(I5/R6)', () async {
    // Ревью 5.4 #215, п. 1: local-only модели пачки в раунде ребейза не
    // входят в localUpdates (уходят на сервер через remoteUpdates), их
    // storeItems на success-path не перезаписывает. Поздняя правка во
    // время сетевого await оставалась бы в pend и confirm унёс бы её в
    // базу ребейза как «подтверждённую» - следующее окно ребейзилось бы
    // от неотправленного состояния (ложные конфликты, потеря правок).
    final home = _SchemaRemote()..checkRegistryHead = true;
    final other = _SchemaRemote();
    other.doc[kSchemaMarkerPath] = {'version': kStorageProtocolVersion + 1};
    final repo = _repository({'a': home, 'b': other});
    await repo.saveModels([Domain(id: 'd1', title: 'D', originatorId: 'me')
      ..storageKey = 'b']);
    await repo.runSyncForTest();

    // Окно 1: me-1 уезжает и подтверждается (base := me-1).
    await repo.saveModel(User(id: 'me', name: 'me-1'));
    await repo.runSyncForTest();
    final registryId = home.registries.keys.single;

    // Remote меняет имя me поверх окна 1 - в окне 2 будет коллизия.
    final remoteHead = home.registries[registryId]!;
    remoteHead.addNewTransaction(Transaction.next(
      remoteHead.lastTransaction,
      'other-session',
      'remote change of the window-1 field',
      'change',
      ['me'],
      'path',
    ));
    home.modelsById['me'] = User(id: 'me', name: 'remote-name')
      ..registryId = registryId;

    // Окно 2: правка me (конфликт -> ребейз) и local-only правка u2.
    await repo.saveModel(User(id: 'u2', name: 'u2-sent')..storageKey = 'a');
    await repo.saveModel(
      User.fromJson((repo.getModel<User>('me')!).toJson())
          .copyWith(description: 'x'),
    );

    // Поздняя правка u2 во время сетевого await (S12): pend/cur = u2-late.
    home.hookDuringSave = () =>
        repo.saveModel(User(id: 'u2', name: 'u2-late')..storageKey = 'a');
    await repo.runSyncForTest();
    home.hookDuringSave = null;

    // Ребейз me прошёл (вторая запись ушла); u2 ушла local-only - в
    // localUpdates её нет, дописана отправленным состоянием (I5/R6).
    expect(home.savedBatches.last['me'], isNotNull,
        reason: 'коллизия разрешена ребейзом, пачка ушла');
    final storage = repo.localStorage as MemoryLocalStorage;
    expect((storage.historyQueue['u2'] as User?)?.name, 'u2-sent',
        reason: 'база ребейза u2 - отправленное состояние, не поздняя правка');
    expect(repo.getModel<User>('u2')!.name, 'u2-sent',
        reason: 'cur - подтверждённое состояние; правка живёт в очереди');
    expect(repo.outgoingChanges.map((m) => m.id), contains('u2'),
        reason: 'поздняя правка осталась в очереди');
    expect(repo.outgoingChanges.map((m) => m.id), isNot(contains('me')));

    // Следующее окно: поздняя правка уезжает от правильной базы.
    await repo.runSyncForTest();
    expect((home.modelsById['u2'] as User).name, 'u2-late');
    expect((storage.historyQueue['u2'] as User?)?.name, 'u2-late',
        reason: 'после подтверждения u2-late стала базой');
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

  test('(а) live registry watch is dropped when the storage turns locked',
      () async {
    final home = _SchemaRemote();
    final other = _SchemaRemote();
    other.doc[kSchemaMarkerPath] = {'version': kStorageProtocolVersion};
    final local = MemoryLocalStorage()
      ..seed([
        User(id: 'me', name: 'me')
          ..storageKey = 'a'
          ..domainsIds.add('d1'),
        Domain(id: 'd1', title: 'D', originatorId: 'me')
          ..storageKey = 'b'
          ..registryId = 'reg-d1',
      ]);
    await local.storeItems({
      'reg-d1': Registry(
        id: 'reg-d1',
        parentId: 'd1',
        transactions: {
          0: Transaction.zero('me', 'genesis', 'create', ['d1'], 'Domain'),
        },
      ),
    });
    final repo = Repository(
      localStorage: local,
      remoteStorages: {'a': home, 'b': other},
    )..myId = 'me';
    repo.knownRemoteStorages.clear();
    repo.schemaMarkerTimeout = const Duration(milliseconds: 200);

    // Подписка жива ДО замка.
    other.watchController = StreamController<RegistryChangeEvent>();
    await repo.updateRegistryWatches();
    expect(other.watchCalls.last, contains('reg-d1'));
    expect(other.watchController!.hasListener, isTrue);

    // Маркер «слишком новый»: переход в locked снимает ЖИВУЮ подписку.
    other.doc[kSchemaMarkerPath] = {'version': kStorageProtocolVersion + 1};
    repo.wakeRemoteStorages();
    await repo.runSyncForTest();
    await Future<void>.delayed(Duration.zero); // cancel доезжает микрозадачей
    expect(other.watchController!.hasListener, isFalse,
        reason: 'переход в locked снял действующую подписку');
    expect(repo.syncBlockedCode, kSyncBlockedSchemaTooNew);

    // Пока залочено - updateRegistryWatches подписку не переустанавливает.
    await repo.updateRegistryWatches();
    expect(other.watchCalls, hasLength(1),
        reason: 'залоченное хранилище не подписывается заново');
  });

  test('(б) registry reconcile skips a locked storage, works after unlock',
      () async {
    final home = _SchemaRemote();
    final other = _SchemaRemote();
    final local = MemoryLocalStorage()
      ..seed([
        User(id: 'me', name: 'me')
          ..storageKey = 'a'
          ..domainsIds.add('d1'),
        Domain(id: 'd1', title: 'D', originatorId: 'me')
          ..storageKey = 'b'
          ..registryId = 'reg-d1',
      ]);
    final registry = Registry(
      id: 'reg-d1',
      parentId: 'd1',
      transactions: {
        0: Transaction.zero('me', 'genesis', 'create', ['d1'], 'Domain'),
      },
    );
    await local.storeItems({'reg-d1': registry});
    other.doc[kSchemaMarkerPath] = {'version': kStorageProtocolVersion + 1};
    final repo = Repository(
      localStorage: local,
      remoteStorages: {'a': home, 'b': other},
    )..myId = 'me';
    repo.knownRemoteStorages.clear();
    repo.schemaMarkerTimeout = const Duration(milliseconds: 200);
    // Голова сервера равна локальной: сверка совместимого хранилища читает
    // реестр и ничего не сбрасывает (red/green-опора для первой фазы).
    other.readRegistryResult = registry;

    // Сверка при залоченном 'b': реестр d1 не читается и не сбрасывается.
    repo.requestRegistryReconcile();
    await repo.runSyncForTest();
    expect(repo.reconcilePendingForTest, isFalse,
        reason: 'сверка выполнена, а не отложена');
    expect(other.readRegistryCalls, 0,
        reason: 'реестр залоченного хранилища не сверяется');
    expect(local.registriesMap['reg-d1'], isNotNull,
        reason: 'локальная голова не сброшена');

    // Маркер совместим: реестр 'b' сверяется, локальная голова на месте.
    other.doc[kSchemaMarkerPath] = {'version': kStorageProtocolVersion};
    repo.wakeRemoteStorages();
    await repo.runSyncForTest();
    expect(other.readRegistryCalls, greaterThan(0),
        reason: 'после снятия замка реестр сверяется (тест ловит пропуск)');
    expect(local.registriesMap['reg-d1'], isNotNull);
  });

  test('(в) deletion of a locked cluster is held: not sent, not applied',
      () async {
    final home = _SchemaRemote();
    final other = _SchemaRemote();
    other.doc[kSchemaMarkerPath] = {'version': kStorageProtocolVersion + 1};
    final local = MemoryLocalStorage()
      ..seed([
        User(id: 'me', name: 'me')..storageKey = 'a',
        Domain(id: 'd1', title: 'D', originatorId: 'me')..storageKey = 'b',
      ]);
    final repo = Repository(
      localStorage: local,
      remoteStorages: {'a': home, 'b': other},
    )..myId = 'me';
    repo.knownRemoteStorages.clear();
    repo.schemaMarkerTimeout = const Duration(milliseconds: 200);

    // Правка залоченного кластера, затем удаление той же модели.
    await repo.saveModel(
      Domain(id: 'd1', title: 'D2', originatorId: 'me')..storageKey = 'b',
    );
    await repo.runSyncForTest();
    repo.deleteModel(
      Domain(id: 'd1', title: 'D2', originatorId: 'me')..storageKey = 'b',
    );
    await repo.runSyncForTest();

    // Не уехало и локально не применено: модель жива и в очереди.
    expect(other.deletedBatches, isEmpty);
    expect(other.savedBatches, isEmpty);
    expect(local.getItem(id: 'd1'), isNotNull,
        reason: 'залоченное удаление локально не применяется');
    expect(repo.outgoingDeletes.map((m) => m.id), ['d1']);
    expect(repo.pendingChangeIds, contains('d1'));
    expect(repo.syncBlockedCode, kSyncBlockedSchemaTooNew);

    // Маркер вернулся: удаление уезжает и после подтверждения применяется
    // локально (локальная строка стирается только подтверждением).
    other.doc[kSchemaMarkerPath] = {'version': kStorageProtocolVersion};
    repo.wakeRemoteStorages();
    await repo.runSyncForTest();
    expect(other.deletedBatches, isNotEmpty);
    expect(other.deletedBatches.last.keys, contains('d1'));
    expect(local.getItem(id: 'd1'), isNull);
    expect(repo.outgoingDeletes, isEmpty);
    expect(repo.syncBlockedCode, isNull);
  });

  test('(д) markers are re-read after a rollback', () async {
    final remote = _SchemaRemote();
    final repo = _repository({'a': remote});
    await repo.saveModel(User(id: 'me', name: 'me-1'));
    await repo.runSyncForTest();
    expect(remote.markerReads, 1);
    expect(remote.savedBatches, hasLength(1));

    // Транспорт «хранит» отправленный реестр: отказ прав классифицируется
    // как «головы равны - отказ с откатом» (denied), а не как расхождение
    // голов (staleLocal - сверка без отката и без перечитывания маркера).
    final sentRegistries =
        remote.savedBatches.first.values.whereType<Registry>().toList();
    expect(sentRegistries, isNotEmpty,
        reason: 'пачка контейнера несёт свой реестр');
    remote.readRegistryResult = sentRegistries.first;

    // Отказ прав при равных головах - «отказ с откатом»: правка снята с
    // очереди, локально модель откатана к последнему подтверждённому
    // состоянию (семантика отказа прав, не потеря данных).
    remote.throwOnSave = RemoteStorageWriteCollision('denied', 403);
    await repo.saveModel(User(id: 'me', name: 'me-2'));
    await repo.runSyncForTest();
    expect(repo.outgoingChanges, isEmpty);
    expect((repo.getModel<User>('me'))?.name, 'me-1');
    expect(remote.savedBatches, hasLength(1));

    // Ветка отката сбрасывает состояния замка: ближайший цикл ПЕРЕЧИТЫВАЕТ
    // маркер (симптом «сохранилось, но не видно» - повод сверить версию).
    remote.throwOnSave = null;
    await repo.runSyncForTest();
    expect(remote.markerReads, 2, reason: 'маркер перечитан после отката');
    expect(repo.outgoingChanges, isEmpty);
  });

  test('(г) non-model writers honor isStorageSchemaLocked', () async {
    final remote = _SchemaRemote();
    remote.doc[kSchemaMarkerPath] = {'version': kStorageProtocolVersion + 1};
    final repo = _repository({'a': remote});
    await repo.saveModel(User(id: 'me', name: 'me-1'));
    await repo.runSyncForTest();
    expect(repo.syncBlockedCode, kSyncBlockedSchemaTooNew);

    // Залочено: ни интенты, ни грубые правила в хранилище не пишутся,
    // хотя события до писателей дошли (запись - вне очереди синка).
    PushIntentPublisher(repo);
    Task makeTask(String id) => Task(
          id: id,
          title: 'Хлеб',
          executorId: 'wife',
          originatorId: 'me',
        )..parents['d1'] = 'Domain';
    repo.outgoingSyncListeners.values.first.call([makeTask('t1')]);
    await Future<void>.delayed(Duration.zero);
    await NotificationRules().publishCoarseRules(repo);
    expect(remote.doc.keys.where((k) => k.startsWith('push_intents/')), isEmpty);
    expect(remote.doc.containsKey('notification_rules/me'), isFalse);

    // Совместимо: те же писатели пишут.
    remote.doc[kSchemaMarkerPath] = {'version': kStorageProtocolVersion};
    repo.wakeRemoteStorages();
    await repo.runSyncForTest();
    // Новая задача: диф писателя публикует назначение один раз на смену
    // исполнителя - та же модель после замка повторный интент не создаст.
    repo.outgoingSyncListeners.values.first.call([makeTask('t2')]);
    await Future<void>.delayed(Duration.zero);
    await NotificationRules().publishCoarseRules(repo);
    expect(remote.doc.keys.where((k) => k.startsWith('push_intents/')),
        hasLength(1));
    expect(remote.doc.containsKey('notification_rules/me'), isTrue);
  });

  test('(е) invitation raw writers honor isStorageSchemaLocked (#210)',
      () async {
    final remote = _SchemaRemote();
    remote.doc[kSchemaMarkerPath] = {'version': kStorageProtocolVersion + 1};
    final repo = _repository({'a': remote});
    // Контакт знакомства пишется Model.linkTo - через синглтон.
    Repository.instance = repo;
    await repo.saveModel(User(id: 'me', name: 'me-1'));
    await repo.runSyncForTest();
    expect(repo.syncBlockedCode, kSyncBlockedSchemaTooNew);

    final service = InvitationService(repo);

    // Залочено: знакомство не пишется (_putInvitationAtPath), исход
    // отправки честный - подтверждённых хранилищ нет (у raw-записи очереди
    // с повтором нет, «не отправлено» - окончательный исход до снятия
    // замка).
    final send = await service.sendAcquaintanceInvitation(
      initiatorId: 'initiator1',
      initiatorName: 'Инициатор',
      storageKey: 'a',
      storageInstance: 'closers-cd24f',
    );
    expect(send.sent, isFalse);
    expect(
      remote.doc.keys.where((k) => k.startsWith('invitations/')),
      isEmpty,
      reason: 'залочено: инбокс знакомства не пишется',
    );

    // Залочено: отзыв предложения не пишет ни статус дочерним путём
    // (_putInvitationChild), ни записи индекса (_deleteIndexEntries).
    final proposal = Invitation(
      id: 'invX',
      originatorId: 'me',
      inviteeId: 'other',
      invitationType: InvitationType.domainJoin,
      status: InvitationStatus.pending,
      domainId: 'dom1',
      title: 'Дом',
      storageKey: 'a',
    );
    expect(await service.withdrawDomainProposal(proposal), isTrue);
    expect(
      remote.doc.keys.where((k) => k.startsWith('invitations/')),
      isEmpty,
      reason: 'залочено: статус и индекс предложения не пишутся',
    );

    // Замок снят: те же писатели пишут (и saveRaw, и saveRawChild).
    remote.doc[kSchemaMarkerPath] = {'version': kStorageProtocolVersion};
    repo.wakeRemoteStorages();
    await repo.runSyncForTest();
    final send2 = await service.sendAcquaintanceInvitation(
      initiatorId: 'initiator2',
      initiatorName: 'Второй',
      storageKey: 'a',
      storageInstance: 'closers-cd24f',
    );
    expect(send2.sent, isTrue);
    expect(
      remote.doc.keys
          .where((k) => k.startsWith('invitations/by-user/initiator2/')),
      hasLength(1),
    );
    final proposal2 = Invitation(
      id: 'invY',
      originatorId: 'me',
      inviteeId: 'other2',
      invitationType: InvitationType.domainJoin,
      status: InvitationStatus.pending,
      domainId: 'dom1',
      title: 'Дом',
      storageKey: 'a',
    );
    expect(await service.withdrawDomainProposal(proposal2), isTrue);
    expect(remote.doc['invitations/invY/status'], 'canceled');
  });
}
