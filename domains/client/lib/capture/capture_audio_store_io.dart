import 'dart:io';
import 'dart:typed_data';

import 'package:path_provider/path_provider.dart';

import 'capture_audio_store.dart';

/// IO-реализация (Android/iOS/macOS): файлы `<Application Support>/thoughts/`
/// под логическим путём `thoughts/<id>.wav`. Каталог создаётся лениво,
/// при первой записи. Прод-вход через [createPlatformAudioStore].
class IoCaptureAudioStore extends CaptureAudioStore {
  Directory? _root;

  Future<Directory> _resolve() async {
    final existing = _root;
    if (existing != null) return existing;
    final support = await getApplicationSupportDirectory();
    final root = Directory('${support.path}${Platform.pathSeparator}thoughts');
    await root.create(recursive: true);
    _root = root;
    return root;
  }

  File _fileFor(Directory root, String logicalPath) {
    // logicalPath - 'thoughts/<id>.wav'; хвост после 'thoughts/' - имя файла.
    final name = logicalPath.split('/').last;
    return File('${root.path}${Platform.pathSeparator}$name');
  }

  @override
  Future<String> save(String logicalPath, Uint8List bytes) async {
    final file = _fileFor(await _resolve(), logicalPath);
    await file.writeAsBytes(bytes, flush: true);
    return file.path;
  }

  /// Абсолютный путь для плагина записи; каталог (`_resolve`) создаётся
  /// до старта - плагин каталоги не создаёт и путь не резолвит.
  @override
  Future<String?> recordingPath(String logicalPath) async =>
      _fileFor(await _resolve(), logicalPath).path;

  @override
  Future<Uint8List?> read(String logicalPath) async {
    try {
      final file = _fileFor(await _resolve(), logicalPath);
      if (!await file.exists()) return null;
      return await file.readAsBytes();
    } catch (_) {
      // Каталог не резолвится (ранний старт, отказ ОС) - исходника нет.
      return null;
    }
  }

  @override
  Future<bool> has(String logicalPath) async {
    try {
      final file = _fileFor(await _resolve(), logicalPath);
      return await file.exists();
    } catch (_) {
      return false;
    }
  }

  @override
  Future<void> delete(String logicalPath) async {
    try {
      final file = _fileFor(await _resolve(), logicalPath);
      if (await file.exists()) await file.delete();
    } catch (_) {
      // Нет файла / нет каталога - удалять нечего.
    }
  }

  @override
  Future<String?> url(String logicalPath) async {
    final file = _fileFor(await _resolve(), logicalPath);
    return await file.exists() ? file.path : null;
  }
}

CaptureAudioStore createPlatformAudioStore() => IoCaptureAudioStore();
