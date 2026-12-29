/// MemoryMeshLink (шаг 51, PR 1): in-process линк для тестов и будущих
/// desktop-сценариев — тот же [MeshLink], что и LAN, но доставляет байты
/// через контроллеры одного процесса. Детерминированный: без таймингов сети.
library;

import 'dart:async';

import 'mesh_link.dart';

/// Сеть memory-линков: имена конечных точек -> слушатели.
class MemoryMeshNetwork {
  final Map<String, MemoryMeshLink> _bound = {};

  /// Открывает слушатель с логическим именем. Дубликат имени — ошибка.
  MemoryMeshLink bind(String name) {
    if (_bound.containsKey(name)) {
      throw StateError('memory link already bound: $name');
    }
    final link = MemoryMeshLink._(this, name);
    _bound[name] = link;
    return link;
  }

  void _unbind(String name) => _bound.remove(name);

  /// Повторный bind тем же экземпляром (start после stop): имя в сети
  /// восстанавливается за тем же линком (D10 — один экземпляр на сессию).
  void _rebind(MemoryMeshLink link) => _bound[link.endpointName] = link;

  Future<MeshLinkConnection> connect(String name) {
    final to = _bound[name];
    if (to == null || !to.isStarted) {
      throw MeshLinkUnreachableException('no listener: $name');
    }
    final (a, b) = _MemoryPipeConnection.pair(
        'memory:client->${to.endpointName}', to.description);
    to._accept(b);
    return Future.value(a);
  }
}

/// Memory-линк: слушатель с именем в сети.
class MemoryMeshLink implements MeshLink {
  final MemoryMeshNetwork network;
  final String endpointName;
  bool _started = false;
  // Не final: stop() закрывает контроллер навсегда, start() пересоздаёт.
  StreamController<MeshLinkConnection> _incoming =
      StreamController<MeshLinkConnection>.broadcast();

  MemoryMeshLink._(this.network, this.endpointName);

  @override
  String get name => 'memory';

  @override
  int? get listenPort => null;

  @override
  bool get isStarted => _started;

  @override
  Stream<MeshLinkConnection> get incoming => _incoming.stream;

  @override
  Future<String?> localLanAddress() async => null;

  @override
  Future<void> start() async {
    if (_started) return;
    // stop() снимал имя с сети — возвращаем за тем же экземпляром (D10).
    network._rebind(this);
    if (_incoming.isClosed) {
      _incoming = StreamController<MeshLinkConnection>.broadcast();
    }
    _started = true;
  }

  @override
  Future<void> stop() async {
    _started = false;
    network._unbind(endpointName);
    if (!_incoming.isClosed) await _incoming.close();
  }

  @override
  Future<MeshLinkConnection> connect(
    MeshLinkEndpoint endpoint, {
    Duration timeout = const Duration(seconds: 5),
  }) {
    if (!_started) {
      return Future.error(
          const MeshLinkUnreachableException('link is not started'));
    }
    // Future.sync: синхронный throw сети превращается в failed future.
    return Future.sync(() => network.connect(endpoint.host));
  }

  void _accept(MeshLinkConnection connection) {
    if (_started && !_incoming.isClosed) {
      _incoming.add(connection);
    } else {
      // Слушатель уже остановлен — соединение закрывается сразу.
      connection.close();
    }
  }

  String get description => 'memory:$endpointName';
}

/// Пара соединений «труба»: send одной стороны кладёт байты в поток другой.
class _MemoryPipeConnection implements MeshLinkConnection {
  final StreamController<List<int>> _myBytes =
      StreamController<List<int>>.broadcast();
  final String _description;
  bool _closed = false;

  _MemoryPipeConnection._(this._description);

  static (_MemoryPipeConnection, _MemoryPipeConnection) pair(
      String descA, String descB) {
    final a = _MemoryPipeConnection._(descA);
    final b = _MemoryPipeConnection._(descB);
    a._peer = b;
    b._peer = a;
    return (a, b);
  }

  // Прямая ссылка на пира (устанавливается в pair).
  _MemoryPipeConnection? _peer;

  @override
  Stream<List<int>> get bytes => _myBytes.stream;

  @override
  Future<void> get done => _myBytes.done;

  @override
  Future<void> send(List<int> bytes) async {
    if (_closed) {
      throw const MeshLinkClosedException();
    }
    final peer = _peer;
    if (peer == null || peer._closed) {
      throw const MeshLinkClosedException();
    }
    peer._myBytes.add(bytes);
  }

  @override
  Future<void> close() async {
    if (_closed) return;
    _closed = true;
    final peer = _peer;
    if (peer != null && !peer._closed) {
      await peer.close();
    }
    if (!_myBytes.isClosed) await _myBytes.close();
  }

  @override
  String get description => _description;
}
