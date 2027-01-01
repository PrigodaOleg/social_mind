/// Криптография MeshStorage (шаг 51, D6/D12): идентичность устройства,
/// рукопожатие по схеме Noise, шифрованная сессия, CPU-воркер.
///
/// В файле ТОЛЬКО идентичность (ключи) и сессионная криптография. Доверие
/// (список сопряжённых, политики допуска) живёт в mesh_storage.dart —
/// сущности разные, для будущего публичного контура (раздел 10 дизайна).
/// Слой не импортирует ни репозиторий, ни его типы данных (D11).
///
/// Тяжёлые вычисления (подпись/verify/DH/HKDF рукопожатия, ChaCha20-
/// Poly1305 сессии, jsonDecode тел кадров до 4 МиБ) исполняются в
/// CPU-воркере — отдельном изоляте на канал (PR 2, ревью PR 1): фризы UI
/// и CPU-DoS на главном изоляте сняты. Чистые функции — mesh_compute.dart.
library;

import 'dart:async';
import 'dart:convert';
import 'dart:typed_data';

import 'package:cryptography/cryptography.dart';

import 'mesh_compute.dart';
import 'mesh_link.dart';
import 'mesh_protocol.dart';
import 'mesh_worker_stub.dart'
    if (dart.library.io) 'mesh_worker_io.dart';

export 'mesh_compute.dart'
    show
        MeshHandshakeException,
        MeshSessionFault,
        MeshIdentityPublic,
        MeshIdentitySeeds,
        MeshHsRound1,
        MeshHsKeys,
        MeshHsResponderOut,
        kHandshakeTimeoutCode,
        kHandshakeRejectedCode,
        kMeshBeaconInterval,
        meshBeaconKey,
        meshBeaconIntervalIndex,
        meshBeaconLabel,
        meshBeaconLabelNow,
        meshFingerprint;

export 'mesh_protocol.dart' show meshLog;

// ---------------------------------------------------------------------------
// Идентичность (только ключи; доверие — в mesh_storage.dart, раздел 10)
// ---------------------------------------------------------------------------

/// Идентичность устройства: пара Ed25519 + пара X25519 (D6). Тяжёлая
/// криптография выполняется в compute-функциях (mesh_compute.dart) —
/// здесь только владение ключевыми парами.
class MeshIdentity {
  final SimpleKeyPair ed25519;
  final SimpleKeyPair x25519;

  const MeshIdentity._({required this.ed25519, required this.x25519});

  static Future<MeshIdentity> generate() async {
    return MeshIdentity._(
      ed25519: await Ed25519().newKeyPair(),
      x25519: await X25519().newKeyPair(),
    );
  }

  /// Восстановление из сохраненных сидов (детерминированные пары ключей).
  static Future<MeshIdentity> fromSeeds(MeshIdentitySeeds seeds) async {
    return MeshIdentity._(
      ed25519: await Ed25519().newKeyPairFromSeed(seeds.ed25519Seed),
      x25519: await X25519().newKeyPairFromSeed(seeds.x25519Seed),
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
}

// ---------------------------------------------------------------------------
// Сырой канал кадров над линком (plaintext): им пользуется рукопожатие,
// затем его подхватывает сессия. Разбор тел кадров — в CPU-воркере.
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
/// длины, инкрементальный разбор потока (байтовая рамка — локально,
/// jsonDecode тел — в CPU-воркере канала, PR 2). Кадр с длиной больше
/// лимита — фатальная ошибка канала ([MeshFrameOverflowException] как
/// ошибка потока).
class MeshRawChannel {
  final MeshLinkConnection connection;
  final MeshFrameReader _reader = MeshFrameReader();
  final _BufferedStream<MeshFrame> _frames = _BufferedStream<MeshFrame>();
  bool _closed = false;
  bool _closing = false;
  bool _connectionDead = false;
  StreamSubscription<List<int>>? _sub;
  Future<MeshCpuWorker>? _cpuWorker;
  // Строгая очередность разбора: сегменты и кадры одного соединения
  // декодируются по порядку (порядок нонсов и сессии на приёме).
  Future<void> _readPump = Future<void>.value();

  MeshRawChannel(this.connection) {
    // Смерть соединения - в любом виде (graceful done, ошибка сокета):
    // guard ответчика после криптоработы обязан её видеть.
    unawaited(connection.done.then((_) => _connectionDead = true));
    _sub = connection.bytes.listen(
      (bytes) {
        if (_closed) return;
        _readPump = _readPump.then((_) => _consume(bytes));
      },
      onDone: () {
        _connectionDead = true;
        // Закрытие линка не должно обгонять разбор уже принятых байт:
        // декодирование в воркере асинхронно, и последний кадр (например,
        // error при отказе в сопряжении) обязан доехать до подписчиков
        // раньше, чем закроется поток кадров.
        unawaited(_drainReads().catchError((Object _) {}).whenComplete(() {
          _frames.close();
        }));
      },
      onError: (Object e) {
        meshLog('mesh channel link error', e);
        _frames.addError(e, StackTrace.current);
      },
      cancelOnError: false,
    );
  }

  /// Ждёт, пока очередь разбора опустеет: шаги могут дописываться в цепочку
  /// по мере доставки байт, поэтому одной ссылки на хвост недостаточно.
  Future<void> _drainReads() async {
    while (true) {
      final current = _readPump;
      await current;
      if (identical(current, _readPump)) return;
    }
  }

  /// Канал больше не пригоден: [close] был или соединение умерло. Ответчик
  /// проверяет после долгой криптоработы - пир мог уйти по своему таймауту,
  /// пока мы считали (ферма 31.12.2026: hs2 в мёртвый сокет, сессия на
  /// закрытом канале умирает молча).
  bool get isClosed => _closed || _closing || _connectionDead;

  /// CPU-воркер канала (изолята). Лениво, с локальным fallback.
  Future<MeshCpuWorker> _cpu() {
    return _cpuWorker ??= MeshCpuWorker.spawn();
  }

  Future<void> _consume(List<int> bytes) async {
    List<List<int>> bodies;
    try {
      bodies = _reader.addRaw(bytes);
    } on MeshFrameFormatException catch (e, st) {
      meshLog('mesh channel frame error', e);
      _reader.broken = true;
      _frames.addError(e, st);
      return;
    }
    for (final body in bodies) {
      Map<String, dynamic> fields;
      try {
        fields = await (await _cpu()).decodeBody(body);
      } on MeshFrameFormatException catch (e, st) {
        meshLog('mesh channel frame error', e);
        _reader.broken = true;
        _frames.addError(e, st);
        return;
      }
      // Раннего выхода по _closed нет: queued-разбор обязан завершиться,
      // чтобы close() дренировал очередь до закрытия потока кадров. После
      // close добавленное в _frames просто не доставляется.
      _frames.add(MeshFrame(fields['t'] as String, fields['v'] as int, fields));
    }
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
    if (_closing) return;
    _closing = true;
    // Порядок важен: сначала закрываем трубу (queued-байты доставляются
    // слушателю и попадают в очередь разбора), затем ДРЕНРУЕМ очередь и
    // только после этого отписываемся — отмена подписки раньше теряет
    // неразобранные байты последнего кадра (error пира при отказе).
    await connection.close();
    await _drainReads().catchError((Object _) {});
    await _sub?.cancel();
    _closed = true;
    await _frames.close();
    final cpuFuture = _cpuWorker;
    if (cpuFuture != null) {
      try {
        await (await cpuFuture).close();
      } on Object {
        // воркер уже умер
      }
    }
  }
}

// ---------------------------------------------------------------------------
// Рукопожатие (Noise-схема: эфемерные X25519 -> HKDF, подпись транскрипта
// Ed25519, forward secrecy по сессии — раздел 2.4). Криптография — в
// CPU-воркере (mesh_compute.dart через воркер).
// ---------------------------------------------------------------------------

/// Код рукопожатия «таймаут» — совпадает с кодом D3 `timeout`
/// (реэкспортируется из mesh_compute.dart).

/// Допуск пира: вызывается отвечающей стороной сразу после разбора hs1 и
/// ДО проверки подписи/DH — незнакомому канал закрывается молча (ни hs2,
/// ни ошибки, ни полезной нагрузки: 2.4; CPU-DoS и утечка hs2 сняты —
/// ревью PR 1).
typedef MeshPeerAdmission = Future<bool> Function(MeshIdentityPublic peer);

class MeshHandshakeResult {
  final MeshSession session;
  final MeshIdentityPublic peerIdentity;

  const MeshHandshakeResult({
    required this.session,
    required this.peerIdentity,
  });
}

class MeshHandshake {
  const MeshHandshake._();

  static Future<MeshHandshakeResult> initiator(
    MeshRawChannel channel,
    MeshIdentity me, {
    Duration timeout = const Duration(seconds: 5),
  }) async {
    final seeds = await me.seeds;
    final cpu = await channel._cpu();
    final r1 = await cpu.hsRound1(seeds);

    await channel.sendRaw(MeshFrameCodec.encode(MeshFrame(
        kFrameHandshakeInit, kMeshProtocolVersion, {
      'e': base64Encode(r1.ephPub),
      'i': base64Encode(r1.edPub),
      'x': base64Encode(r1.xPub),
      's': base64Encode(r1.sig),
    })));

    final reply = await _read(channel, const {kFrameHandshakeReply}, timeout);
    final hs2 = _parseHsFrame(reply);
    if (hs2 == null) {
      throw const MeshHandshakeException('bad-frame');
    }
    final keys = await cpu.hsInitiatorFinish(
      seeds: seeds,
      ephSeed: r1.ephSeed,
      ephPub: r1.ephPub,
      edPub: r1.edPub,
      xPub: r1.xPub,
      peerEph: hs2.eph,
      peerEd: hs2.edKey,
      peerX: hs2.xKey,
      peerSig: hs2.sig,
    );
    final peerIdentity =
        MeshIdentityPublic(ed25519: hs2.edKey, x25519: hs2.xKey);
    final session = MeshSession(
      channel: channel,
      sendKey: keys.sendKey,
      recvKey: keys.recvKey,
      sessionId: keys.sessionId,
      peerIdentity: peerIdentity,
    );
    return MeshHandshakeResult(session: session, peerIdentity: peerIdentity);
  }

  static Future<MeshHandshakeResult> responder(
    MeshRawChannel channel,
    MeshIdentity me, {
    Duration timeout = const Duration(seconds: 5),
    MeshPeerAdmission? acceptPeer,
  }) async {
    final hs1Frame = await _read(channel, const {kFrameHandshakeInit}, timeout);
    final hs1 = _parseHsFrame(hs1Frame);
    if (hs1 == null) {
      throw const MeshHandshakeException('bad-frame');
    }
    final peerIdentity =
        MeshIdentityPublic(ed25519: hs1.edKey, x25519: hs1.xKey);
    if (acceptPeer != null) {
      bool admitted;
      try {
        admitted = await acceptPeer(peerIdentity);
      } on Object {
        // Ошибка допуска трактуется как отказ (безопасная сторона).
        admitted = false;
      }
      if (!admitted) {
        // Незнакомому — молча: канал закрывается БЕЗ hs2, без ошибок и
        // полезной нагрузки (2.4). Verify/DH/подпись не выполняются —
        // CPU-DoS на отвечающей стороне снят (ревью PR 1).
        await channel.close();
        throw const MeshHandshakeException(kHandshakeRejectedCode);
      }
    }
    final seeds = await me.seeds;
    final myPub = await me.publicKey;
    final cpu = await channel._cpu();
    final out = await cpu.hsResponder(
      seeds: seeds,
      peerEph: hs1.eph,
      peerEd: hs1.edKey,
      peerX: hs1.xKey,
      peerSig: hs1.sig,
    );

    // Пир мог уйти, пока мы считали (debug/low-end: чистый Dart-крипто
    // ответчика ~5.5 с на MT6771 - ферма 31.12.2026: инициатор
    // таймаутится и закрывает сокет, hs2 уходит в мёртвый канал, сессия
    // строится на закрытом соединении и молча умирает 'channel done' +
    // 'link closed' В ЭТОМ ПОРЯДКЕ). Не строим сессию на мёртвом канале:
    // _handleIncoming честно напишет 'mesh incoming failed'.
    if (channel.isClosed) {
      throw const MeshLinkClosedException();
    }

    await channel.sendRaw(MeshFrameCodec.encode(MeshFrame(
        kFrameHandshakeReply, kMeshProtocolVersion, {
      'e': base64Encode(out.ephPub),
      'i': base64Encode(myPub.ed25519),
      'x': base64Encode(myPub.x25519),
      's': base64Encode(out.sig),
    })));

    final session = MeshSession(
      channel: channel,
      sendKey: out.keys.sendKey,
      recvKey: out.keys.recvKey,
      sessionId: out.keys.sessionId,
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
// Шифрованная сессия: ChaCha20-Poly1305 на кадр (в CPU-воркере), счетчики-
// нонсы как MAC состояния сессии (повтор, перестановка и подмена кадра
// фатальны). AAD конвертов = sessionId сессии (ревью PR 1).
// ---------------------------------------------------------------------------

/// Сессия поверх [MeshRawChannel]: прикладные кадры шифруются конвертом
/// `{"t":"enc","n":nonce,"c":cipher,"m":mac}`, внутри — кадр протокола
/// с типом и версией. Плоские кадры (например, plaintext error до отказа
/// от несопряжённого пира) проходят как есть.
class MeshSession {
  final MeshRawChannel channel;
  final MeshIdentityPublic peerIdentity;

  Uint8List? _sendKey;
  Uint8List? _recvKey;
  Uint8List? _sessionId;

  int _sendSeq = 0;
  int _recvSeq = 0;
  bool _closed = false;

  final _BufferedStream<MeshFrame> _frames = _BufferedStream<MeshFrame>();
  final _BufferedStream<MeshSessionFault> _faults =
      _BufferedStream<MeshSessionFault>();
  final List<StreamSubscription<dynamic>> _subs = [];

  // Строгая очередность отправки: кадры шифруются и уходят в линк через
  // общую очередь, а не на FIFO микротасок пакета (ревью PR 1).
  Future<void> _sendPump = Future<void>.value();

  // Строгая очередность расшифровки: кадры, пришедшие одним сегментом,
  // обрабатываются по порядку — nonce-проверка следующего кадра видит
  // счётчик, увеличенный предыдущим (иначе «повтор» проходил бы парами).
  Future<void> _pump = Future<void>.value();

  Uint8List? get sendKey => _sendKey;
  Uint8List? get recvKey => _recvKey;
  Uint8List? get sessionId => _sessionId;

  MeshSession({
    required this.channel,
    required Uint8List sendKey,
    required Uint8List recvKey,
    required Uint8List sessionId,
    required this.peerIdentity,
  })  : _sendKey = sendKey,
        _recvKey = recvKey,
        _sessionId = sessionId {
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
  Future<Uint8List> beaconKey() {
    final sid = _sessionId;
    if (sid == null) {
      throw const MeshLinkClosedException();
    }
    return meshBeaconKey(sid);
  }

  /// Шифрует и отправляет прикладной кадр (шифрование — в CPU-воркере).
  /// Кадр больше лимита — ArgumentError ещё на кодировании.
  Future<void> send(MeshFrame frame) {
    if (_closed) {
      throw const MeshLinkClosedException();
    }
    final sendKey = _sendKey;
    final sessionId = _sessionId;
    if (sendKey == null || sessionId == null) {
      throw const MeshLinkClosedException();
    }
    final seq = _sendSeq++;
    final result = _sendPump.then((_) async {
      if (_closed) {
        throw const MeshLinkClosedException();
      }
      final outer = await (await channel._cpu()).sealFrame(
        key: sendKey,
        seq: seq,
        aad: sessionId,
        type: frame.type,
        version: frame.version,
        fields: frame.fields,
      );
      await channel.sendRaw(outer);
    });
    // Ошибка одного send не рвёт очередь: следующие кадры увидят _closed
    // и выйдут штатно; ошибка доставляется конкретному вызывающему.
    _sendPump = result.then((_) {}, onError: (Object _) {});
    return result;
  }

  void _onRawFrame(MeshFrame frame) {
    // Гейта по _closed нет: при закрытии (в т.ч. peer-left) очередь разбора
    // дренируется ДО отписки — уже принятые кадры обязаны доехать до
    // подписчиков; после teardown события в канал больше не приходят
    // (поток канала закрыт, слушатель отменён).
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
    final recvKey = _recvKey;
    final sessionId = _sessionId;
    if (recvKey == null || sessionId == null) return;
    Map<String, dynamic> inner;
    try {
      inner = await (await channel._cpu()).openEnvelope(
        key: recvKey,
        recvSeq: _recvSeq,
        aad: sessionId,
        fields: frame.fields,
      );
    } on MeshSessionFault catch (e) {
      _fail(e.reason);
      return;
    }
    _recvSeq++;
    _frames.add(
        MeshFrame(inner['t'] as String, inner['v'] as int, inner));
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

  /// Закрывает сессию и канал (линк) и отпускает ссылки на ключи
  /// (жизненный цикл D10, ревью PR 1).
  ///
  /// `_closed` ставится на ВХОДЕ (isClosed сразу истинен, send бросает), а
  /// дренаж канала и очереди расшифровки идёт при ещё живых ключах и
  /// подписках — иначе уже принятый кадр (например, error пира при отказе
  /// в сопряжении) теряется: разбор в воркере асинхронен, в PR 1 кадр
  /// выживал лишь за счёт синхронного разбора.
  Future<void> close() async {
    if (_closed) return;
    _closed = true;
    await channel.close();
    await _pump;
    for (final s in _subs) {
      await s.cancel();
    }
    _subs.clear();
    await _frames.close();
    await _faults.close();
    _sendKey = null;
    _recvKey = null;
    _sessionId = null;
  }
}
