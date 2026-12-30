import 'dart:async';
import 'dart:collection';
import 'dart:convert';
import 'dart:math';
import 'dart:typed_data';

import 'package:kinnee/local_storage/local_storage.dart';
import 'package:kinnee/local_storage/migrations.dart';
import 'package:kinnee/remote_storage/remote_storage.dart';
import 'package:flutter/foundation.dart' show kIsWeb;
import 'package:flutter/widgets.dart';
import 'package:hashlib/hashlib.dart';

import '../models/models.dart';
import '../mesh/mesh.dart';
import 'exposition.dart';
import 'mesh_sync.dart';
import 'storage_offer.dart';
import 'storage_schema.dart';
import 'sync_window.dart';
import 'system_connectivity.dart';
import '../navigation/navigation_stack.dart';

// Личный домен и контейнер мыслей (шаг 16): personalDomain(),
// ensurePersonalDomain(), thoughtInboxOf() - extension на Repository.
part 'personal_domain.dart';

typedef SyncListener = void Function(String id, dynamic syncedItem);
typedef MergeConflictListener = void Function(
  Map<String, Model> localChanges,
  Map<String, Model> remoteChanges,
);
typedef AccessDeniedListener = void Function(Map<String, dynamic> items);
typedef PeriodicCallback = void Function(int left);
typedef DoneCallback = void Function();
typedef ModelsChangedListener = void Function(ModelsChangedEvent event);

/// Слушатель блокировки синхронизации: код причины (`not-authenticated`)
/// или null, когда блокировка снята.
typedef SyncBlockedListener = void Function(String? code);

/// Исход входа существующего пользователя (шаг 40, D8): экран входа
/// показывает сообщение по каждому исходу - молчаливых путей нет.
enum LoginOutcome {
  /// Вход выполнен, модель пользователя прочитана (локально или с «дома»).
  success,

  /// Неверный ID или секрет (включая неудавшуюся позднюю регистрацию).
  invalidCredentials,

  /// Хранилище недоступно: нет сети, отказ init/чтения модели.
  storageUnavailable,

  /// Хранилище не настроено в этой сборке (нет dart-define/ключа).
  storageNotConfigured,
}

/// Результат [Repository.attemptLogin]: исход и модель пользователя
/// (заполняется только при успехе).
typedef LoginAttempt = ({LoginOutcome outcome, User? user});

/// Причина отказа шага логина по конкретному хранилищу (классификация
/// в [LoginOutcome]); хранилище без записи - шаг прошло или было пропущено.
enum _LoginStorageFailure {
  notConfigured, // нет конфигурации сборки (dart-define/ключ) - пропуск
  missingInstance, // в настройках нет instance
  credentials, // неверный ID или секрет
  unavailable, // init/auth не удалось (сеть, отказ транспорта)
}

/// Фаза фоновой сетевой работы синхронизации.
enum SyncActivityPhase { idle, syncing, deferred, error }

/// Состояние фоновой работы синхронизации — сигнал для амбиентного
/// индикатора UI (принципы — docs/ai/11-ui-background-work.md). Репозиторий
/// уведомляет слушателей только при смене состояния (см.
/// [Repository.addSyncActivityListener]): повторный цикл с той же причиной
/// не спамит, а syncing всегда разрешается в исход (см. [_delayedSync]).
class SyncActivity {
  const SyncActivity.idle()
      : phase = SyncActivityPhase.idle,
        code = null;

  /// Цикл синхронизации пошёл: есть исходящая очередь или отложенная сверка
  /// реестров.
  const SyncActivity.syncing()
      : phase = SyncActivityPhase.syncing,
        code = null;

  /// Цикл отложен транспортом с кодом [code] (нет сети, недоступен сервер,
  /// реестры расходятся): правки остаются в очереди, ретрай по расписанию
  /// репозитория.
  const SyncActivity.deferred(this.code) : phase = SyncActivityPhase.deferred;

  /// Цикл не смог завершить работу: watchdog-таймаут ('watchdog') или откат
  /// пачки по отказу правил ('rollback'). Данные сохранены локально.
  const SyncActivity.error(this.code) : phase = SyncActivityPhase.error;

  final SyncActivityPhase phase;

  /// Код причины транспорта для deferred/error; в UI не показывается
  /// как есть - маппится на строки словаря.
  final String? code;

  @override
  bool operator ==(Object other) =>
      other is SyncActivity && other.phase == phase && other.code == code;

  @override
  int get hashCode => Object.hash(phase, code);

  @override
  String toString() => 'SyncActivity(${phase.name}, $code)';
}

/// Слушатель активности синхронизации.
typedef SyncActivityListener = void Function(SyncActivity activity);

/// Слушатель счётчика неподтверждённых правок: размер исходящей очереди
/// (правки + удаления), ждущей подтверждения сервером.
typedef PendingChangesListener = void Function(int count);

/// Абстрактное бизнес-событие "изменились модели" для бизнес-слоя.
///
/// Не содержит деталей реестров: ни registryId, ни Transaction, ни changeType -
/// бизнес-логике не должны быть известны детали реестров.
/// [actorId] - кто внес изменения (автор транзакции) - бизнес-информация
/// "кто изменил", а не "из какого реестра".
/// [containerId] - id домена/пользователя-контейнера (резолвится из parentId
/// реестра внутри слоя реестров).
/// [changedModels] - изменившиеся модели по id.
class ModelsChangedEvent {
  ModelsChangedEvent({
    required this.actorId,
    required this.containerId,
    required this.changedModels,
  });

  final String actorId;
  final String containerId;
  final Map<String, Model> changedModels;
}

class RebaseCollision implements Exception {
  final String message;
  final int statusCode;

  RebaseCollision(this.message, this.statusCode);

  @override
  String toString() => 'RebaseCollision ($statusCode): $message';
}

// Remote authorization exceptions, бросаются транспортами (Supabase,
// Firebase Realtime Database) и интерпретируются в tryLogin/authRemoteStorages.
class InvalidCredentialException implements Exception {}

class UserAlreadyExistException implements Exception {}

class AuthNetworkException implements Exception {
  final String message;
  AuthNetworkException([this.message = 'Authentication failed']);
}
/// Почему сервер отверг запись после коллизии (Repository._classifyCollision):
/// `rebase` - кто-то записал поверх нашей базы, нужна перебазировка;
/// `denied` - головы равны, гонки не было - отказ по правам;
/// `staleLocal` - удалённый реестр позади локальной базы или отсутствует:
/// локальная голова подтверждена без ответа сервера.
enum CollisionVerdict { rebase, denied, staleLocal }

/// Результат входящего чтения из удаленных хранилищ
/// (Repository._getFromAllRemoteStorages): [items] - прочитанные модели;
/// [answered] - id, чьи маршрутизированные хранилища ответили (готовы и
/// прочитаны без исключения; отсутствие объекта - тоже ответ); [failed] -
/// id готовых хранилищ, чтение которых бросило исключение.
typedef RemoteRead = ({
  Map<String, dynamic> items,
  Set<String> answered,
  Set<String> failed,
});

class Timer {
  Timer([this.done, this.periodic]);
  DoneCallback? done;
  PeriodicCallback? periodic;
  static const int defaultTime = 5;
  static const int defaultPeriod = 1;
  int lastActualPeriod = defaultPeriod;
  int lastActualtime = defaultTime;
  Stream<int>? _timer;
  StreamSubscription<int>? _timerSubscription;

  _start(int time, int? period) {
    _timerSubscription?.cancel();
    _timer = Stream.periodic(
      Duration(seconds: lastActualPeriod),
      (x) => time - x - 1,
    ).take(time);
    _timerSubscription = _timer?.listen(
      periodic,
      onDone: () {
        // Отсчет завершен - снимаем активный таймер, чтобы последующий
        // postpone мог запустить новый отсчет.
        _timer = null;
        _timerSubscription = null;
        done?.call();
      },
      cancelOnError: true,
    );
  }

  start([int? time, int? period]) {
    time = time ?? defaultTime;
    period = period ?? defaultPeriod;
    _start(time, period);
    lastActualPeriod = period;
    lastActualtime = time;
  }

  now() {
    _start(0, 0);
  }

  postpone([int? time]) {
    // Задумка: при активных действиях пользователя синхронизация откладывается,
    // чтобы не плодить синхронизации незавершенных изменений - каждый новый
    // postpone перезапускает отсчет.
    time = time ?? lastActualtime;
    lastActualtime = time;
    _start(time, lastActualPeriod);
  }

  cancel() {
    _timerSubscription?.cancel();
    _timer = null;
  }
}

// Operates (soon) with 3 types of storages (databases):
//    - Local storage - stores data on this device (exclude web).
//    - Remote storage - stores data remotely in back-end database (now it is 3d party).
//    - Peer to peer storage - stores data locally on this device, but periodically updates it from other user devices.
//          Uses remote beacons to get link to user devices.
//          All data transmitted directly between user devices in encrypted form.
//          Merge conflicts solves according user chosen merge politic.

/// Строка каталога «домашних» хранилищ для пикера экрана входа (шаг 40).
class HomeStorageInfo {
  /// Ключ хранилища (совпадает с ключом [Repository.knownRemoteStorages]).
  final String type;

  /// Можно выбрать «домом» в v1. Не-offered типы показываются в пикере
  /// недействующими (D10), выбор у них отключен.
  final bool offered;

  /// Релей пушей читает этот бэкенд (v1 - только RTDB, D11); у остальных
  /// типов в пикере подпись «без push-уведомлений».
  final bool pushes;

  const HomeStorageInfo({
    required this.type,
    required this.offered,
    required this.pushes,
  });
}

/// Версия приложения этой сборки (dart-define APP_VERSION - тот же источник,
/// что у страницы настроек; без dart-define - 'dev', как и там). Смена
/// значения между запусками - сигнал одноразового прохода дочитывания
/// пропущенного ([Repository._refetchSkippedModels], D11 дизайна шага 22):
/// новая сборка читает фабрикой типы, которых прежняя не знала.
const String kAppVersion = String.fromEnvironment(
  'APP_VERSION',
  defaultValue: 'dev',
);

/// Ключ OperationalBox: версия приложения, для которой проход дочитывания
/// уже выполнен. Отсутствие - проход ещё не выполнялся (сборка без этого
/// механизма могла уже накопить пропуски - проход запускается и тогда).
const String kRefetchLastAppVersionKey = 'schema.refetch_last_app_version';

/// Сколько последних транзакций одного реестра просматривает проход
/// дочитывания. Новые типы приезжают свежими транзакциями; глубокий хвост
/// давно неизменявшихся id (создан и удалён до обновления) проход не
/// догоняет - ограничение держит стоимость прохода (jsonDecode строк
/// реестра на старте) предсказуемой.
const int kRefetchScanTransactions = 1000;

class Repository {
  static late Repository instance;
  Repository({
    LocalStorage? localStorage,
    Map<String, RemoteStorage>? remoteStorages,
    Stream<void>? systemWake,
    MeshStorage? mesh,
    String appVersion = kAppVersion,
  }) : _localStorage = localStorage ?? IsarStorage(),
       _remoteStorages = remoteStorages ?? <String, RemoteStorage>{},
       _systemWake = systemWake,
       _mesh = mesh,
       _appVersion = appVersion;

  /// Версия приложения этой сборки (см. [kAppVersion]); инъекция - для
  /// тестов смены версии.
  final String _appVersion;

  bool late = true;

  // # Mesh (p2p, шаг 51) — канал доставки конвертов между своими
  // устройствами, ВНЕ `_remoteStorages` (D9): облако подтверждает, mesh
  // ускоряет (D4). Жизненный цикл привязан к пользователю (D10): экземпляр
  // создаётся при включённой настройке `mesh.enabled` (по умолчанию выкл -
  // посадка полностью no-op: ни линка, ни маяка, ни потоков), стартует
  // после логина, останавливается на выходе. Инъекция [mesh] - для тестов
  // (MemoryMeshLink); прод создаёт LAN-линк и маяк лениво при первом
  // включении настройки ([_createDefaultMesh], web - null: нет dart:io).
  final MeshStorage? _mesh;
  MeshStorage? _defaultMesh;
  MeshSync? _meshSync;

  /// Текущий mesh (null - mesh выключен или сборка без dart:io).
  MeshStorage? get mesh => _mesh ?? _defaultMesh;

  /// Включён ли обмен по локальной сети в настройках пользователя (D10:
  /// стартует после логина только при включённой настройке).
  static bool isMeshEnabled(Map<String, dynamic> settings) =>
      settings.getDeep('mesh.enabled', defaultValue: false) == true;

  /// Пересобирает mesh-сессию по настройке текущего пользователя: стартует
  /// (создавая при необходимости прод-инстанс) или останавливает. Ошибки -
  /// только в лог (D12).
  Future<void> applyMeshSettings() async {
    final userId = myId;
    if (userId == null) {
      await _stopMesh();
      return;
    }
    final enabled = isMeshEnabled(_localStorage.getUserSettings(userId) ?? {});
    if (!enabled) {
      await _stopMesh();
      return;
    }
    var storage = mesh;
    storage ??= _createDefaultMesh();
    if (storage == null) return; // web/платформа без линка - no-op
    _defaultMesh ??= storage;
    _meshSync ??= MeshSync(this, storage)..attach();
    _forwardPairingRequests(storage);
    if (!storage.isStarted) {
      try {
        await storage.start(userId);
        print('Mesh started for user ${_shortId(userId)}');
      } on Object catch (e) {
        print('Mesh start failed: $e');
      }
    }
    // Объявить пирам свои головы после старта: у включившего настройку
    // устройства и у его пиров сразу начинается догон.
    unawaited(_meshSync?.announceConfirmedHeads());
  }

  /// Включает/выключает обмен по локальной сети для текущего пользователя
  /// (D5: настройка называется честно; D10: старт/стоп сессии) и пересобирает
  /// mesh. Настройка персистится в per-user боксе; вызов из UI (тумблер).
  Future<void> setMeshEnabled(bool enabled) async {
    final userId = myId;
    if (userId == null) return;
    try {
      final meUser = me;
      final settings = Map<String, dynamic>.from(meUser.settings);
      settings['mesh'] = {'enabled': enabled};
      meUser.settings = settings;
      await _localStorage.setUserSettings(userId, settings);
    } on Object catch (e) {
      print('Mesh setting persist failed: $e');
      return;
    }
    await applyMeshSettings();
  }

  /// Прод-инстанс: LAN-линк + маяк + per-user сторы в секретах локального
  /// хранилища (D6, схема Isar не меняется). null - платформа без dart:io
  /// (заглушки линка бросают UnsupportedError) или упавший подъём I/O.
  MeshStorage? _createDefaultMesh() {
    try {
      return MeshStorage(
        link: LanMeshLink(),
        beacon: MeshBeacon(),
        keyStore: UserSecretsMeshKeyStore(_LocalStorageMeshSecrets(this)),
        peerStore:
            UserSecretsMeshPeerStore(_LocalStorageMeshSecrets(this)),
      );
    } on Object catch (e) {
      // web (нет dart:io) - mesh не существует, посадка no-op (D10): шум
      // «не доступно» на каждый логин/тумблер не печатается (ревью PR 3) -
      // на web это штатный путь, а не сбой. Не-web платформа - сбой в лог.
      if (!kIsWeb) print('Mesh is not available on this platform: $e');
      return null;
    }
  }

  Future<void> _stopMesh() async {
    try {
      await _meshSync?.dispose();
    } on Object catch (e) {
      print('Mesh sync dispose failed: $e');
    }
    _meshSync = null;
    try {
      // Резолвер (инъекция или лениво созданный прод-инстанс).
      await mesh?.stop();
    } on Object catch (e) {
      print('Mesh stop failed: $e');
    }
  }

  /// Безопасный префикс id для логов (тестовые id короче 8 символов).
  static String _shortId(String id) =>
      id.length <= 8 ? id : id.substring(0, 8);

  // Стабильный поток запросов сопряжения для UI (D6): mesh создаётся лениво
  // при включении настройки, а слушатель диалога живёт всегда - события
  // форвардятся из текущего экземпляра, подписка UI не пересоздаётся.
  final StreamController<MeshPairingRequest> _meshPairingEvents =
      StreamController<MeshPairingRequest>.broadcast();
  StreamSubscription<MeshPairingRequest>? _meshPairingForwardSub;

  /// Входящие запросы сопряжения (вне зависимости от жизни mesh-инстанса).
  Stream<MeshPairingRequest> get meshPairingRequests =>
      _meshPairingEvents.stream;

  void _forwardPairingRequests(MeshStorage storage) {
    _meshPairingForwardSub?.cancel();
    _meshPairingForwardSub = storage.pairingRequests.listen(
      (request) {
        if (!_meshPairingEvents.isClosed) _meshPairingEvents.add(request);
      },
      onError: (Object error) => print('Mesh pairing stream failed: $error'),
    );
  }

  // Системный сигнал «сеть изменилась» (инъекция для тестов; без инъекции
  // init() создаёт реальный источник [systemConnectivityChanges] лениво).
  // Repository живёт весь запуск приложения - подписка не отменяется
  // никогда, ссылка на неё не хранится.
  final Stream<void>? _systemWake;

  // Бэкофф офлайн-ретраев: событие .info/connected на OEM-прошивках может
  // не прийти вовсе (ферма 18.12: 6-10+ минут молчания при рабочей сети),
  // поэтому после offline-defer цикл ретраится сам, а перед ретраем
  // незасоединённые транспорты кикаются goOnline. Сброс - в циклах,
  // подтверждённых сервером (рядом с _setSyncBlocked(null)).
  static const _offlineBackoff = [5, 10, 20, 40, 60];
  int _offlineBackoffIdx = 0;

  /// Последний запланированный интервал офлайн-бэкоффа: тестам ждать
  /// 5-60 с нереально, интервал наблюдается напрямую.
  @visibleForTesting
  int? lastOfflineBackoff;

  // Таймер цикла синка. null только до init(): postponeSync/now гейтит флаг
  // [late]. Nullable вместо late Timer: тесты эмулируют «после init»
  // ручным late = false без init - чтение _sync там обязано тихо
  // разойтись (wakeRemoteStorages после логина зовет postponeSync), а не
  // ронять LateInitializationError. В проде late == false <=> _sync задан.
  Timer? _sync;

  // Отложить синхронизацию (безопасно до вызова init - например, в тестах).
  // [seconds] - отсчёт; по умолчанию обычный дебаунс.
  void postponeSync([int? seconds]) {
    if (late) return;
    if (seconds == null) {
      _sync?.postpone();
    } else {
      _sync?.postpone(seconds);
    }
  }

  // Коды RemoteStorageUnavailable, после которых очередь будит событие
  // соединения (нет аккаунта / хранилище не готово - личность не доказана);
  // для остальных репозиторий планирует ретрай сам. `offline` перехватывается
  // веткой бэкоффа выше (событие соединения на OEM-прошивках может не прийти
  // вовсе), в множестве остаётся: по смыслу это тоже код «ждёт reconnect».
  static const _wokenByReconnect = {'offline', 'not-authenticated', 'not-initialized'};

  /// Будит следующий цикл после неподтверждённой записи, если это не сделает
  /// событие соединения: сверка после коллизии - один доп. цикл через 5 с,
  /// серверные ошибки при живом соединении - ретрай через 30 с. `offline`
  /// раньше ждал только событие соединения - на OEM-прошивках оно может не
  /// прийти (см. [_offlineBackoff]), теперь ретраится сам с бэкоффом.
  void _rescheduleAfter(String code) {
    if (code == 'stale-local-registry') {
      postponeSync();
    } else if (code == 'offline') {
      // SDK мог не заметить возврат сети: кик незасоединённых транспортов
      // перед ретраем, затем бэкофф (5 -> 60 с, кап).
      _kickOfflineTransports();
      lastOfflineBackoff =
          _offlineBackoff[min(_offlineBackoffIdx, _offlineBackoff.length - 1)];
      postponeSync(lastOfflineBackoff);
      _offlineBackoffIdx++;
    } else if (!_wokenByReconnect.contains(code)) {
      postponeSync(30);
    }
  }

  /// goOnline + проба ВСЕМ транспортам: системный сигнал говорит «сеть
  /// есть», а собственный трекер сети SDK может спать (см. [_offlineBackoff]).
  /// Гейт `!isConnected` - дыра: свежий инстанс до первого ответа
  /// .info/connected имеет _connected == null -> isConnected true -> его кик
  /// пропускался, и после relogin (fresh-инстансы + соединение за idle)
  /// проба-оживление не запускалась вовсе (run 51419153108: транспорт
  /// навсегда disconnected). goOnline идемпотентен, проба - одноразовый
  /// листен: кикать можно безусловно.
  void _kickOfflineTransports() {
    for (final storage in _remoteStorages.values) {
      storage.goOnline();
    }
  }

  /// Пробуждение по системному сигналу (connectivity/resume): кик
  /// незасоединённых транспортов, сверка реестров и синхронизация.
  /// Сеть вернулась - не ждём унаследованный офлайн-бэкофф: 5 с (обычный
  /// дебаунс), кику goOnline нужно время на реконнект SDK.
  /// Безопасно до init(): postponeSync - no-op, пока late == true.
  /// Маркеры замка схемы перечитываются: версия могла смениться, пока
  /// сеть была недоступна.
  void wakeRemoteStorages() {
    _kickOfflineTransports();
    _invalidateSchemaStates();
    requestRegistryReconcile();
    // Догон по LAN (D10): discovery маяком и hello к известным пирам.
    unawaited(_meshSync?.wake());
    postponeSync(5);
  }

  // # Блокировка синхронизации.
  //
  // Цикл отложен транспортом, и очередь сама не уедет: нет аккаунта при
  // живом соединении (неверный секрет, учетка не восстанавливается). Без
  // сигнала пользователю в логе только вечное «Sync deferred
  // (not-authenticated)», а правки остаются на устройстве. Слушатели узнают
  // код блокировки один раз при переходе - каждый отложенный цикл не спамит;
  // null приходит, когда очередной цикл подтвердил запись сервером. Офлайн и
  // временные ошибки сервера блокировкой не считаются: там очередь уедет
  // сама при возврате сети или по ретраю.

  final _syncBlockedListeners = <int, SyncBlockedListener>{};
  int _syncBlockedListenersCounter = 0;
  String? _syncBlockedCode;

  /// Код текущей блокировки синхронизации или null.
  String? get syncBlockedCode => _syncBlockedCode;

  int addSyncBlockedListener(SyncBlockedListener listener) {
    _syncBlockedListeners[_syncBlockedListenersCounter] = listener;
    return _syncBlockedListenersCounter++;
  }

  void removeSyncBlockedListener(int id) {
    _syncBlockedListeners.remove(id);
  }

  /// Уведомляет только об изменении: повторный отложенный цикл с тем же
  /// кодом не сообщается заново.
  void _setSyncBlocked(String? code) {
    // null - «пересчитать по состоянию»: замок схемы сильнее (приложение
    // старее хранилища - глобальное условие), затем неподключенный «дом»
    // (шаг 40: подтверждённые циклы прочих хранилищ и пустая очередь его
    // не снимают - снимает только подключение «дома»; docs/ai/11).
    if (code == null && _schemaLockedSeen.isNotEmpty) {
      code = kSyncBlockedSchemaTooNew;
    } else if (code == null && _isHomeUnavailable) {
      code = 'home-unavailable';
    }
    if (code == _syncBlockedCode) return;
    _syncBlockedCode = code;
    for (final listener in _syncBlockedListeners.values.toList()) {
      try {
        listener(code);
      } catch (e) {
        // Слушатель - это UI: его ошибка не должна ронять цикл синхронизации.
        print('Sync blocked listener failed: $e');
      }
    }
  }

  /// Цикл отложен транспортом с кодом [code]. Отсутствие аккаунта -
  /// единственная причина, которая не проходит сама, поэтому о ней
  /// сообщается пользователю. Остальные коды (офлайн, ошибки сервера,
  // сверка реестра) снимаются следующим циклом без участия пользователя.
  void _reportSyncBlock(String code) {
    // При офлайне код не считается блокировкой аккаунта: транспорт без
    // проверки соединения отвечает так и без сети.
    if (code == 'not-authenticated' && _remotesConnected) {
      _setSyncBlocked('not-authenticated');
    }
  }

  // # Замок схемы хранилища (шаг 10).
  //
  // Маркер `schema/version` в корне каждого хранилища (классификация и
  // константы - storage_schema.dart). Читается ДО записи и подписок: готовые
  // хранилища без свежего состояния - в начале цикла синка, под тем же
  // мьютексом; таймаут - на стороне репозитория (у readRaw своего нет).
  // Перечитывание - по событию: возврат сети ([_onRemoteConnected]),
  // системный сигнал ([wakeRemoteStorages]) и отказ прав (ветка отката
  // цикла) сбрасывают состояния в unchecked. «Слишком новое» хранилище
  // ставится на паузу целиком (чтение, запись, подписки) - кластеры
  // отфильтровываются до отправки, без откатов и без шторма
  // permission-denied; остальные хранилища работают (изоляция
  // по-хранилищно, как готовность транспорта). Хранилище без маркера -
  // легаси: совместимо, маркер поднимается лениво (один раз за сессию,
  // при отказе - не повторять до реконнекта). Отказ постановки (чужие
  // правила без узла schema) - не ошибка: хранилище остаётся «без замка».

  /// Состояние замка по ключу подключения ([_remoteStorages]).
  final Map<String, StorageSchemaState> _storageSchemaStates = {};

  /// Ключи, чьё последнее ПРИМЕНЁННОЕ состояние - locked. Живёт отдельно от
  /// [_storageSchemaStates]: инвалидация (событие, wake) сбрасывает состояния
  /// в unchecked до перечитывания, а память о замке должна её переживать -
  /// иначе снятие замка по resume не распознаётся как переход (не гасится
  /// баннер, не переустанавливаются подписки). Наполняется в
  /// [_applySchemaState].
  final Set<String> _schemaLockedSeen = {};

  /// Маркер поднимается один раз за сессию на хранилище; при отказе попытка
  /// не повторяется до реконнекта (множество чистится в [_onRemoteConnected]).
  final Set<String> _schemaMarkerAttempted = {};

  /// Чтение маркера ограничено таймаутом на стороне репозитория
  /// (у readRaw транспорта своего нет). visibleForTesting - тесты ставят
  /// короткий, чтобы не ждать секунд.
  @visibleForTesting
  Duration schemaMarkerTimeout = const Duration(seconds: 10);

  /// Замок схемы в v1 - только RTDB (design 3.3): остальные транспорта не
  /// ходят за маркером и считаются «без замка» (совместимыми) - они
  /// реализуют контракт «документ schema в корне» в своих шагах. Тестовые
  /// стабы (прямые наследники [RemoteStorage]) гейт проходят сознательно.
  bool _isSchemaLockTransport(RemoteStorage storage) =>
      storage is! CloudFirestoreStorage &&
      storage is! SupabaseStorage &&
      storage is! AppwriteStorage;

  /// Залочено ли хранилище по ключу (маркер новее сборки).
  bool _isStorageKeySchemaLocked(String key) =>
      _schemaLockedSeen.contains(key);

  /// Пауза хранилища по ключу: залочено или ещё не проверено
  /// (unchecked/checking - «не используется, как неготовое», таблица
  /// состояний дизайна). Чтение, подписки и сверка работают только с
  /// проверенными совместимыми хранилищами: форму, которую сборка не умеет
  /// читать, нельзя вливать в локальную базу.
  bool _isStorageKeySchemaPaused(String key) {
    final kind = _storageSchemaStates[key]?.kind;
    return kind == StorageSchemaKind.locked ||
        kind == StorageSchemaKind.unchecked ||
        kind == StorageSchemaKind.checking;
  }

  /// Пауза инстанса хранилища (в подключенных бывают две записи на один
  /// инстанс - консервативно: пауза по любому из его ключей).
  bool _isStorageSchemaPaused(RemoteStorage storage) => _remoteStorages.entries
      .where((entry) => entry.value == storage)
      .any((entry) => _isStorageKeySchemaPaused(entry.key));

  /// Публичный предикат для писателей мимо очереди синка (пуш-интенты,
  /// пуш-токены, правила уведомлений, приглашения): в залоченное
  /// хранилище не-модели не пишутся. Строгий замок (только locked): пауза
  /// проверки писателей мимо очереди не глушит - записи моделей и так идут
  /// через цикл, где unchecked-хранилища проверены до отправки.
  bool isStorageSchemaLocked(RemoteStorage storage) => _remoteStorages.entries
      .where((entry) => entry.value == storage)
      .any((entry) => _isStorageKeySchemaLocked(entry.key));

  /// Залочен ли маршрут модели (та же маршрутизация, что у записи пачки:
  /// [_storageForModel] с резолвером «дома» [homeStorage]).
  bool _isModelSchemaLocked(Model model) {
    final storage = _storageForModel(model) ?? homeStorage();
    return storage != null && isStorageSchemaLocked(storage);
  }

  /// Guard кросс-ссылок окна записи (шаг 57, п. 3.3(1); дыры закрыты по
  /// вердикту 5.4 #215, п. 2): [model] ссылается ([User.domainsIds] и
  /// легаси-ссылки [Model.children] - правило `children/$chid` то же) на
  /// домен, которого нет на сервере (реестра нет - [Domain.registryId]
  /// пуст) и которого нет в карте хранилищ. Единственная кросс-кластерная
  /// ссылка правил RTDB, способная отвергнуть ЧАСТЬ пачки там, где целая
  /// прошла бы: `domainsIds/$did` требует домен в итоговом дереве models
  /// или запись в `domainStorages`. true - модель удерживается целиком
  /// (hold); ложное срабатывание - цена hold, потеря данных невозможна
  /// (R9).
  ///
  /// Дыры ревью 5.4 (#215, п. 2), закрыты:
  /// (а) карта берётся из ОТПРАВЛЯЕМОГО экземпляра (`model.domainStorages`),
  ///     не из кэша `me` - правила смотрят итоговое дерево записи;
  /// (б) домен не найден локально - блокирует, но только при замке в
  ///     очереди ([heldIds] непуст): в разблокированном полном окне
  ///     «me приехал, домен ещё доезжает» - штатный переход, hold без
  ///     повода задержал бы правки профиля на каждом свежем устройстве;
  /// (в) легаси-ссылки через `children` проверяются наравне с `domainsIds`;
  /// (г) маршрут домена проверяется независимо от очереди (R8): после
  ///     перезапуска под замком несинкнутый домен в очереди отсутствует,
  ///     а `me` уехал бы без него и получил denied-откат.
  bool _blockedByLockedRef(Model model, Set<String> heldIds) {
    if (model is! User) return false;
    final refIds = <String>{
      ...model.domainsIds,
      ...model.children.keys,
    }..removeWhere((id) => id.isEmpty);
    for (final domainId in refIds) {
      // (а) карта отправляемого экземпляра: запись есть - правила
      // пропустят ссылку (оговорка карты хранилищ в database.rules.json).
      final address = model.domainStorages[domainId];
      if (address != null && address.isNotEmpty) continue;
      // Нетипизированное чтение: в me.children легаси-ссылки лежат НЕ
      // только на домены (ContactList знакомства - me.linkTo(list) идет
      // через базовый Model.linkTo). getItems<Domain> по такому id
      // бросил бы «type 'ContactList' is not a subtype of type 'Domain'»
      // и уронил ВЕСЬ цикл синка (patrol smoke 01.01.2027: очередь
      // знакомства не подтверждалась никогда, syncBlockedCode=null).
      final child = _localStorage.getItems<Model>([domainId])[domainId];
      if (child == null) return heldIds.isNotEmpty;
      // (б) домена нет и локально - ссылку нечем доказать: hold при
      // замке в очереди, пропуск в разблокированном окне (см. док).
      if (child is! Domain) continue; // легаси-ссылка не на домен:
      // не-доменный ребёнок под замком не держит me (осознанное сужение:
      // denied-откат + ретрай самоисцеляются, потерь нет — R9; правила
      // `children/$chid` требуют домен в дереве/пачке, не тип ребёнка)
      if (child.registryId.isNotEmpty) continue; // домен на сервере
      // Домена на сервере нет и записи в карте нет: запись без него в
      // той же пачке ответит permission-denied, если он удержан замком...
      if (heldIds.contains(domainId)) return true;
      // ...или (г) его хранилище залочено - независимо от очереди (R8:
      // после перезапуска под замком несинкнутый домен в очереди
      // отсутствует, очередь в памяти).
      if (_isModelSchemaLocked(child)) return true;
    }
    return false;
  }

  /// Тестам: guard кросс-ссылок окна записи (см. [_blockedByLockedRef]).
  /// Регресс 01.01.2027 (patrol smoke, краснота main): легаси-ссылка
  /// me.children на НЕ-домен (ContactList знакомства) раньше читалась
  /// getItems<Domain> - TypeError «ContactList is not a subtype of
  /// Domain» ронял весь цикл синка, очередь не подтверждалась никогда.
  @visibleForTesting
  bool blockedByLockedRefForTest(Model model, Set<String> heldIds) =>
      _blockedByLockedRef(model, heldIds);

  /// Читает маркеры готовых хранилищ без свежего состояния (в начале цикла,
  /// под мьютексом синка). Отказ/таймаут чтения - fail-open совместимость
  /// этой сессии ([StorageSchemaKind.unreadable]); отсутствие маркера -
  /// легаси. Нагейтированные транспорта (не RTDB - v1) и неготовые
  /// считаются «без замка». Снятие замка (в т.ч. по resume после
  /// инвалидации - память о замке в [_schemaLockedSeen]) переустанавливает
  /// подписки реестров и гасит баннер; обычное перечитание подписки не
  /// трогает - лишние вызовы updateRegistryWatches меняют счётчик
  /// переподписок (fake-транспорты отдают пустой стрим, onDone снимает
  /// подписку немедленно).
  Future<void> _refreshSchemaStates() async {
    final lockedBefore = _schemaLockedSeen.toSet();
    final pending = <MapEntry<String, RemoteStorage>>[
      for (final entry in _remoteStorages.entries)
        if (entry.value.isReady && _isSchemaLockTransport(entry.value))
          if (_storageSchemaStates[entry.key] == null ||
              _storageSchemaStates[entry.key]!.kind ==
                  StorageSchemaKind.unchecked)
            entry,
    ];
    // Нагейтированные и не-RTDB: «без замка», совместимы - без чтения и
    // попытки постановки маркера (v1 - только RTDB, design 3.3).
    for (final entry in _remoteStorages.entries) {
      if (entry.value.isReady &&
          !_isSchemaLockTransport(entry.value) &&
          (_storageSchemaStates[entry.key] == null ||
              _storageSchemaStates[entry.key]!.kind ==
                  StorageSchemaKind.unchecked)) {
        _applySchemaState(
          entry.key,
          const StorageSchemaState(StorageSchemaKind.compatible),
        );
      }
    }
    if (pending.isEmpty) return;
    await Future.wait(
      pending.map((entry) async {
        final state = await _readSchemaState(entry.value);
        _applySchemaState(entry.key, state);
        // Бэкфилл прода (нет маркера) и подъём (ниже своей версии) - лениво.
        final needsMarker = state.kind == StorageSchemaKind.legacy ||
            (state.kind == StorageSchemaKind.compatible &&
                state.version < kStorageProtocolVersion);
        if (needsMarker) await _tryWriteSchemaMarker(entry.key, entry.value);
      }),
    );
    if (lockedBefore.isNotEmpty && _schemaLockedSeen.isEmpty) {
      // Замок снят (переход распознан по [_schemaLockedSeen] - после
      // инвалидации состояние unchecked): подписки снимал переход в locked -
      // переустанавливаем (очередь никто не чистил, уедет сама).
      await updateRegistryWatches();
    }
  }

  Future<StorageSchemaState> _readSchemaState(RemoteStorage storage) async {
    try {
      final marker =
          await storage.readRaw(kSchemaMarkerPath).timeout(schemaMarkerTimeout);
      return classifySchemaMarker(marker);
    } catch (e) {
      // Таймаут: отдельное состояние fail-open, а не легаси. Нюанс RTDB:
      // readRaw глотает ошибки чтения в null (firebase_realtime_database),
      // поэтому настоящий отказ чтения неотличим от «маркера нет» и доходит
      // до нас как legacy - тоже fail-open (работа как сегодня, попытка
      // постановки маркера). unreadable достижим только таймаутом.
      return const StorageSchemaState(StorageSchemaKind.unreadable);
    }
  }

  Future<void> _tryWriteSchemaMarker(String key, RemoteStorage storage) async {
    if (_schemaMarkerAttempted.contains(key)) return;
    _schemaMarkerAttempted.add(key);
    try {
      final written = await storage
          .saveRaw(
            kSchemaMarkerPath,
            schemaMarkerPayload(
              updatedBy: myId ?? '',
              updatedAtMs: DateTime.now().millisecondsSinceEpoch,
            ),
            merge: true,
          )
          .timeout(schemaMarkerTimeout);
      if (!written) {
        // Чужие правила без узла schema (или отказ): хранилище остаётся
        // «без замка», повтор - после реконнекта.
        print('Schema marker at $key not written - will retry on reconnect');
      }
    } catch (e) {
      print('Schema marker write at $key failed: $e');
    }
  }

  /// Применяет новое состояние: переход в locked снимает действующую
  /// подписку хранилища и сообщает баннер; выход из locked - снимает.
  /// Переходы распознаются по [_schemaLockedSeen] (не по текущему состоянию):
  /// после инвалидации состояние unchecked, а память о замке живёт.
  void _applySchemaState(String key, StorageSchemaState state) {
    final wasLocked = _schemaLockedSeen.contains(key);
    _storageSchemaStates[key] = state;
    if (state.isLocked) {
      _schemaLockedSeen.add(key);
    } else {
      _schemaLockedSeen.remove(key);
    }
    if (!wasLocked && state.isLocked) {
      print(
        'Schema lock: storage $key is too new '
        '(marker ${state.version} > $kStorageProtocolVersion) - reads, writes and watches are paused',
      );
      final storage = _remoteStorages[key];
      if (storage != null) _dropRegistryWatch(storage);
      _setSyncBlocked(kSyncBlockedSchemaTooNew);
    } else if (wasLocked && !state.isLocked) {
      print(
        'Schema lock released at $key (marker ${state.version <= 0 ? 'legacy/unread' : state.version})',
      );
      _setSyncBlocked(null);
    }
  }

  /// Перечитать маркеры по событию (возврат сети, системный сигнал, отказ
  /// прав): состояния сбрасываются в unchecked - ближайший цикл перечитает.
  void _invalidateSchemaStates() {
    if (_storageSchemaStates.isEmpty) return;
    for (final key in _storageSchemaStates.keys.toList()) {
      _storageSchemaStates[key] = const StorageSchemaState(
        StorageSchemaKind.unchecked,
      );
    }
  }

  // # Активность синхронизации и счётчик неподтверждённых правок.
  //
  // Фоновая сетевая работа наблюдаема (принципы UI фоновой работы —
  // docs/ai/11-ui-background-work.md): индикатор в UI рисует только то, что
  // репозиторий уже знает. Слушатель узнаёт о смене состояния один раз при
  // переходе (образец — [_setSyncBlocked]): повторный цикл с той же причиной
  // не спамит. Ошибки слушателей не роняют цикл синхронизации.

  final _syncActivityListeners = <int, SyncActivityListener>{};
  int _syncActivityListenersCounter = 0;
  SyncActivity _syncActivity = const SyncActivity.idle();

  /// Текущее состояние фоновой работы синхронизации.
  SyncActivity get syncActivity => _syncActivity;

  int addSyncActivityListener(SyncActivityListener listener) {
    _syncActivityListeners[_syncActivityListenersCounter] = listener;
    return _syncActivityListenersCounter++;
  }

  void removeSyncActivityListener(int id) {
    _syncActivityListeners.remove(id);
  }

  /// Уведомляет только об изменении состояния.
  void _setSyncActivity(SyncActivity activity) {
    if (activity == _syncActivity) return;
    _syncActivity = activity;
    for (final listener in _syncActivityListeners.values.toList()) {
      try {
        listener(activity);
      } catch (e) {
        // Слушатель - это UI: его ошибка не должна ронять цикл синхронизации.
        print('Sync activity listener failed: $e');
      }
    }
  }

  /// Тестам индикатора: не гонять реальные циклы синка ради перехода
  /// состояния (см. [_setSyncActivity] - уведомление только при изменении).
  @visibleForTesting
  void setSyncActivityForTest(SyncActivity activity) =>
      _setSyncActivity(activity);

  /// Цикл начался: syncing сообщается, только если есть работа (исходящая
  /// очередь или отложенная сверка реестров) - пустой дебаунс-цикл не
  /// мигает индикатором. Без удалённых хранилищ syncing не ставится вовсе:
  /// синить некуда, и syncing вечно висел бы над непустой очередью -
  /// правки видны метками, индикатор молчит.
  void _reportSyncing() {
    if (_remoteStorages.isEmpty) return;
    if (outgoingChanges.isEmpty &&
        outgoingDeletes.isEmpty &&
        !_reconcilePending) {
      return;
    }
    _setSyncActivity(const SyncActivity.syncing());
  }

  final _pendingChangesListeners = <int, PendingChangesListener>{};
  int _pendingChangesListenersCounter = 0;
  int _lastPendingChangesCount = 0;

  /// Сколько правок и удалений ждут подтверждения сервером.
  int get pendingChangesCount =>
      outgoingChanges.length + outgoingDeletes.length;

  /// id моделей, чьи правки или удаления стоят в очереди, - метки
  /// «не подтверждено» на элементах UI.
  Set<String> get pendingChangeIds => {
        for (final item in outgoingChanges) (item as Model).id,
        for (final item in outgoingDeletes) (item as Model).id,
      };

  int addPendingChangesListener(PendingChangesListener listener) {
    _pendingChangesListeners[_pendingChangesListenersCounter] = listener;
    return _pendingChangesListenersCounter++;
  }

  void removePendingChangesListener(int id) {
    _pendingChangesListeners.remove(id);
  }

  /// Уведомляет только при изменении размера очереди.
  void _notifyPendingChanges() {
    final count = pendingChangesCount;
    if (count == _lastPendingChangesCount) return;
    _lastPendingChangesCount = count;
    for (final listener in _pendingChangesListeners.values.toList()) {
      try {
        listener(count);
      } catch (e) {
        print('Pending changes listener failed: $e');
      }
    }
  }

  /// Все подключённые хранилища сообщают о соединении с сервером.
  bool get _remotesConnected =>
      _remoteStorages.isNotEmpty &&
      _remoteStorages.values.every((storage) => storage.isConnected);

  // Номер дефолтного sync-слушателя. Дефолтные слушатели регистрируются при
  // первом обращении (см. [addSyncListener]) и складывают приехавшие модели
  // в локальное хранилище; конфликты и отказы в доступе логируются.
  late final int defaultSyncSubscriber = addSyncListener(
    _defaultSyncListener,
    _defaultMergeConflictListener,
    _defaultAccessDeniedListener,
  );

  // Локальное хранилище есть всегда, это основное хранилище
  final LocalStorage _localStorage;

  // Удаленное хранилище позволяет хранить состояние
  // Их может быть много
  // Какие именно доступны - нужно узнать из пользовательских настроек
  final Map<String, RemoteStorage> _remoteStorages;

  // Холодное хранилище предназначено для бесконечно долгого хранения данных
  // Их может быть много
  //Map<String, RemoteStorage> _coldStorages = {}

  // Распределенное хранилище (шаг 51) — посажено выше: [mesh], [MeshSync]
  // (lib/repository/repository/mesh_sync.dart). Канал доставки конвертов
  // между СВОИМИ устройствами, вне `_remoteStorages`: облако подтверждает,
  // mesh ускоряет (D4). «Хранение на устройствах других пользователей» и
  // вычислительная сеть — будущий публичный контур (раздел 10 дизайна,
  // отдельный RFC рядом с #127).

  final knownRemoteStorages = <String, Function()>{
    'FirebaseRealtimeDatabase': () => FirebaseStorage(),
    'CloudFirestore': () => CloudFirestoreStorage(),
    'Supabase': () => SupabaseStorage(),
    'Appwrite': () => AppwriteStorage(),
  };

  // # Исходящая очередь: свои изменения, ожидающие отправки в удаленные хранилища.
  // Заполняется через saveModel(s)/deleteModel.
  var outgoingChanges = Queue<dynamic>();
  var outgoingDeletes = Queue<dynamic>();

  // Listeners to incoming changes
  var syncListeners = <int, SyncListener>{}; // by subscribers
  var mergeConflictListeners = <int, MergeConflictListener>{}; // by subscribers
  // Уведомляется, когда удаленное хранилище отказывает в записи изменений (нет прав доступа)
  var accessDeniedListeners = <int, AccessDeniedListener>{}; // by subscribers
  var syncBackIndex = <int, Set<String>>{}; // for find all IDs by subscriber
  int subscribersCounter = 0;
  var incomingSyncIds = <String, Set<int>>{}; // with set of subscribers

  var syncedThisTime = <String>{};

  Future<void> init() async {
    await _localStorage.init();
    // Миграции данных на устройстве — до instance, сети и таймера синка.
    // Никогда не бросает; при упавшей миграции старт продолжается.
    await runDataMigrations(_localStorage);
    // instance до сетевых операций: Model.linkTo/linkFrom/unlinkFrom читают
    // Repository.instance.saveModels(...), и если удаленная инициализация
    // ниже упадет, instance все равно должен быть установлен - иначе
    // ЛЮБОЕ создание модели через linkTo бросает LateInitializationError
    // (кнопки создать молча умирают - см. app.dart::locateUser, который
    // ловит исключение из init() и продолжает работу офлайн).
    instance = this;
    // Дочитывание пропущенного при смене версии приложения (D11 дизайна
    // шага 22): до транспортов и таймера синка - проход идет только по
    // локальным данным и очереди входящих; ближайший цикл дочитает.
    await _refetchSkippedModels();
    if (myId != null) {
      try {
        await initRemoteStorages();
        await authRemoteStorages();
      } catch (error) {
        print('Remote storages init failed (continue offline): $error');
      }
      // Локальные реестры могли быть «подтверждены» без ответа сервера
      // (предыдущая сессия офлайн): первый цикл сверяет их с удаленными.
      requestRegistryReconcile();
      // Mesh (D10): при включённой настройке стартует сразу на старте
      // приложения (автологин); выключенный - полный no-op.
      unawaited(applyMeshSettings());
    }
    // Таймер фоновой синхронизации стартует только после того, как попытка
    // инициализации удаленных хранилищ завершена (успешно или нет).
    // До этого момента late == true и postponeSync() - no-op.
    final syncTimer = Timer(_delayedSync);
    syncTimer.start();
    _sync = syncTimer;
    late = false;
    // Системные сигналы «сеть изменилась»: SDK RTDB на Android может не
    // заметить возврат сети сам (ферма 18.12: .info/connected молчит
    // 6-10+ минут при рабочем Wi-Fi). Инжектированный поток (тесты) не
    // требует платформенных каналов; реальный источник создаётся лениво,
    // ошибки доставки идут в guarded-зоне (паттерн _listenConnection
    // FirebaseStorage): в VM-тестах без мок-канала MissingPluginException
    // печатается и никого не роняет. Repository живёт весь запуск - без
    // отдельного dispose.
    _listenSystemWake();
  }

  // # Дочитывание пропущенного после обновления приложения (D11 дизайна 22).
  //
  // [_getFromAllRemoteStorages] помечает ответившими все id батча, включая
  // не разобранные фабрикой транспорта: неизвестный этой сборке тип модели
  // getItem отвечает null (FirebaseStorage.getItem), а голова реестра к
  // этому моменту уже сохранена локально ([onRemoteRegistryChange]). Такой
  // id попадает в syncedThisTime и никогда не перечитывается: реестровых
  // событий по старым транзакциям больше не будет (головы равны), а полного
  // пересинхрона нет по принципу local-first («Isar - единственная точка
  // истины»). После обновления до сборки, знающей тип, модель так и
  // осталась бы невидимой на этом устройстве.
  //
  // Одноразовый проход при смене версии приложения (kAppVersion, persisted
  // last-seen версия - ключ kRefetchLastAppVersionKey в OperationalBox)
  // возвращает пропуск
  // в очередь синка: id из changes локальных реестров отслеживаемых
  // контейнеров (тот же набор, что у updateRegistryWatches: me и домены;
  // реестры покинутых контейнеров ссылаются на сознательно сброшенные
  // модели - их проход не поднимает), которых НЕТ локально, встают в
  // очередь, и ближайший цикл дочитывает их уже знающей фабрикой. Отбор
  // именно по отсутствию локально (а не сброс всех помеченных - это был бы
  // пересинхрон): пропущенное фабрикой никогда не попадает в локальную базу
  // (транспорт возвращает только разобранное), а локальное удаление
  // стирает документ только после подтверждения сервером (deleteItem в
  // цикле синка), так что «нет локально» - точный признак пропуска;
  // удалённые на сервере модели дают один лишний GET на обновление -
  // допустимо по D11.
  //
  // Идемпотентно и безотказно: проход не пишет модели и не трогает
  // транспорты - только очередь входящих; чтения идут обычным циклом,
  // поэтому пер-хранилищная готовность и замок схемы не нарушаются
  // (неготовое или залоченное хранилище оставит id запрошенным).
  // Версия запоминается после успешного прохода: упавший - повторится при
  // следующем старте. Без пользователя (myId == null, свежая установка)
  // пропусков нет - версия не запоминается, проход повторится после
  // следующего старта уже с данными.
  Future<void> _refetchSkippedModels() async {
    if (myId == null) return;
    try {
      final lastSeen = _localStorage.getOperational(kRefetchLastAppVersionKey);
      if (lastSeen == _appVersion) return;
      final meUser = me;
      final registryIds = <String>{};
      final meRegistryId = _watchRegistryIdOf(meUser);
      if (meRegistryId.isNotEmpty) registryIds.add(meRegistryId);
      for (final domainId in meUser.domainsIds) {
        final domain = _localStorage.getItem(id: domainId);
        if (domain is! Domain) continue;
        final registryId = _watchRegistryIdOf(domain);
        if (registryId.isNotEmpty) registryIds.add(registryId);
      }
      var queued = 0;
      for (final registryId in registryIds) {
        final registry = _localStorage.getRegistry(
          id: registryId,
          count: kRefetchScanTransactions,
        );
        if (registry == null) continue;
        for (final transaction in registry.transactions.values) {
          for (final id in transaction.changes) {
            if (id.isEmpty ||
                incomingSyncIds.containsKey(id) ||
                _localStorage.getItem(id: id) != null) {
              continue;
            }
            // Без подписчика (как onRemoteRegistryChange для недиализированного):
            // цикл прочтёт id одной батч-пачкой и сохранит модель; кто спросит
            // её у UI, подпишется штатно - subscribeToSync добавит слушателя
            // в существующий набор, а пока id не в syncedThisTime (чтение не
            // отвечало), цикл его перечитает и доложит слушателю.
            incomingSyncIds.putIfAbsent(id, () => {});
            queued++;
          }
        }
      }
      await _localStorage.setOperational(kRefetchLastAppVersionKey, _appVersion);
      if (queued > 0) {
        print(
          'Refetch skipped models: $queued id(s) queued '
          '($lastSeen -> $_appVersion)',
        );
      }
    } catch (error) {
      // Проход не должен валить init(): версия не запомнится - повтор при
      // следующем старте.
      print('Refetch skipped models failed: $error');
    }
  }

  StreamSubscription<void>? _listenSystemWake() {
    final injected = _systemWake;
    if (injected != null) {
      return injected.listen(
        (_) => wakeRemoteStorages(),
        onError: (Object error) => print('System wake stream failed: $error'),
        cancelOnError: false,
      );
    }
    try {
      return runZonedGuarded(
        () => systemConnectivityChanges().listen(
          (_) => wakeRemoteStorages(),
          onError: (Object error) => print('System wake stream failed: $error'),
          cancelOnError: false,
        ),
        (error, stack) {
          print('System wake unhandled: $error');
        },
      );
    } catch (error) {
      print('System wake source failed: $error');
      return null;
    }
  }

  int addSyncListener(
    SyncListener syncListener,
    MergeConflictListener mergeConflictListener, [
    AccessDeniedListener? accessDeniedListener,
  ]) {
    syncListeners[subscribersCounter] = syncListener;
    mergeConflictListeners[subscribersCounter] = mergeConflictListener;
    if (accessDeniedListener != null)
      accessDeniedListeners[subscribersCounter] = accessDeniedListener;
    return subscribersCounter++;
  }

  void removeSyncListener(int subscriberId) {
    syncListeners.remove(subscriberId);
    if (!syncBackIndex.containsKey(subscriberId)) return;
    syncBackIndex[subscriberId]?.forEach((syncId) {
      if (incomingSyncIds.containsKey(syncId)) {
        incomingSyncIds[syncId]?.remove(subscriberId);
        if (incomingSyncIds[syncId]!.isEmpty) incomingSyncIds.remove(syncId);
      }
    });
    syncBackIndex.remove(subscriberId);
  }

  void _defaultSyncListener(String id, dynamic syncedItem) async {
    await _localStorage.storeItem(syncedItem);
    // Read-back - эхо более раннего состояния: если локально уже ждет
    // отправки более свежий экземпляр пользователя, кеш не откатываем.
    if (!_hasPendingMeWrite()) _adoptMeIfMine(syncedItem);
  }

  /// В очереди на отправку есть запись модели текущего пользователя.
  bool _hasPendingMeWrite() {
    for (final item in outgoingChanges) {
      if (item is User && item.id == myId) return true;
    }
    return false;
  }

  /// Сохраненная модель текущего пользователя становится кешем [me].
  ///
  /// Правка профиля сохраняет КОПИЮ (copyWithList), входящие с remote модели и
  /// перебазированные синком - новые экземпляры; кеш при этом оставался
  /// прежним, и следующая запись me (например, me.linkTo при отправке
  /// знакомства) перезаписывала модель старым состоянием - правка имени
  /// откатывалась и локально, и в remote (prod: AYYA, 15.12.2026).
  /// Настройки, секреты и введенный секрет не сериализуются с моделью -
  /// переносим их из прежнего кеша.
  void _adoptMeIfMine(dynamic model) {
    if (model is! User || myId == null || model.id != myId) return;
    final previous = _cachedMe;
    if (previous == null || previous.id != myId || identical(previous, model))
      return;
    model.settings = previous.settings;
    model.secrets = previous.secrets;
    model.secret = previous.secret;
    _cachedMe = model;
  }

  /// Публичный крючок mesh-конвейера ([MeshSync]): приехавшая по LAN
  /// модель текущего пользователя становится кешем `me` (настройки и
  /// секреты переносятся из прежнего кеша). Правило 7 раздела 2.3.
  void adoptMeIfMine(Model model) {
    _adoptMeIfMine(model);
  }

  /// Публичный крючок mesh-конвейера ([MeshSync]): очередь исходящих
  /// изменилась вне saveModel/deleteModel (приём mesh-пакета пересылки,
  /// PR 4) — счётчик «не подтверждено» и метки обновляются сразу,
  /// а не на ближайшем цикле (находка ревью PR 3).
  void notifyPendingChangesFromMesh() {
    _notifyPendingChanges();
  }

  /// Публичный крючок mesh-конвейера ([MeshSync]): 3-way слияние при приёме
  /// пакета пересылки (правила 3-4 раздела 2.3 дизайна, PR 4) — тот же
  /// ребейз, что на коллизии облака ([_rebaseModel]). null — одно поле
  /// изменили обе стороны по-разному: правило 3 оставляет своё получателю,
  /// правило 4 — подтверждённое состояние.
  Model? rebaseModelForMesh(Model localModel, Model remoteModel, Model? oldModel) {
    return _rebaseModel(localModel, remoteModel, oldModel);
  }

  /// Публичный крючок mesh-конвейера ([MeshSync]): уведомить слушателей о
  /// конфликте слияния при приёме пакета (правило 3: окончательно решит
  /// облако). Тот же конвейер, что у конфликта облака.
  void informMergeConflictFromMesh(
    Map<String, Model> localItems,
    Map<String, Model> remoteItems,
  ) {
    _informListenersMergeConflict(localItems, remoteItems);
  }

  void _defaultMergeConflictListener(
    Map<String, Model> localItems,
    Map<String, Model> remoteItems,
  ) {
    print('Merge conflict detected for items: $localItems');
    print('Remote items: $remoteItems');
  }

  void _defaultAccessDeniedListener(Map<String, dynamic> items) {
    print('Access denied for items: $items');
  }

  void subscribeToSync(String modelId, int? subscriberId) {
    // Пустой id (list-поля с дефолтом '', подписки с id ?? '') доходит до
    // транспорта как getItem('') - чтение узла /models целиком,
    // permission-denied на каждый цикл.
    if (modelId.isEmpty) return;
    if (subscriberId != null) {
      if (!incomingSyncIds.containsKey(modelId)) incomingSyncIds[modelId] = {};
      incomingSyncIds[modelId]?.add(subscriberId);
      if (!syncBackIndex.containsKey(subscriberId))
        syncBackIndex[subscriberId] = {};
      syncBackIndex[subscriberId]?.add(modelId);
    }
  }

  void subscribeToSyncAll(List<String> modelIds, int? subscriberId) {
    // ignore: avoid_function_literals_in_foreach_calls
    modelIds.forEach((id) {
      subscribeToSync(id, subscriberId);
    });
  }

  // Мьютекс синхронизации: исключает параллельный запуск _delayedSync из
  // debounce-таймера и из immediate-вызовов saveModel/saveModels.
  bool _syncInProgress = false;

  /// Генерационный токен цикла: увеличивается при каждом захвате мьютекса.
  /// Цикл, переживший свой слот (watchdog прервал зависший await, а «зомби»
  /// потом всё же завершился), видит по нему, что очередью и головой истории
  /// владеет уже другой цикл, и выходит, не трогая состояние (см.
  /// [_doDelayedSync] и [syncWithRemoteStorage]).
  int _syncRunId = 0;

  /// Watchdog цикла синка. Транспортные операции имеют собственные таймауты,
  /// но зависнуть цикл может и в других точках; держатель мьютекса без
  /// watchdog молча блокировал бы все последующие циклы до конца сессии
  /// (шаг 14, iOS-симулятор: ни deferred, ни completed в логе 90+ с).
  /// По истечении цикл прерывается как неподтверждённый ('watchdog'):
  /// пачка остаётся в очереди, ретрай через 30 с; поздно завершившийся
  /// «зомби»-цикл выходит по [_syncRunId].
  @visibleForTesting
  Duration syncCycleWatchdog = const Duration(seconds: 120);

  Future<void> _syncMutex() async {
    while (_syncInProgress) {
      await Future.delayed(const Duration(milliseconds: 20));
    }
    _syncRunId++;
    _syncInProgress = true;
  }

  @visibleForTesting
  Future<void> runSyncForTest() => _delayedSync();

  Future<void> _delayedSync() async {
    // Зомби-репозиторий: отложенный цикл, переживший выход, не запускается
    // (myId после выхода падает в персистентный getUserId() прежнего
    // пользователя - проверка myId == null здесь не работает).
    if (_loggedOut) return;
    await _syncMutex();
    final int myRun = _syncRunId;
    // Наблюдаемость фоновой работы (docs/ai/11-ui-background-work.md):
    // syncing - только когда циклу есть что делать.
    _reportSyncing();
    final Future<void> cycle = _doDelayedSync(myRun);
    // Ошибки «зомби» (цикл пережил watchdog) не теряются: без слушателя они
    // стали бы необработанными и убили бы зону.
    unawaited(
      cycle.catchError((Object e) {
        print('Sync: stale cycle finished with error: $e');
      }),
    );
    try {
      await cycle.timeout(
        syncCycleWatchdog,
        onTimeout: () {
          throw const RemoteStorageUnavailable('watchdog');
        },
      );
    } on RemoteStorageUnavailable catch (e) {
      print('Sync failed: $e');
      if (myRun == _syncRunId) {
        // Watchdog - это таймаут, а не deferred: цикл прерван принудительно
        // и его исход неизвестен. Прочие коды отсюда (например
        // stale-local-registry) - обычное ожидание ретрая.
        _setSyncActivity(
          e.code == 'watchdog'
              ? const SyncActivity.error('watchdog')
              : SyncActivity.deferred(e.code),
        );
      }
      // Цикл прерван, пачка не подтверждена сервером - будим следующий цикл
      // по расписанию кода ('watchdog' и прочие серверные коды - 30 с).
      _rescheduleAfter(e.code);
    } catch (e) {
      // Ошибка синхронизации не должна убивать подписку таймера
      // (Timer.listen использует cancelOnError: true) - иначе sync умирает
      // до конца сессии и локальные изменения больше никогда не уедут в
      // удаленное хранилище. Логируем и продолжаем: незасинхронизированные
      // изменения остаются в очередях и будут отправлены в следующем цикле.
      print('Sync failed: $e');
      if (myRun == _syncRunId) {
        _setSyncActivity(const SyncActivity.error('error'));
      }
    } finally {
      // Генерационный токен: если цикл уже сменился, поздний finally зомби
      // не имеет права отпустить ЧУЖОЙ мьютекс и глушить блокировку.
      if (myRun == _syncRunId) {
        _syncInProgress = false;
        // Очередь опустела без подтверждения (откат по отказу правил) -
        // блокировки больше нет: иначе следующая такая же глушится дедупом
        // и баннер в этой сессии не появится.
        if (outgoingChanges.isEmpty && outgoingDeletes.isEmpty) {
          // Пересчёт по состоянию ([_setSyncBlocked]): замок схемы и
          // неподключенный «дом» держат баннер сами, пустая очередь их
          // не снимает (шаг 40).
          _setSyncBlocked(null);
          // Синить нечего: syncing и deferred гасятся (правок нет - нечего
          // ждать от сети); error('rollback') остаётся видимым исходом
          // «правка откатилась» до следующей активности - тихих процессов
          // нет, но и потери данных не маскируются.
          if (_syncActivity.phase == SyncActivityPhase.deferred ||
              _syncActivity.phase == SyncActivityPhase.syncing) {
            _setSyncActivity(const SyncActivity.idle());
          }
        }
        _notifyPendingChanges();
        // syncing без исхода (пустой цикл, зомби-выход) гасится в idle;
        // deferred и error при непустой очереди живут до исхода следующего
        // цикла - индикатор не застревает.
        if (_syncActivity.phase == SyncActivityPhase.syncing) {
          _setSyncActivity(const SyncActivity.idle());
        }
      }
    }
  }

  Future<void> _doDelayedSync(int runId) async {
    // Свежий взгляд 08.12.2024.
    // Этот метод совершает синхронизацию локальных и удаленных объектов. Конкретно должны обрабатываться следующие сценарии:
    // 1. Локально создан новый объект и его нужно просто загрузить в удаленное хранилище.
    // 2. Локальный объект не существует, но известен его ID, по которому нужно запросить его из удаленного хранилища.
    // 3. Локальный объект существует и изменен, и эти изменения нужно доставить в удаленное хранилище.
    // 4. Приложение только что запустилось, все объекты считаются несинхронизированными и подлежат ленивой синхронизации по запросу.
    // 5. Если объект уже был синхронизирован в этой сессии и не был изменен локально, то больше мы его синхронизировать не будем
    // 6. Об удаленных изменениях мы узнаем через другой механизм (чат),
    //    получаем оттуда ID объектов, которые нужно будет синхронизировать.
    // Итого, последовательность действий должна быть следующей:
    // 1. Сперва разгребаем очередь из элементов, накопивщихся с момента последней синхронизации,
    //    которые необходимо безусловно отправить в удаленное хранилище.
    // 2. Для каждого отправленного элемента вызываем событие для слушателя, так он понимает, что синхронизация произошла.
    // 3. После этого обрабатываем элементы, актуальность которых не известна и был запрос на синхронизацию от слушателя.
    //
    // 14.12.2024
    // Забыл про удаление элементов. При удалении должно сперва произойти удаление в удаленном хранилище,
    // а по его итогам локальное удаление. Тут возможны несколько вариантов:
    // 1. В удаленном хранилище был такой объект и он удалился. Значит удаляем локально.
    // 2. В удаленном хранилище не было такого объекта. В таком случае просто удаляем локальный объект.
    // 3. Пришло сообщение об удалении в ремоуте. В таком случае удаляем локальный объект.
    // 4. Нет прав на удаление в ремоуте. Тогда нельзя удалять локальный объект.
    // 5. Права на удаление есть, однако удалить все равно нельзя из-за взаимосвязей с другими пользователями.
    //    Локальный объект удалять нельзя. Мало того, в этом случае нельзя даже изменять связи,
    //    так как в удаленном хранилище они все равно не изменятся.
    // При манипуляциях с удалением никакие события для слушателей вызывать не надо, так как будет нечего туда посылать.
    // Однако при удалении объекта изменятся и объекты, которые с ним связвны, и для них будут вызваны соответствующие события.
    //
    // Также, на данный момент не учтено, что даже сохранение может произойти из-за ошибка в правах или ошибки внутренних правил
    // по изменениям связей объектов. В таком случае надо отменять все изменения... Так что, здесь нужно пересматривать всю политику.
    // todo: пересмотреть всю политику синхронизации с учетом возможных ошибок правил и доступов, а также учесть тот факт,
    //        что в самих объектах есть поле, которое указывает, где необходимо располагать данный объект.
    // Пока просто добавим удаление без учета ошибок.
    //
    // 10.12.2024
    // При приеме моделей из удаленного хранилища нужно их обязательно мержить/класть в локальное хранилище,
    // поскольку их там либо нет, либо они там старые.
    // Как понять, что они там старые? Пока есть идея завести внутри модели счетчик, и инкрементировать его при каждом изменении модели.
    // Однако, если на другом устройстве другой пользователь тоже будет инкрементить этот счетчик, то показания разойдутся.
    // Может 2 счетчика? Типа каким был счетчик до того, как я начал его менять и какой счетчик сейчас.
    // При мерже находить более раннее значение счетчика и отсчитывать мерж от него.

    // «Дом» не подключен (шаг 40): у пользователя явный me.storageKey, но
    // хранилища в сессии нет (выключено в настройках, выброшено из сессии
    // как неконфигурированное в сборке). Переброса кластера на другое
    // хранилище нет - маршрутизация пропустит записи, удаления и чтения:
    // цикл откладывается с кодом home-unavailable (баннер «Хранилище
    // недоступно», docs/ai/11), очередь и история на месте. Проверка ДО
    // выхода «нет хранилищ»: у такого пользователя сессия может быть
    // и пустой. Снимается подтверждённым сервером циклом, как остальные
    // коды (см. finally в [_delayedSync]).
    if (_isHomeUnavailable) {
      // Пересчёт по состоянию ([_setSyncBlocked] положит home-unavailable;
      // при одновременном замке схемы - schema-too-new, он сильнее).
      _setSyncBlocked(null);
    }

    // Если нет ни одного удаленного хранилища, то ничего не делаем.
    if (_remoteStorages.isEmpty) {
      // Пересылка (D4): выход без хранилищ - свои правки уходят пирам по
      // mesh (при включённой настройке и готовом пире; иначе no-op).
      _meshSync?.forwardPendingEdits();
      return;
    }
    _watchConnections();
    // Замок схемы: маркеры читаются до сверок, записей и подписок - под тем
    // же мьютексом (шаг 10). «Слишком новое» хранилище не используется
    // (unchecked/checking), пока маркер не прочитан.
    await _refreshSchemaStates();
    // Сверка реестров - до отправки и под мьютексом синхронизации: сброс
    // локального реестра и постановка кластера в очередь должны завершиться
    // до того, как цикл построит транзакции. Только при готовых хранилищах
    // (соединение + авторизация), иначе неудавшееся чтение не отличить
    // от «реестра нет».
    if (_reconcilePending && _storagesReady) {
      try {
        await _reconcileRegistries(runId);
        // Зомби-цикл (пережил watchdog): сверкой и очередью владеет уже
        // новый цикл - выходим, не сбрасывая _reconcilePending.
        if (runId != _syncRunId) {
          print('Sync: stale cycle aborted after registry reconcile');
          return;
        }
        _reconcilePending = false;
      } catch (error) {
        // Пользователь ещё не читается из хранилища (гонка первого старта) -
        // сверка дождётся следующего цикла.
        print('Registry reconcile deferred: $error');
      }
    }

    // Следим за каждый удаленным хранилищем, все они должны быть проинициализированы, во всех должны быть аутентифицированы пользователи.
    // todo: сделать проверку на инициализацию и аутентификацию.

    // Фазы цикла (шаг 56, вердикт 5.4 #215): удаления, запись, входящее
    // чтение разнесены по методам; последовательность, ранние выходы
    // (deferred, зомби-цикл) и побочные эффекты не менялись
    // (байт-в-байт рефакторинг).
    if (!await _syncDeletionsPhase(runId)) return;
    if (!await _syncWritePhase(runId)) return;
    await _syncIncomingPhase();
  }

  /// Фаза удалений цикла синка (шаг 56): снапшот, по-хранилищные фильтры
  /// (замок схемы, неподключенный «дом»), отправка, локальное удаление и
  /// снятие строк окна подтверждённых удалений
  /// ([LocalStorage.confirmHistoryQueueHead], шаг 57, I8).
  /// false - цикл завершён (deferred или зомби-выход); true - продолжать.
  Future<bool> _syncDeletionsPhase(int runId) async {
    // Отправляем локальные удаления в удаленное хранилище.
    // Снапшот удалений снимается до отправки (тот же паттерн, что для
    // outgoingChanges ниже): удаления, добавленные в очередь ПОСЛЕ снапшота
    // (пока delete висит на медленном транспорте), в пачку не попадают и
    // остаются в очереди. Иначе очистка "пока очередь не пуста" вычищала бы
    // их молча: модель удалялась бы локально, но в remote не уезжала и
    // «воскресала» при следующем чтении.
    final deletesSnapshot = outgoingDeletes.toList();
    // Замок схемы: удаления залоченных кластеров остаются в очереди
    // нетронутыми - в пачку не попадают и других хранилищ не удерживают.
    // Неподключенный «дом» (шаг 40) - то же: удаление, чьё хранилище не
    // маршрутизируется, не попадает в пачку И в подтверждение (иначе оно
    // снеслось бы локально, оставаясь живым на сервере «дома»).
    bool deletionRouted(dynamic item) =>
        !_isModelSchemaLocked(item as Model) &&
        _storageForDeletion(item) != null;
    final deletableSnapshot = deletesSnapshot
        .where(deletionRouted)
        .toList();
    // Причины удержаний - раздельно (ревью #206): у каждой свой print.
    final schemaHeldDeletions = deletesSnapshot
        .where((item) => _isModelSchemaLocked(item as Model))
        .length;
    final homeHeldDeletions = deletesSnapshot.length -
        deletableSnapshot.length -
        schemaHeldDeletions;
    if (schemaHeldDeletions > 0) {
      print('Schema lock: $schemaHeldDeletions deletions routed to a too-new storage - holding');
    }
    if (homeHeldDeletions > 0) {
      print('Sync deferred (home-unavailable): $homeHeldDeletions deletions routed to a disconnected storage - holding');
    }
    final deletesById = Map.fromEntries(deletableSnapshot.map((item) => MapEntry(item.id as String, item)));
    if (deletableSnapshot.isEmpty && deletesSnapshot.isNotEmpty) {
      // Только удержанные удаления: тихий пропуск фазы - без activity,
      // без ретрая (изменится с обновлением приложения, маркера
      // или подключением «дома»); причины - в print'ах выше.
    } else {
    try {
      await _deleteFromAllRemoteStorages(deletesById);
    } on RemoteStorageUnavailable catch (e) {
      // Транспорт не подтвердил запись сервером (нет сети / аккаунта):
      // удаление и правки ждут следующего цикла - его будит событие
      // соединения (см. [_onRemoteConnected]) или новое изменение.
      print('Sync deferred (${e.code}): ${deletesSnapshot.length} deletions stay queued');
      // Пересылка (D4): отложенные удаления и правки уходят пирам по mesh.
      _meshSync?.forwardPendingEdits();
      if (runId == _syncRunId) {
        _setSyncActivity(SyncActivity.deferred(e.code));
      }
      _rescheduleAfter(e.code);
      _reportSyncBlock(e.code);
      return false;
    } on RemoteStorageWriteCollision {
      // Нет прав на удаление в remote: локально модель не трогаем, а
      // удаление из очереди убираем - иначе оно навсегда блокировало бы
      // исходящие записи. Подписчики модели получают отказ.
      for (final item in deletableSnapshot) {
        outgoingDeletes.remove(item);
      }
      _accessDeniedCallback(deletesById);
      if (runId == _syncRunId) {
        // Удаление откачено (локально модель осталась) - честный исход цикла.
        _setSyncActivity(const SyncActivity.error('rollback'));
        _notifyPendingChanges();
      }
    }
    // Зомби-цикл: подтверждением удалений (очередь, локальные строки,
    // блокировка) владеет новый цикл; повторного _accessDeniedCallback
    // за зомби не допускаем.
    if (runId != _syncRunId) {
      print('Sync: stale cycle aborted after deletions');
      return false;
    }
    // Если все прошло успешно, то вызываем событие, по которому произойдет удаление такого объекта.
    // Из очереди убираем только отправленные удаления.
    bool deletesConfirmed = false;
    final confirmedDeletionIds = <String>[];
    for (final item in deletableSnapshot) {
      if (!outgoingDeletes.contains(item)) continue; // отвергнутые удаления выше
      deletesConfirmed = true;
      _localStorage.deleteItem(item.id);
      confirmedDeletionIds.add(item.id as String);
      outgoingDeletes.remove(item);
    }
    // Подтверждённые удаления снимают строки окна модели (шаг 57, Q3, I8):
    // у модели нет cur - строки h/h+1 удаляются. В полном окне их всё равно
    // стёр бы clearHistoryQueueHead; в частичном (долгий замок) без этого
    // мёртвые строки удалённой модели задерживались бы в head-пакете до
    // полной очистки. Удержанные удаления (залоченное хранилище) не тронуты -
    // их в confirmedDeletionIds нет.
    if (confirmedDeletionIds.isNotEmpty) {
      _localStorage.confirmHistoryQueueHead(confirmedDeletionIds);
    }
    // Удаления подтверждены сервером (транспорт вернулся без исключения):
    // аккаунт в порядке, блокировка синхронизации снята, офлайн-бэкофф
    // отработал - счётчик с начала.
    if (deletesConfirmed) {
      _setSyncBlocked(null);
      _offlineBackoffIdx = 0;
      _notifyPendingChanges();
    }
    }
    return true;
  }

  /// Фаза записи цикла синка (шаг 56): план окна (planSyncWindow), switch
  /// по виду исхода (print + activity), вызов syncWithRemoteStorage,
  /// обработка исходов и очистка очереди по снапшоту.
  /// false - цикл завершён (deferred или зомби-выход); true - продолжать
  /// (входящая фаза идёт и после hold).
  Future<bool> _syncWritePhase(int runId) async {
    // Отправляем локальные изменения в удаленное хранилище (реестровый
    // конвейер: транзакции, ребейз, коллизии записи - syncWithRemoteStorage).
    // Снапшот пачки снимается до отправки: правки, добавленные в очередь
    // ПОСЛЕ снапшота (пока sync висит на медленном транспорте), в пачку не
    // попадают. Финальная очистка трогает только снапшот: правки во время
    // синхронизации остаются в очереди и уезжают следующим циклом - иначе
    // очистка "пока очередь не пуста" вычищала бы их молча, и изменения
    // терялись, так и не долетев до удаленного хранилища (см. тест
    // 'Full sync scenario' в test/repository_test.dart).
    // Зомби-цикл: не строим пачку записи - очередью владеет новый цикл.
    if (runId != _syncRunId) {
      print('Sync: stale cycle aborted before write');
      return false;
    }
    final outgoingSnapshot = outgoingChanges.toList().cast<Model>();
    // План окна (шаг 56, вердикт 5.4 #215 «Структура repository.dart»):
    // таблица решений - чистый planSyncWindow (sync_window.dart), тестируется
    // без Repository и транспортов; в цикле остаётся switch по виду исхода
    // (print + activity) и один вызов отправки. Предикаты: замок схемы,
    // маршрутизируемость «дома» (шаг 40) и guard кросс-ссылок (шаг 57, Q1).
    // Пачку пишет ПОСЛЕДНИЙ экземпляр каждого id (дедуп Map.fromEntries
    // при отправке) - guard смотрит только победителя: устаревший дубль
    // без записи в карте не должен удерживать окно, которое правила
    // пропустили бы (C9: правка карты хранилищ при живом устаревшем
    // экземпляре той же модели в очереди).
    final winningById = Map<String, Model>.fromEntries(
      outgoingSnapshot.map((item) => MapEntry(item.id, item)),
    );
    final plan = planSyncWindow(
      outgoingSnapshot,
      isLocked: _isModelSchemaLocked,
      isRoutable: _isRoutable,
      isBlockedByRef: (model, heldIds) =>
          !identical(winningById[model.id], model)
              ? false
              : _blockedByLockedRef(model, heldIds),
    );
    final sendableSnapshot = plan.sendable;
    int saved = 0;
    switch (plan.kind) {
      case SyncWindowKind.holdHome:
        // Ничего маршрутизируемого нет (шаг 40): запись пропускается с print
        // - очередь и история на месте, ретрай не нужен - изменится с
        // подключением «дома» (событие соединения будит цикл).
        print(
          'Sync deferred (home-unavailable): ${plan.heldByHome.length} outgoing models routed to a disconnected storage - holding',
        );
      case SyncWindowKind.holdReference:
        // Hold из-за кросс-ссылки на залоченный непросинканный домен (шаг 57,
        // R5): тихо - индикатор не крутится, ретрай не нужен - изменится со
        // снятием замка или записью карты хранилищ.
        print(
          'Schema lock: ${plan.blockedByRef.length} outgoing models held (reference a not-yet-synced domain on the locked storage): ${plan.blockedByRef.map((m) => m.id).join(', ')}',
        );
        // Тот же принцип follow-up 2 #199: у тихого hold исхода нет - stale
        // deferred(offline) прежнего цикла гасится до idle (как в S1-ветке).
        if (_syncActivity.phase == SyncActivityPhase.deferred) {
          _setSyncActivity(const SyncActivity.idle());
        }
      case SyncWindowKind.holdLocked:
        // В очереди только залоченные кластеры (sendable = ∅, S1): записи нет
        // вообще - тихий пропуск, как в ветвь 2 минимального фикса #199
        // (индикатор не крутится, ретрай по расписанию не нужен - изменится
        // с обновлением приложения или маркера). Пустой outgoingSnapshot
        // (wake/удаления-циклы) сюда не попадает: lockedPending false - цикл
        // уходит в штатный no-op без «Schema lock» в логе.
        print(
          'Schema lock: ${plan.outgoing.length} outgoing models held (locked cluster pending)',
        );
        // Ревью #199 (follow-up 2): stale deferred(offline) от прежнего цикла
        // живёт «до исхода следующего цикла», а у hold исхода нет - при живой
        // сети индикатор врал «отложено: сеть» (баннер schema-too-new при
        // этом горит). Гасим до idle; error('rollback') не трогаем - это
        // видимый исход «правка откатилась» (см. finally выше).
        if (_syncActivity.phase == SyncActivityPhase.deferred) {
          _setSyncActivity(const SyncActivity.idle());
        }
      // Отправляющие исходы - ОБЩЕЕ тело по группировке меток case. Dart 3:
      // непустое тело case завершает switch (fall-through только у пустых
      // case) - отдельный `case partialHome:` с print не доходил до отправки.
      case SyncWindowKind.full:
      case SyncWindowKind.partial:
      case SyncWindowKind.partialHome:
        if (plan.kind == SyncWindowKind.partial) {
          // Частичное окно (изоляция, шаг 57): отправляемые кластеры уходят,
          // залоченные остаются в очереди. Окно закрывается только для
          // отправленной пачки (confirmHistoryQueueHead) - база ребейза
          // удержанных правок остаётся свежей (инварианты I1-I11 дизайна 57).
          print(
            'Schema lock: ${plan.heldLockedIds.length} models held, ${plan.sendable.length} sent (partial window)',
          );
        } else if (plan.kind == SyncWindowKind.partialHome) {
          // Изоляция home-unavailable (шаг 57 follow-up Q4): маршрутируемые
          // модели уходят частичным окном, модели «дома» остаются в очереди.
          // Баннер home-unavailable живёт по-прежнему (код выставляется по
          // состоянию сессии, см. [_setSyncBlocked]); окно закрывается только
          // для отправленной пачки ([confirmHistoryQueueHead], инварианты
          // I1-I11 дизайна 57).
          print(
            'Sync deferred (home-unavailable): ${plan.heldByHome.length} models held, ${plan.sendable.length} sent (partial window)',
          );
        }
        try {
          saved = await syncWithRemoteStorage(
            Map.fromEntries(sendableSnapshot.map((item) => MapEntry(item.id, item))),
            runId: runId,
            partial: plan.isPartialWindow,
          );
        } on RemoteStorageUnavailable catch (e) {
          // Транспорт не подтвердил запись сервера. Очередь и голова истории
          // не тронуты: та же пачка уйдет следующим циклом - его будит событие
          // соединения после повторной авторизации (см. [_onRemoteConnected])
          // или новое изменение. Раньше транспорт «проглатывал» сетевые ошибки
          // и возвращал число, пачка считалась залитой и терялась.
          print('Sync deferred (${e.code}): ${plan.outgoing.length} models stay queued');
          // Пересылка (D4): отложенная пачка уходит пирам по mesh напрямую;
          // облако подтвердит её позже как обычно.
          _meshSync?.forwardPendingEdits();
          if (runId == _syncRunId) {
            _setSyncActivity(SyncActivity.deferred(e.code));
          }
          _rescheduleAfter(e.code);
          _reportSyncBlock(e.code);
          return false;
        }
        // Зомби-цикл: подтверждением пачки (очередь, голова истории, слушатели)
        // владеет новый цикл.
        if (runId != _syncRunId) {
          print('Sync: stale cycle aborted after write');
          return false;
        }
        // 0 - отказ по правам или неразрешимый конфликт: правки уже откачены
        // внутри syncWithRemoteStorage, подтверждения сервера не было.
        final confirmed = sendableSnapshot.isNotEmpty && saved > 0;
        if (!confirmed && sendableSnapshot.isNotEmpty && runId == _syncRunId) {
          // Пачка откачена (права, неразрешимый конфликт) - индикатор показывает
          // исход цикла, слушатели счётчика видят опустевшую очередь.
          _setSyncActivity(const SyncActivity.error('rollback'));
          // Современный симптом «сохранилось, но не видно» - повод сверить
          // версию маркера (шаг 10): отказ прав мог означать смену контракта.
          // Перечитывание и дочитывания не ждут внешнего триггера.
          _invalidateSchemaStates();
          postponeSync(5);
        }
        if (confirmed) {
          print('Sync completed: ${sendableSnapshot.length} models confirmed by the server');
          // Запись подтверждена сервером: блокировка синхронизации снята,
          // офлайн-бэкофф отработал - счётчик с начала.
          _setSyncBlocked(null);
          _offlineBackoffIdx = 0;
          if (runId == _syncRunId) {
            _setSyncActivity(const SyncActivity.idle());
          }
          // Релея, исходящая (D4): объявить пирам головы подтверждённых
          // в этой сессии реестров - у пиров начинается догон по LAN.
          unawaited(_meshSync?.announceConfirmedHeads());
        }
        // Побочные эффекты успешно отправленных СВОИХ моделей (push-интерты):
        // только после успешного syncWithRemoteStorage - интент публикуется тогда
        // же, когда данные доехали до облака; при неудаче сеть повторит весь цикл.
        if (confirmed && outgoingSyncListeners.isNotEmpty) {
          // Дедуп по id (очередь может держать несколько правок одной модели в
          // пачке) - слушателю уходит финальное состояние каждой модели.
          final syncedModels = <String, Model>{
            for (final item in sendableSnapshot) item.id: item,
          }.values.toList();
          for (final listener in outgoingSyncListeners.values.toList()) {
            listener(syncedModels);
          }
        }
        // Вызываем для каждого синхронизированного элемента событие для слушателя
        if (confirmed) {
          for (final id in sendableSnapshot.map((item) => item.id).toSet()) {
            _findAndCallListeners(id);
          }
        }
        // Из очереди убираем отправленные (или откаченные по отказу прав -
        // их локальные строки восстановлены из базы ребейза) модели снапшота:
        // при сработавшем holdе снапшот равен всей очереди и ветка не
        // выполняется.
        for (final item in sendableSnapshot) {
          outgoingChanges.remove(item);
        }
    }
    _notifyPendingChanges();
    return true;
  }

  /// Входящая фаза цикла синка (шаг 56): дочитывание запрошенных id из
  /// готовых хранилищ, запись приехавших моделей и уведомление слушателей.
  /// Зомби-безопасна: только чтение и storeItems.
  Future<void> _syncIncomingPhase() async {
    // Актуализируем элементы, на синхронизацию которых поступил запрос от слушателей
    var idsToSync = incomingSyncIds.keys
        .toSet()
        .difference(syncedThisTime)
        .toList();
    // Готовность - по-хранилищно: читаем из каждого готового хранилища, не
    // дожидаясь остальных (один неготовый транспорт раньше глушил входящее
    // чтение целиком). Объект помечается синхронизированным, только когда
    // его хранилище ответило (отсутствие объекта - тоже ответ); объекты
    // неготовых хранилищ остаются запрошенными и дочитываются, когда
    // хранилище станет готовым (offline-first: циклы до авторизации).
    final read = await _getFromAllRemoteStorages(idsToSync);
    // Вот тут, внимание(!), сохраняем приехвашие изменения в локальное хранилище, хотя надо делать слияние
    await _localStorage.storeItems(read.items);
    // Вызываем для каждого синхронизированного элемента событие для слушателя
    for (final id in idsToSync) {
      _findAndCallListeners(id);
    }
    // Больше не будем синхронизировать эти объекты, если только они не будут изменены локально
    // или не поступят события об их изменении в удаленном хранилище
    syncedThisTime.addAll(read.answered);
    // Отказ готового хранилища не должен ждать следующего повода
    // (изменение или реконнект): один дополнительный цикл перечитает
    // его объекты. Безопасно до init(): postponeSync - no-op.
    if (read.failed.isNotEmpty) {
      postponeSync(30);
    }
  }

  void _findAndCallListeners(String id) async {
    incomingSyncIds[id]?.forEach((subscriberId) async {
      final read = await _getFromAllRemoteStorages([id]);
      // Помечаем только когда хранилище объекта ответило (отсутствие
      // объекта - тоже ответ): неготовое или отказавшее хранилище оставляет
      // объект запрошенным - он будет дочитан, когда транспорт сможет.
      if (!read.answered.contains(id)) return;
      Model? model = read.items[id]; // тут плохо сделано, на каждый элемент вызывается чтение с сервера. Запросы на чтение нужно накапливать за определенный промежуток времени, а потом батчевать.
      model?.sync = SyncStatus.synced;
      syncedThisTime.add(id); // todo: тут ошибка - если в удаленном репозитории такой модели нет, то ее надо либо туда загрузить, либо удалить тут, тихо промолчать нельзя
      // print(model);
      if (model != null) syncListeners[subscriberId]?.call(id, model);
    });
  }

  void _markSynced<T>(T model) {
    Model m = model as Model;
    if (syncedThisTime.contains(m.id)) {
      m.sync = SyncStatus.synced;
    }
  }

  void _markSyncedAll<T>(Map<String, T> models) {
    models.forEach((id, model) {
      _markSynced(model);
    });
  }

  // Уведомляем пользователя, что по неизвестной причине ему недоступна операция модификации объектов
  // Оповещаем только тех слушателей, которые подписаны на конкретные ID из [items]
  void _accessDeniedCallback(Map<String, dynamic> items) {
    var itemsByListener = <int, Map<String, dynamic>>{};
    var involvedListenerIds = <int>{};
    for (final id in items.keys) {
      final listeners = incomingSyncIds[id];
      if (listeners == null) continue;
      involvedListenerIds.addAll(listeners);
      for (final listenerId in listeners) {
        itemsByListener[listenerId] ??= {};
        itemsByListener[listenerId]?[id] = items[id];
      }
    }
    for (final listenerId in involvedListenerIds) {
      accessDeniedListeners[listenerId]?.call(
        itemsByListener[listenerId] ?? {},
      );
    }
  }

  void _informListenersMergeConflict(
    Map<String, Model> localItems,
    Map<String, Model> remoteItems,
  ) {
    // Нужно отправить всем слушателям все прослушиваемые конфликтующие модели, на которые они подписаны
    var localModelsByListeners = <int, Map<String, Model>>{};
    var remoteModelsByListeners = <int, Map<String, Model>>{};
    var involvedListenerIds = <int>{};
    for (final modelId in incomingSyncIds.keys) {
      final listeners = incomingSyncIds[modelId];
      if (listeners == null) continue;
      involvedListenerIds.addAll(listeners);
      for (final listenerId in listeners) {
        localModelsByListeners[listenerId] ??= {};
        remoteModelsByListeners[listenerId] ??= {};
        // Подписаны могут быть модели, которых нет в конфликтной пачке
        // ('me' подписан всегда) - в map попадают только конфликтующие.
        if (localItems.containsKey(modelId)) {
          localModelsByListeners[listenerId]?[modelId] = localItems[modelId]!;
        }
        if (remoteItems.containsKey(modelId)) {
          remoteModelsByListeners[listenerId]?[modelId] = remoteItems[modelId]!;
        }
      }
    }
    for (final listenerId in involvedListenerIds) {
      // Вызов только слушателям, у которых есть хотя бы одна конфликтующая
      // модель: подписчики вне конфликта (например, 'me') получают пустые
      // map - такой вызов для них лишний шум.
      final localForListener = localModelsByListeners[listenerId] ?? {};
      final remoteForListener = remoteModelsByListeners[listenerId] ?? {};
      if (localForListener.isNotEmpty || remoteForListener.isNotEmpty) {
        mergeConflictListeners[listenerId]?.call(
          localForListener,
          remoteForListener,
        );
      }
    }
  }

  // Идентификатор автора транзакций реестрового конвейера (локальный пользователь).
  String? get _syncOriginatorId {
    if (myId == null) return null;
    return me.id;
  }

  // # Слой реестров: работа с реестрами изменений (слита обратно в
  // Repository одним файлом).
  //
  // ВХОДЯЩИЙ конвейер (чужие изменения): подписки на изменения реестров в
  // удаленных хранилищах, маршрутизация чтения реестров по storageKey
  // родителя, диффинг входящих транзакций, дочитывание изменившихся моделей
  // и их сохранение в локальное хранилище. Наружу отдаются только абстрактные
  // бизнес-события [ModelsChangedEvent] - бизнес-логика не знает ни о
  // реестрах, ни о транзакциях.
  //
  // ИСХОДЯЩИЙ реестровый путь (свои изменения): построение транзакций
  // (_buildTransactions), ребейз и разрешение конфликтов слияния
  // (_rebaseTransaction), откат неудачной транзакции
  // (_rollbackLastTransaction) и цикл борьбы с коллизиями записи
  // ([syncWithRemoteStorage]). Транспортные операции (маршрутизация моделей
  // по хранилищам, чтение/запись/удаление моделей, sync-слушатели)
  // реализуются приватными методами этого же класса - прямой вызов вместо
  // колбэк-индиррекции; автор транзакций известен здесь напрямую
  // (см. [_syncOriginatorId]).

  // Карта registryId -> storageKey родителя (домена/пользователя). Заполняется
  // при подписке и используется для маршрутизации чтения реестров.
  final Map<String, String> _registryStorageKeys = {};

  // Подписки на изменения реестров в удаленных хранилищах.
  final _registryWatchSubscriptions = <RemoteStorage, StreamSubscription>{};
  // Отслеживаемые id реестров по каждому хранилищу: неготовое хранилище
  // (нет сети или аккаунта) пропускается и подписывается на ближайшем
  // updateRegistryWatches() после готовности, не мешая готовым.
  final _watchedIdsByStorage = <RemoteStorage, Set<String>>{};

  // Одновременные вызовы (логин и реконнект почти одновременно)
  // сериализуются цепочкой future: каждый следующий пересчитывает список
  // новых реестров и снимок прежних подписок уже ПОСЛЕ завершения
  // предыдущего. Без цепи оба вызова снимают прежнюю подписку (карта
  // пуста) и оба ждут свой await; присваивание второго затирает подписку
  // первого без отмены - живой слушатель остается вне карты:
  // stopWatchingRegistries его не снимает, _dropRegistryWatch не видит
  // (подписка-сирота).
  Future<void> _watchChain = Future<void>.value();

  /// Подписаться на изменения реестров [registryIds] в соответствующих хранилищах.
  /// Входящие события обрабатываются через [onRemoteRegistryChange].
  Future<void> watchRegistries(Set<String> registryIds) =>
      _enqueueRegistryWatch(() => _watchRegistries(registryIds));

  Future<void> stopWatchingRegistries() =>
      _enqueueRegistryWatch(_stopWatchingRegistries);

  // Работа ставится в конец цепи; ошибка одного шага цепь не рвет -
  // следующий вызов стартует, а ошибка уходит своему вызвавшему (как
  // раньше: все вызовы ждут возвращаемое future).
  Future<void> _enqueueRegistryWatch(Future<void> Function() job) {
    final run = _watchChain.then((_) => job());
    _watchChain = run.then((_) {}, onError: (Object _) {});
    return run;
  }

  Future<void> _watchRegistries(Set<String> registryIds) async {
    // Неготовый транспорт (нет сети или аккаунта) не подписываем: реестры
    // закрыты для анонимов правилами доступа, подписка превратилась бы в
    // отказ. Готовность - по-хранилищно: готовые подписываются сейчас
    // (один неготовый транспорт раньше отменял подписки во всех), неготовое
    // - на ближайшем updateRegistryWatches() после готовности; событие
    // соединения (_onRemoteConnected) и authRemoteStorages его гарантируют.
    // Дедуп по инстансу: в подключенных бывают две записи на один инстанс.
    final seen = <RemoteStorage>{};
    for (var storageEntry in _remoteStorages.entries) {
      final storage = storageEntry.value;
      // Залоченное (и ещё не проверенное) хранилище не подписывается:
      // чужая форма не должна приезжать подпиской. Снятие замка (или
      // первая проверка) переустанавливает подписку ближайшим
      // updateRegistryWatches().
      if (!storage.isReady ||
          !seen.add(storage) ||
          _isStorageKeySchemaPaused(storageEntry.key)) {
        continue;
      }
      final watched = _watchedIdsByStorage.putIfAbsent(storage, () => {});
      final newIds = registryIds.difference(watched);
      if (newIds.isEmpty) continue;
      watched.addAll(newIds);
      // Снимок списка до цикла: за время await cancel() подписка этого
      // хранилища могла отпасть (onDone чистит его набор) - снимок списка
      // не зависит от жизни набора в карте.
      final watchedIds = watched.toList();
      // Прежнюю подписку снимаем до установки новой; сироты не бывает:
      // одновременные вызовы сериализованы ([_watchChain]), затереть
      // подписку без отмены никто не успеет.
      final previous = _registryWatchSubscriptions.remove(storage);
      await previous?.cancel();
      // Отказ подписки (анонимное чтение после выхода - реестры закрыты
      // правилами доступа) не должен уходить необработанной ошибкой.
      // Подписка после отказа мертва: снимаем её и забываем список
      // отслеживаемых реестров ЭТОГО хранилища (живые подписки прочих не
      // пересоздаются), чтобы следующий updateRegistryWatches() (после
      // авторизации или реконнекта) переустановил её.
      _registryWatchSubscriptions[storage] = storage
          .watchRegistries(watchedIds)
          .listen(
            (event) => onRemoteRegistryChange(
              event.registryId,
              remoteLastIdx: event.lastIndex,
            ),
            onError: (Object error) {
              print('Registry watch of ${storageEntry.key} failed: $error');
              _dropRegistryWatch(storage);
            },
            onDone: () => _dropRegistryWatch(storage),
          );
    }
  }

  void _dropRegistryWatch(RemoteStorage storage) {
    unawaited(_registryWatchSubscriptions.remove(storage)?.cancel());
    _watchedIdsByStorage.remove(storage);
  }

  Future<void> _stopWatchingRegistries() async {
    // Снимок: onDone во время await cancel() мутирует карту через
    // _dropRegistryWatch - итерация по живым values кидает CME, а метод
    // обязателен на пути выхода (myId = null).
    for (final sub in List.of(_registryWatchSubscriptions.values)) {
      await sub.cancel();
    }
    _registryWatchSubscriptions.clear();
    _watchedIdsByStorage.clear();
    // Карта маршрутизации реестров накапливается и переживает пользователей:
    // после выхода забываем её целиком вместе с подписками.
    _registryStorageKeys.clear();
  }

  /// id реестра контейнера для подписок: поле модели, а при пустом поле -
  /// локальные строки реестра (по parentId). Экземпляры контейнера без
  /// registryId - штатная ситуация (UI держит экземпляр, загруженный до
  /// первого цикла синка; linkTo/экспонирование пишут копии, а синк ставит
  /// id только на ОТПРАВЛЯЕМЫЙ экземпляр пачки - см. syncWithRemoteStorage).
  /// Подписки реестров обязаны resolve'ить реестр теми же двумя
  /// источниками, что и синк ([_getRegistries] и [_knownRegistryOf] ищут
  /// строки по parentId), иначе контейнер молча выпадал из подписок при
  /// каждом пересоборе (логин, reconnect): чужие транзакции домена не
  /// доставлялись, пока сами пользователи снова ничего не записали в домен
  /// (прод, шаг 37: список задач пары не доезжал до партнёра - доставался
  /// только со следующей транзакцией).
  String _watchRegistryIdOf(Model container) {
    final String known;
    if (container is Domain) {
      known = container.registryId;
    } else if (container is User) {
      known = container.registryId;
    } else {
      return '';
    }
    if (known.isNotEmpty) return known;
    return _localStorage.getRegistry(parentId: container.id, count: 1)?.id ?? '';
  }

  /// Обновление реестров всех доменов пользователя + личного реестра (мультиустройство).
  /// Вызывается после логина и при появлении новых доменов.
  Future<void> updateRegistryWatches() async {
    if (myId == null || _remoteStorages.isEmpty) return;
    final userRegistries = <String, String>{};
    try {
      final meUser = me;
      final meRegistryId = _watchRegistryIdOf(meUser);
      if (meRegistryId.isNotEmpty) {
        userRegistries[meRegistryId] = meUser.storageKey;
      }
      for (final domainId in meUser.domainsIds) {
        final domain = _localStorage.getItem(id: domainId);
        if (domain is Domain) {
          final registryId = _watchRegistryIdOf(domain);
          if (registryId.isNotEmpty) {
            // Адрес хранилища реестра: карта пользователя (шаг 11 ред. 2)
            // приоритетна, легаси - Domain.storageKey. Значение - ключ
            // подключения (тип или тип@инстанс) из _remoteStorages.
            userRegistries[registryId] =
                _domainStorageAddress(domainId) ?? domain.storageKey;
          }
        }
      }
    } catch (_) {
      // me еще не инициализирован
      return;
    }
    await _updateWatches(userRegistries);
  }

  // Обновить подписки: [userRegistries] - карта registryId -> storageKey
  // родителя (домена/пользователя). Сбор карты - пользовательская логика
  // (updateRegistryWatches); здесь - только реестровая работа.
  Future<void> _updateWatches(Map<String, String> userRegistries) async {
    _registryStorageKeys.addAll(userRegistries);
    await watchRegistries(userRegistries.keys.toSet());
  }

  /// Обработка события изменения реестра: перечитываем новые транзакции,
  /// определяем изменившиеся модели, дочитываем их ([_fetchModelsForRegistry])
  /// и кладем в локальное хранилище, после чего уведомляем sync-слушателей
  /// ([_onIncomingModelsStored]) и отдаем бизнес-событие [ModelsChangedEvent]
  /// (без деталей реестров).
  ///
  /// [meshDeviceId] - источник события ПИР (релея, раздел 2.3): хвост и
  /// модели читаются из него ([MeshSync]); расхождение prevHash - игнор,
  /// остаётся облако.
  Future<void> onRemoteRegistryChange(
    String registryId, {
    int? remoteLastIdx,
    String? meshDeviceId,
  }) async {
    if (_remoteStorages.isEmpty && meshDeviceId == null) return;
    try {
      final localRegistry = _localStorage.getRegistry(id: registryId, count: 1);
      final lastLocalIndex = localRegistry?.lastTransactionIndex ?? -1;
      // Эхо собственного письма: событие не опережает локальную голову -
      // читать нечего, экономим три GET (metadata + lastIdx + транзакция)
      // на каждое собственное изменение. remoteLastIdx без значения
      // (событие не распарсилось) - читаем как раньше.
      if (remoteLastIdx != null && remoteLastIdx <= lastLocalIndex) return;
      // Читаем транзакции, опережающие локальную голову. Окно - реальный
      // дельта-прогресс из события подписки: каждая транзакция окна -
      // отдельный адресный GET (см. readRegistry), константа 50 читала бы
      // 52 запроса даже при дельте в одну транзакцию.
      final window = remoteLastIdx == null
          ? 50
          : (remoteLastIdx - lastLocalIndex < 1
              ? 1
              : (remoteLastIdx - lastLocalIndex > 100
                  ? 100
                  : remoteLastIdx - lastLocalIndex));
      // Читаем транзакции, опережающие локальную голову
      Map<String, Registry> remoteRegistries;
      Map<String, Map<String, dynamic>> meshTailModels = const {};
      if (meshDeviceId != null) {
        final sync = _meshSync;
        if (sync == null) return;
        final tail = await sync.storage.pullTail(
          registryId,
          lastLocalIndex + 1,
          remoteLastIdx,
          deviceId: meshDeviceId,
        );
        final remoteRegistry = sync.registryFromTail(
          tail,
          from: lastLocalIndex + 1,
          localRegistry: localRegistry,
        );
        if (remoteRegistry == null) {
          // Хвост не прошёл валидацию (расхождение prevHash, чужая форма):
          // остаётся облако (D8).
          print('Mesh tail of $registryId rejected: chain mismatch');
          return;
        }
        remoteRegistries = {registryId: remoteRegistry};
        meshTailModels = tail.models;
      } else {
        remoteRegistries = await _readRegistriesRoutedCounts([
          (registryId, window),
        ]);
      }
      final remoteRegistry = remoteRegistries[registryId];
      if (remoteRegistry == null) return;
      final freshTransactions = remoteRegistry.transactions.entries
          .where((e) => e.key > lastLocalIndex)
          .map((e) => e.value)
          .toList();
      if (freshTransactions.isEmpty) return;
      // Сохраняем реестр локально
      await _localStorage.storeItems({registryId: remoteRegistry});
      // Релея (D4): реестр приехал из облака (не от пира) - его голову
      // можно объявлять пирам.
      if (meshDeviceId == null) {
        _meshSync?.noteConfirmedRegistries([registryId]);
        unawaited(_meshSync?.announceConfirmedHeads());
      }
      // Определяем изменившиеся модели и дочитываем их: реестр знает только
      // ID, чтение моделей - транспортная операция.
      final changedModelIds = freshTransactions
          .expand((t) => t.changes)
          .toSet()
          .toList();
      if (changedModelIds.isNotEmpty) {
        // Хранилище реестра - докачка моделей, ещё не известных локально
        // (шаг 11: задачи переехавшего домена ищутся там, где лежит его
        // реестр, а не в «доме»).
        final registryStorage = _storageForRegistry(registryId);
        final read = meshDeviceId != null
            ? await _fetchModelsFromMesh(
                changedModelIds,
                meshTailModels,
                meshDeviceId,
              )
            : await _fetchModelsForRegistry(
                changedModelIds,
                storageById: registryStorage == null
                    ? null
                    : {
                        for (final id in changedModelIds) id: registryStorage,
                      },
              );
        final remoteModels = read.items.cast<String, Model>();
        // Ребейзим с локальными копиями, если они изменены локально
        await _localStorage.storeItems(read.items);
        // sync-слушатели и пометка "синхронизировано в этой сессии":
        // только ответившие хранилища (см. [_getFromAllRemoteStorages]).
        _onIncomingModelsStored(read.answered.toList(), remoteModels);
        // Недиализированные модели (неготовое хранилище или его отказ)
        // остаются запрошенными: следующий цикл синка их дочитает.
        for (final id in changedModelIds) {
          if (id.isNotEmpty && !read.answered.contains(id)) {
            incomingSyncIds.putIfAbsent(id, () => {});
          }
        }
        if (read.failed.isNotEmpty) {
          // Отказ готового хранилища не ждёт внешнего пробуждения
          // (чужого изменения или реконнекта): ретрай по расписанию.
          postponeSync(30);
        }
        // Бизнес-событие "изменились модели": контейнер резолвим из parentId
        // реестра - наружу registryId не выходит.
        final containerId = remoteRegistry.parentId ?? '';
        for (final transaction in freshTransactions) {
          _emitModelsChanged(transaction, containerId, remoteModels);
        }
      }
    } catch (e) {
      print('Error on remote registry change ($registryId): $e');
    }
  }

  // Собираем бизнес-событие "изменились модели" (без деталей реестров) и
  // отдаем его диспетчеру [_onModelsChanged]. Интерпретация (какие типы
  // уведомлений порождает событие) - ответственность бизнес-слоя
  // (state/notifications/event_interpreter.dart).
  void _emitModelsChanged(
    Transaction transaction,
    String containerId,
    Map<String, Model> models,
  ) {
    final changedModels = <String, Model>{
      for (final id in transaction.changes)
        if (models[id] != null) id: models[id]!,
    };
    if (changedModels.isEmpty) return;
    _onModelsChanged(
      ModelsChangedEvent(
        actorId: transaction.originatorId,
        containerId: containerId,
        changedModels: changedModels,
      ),
    );
  }

  // Дочитываем изменившиеся модели по ID с маршрутизацией по хранилищам
  // (входящий конвейер реестров и база ребейза [_getRemoteChanges]).
  // [storageById] - хранилище реестра, чьи изменения принесли эти id:
  // модели, еще не известные локально, читаются оттуда, а не из «дома»
  // (докачка доменов второго инстанса, шаг 11).
  // Готовность и отказ - по-хранилищно (см. [_getFromAllRemoteStorages]).
  Future<RemoteRead> _fetchModelsForRegistry(
    List<String> ids, {
    Map<String, RemoteStorage>? storageById,
  }) {
    return _getFromAllRemoteStorages(ids, storageById: storageById);
  }

  // Дочитываем модели у ПИРА (релея, раздел 2.3): сперва модели, приехавшие
  // вместе с хвостом, недостающие - адресным запросом [MeshSync].
  // Неизвестный тип (фабрики нет) - «не отвечено»: облако дочитает позже.
  Future<RemoteRead> _fetchModelsFromMesh(
    List<String> ids,
    Map<String, Map<String, dynamic>> tailModels,
    String deviceId,
  ) async {
    final items = <String, dynamic>{};
    final answered = <String>{};
    final missing = <String>[];
    for (final id in ids) {
      final raw = tailModels[id];
      if (raw == null) {
        missing.add(id);
        continue;
      }
      final (parsed, unknown) = _meshSync!.parseTailModels({id: raw});
      final model = parsed[id];
      if (model == null) {
        if (!unknown.contains(id)) missing.add(id);
        continue;
      }
      items[id] = model;
      answered.add(id);
    }
    if (missing.isNotEmpty) {
      try {
        final pulled = await _meshSync!.storage.pullModels(
          missing,
          deviceId: deviceId,
        );
        final (parsed, unknown) = _meshSync!.parseTailModels(pulled);
        items.addAll(parsed);
        for (final id in missing) {
          // Ответ пира получен: отсутствие объекта и известный тип - ответ
          // (как в облаке); неизвестный тип остаётся «не отвеченным».
          if (!unknown.contains(id)) answered.add(id);
        }
      } on Object catch (e) {
        // Пир не ответил: недостающие остаются запрошенными - дочитаются
        // следующим циклом (из облака или пира).
        print('Mesh pullModels failed: $e');
      }
    }
    return (items: items, answered: answered, failed: <String>{});
  }

  // После сохранения приехавших моделей: помечаем их синхронизированными в этой
  // сессии и уведомляем sync-слушателей, подписанных на конкретные ID.
  // [modelIds] - только ответившие (см. [_getFromAllRemoteStorages]).
  void _onIncomingModelsStored(
    List<String> modelIds,
    Map<String, Model> models,
  ) {
    for (final id in modelIds) {
      incomingSyncIds[id]?.forEach((subscriberId) {
        final model = models[id];
        if (model != null) {
          model.sync = SyncStatus.synced;
          syncListeners[subscriberId]?.call(id, model);
        }
      });
    }
    syncedThisTime.addAll(modelIds);
  }

  // # Бизнес-события "изменились модели" (для подписчиков; интерпретация в бизнес-слое).
  final modelsChangedListeners = <int, ModelsChangedListener>{};
  int _modelsChangedListenersCounter = 0;

  int addModelsChangedListener(ModelsChangedListener listener) {
    modelsChangedListeners[_modelsChangedListenersCounter] = listener;
    return _modelsChangedListenersCounter++;
  }

  void removeModelsChangedListener(int id) {
    modelsChangedListeners.remove(id);
  }

  // # Исходящие модели, успешно уехавшие в удаленное хранилище (после
  // syncWithRemoteStorage в цикле синхронизации).
  // Зеркально к modelsChanged (те - только о ЧУЖИХ изменениях): нужен
  // бизнес-слою для побочных эффектов СВОИХ изменений - публикация
  // push-интертов для получателей (см. notifications/push_intent_publisher.dart).
  final outgoingSyncListeners = <int, void Function(List<Model> models)>{};
  int _outgoingSyncListenersCounter = 0;

  int addOutgoingSyncListener(void Function(List<Model> models) listener) {
    outgoingSyncListeners[_outgoingSyncListenersCounter] = listener;
    return _outgoingSyncListenersCounter++;
  }

  void removeOutgoingSyncListener(int id) {
    outgoingSyncListeners.remove(id);
  }

  // Диспетчер бизнес-событий реестрового конвейера. Собственные изменения
  // (эхо своей транзакции) событий не порождают: автор события сравнивается
  // с локальным пользователем.
  void _onModelsChanged(ModelsChangedEvent event) {
    if (event.actorId == myId) return;
    for (final listener in modelsChangedListeners.values.toList()) {
      listener(event);
    }
  }

  // Резолвим хранилище для реестра: сперва по карте _registryStorageKeys
  // (заполняется при подписке), затем по storageKey локальной модели-родителя
  // (registry.parentId), затем резолвер «дома» (легаси - первое подключенное).
  RemoteStorage? _storageForRegistry(String registryId) {
    final storageKey = _registryStorageKeys[registryId];
    if (storageKey != null) {
      final byKey = _storageByKey(storageKey);
      if (byKey != null) return byKey;
    }
    final localRegistry = _localStorage.getRegistry(id: registryId, count: 1);
    final parentId = localRegistry?.parentId;
    if (parentId != null && parentId.isNotEmpty) {
      final parentModel = _localStorage.getItem(id: parentId);
      if (parentModel != null) {
        // Родитель реестра - всегда контейнер (домен или пользователь).
        // Пустой/чужой storageKey - резолвер «дома» (та же обратная
        // совместимость, что в _storageForModel): иначе реестры доменов
        // с пустым storageKey вообще не читались. Для доменов адрес
        // может задавать карта пользователя (шаг 11 ред. 2). Явный «дом»
        // не подключен - null, без переброса (шаг 40).
        if (parentModel is Domain) {
          return _storageByKey(
                _domainStorageAddress(parentModel.id) ??
                    parentModel.storageKey,
              ) ??
              homeStorage();
        }
        if (parentModel is User) return _storageByKey(parentModel.storageKey) ?? homeStorage();
      }
    }
    return homeStorage();
  }

  // Читаем реестры из их удаленных хранилищ. Каждый реестр лежит рядом со своим
  // родителем (доменом или пользователем), поэтому маршрутизируем по storageKey родителя.
  Future<Map<String, Registry>> _readRegistriesRouted(List<String> ids) async {
    Map<String, Registry> registries = {};
    final idsByStorage = <RemoteStorage, List<String>>{};
    for (final id in ids) {
      final storage = _storageForRegistry(id);
      if (storage == null) continue;
      idsByStorage.putIfAbsent(storage, () => []).add(id);
    }
    for (var entry in idsByStorage.entries) {
      registries.addAll(await entry.key.readRegistries(ids: entry.value));
    }
    return registries;
  }

  // Читаем реестры с указанным количеством транзакций, маршрутизируя по storageKey родителя.
  Future<Map<String, Registry>> _readRegistriesRoutedCounts(
    List<(String, int)> registriesIdsToRead,
  ) async {
    Map<String, Registry> registries = {};
    final idsByStorage = <RemoteStorage, List<(String, int)>>{};
    for (final (id, count) in registriesIdsToRead) {
      final storage = _storageForRegistry(id);
      if (storage == null) continue;
      idsByStorage.putIfAbsent(storage, () => []).add((id, count));
    }
    for (var entry in idsByStorage.entries) {
      registries.addAll(await entry.key.readRegistries(idsCounts: entry.value));
    }
    return registries;
  }

  // Консистентная запись изменений через реестры: построение транзакций,
  // ребейз и обработка коллизий записи выполняются здесь же; транспортные
  // операции (маршрутизация записи/чтения моделей) - соседние приватные
  // методы. Автор транзакций - локальный пользователь.
  /// Закрывает окно истории (шаг 56: одно место на все точки вызова -
  /// вместо трёх одинаковых тернарников). Частичное окно -
  /// [LocalStorage.confirmHistoryQueueHead] только для пачки ([ids]);
  /// полное - [LocalStorage.clearHistoryQueueHead] (все модели, H += 1,
  /// сброс счётчиков при пустом пакете).
  ///
  /// I5/R6 (инварианты дизайна 57): вызов синхронно следом за storeItems
  /// состояния окна, без await между - правка пользователя не может
  /// вклиниться в pend и уехать в базу ребейза как «не изменённая
  /// локально». Частичное окно закрывается только для пачки (I7): строки
  /// удержанных моделей и индекс головы не трогаются - их база остаётся
  /// свежей (I3/I6).
  void _closeHistoryWindow({bool partial = false, Iterable<String>? ids}) {
    if (partial) {
      _localStorage.confirmHistoryQueueHead(ids!);
    } else {
      _localStorage.clearHistoryQueueHead();
    }
  }

  @visibleForTesting
  Future<int> syncWithRemoteStorage(
    Map<String, Model> localItems, {
    int? runId,
    bool partial = false,
  }) async {
    // Генерационный токен (см. [_syncRunId]): только цикл под мьютексом
    // передаёт свой runId - прямой вызов (тесты, коллаборация) без проверок.
    final int? myRun = runId;
    final String? originatorId = _syncOriginatorId;

    // Так как мы начинаем собирать новую транзакцию,
    // то прекращаем сбор исторических данных для текущей локальной копии.
    // Фильтр по пачке (шаг 57, инвариант I7, универсально - Q2): getNext
    // возвращает ВЕСЬ head-пакет - удержанные базы, входящие с remote,
    // мёртвые строки. Ребейз и tombstones индексируются по пачке сами
    // (лишние ключи им безразличны), откат же восстанавливает ТОЛЬКО пачку:
    // раньше denied-откат полного окна откатывал и входящие с remote модели,
    // записанные в том же окне через storeItems (их head-строка - дооконный
    // снимок).
    final oldItems = {
      for (final entry in _localStorage.getNextItemsFromHistoryQueue().entries)
        if (localItems.containsKey(entry.key)) entry.key: entry.value,
    };

    // Проходим по моделям и определяем, к каким доменам/пользователям они относятся.
    Map<Model, Map<String, dynamic>> parentItems = _clusterItemsByParent(
      localItems,
    );

    var localRegistries = _getRegistries(parentItems.keys.toList());

    var remoteRegistries = <String, Registry>{};
    var latestRemoteRegistries = <String, Registry>{};

    var localchanges = localItems;
    var remoteChanges = <String, Model>{};

    var localUpdates = localItems;
    var remoteUpdates = <String, Model>{};

    bool mergeConflict = false;

    // Флаг, который указывает на то, что мы подозреваем, что в УХ появились новые данные.
    // В первый раз надеемся на то, что данные в ЛХ актуальны
    bool isRemoteRegistriesActual = true;

    // Будем пробовать создавать транзакции много раз, пока не отправим их удачно,
    // или пока не обнаружим отсутствие прав на запись (пока индексы транзакций меняются при перечитывании).
    // Лимит кругов: нормальная коллизия разрешается за 1-2 круга (перечитали,
    // классифицировали, ребейз, записали). Если головы не сходятся N кругов
    // подряд - конвейер не сходится вовсе (что-то системно отвергает каждую
    // форму записи): без лимита круги шли бы вечно, синк навсегда висел бы
    // на мьютексе. Выход через 'stale-local-registry': сверка реестров
    // сбросит локальные головы на серверные, следующий цикл начнёт с чистой
    // базы (см. [_classifyCollision] - уже бывало «навсегда»).
    const maxCollisionCircles = 3;
    var circles = 0;
    do {
      if (++circles > maxCollisionCircles) {
        print(
          'Sync collision: no convergence in $circles circles, deferring to registry reconcile',
        );
        requestRegistryReconcile();
        throw const RemoteStorageUnavailable('stale-local-registry');
      }
      if (myRun != null && myRun != _syncRunId) {
        // Зомби-цикл: перечитывать удалённые головы и строить транзакции
        // вправе только владеющий мьютексом цикл.
        print('Sync: stale cycle aborted in collision pipeline');
        return 0;
      }
      if (isRemoteRegistriesActual == false) {
        latestRemoteRegistries = await _readRegistriesRouted(localRegistries.keys.toList());
        // Зомби-цикл: rollback-пути ниже (denied/mergeConflict) чистят голову
        // истории - вправе делать это только владеющий мьютексом цикл.
        if (myRun != null && myRun != _syncRunId) {
          print('Sync: stale cycle aborted after collision re-read');
          return 0;
        }
        final verdict = _classifyCollision(remoteRegistries, latestRemoteRegistries);
        if (verdict == CollisionVerdict.staleLocal) {
          // Удалённый реестр позади локальной базы или отсутствует: локальная
          // голова «подтверждена» без ответа сервера. Это не гонка и не «нет
          // прав» - откатывать правки нельзя. Пачка остаётся в очереди, сверка
          // реестров в следующем цикле сбросит локальную копию на голову
          // сервера, и кластер уедет уже от неё. Если и после сверки запись
          // отвергнута - головы равны, сработает ветка отказа ниже.
          requestRegistryReconcile();
          throw const RemoteStorageUnavailable('stale-local-registry');
        }
        if (verdict == CollisionVerdict.denied) {
          // Головы равны: удалённый не продвинулся - гонки не было, значит нет прав на запись.
          print('Sync collision denied: heads equal, no write permission (registries: ${localRegistries.keys.toList()})');
          _rollbackLastTransaction(oldItems, localRegistries);
          // Окно закрывается только для пачки (I7): в частичном - строки
          // удержанных моделей и индекс головы не трогаются (шаг 57).
          _closeHistoryWindow(partial: partial, ids: localItems.keys);
          _accessDeniedCallback(localchanges);
          return 0; // Ошибка доступа
        }
        remoteRegistries = await _getRemoteRegistries(
          localRegistries,
          remoteRegistries,
          latestRemoteRegistries,
        );
        remoteChanges = await _getRemoteChanges(remoteRegistries);
        isRemoteRegistriesActual = true;
        (localUpdates, remoteUpdates, mergeConflict) = _rebaseTransaction(
          localchanges,
          remoteChanges,
          oldItems.cast<String, Model>(),
        );
        if (mergeConflict) {
          _rollbackLastTransaction(oldItems, localRegistries);
          // Окно закрывается только для пачки (I7) - как в denied-ветке выше.
          _closeHistoryWindow(partial: partial, ids: localItems.keys);
          _informListenersMergeConflict(localUpdates, remoteUpdates);
          return 0; // Конфликт слияния
        }
      } else {
        remoteUpdates = localUpdates;
      }
      remoteRegistries = _buildTransactions(
        remoteRegistries,
        remoteUpdates,
        originatorId,
      );
      // Id реестра - на ОТПРАВЛЯЕМЫЙ экземпляр контейнера. Экземпляр в
      // очереди может быть не тем, для которого синк нашёл или создал
      // реестр (копия через copyWith, другое устройство, ребёнок в очереди
      // раньше родителя): с пустым registryId правила RTDB отвергают батч,
      // и синк уходит в бесконечный retry. Берём реестры уже ПОСЛЕ
      // построения транзакций - какие именно едут в батче, тот id и ставим.
      for (final entry in remoteRegistries.entries) {
        final containerId = entry.value.parentId;
        if (containerId == null || containerId.isEmpty) continue;
        final container = remoteUpdates[containerId];
        if (container is Domain) container.registryId = entry.key;
        if (container is User) container.registryId = entry.key;
      }
      try {
        // Tombstones (удалённые ключи map-полей и исчезнувшие элементы
        // list-полей) считаются здесь, в repository, по базе ребейза -
        // транспорт получает готовые удаления
        // и не знает прежнего состояния моделей (blocker-1 ревью, архитектура
        // 996dc23 переделана на tombstones).
        if (remoteUpdates.isNotEmpty)
          await _saveToAllRemoteStorages(
            remoteUpdates,
            remoteRegistries.map(
              (k, v) => MapEntry(k, v.onlyLastTransaction()),
            ),
            deletions: _buildMapDeletions(
              oldItems.cast<String, Model>(),
              remoteUpdates,
            ),
          );
        if (myRun != null && myRun != _syncRunId) {
          // Зомби-цикл: запись могла уйти на сервер, но очередью, головой
          // истории и кешем владеет новый цикл - локальные подтверждающие
          // мутации за зомби не делаем (новый цикл решит по своим головам).
          print('Sync: stale cycle aborted after transport write');
          return 0;
        }
        // Залилось
        localRegistries = remoteRegistries;
        if (localUpdates.isNotEmpty) {
          _localStorage.storeItems({...localUpdates, ...localRegistries});
          for (final model in localUpdates.values) {
            final sent = localItems[model.id];
            // В кеш берем только ПЕРЕБАЗИРОВАННЫЕ экземпляры (слияние с remote).
            // Отправленный экземпляр и так в кеше (правки на месте), а если за
            // время записи сохранили более свежего пользователя (правка
            // профиля), кеш не откатываем - он уйдет следующим синком.
            if (sent == null || identical(model, sent)) continue;
            if (!identical(_cachedMe, sent)) continue;
            _adoptMeIfMine(model);
          }
        }
        // I5/R6 (ревью 5.4 #215, п. 1): id пачки вне localUpdates
        // (local-only в раунде ребейза - они уходят на сервер через
        // remoteUpdates) - дописываем ОТПРАВЛЕННОЕ состояние: pend таких
        // моделей мог быть перезаписан поздней правкой во время сетевого
        // await, и закрытие окна унесло бы её в базу ребейза как
        // «подтверждённую». Поздняя правка остаётся в очереди и уезжает
        // следующим окном уже от правильной базы.
        final supplemented = <String, Model>{
          for (final entry in localItems.entries)
            if (!localUpdates.containsKey(entry.key)) entry.key: entry.value,
        };
        if (supplemented.isNotEmpty) {
          _localStorage.storeItems(supplemented);
        }
        // Перестановка базы окна: синхронно следом за storeItems (I5/R6 -
        // см. [_closeHistoryWindow]).
        _closeHistoryWindow(partial: partial, ids: localItems.keys);
        // Релея (D4): реестры этой записи подтверждены облаком - их головы
        // можно объявлять пирам (исходящие объявления идут только по ним).
        _meshSync?.noteConfirmedRegistries(localRegistries.keys.toSet());
      } on RemoteStorageWriteCollision {
        // Не залилось
        isRemoteRegistriesActual = false;
        remoteRegistries.forEach(
          (id, registry) => registry.removeLastTransaction(),
        );
        localUpdates = <String, Model>{};
      }
    } while (!_isIndexesEqual(localRegistries, remoteRegistries) ||
        isRemoteRegistriesActual == false);

    return localItems.length;
  }

  Map<String, Registry> _getRegistries(List<Model> items) {
    var registries = <String, Registry>{};
    for (final item in items) {
      // Контейнер уже знает свой реестр (приехал с удалённого хранилища),
      // но строк реестра локально ещё нет: берём его id - новым реестром
      final registry =
          // Реестр уже существует, сценарий 3
          _localStorage.getRegistry(parentId: item.id, count: 1)
          // Реестра еще нет,
          // Нет, тут, кажется, ситуация посложнее. Наверное, при логине старого пользователя нужно подтянуть все домены и реестры.
          // Назовем такую ситуацию - "получить контекст пользователя" (get_user_context()).
          // И тогда они не будут пустыми. Можно поверх них писать транзакции.
          // Тогда ситуация отсутствия реестра будет только в том случае, если пользователь или домен только что создан.
          // Создаем новый реестр с нулевой транзакцией.
          ?? (_knownRegistryOf(item) ?? Registry(parentId: item.id));
      // Линкуем реестр к контейнеру и сохраняем в локальное хранилище.
      // Реестры существуют ТОЛЬКО у контейнеров (User/Domain) — бизнес-правило
      // проекта; дочерние модели фиксируются в реестре своего родителя.
      if (item is Domain) item.registryId = registry.id!;
      if (item is User) item.registryId = registry.id!;
      registries[registry.id!] = registry;
    }
    return registries;
  }

  /// Реестр с id, который контейнер уже знает (приехал с удалённого), если
  /// строк этого реестра локально ещё нет: новым реестром создали бы вторую
  /// цепочку для того же контейнера. null - id пуст, либо реестр с таким id
  /// принадлежит другому контейнеру (тогда новый): id в JSON кладёт только
  /// сам синк, но защита снимает класс будущих «тихих развилок».
  Registry? _knownRegistryOf(Model container) {
    final String known;
    if (container is Domain) {
      known = container.registryId;
    } else if (container is User) {
      known = container.registryId;
    } else {
      return null;
    }
    if (known.isEmpty) return null;
    if (_registriesMissingOnServer.contains(known)) return null;
    final stored = _localStorage.getRegistry(id: known, count: 1);
    if (stored != null && stored.parentId != container.id) return null;
    return Registry(id: known, parentId: container.id);
  }

  bool _isIndexesEqual(Map<String, Registry> a, Map<String, Registry> b) {
    if (a.length != b.length) return false;
    if (!a.keys.every((key) => b.keys.contains(key))) return false;
    for (final id in a.keys) {
      if (a[id]?.lastTransactionIndex != b[id]?.lastTransactionIndex)
        return false;
    }
    return true;
  }

  /// [base] - реестры, на голове которых строилась отвергнутая транзакция
  /// (без неё самой); [latest] - только что прочитанные удалённые реестры.
  /// Кто-то записал поверх базы (удалённый впереди) - нужна перебазировка;
  /// головы равны - гонки не было, отказ по правам; удалённый позади или
  /// отсутствует - локальная голова подтверждена без ответа сервера.
  ///
  /// Раньше распознавалось только равенство голов. Новый контейнер (первая
  /// запись отвергнута, удалённого реестра ещё нет) давал неравные длины,
  /// считался гонкой и переписывался бесконечно: каждый круг - новый
  /// registryId и снова permission-denied, синк навсегда висел на мьютексе.
  CollisionVerdict _classifyCollision(Map<String, Registry> base, Map<String, Registry> latest) {
    if (base.isEmpty) {
      return _isIndexesEqual(base, latest) ? CollisionVerdict.denied : CollisionVerdict.rebase;
    }
    var anyBehind = false;
    var anyAhead = false;
    for (final entry in base.entries) {
      final baseIndex = entry.value.lastTransactionIndex ?? -1;
      final latestIndex = latest[entry.key]?.lastTransactionIndex ?? -1;
      if (latestIndex < baseIndex) anyBehind = true;
      if (latestIndex > baseIndex) anyAhead = true;
    }
    if (anyBehind) return CollisionVerdict.staleLocal;
    if (anyAhead) return CollisionVerdict.rebase;
    return CollisionVerdict.denied;
  }

  // Вычисляем и читаем опережающие цепочки транзакций по всем реестрам
  // Базовые индексы берем из [localRegistries], известные индексы вычисляем из объединения
  // [remoteRegistries] и [knownFragment]. Причем, так как мы не знаем, появились ли новые транзакции в УХ,
  // то считываем немного больше, и контролируем, попали ли базовые индексы цепочки с новыми индексами.
  // Если нет, то дочитываем еще. Если да, то склеиваем все цепочки и возвращаем все реестры.
  Future<Map<String, Registry>> _getRemoteRegistries(
    Map<String, Registry> localRegistries,
    Map<String, Registry> remoteRegistries,
    Map<String, Registry> knownFragment,
  ) async {
    List<(String, int)> registriesIdsToRead = [];
    for (final localRegistry in localRegistries.values) {
      final lastLocalIndex = localRegistry.lastTransactionIndex ?? -1;
      final lastRemoteIndex =
          remoteRegistries[localRegistry.id]?.lastTransactionIndex ?? -1;
      final firstRemoteIndex =
          knownFragment[localRegistry.id]?.transactions.keys.reduce(min) ?? -1;
      final lastFragmentIndex =
          knownFragment[localRegistry.id]?.lastTransactionIndex ?? -1;
      final firstFragmentIndex =
          knownFragment[localRegistry.id]?.transactions.keys.reduce(min) ?? -1;
      // Просто проверяем, является ли [knownFragment] бесшовным продолжением [remoteRegistries]
      // Если нет, то отбрасываем его, поскольку все равно перечитывать надо будет всё
      int latestRemoteIndex = lastLocalIndex;
      if (latestRemoteIndex >= firstRemoteIndex - 1)
        latestRemoteIndex = lastRemoteIndex;
      if (latestRemoteIndex >= firstFragmentIndex - 1)
        latestRemoteIndex = lastFragmentIndex;
      // Читать будем чуть больше, чтобы транзакции точно склеились
      final count = latestRemoteIndex - lastLocalIndex + 2;
      registriesIdsToRead.add((localRegistry.id!, count));
    }
    return await _readRegistriesRoutedCounts(registriesIdsToRead);
  }

  // Собираем ID всех моделей из транзакций [registries] и считываем их изменения.
  // Реестр знает только ID; чтение моделей - транспортная операция
  // ([_fetchModelsForRegistry]); моделям без локального адреса хранилище
  // подсказывает реестр, который их принёс (докачка, шаг 11). Читаются ВСЕ
  // id - реестр с потерявшим готовность транспортом не выбрасывает свои
  // модели из чтения (они идут по фолбэку, как раньше): неполная база
  // ребейза отменяет цикл (guard read.failed ниже), а не молчит.
  Future<Map<String, Model>> _getRemoteChanges(
    Map<String, Registry> registries,
  ) async {
    final allModels = <String>{};
    final storageById = <String, RemoteStorage>{};
    for (final entry in registries.entries) {
      final storage = _storageForRegistry(entry.key);
      for (final transaction in entry.value.transactions.values) {
        allModels.addAll(transaction.changes);
        if (storage == null) continue;
        for (final id in transaction.changes) {
          storageById[id] = storage;
        }
      }
    }
    final read = await _fetchModelsForRegistry(
      allModels.toList(),
      storageById: storageById,
    );
    if (read.failed.isNotEmpty) {
      // База ребейза неполна: писать поверх неё нельзя (затерли бы чужие
      // изменения моделей, чьи хранилища не ответили). Отказ трактуется как
      // неподтвержденная запись - пачка остается в очереди (исходящий
      // контракт не менялся; раньше чтение здесь падало сырым исключением).
      throw const RemoteStorageUnavailable('remote-changes-read-failed');
    }
    return read.items.cast<String, Model>();
  }

  // Создаем новые транзакции для каждого реестра в [registries].
  // Тут есть вопрос - как понять, какие из этих изменений к каким реестрам относятся?
  // Заново производить поиск (пока да)?
  // [registries] - свежайшие реестры, на основе которых мы будем делать новые транзакции.
  // [items] - собственно изменения, которые должны войти в транзакции. Однако, тут есть некооторые сложности.
  // А именно, не факт, что для каждого изменения найдется реестр. Не факт, что [registries] не пусты.
  // Получается, что нам все-таки нужно сравнивать с локальными/старыми реестрами.
  // [originatorId] - автор транзакций (локальный пользователь).
  Map<String, Registry> _buildTransactions(
    Map<String, Registry> registries,
    Map<String, Model> items,
    String? originatorId,
  ) {
    Map<Model, Map<String, dynamic>> parentItems = _clusterItemsByParent(items);
    if (parentItems.isEmpty) return registries;
    if (originatorId == null) {
      throw StateError(
        'Local user is unknown: transactions require an originator',
      );
    }
    for (final pItemEntry in parentItems.entries) {
      final pItem = pItemEntry.key;
      final pItemItems = pItemEntry.value;
      var oldRegistry = _localStorage.getRegistry(parentId: pItem.id);
      Registry? recentRegistry;
      if (pItem is User) recentRegistry = registries[pItem.registryId];
      if (pItem is Domain) recentRegistry = registries[pItem.registryId];
      // todo: кажется, забыли про случай, когда нового реестра нет локально (но мы почему-то вносим в него изменения, странно ...)
      final lastOldIndex = oldRegistry?.lastTransactionIndex ?? -1;
      final lastRecentIndex = recentRegistry?.lastTransactionIndex ?? -1;
      Map<int, Transaction> actualTransactionChain = {};
      if (recentRegistry != null) {
        if (lastRecentIndex < lastOldIndex) {
          // добавляем в recentRegistry цепочку старых транзакций из oldRegistry
          oldRegistry = _localStorage.getRegistry(
            parentId: pItem.id,
            count: lastOldIndex - lastRecentIndex,
          );
          actualTransactionChain = oldRegistry?.transactions ?? {};
        }
      } else if (oldRegistry != null) {
        // старый реестр наиболее актуален
        recentRegistry = oldRegistry.copyWith();
      } else {
        // создаем новый реестр
        // Строк реестра локально нет. Контейнер уже знает свой реестр
        // (приехал с удалённого) - берём его id: новым реестром молча
        // создали бы вторую цепочку, и другие устройства перестали бы
        // видеть транзакции этого. Новому контейнеру - новый реестр.
        recentRegistry = _knownRegistryOf(pItem) ?? Registry(parentId: pItem.id);
        if (pItem is User) pItem.registryId = recentRegistry.id!;
        if (pItem is Domain) pItem.registryId = recentRegistry.id!;
      }
      recentRegistry.transactions.addAll(actualTransactionChain);
      recentRegistry.addNewTransaction(
        Transaction.next(
          recentRegistry.lastTransaction,
          originatorId,
          '\$session - \$app - \$device',
          'creation',
          pItemItems.keys.toList(),
          'path',
        ),
      );
      registries[recentRegistry.id!] = recentRegistry;
    }
    return registries;
  }

  // Пробуем смешать данные, если не получили неразрешимой коллизии, то возвращаем изменения, предназначенные для
  // сохранения в ЛХ и УХ.
  // Если получается коллизия, то кидаем исключение.
  // Основные правила ребейза:
  // 1. Если объект новый, то просто сохраняем его в ЛХ и УХ.
  // 2. Если объект изменен (есть и в ЛХ и в УХ), то сравниваем по полям объекта.
  // 3. Чтобы понять, какие поля мы изменили, сравниваем каждое поле с таким же объектом из oldItems.
  // 4. Если поле не менялось, то берем новое значение из объекта из remoteItems.
  // 5. Если поле изменилось, смотрим, изменилось ли оно в УХ, если нет, то берем новое значение из объекта из localItems,
  //    если да, то мы обнаружили конфликт, накапливаем их и кидаем исключение.
  // 6. Для списков также смотрим старое значение, если мы не трогали список, то берем его из remoteItems.
  // 7. Если мы трогали список, то сравниваем его со списком из remoteItems. Если список изменился,
  //    сравниваем элементы списка. Если он только расширился, то спокойно мержим список.
  //    todo: если мы изменили элемент, как понять, с каким элементом из remoteItems его нужно сравниваеть?
  // 8. Для словарей проверяем по ключам на предмет расширения, мержим расширения.
  // 9. Если значения по одинаковым ключам изменились, рекурсивно ребейзим то, что внутри значения то вышеописанным правилам.
  (Map<String, Model>, Map<String, Model>, bool) _rebaseTransaction(
    Map<String, Model> localItems,
    Map<String, Model> remoteItems,
    Map<String, Model> oldItems,
  ) {
    var localModels = <String, Model>{};
    var remoteModels = <String, Model>{};
    var conflicts = <String>{};
    var insolubleConflicts = <String>[];
    for (final modelId in localItems.keys) {
      if (remoteItems.containsKey(modelId)) {
        conflicts.add(modelId);
      } else {
        remoteModels[modelId] = localItems[modelId]!;
      }
    }
    for (final modelId in remoteItems.keys) {
      if (localItems.containsKey(modelId)) {
        conflicts.add(modelId);
      } else {
        localModels[modelId] = remoteItems[modelId]!;
      }
    }
    for (final modelId in conflicts) {
      final localModel = localItems[modelId]!;
      final remoteModel = remoteItems[modelId]!;
      final oldModel = oldItems[modelId];
      if (localModel != remoteModel) {
        final rebasedModel = _rebaseModel(localModel, remoteModel, oldModel);
        if (rebasedModel == null) {
          insolubleConflicts.add(modelId);
          continue;
        }
        localModels[modelId] = rebasedModel;
        remoteModels[modelId] = rebasedModel;
      } else {
        localModels[modelId] = localModel;
        remoteModels[modelId] = remoteModel;
      }
    }
    if (insolubleConflicts.isEmpty) {
      return (localModels, remoteModels, false);
    } else {
      return (
        Map.fromEntries(
          localItems.entries.where((e) => insolubleConflicts.contains(e.key)),
        ),
        Map.fromEntries(
          remoteItems.entries.where((e) => insolubleConflicts.contains(e.key)),
        ),
        true,
      );
    }
  }

  Model? _rebaseModel(Model localModel, Model remoteModel, Model? oldModel) {
    if (localModel == remoteModel) return localModel;
    final oldMap = oldModel?.toJson() ?? {};
    final localMap = localModel.toJson();
    var remoteMap = remoteModel.toJson();
    final fields = <String>{...localMap.keys, ...remoteMap.keys};
    for (final field in fields) {
      if (oldMap.containsKey(field) && oldMap[field] == localMap[field]) {
        // поле не изменилось
        continue;
      }
      if (remoteMap.containsKey(field)) {
        if (localMap.containsKey(field)) {
          // поле изменилось в обоих местах
          if (remoteMap[field] != localMap[field]) {
            if (oldMap.containsKey(field) &&
                remoteMap[field] == oldMap[field]) {
              // Remote не менял поле - берем локальное значение.
              remoteMap[field] = localMap[field];
              continue;
            }
            // нужно решить конфликт
            if (remoteMap[field] is Map) {
              remoteMap[field] = _rebaseMap(
                remoteMap[field],
                localMap[field],
                oldMap[field] is Map ? oldMap[field] as Map : null,
              );
            } else if (remoteMap[field] is List) {
              remoteMap[field] = {
                ...remoteMap[field],
                ...(localMap[field] as List),
              }.toList();
            } else {
              // в остальных случаях нужно спросить пользователя
              // todo: пока берем удаленную версию, локальные изменения теряем
              return null;
            }
          }
        }
      } else {
        remoteMap[field] = localMap[field];
      }
    }
    return FirebaseStorage().models[remoteModel.type]!(remoteMap);
  }

  Map<String, dynamic>? _rebaseMap(
    Map<String, dynamic> remoteMap,
    Map<String, dynamic> localMap, [
    Map? oldMap,
  ]) {
    final keys = <String>{...remoteMap.keys, ...localMap.keys};
    for (final key in keys) {
      if (remoteMap.containsKey(key) && localMap.containsKey(key)) {
        if (remoteMap[key] is Map && localMap[key] is Map) {
          final oldVal = oldMap?[key];
          final rebasedMap = _rebaseMap(
            remoteMap[key],
            localMap[key],
            oldVal is Map ? oldVal : null,
          );
          if (rebasedMap == null) return null;
          remoteMap[key] = rebasedMap;
        } else if (remoteMap[key] is List && localMap[key] is List) {
          remoteMap[key] = {
            ...remoteMap[key],
            ...(localMap[key] as List),
          }.toList();
        } else {
          if (remoteMap[key] != localMap[key]) {
            // нужно решить конфликт
            if (oldMap != null &&
                oldMap.containsKey(key) &&
                remoteMap[key] == oldMap[key]) {
              // remote не менял значение (совпадает со старым) - берем локальное
              remoteMap[key] = localMap[key];
              continue;
            }
            // todo: пока берем удаленную версию, локальные изменения теряем
            return null;
          }
        }
      } else if (localMap.containsKey(key)) {
        remoteMap[key] = localMap[key];
      }
    }
    return remoteMap;
  }

  void _rollbackLastTransaction(
    Map<String, dynamic> oldItems,
    Map<String, Registry> registries,
  ) {
    // Что такое последняя транзакция?
    // Работа репозитория устроена так, что поступающие изменения сразу сохраняются в локальное хранилище.
    // При этом репозиторий накапливает эти изменения за некоторый период времени, зависящий от действий пользователя,
    // группирует эти изменения в пачки, после чего пытается выгрузить их в удаленный репозиторий в виде транзакции.
    // Эта транзакция может оказаться неудачной, и подлежащей пересборке. В таком случае, нужно будет откатить всю эту пачку.
    // Соответственно, откат транзакции означает - откат пачки изменений, накопленной между синхронизациями.
    // Соответственно, в локальном репозитории история изменений также должна храниться в виде транзакций,
    // разделенных событиями синхронизации.
    // При этом, в репозитории есть также методы, выполняющие синхронизацию мгновенно.
    // Получается, что в локальном репозитории накапливается цепочка/очередь из транзакций.
    // Откатывать мы хотим её голову. Новые транзакции поступают в хвост.
    _localStorage.storeItems(oldItems);
    registries.values.forEach((e) => e.removeLastTransaction());
  }

  // Подключенные удаленные хранилища (только для чтения извне; запись через
  // addConnectedStorage - при подключении хранилища на лету).
  Map<String, RemoteStorage> get connectedStorages => _remoteStorages;

  // Доступ к локальному хранилищу для настройки-сервисов (правила уведомлений
  // и другие локальные настройки). Общий контракт Repository остается прежним.
  LocalStorage get localStorage => _localStorage;

  // Регистрация уже подключенного хранилища (например, при принятии приглашения
  // в домен, когда хранилище подключается на лету).
  void addConnectedStorage(String storageKey, RemoteStorage storage) {
    _remoteStorages[storageKey] = storage;
  }

  Future<void> initRemoteStorages() async {
    for (var storage
        in me.settings.getDeep('remote_storages', defaultValue: {}).entries) {
      final connectKey = storage.key as String;
      // Ключ подключения: тип («домашний» слот) или «тип@инстанс» (второй
      // инстанс по QR, шаг 11 ред. 2) - фабрика ищется по типу до
      // разделителя.
      final typeKey =
          connectKey.contains('@') ? connectKey.split('@').first : connectKey;
      final storageFactory = knownRemoteStorages[typeKey];
      if (storageFactory == null) {
        print('Unknown remote storage $connectKey is skipped');
        continue;
      }
      // Второй инстанс без сохранённых параметров подключения не
      // инициализируется: без params транспорт молча ушёл бы в дефолтное
      // приложение (не на тот сервер). Повторное подключение - по QR.
      final savedParams =
          me.settings.getDeep('remote_storages.$connectKey.params');
      if (connectKey.contains('@') && savedParams is! Map) {
        print(
          'Remote storage $connectKey has no saved connection params - skipped, connect again by QR',
        );
        continue;
      }
      // Отключенное пользователем хранилище (enabled == false) не
      // подключается вообще: приложение работает с ним только локально,
      // креды записи не затрагиваются.
      if (!isRemoteStorageEnabled(me.settings, storage.key as String)) {
        print('Remote storage ${storage.key} is disabled - skipped');
        continue;
      }
      // Заменяемый инстанс освобождаем сразу: его подписки (.info/connected,
      // соединение) живут до ближайшего цикла синка (_watchConnections
      // removeWhere) - при повторном входе без перезапуска инстансы
      // накапливались. dispose идемпотентен (removeWhere может освободить
      // повторно - безвредно).
      final previous = _remoteStorages[storage.key];
      if (previous != null) {
        _connectionSubscriptions.remove(previous)?.cancel();
        previous.dispose();
      }
      _remoteStorages[storage.key] = storageFactory();
    }
    // Обход по копии: неконфигурированное хранилище выбрасывается из сессии
    // в ходе итерации (мутация map во время обхода запрещена).
    for (var storage in _remoteStorages.entries.toList()) {
      final connectKey = storage.key;
      var instanceFieldName = 'remote_storages.$connectKey.instance';
      String? instance = me.settings.getDeep(instanceFieldName);
      if (instance != null) {
        final anonKey = me.settings.getDeep(
          'remote_storages.$connectKey.anon_key',
        );
        final params = me.settings.getDeep('remote_storages.$connectKey.params');
        try {
          if (!await storage.value.init(
            instance,
            anonKey: anonKey,
            // Второй инстанс («тип@инстанс») восстанавливается с параметрами
            // из QR (сохранены при подключении) и именованным приложением.
            params: params is Map
                ? Map<String, String>.from(params.map(
                    (key, value) => MapEntry(key.toString(), value?.toString() ?? ''),
                  ))
                : null,
            appName: connectKey.contains('@') ? connectKey : null,
          )) {
            // Неконфигурированное хранилище (нет dart-define/ключа) не
            // остается в сессии - как после tryLogin: недоступно в этой
            // сборке (см. RemoteStorage.initUnconfigured), авторизация и
            // синк через него не идут.
            if (storage.value.initUnconfigured) {
              print(
                'Remote storage ${storage.key} is not configured in this build - skipped',
              );
              _remoteStorages.remove(storage.key);
              storage.value.dispose();
            }
          }
        } catch (e) {
          print('Remote storage ${storage.key} init failed: $e');
        }
      } else {
        print(
          'No parameter $instanceFieldName is specified for ${storage.key}',
        );
      }
    }
    // Событие соединения нужно раньше первого цикла синхронизации: запись,
    // отложенная офлайн, будится именно им.
    _watchConnections();
  }

  Future<void> authRemoteStorages() async {
    _authInFlight++;
    try {
      for (var storage in _remoteStorages.entries) {
        var passwordFieldName =
            'remote_storages.${storage.key}.hashed_password';
        String? password = me.secrets.getDeep(passwordFieldName);
        if (password != null) {
          await _authenticateStorage(storage.key, storage.value, password);
        } else {
          print(
            'No parameter $passwordFieldName is specified for ${storage.key}',
          );
        }
      }
    } finally {
      _authInFlight--;
    }
    // Подписки реестров ставятся только под готовым аккаунтом (доступ к
    // реестрам анонимам закрыт) - поэтому здесь, после авторизации, а не
    // при подключении хранилищ.
    await updateRegistryWatches();
    // Пока пользователя не было, SDK мог закрыть соединение за простой
    // (connection_idle) - событие .info/connected после такого закрытия
    // само не придёт, и синк остался бы в offline до перезапуска. Кик
    // (goOnline + проба в транспорте) будит соединение; сверка и синк -
    // wakeRemoteStorages.
    wakeRemoteStorages();
  }


  // # Подключение хранилища по QR (storageJoin, шаг 11 ред. 2, PR 3).
  //
  // Пайплайн [connectStorage]: подтверждение -> init -> аккаунт -> настройка
  // и пароль в per-user боксы -> подписка на соединение -> авторизация ->
  // подписки реестров. Fail-closed (K7): без явного подтверждения ни одного
  // вызова транспорта нет и ничего не персистится.
  //
  // Перемещение СВОЕГО домена в подключенное хранилище - [moveDomainToStorage]:
  // запись карты User.domainStorages (маршрутизация #184) + перезапуск
  // подписок и сверка; реестра домена на новом хранилище нет - сверка
  // сбрасывает локальную цепочку и ставит кластер в очередь, ближайший цикл
  // строит genesis там ([_reconcileRegistries]). Данные на старом хранилище
  // не вычищаются (дизайн 2.4: уезжают правки с реестром домена; прежняя
  // копия дормантна, R2) и ниоткуда не докачиваются: кластер уже локален
  // (local-first), перенос - это запись кластера на новое хранилище.

  /// Ключ подключения второго инстанса: «тип@инстанс» (K2 дизайна).
  static String connectKeyOf(String storageType, String instance) =>
      '$storageType@$instance';

  /// Подключить второй инстанс («тип@инстанс») по офферу из QR storageJoin.
  /// [onConfirm] обязателен: instance/params из QR могут указывать на
  /// враждебный сервер, куда уедет производный от секрета пароль. По
  /// умолчанию (null/false) подключение отклоняется.
  ///
  /// Отказы ДО подтверждения - бесплатны (ни одного сетевого вызова);
  /// после подтверждения [secret] пуст - отказ (пароль из пустого секрета
  /// не выводится, K6; UI просит ввести секрет). Известный ключ с другими
  /// instance/params и тот же endpoint в другом слоте - отказ (переподключение
  /// не перетирает существующие креды).
  Future<bool> connectStorage(
    StorageOffer offer, {
    required String secret,
    Future<bool> Function(StorageOffer offer)? onConfirm,
  }) async {
    if (myId == null) {
      print('Storage connect: no session - rejected');
      return false;
    }
    final connectKey = offer.connectKey;
    final storageFactory = knownRemoteStorages[offer.storageType];
    if (storageFactory == null ||
        !isSafeRemotePathId(offer.storageType) ||
        !isSafeRemotePathId(offer.instance)) {
      print('Storage connect: unknown storage type in offer - rejected');
      return false;
    }
    // Известный ключ подключения с другими instance/params - отказ (K6):
    // подмена параметров по тому же адресу - способ увести запись на чужой
    // сервер, повторное сканирование того же оффера - no-op.
    final existing = me.settings.getDeep('remote_storages.$connectKey');
    if (existing is Map) {
      final same = existing['instance'] == offer.instance &&
          _sameConnectParams(existing['params'], offer.params);
      if (!same) {
        print(
          'Storage connect: $connectKey is already known with different params - rejected',
        );
        return false;
      }
    }
    // Тот же endpoint в другом слоте этого типа («дом» или второй инстанс):
    // аккаунт Auth один на проект, двух производных паролей он не терпит.
    final remoteStorages = me.settings.getDeep('remote_storages', defaultValue: {});
    if (remoteStorages is Map) {
      for (final entry in remoteStorages.entries) {
        final key = entry.key.toString();
        if (key == connectKey) continue;
        final sameType =
            key == offer.storageType || key.startsWith('${offer.storageType}@');
        if (sameType &&
            entry.value is Map &&
            (entry.value as Map)['instance'] == offer.instance) {
          print(
            'Storage connect: instance ${offer.instance} is already connected as $key - rejected',
          );
          return false;
        }
      }
    }
    // Явное подтверждение пользователя (fail-closed по умолчанию).
    final confirmed = onConfirm != null && await onConfirm(offer);
    if (!confirmed) {
      print('Storage connect: declined by user - nothing changed');
      return false;
    }
    if (secret.isEmpty) {
      print('Storage connect: empty secret - cannot derive password');
      return false;
    }
    final storage = storageFactory() as RemoteStorage;
    if (!await storage.init(
      offer.instance,
      params: offer.params,
      appName: connectKey,
    )) {
      storage.dispose();
      print('Storage connect: init failed for $connectKey - rejected');
      return false;
    }
    // Пароль и креды - ДО создания учетки (self-heal офлайн-подключения,
    // как в createUserRemoteStorages: вернется сеть - authRemoteStorages
    // создаст учетку сохраненным паролем через _authenticateStorage).
    final password = deriveStoragePassword(
      secret,
      '$connectKey${offer.instance}${offer.params['databaseURL'] ?? ''}',
    );
    await _persistConnectedStorage(connectKey, offer, password);
    // Аккаунт. Учетка уже есть с ДРУГИМ паролем - креды откатываются:
    // этим ключом подключение все равно не заработает. Сетевая ошибка -
    // креды остаются (self-heal выше), слот остается подключенным.
    var accountOwned = true;
    try {
      await storage.createUserAndAuth(me.id, password);
    } on UserAlreadyExistException {
      try {
        await storage.auth(me.id, password);
        print(
          'Storage connect: account ${me.id} already exists in $connectKey - signed in',
        );
      } catch (authError) {
        accountOwned = false;
        print(
          'Storage connect: account ${me.id} exists in $connectKey with another password ($authError) - rollback',
        );
      }
    } catch (e) {
      print(
        'Storage connect: account creation for $connectKey deferred ($e) - persisted password waits for the network',
      );
    }
    if (!accountOwned) {
      await _forgetConnectedStorage(connectKey);
      storage.dispose();
      return false;
    }
    if (!await storage.auth(me.id, password)) {
      print(
        'Storage connect: sign-in to $connectKey deferred - the connection event will retry',
      );
    }
    addConnectedStorage(connectKey, storage);
    // Подписка на соединение в момент подключения (раньше подписка
    // ставилась только ближайшим циклом синка - ред. 2, п. 8.5).
    _watchConnections();
    await updateRegistryWatches();
    wakeRemoteStorages();
    return true;
  }

  /// Повторное сканирование уже подключенного оффера - без диалога (2.5):
  /// хранилище подключено с теми же instance/params.
  bool isStorageConnected(StorageOffer offer) {
    final existing = me.settings.getDeep('remote_storages.${offer.connectKey}');
    return existing is Map &&
        existing['instance'] == offer.instance &&
        _sameConnectParams(existing['params'], offer.params) &&
        _storageByKey(offer.connectKey) != null;
  }

  /// Совпадают ли сохраненные и предложенные параметры подключения.
  bool _sameConnectParams(dynamic stored, Map<String, String> offered) {
    if (stored is! Map) return offered.isEmpty;
    if (stored.length != offered.length) return false;
    for (final entry in offered.entries) {
      if (stored[entry.key]?.toString() != entry.value) return false;
    }
    return true;
  }

  /// Настройки и пароль подключенного хранилища - в модель И в per-user
  /// боксы (settings/secrets модели не синхронизируются: без боксов
  /// подключение терялось после перезапуска, п. 8.4).
  Future<void> _persistConnectedStorage(
    String connectKey,
    StorageOffer offer,
    String password,
  ) async {
    final entry = {
      'instance': offer.instance,
      if (offer.params.isNotEmpty) 'params': Map<String, String>.of(offer.params),
    };
    me.settings.setDeep('remote_storages.$connectKey', entry);
    me.secrets.setDeep('remote_storages.$connectKey.hashed_password', password);
    final localSettings = _localStorage.getUserSettings(me.id) ?? me.settings;
    localSettings.setDeep('remote_storages.$connectKey', Map<String, dynamic>.of(entry));
    await _localStorage.setUserSettings(me.id, localSettings);
    final localSecrets = _localStorage.getUserSecrets(me.id) ?? me.secrets;
    localSecrets.setDeep('remote_storages.$connectKey.hashed_password', password);
    await _localStorage.setUserSecrets(me.id, localSecrets);
  }

  /// Откат кред неудавшегося подключения (учетка на сервере с другим
  /// паролем): настройки и пароль из модели и per-user боксов.
  Future<void> _forgetConnectedStorage(String connectKey) async {
    final storages = me.settings.getDeep('remote_storages');
    if (storages is Map) storages.remove(connectKey);
    final secrets = me.secrets.getDeep('remote_storages');
    if (secrets is Map) secrets.remove(connectKey);
    final localSettings = _localStorage.getUserSettings(me.id);
    if (localSettings != null) {
      final storages = localSettings.getDeep('remote_storages');
      if (storages is Map) storages.remove(connectKey);
      await _localStorage.setUserSettings(me.id, localSettings);
    }
    final localSecrets = _localStorage.getUserSecrets(me.id);
    if (localSecrets != null) {
      final secrets = localSecrets.getDeep('remote_storages');
      if (secrets is Map) secrets.remove(connectKey);
      await _localStorage.setUserSecrets(me.id, localSecrets);
    }
  }

  /// Переподключить СВОЙ домен к хранилищу [address] (ключ подключения из
  /// [StorageOffer.connectKey] или тип «дома»). Запись карты пишет
  /// владелец (участник домена чужую карту не переписывает); хранилище
  /// обязано быть подключено ([connectStorage]). Реестр домена и подписки
  /// перезапускаются, ближайший цикл синка строит genesis на новом
  /// хранилище - кластер переезжает ([_reconcileRegistries]).
  Future<bool> moveDomainToStorage(Domain domain, String address) async {
    final me = this.me;
    if (domain.originatorId != me.id) {
      print(
        'Domain move refused: ${domain.id} is not owned by ${me.id} (originator ${domain.originatorId})',
      );
      return false;
    }
    if (!me.domainsIds.contains(domain.id)) {
      print('Domain move refused: ${domain.id} is not in my domains');
      return false;
    }
    if (_storageByKey(address) == null) {
      print('Domain move refused: $address is not connected');
      return false;
    }
    // Карта мутируется у me, как в createMutualDomain/acceptDomainInvitation:
    // адрес уезжает с записью пользователя через домашнее хранилище.
    me.domainStorages[domain.id] = address;
    await saveModel(me);
    // Подписки реестров маршрутизируются по карте - пересобрать сразу
    // (реестр домена теперь читается с нового хранилища).
    await updateRegistryWatches();
    wakeRemoteStorages();
    return true;
  }

  /// Авторизация в хранилище с самовосстановлением офлайн-первого логина.
  Future<void> _authenticateStorage(
    String storageKey,
    RemoteStorage storage,
    String password,
  ) async {
    try {
      await storage.auth(me.id, password);
    } on InvalidCredentialException {
      // Транспорт ответил типизированно: несуществующий аккаунт или неверный
      // пароль. Для офлайн-первого логина это «учетки еще нет».
      await _createAccountLate(storageKey, storage, password);
    } catch (e) {
      final message = e.toString();
      // Учетка не создалась при офлайн-первом логине (см.
      // createUserRemoteStorages: пароль персистится до создания) -
      // создаем ее сейчас тем же паролем. При включенной защите от
      // перечисления email (дефолт новых проектов) Firebase отвечает на
      // несуществующий аккаунт invalid-credential, а не user-not-found -
      // по одной только user-not-found ветка не срабатывала никогда, и
      // пользователь, созданный без сети, оставался навсегда локальным
      // (prod: A15). Строковая проверка - для транспортов без типизированных
      // исключений.
      if (message.contains('user-not-found') ||
          message.contains('invalid-credential')) {
        await _createAccountLate(storageKey, storage, password);
      } else {
        print('Remote storage $storageKey auth failed: $e');
      }
    }
  }

  /// Поздняя регистрация учетки тем же сохранённым паролем (первый логин
  /// был офлайн) и повторная постановка модели пользователя в очередь.
  Future<void> _createAccountLate(
    String storageKey,
    RemoteStorage storage,
    String password,
  ) async {
    try {
      final created = await storage.createUserAndAuth(me.id, password);
      if (created) {
        // Учетка создана с опозданием (первый логин был офлайн). Модель
        // пользователя к этому моменту уже «подтверждена» локально:
        // офлайн-запись ушла в кэш Firebase SDK и больше не повторится,
        // хотя до сервера не дошла. Пересохраняем пользователя - новая
        // транзакция уйдет обычным синком (prod: A15, 15.12.2026 -
        // аккаунт и push-токен в remote были, модели пользователя нет).
        try {
          await saveModel(me);
        } catch (saveError) {
          print(
            'Remote storage $storageKey: account created late, but re-queueing the user model failed: $saveError',
          );
        }
      }
    } on UserAlreadyExistException {
      // Учетка уже есть - но это два разных случая с одним исходом createUser
      // (диагностика F1, issue #190):
      // - гонка логина: параллельный путь логина (createUserRemoteStorages)
      //   создал учетку ТЕМ ЖЕ паролем, а наш auth поймал invalid-credential
      //   в момент, когда создание еще не завершилось (Firebase с защитой от
      //   перечисления email отвечает invalid-credential и на несуществующий
      //   аккаунт). Повторный auth проходит - гасим гонку тихо, без
      //   тревожного текста (прежний print «already exists with another
      //   password» вводил триаж в заблуждение: пароль совпадал).
      // - реальный mismatch: учетка под другим паролем - повторный auth
      //   снова падает. Формулировка не-тревожная, с идентификаторами
      //   (uid и ключ хранилища; секреты не печатаются).
      try {
        await storage.auth(me.id, password);
        print(
          'Remote storage $storageKey: account ${me.id} already exists (created by the parallel login) - signed in',
        );
      } catch (retryError) {
        print(
          'Remote storage $storageKey: account ${me.id} already exists, but sign-in failed ($retryError) - '
          'the stored password may differ; nothing was changed',
        );
      }
    } catch (createError) {
      print(
        'Remote storage $storageKey create user failed: $createError',
      );
    }
  }

  // # Соединение с удаленными хранилищами.
  //
  // Таймер синхронизации одноразовый: после неудачного цикла (нет сети,
  // нет аккаунта) очередь сама себя не отправит. Транспорт сообщает о
  // состоянии соединения ([RemoteStorage.connection]); по возврату сети
  // репозиторий повторяет отложенную авторизацию (первый логин офлайн:
  // createUserAndAuth упал, пароль уже сохранен), обновляет подписки
  // реестров, запрашивает сверку реестров и будит синхронизацию.
  //
  // Событие соединения не придёт само, если SDK закрыл соединение за
  // простой (connection_idle): goOnline() такой interrupt не снимает.
  // Соединение в этом случае будит кик - goOnline + проба-чтение
  // .info/connected в транспорте (см. FirebaseStorage.goOnline), который
  // вызывают wakeRemoteStorages (логин, системные сигналы) и офлайн-ретрай.

  final _connectionSubscriptions = <RemoteStorage, StreamSubscription<bool>>{};

  /// Подписки на состояние соединения подключенных хранилищ.
  void _watchConnections() {
    for (final storage in _remoteStorages.values) {
      _connectionSubscriptions.putIfAbsent(
        storage,
        () => storage.connection.listen(
          _onRemoteConnected,
          onError: (Object error) => print('Connection stream of ${storage.runtimeType} failed: $error'),
        ),
      );
    }
    // Хранилища, убранные из подключенных (tryLogin пересобирает список),
    // больше не слушаем и освобождаем.
    _connectionSubscriptions.removeWhere((storage, subscription) {
      if (_remoteStorages.containsValue(storage)) return false;
      subscription.cancel();
      storage.dispose();
      return true;
    });
  }

  bool _reconnectInProgress = false;
  bool _reconnectRequested = false;

  // Счётчик идущих авторизаций хранилищ (authRemoteStorages).
  int _authInFlight = 0;

  /// Слушатели «хранилища снова готовы» - вызываются после повторной
  /// авторизации при возврате сети. Пуш-сервис повторяет инициализацию
  /// провайдеров: при офлайн-логине токен получить не удалось.
  final _remoteReadyListeners = <void Function()>[];

  void addOnRemoteReadyListener(void Function() listener) {
    if (!_remoteReadyListeners.contains(listener)) _remoteReadyListeners.add(listener);
  }

  void removeOnRemoteReadyListener(void Function() listener) {
    _remoteReadyListeners.remove(listener);
  }

  /// Соединение с хранилищем восстановилось: доводим до конца то, что
  /// требовало сети, и будим синхронизацию (пятисекундный дебаунс таймера
  /// гасит хлопья соединения; событие, пришедшее во время обработки,
  /// коалесцируется в ещё один проход).
  Future<void> _onRemoteConnected(bool connected) async {
    // Зомби-репозиторий: reconnect-событие после выхода не реавторизует
    // прежнего пользователя (см. комментарий у [_loggedOut]).
    if (!connected || _loggedOut || myId == null) return;
    if (_reconnectInProgress) {
      _reconnectRequested = true;
      return;
    }
    _reconnectInProgress = true;
    try {
      do {
        _reconnectRequested = false;
        // Пока идёт штатная авторизация (authRemoteStorages при старте и
        // после входа), повторный вход не запускаем - она завершится сама.
        if (_authInFlight == 0) await _authenticatePendingStorages();
        // Замок схемы: маркеры перечитываются по событию соединения;
        // попытка постановки маркера тоже разрешается заново (до
        // реконнекта - не повторять).
        _schemaMarkerAttempted.clear();
        _invalidateSchemaStates();
        await _refreshSchemaStates();
        await updateRegistryWatches();
        requestRegistryReconcile();
        // SDK подтвердил соединение - не наследуем офлайн-бэкофф (20-60 с)
        // в отсчёте дебаунса: после реконнекта цикл нужен быстро (5 с -
        // обычный дебаунс), иначе доставка офлайн-правок тянется минуты
        // (шаг 14, фон-раунд Android: +73/+77 с из-за унаследованного капа).
        postponeSync(5);
        for (final listener in _remoteReadyListeners.toList()) {
          listener();
        }
      } while (_reconnectRequested);
    } catch (error) {
      print('Reconnect handling failed: $error');
    } finally {
      _reconnectInProgress = false;
    }
  }

  // Повторяем авторизацию только в хранилищах, которые сами сообщили, что
  // пользователь в них не авторизован (и пароль известен). Транспортные моки
  // по умолчанию «авторизованы» и сюда не попадают.
  Future<void> _authenticatePendingStorages() async {
    for (var storage in _remoteStorages.entries) {
      if (storage.value.isAuthenticated) {
        // Сессия транспорта персистентна и может остаться от предыдущего
        // пользователя устройства (logout не рвал её: Firebase Auth живет
        // в приложении глобально). Личность сверяем: чужую переавторизуем,
        // иначе поздняя регистрация офлайн-учетки пропускается и синк пишет
        // под чужой сессией - правила «User пишет только владелец» отвергают
        // батч (prod: POCO/P20/A15 17.12.2026, сценарий C). null - транспорт
        // личность не отслеживает (моки), считаем совпадающей.
        final login = storage.value.authLogin;
        if (login == null || login == myId) continue;
      }
      String? password = me.secrets.getDeep('remote_storages.${storage.key}.hashed_password');
      if (password == null) continue;
      await _authenticateStorage(storage.key, storage.value, password);
    }
  }

  // # Сверка локальных и удаленных реестров.
  //
  // Локальный реестр «впереди» удаленного или удаленного нет - локальная
  // копия подтверждена без ответа сервера (офлайн-запись когда-то ушла в кэш
  // SDK): следующие транзакции строились поверх несуществующей на сервере
  // головы и отвергались правилами append-only, а модели, не попавшие в
  // очередь после перезапуска, не отправлялись вообще. Лечится сбросом
  // локальной копии на голову сервера и повторной постановкой кластера
  // (контейнер и все его модели) в очередь: обычный синк строит транзакции
  // уже от реальной головы.

  bool _reconcilePending = false;

  /// Запросить сверку в следующем цикле синхронизации (после логина,
  /// поздней регистрации аккаунта, возврата сети).
  void requestRegistryReconcile() {
    _reconcilePending = true;
  }

  @visibleForTesting
  bool get reconcilePendingForTest => _reconcilePending;

  /// Готовые к работе хранилища (соединение + авторизация), дедуп по
  /// инстансу: в подключенных бывают две записи на один инстанс.
  Iterable<RemoteStorage> get _readyStorages =>
      _remoteStorages.values.toSet().where((storage) => storage.isReady);

  /// Все хранилища готовы. После разделения чтения и подписок по хранилищам
  /// остаётся только предохранителем сверки реестров: она обязана отличать
  /// «реестра нет» от «читать не удалось», частичная готовность дала бы
  /// ложные «реестра нет» и деструктивные сбросы локальных реестров.
  bool get _storagesReady => _remoteStorages.isNotEmpty && _remoteStorages.values.every((storage) => storage.isReady);

  /// Реестры, которые последняя сверка (`_reconcileRegistries`) признала
  /// отсутствующими на сервере: их id не переиспользуется до следующей
  /// сверки - контейнер получает новый реестр, как и до защиты от развилок.
  /// Локально два состояния неотличимы (строк реестра нет): реестр ещё не
  /// приехал с сервера - или сверка его только что сбросила.
  final Set<String> _registriesMissingOnServer = <String>{};

  /// Сверка реестров своего пользователя и его доменов. Работает только с
  /// хранилищами, различающими «реестра нет» и «чтение не удалось»
  /// ([RemoteStorage.canReadRegistries]): реагировать на ошибку чтения как
  /// на «удаленного нет» значило бы сбросить исправный локальный реестр.
  /// Неготовность транспорта отменяет сверку целиком (исключение
  /// пробрасывается, [_reconcilePending] живёт до успешной сверки); прочая
  /// ошибка по одному реестру - skip контейнера, остальные сверяются.
  ///
  /// Диагностика прод-сборки (POCO и A15): после офлайн-логина домен живёт
  /// только в локальном хранилище - не в очереди (память процесса) и без
  /// реестра на сервере. Любая последующая запись пользователя отвергалась
  /// правилом domainsIds/$did (домен обязан быть в той же пачке) - вечный
  /// permission-denied. Поэтому PUT в очередь требуется и контейнерам,
  /// которые ни разу не были подтверждены синком.
  Future<void> _reconcileRegistries([int? runId]) async {
    // Отметки действуют одну сверку: каждая начинается с чистого листа.
    _registriesMissingOnServer.clear();
    final containers = <Model>[me];
    for (final domainId in me.domainsIds) {
      final domain = _localStorage.getItem(id: domainId);
      if (domain is Domain) containers.add(domain);
    }
    for (final container in containers) {
      try {
        // Строгое разрешение хранилища: пустой ключ - резолвер «дома»
        // (легаси - первое подключённое), непустой неподключённый - пропуск.
        // Чтение «не того» хранилища вернуло бы «реестра нет», и кластер
        // перезаписался бы в чужое.
        // Адрес домена карта пользователя задаёт раньше легаси-поля
        // (шаг 11 ред. 2); неподключённый адрес из карты - тоже skip.
        final storageKey = container is Domain
            ? (_domainStorageAddress(container.id) ?? container.storageKey)
            : container is User
                ? container.storageKey
                : '';
        final storage = storageKey.isEmpty ? homeStorage() : _storageByKey(storageKey);
        // Замок схемы: реестр залоченного (и не проверенного) хранилища не
        // сверяется - сброс локальной копии по «слишком новому» хранилищу
        // опирались бы на непрочитанную форму.
        if (storage == null ||
            !storage.canReadRegistries ||
            _isStorageSchemaPaused(storage)) {
          print('Registry reconcile of ${container.id} skipped: transport not ready for registry reads');
          continue;
        }
        // Локальные строки реестра - то, на чём _buildTransactions строит
        // транзакции; их id и есть рабочий реестр контейнера. Поле
        // registryId модели могло остаться от прошлой попытки.
        final local = _localStorage.getRegistry(parentId: container.id, count: 1);
        final localIndex = local?.lastTransactionIndex;
        final modelRegistryId = container is Domain
            ? container.registryId
            : container is User
                ? container.registryId
                : '';
        final reconcileId = local?.id ?? modelRegistryId;
        if (reconcileId.isEmpty) {
          // Контейнер ни разу не подтверждён синком (создан офлайн, аккаунт
          // появился позже; либо дожидается первого цикла - дубликаты в
          // очереди схлопываются в одну пачку по id).
          await _requeueCluster(container.id);
          continue;
        }
        final remote = await storage.readRegistry(reconcileId);
        // Зомби-цикл: сбрасывать локальные строки и ставить кластер в
        // очередь вправе только владеющий мьютексом цикл.
        if (runId != null && runId != _syncRunId) {
          print('Sync: stale cycle aborted during registry reconcile');
          return;
        }
        if (remote == null) {
          // Реестра на сервере нет: локальная голова (если есть)
          // «подтверждена» без ответа сервера. Сброс и новая genesis.
          print('Registry of ${container.id} is missing on the server (local ${localIndex ?? -1}): resetting and re-queueing the cluster');
          _registriesMissingOnServer.add(reconcileId);
          await _localStorage.replaceRegistry(parentId: container.id, registry: null);
          await _requeueCluster(container.id);
          continue;
        }
        // Принадлежность: чужой реестр (metadata.parentId другого контейнера
        // либо id не совпадает с локальными строками) не даёт права
        // сравнивать головы и тем более сбрасывать локальные строки.
        // Чинить поле registryId модели здесь нельзя без сохранения -
        // просто пропускаем: рабочий реестр у строк, батч получит id из них.
        if (remote.metadata.parentId != container.id ||
            (local != null && remote.id != local.id)) {
          print('Registry of ${container.id} mismatch: checked $reconcileId, local rows ${local?.id}, remote ${remote.id} (parent ${remote.metadata.parentId}) - skipped');
          continue;
        }
        if (remote.transactions.isEmpty) {
          // lastIdx на сервере есть, а транзакции не прочитались
          // (неконклюзивное чтение): голова неизвестна - и сброс, и
          // «принятие» опирались бы на выдуманную голову.
          print('Registry of ${container.id} has no readable transactions on the server - skipped');
          continue;
        }
        if (localIndex == null) {
          // Реестр известен только на сервере (например, вошли с другого
          // устройства, локальная копия ещё не приехала): принимаем его,
          // иначе первая запись создала бы второй реестр контейнера.
          await _localStorage.replaceRegistry(parentId: container.id, registry: remote);
          continue;
        }
        final remoteIndex = remote.lastTransactionIndex ?? -1;
        if (remoteIndex >= localIndex) continue;
        // Локальная копия впереди: новые транзакции строились бы поверх
        // несуществующей на сервере головы - сброс на голову сервера.
        print('Registry of ${container.id} is ahead of the server (local $localIndex, remote $remoteIndex): resetting and re-queueing the cluster');
        await _localStorage.replaceRegistry(parentId: container.id, registry: remote);
        await _requeueCluster(container.id);
      } on RemoteStorageUnavailable catch (error) {
        // Ошибка чтения = отмена сверки, не «реестра нет» (canReadRegistries):
        // пробрасываем - цикл повторит сверку после реконнекта/авторизации.
        print('Registry reconcile interrupted for ${container.id}: $error');
        rethrow;
      } catch (error) {
        print('Registry reconcile for ${container.id} skipped: $error');
      }
    }
  }

  /// Ставит в очередь контейнер и все его модели, достижимые из него по
  /// связям `children` (обе стороны связи пишутся вместе - linkTo/linkFrom).
  /// Полный обход хранилища не нужен: читаются только модели кластера,
  /// пакетно по индексу modelId. Модели, ожидающие удаления, не воскрешаются.
  Future<void> _requeueCluster(String containerId) async {
    final pendingDeletion = outgoingDeletes.whereType<Model>().map((model) => model.id).toSet();
    final visited = <String>{};
    var frontier = <String>[containerId];
    while (frontier.isNotEmpty) {
      final models = _localStorage.getItems<Model>(frontier);
      final next = <String>[];
      for (final model in models.values) {
        if (!visited.add(model.id)) continue;
        if (!pendingDeletion.contains(model.id)) await saveModel(model);
        for (final childId in model.children.keys) {
          if (!visited.contains(childId)) next.add(childId);
        }
        // Ссылки вне children (list-поля на другие модели): задачи в списке
        // задач не являются children - без обхода clusterLinkedIds они не
        // попадают в новую цепочку после сброса реестра.
        for (final linkedId in model.clusterLinkedIds) {
          if (linkedId.isNotEmpty && !visited.contains(linkedId)) {
            next.add(linkedId);
          }
        }
      }
      frontier = next;
    }
  }

  /// Пароль учетки хранилища: ЕДИНАЯ функция вывода с логином (dklen 32,
  /// шаг 11 ред. 2 K6). Соль включает идентификатор endpoint: у «дома» -
  /// '$storageKey$instance', у второго инстанса - ключ подключения, инстанс
  /// и databaseURL из QR (подделанный QR с домашним instance, но чужими
  /// params, не выводит пароль домашнего хранилища - пароли не совпадут).
  static String deriveStoragePassword(String secret, String salt) =>
      scrypt(utf8.encode(secret), utf8.encode(salt), dklen: 32).toString();

  Future<bool> createUserRemoteStorages(String? secret) async {
    if (myId == null) {
      throw Exception(
        'Cant create user for remote storages while local user not initialized',
      );
    }
    bool success = true;
    for (var storage in _remoteStorages.entries) {
      var passwordFieldName = 'remote_storages.${storage.key}.hashed_password';
      var instanceFieldName = 'remote_storages.${storage.key}.instance';
      String? password = me.secrets.getDeep(passwordFieldName);
      String? instance = me.settings.getDeep(instanceFieldName);
      if (password == null) {
        if (secret == null)
          throw Exception(
            'User secret for remote storage ${storage.key} is not specified',
          );
        String password = deriveStoragePassword(secret, '${storage.key}$instance');
        // Персистим выведенный пароль ДО создания учетки: если сеть недоступна
        // и createUserAndAuth упадет (офлайн-первый логин), пароль не потеряется -
        // на следующем старте authRemoteStorages аутентифицируется, а при
        // user-not-found / invalid-credential (несуществующий аккаунт) создаст
        // учетку тем же паролем (self-heal) и перешлет модель пользователя.
        // В той же сессии учетку создает повтор авторизации при возврате сети
        // (см. [_onRemoteConnected]).
        me.secrets.setDeep(passwordFieldName, password);
        final localSecrets = _localStorage.getUserSecrets(me.id) ?? me.secrets;
        localSecrets.setDeep(passwordFieldName, password);
        await _localStorage.setUserSecrets(me.id, localSecrets);
        // Сетевая ошибка регистрации больше не рвет настройку логина:
        // исключение глоталось выше, но оставляло пользователя без учетки
        // до перезапуска и без модели в очереди.
        success = await _createStorageAccount(storage.key, storage.value, password);
      } else {
        success = await _createStorageAccount(storage.key, storage.value, password) && success;
      }
    }
    // Модель пользователя - в очередь на синк (как после поздней
    // регистрации). set me пишет её только локально: до первого изменения
    // модели (правка профиля, linkTo) пользователь отсутствовал в remote -
    // контакты и домены не видели нового пользователя.
    await saveModel(me);
    // wakeRemoteStorages вместо голой сверки: она внутри + кик соединения
    // (SDK мог успеть закрыть его за простой между init и auth) и синк -
    // иначе очередь сама себя не отправит (таймер одноразовый, а событие
    // .info/connected после idle-закрытия не придёт).
    wakeRemoteStorages();
    return success;
  }

  Future<bool> _createStorageAccount(
    String storageKey,
    RemoteStorage storage,
    String password,
  ) async {
    try {
      await storage.createUserAndAuth(me.id, password);
      return true;
    } on UserAlreadyExistException {
      // Учетка уже есть с другим паролем (секрет не подошел) - пароль
      // молча не подменяем, предлагаем пользователю проверить секрет.
      print('Account already exists in remote storage $storageKey');
      return false;
    } on Exception catch (e) {
      print('User creation for storage $storageKey error: $e');
      return false;
    }
  }


  // Пароли, выведенные из введенного секрета при последнем tryLogin
  // (remote_storages.<storageKey>.hashed_password). Секрет не хранится в
  // модели (сериализация его не пишет), поэтому после логина
  // authRemoteStorages берет пароль отсюда - см. [asyncSetMe].
  final Map<String, String> derivedLoginPasswords = {};

  // # Пользовательские настройки хранилищ (local-first).
  //
  // Настройки и секреты каждого пользователя хранятся в локальном хранилище
  // отдельно (LocalPersistenceBox per-user) - данные разных пользователей не
  // смешиваются. На экране логина настройки подтягиваются из локального
  // хранилища по введенному ID еще до нажатия кнопки логина, и пользователь
  // может дополнить/поправить их (в т.ч. добавить свои креды удаленного
  // хранилища - но только из [knownRemoteStorages]).

  // Редактируемая копия настроек пользователя, вводящего ID на экране логина.
  // null - настройки для текущего ID еще не загружались.
  Map<String, dynamic>? _loginSettings;
  Map<String, dynamic>? _loginSecrets;
  String? _loginSettingsUserId;

  // Доступные для подключения типы удаленных хранилищ (для UI).
  List<String> get knownRemoteStorageTypes => knownRemoteStorages.keys.toList();

  // ### Каталог «домашних» хранилищ (шаг 40, v1 - пикер экрана входа).
  //
  // «Дом» = User.storageKey: хранилище, где живет кластер пользователя
  // (User-модель, ее реестр, личные модели, новые домены). Выбор «дома» -
  // на экранах входа; по умолчанию RTDB. Firestore в пикере не предлагается
  // (D9); Appwrite и Supabase показываются недействующими (D10): транспорты
  // доведены до контракта (#162), включение - отдельным шагом после строгих
  // правил и проверки доступности из РФ; пуши у не-RTDB «дома» выключены
  // (D11) - релей читает push_intents/push_tokens только RTDB.

  /// Тип «дома» по умолчанию (D1: дефолт - RTDB).
  static const defaultHomeStorageType = 'FirebaseRealtimeDatabase';

  /// Каталог пикера «дома», порядок = порядок показа.
  static const homeStorageCatalog = <HomeStorageInfo>[
    HomeStorageInfo(type: defaultHomeStorageType, offered: true, pushes: true),
    HomeStorageInfo(type: 'Appwrite', offered: false, pushes: false),
    HomeStorageInfo(type: 'Supabase', offered: false, pushes: false),
  ];

  /// Дефолтные инстансы offered-типов (прод-инстанс один на тип, D7).
  /// Публичные конфиги Appwrite/Supabase (endpoint/URL из dart-define)
  /// появят вместе с шагом их включения; ключи транспорты уже читают
  /// из окружения (APPWRITE_PROJECT_ID, SUPABASE_ANON_KEY).
  static const homeDefaultInstances = <String, String>{
    defaultHomeStorageType: 'closers-cd24f',
  };

  /// Строки каталога, предлагаемые в пикере: тип обязан быть известен
  /// сборке - репозитории с усеченным набором фабрик (тесты, харнесс)
  /// показывают усеченный каталог (как [knownRemoteStorageTypes]).
  List<HomeStorageInfo> get homeStorageChoices => [
        for (final info in homeStorageCatalog)
          if (knownRemoteStorages.containsKey(info.type)) info,
      ];

  /// Применить выбор «дома» к новому пользователю (экраны входа, D1-D2):
  /// [User.storageKey] указывает на «дом», в remote_storages остается
  /// только он - учетка создается и авторизуется только в «доме»
  /// ([createUserRemoteStorages], [tryLogin] обходят настройки).
  /// Инстанс - дефолтный (для не-дефолтных offered-типов появится вместе
  /// с шагом включения).
  static void applyHomeStorage(User user, String homeType) {
    assert(
      homeStorageCatalog.any((e) => e.type == homeType && e.offered),
      'Home storage $homeType is not offered',
    );
    user.storageKey = homeType;
    final defaultEntry =
        User.defaultSettings().getDeep('remote_storages.$homeType');
    user.settings.setDeep('remote_storages', <String, dynamic>{
      homeType: defaultEntry is Map
          ? Map<String, dynamic>.from(defaultEntry)
          : <String, dynamic>{},
    });
  }

  // # Слияние кластеров локального пользователя (шаг 52).
  //
  // Данные-операция: локальные кластеры прежнего пользователя устройства
  // (домены, списки задач и их модели - кластеры его User-модели)
  // перепривязываются к кластеру текущего ([me]):
  //  - домены добавляются в domainsIds текущего, списки задач - в children;
  //  - у доменов и списков родители (User) перестраиваются: ссылка на
  //    прежнего пользователя заменяется ссылкой на текущего. Это
  //    обязательно для правил RTDB: parents/$pid требует родителя в той же
  //    пачке с обратной ссылкой, а модель прежнего пользователя в пачку
  //    попасть не может - User-модель пишет только владелец (и для ни разу
  //    не синхронизированного прежнего её на сервере вовсе нет);
  //  - ссылки на прежнего пользователя ВНУТРИ сливаемых кластеров
  //    перепривязываются на текущего ([Model.rebindUserRefs]): участие в
  //    домене (иначе в нём остаётся участник-фантом прежнего id, а вошедший
  //    не попадает в participantsIds), автор домена, а у задач и событий
  //    «+» - автор, исполнитель и участники. Иначе задача, назначенная
  //    временному («Попробовать» → назначил себе → вошёл существующим),
  //    остаётся «чужой» для вошедшего: личный день её прячет
  //    (user-scenario #190);
  //  - кластер, сливавшийся версией кода без перепривязки (уже у текущего,
  //    а ссылки в нём прежние), дозавязывается повторным вызовом;
  //  - карта домен->хранилище (шаг 11 ред. 2) перерегистрируется через
  //    [updateRegistryWatches]: подписка берет storageKey каждой модели
  //    заново;
  //  - requeue + синк: пачка [кластеры..., перепривязанные дела...,
  //    текущий] уходит одним батчем (кросс-ссылки правилами требуют одной
  //    пачки); сверка реестров подхватывает кластеры, ни разу не
  //    подтвержденные синком, и строит им genesis уже от текущего
  //    пользователя.
  // Какие модели - кластеры, где их держит пользователь и как модель
  // перепривязывает ссылки на пользователя, объявляет слой моделей
  // (Model.isUserCluster / clusterCopy / rebindUserRefs, User.link и
  // User.ownedModelIds): общий код о конкретных моделях не знает, обход
  // кластера идёт по children и Model.clusterLinkedIds.
  // Семантика аддитивности: имена и id моделей не меняются - конфликт
  // имен означает сосуществование двух моделей, переименований нет. Модель
  // прежнего пользователя не трогается вовсе: remote-запись ему недоступна
  // (правила), локальная копия остается дормантной (не в очереди, не в
  // подписках, не в сверке). Миграция между ТРАНСПОРТАМИ (домен в другом
  // хранилище) - отдельный шаг 11: здесь домен сохраняет свой storageKey.

  /// Слить локальные кластеры пользователя [fromUserId] (прежний
  /// пользователь устройства, известный локальному хранилищу) в кластер
  /// текущего ([me]). Вызывается после установления личности хранилищ
  /// ([tryLogin] + [asyncSetMe]): пачка пишется под ней. Возвращает true,
  /// если слияние было (есть что сливать). Выбор момента и показ результата
  /// - ответственность вызывающего флоу.
  Future<bool> mergeLocalUserData(String fromUserId) async {
    if (myId == null) return false;
    final from = _localStorage.getItem(id: fromUserId);
    if (from is! User || from.id == myId) {
      print('Merge: previous user $fromUserId is not a mergeable User model');
      return false;
    }
    final current = me;
    // Кандидаты - всё, что прежний пользователь считает своим (домены и
    // прямые дети). Какие модели - кластеры, где пользователь их держит и
    // как перепривязываются ссылки на пользователя, объявляет слой моделей
    // (Model.isUserCluster / clusterCopy / rebindUserRefs, User.link):
    // общий код слияния о конкретных моделях не знает.
    final mergedModels = <Model>[];
    final adopted = <Model>[];
    final visited = <String>{};
    for (final id in from.ownedModelIds) {
      final stored = _localStorage.getItem(id: id);
      if (stored is! Model || !stored.isUserCluster) continue;
      // Ссылки на прежнего пользователя ВНУТРИ кластера: участие в домене
      // (иначе в нём остаётся участник-фантом прежнего id, а вошедший не
      // попадает в participantsIds), автор домена, а у задач и событий
      // «+» - автор, исполнитель и участники. Иначе задача, назначенная
      // временному («Попробовать» → назначил себе → вошёл существующим),
      // остаётся «чужой» для вошедшего: личный день её прячет
      // (user-scenario #190).
      final reboundCluster = stored.rebindUserRefs(from.id, current.id);
      final inside =
          _rebindInsideCluster(stored, from.id, current.id, visited);
      if (!current.ownsModel(id)) {
        // Новый кластер: копия с перепривязанным родителем - ссылка на
        // прежнего пользователя заменяется ссылкой на текущего (иначе
        // пачка отвергается правилами: родитель прежнего отсутствует в
        // пачке, User пишет только владелец). Экземпляры хранилища не
        // правятся: они могли уже стоять в очереди синка.
        final reowned = stored.clusterCopy(owner: current, previous: from);
        final cluster = reowned.rebindUserRefs(from.id, current.id) ?? reowned;
        adopted.add(cluster);
        mergedModels.add(cluster);
      } else if (reboundCluster == null && inside.reboundRefs.isEmpty) {
        // Кластер, слитый прежде и уже довязанный, - нечего делать.
        continue;
      } else {
        // Кластер, сливавшийся прежней версией кода (она не перепривязывала
        // ссылки на временного): он уже у текущего, а участие и дела в
        // нём всё ещё «чужие». Повторное слияние - дозавязка.
        mergedModels.add(reboundCluster ?? stored.clusterCopy());
      }
      mergedModels.addAll(inside.reboundRefs);
      mergedModels.addAll(inside.clusterCopies);
    }
    if (mergedModels.isEmpty) {
      print('Merge: previous user $fromUserId has no own clusters - nothing to merge');
      return false;
    }
    // Текущий пользователь принимает новые кластеры: домены - в domainsIds
    // (User.link(to: Domain) в продукте тоже кладет только туда, children
    // домены не получает), списки задач - в children (обратные ссылки
    // для правил). Дозавязка без новых кластеров «me» не трогает.
    if (adopted.isNotEmpty) {
      final mergedMe = current.copyWith();
      for (final cluster in adopted) {
        mergedMe.link(to: cluster);
      }
      mergedModels.add(mergedMe);
    }
    // Сверка реестров в начале цикла пачки: кластеры, ни разу не
    // подтвержденные синком, получат сброс локальных строк и genesis уже
    // от текущего пользователя. mergedMe уже принят кешем (_adoptMeIfMine
    // внутри saveModels) - сверка увидит новые domainsIds.
    requestRegistryReconcile();
    // Одна пачка: правила требуют домен в той же записи, что и domainsIds
    // текущего, и родителя в той же записи, что и parents домена.
    await saveModels(mergedModels, null, true);
    // Перерегистрация карты домен->хранилище (шаг 11 ред. 2): подписки
    // реестров пересобираются по актуальным domainsIds текущего.
    await updateRegistryWatches();
    print(
      'Merge: ${mergedModels.length} models of $fromUserId re-parented to ${current.id}',
    );
    return true;
  }

  /// Обход кластера [root] без него самого - обезличенно, по children и
  /// [Model.clusterLinkedIds]: перепривязанные дела и копии кластеров-детей.
  /// Копии нужны правилу parents/$pid: родитель обязан быть в той же
  /// записи, что и ребёнок. [visited] защищает от дублей и циклов между
  /// корнями одного слияния.
  ({List<Model> reboundRefs, List<Model> clusterCopies}) _rebindInsideCluster(
    Model root,
    String fromId,
    String toId,
    Set<String> visited,
  ) {
    final reboundRefs = <Model>[];
    final clusterCopies = <Model>[];
    visited.add(root.id);
    void visit(Model node) {
      for (final childId in <String>{
        ...node.children.keys,
        ...node.clusterLinkedIds,
      }) {
        if (!visited.add(childId)) continue;
        final child = _localStorage.getItem(id: childId);
        if (child is! Model) continue;
        final reboundChild = child.rebindUserRefs(fromId, toId);
        if (reboundChild != null) reboundRefs.add(reboundChild);
        if (child.isUserCluster) clusterCopies.add(child.clusterCopy());
        visit(child);
      }
    }

    visit(root);
    return (reboundRefs: reboundRefs, clusterCopies: clusterCopies);
  }

  /// Есть ли у [user] сохраненный пароль учетной записи хранилища
  /// [storageKey] (hashed_password в секретах: пароль выводится при создании
  /// учетки [createUserRemoteStorages] и при логине [tryLogin]). Данные-
  /// предикат для флоу, решающих, создавать ли учетку.
  static bool storagePasswordStored(User user, String storageKey) =>
      storageKey.isNotEmpty &&
      user.secrets.getDeep(
            'remote_storages.$storageKey.hashed_password',
          ) !=
          null;

  // Хранилище считается используемым, если в его настройках нет явного
  // enabled == false (обратная совместимость: у настроек, записанных до
  // появления флага, поля нет - такие хранилища продолжают работать).
  static const remoteStorageEnabledField = 'enabled';

  /// Подключено ли хранилище [storageKey] в настройках [settings]
  /// (значение `remote_storages.<key>.enabled` не равно false).
  ///
  /// ВАЖНО: [settings] - ПОЛНАЯ карта настроек пользователя (User.settings /
  /// loginSettings), а НЕ вложенная карта remote_storages: путь поиска уже
  /// включает префикс remote_storages.
  static bool isRemoteStorageEnabled(
    Map<String, dynamic> settings,
    String storageKey,
  ) {
    return settings.getDeep('remote_storages.$storageKey.enabled') != false;
  }

  // Настройки/секреты, подготовленные на экране логина для userId.
  Map<String, dynamic>? get loginSettings => _loginSettings;
  Map<String, dynamic>? get loginSecrets => _loginSecrets;

  /// Загрузить настройки пользователя [userId] из локального хранилища.
  /// Вызывается на экране логина при вводе ID - до нажатия кнопки логина.
  /// Возвращает редактируемую копию; при первом заходе - дефолтную заготовку.
  Map<String, dynamic> loadUserSettings(String userId) {
    final stored = _localStorage.getUserSettings(userId);
    final storedSecrets = _localStorage.getUserSecrets(userId);
    _loginSettingsUserId = userId;
    _loginSettings = stored ?? User.defaultSettings();
    _loginSecrets = storedSecrets ?? User.defaultSecrets();
    return _loginSettings!;
  }

  /// Выгрузить подготовленные на экране логина настройки для [userId] в
  /// локальное хранилище (персистентность между сессиями и устройствами нет -
  /// настройки локальные, local-first).
  Future<void> saveLoginSettings(String userId) async {
    final settings = _loginSettings;
    final secrets = _loginSecrets;
    if (settings == null || _loginSettingsUserId != userId) return;
    await _localStorage.setUserSettings(userId, settings);
    if (secrets != null) await _localStorage.setUserSecrets(userId, secrets);
  }

  /// Сбросить несохраненные настройки экрана логина (например, при отмене).
  void discardLoginSettings() {
    _loginSettings = null;
    _loginSecrets = null;
    _loginSettingsUserId = null;
  }

  /// Подключить (выбрать) удаленное хранилище [storageType] из
  /// [knownRemoteStorages] для пользователя [userId]. Неизвестный тип -
  /// ошибка: подключать можно только известные хранилища.
  /// [instance], [anonKey] - креды хранилища, сохраняются в настройках
  /// пользователя и применяются к текущей сессии логина немедленно.
  Future<bool> addLoginRemoteStorage(
    String userId,
    String storageType, {
    String? instance,
    String? anonKey,
  }) async {
    final factory = knownRemoteStorages[storageType];
    if (factory == null) {
      print('Unknown remote storage $storageType is rejected');
      return false;
    }
    if (userId != _loginSettingsUserId || _loginSettings == null) {
      loadUserSettings(userId);
    }
    _loginSettings!.setDeep('remote_storages.$storageType', {
      ...?_loginSettings!.getDeep('remote_storages.$storageType') is Map
          ? (_loginSettings!.getDeep('remote_storages.$storageType') as Map)
                .cast<String, dynamic>()
          : null,
      if (instance != null) 'instance': instance,
      if (anonKey != null) 'anon_key': anonKey,
      // Новое хранилище подключено сразу; повторное добавление существующего
      // не сбрасывает выбор пользователя (enabled не перезаписывается).
      if (_loginSettings!.getDeep('remote_storages.$storageType') is! Map)
        remoteStorageEnabledField: true,
    });
    // Хранилище сразу доступно в текущей сессии логина (init - в tryLogin).
    if (!_remoteStorages.containsKey(storageType)) {
      _remoteStorages[storageType] = factory();
    }
    return true;
  }

  /// Отключить удаленное хранилище [storageType] у пользователя [userId]
  /// (из настроек экрана логина; физическое хранилище не затрагивается).
  Future<bool> removeLoginRemoteStorage(
    String userId,
    String storageType,
  ) async {
    if (userId != _loginSettingsUserId || _loginSettings == null) {
      loadUserSettings(userId);
    }
    final storages = _loginSettings!.getDeep('remote_storages');
    if (storages is Map && storages.containsKey(storageType)) {
      storages.remove(storageType);
    }
    return true;
  }

  /// Включить/отключить использование удаленного хранилища [storageType]
  /// (чекбокс на экране логина). Креды записи сохраняются, но при отключении
  /// хранилище не подключается: синхронизация через него не выполняется,
  /// аутентификация и создание учетных записей пропускаются. Отключение
  /// немедленно убирает хранилище из текущей сессии логина (обратно - возвращает).
  Future<bool> setLoginRemoteStorageEnabled(
    String userId,
    String storageType, {
    required bool enabled,
  }) async {
    final factory = knownRemoteStorages[storageType];
    if (factory == null) {
      print('Unknown remote storage $storageType is rejected');
      return false;
    }
    if (userId != _loginSettingsUserId || _loginSettings == null) {
      loadUserSettings(userId);
    }
    final storageSettings = _loginSettings!.getDeep(
      'remote_storages.$storageType',
    );
    if (storageSettings is! Map) {
      print(
        'Remote storage $storageType is not configured - nothing to toggle',
      );
      return false;
    }
    _loginSettings!.setDeep(
      'remote_storages.$storageType.$remoteStorageEnabledField',
      enabled,
    );
    // Хранилище сразу доступно/недоступно в текущей сессии логина
    // (init и auth - в tryLogin).
    if (enabled) {
      if (!_remoteStorages.containsKey(storageType)) {
        _remoteStorages[storageType] = factory();
      }
    } else {
      _remoteStorages.remove(storageType);
    }
    return true;
  }

  /// Выбрать «дом» на экране входа существующего пользователя (шаг 40, D8):
  /// выбор включает хранилище в настройках логина (запись создается при
  /// отсутствии с дефолтным инстансом из [homeDefaultInstances]; сохраненный
  /// инстанс не перезаписывается; enabled = true) и подключает его к текущей
  /// сессии. После успешного входа настройки персистятся в per-user box
  /// ([asyncSetMe] -> [saveLoginSettings]) - «устройство помнит выбор».
  /// Легаси-записи прочих типов не трогаются (D5); недействующие в v1 типы
  /// ([homeStorageCatalog] без offered) пикер не предлагает, явное
  /// подключение неизвестного типа - ошибка. Снять уже выбранный «дом»
  /// нельзя (D4) - повторный выбор идемпотентен.
  Future<bool> selectLoginHomeStorage(String userId, String homeType) async {
    final factory = knownRemoteStorages[homeType];
    if (factory == null) {
      print('Unknown remote storage $homeType is rejected');
      return false;
    }
    if (userId != _loginSettingsUserId || _loginSettings == null) {
      loadUserSettings(userId);
    }
    final existing = _loginSettings!.getDeep('remote_storages.$homeType');
    _loginSettings!.setDeep('remote_storages.$homeType', <String, dynamic>{
      ...?existing is Map ? existing.cast<String, dynamic>() : null,
      if (existing is! Map && homeDefaultInstances[homeType] != null)
        'instance': homeDefaultInstances[homeType],
      remoteStorageEnabledField: true,
    });
    // «Дом» сразу доступен в текущей сессии логина (init и auth - в tryLogin).
    if (!_remoteStorages.containsKey(homeType)) {
      _remoteStorages[homeType] = factory();
    }
    return true;
  }

  Future<bool> tryLogin(String userId, String secret) async {
    return (await _runLogin(userId, secret)).success;
  }

  /// Вход существующего пользователя с классификацией исхода (шаг 40, D8).
  /// [homeStorageKey] - выбранный на экране входа «дом»; его отказ определяет
  /// исход. Механика та же, что в [tryLogin] (поздняя регистрация известного
  /// локально пользователя, пропуск неизвестных/отключенных/неконфигурированных
  /// хранилищ); после успешной авторизации модель пользователя берётся
  /// локально, если известна, иначе с сервера ([getModelNow] маршрутизирует
  /// чтение в «дом») - прочитать не удалось, вход не завершён.
  Future<LoginAttempt> attemptLogin(
    String userId,
    String secret, {
    required String homeStorageKey,
  }) async {
    final result = await _runLogin(userId, secret);
    // Отказ «дома» решает исход, даже если прочие хранилища прошли (или
    // сессия опустела после пропуска неконфигурированного «дома»).
    switch (result.failures[homeStorageKey]) {
      case _LoginStorageFailure.notConfigured:
        return (outcome: LoginOutcome.storageNotConfigured, user: null);
      case _LoginStorageFailure.missingInstance:
        // Нет instance в НАСТРОЙКАХ пользователя (не в сборке) - вводит в
        // заблуждение «не настроено в этой сборке» (ревью #206): честнее
        // «недоступно - проверьте хранилище».
        return (outcome: LoginOutcome.storageUnavailable, user: null);
      case _LoginStorageFailure.credentials:
        return (outcome: LoginOutcome.invalidCredentials, user: null);
      case _LoginStorageFailure.unavailable:
        return (outcome: LoginOutcome.storageUnavailable, user: null);
      case null:
        break; // «дом» сам не отказал
    }
    if (result.success) {
      User? user = _localStorage.getItem(id: userId) as User?;
      user ??= await getModelNow<User>(userId);
      if (user == null) {
        print('login $userId: user model could not be read after auth');
        return (outcome: LoginOutcome.storageUnavailable, user: null);
      }
      return (outcome: LoginOutcome.success, user: user);
    }
    // Отказали хранилища без отношения к «дому» (легаси-набор): показываем
    // недоступность - молчаливых путей нет.
    return (outcome: LoginOutcome.storageUnavailable, user: null);
  }

  /// Ядро логина: подключение хранилищ по настройкам, init, auth; успех - все
  /// подключённые хранилища прошли. Параллельно копит причины отказов по
  /// хранилищам ([_LoginStorageFailure]) для классификации исхода входа.
  Future<({bool success, Map<String, _LoginStorageFailure> failures})>
  _runLogin(String userId, String secret) async {
    bool success = true; // TODO need better flag handle
    final failures = <String, _LoginStorageFailure>{};
    derivedLoginPasswords.clear();
    // Настройки подключаемых удаленных хранилищ берутся из локального
    // хранилища по введенному ID (подтягиваются на экране логина при вводе ID,
    // еще до кнопки логина) - вместо фиктивного пользователя-заглушки.
    if (_loginSettingsUserId != userId || _loginSettings == null) {
      loadUserSettings(userId);
    }
    final loginSettings = _loginSettings!;
    // Пересобираем подключенные хранилища строго по настройкам этого
    // пользователя: данные и хранилища разных пользователей не смешиваются.
    // Инстансы прежнего логина dispose'им сразу (замена, а не утечка):
    // см. комментарий в initRemoteStorages.
    for (final previous in _remoteStorages.values) {
      _connectionSubscriptions.remove(previous)?.cancel();
      previous.dispose();
    }
    _remoteStorages.clear();
    final settingsStorages = loginSettings.getDeep(
      'remote_storages',
      defaultValue: {},
    );
    if (settingsStorages is Map) {
      for (var storage in settingsStorages.entries) {
        final storageKey = storage.key as String;
        final storageFactory = knownRemoteStorages[storageKey];
        if (storageFactory == null) {
          // Типа нет в этой сборке (настройки от новее/старее клиента):
          // логин не роняем - подключаем и аутентифицируем остальные
          // хранилища (initRemoteStorages пропускает неизвестные так же).
          // Раньше success = false валил весь логин: е2е «blank user» падало
          // на дефолтных настройках с Appwrite/Supabase, которых харнесс
          // не регистрирует, хотя Firebase-хранилище авторизовалось успешно.
          print('Unknown remote storage $storageKey is skipped');
          continue;
        }
        // Отключенное хранилище не подключается и не аутентифицируется:
        // логин выполняется полностью локально (учетные записи удаленных
        // хранилищ не создаются).
        if (!isRemoteStorageEnabled(loginSettings, storageKey)) {
          print('Remote storage $storageKey is disabled - skipped');
          continue;
        }
        _remoteStorages[storageKey] = storageFactory();
      }
    }
    // Обход по копии: неконфигурированное хранилище выбрасывается из сессии
    // в ходе итерации (мутация map во время обхода запрещена).
    for (var storage in _remoteStorages.entries.toList()) {
      var instanceFieldName = 'remote_storages.${storage.key}.instance';
      String? instance = loginSettings.getDeep(
        instanceFieldName,
      ); //settingStorages instead?
      if (instance != null) {
        // todo: show error message to user
        try {
          if (!await storage.value.init(
            instance,
            anonKey: loginSettings.getDeep(
              'remote_storages.${storage.key}.anon_key',
            ),
          )) {
            // Сборка без конфигурации этого хранилища (нет dart-define/ключа)
            // - хранилище недоступно в этой сборке, это не ошибка сети/кредов:
            // пропускаем, не вали логин (как отключенное и неизвестный тип;
            // прод после #117: дефолтные настройки включают Appwrite, CI-сборки
            // без APPWRITE_PROJECT_ID получали success=false - вход
            // существующего пользователя валился молча). Настоящий отказ
            // (поврежденные настройки) - как раньше: success = false.
            if (storage.value.initUnconfigured) {
              print(
                'Remote storage ${storage.key} is not configured in this build - skipped',
              );
              failures[storage.key] = _LoginStorageFailure.notConfigured;
              _remoteStorages.remove(storage.key);
              storage.value.dispose();
              continue;
            }
            failures[storage.key] = _LoginStorageFailure.unavailable;
            success = false;
          }
        } catch (e) {
          // Неавторизованное исключение здесь не давало модальному окну логина
          // закрыться (переход на /home не происходил). Неинициализированное
          // хранилище аутентифицировать нельзя - пропускаем.
          print('Remote storage ${storage.key} init failed during login: $e');
          failures[storage.key] = _LoginStorageFailure.unavailable;
          success = false;
          continue;
        }
        String password = deriveStoragePassword(secret, '${storage.key}$instance');
        // var passwordFieldName = 'remote_storages.${storage.key}.hashed_password';
        // Аутентифицируем хранилище даже после неудачного init (пароль нужен
        // одинаковый), но результат auth не должен затирать уже накопленную
        // ошибку init - итоговый успех складывается по всем шагам и хранилищам.
        bool authSuccess = false;
        try {
          //trying signing in existing user
          //we need somehow remove failed storage from login settings
          authSuccess = await storage.value.auth(userId, password);
          if (authSuccess) {
            derivedLoginPasswords[storage.key] = password;
          }
        } on InvalidCredentialException {
          //user might not exist yet
          //Авто-создание учетки допустимо только для пользователя, уже
          //известного этому устройству (созданного здесь офлайн). Полностью
          //неизвестный ID должен отклоняться: иначе логин любым id+secret
          //создавал бы аккаунт в удаленном хранилище (ломает e2e-сценарии
          //'negative: unknown user id is rejected' / 'correct secret for
          //wrong user is rejected' и позволяет занять чужой аккаунт).
          final userKnownLocally = _localStorage.getItem(id: userId) != null;
          if (!userKnownLocally) {
            authSuccess = false;
          } else {
            try {
              authSuccess = await storage.value.createUserAndAuth(
                userId,
                password,
              );
              if (authSuccess) {
                derivedLoginPasswords[storage.key] = password;
              }
            } on UserAlreadyExistException {
              //password might be wrong
              authSuccess = false;
            } catch (_) {
              authSuccess = false;
            }
          }
          // Поздняя регистрация не удалась (или пользователь неизвестен) -
          // неверный ID или секрет.
          if (!authSuccess) {
            failures[storage.key] = _LoginStorageFailure.credentials;
          }
        } catch (e) {
          authSuccess = false;
          failures[storage.key] = _LoginStorageFailure.unavailable;
          //network error
        }
        if (!authSuccess) {
          // auth == false без исключения - неверный ID или секрет.
          failures.putIfAbsent(
            storage.key,
            () => _LoginStorageFailure.credentials,
          );
          success = false;
        }
      } else {
        success = false;
        failures[storage.key] = _LoginStorageFailure.missingInstance;
        print(
          'No parameter $instanceFieldName is specified for ${storage.key}',
        );
      }
    }
    return (success: success, failures: failures);
  }

  // Отправить модель на синхронизацию после сохранения (транспорт).
  void _syncModel(Model model) {
    subscribeToSync(model.id, defaultSyncSubscriber);
    postponeSync();
  }

  Future<void> saveModel(
    Model model, [
    int? subscriberId, // Item ID - sync callback pair
    bool immediate =
        false, // немедленная отправка (без дебаунса) - для важных изменений
  ]) async {
    await _localStorage.storeItem(model);
    _adoptMeIfMine(model);
    subscribeToSync(model.id, subscriberId);
    outgoingChanges.addLast(model);
    _notifyPendingChanges();
    _notifyExposition([model]);
    if (immediate) {
      // Немедленная отправка не должна блокировать UI (local-first): будим
      // таймер сейчас, синхронизация выполнится асинхронно.
      // До init() таймера еще нет (например, в тестах) - синхронизируем напрямую.
      if (late) {
        await _delayedSync();
      } else {
        _sync?.now();
      }
    } else {
      postponeSync();
    }
  }

  T? getModel<T>(
    String modelId, [
    int? subscriberId, // Item ID - sync callback pair
  ]) {
    T? model = _localStorage.getItem(id: modelId);
    subscribeToSync(modelId, subscriberId);
    postponeSync();
    return model;
  }

  Future<T?> getModelNow<T>(String modelId) async {
    T? model = _localStorage.getItem(id: modelId);
    // На свежем устройстве до логина удаленные хранилища не подключены -
    // возвращаем null вместо исключения "No element".
    if (model != null) return model;
    try {
      // Модель не известна локально - читаем из «дома» (шаг 40): явный
      // ключ - только его хранилище, легаси - первое подключённое.
      return await homeStorage()?.getItem(id: modelId);
    } catch (error) {
      // UI-удобство поверх local-first: отказ транспорта по контракту
      // (RemoteStorageUnavailable) не роняет вызывающий флоу - повтор будет
      // при следующем запросе. Firebase и раньше отвечал null на ошибку.
      print('getModelNow($modelId) remote read failed: $error');
      return null;
    }
  }

  Map<String, T> getModels<T>(List<String> ids, [int? subscriberId]) {
    Map<String, T> models = _localStorage.getItems(ids);
    subscribeToSyncAll(ids, subscriberId);
    _markSyncedAll(models);
    postponeSync();
    return models;
  }

  Future<void> saveModels(
    List<Model> models, [
    int? subscriberId, // Item ID - sync callback pair
    bool immediate = false,
  ]) async {
    var modelsMap = {for (var model in models) model.id: model};
    await _localStorage.storeItems(modelsMap);
    for (final model in models) {
      _adoptMeIfMine(model);
    }
    subscribeToSyncAll(modelsMap.keys.toList(), subscriberId);
    outgoingChanges.addAll(models);
    _notifyPendingChanges();
    _notifyExposition(models);
    if (immediate) {
      // Немедленная отправка не должна блокировать UI (local-first): будим
      // таймер сейчас, синхронизация выполнится асинхронно.
      // До init() таймера еще нет (например, в тестах) - синхронизируем напрямую.
      if (late) {
        await _delayedSync();
      } else {
        _sync?.now();
      }
    } else {
      postponeSync();
    }
  }

  void deleteModel(
    Model model, [
      int? subscriberId, // Item ID - sync callback pair
    ]) {
    // Правка той же модели, ожидающая отправки, не должна ехать после
    // удаления: синк удалил бы модель и тут же перезаписал её.
    outgoingChanges.removeWhere((item) => item is Model && item.id == model.id);
    outgoingDeletes.addLast(model);
    _notifyPendingChanges();
    _notifyExpositionDeleted(model);
    postponeSync();
  }

  /// Экспонирование - маскированные копии моих моделей в общие домены
  /// (профиль участника, расшаренные статусы, копии «Занят» личных задач и
  /// событий). Производное от сохранённых оригиналов: запускается после
  /// сохранения, живёт своей жизнью.
  late final Exposition _exposition = Exposition(this);
  Exposition get exposition => _exposition;

  void _notifyExposition(List<Model> models) {
    if (!models.any((m) => m is User || m is ContextStateNode || m is Schedulable)) return;
    // Микрозадача: не перестраивать очередь исходящих внутри saveModel.
    // Копия - производное: ошибка экспонирования не роняет сохранение
    // оригинала (локально он уже сохранён и стоит в очереди на синк).
    unawaited(Future<void>.microtask(() async {
      try {
        await _exposition.onModelsSaved(models);
      } catch (e) {
        print('Exposition: onModelsSaved failed: $e');
      }
    }));
  }

  /// Сверка экспонирования (идемпотентна): восстанавливает отсутствующие
  /// копии существующих оригиналов (профиль, «Занят», расшаренные статусы)
  /// и убирает висящие копии. Запуск «на старте»: не ждём, ошибка в лог.
  void reconcileExposition() {
    unawaited(Future<void>.microtask(() async {
      try {
        await _exposition.reconcile();
      } catch (e) {
        print('Exposition: reconcile failed: $e');
      }
    }));
  }

  void _notifyExpositionDeleted(Model model) {
    if (model is! ContextStateNode && model is! Schedulable) return;
    unawaited(Future<void>.microtask(() async {
      try {
        await _exposition.onModelDeleted(model);
      } catch (e) {
        print('Exposition: onModelDeleted failed: $e');
      }
    }));
  }

  Future<void> saveImage(String name, Uint8List imageBytes) async {
    await _localStorage.storeImage(name, imageBytes);
  }

  Uint8List? getImage(String name) {
    return _localStorage.getImage(name);
  }

  Future<void> deleteImage(String name) async {
    await _localStorage.deleteImage(name);
  }

  // Get user associated with this instance of application
  // User must be set already
  // Синхронный кеш локального пользователя. Чтение из локального хранилища
  // быстрое, но set me пишет туда асинхронно (fire-and-forget), а me читается
  // сразу после set me (HomePage.build, initRemoteStorages) - до завершения
  // записи getItem вернет null и me бросит StateError. Кеш закрывает окно
  // гонки; после логаута очищается, последующие чтения идут из хранилища.
  User? _cachedMe;

  User get me {
    if (myId == null) {
      throw StateError('Local user is unknown: $myId');
    }
    final cached = _cachedMe;
    if (cached != null && cached.id == myId) return cached;
    User? me = _localStorage.getItem(id: myId!);
    if (me == null) {
      throw StateError('No such user in local storage: $myId');
    }
    // Настройки/секреты не сериализуются с моделью - гидрируем их из
    // локального per-user box (источник истины - локальное хранилище).
    final storedSettings = _localStorage.getUserSettings(me.id);
    if (storedSettings != null) me.settings = storedSettings;
    final storedSecrets = _localStorage.getUserSecrets(me.id);
    if (storedSecrets != null) me.secrets = storedSecrets;
    _cachedMe = me;
    return me;
  }

  // Call once at startup
  set me(User me) {
    _cachedMe = me;
    // unfortunately store item is async, so set callback to sync user with remote storage
    _localStorage.storeItem(me).then((value) => _syncModel(me));
    // _syncModel(me);
    myId = me.id; // actually its async, so no call ME immediately after that? wait for second
  }

  Future<Model> asyncSetMe(Model me) async {
    await _localStorage.storeItem(me);
    if (me is User) {
      _cachedMe = me;
      // Настройки, подготовленные на экране логина (подтянутые из локального
      // хранилища по введенному ID и отредактированные пользователем),
      // применяются к модели и персистятся per-user. Данные разных
      // пользователей не смешиваются - у каждого свой box настроек.
      if (_loginSettings != null && _loginSettingsUserId == me.id) {
        me.settings = _loginSettings!;
        me.secrets = _loginSecrets ?? me.secrets;
        await saveLoginSettings(me.id);
        discardLoginSettings();
      } else if (_localStorage.getUserSettings(me.id) == null) {
        // Новый пользователь: персистим его стартовые настройки (в т.ч. выбор
        // хранилищ с экрана создания пользователя) в локальный per-user box.
        await _localStorage.setUserSettings(me.id, me.settings);
        await _localStorage.setUserSecrets(me.id, me.secrets);
      }
      // Пароли, выведенные tryLogin из введенного секрета, позволяют
      // переавторизовать хранилища после логина существующего пользователя:
      // его secrets приезжают из удаленного хранилища без hashed_password.
      for (final entry in derivedLoginPasswords.entries) {
        final fieldName = 'remote_storages.${entry.key}.hashed_password';
        if (me.secrets.getDeep(fieldName) == null) {
          me.secrets.setDeep(fieldName, entry.value);
        }
        // Дублируем выведенные пароли в локальный per-user box секретов,
        // чтобы переавторизация работала и без сетевого обмена.
        final localSecrets = _localStorage.getUserSecrets(me.id) ?? me.secrets;
        localSecrets.setDeep(fieldName, entry.value);
        await _localStorage.setUserSecrets(me.id, localSecrets);
      }
    }
    myId = me.id;
    await initRemoteStorages();
    await authRemoteStorages();
    requestRegistryReconcile();
    return me;
  }

  // # Settings
  // Contains such data as credentials, active auth tokens...

  // ## Operational settings - always local
  // создать нового пользователя, получить его токен или креды, сохранить токен, креды или авторизацию
  // Синхронный кеш id локального пользователя: setUserId асинхронен, а me/myId
  // читаются сразу после set me (см. логин) - без кеша возможна гонка.
  String? _cachedMyId;

  // Сессия закрыта выходом (myId = null). Guard «зомби-репозитория» (флак
  // auth-e2e негативов, 30.12.2026): выход не убивает экземпляр репозитория -
  // таймер синка и подписка соединения остаются живы, а геттер myId падает в
  // персистентный getUserId() прежнего пользователя (см. _resetRemoteSessions).
  // Без флага отложенный цикл или reconnect-событие после выхода реавторизуют
  // прежнего пользователя и пишут под его (уже чужой для нового логина)
  // сессией - правила отвергают батч permission-denied'ом. Снимается при
  // следующем входе.
  bool _loggedOut = false;

  // Gel local uder Id
  String? get myId {
    return _cachedMyId ?? _localStorage.getUserId();
  }

  set myId(String? id) {
    // setUserId is async? so just start saving and leave
    _cachedMyId = id;
    // Сессия закрыта выходом или открыта входом: guard зомби-репозитория.
    _loggedOut = id == null;
    // Новая сессия (вход/выход/смена пользователя): состояния замка схемы
    // прежнего пользователя не переносятся - маркеры читаются заново.
    _storageSchemaStates.clear();
    _schemaLockedSeen.clear();
    _schemaMarkerAttempted.clear();
    if (id == null) {
      _cachedMe = null; // logout
      _setSyncBlocked(null);
      // Новая сессия: старая активность синка (deferred/error) к новому
      // пользователю не переносится.
      _setSyncActivity(const SyncActivity.idle());
      // Новая сессия (выход/вход другого пользователя) - офлайн-бэкофф
      // с нуля: первый офлайн-ретрай через 5 с, а не через остаток
      // счётчика прошлой сессии.
      _offlineBackoffIdx = 0;
      unawaited(_resetRemoteSessions());
      // Mesh останавливается вместе с signOut хранилищ (D10): сессия не
      // переживает выход, ключи и сопряжения остаются в per-user сторах.
      unawaited(_stopMesh());
    } else {
      _localStorage.setUserId(id);
      // Логин: mesh стартует, если у пользователя включена настройка (D10).
      // До этого момента (вход/смена пользователя) сессия прежнего
      // пользователя уже остановлена выше или при предыдущем null.
      unawaited(applyMeshSettings());
    }
  }

  /// Выход: закрываем сессии транспортов и реестровые подписки. Сессия
  /// Firebase Auth персистентна - без signOut следующий логин (особенно
  /// офлайн, где signIn/createUser не отвечают) наследует личность прежнего
  /// пользователя устройства, и правила отвергают его записи как записи
  /// не-владельца (prod: POCO/P20/A15 17.12.2026, сценарий C). Накопленный
  /// список реестров прежнего пользователя тоже забываем - иначе новые
  /// подписки следят за чужими реестрами.
  Future<void> _resetRemoteSessions() async {
    await stopWatchingRegistries();
    // За время остановки подписок мог начаться новый логин: свежую сессию
    // не сигнаутим - хранилища делят default Firebase app, signOut убил бы
    // её (гейты и так закрывают записи до доказанной личности). Поле, а не
    // геттер: myId падает в getUserId() локального хранилища, которое
    // персистентно и при logout ещё возвращает прежнего пользователя.
    if (_cachedMyId != null) return;
    for (final storage in _remoteStorages.values.toList()) {
      try {
        await storage.signOut();
      } catch (e) {
        print('Sign out of ${storage.runtimeType} failed: $e');
      }
    }
  }

  String? get lastRoute {
    return _localStorage.getOperational('lastRoute');
  }

  set lastRoute(String? lastRoute) {
    if (late) return;
    if (lastRoute != null) {
      _localStorage.setOperational('lastRoute', lastRoute); // await
    }
  }

  List<NavStackEntry>? get lastNavStack {
    return _localStorage.getOpItem('lastNavStack')?.cast<NavStackEntry>();
  }

  set lastNavStack(List<NavStackEntry>? lastNavStack) {
    if (late) return;
    if (lastNavStack == null) return;
    if (lastNavStack.isNotEmpty) {
      _localStorage.storeOpItem('lastNavStack', lastNavStack);
    }
  }

  // # Транспорт: маршрутизация моделей по подключенным удаленным хранилищам.

  // Читаем модели из тех удаленных хранилищ, к которым они относятся
  // (маршрутизация по storageKey родителя). Готовность - по-хранилищно:
  // неготовое хранилище (нет сети или аккаунта) пропускает свои объекты,
  // не мешая готовым; отказ чтения одного хранилища не роняет чтение других.
  // Объект считается отвеченным (см. [RemoteRead]), только когда его
  // хранилище вернуло батч - помечать его синхронизированным вправе лишь
  // тогда.
  Future<RemoteRead> _getFromAllRemoteStorages(
    List ids, {
    Map<String, RemoteStorage>? storageById,
  }) async {
    Map<String, dynamic> items = {};
    final answered = <String>{};
    final failed = <String>{};
    // Группируем ID по хранилищам и читаем батчами
    final idsByStorage = <RemoteStorage, List<String>>{};
    for (final id in ids) {
      final localItem = _localStorage.getItem(id: id as String);
      // Модель с известным storageKey читаем из его хранилища; без адреса -
      // фолбэк чтения (легаси - первое готовое, как раньше; явный «дом» -
      // только он, без переброса: шаг 40). Модель, еще не известная
      // локально, читается из хранилища реестра, чьи изменения её принесли
      // ([storageById] - «докачка» для доменов второго инстанса, шаг 11:
      // без этого новые задачи переехавшего домена искались бы в «доме»,
      // не находились и помечались синхронизированными навсегда).
      final storage =
          (localItem != null ? _storageForModel(localItem) : null) ??
              storageById?[id] ??
              _readFallbackStorage;
      // Неготовый транспорт (нет сети или аккаунта) не читаем: доступ к
      // моделям и реестрам закрыт для анонимов (например, после выхода), и
      // каждый такой цикл превращался в отказ сервера. Залоченное (и ещё не
      // проверенное) хранилище тоже не читаем: форму, которую сборка не
      // умеет парсить, нельзя вливать в локальную базу (замок схемы, шаг 10).
      if (storage == null ||
          !storage.isReady ||
          _isStorageSchemaPaused(storage)) continue;
      idsByStorage.putIfAbsent(storage, () => []).add(id);
    }
    for (var entry in idsByStorage.entries) {
      try {
        items.addAll(await entry.key.getItems(entry.value));
        answered.addAll(entry.value);
      } catch (error) {
        // Отказ одного хранилища: его объекты остаются запрошенными и будут
        // перечитаны следующим циклом, чтение остальных продолжается.
        print('GetItems from remote storage failed: $error');
        failed.addAll(entry.value);
      }
    }
    // Ссылка владельца на доменах второго инстанса восстанавливается на
    // границе чтения - все потребители приехавших моделей (входящий цикл,
    // дочитывания, слушатели) получают локальную форму.
    _reattachOwnerLinks(items);
    return (items: items, answered: answered, failed: failed);
  }

  /// Тестам: входящее чтение с восстановлением ссылки владельца
  /// ([_reattachOwnerLinks]) - единственная обёртка над приватным
  /// чтением.
  @visibleForTesting
  Future<RemoteRead> getFromAllRemoteStoragesForTest(
    List<String> ids, {
    Map<String, RemoteStorage>? storageById,
  }) =>
      _getFromAllRemoteStorages(ids, storageById: storageById);

  // Tombstones для транспорта: удалённые ключи map-полей (unlink/removeTask)
  // и исчезнувшие элементы list-полей (participantsIds, participantIds) в
  // виде {modelId: {field: {ключи}}}. Считаются здесь, в repository, по
  // базе ребейза (oldItems - состояние моделей до окна синхронизации из
  // head-пакета очереди): ключ есть в базе, но исчез из нового состояния -
  // доносится до удалённого хранилища как удаление. Транспорт прежнего
  // состояния не знает (архитектурное решение: только repository владеет
  // историей). Модели, удалённые целиком, обрабатываются deleteItems - здесь
  // только исчезнувшие ключи выживших моделей.
  Map<String, Map<String, Set<String>>> _buildMapDeletions(
    Map<String, Model> oldItems,
    Map<String, Model> newItems,
  ) {
    final deletions = <String, Map<String, Set<String>>>{};
    // Объявления list-путей - каталог моделей транспорта (один на вызов).
    final factories = FirebaseStorage().models;
    for (final entry in newItems.entries) {
      final oldModel = oldItems[entry.key];
      if (oldModel == null) continue;
      final oldJson = oldModel.toJson();
      final newJson = entry.value.toJson();
      for (final field in newJson.entries) {
        if (field.value is! Map) continue;
        final newKeys = (field.value as Map).keys
            .map((k) => k.toString())
            .toSet();
        final oldKeys = ((oldJson[field.key] as Map?)?.keys ?? const <String>[])
            .map((k) => k.toString())
            .toSet();
        final removed = oldKeys.difference(newKeys);
        if (removed.isEmpty) continue;
        deletions.putIfAbsent(entry.key, () => {})[field.key] = removed;
      }
      // List-поля (participantsIds домена, participantIds задачи и т.п.): на
      // сервере RTDB лежат теми же словарями {значение: ''}, что и map-поля,
      // но в JSON это списки — исчезнувший элемент без tombstone оставался
      // на сервере и возвращался при чтении (домен после слияния учёток:
      // participantsIds = [вошедший, временный]; задача после смены
      // исполнителя — прежний исполнитель в участниках). Какие пути —
      // списки, объявляет слой моделей (ModelFactory.jsonListPaths); пустые
      // id не пишутся (tombstone с пустым ключом снёс бы поле целиком).
      // Вложенные пути (`a.b`) здесь не разбираются: map-ветка выше.
      final listPaths =
          factories[entry.value.type]?.jsonListPaths ?? const <String>[];
      for (final path in listPaths) {
        if (path.contains('.')) continue;
        final newList = newJson[path];
        final oldList = oldJson[path];
        if (newList is! List || oldList is! List) continue;
        final kept = newList.map((e) => e.toString()).toSet();
        final removed = <String>{
          for (final e in oldList)
            if (e.toString().isNotEmpty && !kept.contains(e.toString()))
              e.toString(),
        };
        if (removed.isEmpty) continue;
        deletions.putIfAbsent(entry.key, () => {})[path] = removed;
      }
    }
    return deletions;
  }

  // Сохраняем модели в их удаленные хранилища. Каждая пачка кластеризуется
  // по родителю, и каждая пачка пишется ровно в одно хранилище - то, которое
  // указано в поле storageKey родителя.
  Future<int> _saveToAllRemoteStorages(
    Map<String, Model> items,
    Map<String, Registry> registries, {
    Map<String, Map<String, Set<String>>> deletions = const {},
  }) async {
    int count = 0;
    Map<Model, Map<String, dynamic>> parentItems = _clusterItemsByParent(items);
    // RTDB update - одна атомарная мультилокационная запись: правила требуют,
    // чтобы кросс-ссылки моделей (domainsIds/parents/children) и изменения
    // реестров (changes/$chid -> models/$chid) указывали на модели из ТОЙ ЖЕ
    // записи. Поэтому все кластеры одного хранилища сливаются в ОДИН
    // saveItems-вызов: разбиение по кластерам роняло каждую запись, где
    // модель ссылалась на модель другого кластера (saveModels([domain, me])
    // при знакомстве: юзер получает domainsIds -> домен, который шел
    // отдельным вызовом, - обе записи отвергались правилами, и модели
    // навсегда застревали локальными).
    final updatesByStorage = <RemoteStorage, Map<String, dynamic>>{};
    for (var parentEntry in parentItems.entries) {
      final parent = parentEntry.key;
      // Строгая карта (шаг 11 ред. 2): явный адрес из карты при
      // неподключенном хранилище - без переброса в «дом» (домой уехала бы
      // правка в устаревшую копию). null - кластер ждёт своё хранилище
      // (шаг 40 / шаг 11).
      var storage = _storageForCluster(parent);
      if (storage == null) {
        print(
          'No connected remote storage for ${parent.runtimeType} ${parent.id} - the cluster holds',
        ); // todo: показывать ошибку пользователю
        continue;
      }
      final bucket = updatesByStorage.putIfAbsent(
        storage,
        () => <String, dynamic>{},
      );
      // Домен, маршрутизированный картой в ЧУЖОЕ (не «домашнее») хранилище,
      // едет БЕЗ ссылки на владельца (детач, шаг 11, K4): User-модели
      // владельца на чужом сервере нет, и правило parents/$pid требовало бы
      // её в КАЖДОЙ пачке кластера. Запись карты на «домашний» слот
      // (createMutualDomain и пр.) ссылку сохраняет: правило domainsIds
      // требует бэклинк parents в той же пачке. Локальный экземпляр не
      // мутируется (может стоять в очереди).
      final detached = parent is Domain &&
          _domainStorageAddress(parent.id) != null &&
          storage != homeStorage();
      for (final entry in parentEntry.value.entries) {
        bucket[entry.key] = detached && entry.value is Domain
            ? _detachedDomainCopy(entry.value as Domain)
            : entry.value;
      }
      // Реестр едет строго с моделями своего родителя: правило
      // registries/$rid/transactions/$tidx/changes/$chid требует модели
      // $chid в той же записи.
      for (var registryEntry in registries.entries) {
        if (registryEntry.value.parentId == parent.id) {
          bucket[registryEntry.key] = registryEntry.value;
        }
      }
    }
    for (var storageEntry in updatesByStorage.entries) {
      count += await storageEntry.key.saveItems(
        storageEntry.value,
        deletions: deletions,
      );
    }
    // Реестры, чей родитель не среди items и неизвестен локально (некому их
    // маршрутизировать), пишем в хранилище пользователя.
    final orphanRegistries = <String, Registry>{};
    for (var registryEntry in registries.entries) {
      if (items.containsKey(registryEntry.value.parentId)) continue;
      final parentModel = _localStorage.getItem(
        id: registryEntry.value.parentId ?? '',
      );
      // Родитель известен локально: его реестр либо ушел вместе с кластером
      // родителя выше, либо новых транзакций не имеет. Перезапись уже
      // закоммиченной транзакции запрещена правилами (index == lastIdx + 1) -
      // она уронила бы весь батч.
      if (parentModel != null) continue;
      orphanRegistries[registryEntry.key] = registryEntry.value;
    }
    if (orphanRegistries.isNotEmpty) {
      // Домашнее хранилище пользователя (шаг 40); не подключено - реестры
      // остаются в очереди до следующего цикла (переброса нет).
      final storage = homeStorage();
      if (storage != null) {
        count += await storage.saveItems(orphanRegistries);
      } else {
        print(
          'Home storage is not connected - ${orphanRegistries.length} orphan registries stay queued',
        );
      }
    }
    return count;
  }

  // Удаляем модели из их удаленных хранилищ.
  Future<int> _deleteFromAllRemoteStorages(Map<String, dynamic> items) async {
    int count = 0;
    Map<Model, Map<String, dynamic>> parentItems = _clusterItemsByParent(
      items.cast<String, Model>(),
    );
    for (var parentEntry in parentItems.entries) {
      final storage = _storageForDeletion(parentEntry.key);
      if (storage == null) {
        // Явный «дом» не подключен: сюда пачка не попадает (см. фазу
        // удалений в [_doDelayedSync]) - удаление ждёт своё хранилище,
        // переброса на другое нет (шаг 40).
        continue;
      }
      count += await storage.deleteItems(parentEntry.value);
    }
    return count;
  }

  /// Хранилище удаления кластера модели: маршрутизация модели со строгой
  /// картой ([_storageForCluster]). null - подключать нечего: удаление
  /// остаётся в очереди, локально модель не трогается (она ещё жива
  /// на сервере, куда указывает карта/«дом»).
  RemoteStorage? _storageForDeletion(Model model) => _storageForCluster(model);

  // Получаем удаленное хранилище по ключу (storageKey родителя модели или
  // реестра). Если ключ пуст или хранилище не подключено, возвращаем null.
  // Ключ (он же «адрес» в карте domainStorages) - либо тип («домашний» слот,
  // как сегодня), либо подключение второго инстанса того же типа в формате
  // «тип@инстанс» (шаг 11 ред. 2).
  RemoteStorage? _storageByKey(String? storageKey) {
    if (storageKey == null || storageKey.isEmpty) return null;
    final storage = _remoteStorages[storageKey];
    return storage;
  }

  // # Домашнее хранилище (шаг 40).
  //
  // «Дом» = me.storageKey: явный и непустой у каждого нового пользователя
  // ([applyHomeStorage] на экранах входа). Один резолвер вместо рассыпанных
  // фолбэков «первое подключённое»: у пользователя с явным «домом» переброса
  // кластера на другое хранилище нет - не подключено (выключено в настройках,
  // выброшено из сессии как неконфигурированное) -> null: записи, удаления и
  // чтения пропускаются, очередь и история на месте, цикл откладывается с
  // кодом home-unavailable. Легаси с пустым ключом работает как раньше:
  // «дом» = первое подключённое.

  /// Явный ключ «дома» или null (легаси с пустым storageKey, до логина).
  /// Безопасно до init: `me` до первого логина бросает StateError.
  String? get _explicitHomeStorageKey {
    if (myId == null) return null;
    try {
      final key = me.storageKey;
      return key.isEmpty ? null : key;
    } catch (_) {
      return null;
    }
  }

  /// Резолвер «дома» (шаг 40, D3): явный `me.storageKey` - только его
  /// хранилище (не подключено -> null, БЕЗ переброса на другое); пустой
  /// ключ (легаси) - первое подключённое, как раньше.
  RemoteStorage? homeStorage() {
    final homeKey = _explicitHomeStorageKey;
    if (homeKey != null) return _storageByKey(homeKey);
    return _remoteStorages.values.firstOrNull;
  }

  /// Явный «дом» или (легаси) первое подключённое - строкой; пусто, если
  /// хранилищ нет. Адрес «дома» для QR знакомства и нового домена.
  String homeStorageKeyOrEmpty() {
    final homeKey = _explicitHomeStorageKey;
    if (homeKey != null) return homeKey;
    return _remoteStorages.keys.firstOrNull ?? '';
  }

  /// «Дом» задан явно, но не подключен: синк откладывается с кодом
  /// home-unavailable (баннер «Хранилище недоступно», docs/ai/11).
  bool get _isHomeUnavailable {
    final homeKey = _explicitHomeStorageKey;
    return homeKey != null && _storageByKey(homeKey) == null;
  }

  /// Фолбэк чтения для моделей без явного адреса: легаси (пустой «дом») -
  /// первое ГОТОВОЕ хранилище, как раньше; явный «дом» - только он (неготовое
  /// отсечётся проверкой готовности ниже), переброса на другое нет (шаг 40).
  RemoteStorage? get _readFallbackStorage {
    final homeKey = _explicitHomeStorageKey;
    if (homeKey != null) return _storageByKey(homeKey);
    return _readyStorages.firstOrNull;
  }

  /// Маршрутизируемость модели: у её кластера есть хранилище (свой адрес
  /// или «дом»; явный адрес карты при неподключенном хранилище - тоже
  /// «не маршрутизируема», [_storageForCluster]). Неподключенный «дом» -
  /// не маршрутизируема: правки и удаления кластера удерживаются в очереди
  /// (шаг 40), как и домен, чье хранилище из карты не подключено (шаг 11).
  bool _isRoutable(Model model) => _storageForCluster(model) != null;

  /// Адрес хранилища домена из карты пользователя (шаг 11 ред. 2):
  /// me.domainStorages[domainId]. null - записи нет или она пуста (карта не
  /// узнаёт про домен, маршрут - легаси). Безопасно до инициализации me:
  /// маршрутизация зовётся из горячих путей синка до первого логина.
  String? _domainStorageAddress(String domainId) {
    if (domainId.isEmpty) return null;
    try {
      final address = me.domainStorages[domainId];
      return (address == null || address.isEmpty) ? null : address;
    } catch (_) {
      return null;
    }
  }

  // Определяем удаленное хранилище для модели по ее родителю (домену или пользователю).
  // Модель существует ровно в одном удаленном хранилище - том, которое указано в
  // поле storageKey родителя. Для доменов адрес может быть задан картой
  // пользователя (me.domainStorages, шаг 11 ред. 2): она приоритетна, легаси
  // Domain.storageKey - запасной маршрут. Кластер пользователя всегда
  // маршрутизируется по его собственному storageKey - карту он не читает
  // (User-модель и её реестр остаются в домашнем хранилище).
  RemoteStorage? _storageForModel(Model model) {
    if (model is Domain) {
      return _storageByKey(
        _domainStorageAddress(model.id) ?? model.storageKey,
      );
    }
    if (model is User) return _storageByKey(model.storageKey);
    final parent = _getParent(model);
    if (parent == null) return null;
    return _storageForModel(parent);
  }

  /// Хранилище кластера контейнера со строгой картой (шаг 11 ред. 2):
  /// явный адрес из [me.domainStorages] при неподключенном хранилище НЕ
  /// перебрасывается в «дом» - кластер домена лежит там, куда указывает
  /// карта; домой уехала бы правка в устаревшую копию (второй сервер -
  /// вторая правда). Фолбэк «дома» - только для легаси-адресов (карта не
  /// узнаёт про домен), как раньше.
  RemoteStorage? _storageForCluster(Model container) {
    final storage = _storageForModel(container);
    if (storage != null) return storage;
    if (container is Domain && _domainStorageAddress(container.id) != null) {
      return null;
    }
    return homeStorage();
  }

  /// Копия домена без ссылки на владельца (parents[myId]) - транспортная
  /// форма домена, маршрутизированного картой во второй инстанс (шаг 11,
  /// K4 дизайна: User-модель владельца на чужом сервере не реплицируется,
  /// обратной ссылки там не на что проверять). Ссылка живёт только
  /// локально; при чтении её восстанавливает [_reattachOwnerLinks].
  Domain _detachedDomainCopy(Domain domain) {
    final copy = domain.copyWith();
    final myId = this.myId;
    if (myId != null && myId.isNotEmpty) copy.parents.remove(myId);
    return copy;
  }

  /// Восстановить ссылку владельца (parents[myId]) у доменов, приехавших
  /// с удаленного хранилища: транспорт отдаёт домены второго инстанса без
  /// неё ([_detachedDomainCopy]). Локальная копия - источник истины: линк
  /// возвращается только доменам, у которых он БЫЛ (чужие домены, где я
  /// участник, а не владелец, остаются без него - иначе их следующая
  /// пачка потребовала бы мою User-модель на чужом сервере).
  Map<String, dynamic> _reattachOwnerLinks(Map<String, dynamic> items) {
    final myId = this.myId;
    if (myId == null || myId.isEmpty) return items;
    for (final entry in items.entries) {
      final model = entry.value;
      if (model is! Domain || model.parents.containsKey(myId)) continue;
      final local = _localStorage.getItem(id: entry.key);
      if (local is Domain && local.parents.containsKey(myId)) {
        model.parents[myId] = 'User';
      }
    }
    return items;
  }

  // Извлекаем домен для модели.
  Model? _getParent(Model model) {
    if (model is Domain || model is User) return model;
    Map<String, Model> parents = _localStorage.getItems(
      model.parents.keys.toList(),
    );
    while (parents.isNotEmpty) {
      Model? parent = parents.remove(parents.keys.first);
      if (parent is Domain || parent is User) {
        return parent;
      } else if (parent != null) {
        parents.addAll(_localStorage.getItems(parent.parents.keys.toList()));
      }
    }
    return null;
  }

  /// id ближайшего предка типа [T] по цепочке `parents` - ЛЮБОЙ глубины
  /// (Task -> TaskList -> Domain, Task -> Section -> TaskList -> Domain...).
  /// Тип связи объявлен в самой ссылке (`parents[id] = type`, см. Model.link),
  /// поэтому подгружать модели промежуточных предков нужно только чтобы идти
  /// дальше; сам предок может и не быть подгружен локально. Поиск в ширину:
  /// сначала прямые родители, затем их родители. Отсутствующие модели и циклы
  /// пропускаются. Хардкод цепочек типов не нужен - новые типы и вложенность
  /// работают сами.
  String? ancestorIdOf<T extends Model>(Model model, {int maxDepth = 16}) {
    final wanted = T.toString();
    final visited = <String>{model.id};
    var frontier = <Model>[model];
    for (var depth = 0; depth < maxDepth && frontier.isNotEmpty; depth++) {
      final next = <Model>[];
      for (final current in frontier) {
        for (final entry in current.parents.entries) {
          // Тип проверяем до visited: один id может быть объявлен разными
          // типами в разных связях (устаревшая ссылка) - нужная связь не
          // должна теряться из-за ранее пройденной чужой.
          if (entry.value == wanted) return entry.key;
          if (!visited.add(entry.key)) continue;
          final Model? parent = _localStorage.getItem(id: entry.key);
          if (parent != null) next.add(parent);
        }
      }
      frontier = next;
    }
    return null;
  }

  /// Ближайший предок типа [T] (см. [ancestorIdOf]); null, если предок не
  /// найден либо его модель не подгружена локально.
  T? findAncestor<T extends Model>(Model model) {
    final id = ancestorIdOf<T>(model);
    if (id == null) return null;
    final found = _localStorage.getItem(id: id);
    return found is T ? found : null;
  }

  // Кластеризуем модели по родителю (домену/пользователю): модельная иерархия
  // нужна и транспорту (маршрутизация записи/удаления), и слою реестров
  // (ассоциация изменений с реестрами - внедряется туда колбэком).
  Map<Model, Map<String, dynamic>> _clusterItemsByParent(
    Map<String, dynamic> items,
  ) {
    Map<Model, Map<String, dynamic>> paretnItems = {};
    // Кластер по ID родителя, а не по экземпляру: экземпляр из пачки и его
    // копия из ЛХ (прочитанная для детей) - разные объекты Equatable
    // (registryId мутируется в _getRegistries), и без слияния на каждый
    // родитель создавалось по два реестра - второй навсегда отрывался от
    // registryId в хранилище и ломал построение транзакций.
    Map<String, Model> parentById = {};
    for (var entry in items.entries) {
      final parent = _getParent(entry.value);
      if (parent != null) {
        final knownParent = parentById.putIfAbsent(parent.id, () => parent);
        paretnItems.putIfAbsent(
          knownParent,
          () => <String, dynamic>{},
        )[entry.key] = entry.value;
      } else {
        print(
          'No domain found for ${entry.value.runtimeType} ${entry.key}',
        ); // todo: handle users
      }
    }
    return paretnItems;
  }
}

/// Адаптер per-user секретов локального хранилища для mesh-сторов (D6):
/// `getUserSecrets`/`setUserSecrets` - схема Isar не меняется, ключи и
/// сопряжения живут в per-user боксах и переживают выход.
class _LocalStorageMeshSecrets implements MeshUserSecrets {
  _LocalStorageMeshSecrets(this._repo);

  final Repository _repo;

  @override
  Map<String, dynamic>? load(String userId) =>
      _repo.localStorage.getUserSecrets(userId);

  @override
  Future<void> save(String userId, Map<String, dynamic> secrets) =>
      _repo.localStorage.setUserSecrets(userId, secrets);
}
