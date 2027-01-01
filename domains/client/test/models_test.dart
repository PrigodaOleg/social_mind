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

  group('RawThought', () {
    test('JSON round-trip сохраняет поля захвата', () {
      final thought = RawThought(
        id: 't1',
        source: RawThought.sourceVoice,
        status: RawThought.statusRawAudio,
        createdAt: DateTime.utc(2026, 12, 30, 14, 20, 13),
        audioPath: 'thoughts/t1.wav',
        durationMs: 92400,
        audioBytes: 2956844,
        audioSampleRate: 16000,
        audioChannels: 1,
        markers: ['branch:12500', 'important:48210'],
      );
      thought.parents['inbox1'] = 'ThoughtInbox';
      final restored = RawThought.fromJson(thought.toJson());
      expect(restored.id, 't1');
      expect(restored.type, 'RawThought');
      expect(restored.source, RawThought.sourceVoice);
      expect(restored.status, RawThought.statusRawAudio);
      expect(restored.createdAt, thought.createdAt);
      expect(restored.audioPath, 'thoughts/t1.wav');
      expect(restored.durationMs, 92400);
      expect(restored.audioBytes, 2956844);
      expect(restored.audioSampleRate, 16000);
      expect(restored.audioChannels, 1);
      expect(restored.markers, ['branch:12500', 'important:48210']);
      expect(restored.endReason, '');
      expect(restored.parents['inbox1'], 'ThoughtInbox');
    });

    test('текстовая мысль: round-trip и предпросмотр', () {
      final thought = RawThought(
        source: RawThought.sourceText,
        status: RawThought.statusTranscribed,
        createdAt: DateTime.utc(2026, 12, 30),
        text: 'Купить хлеба',
      );
      final restored = RawThought.fromJson(thought.toJson());
      expect(restored.text, 'Купить хлеба');
      expect(restored.hasTranscript, isFalse);
      expect(restored.previewText, 'Купить хлеба');
      expect(restored.audioPath, '');
      expect(restored.markers, isEmpty);
    });

    test('JSON round-trip text-поля в обе стороны', () {
      final voice = RawThought(
        source: RawThought.sourceVoice,
        status: RawThought.statusTranscribed,
        transcript: 'Позвонить маме',
      );
      final restoredVoice = RawThought.fromJson(voice.toJson());
      expect(restoredVoice.transcript, 'Позвонить маме');
      expect(restoredVoice.hasTranscript, isTrue);
      expect(restoredVoice.previewText, 'Позвонить маме');
    });

    test('отсутствующие поля читаются умолчаниями', () {
      final restored = RawThought.fromJson({
        'id': 't2',
        'type': 'RawThought',
      });
      expect(restored.source, '');
      expect(restored.status, '');
      expect(restored.createdAt, isNull);
      expect(restored.text, '');
      expect(restored.transcript, '');
      expect(restored.audioPath, '');
      expect(restored.durationMs, 0);
      expect(restored.audioBytes, 0);
      // Умолчания конфигурации аудио, не нули.
      expect(restored.audioSampleRate, 16000);
      expect(restored.audioChannels, 1);
      expect(restored.markers, isEmpty);
      expect(restored.endReason, '');
    });

    test('незнакомые поля игнорируются, незнакомый статус читается строкой',
        () {
      // Старый клиент читает документ нового клиента: новый статус/вид
      // маркера - строки в документе, разбор не падает (D16).
      final restored = RawThought.fromJson({
        'id': 't3',
        'type': 'RawThought',
        'status': 'brand-new-status',
        'metaJson': '{"tone":"idea"}',
        'markers': ['branch:10', 'brandNew:20', 'malformed', 'important:xx'],
      });
      expect(restored.status, 'brand-new-status');
      expect(restored.markers, hasLength(4));
      // parsedMarkers фильтрует malformed и неизвестные виды.
      expect(
        restored.parsedMarkers.map((m) => m.encode()),
        ['branch:10'],
      );
    });

    test('copyWith меняет только своё, связи переносятся', () {
      final thought = RawThought(status: RawThought.statusRecording)
        ..parents['inbox1'] = 'ThoughtInbox';
      final stopped = thought.copyWith(
        status: RawThought.statusRawAudio,
        durationMs: 1500,
        endReason: RawThought.endReasonCall,
      );
      expect(stopped.status, RawThought.statusRawAudio);
      expect(stopped.durationMs, 1500);
      expect(stopped.endReason, RawThought.endReasonCall);
      expect(stopped.source, '');
      expect(stopped.parents['inbox1'], 'ThoughtInbox');
      // Оригинал не мутирован (править копией - контракт 3.5).
      expect(thought.status, RawThought.statusRecording);
    });

    test('ThoughtMarker.tryParse: валидный, неизвестный вид, malformed', () {
      final valid = ThoughtMarker.tryParse('branch:12500');
      expect(valid, isNotNull);
      expect(valid!.kind, 'branch');
      expect(valid.atMs, 12500);
      expect(valid.encode(), 'branch:12500');

      // Неизвестный вид - не маркер (строка остаётся в документе).
      expect(ThoughtMarker.tryParse('brandNew:20'), isNull);
      // Malformed.
      expect(ThoughtMarker.tryParse('important'), isNull);
      expect(ThoughtMarker.tryParse(':20'), isNull);
      expect(ThoughtMarker.tryParse('important:xx'), isNull);
      expect(ThoughtMarker.tryParse('important:-1'), isNull);
      // Все виды шага 16 разбираются.
      for (final kind in ThoughtMarker.kinds) {
        expect(ThoughtMarker.tryParse('$kind:0'), isNotNull);
      }
    });
  });

  group('ThoughtInbox', () {
    test('idFor детерминирован по домену и различает домены', () {
      expect(ThoughtInbox.idFor('d1'), ThoughtInbox.idFor('d1'));
      expect(ThoughtInbox.idFor('d1'), isNot(ThoughtInbox.idFor('d2')));
    });

    test('JSON round-trip: папка без своих полей, связи сохраняются', () {
      final inbox = ThoughtInbox(id: ThoughtInbox.idFor('d1'));
      inbox.parents['d1'] = 'Domain';
      inbox.children['t1'] = 'RawThought';
      final restored = ThoughtInbox.fromJson(inbox.toJson());
      expect(restored.type, 'ThoughtInbox');
      expect(restored.id, ThoughtInbox.idFor('d1'));
      expect(restored.parents['d1'], 'Domain');
      expect(restored.children['t1'], 'RawThought');
    });

    test('copyWith переносит связи', () {
      final inbox = ThoughtInbox(id: 'inbox1')..parents['d1'] = 'Domain';
      final copy = inbox.copyWith();
      expect(copy.parents['d1'], 'Domain');
      expect(copy.id, 'inbox1');
    });

    test('связи манифеста: домен -> контейнер -> мысль', () {
      final domain = Domain(originatorId: 'u1');
      final inbox = ThoughtInbox(id: ThoughtInbox.idFor(domain.id));
      final thought = RawThought();
      domain.link(to: inbox);
      inbox.link(from: domain);
      inbox.link(to: thought);
      thought.link(from: inbox);
      expect(inbox.parents[domain.id], 'Domain');
      expect(thought.parents[inbox.id], 'ThoughtInbox');
      expect(domain.children[inbox.id], 'ThoughtInbox');
      expect(inbox.children[thought.id], 'RawThought');
    });
  });
}
