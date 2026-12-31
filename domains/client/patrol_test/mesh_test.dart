// Patrol-проверки MeshStorage (шаг 51, PR 2 — гейт мержа): у mesh НЕТ
// UI-посадки, поэтому patrol гоняет ДВИЖОК в процессе приложения на
// РЕАЛЬНОМ устройстве — два экземпляра MeshStorage на реальном TCP
// loopback (127.0.0.1, фиксированные порты) + негативы на живом сетевом
// стеке. Маяк (UDP broadcast) в patrol не участвует: два экземпляра в
// одном процессе потребовали бы два порта маяка, а self-receive broadcast
// на устройстве не гарантирован — discovery маяком покрыт ферма-e2e
// (mesh_e2e_body.dart, P3) и VM-сьютом; в patrol после UI-посадки PR 3
// маяк уйдёт под UI-сценарий.
//
// Нативные взаимодействия отсутствуют по той же причине (нет UI): ценность
// прогона — реальный сетевой стек устройства (TCP loopback, изоляты,
// lifecycle приложения) под patrol-харнессом.
//
// Позитив: сопряжение (оффер с loopback-адресом → confirm → закрепление)
// и push/ACK. Негативы: MITM по адресу (оффер с чужими ключами →
// rejected, записей нет); рукопожатие незнакомого при закрытом окне —
// молчаливое отсечение на hs1 (acceptPeer из PR 2).
library;

import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:kinnee/repository/mesh/mesh.dart';
import 'package:patrol/patrol.dart';

const _cfg = MeshStorageConfig(
  pushTimeout: Duration(seconds: 10),
  handshakeTimeout: Duration(seconds: 8),
  connectTimeout: Duration(seconds: 8),
  pairingApprovalTimeout: Duration(seconds: 20),
);

class _Provider implements MeshEnvelopeProvider {
  final packages = <MeshPackageFrame>[];

  @override
  Future<void> onPackage(MeshPackageFrame package,
      {required String deviceId}) async {
    packages.add(package);
  }

  @override
  Future<MeshTailData> onTailRequest(MeshTailRequestData request,
      {required String deviceId}) async {
    return const MeshTailData(registryId: 'rid', transactions: []);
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

MeshStorage _storage(int port, {MeshKeyStore? keyStore}) => MeshStorage(
      link: LanMeshLink(requestedPort: port),
      config: _cfg,
      keyStore: keyStore ?? MemoryMeshKeyStore(),
      peerStore: MemoryMeshPeerStore(),
    );

Future<void> _waitReady(MeshStorage storage, Duration timeout) async {
  final deadline = DateTime.now().add(timeout);
  while (!storage.hasReadyPeer) {
    if (DateTime.now().isAfter(deadline)) {
      fail('peer did not become ready');
    }
    await Future<void>.delayed(const Duration(milliseconds: 100));
  }
}

void main() {
  patrolTest(
    'mesh engine on device: pairing over real TCP loopback, push/ACK',
    timeout: const Timeout(Duration(minutes: 10)),
    tags: ['mesh', 'android'],
    ($) async {
      final provider = _Provider();
      final a = _storage(47610);
      final b = _storage(47611);
      a.serve(provider);
      try {
        await a.start('patrol-user');
        await b.start('patrol-user');
        final offer =
            await a.beginPairing(addressHost: '127.0.0.1', addressPort: 47610);
        expect(offer.address!.port, 47610);

        final requestFuture = a.pairingRequests.first;
        final confirm = b.confirmPairing(offer);
        final request = await requestFuture.timeout(const Duration(seconds: 20));
        await a.approvePairing(request.device.deviceId);
        await confirm.timeout(const Duration(seconds: 20));
        await _waitReady(a, const Duration(seconds: 20));
        expect(a.peersSnapshot.single.connected, isTrue);
        expect(b.peersSnapshot.single.connected, isTrue);

        final ack = await b.push(
          MeshPackageFrame(
            deviceId: b.ownDeviceId!,
            seq: 1,
            ref: 'patrol-push-1',
            edits: const [
              {'id': 'm1', 'json': {'k': 'v'}},
            ],
            deletes: const [],
          ),
          deviceId: a.ownDeviceId,
        );
        expect(ack.ref, 'patrol-push-1');
        expect(provider.packages.single.ref, 'patrol-push-1');
      } finally {
        await a.dispose();
        await b.dispose();
      }
    },
  );

  patrolTest(
    'mesh negative: offer with foreign keys by peer address → rejected, '
    'no record (MITM по адресу)',
    timeout: const Timeout(Duration(minutes: 10)),
    tags: ['mesh', 'android'],
    ($) async {
      final a = _storage(47620); // «жертва» — её ключи в оффере
      final b = _storage(47621); // сканер
      final m = _storage(47622); // ответчик по адресу (ключи НЕ из оффера)
      final subs = <StreamSubscription<dynamic>>[];
      try {
        await a.start('patrol-user');
        await b.start('patrol-user');
        await m.start('patrol-user');
        subs.add(m.pairingRequests
            .listen((r) => m.approvePairing(r.device.deviceId)));

        // Оффер A с адресом M: ответит M чужими ключами.
        final offer = await a.beginPairing(
            addressHost: '127.0.0.1', addressPort: 47622);
        await expectLater(
          b.confirmPairing(offer),
          throwsA(isA<MeshUnavailable>()
              .having((e) => e.code, 'code', MeshUnavailable.rejected)),
        );
        expect(b.peersSnapshot, isEmpty,
            reason: 'ключи атакующего не закрепляются');
        expect(m.peersSnapshot, isEmpty);
      } finally {
        for (final s in subs) {
          await s.cancel();
        }
        await a.dispose();
        await b.dispose();
        await m.dispose();
      }
    },
  );

  patrolTest(
    'mesh negative: stranger handshake at closed window is silently cut '
    '(acceptPeer до криптографии)',
    timeout: const Timeout(Duration(minutes: 10)),
    tags: ['mesh', 'android'],
    ($) async {
      final a = _storage(47630);
      try {
        await a.start('patrol-user');
        // Окно сопряжения НЕ открываем: незнакомому канал закрывается молча
        // сразу после hs1 (ни hs2, ни ошибки).
        final conn = await a.link!.connect(
          const MeshLinkEndpoint('127.0.0.1', 47630),
          timeout: const Duration(seconds: 8),
        );
        final channel = MeshRawChannel(conn);
        await expectLater(
          MeshHandshake.initiator(channel, await MeshIdentity.generate(),
              timeout: const Duration(seconds: 8)),
          throwsA(isA<MeshHandshakeException>()),
        );
        // Ни ответа, ни нагрузки.
        await expectLater(
          channel.readRawFrame(const Duration(seconds: 3)),
          throwsA(anything),
        );
        expect(a.peersSnapshot, isEmpty);
        await channel.close();
      } finally {
        await a.dispose();
      }
    },
  );
}
