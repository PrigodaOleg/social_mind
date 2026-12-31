/// MeshStorage v1 (шаг 51) — p2p канал доставки конвертов между своими
/// устройствами. НЕ адаптер `RemoteStorage` (решение пользователя 24.12):
/// вне `_remoteStorages`, готовность по-кластерно, свой жизненный цикл.
///
/// Контракт (D3): доставлено или исключение. Квитанция — только после
/// того, как пир принял конверт (верхний слой — записал в Isar) и ответил
/// ACK; иначе [MeshUnavailable]: `no-peer`, `not-ready`, `peer-left`,
/// `timeout`, `rejected`. «Доставлено пиром» ≠ «подтверждено».
///
/// Слои: [MeshLink] — байтовый канал (mesh_link.dart), протокол — кадры
/// с типом и версией (mesh_protocol.dart), криптография — mesh_secure.dart.
/// Файл не импортирует `remote_storage` и не разбирает модели (D1/D11):
/// конверты — непрозрачный канонический JSON того же формата, что едет
/// в облако.
///
/// Доверие (сопряжение) — здесь, идентичность (ключи) — в mesh_secure
/// (раздел 10: сущности разные). Отправитель фильтрует, получатель
/// валидирует (D8).
library;

import 'dart:async';
import 'dart:convert';
import 'dart:typed_data';

import 'mesh_link.dart';
import 'mesh_protocol.dart';
import 'mesh_secure.dart';

/// Конфиг таймаутов. Значения по умолчанию согласованы с крючками
/// репозитория (раздел 2.3: таймаут 10 с).
class MeshStorageConfig {
  final Duration pushTimeout;
  final Duration handshakeTimeout;
  final Duration connectTimeout;
  final Duration pairingApprovalTimeout;

  const MeshStorageConfig({
    this.pushTimeout = const Duration(seconds: 10),
    // Бюджет криптоработы ОБЕИХ сторон, не только сети: чистый Dart-крипто
    // в debug-JIT на low-end (MT6771) считает ответчика ~5.5 с, инициатора
    // ~3-4 с (замер фермы 31.12.2026) - 5 с рвал рукопожатие на живых
    // устройствах (release/AOT в 3-5 раз быстрее, поэтому mesh-test3
    // проходил). Таймаут лишь ограничивает отчёт о мёртвом пире; успех
    // возвращается сразу по завершении обеих сторон.
    this.handshakeTimeout = const Duration(seconds: 30),
    this.connectTimeout = const Duration(seconds: 5),
    this.pairingApprovalTimeout = const Duration(seconds: 120),
  });
}

/// «Доставлено или исключение» (D3).
class MeshUnavailable implements Exception {
  static const String noPeer = 'no-peer';
  static const String notReady = 'not-ready';
  static const String peerLeft = 'peer-left';
  static const String timeout = 'timeout';
  static const String rejected = 'rejected';

  final String code;
  final String? message;

  const MeshUnavailable(this.code, [this.message]);

  @override
  String toString() =>
      'MeshUnavailable($code)${message == null ? '' : ': $message'}';
}

/// Публичный снимок пира для UI/настроек.
class MeshPeerInfo {
  final String deviceId;
  final String userId;
  final String name;
  final String fingerprint;
  final bool connected;
  final DateTime? lastSeenAt;

  const MeshPeerInfo({
    required this.deviceId,
    required this.userId,
    required this.name,
    required this.fingerprint,
    required this.connected,
    this.lastSeenAt,
  });
}

/// Запись о сопряжённом устройстве (доверие). Ключи — идентичность,
/// beaconKey — попарный секрет маяка, addresses — известные конечные точки.
/// Сериализуется в per-user стор пиров (D6; beaconKey — секрет).
class MeshPeerRecord {
  final MeshIdentityPublic keys;
  final String userId;
  final String name;
  final Uint8List? beaconKey;
  final List<MeshLinkEndpoint> addresses;
  DateTime? lastSeenAt;

  MeshPeerRecord({
    required this.keys,
    required this.userId,
    required this.name,
    this.beaconKey,
    List<MeshLinkEndpoint>? addresses,
    this.lastSeenAt,
  }) : addresses = addresses ?? const <MeshLinkEndpoint>[];

  MeshPeerInfo info({required bool connected}) => MeshPeerInfo(
        deviceId: keys.deviceId,
        userId: userId,
        name: name,
        fingerprint: keys.fingerprint,
        connected: connected,
        lastSeenAt: lastSeenAt,
      );

  Map<String, dynamic> toJson() => {
        'keys': keys.toB64(),
        'userId': userId,
        'name': name,
        if (beaconKey != null) 'beaconKey': base64Encode(beaconKey!),
        'addresses': [
          for (final a in addresses)
            {'h': a.host, 'p': a.port},
        ],
        if (lastSeenAt != null) 'lastSeenAt': lastSeenAt!.toIso8601String(),
      };

  static MeshPeerRecord? tryParse(Map<String, dynamic> json) {
    final keysJson = json['keys'];
    final userId = json['userId'];
    if (keysJson is! Map<String, dynamic> || userId is! String) return null;
    MeshIdentityPublic keys;
    try {
      keys = MeshIdentityPublic.fromB64(keysJson);
    } on FormatException {
      return null;
    }
    final name = json['name'];
    final beaconKeyJson = json['beaconKey'];
    Uint8List? beaconKey;
    if (beaconKeyJson is String) {
      try {
        final bytes = base64Decode(beaconKeyJson);
        if (bytes.isNotEmpty) beaconKey = Uint8List.fromList(bytes);
      } on FormatException {
        return null; // битый ключ маяка — запись не восстановить по частям
      }
    }
    final addresses = <MeshLinkEndpoint>[];
    final rawAddresses = json['addresses'];
    if (rawAddresses is List) {
      for (final a in rawAddresses) {
        if (a is Map<String, dynamic> &&
            a['h'] is String &&
            a['p'] is int) {
          addresses.add(MeshLinkEndpoint(a['h'] as String, a['p'] as int));
        }
      }
    }
    DateTime? lastSeenAt;
    final rawLastSeen = json['lastSeenAt'];
    if (rawLastSeen is String) {
      lastSeenAt = DateTime.tryParse(rawLastSeen);
    }
    return MeshPeerRecord(
      keys: keys,
      userId: userId,
      name: name is String ? name : '',
      beaconKey: beaconKey,
      addresses: addresses,
      lastSeenAt: lastSeenAt,
    );
  }
}

/// Хранилище ключей идентичности (D6): СТРОГО per-user — смена
/// пользователя между start/stop не видит ключей другого (контракт
/// `start(userId)`; ревью PR 1). Физическая посадка — в per-user секретах
/// ([MeshUserSecrets], [UserSecretsMeshKeyStore]).
abstract class MeshKeyStore {
  Future<MeshIdentitySeeds?> loadIdentity(String userId);
  Future<void> saveIdentity(String userId, MeshIdentitySeeds seeds);
}

class MemoryMeshKeyStore implements MeshKeyStore {
  final Map<String, MeshIdentitySeeds> _byUser = {};

  @override
  Future<MeshIdentitySeeds?> loadIdentity(String userId) async =>
      _byUser[userId];

  @override
  Future<void> saveIdentity(String userId, MeshIdentitySeeds seeds) async {
    _byUser[userId] = seeds;
  }
}

/// Per-user доступ к секретам — контракт `LocalStorage.getUserSecrets` /
/// `setUserSecrets` (схема Isar не меняется, D6). `load` синхронный, как в
/// интерфейсе LocalStorage; `save` заменяет КАРТУ ЦЕЛИКОМ — сохраняющий
/// обязан смержить (чужие ключи не терять).
abstract class MeshUserSecrets {
  Map<String, dynamic>? load(String userId);
  Future<void> save(String userId, Map<String, dynamic> secrets);
}

/// Сиды идентичности в per-user секретах под ключом `mesh.identity`
/// (контракт start(userId): сессия не переживает выход, ключи — да, D10).
class UserSecretsMeshKeyStore implements MeshKeyStore {
  static const String _kIdentity = 'mesh.identity';
  final MeshUserSecrets secrets;

  UserSecretsMeshKeyStore(this.secrets);

  @override
  Future<MeshIdentitySeeds?> loadIdentity(String userId) async {
    final map = secrets.load(userId);
    final raw = map?[_kIdentity];
    if (raw is! Map<String, dynamic>) return null;
    final ed = raw['ed'];
    final x = raw['x'];
    if (ed is! String || x is! String) return null;
    try {
      final edBytes = base64Decode(ed);
      final xBytes = base64Decode(x);
      if (edBytes.length != 32 || xBytes.length != 32) return null;
      return MeshIdentitySeeds(
        ed25519Seed: Uint8List.fromList(edBytes),
        x25519Seed: Uint8List.fromList(xBytes),
      );
    } on FormatException {
      return null;
    }
  }

  @override
  Future<void> saveIdentity(String userId, MeshIdentitySeeds seeds) async {
    final map = Map<String, dynamic>.from(secrets.load(userId) ?? const {});
    map[_kIdentity] = {
      'ed': base64Encode(seeds.ed25519Seed),
      'x': base64Encode(seeds.x25519Seed),
    };
    await secrets.save(userId, map);
  }
}

/// Хранилище списка сопряжённых устройств (в v1 локальный; общий список
/// через облако — v2, D6). СТРОГО per-user; beaconKey и адреса пиров
/// сериализуются в per-user секреты ([UserSecretsMeshPeerStore]).
abstract class MeshPeerStore {
  Future<List<MeshPeerRecord>> loadPeers(String userId);
  Future<void> savePeers(String userId, List<MeshPeerRecord> peers);
}

class MemoryMeshPeerStore implements MeshPeerStore {
  final Map<String, List<MeshPeerRecord>> _byUser = {};

  @override
  Future<List<MeshPeerRecord>> loadPeers(String userId) async =>
      _byUser[userId] ?? const [];

  @override
  Future<void> savePeers(String userId, List<MeshPeerRecord> peers) async {
    _byUser[userId] = List.of(peers);
  }
}

/// Список сопряжённых устройств (с beaconKey) в per-user секретах под
/// ключом `mesh.peers` — JSON-список записей [MeshPeerRecord].
class UserSecretsMeshPeerStore implements MeshPeerStore {
  static const String _kPeers = 'mesh.peers';
  final MeshUserSecrets secrets;

  UserSecretsMeshPeerStore(this.secrets);

  @override
  Future<List<MeshPeerRecord>> loadPeers(String userId) async {
    final map = secrets.load(userId);
    final raw = map?[_kPeers];
    if (raw is! String) return const [];
    final Object decoded;
    try {
      decoded = jsonDecode(raw);
    } on FormatException {
      return const [];
    }
    // Битый секрет (не массив) — деградация в пустой список, а не TypeError
    // из cast'а (ревью PR 2): start() не должен падать.
    if (decoded is! List) return const [];
    final peers = <MeshPeerRecord>[];
    for (final entry in decoded) {
      if (entry is! Map<String, dynamic>) continue;
      final record = MeshPeerRecord.tryParse(entry);
      if (record != null) peers.add(record);
    }
    return peers;
  }

  @override
  Future<void> savePeers(String userId, List<MeshPeerRecord> peers) async {
    final map = Map<String, dynamic>.from(secrets.load(userId) ?? const {});
    map[_kPeers] =
        jsonEncode(peers.map((p) => p.toJson()).toList(growable: false));
    await secrets.save(userId, map);
  }
}

/// Поставщик конвертов (раздел 2.3, «Релея, отдача»). Репозиторий
/// регистрирует его в PR 2/3: хвост — из строк реестра, модели — из Isar.
///
/// Колбэки получают пира ([deviceId]) — фильтр отправителя D8 «какому
/// пиру какие кластеры» живёт у поставщика: v1 пропускает всё своим
/// устройствам, v2 сузит набор по `participantsIds` домена. Контракт
/// расширяемый: сигнатура меняться не будет.
///
/// Контракт ACK (D3): [onPackage] отвечает успехом ТОЛЬКО после того,
/// как конверт принят к надёжному локальному хранению (для получателя —
/// записан в Isar). Бросок любого исключения = отказ (`rejected`).
abstract class MeshEnvelopeProvider {
  /// Хвост реестра с моделями: `Tail{rid, txs[], models{}}`.
  Future<MeshTailData> onTailRequest(
    MeshTailRequestData request, {
    required String deviceId,
  });

  /// Адресные чтения моделей (repository :3303-3334).
  Future<Map<String, Map<String, dynamic>>> onModelsRequest(
    List<String> modelIds, {
    required String deviceId,
  });

  /// Принять пакет пересылки. Успех = конверт надёжно принят (D3).
  Future<void> onPackage(
    MeshPackageFrame package, {
    required String deviceId,
  });

  /// Головы для `Hello` (объявления о подтверждённых головах) — пиры,
  /// которым эти кластеры разрешены (D8).
  List<MeshRegistryHead> helloHeads({String? deviceId}) => const [];
}

/// QR-оффер сопряжения (D6): `type: 'meshPair'` несёт публичные ключи
/// и адрес. Не вписан в парсер приглашений — свой маршрут (шаг 11/47, PR 2).
class MeshPairingOffer {
  static const String type = 'meshPair';
  static const int version = 1;

  final String userId;
  final MeshDeviceInfo device;
  final MeshIdentityPublic keys;
  final MeshLinkEndpoint? address;

  const MeshPairingOffer({
    required this.userId,
    required this.device,
    required this.keys,
    this.address,
  });

  Map<String, dynamic> toJson() => {
        'type': type,
        'v': version,
        'userId': userId,
        'device': device.toJson(),
        'keys': keys.toB64(),
        if (address != null)
          'addr': {'h': address!.host, 'p': address!.port},
      };

  /// Строгий разбор: неизвестный type отвергается потребителем
  /// (как в invitations.dart).
  static MeshPairingOffer? tryParse(Map<String, dynamic> json) {
    if (json['type'] != type) return null;
    if (json['v'] != version) return null;
    final userId = json['userId'];
    final deviceJson = json['device'];
    final keysJson = json['keys'];
    if (userId is! String ||
        userId.isEmpty ||
        deviceJson is! Map<String, dynamic> ||
        keysJson is! Map<String, dynamic>) {
      return null;
    }
    final device = MeshDeviceInfo.tryParse(deviceJson);
    if (device == null) return null;
    MeshIdentityPublic keys;
    try {
      keys = MeshIdentityPublic.fromB64(keysJson);
    } on FormatException {
      return null;
    }
    MeshLinkEndpoint? address;
    final addr = json['addr'];
    if (addr is Map<String, dynamic>) {
      final h = addr['h'];
      final p = addr['p'];
      if (h is String && h.isNotEmpty && p is int) {
        address = MeshLinkEndpoint(h, p);
      }
    }
    return MeshPairingOffer(
        userId: userId, device: device, keys: keys, address: address);
  }
}

/// Входящий запрос сопряжения — «первое устройство подтверждает на экране».
class MeshPairingRequest {
  final MeshDeviceInfo device;
  final DateTime receivedAt;

  const MeshPairingRequest({required this.device, required this.receivedAt});
}

/// Событие подключения/отключения пира.
enum MeshConnectionState { connected, disconnected }

class MeshConnectionEvent {
  final String deviceId;
  final MeshConnectionState state;
  final String? code;

  const MeshConnectionEvent({
    required this.deviceId,
    required this.state,
    this.code,
  });
}

/// Объявление пира о головах (аналог `watchRegistries` — 2.7): и
/// `Hello{heads[]}`, и `Announce{heads[]}`.
class MeshAnnouncement {
  final String deviceId;
  final List<MeshRegistryHead> heads;
  final bool initial;

  const MeshAnnouncement({
    required this.deviceId,
    required this.heads,
    required this.initial,
  });
}

/// Ожидание квитанции broadcast-пуша: квитанция от любого пира завершает
/// ожидание успехом; отказ завершает ошибкой, когда не осталось пиров,
/// которые ещё могут ответить.
class _AckWaiter {
  final Completer<MeshAckData> completer = Completer<MeshAckData>();
  int remaining;

  _AckWaiter(this.remaining) {
    // Ошибка (peer-left/timeout/rejected при дропе/ЗАМЕНЕ сессии tie-break'ом)
    // обязана быть zone-безопасной: слушатель может появиться позже или
    // не появиться вовсе (ферма 11, находки 1–2 — unhandled MeshUnavailable
    // из peerLost ронял прогон). Доставка ожидающему push сохраняется.
    completer.future.ignore();
  }

  bool get isCompleted => completer.isCompleted;

  void ack(MeshAckData data) {
    if (!completer.isCompleted) completer.complete(data);
  }

  void peerLost(String code) {
    remaining--;
    if (remaining <= 0 && !completer.isCompleted) {
      completer.completeError(MeshUnavailable(code));
    }
  }
}

class _PendingPairing {
  final MeshPairingRequest request;
  final Completer<bool> decision = Completer<bool>();
  final Completer<MeshPeerInfo> result = Completer<MeshPeerInfo>();

  _PendingPairing(this.request) {
    // Таймаут/отклонение без вызвавшего approve/reject — не ошибка zone.
    result.future.ignore();
  }
}

class _SessionEntry {
  final MeshSession session;
  /// Запись пира; обновляется перезаписью при обновлении beaconKey новой
  /// сессией (не final — смотри [MeshStorage._refreshBeaconKeyFor]).
  MeshPeerRecord peer;
  bool helloSent;
  /// Сессия создана нашим ИСХОДЯЩИМ подключением? Определяет tie-break
  /// встречных подключений (инициатор сессии на проводе).
  final bool outgoing;
  bool helloReceived = false;
  final Completer<void> helloWaiter = Completer<void>();
  final Map<String, _AckWaiter> acks = {};
  final Map<String, Completer<MeshTailData>> tails = {};
  final Map<String, Completer<MeshModelsData>> models = {};

  _SessionEntry(this.session, this.peer,
      {required this.helloSent, required this.outgoing}) {
    // Ошибка дропа сессии (peer-left/rejected) не должна всплывать в zone,
    // если её никто не ждёт; ожидающий _awaitHello получает её отдельно.
    helloWaiter.future.ignore();
  }
}

/// MeshStorage v1.
///
/// Жизненный цикл привязан к пользователю (D10): [start] после логина при
/// включённой настройке, [stop] на выходе. Сбои mesh — только в лог (D12),
/// облачный цикл не зависит от mesh (D4/D9).
class MeshStorage {
  final MeshStorageConfig config;
  final MeshLink? link;
  final MeshBeacon? beacon;
  final MeshKeyStore keyStore;
  final MeshPeerStore peerStore;

  final Map<String, MeshPeerRecord> _peers = {};
  final Map<String, _SessionEntry> _sessions = {};
  /// Подключения в полёте (маяк+wake+push стартуют ОДНО рукопожатие —
  /// ревью PR 1): deviceId -> future готового entry.
  final Map<String, Future<_SessionEntry>> _connecting = {};
  final Map<String, _AckWaiter> _acks = {};
  final Map<String, _PendingPairing> _pendingPairings = {};
  MeshPairingOffer? _pairingOffer;
  MeshEnvelopeProvider? _provider;

  MeshIdentity? _identity;
  MeshIdentityPublic? _ownKeys;
  String? _userId;
  bool _started = false;
  int _ref = 0;
  StreamSubscription<MeshLinkConnection>? _incomingSub;
  StreamSubscription<MeshBeaconSighting>? _beaconSub;
  Timer? _beaconLabelsTimer;

  final StreamController<List<MeshPeerInfo>> _peersCtl =
      StreamController<List<MeshPeerInfo>>.broadcast();
  final StreamController<MeshAnnouncement> _announcesCtl =
      StreamController<MeshAnnouncement>.broadcast();
  final StreamController<MeshPackageFrame> _packagesCtl =
      StreamController<MeshPackageFrame>.broadcast();
  final StreamController<MeshConnectionEvent> _connectionCtl =
      StreamController<MeshConnectionEvent>.broadcast();
  final StreamController<MeshPairingRequest> _pairingRequestsCtl =
      StreamController<MeshPairingRequest>.broadcast();

  MeshStorage({
    this.link,
    this.beacon,
    MeshKeyStore? keyStore,
    MeshPeerStore? peerStore,
    this.config = const MeshStorageConfig(),
  })  : keyStore = keyStore ?? MemoryMeshKeyStore(),
        peerStore = peerStore ?? MemoryMeshPeerStore();

  // -- Состояние ----------------------------------------------------------

  bool get isStarted => _started;
  String? get ownUserId => _userId;
  String? get ownDeviceId => _ownKeys?.deviceId;

  /// Текущие сопряжённые устройства.
  List<MeshPeerInfo> get peersSnapshot {
    final list = <MeshPeerInfo>[];
    for (final record in _peers.values) {
      list.add(record.info(
          connected: _sessions.containsKey(record.keys.deviceId)));
    }
    return list;
  }

  /// Готовность «есть аутентифицированный пир» (D9).
  bool get hasReadyPeer => _sessions.values.any((e) => e.helloReceived);

  /// Готовность по-кластерно (D9): есть ли готовый пир для контейнера.
  /// В v1 все кластеры устройства едут всем своим пирам (D2), поэтому ответ
  /// совпадает с [hasReadyPeer]; в PR 2 сюда встаёт фильтр отправителя.
  bool isReadyFor(String containerId) => hasReadyPeer;

  // -- Потоки -------------------------------------------------------------

  Stream<List<MeshPeerInfo>> get peers => _peersCtl.stream;
  Stream<MeshAnnouncement> get announces => _announcesCtl.stream;
  /// Поток входящих пакетов. Информационный: пакет попадает в него ДО
  /// решения поставщика, среди событий бывают и отвергнутые — истина о
  /// приёме только у `MeshEnvelopeProvider.onPackage`/ACK (потребителям
  /// PR 2/3: не применять пакет по событию повторно).
  Stream<MeshPackageFrame> get packages => _packagesCtl.stream;
  Stream<MeshConnectionEvent> get connection => _connectionCtl.stream;
  Stream<MeshPairingRequest> get pairingRequests => _pairingRequestsCtl.stream;

  // -- Жизненный цикл (D10) -----------------------------------------------

  /// Запускает mesh под пользователем. Идемпотентно. Ключи и сопряжения
  /// читаются из per-user сторов — смена пользователя не видит чужого
  /// (D10/ревью PR 1).
  Future<void> start(String userId) async {
    if (_started) return;
    if (userId.isEmpty) {
      throw ArgumentError.value(userId, 'userId', 'must not be empty');
    }
    _userId = userId;
    _identity = await _loadOrCreateIdentity();
    _ownKeys = await _identity!.publicKey;

    final loaded = await peerStore.loadPeers(userId);
    _peers
      ..clear()
      ..addEntries(loaded.map((p) => MapEntry(p.keys.deviceId, p)));

    _started = true;

    if (link != null) {
      try {
        await link!.start();
      } on Object catch (e) {
        // Линк может не подняться (порт занят, права) — mesh продолжается:
        // исходящие к известным адресам и адрес из QR у пира остаются
        // (запасной путь D7/«Риски»), как и маяк при неудаче ниже.
        meshLog('mesh link failed to start', e);
      }
      _incomingSub = link!.incoming.listen(_handleIncoming);
    }
    await _startBeacon();
    _emitPeers();
    meshLog('mesh started (${link?.name ?? 'no-link'}), '
        'device ${ownDeviceId?.substring(0, 8)}');
  }

  Future<MeshIdentity> _loadOrCreateIdentity() async {
    final saved = await keyStore.loadIdentity(_userId!);
    if (saved != null) {
      return MeshIdentity.fromSeeds(saved);
    }
    final identity = await MeshIdentity.generate();
    await keyStore.saveIdentity(_userId!, await identity.seeds);
    return identity;
  }

  Future<void> _startBeacon() async {
    final b = beacon;
    if (b == null) return;
    final port = link?.listenPort;
    if (port != null && port != 0) {
      b.tcpPort = port;
    }
    try {
      await b.start();
    } on Object catch (e) {
      // Маяк может не подняться (права, сеть) — адрес из QR остаётся
      // запасным путём (раздел «Риски»). mesh без маяка работает.
      meshLog('mesh beacon failed to start', e);
      return;
    }
    await _updateBeaconLabels();
    _beaconLabelsTimer = Timer.periodic(
        const Duration(minutes: 1), (_) => unawaited(_updateBeaconLabels()));
    _beaconSub = b.received.listen(
      _onBeaconReceived,
      // Ошибка потока сокета (например, проглоченный EACCES send до фикса
      // маяка) не должна убивать приём без обработчика (ревью №1).
      onError: (Object e) => meshLog('mesh beacon receive error', e),
    );
  }

  /// Метка на ТЕКУЩИЙ интервал (обе метки в одном пакете сшивали интервалы
  /// для наблюдателя — ревью PR 1). Приёмник допускает окно {-1, 0, +1}
  /// ([_matchBeacon]) под расхождение часов и стык ротации.
  Future<void> _updateBeaconLabels() async {
    final b = beacon;
    if (b == null) return;
    final interval =
        meshBeaconIntervalIndex(DateTime.now().millisecondsSinceEpoch);
    final labels = <String>[];
    for (final record in _peers.values) {
      final key = record.beaconKey;
      if (key == null) continue;
      labels.add(await meshBeaconLabel(key, interval));
    }
    b.labels = labels;
  }

  void _onBeaconReceived(MeshBeaconSighting sighting) {
    if (!_started) return;
    // Сопоставление метки с попарным ключом: маяк не раскрывает личность.
    unawaited(_matchBeacon(sighting.sourceAddress, sighting.payload));
  }

  /// Последняя проверка собственного LAN-адреса (самоприём broadcast'а).
  String? _ownLanAddress;
  DateTime _ownLanAddressAt = DateTime.fromMillisecondsSinceEpoch(0);

  Future<String?> _ownLanAddressCached() async {
    final now = DateTime.now();
    final cached = _ownLanAddress;
    // null не кешируется: транзиентный сбой localLanAddress не должен
    // выключать фильтр самоприёма на минуту (окно dial-to-self).
    if (cached != null &&
        now.difference(_ownLanAddressAt) < const Duration(seconds: 60)) {
      return cached;
    }
    String? address;
    try {
      address = await link?.localLanAddress();
    } on Object {
      address = null;
    }
    if (address != null) {
      _ownLanAddress = address;
      _ownLanAddressAt = now;
    }
    return address;
  }

  Future<void> _matchBeacon(
      String sourceAddress, MeshBeaconPayload payload) async {
    if (!_started) return;
    // Самоприём broadcast'а (петля на части сетей/прошивок - ферма A15,
    // 31.12.2026): sighting с СОБСТВЕННОГО адреса И СВОЕГО listener-порта
    // - это наше же эхо; метка в нём - наша метка ДЛЯ пира (HMAC попарного
    // ключа) - матчит запись пира и даёт dial-to-self (пир коннектится к
    // собственному listener'у). Пир на той же машине отличается портом
    // listener'а - его sighting проходит (loopback-тесты живого маяка).
    final ownPort = link?.listenPort;
    if (ownPort != null && payload.tcpPort == ownPort) {
      final ownAddress = await _ownLanAddressCached();
      if (ownAddress != null && sourceAddress == ownAddress) {
        return;
      }
    }
    final interval =
        meshBeaconIntervalIndex(DateTime.now().millisecondsSinceEpoch);
    for (final record in _peers.values) {
      final key = record.beaconKey;
      if (key == null) continue;
      if (_sessions.containsKey(record.keys.deviceId)) continue;
      // Окно {-1, 0, +1}: часы расходятся, метка сменяется между отправкой
      // пира и нашим приёмом (отправитель шлёт только текущую).
      for (final delta in const [-1, 0, 1]) {
        final label = await meshBeaconLabel(key, interval + delta);
        if (payload.labels.contains(label)) {
          final endpoint = MeshLinkEndpoint(sourceAddress, payload.tcpPort);
          unawaited(
              _connectPeer(record, hint: endpoint).then((_) {}, onError: (Object e) {
            meshLog('mesh beacon connect failed', e);
          }));
          return;
        }
      }
    }
  }

  /// Останавливает mesh: сессии, маяк, линк. Ожидающие операции получают
  /// `peer-left`/`not-ready`. Ключи и сопряжения остаются в per-user
  /// сторах и вернутся при следующем [start] (D10).
  Future<void> stop() async {
    if (!_started) return;
    _started = false;
    _pairingOffer = null;
    for (final pending in _pendingPairings.values) {
      if (!pending.decision.isCompleted) pending.decision.complete(false);
      if (!pending.result.isCompleted) {
        pending.result
            .completeError(const MeshUnavailable(MeshUnavailable.notReady));
      }
    }
    _pendingPairings.clear();
    for (final deviceId in List<String>.of(_sessions.keys)) {
      _dropSession(deviceId, code: MeshUnavailable.peerLeft);
    }
    _connecting.clear();
    _failAllAcks(const MeshUnavailable(MeshUnavailable.peerLeft));
    _beaconLabelsTimer?.cancel();
    _beaconLabelsTimer = null;
    await _beaconSub?.cancel();
    _beaconSub = null;
    await beacon?.stop();
    await _incomingSub?.cancel();
    _incomingSub = null;
    await link?.stop();
    // Жизненный цикл привязан к пользователю (D10): состояние сессии не
    // переживает stop — личность, ключи и пиров держим только до выхода.
    _identity = null;
    _ownKeys = null;
    _userId = null;
    _peers.clear();
    meshLog('mesh stopped');
  }

  /// Догон по LAN (D10): `wakeRemoteStorages()` и onResume вызывают [wake].
  /// Discovery (маяк) и hello к известным пирам; ошибки только в лог.
  Future<void> wake() async {
    if (!_started) return;
    for (final record in List<MeshPeerRecord>.of(_peers.values)) {
      if (_sessions.containsKey(record.keys.deviceId)) continue;
      try {
        await _connectPeer(record);
      } on Object catch (e) {
        meshLog('mesh wake connect failed', e);
      }
    }
    await _updateBeaconLabels();
  }

  // -- Поставщик конвертов -------------------------------------------------

  void serve(MeshEnvelopeProvider? provider) => _provider = provider;

  // -- Прикладные операции -------------------------------------------------

  /// Объявляет пирам головы (релея, исходящая — 2.3). Консультативно:
  /// расхождение получатель игнорирует, квитанция не нужна.
  Future<void> announce(List<MeshRegistryHead> heads) async {
    if (!_started) {
      throw const MeshUnavailable(MeshUnavailable.notReady);
    }
    final frame = MeshAnnounceData(heads: heads).toFrame();
    for (final entry in _readyEntries()) {
      try {
        await entry.session.send(frame);
      } on Object catch (e) {
        meshLog('mesh announce failed', e);
      }
    }
  }

  /// Отправляет пакет пересылки (D4) и ждёт квитанцию (D3).
  ///
  /// `deviceId == null` — всем готовым пирам, достаточно одной квитанции.
  /// `package.ref` обязан быть уникальным в рамках отправителя — по нему
  /// матчится `Ack{ref}` (и идемпотентность приёма у получателя, 2.5).
  Future<MeshAckData> push(
    MeshPackageFrame package, {
    String? deviceId,
  }) async {
    if (package.ref.isEmpty) {
      throw ArgumentError.value(package.ref, 'package.ref', 'must not be empty');
    }
    if (!_started) {
      throw const MeshUnavailable(MeshUnavailable.notReady);
    }
    final ready = _readyEntries(deviceId: deviceId);
    if (ready.isEmpty) {
      if (deviceId != null) {
        // Пир известен, но не подключён — одна попытка подключения (v1).
        final record = _peers[deviceId];
        if (record == null) {
          throw const MeshUnavailable(
              MeshUnavailable.noPeer, 'device is not paired');
        }
        ready.add(await _connectPeer(record));
      } else {
        // Адресат не указан и готовых нет — пробуем подключиться ко всем
        // известным пирам (раньше сразу no-peer: ревью PR 1). Дедуп
        // _connectPeer схлопывает параллельные попытки.
        for (final record in List<MeshPeerRecord>.of(_peers.values)) {
          try {
            ready.add(await _connectPeer(record));
          } on Object catch (e) {
            meshLog('mesh push connect failed', e);
          }
        }
      }
    }
    if (ready.isEmpty) {
      throw const MeshUnavailable(MeshUnavailable.noPeer);
    }

    final waiter = _AckWaiter(ready.length);
    // Ошибка «все пиры отказали» может завершить completer до того, как
    // ниже встанет await: без слушателя это unhandled zone error.
    waiter.completer.future.ignore();
    _acks[package.ref] = waiter;
    var failures = 0;
    for (final entry in ready) {
      entry.acks[package.ref] = waiter;
      try {
        await entry.session.send(package.toFrame());
      } on Object {
        failures++;
        entry.acks.remove(package.ref);
        waiter.peerLost(MeshUnavailable.peerLeft);
      }
    }
    if (failures == ready.length) {
      _acks.remove(package.ref);
      throw const MeshUnavailable(MeshUnavailable.peerLeft);
    }
    try {
      return await waiter.completer.future.timeout(config.pushTimeout);
    } on TimeoutException {
      throw const MeshUnavailable(MeshUnavailable.timeout);
    } finally {
      _acks.remove(package.ref);
      for (final entry in ready) {
        entry.acks.remove(package.ref);
      }
    }
  }

  /// Запрашивает хвост реестра у пира (`TailRequest{rid, from, to}`).
  /// Без deviceId — первому готовому пиру.
  Future<MeshTailData> pullTail(
    String registryId,
    int from,
    int? to, {
    String? deviceId,
  }) async {
    final entry = await _entryForRead(deviceId);
    if (entry.tails.containsKey(registryId)) {
      // Ответ Tail матчится по rid без ref: параллельные запросы одного
      // rid неразличимы на проводе — второй запрос отклоняется.
      throw const MeshUnavailable(
          MeshUnavailable.rejected, 'tail pull already in progress');
    }
    final request =
        MeshTailRequestData(registryId: registryId, from: from, to: to);
    // Zone-safe: peer-left/timeout при дропе/замене сессии не должен
    // всплывать в зону, если ждущий pullTail уже вышел по своему таймауту.
    final completer = Completer<MeshTailData>();
    completer.future.ignore();
    entry.tails[registryId] = completer;
    try {
      await entry.session.send(request.toFrame());
      return await completer.future.timeout(config.pushTimeout);
    } on TimeoutException {
      throw const MeshUnavailable(MeshUnavailable.timeout);
    } on MeshUnavailable {
      rethrow;
    } on Object {
      throw const MeshUnavailable(MeshUnavailable.peerLeft);
    } finally {
      entry.tails.remove(registryId);
    }
  }

  /// Адресное чтение моделей у пира.
  Future<Map<String, Map<String, dynamic>>> pullModels(
    List<String> modelIds, {
    String? deviceId,
  }) async {
    final entry = await _entryForRead(deviceId);
    final ref = 'm${++_ref}';
    final request = MeshModelsRequestData(modelIds: modelIds, ref: ref);
    // Zone-safe: см. pullTail.
    final completer = Completer<MeshModelsData>();
    completer.future.ignore();
    entry.models[ref] = completer;
    try {
      await entry.session.send(request.toFrame());
      return (await completer.future.timeout(config.pushTimeout)).models;
    } on TimeoutException {
      throw const MeshUnavailable(MeshUnavailable.timeout);
    } on MeshUnavailable {
      rethrow;
    } on Object {
      throw const MeshUnavailable(MeshUnavailable.peerLeft);
    } finally {
      entry.models.remove(ref);
    }
  }

  Future<_SessionEntry> _entryForRead(String? deviceId) async {
    if (!_started) {
      throw const MeshUnavailable(MeshUnavailable.notReady);
    }
    var entries = _readyEntries(deviceId: deviceId);
    if (entries.isEmpty) {
      if (deviceId != null) {
        final record = _peers[deviceId];
        if (record != null) {
          final entry = await _connectPeer(record);
          entries = [entry];
        }
      } else {
        for (final record in List<MeshPeerRecord>.of(_peers.values)) {
          try {
            entries.add(await _connectPeer(record));
          } on Object catch (e) {
            meshLog('mesh pull connect failed', e);
          }
        }
      }
    }
    if (entries.isEmpty) {
      throw const MeshUnavailable(MeshUnavailable.noPeer);
    }
    return entries.first;
  }

  List<_SessionEntry> _readyEntries({String? deviceId}) {
    final entries = <_SessionEntry>[];
    for (final entry in _sessions.values) {
      if (!entry.helloReceived) continue;
      if (deviceId != null && entry.peer.keys.deviceId != deviceId) continue;
      entries.add(entry);
    }
    return entries;
  }

  // -- Сопряжение (D6) -----------------------------------------------------

  /// Первое устройство: создаёт QR-оффер (`type: 'meshPair'`) и разрешает
  /// входящие запросы сопряжения до [cancelPairing]/[stop]/завершения
  /// сопряжения (после успешного PairAccept окно допуска незнакомых
  /// закрывается). Адрес в оффер попадает, если передан [addressHost]
  /// (порт по умолчанию — порт слушателя LAN-линка); без адреса сопряжение
  /// возможно только при работающем маяке или по адресам пиров.
  Future<MeshPairingOffer> beginPairing({
    String? name,
    String? addressHost,
    int? addressPort,
  }) async {
    if (!_started || _identity == null || _userId == null) {
      throw const MeshUnavailable(MeshUnavailable.notReady);
    }
    final keys = _ownKeys!;
    final device = MeshDeviceInfo(
      deviceId: keys.deviceId,
      userId: _userId!,
      name: name ?? 'device-${keys.deviceId.substring(0, 6)}',
    );
    MeshLinkEndpoint? address;
    if (addressHost != null) {
      final port = addressPort ?? link?.listenPort ?? 0;
      address = MeshLinkEndpoint(addressHost, port);
    }
    _pairingOffer = MeshPairingOffer(
        userId: _userId!, device: device, keys: keys, address: address);
    return _pairingOffer!;
  }

  /// Второе устройство: подключается по офферу из QR, представляется,
  /// ждёт подтверждения на первом устройстве.
  Future<MeshPeerInfo> confirmPairing(MeshPairingOffer offer) async {
    if (!_started || _identity == null || _userId == null) {
      throw const MeshUnavailable(MeshUnavailable.notReady);
    }
    if (link == null) {
      throw const MeshUnavailable(MeshUnavailable.notReady, 'no link');
    }
    if (offer.userId != _userId) {
      // v1 — только свои устройства (D2); партнёры — v2.
      throw const MeshUnavailable(MeshUnavailable.rejected,
          'pairing across users is not allowed in v1');
    }
    final address = offer.address;
    if (address == null) {
      throw ArgumentError.value(offer, 'offer', 'no address in offer');
    }
    final conn = await link!
        .connect(address, timeout: config.connectTimeout)
        .catchError((Object _) {
      throw const MeshUnavailable(MeshUnavailable.noPeer);
    });
    final channel = MeshRawChannel(conn);
    MeshHandshakeResult hs;
    try {
      hs = await MeshHandshake.initiator(channel, _identity!,
          timeout: config.handshakeTimeout);
    } on MeshHandshakeException catch (e) {
      // В logcat standalone-APK иначе пусто: ферма 31.12.2026 - таймаут
      // рукопожатия дебажился вслепую (медленная debug-JIT крипто на
      // low-end ответчике длиннее бюджета инициатора).
      meshLog('mesh pairing failed', e);
      await channel.close();
      throw MeshUnavailable(
          e.code == kHandshakeTimeoutCode
              ? MeshUnavailable.timeout
              : MeshUnavailable.rejected,
          'handshake: ${e.code}');
    } on Object catch (e) {
      meshLog('mesh pairing failed', e);
      await channel.close();
      throw MeshUnavailable(MeshUnavailable.rejected, 'handshake failed: $e');
    }
    // Аутентификация оффера (D6/2.4): рукопожатие идёт с тем, кто ответил
    // на адрес из QR, — сверяем его идентичность с ключами оффера побайтово,
    // иначе активный атакующий в LAN закрепляется как «первое устройство»
    // (MITM по адресу, ревью №2).
    if (!_identityEquals(hs.peerIdentity, offer.keys)) {
      await channel.close();
      throw const MeshUnavailable(
          MeshUnavailable.rejected, 'offer keys mismatch');
    }
    try {
      final peerId = hs.peerIdentity.deviceId;
      final known = _peers[peerId];
      if (known != null) {
        if (!_identityEquals(known.keys, hs.peerIdentity)) {
          throw const MeshUnavailable(
              MeshUnavailable.rejected, 'pinned keys mismatch');
        }
        final entry =
            await _attach(hs.session, known, helloSent: true, outgoing: true);
        await _sendHello(entry);
        await _awaitHello(entry);
        return known.info(connected: true);
      }
      await hs.session
          .send(MeshPairRequestData(device: _ownDevice()).toFrame());
      final acceptFrame = await _firstFrame(hs.session,
          const {kFramePairAccept}, config.pairingApprovalTimeout,
          what: 'pairAccept');
      if (acceptFrame == null) {
        // Причина - в логе _firstFrame (frame error/closed/timeout).
        meshLog('mesh pairing failed', 'peer did not confirm');
        throw const MeshUnavailable(
            MeshUnavailable.rejected, 'pairing was not confirmed');
      }
      final accept = MeshPairAcceptData.tryParse(acceptFrame);
      if (accept == null) {
        throw const MeshUnavailable(
            MeshUnavailable.rejected, 'bad pairAccept');
      }
      final beaconKey = await hs.session.beaconKey();
      final record = MeshPeerRecord(
        keys: hs.peerIdentity,
        userId: accept.device.userId,
        name: accept.device.name,
        beaconKey: beaconKey,
        addresses: [address],
        lastSeenAt: DateTime.now(),
      );
      _peers[peerId] = record;
      unawaited(_persistPeers());
      final entry =
          await _attach(hs.session, record, helloSent: true, outgoing: true);
      await _sendHello(entry);
      await _awaitHello(entry);
      unawaited(_updateBeaconLabels());
      _emitPeers();
      return record.info(connected: true);
    } on Object {
      await hs.session.close();
      rethrow;
    }
  }

  /// Первое устройство: подтверждает входящий запрос (D6 — «первое
  /// подтверждает на экране»).
  Future<MeshPeerInfo> approvePairing(String deviceId) async {
    final pending = _pendingPairings[deviceId];
    if (pending == null) {
      throw ArgumentError.value(deviceId, 'deviceId', 'no pending pairing');
    }
    pending.decision.complete(true);
    return pending.result.future;
  }

  /// Первое устройство: отклоняет входящий запрос.
  Future<void> rejectPairing(String deviceId) async {
    final pending = _pendingPairings[deviceId];
    if (pending == null) {
      throw ArgumentError.value(deviceId, 'deviceId', 'no pending pairing');
    }
    pending.decision.complete(false);
    try {
      await pending.result.future;
    } on Object {
      // ожидаемо: отклонённый запрос завершается ошибкой rejected
    }
  }

  /// «Забыть устройство» (D6): ключ удаляется на данном устройстве,
  /// сессия рвётся. В v1 отзыв — руками на каждом устройстве.
  Future<void> unpair(String deviceId) async {
    if (_sessions.containsKey(deviceId)) {
      _dropSession(deviceId, code: MeshUnavailable.rejected);
    }
    final existed = _peers.remove(deviceId) != null;
    if (existed) {
      unawaited(_persistPeers());
      unawaited(_updateBeaconLabels());
      _emitPeers();
    }
  }

  void cancelPairing() {
    _pairingOffer = null;
  }

  // -- Входящие соединения ---------------------------------------------------

  Future<void> _handleIncoming(MeshLinkConnection conn) async {
    final channel = MeshRawChannel(conn);
    MeshHandshakeResult hs;
    try {
      hs = await MeshHandshake.responder(channel, _identity!,
          timeout: config.handshakeTimeout,
          // Допуск ДО криптографии: незнакомому канал закрывается молча
          // (ни hs2, ни ошибки; CPU-DoS снят — ревью PR 1).
          acceptPeer: _admitPeer);
    } on MeshHandshakeException catch (e) {
      meshLog('mesh incoming handshake failed', e);
      await channel.close();
      return;
    } on Object catch (e) {
      meshLog('mesh incoming failed', e);
      await channel.close();
      return;
    }
    try {
      await _afterHandshake(hs);
    } on Object catch (e) {
      meshLog('mesh incoming session failed', e);
      final pending = _pendingPairings.remove(hs.peerIdentity.deviceId);
      if (pending != null && !pending.result.isCompleted) {
        pending.result.completeError(const MeshUnavailable(
            MeshUnavailable.peerLeft, 'connection lost during pairing'));
      }
      await hs.session.close();
    }
  }

  /// Допуск на рукопожатие: известные пиры всегда; при открытом окне
  /// сопряжения — незнакомые тоже (pairRequest проверит пользователь).
  /// После завершённого сопряжения окно закрывается ([_incomingPairing]).
  Future<bool> _admitPeer(MeshIdentityPublic identity) async {
    if (!_started) return false;
    if (_peers.containsKey(identity.deviceId)) return true;
    return _pairingOffer != null;
  }

  Future<void> _afterHandshake(MeshHandshakeResult hs) async {
    final peerId = hs.peerIdentity.deviceId;
    if (peerId == ownDeviceId) {
      // Самосоединение — не заводим.
      await hs.session.close();
      return;
    }
    final known = _peers[peerId];
    if (known != null) {
      if (!_identityEquals(known.keys, hs.peerIdentity)) {
        meshLog('mesh pinned keys mismatch for $peerId');
        await _rejectWith(hs.session, MeshUnavailable.rejected);
        return;
      }
      await _attach(hs.session, known, helloSent: false, outgoing: false);
      return;
    }
    if (_pairingOffer != null) {
      await _incomingPairing(hs);
      return;
    }
    // Незнакомые отсечены молча ещё на hs1 (acceptPeer до криптографии,
    // раздел 2.4) — сюда попадают только известные/сопрягающиеся. Остаётся
    // защита от гонки (unpair между допуском и аттачем): ошибка и закрытие.
    meshLog('mesh rejected unpaired peer');
    await _rejectWith(hs.session, MeshUnavailable.rejected);
  }

  Future<void> _incomingPairing(MeshHandshakeResult hs) async {
    final session = hs.session;
    final peerId = hs.peerIdentity.deviceId;
    final reqFrame = await _firstFrame(session, const {kFramePairRequest},
        config.pairingApprovalTimeout,
        what: 'pairRequest');
    MeshPairRequestData? req;
    if (reqFrame != null) req = MeshPairRequestData.tryParse(reqFrame);
    if (req == null ||
        req.device.deviceId != peerId ||
        req.device.userId != _userId) {
      // Диагностика фермы: молчаливый отказ ответчика не отличить от
      // обрыва канала - причина обязательна (пустой кадр = пир ушёл,
      // не разобрался = битый запрос, расхождение id/userId = чужой).
      meshLog(
          'mesh incoming pairing rejected',
          reqFrame == null
              ? 'no pairRequest (peer left)'
              : req == null
                  ? 'bad pairRequest'
                  : req.device.deviceId != peerId
                      ? 'deviceId mismatch'
                      : 'userId mismatch');
      await _rejectWith(session, MeshUnavailable.rejected);
      return;
    }
    final pending = _PendingPairing(MeshPairingRequest(
        device: req.device, receivedAt: DateTime.now()));
    _pendingPairings[peerId] = pending;
    if (!_pairingRequestsCtl.isClosed) {
      _pairingRequestsCtl.add(pending.request);
    }
    bool approved;
    try {
      approved =
          await pending.decision.future.timeout(config.pairingApprovalTimeout);
    } on TimeoutException {
      approved = false;
    }
    _pendingPairings.remove(peerId);
    if (!approved) {
      // Причина в логе обязательна: молчаливый таймаут одобрения (пир
      // висел 120 с, вторая сторона - «pairing was not confirmed») не
      // отличить от обрыва канала (ферма 31.12.2026).
      meshLog(
          'mesh incoming pairing ${pending.decision.isCompleted ? 'declined' : 'timed out'}',
          req.device.name);
      if (!pending.result.isCompleted) {
        pending.result.completeError(
            const MeshUnavailable(MeshUnavailable.rejected, 'declined'));
      }
      await _rejectWith(session, MeshUnavailable.rejected);
      return;
    }
    if (!_started || _userId == null) {
      if (!pending.result.isCompleted) {
        pending.result
            .completeError(const MeshUnavailable(MeshUnavailable.notReady));
      }
      await session.close();
      return;
    }
    MeshPeerRecord? record;
    try {
      final beaconKey = await session.beaconKey();
      await session.send(MeshPairAcceptData(device: _ownDevice()).toFrame());
      // Запись о пире — только после УСПЕШНОГО send(PairAccept): обрыв
      // инициатора при подтверждении не оставляет stale-запись, блокирующую
      // повторное сопряжение (ревью PR 1).
      record = MeshPeerRecord(
        keys: hs.peerIdentity,
        userId: req.device.userId,
        name: req.device.name,
        beaconKey: beaconKey,
        lastSeenAt: DateTime.now(),
      );
      _peers[peerId] = record;
      unawaited(_persistPeers());
      // Сопряжение завершено — окно допуска незнакомых закрыто (acceptPeer).
      _pairingOffer = null;
      await _attach(session, record, helloSent: false, outgoing: false);
    } on Object {
      // Pending уже удалён из карты: без этого catch ожидающий
      // approvePairing висит вечно (бросок beaconKey/send на умершей сессии
      // не доходит до catch в _handleIncoming).
      if (!pending.result.isCompleted) {
        pending.result.completeError(const MeshUnavailable(
            MeshUnavailable.peerLeft, 'pairing aborted after approval'));
      }
      rethrow;
    }
    if (!pending.result.isCompleted) {
      // catch выше всегда rethrow: сюда попадаем только при успехе —
      // record присвоен (промоушен без `!`).
      pending.result.complete(record.info(connected: true));
    }
    unawaited(_updateBeaconLabels());
    _emitPeers();
    meshLog('mesh paired with ${req.device.name}');
  }

  Future<void> _rejectWith(MeshSession session, String code) async {
    meshLog('mesh rejecting peer', code);
    try {
      await session.send(MeshErrorData(code: code).toFrame());
    } on Object {
      // пир уже ушёл
    }
    await session.close();
  }

  /// Первый кадр заданного типа. `null` = неожиданный кадр/таймаут/закрытие.
  /// Причина завершения - в лог: молчаливый null не отличить от обрыва
  /// (ферма 31.12.2026 - запрос одобрения терялся в UI незаметно).
  Future<MeshFrame?> _firstFrame(
    MeshSession session,
    Set<String> types,
    Duration timeout, {
    String what = 'frame',
  }) async {
    final completer = Completer<MeshFrame?>();
    late StreamSubscription<MeshFrame> sub;
    sub = session.frames.listen((frame) {
      if (!completer.isCompleted) {
        if (types.contains(frame.type)) {
          completer.complete(frame);
        } else {
          completer.complete(null);
          meshLog('mesh first frame $what: unexpected frame ${frame.type}');
        }
      }
      sub.cancel();
    }, onError: (Object e) {
      if (!completer.isCompleted) {
        completer.complete(null);
        meshLog('mesh first frame $what: stream error', e);
      }
    }, onDone: () {
      if (!completer.isCompleted) {
        completer.complete(null);
        meshLog('mesh first frame $what: stream closed');
      }
    });
    return completer.future.timeout(timeout, onTimeout: () {
      unawaited(sub.cancel());
      meshLog('mesh first frame $what: timeout', timeout.toString());
      return null;
    });
  }

  // -- Сессии ---------------------------------------------------------------

  Future<_SessionEntry> _attach(
    MeshSession session,
    MeshPeerRecord peer, {
    required bool helloSent,
    required bool outgoing,
  }) async {
    if (!_started) {
      // stop() во время in-flight connect/handshake: сессию не аттачим.
      unawaited(session.close());
      throw const MeshUnavailable(MeshUnavailable.notReady);
    }
    final peerId = peer.keys.deviceId;
    final old = _sessions[peerId];
    if (old != null) {
      // Tie-break встречных подключений: остаётся сессия, чей ИНИЦИАТОР
      // (исходящая сторона на проводе) имеет меньший deviceId — решение
      // детерминированно одинаково на обеих сторонах, иначе взаимный
      // разрыв при одновременных wake() (ревью PR 1).
      if (!_candidateWins(old, candidateOutgoing: outgoing, peerId: peerId)) {
        unawaited(session.close());
        return old;
      }
      _dropSession(peerId, code: MeshUnavailable.peerLeft);
    }
    final entry = _SessionEntry(session, peer,
        helloSent: helloSent, outgoing: outgoing);
    _sessions[peerId] = entry;

    // Слушатели замкнуты на СВОЙ entry: при замене живой сессии новой
    // (встречные wake(), маяк+wake, повторное сопряжение) отложенный
    // onDone/onError старой не вычищает новую.
    session.frames.listen((frame) => _dispatch(entry, frame),
        onError: (Object e) {
          meshLog('mesh frames error', e);
          _dropSessionFor(entry, code: MeshUnavailable.peerLeft);
        },
        onDone: () => _dropSessionFor(entry, code: MeshUnavailable.peerLeft));
    session.faults.listen((fault) {
      meshLog('mesh session fault', fault);
      _dropSessionFor(entry, code: MeshUnavailable.peerLeft);
    });
    // Попарный ключ маяка выводится из sessionId: каждая новая сессия
    // обновляет его у обоих пиров (аттачат одну и ту же физическую сессию
    // — см. tie-break), метки маяка остаются симметричными.
    unawaited(_refreshBeaconKeyFor(entry));
    return entry;
  }

  /// Победитель tie-break: разные инициаторы — меньше deviceId; один
  /// инициатор (реконнект после fault) — свежая сессия заменяет.
  bool _candidateWins(
    _SessionEntry existing, {
    required bool candidateOutgoing,
    required String peerId,
  }) {
    final myId = _ownKeys?.deviceId;
    if (myId == null) return true;
    final existingInitiator = existing.outgoing ? myId : peerId;
    final candidateInitiator = candidateOutgoing ? myId : peerId;
    if (existingInitiator != candidateInitiator) {
      return candidateInitiator.compareTo(existingInitiator) < 0;
    }
    return true;
  }

  /// Обновляет beaconKey пира из sessionId свежей сессии.
  Future<void> _refreshBeaconKeyFor(_SessionEntry entry) async {
    final peerId = entry.peer.keys.deviceId;
    try {
      final beaconKey = await entry.session.beaconKey();
      final current = _peers[peerId] ?? entry.peer;
      final refreshed = MeshPeerRecord(
        keys: current.keys,
        userId: current.userId,
        name: current.name,
        beaconKey: beaconKey,
        addresses: current.addresses,
        lastSeenAt: current.lastSeenAt,
      );
      entry.peer = refreshed;
      _peers[peerId] = refreshed;
      unawaited(_persistPeers());
      unawaited(_updateBeaconLabels());
    } on Object catch (e) {
      // Сессия умерла (дропнет слушателями) — ключ обновит следующая.
      meshLog('mesh beacon key refresh failed', e);
    }
  }

  /// Дроп сессии её собственным слушателем: guard «этот entry ещё жив?».
  void _dropSessionFor(_SessionEntry entry, {required String code}) {
    if (_sessions[entry.peer.keys.deviceId] != entry) {
      return; // сессия уже заменена новой — stale-слушатель
    }
    _dropSession(entry.peer.keys.deviceId, code: code);
  }

  Future<void> _sendHello(_SessionEntry entry) async {
    entry.helloSent = true;
    try {
      await entry.session.send(MeshHelloData(
              device: _ownDevice(),
              heads: _provider?.helloHeads(
                    deviceId: entry.peer.keys.deviceId,
                  ) ??
                  const [])
          .toFrame());
    } on Object catch (e) {
      meshLog('mesh hello send failed', e);
      _dropSessionFor(entry, code: MeshUnavailable.peerLeft);
      throw const MeshUnavailable(MeshUnavailable.peerLeft);
    }
  }

  void _dispatch(_SessionEntry entry, MeshFrame frame) {
    if (frame.version != kMeshProtocolVersion) {
      // Чужая версия кадра — игнор, как неизвестный тип (раздел 10).
      meshLog('mesh ignored frame version ${frame.version}');
      return;
    }
    switch (frame.type) {
      case kFrameHello:
        _onHello(entry, frame);
        return;
      case kFrameAnnounce:
        final data = MeshAnnounceData.tryParse(frame);
        if (data != null) {
          _announcesCtl.addSafe(MeshAnnouncement(
            deviceId: entry.peer.keys.deviceId,
            heads: data.heads,
            initial: false,
          ));
        }
        return;
      case kFrameTailRequest:
        unawaited(_onTailRequest(entry, frame));
        return;
      case kFrameTail:
        final data = MeshTailData.tryParse(frame);
        if (data != null) {
          entry.tails.remove(data.registryId)?.complete(data);
        }
        return;
      case kFrameModelsRequest:
        unawaited(_onModelsRequest(entry, frame));
        return;
      case kFrameModels:
        final data = MeshModelsData.tryParse(frame);
        if (data != null) {
          entry.models.remove(data.ref)?.complete(data);
        }
        return;
      case kFramePackage:
        unawaited(_onPackage(entry, frame));
        return;
      case kFrameAck:
        final data = MeshAckData.tryParse(frame);
        if (data != null) {
          _acks.remove(data.ref)?.ack(data);
          entry.acks.remove(data.ref);
        }
        return;
      case kFramePairRequest:
        // pairRequest от УЖЕ известного пира: у него стёрлись данные —
        // повторное сопряжение не должно блокироваться stale-записью
        // (раньше кадр игнорировался, сканер вис до таймаута: ревью PR 1).
        unawaited(_onPairRequestFromKnown(entry, frame));
        return;
      case kFrameError:
        final data = MeshErrorData.tryParse(frame);
        meshLog('mesh peer error', data?.code);
        if (!entry.helloReceived) {
          // Отказ до hello (наш запрос отклонён пиром) — сессия бесполезна.
          _dropSessionFor(entry, code: MeshUnavailable.rejected);
          return;
        }
        _failEntry(entry, MeshUnavailable.rejected);
        return;
      default:
        // Неизвестный тип кадра игнорируется, канал живёт (раздел 10).
        meshLog('mesh ignored unknown frame type: ${frame.type}');
        return;
    }
  }

  void _onHello(_SessionEntry entry, MeshFrame frame) {
    final data = MeshHelloData.tryParse(frame);
    if (data == null) {
      _dropSessionFor(entry, code: MeshUnavailable.rejected);
      return;
    }
    final peerId = entry.peer.keys.deviceId;
    if (data.device.userId != _userId) {
      // v1 — только свои устройства (D2/2.4).
      meshLog('mesh hello from foreign user, closing');
      _dropSessionFor(entry, code: MeshUnavailable.rejected);
      return;
    }
    if (data.device.deviceId != peerId) {
      // Личность в Hello обязана совпадать с канальной.
      meshLog('mesh hello identity mismatch');
      _dropSessionFor(entry, code: MeshUnavailable.rejected);
      return;
    }
    final wasConnected = entry.helloReceived;
    entry.helloReceived = true;
    entry.peer.lastSeenAt = DateTime.now();
    if (!entry.helloWaiter.isCompleted) entry.helloWaiter.complete();
    if (!wasConnected) {
      _connectionCtl.addSafe(MeshConnectionEvent(
          deviceId: peerId, state: MeshConnectionState.connected));
      _emitPeers();
    }
    // Ответное hello: представиться, если мы принимающая сторона.
    if (!entry.helloSent) {
      entry.helloSent = true;
      unawaited(_sendHello(entry).then((_) {}, onError: (Object e) {
        meshLog('mesh hello reply failed', e);
      }));
    }
    if (data.heads.isNotEmpty) {
      _announcesCtl.addSafe(MeshAnnouncement(
          deviceId: peerId, heads: data.heads, initial: true));
    }
    unawaited(_persistPeers());
  }

  /// Повторное сопряжение от известного пира (pairRequest на живой
  /// сессии): пир закреплён и доказал личность подписью транскрипта —
  /// подтверждения на экране не требуется, beaconKey уже обновлён аттачем
  /// этой сессии.
  Future<void> _onPairRequestFromKnown(_SessionEntry entry, MeshFrame frame) async {
    final req = MeshPairRequestData.tryParse(frame);
    final peerId = entry.peer.keys.deviceId;
    if (req == null ||
        req.device.deviceId != peerId ||
        req.device.userId != _userId) {
      meshLog('mesh bad pairRequest from known peer');
      await _sendError(entry, MeshUnavailable.rejected);
      _dropSessionFor(entry, code: MeshUnavailable.rejected);
      return;
    }
    if (!_started) return;
    final current = _peers[peerId] ?? entry.peer;
    final updated = MeshPeerRecord(
      keys: current.keys,
      userId: current.userId,
      name: req.device.name,
      beaconKey: current.beaconKey,
      addresses: current.addresses,
      lastSeenAt: DateTime.now(),
    );
    entry.peer = updated;
    _peers[peerId] = updated;
    unawaited(_persistPeers());
    try {
      await entry.session
          .send(MeshPairAcceptData(device: _ownDevice()).toFrame());
    } on Object {
      // пир ушёл — дропнет слушатель сессии
    }
    meshLog('mesh re-paired with ${req.device.name}');
    _emitPeers();
  }

  Future<void> _onTailRequest(_SessionEntry entry, MeshFrame frame) async {
    final request = MeshTailRequestData.tryParse(frame);
    if (request == null || _provider == null) {
      await _sendError(entry, MeshUnavailable.rejected);
      return;
    }
    try {
      final tail = await _provider!.onTailRequest(
        request,
        deviceId: entry.peer.keys.deviceId,
      ).timeout(config.pushTimeout);
      await entry.session.send(tail.toFrame());
    } on Object catch (e) {
      meshLog('mesh tail request failed', e);
      await _sendError(entry, MeshUnavailable.rejected);
    }
  }

  Future<void> _onModelsRequest(_SessionEntry entry, MeshFrame frame) async {
    final request = MeshModelsRequestData.tryParse(frame);
    if (request == null || _provider == null) {
      await _sendError(entry, MeshUnavailable.rejected);
      return;
    }
    try {
      final models = await _provider!.onModelsRequest(
        request.modelIds,
        deviceId: entry.peer.keys.deviceId,
      ).timeout(config.pushTimeout);
      await entry.session
          .send(MeshModelsData(ref: request.ref, models: models).toFrame());
    } on Object catch (e) {
      meshLog('mesh models request failed', e);
      await _sendError(entry, MeshUnavailable.rejected);
    }
  }

  Future<void> _onPackage(_SessionEntry entry, MeshFrame frame) async {
    final package = MeshPackageFrame.tryParse(frame);
    if (package == null) {
      await _sendError(entry, MeshUnavailable.rejected);
      return;
    }
    if (!_packagesCtl.isClosed) _packagesCtl.add(package);
    final provider = _provider;
    if (provider == null) {
      await _sendError(entry, MeshUnavailable.rejected);
      return;
    }
    try {
      await provider.onPackage(
        package,
        deviceId: entry.peer.keys.deviceId,
      ).timeout(config.pushTimeout);
      await entry.session.send(MeshAckData(ref: package.ref).toFrame());
    } on Object catch (e) {
      meshLog('mesh package rejected', e);
      await _sendError(entry, MeshUnavailable.rejected);
    }
  }

  Future<void> _sendError(_SessionEntry entry, String code) async {
    try {
      await entry.session.send(MeshErrorData(code: code).toFrame());
    } on Object {
      // пир ушёл
    }
  }

  // -- Исходящие подключения ---------------------------------------------------

  /// Дедуп in-flight (ревью PR 1): маяк+wake+push при старте одновременно
  /// получают ОДНО рукопожатие — остальные ждут его результат.
  Future<_SessionEntry> _connectPeer(MeshPeerRecord record,
      {MeshLinkEndpoint? hint}) async {
    final lnk = link;
    if (lnk == null || !_started) {
      throw const MeshUnavailable(MeshUnavailable.notReady);
    }
    final peerId = record.keys.deviceId;
    final existing = _sessions[peerId];
    if (existing != null && existing.helloReceived) return existing;
    final inflight = _connecting[peerId];
    if (inflight != null) return inflight;
    final future = _doConnectPeer(record, hint: hint);
    _connecting[peerId] = future;
    // Часть ждущих может отвалиться до await — ошибка future не unhandled.
    future.ignore();
    try {
      return await future;
    } finally {
      if (identical(_connecting[peerId], future)) {
        _connecting.remove(peerId);
      }
    }
  }

  Future<_SessionEntry> _doConnectPeer(MeshPeerRecord record,
      {MeshLinkEndpoint? hint}) async {
    final lnk = link!;
    final peerId = record.keys.deviceId;
    final endpoints = <MeshLinkEndpoint>[
      ?hint,
      ...record.addresses.where((a) => a != hint),
    ];
    if (endpoints.isEmpty) {
      throw const MeshUnavailable(MeshUnavailable.noPeer, 'no addresses');
    }
    Object? lastError;
    for (final endpoint in endpoints) {
      if (!_started) {
        throw const MeshUnavailable(MeshUnavailable.notReady);
      }
      MeshLinkConnection conn;
      try {
        conn = await lnk.connect(endpoint, timeout: config.connectTimeout);
      } on Object catch (e) {
        lastError = e;
        continue;
      }
      final channel = MeshRawChannel(conn);
      MeshHandshakeResult hs;
      try {
        hs = await MeshHandshake.initiator(channel, _identity!,
            timeout: config.handshakeTimeout);
      } on Object catch (e) {
        // Причину в лог: таймаут криптоработы ответчика vs сеть не отличить
        // молча (ферма 31.12.2026).
        meshLog('mesh connect handshake failed ($endpoint)', e);
        await channel.close();
        lastError = e;
        continue;
      }
      if (!_identityEquals(hs.peerIdentity, record.keys)) {
        // Ключи не совпали с закреплёнными — это не наш пир.
        meshLog('mesh pinned keys mismatch on connect to $peerId');
        await _rejectWith(hs.session, MeshUnavailable.rejected);
        throw const MeshUnavailable(
            MeshUnavailable.rejected, 'pinned keys mismatch');
      }
      if (!_started) {
        // stop() во время handshake.
        await hs.session.close();
        throw const MeshUnavailable(MeshUnavailable.notReady);
      }
      final entry = await _attach(hs.session, record,
          helloSent: true, outgoing: true);
      await _sendHello(entry);
      await _awaitHello(entry);
      return entry;
    }
    meshLog('mesh connect failed', lastError);
    throw const MeshUnavailable(MeshUnavailable.noPeer);
  }

  Future<void> _awaitHello(_SessionEntry entry) async {
    if (entry.helloReceived) return;
    final peerId = entry.peer.keys.deviceId;
    try {
      await entry.helloWaiter.future.timeout(config.pushTimeout);
    } on TimeoutException {
      _dropSessionFor(entry, code: MeshUnavailable.timeout);
      throw const MeshUnavailable(MeshUnavailable.timeout, 'no hello');
    }
    if (!_sessions.containsKey(peerId)) {
      throw const MeshUnavailable(MeshUnavailable.peerLeft);
    }
  }

  // -- Служебное ---------------------------------------------------------------

  MeshDeviceInfo _ownDevice() {
    final keys = _ownKeys!;
    return MeshDeviceInfo(
      deviceId: keys.deviceId,
      userId: _userId!,
      name: 'device-${keys.deviceId.substring(0, 6)}',
    );
  }

  bool _identityEquals(MeshIdentityPublic a, MeshIdentityPublic b) {
    return _listEquals(a.ed25519, b.ed25519) &&
        _listEquals(a.x25519, b.x25519);
  }

  bool _listEquals(List<int> a, List<int> b) {
    if (identical(a, b)) return true;
    if (a.length != b.length) return false;
    for (var i = 0; i < a.length; i++) {
      if (a[i] != b[i]) return false;
    }
    return true;
  }

  void _dropSession(String deviceId, {required String code}) {
    final entry = _sessions.remove(deviceId);
    if (entry == null) return;
    entry.helloReceived = false;
    _failEntry(entry, code);
    if (!entry.helloWaiter.isCompleted) {
      entry.helloWaiter.completeError(MeshUnavailable(code));
    }
    unawaited(entry.session.close());
    _connectionCtl.addSafe(MeshConnectionEvent(
        deviceId: deviceId,
        state: MeshConnectionState.disconnected,
        code: code));
    _emitPeers();
  }

  void _failEntry(_SessionEntry entry, String code) {
    for (final ref in List<String>.of(entry.acks.keys)) {
      entry.acks.remove(ref);
      _acks[ref]?.peerLost(code);
    }
    for (final completer in entry.tails.values) {
      if (!completer.isCompleted) {
        completer.completeError(MeshUnavailable(code));
      }
    }
    entry.tails.clear();
    for (final completer in entry.models.values) {
      if (!completer.isCompleted) {
        completer.completeError(MeshUnavailable(code));
      }
    }
    entry.models.clear();
  }

  void _failAllAcks(MeshUnavailable error) {
    for (final waiter in _acks.values) {
      if (!waiter.isCompleted) waiter.completer.completeError(error);
    }
    _acks.clear();
  }

  Future<void> _persistPeers() async {
    final userId = _userId;
    if (userId == null) return;
    try {
      await peerStore.savePeers(userId, List.of(_peers.values));
    } on Object catch (e) {
      meshLog('mesh peer store save failed', e);
    }
  }

  void _emitPeers() {
    if (_peersCtl.isClosed) return;
    _peersCtl.addSafe(peersSnapshot);
  }

  /// Закрытие хранилища (тесты): stop + закрытие потоков.
  Future<void> dispose() async {
    await stop();
    await _peersCtl.close();
    await _announcesCtl.close();
    await _packagesCtl.close();
    await _connectionCtl.close();
    await _pairingRequestsCtl.close();
  }
}

/// Потоки хранилища переживают dispose подписчиков: add после close не роняет.
extension _MeshControllerSafe<T> on StreamController<T> {
  void addSafe(T value) {
    if (!isClosed) add(value);
  }
}
