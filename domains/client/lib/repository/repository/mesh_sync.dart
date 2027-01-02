/// Интеграция MeshStorage с репозиторием (шаг 51, D11) — по образцу
/// [Exposition]: класс над экземпляром Repository, публичный API + узкие
/// крючки. Mesh остаётся ВНЕ `_remoteStorages` (D9): облако подтверждает,
/// mesh ускоряет (D4).
///
/// Три направления (раздел 2.3 дизайна):
///   - **Релея**: пир объявляет головы ([MeshStorage.announces]) → входящий
///     конвейер реестров ([Repository.onRemoteRegistryChange]) с чтением
///     хвоста и моделей ИЗ ПИРА; отдача — [MeshEnvelopeProvider] отдаёт
///     свои подтверждённые строки и модели; исходящие объявления — после
///     подтверждённого облаком цикла (только они, D4).
///   - **Пересылка**: при отложенном облаке ([RemoteStorageUnavailable] и
///     выход без хранилищ) свои правки из очереди уходят пиру напрямую —
///     последняя версия модели + база (снимок head-пакета очереди истории).
///   - **Приём пакета пересылки** (PR 4 — полный набор правил 2.5):
///     нет ожидающей правки И состояние равно базе — применить и поставить
///     в очередь; есть ожидающая правка или состояние разошлось с базой —
///     полевой 3-way ребейз ([Repository.rebaseModelForMesh], база —
///     head-пакет отправителя через `getHistoryHeadItem`); одно поле
///     изменили обе стороны — остаётся своё получателя (правило 3) или
///     подтверждённое (правило 4), слушатели конфликта уведомляются,
///     окончательно решит облако; новая модель — только с известным
///     родителем (правило 5); повторы отсекаются по `ref`, эхо — по
///     равенству состояний; принятое от пира не переотправляется ему
///     обратно (правило 8). Пакеты обрабатываются по одному (сериализация:
///     окно «решение → очередь» у параллельных пакетов — находка ревью PR 3).
///
/// Сбои mesh — только в лог (D12), облачный цикл от mesh не зависит.
library;

import 'dart:async';

import 'package:kinnee/repository/mesh/mesh.dart';
import 'package:kinnee/repository/models/models.dart';
import 'package:kinnee/remote_storage/firebase_realtime_database.dart';

import 'repository.dart';

/// Окно хвоста (раздел 2.3): как у облачного входящего конвейера.
const int kMeshTailWindow = 100;

/// Ёмкость дедупа пакетов пересылки: повторы приходят только от ретраев
/// отправителя, долгоживущий кольцевой буфер покрывает их с запасом.
const int kMeshSeenRefCapacity = 512;

class MeshSync {
  MeshSync(this._repo, this._mesh);

  final Repository _repo;

  /// Активный экземпляр mesh (репозиторий ходит в пира через него).
  MeshStorage get storage => _mesh;

  final MeshStorage _mesh;

  StreamSubscription<MeshAnnouncement>? _announcesSub;
  // Объявления обрабатываются по одному (последовательный воркер): Hello
  // несёт головы всех кластеров сразу - без очереди два устройства
  // запускали бы десятки параллельных входящих конвейеров.
  Future<void> _announceChain = Future<void>.value();

  // Пакеты пересылки тоже обрабатываются по одному (PR 4, находка ревью
  // PR 3): решение «применить/пропустить» читает исходящие очереди и
  // локальное состояние, а после решения мутирует их - у параллельных
  // пакетов окно между решением и очередью сходилось к последнему
  // состоянию (потеря промежуточной правки). 3-way приём читает-мутирует
  // тем же образом - та же сериализация.
  Future<void> _packageChain = Future<void>.value();

  /// Реестры, подтверждённые облаком В ЭТОЙ СЕССИИ процесса (D4):
  /// исходящие объявления идут только по ним.
  final Set<String> _confirmedRegistries = {};

  /// Счётчик пакетов пересылки (ref уникален в рамках отправителя).
  int _forwardSeq = 0;

  /// Одновременно один пакет пересылки: очередь владельцем не становится,
  /// но дублировать пачку при двух отложенных циклах подряд не нужно.
  Future<void>? _forwardInFlight;

  /// Дедуп принятых пакетов (идемпотентность по `ref`, 2.5).
  final Set<String> _seenPackageRefs = {};

  /// Состояния, принятые по mesh (правило 8, снятие эха): модель ->
  /// устройство-источник -> JSON. Принятое от пира не переотправляется ему
  /// обратно; отметка живёт, пока правка модели стоит в исходящей очереди
  /// (см. [_pruneReceivedStates]).
  final Map<String, Map<String, dynamic>> _receivedViaMesh = {};

  /// Фабрики моделей для разбора конвертов (тот же канонический JSON, что
  /// едет в облако, D1). Неизвестный тип = отказ конверта (D8).
  static final Map<String, ModelFactory> _factories =
      FirebaseStorage().models;

  // -- Посадка -------------------------------------------------------------

  /// Подключает потоки mesh к репозиторию. Вызывается один раз при создании
  /// пары (Repository создаёт MeshSync сам).
  void attach() {
    _mesh.serve(_MeshRepositoryProvider(this));
    _announcesSub = _mesh.announces.listen(
      _onAnnouncement,
      onError: (Object error) => alphaLog('mesh.announces.failed', error: error),
    );
  }

  /// Догон по LAN (D10): discovery и hello к известным пирам.
  Future<void> wake() async {
    try {
      await _mesh.wake();
    } on Object catch (e) {
      meshLog('mesh wake failed', e);
    }
  }

  // -- Релея, исходящая ------------------------------------------------------

  /// Отмечает реестры, подтверждённые облаком в этой сессии (вызывается
  /// репозиторием после успешной записи и после входящих из облака).
  void noteConfirmedRegistries(Iterable<String> registryIds) =>
      _confirmedRegistries.addAll(registryIds);

  /// Объявляет пирам головы подтверждённых в этой сессии реестров (D4).
  /// Консультативно: устаревшие объявления получатель отсекает по голове.
  Future<void> announceConfirmedHeads() async {
    if (_confirmedRegistries.isEmpty || !_mesh.isStarted) return;
    final heads = <MeshRegistryHead>[];
    for (final rid in List<String>.of(_confirmedRegistries)) {
      final head = _headOf(rid);
      if (head != null) heads.add(head);
    }
    if (heads.isEmpty) return;
    try {
      await _mesh.announce(heads);
      // Объявленные головы больше не «новость»: не объявляем их снова
      // после каждого цикла (набор наполняется новыми подтверждениями).
    } on Object catch (e) {
      // нет готовых пиров и т.п. — объявления некритичны
      meshLog('mesh announce failed', e);
    }
  }

  /// Голова локального реестра (для Hello/объявлений).
  MeshRegistryHead? _headOf(String registryId) {
    try {
      final registry = _repo.localStorage.getRegistry(id: registryId, count: 1);
      if (registry == null || registry.transactions.isEmpty) return null;
      final last = registry.lastTransaction;
      return MeshRegistryHead(
        registryId: registryId,
        lastIdx: registry.lastTransactionIndex ?? -1,
        lastHash: last?.tHash(),
      );
    } on Object catch (e) {
      meshLog('mesh head read failed', e);
      return null;
    }
  }

  /// Головы всех кластеров устройства (me + домены, D2) для Hello — пирам,
  /// которым эти кластеры разрешены (D8).
  List<MeshRegistryHead> helloHeads({String? deviceId}) {
    if (deviceId != null && !clustersAllowedFor(deviceId)) return const [];
    final heads = <MeshRegistryHead>[];
    for (final registryId in _clusterRegistryIds()) {
      final head = _headOf(registryId);
      if (head != null) heads.add(head);
    }
    return heads;
  }

  /// Реестры кластеров me + его доменов — тот же набор, что собирает
  /// updateRegistryWatches для подписок (без маршрутизации по хранилищам).
  Set<String> _clusterRegistryIds() {
    final ids = <String>{};
    try {
      final meUser = _repo.me;
      final meRegistryId = _registryIdOf(meUser);
      if (meRegistryId.isNotEmpty) ids.add(meRegistryId);
      for (final domainId in meUser.domainsIds) {
        final domain = _repo.localStorage.getItem(id: domainId);
        if (domain is Domain) {
          final registryId = _registryIdOf(domain);
          if (registryId.isNotEmpty) ids.add(registryId);
        }
      }
    } on Object {
      // me ещё не прочитан (ранний старт) — голов нет.
    }
    return ids;
  }

  /// id реестра контейнера: поле модели, при пустом - локальные строки по
  /// parentId (те же два источника, что у подписок реестров).
  String _registryIdOf(Model container) {
    final String known;
    if (container is Domain) {
      known = container.registryId;
    } else if (container is User) {
      known = container.registryId;
    } else {
      return '';
    }
    if (known.isNotEmpty) return known;
    return _repo.localStorage
            .getRegistry(parentId: container.id, count: 1)
            ?.id ??
        '';
  }

  // -- Релея, входящая -------------------------------------------------------

  void _onAnnouncement(MeshAnnouncement announcement) {
    final run = _announceChain.then((_) async {
      for (final head in announcement.heads) {
        try {
          await _repo.onRemoteRegistryChange(
            head.registryId,
            remoteLastIdx: head.lastIdx,
            meshDeviceId: announcement.deviceId,
          );
        } on Object catch (e) {
          alphaLog('mesh.registry_change.failed', id: head.registryId, error: e);
        }
      }
    });
    _announceChain = run.then((_) {}, onError: (Object _) {});
  }

  // -- D8, отправитель: какому пиру какие кластеры ---------------------------

  /// Фильтр отправителя (D8, расширяемый контракт PR 4): v1 — все кластеры
  /// СВОИМ устройствам (сопряжение и протокол уже отбивают чужой userId);
  /// v2 сузит набор по `participantsIds` общего домена. Неизвестный пир —
  /// запрет (defense in depth: сессия без записи пира конвертов не получает).
  bool clustersAllowedFor(String deviceId) {
    if (_repo.myId == null) return false;
    for (final peer in _mesh.peersSnapshot) {
      if (peer.deviceId == deviceId) return peer.userId == _repo.myId;
    }
    return false;
  }

  // -- Релея, отдача ---------------------------------------------------------

  /// Хвост реестра с моделями (запрос пира). Реестр с чужим parentId не
  /// отдаётся: метаданные сверяются с тем, что заявлено в запросе — их там
  /// нет, поэтому сверяем только сам факт локального реестра с этим id.
  Future<MeshTailData> serveTail(String deviceId, MeshTailRequestData request) async {
    if (!clustersAllowedFor(deviceId)) {
      // Пиру эти кластеры не разрешены (D8): пустой ответ - он останется
      // на облаке, как при отсутствующем реестре.
      return MeshTailData(
        registryId: request.registryId,
        transactions: const [],
      );
    }
    final registry =
        _repo.localStorage.getRegistry(id: request.registryId, count: 1);
    if (registry == null) {
      // Реестра нет (или это строки другого контейнера - getRegistry(id:)
      // фильтрует) - пустой ответ, получатель останется на облаке.
      return MeshTailData(
        registryId: request.registryId,
        transactions: const [],
      );
    }
    final head = registry.lastTransactionIndex ?? -1;
    final from = request.from < 0 ? 0 : request.from;
    final to = request.to ?? head;
    if (from > to || from > head) {
      return MeshTailData(
        registryId: request.registryId,
        transactions: const [],
        meta: {'parentId': registry.parentId ?? ''},
      );
    }
    final txs = <Map<String, dynamic>>[];
    final modelIds = <String>{};
    for (var i = from; i <= to && i <= head; i++) {
      final tx = registry.transactions[i];
      if (tx == null) break; // дыра в локальных строках - отдаём до неё
      txs.add(tx.toJson());
      modelIds.addAll(tx.changes);
    }
    final models = <String, Map<String, dynamic>>{};
    for (final id in modelIds) {
      final model = _repo.localStorage.getItem(id: id);
      if (model is Model) models[id] = model.toJson();
    }
    return MeshTailData(
      registryId: request.registryId,
      transactions: txs,
      models: models,
      meta: {'parentId': registry.parentId ?? ''},
    );
  }

  /// Адресные чтения моделей (запрос пира). Фильтр D8 применяется до
  /// чтения; в v1 — все свои кластеры (сессия уже доказала совпадение
  /// пользователя).
  Future<Map<String, Map<String, dynamic>>> serveModels(
    String deviceId,
    List<String> modelIds,
  ) async {
    final models = <String, Map<String, dynamic>>{};
    if (!clustersAllowedFor(deviceId)) return models;
    for (final id in modelIds) {
      final model = _repo.localStorage.getItem(id: id);
      if (model is Model) models[id] = model.toJson();
    }
    return models;
  }

  // -- Разбор хвоста (приём) ---------------------------------------------------

  /// Строит [Registry] из ответа пира и валидирует цепочку (D8):
  /// продолжение локальной головы по `prevHash`, внутренние звенья, пары
  /// «контейнер → ребёнок». null - хвост не проходит (остаётся облако).
  Registry? registryFromTail(
    MeshTailData tail, {
    required int from,
    Registry? localRegistry,
  }) {
    // Метаданные: parentId пира сверяется с локальным знанием о контейнере.
    final tailParentId = tail.meta['parentId'];
    if (tailParentId is! String) return null;
    if (localRegistry != null) {
      if (localRegistry.parentId != tailParentId) return null;
    } else if (tailParentId.isEmpty) {
      return null; // новый контейнер без родителя не маршрутизируем
    }
    final txs = <int, Transaction>{};
    var idx = from;
    for (final raw in tail.transactions) {
      if (raw is! Map<String, dynamic>) return null;
      final Transaction tx;
      try {
        tx = Transaction.fromJson(raw);
      } on Object {
        return null;
      }
      // changes - list-поле по декларации слоя моделей; пир присылает
      // канонический JSON (список), словарь = чужая форма.
      if (raw['changes'] is! List) return null;
      txs[idx] = tx;
      idx++;
    }
    if (txs.isEmpty) return null;
    // Звено к локальной голове.
    if (localRegistry != null && localRegistry.transactions.isNotEmpty) {
      final prev = localRegistry.lastTransaction;
      final first = txs[from];
      if (prev == null || first == null) return null;
      if (first.prevHash != prev.tHash()) return null;
    } else {
      // Новый контейнер: цепочка обязана начинаться с корня.
      final first = txs[from];
      if (first == null || first.prevHash.isNotEmpty) return null;
      if (from != 0) return null;
    }
    // Внутренние звенья.
    for (var i = from + 1; i < idx; i++) {
      if (txs[i]!.prevHash != txs[i - 1]!.tHash()) return null;
    }
    // Пары «контейнер → ребёнок» для моделей, чей контейнер известен.
    for (final model in tail.models.values) {
      final type = model['type'];
      if (type is! String) continue;
      final modelParents = model['parents'];
      if (modelParents is Map<String, dynamic>) {
        for (final parentId in modelParents.keys) {
          final parentType = _containerTypeOf(parentId, tailParentId);
          if (parentType == null) continue; // контейнер неизвестен - мимо
          if (!canLink(parentType: parentType, childType: type)) return null;
        }
      }
    }
    return Registry(
      id: tail.registryId,
      parentId: tailParentId,
      transactions: txs,
    );
  }

  /// Тип контейнера по id: сам parentId реестра (User/Domain) - иначе
  /// локальное знание. null - контейнер не опознан, пару не проверить.
  String? _containerTypeOf(String containerId, String registryParentId) {
    if (containerId == registryParentId) {
      final meId = _repo.myId;
      if (containerId == meId) return 'User';
      final container = _repo.localStorage.getItem(id: containerId);
      if (container is Domain) return 'Domain';
      if (container is User) return 'User';
      return null;
    }
    final container = _repo.localStorage.getItem(id: containerId);
    if (container is Domain) return 'Domain';
    if (container is User) return 'User';
    return null;
  }

  /// Модели хвоста: разобранные фабрикой (D8 - неизвестный тип не вливается).
  /// Возвращаем только валидные; неизвестные типы остаются «не отвеченными» -
  /// облако дочитает их позже.
  (Map<String, Model>, Set<String>) parseTailModels(
      Map<String, Map<String, dynamic>> rawModels) {
    final items = <String, Model>{};
    final unknown = <String>{};
    for (final entry in rawModels.entries) {
      final model = _parseModel(entry.value);
      if (model == null) {
        unknown.add(entry.key);
        continue;
      }
      items[entry.key] = model;
    }
    return (items, unknown);
  }

  Model? _parseModel(Map<String, dynamic> json) {
    final type = json['type'];
    if (type is! String) return null;
    final factory = _factories[type];
    if (factory == null) return null;
    try {
      return factory.fromJson(json);
    } on Object {
      return null;
    }
  }

  // -- Пересылка, исходящая ----------------------------------------------------

  /// Отправляет СВОИ отложенные правки пирам (D4): вызывается репозиторием
  /// из веток отложенного облака. Пакет несёт последние версии моделей из
  /// очереди и их базы (снимки head-пакета истории). Неблокирующе:
  /// ошибки только в лог, очередь облака не трогается.
  void forwardPendingEdits() {
    if (!_mesh.isStarted || _repo.myId == null) return;
    if (_repo.outgoingChanges.isEmpty && _repo.outgoingDeletes.isEmpty) {
      return;
    }
    final inFlight = _forwardInFlight;
    if (inFlight != null) return;
    final run = _doForwardPendingEdits();
    _forwardInFlight = run;
    run.then((_) {}, onError: (Object e) {
      meshLog('mesh forward failed', e);
    }).whenComplete(() {
      if (identical(_forwardInFlight, run)) _forwardInFlight = null;
    });
  }

  Future<void> _doForwardPendingEdits() async {
    // Снимки очередей на момент сборки пакета (как у облачной пачки).
    final editsSnapshot = _repo.outgoingChanges.toList();
    final deletesSnapshot = _repo.outgoingDeletes.toList();
    if (editsSnapshot.isEmpty && deletesSnapshot.isEmpty) return;
    // Правка покинула очередь (облако подтвердило или откат) - отметки
    // «принято по mesh» больше не нужны: следующая правка той же модели -
    // уже своя, она переотправляется свободно (правило 8).
    _pruneReceivedStates();
    final edits = <String, Map<String, dynamic>>{};
    for (final item in editsSnapshot) {
      if (item is! Model) continue;
      // База - адресная строка head-пакета (getHistoryHeadItem): тот же
      // снимок, что читает getNextItemsFromHistoryQueue, но по одной
      // модели (шаг 51, правила 3-4).
      final base = _repo.localStorage.getHistoryHeadItem(item.id);
      edits[item.id] = {
        'model': item.toJson(),
        if (base is Model) 'base': base.toJson(),
      };
    }
    final deletes = <String, Map<String, dynamic>>{
      for (final item in deletesSnapshot)
        if (item is Model) item.id: item.toJson(),
    };
    if (edits.isEmpty && deletes.isEmpty) return;
    final seq = ++_forwardSeq;

    // Правило 8 (снятие эха): принятое от пира не переотправляется ему
    // обратно - пакеты собираются ПО ПИРНО. Пир, от которого модель приехала,
    // получает пакет без неё; прочие пиры - полный пакет (v1: пересылка
    // между своими устройствами; delpoi-цепочки A-B-C доходят через B).
    final peerIds = [
      for (final peer in _mesh.peersSnapshot) peer.deviceId,
    ];
    if (peerIds.isEmpty) {
      // Пиров нет вовсе: один пакет всем готовым (push сам подключит
      // известных и вернёт no-peer) - как раньше.
      final package = MeshPackageFrame(
        deviceId: _mesh.ownDeviceId ?? '',
        seq: seq,
        ref: 'f${_mesh.ownDeviceId ?? ''}-$seq',
        edits: edits.values.toList(growable: false),
        deletes: deletes.values.toList(growable: false),
      );
      await _pushForward(package);
      return;
    }
    var sentAny = false;
    var pushFailures = 0;
    for (var i = 0; i < peerIds.length; i++) {
      final deviceId = peerIds[i];
      // Одинаковый ref у всех пиров - пакет один, квитанция от любого из
      // живых закрывает ожидание; повтор от другого пира отсечётся дедупом.
      final peerEdits = [
        for (final entry in edits.entries)
          if (!_isEchoFor(deviceId, entry.key, entry.value['model']))
            entry.value,
      ];
      final peerDeletes = [
        for (final entry in deletes.entries)
          if (!_isEchoFor(deviceId, entry.key, entry.value)) entry.value,
      ];
      if (peerEdits.isEmpty && peerDeletes.isEmpty) continue;
      sentAny = true;
      final package = MeshPackageFrame(
        deviceId: _mesh.ownDeviceId ?? '',
        seq: seq,
        ref: 'f${_mesh.ownDeviceId ?? ''}-$seq',
        edits: peerEdits,
        deletes: peerDeletes,
      );
      try {
        await _mesh.push(package, deviceId: deviceId);
        meshLog('mesh forwarded to ${_shortId(deviceId)}: '
            '${peerEdits.length} edits, ${peerDeletes.length} deletes (seq $seq)');
      } on Object catch (e) {
        // Нет готового пира / пир ушёл / таймаут: следующий отложенный цикл
        // повторит (очередь облака не тронута, D3/D4).
        pushFailures++;
        meshLog('mesh forward deferred', e);
      }
    }
    if (!sentAny && pushFailures == 0) {
      // Всё отфильтровано как эхо - переотправлять нечего (правило 8).
      meshLog('mesh forward skipped: everything is echo');
    }
  }

  Future<void> _pushForward(MeshPackageFrame package) async {
    try {
      await _mesh.push(package);
      meshLog('mesh forwarded ${package.edits.length} edits, '
          '${package.deletes.length} deletes (seq ${package.seq})');
    } on Object catch (e) {
      meshLog('mesh forward deferred', e);
    }
  }

  /// Правило 8: состояние [modelJson] уже приезжало этому пиру по mesh -
  /// обратно не переотправляется.
  bool _isEchoFor(String deviceId, String modelId, Object? modelJson) {
    final received = _receivedViaMesh[modelId]?[deviceId];
    if (received == null) return false;
    if (modelJson is! Map<String, dynamic>) return false;
    return _jsonEquals(received, modelJson);
  }

  /// Отмечает состояние, принятое от пира (правило 8): переотправка ему
  /// того же состояния - эхо.
  void _noteReceivedState(String deviceId, Model model) {
    (_receivedViaMesh[model.id] ??= <String, dynamic>{})[deviceId] =
        model.toJson();
  }

  /// Чистит отметки моделей, чьи правки покинули исходящие очереди.
  void _pruneReceivedStates() {
    final queuedIds = <String>{
      for (final item in _repo.outgoingChanges) (item as Model).id,
      for (final item in _repo.outgoingDeletes) (item as Model).id,
    };
    _receivedViaMesh.removeWhere((id, _) => !queuedIds.contains(id));
  }

  /// Безопасный префикс id для логов (тестовые id короче 8 символов).
  static String _shortId(String id) => id.length <= 8 ? id : id.substring(0, 8);

  // -- Пересылка, входящая -------------------------------------------------------

  /// Принимает пакет пересылки (D3: ACK только после надёжной записи).
  /// Бросок любого исключения = отказ: отправитель повторит позже.
  /// Пакеты обрабатываются по одному ([_packageChain], находка ревью PR 3).
  Future<void> receivePackage(String deviceId, MeshPackageFrame package) {
    final run = _packageChain.then((_) => _receivePackage(deviceId, package));
    _packageChain = run.then((_) {}, onError: (Object _) {});
    return run;
  }

  Future<void> _receivePackage(
      String sourceDeviceId, MeshPackageFrame package) async {
    final myId = _repo.myId;
    if (myId == null) {
      throw const MeshUnavailable(MeshUnavailable.notReady);
    }
    if (package.deviceId == _mesh.ownDeviceId) {
      return; // собственное эхо - уже применено
    }
    if (_seenPackageRefs.contains(package.ref)) {
      return; // повтор: пакет уже применён ранее (2.5)
    }
    if (!clustersAllowedFor(sourceDeviceId)) {
      // D8, получатель: этому пиру эти кластеры не разрешены.
      throw const MeshUnavailable(
          MeshUnavailable.rejected, 'peer may not write these clusters');
    }
    // Структурный разбор ВЕСЬ пакет до применения: не-Map JSON - отказ
    // пакета целиком (протокольное нарушение; отправитель повторит его).
    // Неизвестный получателю ТИП модели - не отказ пакета: правка
    // пропускается и доедет облаком от автора (тип, которого нет у клиента,
    // пропускается фабрикой - контракт слоя моделей).
    final parsedEdits = <(Model?, Model?)>[];
    for (final edit in package.edits) {
      final modelJson = edit['model'];
      if (modelJson is! Map<String, dynamic>) {
        throw const MeshUnavailable(MeshUnavailable.rejected, 'bad edit');
      }
      final baseJson = edit['base'];
      if (baseJson != null && baseJson is! Map<String, dynamic>) {
        throw const MeshUnavailable(MeshUnavailable.rejected, 'bad base');
      }
      final model = _parseModel(modelJson);
      final base = baseJson == null ? null : _parseModel(baseJson);
      // База известного типа обязана разбираться тем же набором фабрик:
      // иначе сравнение состояний бессмысленно (битый пакет).
      if (model != null && baseJson != null && base == null) {
        throw const MeshUnavailable(MeshUnavailable.rejected, 'bad base');
      }
      parsedEdits.add((model, base));
    }
    final parsedDeletes = <Model?>[
      // Элементы deletes гарантированно Map (тип кадра протокола);
      // неизвестный получателю тип -> null, правка пропускается.
      for (final deleteJson in package.deletes) _parseModel(deleteJson),
    ];

    // Решения по правкам (правила 2.5; 3-way приём - PR 4). Модели,
    // применённые ТЕМ ЖЕ пакетом раньше по списку, видны следующим
    // решениям (внутрипакетная цепочка: домен -> список -> задачи).
    final appliedInPackage = <String, Model>{};
    // Элемент: (модель к постановке в очередь, необработанный конверт -
    // для отметки правила 8; merged может отличаться от конверта).
    final toApply = <(Model, Model)>[];
    final conflictsLocal = <String, Model>{};
    final conflictsRemote = <String, Model>{};
    for (final (model, base) in parsedEdits) {
      if (model == null) continue; // неизвестный тип - пропуск, доедет облаком
      final local =
          appliedInPackage[model.id] ?? _repo.localStorage.getItem(id: model.id);
      if (local is Model) {
        if (_jsonEquals(local.toJson(), model.toJson())) {
          continue; // эхо/повтор: состояние уже равно присланному
        }
        if (_hasPendingWrite(model.id)) {
          // Правило 3: у получателя своя правка - 3-way тем же ребейзом,
          // что на коллизии облака (local - получатель, remote - приславший,
          // old - база отправителя из его head-пакета).
          final merged = _repo.rebaseModelForMesh(local, model, base);
          if (merged == null) {
            // Одно поле изменили обе стороны по-разному: на получателе
            // остаётся своё, слушатели конфликта уведомляются, окончательно
            // решит облако.
            conflictsLocal[model.id] = local;
            conflictsRemote[model.id] = model;
            continue;
          }
          appliedInPackage[merged.id] = merged;
          toApply.add((merged, model));
          continue;
        }
        // Правило 4: состояние получателя разошлось с базой без своей
        // правки (у получателя подтверждённое новее) - 3-way (local -
        // приславший, remote - подтверждённое состояние получателя);
        // конфликт поля - подтверждённое выигрывает.
        if (base == null) {
          // Правку без базы не с чем сравнить - не применяем, доедет
          // облаком от автора (правило 5).
          continue;
        }
        final merged = _repo.rebaseModelForMesh(model, local, base);
        if (merged == null) {
          continue; // подтверждённое состояние получателя выигрывает
        }
        appliedInPackage[merged.id] = merged;
        toApply.add((merged, model));
        continue;
      }
      // Правила 2/5: модель получателю неизвестна. Создающий конверт
      // применяется, только если модель не сирота - есть известный родитель
      // (или это модель самого пользователя): сироту не маршрутизировать
      // ни в облако, ни в UI, дождёмся облака/релея родителя.
      if (!_isNewModelAdoptable(myId, model, appliedInPackage.keys.toSet())) {
        continue;
      }
      appliedInPackage[model.id] = model;
      toApply.add((model, model));
    }
    // Удаления (правило 6): без ожидающей правки - в очередь; с правкой -
    // правка остаётся, удаление дождётся облака (по модели, не пакет).
    final toDelete = <(Model, Model)>[];
    for (final model in parsedDeletes) {
      if (model == null) continue; // неизвестный тип - пропуск
      if (_hasPendingWrite(model.id)) continue;
      toDelete.add((model, model));
    }

    // Применяем: запись в локальное хранилище (head-пакет снимет базу, как
    // у ленивых чтений облака) + очередь исходящих - подтверждает облако.
    if (toApply.isNotEmpty) {
      await _repo.localStorage
          .storeItems({for (final (m, _) in toApply) m.id: m});
      for (final (model, incoming) in toApply) {
        if (model is User && model.id == myId) {
          _repo.adoptMeIfMine(model);
        }
        _repo.outgoingChanges.add(model);
        // Правило 8: отметка ПРИНЯТОГО конверта (не слияния) - то, что
        // приехало от пира, ему не переотправляется; слияние может уйти
        // источнику как ускорение (облако всё равно подтвердит).
        _noteReceivedState(sourceDeviceId, incoming);
      }
    }
    for (final (model, incoming) in toDelete) {
      _repo.outgoingDeletes.add(model);
      _noteReceivedState(sourceDeviceId, incoming);
    }
    // Решения по всем правкам пакета терминальны (применено/эхо/конфликт) -
    // повтор того же пакета ничего не изменит: ref помечаем принятым.
    _rememberRef(package.ref);
    if (conflictsLocal.isNotEmpty) {
      meshLog('package conflicts on ${conflictsLocal.keys.length} '
          'model(s) - local state kept, cloud will settle');
      _repo.informMergeConflictFromMesh(conflictsLocal, conflictsRemote);
    }
    if (toApply.isNotEmpty || toDelete.isNotEmpty) {
      meshLog('accepted forwarded package '
          '(${toApply.length} edits, ${toDelete.length} deletes)');
      // Счётчик «не подтверждено» обновляется сразу (находка ревью PR 3).
      _repo.notifyPendingChangesFromMesh();
      _repo.postponeSync();
    }
  }

  /// Правило 5: новая модель принимается, только если получатель знает
  /// её родитель (или это модель самого пользователя); [appliedInPackage] -
  /// модели, применённые тем же пакетом раньше по списку.
  bool _isNewModelAdoptable(
    String myId,
    Model model,
    Set<String> appliedInPackage,
  ) {
    if (model is User && model.id == myId) return true;
    for (final parentId in model.parents.keys) {
      if (appliedInPackage.contains(parentId)) return true;
      if (_repo.localStorage.getItem(id: parentId) != null) return true;
    }
    return false;
  }

  /// Есть ли в исходящих очередях правка/удаление этой модели.
  bool _hasPendingWrite(String modelId) {
    for (final item in _repo.outgoingChanges) {
      if (item is Model && item.id == modelId) return true;
    }
    for (final item in _repo.outgoingDeletes) {
      if (item is Model && item.id == modelId) return true;
    }
    return false;
  }

  void _rememberRef(String ref) {
    _seenPackageRefs.add(ref);
    while (_seenPackageRefs.length > kMeshSeenRefCapacity) {
      _seenPackageRefs.remove(_seenPackageRefs.first);
    }
  }

  // -- Служебное ---------------------------------------------------------------

  /// Глубокое равество канонических JSON (Map/List/скаляры).
  static bool _jsonEquals(Object? a, Object? b) {
    if (identical(a, b)) return true;
    if (a is Map && b is Map) {
      if (a.length != b.length) return false;
      for (final key in a.keys) {
        if (!b.containsKey(key)) return false;
        if (!_jsonEquals(a[key], b[key])) return false;
      }
      return true;
    }
    if (a is List && b is List) {
      if (a.length != b.length) return false;
      for (var i = 0; i < a.length; i++) {
        if (!_jsonEquals(a[i], b[i])) return false;
      }
      return true;
    }
    return a == b;
  }

  /// Тестам: закрыть подписки (MeshStorage.dispose репозиторий не зовёт).
  Future<void> dispose() async {
    await _announcesSub?.cancel();
    _announcesSub = null;
  }
}

/// Поставщик конвертов от репозитория (раздел 2.3, «Релея, отдача»):
/// хвост - из строк реестра локального хранилища, модели - из Isar.
/// Доверие по пиру - [MeshSync.clustersAllowedFor] (D8).
class _MeshRepositoryProvider implements MeshEnvelopeProvider {
  _MeshRepositoryProvider(this._sync);

  final MeshSync _sync;

  @override
  Future<MeshTailData> onTailRequest(
    MeshTailRequestData request, {
    required String deviceId,
  }) =>
      _sync.serveTail(deviceId, request);

  @override
  Future<Map<String, Map<String, dynamic>>> onModelsRequest(
    List<String> modelIds, {
    required String deviceId,
  }) =>
      _sync.serveModels(deviceId, modelIds);

  @override
  Future<void> onPackage(
    MeshPackageFrame package, {
    required String deviceId,
  }) =>
      _sync.receivePackage(deviceId, package);

  @override
  List<MeshRegistryHead> helloHeads({String? deviceId}) =>
      _sync.helloHeads(deviceId: deviceId);
}
