/// CPU-воркер mesh — долгоживущий изолят для тяжёлых вычислений
/// (PR 2, ревью PR 1): jsonDecode тел кадров до 4 МиБ, ChaCha20-Poly1305,
/// рукопожатие. На главном изоляте остаётся только передача байт — фризы
/// UI и CPU-DoS на кадрах сняты. Воркер БЕЗ СОСТОЯНИЯ: каждый вызов несёт
/// свои входы (ключи сессии передаются на вызов и не остаются в изоляте).
///
/// Подключается условным импортом из mesh_secure.dart. При отказе изолята
/// или невозможности запуска воркер прозрачно переключается на локальное
/// исполнение тех же чистых функций (mesh_compute.dart).
library;

import 'dart:async';
import 'dart:isolate';
import 'dart:typed_data';

import 'mesh_compute.dart';
import 'mesh_protocol.dart' show meshLog;

/// Смерть изолята: операция пересчитывается локально (fallback).
class _WorkerDead implements Exception {
  const _WorkerDead();
}

/// Чистые вычисления слоя mesh в отдельном изоляте.
class MeshCpuWorker {
  MeshCpuWorker._();

  Isolate? _isolate;
  RawReceivePort? _port;
  SendPort? _commands;
  final Map<int, Completer<List>> _pending = {};
  int _nextId = 0;
  bool _dead = false;

  /// Запускает воркер. Не бросает: при отказе запуска возвращает
  /// локальное исполнение (mesh продолжает работать без изолята).
  static Future<MeshCpuWorker> spawn() async {
    try {
      return await _spawnIsolate();
    } on Object catch (e) {
      meshLog('mesh cpu worker spawn failed, running locally', e);
      return MeshCpuWorker._();
    }
  }

  static Future<MeshCpuWorker> _spawnIsolate() async {
    final worker = MeshCpuWorker._();
    final ready = Completer<void>();
    late final RawReceivePort port;
    void onMessage(Object? message) {
      if (message == null) {
        // onExit: изолят умер.
        worker._onDead();
        return;
      }
      if (!ready.isCompleted) {
        worker._commands = message as SendPort;
        ready.complete();
        return;
      }
      worker._handleReply(message as List);
    }

    port = RawReceivePort(onMessage);
    worker._port = port;
    // onExit: смерть изолята (в т.ч. uncaught error) приходит на тот же
    // порт как null — pending получают _WorkerDead и пересчитываются
    // локально; без onExit ветка _onDead была бы мёртвым кодом (ревью PR 2).
    worker._isolate = await Isolate.spawn(_entry, port.sendPort,
        onExit: port.sendPort);
    try {
      // Долгий старт изолята на загруженной машине — не подвешиваем канал.
      await ready.future.timeout(const Duration(seconds: 10));
    } on Object {
      // Не оставляем осиротевший изолят и порт (ревью PR 2).
      port.close();
      worker._isolate?.kill(priority: Isolate.beforeNextEvent);
      worker._isolate = null;
      rethrow;
    }
    return worker;
  }

  void _handleReply(List message) {
    final id = message[0] as int;
    final completer = _pending.remove(id);
    if (completer != null && !completer.isCompleted) {
      completer.complete(message.sublist(1));
    }
  }

  void _onDead() {
    if (_dead) return;
    _dead = true;
    for (final completer in _pending.values) {
      if (!completer.isCompleted) {
        completer.completeError(const _WorkerDead());
      }
    }
    _pending.clear();
    _commands = null;
    _isolate = null;
    _port?.close();
    _port = null;
  }

  Future<Object?> _run(String op, List<Object?> args) async {
    if (_dead || _commands == null) return _dispatchOp(op, args);
    final id = _nextId++;
    final completer = Completer<List<Object?>>();
    _pending[id] = completer;
    _commands!.send([id, op, args]);
    try {
      final reply = await completer.future;
      final ok = reply[1] as bool;
      final payload = reply[0];
      if (ok) return payload;
      throw payload!; // исключение из воркера (чистые типы — пересылаемы)
    } on _WorkerDead {
      // Изолят умер, не ответив: тот же результат считается локально
      // (функции чистые и детерминированные).
      return _dispatchOp(op, args);
    }
  }

  Future<Map<String, dynamic>> decodeBody(List<int> body) async =>
      await _run('decodeBody', [body]) as Map<String, dynamic>;

  Future<Uint8List> sealFrame({
    required Uint8List key,
    required int seq,
    required List<int> aad,
    required String type,
    required int version,
    required Map<String, dynamic> fields,
  }) async =>
      await _run('seal', [key, seq, aad, type, version, fields]) as Uint8List;

  Future<Map<String, dynamic>> openEnvelope({
    required Uint8List key,
    required int recvSeq,
    required List<int> aad,
    required Map<String, dynamic> fields,
  }) async =>
      await _run('open', [key, recvSeq, aad, fields]) as Map<String, dynamic>;

  Future<MeshHsRound1> hsRound1(MeshIdentitySeeds seeds) async =>
      await _run('hsRound1', [seeds]) as MeshHsRound1;

  Future<MeshHsKeys> hsInitiatorFinish({
    required MeshIdentitySeeds seeds,
    required Uint8List ephSeed,
    required Uint8List ephPub,
    required Uint8List edPub,
    required Uint8List xPub,
    required Uint8List peerEph,
    required Uint8List peerEd,
    required Uint8List peerX,
    required Uint8List peerSig,
  }) async =>
      await _run('hsFinish', [
        seeds,
        ephSeed,
        ephPub,
        edPub,
        xPub,
        peerEph,
        peerEd,
        peerX,
        peerSig,
      ]) as MeshHsKeys;

  Future<MeshHsResponderOut> hsResponder({
    required MeshIdentitySeeds seeds,
    required Uint8List peerEph,
    required Uint8List peerEd,
    required Uint8List peerX,
    required Uint8List peerSig,
  }) async =>
      await _run('hsResponder', [seeds, peerEph, peerEd, peerX, peerSig])
          as MeshHsResponderOut;

  Future<void> close() async {
    _onDead();
    _isolate?.kill(priority: Isolate.beforeNextEvent);
    _isolate = null;
  }

  /// Точка входа изолята: очередь команд, ответы с id.
  static void _entry(SendPort initial) {
    final commands = ReceivePort();
    initial.send(commands.sendPort);
    commands.listen((Object? message) {
      final list = message! as List;
      final int id = list[0] as int;
      final String op = list[1] as String;
      final List<Object?> args = list[2] as List<Object?>;
      // Последовательно: ответы идут в порядке команд (crypto-операции
      // await'ятся внутри; параллельные обработчики слушателя не нужны).
      _runOp(id, op, args, initial);
    });
  }

  static Future<void> _runOp(
      int id, String op, List<Object?> args, SendPort reply) async {
    Object? result;
    var ok = true;
    try {
      result = await _dispatchOp(op, args);
    } on Object catch (e) {
      result = e;
      ok = false;
    }
    reply.send([id, result, ok]);
  }
}

/// Диспетчер операций: одинаков для изолята и локального fallback.
Future<Object?> _dispatchOp(String op, List<Object?> args) {
  switch (op) {
    case 'decodeBody':
      return meshComputeDecodeBody(args[0] as List<int>);
    case 'seal':
      return meshComputeSeal(
        key: args[0] as Uint8List,
        seq: args[1] as int,
        aad: args[2] as List<int>,
        type: args[3] as String,
        version: args[4] as int,
        fields: args[5] as Map<String, dynamic>,
      );
    case 'open':
      return meshComputeOpen(
        key: args[0] as Uint8List,
        recvSeq: args[1] as int,
        aad: args[2] as List<int>,
        fields: args[3] as Map<String, dynamic>,
      );
    case 'hsRound1':
      return meshComputeHsRound1(args[0] as MeshIdentitySeeds);
    case 'hsFinish':
      return meshComputeHsFinish(
        seeds: args[0] as MeshIdentitySeeds,
        ephSeed: args[1] as Uint8List,
        ephPub: args[2] as Uint8List,
        edPub: args[3] as Uint8List,
        xPub: args[4] as Uint8List,
        peerEph: args[5] as Uint8List,
        peerEd: args[6] as Uint8List,
        peerX: args[7] as Uint8List,
        peerSig: args[8] as Uint8List,
      );
    case 'hsResponder':
      return meshComputeHsResponder(
        seeds: args[0] as MeshIdentitySeeds,
        peerEph: args[1] as Uint8List,
        peerEd: args[2] as Uint8List,
        peerX: args[3] as Uint8List,
        peerSig: args[4] as Uint8List,
      );
    default:
      throw ArgumentError('unknown mesh cpu op: $op');
  }
}
