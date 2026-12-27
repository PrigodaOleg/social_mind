// Тесты кадров MeshStorage (шаг 51, PR 1): тип+версия, лимит кадра,
// инкрементальный ридер, неизвестный тип, строгий разбор QR-оффера.
import 'dart:convert';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:kinnee/repository/mesh/mesh.dart';

MeshFrame _helloFrame() => MeshHelloData(
      device: const MeshDeviceInfo(
          deviceId: 'abc123', userId: 'user-1', name: 'pixel'),
      heads: [
        const MeshRegistryHead(registryId: 'r1', lastIdx: 7, lastHash: 'hh'),
      ],
    ).toFrame();

void main() {
  group('MeshFrameCodec', () {
    test('roundtrip сохраняет тип, версию и поля', () {
      final frame = _helloFrame();
      final bytes = MeshFrameCodec.encode(frame);
      final parsed = MeshFrameCodec.decodeBody(bytes.sublist(4));
      expect(parsed.type, kFrameHello);
      expect(parsed.version, kMeshProtocolVersion);
      final hello = MeshHelloData.tryParse(parsed)!;
      expect(hello.device.deviceId, 'abc123');
      expect(hello.device.userId, 'user-1');
      expect(hello.heads.single.registryId, 'r1');
      expect(hello.heads.single.lastIdx, 7);
      expect(hello.heads.single.lastHash, 'hh');
    });

    test('неизвестный тип разбирается, помечен как неизвестный', () {
      final frame = const MeshFrame('zeta-future', 42, {'x': 1});
      final parsed = MeshFrameCodec.decodeBody(MeshFrameCodec.encode(frame).sublist(4));
      expect(parsed.type, 'zeta-future');
      expect(parsed.version, 42);
      expect(parsed.isKnownType, isFalse);
      expect(parsed.fields['x'], 1);
    });

    test('encode отвергает кадр больше лимита', () {
      final frame = MeshFrame('big', 1, {
        'payload': 'x' * (kMeshMaxFrameBytes),
      });
      expect(() => MeshFrameCodec.encode(frame), throwsArgumentError);
    });

    test('reader собирает кадр из кусков; переполнение длины — фатально', () {
      final reader = MeshFrameReader();
      final bytes = MeshFrameCodec.encode(_helloFrame());
      final first = reader.add(bytes.sublist(0, 3));
      expect(first, isEmpty);
      final second = reader.add(bytes.sublist(3, 10));
      expect(second, isEmpty);
      final third = reader.add(bytes.sublist(10));
      expect(third, hasLength(1));
      expect(third.single.type, kFrameHello);

      final huge = Uint8List(4);
      ByteData.view(huge.buffer).setUint32(0, kMeshMaxFrameBytes, Endian.big);
      expect(() => reader.add(huge), throwsA(isA<MeshFrameOverflowException>()));
      // Ридер сломан навсегда.
      expect(() => reader.add(Uint8List.fromList([1, 2, 3, 4])), throwsStateError);
    });

    test('битый json и кадр без типа/версии — MeshFrameFormatException', () {
      expect(() => MeshFrameCodec.decodeBody(utf8.encode('not json')),
          throwsA(isA<MeshFrameFormatException>()));
      expect(() => MeshFrameCodec.decodeBody(utf8.encode('[1,2]')),
          throwsA(isA<MeshFrameFormatException>()));
      expect(() => MeshFrameCodec.decodeBody(utf8.encode('{"x":1}')),
          throwsA(isA<MeshFrameFormatException>()));
      expect(() => MeshFrameCodec.decodeBody(utf8.encode('{"t":"hello"}')),
          throwsA(isA<MeshFrameFormatException>()));
      expect(() => MeshFrameCodec.decodeBody(const <int>[]),
          throwsA(isA<MeshFrameFormatException>()));
    });
  });

  group('типизированные кадры', () {
    test('Package roundtrip', () {
      final package = const MeshPackageFrame(
        deviceId: 'dev1',
        seq: 42,
        ref: 'ref-7',
        edits: [
          {'id': 'm1', 'json': {'a': 1}},
        ],
        deletes: [
          {'id': 'm2'},
        ],
      );
      final parsed = MeshPackageFrame.tryParse(MeshFrameCodec.decodeBody(
          MeshFrameCodec.encode(package.toFrame()).sublist(4)))!;
      expect(parsed.deviceId, 'dev1');
      expect(parsed.seq, 42);
      expect(parsed.ref, 'ref-7');
      expect(parsed.edits.single['id'], 'm1');
      expect(parsed.deletes.single['id'], 'm2');
    });

    test('Tail roundtrip с моделями', () {
      final tail = const MeshTailData(
        registryId: 'r9',
        transactions: [
          {'idx': 1},
          {'idx': 2},
        ],
        models: {
          'm1': {'json': {}},
        },
      );
      final parsed = MeshTailData.tryParse(MeshFrameCodec.decodeBody(
          MeshFrameCodec.encode(tail.toFrame()).sublist(4)))!;
      expect(parsed.registryId, 'r9');
      expect(parsed.transactions, hasLength(2));
      expect(parsed.models.keys, ['m1']);
    });

    test('TailRequest без to, Ack, Models roundtrip', () {
      final req = const MeshTailRequestData(registryId: 'r', from: 5);
      final parsedReq = MeshTailRequestData.tryParse(MeshFrameCodec.decodeBody(
          MeshFrameCodec.encode(req.toFrame()).sublist(4)))!;
      expect(parsedReq.from, 5);
      expect(parsedReq.to, isNull);

      final models = const MeshModelsData(ref: 'm-1', models: {
        'm2': {'json': {'b': 2}},
      });
      final parsedModels = MeshModelsData.tryParse(MeshFrameCodec.decodeBody(
          MeshFrameCodec.encode(models.toFrame()).sublist(4)))!;
      expect(parsedModels.ref, 'm-1');
      expect(parsedModels.models['m2']!['json'], {'b': 2});

      final ack = const MeshAckData(ref: 'ref-7', head: 9, headHash: 'h');
      final parsedAck = MeshAckData.tryParse(MeshFrameCodec.decodeBody(
          MeshFrameCodec.encode(ack.toFrame()).sublist(4)))!;
      expect(parsedAck.ref, 'ref-7');
      expect(parsedAck.head, 9);
      expect(parsedAck.headHash, 'h');

      final err = const MeshErrorData(code: 'rejected');
      final parsedErr = MeshErrorData.tryParse(MeshFrameCodec.decodeBody(
          MeshFrameCodec.encode(err.toFrame()).sublist(4)))!;
      expect(parsedErr.code, 'rejected');
    });

    test('кривые кадры парсятся в null, а не в исключение', () {
      expect(MeshHelloData.tryParse(const MeshFrame(kFrameHello, 1, {})), isNull);
      expect(MeshPackageFrame.tryParse(const MeshFrame(kFramePackage, 1, {
        'device': 'd',
      })), isNull);
      expect(MeshAckData.tryParse(const MeshFrame(kFrameAck, 1, {})), isNull);
      expect(MeshTailRequestData.tryParse(const MeshFrame(kFrameTailRequest, 1, {
        'rid': '',
        'from': 'x',
      })), isNull);
    });
  });

  group('MeshPairingOffer (QR meshPair)', () {
    test('roundtrip с адресом и без', () {
      final keys = MeshIdentityPublic(
        ed25519: Uint8List.fromList(List.filled(32, 1)),
        x25519: Uint8List.fromList(List.filled(32, 2)),
      );
      final offer = MeshPairingOffer(
        userId: 'user-1',
        device: const MeshDeviceInfo(
            deviceId: 'dev-a', userId: 'user-1', name: 'A'),
        keys: keys,
        address: const MeshLinkEndpoint('192.168.1.5', 41000),
      );
      final parsed = MeshPairingOffer.tryParse(offer.toJson())!;
      expect(parsed.userId, 'user-1');
      expect(parsed.device.deviceId, 'dev-a');
      expect(parsed.address!.host, '192.168.1.5');
      expect(parsed.address!.port, 41000);
      expect(parsed.keys.fingerprint, keys.fingerprint);

      final noAddress = MeshPairingOffer.tryParse({
        ...(offer.toJson()..remove('addr')),
      })!;
      expect(noAddress.address, isNull);
    });

    test('строгий разбор: чужой type и мусор отвергаются', () {
      // Неизвестный type (например, QR знакомства) — не наш оффер.
      expect(MeshPairingOffer.tryParse({'type': 'acquaintance'}), isNull);
      expect(MeshPairingOffer.tryParse({'type': 'meshPair', 'v': 99}), isNull);
      expect(MeshPairingOffer.tryParse({
        'type': 'meshPair',
        'v': 1,
        'userId': '',
      }), isNull);
      expect(MeshPairingOffer.tryParse({
        'type': 'meshPair',
        'v': 1,
        'userId': 'u',
        'device': {'id': 'd'},
        'keys': {},
      }), isNull);
    });
  });

  group('MeshBeaconPayload', () {
    test('roundtrip и отказ чужой магии', () {
      final payload = const MeshBeaconPayload(tcpPort: 41001, labels: ['aa', 'bb']);
      final parsed = MeshBeaconPayload.tryParse(utf8.encode(payload.encode()))!;
      expect(parsed.tcpPort, 41001);
      expect(parsed.labels, ['aa', 'bb']);
      expect(
        MeshBeaconPayload.tryParse(utf8.encode('{"m":"other","p":1,"l":[]}')),
        isNull,
      );
      expect(MeshBeaconPayload.tryParse(utf8.encode('garbage')), isNull);
    });
  });

  group('метки маяка', () {
    test('метка зависит от ключа и интервала; ротация по 10 минут', () async {
      final k1 = Uint8List.fromList(List.filled(32, 3));
      final k2 = Uint8List.fromList(List.filled(32, 4));
      final l1 = await meshBeaconLabel(k1, 100);
      final l1again = await meshBeaconLabel(k1, 100);
      final l1next = await meshBeaconLabel(k1, 101);
      final l2 = await meshBeaconLabel(k2, 100);
      expect(l1, l1again);
      expect(l1, isNot(l1next));
      expect(l1, isNot(l2));

      final base = DateTime.utc(2026, 12, 26, 12, 0, 0);
      final idx = meshBeaconIntervalIndex(base.millisecondsSinceEpoch);
      expect(
        idx,
        meshBeaconIntervalIndex(
            base.add(const Duration(minutes: 9)).millisecondsSinceEpoch),
      );
      expect(
        idx,
        isNot(meshBeaconIntervalIndex(
            base.add(const Duration(minutes: 11)).millisecondsSinceEpoch)),
      );
      expect(
        await meshBeaconLabelNow(k1, base),
        await meshBeaconLabel(k1, idx),
      );
    });
  });
}
