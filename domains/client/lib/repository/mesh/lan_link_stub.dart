/// Заглушка LAN-линка для платформ без dart:io (web). Подключается
/// условным импортом из mesh_link.dart; на web MeshStorage работает только
/// с линками без нативного I/O (например, MemoryMeshLink в тестах).
library;

import 'mesh_link.dart';

/// LAN-линк требует dart:io; на web построение бросает [UnsupportedError].
class LanMeshLink implements MeshLink {
  LanMeshLink({int requestedPort = 0}) {
    throw UnsupportedError('LanMeshLink требует dart:io (нет на web)');
  }

  @override
  String get name => 'lan';

  @override
  int? get listenPort => null;

  @override
  bool get isStarted => false;

  @override
  Future<String?> localLanAddress() async => null;

  @override
  Future<void> start() async {}

  @override
  Future<void> stop() async {}

  @override
  Stream<MeshLinkConnection> get incoming => const Stream.empty();

  @override
  Future<MeshLinkConnection> connect(
    MeshLinkEndpoint endpoint, {
    Duration timeout = const Duration(seconds: 5),
  }) async {
    throw UnsupportedError('LanMeshLink требует dart:io (нет на web)');
  }
}

/// Маяк требует dart:io; на web не существует. Члены — паритет с
/// lan_link_io.dart, чтобы типизированное использование хранилищем
/// компилировалось независимо от платформы (анализатор резолвит условный
/// импорт в заглушку — см. MeshBeacon.lastSendError/sendHealthy PR 2).
class MeshBeacon {
  int tcpPort = 0;
  List<String> labels = const [];

  /// Паритет io-реализации: диагностическая ошибка последней отправки.
  Object? lastSendError;

  /// Паритет io-реализации: отправка маяка жива.
  bool get sendHealthy => lastSendError == null;

  MeshBeacon({
    int beaconPort = 0,
    Duration? interval,
    String? broadcastAddress,
  }) {
    throw UnsupportedError('MeshBeacon требует dart:io (нет на web)');
  }

  bool get isStarted => false;

  Stream<MeshBeaconSighting> get received => const Stream.empty();

  Future<void> start() async {}

  Future<void> stop() async {}
}
