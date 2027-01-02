// RFC #211 PR-1: манифест v1 (D9) - JSON roundtrip, слияние двух устройств
// (коммутативность I6: дедуп deltas по key, pending по by, snapshot max seq),
// запечатывание KCB1 kind 4 + чтение, карта «домен -> хранилище» (2.2).
import 'dart:convert';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:kinnee/repository/cold/cold.dart';

ColdManifest _manifest({
  required int seq,
  String by = 'deviceA',
  List<ColdDeltaRef> deltas = const [],
  List<ColdPendingRef> pending = const [],
}) => ColdManifest(
      seq: seq,
      writtenBy: by,
      at: DateTime.utc(2027, 1, 1, 12, 0, 0),
      identity: ColdManifestIdentity(
          userId: 'u1', name: 'Ольга', dataVersion: 1, app: '1.2.3+42'),
      wrappers: [
        ColdKeyWrapper.fromJson({
          'id': 'pw',
          'kdf': ColdKdfParams.light(
              salt: Uint8List.fromList(List.generate(16, (i) => i)))
              .toJson(),
          'wrappedKey':
              base64Encode(List.generate(60, (i) => i)),
        }),
      ],
      snapshot: ColdSnapshotRef(
          seq: 10, blobs: ['cas/ab/aa.blob'], models: 5120,
          registries: {'reg1': 135}),
      deltas: deltas,
      pending: pending,
      domainStorages: {'d1': 'FirebaseRealtimeDatabase'},
    );

void main() {
  late Uint8List dataKey;
  late Uint8List nonceKey;

  setUpAll(() async {
    final subkeys = await deriveSubkeys(generateMasterKey());
    dataKey = subkeys.dataKey;
    nonceKey = subkeys.nonceKey;
  });

  test('JSON roundtrip: все поля D9 на месте', () {
    final m = _manifest(
      seq: 42,
      deltas: [
        ColdDeltaRef(
            key: 'reg1:120:135',
            blobs: ['cas/ab/bb.blob'],
            models: 57,
            tombstones: 2,
            at: DateTime.utc(2027, 1, 1, 13, 0),
            by: 'deviceA'),
      ],
      pending: [
        ColdPendingRef(
            by: 'deviceA',
            blobs: ['cas/ab/cc.blob'],
            models: 12,
            at: DateTime.utc(2027, 1, 1, 13, 5)),
      ],
    );
    final restored = ColdManifest.fromJson(m.toJson());
    expect(restored.seq, 42);
    expect(restored.writtenBy, 'deviceA');
    expect(restored.identity, m.identity);
    expect(restored.wrappers.first.id, 'pw');
    expect(restored.snapshot.models, 5120);
    expect(restored.snapshot.registries, {'reg1': 135});
    expect(restored.deltas.first.key, 'reg1:120:135');
    expect(restored.deltas.first.tombstones, 2);
    expect(restored.pending.first.by, 'deviceA');
    expect(restored.domainStorages, {'d1': 'FirebaseRealtimeDatabase'});
    expect(restored.relay, isEmpty, reason: 'FRIEND_RELAY - этап 2 (R17)');
    expect(restored.v, kColdFormatVersion);
  });

  test('запечатывание манифеста: kind 4, случайный nonce - файлы разные',
      () async {
    final m = _manifest(seq: 1);
    final a = await sealColdManifest(m, dataKey: dataKey, nonceKey: nonceKey);
    final b = await sealColdManifest(m, dataKey: dataKey, nonceKey: nonceKey);
    expect(a[5], kColdKindManifest);
    expect(a, isNot(b), reason: 'манифест - случайный nonce (D6)');
    expect(coldBlobName(a), isNot(coldBlobName(b)));
    final opened = await openColdManifest(a, dataKey: dataKey);
    expect(opened.seq, 1);
    expect(opened.identity.userId, 'u1');
  });

  test('манифест чужим dataKey не читается; новый формат - fail-closed',
      () async {
    final m = _manifest(seq: 1);
    final a = await sealColdManifest(m, dataKey: dataKey, nonceKey: nonceKey);
    final other = await deriveSubkeys(generateMasterKey());
    expect(
      () => openColdManifest(a, dataKey: other.dataKey),
      throwsA(isA<ColdFormatException>()),
    );
    final future = Uint8List.fromList(a);
    future[4] = kColdFormatVersion + 1;
    expect(
      () => openColdManifest(future, dataKey: dataKey),
      throwsA(isA<ColdFormatException>()
          .having((e) => e.code, 'code', 'format-too-new')),
    );
  });

  test('слияние манифестов (D9): дедуп deltas по key, pending по by',
      () {
    final d1 = ColdDeltaRef(
        key: 'reg1:120:135', blobs: ['cas/ab/1.blob'], models: 5,
        tombstones: 0, at: DateTime.utc(2027, 1, 1, 12), by: 'deviceA');
    final d1Dup = ColdDeltaRef(
        key: 'reg1:120:135', blobs: ['cas/ab/1d.blob'], models: 5,
        tombstones: 0, at: DateTime.utc(2027, 1, 1, 12, 30), by: 'deviceB');
    final d2 = ColdDeltaRef(
        key: 'reg1:135:140', blobs: ['cas/ab/2.blob'], models: 3,
        tombstones: 1, at: DateTime.utc(2027, 1, 1, 12, 10), by: 'deviceB');
    final p1 = ColdPendingRef(
        by: 'deviceA', blobs: ['cas/ab/p1.blob'], models: 4,
        at: DateTime.utc(2027, 1, 1, 12));
    final p1Newer = ColdPendingRef(
        by: 'deviceA', blobs: ['cas/ab/p2.blob'], models: 6,
        at: DateTime.utc(2027, 1, 1, 13));
    final p2 = ColdPendingRef(
        by: 'deviceB', blobs: ['cas/ab/p3.blob'], models: 1,
        at: DateTime.utc(2027, 1, 1, 12, 5));

    final a = _manifest(seq: 40, by: 'deviceA',
        deltas: [d1], pending: [p1]);
    final b = _manifest(seq: 41, by: 'deviceB',
        deltas: [d1Dup, d2], pending: [p1Newer, p2]);

    final merged = ColdManifest.merge(a, b);
    expect(merged.seq, 41);
    expect(merged.writtenBy, 'deviceB');
    // Дедуп: одинаковый key - поздняя по at побеждает.
    expect(merged.deltas.where((d) => d.key == 'reg1:120:135').length, 1);
    expect(
        merged.deltas.firstWhere((d) => d.key == 'reg1:120:135').blobs,
        ['cas/ab/1d.blob']);
    expect(merged.deltas.length, 2);
    // Pending: по устройству - поздняя по at.
    expect(merged.pending.length, 2);
    expect(merged.pending.firstWhere((p) => p.by == 'deviceA').blobs,
        ['cas/ab/p2.blob']);
    // Snapshot - максимальный seq (в _manifest у обоих 10).
    expect(merged.snapshot.seq, 10);
    // Обёртки объединяются по id.
    expect(merged.wrappers.map((w) => w.id), ['pw']);
    // Карта домен -> хранилище объединяется.
    expect(merged.domainStorages, {'d1': 'FirebaseRealtimeDatabase'});
  });

  test('слияние коммутативно (I6)', () {
    final a = _manifest(
        seq: 40,
        by: 'deviceA',
        deltas: [
          ColdDeltaRef(
              key: 'r:1:2', blobs: [], models: 1, tombstones: 0,
              at: DateTime.utc(2027, 1, 1, 12), by: 'deviceA'),
        ]);
    final b = _manifest(
        seq: 41,
        by: 'deviceB',
        deltas: [
          ColdDeltaRef(
              key: 'r:2:3', blobs: [], models: 2, tombstones: 0,
              at: DateTime.utc(2027, 1, 1, 12, 10), by: 'deviceB'),
        ]);
    final ab = ColdManifest.merge(a, b);
    final ba = ColdManifest.merge(b, a);
    expect(ab.seq, ba.seq);
    expect(
      ab.deltas.map((d) => d.key).toSet(),
      ba.deltas.map((d) => d.key).toSet(),
    );
    expect(
      ab.pending.map((p) => p.by).toSet(),
      ba.pending.map((p) => p.by).toSet(),
    );
  });

  test('CAS-раскладка облака (D4): cas/ab/<hash>.blob и manifests/<seq>-<hash>',
      () {
    final hash = 'ab${'c' * 62}';
    expect(ColdCloudLayout.casPath(hash), 'cas/ab/$hash.blob');
    expect(ColdCloudLayout.manifestPath(42, hash),
        'manifests/000000000042-$hash.enc');
    expect(ColdCloudLayout.pointerPath, 'manifest.enc');
  });
}
