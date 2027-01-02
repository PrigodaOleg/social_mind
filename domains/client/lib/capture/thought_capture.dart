import 'dart:async';
import 'dart:typed_data';

import 'package:flutter/foundation.dart';
import 'package:kinnee/repository/models/models.dart';
import 'package:kinnee/repository/repository.dart';
import 'package:uuid/uuid.dart';

import 'audio_capture_service.dart';
import 'capture_audio_store_factory.dart';
import 'capture_metrics.dart';
import 'thought_pipeline.dart';
import 'thought_recovery.dart';
import 'wav_header.dart';

/// Итог голосового захвата (5.2): старт записи и финализация.
enum VoiceOutcome {
  /// Запись идёт (итог [ThoughtCaptureController.startVoice]): id мысли -
  /// в `thoughtId`.
  started,

  /// Сохранено: `raw_audio` с исходником и метаданными.
  saved,

  /// Дубль короче 500 мс без маркеров отброшен молча (D13, Q4) - строка
  /// и файл удалены, UI ничего не показывает.
  discarded,

  /// Отказ старта (исключение рекордера): строка удалена, исходника нет.
  startFailed,

  /// Отказ в праве на микрофон: строки нет - лист «Нужен микрофон».
  permissionDenied,

  /// Запись не удалась: строка стала `failed` с причиной (тост,
  /// карточка «Не записалось» появится в «Мастерской»).
  failed,
}

/// Результат финализации для UI (карточка «Мысль сохранена · 1:32 · N»).
class VoiceResult {
  const VoiceResult({
    required this.outcome,
    this.thoughtId = '',
    this.durationMs = 0,
    this.markersCount = 0,
  });

  final VoiceOutcome outcome;
  final String thoughtId;
  final int durationMs;
  final int markersCount;
}

/// Конфигурация по умолчанию (D6): WAV PCM 16 кГц / mono / 16 бит
/// (32 000 Б/с = 1,92 МБ/мин). Факт может отличаться - истина в заголовке.
const kDefaultSampleRate = 16000;

/// Потолок записи (D13): 10 минут, автостоп с `endReason: limit`.
const kMaxRecordingMs = 10 * 60 * 1000;

/// Порог отброса дубля (D13/Q4): короче 500 мс без маркеров.
const kMinRecordingMs = 500;

/// Байты PCM за [kMinRecordingMs]: порог отброса по размеру (заголовок WAV
/// заведомо меньше - считаем только данные).
const kMinAudioBytes = kDefaultSampleRate * 2 * kMinRecordingMs ~/ 1000;

/// Контроллер захвата мысли (шаг 16, дизайн 5.2/7): оптимистичная строка
/// `recording` на старте, маркеры, финализация `raw_audio` на остановке,
/// текстовый захват `transcribed`. Сеть - фоном (local-first): commit
/// локальный, синк доезжает штатной очередью.
///
/// Две записи на голос (D7): `recording` на старте (оптимистично, момент
/// метрики «зажатие → commit»), финальная на остановке. Владение полями
/// (3.5): захват пишет `source`/`createdAt`/`audio*`/`endReason`/`parents`,
/// после остановки не меняет их.
class ThoughtCaptureController {
  ThoughtCaptureController({
    required Repository repository,
    AudioCaptureService? audioService,
    CaptureAudioStore? audioStore,
    CaptureMetrics? metrics,
    Stopwatch Function()? stopwatchFactory,
  })  : _repo = repository,
        _audio = audioService,
        _store = audioStore,
        metrics = metrics ?? CaptureMetrics(),
        _stopwatchFactory = stopwatchFactory ?? Stopwatch.new;

  /// Конвейер шага 17 (инъекция из app.dart): kick сразу после финальной
  /// saveModel (дизайн 2.2 - не по таймеру и не после закрытия оверлея).
  ThoughtPipeline? pipeline;

  final Repository _repo;
  AudioCaptureService? _audio;
  CaptureAudioStore? _store;
  final Stopwatch Function()? _stopwatchFactory;

  /// Метрика «тап → commit» (7).
  final CaptureMetrics metrics;

  /// Амплитуда активной записи (D12) для волны оверлея: ValueNotifier,
  /// не состояние bloc - обновления приходят из потока сервиса чаще
  /// событий UI (обновлять стейт bloc на каждый тик амплитуды нельзя).
  final ValueNotifier<double> amplitudeDbFs = ValueNotifier<double>(0);

  /// Идёт ли запись (гейт конвейера STT: во время записи новых задач нет).
  bool get isRecording => _take != null;

  /// События платформы «запись кончилась сама» (звонок/ошибка, D8):
  /// bloc подписывается на первое зажатие и финализирует.
  Stream<CaptureInterruption>? get serviceInterruptions =>
      _audio?.interruptions;

  /// Живая запись (null - захвата голосом нет). Один захват за раз:
  /// второе зажатие игнорируется.
  _VoiceTake? _take;

  /// Подписка амплитуды активной записи.
  StreamSubscription<double>? _amplitudeSub;

  /// Есть ли активный голосовой захват.

  AudioCaptureService get _service => _audio ??= RecordAudioCaptureService();

  CaptureAudioStore get _audioStore => _store ??= createPlatformAudioStore();

  /// Поток амплитуды для волны оверлея (D12); null - сервис ещё не создан
  /// (до первого зажатия волна не нужна).
  Stream<double>? get amplitudeStream => _audio?.amplitudeDbFs;

  /// Захват голоса (5.2.1): строка `recording` оптимистично (локальный
  /// commit = момент метрики) и старт рекордера. Исход различает причины
  /// отказа - UI показывает честную:
  ///   - `started` - запись идёт, id мысли в `thoughtId`;
  ///   - `permissionDenied` - строки нет, лист «Нужен микрофон»;
  ///   - `startFailed` - рекордер не стартовал, строка удалена, лист
  ///     «Не удалось начать запись» (Fold 7, test7: отказ старта прятался
  ///     за «Нужен доступ к микрофону» - грант не помогал бы);
  ///   - `failed` - локальный commit не прошёл, строка удалена;
  ///   - `discarded` - второй захват во время живого (игнор).
  /// [title] - локализованное «Личное» для нового домена, нужен только при
  /// первом захвате; [holdWatch] - секундомер, заведённый в момент зажатия
  /// кнопки - точная метрика «hold→commit».
  Future<VoiceResult> startVoice({
    required String title,
    Stopwatch? holdWatch,
  }) async {
    if (_take != null) {
      return const VoiceResult(outcome: VoiceOutcome.discarded);
    }
    final stopwatch = holdWatch ?? _stopwatchFactory!()..start();
    final granted = await _service.hasPermission();
    if (!granted) {
      // Отказ в праве: строка не создаётся (5.2.1) - лист «Нужен микрофон».
      return const VoiceResult(outcome: VoiceOutcome.permissionDenied);
    }
    final id = const Uuid().v4();
    final logicalPath = 'thoughts/$id.wav';
    final thought = RawThought(
      id: id,
      source: RawThought.sourceVoice,
      status: RawThought.statusRecording,
      createdAt: DateTime.now().toUtc(),
      audioPath: logicalPath,
      audioSampleRate: kDefaultSampleRate,
      audioChannels: 1,
    );
    final take = _VoiceTake(thought, stopwatch, _service);
    _take = take;
    int commitMs;
    try {
      // Домен/контейнер готовятся одной пачкой с мыслью (4.1.2), иначе
      // копия контейнера + мысль; локальный commit - момент метрики.
      final ensured = await _repo.ensurePersonalDomain(
        title: title,
        child: thought,
      );
      take.inboxId = ensured.inbox.id;
      // Локальная строка уже в хранилище - метрика честная.
      commitMs = stopwatch.elapsedMilliseconds;
    } catch (error) {
      _take = null;
      await _dropThought(thought, inboxId: null);
      alphaLog('capture.commit.failed', id: thought.id, error: error);
      return const VoiceResult(outcome: VoiceOutcome.failed);
    }
    try {
      // Старт записи - сразу за commit (сеть - фоном, local-first).
      // Путь для плагина - АБСОЛЮТНЫЙ, от хранилища (IO): плагин открывает
      // его как есть, без резолва и каталогов. Логический путь
      // `thoughts/<id>.wav` относителен корню процесса - на устройстве это
      // отказ старта. Web/стаб отвечают null - плагин путь игнорирует.
      final recorderPath =
          await _audioStore.recordingPath(logicalPath) ?? logicalPath;
      await _service.start(recorderPath);
    } catch (error) {
      // Отказ старта (5.2.4): строка + путь исходника - вон, причина - UI.
      _take = null;
      _stopAmplitude();
      await _dropThought(thought, inboxId: take.inboxId);
      alphaLog('capture.start.failed', id: take.thought.id, error: error);
      return const VoiceResult(outcome: VoiceOutcome.startFailed);
    }
    // Волна от реальной амплитуды (D12): подписка живёт до финализации.
    _amplitudeSub?.cancel();
    _amplitudeSub = _service.amplitudeDbFs.listen((dbFs) {
      amplitudeDbFs.value = dbFs;
    });
    metrics.record('hold', commitMs);
    return VoiceResult(outcome: VoiceOutcome.started, thoughtId: id);
  }

  /// Маркер по входу пальца в дугу (D2): `kind:atMs` с таймкодом от старта
  /// записи (секундомер стартовал после resolve `start()`).
  void addMarker(String kind) {
    final take = _take;
    if (take == null) return;
    take.markers.add('$kind:${take.stopwatch.elapsedMilliseconds}');
  }

  /// Маркеры активной записи (лента оверлея).
  List<String> get currentMarkers =>
      List.unmodifiable(_take?.markers ?? const <String>[]);

  /// Отпускание (5.2.3): стоп, чтение заголовка, финальная запись
  /// `raw_audio`. < 500 мс без маркеров - отброс молча (5.2.5).
  Future<VoiceResult> stopVoice() async {
    final take = _take;
    if (take == null) {
      return const VoiceResult(outcome: VoiceOutcome.discarded);
    }
    _take = null;
    _stopAmplitude();
    final thought = take.thought;
    AudioStopResult result;
    try {
      result = await take.service.stop();
    } catch (error) {
      // Исключение рекордера на остановке (5.3): данных нет - failed с
      // причиной (карточка «Не записалось» в «Мастерской»), файл вон.
      alphaLog('capture.stop.failed', error: error);
      await _repo.saveModel(thought.copyWith(
        status: RawThought.statusFailed,
        endReason: RawThought.endReasonError,
        markers: take.markers,
        durationMs: 0,
        audioBytes: 0,
      ));
      await _audioStore.delete(thought.audioPath);
      return VoiceResult(
        outcome: VoiceOutcome.failed,
        thoughtId: thought.id,
        markersCount: take.markers.length,
      );
    }
    final bytes = result.bytes;
    // < 500 мс без маркеров - отброс молча (строка и файл/blob, Q4):
    // порог по байтам данных (детерминирован и в тестах).
    if (bytes == null ||
        (bytes.length < kMinAudioBytes && take.markers.isEmpty)) {
      await _dropThought(thought, inboxId: take.inboxId);
      return const VoiceResult(outcome: VoiceOutcome.discarded);
    }
    // Истина - заголовок WAV (D6): длительность/фактические частота и
    // каналы; недописанные размеры чинятся (fixSizes) - данные целы.
    final fixed = WavHeader.fixSizes(bytes);
    final header = WavHeader.parse(fixed);
    final durationMs = header?.durationMs ??
        _estimateDurationMs(fixed, take.stopwatch.elapsedMilliseconds);
    // Локальный commit финальной записи: raw_audio с метаданными.
    await _repo.saveModel(thought.copyWith(
      status: RawThought.statusRawAudio,
      durationMs: durationMs,
      audioBytes: fixed.length,
      audioSampleRate: header?.sampleRate ?? kDefaultSampleRate,
      audioChannels: header?.channels ?? 1,
      markers: take.markers,
      endReason: '',
    ));
    // Исходник сохраняем после строки: не потерять запись из-за IO.
    try {
      await _audioStore.save(thought.audioPath, fixed);
    } catch (error) {
      // Файл не лег - строка остаётся raw_audio с пустым исходником;
      // карточка покажет «Исходник недоступен», шаг 17 переведёт в failed.
      alphaLog('capture.audio_save.failed', id: thought.audioPath, error: error);
    }
    metrics.record('release', take.stopwatch.elapsedMilliseconds);
    _kickPipeline(thought);
    return VoiceResult(
      outcome: VoiceOutcome.saved,
      thoughtId: thought.id,
      durationMs: durationMs,
      markersCount: take.markers.length,
    );
  }

  /// kick конвейера расшифровки (2.2/3.1): сразу за финальной saveModel
  /// (raw_audio). Приоритет - свежая мысль в голову FIFO.
  void _kickPipeline(RawThought thought) {
    try {
      unawaited(pipeline?.kick(priority: thought));
    } catch (_) {}
  }

  /// Прерывание (D8): звонок/фон/ошибка/лимит - финализировать, не терять.
  /// [endReason] - причина в документе (RawThought.endReason*).
  Future<VoiceResult> interrupt(String endReason) async {
    final take = _take;
    if (take == null) {
      return const VoiceResult(outcome: VoiceOutcome.discarded);
    }
    _take = null;
    _stopAmplitude();
    final thought = take.thought;
    AudioStopResult result;
    try {
      result = await take.service.stop();
    } catch (_) {
      result = const AudioStopResult(bytes: null);
    }
    final bytes = result.bytes;
    if (bytes == null || bytes.length < kMinAudioBytes) {
      // Данных нет/только заголовок - failed с причиной (5.3).
      await _repo.saveModel(thought.copyWith(
        status: RawThought.statusFailed,
        endReason: endReason,
        markers: take.markers,
        durationMs: 0,
        audioBytes: 0,
      ));
      await _audioStore.delete(thought.audioPath);
      return VoiceResult(
        outcome: VoiceOutcome.failed,
        thoughtId: thought.id,
        durationMs: 0,
        markersCount: take.markers.length,
      );
    }
    final fixed = WavHeader.fixSizes(bytes);
    final header = WavHeader.parse(fixed);
    await _repo.saveModel(thought.copyWith(
      status: RawThought.statusRawAudio,
      durationMs: header?.durationMs ??
          _estimateDurationMs(fixed, take.stopwatch.elapsedMilliseconds),
      audioBytes: fixed.length,
      audioSampleRate: header?.sampleRate ?? kDefaultSampleRate,
      audioChannels: header?.channels ?? 1,
      markers: take.markers,
      endReason: endReason,
    ));
    try {
      await _audioStore.save(thought.audioPath, fixed);
    } catch (error) {
      alphaLog('capture.audio_save_interrupt.failed', id: thought.audioPath, error: error);
    }
    metrics.record('interrupt', take.stopwatch.elapsedMilliseconds);
    _kickPipeline(thought);
    return VoiceResult(
      outcome: VoiceOutcome.saved,
      thoughtId: thought.id,
      durationMs: header?.durationMs ?? 0,
      markersCount: take.markers.length,
    );
  }

  /// Текстовый захват (6.1): одна запись, сразу `transcribed`. Пустой
  /// текст модель не создаёт.
  Future<RawThought?> saveText(String text, {required String title}) async {
    final trimmed = text.trim();
    if (trimmed.isEmpty) return null;
    final stopwatch = _stopwatchFactory!()..start();
    final thought = RawThought(
      source: RawThought.sourceText,
      status: RawThought.statusTranscribed,
      createdAt: DateTime.now().toUtc(),
      text: trimmed,
    );
    await _repo.ensurePersonalDomain(title: title, child: thought);
    metrics.record('text', stopwatch.elapsedMilliseconds);
    return thought;
  }

  /// Отбросить мысль целиком (5.2.4/5.2.5): исходник, ссылка в контейнере
  /// (tombstone children/<id>, как при удалении пользователем 4.5) и сама
  /// строка. Строка несинхронизирована - чистится и ЛОКАЛЬНО: deleteModel
  /// ставит удаление в очередь синка, без немедленной чистки «отброшенный»
  /// дубль оставался бы в хранилище (и в children контейнера) до ближайшего
  /// цикла.
  Future<void> _dropThought(RawThought thought, {String? inboxId}) async {
    await _audioStore.delete(thought.audioPath);
    if (inboxId != null && inboxId.isNotEmpty) {
      final inbox = _repo.getModel<ThoughtInbox>(inboxId);
      if (inbox != null && inbox.children.containsKey(thought.id)) {
        final inboxCopy = inbox.copyWith();
        inboxCopy.unlink(to: thought);
        await _repo.saveModels([inboxCopy]);
      }
    }
    _repo.deleteModel(thought);
    await _repo.localStorage.deleteItem(thought.id);
  }

  /// Погасить подписку амплитуды (финализация). Отмена не awaited:
  /// подписка перестаёт доставлять события синхронно, а Future cancel()
  /// (root-зона/broadcast) под FakeAsync не возобновляется и вешал бы
  /// финализацию (диагностика шага 16).
  void _stopAmplitude() {
    _amplitudeSub?.cancel();
    _amplitudeSub = null;
    amplitudeDbFs.value = 0;
  }

  /// Хранилище аудио контроллера: тот же инстанс у «Мастерской» (блок
  /// опрашивает доступность исходников на ЭТОМ устройстве), у плеера
  /// карточки и у тестов (фейк-проверки файла/blob).
  CaptureAudioStore get audioStore => _audioStore;

  /// Тестам: ветка восстановления прерванной записи (та же, что в
  /// ThoughtRecovery.run).
  @visibleForTesting
  Future<void> testRecover(RawThought thought) =>
      ThoughtRecovery.recoverRecording(_repo, _audioStore, thought);

  /// Длительность без заголовка (web): размер / (частота·каналы·2 байта);
  /// подозрительно малый размер - секундомер.
  int _estimateDurationMs(Uint8List bytes, int elapsedMs) {
    final dataBytes = bytes.length < 44 ? 0 : bytes.length - 44;
    final bytesPerMs = kDefaultSampleRate * 1 * 2 / 1000;
    final bySize = dataBytes ~/ bytesPerMs;
    return bySize > 0 ? bySize : elapsedMs;
  }

  /// Удаление мысли пользователем (4.5): tombstone ссылки в контейнере,
  /// deleteModel, исходник - сразу (local-first). Строка чистится и
  /// локально (deleteModel ставит удаление в очередь синка - без этого
  /// документ оставался бы в хранилище до ближайшего цикла).
  Future<void> deleteThought(ThoughtInbox inbox, RawThought thought) async {
    final inboxCopy = inbox.copyWith();
    inboxCopy.unlink(to: thought);
    await _repo.saveModels([inboxCopy]);
    await _audioStore.delete(thought.audioPath);
    _repo.deleteModel(thought);
    await _repo.localStorage.deleteItem(thought.id);
  }
}

/// Активная голосовая запись: модель (строка `recording`), секундомер от
/// resolve `start()`, маркеры в памяти (на остановке - одной записью).
class _VoiceTake {
  _VoiceTake(this.thought, this.stopwatch, this.service);

  final RawThought thought;
  final Stopwatch stopwatch;
  final AudioCaptureService service;
  final List<String> markers = <String>[];

  /// Контейнер захвата (заполняется после ensure).
  String inboxId = '';
}
