import 'dart:ui' show Locale;

import 'package:flutter/services.dart' show Uint8List;
import 'package:kinnee/local_storage/local_storage.dart';
import 'package:kinnee/notifications/push_intent_publisher.dart';
import 'package:kinnee/notifications/push_notification_service.dart' show PushNotificationService;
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
  Future<bool> saveRaw(String path, Map<String, dynamic> json, {bool merge = false}) async {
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
    // Шаг 36: список задач-предок едет в интенте - тап получателя ведёт
    // прямо в список с задачей без обратного поиска предка на его устройстве.
    expect(intent['data']['taskListId'], 'tl1');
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
    // Задача без списка-предка: taskListId пуст (аддитивное поле, тап
    // получателя ищет список обратным поиском предка).
    expect(remote.saved.values.map((j) => j['data']['taskListId']), everyElement(''));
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
    // Шаг 36: список найден и по непрямой ссылке (Task -> TaskList -> Domain).
    expect(remote.saved.values.single['data']['taskListId'], 'tl1');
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

    // Тексты - из ARB на языке устройства отправителя; здесь задаем русский.
    final publisher = PushIntentPublisher(repo, strings: PushNotificationService.stringsFor(const Locale('ru')));
    repo.outgoingSyncListeners.values.first.call([task]);
    await Future<void>.delayed(Duration.zero);

    expect(remote.saved.values.single['body'], 'Иван: назначена задача');
  });

  test('intent bodies follow the sender locale and fall back without actor name', () async {
    final storage = MockLocalStorage();
    final remote = MockRemoteStorage();
    final repo = _repoWith(storage, {'remote1': remote});
    storage.storedModels['d1'] = Domain(id: 'd1', originatorId: 'me', participantsIds: ['wife'], observersIds: []);
    storage.storedModels['me'] = User(id: 'me', name: 'Иван');
    final publisher = PushIntentPublisher(repo, strings: PushNotificationService.stringsFor(const Locale('en')));

    // Назначение с именем актора: текст на языке отправителя (английский).
    repo.outgoingSyncListeners.values.first.call([
      Task(id: 't1', title: 'T', executorId: 'wife', originatorId: 'me'),
    ]);
    // Выполненная задача, когда User-модель актора не подгружена: текст без имени.
    storage.storedModels.remove('me');
    repo.outgoingSyncListeners.values.first.call([
      Task(id: 't2', title: 'T', isCompleted: true, originatorId: 'me')..parents['d1'] = 'Domain',
    ]);
    await Future<void>.delayed(Duration.zero);

    expect(remote.saved.values.map((j) => j['body']).toSet(), {'Иван: assigned a task', 'Task completed'});
  });

  test('a throwing interpreter does not break the rest of the batch', () async {
    final storage = MockLocalStorage();
    final remote = MockRemoteStorage();
    final repo = _repoWith(storage, {'remote1': remote});
    final publisher = PushIntentPublisher(repo, strings: PushNotificationService.stringsFor(const Locale('en')));
    publisher.registerInterpreter<User>((_) => throw StateError('boom'));
    final task = Task(id: 't1', title: 'T', executorId: 'wife', originatorId: 'me');

    // Битый интерпретатор стоит раньше задачи - задача должна обработаться.
    repo.outgoingSyncListeners.values.first.call([User(id: 'u1', name: 'x'), task]);
    await Future<void>.delayed(Duration.zero);

    expect(remote.saved.values.map((j) => j['kind']).toList(), ['task_assigned']);
  });

  test('missing intermediate ancestor: no domain and no throw', () async {
    final storage = MockLocalStorage();
    final repo = _repoWith(storage, {'remote1': MockRemoteStorage()});
    final task = Task(id: 't1', title: 'T', originatorId: 'me')..parents['tl1'] = 'TaskList';
    // tl1 не подгружен локально - выше по цепочке идти некуда.
    final publisher = PushIntentPublisher(repo, strings: PushNotificationService.stringsFor(const Locale('en')));

    expect(publisher.domainIdOf(task), '');
    expect(publisher.domainOf(task), isNull);
    expect(publisher.domainAudience(task, except: 'me'), isEmpty);
  });

  // Ревью PR #109: никакого хардкода цепочек типов - домен-предок ищется по
  // parents любой глубины, новые типы регистрируются интерпретатором.
  test('domain is found through any nesting depth (Task -> TaskList -> TaskList -> Domain)', () async {
    final storage = MockLocalStorage();
    final remote = MockRemoteStorage();
    final repo = _repoWith(storage, {'remote1': remote});
    final domain = Domain(id: 'd1', originatorId: 'me', participantsIds: ['me', 'wife'], observersIds: []);
    final outer = TaskList(id: 'tl2', title: 'Раздел')..parents['d1'] = 'Domain';
    final inner = TaskList(id: 'tl1', title: 'Список')..parents['tl2'] = 'TaskList';
    storage.storedModels['d1'] = domain;
    storage.storedModels['tl1'] = inner;
    storage.storedModels['tl2'] = outer;
    final task = Task(id: 't1', title: 'T', isCompleted: true, originatorId: 'me')
      ..parents['tl1'] = 'TaskList';

    final publisher = PushIntentPublisher(repo);
    expect(publisher.domainIdOf(task), 'd1');
    expect(publisher.domainOf(task)?.id, 'd1');
    repo.outgoingSyncListeners.values.first.call([task]);
    await Future<void>.delayed(Duration.zero);

    expect(remote.saved.values.map((j) => j['targetUid']).toSet(), {'wife'});
    expect(remote.saved.values.single['data']['domainId'], 'd1');
  });

  test('interpreter registry: a new model type publishes without Task-specific logic', () async {
    final storage = MockLocalStorage();
    final remote = MockRemoteStorage();
    final repo = _repoWith(storage, {'remote1': remote});
    storage.storedModels['d1'] = Domain(id: 'd1', originatorId: 'me', participantsIds: ['me', 'wife'], observersIds: []);
    storage.storedModels['tl2'] = TaskList(id: 'tl2', title: 'Раздел')..parents['d1'] = 'Domain';
    final list = TaskList(id: 'tl1', title: 'Покупки')..parents['tl2'] = 'TaskList';

    final publisher = PushIntentPublisher(repo);
    // Единственное место, где новый тип получает свою семантику.
    publisher.registerInterpreter<TaskList>((model) {
      for (final uid in publisher.domainAudience(model, except: publisher.currentMyId)) {
        publisher.publishIntent(
          targetUid: uid,
          kind: 'list_shared',
          title: model.title,
          body: '${publisher.currentActorName ?? ''}: список',
          data: {'modelId': model.id, 'domainId': publisher.domainIdOf(model)},
        );
      }
    });
    repo.outgoingSyncListeners.values.first.call([list]);
    await Future<void>.delayed(Duration.zero);

    expect(remote.saved.values.map((j) => j['targetUid']).toSet(), {'wife'});
    expect(remote.saved.values.single['kind'], 'list_shared');
    expect(remote.saved.values.single['data']['domainId'], 'd1');
  });

  test('ancestor search is cycle-safe', () async {
    final storage = MockLocalStorage();
    final repo = _repoWith(storage, {'remote1': MockRemoteStorage()});
    final a = TaskList(id: 'tl1', title: 'A')..parents['tl2'] = 'TaskList';
    final b = TaskList(id: 'tl2', title: 'B')..parents['tl1'] = 'TaskList';
    storage.storedModels['tl1'] = a;
    storage.storedModels['tl2'] = b;
    final task = Task(id: 't1', title: 'T', originatorId: 'me')..parents['tl1'] = 'TaskList';

    final publisher = PushIntentPublisher(repo, strings: PushNotificationService.stringsFor(const Locale('en')));
    expect(publisher.domainIdOf(task), '');
    expect(publisher.domainOf(task), isNull);
  });

  test('same ancestor id declared with another type first: the matching link still wins', () async {
    // Устаревшая ссылка объявляет d1 списком (проходится раньше), актуальная -
    // доменом. Проверка типа должна идти до visited, иначе нужная связь
    // теряется.
    final storage = MockLocalStorage();
    final repo = _repoWith(storage, {'remote1': MockRemoteStorage()});
    storage.storedModels['tl1'] = TaskList(id: 'tl1', title: 'A')..parents['d1'] = 'TaskList';
    storage.storedModels['tl2'] = TaskList(id: 'tl2', title: 'B')..parents['d1'] = 'Domain';
    final task = Task(id: 't1', title: 'T', originatorId: 'me')
      ..parents['tl1'] = 'TaskList'
      ..parents['tl2'] = 'TaskList';

    final publisher = PushIntentPublisher(repo, strings: PushNotificationService.stringsFor(const Locale('en')));
    expect(publisher.domainIdOf(task), 'd1');
  });

  test('uncompletion: same task_completed channel, back-in-progress text, same audience', () async {
    final storage = MockLocalStorage();
    final remote = MockRemoteStorage();
    final repo = _repoWith(storage, {'remote1': remote});
    storage.storedModels['d1'] = Domain(id: 'd1', originatorId: 'me', participantsIds: ['me', 'wife'], observersIds: ['granny']);
    storage.storedModels['me'] = User(id: 'me', name: 'Иван');
    final publisher = PushIntentPublisher(repo, strings: PushNotificationService.stringsFor(const Locale('ru')));

    final completed = Task(id: 't1', title: 'Хлеб', isCompleted: true, originatorId: 'me')
      ..parents['d1'] = 'Domain';
    // Снятие галочки: true->false.
    final uncompleted = completed.copyWith(isCompleted: false);

    repo.outgoingSyncListeners.values.first.call([completed]);
    repo.outgoingSyncListeners.values.first.call([uncompleted]);
    await Future<void>.delayed(Duration.zero);

    // Завершение + снятие, каждому из аудитории (wife, granny).
    final intents = remote.saved.values;
    expect(intents, hasLength(4));
    // Канал тот же: kind не различаем (тап ведет к задаче, правила и релей
    // на вариант не смотрят), отличается текст.
    expect(intents.map((j) => j['kind']), everyElement('task_completed'));
    final uncompleteIntents = intents.where((j) => j['body'] == 'Иван: задача снова в работе');
    expect(uncompleteIntents.map((j) => j['targetUid']).toSet(), {'wife', 'granny'});
    expect(
      uncompleteIntents.every((j) => j['data']['modelId'] == 't1' && j['data']['actorId'] == 'me'),
      isTrue,
    );
  });

  test('uncomplete fires only on true->false: repeats of the same state stay silent', () async {
    final storage = MockLocalStorage();
    final remote = MockRemoteStorage();
    final repo = _repoWith(storage, {'remote1': remote});
    storage.storedModels['d1'] = Domain(id: 'd1', originatorId: 'me', participantsIds: ['me', 'wife'], observersIds: ['granny']);
    // User-модель актора не подгружена: текст без имени (ru задан явно).
    final publisher = PushIntentPublisher(repo, strings: PushNotificationService.stringsFor(const Locale('ru')));
    final listener = repo.outgoingSyncListeners.values.first;
    final completed = Task(id: 't1', title: 'T', isCompleted: true, originatorId: 'me')
      ..parents['d1'] = 'Domain';
    int intents() => remote.saved.keys.where((k) => k.startsWith('push_intents/')).length;

    // false->true: завершение (созданная выполненной - уведомляем).
    listener.call([completed]);
    await Future<void>.delayed(Duration.zero);
    expect(intents(), 2);
    // true->true: повтор завершенного состояния - тишина.
    listener.call([completed]);
    await Future<void>.delayed(Duration.zero);
    expect(intents(), 2);
    // true->false: снятие.
    final uncompleted = completed.copyWith(isCompleted: false);
    listener.call([uncompleted]);
    await Future<void>.delayed(Duration.zero);
    expect(intents(), 4);
    // false->false: повтор невыполненного состояния - тишина.
    listener.call([uncompleted]);
    await Future<void>.delayed(Duration.zero);
    expect(intents(), 4);
    expect(
      remote.saved.values.where((j) => j['body'] == 'Задача снова в работе'),
      hasLength(2),
    );
  });

  test('exposition copy «Занят»: no intents on completion or uncompletion', () async {
    final storage = MockLocalStorage();
    final remote = MockRemoteStorage();
    final repo = _repoWith(storage, {'remote1': remote});
    storage.storedModels['d1'] = Domain(id: 'd1', originatorId: 'me', participantsIds: ['me', 'wife'], observersIds: []);
    final publisher = PushIntentPublisher(repo);
    // Маскированная копия (sourceId непуст) не событие: ни завершение, ни
    // снятие интентов не публикуют.
    final copy = Task(id: 'copy1', title: 'Занят • Личное время', isCompleted: true, originatorId: 'me')
      ..parents['d1'] = 'Domain'
      ..sourceId = 'orig1';

    repo.outgoingSyncListeners.values.first.call([copy]);
    repo.outgoingSyncListeners.values.first.call([copy.copyWith(isCompleted: false)]);
    await Future<void>.delayed(Duration.zero);

    expect(remote.saved, isEmpty);
  });
}
