import 'package:flutter_test/flutter_test.dart';
import 'package:kinnee/repository/models/models.dart';


void main() {
  group('JsonHelper', () {
    test('set deep field in map and read it back', () {
      Map<String, dynamic> map = {};
      map.setDeep('1.2.3', 4);
      expect(map.getDeep('1.2.3'), 4);
    });
    test('overwrite existing nested values', () {
      Map<String, dynamic> map = {'a': <String, dynamic>{'b': <String, dynamic>{'c': 1}}};
      map.setDeep('a.b.c', 2);
      expect(map.getDeep('a.b.c'), 2);
    });
    test('overwrite existing nested values with new structure', () {
      Map<String, dynamic> map = {'a': <String, dynamic>{'b': 1}};
      map.setDeep('a.b.c.d', 2);
      expect(map.getDeep('a.b.c.d'), 2);
    });
    test('overwrite with null', () {
      Map<String, dynamic> map = {'a': <String, dynamic>{'b': 1}};
      map.setDeep('a.b', null);
      expect(map.getDeep('a.b'), null);
    });
    test('overwrite with other type', () {
      Map<String, dynamic> map = {'a': <String, dynamic>{'b': 1}};
      map.setDeep('a.b', 'string');
      expect(map.getDeep('a.b'), 'string');
    });
    test('write other structure', () {
      Map<String, dynamic> map = {'a': <String, dynamic>{'b': 1}};
      map.setDeep('a.c', 2);
      expect(map.getDeep('a.c'), 2);
    });    test('overwrite second time', () {
      Map<String, dynamic> map = {'a': <String, dynamic>{'b': 1}};
      map.setDeep('a.b', 2);
      map.setDeep('a.b', 3);
      expect(map.getDeep('a.b'), 3);
    });
  });

  group('Task', () {
    test('copyWith sets executorId and keeps links', () {
      final list = TaskList(id: 'list-1', title: 'Список');
      final task = Task(title: 'Купить хлеб', originatorId: 'user-1');
      list.addTask(task);
      final updated = task.copyWith(executorId: 'user-2');
      expect(updated.executorId, 'user-2');
      // Связь со списком переносится копией (copyWithLinks) - иначе задача
      // сохранится как сирота в хранилище юзера, и вторая сторона не увидит
      // ни задачу, ни смену исполнителя (кейс e2e acquaintance).
      expect(updated.parents['list-1'], 'TaskList');
      expect(updated.title, 'Купить хлеб');
    });
    test('copyWith does not mutate original', () {
      final task = Task(title: 'T', originatorId: 'u1', executorId: 'u2');
      task.copyWith(executorId: '');
      expect(task.executorId, 'u2');
    });
    test('toJson/fromJson roundtrip keeps executor fields', () {
      final task = Task(
        title: 'T',
        originatorId: 'u1',
        executorId: 'u2',
        dueAt: DateTime(2026, 12, 20, 18),
        participantIds: ['u2', 'u3'],
      );
      final restored = Task.fromJson(task.toJson());
      expect(restored.executorId, 'u2');
      expect(restored.originatorId, 'u1');
      expect(restored.dueAt, DateTime(2026, 12, 20, 18));
      // Исполнитель попадает в участников (шторка деталей, PR #102) -
      // без этого карточка не встанет на нить исполнителя в групповом виде.
      expect(restored.participantIds, ['u2', 'u3']);
    });
    test('executorId defaults to empty', () {
      final task = Task(originatorId: 'u1');
      expect(task.executorId, '');
    });
    test('copyWith без аргументов сохраняет capability-поля', () {
      final task = Task(
        title: 'T',
        originatorId: 'u1',
        timeRange: TimeRange(
            start: DateTime(2026, 12, 22, 10),
            end: DateTime(2026, 12, 22, 11)),
        prepBuffer: const TimeBuffer(duration: Duration(minutes: 20)),
        recoveryDuration: const Duration(minutes: 15),
        participantIds: ['u2'],
        geoPoint: const GeoPoint(lat: 55.75, lng: 37.62, label: 'Дом'),
        geoRadiusMeters: 250,
      );
      final copy = task.copyWith();
      // Дефолты конструктора (Duration.zero, 500) не должны затирать
      // значения: copyWith обязан переносить capability-поля примесей.
      expect(copy.prepBuffer?.duration, const Duration(minutes: 20));
      expect(copy.recoveryDuration, const Duration(minutes: 15));
      expect(copy.geoPoint, const GeoPoint(lat: 55.75, lng: 37.62));
      expect(copy.geoRadiusMeters, 250);
      expect(copy.participantIds, ['u2']);
      expect(copy.timeRange, task.timeRange);
    });
    test('copyWith меняет только своё поле', () {
      final task = Task(
        title: 'T',
        originatorId: 'u1',
        prepBuffer: const TimeBuffer(duration: Duration(minutes: 20)),
        recoveryDuration: const Duration(minutes: 15),
        geoPoint: const GeoPoint(lat: 55.75, lng: 37.62),
        geoRadiusMeters: 250,
      );
      final copy = task.copyWith(title: 'Другое');
      expect(copy.title, 'Другое');
      expect(copy.prepBuffer?.duration, task.prepBuffer!.duration);
      expect(copy.recoveryDuration, task.recoveryDuration);
      expect(copy.geoPoint, task.geoPoint);
      expect(copy.geoRadiusMeters, task.geoRadiusMeters);
      expect(copy.isCompleted, task.isCompleted);
    });
    test('JSON round-trip не меняется после copyWith', () {
      // Завершение чекбоксом (copyWith(isCompleted: true)) не должно
      // стирать prep-буфер и гео ни в модели, ни в сохранённом JSON.
      final task = Task(
        title: 'T',
        originatorId: 'u1',
        prepBuffer: const TimeBuffer(duration: Duration(minutes: 20)),
        recoveryDuration: const Duration(minutes: 15),
        geoPoint: const GeoPoint(lat: 55.75, lng: 37.62),
        geoRadiusMeters: 250,
      );
      final restored = Task.fromJson(task.copyWith(isCompleted: true).toJson());
      expect(restored.isCompleted, true);
      expect(restored.prepBuffer?.duration, const Duration(minutes: 20));
      expect(restored.recoveryDuration, const Duration(minutes: 15));
      expect(restored.geoPoint, const GeoPoint(lat: 55.75, lng: 37.62));
      expect(restored.geoRadiusMeters, 250);
    });
    test('notificationPolicy переживает toJson/fromJson', () {
      // Правка политики в шторке слота сохраняется штатным путём
      // (saveModels + TimelineInit) - JSON должен переносить её без потерь.
      // notificationPolicy - мутабельное поле примеси Schedulable, в
      // конструкторе Task его нет: присваивается каскадом, как в шторке.
      final task = Task(title: 'T', originatorId: 'u1')
        ..notificationPolicy = const NotificationPolicy(
          mode: NotificationMode.criticalOnly,
          allowedDomainIds: {'d1'},
          allowUrgentBreakthrough: false,
        );
      final restored = Task.fromJson(task.toJson());
      expect(restored.notificationPolicy, task.notificationPolicy);
      expect(restored.notificationPolicy?.mode, NotificationMode.criticalOnly);
      expect(restored.notificationPolicy?.allowUrgentBreakthrough, false);
    });
  });

  group('Task.withExecutor', () {
    Task task({String executor = '', List<String> participants = const []}) =>
        Task(
          id: 't',
          title: 'Задача',
          originatorId: 'me',
          executorId: executor,
          participantIds: participants,
        )..parents['list-1'] = 'TaskList';

    test('новый исполнитель входит в участников, связи сохраняются', () {
      final assigned = task().withExecutor('a');
      expect(assigned.executorId, 'a');
      expect(assigned.participantIds, ['a']);
      expect(assigned.parents['list-1'], 'TaskList');
      // Оригинал не меняется.
      expect(task().executorId, '');
    });

    test('переназначение убирает прежнего исполнителя из участников', () {
      // Прежде участники накапливали всех, кому задача назначалась раньше,
      // и задача с одним исполнителем стояла «парной» в двух колонках.
      final reassigned = task().withExecutor('a').withExecutor('b');
      expect(reassigned.executorId, 'b');
      expect(reassigned.participantIds, ['b']);
    });

    test('«Никто» снимает исполнителя и его запись в участниках', () {
      final cleared = task().withExecutor('a').withExecutor('');
      expect(cleared.executorId, '');
      expect(cleared.participantIds, isEmpty);
    });

    test('прочие участники остаются, дублей нет', () {
      final assigned = task(participants: ['a', 'b']).withExecutor('a');
      expect(assigned.participantIds, ['b', 'a']);
      expect(assigned.withExecutor('a').participantIds, ['b', 'a']);
    });

    test('«Никто» при прочих участниках оставляет только их', () {
      final cleared =
          task(participants: ['a', 'b']).withExecutor('a').withExecutor('');
      expect(cleared.participantIds, ['b']);
    });
  });

  group('Contact', () {
    test('toJson/fromJson round-trip keeps the alias', () {
      final contact = Contact(
        id: 'contact-1',
        userId: 'user-2',
        name: 'Bob',
        alias: 'Bobby',
      );

      final restored = Contact.fromJson(contact.toJson());

      expect(restored.alias, 'Bobby');
      expect(restored.name, 'Bob');
      expect(restored.userId, 'user-2');
    });

    test('alias is optional and empty alias means absent', () {
      // Отсутствие поля — норма (JSON-протокол аддитивен, старые записи).
      final withoutAlias = Contact.fromJson(
        Contact(userId: 'user-2', name: 'Bob').toJson(),
      );
      expect(withoutAlias.alias, isNull);

      // Пустой псевдоним не пишется в JSON и читается как отсутствие.
      final empty = Contact.fromJson(
        {'id': 'contact-1', 'userId': 'user-2', 'name': 'Bob', 'alias': ''},
      );
      expect(empty.alias, isNull);
      expect(empty.toJson().containsKey('alias'), isFalse);
    });

    test('copyWith without arguments keeps the alias', () {
      final contact = Contact(
        id: 'contact-1',
        userId: 'user-2',
        name: 'Bob',
        alias: 'Bobby',
      );

      final copy = contact.copyWith();

      expect(copy.alias, 'Bobby');
      expect(copy.name, 'Bob');
      expect(copy.userId, 'user-2');
    });

    test('copyWith changes only the alias', () {
      final contact = Contact(
        id: 'contact-1',
        userId: 'user-2',
        name: 'Bob',
        alias: 'Bobby',
      );

      final updated = contact.copyWith(alias: 'Bobik');

      expect(updated.alias, 'Bobik');
      expect(updated.name, 'Bob');
      expect(updated.userId, 'user-2');
      expect(updated.id, 'contact-1');
    });

    test('copyWith with empty alias clears it', () {
      final contact =
          Contact(id: 'contact-1', userId: 'user-2', name: 'Bob', alias: 'Bobik');

      final cleared = contact.copyWith(alias: '');

      expect(cleared.alias, isNull);
      expect(cleared.displayName, 'Bob');
    });

    test('displayName prefers the alias, falls back to the name', () {
      expect(
        Contact(userId: 'user-2', name: 'Bob', alias: 'Bobby').displayName,
        'Bobby',
      );
      expect(Contact(userId: 'user-2', name: 'Bob').displayName, 'Bob');
    });
  });

  group('User.domainStorages (шаг 11 ред. 2)', () {
    test('новый пользователь читается пустой картой', () {
      final user = User(name: 'n');
      expect(user.domainStorages, isEmpty);
      expect(user.toJson()['domainStorages'], <String, String>{});
    });

    test('легаси-JSON без поля читается пустой картой (нет миграции)', () {
      final user = User.fromJson({
        'id': 'u1',
        'type': 'User',
        'name': 'n',
        'domainsIds': <String>[],
      });
      expect(user.domainStorages, isEmpty);
    });

    test('адрес «тип@инстанс» переживает toJson/fromJson', () {
      final user = User(name: 'n', domainStorages: {
        'd1': 'FirebaseRealtimeDatabase',
        'd2': 'Appwrite@https://cloud.appwrite.io/v1/proj-x',
      });
      final restored = User.fromJson(user.toJson());
      expect(restored.domainStorages, user.domainStorages);
      expect(
        restored.toJson()['domainStorages'],
        user.domainStorages,
      );
    });

    test('unlink домена чистит запись карты', () {
      final user = User(name: 'n')..domainStorages['d1'] = 'Supabase@inst';
      final domain = Domain(originatorId: 'other', id: 'd1');
      user.unlink(from: domain);
      expect(user.domainStorages, isEmpty);
    });
  });

  group('Model.link', () {
    // Шаг 22: таблица пар ушла из правил RTDB - пара «родитель -> ребёнок»
    // проверяется клиентским манифестом kAllowedParentTypes: в debug связь
    // вне манифеста - assert, связь ловится в тестах, а не permission-denied
    // на устройстве.
    test('разрешённая связь проходит в обе стороны', () {
      final user = User(name: 'n');
      final list = TaskList(title: 'L');
      user.link(to: list);
      list.link(from: user);
      expect(user.children[list.id], 'TaskList');
      expect(list.parents[user.id], 'User');
    });

    test('связь вне манифеста - assert в debug (to: ребёнок под родителем)',
        () {
      final task = Task(originatorId: 'u1');
      final profile = MemberProfile(userId: 'u1');
      expect(
        () => task.link(to: profile), // MemberProfile под Task - пары нет
        throwsA(isA<AssertionError>()),
      );
    });

    test('связь вне манифеста - assert в debug (from: родитель над ребёнком)',
        () {
      final contact = Contact(userId: 'u1');
      final domain = Domain(originatorId: 'u1');
      expect(
        () => contact.link(from: domain), // Contact под Domain - пары нет
        throwsA(isA<AssertionError>()),
      );
    });

    test('правильное направление той же пары - разрешено', () {
      final list = TaskList(title: 'L');
      final task = Task(originatorId: 'u1');
      list.link(to: task); // TaskList -> Task есть в манифесте
      task.link(from: list); // base link односторонний: parents у ребёнка
      expect(list.children[task.id], 'Task');
      expect(task.parents[list.id], 'TaskList');
    });
  });
}
