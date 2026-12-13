import 'package:flutter/services.dart' show Uint8List;
import 'package:kinnee/local_storage/local_storage.dart';
import 'package:kinnee/notifications/push_intent_publisher.dart';
import 'package:kinnee/remote_storage/remote_storage.dart';
import 'package:kinnee/repository/models/models.dart';
import 'package:kinnee/repository/repository.dart';
import 'package:flutter_test/flutter_test.dart';

// # Публикатор push-интертов: интерпретация МОИХ исходящих изменений.
//
// Моки хранилищ в стиле repository_test; Repository живёт с реальным
// конвейером очередей, но без удаленных хранилищ - исходящие модели
// подставляются вызовом слушателя напрямую (контракт addOutgoingSyncListener).
class MockLocalStorage extends LocalStorage {
  final Map<String, Model> storedModels = {};

  @override
  Uint8List? getImage(String id) => null;

  @override
  dynamic getItem({required String id}) => storedModels[id];

  @override
  Future<int> storeItems(Map<String, dynamic> items) async => items.length;

  @override
  String? getUserId() => 'me';

  @override
  Registry? getRegistry({String? id, String? parentId, int count = 5}) => null;
}

class MockRemoteStorage extends RemoteStorage {
  final saved = <String, Map<String, dynamic>>{};

  @override
  Future<bool> saveRaw(String path, Map<String, dynamic> json) async {
    saved[path] = json;
    return true;
  }
}

Repository _repoWith(MockLocalStorage storage, Map<String, RemoteStorage> remotes) {
  final repo = Repository(localStorage: storage, remoteStorages: remotes);
  repo.me = User(id: 'me', name: 'me');
  return repo;
}

void main() {
  test('task assigned to another user: one intent with payload', () async {
    final storage = MockLocalStorage();
    final remote = MockRemoteStorage();
    final repo = _repoWith(storage, {'remote1': remote});
    final task = Task(id: 't1', title: 'Хлеб', executorId: 'wife', originatorId: 'me')
      ..parents['tl1'] = 'TaskList'
      ..parents['d1'] = 'Domain';

    final publisher = PushIntentPublisher(repo);
    repo.outgoingSyncListeners.values.first.call([task]);
    await Future<void>.delayed(Duration.zero);

    final intents = remote.saved.entries.where((e) => e.key.startsWith('push_intents/'));
    expect(intents, hasLength(1));
    final intent = intents.single.value;
    expect(intent['targetUid'], 'wife');
    expect(intent['kind'], 'task_assigned');
    expect(intent['title'], 'Хлеб');
    expect(intent['data']['modelId'], 't1');
    expect(intent['data']['domainId'], 'd1');
    expect(intent['data']['actorId'], 'me');
  });

  test('same state synced twice: no duplicate intents', () async {
    final storage = MockLocalStorage();
    final remote = MockRemoteStorage();
    final repo = _repoWith(storage, {'remote1': remote});
    final task = Task(id: 't1', title: 'Хлеб', executorId: 'wife', originatorId: 'me');

    final publisher = PushIntentPublisher(repo);
    repo.outgoingSyncListeners.values.first.call([task]);
    repo.outgoingSyncListeners.values.first.call([task]);
    await Future<void>.delayed(Duration.zero);

    expect(remote.saved.keys.where((k) => k.startsWith('push_intents/')), hasLength(1));
  });

  test('reassignment: new intent for the new executor', () async {
    final storage = MockLocalStorage();
    final remote = MockRemoteStorage();
    final repo = _repoWith(storage, {'remote1': remote});
    final t1 = Task(id: 't1', title: 'T', executorId: 'wife', originatorId: 'me');
    final t2 = Task(id: 't1', title: 'T', executorId: 'husband', originatorId: 'me');

    final publisher = PushIntentPublisher(repo);
    repo.outgoingSyncListeners.values.first.call([t1]);
    repo.outgoingSyncListeners.values.first.call([t2]);
    await Future<void>.delayed(Duration.zero);

    final targets = remote.saved.values.map((j) => j['targetUid']).toList();
    expect(targets, ['wife', 'husband']);
  });

  test('assigned to myself: no intent', () async {
    final storage = MockLocalStorage();
    final remote = MockRemoteStorage();
    final repo = _repoWith(storage, {'remote1': remote});
    final task = Task(id: 't1', title: 'T', executorId: 'me', originatorId: 'me');

    final publisher = PushIntentPublisher(repo);
    repo.outgoingSyncListeners.values.first.call([task]);
    await Future<void>.delayed(Duration.zero);

    expect(remote.saved, isEmpty);
  });

  test('completion: intents to domain participants and observers, not to me', () async {
    final storage = MockLocalStorage();
    final remote = MockRemoteStorage();
    final repo = _repoWith(storage, {'remote1': remote});
    final domain = Domain(
      id: 'd1',
      originatorId: 'me',
      participantsIds: ['me', 'wife'],
      observersIds: ['granny'],
    );
    storage.storedModels['d1'] = domain;
    final task = Task(id: 't1', title: 'T', isCompleted: true, originatorId: 'me')
      ..parents['d1'] = 'Domain';

    final publisher = PushIntentPublisher(repo);
    repo.outgoingSyncListeners.values.first.call([task]);
    await Future<void>.delayed(Duration.zero);

    final targets = remote.saved.values.map((j) => j['targetUid']).toSet();
    expect(targets, {'wife', 'granny'});
    expect(
      remote.saved.values.every((j) => j['kind'] == 'task_completed'),
      isTrue,
    );
  });

  test('created completed: completion intents (mirrors old relay semantics)', () async {
    final storage = MockLocalStorage();
    final remote = MockRemoteStorage();
    final repo = _repoWith(storage, {'remote1': remote});
    final task = Task(id: 't1', title: 'T', isCompleted: true, originatorId: 'me')..parents['d1'] = 'Domain';
    storage.storedModels['d1'] = Domain(id: 'd1', originatorId: 'me', participantsIds: ['wife'], observersIds: []);

    final publisher = PushIntentPublisher(repo);
    repo.outgoingSyncListeners.values.first.call([task]);
    await Future<void>.delayed(Duration.zero);

    expect(
      remote.saved.values.map((j) => j['kind']),
      everyElement('task_completed'),
    );
  });

  test('task in a domain list: completion intents via indirect Task -> TaskList -> Domain link', () async {
    final storage = MockLocalStorage();
    final remote = MockRemoteStorage();
    final repo = _repoWith(storage, {'remote1': remote});
    // Задача в списке внутри домена: прямого родителя Domain нет.
    final domain = Domain(
      id: 'd1',
      originatorId: 'me',
      participantsIds: ['me', 'wife'],
      observersIds: [],
    );
    final list = TaskList(id: 'tl1', title: 'Список')..parents['d1'] = 'Domain';
    storage.storedModels['d1'] = domain;
    storage.storedModels['tl1'] = list;
    final task = Task(id: 't1', title: 'T', isCompleted: true, originatorId: 'me')
      ..parents['tl1'] = 'TaskList';

    final publisher = PushIntentPublisher(repo);
    repo.outgoingSyncListeners.values.first.call([task]);
    await Future<void>.delayed(Duration.zero);

    // Без подъёма по родителям аудитория пуста и интенты не публикуются.
    final targets = remote.saved.values.map((j) => j['targetUid']).toSet();
    expect(targets, {'wife'});
    expect(
      remote.saved.values.map((j) => j['kind']),
      everyElement('task_completed'),
    );
    expect(remote.saved.values.single['data']['domainId'], 'd1');
  });

  test('non-task models: no intents', () async {
    final storage = MockLocalStorage();
    final remote = MockRemoteStorage();
    final repo = _repoWith(storage, {'remote1': remote});
    final user = User(id: 'u9', name: 'Иван');

    final publisher = PushIntentPublisher(repo);
    repo.outgoingSyncListeners.values.first.call([user]);
    await Future<void>.delayed(Duration.zero);

    expect(remote.saved, isEmpty);
  });

  test('intent written to every connected storage', () async {
    final storage = MockLocalStorage();
    final remoteA = MockRemoteStorage();
    final remoteB = MockRemoteStorage();
    final repo = _repoWith(storage, {'a': remoteA, 'b': remoteB});
    final task = Task(id: 't1', title: 'T', executorId: 'wife', originatorId: 'me');

    final publisher = PushIntentPublisher(repo);
    repo.outgoingSyncListeners.values.first.call([task]);
    await Future<void>.delayed(Duration.zero);

    expect(remoteA.saved.keys.where((k) => k.startsWith('push_intents/')), hasLength(1));
    expect(remoteB.saved.keys.where((k) => k.startsWith('push_intents/')), hasLength(1));
  });

  test('actor name falls back to user.name (no first/last names)', () async {
    final storage = MockLocalStorage();
    final remote = MockRemoteStorage();
    final repo = _repoWith(storage, {'remote1': remote});
    storage.storedModels['me'] = User(id: 'me', name: 'Иван');
    final task = Task(id: 't1', title: 'Хлеб', executorId: 'wife', originatorId: 'me');

    final publisher = PushIntentPublisher(repo);
    repo.outgoingSyncListeners.values.first.call([task]);
    await Future<void>.delayed(Duration.zero);

    expect(remote.saved.values.single['body'], 'Иван: назначена задача');
  });
}
