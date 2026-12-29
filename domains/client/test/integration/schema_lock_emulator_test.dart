// Интеграционный сценарий 3.6 замка схемы хранилища (дизайн -
// reports/10-schema-lock-design.md 3.3/3.6, полный цикл; follow-up ревью
// #199) против Firebase Local Emulator Suite (Auth + Realtime Database).
//
// Полный цикл на ОДНОМ namespace (прод-топология: одно RTDB-хранилище на
// всех, маркер - в корне namespace):
//   1. Владелец ставит «слишком новое» хранилище: schema/version = 2.
//      В эмуляторе состояние ставится owner-токеном REST (Bearer owner
//      обходит правила - харнесс так же чистит базу); это эквивалент Admin
//      SDK, легитимный способ поставить состояние, которое правила через
//      потолок (.write version <= 1) клиенту не дают. ТОЛЬКО эмулятор:
//      прод не трогается.
//   2. Новый клиент (текущий main, знает маркер): пауза пер-хранилищно -
//   в RTDB не доезжает ни одна запись, окно удержано целиком, баннер
//   schema-too-new, правки живы локально.
//   3. Легаси-клиент (старая сборка, о маркере не знающая) в ТОЙ ЖЕ базе:
//   пишет как всегда - замок его не останавливает (R2 дизайна: замок
//   клиентский, правила легаси-записи не запрещают). Пишет транспортными
//   примитивами (push-токен, как старый клиент на логине).
//   4. «Обновление приложения» (симуляция по дизайну: маркер возвращается
//   к версии сборки; поднять kStorageProtocolVersion тестовой сборки нельзя
//   без перекомпиляции) - замок снимается, окно уезжает целиком, правки
//   не потеряны (сверка с ожидаемым состоянием).
//   5. Легаси-клиент «обновился» (репозиторий текущего main поверх его
//   локальной очереди): очередь старой сборки добивается без потерь.
//
// Requires running emulators:
//   firebase emulators:start --only auth,database --project closers-test
// and runs on the web platform only (firebase plugins need a real platform):
//   flutter test --platform chrome test/integration/schema_lock_emulator_test.dart \
//     --dart-define=RUN_EMULATOR_TESTS=true
//
// Conventions follow test/integration/collaboration_emulator_test.dart
// (двух-аккаунтная связка: каждое «устройство» - своё Firebase-приложение).

@TestOn('browser')
library schema_lock_emulator_test;

import 'dart:async';
import 'dart:convert';
import 'dart:html' as html;

import 'package:firebase_auth/firebase_auth.dart' as fb_auth;
import 'package:firebase_auth_web/firebase_auth_web.dart' as fb_auth_web;
import 'package:firebase_core/firebase_core.dart';
import 'package:firebase_core_web/firebase_core_web.dart' as fb_core_web;
import 'package:firebase_database/firebase_database.dart' as fb_db;
import 'package:firebase_database_web/firebase_database_web.dart' as fb_db_web;
import 'package:flutter_test/flutter_test.dart';
import 'package:flutter_web_plugins/flutter_web_plugins.dart';

import 'package:kinnee/remote_storage/remote_storage.dart';
import 'package:kinnee/repository/repository.dart';

import '../testing/memory_local_storage.dart';

// Проект, порты и хост эмуляторов задаёт харнесс (tool/emulator_env.sh →
// emulator_dart_defines); умолчания равны значениям по умолчанию харнесса.
const project = String.fromEnvironment('EMULATOR_PROJECT', defaultValue: 'closers-test');
const authPort = int.fromEnvironment('EMULATOR_AUTH_PORT', defaultValue: 9099);
const dbPort = int.fromEnvironment('EMULATOR_DB_PORT', defaultValue: 9000);
const emulatorHost = String.fromEnvironment('EMULATOR_HOST', defaultValue: 'localhost');

// REST эмулятора с токеном владельца: обходит правила (как Admin SDK в
// проде, только для эмулятора). Клиентские аккаунты так не могут - правила
// ограничивают schema/version потолком сборки на момент деплоя.
Future<String?> _rest(String method, String path, [String? body]) {
  final completer = Completer<String?>();
  final req = html.HttpRequest()
    ..open(method, 'http://$emulatorHost:$dbPort/$path')
    ..setRequestHeader('Authorization', 'Bearer owner');
  req.onLoadEnd.listen((_) {
    if (req.status == 200 || req.status == 204) {
      completer.complete(req.responseText);
    } else {
      completer.completeError(StateError('REST $method /$path: HTTP ${req.status}'));
    }
  });
  req.send(body);
  return completer.future;
}

int _restGetCounter = 0;

Future<dynamic> restGet(String path) async {
  // Cache-buster: браузер кеширует GET без cache-заголовков от эмулятора,
  // и повторный GET того же узла вернул бы устаревший ответ фазы 2.
  // Счётчик гарантирует уникальный URL каждому GET на странице.
  final bust = _restGetCounter++;
  final text =
      await _rest('GET', '$path.json?ns=$project&_b=$bust');
  return text == null || text == 'null' ? null : jsonDecode(text);
}

Future<void> restPut(String path, Object? json) async {
  await _rest('PUT', '$path.json?ns=$project', jsonEncode(json));
}

// Repository that builds a real FirebaseStorage for the well-known key.
class TestRepository extends Repository {
  TestRepository({super.localStorage, super.remoteStorages});

  @override
  late final knownRemoteStorages = <String, Function()>{
    'FirebaseRealtimeDatabase': () => FirebaseStorage(),
  };
}

Future<FirebaseApp> _initApp(String name) async {
  return Firebase.initializeApp(
    name: name,
    options: const FirebaseOptions(
      apiKey: 'test-api-key',
      appId: '1:1:web:1',
      messagingSenderId: '1',
      projectId: project,
      databaseURL: 'http://$emulatorHost:$dbPort/?ns=$project',
    ),
  );
}

class _Device {
  _Device(this.app, this.fs, this.local, this.appName, this.userId);

  final FirebaseApp app;
  final FirebaseStorage fs;
  final MemoryLocalStorage local;
  final String appName;
  final String userId;
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  // These tests need the Firebase Local Emulator Suite and only work on the
  // web platform. Skip on the default VM platform (plain `flutter test`).
  if (!const bool.fromEnvironment('RUN_EMULATOR_TESTS')) {
    throw Skip('Requires Firebase emulator: '
        'flutter test --platform chrome --dart-define=RUN_EMULATOR_TESTS=true');
  }

  final registrar = Registrar();
  fb_core_web.FirebaseCoreWeb.registerWith(registrar);
  fb_auth_web.FirebaseAuthWeb.registerWith(registrar);
  fb_db_web.FirebaseDatabaseWeb.registerWith(registrar);

  // Firebase-приложения «устройств» (по одному на пользователя).
  final deviceApps = <FirebaseApp>[];

  // «Устройство» пользователя: своё Firebase-приложение со своей
  // авторизацией, in-memory локальное хранилище с очередью истории и
  // зарегистрированный в эмуляторе аккаунт. Настройки транспорта и секреты
  // - на User-модели (зеркало collaboration_emulator_test): их читает
  // Repository.init() при подключении хранилищ.
  Future<_Device> createDeviceBase(String userId, String name) async {
    final deviceApp = await _initApp('slock-$userId');
    deviceApps.add(deviceApp);
    fb_auth.FirebaseAuth.instanceFor(app: deviceApp)
        .useAuthEmulator(emulatorHost, authPort);
    fb_db.FirebaseDatabase.instanceFor(app: deviceApp)
        .useDatabaseEmulator(emulatorHost, dbPort);
    final fs = FirebaseStorage();
    await fs.init(deviceApp.name);
    await fs.createUserAndAuth(userId, 'secret-$userId');
    final local = MemoryLocalStorage();
    final user = User(id: userId, name: name, storageKey: 'FirebaseRealtimeDatabase');
    user.settings['remote_storages'] = {
      'FirebaseRealtimeDatabase': {'instance': deviceApp.name}
    };
    user.secrets['remote_storages']['FirebaseRealtimeDatabase']['hashed_password'] =
        'secret-$userId';
    await local.storeItems({userId: user});
    return _Device(deviceApp, fs, local, deviceApp.name, userId);
  }

  tearDownAll(() async {
    for (final deviceApp in deviceApps) {
      await deviceApp.delete();
    }
  });

  test('full cycle: too-new marker holds the new client, legacy keeps '
      'working, update releases the window', () async {
    final run = DateTime.now().millisecondsSinceEpoch;
    final uaId = 'ua$run';
    final ubId = 'ub$run';
    final d1Id = 'd$run';

    // Фаза 1. «Слишком новое» хранилище: маркер версии 2 ставит владелец
    // (REST owner-токеном; Admin SDK-эквивалент, ТОЛЬКО эмулятор).
    await restPut('schema', {
      'version': 2,
      'updatedAt': DateTime.now().millisecondsSinceEpoch,
      'updatedBy': 'owner-emulator',
    });
    expect(((await restGet('schema')) as Map)['version'], 2);

    // Фаза 2. Новый клиент (текущий main): правки против «слишком нового»
    // хранилища держатся - пауза пер-хранилищно.
    final deviceA = await createDeviceBase(uaId, uaId);
    final repoA = TestRepository(
      localStorage: deviceA.local,
      remoteStorages: {'FirebaseRealtimeDatabase': deviceA.fs},
    )..myId = uaId;
    Repository.instance = repoA;
    await repoA.init();

    final domain = Domain(
      id: d1Id,
      title: 'D1',
      originatorId: uaId,
      storageKey: 'FirebaseRealtimeDatabase',
    );
    domain.participantsIds.addAll([uaId]);
    final userA = deviceA.local.getItem(id: uaId) as User;
    await repoA.saveModels([domain, userA], null, true);
    // Соединение эмулятора доезжает событием: первый цикл может уйти
    // deferred(offline) до готовности транспорта. Ждём залочка маркера,
    // подкачивая циклы (детерминизм вместо гонки с .info/connected).
    for (var i = 0;
        i < 25 && repoA.syncBlockedCode != kSyncBlockedSchemaTooNew;
        i++) {
      await repoA.runSyncForTest();
      if (repoA.syncBlockedCode != kSyncBlockedSchemaTooNew) {
        await Future<void>.delayed(const Duration(milliseconds: 200));
      }
    }

    // В RTDB не доезжает НИ ОДНОЙ записи, окно удержано, баннер стоит.
    expect(await restGet('models/$d1Id'), isNull,
        reason: 'залоченное хранилище не получает записи');
    expect(await restGet('models/$uaId'), isNull);
    expect(repoA.syncBlockedCode, kSyncBlockedSchemaTooNew);
    expect(repoA.outgoingChanges.map((m) => m.id), containsAll([d1Id, uaId]));
    expect((repoA.getModel<Domain>(d1Id))?.title, 'D1',
        reason: 'локально правки живы');

    // Вторая правка в окне - и ещё один цикл: держится, локально последняя.
    final domain2 = Domain(
      id: d1Id,
      title: 'D2',
      originatorId: uaId,
      storageKey: 'FirebaseRealtimeDatabase',
    );
    domain2.participantsIds.addAll([uaId]);
    await repoA.saveModels([domain2], null, true);
    await repoA.runSyncForTest();
    repoA.wakeRemoteStorages();
    await repoA.runSyncForTest();
    expect(await restGet('models/$d1Id'), isNull);
    expect(repoA.syncBlockedCode, kSyncBlockedSchemaTooNew);
    expect((repoA.getModel<Domain>(d1Id))?.title, 'D2');    // Фаза 3. Легаси-клиент в той же базе: о маркере не знает, пишет как
    // всегда (R2 дизайна: замок не действует на сборки до PR 3 - правила
    // легаси-записи не останавливают). Пишем транспортной примитивой,
    // как старый клиент на логине - push-токен.
    final deviceB = await createDeviceBase(ubId, 'ub-old');
    final savedToken = await deviceB.fs.saveRaw(
      'push_tokens/$ubId/legacy-device',
      {'token': 'legacy-token-1', 'platform': 'android', 'provider': 'fcm'},
    );
    expect(savedToken, isTrue,
        reason: 'легаси-клиент пишет в «слишком новое» хранилище');
    final tokenDoc = await restGet('push_tokens/$ubId/legacy-device');
    expect(tokenDoc, isNotNull);
    expect(tokenDoc['token'], 'legacy-token-1');
    // Новый клиент при этом всё ещё стоит.
    expect(await restGet('models/$d1Id'), isNull);

    // Несинхронизированная правка легаси-клиента лежит в его очереди:
    // storeItems снимает базу окна из первого состояния (v1), правка - v2.
    final userB2 =
        User(id: ubId, name: 'ub-renamed', storageKey: 'FirebaseRealtimeDatabase');
    userB2.settings['remote_storages'] = {
      'FirebaseRealtimeDatabase': {'instance': deviceB.appName}
    };
    userB2.secrets['remote_storages']['FirebaseRealtimeDatabase']['hashed_password'] =
        'secret-$ubId';
    await deviceB.local.storeItems({ubId: userB2});

    // Фаза 4. «Обновление приложения»: маркер возвращается к версии сборки
    // (симуляция из дизайна: сброс владельцем/Admin SDK; подъём
    // kStorageProtocolVersion тестовой сборки - та же семантика).
    await restPut('schema', {
      'version': 1,
      'updatedAt': DateTime.now().millisecondsSinceEpoch,
      'updatedBy': 'owner-emulator',
    });
    repoA.wakeRemoteStorages();
    // Окно уезжает ближайшим циклом; подкачиваем до опустошения очереди.
    for (var i = 0; i < 25 && repoA.outgoingChanges.isNotEmpty; i++) {
      await repoA.runSyncForTest();
      if (repoA.outgoingChanges.isNotEmpty) {
        await Future<void>.delayed(const Duration(milliseconds: 200));
      }
    }

    // Замок снят: окно уехало ЦЕЛИКОМ, правки не потеряны - на сервере
    // последнее локальное состояние.
    expect(repoA.syncBlockedCode, isNull);
    expect(repoA.outgoingChanges, isEmpty);
    final d1Doc = await restGet('models/$d1Id');
    expect(d1Doc, isNotNull, reason: 'окно уехало после снятия замка');
    expect(d1Doc['title'], 'D2', reason: 'правки не потеряны: последнее состояние');
    final uaDoc = await restGet('models/$uaId');
    expect(uaDoc, isNotNull);
    expect(uaDoc['name'], uaId);

    // Фаза 5. Легаси-клиент «обновился» - репозиторий текущего main поверх
    // его локальной очереди. Замок ему больше не грозит (маркер 1),
    // несинхронизированная правка старой сборки добивается без потерь.
    final repoB = TestRepository(
      localStorage: deviceB.local,
      remoteStorages: {'FirebaseRealtimeDatabase': deviceB.fs},
    )..myId = ubId;
    Repository.instance = repoB;
    await repoB.init();
    // Несинхронённая правка старой сборки живёт в ОЧЕРЕДИ ИСТОРИИ локального
    // хранилища: её доставляет reconcile (сравнение голов) после готовности
    // транспорта, не outgoingChanges. Ждём появления модели в RTDB, подкачивая
    // циклы; соединение и авторизация второго приложения доезжают событием.
    for (var i = 0; i < 40; i++) {
      await repoB.runSyncForTest();
      if (await restGet('models/$ubId') != null) break;
      await Future<void>.delayed(const Duration(milliseconds: 200));
    }

    expect(repoB.syncBlockedCode, isNull);
    expect(repoB.outgoingChanges, isEmpty, reason: 'очередь легаси добита');
    final ubDoc = await restGet('models/$ubId');
    expect(ubDoc, isNotNull);
    expect(ubDoc['name'], 'ub-renamed',
        reason: 'правка старой сборки доехала после обновления');

    // Совместимые клиенты маркер не переписывают (ленивый подъём - только
    // для легаси/более старой версии).
    expect(((await restGet('schema')) as Map)['version'], 1);
  });
}
