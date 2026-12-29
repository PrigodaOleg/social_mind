// Тесты криптослоя MeshStorage (шаг 51, PR 1): рукопожатие (подпись
// транскрипта, версия, чужие ключи), MAC-сессия (подмена, повтор нонса),
// детерминированная идентичность.
import 'dart:async';
import 'dart:convert';
import 'dart:typed_data';

import 'package:cryptography/cryptography.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:kinnee/repository/mesh/mesh.dart';

/// Пара сырых каналов поверх memory-пайпов (для ручной сборки рукопожатия).
Future<(MeshRawChannel, MeshRawChannel, MemoryMeshLink, MemoryMeshLink)>
    _rawChannelPair() async {
  final net = MemoryMeshNetwork();
  final linkA = net.bind('ra');
  final linkB = net.bind('rb');
  await linkA.start();
  await linkB.start();
  final server = Completer<MeshLinkConnection>();
  final sub = linkB.incoming.listen(server.complete);
  final client = await linkA.connect(const MeshLinkEndpoint('rb'));
  final serverConn = await server.future;
  await sub.cancel();
  return (MeshRawChannel(client), MeshRawChannel(serverConn), linkA, linkB);
}

/// Фиксированный sessionId тестовых сессий — он же AAD конвертов
/// (ревью PR 1: AAD = sessionId).
final Uint8List _testSessionId =
    Uint8List.fromList(List.filled(32, 0x33));

/// Пара сессий с выбранными ключами поверх memory-пайпов — для тестов MAC.
Future<(MeshSession, MeshSession)> _manualSessions() async {
  final net = MemoryMeshNetwork();
  final linkA = net.bind('ma');
  final linkB = net.bind('mb');
  await linkA.start();
  await linkB.start();
  final server = Completer<MeshLinkConnection>();
  final sub = linkB.incoming.listen(server.complete);
  final client = await linkA.connect(const MeshLinkEndpoint('mb'));
  final serverConn = await server.future;
  await sub.cancel();

  final kAB = Uint8List.fromList(List.filled(32, 0x11));
  final kBA = Uint8List.fromList(List.filled(32, 0x22));
  final sid = _testSessionId;
  final idPub = MeshIdentityPublic(
    ed25519: Uint8List.fromList(List.filled(32, 5)),
    x25519: Uint8List.fromList(List.filled(32, 6)),
  );
  final a = MeshSession(
      channel: MeshRawChannel(client),
      sendKey: kAB,
      recvKey: kBA,
      sessionId: sid,
      peerIdentity: idPub);
  final b = MeshSession(
      channel: MeshRawChannel(serverConn),
      sendKey: kBA,
      recvKey: kAB,
      sessionId: sid,
      peerIdentity: idPub);
  return (a, b);
}

/// Шифрует конверт так же, как MeshSession (для подмены/повтора). AAD —
/// sessionId сессии (ревью PR 1).
Future<List<int>> _sealOuter(Uint8List key, int seq, MeshFrame inner,
    {required Uint8List sessionId, bool corruptMac = false}) async {
  final innerBytes = MeshFrameCodec.encodeBody(inner);
  final nonce = Uint8List(12);
  ByteData.view(nonce.buffer).setUint64(4, seq, Endian.big);
  final sealed = await Chacha20.poly1305Aead().encrypt(
    innerBytes,
    secretKey: SecretKey(key),
    nonce: nonce,
    aad: sessionId,
  );
  final mac = Uint8List.fromList(sealed.mac.bytes);
  if (corruptMac && mac.isNotEmpty) {
    mac[0] = mac[0] ^ 0xFF;
  }
  return MeshFrameCodec.encode(MeshFrame(kFrameEncrypted, kMeshProtocolVersion, {
    'n': base64Encode(nonce),
    'c': base64Encode(sealed.cipherText),
    'm': base64Encode(mac),
  }));
}

/// Рукопожатие по memory-пайпам: возвращает обе стороны и линк-харнесс.
Future<(
  MeshHandshakeResult,
  MeshHandshakeResult,
  MeshIdentityPublic,
  MeshIdentityPublic,
  MemoryMeshLink,
  MemoryMeshLink
)> _handshakePair({
  MeshIdentity? asInitiator,
  MeshIdentity? asResponder,
}) async {
  final net = MemoryMeshNetwork();
  final linkA = net.bind('ha');
  final linkB = net.bind('hb');
  await linkA.start();
  await linkB.start();
  final server = Completer<MeshLinkConnection>();
  final sub = linkB.incoming.listen(server.complete);
  final client = await linkA.connect(const MeshLinkEndpoint('hb'));
  final serverConn = await server.future;
  await sub.cancel();

  final initiator = asInitiator ?? await MeshIdentity.generate();
  final responder = asResponder ?? await MeshIdentity.generate();

  final chA = MeshRawChannel(client);
  final chB = MeshRawChannel(serverConn);
  final hsB =
      MeshHandshake.responder(chB, responder, timeout: const Duration(seconds: 10));
  final hsA = await MeshHandshake.initiator(chA, initiator,
      timeout: const Duration(seconds: 10));
  return (
    hsA,
    await hsB,
    await initiator.publicKey,
    await responder.publicKey,
    linkA,
    linkB,
  );
}

void main() {
  group('MeshIdentity', () {
    test('из сидов — детерминированная, fingerprint стабилен', () async {
      final seeds = MeshIdentitySeeds(
        ed25519Seed: Uint8List.fromList(List.filled(32, 7)),
        x25519Seed: Uint8List.fromList(List.filled(32, 8)),
      );
      final a = await MeshIdentity.fromSeeds(seeds);
      final b = await MeshIdentity.fromSeeds(seeds);
      final pa = await a.publicKey;
      final pb = await b.publicKey;
      expect(pa.fingerprint, pb.fingerprint);
      expect(pa.deviceId.length, 32);
      expect(pa.fingerprint.length, 64);

      final c = await MeshIdentity.generate();
      expect((await c.publicKey).fingerprint, isNot(pa.fingerprint));
    });

    test('b64 roundtrip публичных ключей', () async {
      final id = await MeshIdentity.generate();
      final pub = await id.publicKey;
      final restored = MeshIdentityPublic.fromB64(pub.toB64());
      expect(restored.fingerprint, pub.fingerprint);
    });
  });

  group('рукопожатие', () {
    test('стороны узнают отпечатки друг друга и обмениваются кадрами',
        () async {
      final (hsA, hsB, initPub, respPub, linkA, linkB) = await _handshakePair();
      try {
        // Инициирующая сторона видит ключи ОТВЕЧАЮЩЕЙ и наоборот.
        expect(hsA.peerIdentity.fingerprint, respPub.fingerprint);
        expect(hsB.peerIdentity.fingerprint, initPub.fingerprint);
        expect(hsA.session.peerIdentity.fingerprint, respPub.fingerprint);
        expect(hsB.session.peerIdentity.fingerprint, initPub.fingerprint);
        expect(hsA.session.isClosed, isFalse);

        // Решающий бисект: ключи направлений обязаны зеркалиться.
        expect(hsA.session.sendKey!, orderedEquals(hsB.session.recvKey!),
            reason: 'sendKey(A) должен равняться recvKey(B)');
        expect(hsA.session.recvKey!, orderedEquals(hsB.session.sendKey!),
            reason: 'recvKey(A) должен равняться sendKey(B)');

        // Зонд канального уровня: сырой enc-кадр обязан дойти до канала B.
        final channelFrames = <MeshFrame>[];
        final channelSub = hsB.session.channel.frames.listen(channelFrames.add);
        final receivedB = Completer<MeshFrame>();
        hsB.session.frames.listen(receivedB.complete);
        await hsA.session.send(
            MeshHelloData(device: const MeshDeviceInfo(deviceId: 'd1', userId: 'u', name: 'x'))
                .toFrame());
        // Если B сорвал сессию (auth fault) — видно сразу, а не по таймауту.
        await Future<void>.delayed(const Duration(milliseconds: 50));
        expect(channelFrames.map((f) => f.type), contains(kFrameEncrypted),
            reason: 'enc-кадр должен доходить до канала B');
        expect(hsB.session.isClosed, isFalse,
            reason: 'B не должен срывать сессию на первом кадре');
        final frame = await receivedB.future.timeout(const Duration(seconds: 5));
        expect(frame.type, kFrameHello);
        await channelSub.cancel();

        final receivedA = Completer<MeshFrame>();
        hsA.session.frames.listen(receivedA.complete);
        await hsB.session.send(MeshAnnounceData(heads: const []).toFrame());
        final back = await receivedA.future.timeout(const Duration(seconds: 5));
        expect(back.type, kFrameAnnounce);
      } finally {
        await hsA.session.close();
        await hsB.session.close();
        await linkA.stop();
        await linkB.stop();
      }
    });

    test('чужая версия hs1 — bad-version', () async {
      final (chA, chB, linkA, linkB) = await _rawChannelPair();
      final responder = await MeshIdentity.generate();
      final hsFuture = MeshHandshake.responder(chB, responder,
          timeout: const Duration(seconds: 5));
      await chA.sendRaw(MeshFrameCodec.encode(
          const MeshFrame(kFrameHandshakeInit, 99, {})));
      await expectLater(
          hsFuture,
          throwsA(isA<MeshHandshakeException>()
              .having((e) => e.code, 'code', 'bad-version')));
      await chB.close();
      await chA.close();
      await linkA.stop();
      await linkB.stop();
    });

    test('подпись транскрипта чужим ключом — bad-signature', () async {
      final (chA, chB, linkA, linkB) = await _rawChannelPair();

      // Злоумышленник: заявляет ключи honest-идентичности, подписывает
      // транскрипт своим ключом.
      final honest = await MeshIdentity.generate();
      final attacker = await MeshIdentity.generate();
      final honestPub = await honest.publicKey;
      final eph = await X25519().newKeyPair();
      final ephPub = Uint8List.fromList((await eph.extractPublicKey()).bytes);

      final transcript = Sha256().toSync().hashSync([
        ...utf8.encode('kinnee-mesh-hs-v1'),
        // u32be(1)
        0, 0, 0, 1,
        ...ephPub,
        ...honestPub.ed25519,
        ...honestPub.x25519,
      ]).bytes;
      final forgedSig = await Ed25519()
          .sign(transcript, keyPair: attacker.ed25519);

      final hsFuture = MeshHandshake.responder(chB, await MeshIdentity.generate(),
          timeout: const Duration(seconds: 5));
      await chA.sendRaw(MeshFrameCodec.encode(MeshFrame(
          kFrameHandshakeInit, kMeshProtocolVersion, {
        'e': base64Encode(ephPub),
        'i': base64Encode(honestPub.ed25519),
        'x': base64Encode(honestPub.x25519),
        's': base64Encode(forgedSig.bytes),
      })));
      await expectLater(
          hsFuture,
          throwsA(isA<MeshHandshakeException>()
              .having((e) => e.code, 'code', 'bad-signature')));
      await chB.close();
      await chA.close();
      await linkA.stop();
      await linkB.stop();
    });

    test('неожиданный тип кадра вместо hs2 — bad-frame', () async {
      final (chA, chB, linkA, linkB) = await _rawChannelPair();
      final responder = await MeshIdentity.generate();
      final hsFuture =
          MeshHandshake.responder(chB, responder, timeout: const Duration(seconds: 5));
      await chA.sendRaw(MeshFrameCodec.encode(
          const MeshFrame(kFrameHello, kMeshProtocolVersion, {})));
      await expectLater(
          hsFuture,
          throwsA(isA<MeshHandshakeException>()
              .having((e) => e.code, 'code', 'bad-frame')));
      await chB.close();
      await chA.close();
      await linkA.stop();
      await linkB.stop();
    });

    test('acceptPeer=false: канал закрывается молча до verify (ни hs2, '
        'ни ошибки)', () async {
      final (chA, chB, linkA, linkB) = await _rawChannelPair();
      final responder = await MeshIdentity.generate();
      final hsFuture = MeshHandshake.responder(chB, responder,
          timeout: const Duration(seconds: 5),
          acceptPeer: (peer) async => false);
      // Пир с корректным рукопожатием: ответ — не hs2 и не error, а
      // закрытие канала (ревью PR 1: «незнакомому — ни ответа»).
      await expectLater(
        MeshHandshake.initiator(chA, await MeshIdentity.generate(),
            timeout: const Duration(seconds: 5)),
        throwsA(isA<MeshHandshakeException>()),
      );
      await expectLater(
          hsFuture,
          throwsA(isA<MeshHandshakeException>()
              .having((e) => e.code, 'code', kHandshakeRejectedCode)));
      // Канал инициатора закрыт отвечающей стороной.
      await expectLater(
        chA.readRawFrame(const Duration(seconds: 2)),
        throwsA(isA<MeshLinkClosedException>()),
      );
      await chB.close();
      await chA.close();
      await linkA.stop();
      await linkB.stop();
    });

    test('acceptPeer=false отсекает ДО проверки подписи (мусорная подпись '
        '→ rejected, не bad-signature)', () async {
      final (chA, chB, linkA, linkB) = await _rawChannelPair();
      final responder = await MeshIdentity.generate();
      final hsFuture = MeshHandshake.responder(chB, responder,
          timeout: const Duration(seconds: 5),
          acceptPeer: (peer) async => false);
      // hs1 с битой подписью: если допуска сработал ДО verify — отвечающая
      // сторона вернёт rejected (молчаливое отсечение), а не bad-signature.
      await chA.sendRaw(MeshFrameCodec.encode(MeshFrame(
          kFrameHandshakeInit, kMeshProtocolVersion, {
        'e': base64Encode(Uint8List.fromList(List.filled(32, 1))),
        'i': base64Encode(Uint8List.fromList(List.filled(32, 2))),
        'x': base64Encode(Uint8List.fromList(List.filled(32, 3))),
        's': base64Encode(Uint8List.fromList(List.filled(64, 4))),
      })));
      await expectLater(
          hsFuture,
          throwsA(isA<MeshHandshakeException>()
              .having((e) => e.code, 'code', kHandshakeRejectedCode)));
      await chB.close();
      await chA.close();
      await linkA.stop();
      await linkB.stop();
    });

    test('acceptPeer=true пропускает к криптографии: рукопожатие проходит',
        () async {
      final (chA, chB, linkA, linkB) = await _rawChannelPair();
      final responder = await MeshIdentity.generate();
      final initiator = await MeshIdentity.generate();
      final seen = <MeshIdentityPublic>[];
      final hsFuture = MeshHandshake.responder(chB, responder,
          timeout: const Duration(seconds: 10), acceptPeer: (peer) async {
        seen.add(peer);
        return true;
      });
      final hsA = await MeshHandshake.initiator(chA, initiator,
          timeout: const Duration(seconds: 10));
      final hsB = await hsFuture;
      expect(seen, hasLength(1));
      // Допуск видит личность ИНИЦИАТОРА (hs1).
      expect(seen.single.fingerprint, (await initiator.publicKey).fingerprint);
      expect(hsA.session.sendKey!, orderedEquals(hsB.session.recvKey!));
      await hsA.session.close();
      await hsB.session.close();
      await chB.close();
      await chA.close();
      await linkA.stop();
      await linkB.stop();
    });
  });

  group('MAC-сессия', () {
    test('кадры ходят в обе стороны; счётчики нонсов растут', () async {
      final (a, b) = await _manualSessions();
      try {
        final gotAtB = <MeshFrame>[];
        final subB = b.frames.listen(gotAtB.add);
        final gotAtA = <MeshFrame>[];
        final subA = a.frames.listen(gotAtA.add);

        await a.send(MeshAnnounceData(heads: const [
          MeshRegistryHead(registryId: 'r', lastIdx: 1),
        ]).toFrame());
        await a.send(MeshAnnounceData(heads: const [
          MeshRegistryHead(registryId: 'r', lastIdx: 2),
        ]).toFrame());
        await b.send(MeshAckData(ref: 'ref-1').toFrame());

        await Future<void>.delayed(const Duration(milliseconds: 50));
        expect(gotAtB.map((f) => f.type), [kFrameAnnounce, kFrameAnnounce]);
        final second =
            MeshAnnounceData.tryParse(gotAtB.last)!;
        expect(second.heads.single.lastIdx, 2);
        expect(gotAtA.single.type, kFrameAck);
        await subA.cancel();
        await subB.cancel();
      } finally {
        await a.close();
        await b.close();
      }
    });

    test('подмена MAC — сессия падает и закрывается', () async {
      final (a, b) = await _manualSessions();
      try {

        // Отправляем корректный кадр, потом кадр с испорченным MAC.
        final good = await _sealOuter(
            Uint8List.fromList(List.filled(32, 0x11)),
            0,
            MeshAnnounceData(heads: const []).toFrame(),
            sessionId: _testSessionId);
        final bad = await _sealOuter(
            Uint8List.fromList(List.filled(32, 0x11)),
            1,
            MeshAnnounceData(heads: const []).toFrame(),
            sessionId: _testSessionId,
            corruptMac: true);
        await a.channel.sendRaw(good);
        await a.channel.sendRaw(bad);

        final fault =
            await b.faults.first.timeout(const Duration(seconds: 5));
        expect(fault.reason, contains('authentication'));
        expect(b.isClosed, isTrue);
      } finally {
        await a.close();
        await b.close();
      }
    });

    test('повтор нонса (replay) — сессия падает', () async {
      final (a, b) = await _manualSessions();
      try {

        final frame = await _sealOuter(
            Uint8List.fromList(List.filled(32, 0x11)),
            0,
            MeshAnnounceData(heads: const []).toFrame(),
            sessionId: _testSessionId);
        await a.channel.sendRaw(frame);
        await a.channel.sendRaw(frame); // повтор того же нонса

        final fault =
            await b.faults.first.timeout(const Duration(seconds: 5));
        expect(fault.reason, contains('nonce'));
        expect(b.isClosed, isTrue);
      } finally {
        await a.close();
        await b.close();
      }
    });

    test('кадр чужим ключом не расшифровывается (authentication failed)',
        () async {
      final (a, b) = await _manualSessions();
      try {
        final alien = await _sealOuter(
            Uint8List.fromList(List.filled(32, 0xAB)), // не наш ключ
            0,
            MeshAnnounceData(heads: const []).toFrame(),
            sessionId: _testSessionId);
        await a.channel.sendRaw(alien);
        final fault =
            await b.faults.first.timeout(const Duration(seconds: 5));
        expect(fault.reason, contains('authentication'));
      } finally {
        await a.close();
        await b.close();
      }
    });

    test('после close send бросает, неизвестный тип кадра доставляется',
        () async {
      final (a, b) = await _manualSessions();
      try {
        // Неизвестный прикладной тип доезжает до получателя как есть —
        // решение игнорировать принимает диспетчер хранилища.
        final got = Completer<MeshFrame>();
        b.frames.listen(got.complete);
        await a.send(const MeshFrame('zeta-future', 1, {'x': 2}));
        final frame = await got.future.timeout(const Duration(seconds: 5));
        expect(frame.type, 'zeta-future');
        expect(frame.isKnownType, isFalse);

        await a.close();
        expect(a.isClosed, isTrue);
        expect(() => a.send(MeshAnnounceData(heads: const []).toFrame()),
            throwsA(isA<MeshLinkClosedException>()));
      } finally {
        await a.close();
        await b.close();
      }
    });
  });
}
