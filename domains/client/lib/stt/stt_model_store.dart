/// Каталог и загрузка ggml-моделей whisper (шаг 17, дизайн 3.6, решение
/// Q2): on-demand (не в бандле), URL + SHA-256 запинены в коде, small —
/// по Wi-Fi по умолчанию, дефолт по RAM (спайк 8.4: RSS small ≈ 563 МБ —
/// на устройствах < 6 ГБ RAM дефолт base).
///
/// Единственная сеть шага — скачивание публичной модели (RG1/раздел 5:
/// пользовательских данных в ней нет).
library;

import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:crypto/crypto.dart';
import 'package:path_provider/path_provider.dart';

class SttModelSpec {
  const SttModelSpec({
    required this.name,
    required this.fileName,
    required this.bytes,
    required this.sha256,
    required this.url,
    required this.wifiOnlyByDefault,
  });

  /// 'small-q5_1' | 'base-q5_1' (значение `metaJson.stt.model`).
  final String name;
  final String fileName;
  final int bytes;
  final String sha256;
  final String url;

  /// Переключатель «только Wi-Fi»: small — по умолчанию включён,
  /// base («Быстро») — выключен (Q2).
  final bool wifiOnlyByDefault;
}

/// Публичные модели HuggingFace ggerganov/whisper.cpp; хеши сняты с файлов
/// (спайк 8.4) и запинены — файл с другим хешем удаляется (`corrupt`).
const List<SttModelSpec> kSttModels = [
  SttModelSpec(
    name: 'small-q5_1',
    fileName: 'ggml-small-q5_1.bin',
    bytes: 190085487,
    sha256: 'ae85e4a935d7a567bd102fe55afc16bb595bdb618e11b2fc7591bc08120411bb',
    url: 'https://huggingface.co/ggerganov/whisper.cpp/resolve/main/ggml-small-q5_1.bin',
    wifiOnlyByDefault: true,
  ),
  SttModelSpec(
    name: 'base-q5_1',
    fileName: 'ggml-base-q5_1.bin',
    bytes: 59707625,
    sha256: '422f1ae452ade6f30a004d7e5c6a43195e4433bc370bf23fac9cc591f01a8898',
    url: 'https://huggingface.co/ggerganov/whisper.cpp/resolve/main/ggml-base-q5_1.bin',
    wifiOnlyByDefault: false,
  ),
];

SttModelSpec sttModelByName(String name) =>
    kSttModels.firstWhere((m) => m.name == name, orElse: () => kSttModels.first);

/// Состояние загрузки для UI (PR 2): прогресс 0–100, corrupt, error.
class SttModelState {
  const SttModelState({
    this.downloading = false,
    this.progress = 0,
    this.corrupt = false,
    this.error = '',
  });

  final bool downloading;
  final int progress;
  final bool corrupt;
  final String error;

  @override
  bool operator ==(Object other) =>
      other is SttModelState &&
      other.downloading == downloading &&
      other.progress == progress &&
      other.corrupt == corrupt &&
      other.error == error;

  @override
  int get hashCode => Object.hash(downloading, progress, corrupt, error);
}

/// RAM устройства (МБ): /proc/meminfo на Android (dart:io — вне web).
/// null — определить не удалось (не Android): дефолт small (Q7).
Future<int?> deviceRamMb() async {
  if (kIsWeb) return null;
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

/// Порог «small может упираться в лимиты LMK» (спайк 8.4, R3).
const int kSmallModelMinRamMb = 6144;

class SttModelStore {
  /// [isWifi] — инъекция connectivity_plus (гейт «только Wi-Fi» для small);
  /// [ramMb] — инъекция для тестов; [directory] — каталог моделей;
  /// [catalog] — подмена каталога (фейк-сеть в тестах).
  SttModelStore({
    Future<bool> Function()? isWifi,
    Future<int?> Function()? ramMb,
    Future<Directory> Function()? directory,
    List<SttModelSpec>? catalog,
  })  : _isWifi = isWifi ?? _defaultIsWifi,
        _ramMb = ramMb ?? deviceRamMb,
        _directory = directory ?? _defaultDirectory,
        _catalog = catalog ?? kSttModels;

  final Future<bool> Function() _isWifi;
  final Future<int?> Function() _ramMb;
  final Future<Directory> Function() _directory;
  final List<SttModelSpec> _catalog;
  HttpClient? _client;

  final stateNotifier = ValueNotifier<SttModelState>(const SttModelState());

  SttModelState get state => stateNotifier.value;

  SttModelSpec specFor(String name) => _catalog.firstWhere(
      (m) => m.name == name,
      orElse: () => _catalog.first);

  Future<Directory> _modelsDir() async {
    final dir = await _directory();
    final models = Directory('${dir.path}${Platform.pathSeparator}stt-models');
    if (!models.existsSync()) models.createSync(recursive: true);
    return models;
  }

  Future<String?> pathFor(String name) async {
    final file = File('${(await _modelsDir()).path}${Platform.pathSeparator}ggml-$name.bin');
    return file.existsSync() ? file.path : null;
  }

  Future<bool> has(String name) async => await pathFor(name) != null;

  /// Дефолт по RAM (спайк 8.4 корректировка 2): RAM < 6 ГБ → base,
  /// иначе small (Q7); RAM неизвестна → small.
  Future<String> defaultModelName() async {
    final ram = await _ramMb();
    if (ram != null && ram < kSmallModelMinRamMb) return 'base-q5_1';
    return 'small-q5_1';
  }

  /// Загрузка: поток → `<file>.part` → SHA-256 → атомарный rename.
  /// Хеш не сошёлся → файл удалён, состояние `corrupt` (дизайн 3.6.4).
  /// Обрыв → `.part` остаётся, повтор с нуля (возобновление — v1.1).
  Future<void> download(String name) async {
    final spec = specFor(name);
    final dir = await _modelsDir();
    final partFile = File('${dir.path}${Platform.pathSeparator}${spec.fileName}.part');
    final finalFile = File('${dir.path}${Platform.pathSeparator}ggml-$name.bin');
    if (finalFile.existsSync()) return;

    try {
      final wifi = await _isWifi();
      if (spec.wifiOnlyByDefault && !wifi) {
        stateNotifier.value = const SttModelState(error: 'wifi-only');
        return;
      }
      stateNotifier.value = const SttModelState(downloading: true, progress: 0);
      final request = await (_client ??= HttpClient())
          .getUrl(Uri.parse(spec.url));
      final response = await request.close();
      if (response.statusCode != 200) {
        stateNotifier.value =
            SttModelState(error: 'http ${response.statusCode}');
        return;
      }
      final sink = partFile.openWrite();
      var received = 0;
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
      final bytes = await partFile.readAsBytes();
      final hash = sha256.convert(bytes).toString();
      if (hash != spec.sha256) {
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

  static Future<bool> _defaultIsWifi() async => true;

  static Future<Directory> _defaultDirectory() async {
    final support = await getApplicationSupportDirectory();
    return support;
  }
}
