import 'dart:typed_data';

import 'capture_audio_store.dart';

/// Заглушка для VM-тестов и эмуляторных сценариев (память): та же
/// семантика, что у web-реализации (реестр по логическому пути), без
/// beforeunload. Прод-код этот файл не импортирует напрямую - тесты
/// подставляют [MemoryCaptureAudioStore] в контроллер захвата.
class MemoryCaptureAudioStore extends CaptureAudioStore {
  final Map<String, Uint8List> _blobs = {};

  bool unloadWarningActive = false;

  int get liveBlobs => _blobs.length;

  @override
  Future<String> save(String logicalPath, Uint8List bytes) async {
    _blobs[logicalPath] = Uint8List.fromList(bytes);
    return 'memory://$logicalPath';
  }

  @override
  Future<Uint8List?> read(String logicalPath) async => _blobs[logicalPath];

  @override
  Future<bool> has(String logicalPath) async => _blobs.containsKey(logicalPath);

  @override
  Future<void> delete(String logicalPath) async {
    _blobs.remove(logicalPath);
  }

  @override
  Future<String?> url(String logicalPath) async =>
      _blobs.containsKey(logicalPath) ? 'memory://$logicalPath' : null;

  @override
  void setUnloadWarning(bool active) {
    unloadWarningActive = active;
  }
}

/// Условный импорт-ветка для платформ без IO и web (не встречается в
/// проде): тоже память.
CaptureAudioStore createPlatformAudioStore() => MemoryCaptureAudioStore();
