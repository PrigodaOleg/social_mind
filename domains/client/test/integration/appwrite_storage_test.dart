// Интеграционный тест AppwriteStorage против РЕАЛЬНОГО инстанса
// (свежая регистрация пользователя, как в приложении).
//
// По образцу test/supabase_storage_test.dart, но проверяется сам транспорт
// (lib/remote_storage/appwrite.dart), а не голые таблицы: genesis-запись
// модели и чтение, коллизия головы реестра, raw-записи (merge/saveRawChild/
// prefix), deletions, контракт «запись подтверждена или брошено исключение»,
// realtime-событие головы реестра.
//
// Структуру TablesDB создает test/appwrite_setup_test.dart (запустить раньше).
//
// Запуск (значения - из окружения сеанса, не из репозитория; API key нужен
// для проверки верификации пользователя и уборки):
//   flutter test test/integration/appwrite_storage_test.dart \
//     --dart-define=APPWRITE_ENDPOINT=https://fra.cloud.appwrite.io/v1 \
//     --dart-define=APPWRITE_PROJECT_ID=<project id> \
//     --dart-define=APPWRITE_API_KEY=<api key>
//
// Без dart-define весь набор skip'ается, поэтому локальный `flutter test`
// остается зеленым.
// ignore_for_file: avoid_print
import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math';

import 'package:appwrite/appwrite.dart';
import 'package:appwrite/src/enums.dart' show HttpMethod;
import 'package:flutter_test/flutter_test.dart';
import 'package:hashlib/hashlib.dart' show md5sum;
import 'package:path_provider_platform_interface/path_provider_platform_interface.dart';

import 'package:kinnee/repository/repository.dart'; // экспортирует и models
import 'package:kinnee/remote_storage/remote_storage.dart'; // export appwrite.dart

const endpoint = String.fromEnvironment(
    'APPWRITE_ENDPOINT',
    defaultValue: 'https://fra.cloud.appwrite.io/v1');
const projectId = String.fromEnvironment('APPWRITE_PROJECT_ID', defaultValue: '');
const apiKey = String.fromEnvironment('APPWRITE_API_KEY', defaultValue: '');

// Уникальный префикс, чтобы прогон не зависел от состояния инстанса.
final runId = DateTime.now().microsecondsSinceEpoch.toRadixString(36);

// Учетка тестового пользователя: как в приложении, login конвертируется в
// email '$login@a.aa' (транспорт делает это сам). Пароль - случайный, никуда
// не печатается.
final rng = Random.secure();
final login = 'it$runId';
final password =
    base64UrlEncode(List<int>.generate(24, (_) => rng.nextInt(256)));

// id моделей/реестров: rowId Appwrite ограничен 36 символами [a-zA-Z0-9-_].
final genesisId = 'um$runId';
final deletableId = 'ud$runId';
final registryId = 'rg$runId';
final watchRegistryId = 'rw$runId';
final rawPath = 'invitations/$runId/a';
final invitationPath = 'invitations/$runId/i';

const testTimeout = Timeout(Duration(minutes: 3));

/// Реестр с [count] сцепленными транзакциями (как строит repository).
Registry testRegistry(String id, String parentId, int count) {
  final registry = Registry(id: id, parentId: parentId);
  for (var i = 0; i < count; i++) {
    final prev = registry.lastTransaction;
    final transaction = prev == null
        ? Transaction.zero(login, 'integration test', 'create', ['m$i'], '/test')
        : prev.next(login, 'integration test', 'update', ['m$i'], '/test');
    registry.addNewTransaction(transaction);
  }
  return registry;
}

/// Админ-клиент на API key: уборка тестовых данных после прогона.
/// SDK 29 требует явных заголовков (X-Appwrite-Project в Client.call не
/// подставляется, setKey нет) - см. test/appwrite_setup_test.dart.
Client? _admin;

Future<Map<String, dynamic>?> adminCall(String method, String path,
    {Map<String, dynamic> params = const {}, bool optional = false}) async {
  final admin = _admin;
  if (admin == null) return null;
  final httpMethod = switch (method) {
    'GET' => HttpMethod.get,
    'POST' => HttpMethod.post,
    'PUT' => HttpMethod.put,
    'DELETE' => HttpMethod.delete,
    _ => HttpMethod.patch,
  };
  try {
    final response = await admin.call(httpMethod, path: path, params: params,
        headers: {'X-Appwrite-Project': projectId, 'x-appwrite-key': apiKey});
    final data = response.data;
    return data is Map ? Map<String, dynamic>.from(data) : const {};
  } on AppwriteException catch (e) {
    final notFound = e.code == 404 || e.type == 'row_not_found';
    if (optional && notFound) return null;
    print('admin $method $path failed: ${e.code ?? 0} ${e.type ?? ''}: '
        '${e.message ?? ''}');
    return null;
  }
}

/// ClientIO при первом вызове кладет cookie jar в documents dir
/// (path_provider): подставляем временный каталог. Биндинг не инициализируем:
/// TestWidgetsFlutterBinding перехватывает HTTP (все ответы 400 без сети),
/// а инстанс здесь настоящий; переопределение платформ-интерфейса канала не
/// требует, device-info в SDK init обернут try/catch.
class _TempPathProvider extends PathProviderPlatform {
  @override
  Future<String?> getApplicationDocumentsPath() async =>
      (await Directory.systemTemp.createTemp('appwrite_it')).path;
}

void main() {
  PathProviderPlatform.instance = _TempPathProvider();

  final configured = projectId.isNotEmpty;
  const skipReason = 'Requires real Appwrite instance: '
      'flutter test --dart-define=APPWRITE_PROJECT_ID=... '
      '[--dart-define=APPWRITE_ENDPOINT=... --dart-define=APPWRITE_API_KEY=...]';

  group('appwrite integration (real instance)',
      skip: configured ? false : skipReason, () {
    final storage = AppwriteStorage();
    late Model genesis;

    setUpAll(() async {
      // Достижимость инстанса: недоступный -> skip, а не красный тест.
      // Голый HTTP-запрос, а не SDK: SDK заворачивает сетевые исключения в
      // AppwriteException, по типу их не отличить от отказа API.
      final probe = HttpClient();
      try {
        final request = await probe.getUrl(Uri.parse('$endpoint/health'));
        await request.close().timeout(const Duration(seconds: 15));
        // Любой HTTP-ответ (хоть 401) - инстанс отвечает.
      } catch (e) {
        throw Skip('Appwrite instance is not reachable at $endpoint: $e');
      } finally {
        probe.close();
      }
      if (apiKey.isNotEmpty) {
        _admin = Client(endPoint: endpoint).setProject(projectId);
      }

      expect(await storage.init(endpoint, anonKey: projectId), isTrue,
          reason: 'endpoint https + project id -> init must succeed');

      // Свежая регистрация: createUserAndAuth, как в приложении. Логин
      // уникален для прогона; UserAlreadyExistException здесь - потеря
      // уникальности runId, не маскируем.
      var viaSignup = true;
      try {
        final created = await storage.createUserAndAuth(login, password);
        expect(created, isTrue,
            reason: 'fresh registration must create a session');
      } on AuthNetworkException catch (e) {
        // Cloud лимитирует POST /account длинным окном (шаг 46: > 8 минут):
        // чтобы сьют оставался прогоняемым, пользователь создается админ-API
        // (другой бакет лимитов), вход - через auth(). Путь фиксируется.
        // Транспорт заворачивает 429 в AuthNetworkException с сообщением
        // сервера - кода/типа в исключении нет, поэтому маркер по тексту
        // (нечувствительно к регистру) плюс явный код.
        final message = e.message.toLowerCase();
        final rateLimited =
            message.contains('rate limit') || message.contains('429');
        if (!rateLimited) rethrow;
        viaSignup = false;
        final created = await adminCall('POST', '/users', params: {
          'userId': login,
          'email': '$login@a.aa',
          'password': password,
          'name': 'integration tester',
        });
        expect(created, isNotNull,
            reason: 'admin user creation (signup rate-limited)');
        expect(await storage.auth(login, password), isTrue,
            reason: 'auth for admin-created user must create a session');
      }
      print('setUpAll: fresh user via '
          '${viaSignup ? 'client signup' : 'admin fallback (signup rate-limited)'}');
      expect(storage.isAuthenticated, isTrue);
      expect(storage.authLogin, login);

      genesis = User(id: genesisId, name: 'genesis tester');
    });

    tearDownAll(() async {
      // Уборка: модели, реестры, транзакции, raw-записи и тестовый
      // пользователь. Только через админ-клиент (у транспорта нет удаления
      // реестров/raw); каждая операция best-effort.
      if (_admin != null) {
        for (final modelId in [genesisId, deletableId]) {
          await adminCall(
              'DELETE', '/tablesdb/kinnee/tables/models/rows/$modelId',
              optional: true);
        }
        // Транзакции удаляются прямым rowId (md5("$rid:$idx")): у ключа нет
        // скоупа ЧТЕНИЯ строк (listRows -> 401), запись/удаление - есть.
        // У registryId 4 транзакции: 3 записаны инкрементально, 4-я (idx 3)
        // добавлена тестом коллизии после ребейза.
        for (final rid in [registryId, watchRegistryId]) {
          final counts = <String, int>{registryId: 4, watchRegistryId: 2};
          for (var idx = 0; idx < counts[rid]!; idx++) {
            final rowId = md5sum('$rid:$idx');
            await adminCall('DELETE',
                '/tablesdb/kinnee/tables/registry_transactions/rows/$rowId',
                optional: true);
          }
          await adminCall('DELETE', '/tablesdb/kinnee/tables/registries/rows/$rid',
              optional: true);
        }
        for (final path in [
          rawPath,
          invitationPath,
          'invitations/orphan-$runId/approvals',
        ]) {
          final rowId = md5sum(path);
          await adminCall('DELETE',
              '/tablesdb/kinnee/tables/raw_storage/rows/$rowId',
              optional: true);
        }
        await adminCall('DELETE', '/users/$login', optional: true);
      }
      storage.dispose();
    });

    test('contract: uninitialized and unauthenticated writes are refused',
        timeout: testTimeout, () async {
      // Совсем неинициализированный экземпляр: не «фейковый успех» (#126),
      // а типизированный отказ.
      final fresh = AppwriteStorage();
      await expectLater(
        fresh.saveItems({'m': genesis}),
        throwsA(isA<RemoteStorageUnavailable>()
            .having((e) => e.code, 'code', 'not-initialized')),
      );
      await expectLater(
        fresh.readRegistry(registryId),
        throwsA(isA<RemoteStorageUnavailable>()
            .having((e) => e.code, 'code', 'not-initialized')),
      );
      expect(await fresh.saveRaw('x/$runId', {'k': 'v'}), isFalse,
          reason: 'raw-записи без очереди: не пишем и возвращаем false');
      expect(await fresh.getItem(id: 'x'), isNull,
          reason: 'чтение без init - «нет данных», не падение');

      // Инициализированный, но не доказавший личность: персистентная сессия
      // от прошлого запуска (может остаться от другого пользователя
      // устройства) недействительна.
      final noAuth = AppwriteStorage();
      expect(await noAuth.init(endpoint, anonKey: projectId), isTrue);
      await expectLater(
        noAuth.saveItems({'m': genesis}),
        throwsA(isA<RemoteStorageUnavailable>()
            .having((e) => e.code, 'code', 'not-authenticated')),
      );
      await expectLater(
        noAuth.readRegistry(registryId),
        throwsA(isA<RemoteStorageUnavailable>()
            .having((e) => e.code, 'code', 'not-authenticated')),
      );
      await expectLater(
        noAuth.deleteItems({'m': genesis}),
        throwsA(isA<RemoteStorageUnavailable>()
            .having((e) => e.code, 'code', 'not-authenticated')),
      );
      noAuth.dispose();
    });

    test('auth: wrong password and duplicate signup are typed exceptions',
        timeout: testTimeout, () async {
      // Неверный пароль - на ОТДЕЛЬНОМ экземпляре: auth при активной сессии
      // удаляет ее и создает заново (личность унаследованной сессии не
      // доказана), поэтому проверка на главном экземпляре разрушила бы его
      // сессию.
      final wrongAuth = AppwriteStorage();
      expect(await wrongAuth.init(endpoint, anonKey: projectId), isTrue);
      Object? authError;
      try {
        await wrongAuth.auth(login, 'wrong-password');
      } catch (e) {
        authError = e;
      }
      expect(authError, isA<InvalidCredentialException>());
      wrongAuth.dispose();

      final duplicate = AppwriteStorage();
      expect(await duplicate.init(endpoint, anonKey: projectId), isTrue);
      // Cloud может вернуть 429 на POST /account раньше проверки
      // существования (окно > 8 минут, шаг 46) - в лимитированной среде
      // допускаем документированный rate limit.
      Object? duplicateError;
      try {
        await duplicate.createUserAndAuth(login, password);
      } catch (e) {
        duplicateError = e;
      }
      // Cloud может вернуть 429 на POST /account раньше проверки
      // существования (окно > 8 минут, шаг 46); транспорт заворачивает его
      // в AuthNetworkException с сообщением сервера (кода/типа нет) -
      // матчим текст нечувствительно к регистру либо явный код.
      final isRateLimit = duplicateError is AuthNetworkException &&
          (duplicateError.message.toLowerCase().contains('rate limit') ||
              duplicateError.message.contains('429'));
      expect(
        duplicateError is UserAlreadyExistException || isRateLimit,
        isTrue,
        reason: 'дубликат регистрации = UserAlreadyExist, '
            'лимитированная среда = документированный 429 '
            '(получено: $duplicateError)',
      );
      duplicate.dispose();
    });

    test('auth with live session: old session replaced, identity re-proven',
        timeout: testTimeout, () async {
      // Персистентная сессия SDK переживает перезапуск процесса; сервер
      // запрещает вторую сессию (user_session_already_exists). Транспорт
      // удаляет недоказанную сессию и создает новую - как рестарт приложения
      // с живым cookie и повторным логином.
      expect(await storage.auth(login, password), isTrue);
      expect(storage.isReady, isTrue);
      expect(storage.authLogin, login);
    });

    test('genesis model: confirmed write and read back',
        timeout: testTimeout, () async {
      final confirmed = await storage.saveItems({genesisId: genesis});
      expect(confirmed, 1,
          reason: 'число возвращается только после ответа сервера '
              '(контракт транспорта)');

      final model = await storage.getItem(id: genesisId);
      expect(model, isA<User>());
      expect(model!.id, genesisId);
      expect((model as User).name, 'genesis tester');

      // Отсутствующая модель - «нет» (null), не отказ транспорта.
      expect(await storage.getItem(id: 'missing$runId'), isNull);
    });

    test('deletions: tombstone keys are removed from the stored JSON',
        timeout: testTimeout, () async {
      final model = User(id: deletableId, name: 'deletable');
      model.children['c1'] = 'Domain';
      model.children['c2'] = 'Task';
      expect(await storage.saveItems({deletableId: model}), 1);

      // Форма tombstones от repository._buildMapDeletions:
      // {modelId: {field: {ключи}}} - транспорт вычеркивает ключи из JSON
      // перед upsert (маркеры {id: ''} в нативный JSON не пишутся).
      final secondWrite = await storage.saveItems(
        {deletableId: model},
        deletions: {
          deletableId: {
            'children': {'c1'},
          },
        },
      );
      expect(secondWrite, 1);

      final readBack = await storage.getItem(id: deletableId) as User;
      expect(readBack.children.keys, ['c2'],
          reason: 'c1 вычеркнут, c2 уцелел');
    });

    test('registry: write, readRegistry, window',
        timeout: testTimeout, () async {
      // Транспорт пишет голову + ПОСЛЕДНЮЮ транзакцию (инкрементальная
      // семантика репозитория: реестр уходит через onlyLastTransaction) -
      // история накапливается последовательными записями.
      final registry = testRegistry(registryId, genesisId, 1);
      expect(await storage.saveItems({registryId: registry}), 1);
      registry.addNewTransaction(registry.lastTransaction!
          .next(login, 'integration test', 'update', ['m1'], '/test'));
      expect(await storage.saveItems({registryId: registry}), 1);
      registry.addNewTransaction(registry.lastTransaction!
          .next(login, 'integration test', 'update', ['m2'], '/test'));
      expect(await storage.saveItems({registryId: registry}), 1);

      // Дефолт count=1 - только последняя транзакция (семантика «последние
      // count», как в FirebaseStorage).
      final last = await storage.readRegistry(registryId);
      expect(last, isNotNull);
      expect(last!.lastTransactionIndex, 2);
      expect(last.transactions.keys.toSet(), {2});
      expect(last.parentId, genesisId);

      // Полное окно: head=2, count=3 -> idx {0,1,2}.
      final full = await storage.readRegistry(registryId, count: 3);
      expect(full!.transactions.keys.toSet(), {0, 1, 2});

      // Окно «последние count»: head=2, count=2 -> idx {1,2}.
      final window = await storage.readRegistry(registryId, count: 2);
      expect(window!.transactions.keys.toSet(), {1, 2});

      // Реестра нет - null (сверка реестров различает «нет» и отказ).
      expect(await storage.readRegistry('missing-registry-$runId'), isNull);
    });

    test('registry head collision: stale write detected, head intact',
        timeout: testTimeout, () async {
      // Устаревший клиент повторяет запись с индексом уже записанной
      // головы: remoteIdx >= наш -> коллизия (rebase), а не перезапись.
      final stale = testRegistry(registryId, genesisId, 3);
      await expectLater(
        storage.saveItems({registryId: stale}),
        throwsA(isA<RemoteStorageWriteCollision>()),
      );

      // Голова не изменилась.
      final read = await storage.readRegistry(registryId);
      expect(read!.lastTransactionIndex, 2);

      // Новая транзакция после ребейза проходит.
      final rebased = testRegistry(registryId, genesisId, 3)
        ..addNewTransaction(stale.transactions[2]!
            .next(login, 'integration test', 'update', ['m3'], '/test'));
      expect(await storage.saveItems({registryId: rebased}), 1);
      final after = await storage.readRegistry(registryId);
      expect(after!.lastTransactionIndex, 3);
    });

    test('raw: saveRaw, merge, saveRawChild, prefix scan',
        timeout: testTimeout, () async {
      expect(await storage.saveRaw(rawPath, {'a': 1}), isTrue);
      expect(await storage.readRaw(rawPath), {'a': 1});

      // merge - верхнеуровневое слияние (протокол приглашений пишет статус
      // слиянием; замена целиком стирала бы payload).
      expect(await storage.saveRaw(rawPath, {'b': 2}, merge: true), isTrue);
      expect(await storage.readRaw(rawPath), {'a': 1, 'b': 2});

      // Без merge - замена целиком (аналог set в RTDB).
      expect(await storage.saveRaw(rawPath, {'c': 3}), isTrue);
      expect(await storage.readRaw(rawPath), {'c': 3});

      // saveRawChild: голос дописывается в JSON записи-приглашения (как в
      // RTDB голоса читаются вместе с приглашением). Запись приглашения
      // сначала существует (протокол пишет payload через saveRaw).
      expect(
        await storage.saveRaw(invitationPath, {'id': 'i1', 'status': 'pending'}),
        isTrue,
      );
      expect(
        await storage.saveRawChild('$invitationPath/approvals/voter1', 'yes'),
        isTrue,
      );
      expect(await storage.readRaw(invitationPath), {
        'id': 'i1',
        'status': 'pending',
        'approvals': {'voter1': 'yes'},
      });
      // Второй голос - merge в ту же запись (read-modify-write).
      expect(
        await storage.saveRawChild('$invitationPath/approvals/voter2', 'no'),
        isTrue,
      );
      expect(await storage.readRaw(invitationPath), {
        'id': 'i1',
        'status': 'pending',
        'approvals': {'voter1': 'yes', 'voter2': 'no'},
      });

      // Без существующей записи-предка лист попадает в запись-родителя ЛИСТА
      // ('.../approvals'), а не приглашения - расхождение с комментарием
      // транспорта (фидбек шага 46: в проде путь не встречается, приглашение
      // всегда создано saveRaw'ом заранее).
      final orphanBase = 'invitations/orphan-$runId';
      expect(
        await storage.saveRawChild('$orphanBase/approvals/voter1', 'yes'),
        isTrue,
      );
      expect(await storage.readRaw('$orphanBase/approvals'), {
        'voter1': 'yes',
      });

      // Префиксная выборка (инбокс приглашений) видит запись с голосами.
      final prefix = await storage.readRawPrefix('invitations/$runId/');
      final approvals = prefix
          .map((json) => json['approvals'])
          .whereType<Map>()
          .map((m) => m.keys.toSet())
          .toList();
      expect(
        approvals.where((s) => s.containsAll({'voter1', 'voter2'})),
        isNotEmpty,
        reason: 'запись приглашения содержит оба голоса',
      );

      // Чтение отсутствующего пути - null.
      expect(await storage.readRaw('invitations/$runId/none'), isNull);
    });

    test('deleteItems: model removed, subsequent read is null',
        timeout: testTimeout, () async {
      expect(await storage.deleteItems({deletableId: null}), 1);
      expect(await storage.getItem(id: deletableId), isNull);
    });

    test('signOut: writes refused until re-auth',
        timeout: testTimeout, () async {
      await storage.signOut();
      expect(storage.isAuthenticated, isFalse);
      await expectLater(
        storage.saveItems({genesisId: genesis}),
        throwsA(isA<RemoteStorageUnavailable>()
            .having((e) => e.code, 'code', 'not-authenticated')),
      );
      // Повторный вход доказывает личность заново (персистентная сессия
      // удаляется при выходе - офлайн-логин следующего пользователя не
      // наследует личность прежнего).
      expect(await storage.auth(login, password), isTrue);
      expect(storage.isReady, isTrue);
    });

    test('realtime: registry head change arrives as event',
        timeout: testTimeout, () async {
      // Один слушатель: контроллер транспорта - одноподписочный поток,
      // второй listen на него невозможен.
      final events = <RegistryChangeEvent>[];
      final firstEvent = Completer<RegistryChangeEvent>();
      final stream = storage.watchRegistries([watchRegistryId]);
      final subscription = stream.listen((event) {
        events.add(event);
        if (!firstEvent.isCompleted && event.lastIndex != null) {
          firstEvent.complete(event);
        }
      });

      try {
        // Сокету Realtime время на подключение: первое событие после
        // подписки может быть потеряно при гонке с коннектом.
        await Future<void>.delayed(const Duration(seconds: 3));
        // Две транзакции: голова last_idx = 1.
        final registry = testRegistry(watchRegistryId, genesisId, 2);
        expect(await storage.saveItems({watchRegistryId: registry}), 1);

        final event = await firstEvent.future
            .timeout(const Duration(seconds: 30));
        expect(event.registryId, watchRegistryId);
        expect(event.lastIndex, 1);
        expect(events, isNotEmpty);
      } finally {
        await subscription.cancel();
      }
    });
  });
}
