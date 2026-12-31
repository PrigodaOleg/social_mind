// Интеграция MeshStorage v1 (шаг 51, PR 1): два MeshStorage на
// memory-линке в одном процессе — сопряжение (QR-оффер + подтверждение),
// рукопожатие, квитанции (ACK), отказ несопряжённому, таймауты, peer-left,
// неизвестный кадр, лимит кадра, stop()/wake(), сохранение идентичности.
import 'dart:async';
import 'dart:convert';
import 'dart:typed_data';

import 'package:cryptography/cryptography.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:kinnee/repository/mesh/mesh.dart';

const _cfg = MeshStorageConfig(
  pushTimeout: Duration(seconds: 3),
  handshakeTimeout: Duration(seconds: 3),
  connectTimeout: Duration(seconds: 3),
  pairingApprovalTimeout: Duration(seconds: 5),
);

/// Поставщик конвертов-рекордер: гибкие сценарии ACK/отказа.
class RecordingProvider implements MeshEnvelopeProvider {
  final packages = <MeshPackageFrame>[];
  final tailRequests = <(String, MeshTailRequestData)>[];
  final ackGates = <String, Completer<void>>{};
  bool throwOnPackage = false;
  bool hangPackages = false;
  MeshTailData Function(MeshTailRequestData)? onTail;
  Map<String, Map<String, dynamic>> models = {};
  List<MeshRegistryHead> heads = const [];

  @override
  Future<void> onPackage(MeshPackageFrame package,
      {required String deviceId}) async {
    packages.add(package);
    if (hangPackages) {
      return Completer<void>().future;
    }
    if (throwOnPackage) {
      throw StateError('rejected by provider');
    }
    final gate = ackGates[package.ref];
    if (gate != null) {
      await gate.future;
    }
  }

  @override
  Future<MeshTailData> onTailRequest(MeshTailRequestData request,
      {required String deviceId}) async {
    tailRequests.add((deviceId, request));
    final hook = onTail;
    if (hook == null) {
      throw StateError('no tail');
    }
    return hook(request);
  }

  @override
  Future<Map<String, Map<String, dynamic>>> onModelsRequest(
      List<String> modelIds,
      {required String deviceId}) async {
    return {
      for (final id in modelIds)
        if (models.containsKey(id)) id: models[id]!,
    };
  }

  @override
  List<MeshRegistryHead> helloHeads({String? deviceId}) => heads;
}

/// Два хранилища на одной memory-сети.
class _Fixture {
  final net = MemoryMeshNetwork();
  final providerA = RecordingProvider();
  late final MeshStorage a;
  late final MeshStorage b;
  final MeshStorageConfig config;

  _Fixture({MeshStorageConfig? config})
      : config = config ?? _cfg {
    a = MeshStorage(
        link: net.bind('a'),
        config: this.config,
        keyStore: MemoryMeshKeyStore(),
        peerStore: MemoryMeshPeerStore());
    b = MeshStorage(
        link: net.bind('b'),
        config: this.config,
        keyStore: MemoryMeshKeyStore(),
        peerStore: MemoryMeshPeerStore());
  }

  Future<void> start({bool withProvider = true}) async {
    await a.start('user-1');
    await b.start('user-1');
    if (withProvider) {
      a.serve(providerA);
    }
  }

  String get aId => a.ownDeviceId!;
  String get bId => b.ownDeviceId!;

  Future<void> pair() async {
    final offer = await a.beginPairing(addressHost: 'a');
    final requestFuture = a.pairingRequests.first;
    final confirmFuture = b.confirmPairing(offer);
    final request = await requestFuture.timeout(const Duration(seconds: 5));
    await a.approvePairing(request.device.deviceId);
    await confirmFuture.timeout(const Duration(seconds: 5));
    await _waitReady(b, const Duration(seconds: 5));
    await _waitReady(a, const Duration(seconds: 5));
  }

  Future<void> dispose() async {
    await a.dispose();
    await b.dispose();
  }
}

Future<void> _waitReady(MeshStorage storage, Duration timeout) async {
  final deadline = DateTime.now().add(timeout);
  while (!storage.hasReadyPeer) {
    if (DateTime.now().isAfter(deadline)) {
      fail('peer did not become ready');
    }
    await Future<void>.delayed(const Duration(milliseconds: 10));
  }
}

void main() {
  group('сопряжение (QR-оффер + подтверждение)', () {
    test('пара устройств сопрягается и готова: hello пройден', () async {
      final f = _Fixture();
      try {
        await f.start();
        final events = <MeshConnectionEvent>[];
        f.a.connection.listen(events.add);
        await f.pair();

        final aPeers = f.a.peersSnapshot;
        expect(aPeers, hasLength(1));
        expect(aPeers.single.deviceId, f.bId);
        expect(aPeers.single.connected, isTrue);
        expect(aPeers.single.userId, 'user-1');
        expect(f.b.peersSnapshot.single.deviceId, f.aId);

        await _waitEvent(events, MeshConnectionState.connected);
        expect(f.a.hasReadyPeer, isTrue);
        expect(f.b.hasReadyPeer, isTrue);
      } finally {
        await f.dispose();
      }
    });

    test('сопряжение между разными пользователями отвергается (v1 — свои)',
        () async {
      final f = _Fixture();
      try {
        await f.start();
        final offer = await f.a.beginPairing(addressHost: 'a');
        final forged = MeshPairingOffer(
          userId: 'another-user',
          device: offer.device,
          keys: offer.keys,
          address: offer.address,
        );
        await expectLater(
          f.b.confirmPairing(forged),
          throwsA(isA<MeshUnavailable>()
              .having((e) => e.code, 'code', MeshUnavailable.rejected)),
        );
        expect(f.a.peersSnapshot, isEmpty);
        expect(f.b.peersSnapshot, isEmpty);
      } finally {
        await f.dispose();
      }
    });

    test('несопряжённому — канал закрывается молча на hs1: ни hs2, '
        'ни ошибки, ни сессии', () async {
      final f = _Fixture();
      try {
        await f.start(withProvider: false);
        // Сопряжение НЕ начато: ответчик отсекает незнакомого прямо на hs1
        // (acceptPeer до криптографии) — рукопожатие НЕ завершается.
        final clientLink = f.net.bind('c');
        await clientLink.start();
        final identity = await MeshIdentity.generate();
        final conn = await clientLink
            .connect(const MeshLinkEndpoint('a'), timeout: _cfg.connectTimeout);
        final channel = MeshRawChannel(conn);
        await expectLater(
          MeshHandshake.initiator(channel, identity,
              timeout: _cfg.handshakeTimeout),
          throwsA(isA<MeshHandshakeException>()),
        );
        // Полезной нагрузки и сессии нет: записей о пире тоже.
        expect(f.a.peersSnapshot, isEmpty);
      } finally {
        await f.dispose();
      }
    });

    test('после завершённого сопряжения окно допуска незнакомых закрыто',
        () async {
      final f = _Fixture();
      try {
        await f.start(withProvider: false);
        await f.pair();
        // Сопряжение завершено — _pairingOffer сброшен: новый незнакомый
        // снова отсекается молча на hs1.
        final clientLink = f.net.bind('c2');
        await clientLink.start();
        final conn = await clientLink
            .connect(const MeshLinkEndpoint('a'), timeout: _cfg.connectTimeout);
        final channel = MeshRawChannel(conn);
        await expectLater(
          MeshHandshake.initiator(channel, await MeshIdentity.generate(),
              timeout: _cfg.handshakeTimeout),
          throwsA(isA<MeshHandshakeException>()),
        );
        expect(f.a.peersSnapshot, hasLength(1)); // только сопряжённый b
      } finally {
        await f.dispose();
      }
    });

    test('отказ в сопряжении: отклонение запроса закрывает канал', () async {
      final f = _Fixture();
      try {
        await f.start();
        await f.a.beginPairing(addressHost: 'a');
        final requestFuture = f.a.pairingRequests.first;
        final outcome = _pairingOutcome(f, 'user-1');
        final request = await requestFuture.timeout(const Duration(seconds: 5));
        await f.a.rejectPairing(request.device.deviceId);
        await expectLater(
          outcome,
          throwsA(isA<MeshUnavailable>()
              .having((e) => e.code, 'code', MeshUnavailable.rejected)),
        );
        expect(f.a.peersSnapshot, isEmpty);
      } finally {
        await f.dispose();
      }
    });

    test('идентичность переживает пересоздание хранилища (seeds в store)',
        () async {
      final f = _Fixture();
      try {
        final keyStore = MemoryMeshKeyStore();
        final s1 = MeshStorage(
            link: f.net.bind('p1'), config: _cfg, keyStore: keyStore);
        await s1.start('user-1');
        final id1 = s1.ownDeviceId;
        await s1.dispose();

        final s2 = MeshStorage(
            link: f.net.bind('p2'), config: _cfg, keyStore: keyStore);
        await s2.start('user-1');
        expect(s2.ownDeviceId, id1);
        await s2.dispose();
      } finally {
        await f.dispose();
      }
    });

    test('ключи оффера ≠ ответившая сторона — rejected, записи нет '
        '(MITM по адресу)', () async {
      final net = MemoryMeshNetwork();
      final providerA = RecordingProvider();
      final a = MeshStorage(
          link: net.bind('a'),
          config: _cfg,
          keyStore: MemoryMeshKeyStore(),
          peerStore: MemoryMeshPeerStore());
      final b = MeshStorage(
          link: net.bind('b'),
          config: _cfg,
          keyStore: MemoryMeshKeyStore(),
          peerStore: MemoryMeshPeerStore());
      // «Атакующий» — валидный mesh-участник со своей идентичностью,
      // авто-подтверждает всех запросы (подконтрольный клиент).
      final m = MeshStorage(
          link: net.bind('m'),
          config: _cfg,
          keyStore: MemoryMeshKeyStore(),
          peerStore: MemoryMeshPeerStore());
      final subs = <StreamSubscription<dynamic>>[];
      try {
        await a.start('user-1');
        await b.start('user-1');
        await m.start('user-1');
        a.serve(providerA);
        subs.add(m.pairingRequests
            .listen((r) => m.approvePairing(r.device.deviceId)));

        // Оффер A из QR; атакующий в LAN переписывает адрес на свой
        // слушатель (ARP-spoofing / чужая точка доступа).
        final offer = await a.beginPairing(addressHost: 'a');
        final tampered = MeshPairingOffer(
          userId: offer.userId,
          device: offer.device,
          keys: offer.keys, // ключи A — как в подлинном QR
          address: const MeshLinkEndpoint('m'), // адрес M
        );

        await expectLater(
          b.confirmPairing(tampered),
          throwsA(isA<MeshUnavailable>().having(
              (e) => e.code, 'code', MeshUnavailable.rejected)),
        );
        // Ключи атакующего не закреплены: записи о «паре» нет.
        expect(b.peersSnapshot, isEmpty);
        // И у атакующего нет закреплённого пира B: канал закрыт до
        // PairAccept-обмена записями.
        expect(m.peersSnapshot, isEmpty);
      } finally {
        for (final s in subs) {
          await s.cancel();
        }
        await a.dispose();
        await b.dispose();
        await m.dispose();
      }
    });

    test('MeshIdentityPublic.fromB64 отвергает ключи не 32 байта', () {
      final good = MeshIdentityPublic(
        ed25519: Uint8List.fromList(List.filled(32, 1)),
        x25519: Uint8List.fromList(List.filled(32, 2)),
      );
      expect(MeshIdentityPublic.fromB64(good.toB64()).fingerprint,
          good.fingerprint);

      final short = MeshPairingOffer(
        userId: 'user-1',
        device: const MeshDeviceInfo(
            deviceId: 'd', userId: 'user-1', name: 'n'),
        keys: MeshIdentityPublic(
          ed25519: Uint8List.fromList(List.filled(31, 1)), // обрезан ключ
          x25519: Uint8List.fromList(List.filled(32, 2)),
        ),
      ).toJson()['keys'] as Map<String, dynamic>;
      expect(
        () => MeshIdentityPublic.fromB64(short),
        throwsA(isA<FormatException>()),
      );
    });
  });

  group('push/ACK (доставлено или исключение, D3)', () {
    test('пакет доезжает, пир отвечает квитанцией', () async {
      final f = _Fixture();
      try {
        await f.start();
        await f.pair();
        final seen = <MeshPackageFrame>[];
        f.a.packages.listen(seen.add);

        final ack = await f.b.push(
          MeshPackageFrame(
            deviceId: f.bId,
            seq: 1,
            ref: 'p-1',
            edits: [
              {'id': 'm1', 'json': {'v': 1}},
            ],
            deletes: const [],
          ),
          deviceId: f.aId,
        );
        expect(ack.ref, 'p-1');
        expect(f.providerA.packages, hasLength(1));
        expect(f.providerA.packages.single.ref, 'p-1');
        expect(f.providerA.packages.single.deviceId, f.bId);
        expect(seen.single.ref, 'p-1');
      } finally {
        await f.dispose();
      }
    });

    test('без поставщика конвертов — rejected', () async {
      final f = _Fixture();
      try {
        await f.start(withProvider: false);
        await f.pair();
        await expectLater(
          f.b.push(_package(f.bId, 'p-2'), deviceId: f.aId),
          throwsA(isA<MeshUnavailable>()
              .having((e) => e.code, 'code', MeshUnavailable.rejected)),
        );
      } finally {
        await f.dispose();
      }
    });

    test('провайдер бросил — rejected', () async {
      final f = _Fixture();
      try {
        await f.start();
        await f.pair();
        f.providerA.throwOnPackage = true;
        await expectLater(
          f.b.push(_package(f.bId, 'p-3'), deviceId: f.aId),
          throwsA(isA<MeshUnavailable>()
              .having((e) => e.code, 'code', MeshUnavailable.rejected)),
        );
      } finally {
        await f.dispose();
      }
    });

    test('зависший приём — timeout', () async {
      final f = _Fixture(
          config: const MeshStorageConfig(
        pushTimeout: Duration(milliseconds: 300),
        handshakeTimeout: Duration(seconds: 3),
        connectTimeout: Duration(seconds: 3),
        pairingApprovalTimeout: Duration(seconds: 5),
      ));
      try {
        await f.start();
        await f.pair();
        f.providerA.hangPackages = true;
        final sw = Stopwatch()..start();
        await expectLater(
          f.b.push(_package(f.bId, 'p-4'), deviceId: f.aId),
          throwsA(isA<MeshUnavailable>()
              .having((e) => e.code, 'code', MeshUnavailable.timeout)),
        );
        expect(sw.elapsed, lessThan(const Duration(seconds: 2)));
      } finally {
        await f.dispose();
      }
    });

    test('обрыв сессии при ожидании квитанции — peer-left', () async {
      final f = _Fixture();
      try {
        await f.start();
        await f.pair();
        final gate = Completer<void>();
        f.providerA.ackGates['p-5'] = gate;
        final pushFuture =
            f.b.push(_package(f.bId, 'p-5'), deviceId: f.aId);
        await _until(() => f.providerA.packages.isNotEmpty);
        gate.complete();
        await f.a.unpair(f.bId);
        await expectLater(
          pushFuture,
          throwsA(isA<MeshUnavailable>()
              .having((e) => e.code, 'code', MeshUnavailable.peerLeft)),
        );
      } finally {
        await f.dispose();
      }
    });

    test('несопряжённый адресат и неизвестное устройство — no-peer', () async {
      final f = _Fixture();
      try {
        await f.start();
        await f.pair();
        await expectLater(
          f.b.push(_package(f.bId, 'p-6'), deviceId: 'nonexistent'),
          throwsA(isA<MeshUnavailable>()
              .having((e) => e.code, 'code', MeshUnavailable.noPeer)),
        );
      } finally {
        await f.dispose();
      }
    });

    test('до start() и после stop() — not-ready', () async {
      final f = _Fixture();
      try {
        await expectLater(
          f.b.push(_package('x', 'p-7')),
          throwsA(isA<MeshUnavailable>()
              .having((e) => e.code, 'code', MeshUnavailable.notReady)),
        );
        await f.start();
        await f.pair();
        // stop() чистит личность (D10) — deviceId фиксируем заранее.
        final bId = f.bId;
        await f.b.stop();
        await expectLater(
          f.b.push(_package(bId, 'p-8')),
          throwsA(isA<MeshUnavailable>()
              .having((e) => e.code, 'code', MeshUnavailable.notReady)),
        );
      } finally {
        await f.dispose();
      }
    });
  });

  group('announce / pullTail / pullModels', () {
    test('announce доезжает до пира', () async {
      final f = _Fixture();
      try {
        await f.start();
        await f.pair();
        final announcements = <MeshAnnouncement>[];
        f.a.announces.listen(announcements.add);
        await f.b.announce(const [
          MeshRegistryHead(registryId: 'r1', lastIdx: 12, lastHash: 'h12'),
        ]);
        await _until(() => announcements.isNotEmpty);
        expect(announcements.single.deviceId, f.bId);
        expect(announcements.single.initial, isFalse);
        expect(announcements.single.heads.single.lastIdx, 12);
      } finally {
        await f.dispose();
      }
    });

    test('hello несёт головы провайдера: initial-объявление у пира',
        () async {
      final f = _Fixture();
      try {
        f.providerA.heads = const [
          MeshRegistryHead(registryId: 'rr', lastIdx: 3),
        ];
        await f.start();
        // Подписка ДО pair(): initial-объявление летит во время handshake.
        final announcements = <MeshAnnouncement>[];
        f.b.announces.listen(announcements.add);
        await f.pair();
        await _until(() =>
            announcements.any((a) => a.initial && a.heads.isNotEmpty));
        expect(announcements.firstWhere((a) => a.initial).deviceId, f.aId);
      } finally {
        await f.dispose();
      }
    });

    test('pullTail возвращает хвост от провайдера пира', () async {
      final f = _Fixture();
      try {
        await f.start();
        await f.pair();
        MeshTailRequestData? seenRequest;
        f.providerA.onTail = (request) {
          seenRequest = request;
          return const MeshTailData(
            registryId: 'r1',
            transactions: [
              {'idx': 0, 't': {'i': 0}},
              {'idx': 1, 't': {'i': 1}},
            ],
            models: {
              'm1': {'json': {'k': 1}},
            },
          );
        };
        final tail =
            await f.b.pullTail('r1', 0, null, deviceId: f.aId);
        expect(tail.registryId, 'r1');
        expect(tail.transactions, hasLength(2));
        expect(tail.models.keys, ['m1']);
        expect(seenRequest!.registryId, 'r1');
        expect(seenRequest!.from, 0);
        expect(seenRequest!.to, isNull);
        // D8 (PR 4): колбэк провайдера несёт ПИРА (B запрашивал - для A
        // пир это B) - фильтр «какому пиру какие кластеры» решает поставщик.
        expect(f.providerA.tailRequests.single.$1, f.bId);
      } finally {
        await f.dispose();
      }
    });

    test('pullTail без провайдера — rejected', () async {
      final f = _Fixture();
      try {
        await f.start(withProvider: false);
        await f.pair();
        await expectLater(
          f.b.pullTail('r1', 0, null, deviceId: f.aId),
          throwsA(isA<MeshUnavailable>()
              .having((e) => e.code, 'code', MeshUnavailable.rejected)),
        );
      } finally {
        await f.dispose();
      }
    });

    test('pullModels — адресные чтения', () async {
      final f = _Fixture();
      try {
        await f.start();
        await f.pair();
        f.providerA.models = {
          'm1': {'json': {'a': 1}},
          'm2': {'json': {'b': 2}},
        };
        final models =
            await f.b.pullModels(['m1', 'missing'], deviceId: f.aId);
        expect(models.keys, ['m1']);
        expect(models['m1'], {'json': {'a': 1}});
      } finally {
        await f.dispose();
      }
    });
  });

  group('жизненный цикл (D10)', () {
    test('unpair: запись удалена, сессия разорвана, у пира отключение',
        () async {
      final f = _Fixture();
      try {
        await f.start();
        await f.pair();
        final aDisconnected = <MeshConnectionEvent>[];
        f.a.connection.listen(aDisconnected.add);
        await f.b.unpair(f.aId);
        expect(f.b.peersSnapshot, isEmpty);
        await _until(() => f.a.peersSnapshot.single.connected == false);
        await _until(() => aDisconnected.any((e) =>
            e.deviceId == f.bId &&
            e.state == MeshConnectionState.disconnected));
      } finally {
        await f.dispose();
      }
    });

    test('wake переподключает пиры после перезапуска обеих сторон', () async {
      final f = _Fixture();
      try {
        final keyStoreA = MemoryMeshKeyStore();
        final peerStoreA = MemoryMeshPeerStore();
        final keyStoreB = MemoryMeshKeyStore();
        final peerStoreB = MemoryMeshPeerStore();

        final a1 = MeshStorage(
            link: f.net.bind('wa'),
            config: _cfg,
            keyStore: keyStoreA,
            peerStore: peerStoreA);
        final b1 = MeshStorage(
            link: f.net.bind('wb'),
            config: _cfg,
            keyStore: keyStoreB,
            peerStore: peerStoreB);
        a1.serve(f.providerA);
        await a1.start('user-1');
        await b1.start('user-1');
        final offer = await a1.beginPairing(addressHost: 'wa');
        final requestFuture = a1.pairingRequests.first;
        final confirm = b1.confirmPairing(offer);
        final request = await requestFuture.timeout(const Duration(seconds: 5));
        await a1.approvePairing(request.device.deviceId);
        await confirm.timeout(const Duration(seconds: 5));
        await _waitReady(b1, const Duration(seconds: 5));

        await a1.dispose();
        await b1.dispose();

        // Перезапуск: те же сторы, новые экземпляры, тот же адрес памяти.
        final a2 = MeshStorage(
            link: f.net.bind('wa'),
            config: _cfg,
            keyStore: keyStoreA,
            peerStore: peerStoreA);
        final b2 = MeshStorage(
            link: f.net.bind('wb'),
            config: _cfg,
            keyStore: keyStoreB,
            peerStore: peerStoreB);
        a2.serve(f.providerA);
        await a2.start('user-1');
        await b2.start('user-1');
        expect(b2.hasReadyPeer, isFalse);
        await b2.wake();
        await _waitReady(b2, const Duration(seconds: 5));
        expect(b2.hasReadyPeer, isTrue);
        expect(b2.peersSnapshot.single.deviceId, a2.ownDeviceId);
        await a2.dispose();
        await b2.dispose();
      } finally {
        await f.dispose();
      }
    });

    test('stop→start на тех же экземплярах: входящие принимаются, push жив',
        () async {      final f = _Fixture();
      final providerB = RecordingProvider();
      try {
        await f.start();
        // ProviderA обслуживает только A; для push A→B нужен провайдер на B.
        f.b.serve(providerB);
        await f.pair();

        // Выход (stop) и повторный вход (start) — ТЕ ЖЕ экземпляры (D10:
        // один MeshStorage из Repository.init(), start после логина).
        await f.a.stop();
        await f.b.stop();
        await f.a.start('user-1');
        await f.b.start('user-1');

        // Пары сохранены (D10), переподключение без повторного сопряжения.
        await f.a.wake();
        await f.b.wake();
        await _waitReady(f.a, const Duration(seconds: 5));
        await _waitReady(f.b, const Duration(seconds: 5));

        // Входящие на B приняты: A доставляет пакет, B отвечает квитанцией.
        final ackAB = await f.a.push(
          MeshPackageFrame(
            deviceId: f.aId,
            seq: 1,
            ref: 'restart-ab',
            edits: const [
              {'id': 'm1', 'json': {'k': 'v'}},
            ],
            deletes: const [],
          ),
          deviceId: f.bId,
        );
        expect(ackAB.ref, 'restart-ab');

        // Входящие на A приняты: B доставляет пакет, A отвечает.
        final ackBA = await f.b.push(
          MeshPackageFrame(
            deviceId: f.bId,
            seq: 1,
            ref: 'restart-ba',
            edits: const [],
            deletes: const [],
          ),
          deviceId: f.aId,
        );
        expect(ackBA.ref, 'restart-ba');
      } finally {
        await f.dispose();
      }
    });

    test('stop() закрывает сессии и сообщает отключение', () async {
      final f = _Fixture();
      try {
        await f.start();
        await f.pair();
        final aDisconnected = <MeshConnectionEvent>[];
        f.a.connection.listen(aDisconnected.add);
        await f.b.stop();
        await _until(() =>
            aDisconnected.any((e) => e.state == MeshConnectionState.disconnected));
        expect(f.a.peersSnapshot.single.connected, isFalse);
      } finally {
        await f.dispose();
      }
    });
  });

  group('приём на уровне хранилища: неизвестный кадр и лимит', () {
    test('неизвестный тип кадра игнорируется, канал живёт, пакет доезжает',
        () async {
      final f = _Fixture();
      try {
        await f.start();
        await f.a.beginPairing(addressHost: 'a');
        final client = _RawClientAgainst(f.a, 'a', 'user-1');
        await client.pair();

        // Неизвестный тип — диспетчер обязан его проигнорировать.
        await client.session.send(const MeshFrame('zeta-future', 1, {'x': 1}));
        await Future<void>.delayed(const Duration(milliseconds: 100));

        // Канал жив: пакет доезжает и получает квитанцию.
        final ack = await client.sendPackageAwaitAck(const MeshPackageFrame(
          deviceId: 'raw',
          seq: 1,
          ref: 'raw-1',
          edits: [],
          deletes: [],
        ));
        expect(ack.stringField('ref'), 'raw-1');
        expect(f.providerA.packages.single.ref, 'raw-1');
        expect(f.a.peersSnapshot.single.connected, isTrue);
      } finally {
        await f.dispose();
      }
    });

    test('кадр с длиной больше лимита — канал рвётся, пир отключается',
        () async {
      final f = _Fixture();
      try {
        await f.start();
        await f.a.beginPairing(addressHost: 'a');
        final client = _RawClientAgainst(f.a, 'a', 'user-1');
        await client.pair();

        final overflow = Uint8List(4);
        ByteData.view(overflow.buffer)
            .setUint32(0, kMeshMaxFrameBytes + 1, Endian.big);
        await client.session.channel.sendRaw(overflow);

        final deadline = DateTime.now().add(const Duration(seconds: 5));
        while (f.a.peersSnapshot.single.connected) {
          if (DateTime.now().isAfter(deadline)) {
            fail('peer was not dropped after oversized frame');
          }
          await Future<void>.delayed(const Duration(milliseconds: 20));
        }
        expect(client.session.isClosed, isTrue);
      } finally {
        await f.dispose();
      }
    });

    test('hello чужого пользователя — сессия разрывается (v1 — свои, D2)',
        () async {
      final f = _Fixture();
      try {
        await f.start();
        await f.a.beginPairing(addressHost: 'a');
        final client = _RawClientAgainst(f.a, 'a', 'user-1');
        await client.pair();
        // Сопряжение прошло (same userId), но hello врёт про пользователя.
        await client.session.send(MeshHelloData(
          device: client.deviceFor('someone-else'),
        ).toFrame());
        final deadline = DateTime.now().add(const Duration(seconds: 5));
        while (!client.session.isClosed) {
          if (DateTime.now().isAfter(deadline)) {
            fail('session was not closed after foreign hello');
          }
          await Future<void>.delayed(const Duration(milliseconds: 20));
        }
        expect(f.a.peersSnapshot.single.connected, isFalse);
      } finally {
        await f.dispose();
      }
    });
  });

  group('харденинг (PR 2, по ревью 5.4)', () {
    /// Пара хранилищ с адресами ДРУГ У ДРУГА в сторах: сопряжение запоминает
    /// адрес только сканеру (B знает 'wa', A про B не знает), поэтому после
    /// переперезапуска адрес B дописывается в стор A — иначе встречные
    /// wake() не пересекутся и гонки не будет.
    Future<(MeshStorage, MeshStorage)> crossPair({
      required RecordingProvider providerA,
      required RecordingProvider providerB,
    }) async {
      final net = MemoryMeshNetwork();
      final keyStoreA = MemoryMeshKeyStore();
      final peerStoreA = MemoryMeshPeerStore();
      final keyStoreB = MemoryMeshKeyStore();
      final peerStoreB = MemoryMeshPeerStore();
      final a1 = MeshStorage(
          link: net.bind('wa'),
          config: _cfg,
          keyStore: keyStoreA,
          peerStore: peerStoreA);
      final b1 = MeshStorage(
          link: net.bind('wb'),
          config: _cfg,
          keyStore: keyStoreB,
          peerStore: peerStoreB);
      a1.serve(providerA);
      b1.serve(providerB);
      await a1.start('user-1');
      await b1.start('user-1');
      final offer = await a1.beginPairing(addressHost: 'wa');
      final requestFuture = a1.pairingRequests.first;
      final confirm = b1.confirmPairing(offer);
      final request = await requestFuture.timeout(const Duration(seconds: 5));
      await a1.approvePairing(request.device.deviceId);
      await confirm.timeout(const Duration(seconds: 5));
      await _waitReady(b1, const Duration(seconds: 5));
      final bId = b1.ownDeviceId!;
      await a1.dispose();
      await b1.dispose();

      // Дописываем адрес B в запись A (публичный MeshPeerStore API).
      final peersA = await peerStoreA.loadPeers('user-1');
      await peerStoreA.savePeers('user-1', [
        for (final p in peersA)
          if (p.keys.deviceId == bId)
            MeshPeerRecord(
              keys: p.keys,
              userId: p.userId,
              name: p.name,
              beaconKey: p.beaconKey,
              addresses: const [MeshLinkEndpoint('wb')],
              lastSeenAt: p.lastSeenAt,
            )
          else
            p,
      ]);

      final a2 = MeshStorage(
          link: net.bind('wa'),
          config: _cfg,
          keyStore: keyStoreA,
          peerStore: peerStoreA);
      final b2 = MeshStorage(
          link: net.bind('wb'),
          config: _cfg,
          keyStore: keyStoreB,
          peerStore: peerStoreB);
      a2.serve(providerA);
      b2.serve(providerB);
      await a2.start('user-1');
      await b2.start('user-1');
      return (a2, b2);
    }

    test('встречные wake() обеих сторон: tie-break оставляет одну сессию, '
        'обмен жив в обе стороны', () async {
      final providerA = RecordingProvider();
      final providerB = RecordingProvider();
      final (a2, b2) = await crossPair(
        providerA: providerA,
        providerB: providerB,
      );
      try {
        // Одновременные wake: обе стороны исходят навстречу друг другу.
        await Future.wait([a2.wake(), b2.wake()]);
        await _waitReady(a2, const Duration(seconds: 5));
        await _waitReady(b2, const Duration(seconds: 5));
        expect(a2.peersSnapshot.single.deviceId, b2.ownDeviceId);
        expect(b2.peersSnapshot.single.deviceId, a2.ownDeviceId);

        // Выжившая сессия работает в обе стороны.
        final ackAB = await a2.push(
          MeshPackageFrame(
            deviceId: a2.ownDeviceId!,
            seq: 1,
            ref: 'cross-ab',
            edits: const [
              {'id': 'm1', 'json': {'v': 1}},
            ],
            deletes: const [],
          ),
          deviceId: b2.ownDeviceId,
        );
        expect(ackAB.ref, 'cross-ab');
        expect(providerB.packages.single.ref, 'cross-ab');
        final ackBA = await b2.push(
          MeshPackageFrame(
            deviceId: b2.ownDeviceId!,
            seq: 1,
            ref: 'cross-ba',
            edits: const [],
            deletes: const [],
          ),
          deviceId: a2.ownDeviceId,
        );
        expect(ackBA.ref, 'cross-ba');
        expect(providerA.packages.single.ref, 'cross-ba');
      } finally {
        await a2.dispose();
        await b2.dispose();
      }
    });

    test('гонка wake+wake+push: дедуп in-flight — одно рукопожатие, push '
        'доезжает', () async {
      final providerA = RecordingProvider();
      final providerB = RecordingProvider();
      final (a2, b2) = await crossPair(
        providerA: providerA,
        providerB: providerB,
      );
      try {
        // Три триггера одновременно; все сходятся в один in-flight connect.
        final pushFuture = a2
            .push(
              MeshPackageFrame(
                deviceId: a2.ownDeviceId!,
                seq: 1,
                ref: 'race-1',
                edits: const [
                  {'id': 'm1', 'json': {'v': 1}},
                ],
                deletes: const [],
              ),
              deviceId: b2.ownDeviceId,
            )
            .then((ack) => ack.ref,
                onError: (Object e) => 'ERR:${e.toString()}');
        // Очередь: push стартует РЯДОМ с двумя wake, ждём раздельно
        // (Future.wait над void-фьючерами отравляет вывод типов).
        final pushDone = pushFuture;
        await Future.wait([a2.wake(), b2.wake()]);
        final ackRef = await pushDone;
        expect(ackRef, 'race-1',
            reason: 'push ждёт тот же in-flight connect и получает ACK');
        await _waitReady(a2, const Duration(seconds: 5));
        await _waitReady(b2, const Duration(seconds: 5));
        expect(providerB.packages.single.ref, 'race-1');
      } finally {
        await a2.dispose();
        await b2.dispose();
      }
    });

    test('обрыв инициатора при подтверждении: stale-запись не создаётся, '
        'повторное сопряжение работает', () async {
      final f = _Fixture();
      try {
        await f.start();
        await f.a.beginPairing(addressHost: 'a');
        // Инициатор — сырой клиент со своей идентичностью.
        final identity = await MeshIdentity.generate();
        final pub = await identity.publicKey;
        final device = MeshDeviceInfo(
            deviceId: pub.deviceId, userId: 'user-1', name: 'flaky');
        final conn = await f.a.link!
            .connect(const MeshLinkEndpoint('a'), timeout: _cfg.connectTimeout);
        final channel = MeshRawChannel(conn);
        final hs = await MeshHandshake.initiator(channel, identity,
            timeout: _cfg.handshakeTimeout);
        final requestFuture = f.a.pairingRequests.first;
        await hs.session.send(MeshPairRequestData(device: device).toFrame());
        await requestFuture.timeout(const Duration(seconds: 5));

        // ОБРЫВ инициатора ДО подтверждения...
        await hs.session.close();
        // ...и подтверждение уже после обрыва.
        await expectLater(
          f.a.approvePairing(pub.deviceId),
          throwsA(isA<MeshUnavailable>()),
        );
        // Запись о пире НЕ создана (write после успешного PairAccept).
        expect(f.a.peersSnapshot, isEmpty);

        // Повторное сопряжение тем же сценарием — работает без unpair.
        final conn2 = await f.a.link!
            .connect(const MeshLinkEndpoint('a'), timeout: _cfg.connectTimeout);
        final channel2 = MeshRawChannel(conn2);
        final hs2 = await MeshHandshake.initiator(channel2, identity,
            timeout: _cfg.handshakeTimeout);
        final requestFuture2 = f.a.pairingRequests.first;
        await hs2.session
            .send(MeshPairRequestData(device: device).toFrame());
        await requestFuture2.timeout(const Duration(seconds: 5));
        final approved = f.a.approvePairing(pub.deviceId);
        await hs2.session.frames
            .firstWhere((fr) => fr.type == kFramePairAccept)
            .timeout(const Duration(seconds: 5));
        await approved;
        expect(f.a.peersSnapshot.single.deviceId, pub.deviceId);
        await hs2.session.close();
      } finally {
        await f.dispose();
      }
    });

    test('pairRequest от известного пира — повторное сопряжение отвечает '
        'pairAccept без подтверждения на экране', () async {
      final f = _Fixture();
      try {
        await f.start();
        await f.a.beginPairing(addressHost: 'a');
        final client = _RawClientAgainst(f.a, 'a', 'user-1');
        await client.pair();
        // Разрыв сессии (у клиента «стерлись данные», запись на A осталась).
        await client.session.close();
        await _until(
            () => f.a.peersSnapshot.single.connected == false);

        // Повторное подключение с pairRequest: известный пир — авто-accept.
        final conn = await f.a.link!
            .connect(const MeshLinkEndpoint('a'), timeout: _cfg.connectTimeout);
        final channel = MeshRawChannel(conn);
        final hs = await MeshHandshake.initiator(channel, client.identity,
            timeout: _cfg.handshakeTimeout);
        final requests = <MeshPairingRequest>[];
        final reqSub = f.a.pairingRequests.listen(requests.add);
        final acceptFuture = hs.session.frames
            .firstWhere((fr) => fr.type == kFramePairAccept)
            .timeout(const Duration(seconds: 5));
        await hs.session
            .send(MeshPairRequestData(device: client.device).toFrame());
        await acceptFuture;
        await Future<void>.delayed(const Duration(milliseconds: 200));
        // Экрана подтверждения не было: pairRequest не дошёл до UI.
        expect(requests, isEmpty);
        await _until(() => f.a.peersSnapshot.single.connected == true);
        await reqSub.cancel();
        await hs.session.close();
      } finally {
        await f.dispose();
      }
    });

    test('реконнект после fault сессии: пир дропается, известная '
        'идентичность переподключается', () async {
      final f = _Fixture();
      try {
        await f.start();
        await f.a.beginPairing(addressHost: 'a');
        final client = _RawClientAgainst(f.a, 'a', 'user-1');
        await client.pair();

        // Подмена MAC: fault — обе стороны рвут сессию.
        final tampered = await _sealTampered(
          key: client.session.sendKey!,
          sessionId: client.session.sessionId!,
          seq: 1,
        );
        await client.session.channel.sendRaw(tampered);
        await _until(
            () => f.a.peersSnapshot.single.connected == false,
            const Duration(seconds: 5));

        // Реконнект той же идентичностью: ключи закреплены — аттач и hello.
        final conn = await f.a.link!
            .connect(const MeshLinkEndpoint('a'), timeout: _cfg.connectTimeout);
        final channel = MeshRawChannel(conn);
        final hs = await MeshHandshake.initiator(channel, client.identity,
            timeout: _cfg.handshakeTimeout);
        final helloReply = hs.session.frames
            .firstWhere((fr) => fr.type == kFrameHello)
            .timeout(const Duration(seconds: 5));
        await hs.session
            .send(MeshHelloData(device: client.device).toFrame());
        await helloReply;
        await _until(() => f.a.peersSnapshot.single.connected == true);
        await hs.session.close();
      } finally {
        await f.dispose();
      }
    });

    test('кадр ~3 МиБ проходит через CPU-воркер: большой пакет доезжает '
        'и получает квитанцию', () async {
      final f = _Fixture();
      try {
        await f.start();
        await f.pair();
        // ~2.8 МиБ полезной нагрузки: после шифрования и base64 кадр
        // остаётся под лимитом 4 МиБ, но требует разбора в изоляте.
        final blob = List.filled(2800000, 'x').join();
        final ack = await f.b.push(
          MeshPackageFrame(
            deviceId: f.bId,
            seq: 1,
            ref: 'big-1',
            edits: [
              {'id': 'm-big', 'json': {'blob': blob}},
            ],
            deletes: const [],
          ),
          deviceId: f.aId,
        );
        expect(ack.ref, 'big-1');
        final received = f.providerA.packages.single;
        expect(received.ref, 'big-1');
        expect(
            (received.edits.single['json'] as Map<String, dynamic>)['blob'],
            blob);
      } finally {
        await f.dispose();
      }
    }, timeout: const Timeout(Duration(seconds: 60)));

    test('tie-break replace + re-ready: пир становится ready на '
        'победившей сессии (находка 2, ферма 11.1)', () async {
      final net = MemoryMeshNetwork();
      // Фиксированные сиды: a получает МЕНЬШИЙ deviceId — повторный
      // confirmPairing роли a инициирует candidate, гарантированно
      // выигрывающий tie-break и ЗАМЕЩАЮЩИЙ сессию на обеих сторонах
      // (точный сценарий находки 2: replace + re-ready).
      var seedsA = MeshIdentitySeeds(
        ed25519Seed: Uint8List.fromList(List.filled(32, 0x11)),
        x25519Seed: Uint8List.fromList(List.filled(32, 0x12)),
      );
      var seedsB = MeshIdentitySeeds(
        ed25519Seed: Uint8List.fromList(List.filled(32, 0x21)),
        x25519Seed: Uint8List.fromList(List.filled(32, 0x22)),
      );
      final idA =
          (await (await MeshIdentity.fromSeeds(seedsA)).publicKey).deviceId;
      final idB =
          (await (await MeshIdentity.fromSeeds(seedsB)).publicKey).deviceId;
      if (idA.compareTo(idB) > 0) {
        final t = seedsA;
        seedsA = seedsB;
        seedsB = t;
      }
      final provider = RecordingProvider();
      final a = MeshStorage(
          link: net.bind('ra'),
          config: _cfg,
          keyStore: MemoryMeshKeyStore(),
          peerStore: MemoryMeshPeerStore());
      final b = MeshStorage(
          link: net.bind('rb'),
          config: _cfg,
          keyStore: MemoryMeshKeyStore(),
          peerStore: MemoryMeshPeerStore());
      a.serve(provider);
      b.serve(provider);
      try {
        await a.start('user-1');
        await b.start('user-1');
        // P1-аналог: a оффер, b подтверждает (b инициирует TCP → на b
        // сессия outgoing, инициатор b).
        final offer = await a.beginPairing(addressHost: 'ra');
        final requestFuture = a.pairingRequests.first;
        final confirm = b.confirmPairing(offer);
        final request =
            await requestFuture.timeout(const Duration(seconds: 10));
        await a.approvePairing(request.device.deviceId);
        await confirm.timeout(const Duration(seconds: 10));
        await _waitReady(a, const Duration(seconds: 10));
        await _waitReady(b, const Duration(seconds: 10));

        // Повторный confirmPairing роли a: НОВАЯ сессия с инициатором a —
        // tie-break ЗАМЕЩАЕТ существующую (инициатор b). Замена обязана
        // завершиться re-ready у ОБОИХ: peer-left от замены не оставляет
        // пир не-ready (находка 2 — ферма 11.1: b не стал ready).
        final offer2 = await b.beginPairing(addressHost: 'rb');
        final info = await a.confirmPairing(offer2);
        expect(info.connected, isTrue);
        await _waitReady(a, const Duration(seconds: 10));
        await _waitReady(b, const Duration(seconds: 10));
        expect(b.peersSnapshot.single.connected, isTrue);
        expect(a.peersSnapshot.single.connected, isTrue);
      } finally {
        await a.dispose();
        await b.dispose();
      }
    });

    test('D3: drop + мгновенный reconnect — in-flight push разрешается '
        'детерминированно, не висит (ферма 11.2, находка 1)', () async {
      final f = _Fixture();
      final providerB = RecordingProvider();
      try {
        await f.start();
        f.b.serve(providerB);
        await f.pair();
        // Гейт: пакет висит у провайдера b (приём не завершается).
        providerB.ackGates['g-1'] = Completer<void>();
        // Немедленная подписка на исход push: ошибка peer-left при обрыве
        // не должна попасть в зону до присоединения обработчика.
        final outcomeCompleter = Completer<String>();
        f.a
            .push(_package(f.aId, 'g-1'), deviceId: f.bId)
            .then((ack) => outcomeCompleter.complete('acked:${ack.ref}'),
                onError: (Object e) => outcomeCompleter.complete(e is MeshUnavailable
                    ? 'err:${e.code}'
                    : 'err:${e.toString()}'));
        final inFlight = outcomeCompleter.future;
        await _until(() => providerB.packages
            .any((p) => p.ref == 'g-1'));
        // Обрыв + МГНОВЕННЫЙ рестарт + реконнект (ферма 11.2: пир уронил
        // линк посреди gated-передачи и немедленно переподключился).
        await f.b.stop();
        await f.b.start('user-1');
        await f.b.wake();
        // Push обязан разрешиться детерминированно (peer-left/timeout —
        // гейт висит, ACK невозможен) и не зависнуть до внешнего таймаута.
        final outcome = await inFlight.timeout(const Duration(seconds: 30));
        expect(outcome, startsWith('err:'),
            reason: 'гейт провайдера висит — ACK невозможен, '
                'обрыв обязан завершить push ошибкой D3');
        // Обе стороны снова готовы на переподключившейся сессии.
        await f.a.wake();
        await _waitReady(f.a, const Duration(seconds: 10));
        await _waitReady(f.b, const Duration(seconds: 10));
      } finally {
        await f.dispose();
      }
    });

    test('tie-break replace + re-ready: пир становится ready на '
        'победившей сессии (находка 2, ферма 11.1)', () async {
      final f = _Fixture();
      try {
        await f.start();
        await f.pair();
        // Рестарт линка роли a: сессия рвётся У ОБОИХ; a немедленно
        // переподключается — на b attach#1; затем a рвёт СНОВА и
        // переподключается — attach#2 ЗАМЕЩАЕТ attach#1 (тот же
        // инициатор). b обязан оказаться ready на замещённой сессии,
        // peer-left от замены не должен оставлять его не-ready.
        await f.a.link!.stop();
        await f.a.link!.start();
        await f.a.wake();
        await _waitReady(f.b, const Duration(seconds: 10));
        expect(f.b.peersSnapshot.single.connected, isTrue);
        await f.a.link!.stop();
        await f.a.link!.start();
        await f.a.wake();
        await _until(() => f.b.hasReadyPeer, const Duration(seconds: 20));
        expect(f.b.peersSnapshot.single.connected, isTrue);
        // Push не выполняется: вменяемость re-ready достаточна для
        // регрессии находки 2 (push покрыт P2 и D3-тестом).
        await _waitReady(f.a, const Duration(seconds: 10));
        expect(f.a.hasReadyPeer, isTrue);
      } finally {
        await f.dispose();
      }
    });
  });

  group('бюджет рукопожатия (ферма 31.12.2026: debug-JIT крипто на low-end)', () {
    test('конфиг: бюджет рукопожатия покрывает медленную криптоработу', () {
      // Ответчик на MT6771 в debug считает ~5.5 с (>5 с старого бюджета) -
      // молчаливый таймаут рвал сопряжение живых устройств.
      expect(
        const MeshStorageConfig().handshakeTimeout,
        greaterThanOrEqualTo(const Duration(seconds: 30)),
      );
    });

    test('медленный ответчик: сопряжение сходится в бюджете инициатора',
        () async {
      final logs = <String>[];
      await runZoned(() async {
        final net = MemoryMeshNetwork();
        // Ответчик (оффер-сторона) получает байты с задержкой - как debug
        // крипторабота low-end.
        final offer = MeshStorage(
            link: _SlowResponderLink(net.bind('a'),
                delay: const Duration(milliseconds: 150)),
            config: const MeshStorageConfig(
              pushTimeout: Duration(seconds: 3),
              handshakeTimeout: Duration(seconds: 3),
              connectTimeout: Duration(seconds: 3),
            ),
            keyStore: MemoryMeshKeyStore(),
            peerStore: MemoryMeshPeerStore());
        final confirm = MeshStorage(
            link: net.bind('b'),
            // Бюджет инициатора больше пути hs1+hs2 задержки+крипто.
            config: const MeshStorageConfig(
              pushTimeout: Duration(seconds: 3),
              handshakeTimeout: Duration(milliseconds: 400),
              connectTimeout: Duration(seconds: 3),
            ),
            keyStore: MemoryMeshKeyStore(),
            peerStore: MemoryMeshPeerStore());
        try {
          await offer.start('user-1');
          await confirm.start('user-1');
          final requestFuture = offer.pairingRequests.first;
          final offerMesh = await offer.beginPairing(addressHost: 'a');
          final confirmFuture = confirm.confirmPairing(offerMesh);
          final request = await requestFuture.timeout(const Duration(seconds: 5));
          await offer.approvePairing(request.device.deviceId);
          await confirmFuture.timeout(const Duration(seconds: 10));
          expect(offer.peersSnapshot.single.connected, isTrue);
          expect(confirm.peersSnapshot.single.connected, isTrue);
        } finally {
          await offer.dispose();
          await confirm.dispose();
        }
      }, zoneSpecification: ZoneSpecification(print: (self, parent, zone, line) {
        logs.add(line);
        parent.print(zone, line);
      }));
      expect(logs.any((l) => l.contains('mesh pairing failed')), isFalse,
          reason: 'в бюджете инициатора сопряжение проходит без отказа');
    });

    test('медленный ответчик вне бюджета: таймаут инициатора в лог, '
        'сессия на мёртвом канале не строится', () async {
      final logs = <String>[];
      await runZoned(() async {
        final net = MemoryMeshNetwork();
        final offer = MeshStorage(
            link: _SlowResponderLink(net.bind('a'),
                delay: const Duration(milliseconds: 300)),
            config: const MeshStorageConfig(
              pushTimeout: Duration(seconds: 3),
              handshakeTimeout: Duration(seconds: 3),
              connectTimeout: Duration(seconds: 3),
            ),
            keyStore: MemoryMeshKeyStore(),
            peerStore: MemoryMeshPeerStore());
        final confirm = MeshStorage(
            link: net.bind('b'),
            // Вне бюджета: 100 мс < 300 мс задержки - сигнатура фермы.
            config: const MeshStorageConfig(
              pushTimeout: Duration(seconds: 3),
              handshakeTimeout: const Duration(milliseconds: 100),
              connectTimeout: Duration(seconds: 3),
            ),
            keyStore: MemoryMeshKeyStore(),
            peerStore: MemoryMeshPeerStore());
        try {
          await offer.start('user-1');
          await confirm.start('user-1');
          final offerMesh = await offer.beginPairing(addressHost: 'a');
          await expectLater(
            confirm.confirmPairing(offerMesh),
            throwsA(isA<MeshUnavailable>()
                .having((e) => e.code, 'code', MeshUnavailable.timeout)),
          );
          // Ответчик успевает отметить отказ канала; сессия НЕ строится.
          await Future<void>.delayed(const Duration(milliseconds: 600));
        } finally {
          await offer.dispose();
          await confirm.dispose();
        }
      }, zoneSpecification: ZoneSpecification(print: (self, parent, zone, line) {
        logs.add(line);
        parent.print(zone, line);
      }));
      expect(
        logs.any((l) => l.contains('mesh pairing failed')),
        isTrue,
        reason: 'инициатор пишет причину отказа (было: молча)',
      );
      expect(
        logs.any((l) => l.contains('mesh session ended')),
        isFalse,
        reason: 'сессия на мёртвом канале не строится - сигнатура фермы '
            "('channel done' + 'link closed' без лога ошибки) закреплена "
            'как регрессия',
      );
    });
  });
}

MeshPackageFrame _package(String deviceId, String ref) => MeshPackageFrame(
      deviceId: deviceId,
      seq: 1,
      ref: ref,
      edits: const [],
      deletes: const [],
    );

/// Линк с ЗАДЕРЖКОЙ входящих байт у ответчика - воспроизведение бюджетной
/// проблемы фермы (debug-JIT крипторабота low-end длиннее бюджета
/// инициатора) на memory-линке.
class _SlowResponderLink implements MeshLink {
  final MemoryMeshLink inner;
  final Duration delay;

  _SlowResponderLink(this.inner, {required this.delay});

  @override
  String get name => 'memory-slow';

  @override
  int? get listenPort => inner.listenPort;

  @override
  bool get isStarted => inner.isStarted;

  @override
  Future<void> start() => inner.start();

  @override
  Future<void> stop() => inner.stop();

  @override
  Future<String?> localLanAddress() => inner.localLanAddress();

  @override
  Stream<MeshLinkConnection> get incoming =>
      inner.incoming.map((conn) => _DelayedConnection(conn, delay));

  @override
  Future<MeshLinkConnection> connect(
    MeshLinkEndpoint endpoint, {
    Duration timeout = const Duration(seconds: 5),
  }) =>
      inner.connect(endpoint, timeout: timeout);
}

class _DelayedConnection implements MeshLinkConnection {
  final MeshLinkConnection inner;
  final Duration delay;

  _DelayedConnection(this.inner, this.delay);

  @override
  Stream<List<int>> get bytes async* {
    // Отмена слушателя (пир ушёл по таймауту) не рождает ошибок: генератор
    // просто прекращает доставку на ближайшей точке остановки.
    await for (final chunk in inner.bytes) {
      await Future<void>.delayed(delay);
      yield chunk;
    }
  }

  @override
  Future<void> get done => inner.done;

  @override
  Future<void> send(List<int> bytes) => inner.send(bytes);

  @override
  Future<void> close() => inner.close();

  @override
  String get description => '${inner.description} (slow)';
}

/// Внешний enc-кадр с испорченным MAC (AAD = sessionId сессии) — для
/// проверки fault-пути и реконнекта после него.
Future<List<int>> _sealTampered({
  required Uint8List key,
  required Uint8List sessionId,
  required int seq,
}) async {
  final innerBytes = MeshFrameCodec.encodeBody(
      MeshAnnounceData(heads: const []).toFrame());
  final nonce = Uint8List(12);
  ByteData.view(nonce.buffer).setUint64(4, seq, Endian.big);
  final sealed = await Chacha20.poly1305Aead().encrypt(
    innerBytes,
    secretKey: SecretKey(key),
    nonce: nonce,
    aad: sessionId,
  );
  final mac = Uint8List.fromList(sealed.mac.bytes);
  mac[0] = mac[0] ^ 0xFF;
  return MeshFrameCodec.encode(MeshFrame(kFrameEncrypted, kMeshProtocolVersion, {
    'n': base64Encode(nonce),
    'c': base64Encode(sealed.cipherText),
    'm': base64Encode(mac),
  }));
}

Future<void> _until(bool Function() condition,
    [Duration timeout = const Duration(seconds: 5)]) async {
  final deadline = DateTime.now().add(timeout);
  while (!condition()) {
    if (DateTime.now().isAfter(deadline)) {
      fail('condition not met in time');
    }
    await Future<void>.delayed(const Duration(milliseconds: 20));
  }
}

Future<void> _waitEvent(
    List<MeshConnectionEvent> events, MeshConnectionState state) async {
  await _until(() => events.any((e) => e.state == state));
}

/// Сырой клиент против конкретного хранилища: рукопожатие, кадры, ожидание
/// решения сопряжения (pairAccept или error).
Future<void> _pairingOutcome(_Fixture f, String userId) async {
  final identity = await MeshIdentity.generate();
  final pub = await identity.publicKey;
  final device = MeshDeviceInfo(
      deviceId: pub.deviceId, userId: userId, name: 'client');
  final conn = await f.b.link!
      .connect(const MeshLinkEndpoint('a'), timeout: _cfg.connectTimeout);
  final channel = MeshRawChannel(conn);
  final hs =
      await MeshHandshake.initiator(channel, identity, timeout: _cfg.handshakeTimeout);
  final outcome = hs.session.frames
      .firstWhere((fr) =>
          fr.type == kFramePairAccept || fr.type == kFrameError)
      .timeout(const Duration(seconds: 5));
  await hs.session.send(MeshPairRequestData(device: device).toFrame());
  final frame = await outcome;
  if (frame.type == kFrameError) {
    await hs.session.close();
    throw const MeshUnavailable(MeshUnavailable.rejected);
  }
  await hs.session.close();
}

/// Сырой клиент против конкретного хранилища: сопрягается как настоящее
/// устройство, затем шлёт произвольные кадры.
class _RawClientAgainst {
  final MeshStorage target;
  final String linkName;
  final String userId;
  late final MeshIdentity identity;
  late final MeshSession session;
  late final MeshDeviceInfo device;

  _RawClientAgainst(this.target, this.linkName, this.userId);

  Future<void> pair() async {
    identity = await MeshIdentity.generate();
    final pub = await identity.publicKey;
    device = MeshDeviceInfo(
        deviceId: pub.deviceId, userId: userId, name: 'raw-client');
    final conn = await target.link!
        .connect(MeshLinkEndpoint(linkName), timeout: _cfg.connectTimeout);
    final channel = MeshRawChannel(conn);
    final hs = await MeshHandshake.initiator(channel, identity,
        timeout: _cfg.handshakeTimeout);
    session = hs.session;
    final requestFuture = target.pairingRequests.first;
    await session.send(MeshPairRequestData(device: device).toFrame());
    await requestFuture.timeout(const Duration(seconds: 5));
    await target.approvePairing(device.deviceId);
    await session.frames
        .firstWhere((f) => f.type == kFramePairAccept)
        .timeout(const Duration(seconds: 5));
  }

  MeshDeviceInfo deviceFor(String helloUserId) => MeshDeviceInfo(
      deviceId: device.deviceId, userId: helloUserId, name: device.name);

  Future<MeshFrame> sendPackageAwaitAck(MeshPackageFrame package) async {
    final ackFuture = session.frames
        .firstWhere(
            (f) => f.type == kFrameAck && f.fields['ref'] == package.ref)
        .timeout(const Duration(seconds: 5));
    await session.send(package.toFrame());
    return ackFuture;
  }
}
