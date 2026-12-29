/// LAN-линк MeshStorage (шаг 51, D7): TCP-слушатель + UDP-маяк.
/// Реальная реализация через dart:io (подключается условным импортом из
/// mesh_link.dart). Слой не знает про репозиторий и типы данных (D11).
library;

import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'mesh_link.dart';
import 'mesh_protocol.dart';

/// TCP-соединение поверх сокета.
class LanMeshConnection implements MeshLinkConnection {
  final Socket socket;
  final StreamController<List<int>> _bytes =
      StreamController<List<int>>.broadcast();
  final Completer<void> _done = Completer<void>();

  LanMeshConnection(this.socket) {
    socket.listen(
      _bytes.add,
      onDone: () {
        if (!_bytes.isClosed) _bytes.close();
        if (!_done.isCompleted) _done.complete();
      },
      onError: (Object e) {
        meshLog('mesh lan connection error', e);
        if (!_bytes.isClosed) _bytes.close();
        if (!_done.isCompleted) _done.complete();
      },
      cancelOnError: true,
    );
  }

  @override
  Stream<List<int>> get bytes => _bytes.stream;

  @override
  Future<void> get done => _done.future;

  @override
  Future<void> send(List<int> bytes) async {
    socket.add(bytes);
    await socket.flush();
  }

  @override
  Future<void> close() async {
    try {
      await socket.flush();
    } on Object {
      // уже мертв
    }
    socket.destroy();
    if (!_done.isCompleted) _done.complete();
  }

  @override
  String get description =>
      '${socket.remoteAddress.address}:${socket.remotePort}';
}

/// LAN-линк: ServerSocket на любом интерфейсе + исходящие TCP.
/// Порядок байтов гарантирует TCP; кадры формируются выше.
class LanMeshLink implements MeshLink {
  final int requestedPort;
  ServerSocket? _server;
  bool _started = false;
  // Не final: stop() закрывает контроллер навсегда, start() пересоздаёт
  // (D10 — start/stop на одном экземпляре не убивает входящие).
  StreamController<MeshLinkConnection> _incoming =
      StreamController<MeshLinkConnection>.broadcast();
  final List<MeshLinkConnection> _connections = [];

  LanMeshLink({this.requestedPort = 0});

  @override
  String get name => 'lan';

  @override
  int? get listenPort => boundPort;

  @override
  bool get isStarted => _started;

  /// Реально забинденный порт (после [start]); 0 — не слушает.
  int get boundPort => _server?.port ?? 0;

  @override
  Stream<MeshLinkConnection> get incoming => _incoming.stream;

  @override
  Future<void> start() async {
    if (_started) return;
    if (_incoming.isClosed) {
      _incoming = StreamController<MeshLinkConnection>.broadcast();
    }
    _server = await ServerSocket.bind(
      InternetAddress.anyIPv4,
      requestedPort,
      shared: false,
    );
    _server!.listen(
      (socket) {
        final conn = LanMeshConnection(socket);
        _connections.add(conn);
        conn.done.then((_) => _connections.remove(conn));
        if (!_incoming.isClosed) _incoming.add(conn);
      },
      onDone: () {
        _server = null;
        _started = false;
      },
      onError: (Object e) => meshLog('mesh lan server error', e),
      cancelOnError: false,
    );
    _started = true;
  }

  @override
  Future<MeshLinkConnection> connect(
    MeshLinkEndpoint endpoint, {
    Duration timeout = const Duration(seconds: 5),
  }) async {
    final Socket socket;
    try {
      socket = await Socket.connect(
        endpoint.host,
        endpoint.port,
        timeout: timeout,
      );
    } on Object catch (e) {
      // Контракт линка: недоступность конечной точки — всегда
      // MeshLinkUnreachableException, не SocketException (ревью PR 1).
      throw MeshLinkUnreachableException('$e');
    }
    final conn = LanMeshConnection(socket);
    _connections.add(conn);
    conn.done.then((_) => _connections.remove(conn));
    return conn;
  }

  @override
  Future<void> stop() async {
    _started = false;
    final server = _server;
    _server = null;
    for (final c in List<MeshLinkConnection>.of(_connections)) {
      await c.close();
    }
    _connections.clear();
    await server?.close();
    if (!_incoming.isClosed) await _incoming.close();
  }
}

/// UDP-маяк: слушает широковещательные датаграммы и рассылает свои метки.
/// Только foreground (D7 — граница v1, не решение дизайна навсегда).
class MeshBeacon {
  final int beaconPort;
  final Duration interval;
  final String broadcastAddress;
  RawDatagramSocket? _socket;
  Timer? _timer;
  bool _started = false;

  int tcpPort = 0;
  List<String> labels = const [];

  MeshBeacon({
    this.beaconPort = kDefaultMeshBeaconPort,
    this.interval = const Duration(seconds: 15),
    this.broadcastAddress = '255.255.255.255',
  });

  bool get isStarted => _started;

  /// Последняя ошибка отправки маяка (reportError приходит асинхронно
  /// мимо try/catch — см. [_errorSink]); null = ошибок не было. Для
  /// диагностики сред: часть прошивок (Samsung/Knox, некоторые MIUI)
  /// блокирует UDP-send на broadcast-сокете (EPERM) — mesh продолжает
  /// работать по адресам из QR/пиров (запасной путь D7).
  Object? lastSendError;

  /// Отправка маяка жива (ошибок send не было с момента start).
  bool get sendHealthy => lastSendError == null;

  /// Порог приёма: и слушает, и может отправлять.
  Future<void> start() async {
    if (_started) return;
    await _bindWithRetry();
    // SO_BROADCAST обязателен: без него send на 255.255.255.255 молча
    // возвращает 0 — EACCES SDK гасит в микротаске reportError,
    // try/catch вокруг send не ловит (ревью №1).
    _socket!.broadcastEnabled = true;
    _started = true;
    // try/catch вокруг _send: на прошивках, блокирующих UDP-send (EPERM
    // через reportError), таймер не должен ронять зону теста/приложения.
    _send();
    _timer = Timer.periodic(interval, (_) {
      try {
        _send();
      } on Object catch (e) {
        lastSendError = e;
      }
    });
  }

  /// Bind с коротким ретраем: RawDatagramSocket.close() — void, порт
  /// освобождается асинхронно; мгновенный rebind на stop→start (D10:
  /// выход→вход) ловит EADDRINUSE. Не смогли — бросаем (как раньше),
  /// запасной путь — адрес из QR.
  Future<void> _bindWithRetry() async {
    Object? lastError;
    for (var attempt = 0; attempt < 6; attempt++) {
      try {
        _socket = await RawDatagramSocket.bind(
          InternetAddress.anyIPv4,
          beaconPort,
          reuseAddress: true,
          reusePort: false,
        );
        return;
      } on Object catch (e) {
        lastError = e;
        await Future<void>.delayed(const Duration(milliseconds: 100));
      }
    }
    throw lastError!;
  }

  void _send() {
    final socket = _socket;
    if (socket == null || labels.isEmpty || tcpPort == 0) return;
    final payload = utf8.encode(
        MeshBeaconPayload(tcpPort: tcpPort, labels: labels).encode());
    try {
      final sent = socket.send(
          payload, InternetAddress(broadcastAddress), beaconPort);
      // send не бросает: неудача — короткий возврат (0) и ошибка в
      // reportError. Логируем, чтобы маяк не умирал молча.
      if (sent < payload.length) {
        lastSendError = 'short send: $sent of ${payload.length}';
        meshLog('mesh beacon short send', 'sent $sent of ${payload.length}');
      }
    } on Object catch (e) {
      // Broadcast может быть зажат прошивкой/сетью (Samsung/MIUI EPERM) —
      // запасной путь адрес из QR/пиров (раздел «Риски»). Не роняем.
      lastSendError = e;
      meshLog('mesh beacon send failed', e);
    }
  }

  /// Поток принятых датаграмм с разобранным payload. Читает сокет:
  /// подписчик один (хранилище); до [start] поток пуст.
  Stream<MeshBeaconSighting> get received async* {
    final socket = _socket;
    if (socket == null) return;
    await for (final event in socket) {
      if (event != RawSocketEvent.read) continue;
      // Дренируем очередь датаграмм за событие: одна receive() на событие
      // теряла датаграммы при всплеске до следующего события (ревью PR 1).
      while (true) {
        final datagram = socket.receive();
        if (datagram == null) break;
        final payload = MeshBeaconPayload.tryParse(datagram.data);
        if (payload == null) continue;
        yield MeshBeaconSighting(
          sourceAddress: datagram.address.address,
          payload: payload,
        );
      }
    }
  }

  Future<void> stop() async {
    _started = false;
    _timer?.cancel();
    _timer = null;
    _socket?.close();
    _socket = null;
  }
}

/// Порт маяка по умолчанию. Сдвигается настройками в PR 2 при конфликте.
const int kDefaultMeshBeaconPort = 40715;
