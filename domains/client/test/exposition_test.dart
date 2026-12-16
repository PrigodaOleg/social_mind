import 'dart:convert';

import 'package:flutter/services.dart' show Uint8List;
import 'package:kinnee/local_storage/local_storage.dart';
import 'package:kinnee/repository/repository.dart';
import 'package:flutter_test/flutter_test.dart';

// # Экспонирование: маскированные копии моих моделей в общие домены.
//
// Оригиналы (User-модель, статусы, личные задачи) приватны; в кластер
// общего домена кладутся копии с подмножеством полей. Repository без
// удаленных хранилищ: сохранение оригинала запускает экспонирование
// микрозадачей (контракт Repository._notifyExposition).

/// Локальное хранилище как Isar: каждое чтение даёт НОВЫЙ экземпляр
/// (JSON-раундтрип). Кто держит старый экземпляр и записывает его - тот
/// затирает чужие правки; на общем экземпляре (просто Map) этого не видно.
class _MemoryLocalStorage extends LocalStorage {
  final Map<String, dynamic> store = {};
  final List<String> written = [];

  /// Отдавать тот же экземпляр, что лежит в store (так делают in-memory
  /// хранилища эмуляторных тестов); по умолчанию - как Isar, новый на чтение.
  bool shared = false;

  @override
  Uint8List? getImage(String id) => null;

  @override
  dynamic getItem({required String id}) {
    final item = store[id];
    if (item is! Model || shared) return item;
    final json =
        jsonDecode(jsonEncode(item.toJson())) as Map<String, dynamic>;
    return models[json['type']]!(json);
  }

  @override
  Future<void> storeItem(dynamic item) async {
    countWrites(1);
    if (item is Model) {
      written.add(item.id);
      store[item.id] = item;
    }
    if (item is Registry && item.id != null) registries[item.id!] = item;
  }

  @override
  Future<int> storeItems(Map<String, dynamic> items) async {
    countWrites(items.length);
    items.forEach((k, v) {
      if (v is Model) {
        written.add(k);
        store[k] = v;
      }
      if (v is Registry && v.id != null) {
        registries[v.id!] = v;
      }
    });
    return items.length;
  }

  @override
  String? getUserId() => 'me';

  final Map<String, Registry> registries = {};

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

void main() {
  late _MemoryLocalStorage localStorage;
  late Repository repo;
  late User me;
  late Domain family;
  late Domain personal;

  /// Время через [days] дней от сегодня, [hour] часов. Тесты не должны
  /// зависеть от календаря: горизонт и срок действия копии считаются
  /// по настоящим часам, фиксированные даты «протухли» бы в январе.
  DateTime inDays(int days, int hour) {
    final now = DateTime.now();
    return DateTime(now.year, now.month, now.day + days, hour);
  }
  /// Дать микрозадаче экспонирования выполниться.
  Future<void> settle() => Future<void>.delayed(Duration.zero);

  /// Домен из хранилища - свежий экземпляр, как в реальном приложении.
  Domain fam() => repo.getModel<Domain>('family')!;

  setUp(() {
    localStorage = _MemoryLocalStorage();
    repo = Repository(localStorage: localStorage, remoteStorages: {});
    Repository.instance = repo;
    me = User(id: 'me', name: 'Дима');
    family = Domain(
      id: 'family',
      title: 'Семья',
      originatorId: 'me',
      participantsIds: ['me', 'anya'],
    );
    personal = Domain(
      id: 'personal',
      title: 'Лично',
      originatorId: 'me',
      participantsIds: ['me'],
      isPersonal: true,
    );
    me.domainsIds.addAll([family.id, personal.id]);
    repo.me = me;
    localStorage.store['me'] = me;
    localStorage.store[family.id] = family;
    localStorage.store[personal.id] = personal;
  });

  group('Exposition: копии детерминированы', () {
    test('id копии одинаков для пары оригинал-домен и различается иначе', () {
      expect(Exposition.stateCopyId('s1', 'd1'), Exposition.stateCopyId('s1', 'd1'));
      expect(Exposition.stateCopyId('s1', 'd1'), isNot(Exposition.stateCopyId('s1', 'd2')));
      expect(Exposition.stateCopyId('s1', 'd1'), isNot(Exposition.busyCopyId('s1', 'd1')));
      expect(Exposition.profileId('me', 'd1'), Exposition.profileId('me', 'd1'));
    });
  });

  group('Exposition: профиль участника', () {
    test('в общий домен кладется MemberProfile с именем; в личный - нет', () async {
      await repo.saveModel(me);
      await settle();

      final profile =
          repo.getModel<MemberProfile>(Exposition.profileId('me', family.id));
      expect(profile, isNotNull);
      expect(profile!.userId, 'me');
      expect(profile.name, 'Дима');
      expect(profile.displayName, 'Дима');
      expect(profile.parents.keys, [family.id]);
      expect(fam().children[profile.id], 'MemberProfile');
      expect(
          repo.getModel<MemberProfile>(Exposition.profileId('me', personal.id)),
          isNull);
    });

    test('повторное сохранение без изменений не переписывает копию', () async {
      await repo.saveModel(me);
      await settle();
      final before = List<String>.from(localStorage.written);

      await repo.saveModel(me);
      await settle();

      // Записан только сам оригинал (me), копия профиля не тронута.
      expect(localStorage.written.skip(before.length), ['me']);
    });

    test('смена имени подтягивается в копию', () async {
      await repo.saveModel(me);
      await settle();
      // User.name final: правка профиля - это копия с новым именем
      // (ProfilePageBloc делает так же), кеш me подхватывает её.
      await repo.saveModel(me.copyWith(name: 'Дмитрий'));
      await settle();

      expect(
          repo
              .getModel<MemberProfile>(Exposition.profileId('me', family.id))!
              .name,
          'Дмитрий');
    });

    test('в домен, где меня нет среди участников, копия не кладется', () async {
      family.participantsIds
        ..clear()
        ..add('anya');
      await repo.saveModel(me);
      await settle();

      expect(
          repo.getModel<MemberProfile>(Exposition.profileId('me', family.id)),
          isNull);
    });

    test('карточка: своя User-модель целиком, чужая - из профиля', () async {
      await repo.saveModel(me);
      await settle();

      final own = Exposition.profileCard(repo, family.id, 'me')!;
      expect(own.id, 'me');
      expect(own.name, 'Дима');
      expect(Exposition.profileCard(repo, family.id, 'anya'), isNull);

      final anyaProfile = MemberProfile(
        id: Exposition.profileId('anya', family.id),
        userId: 'anya',
        firstName: 'Анна',
        lastName: 'Петрова',
      )..parents[family.id] = 'Domain';
      localStorage.store[anyaProfile.id] = anyaProfile;
      final card = Exposition.profileCard(repo, family.id, 'anya')!;
      expect(card.id, 'anya');
      expect(card.name, 'Анна Петрова'); // displayName: имя и фамилия
      expect(card.children, isEmpty); // не настоящая User-модель
    });
  });

  group('Exposition: статусы', () {
    test('расшаренный статус: копия без текстов, с показателями и периодом',
        () async {
      final sleep = SleepState(
        id: 'sleep-1',
        title: 'Секретный заголовок',
        description: 'Детали',
        ownerId: 'me',
        intensity: 0.3,
        minutesAsleep: 300,
        quality: 0.4,
      )..sharedDomainIds.add(family.id);
      me.children[sleep.id] = sleep.type;
      localStorage.store[sleep.id] = sleep;
      await repo.saveModel(sleep);
      await settle();

      final copy = repo
          .getModel<SleepState>(Exposition.stateCopyId('sleep-1', family.id));
      expect(copy, isNotNull);
      expect(copy!.title, '');
      expect(copy.description, '');
      expect(copy.sourceId, 'sleep-1');
      expect(copy.isExpositionCopy, isTrue);
      expect(sleep.isExpositionCopy, isFalse);
      expect(copy.ownerId, 'me');
      expect(copy.minutesAsleep, 300);
      expect(copy.quality, 0.4);
      expect(copy.intensity, 0.3);
      expect(copy.parents.keys, [family.id]);
      expect(copy.sharedWithDomainIds, [family.id]);
      expect(fam().children[copy.id], 'SleepState');
      // Оригинал не линкуется в домен: он в приватном кластере владельца.
      expect(sleep.parents, isEmpty);
    });

    test('оригинал не расшарен - копии нет', () async {
      final mood = MoodState(id: 'mood-1', ownerId: 'me');
      me.children[mood.id] = mood.type;
      localStorage.store[mood.id] = mood;
      await repo.saveModel(mood);
      await settle();

      expect(
          repo.getModel<MemberProfile>(Exposition.stateCopyId('mood-1', family.id)),
          isNull);
    });

    test('отзыв расшаривания удаляет копию из домена', () async {
      final mood = MoodState(id: 'mood-1', ownerId: 'me')
        ..sharedDomainIds.add(family.id);
      me.children[mood.id] = mood.type;
      localStorage.store[mood.id] = mood;
      await repo.saveModel(mood);
      await settle();
      final copyId = Exposition.stateCopyId('mood-1', family.id);
      expect(fam().children.containsKey(copyId), isTrue);

      mood.sharedDomainIds.clear();
      await repo.saveModel(mood);
      await settle();

      expect(fam().children.containsKey(copyId), isFalse);
      expect(repo.outgoingDeletes.where((m) => m.id == copyId), hasLength(1));
    });

    test('удаление оригинала удаляет копии', () async {
      final mood = MoodState(id: 'mood-1', ownerId: 'me')
        ..sharedDomainIds.add(family.id);
      me.children[mood.id] = mood.type;
      localStorage.store[mood.id] = mood;
      await repo.saveModel(mood);
      await settle();
      final copyId = Exposition.stateCopyId('mood-1', family.id);

      repo.deleteModel(mood);
      await settle();

      expect(fam().children.containsKey(copyId), isFalse);
      expect(repo.outgoingDeletes.where((m) => m.id == copyId), hasLength(1));
    });
  });

  group('Exposition: маскированные копии «Занят»', () {
    /// Личный список под пользователем; возвращает его.
    TaskList personalList() {
      final list = TaskList(id: 'my-list', title: 'Личное')
        ..parents['me'] = 'User';
      me.children['my-list'] = 'TaskList';
      localStorage.store['my-list'] = list;
      return list;
    }


    test('личная задача: копия без названия, исполнителя, сроков, гео и маршрута',
        () async {
      final list = personalList();
      final task = Task(
        id: 'task-1',
        title: 'Секретная задача',
        description: 'Детали',
        originatorId: 'me',
        executorId: 'anya',
        dueAt: inDays(9, 18),
        timeRange: TimeRange(
          start: inDays(2, 10),
          end: inDays(2, 11),
        ),
      )..parents['my-list'] = 'TaskList';
      task.categoryLabel = 'Работа';
      task.geoPoint = const GeoPoint(lat: 1, lng: 2, label: 'Дом');
      task.prepBuffer = TimeBuffer(
        duration: const Duration(minutes: 30),
        startGeo: const GeoPoint(lat: 1, lng: 2, label: 'Дом'),
        endGeo: const GeoPoint(lat: 3, lng: 4, label: 'Кабинет 402'),
        routeLabel: 'Дом -> Кабинет 402',
      );
      task.notificationPolicy =
          NotificationPolicy(mode: NotificationMode.allowAll);
      list.addTask(task);
      localStorage.store['task-1'] = task;

      await repo.saveModel(task);
      await settle();

      final copy =
          repo.getModel<Task>(Exposition.busyCopyId('task-1', family.id));
      expect(copy, isNotNull);
      final masked = copy!;
      expect(masked.title, '');
      expect(masked.description, '');
      expect(masked.executorId, '');
      expect(masked.participantIds, ['me']); // карточка на нити владельца
      expect(masked.originatorId, 'me');
      expect(masked.sourceId, 'task-1');
      expect(masked.isExpositionCopy, isTrue);
      expect(masked.hasGeo, isFalse);
      expect(masked.dueAt, isNull);
      expect(masked.notificationPolicy, isNull);
      // Факт завершения личного дела не показывается.
      expect(masked.isCompleted, isFalse);
      // Подготовка - только длительность: без точек и БЕЗ подписи маршрута
      // (это свободный текст: «Дом -> Кабинет 402»).
      expect(masked.prepBuffer?.duration, const Duration(minutes: 30));
      expect(masked.prepBuffer?.startGeo, isNull);
      expect(masked.prepBuffer?.endGeo, isNull);
      expect(masked.prepBuffer?.routeLabel, '');
      // Что видно: период и категория.
      expect(masked.timeRange?.start, inDays(2, 10));
      expect(masked.categoryLabel, 'Работа');
      // Срок действия копии ставит автор: конец дела плюс месяц.
      expect(masked.copyExpiresAt, inDays(2, 11).add(const Duration(days: 30)));
      expect(masked.isExpiredCopy, isFalse);
      expect(masked.parents.keys, [family.id]);
      expect(fam().children[masked.id], 'Task');
    });

    test('личное событие: копия того же типа со сроком действия', () async {
      // Событие лежит прямо под пользователем (в списки попадают только
      // задачи) - как «Йога Ани» в демо-графе.
      final event = TimelineEvent(
        id: 'ev-1',
        title: 'Йога',
        description: 'Секрет',
        originatorId: 'me',
        timeRange: TimeRange(
          start: inDays(3, 7),
          end: inDays(3, 8),
        ),
      )..parents['me'] = 'User';
      me.children['ev-1'] = 'TimelineEvent';
      localStorage.store['ev-1'] = event;

      await repo.saveModel(event);
      await settle();

      final copy = repo
          .getModel<TimelineEvent>(Exposition.busyCopyId('ev-1', family.id));
      expect(copy, isA<TimelineEvent>());
      expect(copy!.title, '');
      expect(copy.description, '');
      expect(copy.participantIds, ['me']);
      expect(copy.copyExpiresAt, inDays(3, 8).add(const Duration(days: 30)));
      expect(fam().children[copy.id], 'TimelineEvent');
    });

    test('задача общего домена не копируется', () async {
      final list = TaskList(id: 'family-list', title: 'Семейное')
        ..parents[family.id] = 'Domain';
      family.children['family-list'] = 'TaskList';
      final task = Task(
        id: 'task-shared',
        title: 'Купить хлеб',
        originatorId: 'me',
        timeRange: TimeRange(
          start: inDays(2, 10),
          end: inDays(2, 11),
        ),
      )..parents['family-list'] = 'TaskList';
      list.addTask(task);
      localStorage.store['family-list'] = list;
      localStorage.store['task-shared'] = task;

      await repo.saveModel(task);
      await settle();

      expect(
          repo.getModel<Task>(Exposition.busyCopyId('task-shared', family.id)),
          isNull);
    });

    test('удаление личной задачи удаляет копию, даже если список уже разорвал её связи',
        () async {
      final list = personalList();
      final task = Task(
        id: 'task-1',
        title: 'Личная',
        originatorId: 'me',
        timeRange: TimeRange(
          start: inDays(2, 10),
          end: inDays(2, 11),
        ),
      )..parents['my-list'] = 'TaskList';
      list.addTask(task);
      localStorage.store['task-1'] = task;
      await repo.saveModel(task);
      await settle();
      final copyId = Exposition.busyCopyId('task-1', family.id);
      expect(fam().children.containsKey(copyId), isTrue);

      // TaskListBloc._onDelete: list.removeTask() разрывает parents задачи
      // ДО deleteModel - владельца копии надо узнавать без связей.
      task.parents.clear();
      repo.deleteModel(task);
      await settle();

      expect(fam().children.containsKey(copyId), isFalse);
      expect(repo.outgoingDeletes.where((m) => m.id == copyId), hasLength(1));
    });

    test('дело без времени (бэклог) копии не получает; ушедшее в бэклог - теряет',
        () async {
      final list = personalList();
      final backlog = Task(id: 'bl-task', title: 'Когда-нибудь', originatorId: 'me')
        ..parents['my-list'] = 'TaskList';
      list.addTask(backlog);
      localStorage.store['bl-task'] = backlog;
      final scheduled = Task(
        id: 'task-1',
        title: 'Личная',
        originatorId: 'me',
        timeRange: TimeRange(
          start: inDays(2, 10),
          end: inDays(2, 11),
        ),
      )..parents['my-list'] = 'TaskList';
      list.addTask(scheduled);
      localStorage.store['task-1'] = scheduled;

      await repo.saveModel(backlog);
      await repo.saveModel(scheduled);
      await settle();
      expect(
          repo.getModel<Task>(Exposition.busyCopyId('bl-task', family.id)),
          isNull);
      final copyId = Exposition.busyCopyId('task-1', family.id);
      expect(fam().children.containsKey(copyId), isTrue);

      scheduled.timeRange = null;
      await repo.saveModel(scheduled);
      await settle();

      expect(fam().children.containsKey(copyId), isFalse);
      expect(repo.outgoingDeletes.where((m) => m.id == copyId), hasLength(1));
    });

    test('домен не правится на экземпляре из хранилища: ссылка и копия едут вместе',
        () async {
      // Хранилище отдаёт тот же объект, что лежит в нём (и что уже может
      // стоять в очереди на отправку). Правка такого экземпляра «на месте»
      // попадала в очередь раньше самой копии - синк уносил ссылку на
      // ребёнка без ребёнка, правила (children/$chid) отвергали батч, и синк
      // зацикливался. Домен с новой ссылкой - всегда новый экземпляр.
      localStorage.shared = true;
      final list = personalList();
      final task = Task(
        id: 'task-1',
        title: 'Личная',
        originatorId: 'me',
        timeRange: TimeRange(
          start: inDays(2, 10),
          end: inDays(2, 11),
        ),
      )..parents['my-list'] = 'TaskList';
      list.addTask(task);
      localStorage.store['task-1'] = task;
      final storedBefore = localStorage.store['family'] as Domain;
      final copyId = Exposition.busyCopyId('task-1', family.id);

      await repo.saveModel(task);
      await settle();

      expect(storedBefore.children.containsKey(copyId), isFalse,
          reason: 'экземпляр, стоявший в хранилище до хука, не изменён');
      final storedAfter = localStorage.store['family'] as Domain;
      expect(identical(storedAfter, storedBefore), isFalse,
          reason: 'сохранён новый экземпляр домена');
      expect(storedAfter.children[copyId], 'Task');
      // И в очереди на отправку ссылка на копию идёт вместе с копией.
      final queued = repo.outgoingChanges.map((m) => m.id).toSet();
      expect(queued, containsAll([copyId, family.id]));
    });


    test('завершение оригинала не меняет копию «Занят»', () async {
      // Факт завершения - личное: переворот isCompleted раскрывал бы
      // соучастникам момент досрочного завершения дела. Копия стабильна.
      final list = personalList();
      final task = Task(
        id: 'task-1',
        title: 'Личная',
        originatorId: 'me',
        timeRange: TimeRange(start: inDays(2, 10), end: inDays(2, 11)),
      )..parents['my-list'] = 'TaskList';
      list.addTask(task);
      localStorage.store['task-1'] = task;
      await repo.saveModel(task);
      await settle();
      final copyId = Exposition.busyCopyId('task-1', family.id);
      final copyBefore = repo.getModel<Task>(copyId)!;
      final writesBefore = List<String>.from(localStorage.written);

      final completed = task.copyWith(isCompleted: true);
      await repo.saveModel(completed);
      await settle();

      expect(repo.getModel<Task>(copyId)!.toJson(), equals(copyBefore.toJson()));
      expect(localStorage.written.skip(writesBefore.length),
          isNot(contains(copyId)));
    });

    test('горизонт «Занят»: месяц назад - год вперёд; без времени - нет', () {
      final now = DateTime(2026, 12, 16, 12);
      bool inHorizon(int y, int m, int d) => Exposition.inBusyHorizon(
          TimeRange(start: DateTime(y, m, d), end: DateTime(y, m, d, 1)),
          now: now);
      expect(inHorizon(2026, 11, 20), isTrue); // в пределах месяца назад
      expect(inHorizon(2026, 10, 1), isFalse); // старше месяца
      expect(inHorizon(2027, 11, 1), isTrue); // в пределах года вперёд
      expect(inHorizon(2028, 2, 1), isFalse); // дальше года
      expect(Exposition.inBusyHorizon(null, now: now), isFalse);
    });

    test('дело за горизонтом копии не получает', () async {
      final list = personalList();
      final old = Task(
        id: 'old-task',
        title: 'Двухлетней давности',
        originatorId: 'me',
        timeRange: TimeRange(
          start: DateTime(2024, 12, 18, 10),
          end: DateTime(2024, 12, 18, 11),
        ),
      )..parents['my-list'] = 'TaskList';
      list.addTask(old);
      localStorage.store['old-task'] = old;

      await repo.saveModel(old);
      await settle();

      expect(
          repo.getModel<Task>(Exposition.busyCopyId('old-task', family.id)),
          isNull);
    });
  });

  group('Exposition: сверка восстанавливает копии', () {
    /// Личный список под пользователем с одной задачей - прямо в store, без
    /// сохранения через Repository (данные, которые hooks не видели).
    Task seedPersonalTask(String id, {TimeRange? timeRange}) {
      final list = TaskList(id: '$id-list', title: 'Личное')
        ..parents['me'] = 'User';
      me.children['$id-list'] = 'TaskList';
      final task = Task(
        id: id,
        title: 'Личное дело',
        originatorId: 'me',
        timeRange: timeRange,
      )..parents['$id-list'] = 'TaskList';
      list.addTask(task);
      localStorage.store['$id-list'] = list;
      localStorage.store[id] = task;
      return task;
    }

    final nine = TimeRange(
      start: inDays(2, 9),
      end: inDays(2, 10),
    );

    /// Чужая копия «Занят» в домене (как её прислал бы участник).
    Task seedForeignCopy(String domainId, String ownerId, {required bool expired}) {
      final copy = Task(
        id: 'foreign-$ownerId-$domainId-${expired ? 'old' : 'live'}',
        title: '',
        originatorId: ownerId,
        timeRange: nine,
        participantIds: [ownerId],
      )
        ..parents[domainId] = 'Domain'
        ..sourceId = '$ownerId-original'
        ..copyExpiresAt = expired
            ? DateTime.now().subtract(const Duration(days: 1))
            : DateTime.now().add(const Duration(days: 5));
      localStorage.store[copy.id] = copy;
      localStorage.store[domainId] = repo.getModel<Domain>(domainId)!
        ..children[copy.id] = copy.type;
      return copy;
    }

    test('личное дело со временем получает копию «Занят» без пересохранения',
        () async {
      final task = seedPersonalTask('old-task', timeRange: nine);
      final copyId = Exposition.busyCopyId(task.id, family.id);
      expect(repo.getModel<Task>(copyId), isNull);
      expect(
          repo.getModel<MemberProfile>(Exposition.profileId('me', family.id)),
          isNull);

      await repo.exposition.reconcile();

      final copy = repo.getModel<Task>(copyId);
      expect(copy, isNotNull);
      expect(copy!.title, '');
      expect(copy.sourceId, task.id);
      // Профиль участника - тоже сверка: me не пересохранялся.
      expect(
          repo.getModel<MemberProfile>(Exposition.profileId('me', family.id)),
          isNotNull);
      expect(fam().children[copyId], 'Task');
    });

    test('повторная сверка ничего не пишет', () async {
      seedPersonalTask('old-task', timeRange: nine);
      await repo.exposition.reconcile();
      final before = List<String>.from(localStorage.written);

      // Новая сверка - без отпечатка: проверяем идемпотентность самого
      // тела, а не пропуск по отпечатку.
      await Exposition(repo).reconcile();

      expect(localStorage.written.skip(before.length), isEmpty);
    });

    test('параллельные сверки не пишут одно и то же дважды', () async {
      final task = seedPersonalTask('racy-task', timeRange: nine);
      final copyId = Exposition.busyCopyId(task.id, family.id);

      final first = repo.exposition.reconcile();
      final second = repo.exposition.reconcile();
      await Future.wait([first, second]);

      expect(repo.getModel<Task>(copyId), isNotNull);
      expect(localStorage.written.where((id) => id == copyId), hasLength(1));
    });

    test('ссылка на копию восстанавливается, если её нет в домене', () async {
      final task = seedPersonalTask('relink-task', timeRange: nine);
      await repo.exposition.reconcile();
      final copyId = Exposition.busyCopyId(task.id, family.id);
      expect(fam().children.containsKey(copyId), isTrue);

      // Ссылку затёрли записью устаревшего экземпляра домена.
      final stale = fam()..children.remove(copyId);
      localStorage.store[family.id] = stale;
      expect(fam().children.containsKey(copyId), isFalse);

      await Exposition(repo).reconcile(); // свежая сверка без отпечатка

      expect(fam().children[copyId], 'Task');
    });

    test('копия без локального оригинала не удаляется', () async {
      // Отсутствие оригинала на устройстве - не удаление: на новом
      // устройстве домен может приехать раньше личных данных.
      final task = seedPersonalTask('elsewhere-task', timeRange: nine);
      await repo.exposition.reconcile();
      final copyId = Exposition.busyCopyId(task.id, family.id);
      expect(repo.getModel<Task>(copyId), isNotNull);
      localStorage.store.remove(task.id); // оригинала нет локально
      localStorage.store.remove('${task.id}-list');
      me.children.remove('${task.id}-list');

      await Exposition(repo).reconcile();

      expect(repo.getModel<Task>(copyId), isNotNull);
      expect(fam().children[copyId], 'Task');
    });

    test('копия убирается сверкой, когда оригинал вышел за горизонт', () async {
      final task = seedPersonalTask('gone-task', timeRange: nine);
      await repo.exposition.reconcile();
      final copyId = Exposition.busyCopyId(task.id, family.id);
      expect(repo.getModel<Task>(copyId), isNotNull);

      // Оригинал перенесли на два года назад мимо hooks (другое устройство).
      final moved = repo.getModel<Task>(task.id)!
        ..timeRange = TimeRange(
          start: DateTime(2024, 12, 18, 9),
          end: DateTime(2024, 12, 18, 10),
        );
      localStorage.store[task.id] = moved;

      await Exposition(repo).reconcile();

      expect(fam().children.containsKey(copyId), isFalse);
      expect(repo.outgoingDeletes.where((m) => m.id == copyId), hasLength(1));
    });

    test('сборщик администратора удаляет просроченные копии участников', () async {
      // family: originatorId == me, я - администратор домена.
      final expired = seedForeignCopy(family.id, 'anya', expired: true);
      final alive = seedForeignCopy(family.id, 'anya', expired: false);

      await repo.exposition.reconcile();

      expect(fam().children.containsKey(expired.id), isFalse);
      expect(repo.outgoingDeletes.where((m) => m.id == expired.id), hasLength(1));
      // Не просроченную чужую копию администратор не трогает.
      expect(fam().children.containsKey(alive.id), isTrue);
    });

    test('не администратор чужие просроченные копии не трогает', () async {
      final band = Domain(
        id: 'band',
        title: 'Группа',
        originatorId: 'anya', // администратор - не я
        participantsIds: ['me', 'anya'],
      );
      me.domainsIds.add(band.id);
      localStorage.store[band.id] = band;
      final expired = seedForeignCopy(band.id, 'anya', expired: true);

      await repo.exposition.reconcile();

      expect(repo.getModel<Domain>(band.id)!.children.containsKey(expired.id),
          isTrue);
    });

    test('копия не убирается, пока предки оригинала не приехали', () async {
      // Новое устройство: оригинал есть, а списка над ним ещё нет -
      // «личное ли» не разрешается, и копию нельзя считать чужой.
      final task = seedPersonalTask('orphan-task', timeRange: nine);
      await repo.exposition.reconcile();
      final copyId = Exposition.busyCopyId(task.id, family.id);
      expect(repo.getModel<Task>(copyId), isNotNull);
      localStorage.store.remove('${task.id}-list');
      me.children.remove('${task.id}-list');

      await Exposition(repo).reconcile();

      expect(repo.getModel<Task>(copyId), isNotNull);
      expect(fam().children[copyId], 'Task');
    });

    test('задача, приехавшая под уже посчитанным списком, получает копию при следующей сверке',
        () async {
      // Новое устройство: домен и списки доходят раньше задач. Задача
      // приезжает ПОД списком - детей у пользователя и доменов не прибавляется,
      // видит её только счётчик записей хранилища.
      final list = TaskList(id: 'late-list', title: 'Личное')
        ..parents['me'] = 'User';
      me.children['late-list'] = 'TaskList';
      localStorage.store['late-list'] = list;
      await repo.exposition.reconcile(); // отпечаток запомнен

      final task = Task(
        id: 'late-task',
        title: 'Доехала позже',
        originatorId: 'me',
        timeRange: nine,
      )..parents['late-list'] = 'TaskList';
      final arrived = repo.getModel<TaskList>('late-list')!..addTask(task);
      // Приезд с удалённого: напрямую в хранилище, мимо saveModel.
      await localStorage.storeItems({'late-task': task, 'late-list': arrived});

      await repo.exposition.reconcile();

      final copyId = Exposition.busyCopyId('late-task', family.id);
      expect(repo.getModel<Task>(copyId), isNotNull);
      expect(fam().children[copyId], 'Task');
    });

    test('пользователь недоступен - сверка не бросает', () async {
      repo.myId = 'ghost'; // пользователя с таким id в хранилище нет
      await expectLater(repo.exposition.reconcile(), completes);
    });
  });
}
