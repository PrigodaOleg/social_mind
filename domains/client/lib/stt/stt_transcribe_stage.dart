/// Стадия расшифровки (шаг 17, дизайн 3.5): `from = 'raw_audio'`.
///
/// Алгоритм 3.5: заявка (`transcribing` + attempt+1, той же записью) →
/// чтение → PCM (3.4) → пред-чек энергии (тишина → failed/nospeech ДО
/// Init, D11) → engine.transcribe (язык — резолвер 2.8) → отмена →
/// raw_audio; сбой при attempt < 3 → raw_audio с бэкофом, иначе
/// failed/decode; успех → перечитать (результат выброшен, если строка
/// исчезла или статус ≠ transcribing) → transcribed + transcript +
/// metaJson.stt (RMW). Нет исходника/движка → false, документ не тронут.
library;

import 'dart:math' as math;

import 'package:flutter/foundation.dart';
import 'package:kinnee/capture/capture_audio_store.dart';
import 'package:kinnee/capture/thought_pipeline.dart';
import 'package:kinnee/repository/models/models.dart';

import 'stt_engine.dart';
import 'stt_language.dart';
import 'stt_meta.dart';
import 'stt_selector.dart';
import 'wav_pcm.dart';

/// Бэкоф повторяемого сбоя: 1/5/30 мин в памяти (дизайн 3.5.7).
const List<int> kRetryBackoffMinutes = [1, 5, 30];

/// После N неудач — failed/decode (не бэкоф).
const int kMaxAttempts = 3;

class TranscribeStage extends ThoughtStage {
  TranscribeStage({
    required SttEngineSelector selector,
    required CaptureAudioStore audioStore,
    SttSettings Function()? settingsProvider,
    SttLanguageResolver resolver = const SttLanguageResolver(),
    ValueNotifier<bool>? modelMissingSignal,
    String uiLanguage = 'ru',
    DateTime Function()? clock,
  })  : _selector = selector,
        _audioStore = audioStore,
        _settings = settingsProvider ?? (() => const SttSettings()),
        _resolver = resolver,
        _modelMissing = modelMissingSignal,
        _uiLanguage = uiLanguage,
        _now = clock ?? DateTime.now;

  final SttEngineSelector _selector;
  final CaptureAudioStore _audioStore;
  final SttSettings Function() _settings;
  final SttLanguageResolver _resolver;
  final ValueNotifier<bool>? _modelMissing;
  final String _uiLanguage;
  final DateTime Function() _now;

  @override
  String get from => RawThought.statusRawAudio;

  @override
  String get name => 'transcribe';

  /// Время последнего сбоя по мысли (для бэкофа) — в памяти.
  final Map<String, DateTime> _lastFailure = {};

  /// Модель активной задачи (мета/бэкоф-записи).
  String _currentModel = '';

  /// Текущие задачи (для abort конвейера): cancel + движок — флаг шима
  /// доходит до натива (D9), не только до Dart-стороны.
  final Map<String, _ActiveTask> _cancels = {};

  @override
  void abort(String thoughtId) {
    final active = _cancels.remove(thoughtId);
    if (active == null) return;
    active.cancel.cancel();
    active.engine.cancelCurrent();
  }

  @override
  Future<bool> process(ThoughtStageContext context) async {
    final thought = context.thought;
    if (thought.status != RawThought.statusRawAudio) return false;
    if (thought.source != RawThought.sourceVoice) return false;

    // 3.5.2: нет исходника на этом устройстве → документ не трогаем (D6).
    if (thought.audioPath.isEmpty) return false;
    final hasSource = await _audioStore.has(thought.audioPath);
    if (!hasSource) return false;

    // 3.5.3: движка нет → false + сигнал UI «нет модели» (ValueNotifier,
    // не документ). Приоритет модели: дефолт лоадера (по RAM).
    final engine = await _selector.pick();
    if (engine == null) {
      _modelMissing?.value = true;
      return false;
    }

    // Бэкоф повторяемого сбоя.
    final meta0 = SttMeta.read(thought.metaJson);
    final lastFailure = _lastFailure[thought.id];
    if (lastFailure != null && meta0 != null) {
      final minutes = kRetryBackoffMinutes[
          (math.max(meta0.attempt - 1, 0)).clamp(0, kRetryBackoffMinutes.length - 1)];
      if (_now().isBefore(lastFailure.add(Duration(minutes: minutes)))) {
        return false;
      }
    }

    // 3.5.4: заявка — status: transcribing, stt.attempt + 1 (той же записью;
    // счётчик живёт в документе — переживает краш, D4).
    final meta = SttMeta.fromJson(meta0?.toJson() ?? {});
    final attempt = meta.attempt + 1;
    // Имя модели для меты (атрибуция RTF/RSS фермы) — от движка.
    String modelTag;
    try {
      modelTag = await engine.modelTag() ?? meta.model;
    } catch (_) {
      return false;
    }
    _currentModel = modelTag;
    await context.save(thought.copyWith(
      status: RawThought.statusTranscribing,
      metaJson: SttMeta.write(thought.metaJson, SttMeta(
        v: kSttMetaVersion,
        engine: engine.id,
        model: modelTag,
        attempt: attempt,
      )),
    ));

    final cancel = SttCancel();
    _cancels[thought.id] = _ActiveTask(cancel, engine);
    try {
      // 3.5.5: чтение → PCM → пред-чек энергии (до Init, D11/спайк 8.4).
      final Uint8List bytes;
      try {
        final read = await _audioStore.read(thought.audioPath);
        if (read == null) {
          return await _revert(context, thought.id, attempt, engine.id,
              error: 'decode');
        }
        bytes = read;
      } catch (_) {
        return await _revert(context, thought.id, attempt, engine.id,
            error: 'decode');
      }
      final pcm = preparePcm16k(bytes);
      if (pcm == null) {
        return await _fail(context, thought.id, attempt, engine,
            error: SttError.decode, meta: meta);
      }
      if (pcm.isSilent) {
        return await _fail(context, thought.id, attempt, engine,
            error: SttError.nospeech, meta: meta);
      }

      // 3.5.6: расшифровка; язык подаёт резолвер (2.8).
      final request = SttRequest(
        thoughtId: thought.id,
        pcm16k: pcm.pcm16k,
        durationMs: pcm.durationMs,
        language: _resolver.requestLanguage(_settings().language),
        uiLanguage: _uiLanguage,
      );
      final result = await engine.transcribe(request, cancel);
      if (result.error == SttError.cancelled) {
        return await _revert(context, thought.id, attempt, engine.id,
            error: '');
      }
      if (result.error != null) {
        return await _fail(context, thought.id, attempt, engine,
            error: result.error!, meta: meta, durMs: pcm.durationMs);
      }

      // 2.8.3: сетка по письму — РОВНО ОДИН повтор с другим языком
      // множества, если письмо не соответствует выбранному языку.
      var finalResult = result;
      var chosenLang = _resolver.effectiveLanguage(
          _settings().language, result.lang, _uiLanguage);
      if (_settings().language == SttLanguageSetting.auto &&
          _resolver.scriptMismatch(chosenLang, finalResult.text)) {
        final retry = await engine.transcribe(
          SttRequest(
            thoughtId: thought.id,
            pcm16k: pcm.pcm16k,
            durationMs: pcm.durationMs,
            language: _resolver.otherLanguage(chosenLang),
            uiLanguage: _uiLanguage,
          ),
          cancel,
        );
        if (retry.error == null &&
            retry.text.trim().isNotEmpty) {
          finalResult = retry;
          chosenLang = _resolver.otherLanguage(chosenLang);
        }
      }

      // 3.5.8: перечитать — архив/удаление во время задачи выбрасывают
      // результат молча.
      final fresh = await context.fresh();
      if (fresh == null ||
          fresh.id != thought.id ||
          fresh.status != RawThought.statusTranscribing) {
        return true;
      }

      // 3.5.9: transcribed + transcript + metaJson.stt (RMW — чужие ключи
      // сохраняются). Пользовательские text/markers не трогаем (2.4).
      final avgP = finalResult.confidence;
      await context.save(fresh.copyWith(
        status: RawThought.statusTranscribed,
        transcript: finalResult.text,
        metaJson: SttMeta.write(fresh.metaJson, SttMeta(
          v: kSttMetaVersion,
          engine: engine.id,
          model: modelTag,
          lang: chosenLang,
          ms: finalResult.engineMs,
          durMs: pcm.durationMs,
          p: avgP,
          seg: finalResult.segments.length,
          attempt: attempt,
        )),
      ));
      _lastFailure.remove(thought.id);
      // Лог — RG1: id/длительность/движок, НИКОГДА текст.
      debugPrint('TranscribeStage: done ${thought.id} '
          'durMs=${pcm.durationMs} ms=${finalResult.engineMs} '
          'engine=${engine.id}');
      return true;
    } catch (error) {
      return await _fail(context, thought.id, attempt, engine,
          error: SttError.decode, meta: meta);
    } finally {
      _cancels.remove(thought.id);
    }
  }

  /// Повторяемый сбой → raw_audio + бэкоф; после kMaxAttempts → failed/decode.
  Future<bool> _fail(
    ThoughtStageContext context,
    String thoughtId,
    int attempt,
    SttEngine engine, {
    required SttError error,
    SttMeta? meta,
    int durMs = 0,
  }) async {
    _lastFailure[thoughtId] = _now();
    if (error == SttError.nospeech || attempt >= kMaxAttempts) {
      final fresh = await context.fresh();
      if (fresh == null || fresh.status != RawThought.statusTranscribing) {
        return true;
      }
      // Перечитываем attempt из документа (переживает краш).
      final docMeta = SttMeta.read(fresh.metaJson);
      await context.save(fresh.copyWith(
        status: RawThought.statusFailed,
        metaJson: SttMeta.write(fresh.metaJson, SttMeta(
          v: kSttMetaVersion,
          engine: engine.id,
          model: docMeta?.model ?? _currentModel,
          ms: 0,
          durMs: durMs,
          attempt: docMeta?.attempt ?? attempt,
          error: error.name,
        )),
      ));
      return true;
    }
    return await _revert(context, thoughtId, attempt, engine.id, error: '');
  }

  /// Вернуть в raw_audio (отмена, повторяемый сбой) — статус исходника,
  /// повтор на следующем kick.
  Future<bool> _revert(ThoughtStageContext context, String thoughtId,
      int attempt, String engineId, {required String error}) async {
    final fresh = await context.fresh();
    if (fresh == null || fresh.status != RawThought.statusTranscribing) {
      return true;
    }
    final docMeta = SttMeta.read(fresh.metaJson);
    await context.save(fresh.copyWith(
      status: RawThought.statusRawAudio,
      metaJson: SttMeta.write(fresh.metaJson, SttMeta(
        v: kSttMetaVersion,
        engine: engineId,
        model: docMeta?.model ?? _currentModel,
        ms: 0,
        attempt: docMeta?.attempt ?? attempt,
        error: error,
      )),
    ));
    return false;
  }
}

/// Активная задача: токен отмены + движок (abort зовёт cancelCurrent —
/// флаг C-шима, воркер сам освобождает контекст, D9).
class _ActiveTask {
  const _ActiveTask(this.cancel, this.engine);

  final SttCancel cancel;
  final SttEngine engine;
}
