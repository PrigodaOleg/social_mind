import 'dart:async';

import 'package:flutter/foundation.dart' show visibleForTesting;
import 'package:kinnee/repository/repository.dart';
import 'package:supabase_flutter/supabase_flutter.dart';

import 'package:kinnee/remote_storage/remote_storage.dart';
import 'package:kinnee/repository/models/models.dart';

/// Реализация RemoteStorage на Supabase (Postgres через PostgREST).
/// Структура таблиц (создается миграцией):
///   models(id text primary key, data jsonb)                     - сериализованные модели
///   registries(id text primary key, parent_id text, last_idx int) - реестры
///   registry_transactions(registry_id text, idx int, data jsonb, primary key (registry_id, idx))
///   raw_storage(path text primary key, data jsonb)              - приглашения, push-токены
///
/// Контракт транспорта («запись подтверждена сервером или брошено исключение»,
/// см. [RemoteStorageUnavailable]) реализован по образцу FirebaseStorage
/// и AppwriteStorage (#117):
/// - `saveItems`/`deleteItems` возвращают количество только после ответа
///   сервера; неготовность транспорта - [RemoteStorageUnavailable] (пачка
///   остается в очереди до следующего цикла), отказ доступа (RLS 42501) -
///   [RemoteStorageWriteCollision] (откат правок). Фейковый успех = тихая
///   потеря данных (класс бага «синк умирает молча», #126).
/// - Чтения различают «нет» (null) и «не удалось прочитать»
///   ([RemoteStorageUnavailable]): сверка реестров по ошибке чтения
///   отменяется, а не сбрасывает локальную копию на пустую голову.
/// - Личность доказана в этом процессе (auth/createUserAndAuth): сессия
///   Supabase персистентна и может остаться от предыдущего пользователя
///   устройства - под унаследованной сессией записи и сверка недопустимы.
///
/// JSON моделей хранится в нативной форме (jsonb, списки - списками): форма
/// маркеров RTDB (`{id: ''}`) - артефакт его способа хранения, нормализация
/// не нужна ([ModelFactory.jsonListPaths] этот транспорт не использует).
///
/// Коллизии головы реестра: у PostgREST есть условный UPDATE, поэтому
/// коллизия детектируется атомарно - UPDATE головы с условием
/// `.lt('last_idx', наш индекс)`, вернувший 0 строк, означает «удаленная
/// голова уже >= нашему» (row-level UPDATE в Postgres линеаризован:
/// два параллельных писца не могут оба сдвинуть голову с одного значения).
/// Окно гонки закрыто лучше, чем optimistic-чтением Appwrite: между чтением
/// головы и записью туда никто не успеет незаметно. Оставшееся окно -
/// падение процесса между сдвигом головы и записью транзакции: повторная
/// попытка получает коллизию «голова == нашему индексу» и ребейзится (у
/// Appwrite то же окно между его шагами 1 и 2). Отдельный upsert головы без
/// last_idx перед условным UPDATE нужен только для FK
/// (registry_transactions.registry_id -> registries.id) и голову не двигает.
class SupabaseStorage extends RemoteStorage {
  SupabaseStorage();

  SupabaseClient? _client;
  static bool _supabaseInitialized = false;
  bool _ready = false;

  /// Логин, под которым этот экземпляр успешно авторизован (auth или
  /// createUserAndAuth). Сессия Supabase персистентна (SDK хранит ее между
  /// запусками): после перезапуска процесса сессия жива, но принадлежность
  /// ее текущему пользователю устройства не доказана - писать и сверять
  /// реестры под ней нельзя (контракт FirebaseStorage: prod-инцидент
  /// POCO/P20 17.12.2026 - офлайн-логин нового пользователя унаследовал
  /// сессию прежнего, правила отвергли запись User-модели не-владельцем).
  String? _authLogin;

  /// Личность доказана в этом процессе (успешный auth/createUserAndAuth).
  bool _authenticated = false;

  /// Состояние «инициализировано и готово к подтверждаемым записям» -
  /// переходы авторизации (успешный вход, выход). Собственного состояния
  /// сокета Realtime SDK наружу не отдает, сетевые сбои поверх сообщаются
  /// операционными ошибками ([RemoteStorageUnavailable]) - чтения этого
  /// транспорта one-shot HTTP, а сокет Realtime SDK переподключается сам.
  final _connectionController = StreamController<bool>.broadcast();

  bool get _connectionState => _ready && _authenticated && _authLogin != null;

  void _notifyConnectionState() {
    if (!_connectionController.isClosed) {
      _connectionController.add(_connectionState);
    }
  }

  /// Тестовый доступ к клиенту SDK: контракт транспорта покрывается
  /// unit-тестами на подставках (реальный инстанс Supabase не нужен, CI
  /// гоняет их в общем `flutter test`). Значение - настоящий SupabaseClient,
  /// построенный с фейковым http.Client: весь трафик (REST и auth) SDK
  /// ведет через переданный httpClient, builders и разбор ошибок остаются
  /// настоящими. По образцу debugTables/debugAccount AppwriteStorage.
  @visibleForTesting
  set debugClient(SupabaseClient value) {
    _client = value;
    _ready = true;
    _notifyConnectionState();
  }

  SupabaseClient get client {
    if (_client == null) {
      throw StateError('SupabaseStorage is not initialized');
    }
    return _client!;
  }

  @override
  bool get isConnected => _ready;

  @override
  bool get isAuthenticated => _ready && _authenticated;

  @override
  String? get authLogin => _authLogin;

  /// Поверх базового (isConnected && isAuthenticated) требует и личности,
  /// доказанной в этом процессе: персистентная сессия Supabase может
  /// остаться от другого пользователя устройства - сверять реестры и писать
  /// под ней нельзя.
  @override
  bool get isReady => super.isReady && _authLogin != null;

  /// Чтения - one-shot HTTP без состояния соединения: неготовность
  /// выражается самим отказом ([RemoteStorageUnavailable]).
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
  // params/appName из QR storageJoin (шаг 11) SupabaseTransport в v1 не
  // использует: подключение второго инстанса - шаг включения Supabase.
  Future<bool> init(
    String instance, {
    String? anonKey,
    Map<String, String>? params,
    String? appName,
  }) async {
    // Сброс пометки на КАЖДОМ пути (контракт RemoteStorage.initUnconfigured,
    // зеркально AppwriteStorage.init): повторный init того же инстанса не
    // должен уносить протухшую пометку «нет конфигурации».
    initUnconfigured = false;
    // instance - URL проекта Supabase, например https://xyz.supabase.co
    // Валидация instance: только https, без credentials в URL, host не пуст.
    // Защита от подключения к враждебному серверу по данным из QR.
    if (instance.isEmpty || instance.length > 256) {
      print('SupabaseStorage: invalid instance: $instance');
      return false;
    }
    final uri = Uri.tryParse(instance);
    if (uri == null ||
        !uri.hasScheme ||
        uri.scheme != 'https' ||
        uri.userInfo.isNotEmpty ||
        uri.host.isEmpty) {
      print('SupabaseStorage: instance must be a valid https URL: $instance');
      return false;
    }
    // Ключ anon берется из явного аргумента или из окружения (--dart-define).
    final key = (anonKey != null && anonKey.isNotEmpty)
        ? anonKey
        : const String.fromEnvironment('SUPABASE_ANON_KEY', defaultValue: '');
    if (key.isEmpty) {
      print(
        'SupabaseStorage: anon key is not configured (SUPABASE_ANON_KEY or remote_storages.Supabase.anon_key)',
      );
      // Нет конфигурации сборки (не ошибка сети/кредов): tryLogin пропустит
      // такое хранилище, не валив логин (см. RemoteStorage.initUnconfigured).
      initUnconfigured = true;
      return false;
    }
    // Supabase.initialize кидает исключение при повторной инициализации
    if (!_supabaseInitialized) {
      await Supabase.initialize(url: instance, anonKey: key);
      _supabaseInitialized = true;
    } else if (_client == null) {
      _client = Supabase.instance.client;
    }
    _client ??= Supabase.instance.client;
    _ready = true;
    _notifyConnectionState();
    return true;
  }

  /// Таймаут one-shot операции (чтения и подтверждаемой записи) - по образцу
  /// FirebaseStorage/AppwriteStorage: HTTP-клиент SDK собственного таймаута
  /// не ставит, и Future может не завершиться никогда. Нет ответа за таймаут
  /// = операция не подтверждена: запись остается в очереди, ретрай по
  /// расписанию репозитория.
  static const _opTimeout = Duration(seconds: 30);

  Future<T> _withTimeout<T>(Future<T> future, String what) =>
      future.timeout(_opTimeout, onTimeout: () {
        throw const RemoteStorageUnavailable('unavailable', 'timeout');
      });

  /// Запись вызывается только авторизованным в этом процессе клиентом:
  /// запрос анонима получает отказ RLS (42501), а тот для репозитория
  /// неотличим от «нет прав» - он откатил бы валидные правки как «коллизию»
  /// (класс бага из ревью #117: запись до завершения auth()).
  void _ensureWritable() {
    if (!_ready) throw const RemoteStorageUnavailable('not-initialized');
    if (!isAuthenticated || _authLogin == null) {
      throw const RemoteStorageUnavailable('not-authenticated');
    }
  }

  /// Отказ доступа: RLS-политика (SQLSTATE 42501). Аналог RLS-отказа -
  /// permission-denied в FirebaseStorage и 401/403 в AppwriteStorage.
  bool _isAccessDenied(PostgrestException e) => e.code == '42501';

  /// Маппинг исключений записи в типизированные ошибки контракта: отказ
  /// доступа - коллизия (откат правок), сессия, потерянная в полете, - «нет
  /// аккаунта» (пачка ждет авторизации, откат недопустим), сеть/сервер -
  /// недоступность (пачка остается в очереди).
  Never _mapWriteError(Object error) {
    // Свои типизированные ошибки (коллизия из условного UPDATE головы,
    // таймауты) пробрасываются как есть - оборачивать их в Unavailable
    // нельзя: репозиторий различает коды (коллизия - откат правок).
    if (error is RemoteStorageWriteCollision) throw error;
    if (error is RemoteStorageUnavailable) throw error;
    if (error is PostgrestException) {
      if (_isAccessDenied(error)) {
        if (!isAuthenticated || _authLogin == null) {
          throw RemoteStorageUnavailable('not-authenticated', error.code);
        }
        throw RemoteStorageWriteCollision(error.message, 0);
      }
      throw RemoteStorageUnavailable(error.code ?? 'unknown', error.message);
    }
    if (error is AuthException) {
      // Токен, потерянный в полете (PGRST301 и прочие auth-отказы на пути
      // REST): запись отвергнута сервером - пачка ждет авторизации, а не
      // отката (перезапись не-владельцем недопустима).
      if (!isAuthenticated || _authLogin == null) {
        throw RemoteStorageUnavailable('not-authenticated', error.code);
      }
      throw RemoteStorageUnavailable(error.code ?? 'unknown', error.message);
    }
    // Драйверы и сырые сокеты: сетевая ошибка - недоступность.
    final text = error.toString();
    if (text.contains('row-level security')) {
      if (!isAuthenticated || _authLogin == null) {
        throw RemoteStorageUnavailable('not-authenticated');
      }
      throw RemoteStorageWriteCollision(text, 0);
    }
    print('Unknown Supabase Error: $error');
    throw RemoteStorageUnavailable('unknown', text);
  }

  @override
  Future<bool> createUserAndAuth(String login, String password) async {
    if (!_ready) {
      print('SupabaseStorage: not initialized, createUserAndAuth skipped');
      return false;
    }
    try {
      final response = await _withTimeout(
        client.auth.signUp(email: '$login@a.aa', password: password),
        'signUp',
      );
      // Личность доказана только сессией этого процесса: signUp с включенным
      // подтверждением email может вернуть пользователя без сессии - писать
      // под ним нельзя, транспорт ждет auth() (см. [isReady]).
      if (response.session != null) {
        _authenticated = true;
        _authLogin = login;
        _notifyConnectionState();
      }
      return response.user != null;
    } on AuthException catch (e) {
      if (e.code == 'user_already_exists') {
        throw UserAlreadyExistException();
      }
      throw AuthNetworkException(e.message);
    } on RemoteStorageUnavailable {
      rethrow;
    } catch (e) {
      throw AuthNetworkException(e.toString());
    }
  }

  @override
  Future<bool> auth(String login, String password) async {
    if (!_ready) {
      print('SupabaseStorage: not initialized, auth skipped');
      return false;
    }
    try {
      final response = await _withTimeout(
        client.auth.signInWithPassword(
          email: '$login@a.aa',
          password: password,
        ),
        'auth',
      );
      if (response.user == null) return false;
      _authenticated = true;
      _authLogin = login;
      _notifyConnectionState();
      return true;
    } on AuthException catch (e) {
      if (e.code == 'invalid_credentials' || e.code == 'user_not_found') {
        throw InvalidCredentialException();
      }
      throw AuthNetworkException(e.message);
    } on RemoteStorageUnavailable {
      rethrow;
    } catch (e) {
      throw AuthNetworkException(e.toString());
    }
  }

  @override
  Future<bool> updateUserPassword(
    String login,
    String oldPassword,
    String newPassword,
  ) async {
    if (!_ready) {
      print('SupabaseStorage: not initialized, updateUserPassword skipped');
      return false;
    }
    // Переавторизуемся со старым паролем и меняем его на новый; ошибки
    // маппируются так же, как в auth (неверные данные - InvalidCredential).
    try {
      await _withTimeout(
        client.auth.signInWithPassword(
          email: '$login@a.aa',
          password: oldPassword,
        ),
        'reauth for password change',
      );
      await _withTimeout(
        client.auth.updateUser(UserAttributes(password: newPassword)),
        'password change',
      );
      // Сессия после переавторизации со старым паролем доказана этим же
      // процессом: фиксируем личность, как в auth().
      _authenticated = true;
      _authLogin = login;
      _notifyConnectionState();
      return true;
    } on AuthException catch (e) {
      if (e.code == 'invalid_credentials' || e.code == 'user_not_found') {
        throw InvalidCredentialException();
      }
      throw AuthNetworkException(e.message);
    } on RemoteStorageUnavailable {
      rethrow;
    } catch (e) {
      throw AuthNetworkException(e.toString());
    }
  }

  @override
  Future<void> signOut() async {
    // Сессия Supabase персистентна: без выхода следующий логин (особенно
    // офлайн, где auth не отвечает) наследовал бы личность предыдущего
    // пользователя устройства. Личность снимается до запроса: с этого
    // момента записи недопустимы независимо от ответа сервера.
    _authenticated = false;
    _authLogin = null;
    _notifyConnectionState();
    if (!_ready) return;
    try {
      await client.auth.signOut();
    } catch (e) {
      // Выход не должен падать: сессия без аккаунта (уже удалена, нет сети)
      // - локального состояния это не меняет.
      print('SupabaseStorage: signOut failed: $e');
    }
  }

  @override
  void dispose() {
    // Подписки реестров repository снимает до dispose (onCancel ->
    // removeChannel); сокет Realtime SDK закрывает сам, когда активных
    // подписок не осталось.
    if (!_connectionController.isClosed) _connectionController.close();
  }

  Map<String, dynamic>? _modelJson(Map<String, dynamic> row) {
    final data = row['data'];
    // Данных нет или форма повреждена (атрибут перезаписан не тем транспортом):
    // данные - не транспорт, «модели нет» - null, как для отсутствующей строки.
    if (data is! Map) return null;
    final json = Map<String, dynamic>.from(data);
    if (!json.containsKey('type')) return null;
    return json;
  }

  @override
  Future<dynamic> getItem({required String id}) async {
    // Пустой id - мусорный запрос из list-полей с дефолтом '' (как в
    // FirebaseStorage): не читаем, а не падаем на ограничениях PostgREST.
    if (id.isEmpty) return null;
    if (!_ready) {
      print('SupabaseStorage: not initialized, getItem($id) skipped');
      return null;
    }
    try {
      final rows = await _withTimeout(
        client.from('models').select().eq('id', id).limit(1),
        'model read',
      );
      if (rows.isEmpty) return null; // модели нет - нормальный ответ
      final json = _modelJson(Map<String, dynamic>.from(rows.first));
      if (json == null) return null;
      // Тип неизвестен этой версии клиента (запись от новее/старее сборки):
      // модель пропускается, не ошибка транспорта.
      return models[json['type']]?.call(json);
    } on PostgrestException catch (e) {
      // «Не удалось прочитать» не маскируется под «нет»: sync отличит отказ
      // транспорта от удаления и перечитает объект следующим циклом.
      throw RemoteStorageUnavailable(e.code ?? 'unknown', 'getItem($id) failed');
    } on RemoteStorageUnavailable {
      rethrow;
    } catch (error) {
      // Расхождение формы JSON с моделью этой сборки - тоже не «нет».
      throw RemoteStorageUnavailable('unknown', 'getItem($id): $error');
    }
  }

  @override
  Future<Map<String, Model>> getItems(List ids) async {
    final items = <String, Model>{};
    if (!_ready) {
      print('SupabaseStorage: not initialized, getItems(${ids.length}) skipped');
      return items;
    }
    // Пустые id - мусор из list-полей с дефолтом '': один такой в фильтре
    // отверг бы весь запрос (PostgREST in.()).
    final wanted = ids.whereType<String>().where((id) => id.isNotEmpty).toSet();
    if (wanted.isEmpty) return items;
    try {
      final rows = await _withTimeout(
        client.from('models').select().inFilter('id', wanted.toList()),
        'models read',
      );
      for (final row in rows) {
        final json = _modelJson(Map<String, dynamic>.from(row));
        if (json == null) continue;
        final model = models[json['type']]?.call(json);
        if (model != null) items[json['id']] = model;
      }
    } on PostgrestException catch (e) {
      // Ошибка чтения - отказ всего чтения хранилища: репозиторий пометит
      // объекты непрочитанными (failed) и перечитает следующим циклом;
      // частичная выдача здесь означала бы «удалено на сервере».
      throw RemoteStorageUnavailable(e.code ?? 'unknown', 'getItems failed');
    } on RemoteStorageUnavailable {
      rethrow;
    } catch (error) {
      throw RemoteStorageUnavailable('unknown', 'getItems: $error');
    }
    return items;
  }

  /// Tombstones map-полей (удалённые ключи списков от unlink/removeTask,
  /// форма из repository._buildMapDeletions: {modelId: {field: {ключи}}}).
  ///
  /// Модель хранится целиком в jsonb-поле `data`, и upsert заменяет его
  /// целиком - удалённые ключи исчезают вместе с заменой, поэтому
  /// tombstone-маркеры RTDB (`{id: ''}`) в JSON НЕ пишутся: маркер в
  /// map-поле (children[$key] = '') доехал бы до `fromJson` чужого
  /// устройства «призраком» (битая ссылка вместо значения). Применение
  /// удалений здесь - вычёркивание ключей из JSON перед записью: страховка
  /// контракта на случай расхождения (мутация модели между toJson слоя
  /// моделей и записью транспорта). Поле перед вычёркиванием копируется:
  /// Model.toJson() может вернуть живые ссылки на map-поля модели, а
  /// править саму модель транспорт не имеет права (в штатных deletions
  /// вычёркиваемых ключей в новой модели уже нет - это был бы no-op, но
  /// форма deletions - контракт репозитория, не транспорта).
  void _applyDeletions(
    Map<String, dynamic> json,
    Map<String, Set<String>>? deletionsForModel,
  ) {
    if (deletionsForModel == null || deletionsForModel.isEmpty) return;
    for (final entry in deletionsForModel.entries) {
      final field = json[entry.key];
      if (field is! Map) continue;
      final copy = Map<String, dynamic>.from(field);
      json[entry.key] = copy;
      final keys = copy.keys.map((k) => k.toString()).toList();
      for (final key in keys) {
        if (entry.value.contains(key)) copy.remove(key);
      }
    }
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
          _applyDeletions(json, deletions[item.id]);
          await _withTimeout(
            client.from('models').upsert({'id': item.id, 'data': json}),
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

  /// Консистентная запись транзакции реестра. Порядок:
  /// 0) upsert строки головы БЕЗ last_idx - только гарантирует существование
  ///    строки для FK; при конфликте удаленную голову не трогает;
  /// 1) условный UPDATE головы с .lt('last_idx', наш индекс): 0 строк -
  ///    коллизия (клиент сделает rebase). Атомарен: параллельный писец не
  ///    может сдвинуть голову незамеченным (см. доку класса);
  /// 2) идемпотентный upsert строки транзакции.
  /// Если процесс упадет между шагами 1 и 2 - голова уже сдвинута, а
  /// транзакции нет; повторная попытка получает коллизию и ребейзится
  /// (то же окно, что у AppwriteStorage между его шагами 1 и 2).
  Future<void> _saveRegistryTransactionally(Registry registry) async {
    // Map реестра может прийти из Isar в любом порядке - голова всегда max.
    final lastTransactionIndex = registry.lastTransactionIndex;
    if (lastTransactionIndex == null) return;
    // 0. Строка головы для FK (upsert без last_idx голову не двигает).
    await _withTimeout(
      client.from('registries').upsert({
        'id': registry.id,
        'parent_id': registry.parentId,
      }),
      'registry head ensure',
    );
    // 1. Условный UPDATE головы - авторитетная проверка коллизии.
    final updated = await _withTimeout(
      client
          .from('registries')
          .update({'last_idx': lastTransactionIndex})
          .eq('id', registry.id!)
          .lt('last_idx', lastTransactionIndex)
          .select(),
      'registry head update',
    );
    if (updated.isEmpty) {
      // Голова не изменилась - значит удаленный last_idx >= нашего, коллизия.
      throw RemoteStorageWriteCollision('registry head moved forward', 0);
    }
    // 2. Идемпотентный upsert транзакции (PK registry_id+idx).
    await _withTimeout(
      client.from('registry_transactions').upsert({
        'registry_id': registry.id,
        'idx': lastTransactionIndex,
        'data': registry.transactions[lastTransactionIndex]!.toJson(),
      }),
      'registry transaction write',
    );
  }

  @override
  Future<int> deleteItems(Map<String, dynamic> items) async {
    // Тот же контракт, что у saveItems (см. [_ensureWritable],
    // [_mapWriteError]).
    _ensureWritable();
    if (items.isEmpty) return 0;
    try {
      // Постгрес удаляет по фильтру: отсутствующие id просто не совпадут -
      // отдельной обработки «уже удалена» не нужно (у Appwrite она есть
      // из-за адресного deleteRow).
      await _withTimeout(
        client.from('models').delete().inFilter('id', items.keys.toList()),
        'models delete',
      );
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
      // Чтение без доказанной личности отвечает отказом RLS, неотличимым
      // от «нет» - а null здесь запускает деструктивный сброс локальной
      // копии.
      throw const RemoteStorageUnavailable('not-authenticated');
    }
    List<dynamic> registryRows;
    try {
      registryRows = await _withTimeout(
        client.from('registries').select().eq('id', id).limit(1),
        'registry head read',
      );
    } on PostgrestException catch (e) {
      throw RemoteStorageUnavailable(e.code ?? 'unknown', 'readRegistry($id) failed');
    } on RemoteStorageUnavailable {
      rethrow;
    }
    if (registryRows.isEmpty) {
      return null; // реестра еще нет в удаленном хранилище
    }
    final registryRow = Map<String, dynamic>.from(registryRows.first);
    final lastIdx = registryRow['last_idx'] is int
        ? registryRow['last_idx'] as int
        : -1;
    final transactions = <String, dynamic>{};
    if (lastIdx >= 0) {
      // Потолок окна - как в FirebaseStorage/AppwriteStorage: не больше ста
      // последних транзакций, хвост семантики «последние count» сохранен.
      final window = count < 1 ? 1 : (count > 100 ? 100 : count);
      final from = lastIdx - window + 1 < 0 ? 0 : lastIdx - window + 1;
      List<dynamic> transactionRows;
      try {
        transactionRows = await _withTimeout(
          client
              .from('registry_transactions')
              .select()
              .eq('registry_id', id)
              .gte('idx', from)
              .order('idx')
              .limit(window),
          'registry transactions read',
        );
      } on PostgrestException catch (e) {
        throw RemoteStorageUnavailable(
          e.code ?? 'unknown',
          'readRegistry($id) transactions failed',
        );
      } on RemoteStorageUnavailable {
        rethrow;
      }
      for (final row in transactionRows) {
        final r = Map<String, dynamic>.from(row);
        final idx = r['idx'] is int ? r['idx'] as int : -1;
        if (idx < 0) continue; // без индекса строка не адресуется
        final data = r['data'];
        if (data is! Map) continue; // поврежденная строка: пропущена
        transactions['$idx'] = Map<String, dynamic>.from(data);
      }
    }
    return Registry.fromJson({
      'metadata': {'id': id, 'parentId': registryRow['parent_id'] ?? ''},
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
      print('SupabaseStorage: not initialized, watchRegistries skipped');
      // Закрытый stream: подписчики не повиснут в ожидании событий.
      controller.close();
      return controller.stream;
    }
    final channels = <RealtimeChannel>[];
    for (final id in ids) {
      // Пустой id дал бы мусорный канал вместо подписки.
      if (id.isEmpty) continue;
      final channel = client.channel('registries_$id');
      channel
          .onPostgresChanges(
            event: PostgresChangeEvent.all,
            schema: 'public',
            table: 'registries',
            filter: PostgresChangeFilter(
              type: PostgresChangeFilterType.eq,
              column: 'id',
              value: id,
            ),
            callback: (payload) {
              final newRecord = payload.newRecord;
              final value = newRecord['last_idx'];
              controller.add(
                RegistryChangeEvent(id, value is int ? value : null),
              );
            },
          )
          .subscribe();
      channels.add(channel);
    }
    controller.onCancel = () {
      // removeChannel снимает только свою подписку; сокет SDK закрывает сам,
      // когда активных подписок не осталось - в том числе подписки
      // параллельных watchRegistries этого хранилища.
      for (final channel in channels) {
        client.removeChannel(channel);
      }
    };
    return controller.stream;
  }

  /// Кик соединения: чтения этого транспорта one-shot HTTP (своего
  /// «подключенного» состояния у транспорта нет), но сокет Realtime SDK
  /// после долгого простоя (connection_idle) может остаться закрытым и
  /// сам не ожить - connect() переоткрывает его идемпотентно (метод
  /// помечен @internal, но это штатный путь переоткрытия сокета SDK),
  /// а проба-чтение проверяет живость сетевого пути целиком (по образцу
  /// FirebaseStorage.goOnline). Ответ пробы не важен, ошибки глотаются.
  @override
  void goOnline() {
    // Неинициализированному хранилищу кик не нужен (и client кинул бы
    // StateError).
    if (!_ready) return;
    unawaited(
      // ignore: invalid_use_of_internal_member
      client.realtime.connect().catchError((Object e) {
        print('SupabaseStorage: realtime kick failed: $e');
        return null;
      }),
    );
    unawaited(
      client
          .from('models')
          .select('id')
          .limit(1)
          .then(
            (_) {},
            onError: (Object e) {
              print('SupabaseStorage: reconnect probe failed: $e');
            },
          ),
    );
  }

  @override
  Future<bool> saveRaw(
    String path,
    Map<String, dynamic> json, {
    bool merge = false,
  }) async {
    // Контракт в форме bool (true - сервер подтвердил): у raw-записей
    // (push_tokens, приглашения) очереди с повтором нет, поэтому без
    // доказанной личности не пишем вовсе - запрос был бы отвергнут RLS.
    if (!_ready || !isAuthenticated || _authLogin == null) {
      print('SupabaseStorage: raw write deferred (not-authenticated)');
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
        client.from('raw_storage').upsert({'path': path, 'data': data}),
        'raw write',
      );
      return true;
    } on PostgrestException catch (e) {
      print('SupabaseStorage: raw write rejected (${e.code})');
      return false;
    } on RemoteStorageUnavailable catch (e) {
      print('SupabaseStorage: raw write deferred (${e.code})');
      return false;
    } catch (e) {
      print('SupabaseStorage: saveRaw error: $e');
      return false;
    }
  }

  /// Читает запись raw_storage по точному пути. null - записи нет;
  /// ошибка транспорта - исключение (сливающий запись вызывающий отменяет
  /// запись, чтобы не стереть соседние ключи «слиянием в пустоту»).
  Future<Map<String, dynamic>?> _readRawRecord(String path) async {
    final rows = await _withTimeout(
      client.from('raw_storage').select().eq('path', path).limit(1),
      'raw read',
    );
    if (rows.isEmpty) return null;
    final data = rows.first['data'];
    if (data is! Map) return null;
    return Map<String, dynamic>.from(data);
  }

  /// Запись примитива по дочернему пути в нативной форме RTDB-пути:
  /// ищем БЛИЖАЙШИЙ существующий префикс пути (запись raw_storage) и
  /// досетиваем оставшиеся сегменты внутри его JSON. 'invitations/<id>/
  /// approvals/<voter>' дописывается в JSON записи 'invitations/<id>'
  /// (голоса читаются вместе с приглашением, как в RTDB), а не отдельной
  /// строкой, которую читатель приглашения никогда не увидит.
  /// Read-modify-write не атомарен: параллельные голоса могут затирать
  /// друг друга (то же ограничение, что у AppwriteStorage - см. его
  /// saveRawChild).
  @override
  Future<bool> saveRawChild(String path, Object? value) async {
    if (!_ready || !isAuthenticated || _authLogin == null) {
      print('SupabaseStorage: raw write deferred (not-authenticated)');
      return false;
    }
    try {
      final segments = path.split('/').where((s) => s.isNotEmpty).toList();
      // Raw-пути всегда «запись/.../лист»: односегментный путь не имеет
      // записи-предка и листа одновременно.
      if (segments.length < 2) return false;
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
      print('SupabaseStorage: saveRawChild error: $e');
      return false;
    }
  }

  @override
  Future<Map<String, dynamic>?> readRaw(String path) async {
    if (!_ready) {
      print('SupabaseStorage: not initialized, readRaw($path) skipped');
      return null;
    }
    try {
      return await _readRawRecord(path);
    } catch (e) {
      print('SupabaseStorage: readRaw error: $e');
    }
    return null;
  }

  @override
  Future<List<Map<String, dynamic>>> readRawPrefix(String pathPrefix) async {
    if (!_ready) {
      print('SupabaseStorage: not initialized, readRawPrefix($pathPrefix) skipped');
      return const [];
    }
    final result = <Map<String, dynamic>>[];
    try {
      // Диапазон [prefix, prefix+\uf8ff) - все строки с префиксом: NUL
      // (\u0000) - минимальный символ, строки с префиксом ДЛИННЕЕ самого
      // префикса его не пересекают (prod-баг старой границы \u0000:
      // readRawPrefix возвращал пустоту); \uf8ff (U+F8FF) - верхняя
      // граница диапазона, как в readRawPrefix Appwrite/Firestore.
      final rows = await _withTimeout(
        client
            .from('raw_storage')
            .select()
            .gte('path', pathPrefix)
            .lt('path', '$pathPrefix\u{F8FF}')
            .limit(100),
        'raw prefix read',
      );
      for (final row in rows) {
        final data = row['data'];
        if (data is Map) result.add(Map<String, dynamic>.from(data));
      }
    } catch (e) {
      print('SupabaseStorage: readRawPrefix error: $e');
    }
    return result;
  }
}
