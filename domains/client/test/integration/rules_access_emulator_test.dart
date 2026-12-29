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
}
