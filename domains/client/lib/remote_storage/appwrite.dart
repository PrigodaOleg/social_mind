import 'dart:async';
import 'dart:convert';

import 'package:appwrite/appwrite.dart';
// SDK не экспортирует models.dart: типы Row/RowList нужны для аннотаций
// readRegistry (вывод типов тут недостаточен - значения до присваивания).
// Префикс 'aw', чтобы не путать с полем models (фабрики моделей) транспорта.
import 'package:appwrite/models.dart' as aw;
import 'package:flutter/foundation.dart' show visibleForTesting;
import 'package:hashlib/hashlib.dart';

import 'package:kinnee/repository/repository.dart';
import 'package:kinnee/remote_storage/remote_storage.dart';

/// Реализация RemoteStorage на Appwrite (TablesDB).
/// Структура таблиц (создается настройкой проекта, см. docs/ai/13-appwrite-setup.md):
///   kinnee.models                   (rowId = model.id, json: string - JSON)
///   kinnee.registries               (rowId = registry.id, parent_id, last_idx)
///   kinnee.registry_transactions    (rowId = md5("$registryId:$idx"), registry_id, idx, json: string - JSON)
///   kinnee.raw_storage              (rowId = md5(path), path, json: string - JSON)
///
/// JSON-колонка называется `json`, а не `data`: ответы строк Appwrite 2.8
/// ПЛОСКИЕ (колонки верхним уровнем рядом с $id), а ключ верхнего уровня
/// `data` в этих ответах зарезервирован под обертку атрибутов строки в
/// моделях SDK (Row.fromMap: `data: map['data'] ?? map`) - колонка с именем
/// `data` роняет разбор ответа (String вместо Map).
///
/// Контракт транспорта («запись подтверждена сервером или брошено исключение»,
/// см. [RemoteStorageUnavailable]) реализован по образцу FirebaseStorage:
/// - `saveItems`/`deleteItems` возвращают количество только после ответа
///   сервера; неготовность транспорта - [RemoteStorageUnavailable] (пачка
///   остается в очереди до следующего цикла), отказ доступа -
///   [RemoteStorageWriteCollision] (откат правок). Фейковый успех = тихая
///   потеря данных (класс бага «синк умирает молча», #126).
/// - Чтения различают «нет» (null) и «не удалось прочитать»
///   ([RemoteStorageUnavailable]): сверка реестров по ошибке чтения
///   отменяется, а не сбрасывает локальную копию на пустую голову.
///
/// JSON моделей хранится в нативной форме (списки - списками): форма маркеров
/// RTDB (`{id: ''}`) - артефакт его способа хранения, у TablesDB нормализация
/// не нужна ([ModelFactory.jsonListPaths] этот транспорт не использует).
///
/// Отличия от SupabaseStorage:
/// - TablesDB не умеет условный UPDATE по фильтру, поэтому коллизия головы
///   реестра детектируется чтением last_idx ДО записи (optimistic). Окно гонки
///   между чтением и записью закрывается серверной Appwrite Function - см.
///   docs/ai/13-appwrite-setup.md, раздел «Коллизии».
/// - JSON-поля хранятся как строки (jsonEncode/jsonDecode): string-атрибуты
///   есть во всех версиях Appwrite, json-атрибуты - только в свежих. Колонка
///   называется `json` - см. шапку класса (зарезервированное имя `data`).
class AppwriteStorage extends RemoteStorage {
  AppwriteStorage();

  static const databaseId = 'kinnee';
  static const _emailSuffix = '@a.aa';

  /// Таймаут one-shot операции транспорта (чтения и подтверждаемой записи) -
  /// по образцу FirebaseStorage: HTTP-клиент SDK собственного таймаута не
  /// ставит, и Future может не завершиться никогда. Нет ответа за таймаут =
  /// операция не подтверждена: чтение - отказ (сверка отменяется), запись -
  /// «не подтверждена сервером» (пачка остается в очереди, ретрай по
  /// расписанию репозитория).
  static const _opTimeout = Duration(seconds: 30);

  Client? _client;
  TablesDB? _tables;
  Account? _account;
  Realtime? _realtime;
  bool _ready = false;

  /// Логин, под которым этот экземпляр успешно авторизован (auth или
  /// createUserAndAuth). Сессия Appwrite персистентна (SDK хранит ее между
  /// запусками): после перезапуска процесса сессия жива, но принадлежность
  /// ее текущему пользователю устройства не доказана - писать и сверять
  /// реестры под ней нельзя (контракт FirebaseStorage: prod-инцидент
  /// POCO/P20 17.12.2026 - офлайн-логин нового пользователя унаследовал
  /// сессию прежнего, правила отвергли запись User-модели не-владельцем).
  String? _authLogin;

  /// Личность доказана в этом процессе (успешный auth/createUserAndAuth).
  bool _authenticated = false;

  /// Состояние «соединено и готово к подтверждаемым записям» - переходы
  /// авторизации (успешный вход, выход). Собственного состояния сокета
  /// Realtime SDK 29 наружу не отдает, сетевые сбои поверх сообщаются
  /// операционными ошибками ([RemoteStorageUnavailable]).
  final _connectionController = StreamController<bool>.broadcast();

  bool get _connectionState =>
      _ready && _authenticated && _authLogin != null;

  void _notifyConnectionState() {
    if (!_connectionController.isClosed) {
      _connectionController.add(_connectionState);
    }
  }

  /// Тестовые доступы к сервисам SDK: контракт транспорта покрывается
  /// unit-тестами на подставках (реальный инстанс Appwrite не нужен, CI
  /// Appwrite-джобу не исполняет) - по образцу debugConnected/debugAuthLogin
  /// FirebaseStorage.
  @visibleForTesting
  set debugTables(TablesDB value) => _tables = value;

  /// Тестовый доступ к аккаунту SDK (см. [debugTables]).
  @visibleForTesting
  set debugAccount(Account value) => _account = value;

  /// Тестовый доступ к Realtime SDK (см. [debugTables]).
  @visibleForTesting
  set debugRealtime(Realtime value) => _realtime = value;

  Client get client {
    if (_client == null) {
      throw StateError('AppwriteStorage is not initialized');
    }
    return _client!;
  }

  TablesDB get tables {
    if (_tables == null) {
      throw StateError('AppwriteStorage is not initialized');
    }
    return _tables!;
  }

  Account get account {
    if (_account == null) {
      throw StateError('AppwriteStorage is not initialized');
    }
    return _account!;
  }

  @override
  bool get isConnected => _ready;

  @override
  bool get isAuthenticated => _ready && _authenticated;

  @override
  String? get authLogin => _authLogin;

  /// Поверх базового (isConnected && isAuthenticated) требует и личности,
  /// доказанной в этом процессе: персистентная сессия Appwrite может
  /// остаться от другого пользователя устройства - сверять реестры и писать
  /// под ней нельзя.
  @override
  bool get isReady => super.isReady && _authLogin != null;

  /// Чтения - one-shot HTTP с таймаутом: ошибка чтения бросается
  /// ([readRegistry]), «реестра нет» - null. Отдельного флага соединения у
  /// транспорта нет - неготовность выражается самим отказом.
  @override
  bool get canReadRegistries => isReady;

  /// Поток состояния соединения: подписчик сразу получает текущее значение,
  /// затем изменения (переходы авторизации). Обычный broadcast терял первое
  /// значение - см. FirebaseStorage.connection.
  @override
  Stream<bool> get connection => Stream<bool>.multi((controller) {
    controller.add(_connectionState);
    final subscription = _connectionController.stream.listen(
      controller.add,
      onError: controller.addError,
      onDone: controller.close,
    );
    controller.onCancel = subscription.cancel;
  }, isBroadcast: true);

  @override
  // params/appName из QR storageJoin (шаг 11) AppwriteTransport в v1 не
  // использует: подключение второго инстанса - шаг включения Appwrite.
  Future<bool> init(
    String instance, {
    String? anonKey,
    Map<String, String>? params,
    String? appName,
  }) async {
    // instance - endpoint проекта Appwrite, например https://cloud.appwrite.io/v1
    // anonKey - ID проекта Appwrite (setProject).
    initUnconfigured = false;
    // Валидация instance: только https, без credentials в URL, host не пуст.
    // Защита от подключения к враждебному серверу по данным из QR.
    if (instance.isEmpty || instance.length > 256) {
      print('AppwriteStorage: invalid instance: $instance');
      return false;
    }
    final uri = Uri.tryParse(instance);
    if (uri == null ||
        !uri.hasScheme ||
        uri.scheme != 'https' ||
        uri.userInfo.isNotEmpty ||
        uri.host.isEmpty) {
      print('AppwriteStorage: instance must be a valid https URL: $instance');
      return false;
    }
    // ID проекта берется из явного аргумента или из окружения (--dart-define).
    final projectId = (anonKey != null && anonKey.isNotEmpty)
        ? anonKey
        : const String.fromEnvironment('APPWRITE_PROJECT_ID', defaultValue: '');
    if (projectId.isEmpty) {
      print(
        'AppwriteStorage: project id is not configured (APPWRITE_PROJECT_ID or remote_storages.Appwrite.anon_key)',
      );
      // Нет конфигурации сборки (не ошибка сети/кредов): tryLogin пропустит
      // такое хранилище, не валив логин (см. RemoteStorage.initUnconfigured).
      initUnconfigured = true;
      return false;
    }
    _client = Client(endPoint: instance).setProject(projectId);
    _tables = TablesDB(_client!);
    _account = Account(_client!);
    _realtime = Realtime(_client!);
    _ready = true;
    _notifyConnectionState();
    return true;
  }

  /// Таймаут one-shot операции ([_opTimeout]); [RemoteStorageUnavailable] с
  /// кодом 'unavailable': ретрай по расписанию репозитория, а не
  /// «неизвестная ошибка».
  Future<T> _withTimeout<T>(Future<T> future, String what) =>
      future.timeout(_opTimeout, onTimeout: () {
        throw RemoteStorageUnavailable('unavailable', '$what timeout');
      });

  /// last_idx из Appwrite может прийти как int или как строка (сериализация).
  int? _toInt(dynamic value) {
    if (value is int) return value;
    if (value is num) return value.toInt();
    if (value is String) return int.tryParse(value);
    return null;
  }

  /// Машиночитаемый код ошибки для [RemoteStorageUnavailable]: HTTP-статус,
  /// а без него - тип ошибки Appwrite.
  String _codeOf(AppwriteException e) {
    if (e.code != null && e.code != 0) return e.code.toString();
    return e.type ?? 'unknown';
  }

  /// Декодирование JSON-поля (хранится строкой; терпимо и к готовой Map -
  /// если атрибут таблицы создан как json-тип, Appwrite вернет Map).
  Map<String, dynamic>? _decodeJsonField(dynamic value) {
    if (value is Map) return Map<String, dynamic>.from(value);
    if (value is String && value.isNotEmpty) {
      try {
        final decoded = jsonDecode(value);
        if (decoded is Map) return Map<String, dynamic>.from(decoded);
      } catch (e) {
        print('AppwriteStorage: failed to decode json field: $e');
      }
    }
    return null;
  }

  /// rowId для raw_storage/registry_transactions: пути и составные ключи
  /// не влезают в ограничения rowId Appwrite (36 символов, [a-zA-Z0-9-_]),
  /// поэтому rowId - md5-хеш от них (детерминированный => идемпотентный upsert).
  String _rowIdForKey(String key) => md5sum(key);

  /// Отсутствие объекта: у Appwrite это и HTTP 404, и тип row_not_found
  /// (встречается с code: 0 у самостоятельных развертываний).
  bool _isNotFound(AppwriteException e) =>
      e.code == 404 || e.type == 'row_not_found';

  /// Сопоставление ошибок Appwrite на отказ доступа (аналог RLS-отказа
  /// в SupabaseStorage и permission-denied в FirebaseStorage).
  bool _isAccessDenied(AppwriteException e) {
    if (e.code == 401 || e.code == 403) return true;
    final type = e.type ?? '';
    return type == 'general_access_forbidden' ||
        type == 'user_unauthorized' ||
        type == 'collection_forbidden' ||
        type == 'database_forbidden';
  }

  /// Запись вызывается только авторизованным в этом процессе клиентом:
  /// запрос без аккаунта получает 401, а тот для репозитория неотличим от
  /// «нет прав» - он откатил бы валидные правки как «коллизию» (класс бага
  /// из ревью #117: запись до завершения auth()).
  void _ensureWritable() {
    if (!_ready) throw const RemoteStorageUnavailable('not-initialized');
    if (!isAuthenticated || _authLogin == null) {
      throw const RemoteStorageUnavailable('not-authenticated');
    }
  }

  /// Маппинг исключений записи в типизированные ошибки контракта: отказ
  /// доступа - коллизия (откат правок), сессия, потерянная в полете, - «нет
  /// аккаунта» (пачка ждет авторизации, откат недопустим), сеть/сервер -
  /// недоступность (пачка остается в очереди).
  Never _mapWriteError(Object error) {
    // Свои типизированные ошибки (коллизия из optimistic-проверки головы,
    // таймауты) пробрасываются как есть - оборачивать их в Unavailable
    // нельзя: репозиторий различает коды (коллизия - откат правок).
    if (error is RemoteStorageWriteCollision) throw error;
    if (error is RemoteStorageUnavailable) throw error;
    if (error is AppwriteException) {
      if (_isAccessDenied(error)) {
        if (!isAuthenticated || _authLogin == null) {
          throw RemoteStorageUnavailable('not-authenticated', error.type);
        }
        throw RemoteStorageWriteCollision(
          error.message ?? error.type ?? '',
          0,
        );
      }
      throw RemoteStorageUnavailable(_codeOf(error), error.message);
    }
    print('Unknown Appwrite Error: $error');
    throw RemoteStorageUnavailable('unknown', error.toString());
  }

  @override
  Future<bool> createUserAndAuth(String login, String password) async {
    if (!_ready) {
      print('AppwriteStorage: not initialized, createUserAndAuth skipped');
      return false;
    }
    final email = '$login$_emailSuffix';
    try {
      await _withTimeout(
        account.create(userId: login, email: email, password: password),
        'account create',
      );
    } on AppwriteException catch (e) {
      if (e.type == 'user_already_exists') {
        throw UserAlreadyExistException();
      }
      throw AuthNetworkException(e.message ?? e.type ?? e.toString());
    } on RemoteStorageUnavailable {
      rethrow;
    } catch (e) {
      throw AuthNetworkException(e.toString());
    }
    return _startSession(login, email, password, 'session create');
  }

  @override
  Future<bool> auth(String login, String password) async {
    if (!_ready) {
      print('AppwriteStorage: not initialized, auth skipped');
      return false;
    }
    return _startSession(login, '$login$_emailSuffix', password, 'auth');
  }

  /// Создание сессии и фиксация доказанной личности ([_authenticated],
  /// [_authLogin]). Персистентная сессия SDK (cookie jar переживает перезапуск
  /// процесса) запрещает вторую сессию (`user_session_already_exists`):
  /// личность активной сессии не доказана этим процессом - писать и читать
  /// под ней нельзя (см. [isReady]), поэтому она удаляется и сессия создается
  /// заново под введенными данными (логин после краша без logout).
  Future<bool> _startSession(
      String login, String email, String password, String what) async {
    try {
      return await _openSession(login, email, password, what);
    } on AppwriteException catch (e) {
      if (e.type != 'user_session_already_exists') {
        if (e.type == 'user_invalid_credentials' ||
            e.type == 'invalid_credentials' ||
            e.type == 'user_not_found') {
          throw InvalidCredentialException();
        }
        throw AuthNetworkException(e.message ?? e.type ?? e.toString());
      }
      try {
        await _withTimeout(
          account.deleteSession(sessionId: 'current'),
          'session delete',
        );
      } catch (_) {
        // Нет активной сессии/нет сети: повтор ниже ответит точной ошибкой.
      }
      try {
        return await _openSession(login, email, password, '$what retry');
      } on AppwriteException catch (retry) {
        if (retry.type == 'user_invalid_credentials' ||
            retry.type == 'invalid_credentials' ||
            retry.type == 'user_not_found') {
          throw InvalidCredentialException();
        }
        throw AuthNetworkException(
            retry.message ?? retry.type ?? retry.toString());
      } on RemoteStorageUnavailable {
        rethrow;
      } catch (e) {
        throw AuthNetworkException(e.toString());
      }
    } on RemoteStorageUnavailable {
      rethrow;
    } catch (e) {
      throw AuthNetworkException(e.toString());
    }
  }

  Future<bool> _openSession(
      String login, String email, String password, String what) async {
    final session = await _withTimeout(
      account.createEmailPasswordSession(email: email, password: password),
      what,
    );
    _authenticated = true;
    _authLogin = login;
    _notifyConnectionState();
    return session.current;
  }

  @override
  Future<bool> updateUserPassword(
    String login,
    String oldPassword,
    String newPassword,
  ) async {
    if (!_ready) {
      print('AppwriteStorage: not initialized, updateUserPassword skipped');
      return false;
    }
    // Переавторизуемся со старым паролем и меняем его на новый; ошибки
    // маппируются так же, как в auth (неверные данные - InvalidCredential).
    try {
      await _withTimeout(
        account.createEmailPasswordSession(
          email: '$login$_emailSuffix',
          password: oldPassword,
        ),
        'reauth for password change',
      );
      await _withTimeout(
        account.updatePassword(password: newPassword, oldPassword: oldPassword),
        'password change',
      );
      // Сессия после переавторизации со старым паролем доказана этим же
      // процессом: фиксируем личность, как в auth().
      _authenticated = true;
      _authLogin = login;
      _notifyConnectionState();
      return true;
    } on AppwriteException catch (e) {
      if (e.type == 'user_invalid_credentials' ||
          e.type == 'invalid_credentials' ||
          e.type == 'user_not_found') {
        throw InvalidCredentialException();
      }
      throw AuthNetworkException(e.message ?? e.type ?? e.toString());
    } on RemoteStorageUnavailable {
      rethrow;
    } catch (e) {
      throw AuthNetworkException(e.toString());
    }
  }

  @override
  Future<void> signOut() async {
    // Сессия Appwrite персистентна: без удаления текущей сессии следующий
    // логин (особенно офлайн, где auth не отвечает) наследовал бы личность
    // предыдущего пользователя устройства. Личность снимается до запроса:
    // с этого момента записи недопустимы независимо от ответа сервера.
    _authenticated = false;
    _authLogin = null;
    _notifyConnectionState();
    if (!_ready) return;
    try {
      await _withTimeout(
        account.deleteSession(sessionId: 'current'),
        'session delete',
      );
    } catch (e) {
      // Выход не должен падать: сессия без аккаунта (уже удалена, нет сети)
      // - локального состояния это не меняет.
      print('AppwriteStorage: signOut failed: $e');
    }
  }

  @override
  void dispose() {
    // Подписки реестров repository снимает до dispose (cancel -> onCancel);
    // disconnect здесь - уборка оставшегося (сокет и все подписки).
    _realtime?.disconnect();
    if (!_connectionController.isClosed) _connectionController.close();
  }

  @override
  Future<dynamic> getItem({required String id}) async {
    // Пустой id - мусорный запрос из list-полей с дефолтом '' (как в
    // FirebaseStorage): не читаем, а не падаем на ограничениях rowId.
    if (id.isEmpty) return null;
    if (!_ready) {
      print('AppwriteStorage: not initialized, getItem($id) skipped');
      return null;
    }
    try {
      final row = await _withTimeout(
        tables.getRow(databaseId: databaseId, tableId: 'models', rowId: id),
        'model read',
      );
      final json = _decodeJsonField(row.data['json']);
      // Строка есть, а данных в ней нет (поврежденная запись): данные -
      // не транспорт. «Модели нет» - null, как и для отсутствующей строки.
      if (json == null || !json.containsKey('type')) return null;
      // Тип неизвестен этой версии клиента (запись от новее/старее сборки):
      // модель пропускается, не ошибка транспорта.
      return models[json['type']]?.call(json);
    } on AppwriteException catch (e) {
      if (_isNotFound(e)) return null; // модели нет - нормальный ответ
      // «Не удалось прочитать» не маскируется под «нет»: sync отличит отказ
      // транспорта от удаления и перечитает объект следующим циклом.
      throw RemoteStorageUnavailable(_codeOf(e), 'getItem($id) failed');
    } on RemoteStorageUnavailable {
      rethrow;
    } catch (error) {
      // Расхождение формы JSON с моделью этой сборки - тоже не «нет».
      throw RemoteStorageUnavailable('unknown', 'getItem($id): $error');
    }
  }

  @override
  Future<Map<String, Model>> getItems(List ids) async {
    Map<String, Model> items = {};
    if (!_ready) {
      print('AppwriteStorage: not initialized, getItems(${ids.length}) skipped');
      return items;
    }
    for (final id in ids) {
      if (id is! String || id.isEmpty) continue;
      // Ошибка чтения одного объекта - отказ всего чтения хранилища:
      // репозиторий пометит объекты непрочитанными (failed) и перечитает
      // следующим циклом; null здесь означал бы «удалено на сервере».
      final item = await getItem(id: id);
      if (item != null) items[id] = item;
    }
    return items;
  }

  @override
  Future<int> saveItems(
    Map<String, dynamic> items, {
    Map<String, Map<String, Set<String>>> deletions = const {},
  }) async {
    // Контракт: число возвращается только при подтверждённой сервером записи,
    // иначе - типизированное исключение ([_ensureWritable], [_mapWriteError]).
    _ensureWritable();
    try {
      for (var entry in items.entries) {
        final item = entry.value;
        if (item is Model) {
          final json = item.toJson();
          _applyDeletions(json, item.id, deletions[item.id]);
          await _withTimeout(
            tables.upsertRow(
              databaseId: databaseId,
              tableId: 'models',
              rowId: item.id,
              data: {'json': jsonEncode(json)},
            ),
            'model write',
          );
        } else if (item is Registry) {
          await _saveRegistryTransactionally(item);
        }
      }
    } catch (error) {
      _mapWriteError(error);
    }
    return items.length;
  }

  /// Tombstones map-полей (удалённые ключи списков от unlink/removeTask,
  /// форма из repository._buildMapDeletions: {modelId: {field: {ключи}}}).
  ///
  /// Модель хранится целиком в строке `data`, и upsert заменяет строку
  /// целиком - удалённые ключи исчезают вместе с заменой, поэтому
  /// tombstone-маркеры RTDB (`{id: ''}`) в нативный JSON НЕ пишутся: маркер
  /// в map-поле (children[$key] = '') доехал бы до `fromJson` чужого
  /// устройства «призраком» (битая ссылка вместо значения). Применение
  /// удалений здесь - вычёркивание ключей из JSON перед записью: страховка
  /// контракта на случай расхождения (мутация модели между toJson слоя
  /// моделей и записью транспорта).
  void _applyDeletions(
    Map<String, dynamic> json,
    String modelId,
    Map<String, Set<String>>? deletionsForModel,
  ) {
    if (deletionsForModel == null || deletionsForModel.isEmpty) return;
    for (final entry in deletionsForModel.entries) {
      final field = json[entry.key];
      if (field is! Map) continue;
      final keys = field.keys.map((k) => k.toString()).toList();
      for (final key in keys) {
        if (entry.value.contains(key)) field.remove(key);
      }
    }
  }

  /// Запись транзакции реестра. Порядок:
  /// 0) чтение удаленной головы: если last_idx >= нашему - коллизия
  ///    (клиент сделает rebase);
  /// 1) идемпотентный upsert строки головы (last_idx);
  /// 2) идемпотентный upsert строки транзакции.
  /// Если процесс упадет между шагами - повторная попытка перезапишет те же
  /// строки (rowId детерминированные).
  ///
  /// ВАЖНО: TablesDB не поддерживает условный UPDATE, поэтому шаг 0 -
  /// optimistic-проверка. Параллельные писцы могут оба пройти проверку;
  /// строгая семантика требует серверной Function - см.
  /// docs/ai/13-appwrite-setup.md, раздел «Коллизии».
  Future<void> _saveRegistryTransactionally(Registry registry) async {
    // Map реестра может прийти из Isar в любом порядке - голова всегда max.
    final lastTransactionIndex = registry.lastTransactionIndex;
    if (lastTransactionIndex == null) return;
    // 0. Читаем удаленную голову. Отсутствие строки - норма (реестра еще нет).
    int remoteIdx = -1;
    try {
      final head = await _withTimeout(
        tables.getRow(
          databaseId: databaseId,
          tableId: 'registries',
          rowId: registry.id!,
        ),
        'registry head read',
      );
      remoteIdx = _toInt(head.data['last_idx']) ?? -1;
    } on AppwriteException catch (e) {
      if (!_isNotFound(e)) rethrow;
    }
    if (remoteIdx >= lastTransactionIndex) {
      // Удаленная голова ушла вперед - коллизия.
      throw RemoteStorageWriteCollision('registry head moved forward', 0);
    }
    // 1. Upsert головы.
    await _withTimeout(
      tables.upsertRow(
        databaseId: databaseId,
        tableId: 'registries',
        rowId: registry.id!,
        data: {
          'parent_id': registry.parentId,
          'last_idx': lastTransactionIndex,
        },
      ),
      'registry head write',
    );
    // 2. Идемпотентный upsert транзакции (rowId = md5("$id:$idx")).
    await _withTimeout(
      tables.upsertRow(
        databaseId: databaseId,
        tableId: 'registry_transactions',
        rowId: _rowIdForKey('${registry.id}:$lastTransactionIndex'),
        data: {
          'registry_id': registry.id,
          'idx': lastTransactionIndex,
          'json': jsonEncode(
            registry.transactions[lastTransactionIndex]!.toJson(),
          ),
        },
      ),
      'registry transaction write',
    );
  }

  @override
  Future<int> deleteItems(Map<String, dynamic> items) async {
    // Тот же контракт, что у saveItems (см. [_ensureWritable],
    // [_mapWriteError]).
    _ensureWritable();
    try {
      for (final id in items.keys) {
        try {
          await _withTimeout(
            tables.deleteRow(
              databaseId: databaseId,
              tableId: 'models',
              rowId: id,
            ),
            'model delete',
          );
        } on AppwriteException catch (e) {
          // Уже удалена другим устройством/попыткой - цель удаления
          // достигнута, пачка не падает.
          if (!_isNotFound(e)) rethrow;
        }
      }
    } catch (error) {
      _mapWriteError(error);
    }
    return items.length;
  }

  @override
  Future<Registry?> readRegistry(String id, {int count = 1}) async {
    if (!_ready) {
      // Не «реестра нет», а «чтение не удалось»: сверка реестров различает
      // эти случаи (ошибка = отмена, null = сброс локальной копии).
      throw const RemoteStorageUnavailable('not-initialized');
    }
    if (!isReady) {
      // Чтение без доказанной личности отвечает 401, неотличимый от «нет» -
      // а null здесь запускает деструктивный сброс локальной копии.
      throw const RemoteStorageUnavailable('not-authenticated');
    }
    final aw.Row head;
    try {
      head = await _withTimeout(
        tables.getRow(databaseId: databaseId, tableId: 'registries', rowId: id),
        'registry head read',
      );
    } on AppwriteException catch (e) {
      if (_isNotFound(e)) return null; // реестра еще нет в удаленном хранилище
      throw RemoteStorageUnavailable(_codeOf(e), 'readRegistry($id) failed');
    } on RemoteStorageUnavailable {
      rethrow;
    }
    final lastIdx = _toInt(head.data['last_idx']) ?? -1;
    final transactions = <String, dynamic>{};
    if (lastIdx >= 0) {
      // Потолок окна - как в FirebaseStorage: не больше ста последних
      // транзакций, хвост семантики «последние count» сохранен.
      final window = count < 1 ? 1 : (count > 100 ? 100 : count);
      final from = lastIdx - window + 1 < 0 ? 0 : lastIdx - window + 1;
      final aw.RowList rows;
      try {
        rows = await _withTimeout(
          tables.listRows(
            databaseId: databaseId,
            tableId: 'registry_transactions',
            queries: [
              Query.equal('registry_id', id),
              Query.greaterThanEqual('idx', from),
              Query.orderAsc('idx'),
              Query.limit(window),
            ],
          ),
          'registry transactions read',
        );
      } on AppwriteException catch (e) {
        throw RemoteStorageUnavailable(
          _codeOf(e),
          'readRegistry($id) transactions failed',
        );
      } on RemoteStorageUnavailable {
        rethrow;
      }
      for (final row in rows.rows) {
        final data = _decodeJsonField(row.data['json']);
        if (data == null) continue; // поврежденная строка: пропущена с логом
        final idx = _toInt(row.data['idx']);
        if (idx == null) continue; // без индекса строка не адресуется
        transactions['$idx'] = data;
      }
    }
    return Registry.fromJson({
      'metadata': {'id': id, 'parentId': head.data['parent_id'] ?? ''},
      'transactions': transactions,
    });
  }

  @override
  Future<Map<String, Registry>> readRegistries({
    List<String>? ids,
    List<(String id, int? count)>? idsCounts,
    int count = 1,
  }) async {
    final registries = <String, Registry>{};
    final requests = idsCounts ?? [for (final id in (ids ?? [])) (id, count)];
    for (final (id, c) in requests) {
      try {
        final registry = await readRegistry(id, count: c ?? count);
        if (registry != null) registries[id] = registry;
      } catch (e) {
        // Классификация коллизий переживает отказ одного реестра
        // (неконклюзивное чтение); сверка реестров читает адресно через
        // readRegistry и отменяется по ошибке.
        print('readRegistry($id) error: $e');
      }
    }
    return registries;
  }

  @override
  Stream<RegistryChangeEvent> watchRegistries(List<String> ids) {
    final controller = StreamController<RegistryChangeEvent>();
    if (!_ready) {
      print('AppwriteStorage: not initialized, watchRegistries skipped');
      // Закрытый stream: подписчики не повиснут в ожидании событий.
      controller.close();
      return controller.stream;
    }
    final subscriptions = <RealtimeSubscription>[];
    for (final id in ids) {
      // Пустой id дал бы мусорный канал вместо подписки.
      if (id.isEmpty) continue;
      final table = Channel.tablesdb(databaseId).table('registries');
      // Сервер 2.8 при записи через upsertRow шлет событие `.upsert`
      // (не `.create`/`.update` - подписка на них события не доставляет,
      // найдено интеграцией с реальным инстансом, шаг 46); create/update
      // оставлены для вариантов записи/серверов, где upsert не используется.
      final subscription = _realtime!.subscribe([
        table.row(id).upsert(),
        table.row(id).create(),
        table.row(id).update(),
      ]);
      subscription.stream.listen((event) {
        final payload = event.payload;
        controller.add(RegistryChangeEvent(id, _toInt(payload['last_idx'])));
      }, onError: controller.addError);
      subscriptions.add(subscription);
    }
    controller.onCancel = () async {
      // close() снимает только свою подписку; сокет SDK закрывает сам, когда
      // активных подписок не осталось - в том числе подписок параллельных
      // watchRegistries этого хранилища. Раньше здесь был
      // _realtime.disconnect(): он рвал общий сокет всех подписок, и живые
      // потоки событий замолкали.
      for (final sub in subscriptions) {
        await sub.close();
      }
    };
    return controller.stream;
  }

  @override
  Future<bool> saveRaw(
    String path,
    Map<String, dynamic> json, {
    bool merge = false,
  }) async {
    // Контракт в форме bool (true - сервер подтвердил): у raw-записей
    // (push_tokens, приглашения) очереди с повтором нет, поэтому без
    // доказанной личности не пишем вовсе - запрос был бы отвергнут.
    if (!_ready || !isAuthenticated || _authLogin == null) {
      print('AppwriteStorage: raw write deferred (not-authenticated)');
      return false;
    }
    try {
      var data = json;
      if (merge) {
        // merge - верхнеуровневое слияние (аналог update() RTDB):
        // отсутствующие в json ключи остаются на месте. Протокол
        // приглашений пишет статус слиянием - замена целиком стирала бы
        // payload приглашения. Чтение не удается - запись отменяется
        // ([_readRawRecord] бросает): слияние в пустоту ({...json} без
        // существующего) стерло бы соседние ключи.
        final stored = await _readRawRecord(path);
        if (stored != null) data = {...stored, ...json};
      }
      await _withTimeout(
        tables.upsertRow(
          databaseId: databaseId,
          tableId: 'raw_storage',
          rowId: _rowIdForKey(path),
          data: {'path': path, 'json': jsonEncode(data)},
        ),
        'raw write',
      );
      return true;
    } on AppwriteException catch (e) {
      print('AppwriteStorage: raw write rejected (${_codeOf(e)})');
      return false;
    } on RemoteStorageUnavailable catch (e) {
      print('AppwriteStorage: raw write deferred (${e.code})');
      return false;
    } catch (e) {
      print('AppwriteStorage: saveRaw error: $e');
      return false;
    }
  }

  /// Читает запись raw_storage по точному пути. null - записи нет;
  /// ошибка транспорта - исключение (сливающий запись вызывающий отменяет
  /// запись, чтобы не стереть соседние ключи «слиянием в пустоту»).
  Future<Map<String, dynamic>?> _readRawRecord(String path) async {
    final rows = await _withTimeout(
      tables.listRows(
        databaseId: databaseId,
        tableId: 'raw_storage',
        queries: [Query.equal('path', path), Query.limit(1)],
      ),
      'raw read',
    );
    if (rows.rows.isEmpty) return null;
    return _decodeJsonField(rows.rows.first.data['json']);
  }

  @override
  Future<bool> saveRawChild(String path, Object? value) async {
    if (!_ready || !isAuthenticated || _authLogin == null) {
      print('AppwriteStorage: raw write deferred (not-authenticated)');
      return false;
    }
    try {
      final segments = path.split('/').where((s) => s.isNotEmpty).toList();
      // Raw-пути всегда «запись/.../лист»: односегментный путь не имеет
      // записи-предка и листа одновременно.
      if (segments.length < 2) return false;
      // Запись листа в нативной форме RTDB-пути: ищем БЛИЖАЙШИЙ
      // существующий префикс пути (запись raw_storage) и досетиваем
      // оставшиеся сегменты внутри его JSON. 'invitations/<id>/approvals/
      // <voter>' дописывается в JSON записи 'invitations/<id>' (голоса
      // читаются вместе с приглашением, как в RTDB), а не отдельной
      // строкой, которую читатель приглашения никогда не увидит.
      // Read-modify-write не атомарен: параллельные голоса могут затирать
      // друг друга (ограничение - docs/ai/13-appwrite-setup.md, «Коллизии»).
      for (var split = segments.length - 1; split >= 1; split--) {
        final recordPath = segments.sublist(0, split).join('/');
        final existing = await _readRawRecord(recordPath);
        if (existing == null) continue;
        final nested = segments.sublist(split);
        var node = existing;
        for (var i = 0; i < nested.length - 1; i++) {
          final next = node[nested[i]];
          node[nested[i]] = next is Map
              ? Map<String, dynamic>.from(next)
              : <String, dynamic>{};
          node = node[nested[i]] as Map<String, dynamic>;
        }
        node[nested.last] = value;
        return await saveRaw(recordPath, existing);
      }
      // Ни одного существующего префикса нет - создаем запись по
      // родительскому пути с единственным ключом-листом.
      final parentPath = segments.sublist(0, segments.length - 1).join('/');
      return await saveRaw(parentPath, {segments.last: value});
    } catch (e) {
      print('AppwriteStorage: saveRawChild error: $e');
      return false;
    }
  }

  @override
  Future<Map<String, dynamic>?> readRaw(String path) async {
    if (!_ready) {
      print('AppwriteStorage: not initialized, readRaw($path) skipped');
      return null;
    }
    try {
      final rows = await _withTimeout(
        tables.listRows(
          databaseId: databaseId,
          tableId: 'raw_storage',
          queries: [Query.equal('path', path), Query.limit(1)],
        ),
        'raw read',
      );
      if (rows.rows.isNotEmpty) {
        return _decodeJsonField(rows.rows.first.data['json']);
      }
    } catch (e) {
      print('AppwriteStorage: readRaw error: $e');
    }
    return null;
  }

  @override
  Future<List<Map<String, dynamic>>> readRawPrefix(String pathPrefix) async {
    if (!_ready) {
      print('AppwriteStorage: not initialized, readRawPrefix($pathPrefix) skipped');
      return const [];
    }
    final result = <Map<String, dynamic>>[];
    try {
      final rows = await _withTimeout(
        tables.listRows(
          databaseId: databaseId,
          tableId: 'raw_storage',
          queries: [Query.startsWith('path', pathPrefix), Query.limit(100)],
        ),
        'raw prefix read',
      );
      for (final row in rows.rows) {
        final json = _decodeJsonField(row.data['json']);
        if (json != null) result.add(json);
      }
    } catch (e) {
      print('AppwriteStorage: readRawPrefix error: $e');
    }
    return result;
  }
}
