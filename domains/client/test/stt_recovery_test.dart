import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:kinnee/capture/capture_audio_store_stub.dart';
import 'package:kinnee/capture/thought_recovery.dart';
import 'package:kinnee/repository/repository.dart';
import 'package:kinnee/stt/stt_meta.dart';

import 'testing/memory_local_storage.dart';
import 'testing/wav_bytes.dart';

// Ветка transcribing в ThoughtRecovery (шаг 17, D15): зависшая заявка на
// устройстве с исходником - attempt < 2 -> raw_audio, attempt >= 2 ->
// failed + stt.error = crash; без исходника документ не трогаем (D6).
// Результаты читаются из хранилища (стадия пишет копией).
void main() {
  Repository repo() {
    final r = Repository(localStorage: MemoryLocalStorage());
    r.me = User(id: 'me', name: 'me', storageKey: 'remote1');
    return r;
  }

  RawThought thought({String status = '', String metaJson = ''}) =>
      RawThought(
        id: 'th_rec',
        title: 'Мысль',
        source: RawThought.sourceVoice,
        status: status,
        createdAt: DateTime.utc(2027, 1, 2, 9, 0),
        audioPath: 'thoughts/th_rec.wav',
        metaJson: metaJson,
      );

  Future<RawThought?> saved(Repository r) async =>
      (await r.getModelNow<RawThought>('th_rec'));

  test('transcribing, attempt 1, исходник есть -> raw_audio', () async {
    final r = repo();
    final store = MemoryCaptureAudioStore();
    await store.save(
        'thoughts/th_rec.wav', Uint8List.fromList(List.filled(3200, 0x11)));
    await r.saveModel(thought(
      status: RawThought.statusTranscribing,
      metaJson: SttMeta.write(
          '', const SttMeta(engine: 'whisper.cpp', attempt: 1)),
    ));
    await ThoughtRecovery.recoverTranscribing(
        r, store, (await saved(r))!);
    final t = (await saved(r))!;
    expect(t.status, RawThought.statusRawAudio);
    expect(SttMeta.read(t.metaJson)!.error, isEmpty);
    expect(SttMeta.read(t.metaJson)!.attempt, 1);
  });

  test('transcribing, attempt >= 2 -> failed + stt.error = crash', () async {
    final r = repo();
    final store = MemoryCaptureAudioStore();
    await store.save(
        'thoughts/th_rec.wav', Uint8List.fromList(List.filled(3200, 0x11)));
    await r.saveModel(thought(
      status: RawThought.statusTranscribing,
      metaJson: SttMeta.write(
          '', const SttMeta(engine: 'whisper.cpp', attempt: 2)),
    ));
    await ThoughtRecovery.recoverTranscribing(
        r, store, (await saved(r))!);
    final t = (await saved(r))!;
    expect(t.status, RawThought.statusFailed);
    expect(SttMeta.read(t.metaJson)!.error, 'crash');
    // attempt переживает краш - не сброшен.
    expect(SttMeta.read(t.metaJson)!.attempt, 2);
  });

  test('transcribing без исходника (чужое устройство) - не трогаем', () async {
    final r = repo();
    final store = MemoryCaptureAudioStore(); // пусто
    await r.saveModel(thought(
      status: RawThought.statusTranscribing,
      metaJson: SttMeta.write(
          '', const SttMeta(engine: 'whisper.cpp', attempt: 2)),
    ));
    await ThoughtRecovery.recoverTranscribing(
        r, store, (await saved(r))!);
    final t = (await saved(r))!;
    expect(t.status, RawThought.statusTranscribing);
    expect(SttMeta.read(t.metaJson)!.error, isEmpty);
  });

  test('не-transcribing - пропускается', () async {
    final r = repo();
    final store = MemoryCaptureAudioStore();
    await store.save(
        'thoughts/th_rec.wav', Uint8List.fromList(List.filled(3200, 0x11)));
    await r.saveModel(thought(status: RawThought.statusRawAudio));
    await ThoughtRecovery.recoverTranscribing(
        r, store, (await saved(r))!);
    expect((await saved(r))!.status, RawThought.statusRawAudio);
  });

  test('run-ветки: recording (шаг 16) и transcribing (шаг 17) в одном прогоне',
      () async {
    final r = repo();
    final store = MemoryCaptureAudioStore();
    // recording с данными > заголовка -> raw_audio + crash (шаг 16, D8).
    final recording = thought(status: RawThought.statusRecording)
        .copyWith(audioBytes: 32000, durationMs: 1000);
    await store.save(recording.audioPath,
        buildWavBytes(sampleRate: 16000, channels: 1, dataBytes: 32000));
    await ThoughtRecovery.recoverRecording(r, store, recording);
    final recovered = (await saved(r))!;
    expect(recovered.status, RawThought.statusRawAudio);
    expect(recovered.endReason, RawThought.endReasonCrash);
    // transcribing в том же прогоне лечится независимо.
    await store.save(
        'thoughts/th_rec.wav', Uint8List.fromList(List.filled(3200, 0x11)));
    await r.saveModel(thought(
      status: RawThought.statusTranscribing,
      metaJson: SttMeta.write(
          '', const SttMeta(engine: 'whisper.cpp', attempt: 3)),
    ));
    await ThoughtRecovery.recoverTranscribing(
        r, store, (await saved(r))!);
    final t = (await saved(r))!;
    expect(t.status, RawThought.statusFailed);
    expect(SttMeta.read(t.metaJson)!.error, 'crash');
  });
}
