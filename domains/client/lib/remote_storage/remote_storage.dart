library remote_storage;

import 'dart:async';

import 'package:kinnee/repository/models/models.dart';

export 'firebase_realtime_database.dart';
export 'cloud_firestore.dart';
export 'supabase.dart';
export 'appwrite.dart';

/// Событие изменения реестра в удаленном хранилище.
/// [registryId] - идентификатор реестра, [lastIndex] - индекс последней транзакции в удаленном реестре.
/// По этому событию клиент решает, дочитывать ли новые транзакции и изменившиеся модели.
class RegistryChangeEvent {
  RegistryChangeEvent(this.registryId, this.lastIndex);
  final String registryId;
  final int? lastIndex;
}

class RemoteStorageWriteCollision implements Exception {
  final String message;
  final int statusCode;

  RemoteStorageWriteCollision(this.message, this.statusCode);

  @override
  String toString() => 'RemoteStorageWriteCollision ($statusCode): $message';
}

/// Транспорт НЕ подтвердил запись ответом сервера: нет сети, нет
/// авторизованного пользователя, хранилище не инициализировано, временная
/// ошибка сервера. Репозиторий оставляет транзакцию в очереди до следующего
/// цикла - в отличие от [RemoteStorageWriteCollision] (отказ по правам или
/// коллизия реестра, где правки откатываются).
///
/// Контракт транспорта (реализован в `FirebaseStorage` для RTDB, а также в
/// `AppwriteStorage`, `SupabaseStorage` и `CloudFirestoreStorage` по образцу
/// #117): `saveItems`/`deleteItems` возвращают количество только когда запись
/// подтверждена сервером; во всех остальных случаях бросают это исключение
/// (или коллизию). Вернуть число «как будто залилось» нельзя: репозиторий
/// почистит очередь и историю, а до сервера запись не дойдёт и повторно не
/// отправится.
class RemoteStorageUnavailable implements Exception {
  /// Машиночитаемый код причины: `offline`, `not-authenticated`,
  /// `not-initialized`, код FirebaseException (`unavailable`,
  /// `network-error`, `disconnected`, ...) или `unknown`.
  final String code;

  final String? message;

  const RemoteStorageUnavailable(this.code, [this.message]);

  @override
  String toString() => 'RemoteStorageUnavailable ($code)${message == null ? '' : ': $message'}';
}

abstract class RemoteStorage {  // todo: abstract?
  RemoteStorage();

  /// Фабрики моделей по типу. Callable - как прежние замыкания; транспорт,
  /// которому нужна форма JSON (RTDB: списки приходят словарём), берёт у
  /// фабрики [ModelFactory.jsonListPaths] и не знает имён полей.
  final models = <String, ModelFactory>{
    'Domain': ModelFactory(Domain.fromJson, Domain.jsonListPaths),
    'User': ModelFactory(User.fromJson, User.jsonListPaths),
    'Task': ModelFactory(Task.fromJson, Task.jsonListPaths),
    'TaskList': ModelFactory(TaskList.fromJson),
    'ContactList': ModelFactory(ContactList.fromJson, ContactList.jsonListPaths),
    'Contact': ModelFactory(Contact.fromJson),
    'MemberProfile': ModelFactory(MemberProfile.fromJson),
    'Invitation': ModelFactory(Invitation.fromJson),
    'TimelineEvent': ModelFactory(
      TimelineEvent.fromJson,
      TimelineEvent.jsonListPaths,
    ),
    'FatigueState': ModelFactory(
      FatigueState.fromJson,
      ContextStateNode.jsonListPaths,
    ),
    'MoodState': ModelFactory(MoodState.fromJson, ContextStateNode.jsonListPaths),
    'SleepState': ModelFactory(SleepState.fromJson, ContextStateNode.jsonListPaths),
    'HungerState': ModelFactory(
      HungerState.fromJson,
      ContextStateNode.jsonListPaths,
    ),
    'LifePhaseState': ModelFactory(
      LifePhaseState.fromJson,
      ContextStateNode.jsonListPaths,
    ),
    'ThoughtInbox': ModelFactory(ThoughtInbox.fromJson),
    'RawThought': ModelFactory(RawThought.fromJson, RawThought.jsonListPaths),
  };

  /// Инициализация транспорта. [params] - публичные параметры подключения
  /// проекта из QR storageJoin (шаг 11 ред. 2; для Firebase - apiKey, appId,
  /// messagingSenderId, databaseURL); для «домашнего» слота null - транспорт
  /// берет приложение из конфигурации сборки. [appName] - имя именованного
  /// FirebaseApp для второго инстанса («тип@инстанс»); без него реализациям
  /// с именованными приложениями не обойтись.
  Future<bool> init(
    String instance, {
    String? anonKey,
    Map<String, String>? params,
    String? appName,
  }) async {return false;}

  /// Последний вызов [init] ответил false из-за ОТСУТСТВУЮЩЕЙ конфигурации
  /// сборки (нет dart-define/ключа проекта), а не из-за ошибки сети/кредов
  /// или поврежденных настроек: хранилище недоступно в этой сборке.
  /// [tryLogin]/[initRemoteStorages] пропускают такое хранилище, не вали
  /// логин (как отключенное и неизвестный тип; прод-баг после #117:
  /// дефолтные настройки включают Appwrite, сборки CI без
  /// APPWRITE_PROJECT_ID валили вход существующего пользователя). Реальные
  /// транспорты сбрасывают флаг при каждом вызове init; имеет смысл только
  /// сразу после ответившего false init. Базовая заглушка не выставляет.
  bool initUnconfigured = false;

  Future<bool> createUserAndAuth(String login, String password) async {return false;}

  Future<bool> auth(String login, String password) async {return false;}

  /// Обновление пароля пользователя (например, при смене секрета на устройстве).
  Future<bool> updateUserPassword(String login, String oldPassword, String newPassword) async {return false;}

  Future<dynamic> getItem({required String id}) async {}

  Future<Map<String, Model>> getItems(List ids) async {
    // Get items by list of IDs
    Map<String, Model> items = {};
    return items;
  }
  
  // deletions - tombstones от repository: удалённые ключи map-полей
  // (unlink/removeTask) в виде {modelId: {field: {ключи}}}. Repository
  // вычисляет их по базе ребейза; транспорт только доносит удаления до
  // хранилища и не знает прежнего состояния моделей.
  /// Запись подтверждена сервером - возвращено количество; иначе бросено
  /// [RemoteStorageUnavailable] или [RemoteStorageWriteCollision]
  /// (контракт FirebaseStorage; базовая реализация - заглушка для моков).
  Future<int> saveItems(Map<String, dynamic> items, {Map<String, Map<String, Set<String>>> deletions = const {}}) async {
    return 0;
  }

  Future<int> deleteItems(Map<String, dynamic> items) async {
    return 0;
  }

  /// Есть соединение с сервером хранилища. По умолчанию да (транспортные
  /// моки в тестах всегда «в сети»).
  bool get isConnected => true;

  /// Есть авторизованный пользователь хранилища. По умолчанию да.
  bool get isAuthenticated => true;

  /// Логин (id пользователя), под которым транспорт авторизован. null -
  /// личность не отслеживается (транспортные моки) или сессии нет. Сессии
  /// реальных транспортов персистентны (Firebase Auth переживает выход и
  /// перезапуск процесса) и могут остаться от предыдущего пользователя
  /// устройства - репозиторий сверяет личность перед повторной авторизацией
  /// (prod: POCO/P20 17.12.2026 - офлайн-логин нового пользователя унаследовал
  /// сессию прежнего, правила отвергли запись User-модели не-владельцем).
  String? get authLogin => null;

  /// Закрыть сессию транспорта (выход пользователя). По умолчанию пусто -
  /// мокам сессия не нужна.
  Future<void> signOut() async {}

  /// Запись может быть подтверждена сервером (транспорт сам не пишет,
  /// пока это ложно, и бросает [RemoteStorageUnavailable]).
  bool get isReady => isConnected && isAuthenticated;

  /// Состояние соединения с сервером; `true` - соединено. Репозиторий по
  /// переходу в `true` повторяет отложенную авторизацию и будит синхронизацию:
  /// без сети таймер синхронизации одноразовый, и очередь сама себя не
  /// отправит. По умолчанию поток пуст.
  Stream<bool> get connection => const Stream<bool>.empty();

  /// Форсировать переустановку соединения (возврат сети по системному
  /// сигналу - connectivity/resume). По умолчанию пусто: мокам тестов и
  /// транспортам без такого API кик не нужен.
  void goOnline() {}

  /// [readRegistry] различает «реестра нет» (null) и «чтение не удалось»
  /// (исключение) - обязательное условие сверки реестров.
  bool get canReadRegistries => false;

  /// Читает реестр [id] (последние [count] транзакций). null - реестра в
  /// хранилище нет; ошибка транспорта - исключение.
  Future<Registry?> readRegistry(String id, {int count = 1}) async => null;

  Future<Map<String, Registry>> readRegistries({
    List<String>? ids,
    List<(String id, int? count)>? idsCounts,
    int count = 1
  }) async {
    return {};
  }

  /// Подписка на изменения реестров.
  /// При каждом изменении реестра эмитится [RegistryChangeEvent] с идентификатором
  /// реестра и индексом последней транзакции в удаленном реестре (если известен).
  /// Клиент по этим событиям определяет, какие модели изменились, и дочитывает их
  /// через [getItems] - подписки на отдельные модели не требуются.
  Stream<RegistryChangeEvent> watchRegistries(List<String> ids) async* {}

  /// Записать произвольный JSON по пути (используется для приглашений).
  /// [merge] - слить с существующей записью вместо замены. В RTDB это
  /// update(): отсутствующие ключи остаются на месте, вложенные map
  /// заменяются целиком.
  Future<bool> saveRaw(String path, Map<String, dynamic> json, {bool merge = false}) async {return false;}

  /// Записать примитив/JSON по дочернему пути (листовое значение).
  /// Нужен для протокола приглашений: правила RTDB проверяют голоса
  /// (approvals/$voter - boolean) и статусы по дочерним путям, whole-object
  /// запись с чужими голосами отклоняется (.validate не умеет diff).
  Future<bool> saveRawChild(String path, Object? value) async {return false;}

  /// Прочитать произвольный JSON по пути.
  Future<Map<String, dynamic>?> readRaw(String path) async {return null;}

  /// Прочитать все JSON-объекты по префиксу пути.
  Future<List<Map<String, dynamic>>> readRawPrefix(String pathPrefix) async {return [];}

  /// Освободить подписки хранилища, когда оно больше не подключено.
  void dispose() {}
}
