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
///   - **Приём пакета пересылки**: только БЕЗОПАСНЫЕ правила (v1):
///     нет ожидающей правки И состояние равно базе — применить и поставить
///     в очередь; повторы отсекаются по `ref` и равенству состояний;
///     спорные случаи (у получателя своя правка, состояние != базе) —
///     отказ: правка доедет облаком от автора («Риски» дизайна).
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
      onError: (Object error) => print('Mesh announces failed: $error'),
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

  /// Головы всех кластеров устройства (me + домены, D2) для Hello.
  List<MeshRegistryHead> helloHeads() {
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
          print('Mesh registry change failed (${head.registryId}): $e');
        }
      }
    });
    _announceChain = run.then((_) {}, onError: (Object _) {});
  }

  // -- Релея, отдача ---------------------------------------------------------

  /// Хвост реестра с моделями (запрос пира). Реестр с чужим parentId не
  /// отдаётся: метаданные сверяются с тем, что заявлено в запросе — их там
  /// нет, поэтому сверяем только сам факт локального реестра с этим id.
  Future<MeshTailData> serveTail(MeshTailRequestData request) async {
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

  /// Адресные чтения моделей (запрос пира). v1 — все свои кластеры (D2):
  /// сессия уже доказала совпадение пользователя.
  Future<Map<String, Map<String, dynamic>>> serveModels(
      List<String> modelIds) async {
    final models = <String, Map<String, dynamic>>{};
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
    final bases = _repo.localStorage.getNextItemsFromHistoryQueue();
    final edits = <Map<String, dynamic>>[];
    for (final item in editsSnapshot) {
      if (item is! Model) continue;
      final base = bases[item.id];
      edits.add({
        'model': item.toJson(),
        if (base is Model) 'base': base.toJson(),
      });
    }
    final deletes = <Map<String, dynamic>>[
      for (final item in deletesSnapshot)
        if (item is Model) item.toJson(),
    ];
    if (edits.isEmpty && deletes.isEmpty) return;
    final seq = ++_forwardSeq;
    final package = MeshPackageFrame(
      deviceId: _mesh.ownDeviceId ?? '',
      seq: seq,
      ref: 'f${_mesh.ownDeviceId ?? ''}-$seq',
      edits: edits,
      deletes: deletes,
    );
    try {
      await _mesh.push(package);
      meshLog('mesh forwarded ${edits.length} edits, '
          '${deletes.length} deletes (seq $seq)');
    } on Object catch (e) {
      // Нет готового пира / пир ушёл / таймаут: следующий отложенный цикл
      // повторит (очередь облака не тронута, D3/D4).
      meshLog('mesh forward deferred', e);
    }
  }

  // -- Пересылка, входящая -------------------------------------------------------

  /// Принимает пакет пересылки (D3: ACK только после надёжной записи).
  /// Бросок любого исключения = отказ: отправитель повторит позже.
  Future<void> receivePackage(MeshPackageFrame package) async {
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
    // Разбираем ВЕСЬ пакет до применения: отказ на половине пути оставил
    // бы полуприменённый конверт (отправитель повторит его целиком).
    final parsedEdits = <(Model, Model?)>[];
    for (final edit in package.edits) {
      final modelJson = edit['model'];
      if (modelJson is! Map<String, dynamic>) {
        throw const MeshUnavailable(MeshUnavailable.rejected, 'bad edit');
      }
      final model = _parseModel(modelJson);
      if (model == null) {
        throw const MeshUnavailable(MeshUnavailable.rejected, 'unknown model');
      }
      final baseJson = edit['base'];
      Model? base;
      if (baseJson != null) {
        if (baseJson is! Map<String, dynamic>) {
          throw const MeshUnavailable(MeshUnavailable.rejected, 'bad base');
        }
        base = _parseModel(baseJson);
        if (base == null) {
          // База должна быть того же типа, что и модель: разобрать её
          // обязаны, иначе сравнение состояний бессмысленно.
          throw const MeshUnavailable(MeshUnavailable.rejected, 'bad base');
        }
      }
      parsedEdits.add((model, base));
    }
    final parsedDeletes = <Model>[];
    for (final deleteJson in package.deletes) {
      final model = _parseModel(deleteJson);
      if (model == null) {
        throw const MeshUnavailable(MeshUnavailable.rejected, 'bad delete');
      }
      parsedDeletes.add(model);
    }

    // Решения по правкам (безопасные правила v1; 3-way прием - PR 4).
    final toApply = <Model>[];
    for (final (model, base) in parsedEdits) {
      if (_hasPendingWrite(model.id)) {
        // Правило 3: у получателя своя правка - спорный случай, не применяем.
        throw const MeshUnavailable(
            MeshUnavailable.rejected, 'local pending edit');
      }
      final local = _repo.localStorage.getItem(id: model.id);
      if (local is Model) {
        if (_jsonEquals(local.toJson(), model.toJson())) {
          continue; // эхо/повтор: состояние уже равно присланному
        }
        // Известная модель без базы: правку без базы применить нельзя
        // (не с чем сравнить состояние) - отказ.
        if (base == null) {
          throw const MeshUnavailable(
              MeshUnavailable.rejected, 'no base for known model');
        }
        if (!_jsonEquals(local.toJson(), base.toJson())) {
          // Правило 4/5: состояние не равно базе - не применяем, правка
          // доедет облаком от автора.
          throw const MeshUnavailable(
              MeshUnavailable.rejected, 'state diverged from base');
        }
      } else {
        // Новая модель: применять можно только создающий конверт без базы
        // (правило 5: модель без родителя и с базой не применять).
        if (base != null) {
          throw const MeshUnavailable(
              MeshUnavailable.rejected, 'unknown model with base');
        }
      }
      toApply.add(model);
    }
    // Удаления (правило 6): без ожидающей правки - в очередь; с правкой -
    // отказ пакета (удаление дождётся облака).
    final toDelete = <Model>[];
    for (final model in parsedDeletes) {
      if (_hasPendingWrite(model.id)) {
        throw const MeshUnavailable(
            MeshUnavailable.rejected, 'delete vs pending edit');
      }
      toDelete.add(model);
    }

    // Применяем: запись в локальное хранилище (head-пакет снимет базу, как
    // у ленивых чтений облака) + очередь исходящих - подтверждает облако.
    if (toApply.isNotEmpty) {
      await _repo.localStorage
          .storeItems({for (final m in toApply) m.id: m});
      for (final model in toApply) {
        if (model is User && model.id == myId) {
          _repo.adoptMeIfMine(model);
        }
        _repo.outgoingChanges.add(model);
      }
    }
    for (final model in toDelete) {
      _repo.outgoingDeletes.add(model);
    }
    _rememberRef(package.ref);
    if (toApply.isNotEmpty || toDelete.isNotEmpty) {
      print('Mesh: accepted forwarded package '
          '(${toApply.length} edits, ${toDelete.length} deletes)');
      _repo.postponeSync();
    }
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
class _MeshRepositoryProvider implements MeshEnvelopeProvider {
  _MeshRepositoryProvider(this._sync);

  final MeshSync _sync;

  @override
  Future<MeshTailData> onTailRequest(MeshTailRequestData request) =>
      _sync.serveTail(request);

  @override
  Future<Map<String, Map<String, dynamic>>> onModelsRequest(
          List<String> modelIds) =>
      _sync.serveModels(modelIds);

  @override
  Future<void> onPackage(MeshPackageFrame package) =>
      _sync.receivePackage(package);

  @override
  List<MeshRegistryHead> helloHeads() => _sync.helloHeads();
}
