// Shared body of the two-device mesh e2e (шаг 51, PR 2 — гейт мержа). DO NOT
// run this file directly — it has no main(); entrypoints are
// mesh_e2e_a_test.dart (role a, AYYA T1 — offer-устройство) and
// mesh_e2e_b_test.dart (role b, POCO gust — сканирующее). Роль — аргумент
// функции, запечённая в исходник entrypoint'а, НЕ dart-define: два
// параллельных flutter test делят kernel-кэш, dart-define-роль получает
// оба процесса (см. acquaintance_e2e_body.dart).
//
// MeshStorage инстанцируется напрямую: посадка в app ещё не сделана —
// интеграционный тест имеет право instantiate. Без UI и без прод-RTDB:
// координация пары — UDP-канал офферов на том же Wi-Fi (порт 47395); каждый
// узел рассылает meshPair-оффер и контактный адрес, оффер serves сигналом
// готовности фазы. Прод-правила не пускают raw-узлы, ручная копировка из
// логов ненадёжна — UDP выбрал как самый устойчивый канал.
//
// Позитив: сопряжение (оффер → confirm → закрепление ключей), discovery
// маяком в обе стороны (адреса пиров стёрты в сторах — соединение возможно
// только по метке HMAC попарного ключа), push A→B и B→A с ACK, pullTail/
// pullModels после рестарта линков, stop()/start() тех же экземпляров,
// встречные wake() (tie-break — ровно одна сессия).
// Негатив: оффер с чужими ключами по адресу пира → rejected без записи
// (MITM по адресу — блокирующее 2 #186); рукопожатие незнакомого при
// закрытом окне — ни ответа, ни нагрузки (acceptPeer PR 2); обрыв пира
// посреди передачи → peer-left без зависания; decline подтверждения →
// записи нет; pairRequest от известного пира → повторное сопряжение без
// stale-блока.
//
// Фикстуры: свежие сиды MemoryMeshKeyStore (память прогона), секреты не
// печатаются — в логах только отпечатки и коды.
library;

import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:integration_test/integration_test.dart';
import 'package:kinnee/repository/mesh/mesh.dart';

/// UDP-порт координационного канала офферов/маркеров.
const int kCoordPort = 47395;

/// Фиксированные TCP-порты линков: адреса пиров переживают stop/start.
const int kTcpPortA = 47510;
const int kTcpPortB = 47511;

const String kUser = 'mesh-e2e-user-1';

/// Поставщик конвертов с гейтом (негатив «обрыв пира посреди передачи»).
class _Provider implements MeshEnvelopeProvider {
  final packages = <MeshPackageFrame>[];
  final Map<String, Completer<void>> ackGates = {};

  @override
  Future<void> onPackage(MeshPackageFrame package,
      {required String deviceId}) async {
    packages.add(package);
    final gate = ackGates[package.ref];
    if (gate != null) {
      await gate.future;
    }
  }

  @override
  Future<MeshTailData> onTailRequest(MeshTailRequestData request,
      {required String deviceId}) async {
    return const MeshTailData(
      registryId: 'mesh-e2e-rid',
      transactions: [
        {'idx': 0, 't': {'i': 0}},
      ],
      models: {
        'mesh-e2e-m1': {'json': {'k': 'v'}},
      },
    );
  }

  @override
  Future<Map<String, Map<String, dynamic>>> onModelsRequest(
      List<String> modelIds,
      {required String deviceId}) async {
    return {
      for (final id in modelIds)
        if (id == 'mesh-e2e-m1') id: {'json': {'k': 'v'}},
    };
  }

  @override
  List<MeshRegistryHead> helloHeads({String? deviceId}) => const [];
}

class _PeerInfo {
  final String addr;
  final int tcpPort;
  const _PeerInfo(this.addr, this.tcpPort);

  MeshLinkEndpoint get endpoint => MeshLinkEndpoint(addr, tcpPort);
}

/// Координационный UDP-канал: широковещательная рассылка своего payload
/// (оффер/инфо/маркер) и приём чужого. Payload — последний установленный.
/// [peerIp] (dart-define MESH_PEER_IP) — unicast-дубль рассылки: часть
/// роутеров фильтрует broadcast между клиентами (ферма), unicast доходит.
class _CoordChannel {
  _CoordChannel._(this.role, this.peerIp, RawDatagramSocket socket) {
    _socket = socket;
    _socket!.broadcastEnabled = true;
    _socket!.listen((event) {
      if (event != RawSocketEvent.read) return;
      while (true) {
        final datagram = _socket!.receive();
        if (datagram == null) break;
        _received++;
        _handle(datagram);
      }
    });
  }

  static Future<_CoordChannel> open(String role, String peerIp) async {
    final socket = await RawDatagramSocket.bind(
      InternetAddress.anyIPv4,
      kCoordPort,
      reuseAddress: true,
      reusePort: false,
    );
    return _CoordChannel._(role, peerIp, socket);
  }

  final String role;
  final String peerIp;
  RawDatagramSocket? _socket;
  Timer? _timer;
  String? _infoAddr;
  int? _infoPort;
  MeshPairingOffer? _offer;
  int _sent = 0;
  int _received = 0;
  int _ticks = 0;
  final _markers = <String, Completer<void>>{};
  // Кэш маркеров: маркер мог прийти до waitMarker (пачка дубликатов +
  // lossy broadcast) — поздний wait возвращает управление мгновенно.
  final _seenMarkers = <String>{};
  final _offers = <String, Completer<MeshPairingOffer>>{};
  final _infos = <String, Completer<_PeerInfo>>{};
  // Кэш последних значений: датаграмма, пришедшая ДО waitOffer/waitInfo,
  // не теряется (ранний дроп давал вечное ожидание оффера — ферма, прогон 5).
  final _lastOffers = <String, MeshPairingOffer>{};
  final _lastInfos = <String, _PeerInfo>{};

  void _handle(Datagram datagram) {
    Object? decoded;
    try {
      decoded = jsonDecode(utf8.decode(datagram.data));
    } on FormatException {
      return;
    }
    if (decoded is! Map<String, dynamic>) return;
    final from = decoded['from'];
    if (from is! String || from == role) return; // своё не принимаем
    // Маркер (одноразовый сигнал фазы; шлётся пачкой дубликатов).
    if (decoded['kind'] == 'marker') {
      final name = decoded['marker'];
      if (name is String) {
        _seenMarkers.add(name);
        _markers.remove(name)?.complete();
      }
      return;
    }
    // Оффер и инфо НЕЗАВИСИМЫ и живут в одном payload: парсим всё, что
    // есть (без switch по kind — поля заменяют друг друга по фазам).
    final raw = decoded['offer'];
    if (raw is Map<String, dynamic>) {
      final offer = MeshPairingOffer.tryParse(raw);
      if (offer != null) {
        _lastOffers[from] = offer;
        _offers.remove(from)?.complete(offer);
      }
    }
    final addr = decoded['addr'];
    final port = decoded['tcpPort'];
    if (addr is String && port is int) {
      final info = _PeerInfo(addr, port);
      _lastInfos[from] = info;
      _infos.remove(from)?.complete(info);
    }
  }

  /// Периодический payload: инфо-адрес всегда, оффер — когда открыт.
  /// Рассылается каждые 700 мс: broadcast + unicast-дубль пиру (если задан
  /// MESH_PEER_IP) — payload обязан нести 'from' (роль): приёмник дропает
  /// датаграммы без отправителя. Инфо НЕ прекращает рассылаться при
  /// установке оффера (оба поля независимы — иначе поздно стартовавший
  /// пир вечно ждал адрес).
  void setInfo(String addr, int port) {
    _infoAddr = addr;
    _infoPort = port;
    _startTimer();
  }

  void setOffer(MeshPairingOffer offer) {
    _offer = offer;
    _startTimer();
  }

  /// Одноразовый маркер фазы: пачка из 6 датаграмм (потери/поздняя подписка).
  Future<void> broadcastMarker(String name) async {
    final data = utf8
        .encode(jsonEncode({'from': role, 'kind': 'marker', 'marker': name}));
    for (var i = 0; i < 6; i++) {
      _sendRaw(data);
      await Future<void>.delayed(const Duration(milliseconds: 120));
    }
  }

  void _startTimer() {
    _timer ??= Timer.periodic(const Duration(milliseconds: 700), (_) {
      _ticks++;
      final data = utf8.encode(jsonEncode(_payloadMap()));
      _sendRaw(data);
      // Диагностика канала раз в ~5 с: таймеры живы? доходит ли сеть?
      if (_ticks % 7 == 0) {
        // ignore: avoid_print
        print('MESH-E2E coord tick#$_ticks to=$peerIp '
            'sent=$_sent received=$_received');
      }
    });
  }

  Map<String, dynamic> _payloadMap() => {
        'from': role,
        'addr': ?_infoAddr,
        'tcpPort': ?_infoPort,
        'offer': ?_offer?.toJson(),
      };

  void _sendRaw(List<int> data) {
    final socket = _socket;
    if (socket == null) return;
    try {
      socket.send(data, InternetAddress('255.255.255.255'), kCoordPort);
      _sent++;
    } on Object catch (e) {
      // Broadcast может резаться прошивкой — не роняем (unicast-дубль ниже).
      // ignore: avoid_print
      print('MESH-E2E coord broadcast failed: $e');
    }
    if (peerIp.isNotEmpty) {
      try {
        socket.send(data, InternetAddress(peerIp), kCoordPort);
      } on Object catch (e) {
        // ignore: avoid_print
        print('MESH-E2E coord unicast failed: $e');
      }
    }
  }

  /// Диагностика канала (в отчёт): sent/received счётчики.
  String get stats => 'sent=$_sent received=$_received';

  Future<void> waitMarker(String name,
      {Duration timeout = const Duration(seconds: 60)}) {
    // Кэш: маркер мог прийти до подписки (пачка дубликатов).
    if (_seenMarkers.contains(name)) return Future<void>.value();
    return _markers
        .putIfAbsent(name, Completer<void>.new)
        .future
        .timeout(timeout);
  }

  Future<MeshPairingOffer> waitOffer(String fromRole,
      {Duration timeout = const Duration(seconds: 60)}) {
    // Кэш: оффер мог прийти до подписки (роли стартуют асимметрично).
    final cached = _lastOffers[fromRole];
    if (cached != null) return Future<MeshPairingOffer>.value(cached);
    return _offers
        .putIfAbsent(fromRole, Completer<MeshPairingOffer>.new)
        .future
        .timeout(timeout);
  }

  Future<_PeerInfo> waitInfo(String fromRole,
      {Duration timeout = const Duration(seconds: 60)}) {
    final cached = _lastInfos[fromRole];
    if (cached != null) return Future<_PeerInfo>.value(cached);
    return _infos
        .putIfAbsent(fromRole, Completer<_PeerInfo>.new)
        .future
        .timeout(timeout);
  }

  Future<void> close() async {
    _timer?.cancel();
    _socket?.close();
    _socket = null;
  }
}

/// Первый не-loopback IPv4 устройства (адрес в оффере/инфо).
Future<String> _lanIp() async {
  final interfaces =
      await NetworkInterface.list(type: InternetAddressType.IPv4);
  for (final iface in interfaces) {
    for (final addr in iface.addresses) {
      if (!addr.isLoopback) return addr.address;
    }
  }
  throw StateError('no non-loopback IPv4 address');
}

Future<void> _until(bool Function() condition,
    {Duration timeout = const Duration(seconds: 30),
    String reason = 'condition not met'}) async {
  final deadline = DateTime.now().add(timeout);
  while (!condition()) {
    if (DateTime.now().isAfter(deadline)) {
      fail('$reason (timeout ${timeout.inSeconds}s)');
    }
    await Future<void>.delayed(const Duration(milliseconds: 100));
  }
}

void _log(String m) {
  // ignore: avoid_print
  print('MESH-E2E $m');
}

MeshDeviceInfo _deviceOf(MeshIdentityPublic keys, String name) =>
    MeshDeviceInfo(deviceId: keys.deviceId, userId: kUser, name: name);

/// Тело двухфизического e2e. [role] — 'a' (offer-устройство) или 'b'.
Future<void> runMeshE2e(String role) async {
  IntegrationTestWidgetsFlutterBinding.ensureInitialized();
  test('mesh e2e farm (роль $role): pairing, beacon, push/pull, негативы',
      () async {
    final other = role == 'a' ? 'b' : 'a';
    final myPort = role == 'a' ? kTcpPortA : kTcpPortB;
    final myIp = await _lanIp();
    // IP пира (dart-define из скрипта фермы): unicast-дубль координации и
    // unicast-маяк — broadcast между клиентами часть роутеров фильтрует.
    final peerIp =
        const String.fromEnvironment('MESH_PEER_IP', defaultValue: '');
    _log('role=$role ip=$myIp tcpPort=$myPort peerIp=$peerIp');

    final provider = _Provider();
    final link = LanMeshLink(requestedPort: myPort);
    final beacon = MeshBeacon(
        broadcastAddress:
            peerIp.isEmpty ? '255.255.255.255' : peerIp);
    final keyStore = MemoryMeshKeyStore();
    final peerStore = MemoryMeshPeerStore();
    final storage = MeshStorage(
      link: link,
      beacon: beacon,
      config: const MeshStorageConfig(
        pushTimeout: Duration(seconds: 15),
        handshakeTimeout: Duration(seconds: 8),
        connectTimeout: Duration(seconds: 8),
      ),
      keyStore: keyStore,
      peerStore: peerStore,
    );
    storage.serve(provider);
    final coord = await _CoordChannel.open(role, peerIp);

    /// Стирает адреса пиров в СТОРЕ: после stop/start соединение возможно
    /// только через маяк (сильное доказательство discovery, D7).
    Future<void> stripPeerAddresses() async {
      final peers = await peerStore.loadPeers(kUser);
      await peerStore.savePeers(kUser, [
        for (final p in peers)
          MeshPeerRecord(
            keys: p.keys,
            userId: p.userId,
            name: p.name,
            beaconKey: p.beaconKey,
            addresses: const [],
            lastSeenAt: p.lastSeenAt,
          ),
      ]);
    }

    /// Возвращает пиру его адрес в СТОРЕ (для фазы встречных wake).
    Future<void> restorePeerAddress(_PeerInfo peerAddr) async {
      final peers = await peerStore.loadPeers(kUser);
      await peerStore.savePeers(kUser, [
        for (final p in peers)
          MeshPeerRecord(
            keys: p.keys,
            userId: p.userId,
            name: p.name,
            beaconKey: p.beaconKey,
            addresses: [peerAddr.endpoint],
            lastSeenAt: p.lastSeenAt,
          ),
      ]);
    }

    try {
      await storage.start(kUser);
      coord.setInfo(myIp, myPort);
      _log('P0: started device=${storage.ownDeviceId!.substring(0, 8)}');

      // ------------------------------------------------ P1: сопряжение --
      // Роль a открывает окно и рассылает оффер; роль b подтверждает по
      // принятому офферу (UDP-канал), a одобряет на экране-заглушке.
      if (role == 'a') {
        final myOffer =
            await storage.beginPairing(addressHost: myIp, addressPort: myPort);
        coord.setOffer(myOffer);
        _log('P1: broadcasting offer (${coord.stats}), waiting peer request');
        final request =
            await storage.pairingRequests.first.timeout(const Duration(seconds: 90));
        // peerId — из ЗАПРОСА: запись пира появляется только после PairAccept.
        final peerId = request.device.deviceId;
        await storage.approvePairing(peerId);
        _log('P1: approved peer=${peerId.substring(0, 8)}');
      } else {
        final peerOffer = await coord.waitOffer('a');
        _log('P1: offer received, confirming');
        final info = await storage.confirmPairing(peerOffer);
        expect(info.connected, isTrue);
      }
      await _until(() => storage.hasReadyPeer,
          timeout: const Duration(seconds: 40), reason: 'P1: not ready');
      expect(storage.peersSnapshot, hasLength(1));
      expect(storage.peersSnapshot.single.connected, isTrue);
      final peerId = storage.peersSnapshot.single.deviceId;
      _log('P1: paired and ready, peer=${peerId.substring(0, 8)}');

      // ------------------------------------- P2: push в обе стороны --
      final peerInfo = await coord.waitInfo(other);
      final ack = await storage.push(
        MeshPackageFrame(
          deviceId: storage.ownDeviceId!,
          seq: 1,
          ref: 'e2e-push-$role',
          edits: [
            {'id': 'mesh-e2e-m-$role', 'json': {'from': role}},
          ],
          deletes: const [],
        ),
        deviceId: peerId,
      );
      expect(ack.ref, 'e2e-push-$role');
      await _until(() => provider.packages.isNotEmpty,
          reason: 'P2: incoming package not received');
      expect(provider.packages.single.ref, 'e2e-push-$other');
      _log('P2: push/ACK ok both directions');

      // ------------------- P3: discovery маяком в обе стороны --
      // Стираем адреса пиров в сторах: соединение возможно только по метке
      // HMAC попарного ключа. Роли НЕ синхронизированы: каждая сторона
      // независимо стартует свой маяк и ловит маяк пира — чей маяк услышан,
      // тот и инициирует; tie-break сводит на одну сессию.
      // Толерантность к прошивкам: если маяк устройства не может СЛАТЬ
      // (Samsung/MIUI EPERM на UDP-send — пакет приходит мимо try/catch
      // через reportError), фаза reconnect-by-label заменяется
      // reconnect-by-address и документируется.
      await storage.stop();
      await stripPeerAddresses();
      await storage.start(kUser);
      await Future<void>.delayed(const Duration(seconds: 2));
      final beaconOk = beacon.sendHealthy;
      _log('P3: beacon sendHealthy=$beaconOk '
          'lastError=${beacon.lastSendError}');
      await storage.wake();
      if (beaconOk) {
        await _until(() => storage.hasReadyPeer,
            timeout: const Duration(seconds: 60),
            reason: 'P3: beacon discovery failed');
        _log('P3: beacon discovery ok ($role reconnected by label)');
      } else {
        _log('P3: beacon blocked by firmware — reconnect by addresses '
            '(documented limitation, запасной путь D7)');
        await restorePeerAddress(peerInfo);
        await storage.stop();
        await storage.start(kUser);
        await storage.wake();
        await _until(() => storage.hasReadyPeer,
            timeout: const Duration(seconds: 60),
            reason: 'P3: reconnect by addresses failed');
        _log('P3: reconnected by addresses');
      }

      // ------------------- P4: pull после рестарта линков --
      final tail =
          await storage.pullTail('mesh-e2e-rid', 0, null, deviceId: peerId);
      expect(tail.transactions, isNotEmpty);
      final models =
          await storage.pullModels(const ['mesh-e2e-m1'], deviceId: peerId);
      expect(models.keys, contains('mesh-e2e-m1'));
      _log('P4: pullTail/pullModels ok after link restart');

      // --------- P5: stop()/start() тех же экземпляров + tie-break --
      await restorePeerAddress(peerInfo);
      await storage.stop();
      await storage.start(kUser);
      if (role == 'b') {
        await coord.broadcastMarker('tiebreak-b-ready');
        _log('P5: b restarted, waiting a');
        await coord.waitMarker('tiebreak-a-ready');
      } else {
        _log('P5: waiting b restart');
        await coord.waitMarker('tiebreak-b-ready');
        await coord.broadcastMarker('tiebreak-a-ready');
      }
      // Встречные wake() обеих сторон: tie-break оставляет ровно одну
      // сессию (инициатор с меньшим deviceId).
      await storage.wake();
      await _until(() => storage.hasReadyPeer,
          timeout: const Duration(seconds: 60),
          reason: 'P5: cross wake did not connect');
      expect(storage.peersSnapshot, hasLength(1));
      expect(storage.peersSnapshot.single.connected, isTrue);
      final ack5 = await storage.push(
        MeshPackageFrame(
          deviceId: storage.ownDeviceId!,
          seq: 2,
          ref: 'e2e-tiebreak-$role',
          edits: const [],
          deletes: const [],
        ),
        deviceId: peerId,
      );
      expect(ack5.ref, 'e2e-tiebreak-$role');
      _log('P5: cross wake → одна сессия, push жив');

      // ---- P6: MITM по адресу — оффер с чужими ключами → rejected --
      // Пир (b) открывает окно и рассылает ПОДЛИННЫЙ оффер; мы строим
      // оффер с НАШИМИ ключами по АДРЕСУ пира: ответившие ключи ≠ ключи
      // оффера → rejected, записи нет.
      if (role == 'b') {
        final winOffer =
            await storage.beginPairing(addressHost: myIp, addressPort: myPort);
        coord.setOffer(winOffer);
        _log('P6: b pairing window open, waiting mitm-done');
        await coord.waitMarker('mitm-done');
        storage.cancelPairing();
        await coord.broadcastMarker('mitm-cancelled');
        expect(storage.peersSnapshot, hasLength(1),
            reason: 'P6: MITM не должен добавлять запись b');
        _log('P6: b window closed, no records added');
      } else {
        final peerOffer = await coord.waitOffer('b');
        final myKeys = await _ownPublicKeys(storage);
        final mitmOffer = MeshPairingOffer(
          userId: peerOffer.userId,
          device: peerOffer.device,
          keys: myKeys, // ключи НЕ те, что ответят на адрес
          address: peerOffer.address,
        );
        await expectLater(
          storage.confirmPairing(mitmOffer),
          throwsA(isA<MeshUnavailable>()
              .having((e) => e.code, 'code', MeshUnavailable.rejected)),
        );
        expect(storage.peersSnapshot, hasLength(1),
            reason: 'P6: MITM не должен добавлять запись a');
        _log('P6: MITM offer rejected, no record');
        await coord.broadcastMarker('mitm-done');
        await coord.waitMarker('mitm-cancelled');
      }

      // --- P7: рукопожатие незнакомого при закрытом окне — молчание --
      final stranger = await MeshIdentity.generate();
      final strangerPub = await stranger.publicKey;
      final strangerConn = await link.connect(peerInfo.endpoint,
          timeout: const Duration(seconds: 8));
      final strangerChannel = MeshRawChannel(strangerConn);
      await expectLater(
        MeshHandshake.initiator(strangerChannel, stranger,
            timeout: const Duration(seconds: 8)),
        throwsA(isA<MeshHandshakeException>()),
      );
      // Ни ответа, ни нагрузки: кадра после hs1 нет — канал закрыт молча
      // (acceptPeer отсёк до криптографии).
      await expectLater(
        strangerChannel.readRawFrame(const Duration(seconds: 3)),
        throwsA(anything),
      );
      await strangerChannel.close();
      expect(storage.peersSnapshot, hasLength(1),
          reason: 'P7: незнакомый не должен оставлять следов');
      _log('P7: stranger handshake silently closed');
      await coord.broadcastMarker('stranger-done');
      if (role == 'a') {
        await coord.waitMarker('stranger-done');
      }

      // ------ P8: обрыв пира посреди передачи → peer-left, не зависание --
      // Роль b вешает свой провайдер на пакет (КЛЮЧ = ref пакета роли a),
      // видит его — и рвёт линк; роль a ждёт push и обязана получить
      // peer-left/timeout. (Ранний вариант прогонки 11.2: гейт был под
      // ключом 'e2e-hang' при ref 'e2e-hang-a' — lookup промахнулся, b
      // мгновенно ACKнула, push «успешно» завершился — fail 621.)
      if (role == 'b') {
        provider.ackGates['e2e-hang-a'] = Completer<void>();
        await coord.broadcastMarker('hang-gate-ready');
        await _until(() => provider.packages
            .any((p) => p.ref == 'e2e-hang-a'));
        _log('P8: b got gated package, dropping link');
        await Future<void>.delayed(const Duration(milliseconds: 500));
        await storage.stop();
        await storage.start(kUser);
        await storage.wake();
        await coord.broadcastMarker('hang-restarted');
        await _until(() => storage.hasReadyPeer,
            timeout: const Duration(seconds: 60),
            reason: 'P8: b did not reconnect');
        _log('P8: b restarted and reconnected');
      } else {
        await coord.waitMarker('hang-gate-ready');
        _log('P8: pushing gated package to peer');
        final hangPush = storage.push(
          MeshPackageFrame(
            deviceId: storage.ownDeviceId!,
            seq: 3,
            ref: 'e2e-hang-a',
            edits: const [],
            deletes: const [],
          ),
          deviceId: peerId,
        );
        Object? pushError;
        try {
          await hangPush.timeout(const Duration(seconds: 45));
          fail('P8: push must fail on peer drop');
        } on MeshUnavailable catch (e) {
          pushError = e;
          expect(
              e.code,
              anyOf(MeshUnavailable.peerLeft, MeshUnavailable.timeout,
                  MeshUnavailable.rejected));
        }
        _log('P8: peer drop → ${(pushError as MeshUnavailable).code}');
        await coord.waitMarker('hang-restarted');
        await storage.wake();
        await _until(() => storage.hasReadyPeer,
            timeout: const Duration(seconds: 60),
            reason: 'P8: a did not reconnect');
        _log('P8: a reconnected');
      }

      // ------------- P9: decline подтверждения → записи нет --
      if (role == 'b') {
        final declineOffer =
            await storage.beginPairing(addressHost: myIp, addressPort: myPort);
        coord.setOffer(declineOffer);
        final request = await storage.pairingRequests.first
            .timeout(const Duration(seconds: 90));
        await storage.rejectPairing(request.device.deviceId);
        storage.cancelPairing();
        await coord.broadcastMarker('decline-done');
        expect(storage.peersSnapshot, hasLength(1),
            reason: 'P9: decline не должен добавлять запись');
        _log('P9: decline ok, no record');
      } else {
        final bOffer = await coord.waitOffer('b');
        final rawConn = await link.connect(bOffer.address!,
            timeout: const Duration(seconds: 8));
        final rawChannel = MeshRawChannel(rawConn);
        final hs = await MeshHandshake.initiator(rawChannel, stranger,
            timeout: const Duration(seconds: 8));
        final outcome = hs.session.frames
            .firstWhere((fr) =>
                fr.type == kFramePairAccept || fr.type == kFrameError)
            .timeout(const Duration(seconds: 45));
        await hs.session
            .send(MeshPairRequestData(
                    // device обязан совпадать с канальной личностью:
                    // ключи СТРАНЖЕРА, не пира.
                    device: _deviceOf(strangerPub, 'decline-client'))
                .toFrame());
        final frame = await outcome;
        expect(frame.type, kFrameError,
            reason: 'P9: отклонённый запрос обязан вернуть error');
        await hs.session.close();
        _log('P9: decline received by raw client');
        await coord.waitMarker('decline-done');
      }

      // -- P10: pairRequest от известного пира — повторное сопряжение --
      // Двойник на ТЕХ ЖЕ сидах (та же идентичность) с ПУСТЫМ стором
      // пиров: пиру мы известны (закреплены), наш pairRequest обязан
      // получить auto-accept без экрана и без stale-блока.
      if (role == 'a') {
        final twin = MeshStorage(
          link: LanMeshLink(),
          config: const MeshStorageConfig(
            pushTimeout: Duration(seconds: 15),
            handshakeTimeout: Duration(seconds: 8),
            connectTimeout: Duration(seconds: 8),
          ),
          keyStore: keyStore, // ТЕ ЖЕ сиды → та же идентичность
          peerStore: MemoryMeshPeerStore(), // стор пиров «потерян»
        );
        try {
          await twin.start(kUser);
          final bOffer = await coord.waitOffer('b');
          final info = await twin.confirmPairing(bOffer);
          expect(info.connected, isTrue);
          _log('P10: re-pairing via pairRequest ok (auto-accept)');
          await coord.broadcastMarker('twin-done');
        } finally {
          await twin.dispose();
        }
      } else {
        final requests = <MeshPairingRequest>[];
        final reqSub = storage.pairingRequests.listen(requests.add);
        await coord.waitMarker('twin-done');
        await Future<void>.delayed(const Duration(milliseconds: 500));
        // Экрана подтверждения не было: pairRequest обработан авто-accept'ом.
        expect(requests, isEmpty,
            reason: 'P10: pairRequest известного пира не должен требовать экран');
        expect(storage.peersSnapshot, hasLength(1));
        expect(storage.peersSnapshot.single.connected, isTrue);
        await reqSub.cancel();
        _log('P10: b-side auto-accept ok, no record churn');
      }

      _log('ALL PHASES DONE for role $role (coord ${coord.stats})');
    } finally {
      await coord.close();
      await storage.dispose();
    }
  }, timeout: const Timeout(Duration(minutes: 30)));
}

/// Публичные ключи собственного устройства: оффер beginPairing несёт их;
/// окно тут же закрываем (побочный эффект — краткое открытие допуска).
Future<MeshIdentityPublic> _ownPublicKeys(MeshStorage storage) async {
  final offer = await storage.beginPairing();
  storage.cancelPairing();
  return offer.keys;
}

