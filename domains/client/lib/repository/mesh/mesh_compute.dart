/// Чистые вычисления слоя mesh (шаг 51, PR 2 — харденинг): идентичность
/// (публичные ключи и сиды), криптография рукопожатия и сессии, разбор тел
/// кадров, метки маяка.
///
/// Все функции принимают и возвращают байты и JSON-совместимые значения —
/// пригодны для исполнения в CPU-воркере (отдельный изолят,
/// mesh_worker_io.dart) и локально (web/fallback, mesh_worker_stub.dart).
/// Файл не импортирует dart:isolate и flutter (D11 — будущий вынос слоя).
library;

import 'dart:convert';
import 'dart:typed_data';

import 'package:cryptography/cryptography.dart';

import 'mesh_protocol.dart';

// ---------------------------------------------------------------------------
// Алгоритмы и примитивы
// ---------------------------------------------------------------------------

final X25519 _x25519 = X25519();
final Ed25519 _ed25519 = Ed25519();
// factory Chacha20.poly1305Aead() — AEAD-конфигурация ChaCha20
// (_AEAD_CHACHA20_POLY1305_, RFC 7539).
final Chacha20 _aead = Chacha20.poly1305Aead();
final Hkdf _hkdfKeys = Hkdf(hmac: Hmac.sha256(), outputLength: 96);
final Hkdf _hkdf32 = Hkdf(hmac: Hmac.sha256(), outputLength: 32);
final Hmac _hmac = Hmac.sha256();

const String _hsInfo = 'kinnee-mesh-hs-v1';
const String _keyInfo = 'kinnee-mesh-keys-v1';
const String _beaconKeyInfo = 'kinnee-mesh-beacon-key-v1';
const String _beaconLabelInfo = 'kinnee-mesh-beacon-label-v1';

/// Синхронный sha256 (через чистую Dart-реализацию пакета, D12).
Uint8List meshSha256(List<int> data) =>
    Uint8List.fromList(Sha256().toSync().hashSync(data).bytes);

Uint8List meshU32be(int value) {
  final out = Uint8List(4);
  ByteData.view(out.buffer).setUint32(0, value, Endian.big);
  return out;
}

Uint8List meshU64be(int value) {
  final out = Uint8List(8);
  ByteData.view(out.buffer).setUint64(0, value, Endian.big);
  return out;
}

/// Нонc сессии: 12 байт, счётчик направления в старших 8 байтах.
Uint8List meshSessionNonce(int seq) {
  final n = Uint8List(12);
  ByteData.view(n.buffer).setUint64(4, seq, Endian.big);
  return n;
}

/// Константное сравнение (длины и байты) — против timing-утечек.
bool meshConstEq(List<int> a, List<int> b) {
  if (a.length != b.length) return false;
  var diff = 0;
  for (var i = 0; i < a.length; i++) {
    diff |= a[i] ^ b[i];
  }
  return diff == 0;
}

// ---------------------------------------------------------------------------
// Идентичность (только ключи; доверие — в mesh_storage.dart, раздел 10)
// ---------------------------------------------------------------------------

/// Публичная идентичность устройства: ключ Ed25519 (подпись транскрипта),
/// статический X25519 (DH) и отпечаток.
class MeshIdentityPublic {
  final Uint8List ed25519;
  final Uint8List x25519;

  const MeshIdentityPublic({required this.ed25519, required this.x25519});

  /// Полный отпечаток: sha256(ed25519 || x25519) hex, 64 символа.
  String get fingerprint => meshFingerprint(ed25519, x25519);

  /// Короткий стабильный идентификатор устройства (32 hex-символа).
  /// Свой идентификатор mesh, не deviceId пушей (Н3).
  String get deviceId => fingerprint.substring(0, 32);

  Map<String, String> toB64() =>
      {'ed': base64Encode(ed25519), 'x': base64Encode(x25519)};

  static MeshIdentityPublic fromB64(Map<String, dynamic> json) {
    final ed = json['ed'];
    final x = json['x'];
    if (ed is! String || x is! String) {
      throw const FormatException('identity keys missing');
    }
    final edBytes = base64Decode(ed);
    final xBytes = base64Decode(x);
    // Ключи Ed25519 и X25519 — ровно 32 байта; обрезанный/подменённый
    // ключ из чужого QR не должен доходить до рукопожатия (ревью №2).
    if (edBytes.length != 32 || xBytes.length != 32) {
      throw const FormatException('identity keys must be 32 bytes');
    }
    return MeshIdentityPublic(
        ed25519: Uint8List.fromList(edBytes),
        x25519: Uint8List.fromList(xBytes));
  }
}

/// Отпечаток идентичности: sha256 над конкатенацией открытых ключей.
String meshFingerprint(List<int> ed25519, List<int> x25519) {
  final h = meshSha256([...ed25519, ...x25519]);
  return h.map((b) => b.toRadixString(16).padLeft(2, '0')).join();
}

/// Сиды идентичности для хранения (D6: per-user секреты; физическое
/// хранение — per-user стор ключей, PR 2).
class MeshIdentitySeeds {
  final Uint8List ed25519Seed; // 32 байта
  final Uint8List x25519Seed; // 32 байта

  const MeshIdentitySeeds({
    required this.ed25519Seed,
    required this.x25519Seed,
  });
}

// ---------------------------------------------------------------------------
// Рукопожатие (схема Noise): подпись транскрипта, DH, HKDF — целиком в
// чистых функциях с байтовыми входами/выходами (исполнение в изоляте).
// ---------------------------------------------------------------------------

/// Ошибка рукопожатия: timeout / bad-frame / bad-signature / bad-version /
/// rejected.
class MeshHandshakeException implements Exception {
  final String code;
  final String message;
  const MeshHandshakeException(this.code, [this.message = '']);
  @override
  String toString() => 'MeshHandshakeException($code) $message';
}

/// Код рукопожатия «таймаут» — совпадает с кодом D3 `timeout`.
const String kHandshakeTimeoutCode = 'timeout';

/// Код рукопожатия «пир не допущен»: канал закрывается молча, исключение
/// видно только отвечающей стороне.
const String kHandshakeRejectedCode = 'rejected';

Uint8List _transcript1({
  required List<int> eph1,
  required List<int> ed1,
  required List<int> x1,
}) =>
    meshSha256([
      ...utf8.encode(_hsInfo),
      ...meshU32be(kMeshProtocolVersion),
      ...eph1,
      ...ed1,
      ...x1,
    ]);

Uint8List _transcript2({
  required List<int> eph1,
  required List<int> ed1,
  required List<int> x1,
  required List<int> eph2,
  required List<int> ed2,
  required List<int> x2,
}) =>
    meshSha256([
      ...utf8.encode(_hsInfo),
      ...meshU32be(kMeshProtocolVersion),
      ...eph1,
      ...ed1,
      ...x1,
      ...eph2,
      ...ed2,
      ...x2,
    ]);

/// Результат первого круга инициирующей стороны: эфемерная пара (публичный
/// ключ и СИД — он нужен второму кругу), подпись транскрипта и свои
/// статические публичные ключи.
class MeshHsRound1 {
  final Uint8List ephPub;
  final Uint8List sig;
  final Uint8List ephSeed;
  final Uint8List edPub;
  final Uint8List xPub;

  const MeshHsRound1({
    required this.ephPub,
    required this.sig,
    required this.ephSeed,
    required this.edPub,
    required this.xPub,
  });
}

/// Ключи сессии: направление отправки/приёма для ЭТОЙ роли и sessionId
/// (он же AAD конвертов и источник попарного ключа маяка).
class MeshHsKeys {
  final Uint8List sendKey;
  final Uint8List recvKey;
  final Uint8List sessionId;

  const MeshHsKeys({
    required this.sendKey,
    required this.recvKey,
    required this.sessionId,
  });
}

/// Результат вычисления отвечающей стороны: поля hs2 и ключи сессии.
class MeshHsResponderOut {
  final Uint8List ephPub;
  final Uint8List sig;
  final MeshHsKeys keys;

  const MeshHsResponderOut({
    required this.ephPub,
    required this.sig,
    required this.keys,
  });
}

/// Первый круг инициирующей стороны: эфемерный X25519, публичные ключи из
/// сидов, подпись транскрипта 1.
Future<MeshHsRound1> meshComputeHsRound1(MeshIdentitySeeds seeds) async {
  final ed = await _ed25519.newKeyPairFromSeed(seeds.ed25519Seed);
  final x = await _x25519.newKeyPairFromSeed(seeds.x25519Seed);
  final edPub = Uint8List.fromList((await ed.extractPublicKey()).bytes);
  final xPub = Uint8List.fromList((await x.extractPublicKey()).bytes);
  final eph = await _x25519.newKeyPair();
  final ephSeed = Uint8List.fromList(await eph.extractPrivateKeyBytes());
  final ephPub = Uint8List.fromList((await eph.extractPublicKey()).bytes);
  final t1 = _transcript1(eph1: ephPub, ed1: edPub, x1: xPub);
  final sig = await _sign(ed, t1);
  return MeshHsRound1(
      ephPub: ephPub, sig: sig, ephSeed: ephSeed, edPub: edPub, xPub: xPub);
}

/// Финал инициирующей стороны: проверка подписи hs2 и вывод ключей.
/// Поддельный транскрипт — [MeshHandshakeException] `bad-signature`.
Future<MeshHsKeys> meshComputeHsFinish({
  required MeshIdentitySeeds seeds,
  required Uint8List ephSeed,
  required Uint8List ephPub,
  required Uint8List edPub,
  required Uint8List xPub,
  required Uint8List peerEph,
  required Uint8List peerEd,
  required Uint8List peerX,
  required Uint8List peerSig,
}) async {
  final eph = await _x25519.newKeyPairFromSeed(ephSeed);
  final t2 = _transcript2(
    eph1: ephPub,
    ed1: edPub,
    x1: xPub,
    eph2: peerEph,
    ed2: peerEd,
    x2: peerX,
  );
  if (!await _verify(t2, peerSig, peerEd)) {
    throw const MeshHandshakeException('bad-signature');
  }
  final x = await _x25519.newKeyPairFromSeed(seeds.x25519Seed);
  return _deriveKeys(
    initiator: true,
    eph: eph,
    x: x,
    transcript2: t2,
    peerEph: peerEph,
    peerX: peerX,
  );
}

/// Вычисление отвечающей стороны целиком: проверка подписи hs1, эфемерная
/// пара, подпись транскрипта 2, вывод ключей. До этого места допускают
/// только знакомых/сопрягающихся (acceptPeer — mesh_secure.dart).
Future<MeshHsResponderOut> meshComputeHsResponder({
  required MeshIdentitySeeds seeds,
  required Uint8List peerEph,
  required Uint8List peerEd,
  required Uint8List peerX,
  required Uint8List peerSig,
}) async {
  final t1 = _transcript1(eph1: peerEph, ed1: peerEd, x1: peerX);
  if (!await _verify(t1, peerSig, peerEd)) {
    throw const MeshHandshakeException('bad-signature');
  }
  final ed = await _ed25519.newKeyPairFromSeed(seeds.ed25519Seed);
  final x = await _x25519.newKeyPairFromSeed(seeds.x25519Seed);
  final edPub = Uint8List.fromList((await ed.extractPublicKey()).bytes);
  final xPub = Uint8List.fromList((await x.extractPublicKey()).bytes);
  final eph = await _x25519.newKeyPair();
  final ephPub = Uint8List.fromList((await eph.extractPublicKey()).bytes);
  final t2 = _transcript2(
    eph1: peerEph,
    ed1: peerEd,
    x1: peerX,
    eph2: ephPub,
    ed2: edPub,
    x2: xPub,
  );
  final sig2 = await _sign(ed, t2);
  final keys = await _deriveKeys(
    initiator: false,
    eph: eph,
    x: x,
    transcript2: t2,
    peerEph: peerEph,
    peerX: peerX,
  );
  return MeshHsResponderOut(ephPub: ephPub, sig: sig2, keys: keys);
}

/// Noise-XX: ikm = DH(ie,re) || DH(is,re) || DH(ie,rs) — порядок
/// конкатенации одинаков на обеих сторонах. Роли считаются каждый со
/// своими приватными ключами, но вкладывают в позиции ОДНИ И ТЕ ЖЕ
/// DH-пары (ранее у отвечающей стороны позиции 2/3 были переставлены —
/// стороны выводили разные ключи). Соль HKDF — [transcript2] в ФИКСИРОВАННЫХ
/// ролях: eph1/ed1/x1 — ключи ИНИЦИАТОРА, eph2/ed2/x2 — отвечающего (обе
/// стороны считают его одинаково; перестановка «мой/чужой» у отвечающего
/// давала зеркальную соль и разные ключи — поймано debug-тестом бисекта).
Future<MeshHsKeys> _deriveKeys({
  required bool initiator,
  required SimpleKeyPair eph,
  required SimpleKeyPair x,
  required Uint8List transcript2,
  required List<int> peerEph,
  required List<int> peerX,
}) async {
  final dhE = await _dh(eph, peerEph); // ie×re — симметрично
  final dhIS = initiator // is×re
      ? await _dh(x, peerEph)
      : await _dh(eph, peerX); // re×is == is×re
  final dhIE = initiator // ie×rs
      ? await _dh(eph, peerX)
      : await _dh(x, peerEph); // rs×ie == ie×rs
  final okm = await _hkdfKeys.deriveKey(
    secretKey: SecretKey([...dhE, ...dhIS, ...dhIE]),
    nonce: transcript2,
    info: utf8.encode(_keyInfo),
  );
  final okmBytes = Uint8List.fromList(await okm.extractBytes());
  if (okmBytes.length < 96) {
    throw const MeshHandshakeException('bad-frame');
  }
  final kInit = Uint8List.sublistView(okmBytes, 0, 32);
  final kResp = Uint8List.sublistView(okmBytes, 32, 64);
  final sessionId = Uint8List.sublistView(okmBytes, 64, 96);
  return MeshHsKeys(
    sendKey: initiator ? kInit : kResp,
    recvKey: initiator ? kResp : kInit,
    sessionId: sessionId,
  );
}

Future<Uint8List> _sign(SimpleKeyPair ed, List<int> message) async {
  final sig = await _ed25519.sign(message, keyPair: ed);
  return Uint8List.fromList(sig.bytes);
}

Future<bool> _verify(List<int> message, List<int> signature, List<int> edKey) async {
  try {
    return await _ed25519.verify(
      message,
      signature: Signature(
        signature,
        publicKey: SimplePublicKey(edKey, type: KeyPairType.ed25519),
      ),
    );
  } on Object {
    return false;
  }
}

Future<Uint8List> _dh(SimpleKeyPair mine, List<int> theirX) async {
  final shared = await _x25519.sharedSecretKey(
    keyPair: mine,
    remotePublicKey: SimplePublicKey(theirX, type: KeyPairType.x25519),
  );
  return Uint8List.fromList(await shared.extractBytes());
}

// ---------------------------------------------------------------------------
// Шифрованная сессия: seal/open конверта. AAD = sessionId (привязка кадра
// к сессии; ревью PR 1). Повтор/перестановка/подмена нонсов — фатально.
// ---------------------------------------------------------------------------

/// Шифрует прикладной кадр и возвращает ПОЛНЫЙ внешний кадр (с префиксом
/// длины) — готовые к sendRaw байты.
Future<Uint8List> meshComputeSeal({
  required Uint8List key,
  required int seq,
  required List<int> aad,
  required String type,
  required int version,
  required Map<String, dynamic> fields,
}) async {
  final inner = MeshFrameCodec.encodeBody(MeshFrame(type, version, fields));
  final nonce = meshSessionNonce(seq);
  final sealed = await _aead.encrypt(
    inner,
    secretKey: SecretKey(key),
    nonce: nonce,
    aad: aad,
  );
  final outer = MeshFrame(kFrameEncrypted, kMeshProtocolVersion, {
    'n': base64Encode(nonce),
    'c': base64Encode(sealed.cipherText),
    'm': base64Encode(sealed.mac.bytes),
  });
  return MeshFrameCodec.encode(outer);
}

/// Расшифровывает внешний конверт и возвращает JSON-map внутреннего кадра.
/// Любое нарушение (форма, нонс, MAC, разбор тела) — [MeshSessionFault].
Future<Map<String, dynamic>> meshComputeOpen({
  required Uint8List key,
  required int recvSeq,
  required List<int> aad,
  required Map<String, dynamic> fields,
}) async {
  final n = fields['n'];
  final c = fields['c'];
  final m = fields['m'];
  if (n is! String || c is! String || m is! String) {
    throw const MeshSessionFault('bad enc frame');
  }
  final Uint8List nonce;
  final Uint8List cipher;
  final Uint8List mac;
  try {
    nonce = Uint8List.fromList(base64Decode(n));
    cipher = Uint8List.fromList(base64Decode(c));
    mac = Uint8List.fromList(base64Decode(m));
  } on FormatException {
    throw const MeshSessionFault('bad enc encoding');
  }
  if (nonce.length != 12) {
    throw const MeshSessionFault('bad nonce');
  }
  if (!meshConstEq(nonce, meshSessionNonce(recvSeq))) {
    throw const MeshSessionFault('nonce out of order (replay/reorder)');
  }
  List<int> inner;
  try {
    inner = await _aead.decrypt(
      SecretBox(cipher, nonce: nonce, mac: Mac(mac)),
      secretKey: SecretKey(key),
      aad: aad,
    );
  } on SecretBoxAuthenticationError {
    throw const MeshSessionFault('authentication failed');
  } on Object catch (e) {
    throw MeshSessionFault('open failed: $e');
  }
  try {
    return MeshFrameCodec.decodeBodyJson(inner);
  } on MeshFrameFormatException catch (e) {
    throw MeshSessionFault('bad inner frame: ${e.message}');
  }
}

/// Разбор тела кадра (jsonDecode до 4 МиБ) — самая тяжёлая часть приёма,
/// исполняется в воркере.
Future<Map<String, dynamic>> meshComputeDecodeBody(List<int> body) async =>
    MeshFrameCodec.decodeBodyJson(body);

/// Авария сессии: подмена, повтор нонса, кривой кадр. Сессия закрывается.
class MeshSessionFault implements Exception {
  final String reason;
  const MeshSessionFault(this.reason);
  @override
  String toString() => 'MeshSessionFault($reason)';
}

// ---------------------------------------------------------------------------
// Маяк (D7): непрозрачная ротируемая метка = HMAC попарного ключа и
// 10-минутного интервала. Личность в маяке не раскрывается.
// ---------------------------------------------------------------------------

/// Длина интервала маяка — 10 минут.
const Duration kMeshBeaconInterval = Duration(minutes: 10);

/// Попарный ключ маяка из сессии рукопожатия (оба пира выводят одинаково).
Future<Uint8List> meshBeaconKey(Uint8List sessionId) async {
  final key = await _hkdf32.deriveKey(
    secretKey: SecretKey(sessionId),
    info: utf8.encode(_beaconKeyInfo),
  );
  return Uint8List.fromList(await key.extractBytes());
}

/// Текущий индекс интервала маяка.
int meshBeaconIntervalIndex(int epochMillis) =>
    epochMillis ~/ kMeshBeaconInterval.inMilliseconds;

/// Метка маяка: HMAC-SHA256(beaconKey, info || u64(interval))[:16], b64.
Future<String> meshBeaconLabel(Uint8List beaconKey, int intervalIndex) async {
  final mac = await _hmac.calculateMac(
    [...utf8.encode(_beaconLabelInfo), ...meshU64be(intervalIndex)],
    secretKey: SecretKey(beaconKey),
  );
  final bytes = Uint8List.fromList(mac.bytes.sublist(0, 16));
  return base64Encode(bytes);
}

/// Метка на текущий интервал.
Future<String> meshBeaconLabelNow(Uint8List beaconKey, DateTime now) =>
    meshBeaconLabel(
        beaconKey, meshBeaconIntervalIndex(now.millisecondsSinceEpoch));
