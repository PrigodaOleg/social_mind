/// WhisperSttEngine — реализация [SttEngine] над whisper.cpp через
/// воркер-изолят (шаг 17, дизайн 2.7/3.4). Выполняется в изоляте:
/// UI-изолят получает только результат. Доступность — модель на диске.
///
/// Приватность (раздел 5): on-device всегда; логи движка текст не печатают.
library;

import 'dart:io' show Platform;


import 'stt_engine.dart';
import 'stt_model_store.dart';
import 'stt_worker.dart';

int sttThreads() => Platform.numberOfProcessors < kMaxThreads
    ? Platform.numberOfProcessors
    : kMaxThreads;

class WhisperSttEngine implements SttEngine {
  WhisperSttEngine({
    required SttModelStore modelStore,
    Future<SttWorker> Function()? workerFactory,
    String? modelName,
  })  : _modelStore = modelStore,
        _workerFactory = workerFactory ?? SttWorker.spawn,
        _modelName = modelName;

  final SttModelStore _modelStore;
  final Future<SttWorker> Function() _workerFactory;
  final String? _modelName;
  SttWorker? _worker;
  SttCancel? _activeCancel;

  /// Модель: явная или дефолт по RAM (спайк 8.4: < 6 ГБ → base).
  Future<String> get model async => _modelName ?? await _modelStore.defaultModelName();

  @override
  String get id => 'whisper.cpp';

  /// Имя модели для metaJson.stt.model (атрибуция RTF/RSS фермы, 8.4).
  @override
  Future<String?> modelTag() async => model;

  @override
  bool get onDeviceOnly => true;

  @override
  Future<bool> available() async =>
      await _modelStore.has(await model);

  @override
  Future<SttResult> transcribe(SttRequest request, SttCancel cancel) async {
    final name = await model;
    final modelPath = await _modelStore.pathFor(name);
    if (modelPath == null) {
      return SttResult(error: SttError.modelCorrupt, lang: request.language);
    }
    _worker ??= await _workerFactory();
    try {
      await _worker!.ensureInit(modelPath);
    } catch (error) {
      return SttResult(error: SttError.modelCorrupt, lang: request.language);
    }
    _activeCancel = cancel;
    try {
      final output = await _worker!.transcribe(
        pcm: request.pcm16k,
        language: request.language,
        uiLanguage: request.uiLanguage,
        threads: sttThreads(),
        cancel: cancel,
      );
      if (output == null) {
        return SttResult(error: SttError.cancelled, lang: request.language);
      }
      return SttResult(
        text: output.text,
        segments: output.segments,
        lang: output.lang,
        confidence: output.confidence,
        engineMs: output.engineMs,
      );
    } catch (error) {
      return SttResult(error: SttError.decode, lang: request.language);
    } finally {
      _activeCancel = null;
    }
  }

  @override
  void cancelCurrent() {
    _activeCancel?.cancel();
    _worker?.abort();
  }

  /// Освободить контекст (конец очереди — дергает стадия/конвейер).
  Future<void> dispose() async {
    await _worker?.dispose();
    _worker = null;
  }
}
