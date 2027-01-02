// RFC #211 PR-1: крипто ключей (D6/D11). Ключ из фразы стабилен при тех же
// параметрах, обёртки roundtrip, неверная фраза = ColdKeyUnlockException
// до расшифровки манифеста, recovery key - Crockford 13×4, подключи MK -
// HKDF детерминированы. Секреты/ключи в выводе тестов не печатаются.
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:kinnee/repository/cold/cold.dart';

void main() {
  // Облегчённые параметры KDF - только в тестах (прод: m=65536 KiB, t=3).
  late ColdKdfParams pwParams;
  late ColdKdfParams rkParams;

  setUpAll(() {
    pwParams = ColdKdfParams.light();
    rkParams = ColdKdfParams.pbkdf2(iterations: 1000);
  });

  test('MK - случайные 256 бит, каждый вызов новый', () {
    final a = generateMasterKey();
    final b = generateMasterKey();
    expect(a.length, 32);
    expect(b.length, 32);
    expect(a, isNot(b));
  });

  test('обёртка фразой roundtrip; неверная фраза - ColdKeyUnlockException',
      () async {
    final mk = generateMasterKey();
    final wrapper = await wrapMasterKey(
      masterKey: mk,
      wrapperId: 'pw',
      kdf: pwParams,
      secret: 'верная фраза пользователя',
    );
    final unwrapped = await unwrapMasterKey(wrapper, 'верная фраза пользователя');
    expect(unwrapped, mk);
    expect(
      () => unwrapMasterKey(wrapper, 'неверная фраза'),
      throwsA(isA<ColdKeyUnlockException>()),
    );
  });

  test('wrappedKey = nonce(12) ‖ ct(32) ‖ tag(16); AAD = id + kdf', () async {
    final mk = generateMasterKey();
    final wrapper = await wrapMasterKey(
      masterKey: mk,
      wrapperId: 'pw',
      kdf: pwParams,
      secret: 'phrase',
    );
    expect(wrapper.wrappedKey.length, 12 + 32 + 16);
    // Подмена id обёртки портит AAD - unwrap падает.
    final renamed = ColdKeyWrapper(
        id: 'recovery', kdf: wrapper.kdf, wrappedKey: wrapper.wrappedKey);
    expect(
      () => unwrapMasterKey(renamed, 'phrase'),
      throwsA(isA<ColdKeyUnlockException>()),
    );
  });

  test('recovery key - вторая независимая обёртка (D11), JSON roundtrip',
      () async {
    final mk = generateMasterKey();
    final pw = await wrapMasterKey(
        masterKey: mk, wrapperId: 'pw', kdf: pwParams, secret: 'passphrase');
    final rk = await wrapMasterKey(
        masterKey: mk, wrapperId: 'recovery', kdf: rkParams, secret: 'RK-1234');
    final json = pw.toJson();
    final restored = ColdKeyWrapper.fromJson(json);
    expect(await unwrapMasterKey(restored, 'passphrase'), mk);
    expect(await unwrapMasterKey(rk, 'RK-1234'), mk);
    // Recovery не связан с фразой и наоборот.
    expect(
      () => unwrapMasterKey(rk, 'passphrase'),
      throwsA(isA<ColdKeyUnlockException>()),
    );
  });

  test('KDF из фразы стабилен: те же salt+параметры - тот же KEK', () async {
    final salt = Uint8List.fromList(List.generate(16, (i) => i));
    final a = await ColdKdfParams.light(salt: salt).deriveKek('phrase');
    final b = await ColdKdfParams.light(salt: salt).deriveKek('phrase');
    expect(a, b);
    final otherSalt = await ColdKdfParams.light().deriveKek('phrase');
    expect(a, isNot(otherSalt));
    // PBKDF2-ветка (web) тоже детерминирована.
    final p1 = await ColdKdfParams.pbkdf2(iterations: 100, salt: salt).deriveKek('x');
    final p2 = await ColdKdfParams.pbkdf2(iterations: 100, salt: salt).deriveKek('x');
    expect(p1, p2);
    expect(p1.length, 32);
  });

  test('подключи MK: HKDF детерминирован, dataKey != nonceKey', () async {
    final mk = generateMasterKey();
    final s1 = await deriveSubkeys(mk);
    final s2 = await deriveSubkeys(mk);
    expect(s1.dataKey, s2.dataKey);
    expect(s1.nonceKey, s2.nonceKey);
    expect(s1.dataKey.length, 32);
    expect(s1.nonceKey.length, 32);
    expect(s1.dataKey, isNot(s1.nonceKey));
    // Смена salt/info зафиксирована константами (D6).
    expect(kColdHkdfSalt, 'kinnee.cold.v1');
  });

  test('детерминированный nonce: kind и plaintextHash входят в HMAC (D6)',
      () async {
    final mk = generateMasterKey();
    final subkeys = await deriveSubkeys(mk);
    final hash = Uint8List.fromList(List.generate(32, (i) => i));
    final n1 = nonceForBlock(subkeys.nonceKey, kColdKindSnapshotBucket, hash);
    final n2 = nonceForBlock(subkeys.nonceKey, kColdKindSnapshotBucket, hash);
    final n3 = nonceForBlock(subkeys.nonceKey, kColdKindDelta, hash);
    expect(n1.length, 12);
    expect(n1, n2);
    expect(n1, isNot(n3));
    final otherHash = Uint8List.fromList(List.generate(32, (i) => i + 1));
    expect(n1, isNot(nonceForBlock(subkeys.nonceKey, kColdKindSnapshotBucket, otherHash)));
  });

  test('recovery key: Crockford, 13 групп по 4, parse обратно в 32 байта',
      () {
    final rk = generateRecoveryKey();
    final groups = rk.split('-');
    expect(groups.length, 13);
    expect(groups.every((g) => g.length == 4), isTrue);
    expect(
      RegExp(r'^[0-9A-HJ-NP-TVWXYZ-]+$').hasMatch(rk.replaceAll('-', '')),
      isTrue,
      reason: 'Crockford: без I, L, O, U',
    );
    final parsed = parseRecoveryKey(rk);
    expect(parsed, isNotNull);
    expect(parsed!.length, 32);
    expect(encodeRecoveryKey(parsed), rk);
    // Читаемость с человеческими подменами: 0/O, 1/I/L, регистр, пробелы.
    expect(parseRecoveryKey(rk.toLowerCase().replaceAll('-', ' ')), parsed);
    final oIL = rk.replaceAll('0', 'O').replaceAll('1', 'L');
    expect(parseRecoveryKey(oIL), parsed);
    expect(parseRecoveryKey('короче'), isNull);
  });

  test('KDF-параметры JSON roundtrip (обёртка помнит свой KDF, D11)', () {
    final params = ColdKdfParams.argon2id();
    final restored = ColdKdfParams.fromJson(params.toJson());
    expect(restored.algo, 'argon2id');
    expect(restored.salt, params.salt);
    expect(restored.memory, 65536);
    expect(restored.iterations, 3);
    expect(restored.parallelism, 1);
    final pb = ColdKdfParams.pbkdf2();
    final pbRestored = ColdKdfParams.fromJson(pb.toJson());
    expect(pbRestored.algo, 'pbkdf2-sha256');
    expect(pbRestored.iterations, 600000);
  });
}
