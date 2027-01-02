// RFC #211, D2/D4: семейство ColdBlobProvider - тонкие адаптеры над облачными
// API. Номинанта «ColdBlobProvider» (решение владельца по ревью PR #237):
// это провайдер блобов ХОЛОДНОГО контура - шифрованный CAS-архив копии
// (KCB1-блоки в cas/, манифесты в manifests/), НЕ рабочее хранилище и не
// локальное блоб-хранилище захвата (CaptureAudioStore). Это НЕ RemoteStorage
// (не документный синк-транспорт) и не MeshStorage: адаптер знает только
// пути-байты, ни моделей, ни репозитория
// (тот же принцип, что «транспорт не знает имён полей моделей»).
// WebDAV/S3/OAuth/файловый движки - PR-3/4/5; здесь контракт,
// MemoryColdBlobProvider для тестов и раскладка облака (D4).
library;

import 'dart:typed_data';

import 'package:hashlib/hashlib.dart';

/// Раскладка облака (D4): истина - неизменяемые `manifests/<seq>-<hash>.enc`
/// (CAS), `manifest.enc` - лишь кэш-указатель; `cas/ab/<hash>.blob` - блоки,
/// имя = SHA-256 файла целиком; `tmp/` - незавершённая загрузка.
class ColdCloudLayout {
  static String casPath(String blobHashHex) {
    assert(blobHashHex.length == 64, 'blob hash - hex sha256');
    return 'cas/${blobHashHex.substring(0, 2)}/$blobHashHex.blob';
  }

  static String manifestPath(int seq, String manifestHashHex) =>
      'manifests/${seq.toString().padLeft(12, '0')}-$manifestHashHex.enc';

  static const pointerPath = 'manifest.enc';
}

/// Пять примитивов блоб-хранилища ХОЛОДНОГО контура (D2): get/put/replacePointer/list/delete.
///
/// Контракт: [put] и [replacePointer] возвращают только после ответа
/// сервера (как у RemoteStorage #117 - «запись подтверждена или брошено
/// исключение»); сетевые/неизвестные ошибки - исключение.
abstract class ColdBlobProvider {
  /// Байты по пути или null (файла нет).
  Future<Uint8List?> get(String path);

  /// Записать файл. Пути CAS-блоков неизменяемы: содержимое по одному пути
  /// не перезаписывается (D4).
  Future<void> put(String path, List<int> bytes);

  /// Обновить указатель с проверкой CAS: [ifMatchHex] - hex SHA-256 текущих
  /// байт указателя, который клиент видел; хэш не совпал (чужое устройство
  /// уже публиковало) - false без записи (D10 шаг 6-7: перечитать, слить,
  /// повторить). null - без проверки (провайдеры без If-Match: просто PUT).
  Future<bool> replacePointer(String path, List<int> bytes,
      {String? ifMatchHex});

  /// Пути с префиксом [prefix], по возрастанию.
  Future<List<String>> list(String prefix);

  /// Удалить файл (GC, D15). Файла нет - не ошибка.
  Future<void> delete(String path);
}

/// In-memory реализация для тестов PR-1/PR-2 (контур, гонка устройств D10).
class MemoryColdBlobProvider implements ColdBlobProvider {
  /// path -> байты.
  final Map<String, List<int>> files = {};

  /// Счётчик попыток replacePointer (тесты гонок/отказов).
  int pointerAttempts = 0;

  /// Если задан - указатель «конфликтует» этот раз (тест перечитывания).
  bool failNextPointerReplace = false;

  List<int>? _bytesOf(String path) => files[path];

  String _etag(List<int> bytes) => sha256.convert(bytes).hex();

  @override
  Future<Uint8List?> get(String path) async {
    final bytes = _bytesOf(path);
    return bytes == null ? null : Uint8List.fromList(bytes);
  }

  @override
  Future<void> put(String path, List<int> bytes) async {
    files[path] = List<int>.from(bytes);
  }

  @override
  Future<bool> replacePointer(String path, List<int> bytes,
      {String? ifMatchHex}) async {
    pointerAttempts += 1;
    if (failNextPointerReplace) {
      failNextPointerReplace = false;
      return false;
    }
    if (ifMatchHex != null) {
      final current = _bytesOf(path);
      if (current != null && _etag(current) != ifMatchHex) return false;
    }
    files[path] = List<int>.from(bytes);
    return true;
  }

  @override
  Future<List<String>> list(String prefix) async {
    return (files.keys.where((p) => p.startsWith(prefix)).toList()..sort());
  }

  @override
  Future<void> delete(String path) async {
    files.remove(path);
  }
}
