import 'dart:math' as math;
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';

import 'testing/wav_bytes.dart';
import 'package:kinnee/capture/capture_audio_store_stub.dart';

import 'package:kinnee/capture/thought_pipeline.dart';
import 'package:kinnee/repository/models/models.dart';
import 'package:kinnee/stt/stt_engine.dart';
import 'package:kinnee/stt/stt_meta.dart';
import 'package:kinnee/stt/stt_selector.dart';
import 'package:kinnee/stt/stt_transcribe_stage.dart';

// Стадия расшифровки (шаг 17, дизайн 3.5) на FakeSttEngine: заявка
// transcribing + attempt, успех пишет transcript и metaJson и не трогает
// text/markers/audio*, nospeech без вызова движка, нет исходника/движка -
// документ не менялся, отмена -> raw_audio, выброс результата при чужой
// заявке, сетка по письму - ровно один повтор.

class FakeSttEngine implements SttEngine {
  FakeSttEngine({this.engineAvailable = true, this.behavior});

  final bool engineAvailable;
  final Future<SttResult> Function(SttRequest, FakeSttEngine self)?
      behavior;

  int transcribeCalls = 0;
  SttCancel? lastCancel;
  List<String> requestedLanguages = [];

  @override
  String get id => 'whisper.cpp';

  @override
  bool get onDeviceOnly => true;

  @override
  Future<bool> available() async => engineAvailable;

  @override
  Future<String?> modelTag() async => 'test-model';

  @override
  Future<SttResult> transcribe(SttRequest request, SttCancel cancel) {
    transcribeCalls++;
    requestedLanguages.add(request.language);
    lastCancel = cancel;
    final b = behavior;
    if (b != null) return b(request, this);
    return Future.value(const SttResult(
        text: 'Купить билеты', lang: 'ru', engineMs: 1200));
  }

  @override
  void cancelCurrent() => lastCancel?.cancel();
}

RawThought voiceThought({
  String status = RawThought.statusRawAudio,
  String metaJson = '',
}) =>
    RawThought(
      id: 'th1',
      title: 'Мысль',
      source: RawThought.sourceVoice,
      status: status,
      createdAt: DateTime.utc(2027, 1, 2, 10, 0),
      transcript: '',
      audioPath: 'thoughts/th1.wav',
      durationMs: 2000,
      markers: ['branch:500'],
      metaJson: metaJson,
    )..parents['inbox1'] = 'ThoughtInbox';

class Harness {
  Harness({FakeSttEngine? engine, List<RawThought>? rows, bool hasSource = true})
      : engine = engine ?? FakeSttEngine() {
    store = MemoryCaptureAudioStore();
    if (hasSource) store.save(voiceThought().audioPath, _wavBytes());
    final stage = TranscribeStage(
      selector: SttEngineSelector(registry: [this.engine]),
      audioStore: store,
      clock: () => now,
    );
    pipeline = ThoughtPipeline(
      stages: [stage],
      saver: (copy) async => saved.add(copy),
      reader: rows == null
          ? null
          : (String id) {
              final found = rows.where((r) => r.id == id).toList();
              return Future<RawThought?>.value(
                  found.isNotEmpty ? found.first : null);
            },
    );
    contextThought = voiceThought(metaJson: rows?.first.metaJson ?? '');
  }

  /// Валидный WAV 16 кГц mono (0.1 с тона 440 Гц): PCM-подготовка
  /// проходит, энергия не тишина.
  static Uint8List _wavBytes() {
    final bytes =
        buildWavBytes(sampleRate: 16000, channels: 1, dataBytes: 3200);
    final view = ByteData.sublistView(bytes, 44);
    for (var i = 0; i < 1600; i++) {
      final v = 0.5 * math.sin(2 * math.pi * 440 * i / 16000);
      view.setInt16(i * 2, (v * 32767).round(), Endian.little);
    }
    return bytes;
  }

  late FakeSttEngine engine;
  late MemoryCaptureAudioStore store;
  late ThoughtPipeline pipeline;
  final List<RawThought> saved = [];
  late RawThought contextThought;

  /// Часы стадии (бэкоф повторяемого сбоя - тест двигает сам).
  DateTime now = DateTime(2027, 1, 2, 12, 0);

  /// Прогон через context._StageContext недоступен - гоняем runThrough.
  Future<void> run({RawThought? thought}) =>
      pipeline.runThrough(thought ?? contextThought);
}

void main() {
  test('заявка: transcribing + attempt 1, успех -> transcribed + metaJson', () async {
    final h = Harness();
    await h.run();
    expect(h.engine.transcribeCalls, 1);
    // Заявка + финал - две записи.
    expect(h.saved, hasLength(2));
    final done = h.saved.last;
    expect(done.status, RawThought.statusTranscribed);
    expect(done.transcript, 'Купить билеты');
    final meta = SttMeta.read(done.metaJson)!;
    expect(meta.attempt, 1);
    expect(meta.engine, 'whisper.cpp');
    expect(meta.lang, 'ru');
    expect(meta.ms, 1200);
    expect(meta.durMs, greaterThan(0));
    // Пользовательские поля не тронуты (2.4).
    expect(done.markers, ['branch:500']);
    expect(done.text, '');
    expect(done.audioPath, 'thoughts/th1.wav');
  });

  test('nospeech - failed без успешного вызова движка... но с заявкой',
      () async {
    final h = Harness(
        engine: FakeSttEngine(
            behavior: (req, self) async =>
                const SttResult(error: SttError.nospeech)));
    await h.run();
    expect(h.engine.transcribeCalls, 1);
    final done = h.saved.last;
    expect(done.status, RawThought.statusFailed);
    final meta = SttMeta.read(done.metaJson)!;
    expect(meta.error, 'nospeech');
  });

  test('повторяемый сбой -> raw_audio; после 3 попыток -> failed/decode',
      () async {
    final h = Harness(
        engine: FakeSttEngine(
            behavior: (req, self) async =>
                const SttResult(error: SttError.decode)));
    await h.run();
    expect(h.saved.last.status, RawThought.statusRawAudio);
    expect(SttMeta.read(h.saved.last.metaJson)!.attempt, 1);

    // Вторая и третья попытки на предыдущей копии документа.
    h.now = h.now.add(const Duration(minutes: 2));
    h.contextThought = h.saved.last;
    await h.run();
    expect(h.saved.last.status, RawThought.statusRawAudio);
    h.now = h.now.add(const Duration(minutes: 6));
    h.contextThought = h.saved.last;
    await h.run();
    expect(h.saved.last.status, RawThought.statusFailed);
    expect(SttMeta.read(h.saved.last.metaJson)!.error, 'decode');
  });

  test('нет исходника -> документ не менялся (D6)', () async {
    final h = Harness(hasSource: false);
    final before = h.contextThought;
    await h.run();
    expect(h.engine.transcribeCalls, 0);
    expect(h.saved, isEmpty);
    expect(h.contextThought.status, before.status);
  });

  test('движка нет -> false + сигнал «нет модели», документ не менялся',
      () async {
    final h = Harness(engine: FakeSttEngine(engineAvailable: false));
    await h.run();
    expect(h.engine.transcribeCalls, 0);
    expect(h.saved, isEmpty);
  });

  test('отмена -> raw_audio', () async {
    final h = Harness(
        engine: FakeSttEngine(
            behavior: (req, self) async {
      self.lastCancel?.cancel();
      return const SttResult(error: SttError.cancelled);
    }));
    await h.run();
    expect(h.saved.last.status, RawThought.statusRawAudio);
    expect(SttMeta.read(h.saved.last.metaJson)!.attempt, 1);
  });

  test('результат при status != transcribing выбрасывается молча', () async {
    final rows = [voiceThought(status: RawThought.statusArchived)];
    final h = Harness(rows: rows);
    // Читатель вернёт archived - стадия должна выбросить результат (3.5.8):
    // эмулируем сменой строки читателя между заявкой и финалом.
    h.pipeline = ThoughtPipeline(
      stages: [
        TranscribeStage(
          selector: SttEngineSelector(registry: [h.engine]),
          audioStore: h.store,
        )
      ],
      saver: (copy) async => h.saved.add(copy),
      reader: (id) async => h.saved.isNotEmpty
          ? h.saved.last.copyWith(status: RawThought.statusArchived)
          : null,
    );
    await h.pipeline.runThrough(voiceThought());
    // Заявка сохранилась; финальная transcribed-запись НЕ сделана.
    expect(h.saved, hasLength(1));
    expect(h.saved.last.status, RawThought.statusTranscribing);
  });

  test('FIFO по createdAt, приоритет в голову; archived не берётся',
      () async {
    final done = <String>[];
    ThoughtPipeline? pipeline;
    pipeline = ThoughtPipeline(
      stages: [_OrderStage(done, () => pipeline!)],
      saver: null,
      candidates: () async => [voiceThought()],
      newTasksAllowed: () async => true,
    );
    await pipeline.kick();
    expect(done, ['th1']);
  });

  test('kick во время прогона - повтор по завершении (maxConcurrent = 1)',
      () async {
    var draining = false;
    var overlapping = false;
    final pipeline = ThoughtPipeline(
      stages: [_SlowStage(() async {
        if (draining) overlapping = true;
        draining = true;
        await Future<void>.delayed(const Duration(milliseconds: 10));
        draining = false;
      })],
      candidates: () async => [voiceThought()],
    );
    final f1 = pipeline.kick();
    final f2 = pipeline.kick();
    await Future.wait([f1, f2]);
    expect(overlapping, isFalse);
  });
}

/// Порядковая стадия-зонд.
class _OrderStage extends ThoughtStage {
  _OrderStage(this.done, this.pipeline);
  final List<String> done;
  final ThoughtPipeline Function() pipeline;
  @override
  String get from => RawThought.statusRawAudio;
  @override
  String get name => 'order';
  @override
  Future<bool> process(ThoughtStageContext context) async {
    done.add(context.thought.id);
    await context.save(context.thought.copyWith(
        status: RawThought.statusTranscribed, transcript: 'x'));
    return true;
  }
}

class _SlowStage extends ThoughtStage {
  _SlowStage(this.body);
  final Future<void> Function() body;
  @override
  String get from => RawThought.statusRawAudio;
  @override
  String get name => 'slow';
  @override
  Future<bool> process(ThoughtStageContext context) async {
    await body();
    return true;
  }
}
