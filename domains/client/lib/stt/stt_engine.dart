/// Контракт STT-движков (шаг 17, дизайн 2.2/2.7). Запрос несёт PCM 16 кГц
/// (не путь к файлу) — натив движка не знает ни каталогов, ни модели.
/// Приватность (RG1/раздел 5): только on-device движки; содержание
/// расшифровки в логи НЕ пишется никогда (только id/длительность/движок).
library;

import 'dart:typed_data';

/// Ошибки движка (дизайн 2.7): nospeech (тишина/шум), decode (сбой
/// расшифровки/нечитаемый WAV), cancelled, unsupported, modelCorrupt.
enum SttError { nospeech, decode, cancelled, unsupported, modelCorrupt }

/// Сегмент расшифровки: текст + границы в мс + уверенность.
class SttSegment {
  const SttSegment({required this.text, this.t0Ms = 0, this.t1Ms = 0, this.p});

  final String text;
  final int t0Ms;
  final int t1Ms;

  /// Уверенность сегмента exp(avg_logprob) — только whisper.
  final double? p;
}

/// Запрос на расшифровку: [pcm16k] — моно Float32 [-1..1], 16 кГц;
/// [language] — 'auto' | 'ru' | 'en' (настройка множества, 2.8 — детект
/// выбирает только внутри {ru, en}); [uiLanguage] — запас детекта
/// (язык интерфейса приложения).
class SttRequest {
  const SttRequest({
    required this.thoughtId,
    required this.pcm16k,
    required this.durationMs,
    this.language = 'auto',
    this.uiLanguage = 'ru',
  });

  final String thoughtId;
  final Float32List pcm16k;
  final int durationMs;
  final String language;
  final String uiLanguage;
}

/// Результат: [lang] — фактический язык ('ru'|'en'), [confidence] —
/// среднее p по сегментам (только whisper), [engineMs] — время движка.
/// Ошибка движка — [error] (текст транскрипта при этом пуст).
class SttResult {
  const SttResult({
    this.text = '',
    this.segments = const [],
    this.lang = '',
    this.confidence,
    this.engineMs = 0,
    this.error,
  });

  final String text;
  final List<SttSegment> segments;
  final String lang;
  final double? confidence;
  final int engineMs;
  final SttError? error;

  bool get ok => error == null && text.trim().isNotEmpty;
}

/// Токен отмены: движок (через C-шим `kinnee_stt_abort_set`) прерывает
/// текущий `whisper_full`; воркер сам освобождает контекст (D9).
class SttCancel {
  bool _cancelled = false;

  bool get cancelled => _cancelled;

  /// Idempotent.
  void cancel() => _cancelled = true;
}

/// Движок расшифровки. Все реализации реестра обязаны быть on-device
/// (сторож-тест `stt_privacy_test`); движок с сетью появляется только
/// новым типом с явным согласием (не в v1).
abstract class SttEngine {
  /// 'whisper.cpp' | 'apple' | 'unavailable'.
  String get id;

  /// Сторож приватности: true у всех движков v1.
  bool get onDeviceOnly;

  /// Модель на диске / права / локаль on-device.
  Future<bool> available();

  /// Имя модели для `metaJson.stt.model` ('small-q5_1'/'base-q5_1'/'ru-RU');
  /// null — не фиксируется (заглушки).
  Future<String?> modelTag() async => null;

  Future<SttResult> transcribe(SttRequest request, SttCancel cancel);

  /// Прервать текущую задачу (если идёт) — флаг шима, не isolate.kill.
  void cancelCurrent();
}

/// Заглушка платформ без движка (web/desktop; iOS до PR 3): доступна
/// всегда-нет, честная подпись — расшифровки не будет (D13).
class UnavailableSttEngine implements SttEngine {
  const UnavailableSttEngine();

  @override
  String get id => 'unavailable';

  @override
  bool get onDeviceOnly => true;

  @override
  Future<bool> available() async => false;

  @override
  Future<String?> modelTag() async => null;

  @override
  Future<SttResult> transcribe(SttRequest request, SttCancel cancel) async =>
      const SttResult(error: SttError.unsupported);

  @override
  void cancelCurrent() {}
}
