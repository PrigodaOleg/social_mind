import 'dart:async';

import 'package:flutter/foundation.dart' show visibleForTesting;
import 'package:kinnee/repository/repository.dart';
import 'package:kinnee/remote_storage/remote_storage.dart';
import 'package:kinnee/repository/models/models.dart';
import 'package:firebase_auth/firebase_auth.dart';
import 'package:firebase_core/firebase_core.dart';
import 'package:firebase_database/firebase_database.dart' // https://firebase.google.com/docs/database/flutter/start
    hide Transaction; // имя нужно модели реестра, класс SDK здесь не используется

/// Нормализация list-полей ответа RTDB. Транспорт пишет непустые списки
/// словарём `{значение: ''}` (RTDB не хранит пустые списки), а вложенные -
/// массивами, которые после удалений читаются словарём с числовыми ключами
/// `{"0": "a", "2": "c"}`. Перед десериализацией обе формы превращаются
/// обратно в списки: `{id: ''}` / `{id: true}` -> ключи, `{"0": "a", "2": "c"}`
/// -> значения по порядку ключей.
///
/// Какие пути - списки, транспорту говорит фабрика модели
/// ([ModelFactory.jsonListPaths]): перечня имён полей моделей в транспорте
/// нет. Массивы и прочие map-поля (children, parents, approvals - значения
/// там не маркеры списка, ключи не индексы) не трогаются. Входной JSON не
/// мутируется.
Map<String, dynamic> normalizeRemoteLists(
  Map<String, dynamic> json,
  Iterable<String> paths,
) {
  List<String>? asList(dynamic value) {
    if (value is! Map) return null;
    final entries = value.entries.toList();
    if (entries.isEmpty) return const [];
    final allMarkers = entries.every(
      (e) => e.value == true || e.value == '' || e.value == null,
    );
    if (allMarkers) return entries.map((e) => e.key.toString()).toList();
    final indexed = <(int, String)>[];
    for (final e in entries) {
      final index = int.tryParse(e.key.toString());
      if (index == null) return null; // настоящий словарь, не список
      indexed.add((index, e.value.toString()));
    }
    indexed.sort((a, b) => a.$1.compareTo(b.$1));
    return indexed.map((x) => x.$2).toList();
  }

  /// Копия [source] со списком по [segments] (путь через '.') в форме
  /// списка; null - по пути нет словарь-формы. Промежуточные узлы копируются
  /// только вдоль изменённого пути.
  Map<String, dynamic>? normalizePath(
    Map<String, dynamic> source,
    List<String> segments,
  ) {
    final key = segments.first;
    if (segments.length == 1) {
      final list = asList(source[key]);
      return list == null ? null : {...source, key: list};
    }
    final nested = source[key];
    if (nested is! Map) return null;
    final normalized = normalizePath(
      Map<String, dynamic>.from(nested),
      segments.sublist(1),
    );
    return normalized == null ? null : {...source, key: normalized};
  }

  var normalized = json;
  for (final path in paths) {
    final result = normalizePath(normalized, path.split('.'));
    if (result != null) normalized = result;
  }
  return normalized;
}

/// Легаси-записи (старый клиент) пришли без поля `id`: accept писал статус
/// в `by-user/<uid>/` -> «Rejected unsafe invitation path», приглашение
/// навсегда pending, повторные тапы шли дублями domainJoin. Ключ ребёнка
/// в RTDB - и есть id записи; подставляем его, если id отсутствует.
Map<String, dynamic> withRemoteChildId(
  Map<String, dynamic> json,
  String? childKey,
) {
  final id = json['id'];
  if ((id is! String || id.isEmpty) &&
      childKey != null &&
      childKey.isNotEmpty) {
    json['id'] = childKey;
  }
  return json;
}

class FirebaseStorage extends RemoteStorage {
  FirebaseStorage();

  static const emailSuffix = '@a.aa';
  // Инициализация может не состояться (init() вернул false: нет Firebase-приложения
  // или битый instance). Все методы доступа к БД обязаны проверять флаг: чтение
  // `late database` без него кидает LateInitializationError, которое в release
  // роняет дерево виджетов (серый экран) вместо тихой деградации до офлайн-режима.
  bool _ready = false;
  late DatabaseReference database;
  late FirebaseApp app;

  /// Состояние соединения с RTDB по данным SDK (.info/connected):
  /// null - SDK ещё не ответил, false - соединения нет, true - есть.
  /// До первого события считаем соединённым: SDK присылает текущее значение
  /// сразу при подписке, а первая запись приложения уходит не раньше таймера
  /// синхронизации. Пессимистичный старт ломал записи сразу после init
  /// (эмуляторные тесты), не давая событию дойти.
  bool? _connected;
  final _connectionController = StreamController<bool>.broadcast();
  StreamSubscription? _connectionSubscription;

  /// Тестовый доступ к флагу соединения: в unit-тестах транспорт мокается
  /// на канале плагина, событий .info/connected не приходит.
  @visibleForTesting
  set debugConnected(bool? value) => _connected = value;

  /// Тестовый доступ к личности: в unit-тестах auth() не вызывается, а гейты
  /// записи и isReady требуют личность, доказанную в этом процессе.
  @visibleForTesting
  set debugAuthLogin(String? value) => _authLogin = value;

  /// Логин, под которым этот экземпляр успешно авторизован (auth или
  /// createUserAndAuth). Сессия Firebase Auth персистентна: currentUser
  /// переживает выход пользователя и перезапуск процесса, поэтому без
  /// доказанной в этом процессе личности isReady/записи недопустимы -
  /// сессия может оказаться сессией другого пользователя устройства
  /// (prod: POCO/P20/A15 17.12.2026, сценарий C офлайн -> онлайн).
  String? _authLogin;

  /// Поток состояния соединения: подписчик сразу получает текущее значение
  /// (если SDK уже ответил), затем изменения. Обычный broadcast терял первое
  /// значение - оно приходит в момент подписки на .info/connected, ещё до
  /// того, как репозиторий успевает слушать (диагностика на эмуляторе).
  @override
  Stream<bool> get connection => Stream<bool>.multi((controller) {
    if (_connected != null) controller.add(_connected!);
    final subscription = _connectionController.stream.listen(
      controller.add,
      onError: controller.addError,
      onDone: controller.close,
    );
    controller.onCancel = subscription.cancel;
  }, isBroadcast: true);

  @override
  bool get isConnected => _connected ?? true;

  @override
  bool get isAuthenticated =>
      _ready && FirebaseAuth.instanceFor(app: app).currentUser != null;

  @override
  String? get authLogin => _authLogin;

  /// Поверх базового (isConnected && isAuthenticated) требует и личности,
  /// доказанной в этом процессе: персистентная сессия Firebase Auth может
  /// остаться от другого пользователя устройства - сверять реестры и писать
  /// под ней нельзя (правило «User пишет только владелец»).
  @override
  bool get isReady => super.isReady && _authLogin != null;

  @override
  bool get canReadRegistries => isReady && _connected == true;

  /// Таймаут one-shot операции транспорта (чтения get() и подтверждаемой
  /// записи update/set). Гейт isReady - флаг момента проверки; сама операция
  /// привязывается к соединению на момент выполнения, и в окне замены сокета
  /// после реконнекта Future может не завершиться никогда (диагностика
  /// шага 14, iOS-симулятор: цикл синка молча завис на чтении сверки, и
  /// мьютекс синка молча держал все последующие циклы). Нет ответа за
  /// таймаут = операция не подтверждена: чтение - отказ, запись - «не
  /// подтверждена сервером»; репозиторий откладывает цикл и повторяет по
  /// собственному расписанию (30 с), не дожидаясь SDK.
  static const _opTimeout = Duration(seconds: 30);

  /// [RemoteStorageUnavailable] с кодом 'unavailable': ретрай по расписанию
  /// репозитория, а не «неизвестная ошибка».
  Future<T> _withTimeout<T>(Future<T> future, String what) =>
      future.timeout(_opTimeout, onTimeout: () {
        throw RemoteStorageUnavailable('unavailable', '$what timeout');
      });

  /// Запись вызывает только соединённый и авторизованный клиент. Правила
  /// RTDB требуют auth на любой записи: запрос без аккаунта обречён на
  /// permission-denied, а он для репозитория выглядит как «нет прав»
  /// (откат правок) или крутится бесконечной коллизией нового контейнера.
  void _ensureWritable() {
    if (!_ready) throw const RemoteStorageUnavailable('not-initialized');
    if (!isConnected) throw const RemoteStorageUnavailable('offline');
    // _authLogin == null: сессия унаследована (персистентность Firebase Auth),
    // личность в этом процессе не доказана - ждем авторизации.
    if (!isAuthenticated || _authLogin == null) {
      throw const RemoteStorageUnavailable('not-authenticated');
    }
  }

  /// Одна запись через update(). Completion SDK - не подтверждение сервера.
  /// Диагностика прод-сборки (POCO и A15, офлайн-логин): без сети Future
  /// оставался висеть, а после включения Wi-Fi SDK вытолкал отложенную запись
  /// без авторизации - правила ответили permission-denied, и репозиторий
  /// ушёл в бесконечную коллизию. Для путей без слушателя колбэк SDK вообще
  /// вызывается локально, как только запись применена к кэшу. Поэтому запись
  /// вызывает только соединённый и авторизованный клиент ([_ensureWritable]);
  /// ответ SDK ошибкой типизирован здесь.
  Future<void> _write(Map<String, Object?> updates) async {
    try {
      await _withTimeout(database.update(updates), 'write');
    } on FirebaseException catch (e) {
      // Пути отклонённого батча (только id моделей, без значений): без них
      // отказ мультипутевой записи в logcat неотличим - какой лист правил
      // не пустил. Значения не печатаем (могут содержать личные данные).
      print('write error (${e.code}): ${e.message}');
      print(
        'rejected batch paths (${updates.length}): ${updates.keys.toList()}',
      );
      if (e.code == 'permission-denied') {
        // Отказ без авторизованного пользователя - не «нет прав», а «нет
        // аккаунта»: транзакция ждёт регистрации, откат правок недопустим.
        // То же для личности, не доказанной в этом процессе: сессия может
        // быть чужой (персистентность Firebase Auth), её запись отклоняют
        // правила владельца - откат по «коллизии» был бы разрушительным.
        if (!isAuthenticated || _authLogin == null) {
          throw RemoteStorageUnavailable('not-authenticated', e.code);
        }
        // Отказано правилами доступа - репозиторий откатывает правки.
        throw RemoteStorageWriteCollision(e.code, 0);
      }
      // Сеть/сервер/токен: запись не подтверждена, транзакция остаётся
      // в очереди до следующего цикла.
      throw RemoteStorageUnavailable(e.code, e.message);
    } on RemoteStorageUnavailable {
      // Таймаут записи - не «unknown»: репозиторий различает коды
      // (ретрай 30 с, ждущие reconnect-коды). Пробрасываем как есть.
      rethrow;
    } catch (e) {
      print('Unknown Firebase Error: $e');
      throw RemoteStorageUnavailable('unknown', e.toString());
    }
  }

  void _listenConnection() {
    _connectionSubscription?.cancel();
    // Ошибки преобразования платформенных исключений FlutterFire бросаются
    // внутри трансформера broadcast-потока и уходят в зону как необработанные,
    // минуя onError (receiveGuardedBroadcastStream -> convertPlatformException
    // объявлен Never и бросает внутри обработчика потока). Регистрируем
    // подписку в guarded-зоне: необработанная ошибка доставки попадает в её
    // handler и не роняет изолят.
    runZonedGuarded(() {
      _connectionSubscription = database
          .child('.info/connected')
          .onValue
          .listen(
            (event) {
              final connected = event.snapshot.value == true;
              if (connected == _connected) return;
              _connected = connected;
              print(
                'FirebaseStorage: ${connected ? 'connected' : 'disconnected'}',
              );
              _connectionController.add(connected);
            },
            onError: (Object error) {
              print('FirebaseStorage: .info/connected error: $error');
            },
          );
    }, (error, stack) {
      print('FirebaseStorage: .info/connected unhandled: $error');
    });
  }

  /// Кик соединения: системный сигнал говорит «сеть есть», а собственный
  /// трекер сети SDK (.info/connected) может молчать минутами (ферма 18.12:
  /// после airplane-off соединение не восстанавливалось 6-10+ минут при
  /// рабочем Wi-Fi). Дальше всё идёт как обычно: событие .info/connected ->
  /// repository._onRemoteConnected. Идемпотентно; несколько инстансов на
  /// одном FirebaseApp безопасны.
  @override
  void goOnline() {
    // Без init `late database` кидает LateInitializationError (см. комментарий
    // у _ready) - неинициализированному хранилищу кик не нужен.
    if (!_ready) return;
    FirebaseDatabase.instanceFor(app: app).goOnline();
    _scheduleReconnectProbe();
  }

  /// Одноразовый листен-проба, будящая соединение, закрытое SDK за простой
  /// (interrupt connection_idle): goOnline() такой interrupt не снимает.
  ///
  /// Проба-чтение get() не годится: .info/connected отвечает ЛОКАЛЬНО из
  /// состояния репозитория - операции к сокету она не порождает и resume не
  /// происходит (CI-эмулятор, run 51419153108: после relogin офлайн-циклы
  /// кикали goOnline + get-пробу многократно, ни одного connected - транспорт
  /// навсегда disconnected, сьют каскадил). ЛИСТЕН на реальный путь -
  /// операция, требующая сервера: SDK снимает idle-интеррапт и открывает
  /// сокет, .info/connected привозит true, дальше - штатный
  /// _onRemoteConnected. Путь под правилами models/$mid: авторизованно -
  /// тихое пустое значение (узла нет), анонимно - permission-denied в
  /// onError; оба исхода доказывают, что сокет открылся. Слушатель
  /// одноразовый: снимается после первого события/ошибки.
  void _scheduleReconnectProbe() {
    _cancelReconnectProbe();
    late final StreamSubscription<DatabaseEvent> sub;
    sub = database.child('models/__connection_probe__').onValue.listen(
          (_) => _cancelReconnectProbe(sub),
          onError: (Object e) {
            print('FirebaseStorage: reconnect probe failed: $e');
            _cancelReconnectProbe(sub);
          },
        );
    _reconnectProbe = sub;
  }

  StreamSubscription<DatabaseEvent>? _reconnectProbe;

  void _cancelReconnectProbe([StreamSubscription<DatabaseEvent>? sub]) {
    // Повторный кик заменяет пробу новой: отменять имеет право только
    // владелец актуальной подписки (иначе погасили бы чужую).
    if (sub != null && !identical(_reconnectProbe, sub)) return;
    _reconnectProbe?.cancel();
    _reconnectProbe = null;
  }

  /// Публичные параметры подключения проекта из QR storageJoin (шаг 11
  /// ред. 2, K2): все обязательны, без любого подключение второго инстанса
  /// не начинается - фолбэка на дефолтное приложение нет.
  static const requiredConnectParams = <String>{
    'apiKey',
    'appId',
    'messagingSenderId',
    'databaseURL',
  };

  @override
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
      print('FirebaseStorage: invalid instance (project id): $instance');
      return false;
    }
    if (params != null) {
      // Второй инстанс («тип@инстанс», шаг 11 ред. 2): именованное приложение
      // с параметрами из QR. БЕЗ фолбэка на дефолт: раньше незнакомый инстанс
      // молча подменялся дефолтным приложением (его projectId не совпадает с
      // инстансом) - запись уезжала на свой, а не на предложенный сервер.
      // Обязательные параметры: конфигурация проекта публична, но неполная -
      // не повод молча подключаться не туда.
      final missing = requiredConnectParams
          .where((key) => (params[key] ?? '').isEmpty)
          .toList();
      if (missing.isNotEmpty) {
        print(
          'FirebaseStorage: connect params for $instance miss $missing - rejected',
        );
        return false;
      }
      final databaseUrl = params['databaseURL']!;
      final url = Uri.tryParse(databaseUrl);
      // https-эндпоинт Firebase (firebasedatabase.app / firebaseio.com);
      // http разрешен только локальному эмулятору (e2e, EMULATOR_*).
      final localhost = url != null &&
          url.scheme == 'http' &&
          const ['localhost', '127.0.0.1', '10.0.2.2'].contains(url.host);
      final firebaseHost = url != null &&
          url.scheme == 'https' &&
          (url.host.endsWith('.firebasedatabase.app') ||
              url.host.endsWith('.firebaseio.com'));
      if (url == null || url.host.isEmpty || !(localhost || firebaseHost)) {
        print(
          'FirebaseStorage: invalid databaseURL for $instance: $databaseUrl',
        );
        return false;
      }
      final options = FirebaseOptions(
        apiKey: params['apiKey']!,
        appId: params['appId']!,
        messagingSenderId: params['messagingSenderId']!,
        projectId: instance,
        databaseURL: databaseUrl,
      );
      final name = (appName == null || appName.isEmpty) ? instance : appName;
      try {
        app = Firebase.app(name);
        // Приложение уже зарегистрировано (повторное подключение): параметры
        // обязаны совпадать - известный инстанс с другими params - отказ (K6).
        if (!_sameOptions(app.options, options)) {
          print(
            'FirebaseStorage: app "$name" already exists with different params - rejected',
          );
          return false;
        }
      } catch (_) {
        try {
          app = await Firebase.initializeApp(name: name, options: options);
        } catch (e) {
          print('FirebaseStorage: cannot create app "$name" for $instance: $e');
          return false;
        }
      }
      database = FirebaseDatabase.instanceFor(app: app).ref();
      _ready = true;
      _listenConnection();
      return true;
    }
    // «Домашний» слот: приложение ищем по имени инстанса (e2e-харнесс
    // регистрирует Firebase.initializeApp(name: instance)) или по projectId;
    // если такого нет - фолбэк на дефолтное приложение: main.dart
    // инициализирует Firebase БЕЗ name ([DEFAULT]), т.к. name: projectId
    // ломает web без dart-define. Без фолбэка на свежем устройстве
    // Firebase.app(instance) кидает no-app, tryLogin падает с
    // необработанным исключением и логин существующего пользователя
    // никогда не завершается переходом на /home.
    try {
      // Точное совпадение по имени приоритетнее совпадения по projectId:
      // на android с google-services авто-инициализацией [DEFAULT] имеет
      // projectId == instance, и совпадение по projectId затеняло бы
      // именованное приложение, зарегистрированное е2е-харнессом (auth
      // уходило в прод, а не в эмулятор).
      app = Firebase.apps.firstWhere(
        (a) => a.name == instance,
        orElse: () => Firebase.apps.firstWhere(
          (a) => a.options.projectId == instance,
          orElse: () => Firebase.app(),
        ),
      );
    } catch (e) {
      print('FirebaseStorage: no Firebase app for instance "$instance": $e');
      return false;
    }
    database = FirebaseDatabase.instanceFor(app: app).ref();
    _ready = true;
    _listenConnection();
    return true;
  }

  /// Совпадают ли наборы параметров подключения (сравнение известных
  /// полей [FirebaseOptions]; неизвестные поля SDK-версии не учитываются).
  static bool _sameOptions(FirebaseOptions a, FirebaseOptions b) =>
      a.apiKey == b.apiKey &&
      a.appId == b.appId &&
      a.messagingSenderId == b.messagingSenderId &&
      a.projectId == b.projectId &&
      a.databaseURL == b.databaseURL;

  static final RegExp _projectIdRegExp = RegExp(r'^[A-Za-z0-9_-]+$');

  @override
  Future<bool> createUserAndAuth(
    String login,
    String password, {
    String? claim,
  }) async {
    if (!_ready) {
      print('FirebaseStorage: not initialized, createUserAndAuth skipped');
      return false;
    }
    final auth = FirebaseAuth.instanceFor(app: app);
    try {
      UserCredential userCredential = await auth.createUserWithEmailAndPassword(
        email: '$login$emailSuffix',
        password: password,
      );
      if (claim != null) {
        await auth.currentUser?.updateDisplayName(claim);
        await auth.currentUser?.getIdToken(true);
      }
      final created = userCredential.user != null;
      if (created) _authLogin = login;
      return created;
    } on FirebaseAuthException catch (e) {
      if (e.code == 'email-already-in-use') {
        throw UserAlreadyExistException();
      }
      throw AuthNetworkException(e.message ?? e.code);
    } catch (e) {
      throw AuthNetworkException(e.toString());
    }
  }

  @override
  Future<bool> auth(String login, String password) async {
    if (!_ready) {
      print('FirebaseStorage: not initialized, auth skipped');
      return false;
    }
    final auth = FirebaseAuth.instanceFor(app: app);
    try {
      UserCredential userCredential = await auth.signInWithEmailAndPassword(
        email: '$login$emailSuffix',
        password: password,
      );
      final signedIn = userCredential.user != null;
      if (signedIn) _authLogin = login;
      return signedIn;
    } on FirebaseAuthException catch (e) {
      if (e.code == 'invalid-credential' ||
          e.code == 'wrong-password' ||
          e.code == 'user-not-found') {
        throw InvalidCredentialException();
      }
      throw AuthNetworkException(e.message ?? e.code);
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
      print('FirebaseStorage: not initialized, updateUserPassword skipped');
      return false;
    }
    final auth = FirebaseAuth.instanceFor(app: app);
    // Переавторизуемся со старым паролем и меняем его на новый
    final credential = EmailAuthProvider.credential(
      email: '$login$emailSuffix',
      password: oldPassword,
    );
    final user = auth.currentUser;
    if (user == null) return false;
    await user.reauthenticateWithCredential(credential);
    await user.updatePassword(newPassword);
    return true;
  }

  @override
  Future<void> signOut() async {
    // Сессия Firebase Auth персистентна: без signOut она переживает выход,
    // и следующий логин (особенно офлайн, где signIn/createUser не отвечают)
    // наследует личность предыдущего пользователя устройства.
    _authLogin = null;
    await FirebaseAuth.instanceFor(app: app).signOut();
  }

  @override
  Future<dynamic> getItem({required String id}) async {
    // Get item by ID
    // Пустой id даёт путь 'models/' - чтение УЗЛА /models, запрещённое
    // правилами (`.read` есть только на models/$mid): каждый такой вызов -
    // permission-denied в логе. Пустые id приходят из list-полей с дефолтом
    // '' и подписок с id ?? ''.
    if (id.isEmpty) return null;
    if (!_ready) {
      print('FirebaseStorage: not initialized, getItem($id) skipped');
      return;
    }
    try {
      final snapshot =
          await _withTimeout(database.child('models/$id').get(), 'model read');
      if (snapshot.exists) {
        var json = Map<String, dynamic>.from(snapshot.value as Map);
        if (!json.containsKey('type')) return;
        final type = json['type'];
        final factory = type is String && type.isNotEmpty && type.length <= 64
            ? models[type]
            : null;
        if (factory != null) {
          return factory(normalizeRemoteLists(json, factory.jsonListPaths));
        }
        if (factory == null && type is String && type.isNotEmpty) {
          // Мусорный/новый тип (шаг 22: правила типы не проверяют): клиент
          // пропускает модель как раньше, но молчание неотличимо от сбоя -
          // называем тип (валидированной длины, не содержимое) и id.
          print('FirebaseStorage: Unknown model type \'$type\' '
              'for model $id - skipped');
        } else {
          // Недоверенное значение type (не строка / пустая / длиннее
          // допустимого): в лог не интерполируется (log forging) - только
          // факт и id.
          print('FirebaseStorage: Unknown model type (invalid envelope) '
              'for model $id - skipped');
        }
        return;
      }
    } catch (error) {
      // Отказ чтения называет id: без него отказ на корне /models в logcat
      // неотличим. id не является личными данными.
      print('FirebaseStorage: getItem($id) error: $error');
    }
    return;
  }

  @override
  Future<Map<String, Model>> getItems(List ids) async {
    // Get items by list of IDs
    Map<String, Model> items = {};
    if (!_ready) {
      print(
        'FirebaseStorage: not initialized, getItems(${ids.length}) skipped',
      );
      return items;
    }
    // Чтение - только get(), никаких подписок на модели: слушатель на пути
    // модели менял бы для SDK момент завершения записи (см. _write -
    // «путь без слушателя»), отладочная onChildChanged-подписка на первый id
    // к тому же утекала (не отменялась, на каждый вызов), а с закрытыми
    // правилами её отказ (анонимное чтение после выхода) падал
    // необработанной ошибкой. Изменения и так приходят через реестры.
    // Пустые id (list-поля с дефолтом '', подписки с id ?? '') не читаем:
    // getItem('') обращался бы к узлу /models целиком.
    final wanted =
        ids.whereType<String>().where((id) => id.isNotEmpty).toList();
    for (var id in wanted) {
      var item = await getItem(id: id);
      if (item != null) {
        items.addAll({id: item});
      }
    }
    return items;
  }

  @override
  Future<int> saveItems(
    Map<String, dynamic> items, {
    Map<String, Map<String, Set<String>>> deletions = const {},
  }) async {
    // https://firebase.google.com/docs/database/flutter/read-and-write
    // 15.12.2024
    // Тут надо не забыть обрабатывать ошибки связи с базой, ошибки прав доступа или правил работы с объектами.
    // Также считаем, что у нас работает контракт - если эта функция выполнилась, то все элементы сохранены.
    // В подтверждение этого возвращаем количество элементов, которое было сохранено.
    // Конечно, это плохой контракт. Возвращать нужно не количество, а конкретные идентификаторы.
    // А также идентификаторы, которые сохранить не удалось.
    // todo: переделать на возврат идентификаторов (структуру или класс с успешными, неуспешными и ошибками)

    // 14.10.2025
    // Оказалось, что у нас есть 2 проблемы.
    // 1. При записи перетирается весь объект. То есть, если зайти от одного пользователя
    //    с нескольких устройств, то на одном не видно изменений другого. Изменения первого
    //    полностью перетирают весь объект в то состояние которое было на нем. А изменения второго
    //    соответственно то же самое.
    // 2. Репозиторий не предоставляет событий на изменения пользователя. Это скорее проблема
    //    архитектуры, поскольку никто не подписан именно на изменения пользователя.
    //    Плюс не реализован механизм уведомлений от удаленного репозитория. Для этого планируется
    //    использовать пуш-уведомления.

    // 20.10.2025
    // Попробуем писать простые поля и списки по отдельности

    // Контракт: число возвращается только при подтверждённой сервером записи,
    // иначе - типизированное исключение (RemoteStorageUnavailable или
    // RemoteStorageWriteCollision). Раньше «не инициализировано» и любые
    // ошибки, кроме permission-denied, печатались и возвращали items.length:
    // репозиторий считал транзакцию залитой и чистил очередь.
    _ensureWritable();
    final Map<String, Object?> updates = {};
    for (dynamic item in items.values) {
      if (item is Model) {
        for (MapEntry<String, dynamic> field in item.toJson().entries) {
          // Map-поля (children/parents и т.п.) пишем поключево: запись узла
          // целиком затирала ключи, добавленные параллельным писцом (e2e
          // acquaintance: пачка сканера перезаписала children домена без
          // задачи инициатора -> у задачи пропал бэклинк -> следующая пачка
          // отвергалась правилами parents/$pid). Удаления (unlink,
          // removeTask)Repository доносит отдельно: tombstones - map
          // {modelId: {field: {ключи}}} от базы ребейза; транспорт не знает
          // прежнего состояния моделей.
          if (field.value is Map) {
            (field.value as Map).forEach((key, value) {
              updates['models/${item.id}/${field.key}/$key'] = value;
            });
            continue;
          }
          if (field.value is List) {
            for (String value in field.value) {
              updates['models/${item.id}/${field.key}/$value'] = '';
            }
          } else {
            updates['models/${item.id}/${field.key}'] = field.value;
          }
        }
        // Tombstones: удалённые ключи map-полей пишутся null (удаление
        // узла в RTDB).
        deletions[item.id]?.forEach((field, keys) {
          for (final key in keys) {
            updates['models/${item.id}/$field/$key'] = null;
          }
        });
      }
      if (item is Registry) {
        updates['registries/${item.id}/metadata'] = item.metadata.toJson();
        int lastTransactionIndex = item.transactions.keys.last;
        updates['registries/${item.id}/lastIdx'] = lastTransactionIndex;
        for (MapEntry<String, dynamic> field
            in item.transactions[lastTransactionIndex]!.toJson().entries) {
          if (field.value is List) {
            for (String value in field.value) {
              updates['registries/${item.id}/transactions/$lastTransactionIndex/${field.key}/$value'] =
                  '';
            }
          } else {
            updates['registries/${item.id}/transactions/$lastTransactionIndex/${field.key}'] =
                field.value;
          }
        }
      }
    }
    await _write(updates);
    return items.length;
  }

  @override
  Future<int> deleteItems(Map<String, dynamic> items) async {
    // for (dynamic item in items.values) {
    //   database.child('models/${item.id}').remove();
    // }
    // Тот же контракт, что у saveItems. Раньше update() не ожидался: удаление
    // офлайн «проходило» мгновенно, локальная модель стиралась, а в remote
    // оставалась и воскрешала при следующем чтении.
    _ensureWritable();
    Map<String, Object?> updates = {};
    for (dynamic item in items.values) {
      updates['models/${item.id}'] = null;
    }
    await _write(updates);
    return items.length;
  }

  @override
  void dispose() {
    _connectionSubscription?.cancel();
    _connectionSubscription = null;
    _cancelReconnectProbe();
    if (!_connectionController.isClosed) _connectionController.close();
  }

  @override
  Future<Registry?> readRegistry(String id, {int count = 1}) async {
    if (!_ready) {
      // Не «реестра нет», а «чтение не удалось»: сверка реестров различает
      // эти случаи (ошибка = отмена, null = сброс локальной копии).
      throw const RemoteStorageUnavailable('not-initialized');
    }
    if (!isReady) {
      // Чтение без соединённого аккаунта отвечает permission-denied, который
      // нельзя отличить от «реестра нет» - а null здесь запускает
      // деструктивный сброс локальной копии. Отказ чтения = ошибка.
      // Подтверждённое соединение для сверки отдельно проверяет
      // canReadRegistries (isReady плюс _connected == true).
      throw const RemoteStorageUnavailable('not-authenticated');
    }
    final metaRef = database.child('registries/$id/metadata');
    final lastIdxRef = database.child('registries/$id/lastIdx');
    final List<DataSnapshot> snapshots = await _withTimeout(
      Future.wait([
        metaRef.get(),
        lastIdxRef.get(),
      ]),
      'registry head read',
    );
    final metaValue = snapshots[0].value;
    if (metaValue is! Map) return null; // реестра еще нет в удаленном хранилище
    final Map<String, dynamic> registry = {
      'metadata': Map<String, dynamic>.from(metaValue),
      'transactions': <String, dynamic>{},
    };
    // Голова реестра - скаляр lastIdx, который транспорт пишет той же
    // мультипутевой записью, что и транзакции. Выводить голову из ключей
    // limit-запроса нельзя: узел transactions хранится RTDB-массивом,
    // ключи ограниченной выборки - позиции в выборке, а не индексы
    // транзакций (прод-инцидент 17.12.2026, POCO: limitToLast(1) вернул
    // ребёнка с ключом "0" при серверной голове 2 - ложный "ahead"
    // сверки, деструктивный сброс подтверждённых строк, отказ батча
    // правилами). Поэтому транзакции читаются адресно, по индексам
    // from..lastIdx: путь возвращает ровно ту запись, что стоит под этим
    // индексом. «Одного запроса на окно» в RTDB не существует (мультиpath
    // есть только у записи), так что число GET равно ширине окна, которую
    // задаёт вызывающий (окно ограничено сверху - см. ниже).
    final lastIdxValue = snapshots[1].value;
    final int? lastIdx = lastIdxValue is int
        ? lastIdxValue
        : lastIdxValue is String ? int.tryParse(lastIdxValue) : null;
    if (lastIdx != null && lastIdx >= 0) {
      // Потолок окна: даже вызов с count на миллион читает не больше ста
      // последних транзакций - хвост семантики «последние count» сохранён.
      final window = count < 1 ? 1 : (count > 100 ? 100 : count);
      final from = lastIdx - window + 1 < 0 ? 0 : lastIdx - window + 1;
      final List<DataSnapshot> transactions = await _withTimeout(
        Future.wait([
          for (var idx = from; idx <= lastIdx; idx++)
            database.child('registries/$id/transactions/$idx').get()
        ]),
        'registry transactions read',
      );
      for (var i = 0; i < transactions.length; i++) {
        final snapshot = transactions[i];
        if (!snapshot.exists) continue;
        final value = snapshot.value;
        // Транспорт пишет changes словарём (правила читают его по ключу):
        // до разбора - в список по декларации модели реестра.
        registry['transactions']['${from + i}'] = value is Map
            ? normalizeRemoteLists(
                Map<String, dynamic>.from(value),
                Transaction.jsonListPaths,
              )
            : value;
      }
    }
    return Registry.fromJson(registry);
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
        print('readRegistry($id) error: $e');
      }
    }
    return registries;
  }

  @override
  Stream<RegistryChangeEvent> watchRegistries(List<String> ids) {
    final controller = StreamController<RegistryChangeEvent>();
    if (!_ready) {
      print('FirebaseStorage: not initialized, watchRegistries skipped');
      // Закрытый stream: подписчики не повиснут в ожидании событий.
      controller.close();
      return controller.stream;
    }
    final subscriptions = <StreamSubscription>[];
    // Имена реестров - не личные данные; путь отказавшей подписки в logcat
    // иначе неотличим (SyncTree пишет только у нативных слушателей).
    print('FirebaseStorage: watchRegistries([${ids.join(",")}])');
    // Одна зона на весь вызов: ошибки конвертации FlutterFire
    // (convertPlatformException объявлен Never и бросает внутри трансформера
    // broadcast-потока, мимо onError) уходят в её handler и маршрутизируются
    // обычному onError слушателя потока - восстановление подписок реестра в
    // repository.dart живёт на addError.
    runZonedGuarded(() {
      for (final id in ids) {
        // Пустой id дал бы путь registries//lastIdx - мусор вместо подписки.
        if (id.isEmpty) continue;
        // Подписываемся на lastIdx - минимальный набор путей, чтобы не
        // спамить подписками на все транзакции.
        subscriptions.add(
          database
              .child('registries/$id/lastIdx')
              .onValue
              .listen((event) {
                final value = event.snapshot.value;
                int? lastIndex;
                if (value is int) lastIndex = value;
                if (value is String) lastIndex = int.tryParse(value);
                controller.add(RegistryChangeEvent(id, lastIndex));
              }, onError: controller.addError),
        );
      }
    }, (error, stack) {
      controller.addError(error);
    });
    controller.onCancel = () {
      for (final sub in subscriptions) {
        sub.cancel();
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
    // Контракт в форме bool: true - сервер подтвердил (push_tokens,
    // приглашения). Без аккаунта не пишем: запрос обречён, а повтора у
    // raw-записей нет (см. _writeConfirmed). merge - мультипутевая запись
    // (update): отсутствующие в json ключи остаются на месте.
    return _writeConfirmed(
      () => merge
          ? database.child(path).update(json)
          : database.child(path).set(json),
    );
  }

  @override
  Future<bool> saveRawChild(String path, Object? value) async {
    // set() с примитивом: RTDB хранит его как значение листа (правила
    // проверяют newData.isBoolean()/val() на этом узле).
    return _writeConfirmed(() => database.child(path).set(value));
  }

  /// Запись через [write] без авторизованного пользователя не делается:
  /// правила отвечали бы отказом, а у raw-записей (приглашения, токены) нет
  /// очереди с повтором. Без сети, но с аккаунтом - как раньше: SDK ставит
  /// запись в свою очередь и доносит после переподключения. Подтверждение
  /// сервером -> true, иначе false.
  Future<bool> _writeConfirmed(Future<void> Function() write) async {
    try {
      // Личность, не доказанная в этом процессе (унаследованная сессия),
      // приравнивается к «нет аккаунта»: raw-запись под чужой сессией
      // правила отвергнут, а очереди с повтором у raw-записей нет.
      if (!_ready || !isAuthenticated || _authLogin == null) {
        throw RemoteStorageUnavailable(
          _ready ? 'not-authenticated' : 'not-initialized',
        );
      }
      await _withTimeout(write(), 'raw write');
      return true;
    } on RemoteStorageUnavailable catch (e) {
      print('FirebaseStorage: write deferred (${e.code})');
      return false;
    } on FirebaseException catch (e) {
      print('FirebaseStorage: write rejected (${e.code}): ${e.message}');
      return false;
    } catch (e) {
      print('Unknown Firebase Error: $e');
      return false;
    }
  }

  @override
  Future<Map<String, dynamic>?> readRaw(String path) async {
    if (!_ready) {
      print('FirebaseStorage: not initialized, readRaw($path) skipped');
      return null;
    }
    try {
      final snapshot = await database.child(path).get();
      if (snapshot.exists) {
        return Map<String, dynamic>.from(snapshot.value as Map);
      }
    } catch (e) {
      print('readRaw error: $e');
    }
    return null;
  }

  @override
  Future<List<Map<String, dynamic>>> readRawPrefix(String pathPrefix) async {
    if (!_ready) {
      print(
        'FirebaseStorage: not initialized, readRawPrefix($pathPrefix) skipped',
      );
      return const [];
    }
    final result = <Map<String, dynamic>>[];
    try {
      final snapshot = await database.child(pathPrefix).get();
      if (snapshot.exists) {
        for (final child in snapshot.children) {
          if (child.value is Map) {
            result.add(
              withRemoteChildId(
                Map<String, dynamic>.from(child.value as Map),
                child.key,
              ),
            );
          }
        }
      }
    } catch (e) {
      print('readRawPrefix error: $e');
    }
    return result;
  }
}
