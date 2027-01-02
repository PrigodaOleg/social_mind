/// Ключ `stt` в `metaJson` мысли (шаг 17, дизайн 4.1): набор по решению Q6 —
/// {v, engine, model, lang, ms, durMs, p, seg, attempt, error}, без
/// пословных таймкодов (шаг 19 добавит их аддитивно). Владелец — конвейер;
/// запись — read-modify-write: чужие ключи (в т.ч. `cls` шага 18)
/// сохраняются.
///
/// RG1/раздел 5: в мете нет текста расшифровки — только id/движок/модель/
/// язык/времена/счётчик попыток/код ошибки.
library;

import 'dart:convert';

/// Версия схемы ключа `stt`.
const int kSttMetaVersion = 1;

class SttMeta {
  const SttMeta({
    this.v = kSttMetaVersion,
    required this.engine,
    this.model = '',
    this.lang = '',
    this.ms = 0,
    this.durMs = 0,
    this.p,
    this.seg,
    required this.attempt,
    this.error = '',
  });

  /// Схема (обязателен) — старый клиент читает документ шага 18 и наоборот:
  /// незнакомые поля игнорируются, `v` отсутствует — разбор не роняем.
  final int v;

  /// 'whisper.cpp' | 'apple' | 'unavailable'.
  final String engine;

  /// 'small-q5_1' | 'base-q5_1' | локаль Apple ('ru-RU').
  final String model;

  /// Язык, которым реально сделана расшифровка ('ru' | 'en').
  final String lang;

  /// Время движка, мс.
  final int ms;

  /// Длительность аудио, мс (rtf = ms/durMs считается на лету — матрица фермы).
  final int durMs;

  /// Средняя уверенность exp(avg_logprob) (только whisper).
  final double? p;

  /// Число сегментов (только whisper).
  final int? seg;

  /// Счётчик заявок — переживает краш процесса (живёт в документе).
  final int attempt;

  /// Код ошибки: nospeech | decode | crash | modelCorrupt.
  final String error;

  /// Прочитать `stt` из строки `metaJson` (может быть пустой/битой).
  static SttMeta? read(String? metaJson) {
    if (metaJson == null || metaJson.isEmpty) return null;
    try {
      final map = jsonDecode(metaJson);
      if (map is! Map || map['stt'] is! Map) return null;
      return SttMeta.fromJson((map['stt'] as Map).cast<String, Object?>());
    } catch (_) {
      return null;
    }
  }

  factory SttMeta.fromJson(Map<String, Object?> json) => SttMeta(
        v: (json['v'] as num?)?.toInt() ?? kSttMetaVersion,
        engine: (json['engine'] ?? '') as String,
        model: (json['model'] ?? '') as String,
        lang: (json['lang'] ?? '') as String,
        ms: (json['ms'] as num?)?.toInt() ?? 0,
        durMs: (json['durMs'] as num?)?.toInt() ?? 0,
        p: (json['p'] as num?)?.toDouble(),
        seg: (json['seg'] as num?)?.toInt(),
        attempt: (json['attempt'] as num?)?.toInt() ?? 0,
        error: (json['error'] ?? '') as String,
      );

  Map<String, Object?> toJson() => {
        'v': v,
        'engine': engine,
        if (model.isNotEmpty) 'model': model,
        if (lang.isNotEmpty) 'lang': lang,
        'ms': ms,
        if (durMs > 0) 'durMs': durMs,
        if (p != null) 'p': p,
        if (seg != null) 'seg': seg,
        'attempt': attempt,
        if (error.isNotEmpty) 'error': error,
      };

  /// Записать `stt` в строку `metaJson`, сохранив чужие ключи (RMW, 2.4).
  static String write(String metaJson, SttMeta stt) {
    Map<String, Object?> root = <String, Object?>{};
    if (metaJson.isNotEmpty) {
      try {
        final decoded = jsonDecode(metaJson);
        if (decoded is Map) root = decoded.cast<String, Object?>();
      } catch (_) {
        // Битая мета — ключ stt перезаписываем, остальное не спасаем:
        // документ важнее меты.
      }
    }
    root['stt'] = stt.toJson();
    return jsonEncode(root);
  }
}
