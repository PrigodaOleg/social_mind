/// Каталог ggml-моделей whisper (шаг 17, дизайн 3.6, решение Q2): on-demand
/// (не в бандле), URL + SHA-256 запинены в коде, small — по Wi-Fi по
/// умолчанию, дефолт по RAM (спайк 8.4: RSS small ≈ 563 МБ — на
/// устройствах < 6 ГБ RAM дефолт base).
///
/// Единственная сеть шага — скачивание публичной модели (RG1/раздел 5:
/// пользовательских данных в ней нет). Файлы/сеть — платформенно-зависимая
/// часть [SttModelStore]: условный импорт (web — заглушка, D13: движка на
/// web нет, загрузка модели туда не доходит).
library;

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

/// Порог «small может упираться в лимиты LMK» (спайк 8.4, R3).
const int kSmallModelMinRamMb = 6144;

/// RAM устройства (МБ) — платформенная часть; null — определить не
/// удалось (не Android): дефолт small (Q7).
typedef SttRamMbProvider = Future<int?> Function();

/// Каталог моделей — платформенно-зависимая реализация (dart:io / web).
/// Имена API одинаковы в обеих ветках условного импорта.
abstract class SttModelStoreCommon {
  SttModelStoreCommon({
    Future<bool> Function()? isWifi,
    SttRamMbProvider? ramMb,
    List<SttModelSpec>? catalog,
  })  : _isWifi = isWifi,
        _ramMb = ramMb,
        _catalog = catalog ?? kSttModels;

  final Future<bool> Function()? _isWifi;
  final SttRamMbProvider? _ramMb;
  final List<SttModelSpec> _catalog;

  SttModelSpec specFor(String name) => _catalog.firstWhere(
      (m) => m.name == name,
      orElse: () => _catalog.first);

  /// Дефолт по RAM (спайк 8.4 корректировка 2): RAM < 6 ГБ → base,
  /// иначе small (Q7); RAM неизвестна → small.
  Future<String> defaultModelName() async {
    final ramMb = _ramMb;
    final ram = ramMb == null ? await deviceRamMb() : await ramMb();
    if (ram != null && ram < kSmallModelMinRamMb) return 'base-q5_1';
    return 'small-q5_1';
  }

  Future<int?> deviceRamMb() async => null;

  Future<bool> wifiAllowed(SttModelSpec spec) async {
    final check = _isWifi;
    if (check == null) return true;
    try {
      return await check();
    } catch (_) {
      return true; // не блокировать загрузку ложным «не Wi-Fi»
    }
  }
}
