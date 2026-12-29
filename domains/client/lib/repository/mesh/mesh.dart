/// MeshStorage v1 (шаг 51): p2p канал доставки конвертов между своими
/// устройствами. Отдельный класс (НЕ адаптер `RemoteStorage`); контракт
/// «доставлено или исключение» (D3). Баррель слоя.
///
/// Детали дизайна — отчёт шага 51 (разделы 2.2, 10): отдельный класс,
/// пары ключей у устройств, отправитель фильтрует + получатель валидирует,
/// кадры с типом и версией, v1 LAN-only, слои не зависят от типов данных
/// репозитория.
library;

export 'mesh_compute.dart';
export 'mesh_link.dart'; // в нём же условный экспорт LanMeshLink/MeshBeacon
export 'mesh_link_memory.dart';
export 'mesh_protocol.dart';
export 'mesh_secure.dart';
export 'mesh_storage.dart';
