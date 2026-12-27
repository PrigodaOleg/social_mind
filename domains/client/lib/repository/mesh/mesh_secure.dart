/// Криптография MeshStorage (шаг 51, D6/D12): идентичность устройства,
/// рукопожатие по схеме Noise, шифрованная сессия, метка маяка.
///
/// В файле ТОЛЬКО идентичность (ключи) и сессионная криптография. Доверие
/// (список сопряжённых, политики допуска) живёт в mesh_storage.dart —
/// сущности разные, для будущего публичного контура (раздел 10 дизайна).
/// Слой не импортирует ни репозиторий, ни его типы данных (D11).
library;

import 'dart:async';
import 'dart:convert';
import 'dart:typed_data';

import 'package:cryptography/cryptography.dart';

import 'mesh_link.dart';
import 'mesh_protocol.dart';

export 'mesh_protocol.dart' show meshLog;

const String _hsInfo = 'kinnee-mesh-hs-v1';
const String _keyInfo = 'kinnee-mesh-keys-v1';
const String _beaconKeyInfo = 'kinnee-mesh-beacon-key-v1';
const String _beaconLabelInfo = 'kinnee-mesh-beacon-label-v1';

/// AAD всех шифроконвертов сессии (привязка кадра к сессии).
const String kMeshAadInfo = 'kinnee-mesh-aad-v1';

final X25519 _x25519 = X25519();
final Ed25519 _ed25519 = Ed25519();
// factory Chacha20.poly1305Aead() — AEAD-конфигурация ChaCha20
// (_AEAD_CHACHA20_POLY1305_, RFC 7539).
final Chacha20 _aead = Chacha20.poly1305Aead();
final Hkdf _hkdfKeys = Hkdf(hmac: Hmac.sha256(), outputLength: 96);
final Hkdf _hkdf32 = Hkdf(hmac: Hmac.sha256(), outputLength: 32);
final Hmac _hmac = Hmac.sha256();

/// Синхронный sha256 (через чистую Dart-реализацию пакета, D12).
Uint8List _sha256(List<int> data) =>
    Uint8List.fromList(Sha256().toSync().hashSync(data).bytes);

Uint8List _u32be(int value) {
  final out = Uint8List(4);
  ByteData.view(out.buffer).setUint32(0, value, Endian.big);
  return out;
}

Uint8List _u64be(int value) {
  final out = Uint8List(8);
  ByteData.view(out.buffer).setUint64(0, value, Endian.big);
  return out;
}

/// Нелетальный лог слоя mesh: см. mesh_protocol.dart (meshLog).

bool _constEq(List<int> a, List<int> b) {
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
  final h = _sha256([...ed25519, ...x25519]);
  return h.map((b) => b.toRadixString(16).padLeft(2, '0')).join();
}

/// Сиды идентичности для хранения (D6: per-user секреты — схема Isar
/// не меняется; физическое хранение — ключ-стор, интегрируется в PR 2).
class MeshIdentitySeeds {
  final Uint8List ed25519Seed; // 32 байта
  final Uint8List x25519Seed; // 32 байта

  const MeshIdentitySeeds({
    required this.ed25519Seed,
    required this.x25519Seed,
  });
}

/// Идентичность устройства: пара Ed25519 + пара X25519 (D6).
class MeshIdentity {
  final SimpleKeyPair ed25519;
  final SimpleKeyPair x25519;

  const MeshIdentity._({required this.ed25519, required this.x25519});

  static Future<MeshIdentity> generate() async {
    return MeshIdentity._(
      ed25519: await _ed25519.newKeyPair(),
      x25519: await _x25519.newKeyPair(),
    );
  }

  /// Восстановление из сохраненных сидов (детерминированные пары ключей).
  static Future<MeshIdentity> fromSeeds(MeshIdentitySeeds seeds) async {
    return MeshIdentity._(
      ed25519: await _ed25519.newKeyPairFromSeed(seeds.ed25519Seed),
      x25519: await _x25519.newKeyPairFromSeed(seeds.x25519Seed),
    );
  }

  Future<MeshIdentityPublic> get publicKey async {
    final ed = await ed25519.extractPublicKey();
    final x = await x25519.extractPublicKey();
    return MeshIdentityPublic(
        ed25519: Uint8List.fromList(ed.bytes),
        x25519: Uint8List.fromList(x.bytes));
  }

  Future<MeshIdentitySeeds> get seeds async {
    return MeshIdentitySeeds(
      ed25519Seed: Uint8List.fromList(await ed25519.extractPrivateKeyBytes()),
      x25519Seed: Uint8List.fromList(await x25519.extractPrivateKeyBytes()),
    );
  }

  Future<Uint8List> _sign(List<int> message) async {
    final sig = await _ed25519.sign(message, keyPair: ed25519);
    return Uint8List.fromList(sig.bytes);
  }

  Future<bool> verifyBy(
      List<int> message, List<int> signature, List<int> edKey) async {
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
}

// ---------------------------------------------------------------------------
// Сырой канал кадров над линком (plaintext): им пользуется рукопожатие,
// затем его подхватывает сессия.
// ---------------------------------------------------------------------------

/// Буферизованный поток: события, пришедшие до первой подписки, не
/// теряются (error-кадр пира может приехать раньше, чем получатель начнёт
/// слушать). После close подписки получают буфер, затем done.
class _BufferedStream<T> {
  final StreamController<T> _ctl = StreamController<T>.broadcast();
  final List<T> _early = <T>[];
  final List<(Object, StackTrace)> _earlyErrors = <(Object, StackTrace)>[];
  int _listeners = 0;
  bool _done = false;

  Stream<T> get stream {
    late StreamController<T> out;
    StreamSubscription<T>? up;
    out = StreamController<T>(
      onListen: () {
        _listeners++;
        for (final value in List<T>.of(_early)) {
          out.add(value);
        }
        _early.clear();
        for (final (error, st) in List.of(_earlyErrors)) {
          out.addError(error, st);
        }
        _earlyErrors.clear();
        if (_done) {
          out.close();
          return;
        }
        up = _ctl.stream.listen(out.add, onError: out.addError, onDone: out.close);
      },
      onCancel: () {
        _listeners--;
        return up?.cancel();
      },
    );
    return out.stream;
  }

  void add(T value) {
    if (_done) return;
    if (_listeners > 0) {
      _ctl.add(value);
    } else {
      _early.add(value);
    }
  }

  void addError(Object error, StackTrace stackTrace) {
    if (_done) return;
    if (_listeners > 0) {
      _ctl.addError(error, stackTrace);
    } else {
      _earlyErrors.add((error, stackTrace));
    }
  }

  Future<void> close() async {
    if (_done) return;
    _done = true;
    await _ctl.close();
  }
}

/// Кадровый канал поверх [MeshLinkConnection]: кодирование с префиксом
/// длины, инкрементальный разбор потока. Кадр с длиной больше лимита —
/// фатальная ошибка канала ([MeshFrameOverflowException] как ошибка потока).
class MeshRawChannel {
  final MeshLinkConnection connection;
  final MeshFrameReader _reader = MeshFrameReader();
  final _BufferedStream<MeshFrame> _frames = _BufferedStream<MeshFrame>();
  bool _closed = false;
  StreamSubscription<List<int>>? _sub;

  MeshRawChannel(this.connection) {
    _sub = connection.bytes.listen(
      (bytes) {
        if (_closed) return;
        try {
          final frames = _reader.add(bytes);
          for (final f in frames) {
            _frames.add(f);
          }
        } on MeshFrameFormatException catch (e, st) {
          meshLog('mesh channel frame error', e);
          _reader.broken = true;
          _frames.addError(e, st);
        }
      },
      onDone: () {
        unawaited(_frames.close());
      },
      onError: (Object e) {
        meshLog('mesh channel link error', e);
        _frames.addError(e, StackTrace.current);
      },
      cancelOnError: false,
    );
  }

  /// Поток сырых кадров (шифрованные и plaintext). Пока слушателя нет,
  /// кадры буферизуются: hello и error после рукопожатия не теряются.
  Stream<MeshFrame> get frames => _frames.stream;

  Future<MeshFrame> readRawFrame([Duration? timeout]) async {
    final completer = Completer<MeshFrame>();
    late StreamSubscription<MeshFrame> sub;
    sub = frames.listen((f) {
      if (!completer.isCompleted) {
        completer.complete(f);
        unawaited(sub.cancel());
      }
    }, onError: (Object e, StackTrace st) {
      if (!completer.isCompleted) completer.completeError(e, st);
    }, onDone: () {
      if (!completer.isCompleted) {
        completer.completeError(const MeshLinkClosedException());
      }
    });
    return timeout == null
        ? completer.future
        : completer.future.timeout(timeout);
  }

  Future<void> sendRaw(List<int> bytes) => connection.send(bytes);

  Future<void> close() async {
    if (_closed) return;
    _closed = true;
    await _sub?.cancel();
    await connection.close();
    await _frames.close();
  }
}

// ---------------------------------------------------------------------------
// Рукопожатие (Noise-схема: эфемерные X25519 -> HKDF, подпись транскрипта
// Ed25519, forward secrecy по сессии — раздел 2.4)
// ---------------------------------------------------------------------------

/// Ошибка рукопожатия: timeout / bad-frame / bad-signature / bad-version.
class MeshHandshakeException implements Exception {
  final String code;
  final String message;
  const MeshHandshakeException(this.code, [this.message = '']);
  @override
  String toString() => 'MeshHandshakeException($code) $message';
}

/// Код рукопожатия «таймаут» — совпадает с кодом D3 `timeout`.
const String kHandshakeTimeoutCode = 'timeout';

class MeshHandshakeResult {
  final MeshSession session;
  final MeshIdentityPublic peerIdentity;

  const MeshHandshakeResult({
    required this.session,
    required this.peerIdentity,
  });
}

/// Транскрипты рукопожатия: обе стороны собирают одинаковые байты.
Uint8List _transcript1({
  required List<int> eph1,
  required List<int> ed1,
  required List<int> x1,
}) =>
    _sha256([
      ...utf8.encode(_hsInfo),
      ..._u32be(kMeshProtocolVersion),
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
    _sha256([
      ...utf8.encode(_hsInfo),
      ..._u32be(kMeshProtocolVersion),
      ...eph1,
      ...ed1,
      ...x1,
      ...eph2,
      ...ed2,
      ...x2,
    ]);

class MeshHandshake {
  const MeshHandshake._();

  static Future<MeshHandshakeResult> initiator(
    MeshRawChannel channel,
    MeshIdentity me, {
    Duration timeout = const Duration(seconds: 5),
  }) async {
    final eph = await _x25519.newKeyPair();
    final ephPub = Uint8List.fromList((await eph.extractPublicKey()).bytes);
    final myPub = await me.publicKey;

    final t1 = _transcript1(
        eph1: ephPub, ed1: myPub.ed25519, x1: myPub.x25519);
    final sig1 = await me._sign(t1);

    await channel.sendRaw(MeshFrameCodec.encode(MeshFrame(
        kFrameHandshakeInit, kMeshProtocolVersion, {
      'e': base64Encode(ephPub),
      'i': base64Encode(myPub.ed25519),
      'x': base64Encode(myPub.x25519),
      's': base64Encode(sig1),
    })));

    final reply = await _read(channel, const {kFrameHandshakeReply}, timeout);
    final hs2 = _parseHsFrame(reply);
    if (hs2 == null) {
      throw const MeshHandshakeException('bad-frame');
    }
    final t2 = _transcript2(
      eph1: ephPub,
      ed1: myPub.ed25519,
      x1: myPub.x25519,
      eph2: hs2.eph,
      ed2: hs2.edKey,
      x2: hs2.xKey,
    );
    if (!await me.verifyBy(t2, hs2.sig, hs2.edKey)) {
      throw const MeshHandshakeException('bad-signature');
    }
    return _finish(
      channel: channel,
      me: me,
      peerIdentity:
          MeshIdentityPublic(ed25519: hs2.edKey, x25519: hs2.xKey),
      ephPriv: eph,
      peerEph: hs2.eph,
      initiator: true,
      transcript2: t2,
    );
  }

  static Future<MeshHandshakeResult> responder(
    MeshRawChannel channel,
    MeshIdentity me, {
    Duration timeout = const Duration(seconds: 5),
  }) async {
    final hs1Frame = await _read(channel, const {kFrameHandshakeInit}, timeout);
    final hs1 = _parseHsFrame(hs1Frame);
    if (hs1 == null) {
      throw const MeshHandshakeException('bad-frame');
    }
    final t1 = _transcript1(
        eph1: hs1.eph, ed1: hs1.edKey, x1: hs1.xKey);
    if (!await me.verifyBy(t1, hs1.sig, hs1.edKey)) {
      throw const MeshHandshakeException('bad-signature');
    }

    final eph = await _x25519.newKeyPair();
    final ephPub = Uint8List.fromList((await eph.extractPublicKey()).bytes);
    final myPub = await me.publicKey;

    final t2 = _transcript2(
      eph1: hs1.eph,
      ed1: hs1.edKey,
      x1: hs1.xKey,
      eph2: ephPub,
      ed2: myPub.ed25519,
      x2: myPub.x25519,
    );
    final sig2 = await me._sign(t2);

    await channel.sendRaw(MeshFrameCodec.encode(MeshFrame(
        kFrameHandshakeReply, kMeshProtocolVersion, {
      'e': base64Encode(ephPub),
      'i': base64Encode(myPub.ed25519),
      'x': base64Encode(myPub.x25519),
      's': base64Encode(sig2),
    })));

    return _finish(
      channel: channel,
      me: me,
      peerIdentity:
          MeshIdentityPublic(ed25519: hs1.edKey, x25519: hs1.xKey),
      ephPriv: eph,
      peerEph: hs1.eph,
      initiator: false,
      transcript2: t2,
    );
  }

  static Future<MeshHandshakeResult> _finish({
    required MeshRawChannel channel,
    required MeshIdentity me,
    required MeshIdentityPublic peerIdentity,
    required SimpleKeyPair ephPriv,
    required List<int> peerEph,
    required bool initiator,
    required Uint8List transcript2,
  }) async {
    // Noise-XX: ikm = DH(ie,re) || DH(is,re) || DH(ie,rs) — порядок
    // конкатенации одинаков на обеих сторонах. Роли считаются каждый со
    // своими приватными ключами, но вкладывают в позиции ОДНИ И ТЕ ЖЕ
    // DH-пары (ранее у отвечающей стороны позиции 2/3 были переставлены —
    // стороны выводили разные ключи).
    final dhE = await me._dh(ephPriv, peerEph); // ie×re — симметрично
    final dhIS = initiator // is×re
        ? await me._dh(me.x25519, peerEph)
        : await me._dh(ephPriv, peerIdentity.x25519); // re×is == is×re
    final dhIE = initiator // ie×rs
        ? await me._dh(ephPriv, peerIdentity.x25519)
        : await me._dh(me.x25519, peerEph); // rs×ie == ie×rs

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

    final session = MeshSession(
      channel: channel,
      sendKey: initiator ? kInit : kResp,
      recvKey: initiator ? kResp : kInit,
      sessionId: sessionId,
      peerIdentity: peerIdentity,
    );
    return MeshHandshakeResult(session: session, peerIdentity: peerIdentity);
  }

  static Future<MeshFrame> _read(
      MeshRawChannel channel, Set<String> expected, Duration timeout) async {
    MeshFrame frame;
    try {
      frame = await channel.readRawFrame(timeout);
    } on TimeoutException {
      throw const MeshHandshakeException('timeout');
    } on MeshFrameFormatException {
      rethrow;
    } on Object {
      throw const MeshHandshakeException('bad-frame');
    }
    if (frame.version != kMeshProtocolVersion) {
      throw const MeshHandshakeException('bad-version');
    }
    if (!expected.contains(frame.type)) {
      throw const MeshHandshakeException('bad-frame');
    }
    return frame;
  }

  static _HsFrame? _parseHsFrame(MeshFrame frame) {
    final e = frame.stringField('e');
    final i = frame.stringField('i');
    final x = frame.stringField('x');
    final s = frame.stringField('s');
    if (e == null || i == null || x == null || s == null) return null;
    try {
      final eph = base64Decode(e);
      final edKey = base64Decode(i);
      final xKey = base64Decode(x);
      final sig = base64Decode(s);
      if (eph.length != 32 || edKey.length != 32 || xKey.length != 32) {
        return null;
      }
      return _HsFrame(eph: eph, edKey: edKey, xKey: xKey, sig: sig);
    } on FormatException {
      return null;
    }
  }
}

class _HsFrame {
  final Uint8List eph;
  final Uint8List edKey;
  final Uint8List xKey;
  final Uint8List sig;
  const _HsFrame({
    required this.eph,
    required this.edKey,
    required this.xKey,
    required this.sig,
  });
}

// ---------------------------------------------------------------------------
// Шифрованная сессия: ChaCha20-Poly1305 на кадр, счетчики-нонсы как MAC
// состояния сессии (повтор, перестановка и подмена кадра фатальны).
// ---------------------------------------------------------------------------

/// Авария сессии: подмена, повтор нонса, кривой кадр. Сессия закрывается.
class MeshSessionFault implements Exception {
  final String reason;
  const MeshSessionFault(this.reason);
  @override
  String toString() => 'MeshSessionFault($reason)';
}

/// Сессия поверх [MeshRawChannel]: прикладные кадры шифруются конвертом
/// `{"t":"enc","n":nonce,"c":cipher,"m":mac}`, внутри — кадр протокола
/// с типом и версией. Плоские кадры (например, plaintext error до отказа
/// от несопряжённого пира) проходят как есть.
class MeshSession {
  final MeshRawChannel channel;
  final Uint8List sendKey;
  final Uint8List recvKey;
  final Uint8List sessionId;
  final MeshIdentityPublic peerIdentity;

  int _sendSeq = 0;
  int _recvSeq = 0;
  bool _closed = false;

  final _BufferedStream<MeshFrame> _frames = _BufferedStream<MeshFrame>();
  final _BufferedStream<MeshSessionFault> _faults =
      _BufferedStream<MeshSessionFault>();
  final List<StreamSubscription<dynamic>> _subs = [];

  MeshSession({
    required this.channel,
    required this.sendKey,
    required this.recvKey,
    required this.sessionId,
    required this.peerIdentity,
  }) {
    _subs.add(channel.frames.listen(
      _onRawFrame,
      onError: (Object e, StackTrace st) => _fail('channel: $e'),
      onDone: () => _end('channel done'),
    ));
    channel.connection.done.then((_) => _end('link closed'));
  }

  /// Поток расшифрованных прикладных кадров. Буферизуется до первой
  /// подписки: error-кадр пира, приехавший сразу после рукопожатия,
  /// не теряется.
  Stream<MeshFrame> get frames => _frames.stream;

  /// Аварии сессии (подмена/повтор). Перед аварией сессия закрывается.
  Stream<MeshSessionFault> get faults => _faults.stream;

  bool get isClosed => _closed;

  /// Ключ маяка этой сессии (оба пира выводят одинаково).
  Future<Uint8List> beaconKey() => meshBeaconKey(sessionId);

  Uint8List _nonce(int seq) {
    final n = Uint8List(12);
    ByteData.view(n.buffer).setUint64(4, seq, Endian.big);
    return n;
  }

  /// Шифрует и отправляет прикладной кадр. Кадр больше лимита —
  /// ArgumentError ещё на кодировании.
  Future<void> send(MeshFrame frame) async {
    if (_closed) {
      throw const MeshLinkClosedException();
    }
    final inner = MeshFrameCodec.encodeBody(frame);
    final nonce = _nonce(_sendSeq++);
    final sealed = await _aead.encrypt(
      inner,
      secretKey: SecretKey(sendKey),
      nonce: nonce,
      aad: utf8.encode(kMeshAadInfo),
    );
    final outer = MeshFrame(kFrameEncrypted, kMeshProtocolVersion, {
      'n': base64Encode(nonce),
      'c': base64Encode(sealed.cipherText),
      'm': base64Encode(sealed.mac.bytes),
    });
    await channel.sendRaw(MeshFrameCodec.encode(outer));
  }

  /// Строгая очередность расшифровки: кадры, пришедшие одним сегментом,
  /// обрабатываются по порядку — nonce-проверка следующего кадра видит
  /// счётчик, увеличенный предыдущим (иначе «повтор» проходил бы парами).
  Future<void> _pump = Future<void>.value();

  void _onRawFrame(MeshFrame frame) {
    if (_closed) return;
    if (frame.type == kFrameEncrypted) {
      _pump = _pump.then((_) => _decrypt(frame)).catchError((Object e, _) {
        // _decrypt не бросает; страховка от регресса.
        _fail('decrypt: $e');
      });
      return;
    }
    // Плоские кадры после рукопожатия — как есть.
    _frames.add(frame);
  }

  Future<void> _decrypt(MeshFrame frame) async {
    final n = frame.stringField('n');
    final c = frame.stringField('c');
    final m = frame.stringField('m');
    if (n == null || c == null || m == null) {
      _fail('bad enc frame');
      return;
    }
    final Uint8List nonce;
    final Uint8List cipher;
    final Uint8List mac;
    try {
      nonce = Uint8List.fromList(base64Decode(n));
      cipher = Uint8List.fromList(base64Decode(c));
      mac = Uint8List.fromList(base64Decode(m));
    } on FormatException {
      _fail('bad enc encoding');
      return;
    }
    if (nonce.length != 12) {
      _fail('bad nonce');
      return;
    }
    if (!_constEq(nonce, _nonce(_recvSeq))) {
      _fail('nonce out of order (replay/reorder)');
      return;
    }
    List<int> inner;
    try {
      inner = await _aead.decrypt(
        SecretBox(cipher, nonce: nonce, mac: Mac(mac)),
        secretKey: SecretKey(recvKey),
        aad: utf8.encode(kMeshAadInfo),
      );
    } on SecretBoxAuthenticationError {
      _fail('authentication failed');
      return;
    } on Object catch (e) {
      _fail('open failed: $e');
      return;
    }
    _recvSeq++;
    MeshFrame innerFrame;
    try {
      innerFrame = MeshFrameCodec.decodeBody(inner);
    } on MeshFrameFormatException catch (e) {
      _fail('bad inner frame: ${e.message}');
      return;
    }
    _frames.add(innerFrame);
  }

  void _fail(String reason) {
    meshLog('mesh session fault', reason);
    _faults.add(MeshSessionFault(reason));
    unawaited(close());
  }

  void _end(String reason) {
    meshLog('mesh session ended', reason);
    unawaited(close());
  }

  /// Закрывает сессию и канал (линк).
  Future<void> close() async {
    if (_closed) return;
    _closed = true;
    for (final s in _subs) {
      await s.cancel();
    }
    _subs.clear();
    await channel.close();
    await _frames.close();
    await _faults.close();
  }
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
    [...utf8.encode(_beaconLabelInfo), ..._u64be(intervalIndex)],
    secretKey: SecretKey(beaconKey),
  );
  final bytes = Uint8List.fromList(mac.bytes.sublist(0, 16));
  return base64Encode(bytes);
}

/// Метка на текущий интервал.
Future<String> meshBeaconLabelNow(
        Uint8List beaconKey, DateTime now) =>
    meshBeaconLabel(
        beaconKey, meshBeaconIntervalIndex(now.millisecondsSinceEpoch));
