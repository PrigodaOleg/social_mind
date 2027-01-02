// RFC #211, D5/D6: формат блока KCB1 - шифрование до адресации. Имя блока
// = hex(SHA-256(файла целиком)); читатель ВСЕГДА сверяет хэш имени с
// содержимым до расшифровки (I3). AAD = заголовок [0..56) - подмена блока
// kind'ом не проходит; formatVersion > kColdFormatVersion - fail-closed.
library;

import 'dart:math';
import 'dart:typed_data';

import 'package:archive/archive.dart';
import 'package:cryptography/cryptography.dart';
import 'package:hashlib/hashlib.dart';

import 'cold_keys.dart' show kColdFormatVersion, nonceForBlock;

// # Заголовок (D5):
// 0-4 magic «KCB1», 4 formatVersion, 5 kind, 6 flags (bit0 = zlib),
// 7 резерв, 8 plaintextLength (uint32 LE, до сжатия), 12 plaintextHash
// SHA-256(plaintext) (32), 44 nonce (12) - итого 56, дальше ciphertext+tag.
const kColdHeaderLength = 56;
const kColdMagic = 'KCB1';
const kColdFlagZlib = 0x01;

// # Kinds (D5): 5 images - v1.1, 6 relay - этап 2 (R17: не создаются).
const kColdKindSnapshotBucket = 1;
const kColdKindDelta = 2;
const kColdKindPending = 3;
const kColdKindManifest = 4;

/// Ошибка формата/целостности: коды `format-too-new`, `bad-header`,
/// `hash-mismatch`, `auth-fail` (маппинг на ARB - в UI, не здесь).
class ColdFormatException implements Exception {
  final String code;
  final String message;
  ColdFormatException(this.code, [this.message = '']);

  @override
  String toString() => 'ColdFormatException($code) $message';
}

Uint8List _header({
  required int kind,
  required int flags,
  required int plaintextLength,
  required Uint8List plaintextHash,
  required Uint8List nonce,
}) {
  assert(plaintextHash.length == 32);
  assert(nonce.length == 12);
  final header = Uint8List(kColdHeaderLength);
  final magic = _magicBytes();
  header.setAll(0, magic);
  header[4] = kColdFormatVersion;
  header[5] = kind;
  header[6] = flags;
  header[7] = 0; // резерв
  final length = ByteData(4)..setUint32(0, plaintextLength, Endian.little);
  header.setAll(8, length.buffer.asUint8List());
  header.setAll(12, plaintextHash);
  header.setAll(44, nonce);
  return header;
}

Uint8List _magicBytes() => Uint8List.fromList(kColdMagic.codeUnits);

/// Запечатать блок: zlib (по умолчанию) -> AES-256-GCM(dataKey, nonce).
/// Nonce: детерминированный по plaintext (неизменные корзины при компакции
/// не перезаливаются, D6) либо случайный [nonceOverride] (манифест - файл
/// уникален по содержимому `seq`).
Future<Uint8List> sealColdBlock({
  required int kind,
  required List<int> plaintext,
  required Uint8List dataKey,
  required Uint8List nonceKey,
  bool compress = true,
  List<int>? nonceOverride,
}) async {
  if (nonceOverride != null) {
    assert(kind == kColdKindManifest, 'случайный nonce - только манифест (D6)');
  }
  final plaintextHash =
      Uint8List.fromList(sha256.convert(plaintext).bytes);
  List<int> payload = plaintext;
  var flags = 0;
  if (compress && plaintext.isNotEmpty) {
    payload = ZLibEncoder().encode(plaintext);
    flags |= kColdFlagZlib;
  }
  final nonce = nonceOverride != null
      ? Uint8List.fromList(nonceOverride)
      : nonceForBlock(nonceKey, kind, plaintextHash);
  final header = _header(
    kind: kind,
    flags: flags,
    plaintextLength: plaintext.length,
    plaintextHash: plaintextHash,
    nonce: nonce,
  );
  final aead = AesGcm.with256bits();
  final box = await aead.encrypt(
    payload,
    secretKey: SecretKey(dataKey),
    nonce: nonce,
    aad: header,
  );
  final blob = Uint8List(kColdHeaderLength + box.cipherText.length + 16);
  blob.setAll(0, header);
  blob.setAll(kColdHeaderLength, box.cipherText);
  blob.setAll(
      kColdHeaderLength + box.cipherText.length, box.mac.bytes);
  return blob;
}

/// Имя блока = hex SHA-256(заголовок ‖ ciphertext ‖ tag) - путь
/// `cas/ab/<hash>.blob` ([ColdCloudLayout.casPath]).
String coldBlobName(List<int> blob) => sha256.convert(blob).hex();

/// Сверка хэша имени с содержимым ДО расшифровки (I3). Расхождение -
/// [ColdFormatException] `hash-mismatch`: блок отсутствует, пересобирается
/// из Isar.
void verifyColdBlockName(List<int> blob, String nameHex) {
  final actual = coldBlobName(blob);
  if (actual != nameHex.toLowerCase()) {
    throw ColdFormatException('hash-mismatch',
        'block hash mismatch: expected $nameHex, got $actual');
  }
}

/// Открыть блок: сверить заголовок, расшифровать (AAD = заголовок),
/// при флаге zlib - распаковать, сверить plaintextHash и plaintextLength.
Future<Uint8List> openColdBlock(
  Uint8List blob, {
  required Uint8List dataKey,
}) async {
  if (blob.length <= kColdHeaderLength + 16) {
    throw ColdFormatException('bad-header', 'block too short');
  }
  final header = blob.sublist(0, kColdHeaderLength);
  if (String.fromCharCodes(header.sublist(0, 4)) != kColdMagic) {
    throw ColdFormatException('bad-header', 'magic mismatch');
  }
  final version = header[4];
  if (version > kColdFormatVersion) {
    // Fail-closed, как замок схемы: «нужна новая версия приложения»,
    // копия не трогается.
    throw ColdFormatException('format-too-new', 'version $version');
  }
  final kind = header[5];
  if (kind < 1 || kind > 4) {
    throw ColdFormatException('bad-header', 'kind $kind');
  }
  final flags = header[6];
  final plaintextLength =
      ByteData.sublistView(header).getUint32(8, Endian.little);
  final plaintextHash = header.sublist(12, 44);
  final nonce = header.sublist(44, 56);
  final aead = AesGcm.with256bits();
  List<int> payload;
  try {
    payload = await aead.decrypt(
      SecretBox(
        blob.sublist(kColdHeaderLength, blob.length - 16),
        nonce: nonce,
        mac: Mac(blob.sublist(blob.length - 16)),
      ),
      secretKey: SecretKey(dataKey),
      aad: header,
    );
    payload = Uint8List.fromList(payload);
  } on SecretBoxAuthenticationError {
    throw ColdFormatException('auth-fail', 'tag mismatch');
  }
  if ((flags & kColdFlagZlib) != 0) {
    payload = ZLibDecoder().decodeBytes(payload);
  }
  final actualHash = sha256.convert(payload).bytes;
  if (!_eq(actualHash, plaintextHash)) {
    throw ColdFormatException('hash-mismatch', 'plaintext hash mismatch');
  }
  if (plaintextLength != payload.length) {
    throw ColdFormatException('hash-mismatch', 'plaintext length mismatch');
  }
  return Uint8List.fromList(payload);
}

bool _eq(List<int> a, List<int> b) {
  if (a.length != b.length) return false;
  for (var i = 0; i < a.length; i++) {
    if (a[i] != b[i]) return false;
  }
  return true;
}

/// Случайный nonce манифеста (D6: файл уникален по содержимому seq).
Uint8List randomManifestNonce() => randomBytes(12);

/// Случайные байты из криптостойкого источника.
Uint8List randomBytes(int length) {
  final random = Random.secure();
  return Uint8List.fromList(
      List<int>.generate(length, (_) => random.nextInt(256)));
}
