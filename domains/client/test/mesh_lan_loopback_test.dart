// LAN-тест MeshStorage v1 на loopback (шаг 51, PR 1): два MeshStorage с
// реальными LanMeshLink (dart:io, TCP 127.0.0.1) — сопряжение по QR-офферу
// с адресом, рукопожатие поверх TCP, квитанция push, остановка линка,
// живой UDP-маяк и перезапуск линка stop→start (D10).
import 'package:flutter_test/flutter_test.dart';
import 'package:kinnee/repository/mesh/mesh.dart';

class _RecordingProvider implements MeshEnvelopeProvider {
  final packages = <MeshPackageFrame>[];

  @override
  Future<void> onPackage(MeshPackageFrame package,
      {required String deviceId}) async {
    packages.add(package);
  }

  @override
  Future<MeshTailData> onTailRequest(MeshTailRequestData request,
      {required String deviceId}) async {
    throw StateError('no tail in this test');
  }

  @override
  Future<Map<String, Map<String, dynamic>>> onModelsRequest(
      List<String> modelIds,
      {required String deviceId}) async {
    return const {};
  }

  @override
  List<MeshRegistryHead> helloHeads({String? deviceId}) => const [];
}

void main() {
  test(
      'два MeshStorage через LanMeshLink на 127.0.0.1: сопряжение, ACK, stop',
      () async {
    final config = const MeshStorageConfig(
      pushTimeout: Duration(seconds: 5),
      handshakeTimeout: Duration(seconds: 5),
      connectTimeout: Duration(seconds: 5),
      pairingApprovalTimeout: Duration(seconds: 10),
    );
    final linkA = LanMeshLink();
    final linkB = LanMeshLink();
    final providerA = _RecordingProvider();
    final storageA = MeshStorage(link: linkA, config: config);
    final storageB = MeshStorage(link: linkB, config: config);
    try {
      await storageA.start('user-1');
      await storageB.start('user-1');
      storageA.serve(providerA);
      expect(storageA.link!.listenPort, isNotNull);
      final tcpPort = storageA.link!.listenPort!;

      // QR-оффер с реальным адресом loopback.
      final offer = await storageA.beginPairing(addressHost: '127.0.0.1');
      expect(offer.address!.host, '127.0.0.1');
      expect(offer.address!.port, tcpPort);

      final requestFuture = storageA.pairingRequests.first;
      final confirmFuture = storageB.confirmPairing(offer);
      final request = await requestFuture.timeout(const Duration(seconds: 10));
      await storageA.approvePairing(request.device.deviceId);
      final info = await confirmFuture.timeout(const Duration(seconds: 10));
      expect(info.deviceId, storageA.ownDeviceId);
      expect(info.connected, isTrue);

      final deadline = DateTime.now().add(const Duration(seconds: 5));
      while (!storageB.hasReadyPeer) {
        if (DateTime.now().isAfter(deadline)) {
          fail('B did not become ready over TCP');
        }
        await Future<void>.delayed(const Duration(milliseconds: 20));
      }

      final ack = await storageB.push(
        MeshPackageFrame(
          deviceId: storageB.ownDeviceId!,
          seq: 1,
          ref: 'lan-1',
          edits: const [
            {'id': 'm1', 'json': {'k': 'v'}},
          ],
          deletes: const [],
        ),
        deviceId: storageA.ownDeviceId,
      );
      expect(ack.ref, 'lan-1');
      expect(providerA.packages.single.ref, 'lan-1');

      //Повторный push по живой сессии.
      final ack2 = await storageB.push(
        MeshPackageFrame(
          deviceId: storageB.ownDeviceId!,
          seq: 2,
          ref: 'lan-2',
          edits: const [],
          deletes: const [],
        ),
        deviceId: storageA.ownDeviceId,
      );
      expect(ack2.ref, 'lan-2');
      expect(providerA.packages, hasLength(2));
    } finally {
      await storageA.dispose();
      await storageB.dispose();
      expect(linkA.isStarted, isFalse);
      expect(linkB.isStarted, isFalse);
    }
  }, timeout: const Timeout(Duration(seconds: 60)));

  test('LanMeshLink.connect к мёртвому порту бросает (нет слушателя)',
      () async {
    final link = LanMeshLink();
    try {
      // Порт 1 на loopback почти наверняка не слушается; ошибки подключения
      // превращаются в исключение линка.
      await expectLater(
        link.connect(const MeshLinkEndpoint('127.0.0.1', 1),
            timeout: const Duration(seconds: 2)),
        throwsA(anything),
      );
    } finally {
      await link.stop();
    }
  }, timeout: const Timeout(Duration(seconds: 30)));

  test('MeshBeacon шлёт UDP на широковещательный адрес (SO_BROADCAST)',
      () async {
    // Фиксированный нестандартный порт (не kDefaultMeshBeaconPort, чтобы
    // не столкнуться с другими сьютами): внутри одного flutter test файлы
    // идут параллельными изолятами, тесты файла — последовательно.
    const port = 47391;
    final beacon = MeshBeacon(
      beaconPort: port,
      interval: const Duration(milliseconds: 100),
      // Ограниченный широковещательный адрес 255.255.255.255 — прод-путь
      // discovery (D7). Без SO_BROADCAST RawDatagramSocket.send молча
      // возвращает 0 (EACCES гасится в reportError) — датаграмм не будет.
      broadcastAddress: '255.255.255.255',
    );
    beacon.tcpPort = port;
    beacon.labels = const ['lbl-1'];
    try {
      await beacon.start();
      // Датаграмма на 255.255.255.255 доставляется локальному стеку:
      // маяк слышит и свой собственный broadcast — достаточно для
      // доказательства, что send реально уходит в сеть.
      final sighting =
          await beacon.received.first.timeout(const Duration(seconds: 10));
      expect(sighting.payload.tcpPort, port);
      expect(sighting.payload.labels, contains('lbl-1'));
    } finally {
      await beacon.stop();
    }
  }, timeout: const Timeout(Duration(seconds: 30)));

  test('LanMeshLink stop→start: входящие снова принимаются; маяк стартует',
      () async {
    final serverLink = LanMeshLink();
    final clientLink = LanMeshLink();
    try {
      await serverLink.start();
      await clientLink.start();
      final port = serverLink.listenPort;
      expect(port!, greaterThan(0));

      final first = serverLink.incoming.first;
      final c1 = await clientLink
          .connect(MeshLinkEndpoint('127.0.0.1', port))
          .timeout(const Duration(seconds: 5));
      final s1 = await first.timeout(const Duration(seconds: 5));
      await c1.close();
      await s1.close();

      // stop() и start() тех же экземпляров (D10: выход→вход).
      await serverLink.stop();
      await clientLink.stop();
      await serverLink.start();
      await clientLink.start();
      final port2 = serverLink.listenPort!;
      expect(port2, greaterThan(0), reason: 'слушатель перебинден');

      final second = serverLink.incoming.first;
      final c2 = await clientLink
          .connect(MeshLinkEndpoint('127.0.0.1', port2))
          .timeout(const Duration(seconds: 5));
      final s2 = await second.timeout(
        const Duration(seconds: 5),
        onTimeout: () =>
            fail('входящее соединение после stop→start не принято'),
      );
      await c2.close();
      await s2.close();

      // Маяк на том же экземпляре: stop→start поднимает сокет и рассылку.
      final beacon = MeshBeacon(
        beaconPort: 47392,
        interval: const Duration(milliseconds: 100),
        broadcastAddress: '255.255.255.255',
      );
      beacon.tcpPort = 1;
      beacon.labels = const ['lbl-restart'];
      await beacon.start();
      await beacon.stop();
      expect(beacon.isStarted, isFalse);
      await beacon.start();
      expect(beacon.isStarted, isTrue);
      final sighting =
          await beacon.received.first.timeout(const Duration(seconds: 10));
      expect(sighting.payload.labels, contains('lbl-restart'));
      await beacon.stop();
    } finally {
      await serverLink.stop();
      await clientLink.stop();
    }
  }, timeout: const Timeout(Duration(seconds: 60)));

  test('большой кадр по реальному TCP: фрагментация/склейка, изолят-разбор',
      () async {
    final config = const MeshStorageConfig(
      pushTimeout: Duration(seconds: 20),
      handshakeTimeout: Duration(seconds: 5),
      connectTimeout: Duration(seconds: 5),
      pairingApprovalTimeout: Duration(seconds: 10),
    );
    final linkA = LanMeshLink();
    final linkB = LanMeshLink();
    final providerA = _RecordingProvider();
    final storageA = MeshStorage(link: linkA, config: config);
    final storageB = MeshStorage(link: linkB, config: config);
    try {
      await storageA.start('user-1');
      await storageB.start('user-1');
      storageA.serve(providerA);
      final offer =
          await storageA.beginPairing(addressHost: '127.0.0.1');
      final requestFuture = storageA.pairingRequests.first;
      final confirmFuture = storageB.confirmPairing(offer);
      final request = await requestFuture.timeout(const Duration(seconds: 10));
      await storageA.approvePairing(request.device.deviceId);
      await confirmFuture.timeout(const Duration(seconds: 10));
      final deadline = DateTime.now().add(const Duration(seconds: 5));
      while (!storageB.hasReadyPeer) {
        if (DateTime.now().isAfter(deadline)) {
          fail('B did not become ready over TCP');
        }
        await Future<void>.delayed(const Duration(milliseconds: 20));
      }

      // ~2.8 МиБ нагрузки: TCP фрагментирует сегменты, ридер склеивает
      // кадры, jsonDecode и открытие конверта — в CPU-воркере (изоляте).
      final blob = List.filled(2800000, 'y').join();
      final ack = await storageB.push(
        MeshPackageFrame(
          deviceId: storageB.ownDeviceId!,
          seq: 1,
          ref: 'lan-big-1',
          edits: [
            {'id': 'm-big', 'json': {'blob': blob}},
          ],
          deletes: const [],
        ),
        deviceId: storageA.ownDeviceId,
      );
      expect(ack.ref, 'lan-big-1');
      final received = providerA.packages.single;
      expect(
          (received.edits.single['json'] as Map<String, dynamic>)['blob'],
          blob);
    } finally {
      await storageA.dispose();
      await storageB.dispose();
    }
  }, timeout: const Timeout(Duration(seconds: 90)));
}
