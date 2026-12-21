import 'package:flutter/services.dart' show Uint8List;

import 'package:kinnee/local_storage/local_storage.dart';
import 'package:kinnee/notifications/push_intent_publisher.dart';
import 'package:kinnee/remote_storage/remote_storage.dart';
import 'package:kinnee/repository/repository.dart';
import 'package:flutter_test/flutter_test.dart';

// # Регресс: события исходящего синка и push-интенты после коллизии/ребейза.
//
// Находка A3 (ферма 20.12, reports/02-farm-acquaintance.md): push_intents
// пуст даже для задач; гипотеза - модели, подтвержденные синком через
// ребейз (_classifyCollision -> _rebaseTransaction), не порождают
// sync-событий PushIntentPublisher.
//
// В отличие от test/push_intent_publisher_test.dart (там слушатель
// подставляется вызовом напрямую - сверка "сам с собой"), здесь пачка
// проходит РЕАЛЬНЫЙ конвейер: saveModel -> очередь -> runSyncForTest() ->
// коллизия голов -> перечитывание -> ребейз -> подтверждение сервером ->
// _doDelayedSync вызывает исходящих слушателей -> PushIntentPublisher
// пишет интент через saveRaw в транспорт. Хотя бы одна проверка каждого
// теста идет по этому пути (утверждение по remote.saved/lastModels), чтобы
// инверсия не позеленела.

/// Мок по образцу test/repository_test.dart. Отличия:
/// - getItems возвращает сохраненные модели (родитель задачи для кластера
///   синка и для ancestorIdOf публикатора);
/// - очередь истории читается НЕразрушающе, чистится clearHistoryQueueHead -
///   как в IsarStorage (грабли рассинхрона семантики, e2e acquaintance);
/// - getRegistry по parentId ищет по всем реестрам (контейнер - не только User).
class MockLocalStorage extends LocalStorage {
  Map<String, Model> lastModels = {};
  Map<String, Registry> lastRegistries = {};
  Map<String, dynamic> get lastItems => {...lastModels, ...lastRegistries};
  Map<String, Model> oldModels = {};
  int clearHistoryQueueHeadCallCount = 0;
  int deleteItemCallCount = 0;

  @override
  Future<void> deleteItem(String id) async {
    deleteItemCallCount++;
  }

  @override
  Uint8List? getImage(String id) => null;

  /// saveModel пишет через storeItem - без переопределения правка не
  /// попадает в хранилище и очередь истории (base - no-op).
  @override
  Future<void> storeItem(dynamic item) async {
    await storeItems({item.id as String: item});
  }

  @override
  Future<int> storeItems(Map<String, dynamic> items) async {
    for (final item in items.values) {
      if (item is Model) {
        if (lastModels.containsKey(item.id)) {
          oldModels[item.id] = models[item.type]!(
            lastModels[item.id]!.toJson(),
          );
        }
        lastModels[item.id] = item;
      }
      if (item is Registry) {
        if (lastRegistries.containsKey(item.id)) {
          lastRegistries[item.id!]?.transactions.addAll(item.transactions);
        } else {
          lastRegistries[item.id!] = item;
        }
      }
    }
    return items.length;
  }

  @override
  String? getUserId() {
    return 'me';
  }

  @override
  dynamic getItem({required String id}) {
    if (id == 'me') return User(id: 'me', name: 'me');
    return lastModels[id];
  }

  /// Как Isar: свежий экземпляр на каждое чтение.
  @override
  Map<String, T> getItems<T>(List<String> ids) {
    final items = <String, T>{};
    for (final id in ids) {
      final item = getItem(id: id);
      if (item is T && id != 'me') items[id] = item;
    }
    return items;
  }

  @override
  Registry? getRegistry({String? id, String? parentId, int count = 5}) {
    if (id != null) return lastRegistries[id];
    if (parentId != null) {
      for (final registry in lastRegistries.values) {
        if (registry.parentId == parentId) return registry;
      }
    }
    return null;
  }

  /// Неразрушающее чтение головы очереди истории: состояние моделей ДО
  /// окна синхронизации - база ребейза. Чистится [clearHistoryQueueHead]
  /// после подтверждения сервером - при отложенном цикле база выживает.
  @override
  Map<String, dynamic> getNextItemsFromHistoryQueue() {
    return {...oldModels};
  }

  @override
  void clearHistoryQueueHead() {
    oldModels.clear();
    clearHistoryQueueHeadCallCount++;
  }
}

/// MockRemoteStorage (append-only головы реестров, внешние изменения) +
/// запись push_intents через saveRaw - реальный путь публикации интентов.
class FakeRemoteStorage extends RemoteStorage {
  Map<String, Model> lastModels = {};
  Map<String, Registry> lastRegistries = {};
  Map<String, dynamic> get lastItems => {...lastModels, ...lastRegistries};

  /// path -> json записей saveRaw (`push_intents/<uuid>` -> `{...}`).
  final savedRaw = <String, Map<String, dynamic>>{};

  /// Попытки saveItems - доказательство коллизии (2 попытки) или отказа.
  int saveItemsCalls = 0;

  /// getItems бросает - отказ чтения базы ребейза (defer).
  bool failModelReads = false;

  /// saveItems бросает WriteCollision при равных головах - отказ по правам.
  bool deny = false;

  @override
  void goOnline() {}

  @override
  Future<int> saveItems(
    Map<String, dynamic> items, {
    Map<String, Map<String, Set<String>>> deletions = const {},
  }) async {
    saveItemsCalls++;
    if (deny) throw RemoteStorageWriteCollision('access denied', 403);
    // Обратный порядок: реестр проверяется первым. Замечание: на ПРОВАЛЬНОЙ
    // попытке модели, стоящие в map перед реестром, уже «сохраняются» в фейк
    // (бросок останавливает цикл на реестре) - безвредно: финальная слитая
    // запись перезаписывает lastModels, asserts смотрят итог.
    for (final item in items.values.toList().reversed) {
      if (item is Registry) {
        if ((item.lastTransactionIndex ?? -1) <=
            (lastRegistries[item.id]?.lastTransactionIndex ?? -1)) {
          throw RemoteStorageWriteCollision('message', -1);
        }
        if (lastRegistries.containsKey(item.id)) {
          lastRegistries[item.id!]?.transactions.addAll(item.transactions);
        } else {
          lastRegistries[item.id!] = item.copyWith();
        }
      }
      if (item is Model) {
        lastModels[item.id] = models[item.type]!(item.toJson());
      }
    }
    return items.length;
  }

  @override
  Future<Map<String, Registry>> readRegistries({
    List<String>? ids,
    List<(String id, int? count)>? idsCounts,
    int count = 1,
  }) async {
    if (ids != null) {
      return Map.fromEntries(
        lastRegistries.entries
            .where((e) => ids.contains(e.key))
            .map((e) => MapEntry(e.key, e.value.copyWith())),
      );
    }
    if (idsCounts != null) {
      return Map.fromEntries(
        idsCounts.map(
          (rec) => MapEntry(
            lastRegistries[rec.$1]!.id!,
            lastRegistries[rec.$1]!.copyWith(),
          ),
        ),
      );
    }
    return {};
  }

  @override
  Future<Map<String, Model>> getItems(List ids) async {
    if (failModelReads) {
      throw Exception('model reads unavailable (test)');
    }
    return Map.fromEntries(
      lastModels.entries
          .where((e) => ids.contains(e.key))
          .map((e) => MapEntry(e.key, models[e.value.type]!(e.value.toJson()))),
    );
  }

  @override
  Future<bool> saveRaw(
    String path,
    Map<String, dynamic> json, {
    bool merge = false,
  }) async {
    savedRaw[path] = json;
    return true;
  }

  /// Вторая сторона двигает реестр [registryId] и меняет модели [items].
  void externalChange(String registryId, Map<String, Model> items) {
    final registry = lastRegistries[registryId]!;
    registry.addNewTransaction(
      Transaction.next(
        registry.lastTransaction,
        'other',
        'changeDetails',
        'changeType',
        items.keys.toList(),
        'path',
      ),
    );
    for (final entry in items.entries) {
      lastModels[entry.key] = models[entry.value.type]!(
        entry.value.toJson(),
      );
    }
  }
}

Repository _repo(
  MockLocalStorage storage,
  FakeRemoteStorage remote,
) {
  final r = Repository(localStorage: storage, remoteStorages: {'rs': remote});
  r.me = User(id: 'me', name: 'me');
  return r;
}

/// Базовый синк: пользователь + домен + задача (головы совпадают с remote).
Future<(Repository, Domain, Task)> _syncBaseline(
  MockLocalStorage storage,
  FakeRemoteStorage remote,
) async {
  final r = _repo(storage, remote);
  final domain = Domain(id: 'd1', title: 'Domain 1', originatorId: 'me');
  final task = Task(id: 't1', title: 'Хлеб', originatorId: 'me');
  task.link(from: domain);
  domain.link(to: task);
  r.me.domainsIds.add('d1');
  await r.saveModels([r.me, domain], null, true);
  await r.saveModel(task, null, true);
  return (r, domain, task);
}

/// Fire-and-forget publishIntent: даем microtask'ам saveRaw доехать.
Future<void> _pump() async {
  for (var i = 0; i < 5; i++) {
    await Future<void>.delayed(Duration.zero);
  }
}

Map<String, Map<String, dynamic>> _intents(FakeRemoteStorage remote) {
  return Map.fromEntries(
    remote.savedRaw.entries.where((e) => e.key.startsWith('push_intents/')),
  );
}

void main() {
  group('Push intents after collision rebase (real sync path)', () {
    test('rebase-confirmed task fires outgoing sync and publishes intent', () async {
      final storage = MockLocalStorage();
      final remote = FakeRemoteStorage();
      final (r, domain, task) = await _syncBaseline(storage, remote);
      final publisher = PushIntentPublisher(r);
      addTearDown(publisher.dispose);
      final outgoing = <List<Model>>[];
      r.addOutgoingSyncListener(outgoing.add);

      // Вторая сторона двигает реестр домена и меняет ЧУЖОЕ поле (title):
      // локальная правка исполнителя ребейзится, а не отвергается.
      remote.externalChange(
        domain.registryId,
        {'t1': task.copyWith(title: 'Remote edit')},
      );

      // Локально назначаем исполнителя - пачка в очереди.
      final queued = task.copyWith(executorId: 'wife');
      await r.saveModel(queued, null);
      expect(r.outgoingChanges, hasLength(1));

      // Реальный цикл: коллизия голов -> ребейз -> подтверждение сервером.
      await r.runSyncForTest();

      // Коллизия реально случилась и ребейз сошелся: две попытки записи,
      // remote хранит СЛИЯННУЮ модель (чужой title + локальный executor).
      expect(remote.saveItemsCalls, greaterThanOrEqualTo(2));
      final merged = remote.lastModels['t1'] as Task;
      expect(merged.title, 'Remote edit');
      expect(merged.executorId, 'wife');

      // События исходящего синка для ребейз-подтвержденной модели есть.
      expect(outgoing, hasLength(1));
      expect(outgoing.last.map((m) => m.id), contains('t1'));

      // Реальный путь публикации: интент task_assigned записан в транспорт.
      await _pump();
      final intents = _intents(remote);
      expect(intents, hasLength(1));
      expect(intents.values.single['kind'], 'task_assigned');
      expect(intents.values.single['targetUid'], 'wife');
      expect(intents.values.single['data']['modelId'], 't1');
      expect(intents.values.single['data']['actorId'], 'me');
    });

    test('deferred rebase stays queued and publishes after the next cycle', () async {
      final storage = MockLocalStorage();
      final remote = FakeRemoteStorage();
      final (r, domain, task) = await _syncBaseline(storage, remote);
      final publisher = PushIntentPublisher(r);
      addTearDown(publisher.dispose);
      final outgoing = <List<Model>>[];
      r.addOutgoingSyncListener(outgoing.add);

      remote.externalChange(
        domain.registryId,
        {'t1': task.copyWith(title: 'Remote edit')},
      );
      await r.saveModel(task.copyWith(executorId: 'wife'), null);

      // Первый цикл: база ребейза не читается - пачка отложена, интентов нет.
      remote.failModelReads = true;
      await r.runSyncForTest();
      expect(r.outgoingChanges, hasLength(1)); // пачка осталась в очереди
      await _pump();
      expect(_intents(remote), isEmpty);
      expect(outgoing, isEmpty);

      // Второй цикл: чтение восстановлено - ребейз, подтверждение, интент.
      remote.failModelReads = false;
      await r.runSyncForTest();
      final merged = remote.lastModels['t1'] as Task;
      expect(merged.title, 'Remote edit');
      expect(merged.executorId, 'wife');
      expect(outgoing, hasLength(1));
      await _pump();
      final intents = _intents(remote);
      expect(intents, hasLength(1));
      expect(intents.values.single['kind'], 'task_assigned');
      expect(intents.values.single['targetUid'], 'wife');
    });

    test('denied batch (heads equal) publishes nothing and rolls back', () async {
      final storage = MockLocalStorage();
      final remote = FakeRemoteStorage();
      final (r, domain, task) = await _syncBaseline(storage, remote);
      final publisher = PushIntentPublisher(r);
      addTearDown(publisher.dispose);
      final outgoing = <List<Model>>[];
      r.addOutgoingSyncListener(outgoing.add);

      // Отказ по правам: транспорт отвергает запись, головы равны
      // (чужих транзакций нет) - откат, событий и интентов быть не должно.
      remote.deny = true;
      await r.saveModel(task.copyWith(executorId: 'wife'), null);
      await r.runSyncForTest();

      expect(outgoing, isEmpty);
      await _pump();
      expect(_intents(remote), isEmpty);
      // Локальная правка откатилась к последней подтвержденной базе.
      final rolledBack = await r.getModelNow<Task>('t1');
      expect(rolledBack?.executorId, isEmpty);
    });
  });
}
