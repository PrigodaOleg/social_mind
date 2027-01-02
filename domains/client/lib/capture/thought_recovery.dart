import 'dart:convert';
import 'dart:typed_data';

import 'package:flutter/foundation.dart';
import 'package:kinnee/repository/models/models.dart';
import 'package:kinnee/repository/repository.dart';

import 'capture_audio_store_factory.dart';
import 'wav_header.dart';

/// Восстановление прерванных записей на старте (шаг 16, 5.3, D8 -
/// «прерывание = финализировать, не терять»). Краш/убийство процесса
/// события не дают - строка лечится на старте устройства записи:
///
///   - строки `recording` - файл на диске: данных больше заголовка -
///     починить размеры (WavHeader.fixSizes), `raw_audio` +
///     `endReason: crash` (LinearPCM переживает краш); иначе `failed`
///     + исходник вон;
///   - web: `recording` без blob в реестре (перезагрузка вкладки) -
///     `failed` + `endReason: crash` (D15).
///
/// `raw_audio` без исходника документом НЕ правится: статус не меняем
/// (решение за шагом 17), «Исходник недоступен» - производное UI
/// (`source == voice && audioPath.isNotEmpty && !store.has(audioPath)`,
/// 5.6) - чужие устройства не должны перезаписывать документ устройства
/// записи своим «нет файла».
///
/// Вызывается один раз на старте после repo.init() (из app.dart, рядом с
/// reconcileExposition). Идемпотентно, ошибок не роняет.
class ThoughtRecovery {
  ThoughtRecovery._();

  static Future<void> run(Repository repo) async {
    try {
      await _run(repo);
    } catch (error) {
      // Восстановление не роняет старт: сырые строки останутся «Прервано»
      // в UI до следующего запуска (производный признак по возрасту).
      alphaLog('capture.recovery.failed', error: error);
    }
  }

  static Future<void> _run(Repository repo) async {
    final domain = repo.personalDomain();
    final inbox = repo.thoughtInboxOf(domain);
    if (inbox == null) return;
    final thoughts = repo
        .getModels<RawThought>(inbox.children.keys.toList())
        .values
        .toList();
    if (thoughts.isEmpty) return;
    final store = createPlatformAudioStore();
    for (final thought in thoughts) {
      if (thought.status == RawThought.statusRecording) {
        await recoverRecording(repo, store, thought);
        continue;
      }
      // Шаг 17 (D15): зависшая заявка transcribing лечится здесь же -
      // только на устройстве с исходником.
      await recoverTranscribing(repo, store, thought);
    }
  }

  /// Строка `transcribing` на ЭТОМ устройстве (дизайн 6): попытка №2
  /// лечится в failed/crash (нативный крэш - сторож по attempt в документе),
  /// первая - raw_audio (повтор). Без исходника документ не трогаем.
  static Future<void> recoverTranscribing(
    Repository repo,
    CaptureAudioStore store,
    RawThought thought,
  ) async {
    if (thought.status != RawThought.statusTranscribing) return;
    bool hasSource;
    try {
      hasSource = await store.has(thought.audioPath);
    } catch (_) {
      hasSource = false;
    }
    if (!hasSource) return; // чужое устройство - не трогаем (D6)
    final attempt = _sttAttemptOf(thought);
    await repo.saveModel(thought.copyWith(
      status: attempt >= 2
          ? RawThought.statusFailed
          : RawThought.statusRawAudio,
      metaJson: attempt >= 2 ? _markCrash(thought.metaJson) : thought.metaJson,
    ));
  }

  static int _sttAttemptOf(RawThought thought) {
    try {
      final map = jsonDecode(thought.metaJson);
      if (map is Map && map['stt'] is Map) {
        return ((map['stt'] as Map)['attempt'] as num?)?.toInt() ?? 0;
      }
    } catch (_) {}
    return 0;
  }

  /// Пометить failed/crash в metaJson.stt (RMW - чужие ключи сохраняются).
  static String _markCrash(String metaJson) {
    try {
      final root = jsonDecode(metaJson);
      if (root is Map) {
        final stt = (root['stt'] is Map)
            ? Map<String, Object?>.from(root['stt'] as Map)
            : <String, Object?>{};
        stt['error'] = 'crash';
        root['stt'] = stt;
        return jsonEncode(root);
      }
    } catch (_) {}
    return metaJson;
  }

  /// Строка `recording` на ЭТОМ устройстве (устройство записи лечит строку
  /// на старте, 3.4). Контроллер дергает ту же ветку (testRecover).
  static Future<void> recoverRecording(
    Repository repo,
    CaptureAudioStore store,
    RawThought thought,
  ) async {
    Uint8List? bytes;
    try {
      bytes = await store.read(thought.audioPath);
    } catch (_) {
      bytes = null;
    }
    if (bytes == null || bytes.length <= kWavHeaderBytes) {
      // Данных нет (web-перезагрузка, отказ старта без финализации) -
      // failed + crash (5.3); строка остаётся в контейнере.
      await repo.saveModel(thought.copyWith(
        status: RawThought.statusFailed,
        endReason: RawThought.endReasonCrash,
        audioBytes: 0,
        durationMs: 0,
      ));
      await store.delete(thought.audioPath);
      return;
    }
    // Файл больше заголовка: починить размеры, raw_audio + crash (D6/D8) -
    // данные целы, заголовок недописан.
    final fixed = WavHeader.fixSizes(bytes);
    final header = WavHeader.parse(fixed);
    if (header == null || fixed.length - header.dataOffset <= kWavHeaderBytes) {
      await repo.saveModel(thought.copyWith(
        status: RawThought.statusFailed,
        endReason: RawThought.endReasonCrash,
        audioBytes: 0,
        durationMs: 0,
      ));
      return;
    }
    await repo.saveModel(thought.copyWith(
      status: RawThought.statusRawAudio,
      endReason: RawThought.endReasonCrash,
      durationMs: header.durationMs,
      audioBytes: fixed.length,
      audioSampleRate: header.sampleRate,
      audioChannels: header.channels,
    ));
    await store.save(thought.audioPath, fixed);
  }
}

/// Минимальный 44-байтный PCM-заголовок: меньше - данных нет.
const kWavHeaderBytes = 44;
