// LAN-тест MeshStorage v1 на loopback (шаг 51, PR 1): два MeshStorage с
// реальными LanMeshLink (dart:io, TCP 127.0.0.1) — сопряжение по QR-офферу
// с адресом, рукопожатие поверх TCP, квитанция push, остановка линка.
// boundPort берётся у реального LanMeshLink (lan_link_io.dart).
import 'dart:async';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:kinnee/repository/mesh/mesh.dart';

class _RecordingProvider implements MeshEnvelopeProvider {
  final packages = <MeshPackageFrame>[];

  @override
  Future<void> onPackage(MeshPackageFrame package) async {
    packages.add(package);
  }

  @override
  Future<MeshTailData> onTailRequest(MeshTailRequestData request) async {
    throw StateError('no tail in this test');
  }

  @override
  Future<Map<String, Map<String, dynamic>>> onModelsRequest(
      List<String> modelIds) async {
    return const {};
  }

  @override
  List<MeshRegistryHead> helloHeads() => const [];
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
}
