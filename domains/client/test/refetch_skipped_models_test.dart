// Дочитывание пропущенного после обновления приложения (D11 дизайна шага
// 22, находка раздела 1.3): _getFromAllRemoteStorages помечает ответившими
// все id батча, включая не разобранные фабрикой транспорта (неизвестный
// сборке тип - getItem отвечает null), а голова реестра уже сохранена
// локально - модель никогда не перечитывается. Сценарий из плана дизайна
// (вопрос 6): «старый клиент» (транспорт без фабрики типа) принял
// транзакцию с моделью нового типа; после «обновления» (транспорт со
// знающей фабрикой) модель дочитана без новой транзакции.
import 'package:flutter_test/flutter_test.dart';
import 'package:kinnee/remote_storage/remote_storage.dart';
import 'package:kinnee/repository/repository.dart';

import 'fake_local_storage.dart';

/// FakeLocalStorage с реестрами: больше того, что нужно проходу дочитывания
/// (getRegistry по id и по родителю), хранилище не умеет - исходящие очереди
/// у него пусты, цикл синка в тестах гоняет только входящее чтение.
class RefetchLocalStorage extends FakeLocalStorage {
  final Map<String, Registry> registries = {};

  /// Синхронный сев моделей (тестовый seed): кладёт модели в память.
  void seed(Iterable<Model> models) {
    for (final model in models) {
      storedModels[model.id] = model;
    }
  }

  void seedRegistry(Registry registry) {
    registries[registry.id!] = registry;
  }

  @override
  Registry? getRegistry({String? id, String? parentId, int count = 5}) {
    if (id != null) return registries[id];
    if (parentId != null) {
      for (final registry in registries.values) {
        if (registry.parentId == parentId) return registry;
      }
    }
    return null;
  }
}

/// Транспорт «на сервере»: отдаёт модели по запросу. [blindIds] - id моделей
/// «нового типа», который фабрика ЭТОГО клиента не разбирает (как сборка до
/// появления типа): getItems их молча пропускает - ровно то поведение
/// транспорта (getItem отвечает null при неизвестном type), из-за которого
/// id считался отвеченным, а модель не сохранилась. Подстановка по id:
/// экземпляр модели с действительно неизвестным типом в тесте не собрать.
class BlindFactoryStorage extends RemoteStorage {
  BlindFactoryStorage({this.blindIds = const {}});

  final Set<String> blindIds;

  /// «На сервере». Не `models`: имя занято каталогом фабрик транспорта.
  final Map<String, Model> remoteModels = {};

  /// Какие id у транспорта спрашивали (в порядке вызовов батчей).
  final List<String> readModelIds = [];

  @override
  Future<Map<String, Model>> getItems(List ids) async {
    readModelIds.addAll(ids.whereType<String>());
    return Map.fromEntries(
      remoteModels.entries.where(
        (e) => ids.contains(e.key) && !blindIds.contains(e.key),
      ),
    );
  }

  @override
  Future<int> saveItems(
    Map<String, dynamic> items, {
    Map<String, Map<String, Set<String>>> deletions = const {},
  }) async => items.length;

  @override
  Future<int> deleteItems(Map<String, dynamic> items) async => items.length;
}

Transaction _tx(List<String> changes) =>
    Transaction.zero('partner', 'details', 'update', changes, 'path');

void main() {
  const oldVersion = '1.0.0';
  const newVersion = '2.0.0';

  test('skipped-by-blind-factory model is refetched after app update, without a new transaction', () async {
    // «Старый клиент»: реестры с транзакциями приняты, но модели нового типа
    // ('sk1', 'sk2') фабрикой транспорта не разобрались и в локальную базу
    // не легли; знакомый тип ('task1') сохранён как обычно.
    final storage = RefetchLocalStorage();
    storage.seed([
      User(id: 'me', name: 'me', domainsIds: ['dom1']),
      Domain(id: 'dom1', title: 'dom', originatorId: 'partner', participantsIds: ['me']),
      Task(id: 'task1', title: 'task', originatorId: 'partner'),
    ]);
    await storage.setUserId('me');
    storage.seedRegistry(
      Registry(id: 'reg-me', parentId: 'me', transactions: {0: _tx(['sk1', 'task1'])}),
    );
    storage.seedRegistry(
      Registry(id: 'reg-dom', parentId: 'dom1', transactions: {0: _tx(['sk2'])}),
    );

    final oldRemote = BlindFactoryStorage(blindIds: {'sk1', 'sk2'})
      ..remoteModels['sk1'] = Task(id: 'sk1', title: 'skipped-1', originatorId: 'partner')
      ..remoteModels['task1'] = Task(id: 'task1', title: 'task', originatorId: 'partner')
      ..remoteModels['sk2'] = Task(id: 'sk2', title: 'skipped-2', originatorId: 'partner');

    // Повреждение воспроизводится без прохода: старая сборка запрашивает
    // отсутствующие id, «не знает» тип и молча оставляет модель
    // несохранённой (id при этом считается отвеченным).
    final oldClient = Repository(
      localStorage: storage,
      remoteStorages: {'rs': oldRemote},
      appVersion: oldVersion,
    );
    await oldClient.init();
    await oldClient.runSyncForTest();
    expect(storage.storedModels['sk1'], isNull, reason: 'слепая фабрика не сохраняет модель');
    expect(storage.storedModels['sk2'], isNull);
    expect(storage.storedModels['task1'], isNotNull);
    expect(oldRemote.readModelIds, ['sk1', 'sk2'],
        reason: 'предыстория: пропущенные id запрашивались и «проглочены»');

    // «Обновление»: та же локальная база, сборка со знающей фабрикой,
    // версия приложения сменилась.
    final newRemote = BlindFactoryStorage()
      ..remoteModels['sk1'] = Task(id: 'sk1', title: 'skipped-1', originatorId: 'partner')
      ..remoteModels['task1'] = Task(id: 'task1', title: 'task', originatorId: 'partner')
      ..remoteModels['sk2'] = Task(id: 'sk2', title: 'skipped-2', originatorId: 'partner');
    final updatedClient = Repository(
      localStorage: storage,
      remoteStorages: {'rs': newRemote},
      appVersion: newVersion,
    );
    await updatedClient.init();
    expect(
      storage.operational[kRefetchLastAppVersionKey],
      newVersion,
      reason: 'версия запоминается только после успешного прохода',
    );
    await updatedClient.runSyncForTest();

    // Модели обоих пропущенных типов дочитаны без новой транзакции.
    expect(storage.storedModels['sk1']?.title, 'skipped-1');
    expect(storage.storedModels['sk2']?.title, 'skipped-2');
    expect(storage.registries['reg-me']!.lastTransactionIndex, 0,
        reason: 'никаких новых транзакций не появилось');

    // Отбор минимальный: одна батч-пачка отсутствовавших id - присутствующая
    // локально 'task1' проход не перечитывает.
    expect(newRemote.readModelIds, ['sk1', 'sk2']);
  });

  test('same app version: pass does not run, absent ids are not refetched', () async {
    final storage = RefetchLocalStorage();
    storage.seed([User(id: 'me', name: 'me')]);
    await storage.setUserId('me');
    storage.seedRegistry(
      Registry(id: 'reg-me', parentId: 'me', transactions: {0: _tx(['sk1'])}),
    );
    // Версия прохода уже записана этой сборкой (предыдущий старт).
    storage.operational[kRefetchLastAppVersionKey] = oldVersion;

    final remote = BlindFactoryStorage()
      ..remoteModels['sk1'] = Task(id: 'sk1', title: 'skipped-1', originatorId: 'partner');
    final client = Repository(
      localStorage: storage,
      remoteStorages: {'rs': remote},
      appVersion: oldVersion,
    );
    await client.init();
    expect(storage.operational[kRefetchLastAppVersionKey], oldVersion);
    await client.runSyncForTest();

    // Проход не дёргался: id не встал в очередь и не читался, модель
    // осталась несохранённой до следующей смены версии.
    expect(client.incomingSyncIds.containsKey('sk1'), isFalse);
    expect(remote.readModelIds, isEmpty);
    expect(storage.storedModels['sk1'], isNull);
  });

  test('first run without persisted version (update from a build without the pass)', () async {
    // Сборка без этого механизма могла уже накопить пропуски: отсутствие
    // ключа трактуется как «проход ещё не выполнялся» и запускает его один
    // раз, после чего версия запоминается.
    final storage = RefetchLocalStorage();
    storage.seed([User(id: 'me', name: 'me')]);
    await storage.setUserId('me');
    storage.seedRegistry(
      Registry(id: 'reg-me', parentId: 'me', transactions: {0: _tx(['sk1'])}),
    );

    final remote = BlindFactoryStorage()
      ..remoteModels['sk1'] = Task(id: 'sk1', title: 'skipped-1', originatorId: 'partner');
    final client = Repository(
      localStorage: storage,
      remoteStorages: {'rs': remote},
      appVersion: oldVersion,
    );
    await client.init();
    await client.runSyncForTest();

    expect(storage.operational[kRefetchLastAppVersionKey], oldVersion);
    expect(storage.storedModels['sk1']?.title, 'skipped-1');

    // Повторный старт той же сборкой: проход не выполняется (не дёргается),
    // версия не переписывается.
    final remote2 = BlindFactoryStorage()
      ..remoteModels['sk1'] = Task(id: 'sk1', title: 'skipped-1', originatorId: 'partner');
    final secondRun = Repository(
      localStorage: storage,
      remoteStorages: {'rs': remote2},
      appVersion: oldVersion,
    );
    await secondRun.init();
    await secondRun.runSyncForTest();
    expect(remote2.readModelIds, isEmpty);
    expect(storage.operational[kRefetchLastAppVersionKey], oldVersion);
  });
}
