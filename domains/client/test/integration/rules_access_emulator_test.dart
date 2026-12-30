// Integration tests for the RTDB access rules (database/database.rules.json)
// at SDK level: who may read/write what, and the service node the client
// listens to before login.
//
// The behavioural matrix by REST (four actors, allow/deny per operation) is
// tool/check_rules_backward_compatibility.py; here the same rules are
// exercised by the real transport (FirebaseStorage) against the Firebase
// Local Emulator Suite:
//   tool/run_emulator_tests.sh
//
// They run on the web platform only (firebase plugins need a real platform)
// and are skipped by the default `flutter test`.

@TestOn('browser')
library rules_access_emulator_test;

import 'dart:async';

import 'package:firebase_auth/firebase_auth.dart' as fb_auth;
import 'package:firebase_core/firebase_core.dart';
import 'package:firebase_database/firebase_database.dart' as fb_db;
import 'package:firebase_auth_web/firebase_auth_web.dart' as fb_auth_web;
import 'package:firebase_core_web/firebase_core_web.dart' as fb_core_web;
import 'package:firebase_database_web/firebase_database_web.dart' as fb_db_web;
import 'package:flutter_test/flutter_test.dart';
import 'package:flutter_web_plugins/flutter_web_plugins.dart';

import 'package:kinnee/remote_storage/remote_storage.dart';
import 'package:kinnee/repository/models/models.dart';

// Проект, порты и хост эмуляторов задаёт харнесс (tool/emulator_env.sh →
// emulator_dart_defines); умолчания равны значениям по умолчанию харнесса.
const project = String.fromEnvironment('EMULATOR_PROJECT', defaultValue: 'closers-test');
const authPort = int.fromEnvironment('EMULATOR_AUTH_PORT', defaultValue: 9099);
const dbPort = int.fromEnvironment('EMULATOR_DB_PORT', defaultValue: 9000);
const emulatorHost = String.fromEnvironment('EMULATOR_HOST', defaultValue: 'localhost');

Future<FirebaseApp> _initApp(String name) async {
  return Firebase.initializeApp(
    name: name,
    options: FirebaseOptions(
      apiKey: 'test-api-key',
      appId: '1:1:web:rules',
      messagingSenderId: '1',
      projectId: project,
      databaseURL: 'http://$emulatorHost:$dbPort/?ns=$project',
    ),
  );
}

/// Полный JSON транзакции - форма Transaction.toJson. Правилам достаточно
/// {changes, id, prevId, originatorId}, но Dart-клиент читает реестр
/// через Transaction.fromJson: отсутствующая строка там - TypeError, а не
/// отказ правил.
Map<String, Object> _rawTx(String id, String prevId, String originatorId,
    Map<String, String> changes) {
  return {
    'id': id,
    'prevHash': '',
    'prevId': prevId,
    'timeStamp': '2026-12-30T00:00:00.000',
    'originatorId': originatorId,
    'changeDetails': 'test',
    'changeType': 'create',
    'changes': changes,
    'path': '/',
  };
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  if (!const bool.fromEnvironment('RUN_EMULATOR_TESTS')) {
    throw Skip('Requires Firebase emulator: '
        'flutter test --platform chrome --dart-define=RUN_EMULATOR_TESTS=true');
  }

  final registrar = Registrar();
  fb_core_web.FirebaseCoreWeb.registerWith(registrar);
  fb_auth_web.FirebaseAuthWeb.registerWith(registrar);
  fb_db_web.FirebaseDatabaseWeb.registerWith(registrar);

  late FirebaseApp app;
  late fb_auth.FirebaseAuth auth;
  late fb_db.FirebaseDatabase db;
  late FirebaseStorage storage;

  // Аккаунты переживают очистку базы между прогонами: create, а при «уже
  // есть» - вход.
  Future<void> signInAs(String userId) async {
    try {
      await storage.createUserAndAuth(userId, 'secret123');
    } on Exception {
      await storage.auth(userId, 'secret123');
    }
  }

  setUpAll(() async {
    // Инициализация Firebase-приложения в chrome-тесте иногда виснет без
    // ошибки (наблюдалось как «setUpAll did not complete»): таймаут и одна
    // повторная попытка.
    try {
      app = await _initApp('rules-access-test')
          .timeout(const Duration(seconds: 30));
    } on TimeoutException {
      // Зависший экземпляр удаляем, когда (если) он доработает; повтор -
      // под другим именем, чтобы не столкнуться с duplicate-app.
      unawaited(_initApp('rules-access-test').then((stuck) => stuck.delete()));
      app = await _initApp('rules-access-test-retry')
          .timeout(const Duration(seconds: 30));
    }
    auth = fb_auth.FirebaseAuth.instanceFor(app: app);
    auth.useAuthEmulator(emulatorHost, authPort);
    db = fb_db.FirebaseDatabase.instanceFor(app: app);
    db.useDatabaseEmulator(emulatorHost, dbPort);
    storage = FirebaseStorage();
    await storage.init(app.name);
    // Базу между сьютами чистит харнесс (tool/run_emulator_tests.sh - REST
    // эмулятора с токеном владельца): запись в корень закрыта этими же
    // правилами, клиентский тест очистить её не может.
  });

  tearDownAll(() async {
    await app.delete();
  });

  test('.info/connected is readable before login', () async {
    // Офлайн-первый логин: клиент слушает .info/connected, ещё не имея
    // аккаунта, - по этому событию очередь офлайн-записей будит синк после
    // возврата сети. Корневое .read закрыто, служебный узел доступен всегда.
    await auth.signOut();
    expect(auth.currentUser, isNull);
    final anonymous = FirebaseStorage();
    expect(await anonymous.init(app.name), isTrue);
    expect(anonymous.isAuthenticated, isFalse);
    expect(anonymous.isReady, isFalse);
    final connected = await anonymous.connection
        .firstWhere((isConnected) => isConnected)
        .timeout(const Duration(seconds: 15));
    expect(connected, isTrue);
    anonymous.dispose();
  });

  test('anonymous client gets nothing from models', () async {
    await auth.signOut();
    // getItem проглатывает отказ чтения и возвращает null.
    expect(await storage.getItem(id: 'rules-owner'), isNull);
    expect(await storage.readRegistries(ids: ['rules-reg']), isEmpty);
  });

  test('a user model is written by its owner only', () async {
    await signInAs('rules-owner');
    final owner = User(id: 'rules-owner', name: 'Owner');
    final ownerRegistry = Registry(id: 'rules-reg', parentId: owner.id);
    owner.registryId = ownerRegistry.id!;
    ownerRegistry.transactions[0] = Transaction.zero(
        owner.id, 'test', 'create', [owner.id], '/');
    expect(await storage.saveItems({owner.id: owner, 'rules-reg': ownerRegistry}), 2);

    // Тот же легитимный пакет, но с чужой User-моделью: правила доступа
    // отвергают запись (permission-denied у авторизованного = коллизия).
    final stranger = User(id: 'rules-stranger', name: 'Stranger');
    final strangerRegistry = Registry(id: 'rules-stranger-reg', parentId: stranger.id);
    stranger.registryId = strangerRegistry.id!;
    strangerRegistry.transactions[0] = Transaction.zero(
        stranger.id, 'test', 'create', [stranger.id], '/');
    await expectLater(
      storage.saveItems({stranger.id: stranger, 'rules-stranger-reg': strangerRegistry}),
      throwsA(isA<RemoteStorageWriteCollision>()),
    );

    // Голая запись поля чужой модели отвергается (контейнер по .validate
    // пишется только вместе с транзакцией реестра); само правило
    // владельца проверяет следующий тест - полноценной пачкой.
    await signInAs('rules-stranger');
    await expectLater(
      db.ref('models/rules-owner/name').set('hacked'),
      throwsA(isA<Exception>()),
    );
    // Но чужие модели читать можно (контактам нужны имена участников).
    final seen = await storage.getItem(id: 'rules-owner');
    expect((seen as User?)?.name, 'Owner');
  });

  test('a user model cannot be taken over by changing its type', () async {
    // Правило владельца смотрит и на прежний тип: иначе чужую User-модель
    // можно перезаписать с другим type и дальше писать в неё любые поля.
    // Попытка - полноценной пачкой (смена type + продолжение реестра
    // владельца): её может отвергнуть только правило владельца, а не
    // .validate (контейнер пишется только вместе с транзакцией реестра).
    await signInAs('rules-stranger');
    final headId =
        (await db.ref('registries/rules-reg/transactions/0/id').get()).value
            as String;
    await expectLater(
      db.ref().update({
        'models/rules-owner/type': 'TaskList',
        'registries/rules-reg/lastIdx': 1,
        'registries/rules-reg/transactions/1': {
          'id': 'rules-reg-1',
          'prevId': headId,
          'originatorId': 'rules-stranger',
          'changes': {'rules-owner': ''},
        },
      }),
      throwsA(isA<Exception>()),
    );
    // Модель владельца не пострадала; удалить её чужой тоже не может
    // (свою модель владелец пишет обычной пачкой - тестом выше).
    expect((await storage.getItem(id: 'rules-owner') as User?)?.name, 'Owner');
    await expectLater(
      db.ref('models/rules-owner').remove(),
      throwsA(isA<Exception>()),
    );
  });

  test('an existing invitation cannot be taken over', () async {
    await signInAs('rules-owner');
    final invitation = <String, dynamic>{
      'originatorId': 'rules-owner',
      'inviteeId': 'rules-stranger',
      'invitationType': 'domainJoin',
      'status': 'pending',
      'role': 'participant',
      'domainId': '',
      'storageKey': '',
      'storageInstance': '',
      'approvals': <String, bool>{},
    };
    expect(
      await storage.saveRaw('invitations/inv-takeover', invitation),
      isTrue,
    );
    // Посторонний (не автор, не адресат, не участник домена), знающий id,
    // переписывает автора на себя: отказ - доступ к существующей записи
    // определяется данными в базе, а не newData.
    await signInAs('rules-outsider');
    expect(
      await storage.saveRaw('invitations/inv-takeover',
          {...invitation, 'originatorId': 'rules-outsider'}),
      isFalse,
    );
    // Адресат не может сменить автора...
    await signInAs('rules-stranger');
    expect(
      await storage.saveRaw('invitations/inv-takeover',
          {...invitation, 'originatorId': 'rules-stranger'}),
      isFalse,
    );
    // ...но пишет статус: автор записи при этом неизменен.
    expect(
      await storage.saveRaw('invitations/inv-takeover',
          {...invitation, 'status': 'accepted'}),
      isTrue,
    );
  });

  test('push tokens are owner-only', () async {
    await signInAs('rules-owner');
    final token = {
      'token': 'tok-rules',
      'platform': 'android',
      'provider': 'gms',
    };
    expect(await storage.saveRaw('push_tokens/rules-owner/dev1', token), isTrue);
    // Авторизованный, но чужой: правила отвергают запись.
    await signInAs('rules-stranger');
    expect(await storage.saveRaw('push_tokens/rules-owner/dev2', token), isFalse);
    expect(await storage.readRaw('push_tokens/rules-owner'), isNull);
  });

  test('push intents are write-only for clients', () async {
    await signInAs('rules-owner');
    expect(
      await storage.saveRaw('push_intents/rules-intent', {
        'targetUid': 'rules-stranger',
        'kind': 'task_assigned',
        'title': 't',
        'body': 'b',
        'data': <String, String>{'taskId': 't1'},
      }),
      isTrue,
    );
    expect(await storage.readRaw('push_intents/rules-intent'), isNull);
  });

  test('invitation inbox is readable by its owner only', () async {
    await signInAs('rules-stranger');
    // Автор приглашения кладёт копию в чужой инбокс...
    final invitation = <String, dynamic>{
      'originatorId': 'rules-stranger',
      'inviteeId': 'rules-owner',
      'invitationType': 'domainJoin',
      'status': 'pending',
      'role': 'participant',
      'domainId': '',
      'storageKey': '',
      'storageInstance': '',
      'approvals': <String, bool>{},
    };
    expect(
      await storage.saveRaw('invitations/by-user/rules-owner/inv-rules', invitation),
      isTrue,
    );
    // ...но читать чужой инбокс не может; владелец - может.
    expect(await storage.readRawPrefix('invitations/by-user/rules-owner'), isEmpty);
    await signInAs('rules-owner');
    expect(await storage.readRawPrefix('invitations/by-user/rules-owner'), hasLength(1));
  });

  test('inbox copy votes follow the canonical key rules', () async {
    // Дыра #116: у копии приглашения в инбоксе не было правила на голоса -
    // автор приглашения мог положить в инбокс адресата голос под ЧУЖИМ
    // ключом, и вторая сторона считала кворум по копии. Свой ключ нужен
    // самому автору: он вкладывает свой голос сразу при создании копии.
    await signInAs('rules-stranger');
    final invitation = <String, dynamic>{
      'originatorId': 'rules-stranger',
      'inviteeId': 'rules-owner',
      'invitationType': 'domainJoin',
      'status': 'pending',
      'role': 'participant',
      'domainId': 'rules-domain',
      'storageKey': '',
      'storageInstance': '',
      'approvals': <String, bool>{},
    };
    expect(
      await storage.saveRaw(
          'invitations/by-user/rules-owner/inv-inbox-vote', invitation),
      isTrue,
    );
    // Свой голос автору - можно...
    expect(
      await storage.saveRawChild(
        'invitations/by-user/rules-owner/inv-inbox-vote/approvals/rules-stranger',
        true,
      ),
      isTrue,
    );
    // ...под чужим ключом - нельзя (и владельцу инбокса тоже).
    expect(
      await storage.saveRawChild(
        'invitations/by-user/rules-owner/inv-inbox-vote/approvals/rules-owner',
        true,
      ),
      isFalse,
    );
    await signInAs('rules-owner');
    expect(
      await storage.saveRawChild(
        'invitations/by-user/rules-owner/inv-inbox-vote/approvals/rules-stranger',
        true,
      ),
      isFalse,
    );
  });

  test('invitation domain and invitee are immutable after creation', () async {
    // Дыра #116: .write существующей записи проверял только автора - после
    // голосования автор (адресат, участник домена) мог переподвесить
    // приглашение на другой домен или адресата.
    await signInAs('rules-owner');
    final invitation = <String, dynamic>{
      'originatorId': 'rules-owner',
      'inviteeId': 'rules-stranger',
      'invitationType': 'domainJoin',
      'status': 'pending',
      'role': 'participant',
      'domainId': 'rules-domain',
      'storageKey': '',
      'storageInstance': '',
      'approvals': <String, bool>{},
    };
    expect(
      await storage.saveRaw('invitations/inv-immutable', invitation),
      isTrue,
    );
    // Сменить домен или адресата автор не может...
    expect(
      await storage.saveRaw(
          'invitations/inv-immutable', {...invitation, 'domainId': 'other-domain'}),
      isFalse,
    );
    expect(
      await storage.saveRaw('invitations/inv-immutable',
          {...invitation, 'inviteeId': 'rules-outsider'}),
      isFalse,
    );
    // ...а статус - как раньше.
    expect(
      await storage.saveRaw(
          'invitations/inv-immutable', {...invitation, 'status': 'approved'}),
      isTrue,
    );
  });

  test('schema marker: write is monotonic integer, delete is denied', () async {
    // Замок схемы (шаг 10): маркер schema/version читается клиентом до
    // первой записи. Форма записи ограничена правилами: целое >= 1, не ниже
    // стоящей версии, без удаления - пишет любой аккаунт приложения
    // (маркер общий на хранилище, поднимает первый клиент новой версии).
    await signInAs('rules-owner');
    expect(
      await storage.saveRaw('schema', {
        'version': 1,
        'updatedAt': 1760000000000,
        'updatedBy': 'rules-owner',
      }),
      isTrue,
    );
    final read = await storage.readRaw('schema');
    expect(read?['version'], 1);
    // Повтор той же версии (бэкфилл вторым клиентом) - разрешён...
    expect(await storage.saveRaw('schema', {'version': 1}, merge: true), isTrue);
    expect((await storage.readRaw('schema'))?['version'], 1);
    // Потолок версии в .write (харден ревью #199): выше
    // kStorageProtocolVersion не поставит никто - подъём версии это
    // деплой-акт (правила с новым потолком -> ферма -> релиз)...
    expect(await storage.saveRaw('schema', {'version': 2}, merge: true), isFalse);
    // ...даунгрейд, нецелое и удаление - тоже отвергнуты правилами.
    expect(await storage.saveRaw('schema', {'version': 0}, merge: true), isFalse);
    expect(await storage.saveRaw('schema', {'version': 2.5}, merge: true), isFalse);
    expect(
      await db.ref('schema').remove().then((_) => true, onError: (_) => false),
      isFalse,
    );
    expect((await storage.readRaw('schema'))?['version'], 1);
    // Анониму маркер не читается (как и всё остальное).
    await auth.signOut();
    expect(await storage.readRaw('schema'), isNull);
  });

  // --- Шаг 22 («конверт без типов»): правила знают ровно один тип 'User' ---

  test('a model of an unknown type is written and read via the common paths',
      () async {
    // Правила кодируют доступ и форму конверта, а не схему типов: модель
    // типа, которого нет в фабриках клиента, пишется по общим путям без
    // правки правил - контейнер с genesis своего реестра, ребёнок с
    // обратной ссылкой родителя и транзакцией реестра. Класс модели
    // определяется registryId, не типом.
    await signInAs('rules-owner');
    const domain = 'rules-thought-domain';
    const reg = 'rules-thought-reg';
    // Пачка задевает узел контейнера rules-owner (children/domainsIds) -
    // контейнер по .validate пишется только вместе с новой транзакцией
    // своего реестра.
    final userIdx =
        (await db.ref('registries/rules-reg/lastIdx').get()).value as int;
    final userHeadId = (await db
            .ref('registries/rules-reg/transactions/$userIdx/id')
            .get())
        .value as String;
    await db.ref().update({
      'models/$domain': {
        'id': domain,
        'type': 'Domain',
        'title': 'Thoughts',
        'registryId': reg,
        'parents': {'rules-owner': 'User'},
        'participantsIds': {'rules-owner': ''},
      },
      'models/rules-owner/children/$domain': 'Domain',
      'models/rules-owner/domainsIds/$domain': '',
      'registries/rules-reg/lastIdx': userIdx + 1,
      'registries/rules-reg/transactions/${userIdx + 1}': _rawTx(
          'rules-reg-${userIdx + 1}', userHeadId, 'rules-owner',
          {'rules-owner': ''}),
      'registries/$reg/metadata': {'id': reg, 'parentId': domain},
      'registries/$reg/lastIdx': 0,
      'registries/$reg/transactions/0': _rawTx(
          '$reg-0', '', 'rules-owner', {domain: ''}),
    });
    // Ребёнок неизвестного современным фабрикам типа: конверт тот же
    // (задевает узел контейнера домена - с продолжением его реестра).
    await db.ref().update({
      'models/thought-1': {
        'id': 'thought-1',
        'type': 'Thought',
        'title': 'private',
        'parents': {domain: 'Domain'},
      },
      'models/$domain/children/thought-1': 'Thought',
      'registries/$reg/lastIdx': 1,
      'registries/$reg/transactions/1': _rawTx(
          '$reg-1', '$reg-0', 'rules-owner', {'thought-1': '', domain: ''}),
    });
    // Чтение по общему пути: фабрики для типа нет - модель пропускается
    // без исключения (транспорт пишет 'Unknown model type'), raw-чтение
    // возвращает запись как есть.
    expect(await storage.getItem(id: 'thought-1'), isNull);
    expect((await storage.readRaw('models/thought-1'))?['type'], 'Thought');
  });

  test('an existing model keeps its type; owner replaces a squat', () async {
    // Неизменяемость типа существующей модели (шаг 22, D3): чужой ретайп
    // и ретайп собственным ребёнком отвергаются - иначе чужую модель
    // уводят в тип, который устройства владельца пропускают
    // («ретайп-в-скрытие»). Исключение одно: владелец заменяет на своём
    // uid сквот (не-User модель, записанную посторонним до его
    // регистрации) своей User-моделью.
    await signInAs('rules-owner');
    // (1) Домен-контейнер с genesis своего реестра. Пути key-wise: web-SDK
    // отвергает update(), где один путь - предок другого. Задевает узел
    // rules-owner - с продолжением rules-reg.
    final userIdx =
        (await db.ref('registries/rules-reg/lastIdx').get()).value as int;
    final userHeadId = (await db
            .ref('registries/rules-reg/transactions/$userIdx/id')
            .get())
        .value as String;
    await db.ref().update({
      'models/rules-c2-domain/id': 'rules-c2-domain',
      'models/rules-c2-domain/type': 'Domain',
      'models/rules-c2-domain/title': 'D',
      'models/rules-c2-domain/registryId': 'rules-c2-reg',
      'models/rules-c2-domain/parents/rules-owner': 'User',
      'models/rules-c2-domain/participantsIds/rules-owner': '',
      'models/rules-owner/children/rules-c2-domain': 'Domain',
      'models/rules-owner/domainsIds/rules-c2-domain': '',
      'registries/rules-reg/lastIdx': userIdx + 1,
      'registries/rules-reg/transactions/${userIdx + 1}': _rawTx(
          'rules-reg-${userIdx + 1}', userHeadId, 'rules-owner',
          {'rules-owner': ''}),
      'registries/rules-c2-reg/metadata': {
        'id': 'rules-c2-reg',
        'parentId': 'rules-c2-domain',
      },
      'registries/rules-c2-reg/lastIdx': 0,
      'registries/rules-c2-reg/transactions/0': _rawTx(
          'rules-c2-reg-0', '', 'rules-owner', {'rules-c2-domain': ''}),
    });
    // (2) Ребёнок c2: genesis и продолжение в одной пачке нельзя (tx 1
    // требует уже стоящего lastIdx 0), поэтому отдельной пачкой.
    await db.ref().update({
      'models/rules-c2/id': 'rules-c2',
      'models/rules-c2/type': 'TaskList',
      'models/rules-c2/title': 'List',
      'models/rules-c2/parents/rules-c2-domain': 'Domain',
      'models/rules-c2-domain/children/rules-c2': 'TaskList',
      'registries/rules-c2-reg/lastIdx': 1,
      'registries/rules-c2-reg/transactions/1': _rawTx(
          'rules-c2-reg-1', 'rules-c2-reg-0', 'rules-owner',
          {'rules-c2': '', 'rules-c2-domain': ''}),
    });
    // Чужой ретайп - отказ правил (.write узла models/$mid)...
    await signInAs('rules-stranger');
    await expectLater(
      db.ref('models/rules-c2/type').set('TimelineEvent'),
      throwsA(isA<Exception>()),
    );
    // ...и ретайп собственным ребёнком - тоже: исключения для владельца
    // нет (смена природы сущности = новая модель с новым id).
    await signInAs('rules-owner');
    await expectLater(
      db.ref('models/rules-c2/type').set('TimelineEvent'),
      throwsA(isA<Exception>()),
    );
    // Сквот: посторонний пишет не-User модель на models/<uid> ещё не
    // зарегистрированного пользователя - правила пропускают (известное
    // ограничение T2). Задевает узел контейнера домена - с продолжением
    // его реестра.
    await signInAs('rules-stranger');
    await db.ref().update({
      'models/rules-squatter': {
        'id': 'rules-squatter',
        'type': 'Task',
        'title': 'squat',
        'originatorId': 'rules-stranger',
        'parents': {'rules-c2-domain': 'Domain'},
      },
      'models/rules-c2-domain/children/rules-squatter': 'Task',
      'registries/rules-c2-reg/lastIdx': 2,
      'registries/rules-c2-reg/transactions/2': _rawTx(
          'rules-c2-reg-2', 'rules-c2-reg-1', 'rules-stranger',
          {'rules-squatter': '', 'rules-c2-domain': ''}),
    });
    // Владелец заменяет сквот своей User-моделью - единственное исключение
    // из неизменяемости типа (data.type 'Task' -> newData.type 'User').
    await signInAs('rules-squatter');
    final squatter = User(id: 'rules-squatter', name: 'Squatter');
    final squatterReg =
        Registry(id: 'rules-squatter-reg', parentId: squatter.id);
    squatter.registryId = squatterReg.id!;
    squatterReg.transactions[0] = Transaction.zero(
        squatter.id, 'test', 'create', [squatter.id], '/');
    expect(
      await storage
          .saveItems({squatter.id: squatter, 'rules-squatter-reg': squatterReg}),
      2,
    );
  });

  test('a client without the new-type factory keeps syncing after it',
      () async {
    // «старый клиент» на данных нового типа не умирает (шаг 22): модель
    // неизвестного типа он пропускает, но реестр идёт - голова читается,
    // исходящая запись родителя (children которого несёт чужого ребёнка)
    // проходит правилами, прочие модели домена синхронизируются.
    // Пропущенное дочитывается при обновлении приложения
    // (_refetchSkippedModels, #213).
    await signInAs('rules-owner');
    final old = FirebaseStorage();
    await old.init(app.name);
    // Каждый экземпляр транспорта доказывает личность сам: без авторизации
    // чтение реестра отвечает not-authenticated.
    await old.auth('rules-owner', 'secret123');
    // Голова реестра ушла вперёд (Thought-транзакция «нового клиента»
    // из первого теста): старый клиент принимает её без исключений...
    final regs = await old.readRegistries(ids: ['rules-thought-reg']);
    expect(regs['rules-thought-reg']?.lastTransactionIndex, 1);
    // ...модель нового типа пропускает (фабрики нет)...
    expect(await old.getItem(id: 'thought-1'), isNull);
    // ...и пишет свою пачку в тот же кластер: домен, своё событие и
    // продолжение реестра от чужой головы. Как настоящий клиент:
    // транзакция аппендится к ЛОКАЛЬНОЙ копии реестра (пустой реестр дал
    // бы индекс 0 поверх головы 1 - правила отвергли бы пачку).
    final domain = Domain(
      id: 'rules-thought-domain',
      title: 'Thoughts',
      originatorId: 'rules-owner',
      participantsIds: ['rules-owner'],
    )
      ..registryId = 'rules-thought-reg'
      ..parents['rules-owner'] = 'User'
      ..children['thought-1'] = 'Thought';
    final event = TimelineEvent(
      id: 'rules-event-1',
      title: 'Event',
      originatorId: 'rules-owner',
    )..parents['rules-thought-domain'] = 'Domain';
    domain.children[event.id] = event.type;
    final registry = regs['rules-thought-reg']!
      ..addNewTransaction(Transaction.fromPrev(
          regs['rules-thought-reg']!.lastTransaction!,
          'rules-owner',
          'test',
          'create',
          [event.id, domain.id],
          '/'));
    expect(registry.lastTransactionIndex, 2);
    expect(
      await old.saveItems({
        domain.id: domain,
        event.id: event,
        'rules-thought-reg': registry,
      }),
      3,
    );
    // Прочие модели домена старый клиент читает как раньше.
    expect((await old.getItem(id: 'rules-event-1'))?.id, 'rules-event-1');
    old.dispose();
  });
}
