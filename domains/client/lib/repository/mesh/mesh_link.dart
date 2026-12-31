/// Линк MeshStorage (шаг 51, D11/раздел 10): байтовый канал между двумя
/// идентичностями. Линк не знает ни про кластеры, ни про репозиторий —
/// только упорядоченные байты в обе стороны. Это оставляет дверь открытой
/// для WebRTC/libp2p-реализаций в v3.
///
/// Реализация v1 — LAN: TCP + UDP-маяк (`LanMeshLink`, dart:io через
/// условный импорт; на web линк недоступен). Для тестов — MemoryMeshLink
/// (mesh_link_memory.dart): те же интерфейсы, один процесс.
library;

import 'dart:async';

import 'mesh_protocol.dart';

export 'lan_link_stub.dart' if (dart.library.io) 'lan_link_io.dart'
    show LanMeshLink, MeshBeacon;

/// Адрес конечной точки линка. Для LAN — host:port; для memory-линка —
/// логическое имя в host.
class MeshLinkEndpoint {
  final String host;
  final int port;

  const MeshLinkEndpoint(this.host, [this.port = 0]);

  @override
  String toString() => port == 0 ? host : '$host:$port';

  @override
  bool operator ==(Object other) =>
      other is MeshLinkEndpoint && other.host == host && other.port == port;

  @override
  int get hashCode => Object.hash(host, port);
}

/// Заметка маяка: адрес источника и разобранный payload. Нейтральный тип
/// (без dart:io) — хранилище не зависит от платформенного I/O.
class MeshBeaconSighting {
  final String sourceAddress;
  final MeshBeaconPayload payload;

  const MeshBeaconSighting({
    required this.sourceAddress,
    required this.payload,
  });
}

/// Линк/соединение закрылось (send/close после close, поток кончился).
class MeshLinkClosedException implements Exception {
  const MeshLinkClosedException();
  @override
  String toString() => 'MeshLinkClosedException';
}

/// Соединение — упорядоченный байтовый канал. Форматирование в кадры,
/// рукопожатие и шифрование — выше (mesh_protocol/mesh_secure).
abstract class MeshLinkConnection {
  /// Поток входящих байтов. Заканчивается при закрытии соединения.
  Stream<List<int>> get bytes;

  /// Завершается при закрытии/потере соединения (в т.ч. по своей команде).
  Future<void> get done;

  Future<void> send(List<int> bytes);

  Future<void> close();

  /// Человекочитаемое описание (логи).
  String get description;
}

/// Линк: слушатель входящих соединений + исходящие подключения.
abstract class MeshLink {
  /// Имя линка для логов: 'lan', 'memory', ...
  String get name;

  /// Порт слушателя, если линк его открывает (LAN); иначе null.
  int? get listenPort;

  bool get isStarted;

  /// Начинает слушать (идемпотентно).
  Future<void> start();

  /// Останавливает слушатель и закрывает соединения линка.
  Future<void> stop();

  /// Входящие соединения (после [start]).
  Stream<MeshLinkConnection> get incoming;

  /// Исходящее подключение. Бросает [MeshLinkUnreachableException], если
  /// конечная точка недоступна.
  Future<MeshLinkConnection> connect(
    MeshLinkEndpoint endpoint, {
    Duration timeout = const Duration(seconds: 5),
  });

  /// Локальный адрес в LAN (для QR-оффера сопряжения, D6): первый не-loopback
  /// IPv4 интерфейса. null - адреса нет (оффер без адреса сопрягается только
  /// по маяку); линк без собственных адресов возвращает null.
  Future<String?> localLanAddress();
}

/// Конечная точка недоступна (нет слушателя, сеть недоступна).
class MeshLinkUnreachableException implements Exception {
  final String message;
  const MeshLinkUnreachableException([this.message = 'unreachable']);
  @override
  String toString() => 'MeshLinkUnreachableException($message)';
}
