// RFC #211, D6/D11: ключи холодного контура. MK - случайные 256 бит, один
// на пользователя (копия читается с любого подключённого облака); обёртки
// MK лежат в манифесте: passphrase -> Argon2id (native) / PBKDF2 (web) ->
// KEK -> wrap; recovery key - вторая обёртка. От привязки к секрету входа
// отказались (решение Q3, 31.12: опции «ключ = секрет входа» нет - облако
// не должно становиться офлайн-проверяемым ораклом секрета входа).
//
// Privacy: здесь и в тестах секреты/ключи никогда не печатаются.
library;

import 'dart:convert';
import 'dart:typed_data';

import 'package:cryptography/cryptography.dart';
import 'package:cryptography/dart.dart';
import 'package:hashlib/hashlib.dart';

import 'cold_format.dart' show randomBytes;

/// HKDF-соль вывода подключей (D6).
const kColdHkdfSalt = 'kinnee.cold.v1';

/// Версия формата копии (Ф13): kColdFormatVersion = 1 - здесь, у формата
/// блока KCB1 (cold_format.dart) и манифеста то же правило «новее - пауза».
const kColdFormatVersion = 1;

/// Обёртка MK в манифесте (D9): `{"id","kdf":{...},"wrappedKey":"<b64>"}`.
/// wrappedKey = nonce(12) ‖ AES-GCM(KEK, MK)(32) ‖ tag(16); AAD = id + kdf -
/// неверная фраза = ошибка unwrap до расшифровки манифеста.
class ColdKeyWrapper {
  ColdKeyWrapper({
    required this.id,
    required this.kdf,
    required this.wrappedKey,
  });

  /// 'pw' | 'recovery'.
  final String id;

  final ColdKdfParams kdf;

  /// nonce(12) ‖ ciphertext(32) ‖ tag(16).
  final Uint8List wrappedKey;

  Map<String, dynamic> toJson() => {
        'id': id,
        'kdf': kdf.toJson(),
        'wrappedKey': base64Encode(wrappedKey),
      };

  factory ColdKeyWrapper.fromJson(Map<String, dynamic> json) => ColdKeyWrapper(
        id: (json['id'] ?? '') as String,
        kdf: ColdKdfParams.fromJson(
            Map<String, dynamic>.from(json['kdf'] as Map)),
        wrappedKey: Uint8List.fromList(
            base64Decode((json['wrappedKey'] ?? '') as String)),
      );
}

/// Параметры KDF обёртки (D9/D11): обёртка помнит свой KDF - фраза, заданная
/// на web, вводится на native и наоборот. Параметры апгрейдятся при смене
/// фразы (R8: замер на устройствах до фиксации).
class ColdKdfParams {
  const ColdKdfParams._({
    required this.algo,
    required this.salt,
    this.memory,
    this.iterations,
    this.parallelism,
  });

  /// Argon2id по умолчанию (D11): m = 64 МиБ, t = 3, p = 1 - на native
  /// в изоляте (PR-2 посадит вызов в isolate, как mesh_worker_io).
  factory ColdKdfParams.argon2id({Uint8List? salt}) => ColdKdfParams._(
        algo: kdfArgon2id,
        salt: salt ?? _randomSalt(),
        memory: 65536, // KiB = 64 МиБ
        iterations: 3,
        parallelism: 1,
      );

  /// PBKDF2-HMAC-SHA256 600 000 - web (WebCrypto-ветка; чистый Dart работает
  /// на обеих сторонах, выбор algo - за вызывающим).
  factory ColdKdfParams.pbkdf2({Uint8List? salt, int? iterations}) =>
      ColdKdfParams._(
        algo: kdfPbkdf2,
        salt: salt ?? _randomSalt(),
        iterations: iterations ?? 600000,
      );

  /// Облегчённые параметры для ТЕСТОВ (прод-умолчания на медленных тестовых
  /// машинах дают минуты).
  factory ColdKdfParams.light({Uint8List? salt}) => ColdKdfParams._(
        algo: kdfArgon2id,
        salt: salt ?? _randomSalt(),
        memory: 8192,
        iterations: 1,
        parallelism: 1,
      );

  static const kdfArgon2id = 'argon2id';
  static const kdfPbkdf2 = 'pbkdf2-sha256';

  static Uint8List _randomSalt() => randomBytes(16);

  final String algo;
  final Uint8List salt;

  /// Argon2id: KiB (m = 65536 -> 64 МиБ).
  final int? memory;
  final int? iterations; // Argon2 t / PBKDF2 iter
  final int? parallelism; // Argon2 p

  Map<String, dynamic> toJson() => {
        'algo': algo,
        'salt': base64Encode(salt),
        if (algo == kdfArgon2id) ...{
          'm': memory,
          't': iterations,
          'p': parallelism,
        } else
          'iter': iterations,
      };

  factory ColdKdfParams.fromJson(Map<String, dynamic> json) {
    final algo = (json['algo'] ?? '') as String;
    final salt = Uint8List.fromList(base64Decode((json['salt'] ?? '') as String));
    if (algo == kdfArgon2id) {
      return ColdKdfParams._(
        algo: algo,
        salt: salt,
        memory: (json['m'] as num?)?.toInt(),
        iterations: (json['t'] as num?)?.toInt(),
        parallelism: (json['p'] as num?)?.toInt(),
      );
    }
    return ColdKdfParams._(
      algo: algo,
      salt: salt,
      iterations: (json['iter'] as num?)?.toInt(),
    );
  }

  /// AAD обёртки (D9): id + kdf - подмена параметров/назначения обёртки
  /// портит расшифровку.
  Uint8List aadFor(String wrapperId) =>
      Uint8List.fromList(utf8.encode(wrapperId + jsonEncode(toJson())));

  Future<Uint8List> deriveKek(String secret) async {
    final secretBytes = Uint8List.fromList(utf8.encode(secret));
    if (algo == kdfArgon2id) {
      final argon = DartArgon2id(
        parallelism: parallelism ?? 1,
        memory: memory ?? 65536,
        iterations: iterations ?? 3,
        hashLength: 32,
      );
      final key = await argon.deriveKey(
        secretKey: SecretKey(secretBytes),
        nonce: salt,
      );
      return Uint8List.fromList(await key.extractBytes());
    }
    final pbkdf2 = Pbkdf2(
      macAlgorithm: Hmac.sha256(),
      iterations: iterations ?? 600000,
      bits: 256,
    );
    final key = await pbkdf2.deriveKeyFromPassword(
      password: secret,
      nonce: salt,
    );
    return Uint8List.fromList(await key.extractBytes());
  }
}

/// Ошибка unwrap: неверный секрет/повреждённая обёртка. Машинный код [code]
/// для маппинга на ARB в UI (по образцу ColdFormatException): `bad-passphrase`
/// («неверная фраза», D11 - до расшифровки манифеста), `wrapper-damaged`.
class ColdKeyUnlockException implements Exception {
  final String code;
  final String message;
  ColdKeyUnlockException(this.code, this.message);

  @override
  String toString() => 'ColdKeyUnlockException($code) $message';
}

/// Подключи MK (D6): dataKey - AES-256-GCM блоков; nonceKey - детерминиро-
/// ванный nonce (SIV-конструкция на секретном ключе).
class ColdSubkeys {
  ColdSubkeys(this.dataKey, this.nonceKey);

  final Uint8List dataKey; // 32
  final Uint8List nonceKey; // 32
}

/// MK: случайные 256 бит.
Uint8List generateMasterKey() => randomBytes(32);

/// Подключи MK: HKDF-SHA256(MK, salt «kinnee.cold.v1»), info «data»/«nonce».
Future<ColdSubkeys> deriveSubkeys(Uint8List masterKey) async {
  final hkdf = Hkdf(hmac: Hmac.sha256(), outputLength: 32);
  Future<Uint8List> derive(String info) async {
    final key = await hkdf.deriveKey(
      secretKey: SecretKey(masterKey),
      nonce: utf8.encode(kColdHkdfSalt),
      info: utf8.encode(info),
    );
    return Uint8List.fromList(await key.extractBytes());
  }

  return ColdSubkeys(await derive('data'), await derive('nonce'));
}

/// Обёртка MK: nonce(12) ‖ AES-GCM(KEK, MK)(32) ‖ tag(16), AAD = id + kdf.
Future<ColdKeyWrapper> wrapMasterKey({
  required Uint8List masterKey,
  required String wrapperId,
  required ColdKdfParams kdf,
  required String secret,
}) async {
  final kek = await kdf.deriveKek(secret);
  final nonce = randomBytes(12);
  final aead = AesGcm.with256bits();
  final box = await aead.encrypt(
    masterKey,
    secretKey: SecretKey(kek),
    nonce: nonce,
    aad: kdf.aadFor(wrapperId),
  );
  final wrapped = Uint8List(nonce.length + masterKey.length + 16);
  wrapped.setAll(0, nonce);
  final cipher = box.cipherText;
  wrapped.setAll(nonce.length, cipher);
  final tag = box.mac.bytes;
  wrapped.setAll(nonce.length + cipher.length, tag);
  return ColdKeyWrapper(id: wrapperId, kdf: kdf, wrappedKey: wrapped);
}

/// Разобрать обёртку -> MK. Неверный секрет/подменённые байты -
/// [ColdKeyUnlockException].
Future<Uint8List> unwrapMasterKey(ColdKeyWrapper wrapper, String secret) async {
  final wrapped = wrapper.wrappedKey;
  if (wrapped.length < 12 + 16 + 4) {
    throw ColdKeyUnlockException('wrapper-damaged', 'обёртка повреждена');
  }
  final kek = await wrapper.kdf.deriveKek(secret);
  final nonce = wrapped.sublist(0, 12);
  final cipher = wrapped.sublist(12, wrapped.length - 16);
  final tag = wrapped.sublist(wrapped.length - 16);
  try {
    final aead = AesGcm.with256bits();
    final clear = await aead.decrypt(
      SecretBox(
        cipher,
        nonce: nonce,
        mac: Mac(tag),
      ),
      secretKey: SecretKey(kek),
      aad: wrapper.kdf.aadFor(wrapper.id),
    );
    return Uint8List.fromList(clear);
  } on SecretBoxAuthenticationError {
    throw ColdKeyUnlockException('bad-passphrase', 'неверная фраза');
  }
}

/// Детерминированный nonce блока (D6): HMAC-SHA256(nonceKey, kindByte ‖
/// plaintextHash)[0..12]. Одинаковый plaintext -> одинаковый шифротекст ->
/// одинаковый хэш: неизменные корзины при компакции не перезаливаются.
Uint8List nonceForBlock(
    Uint8List nonceKey, int kindByte, Uint8List plaintextHash) {
  final mac = hmac_sha256
      .by(nonceKey)
      .convert([kindByte, ...plaintextHash])
      .bytes
      .sublist(0, 12);
  return Uint8List.fromList(mac);
}

// # Recovery key (D11): 256 бит, Crockford base32, 13 групп по 4 знака.

const _crockfordAlphabet = '0123456789ABCDEFGHJKMNPQRSTVWXYZ';

/// Сгенерировать recovery key: 256 бит, строка вида
/// `ABCD-EFGH-…` (13 групп по 4, Crockford).
String generateRecoveryKey() {
  final bytes = generateMasterKey();
  return encodeRecoveryKey(bytes);
}

/// Crockford-кодирование 32 байт (52 знака, 13 групп по 4).
String encodeRecoveryKey(List<int> bytes) {
  assert(bytes.length == 32);
  var bits = 0;
  var value = 0;
  final chars = <String>[];
  for (final byte in bytes) {
    value = (value << 8) | (byte & 0xff);
    bits += 8;
    while (bits >= 5) {
      chars.add(_crockfordAlphabet[(value >> (bits - 5)) & 0x1f]);
      bits -= 5;
    }
  }
  if (bits > 0) {
    chars.add(_crockfordAlphabet[(value << (5 - bits)) & 0x1f]);
  }
  final s = chars.sublist(0, 52).join();
  return [for (var i = 0; i < 13; i++) s.substring(i * 4, i * 4 + 4)].join('-');
}

/// Разобрать recovery key (Crockford: 0/O -> 0, 1/I/L -> 1; разделители и
/// пробелы игнорируются) -> 32 байта, или null.
Uint8List? parseRecoveryKey(String input) {
  final cleaned = input.toUpperCase().replaceAll(RegExp(r'[\s\-_]'), '');
  var normalized = cleaned.replaceAll('O', '0').replaceAll('I', '1').replaceAll('L', '1');
  if (normalized.length != 52) return null;
  var bytes = Uint8List(32);
  var byteIndex = 0;
  var bits = 0;
  var value = 0;
  for (final char in normalized.split('')) {
    final digit = _crockfordAlphabet.indexOf(char);
    if (digit < 0) return null;
    value = (value << 5) | digit;
    bits += 5;
    if (bits >= 8 && byteIndex < 32) {
      bytes[byteIndex++] = (value >> (bits - 8)) & 0xff;
      bits -= 8;
    }
  }
  if (byteIndex != 32) return null;
  return bytes;
}
