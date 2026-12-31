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
// запись, подписки). Окно записи при залоченном кластере удерживается
// ЦЕЛИКОМ: голова очереди истории однодорожечная, частичная отправка
// замораживала бы базу ребейза и ОТПРАВЛЕННЫХ моделей (ложные конфликты,
// потерянные tombstones). Удаления и не-модели фильтруются по-хранилищно.
// Маркер вернулся вниз - окно уезжает само, правки не теряются. Без
// маркера - легаси: пишем как сегодня, маркер поднимается лениво (раз за
// сессию).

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

  /// Страж «сети нет»: предыдущий цикл заканчивается deferred(offline) -
  /// материал для stale-activity под hold (ревью #199, follow-up 2).
  RemoteStorageUnavailable? throwUnavailable;
  int markerReads = 0;
  int markerWrites = 0;
  int getItemsCalls = 0;
  final List<List<String>> watchCalls = [];
  final List<Map<String, dynamic>> savedBatches = [];
  final List<Map<String, Map<String, Set<String>>>> savedDeletions = [];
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
    return {};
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
  Future<Map<String, Registry>> readRegistries({
    List<String>? ids,
    List<(String id, int? count)>? idsCounts,
    int count = 1,
  }) async {
    // Пакетное чтение голов (путь коллизии записи): тот же консервированный
    // ответ на каждый запрошенный id - головы равны локальным.
    readRegistryCalls++;
    final result = readRegistryResult;
    if (result == null) return {};
    final requested = [
      ...?ids,
      for (final (id, _) in idsCounts ?? const <(String, int?)>[]) id,
    ];
    if (requested.isEmpty) return {};
    return {for (final id in requested) id: result};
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

  test('too-new marker: the whole outgoing window is held', () async {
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

    // Окно удерживается ЦЕЛИКОМ (минимальный фикс ревью #199): правка в
    // исправное 'a' тоже ждёт - частичная отправка замораживала бы базу
    // ребейза отправленных моделей.
    await repo.saveModel(User(id: 'me', name: 'me-1'));
    await repo.runSyncForTest();
    expect(home.savedBatches, isEmpty);
    expect(repo.outgoingChanges.map((m) => m.id), ['d1', 'me']);
    expect(repo.syncBlockedCode, kSyncBlockedSchemaTooNew);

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

  test('rollback while a locked cluster is queued does not touch its edits',
      () async {
    // (в) ревью #199: с hold'ом окна залоченный сосед не попадает в пачку -
    // отказ прав исправного хранилища не откатывает и не теряет его правки.
    final home = _SchemaRemote();
    final other = _SchemaRemote()
      ..doc[kSchemaMarkerPath] = {'version': kStorageProtocolVersion + 1};
    final repo = _repository({'a': home, 'b': other});
    await repo.saveModel(
      Domain(id: 'd1', title: 'D', originatorId: 'me')..storageKey = 'b',
    );
    await repo.runSyncForTest();

    // Отказ прав на исправном 'a' (правки 'me'): ветка hold - в пачку не
    // попадает ничего, отката нет.
    home.throwOnSave = RemoteStorageWriteCollision('denied', 403);
    await repo.saveModel(User(id: 'me', name: 'me-1'));
    await repo.runSyncForTest();

    expect(home.savedBatches, isEmpty,
        reason: 'окно удержано - до транспорта запись не дошла');
    expect(repo.outgoingChanges.map((m) => m.id), ['d1', 'me']);
    expect(repo.syncActivity.phase, SyncActivityPhase.idle,
        reason: 'hold - тихий исход, не error(rollback)');
    // Правка залоченного кластера жива.
    expect((repo.getModel<Domain>('d1'))?.title, 'D');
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
