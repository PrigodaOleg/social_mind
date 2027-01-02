import 'dart:async';

import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:firebase_auth/firebase_auth.dart';
import 'package:firebase_core/firebase_core.dart';
import 'package:flutter/foundation.dart' show visibleForTesting;

import 'package:kinnee/repository/repository.dart';
import 'package:kinnee/remote_storage/remote_storage.dart';
import 'package:kinnee/repository/models/models.dart';

/// Реализация RemoteStorage на Firebase Cloud Firestore.
/// Структура данных:
///   instances/<app>/models/<id>          - сериализованные модели
///   instances/<app>/registries/<id>      - реестры: metadata + transactions/<idx> + lastIdx
///   instances/<app>/raw_storage/<path>   - приглашения, push-токены (id - сегменты пути через '__')
///
/// Контракт транспорта («запись подтверждена сервером или брошено исключение»,
/// см. [RemoteStorageUnavailable]) реализован по образцу FirebaseStorage
/// и AppwriteStorage (#117):
/// - `saveItems`/`deleteItems` возвращают количество только после ответа
///   сервера (commit/runTransaction завершаются подтверждением сервера);
///   неготовность транспорта - [RemoteStorageUnavailable] (пачка остается
///   в очереди до следующего цикла), permission-denied -
///   [RemoteStorageWriteCollision] (откат правок). Фейковый успех = тихая
///   потеря данных (класс бага «синк умирает молча», #126). Один внешний
///   таймаут все равно нужен: офлайн SDK ставит запись в локальный кеш и
///   Future не завершается до возврата сети - без таймаута цикл синка
///   повис навсегда (класс бага «синк умирает молча»). Кеш позже уедет сам;
///   повторная запись идемпотентна (те же id документов).
/// - Чтения различают «нет» (null) и «не удалось прочитать»
///   ([RemoteStorageUnavailable]): сверка реестров по ошибке чтения
///   отменяется, а не сбрасывает локальную копию на пустую голову.
/// - Личность доказана в этом процессе (auth/createUserAndAuth): сессия
///   Firebase Auth персистентна и может остаться от предыдущего
///   пользователя устройства - под унаследованной сессией записи и сверка
///   недопустимы (prod-инцидент POCO/P20 17.12.2026).
///
/// Коллизии головы реестра: runTransaction Firestore атомарен (чтение
/// lastIdx и обе записи в одной транзакции, SDK сам ретраит contention),
/// это сильнее optimistic-схемы Appwrite и условного UPDATE Supabase:
/// окна гонки «два писца прошли проверку» нет вовсе.
class CloudFirestoreStorage extends RemoteStorage {
  CloudFirestoreStorage();

  static final RegExp _projectIdRegExp = RegExp(r'^[A-Za-z0-9_-]+$');

  static const emailSuffix = '@a.aa';

  FirebaseFirestore? _firestore;
  FirebaseAuth? _auth;
  String _modelsPath = 'models';
  String _registriesPath = 'registries';
  bool _ready = false;

  /// Логин, под которым этот экземпляр успешно авторизован (auth или
  /// createUserAndAuth). Сессия Firebase Auth персистентна (SDK хранит ее
  /// между запусками): после перезапуска процесса сессия жива, но
  /// принадлежность ее текущему пользователю устройства не доказана -
  /// писать и сверять реестры под ней нельзя (см. доку класса).
  String? _authLogin;

  /// Личность доказана в этом процессе (успешный auth/createUserAndAuth).
  bool _authenticated = false;

  /// Состояние «инициализировано и готово к подтверждаемым записям» -
  /// переходы авторизации (успешный вход, выход). Своего состояния сокета
  /// Firestore SDK наружу не отдает, сетевые сбои сообщаются операционными
  /// ошибками ([RemoteStorageUnavailable]) - SDK переподключается сам.
  final _connectionController = StreamController<bool>.broadcast();

  bool get _connectionState => _ready && _authenticated && _authLogin != null;

  void _notifyConnectionState() {
    if (!_connectionController.isClosed) {
      _connectionController.add(_connectionState);
    }
  }

  /// Тестовые доступы к сервисам SDK: контракт транспорта покрывается
  /// unit-тестами на подставках (реальный проект Firestore не нужен, CI
  /// гоняет их в общем `flutter test`). По образцу debugTables/debugAccount
  /// AppwriteStorage. Тесты обычно обходятся платформенными моками
  /// (FirebaseFirestorePlatform.instance) - сеттеры на случай,
  /// когда нужен свой подставной сервис поверх.
  @visibleForTesting
  set debugFirestore(FirebaseFirestore value) => _firestore = value;

  /// Тестовый доступ к аккаунту SDK (см. [debugFirestore]).
  @visibleForTesting
  set debugAuth(FirebaseAuth value) => _auth = value;

  FirebaseFirestore get firestore {
    if (_firestore == null) {
      throw StateError('CloudFirestoreStorage is not initialized');
    }
    return _firestore!;
  }

  FirebaseAuth get authInstance {
    if (_auth == null) {
      throw StateError('CloudFirestoreStorage is not initialized');
    }
    return _auth!;
  }

  @override
  bool get isConnected => _ready;

  @override
  bool get isAuthenticated => _ready && _authenticated;

  @override
  String? get authLogin => _authLogin;

  /// Поверх базового (isConnected && isAuthenticated) требует и личности,
  /// доказанной в этом процессе: персистентная сессия Firebase Auth может
  /// остаться от другого пользователя устройства - сверять реестры и писать
  /// под ней нельзя.
  @override
  bool get isReady => super.isReady && _authLogin != null;

  /// Чтения - one-shot: неготовность выражается самим отказом
  /// ([RemoteStorageUnavailable]).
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
  // params/appName из QR storageJoin (шаг 11) FirestoreTransport в v1 не
  // использует: он не предлагается в пикере «дома» (D9).
  Future<bool> init(
    String instance, {
    String? anonKey,
    Map<String, String>? params,
    String? appName,
  }) async {
    // Валидация instance: идентификатор Firebase-проекта (allowlist).
    // Защита от подключения к враждебному инстансу по данным из QR.
    if (instance.isEmpty ||
        instance.length > 64 ||
        !_projectIdRegExp.hasMatch(instance)) {
      print('CloudFirestoreStorage: invalid instance (project id): $instance');
      return false;
    }
    _firestore = FirebaseFirestore.instanceFor(app: Firebase.app(instance));
    _auth = FirebaseAuth.instanceFor(app: Firebase.app(instance));
    _ready = true;
    _notifyConnectionState();
    return true;
  }

  /// Таймаут one-shot операции - по образцу FirebaseStorage/AppwriteStorage.
  /// Офлайн Firestore SDK ставит запись в локальный кеш и не завершает
  /// Future до возврата сети: нет ответа за таймаут = операция не
  /// подтверждена сервером, пачка остается в очереди.
  static const _opTimeout = Duration(seconds: 30);

  Future<T> _withTimeout<T>(Future<T> future, String what) =>
      future.timeout(_opTimeout, onTimeout: () {
        throw const RemoteStorageUnavailable('unavailable', 'timeout');
      });

  /// Запись вызывается только авторизованным в этом процессе клиентом:
  /// запрос анонима получает permission-denied от правил, а тот для
  /// репозитория неотличим от «нет прав» - он откатил бы валидные правки
  /// как «коллизию» (класс бага из ревью #117: запись до завершения auth()).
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
    // Свои типизированные ошибки (коллизия из runTransaction, таймауты)
    // пробрасываются как есть - оборачивать их в Unavailable нельзя:
    // репозиторий различает коды (коллизия - откат правок).
    if (error is RemoteStorageWriteCollision) throw error;
    if (error is RemoteStorageUnavailable) throw error;
    if (error is FirebaseException) {
      if (error.code == 'permission-denied' ||
          error.code == 'unauthenticated') {
        if (!isAuthenticated || _authLogin == null) {
          throw RemoteStorageUnavailable('not-authenticated', error.code);
        }
        throw RemoteStorageWriteCollision(
          error.message ?? error.code,
          0,
        );
      }
      throw RemoteStorageUnavailable(error.code, error.message);
    }
    print('Unknown Firestore Error: $error');
    throw RemoteStorageUnavailable('unknown', error.toString());
  }

  @override
  Future<bool> createUserAndAuth(String login, String password) async {
    if (!_ready) {
      print('CloudFirestoreStorage: not initialized, createUserAndAuth skipped');
      return false;
    }
    try {
      final credential = await authInstance.createUserWithEmailAndPassword(
        email: '$login$emailSuffix',
        password: password,
      );
      // Регистрация сразу входит в аккаунт: сессия этого процесса доказана.
      if (credential.user != null) {
        _authenticated = true;
        _authLogin = login;
        _notifyConnectionState();
      }
      return credential.user != null;
    } on FirebaseAuthException catch (e) {
      if (e.code == 'email-already-in-use') {
        throw UserAlreadyExistException();
      }
      throw AuthNetworkException(e.message ?? e.code);
    } on RemoteStorageUnavailable {
      rethrow;
    } catch (e) {
      throw AuthNetworkException(e.toString());
    }
  }

  @override
  Future<bool> auth(String login, String password) async {
    if (!_ready) {
      print('CloudFirestoreStorage: not initialized, auth skipped');
      return false;
    }
    try {
      final credential = await authInstance.signInWithEmailAndPassword(
        email: '$login$emailSuffix',
        password: password,
      );
      if (credential.user == null) return false;
      _authenticated = true;
      _authLogin = login;
      _notifyConnectionState();
      return true;
    } on FirebaseAuthException catch (e) {
      if (e.code == 'invalid-credential' ||
          e.code == 'invalid-email' ||
          e.code == 'user-not-found' ||
          e.code == 'wrong-password') {
        throw InvalidCredentialException();
      }
      throw AuthNetworkException(e.message ?? e.code);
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
      print('CloudFirestoreStorage: not initialized, updateUserPassword skipped');
      return false;
    }
    try {
      final credential = EmailAuthProvider.credential(
        email: '$login$emailSuffix',
        password: oldPassword,
      );
      final user = authInstance.currentUser;
      if (user == null) return false;
      await user.reauthenticateWithCredential(credential);
      await user.updatePassword(newPassword);
      // Сессия после переавторизации со старым паролем доказана этим же
      // процессом: фиксируем личность, как в auth().
      _authenticated = true;
      _authLogin = login;
      _notifyConnectionState();
      return true;
    } on FirebaseAuthException catch (e) {
      if (e.code == 'invalid-credential' ||
          e.code == 'invalid-email' ||
          e.code == 'user-not-found' ||
          e.code == 'wrong-password') {
        throw InvalidCredentialException();
      }
      throw AuthNetworkException(e.message ?? e.code);
    } on RemoteStorageUnavailable {
      rethrow;
    } catch (e) {
      throw AuthNetworkException(e.toString());
    }
  }

  @override
  Future<void> signOut() async {
    // Сессия Firebase Auth персистентна: без выхода следующий логин
    // (особенно офлайн, где auth не отвечает) наследовал бы личность
    // предыдущего пользователя устройства. Личность снимается до запроса:
    // с этого момента записи недопустимы независимо от ответа сервера.
    _authenticated = false;
    _authLogin = null;
    _notifyConnectionState();
    if (!_ready) return;
    try {
      await authInstance.signOut();
    } catch (e) {
      // Выход не должен падать: сессия без аккаунта (уже удалена, нет сети)
      // - локального состояния это не меняет.
      print('CloudFirestoreStorage: signOut failed: $e');
    }
  }

  @override
  void dispose() {
    // Подписки реестров repository снимает до dispose (cancel); сокет и
    // локальный кеш Firestore SDK ведет сам.
    if (!_connectionController.isClosed) _connectionController.close();
  }

  @override
  Future<dynamic> getItem({required String id}) async {
    // Пустой id - мусорный запрос из list-полей с дефолтом '' (как в
    // FirebaseStorage): не читаем, а не падаем на ограничениях пути.
    if (id.isEmpty) return null;
    if (!_ready) {
      print('CloudFirestoreStorage: not initialized, getItem($id) skipped');
      return null;
    }
    try {
      final doc = await _withTimeout(
        firestore.collection(_modelsPath).doc(id).get(),
        'model read',
      );
      if (!doc.exists) return null; // модели нет - нормальный ответ
      final json = doc.data()!;
      if (!json.containsKey('type')) return null;
      // Тип неизвестен этой версии клиента (запись от новее/старее сборки):
      // модель пропускается, не ошибка транспорта.
      return models[json['type']]?.call(json);
    } on FirebaseException catch (e) {
      // «Не удалось прочитать» не маскируется под «нет»: sync отличит отказ
      // транспорта от удаления и перечитает объект следующим циклом.
      throw RemoteStorageUnavailable(e.code, 'getItem($id) failed');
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
      print(
        'CloudFirestoreStorage: not initialized, getItems(${ids.length}) skipped',
      );
      return items;
    }
    // Пустые id - мусор из list-полей с дефолтом '': один такой в whereIn
    // отверг бы весь запрос (несуществующий путь документа).
    final wanted = ids.whereType<String>().where((id) => id.isNotEmpty).toSet();
    if (wanted.isEmpty) return items;
    try {
      // Firestore позволяет батчевое чтение по `whereIn` (до 30 id за запрос)
      final idList = wanted.toList();
      for (var i = 0; i < idList.length; i += 30) {
        final chunk = idList.sublist(
          i,
          i + 30 > idList.length ? idList.length : i + 30,
        );
        final snapshot = await _withTimeout(
          firestore
              .collection(_modelsPath)
              .where(FieldPath.documentId, whereIn: chunk)
              .get(),
          'models read',
        );
        for (final doc in snapshot.docs) {
          final json = doc.data();
          if (!json.containsKey('type')) continue;
          final model = models[json['type']]?.call(json);
          if (model != null) items[doc.id] = model;
        }
      }
    } on FirebaseException catch (e) {
      // Ошибка чтения - отказ всего чтения хранилища: репозиторий пометит
      // объекты непрочитанными (failed) и перечитает следующим циклом;
      // частичная выдача здесь означала бы «удалено на сервере».
      throw RemoteStorageUnavailable(e.code, 'getItems failed');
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
  /// Модель хранится целиком в документе, и batch.set заменяет его целиком -
  /// удалённые ключи исчезают вместе с заменой, поэтому tombstone-маркеры
  /// RTDB (`{id: ''}`) в JSON НЕ пишутся: маркер в map-поле
  /// (children[$key] = '') доехал бы до `fromJson` чужого устройства
  /// «призраком» (битая ссылка вместо значения). Применение удалений здесь -
  /// вычёркивание ключей из JSON перед записью: страховка контракта на
  /// случай расхождения (мутация модели между toJson слоя моделей и записью
  /// транспорта). Поле перед вычёркиванием копируется: Model.toJson() может
  /// вернуть живые ссылки на map-поля модели, а править саму модель
  /// транспорт не имеет права (в штатных deletions вычёркиваемых ключей в
  /// новой модели уже нет - это был бы no-op, но форма deletions -
  /// контракт репозитория, не транспорта).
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

  /// Списки в Firestore хранить можно: JSON модели пишется в нативной форме
  /// (списки - списками, как в Supabase/Appwrite) и читается обратно
  /// корректно; форма маркеров RTDB (`{id: ''}`) - артефакт его способа
  /// хранения, нормализация не нужна ([ModelFactory.jsonListPaths] этот
  /// транспорт не использует).
  Map<String, dynamic> _modelJson(Model item) => item.toJson();

  @override
  Future<int> saveItems(
    Map<String, dynamic> items, {
    Map<String, Map<String, Set<String>>> deletions = const {},
  }) async {
    // Контракт: число возвращается только при подтверждённой сервером записи,
    // иначе - типизированное исключение ([_ensureWritable], [_mapWriteError]).
    _ensureWritable();
    try {
      final modelsToWrite = <String, Model>{};
      final registries = <String, Registry>{};
      for (var entry in items.entries) {
        if (entry.value is Model) {
          modelsToWrite[entry.key] = entry.value as Model;
        }
        if (entry.value is Registry) {
          registries[entry.key] = entry.value as Registry;
        }
      }

      // Модели пишем одним батчем: commit завершается подтверждением
      // сервера или бросает исключение.
      if (modelsToWrite.isNotEmpty) {
        final batch = firestore.batch();
        for (var entry in modelsToWrite.entries) {
          final json = _modelJson(entry.value);
          _applyDeletions(json, deletions[entry.key]);
          batch.set(
            firestore.collection(_modelsPath).doc(entry.key),
            json,
          );
        }
        await _withTimeout(batch.commit(), 'models write');
      }

      // Реестры - каждый через транзакцию с проверкой lastIdx
      // (см. [_saveRegistryTransactionally]).
      for (var entry in registries.entries) {
        await _saveRegistryTransactionally(entry.value);
      }
    } catch (error) {
      _mapWriteError(error);
    }
    return items.length;
  }

  /// Консистентная запись транзакции реестра: чтение головы, проверка
  /// lastIdx, обе записи - в одной runTransaction (SDK сам ретраит
  /// contention; переданной атомарности достаточно - падение процесса не
  /// оставляет половинного состояния). Если удаленная голова ушла вперед
  /// (lastIdx >= нашему), кидаем коллизию - клиент сделает rebase.
  Future<void> _saveRegistryTransactionally(Registry registry) async {
    final ref = firestore.collection(_registriesPath).doc(registry.id);
    // Map реестра может прийти из Isar в любом порядке - голова всегда max.
    final lastTransactionIndex = registry.lastTransactionIndex;
    if (lastTransactionIndex == null) return;
    await _withTimeout(
      firestore.runTransaction<void>((transaction) async {
        final snapshot = await transaction.get(ref);
        int? remoteLastIdx;
        if (snapshot.exists) {
          final data = snapshot.data()!;
          final value = data['lastIdx'];
          remoteLastIdx = value is int ? value : null;
        }
        // Если удаленная голова ушла вперед - коллизия, клиент сделает rebase.
        if (remoteLastIdx != null &&
            remoteLastIdx >= lastTransactionIndex) {
          throw RemoteStorageWriteCollision('registry head moved forward', 0);
        }
        transaction.set(ref, {
          'metadata': registry.metadata.toJson(),
          'lastIdx': lastTransactionIndex,
        }, SetOptions(merge: true));
        // Индекс храним zero-padded (Firestore сортирует document ID
        // лексикографически), сам индекс дублируем полем idx.
        transaction.set(
          ref.collection('transactions').doc(_paddedIndex(lastTransactionIndex)),
          {
            ...registry.transactions[lastTransactionIndex]!.toJson(),
            'idx': lastTransactionIndex,
          },
        );
      }),
      'registry transaction write',
    );
  }

  /// Zero-padded индекс транзакции для лексикографически сортируемых document ID.
  static String _paddedIndex(int index) => index.toString().padLeft(15, '0');

  @override
  Future<int> deleteItems(Map<String, dynamic> items) async {
    // Тот же контракт, что у saveItems (см. [_ensureWritable],
    // [_mapWriteError]).
    _ensureWritable();
    if (items.isEmpty) return 0;
    try {
      final batch = firestore.batch();
      for (var entry in items.entries) {
        batch.delete(firestore.collection(_modelsPath).doc(entry.key));
      }
      await _withTimeout(batch.commit(), 'models delete');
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
      // Чтение без доказанной личности отвечает отказом правил, неотличимым
      // от «нет» - а null здесь запускает деструктивный сброс локальной
      // копии.
      throw const RemoteStorageUnavailable('not-authenticated');
    }
    final ref = firestore.collection(_registriesPath).doc(id);
    final metaSnap = await _withTimeout(ref.get(), 'registry head read');
    if (!metaSnap.exists) {
      return null; // реестра еще нет в удаленном хранилище
    }
    final headData = metaSnap.data()!;
    final metadata = headData['metadata'] is Map
        ? Map<String, dynamic>.from(headData['metadata'] as Map)
        : <String, dynamic>{};
    final transactions = <String, dynamic>{};
    // Потолок окна - как в FirebaseStorage/AppwriteStorage: не больше ста
    // последних транзакций, хвост семантики «последние count» сохранен.
    final window = count < 1 ? 1 : (count > 100 ? 100 : count);
    final transactionsSnap = await _withTimeout(
      ref
          .collection('transactions')
          .orderBy('idx', descending: true)
          .limit(window)
          .get(),
      'registry transactions read',
    );
    for (final doc in transactionsSnap.docs) {
      final data = doc.data();
      final value = data['idx'];
      final idx = value is int ? value : int.tryParse(doc.id);
      if (idx == null) continue; // без индекса строка не адресуется
      transactions['$idx'] = data;
    }
    return Registry.fromJson({
      'metadata': metadata,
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
      print('CloudFirestoreStorage: not initialized, watchRegistries skipped');
      // Закрытый stream: подписчики не повиснут в ожидании событий.
      controller.close();
      return controller.stream;
    }
    final subscriptions = <StreamSubscription>[];
    for (final id in ids) {
      // Пустой id дал бы мусорный путь вместо подписки.
      if (id.isEmpty) continue;
      final sub = firestore
          .collection(_registriesPath)
          .doc(id)
          .snapshots()
          .listen(
        (snapshot) {
          if (!snapshot.exists) return;
          final data = snapshot.data()!;
          final value = data['lastIdx'];
          controller.add(RegistryChangeEvent(id, value is int ? value : null));
        },
        onError: controller.addError,
      );
      subscriptions.add(sub);
    }
    controller.onCancel = () {
      for (final sub in subscriptions) {
        sub.cancel();
      }
    };
    return controller.stream;
  }

  /// Кик соединения: SDK переподключается сам, но WebChannel после долгого
  /// простоя (connection_idle) может остаться закрытым и событие оживания
  /// не прийти - enableNetwork() переоткрывает сеть идемпотентно, а
  /// проба-чтение проверяет живость пути целиком (по образцу
  /// FirebaseStorage.goOnline). Ответ пробы не важен, ошибки глотаются.
  @override
  void goOnline() {
    // Неинициализированному хранилищу кик не нужен (и firestore кинул бы
    // StateError).
    if (!_ready) return;
    unawaited(
      firestore
          .enableNetwork()
          .then(
            (_) {},
            onError: (Object e) {
              print('CloudFirestoreStorage: enableNetwork failed: $e');
            },
          ),
    );
    unawaited(
      firestore
          .collection(_registriesPath)
          .limit(1)
          .get()
          .then(
            (_) {},
            onError: (Object e) {
              print('CloudFirestoreStorage: reconnect probe failed: $e');
            },
          ),
    );
  }

  /// Путь 'a/b/c' раскладывается в коллекцию первого сегмента и составной
  /// id из остальных сегментов через '__': Firestore требует чередования
  /// collection/document, а читатель приглашения должен находить запись по
  /// точному пути ('invitations/<id>'), как в RTDB. Путь из одного сегмента
  /// не адресуем (нет id документа) - saveRaw по нему вернет false.
  (String collection, String docId) _rawDocPath(String path) {
    final segments = path.split('/').where((s) => s.isNotEmpty).toList();
    if (segments.isEmpty) return ('raw_storage', '');
    return (
      segments.first,
      segments.length > 1 ? segments.sublist(1).join('__') : '',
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
    // доказанной личности не пишем вовсе - запрос был бы отвергнут
    // правилами.
    if (!_ready || !isAuthenticated || _authLogin == null) {
      print('CloudFirestoreStorage: raw write deferred (not-authenticated)');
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
      final (collection, docId) = _rawDocPath(path);
      if (docId.isEmpty) return false;
      await _withTimeout(
        firestore
            .collection(collection)
            .doc(docId)
            .set(data, merge ? SetOptions(merge: true) : null),
        'raw write',
      );
      return true;
    } on FirebaseException catch (e) {
      print('CloudFirestoreStorage: raw write rejected (${e.code})');
      return false;
    } on RemoteStorageUnavailable catch (e) {
      print('CloudFirestoreStorage: raw write deferred (${e.code})');
      return false;
    } catch (e) {
      print('CloudFirestoreStorage: saveRaw error: $e');
      return false;
    }
  }

  /// Читает запись raw по точному пути. null - записи нет; ошибка
  /// транспорта - исключение (сливающий запись вызывающий отменяет запись,
  /// чтобы не стереть соседние ключи «слиянием в пустоту»).
  Future<Map<String, dynamic>?> _readRawRecord(String path) async {
    final (collection, docId) = _rawDocPath(path);
    if (docId.isEmpty) return null;
    final doc = await _withTimeout(
      firestore.collection(collection).doc(docId).get(),
      'raw read',
    );
    if (!doc.exists) return null;
    return doc.data();
  }

  /// Запись примитива по дочернему пути в нативной форме RTDB-пути:
  /// ищем БЛИЖАЙШИЙ существующий префикс пути (запись raw) и досетиваем
  /// оставшиеся сегменты внутри его JSON. 'invitations/<id>/approvals/
  /// <voter>' дописывается в JSON записи 'invitations/<id>' (голоса читаются
  /// вместе с приглашением, как в RTDB), а не отдельным документом
  /// 'inv1__approvals__user1', который читатель приглашения никогда не
  /// увидит. Read-modify-write не атомарен: параллельные голоса могут
  /// затирать друг друга (то же ограничение, что у AppwriteStorage).
  @override
  Future<bool> saveRawChild(String path, Object? value) async {
    if (!_ready || !isAuthenticated || _authLogin == null) {
      print('CloudFirestoreStorage: raw write deferred (not-authenticated)');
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
      print('CloudFirestoreStorage: saveRawChild error: $e');
      return false;
    }
  }

  @override
  Future<Map<String, dynamic>?> readRaw(String path) async {
    if (!_ready) {
      print('CloudFirestoreStorage: not initialized, readRaw($path) skipped');
      return null;
    }
    try {
      return await _readRawRecord(path);
    } catch (e) {
      print('CloudFirestoreStorage: readRaw error: $e');
    }
    return null;
  }

  @override
  Future<List<Map<String, dynamic>>> readRawPrefix(String pathPrefix) async {
    if (!_ready) {
      print(
        'CloudFirestoreStorage: not initialized, readRawPrefix($pathPrefix) skipped',
      );
      return const [];
    }
    final result = <Map<String, dynamic>>[];
    try {
      final segments =
          pathPrefix.split('/').where((s) => s.isNotEmpty).toList();
      final collectionName = segments.first;
      // Префикс для составного id ('\uf8ff' - верхняя граница диапазона
      // строк с этим префиксом); для корневого префикса - вся коллекция.
      final prefix =
          segments.length > 1 ? segments.sublist(1).join('__') : '';
      final query = prefix.isEmpty
          ? firestore.collection(collectionName).limit(100)
          : firestore
              .collection(collectionName)
              .orderBy(FieldPath.documentId)
              .startAt([prefix])
              .endAt(['$prefix\u{F8FF}'])
              .limit(100);
      final snapshot = await _withTimeout(query.get(), 'raw prefix read');
      for (final doc in snapshot.docs) {
        result.add(doc.data());
      }
    } catch (e) {
      print('CloudFirestoreStorage: readRawPrefix error: $e');
    }
    return result;
  }
}
