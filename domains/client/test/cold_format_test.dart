// RFC #211 PR-1: формат блока KCB1 (D5/D6). Roundtrip, дедуп корзин
// (детерминированный nonce), фальсификация заголовка/блока, сверка хэша
// имени до расшифровки (I3), fail-closed на новом формате.
import 'dart:convert';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:kinnee/repository/cold/cold.dart';

void main() {
  late Uint8List dataKey;
  late Uint8List nonceKey;

  setUpAll(() async {
    final subkeys = await deriveSubkeys(generateMasterKey());
    dataKey = subkeys.dataKey;
    nonceKey = subkeys.nonceKey;
  });

  Future<Uint8List> seal(int kind, List<int> plaintext, {bool compress = true}) =>
      sealColdBlock(
        kind: kind,
        plaintext: plaintext,
        dataKey: dataKey,
        nonceKey: nonceKey,
        compress: compress,
      );

  test('roundtrip: заголовок KCB1 раскладывается и читается', () async {
    final blob = await sealColdBlock(
      kind: kColdKindSnapshotBucket,
      plaintext: utf8.encode('{"id":"t1"}'),
      dataKey: dataKey,
      nonceKey: nonceKey,
    );
    expect(String.fromCharCodes(blob.sublist(0, 4)), 'KCB1');
    expect(blob[4], kColdFormatVersion);
    expect(blob[5], kColdKindSnapshotBucket);
    final opened = await openColdBlock(blob, dataKey: dataKey);
    expect(utf8.decode(opened), '{"id":"t1"}');
  });

  test('roundtrip: zlib-флаг даёт меньший файл, decompress возвращает текст',
      () async {
    final plaintext = utf8.encode('a' * 4096);
    final compressed =
        await seal(kColdKindSnapshotBucket, plaintext, compress: true);
    final plain = await seal(kColdKindSnapshotBucket, plaintext, compress: false);
    expect(compressed[6] & kColdFlagZlib, kColdFlagZlib);
    expect(plain[6] & kColdFlagZlib, 0);
    expect(compressed.length, lessThan(plain.length));
    expect(utf8.decode(await openColdBlock(plain, dataKey: dataKey)),
        'a' * 4096);
    expect(utf8.decode(await openColdBlock(compressed, dataKey: dataKey)),
        'a' * 4096);
  });

  test('детерминированный nonce: одинаковый plaintext - одинаковый блок (D6)',
      () async {
    final plaintext = utf8.encode('same bucket content');
    final a = await seal(kColdKindSnapshotBucket, plaintext);
    final b = await seal(kColdKindSnapshotBucket, plaintext);
    expect(coldBlobName(a), coldBlobName(b));
    // Другой kind - другой nonce.
    final c = await seal(kColdKindDelta, plaintext);
    expect(coldBlobName(c), isNot(coldBlobName(a)));
    // Пустой plaintext и есть plaintext - одинаковый блок.
    final d = await seal(kColdKindSnapshotBucket, const <int>[]);
    final e = await seal(kColdKindSnapshotBucket, const <int>[]);
    expect(coldBlobName(d), coldBlobName(e));
  });

  test('имя блока = hex sha256 файла; сверка хэша до расшифровки (I3)',
      () async {
    final blob = await seal(kColdKindSnapshotBucket, utf8.encode('payload'));
    final name = coldBlobName(blob);
    verifyColdBlockName(blob, name);
    expect(name, matches(RegExp(r'^[0-9a-f]{64}$')));
    // Расхождение - блок «отсутствует», до расшифровки.
    expect(
      () => verifyColdBlockName(blob, 'ff${name.substring(2)}'),
      throwsA(isA<ColdFormatException>()
          .having((e) => e.code, 'code', 'hash-mismatch')),
    );
  });

  test('фальсификация заголовка: подмена kind/версии портит AAD (D5)',
      () async {
    final blob =
        Uint8List.fromList(await seal(kColdKindDelta, utf8.encode('doc')));
    final forged = Uint8List.fromList(blob);
    forged[5] = kColdKindSnapshotBucket; // kind подменён, AAD != заголовок
    expect(
      () => openColdBlock(forged, dataKey: dataKey),
      throwsA(isA<ColdFormatException>()
          .having((e) => e.code, 'code', 'auth-fail')),
    );
  });

  test('фальсификация содержимого: тег не сходится', () async {
    final blob =
        Uint8List.fromList(await seal(kColdKindSnapshotBucket, utf8.encode('x')));
    final tampered = Uint8List.fromList(blob);
    tampered[tampered.length - 1] ^= 0xff; // tag
    expect(
      () => openColdBlock(tampered, dataKey: dataKey),
      throwsA(isA<ColdFormatException>()),
    );
  });

  test('чужой dataKey не открывает блок', () async {
    final blob =
        Uint8List.fromList(await seal(kColdKindSnapshotBucket, utf8.encode('x')));
    final other = await deriveSubkeys(generateMasterKey());
    expect(
      () => openColdBlock(blob, dataKey: other.dataKey),
      throwsA(isA<ColdFormatException>()),
    );
  });

  test('formatVersion новее сборки - fail-closed (D5, как замок схемы)',
      () async {
    final blob =
        Uint8List.fromList(await seal(kColdKindSnapshotBucket, utf8.encode('x')));
    final futureBlob = Uint8List.fromList(blob);
    futureBlob[4] = kColdFormatVersion + 1;
    expect(
      () => openColdBlock(futureBlob, dataKey: dataKey),
      throwsA(isA<ColdFormatException>()
          .having((e) => e.code, 'code', 'format-too-new')),
    );
  });

  test('битый блок: короткий и без магии', () async {
    expect(
      () => openColdBlock(Uint8List(10), dataKey: dataKey),
      throwsA(isA<ColdFormatException>()
          .having((e) => e.code, 'code', 'bad-header')),
    );
    final garbage = Uint8List(64);
    garbage.setAll(0, 'JUNK'.codeUnits);
    expect(
      () => openColdBlock(garbage, dataKey: dataKey),
      throwsA(isA<ColdFormatException>()
          .having((e) => e.code, 'code', 'bad-header')),
    );
  });
}
