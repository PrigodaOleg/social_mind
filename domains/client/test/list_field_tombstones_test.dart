import 'package:flutter_test/flutter_test.dart';
import 'package:kinnee/repository/repository.dart';
import 'package:kinnee/remote_storage/remote_storage.dart';

import 'testing/memory_local_storage.dart';

// Tombstones исчезнувших элементов list-полей (participantsIds домена,
// participantIds задачи): на сервере RTDB списки лежат словарями
// {значение: ''}, как и map-поля, но в JSON это списки. Прежде deletions
// строились только по map-полям - ушедший элемент оставался на сервере и
// возвращался при чтении: после слияния учёток в домене жил
// участник-фантом прежнего id (user-scenario #190, эмуляторный сценарий
// шага 52), после смены исполнителя в участниках задачи оставался прежний.
class _CapturingRemoteStorage extends RemoteStorage {
  final deletions = <Map<String, Map<String, Set<String>>>>[];

  @override
  Future<int> saveItems(
    Map<String, dynamic> items, {
    Map<String, Map<String, Set<String>>> deletions = const {},
  }) async {
    this.deletions.add(deletions);
    return items.length;
  }
}

/// Все tombstones, дошедшие до транспорта за время теста, в виде
/// (modelId, поле, ключи).
Set<(String, String, Set<String>)> _allDeletions(_CapturingRemoteStorage s) => {
      for (final d in s.deletions)
        for (final model in d.entries)
          for (final field in model.value.entries)
            (model.key, field.key, field.value),
    };

void main() {
  test('ушедший участник домена уезжает на сервер tombstone\'ом',
      () async {
    final storage = MemoryLocalStorage();
    final remote = _CapturingRemoteStorage();
    final r = Repository(localStorage: storage, remoteStorages: {'rs': remote});
    final me = User(id: 'me', name: 'Existing');
    final domain = Domain(
      id: 'dom',
      title: 'Семья',
      originatorId: 'me',
      participantsIds: const ['me', 'temp'],
    );
    domain.link(from: me);
    me.link(to: domain);
    // Личность для транзакций: без локального пользователя цикл синка
    // падает («transactions require an originator»).
    r.me = me;
    await r.saveModels([me, domain], null, false);
    await r.runSyncForTest();
    expect(
      _allDeletions(remote).where((d) => d.$1 == domain.id),
      isEmpty,
      reason: 'первая запись - без tombstones (базы ребейза ещё нет)',
    );

    final shrunk =
        (storage.getItem(id: domain.id) as Domain).copyWith(participantsIds: ['me']);
    await r.saveModel(shrunk, null, false);
    await r.runSyncForTest();

    final tombstones = _allDeletions(remote)
        .where((d) => d.$1 == domain.id && d.$2 == 'participantsIds')
        .toList();
    expect(tombstones, hasLength(1),
        reason: 'исчезнувший элемент list-поля доносится до транспорта '
            'как удаление ключа');
    expect(tombstones.single.$3, {'temp'});
  });

  test('ушедший участник задачи уезжает tombstone\'ом; пустые id — нет',
      () async {
    final storage = MemoryLocalStorage();
    final remote = _CapturingRemoteStorage();
    final r = Repository(localStorage: storage, remoteStorages: {'rs': remote});
    final me = User(id: 'me', name: 'Existing');
    final list = TaskList(id: 'list', title: 'Дела');
    list.link(from: me);
    me.link(to: list);
    // Прежний исполнитель ('old') остался и в участниках, пустой id - мусор
    // прежних версий.
    final task = Task(
      id: 'task',
      title: 'Хлеб',
      originatorId: 'me',
      executorId: 'old',
      participantIds: const ['me', 'old', ''],
    );
    list.addTask(task);
    task.link(from: list);
    list.link(to: task);
    r.me = me;
    await r.saveModels([me, list, task], null, false);
    await r.runSyncForTest();

    final stored = storage.getItem(id: task.id) as Task;
    await r.saveModel(stored.withExecutor('me'), null, false);
    await r.runSyncForTest();

    final tombstones = _allDeletions(remote)
        .where((d) => d.$1 == task.id && d.$2 == 'participantIds')
        .toList();
    expect(tombstones, hasLength(1));
    expect(tombstones.single.$3, {'old'},
        reason: 'прежний исполнитель удалён, пустой id не стал tombstone '
            '(пустой ключ снёс бы поле целиком)');
  });
}
