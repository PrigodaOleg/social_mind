/// Реализация лоадера моделей для dart:io-платформ (Android/iOS/десктоп):
/// файлы, HttpClient, потоковый SHA-256 (190 МБ не держим в RAM — R3),
/// атомарный rename после хеша. Выбирается условным импортом
/// (`stt_model_store.dart`); на web не компилируется вовсе.
library;

import 'dart:io';

import 'package:crypto/crypto.dart';
import 'package:flutter/foundation.dart';
import 'package:path_provider/path_provider.dart';

import 'stt_models.dart';

class SttModelStore extends SttModelStoreCommon {
  SttModelStore({
    super.isWifi,
    super.ramMb,
    super.catalog,
    Future<Directory> Function()? directory,
  })  : _directory = directory ?? _defaultDirectory;

  final Future<Directory> Function() _directory;
  HttpClient? _client;
  bool _downloading = false;

  final stateNotifier = ValueNotifier<SttModelState>(const SttModelState());

  SttModelState get state => stateNotifier.value;

  static Future<Directory> _defaultDirectory() =>
      getApplicationSupportDirectory();

  Future<Directory> _modelsDir() async {
    final dir = await _directory();
    final models = Directory('${dir.path}${Platform.pathSeparator}stt-models');
    if (!models.existsSync()) models.createSync(recursive: true);
    return models;
  }

  Future<String?> pathFor(String name) async {
    final file = File(
        '${(await _modelsDir()).path}${Platform.pathSeparator}ggml-$name.bin');
    return file.existsSync() ? file.path : null;
  }

  Future<bool> has(String name) async => await pathFor(name) != null;

  @override
  Future<int?> deviceRamMb() async {
    try {
      final lines = await File('/proc/meminfo').readAsLines();
      for (final line in lines) {
        if (line.startsWith('MemTotal:')) {
          final kb = int.tryParse(
              line.split(RegExp(r'\s+')).where((p) => p.isNotEmpty).skip(1).first);
          if (kb != null) return kb ~/ 1024;
        }
      }
    } catch (_) {}
    return null;
  }

  /// Загрузка: поток → `<file>.part` → SHA-256 (стримом) → атомарный
  /// rename. Хеш не сошёлся → файл удалён, состояние `corrupt` (3.6.4).
  /// Обрыв → `.part` остаётся, повтор с нуля (возобновление — v1.1).
  /// Параллельный download — no-op (guard).
  Future<void> download(String name) async {
    if (_downloading) return;
    _downloading = true;
    try {
      final spec = specFor(name);
      final dir = await _modelsDir();
      final partFile =
          File('${dir.path}${Platform.pathSeparator}${spec.fileName}.part');
      final finalFile =
          File('${dir.path}${Platform.pathSeparator}ggml-$name.bin');
      if (finalFile.existsSync()) return;

      if (!await wifiAllowed(spec)) {
        stateNotifier.value = const SttModelState(error: 'wifi-only');
        return;
      }
      stateNotifier.value = const SttModelState(downloading: true, progress: 0);
      final request =
          await (_client ??= HttpClient()).getUrl(Uri.parse(spec.url));
      final response = await request.close();
      if (response.statusCode != 200) {
        stateNotifier.value =
            SttModelState(error: 'http ${response.statusCode}');
        return;
      }
      final sink = partFile.openWrite();
      var received = 0;
      try {
        await for (final chunk in response) {
          received += chunk.length;
          sink.add(chunk);
          stateNotifier.value = SttModelState(
            downloading: true,
            progress: spec.bytes > 0 ? (received * 100 ~/ spec.bytes) : 0,
          );
        }
        await sink.flush();
        await sink.close();
      } catch (_) {
        try {
          await sink.close();
        } catch (_) {}
        stateNotifier.value =
            SttModelState(error: 'download interrupted at $received');
        return;
      }
      // Потоковый хеш (R3: 190 МБ не в RAM).
      final digest = await sha256.bind(partFile.openRead()).first;
      if (digest.toString() != spec.sha256) {
        // Битый файл — удалить, состояние corrupt (3.6.4).
        try {
          await partFile.delete();
        } catch (_) {}
        stateNotifier.value = const SttModelState(corrupt: true);
        return;
      }
      // Атомарный rename (одна ФС — .part рядом с финалом).
      await partFile.rename(finalFile.path);
      stateNotifier.value = const SttModelState(progress: 100);
    } catch (error) {
      stateNotifier.value = SttModelState(error: '$error');
    } finally {
      _downloading = false;
    }
  }

  /// Удалить модель (свободное место / смена модели — PR 2).
  Future<void> delete(String name) async {
    final path = await pathFor(name);
    if (path == null) return;
    try {
      await File(path).delete();
    } catch (_) {}
  }
}
