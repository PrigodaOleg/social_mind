import 'dart:async';
import 'dart:typed_data';
import 'dart:ui' show Offset;

import 'dart:ui' show Offset, Size;

import 'package:flutter_test/flutter_test.dart';
import 'package:kinnee/capture/audio_capture_service.dart';
import 'package:kinnee/capture/capture_audio_store_stub.dart';
import 'package:kinnee/capture/capture_metrics.dart';
import 'package:kinnee/capture/thought_capture.dart';
import 'package:kinnee/state/capture/capture.dart';
import 'package:kinnee/repository/models/models.dart';
import 'package:kinnee/repository/repository.dart';

import 'testing/memory_local_storage.dart';
import 'testing/wav_bytes.dart';

// # Контроллер захвата (шаг 16, 8.3): фейк-сервис записи + фейк-хранилище
// аудио + MemoryLocalStorage. Фейк-таймер не нужен: порог отброса - по
// байтам WAV, секундомер - инъекцией (стоп/старт тестом).

/// Управляемый фейк сервиса записи: право, байты остановки, событие.
class FakeAudioService implements AudioCaptureService {
  FakeAudioService({this.granted = true, this.bytes, this.sampleRate = 16000});

  bool granted;
  Uint8List? bytes;
  int sampleRate;

  int startCalls = 0;
  int stopCalls = 0;
  int cancelCalls = 0;
  Object? startError;

  /// Путь, переданный рекордеру на старте (регрессия: абсолютный).
  String? startedPath;

  final _amplitude = StreamController<double>.broadcast();
  final _interruptions = StreamController<CaptureInterruption>.broadcast();

  @override
  Future<bool> hasPermission() async => granted;

  @override
  Future<void> start(String path) async {
    startCalls++;
    startedPath = path;
    if (startError != null) throw startError!;
  }

  @override
  Future<AudioStopResult> stop() async {
    stopCalls++;
    return AudioStopResult(bytes: bytes);
  }

  @override
  Future<void> cancel() async {
    cancelCalls++;
  }

  @override
  Stream<double> get amplitudeDbFs => _amplitude.stream;

  @override
  Stream<CaptureInterruption> get interruptions => _interruptions.stream;

  @override
  Future<void> dispose() async {
    await _amplitude.close();
    await _interruptions.close();
  }
}

/// Управляемый секундомер: тест двигает время сам (детерминизм).
class FakeStopwatch extends Stopwatch {
  int _elapsed = 0;
  @override
  int get elapsedMilliseconds => _elapsed;
  void advance(int ms) => _elapsed += ms;
}

Repository _repo() {
  final repo = Repository(localStorage: MemoryLocalStorage());
  repo.me = User(id: 'me', name: 'me', storageKey: 'remote1');
  return repo;
}

/// Одна секунда PCM 16кГц/mono (32 000 Б/с).
Uint8List secondOfAudio({int seconds = 1}) => buildWavBytes(
      sampleRate: 16000,
      channels: 1,
      dataBytes: 32000 * seconds,
    );

/// Старт захвата для тестов: id мысли, null - запись не началась.
Future<String?> startVoiceOf(ThoughtCaptureController controller) async {
  final result = await controller.startVoice(title: 'Личное');
  return result.outcome == VoiceOutcome.started ? result.thoughtId : null;
}

/// Хранилище, отвечающее абсолютным путём (как IO-реализация): рекордер
/// обязан получить именно его.
class _AbsolutePathStore extends MemoryCaptureAudioStore {
  @override
  Future<String?> recordingPath(String logicalPath) async =>
      '/app/support/$logicalPath';
}

void main() {
  test('оптимистичная строка recording на старте; commit = момент метрики',
      () async {
    final repo = _repo();
    final service = FakeAudioService(bytes: secondOfAudio());
    final metrics = CaptureMetrics();
    final watch = FakeStopwatch();
    final controller = ThoughtCaptureController(
      repository: repo,
      audioService: service,
      audioStore: MemoryCaptureAudioStore(),
      metrics: metrics,
      stopwatchFactory: () => watch,
    );

    final id = await startVoiceOf(controller);
    expect(id, isNotNull);
    final personal = repo.personalDomain();
    expect(personal, isNotNull);
    expect(personal!.isPersonal, isTrue);
    final inbox = repo.thoughtInboxOf(personal)!;
    final stored = repo.getModel<RawThought>(id!)!;
    expect(stored.status, RawThought.statusRecording);
    expect(stored.audioPath, 'thoughts/$id.wav');
    expect(inbox.children[id], 'RawThought');
    // Метрика «hold→commit» записана.
    expect(metrics.samples.map((s) => s.kind), contains('hold'));

    final outcome = await controller.stopVoice();
    expect(outcome.outcome, VoiceOutcome.saved);
    final finished = repo.getModel<RawThought>(id)!;
    expect(finished.status, RawThought.statusRawAudio);
    // Факты из заголовка WAV: 1 с PCM.
    expect(finished.durationMs, 1000);
    expect(finished.audioSampleRate, 16000);
    expect(finished.audioChannels, 1);
    expect(finished.audioBytes, greaterThan(32000));
    // Исходник в хранилище.
    final store = controller.audioStore as MemoryCaptureAudioStore;
    expect(await store.has('thoughts/$id.wav'), isTrue);
    // release-метрика.
    expect(metrics.samples.map((s) => s.kind), contains('release'));
  });

  test('маркеры пишутся одной записью на остановке', () async {
    final repo = _repo();
    final service = FakeAudioService(bytes: secondOfAudio(seconds: 2));
    final watch = FakeStopwatch();
    final controller = ThoughtCaptureController(
      repository: repo,
      audioService: service,
      audioStore: MemoryCaptureAudioStore(),
      stopwatchFactory: () => watch,
    );
    final id = await startVoiceOf(controller);
    watch.advance(1500);
    controller.addMarker('branch');
    watch.advance(1000);
    controller.addMarker('important');
    expect(controller.currentMarkers, ['branch:1500', 'important:2500']);
    await controller.stopVoice();
    final finished = repo.getModel<RawThought>(id!)!;
    expect(finished.markers, ['branch:1500', 'important:2500']);
    expect(finished.parsedMarkers, hasLength(2));
    expect(finished.durationMs, 2000);
  });

  test('дубль < 500 мс без маркеров отбрасывается молча', () async {
    final repo = _repo();
    final service = FakeAudioService(
      // 200 мс данных (6400 байт < порога 16000).
      bytes: buildWavBytes(sampleRate: 16000, channels: 1, dataBytes: 6400),
    );
    final controller = ThoughtCaptureController(
      repository: repo,
      audioService: service,
      audioStore: MemoryCaptureAudioStore(),
      stopwatchFactory: () => FakeStopwatch(),
    );
    final id = await startVoiceOf(controller);
    final outcome = await controller.stopVoice();
    expect(outcome.outcome, VoiceOutcome.discarded);
    // Строки нет.
    expect(repo.getModel<RawThought>(id!), isNull);
    // Файла нет.
    final store = controller.audioStore as MemoryCaptureAudioStore;
    expect(await store.has('thoughts/$id.wav'), isFalse);
    // Личный домен создан (захват был), но пуст.
    final inbox = repo.thoughtInboxOf(repo.personalDomain());
    expect(inbox!.children, isEmpty);
  });

  test('короткий дубль С маркером сохраняется (маркеры дороже порога)',
      () async {
    final repo = _repo();
    final service = FakeAudioService(
      bytes: buildWavBytes(sampleRate: 16000, channels: 1, dataBytes: 6400),
    );
    final controller = ThoughtCaptureController(
      repository: repo,
      audioService: service,
      audioStore: MemoryCaptureAudioStore(),
      stopwatchFactory: () => FakeStopwatch(),
    );
    await startVoiceOf(controller);
    controller.addMarker('question');
    final outcome = await controller.stopVoice();
    expect(outcome.outcome, VoiceOutcome.saved);
  });

  test('прерывание звонком: raw_audio с endReason: call', () async {
    final repo = _repo();
    final service = FakeAudioService(bytes: secondOfAudio());
    final controller = ThoughtCaptureController(
      repository: repo,
      audioService: service,
      audioStore: MemoryCaptureAudioStore(),
      stopwatchFactory: () => FakeStopwatch(),
    );
    final id = await startVoiceOf(controller);
    final outcome = await controller.interrupt(RawThought.endReasonCall);
    expect(outcome.outcome, VoiceOutcome.saved);
    final finished = repo.getModel<RawThought>(id!)!;
    expect(finished.status, RawThought.statusRawAudio);
    expect(finished.endReason, RawThought.endReasonCall);
  });

  test('прерывание без данных: failed + исходник вон', () async {
    final repo = _repo();
    final service = FakeAudioService(bytes: null);
    final controller = ThoughtCaptureController(
      repository: repo,
      audioService: service,
      audioStore: MemoryCaptureAudioStore(),
      stopwatchFactory: () => FakeStopwatch(),
    );
    final id = await startVoiceOf(controller);
    final outcome = await controller.interrupt(RawThought.endReasonBackground);
    expect(outcome.outcome, VoiceOutcome.failed);
    final finished = repo.getModel<RawThought>(id!)!;
    expect(finished.status, RawThought.statusFailed);
    expect(finished.endReason, RawThought.endReasonBackground);
  });

  test('свёрнутое приложение: endReason background', () async {
    final repo = _repo();
    final service = FakeAudioService(bytes: secondOfAudio());
    final controller = ThoughtCaptureController(
      repository: repo,
      audioService: service,
      audioStore: MemoryCaptureAudioStore(),
      stopwatchFactory: () => FakeStopwatch(),
    );
    final id = await startVoiceOf(controller);
    await controller.interrupt(RawThought.endReasonBackground);
    expect(
      repo.getModel<RawThought>(id!)!.endReason,
      RawThought.endReasonBackground,
    );
  });

  test('отказ старта: строка удалена, исходника нет', () async {
    final repo = _repo();
    final service = FakeAudioService()..startError = Exception('recorder');
    final controller = ThoughtCaptureController(
      repository: repo,
      audioService: service,
      audioStore: MemoryCaptureAudioStore(),
      stopwatchFactory: () => FakeStopwatch(),
    );
    final result = await controller.startVoice(title: 'Личное');
    // Отказ старта - не право: исход startFailed (иначе UI покажет
    // «Нужен доступ к микрофону» при выданном гранте - Fold 7, test7).
    expect(result.outcome, VoiceOutcome.startFailed);
    // Личный домен создан (commit прошёл), но строки мысли нет.
    final inbox = repo.thoughtInboxOf(repo.personalDomain());
    expect(inbox!.children, isEmpty);
  });

  test('отказ в праве: строки нет, запись не стартует', () async {
    final repo = _repo();
    final service = FakeAudioService()..granted = false;
    final controller = ThoughtCaptureController(
      repository: repo,
      audioService: service,
      audioStore: MemoryCaptureAudioStore(),
      stopwatchFactory: () => FakeStopwatch(),
    );
    final result = await controller.startVoice(title: 'Личное');
    expect(result.outcome, VoiceOutcome.permissionDenied);
    expect(service.startCalls, 0);
    // Домена ещё нет - захват не начался.
    expect(repo.personalDomain(), isNull);
  });

  test('текст: одна запись, сразу transcribed', () async {
    final repo = _repo();
    final controller = ThoughtCaptureController(
      repository: repo,
      audioService: FakeAudioService(),
      audioStore: MemoryCaptureAudioStore(),
      stopwatchFactory: () => FakeStopwatch(),
    );
    final thought =
        await controller.saveText('  Купить хлеба  ', title: 'Личное');
    expect(thought, isNotNull);
    expect(thought!.status, RawThought.statusTranscribed);
    expect(thought.source, RawThought.sourceText);
    expect(thought.text, 'Купить хлеба');
    final inbox = repo.thoughtInboxOf(repo.personalDomain());
    expect(inbox!.children[thought.id], 'RawThought');
    // Пустой текст модель не создаёт.
    expect(await controller.saveText('   ', title: 'Личное'), isNull);
  });

  test('краш-восстановление: недописанный заголовок чинится (raw_audio)',
      () async {
    final repo = _repo();
    final service = FakeAudioService();
    final store = MemoryCaptureAudioStore();
    final controller = ThoughtCaptureController(
      repository: repo,
      audioService: service,
      audioStore: store,
      stopwatchFactory: () => FakeStopwatch(),
    );
    // Симулируем прошлую сессию: строка recording + оборванный файл.
    final thought = RawThought(
      id: 'crashed',
      source: RawThought.sourceVoice,
      status: RawThought.statusRecording,
      createdAt: DateTime.utc(2026, 12, 30),
      audioPath: 'thoughts/crashed.wav',
    );
    final ensured = await repo.ensurePersonalDomain(
      title: 'Личное',
      child: thought,
    );
    final truncated = Uint8List.fromList(
      secondOfAudio().sublist(0, secondOfAudio().length ~/ 2),
    );
    await store.save(thought.audioPath, truncated);

    // Recovery из контроллера: старт читает файл, чинит заголовок.
    await controller.testRecover(thought);
    final fixed = repo.getModel<RawThought>(thought.id)!;
    expect(fixed.status, RawThought.statusRawAudio);
    expect(fixed.endReason, RawThought.endReasonCrash);
    // Половина файла минус 44 байта заголовка: 15978 байт данных = 499 мс.
    expect(fixed.durationMs, inInclusiveRange(480, 500));
    expect(ensured.inbox.children[thought.id], 'RawThought');
  });

  test('краш-восстановление без данных: failed', () async {
    final repo = _repo();
    final store = MemoryCaptureAudioStore();
    final controller = ThoughtCaptureController(
      repository: repo,
      audioService: FakeAudioService(),
      audioStore: store,
      stopwatchFactory: () => FakeStopwatch(),
    );
    final thought = RawThought(
      id: 'empty',
      source: RawThought.sourceVoice,
      status: RawThought.statusRecording,
      audioPath: 'thoughts/empty.wav',
    );
    await repo.ensurePersonalDomain(title: 'Личное', child: thought);
    // Файла нет вовсе (web-перезагрузка).
    await controller.testRecover(thought);
    final fixed = repo.getModel<RawThought>(thought.id)!;
    expect(fixed.status, RawThought.statusFailed);
    expect(fixed.endReason, RawThought.endReasonCrash);
  });

  test('CaptureMetrics печатает метрику', () {
    final metrics = CaptureMetrics();
    metrics.record('text', 12);
    expect(metrics.samples.single.kind, 'text');
    expect(metrics.samples.single.ms, 12);
  });

  test('clampAnchor держит круг в безопасной зоне (Fold 7 test8)', () {
    // Палец на кнопке внизу экрана: круг не должен наезжать на нижний бар.
    final clamped = CaptureBloc.clampAnchor(
      const Offset(277, 874),
      const Size(800, 900),
      60, // бар 52 + запас
    );
    expect(clamped.dy, lessThanOrEqualTo(900 - 60 - 60));
    expect(clamped.dy, greaterThanOrEqualTo(96));
    // Метки секторов не обрезаются краями.
    expect(clamped.dx, inInclusiveRange(104, 800 - 104));
    // Якорь в центре экрана не двигается.
    expect(
      CaptureBloc.clampAnchor(
        const Offset(400, 400),
        const Size(800, 900),
        60,
      ),
      const Offset(400, 400),
    );
    // Крошечный экран: верхний кламп не уходит в минус.
    final tiny = CaptureBloc.clampAnchor(
      const Offset(5, 5),
      const Size(200, 200),
      60,
    );
    expect(tiny.dy, greaterThanOrEqualTo(96));
    expect(tiny.dx, greaterThanOrEqualTo(0));
  });

  test('второе зажатие при активной записи игнорируется', () async {
    final repo = _repo();
    final service = FakeAudioService(bytes: secondOfAudio());
    final controller = ThoughtCaptureController(
      repository: repo,
      audioService: service,
      audioStore: MemoryCaptureAudioStore(),
      stopwatchFactory: () => FakeStopwatch(),
    );
    final first = await controller.startVoice(title: 'Личное');
    final second = await controller.startVoice(title: 'Личное');
    expect(first.outcome, VoiceOutcome.started);
    expect(second.outcome, VoiceOutcome.discarded);
    expect(service.startCalls, 1);
  });

  test('рекордер получает абсолютный путь хранилища, не логический',
      () async {
    // Регрессия Fold 7 (сборка test7): плагин открывает путь как есть
    // (RandomAccessFile(path), без резолва и каталогов). Логический
    // `thoughts/<id>.wav` относителен корня процесса - на устройстве это
    // отказ старта, а в модели остаётся логический путь (D5).
    final repo = _repo();
    final service = FakeAudioService(bytes: secondOfAudio());
    final controller = ThoughtCaptureController(
      repository: repo,
      audioService: service,
      audioStore: _AbsolutePathStore(),
      stopwatchFactory: () => FakeStopwatch(),
    );
    final id = await startVoiceOf(controller);
    expect(id, isNotNull);
    expect(service.startedPath, '/app/support/thoughts/$id.wav');
    expect(service.startedPath, isNot(startsWith('thoughts/')));
    final thought = repo.getModel<RawThought>(id!)!;
    expect(thought.audioPath, 'thoughts/$id.wav');
  });

  test('хранилище без пути (web/стаб): плагину уходит логический путь',
      () async {
    final repo = _repo();
    final service = FakeAudioService(bytes: secondOfAudio());
    final controller = ThoughtCaptureController(
      repository: repo,
      audioService: service,
      audioStore: MemoryCaptureAudioStore(),
      stopwatchFactory: () => FakeStopwatch(),
    );
    final id = await startVoiceOf(controller);
    expect(id, isNotNull);
    expect(service.startedPath, 'thoughts/$id.wav');
  });
}
