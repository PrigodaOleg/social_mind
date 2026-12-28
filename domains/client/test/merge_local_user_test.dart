import 'package:flutter_test/flutter_test.dart';
import 'package:kinnee/repository/repository.dart';
import 'package:kinnee/remote_storage/remote_storage.dart';
import 'package:kinnee/timeline/graph_resolver.dart';

import 'testing/memory_local_storage.dart';

// Транспорт-заглушка: слияние - локальная операция репозитория (правка
// родителей, domainsIds, requeue), удаленное хранилище не нужно.
class _StubRemoteStorage extends RemoteStorage {}

class _TestRepository extends Repository {
  _TestRepository({
    required MemoryLocalStorage localStorage,
    Map<String, RemoteStorage> remoteStorages = const {},
  }) : super(localStorage: localStorage, remoteStorages: remoteStorages);

  @override
  late final knownRemoteStorages = <String, Function()>{
    'FirebaseRealtimeDatabase': () => _StubRemoteStorage(),
  };
}

void main() {
  // Слияние данных временного пользователя (шаг 52): локальные кластеры
  // временного (домены, списки задач, задачи) переродительяются в кластер
  // вошедшего существующего пользователя. Имена не меняются - конфликты
  // имен означают сосуществование (аддитивность). Модель временного не
  // трогается: remote-запись User недоступна не-владельцу.
  test('merge re-parents temporary user clusters into the logged-in user',
      () async {
    final storage = MemoryLocalStorage();
    final repository = _TestRepository(localStorage: storage);
    Repository.instance = repository;

    final temp = User(id: 'temp', name: '')..storageKey = 'FirebaseRealtimeDatabase';
    final existing = User(id: 'existing', name: 'Existing')
      ..storageKey = 'FirebaseRealtimeDatabase';

    // Временный создал домен «Дела», список задач и задачу в списке.
    final domain = Domain(originatorId: temp.id, title: 'Дела',
        storageKey: 'FirebaseRealtimeDatabase');
    // Как в продукте: User.link(to: Domain) кладет домен в domainsIds
    // (оверрайд link), обратная ссылка - parents домена.
    domain.link(from: temp);
    temp.link(to: domain);
    final list = TaskList(title: 'Дела');
    list.link(from: temp);
    temp.link(to: list);
    final task = Task(originatorId: temp.id, title: 'Помыть кота');
    list.addTask(task);
    storage.seed([temp, existing, domain, list, task]);
    await storage.setUserId(temp.id);
    repository.me = temp;

    // Вошли существующим пользователем: me = existing (личность хранилищ).
    repository.me = existing;

    final merged = await repository.mergeLocalUserData(temp.id);
    expect(merged, isTrue, reason: 'temporary user has own clusters');

    // Домен и список вошли в кластер вошедшего: домен - в domainsIds,
    // список - в children (продуктовая конвенция User.link).
    final me = repository.me;
    expect(me.domainsIds, contains(domain.id));
    expect(me.children[list.id], (TaskList).toString());
    expect(me.children.containsKey(domain.id), isFalse,
        reason: 'домены в children не кладутся (User.link override)');

    // Родители перестроены: ссылка на временного заменена на вошедшего.
    final mergedDomain = storage.getItem(id: domain.id) as Domain;
    expect(mergedDomain.parents, contains(existing.id));
    expect(mergedDomain.parents, isNot(contains(temp.id)));
    final mergedList = storage.getItem(id: list.id) as TaskList;
    expect(mergedList.parents, contains(existing.id));
    expect(mergedList.parents, isNot(contains(temp.id)));

    // Задача едет с кластером списка без изменений.
    final mergedTask = storage.getItem(id: task.id) as Task;
    expect(mergedList.tasks, contains(task.id));
    expect(mergedTask.parents, contains(list.id));

    // Модель временного пользователя не тронута (дормантна): remote-запись
    // User недоступна не-владельцу, локальная копия остается прежней.
    final fromAfter = storage.getItem(id: temp.id) as User;
    expect(fromAfter.domainsIds, [domain.id]);
    expect(fromAfter.children, contains(list.id));

    // Пачка слияния в очереди на синк (requeue): домен, список, вошедший.
    final queuedIds = repository.outgoingChanges.map((m) => m.id).toSet();
    expect(queuedIds, containsAll([domain.id, list.id, existing.id]));

    // Сверка реестров запрошена: кластеры, ни разу не подтвержденные
    // синком, получат genesis от вошедшего.
    expect(repository.reconcilePendingForTest, isTrue);
  });

  // F3 из живой пары (user-scenario #190): задачи, назначенные владельцу
  // айфона, не были видны на его личном таймлайне - он вошёл существующим
  // пользователем со слиянием данных временного, а ссылки на временного
  // (исполнитель, участники, автор) в задачах остались прежними: личный
  // день считал их чужими. Слияние перепривязывает ссылки на вошедшего.
  test('merge rebinds user references: a task assigned to the temporary '
      'becomes the logged-in user\'s task and stays on the personal timeline',
      () async {
    final storage = MemoryLocalStorage();
    final repository = _TestRepository(localStorage: storage);
    Repository.instance = repository;

    final temp = User(id: 'temp', name: '')..storageKey = 'FirebaseRealtimeDatabase';
    final existing = User(id: 'existing', name: 'Existing')
      ..storageKey = 'FirebaseRealtimeDatabase';

    // Домен временного (он участник); в домене - список, в списке задача,
    // назначенная себе, и задача, назначенная партнёром другому. Список
    // лежит только в домене (как в продукте: domain.linkTo(list)), а не в
    // children пользователя.
    final domain = Domain(
      originatorId: temp.id,
      title: 'Семья',
      storageKey: 'FirebaseRealtimeDatabase',
      participantsIds: [temp.id],
    );
    domain.link(from: temp);
    temp.link(to: domain);
    final list = TaskList(title: 'Уроки');
    list.link(from: domain);
    domain.link(to: list);
    final mine = Task(
      originatorId: temp.id,
      title: 'математика',
      executorId: temp.id,
      timeRange: TimeRange(
        start: DateTime(2026, 12, 28, 15),
        end: DateTime(2026, 12, 28, 16),
      ),
      participantIds: [temp.id],
    );
    final theirs = Task(
      id: 'theirs',
      originatorId: 'partner',
      title: 'Хлеб',
      executorId: 'partner',
      timeRange: TimeRange(
        start: DateTime(2026, 12, 28, 17),
        end: DateTime(2026, 12, 28, 18),
      ),
      participantIds: const ['partner'],
    );
    list
      ..addTask(mine)
      ..addTask(theirs);
    // Копия экспонирования личного дела временного, лежащая в домене:
    // её хозяин - прежний владелец оригинала, которого слияние не
    // переносит, - перепривязке не подлежит.
    final yoga = TimelineEvent(
      id: 'yoga',
      title: 'Йога',
      originatorId: temp.id,
      timeRange: TimeRange(
        start: DateTime(2026, 12, 28, 8),
        end: DateTime(2026, 12, 28, 9),
      ),
    );
    final yogaCopy = Exposition.maskedBusyCopy(
      yoga,
      copyId: Exposition.busyCopyId(yoga.id, domain.id),
      domainId: domain.id,
      ownerId: temp.id,
    );
    domain.children[yogaCopy.id] = yogaCopy.type;
    storage.seed([temp, existing, domain, list, mine, theirs, yogaCopy]);
    await storage.setUserId(temp.id);
    repository.me = temp;
    repository.me = existing;

    expect(await repository.mergeLocalUserData(temp.id), isTrue);

    // Ссылки на временного перепривязаны на вошедшего; чужие ссылки
    // (партнёр) не тронуты.
    final task = storage.getItem(id: mine.id) as Task;
    expect(task.executorId, existing.id);
    expect(task.participantIds, [existing.id]);
    expect(task.originatorId, existing.id);
    final other = storage.getItem(id: theirs.id) as Task;
    expect(other.executorId, 'partner');
    expect(other.participantIds, ['partner']);
    final mergedDomain = storage.getItem(id: domain.id) as Domain;
    expect(mergedDomain.participantsIds, [existing.id],
        reason: 'в домене не остаётся участник-фантом прежнего id');
    expect(mergedDomain.originatorId, existing.id);
    expect(
      repository.outgoingChanges.map((m) => m.id),
      containsAll([domain.id, existing.id, mine.id]),
      reason: 'перепривязанная задача едет той же пачкой, что и кластер',
    );
    expect(repository.outgoingChanges.map((m) => m.id),
        isNot(contains(theirs.id)),
        reason: 'задача без ссылок на временного в пачку не попадает');
    final copyAfter = storage.getItem(id: yogaCopy.id) as TimelineEvent;
    expect(copyAfter.participantIds, [temp.id],
        reason: 'копия экспонирования хозяина не меняет');
    expect(repository.outgoingChanges.map((m) => m.id),
        isNot(contains(yogaCopy.id)),
        reason: 'копия экспонирования в пачку слияния не попадает');

    // Личный день вошедшего: своя (бывшая временного) задача видна, чужая -
    // нет. Вид домена: обе.
    T? get<T extends Model>(String id) =>
        storage.getItem(id: id) is T ? storage.getItem(id: id) as T : null;
    final personal = GraphResolver(get).resolve(
      mode: TimelineMode.personalFocus,
      focusUserId: existing.id,
    );
    final personalIds = personal.schedulables.map((r) => r.model.id);
    expect(personalIds, contains(mine.id),
        reason: 'назначенная мне задача видна на моём личном таймлайне');
    expect(personalIds, isNot(contains(theirs.id)));
    final overview = GraphResolver(get).resolve(
      mode: TimelineMode.domainOverview,
      focusUserId: existing.id,
      domainId: domain.id,
    );
    final overviewIds = overview.schedulables.map((r) => r.model.id);
    expect(overviewIds, containsAll([mine.id, theirs.id]),
        reason: 'в виде домена задачи домена видны всем участникам');
  });

  // Устройства, слившие учётки прежней версией кода (она не перепривязывала
  // ссылки): домены уже у вошедшего, а задачи в них всё ещё назначены
  // временному (живой кейс user-scenario #190). Повторное слияние - предложение
  // появляется снова, ведь модель временного не тронута - дозавязывает ссылки.
  test('late rebind: clusters merged by the previous version are repaired '
      'on repeated merge', () async {
    final storage = MemoryLocalStorage();
    final repository = _TestRepository(localStorage: storage);
    Repository.instance = repository;

    final temp = User(id: 'temp', name: '')..storageKey = 'FirebaseRealtimeDatabase';
    final existing = User(id: 'existing', name: 'Existing')
      ..storageKey = 'FirebaseRealtimeDatabase';

    // Состояние после слияния прежней версией: домен уже у вошедшего
    // (родитель - вошедший, он же в domainsIds), но участники и задачи
    // внутри ещё ссылаются на временного.
    final domain = Domain(
      originatorId: temp.id,
      title: 'Семья',
      storageKey: 'FirebaseRealtimeDatabase',
      participantsIds: [temp.id],
    );
    domain.link(from: existing);
    existing.link(to: domain);
    // Дормантная модель временного прежняя: домен числится в её domainsIds
    // (по этому признаку предложение слияния появляется снова).
    temp.domainsIds.add(domain.id);
    final list = TaskList(title: 'Уроки');
    list.link(from: domain);
    domain.link(to: list);
    final mine = Task(
      originatorId: temp.id,
      title: 'математика',
      executorId: temp.id,
      participantIds: [temp.id],
    );
    list.addTask(mine);
    storage.seed([temp, existing, domain, list, mine]);
    repository.me = existing;

    expect(await repository.mergeLocalUserData(temp.id), isTrue,
        reason: 'новых кластеров нет, но есть что довязать');

    final task = storage.getItem(id: mine.id) as Task;
    expect(task.executorId, existing.id);
    expect(task.participantIds, [existing.id]);
    expect(task.originatorId, existing.id);
    final mergedDomain = storage.getItem(id: domain.id) as Domain;
    expect(mergedDomain.participantsIds, [existing.id]);
    expect(mergedDomain.originatorId, existing.id);
    expect(mergedDomain.parents.keys, [existing.id],
        reason: 'родители уже слитого домена не меняются');
    final sentIds = repository.outgoingChanges.map((m) => m.id).toSet();
    expect(sentIds, containsAll([domain.id, list.id, mine.id]),
        reason: 'пачка дозавязки: домен, копия родительского списка '
            '(правила RTDB требуют родителей в той же записи), задачи');
    expect(sentIds, isNot(contains(existing.id)),
        reason: 'без новых кластеров «me» не трогается');

    // Нечего больше довязывать: повторный вызов - no-op.
    expect(await repository.mergeLocalUserData(temp.id), isFalse);
  });

  test('name conflicts coexist (additivity), repeated merge is a no-op',
      () async {
    final storage = MemoryLocalStorage();
    final repository = _TestRepository(localStorage: storage);
    Repository.instance = repository;

    final temp = User(id: 'temp', name: '')..storageKey = 'FirebaseRealtimeDatabase';
    final existing = User(id: 'existing', name: 'Existing')
      ..storageKey = 'FirebaseRealtimeDatabase';

    // Оба создали домен «Дела» - имена совпадают, id разные.
    final tempDomain = Domain(originatorId: temp.id, title: 'Дела',
        storageKey: 'FirebaseRealtimeDatabase');
    tempDomain.link(from: temp);
    temp.link(to: tempDomain);
    final ownDomain = Domain(originatorId: existing.id, title: 'Дела',
        storageKey: 'FirebaseRealtimeDatabase');
    ownDomain.link(from: existing);
    existing.link(to: ownDomain);
    storage.seed([temp, existing, tempDomain, ownDomain]);
    await storage.setUserId(temp.id);
    repository.me = temp;
    repository.me = existing;

    expect(await repository.mergeLocalUserData(temp.id), isTrue);

    // Оба домена сосуществуют в кластере вошедшего: переименований нет.
    final me = repository.me;
    expect(me.domainsIds, containsAll([tempDomain.id, ownDomain.id]));

    // Повторное слияние - no-op: дубликаты пропущены.
    expect(await repository.mergeLocalUserData(temp.id), isFalse);
    expect(me.domainsIds.where((id) => id == tempDomain.id), hasLength(1));
  });

  test('merge without a previous user (or self) is rejected', () async {
    final storage = MemoryLocalStorage();
    final repository = _TestRepository(localStorage: storage);
    Repository.instance = repository;

    final existing = User(id: 'existing', name: 'Existing')
      ..storageKey = 'FirebaseRealtimeDatabase';
    storage.seed([existing]);
    repository.me = existing;

    // Неизвестный прежний пользователь.
    expect(await repository.mergeLocalUserData('nobody'), isFalse);
    // Самослияние.
    expect(await repository.mergeLocalUserData(existing.id), isFalse);
  });

  test('storagePasswordStored reads the secrets box; existing account '
      'keeps its password on ensure', () async {
    final storage = MemoryLocalStorage();
    // Транспорт-заглушка с созданием, отвечающим false (учетка есть с другим
    // паролем - как UserAlreadyExistException реального транспорта).
    final remote = _StubRemoteStorage();
    final repository = _TestRepository(
      localStorage: storage,
      remoteStorages: {'FirebaseRealtimeDatabase': remote},
    );
    Repository.instance = repository;

    final user = User(id: 'user', name: '')..storageKey = 'FirebaseRealtimeDatabase';
    storage.seed([user]);
    repository.me = user;

    // Учетки нет (hashed_password пуст) - genesis по секрету.
    expect(Repository.storagePasswordStored(user, 'FirebaseRealtimeDatabase'),
        isFalse);
    expect(Repository.storagePasswordStored(user, ''), isFalse);
    await repository.createUserRemoteStorages('my-secret');
    final password = (storage.getItem(id: 'user') as User)
        .secrets
        .getDeep('remote_storages.FirebaseRealtimeDatabase.hashed_password');
    expect(password, isNotNull, reason: 'пароль выведен и сохранен');
    expect(
      Repository.storagePasswordStored(
        storage.getItem(id: 'user') as User,
        'FirebaseRealtimeDatabase',
      ),
      isTrue,
    );

    // Учетка уже есть: пароль не перезаписывается новым секретом (смена
    // пароля транспортом не поддерживается, вход со старым секретом обязан
    // работать).
    await repository.createUserRemoteStorages('another-secret');
    expect(
      (storage.getItem(id: 'user') as User)
          .secrets
          .getDeep('remote_storages.FirebaseRealtimeDatabase.hashed_password'),
      password,
    );
  });
}
