import 'dart:async';
import 'dart:typed_data';

import 'package:audio_session/audio_session.dart';
import 'package:flutter/foundation.dart';
import 'package:record/record.dart';
import 'package:wakelock_plus/wakelock_plus.dart';

import 'take_bytes_io.dart' if (dart.library.html) 'take_bytes_web.dart';

/// Почему запись кончилась не по воле пользователя (для `endReason`
/// мысли; дизайн 16, 5.3): звонок/другая сессия забрала фокус,
/// смена маршрута, ошибка рекордера, потолок 10 минут.
enum CaptureInterruption { call, routeChange, error, limit }

/// Результат остановки записи: байты исходника. Фактические частота/
/// каналы берёт контроллер из заголовка WAV - «истина» в файле (D6,
/// платформа может подменить конфигурацию).
class AudioStopResult {
  const AudioStopResult({required this.bytes});

  /// Байты WAV-файла; null - взять нечего (запись не удалась, платформа
  /// не отдала файл).
  final Uint8List? bytes;
}

/// Сервис записи голоса (интерфейс для тестов): право на микрофон, старт/
/// остановка WAV (16 кГц / mono / 16 бит, D6), амплитуда волны (D12) и
/// события прерываний (D8 - прерывание = финализировать, не терять).
abstract class AudioCaptureService {
  /// Есть ли право на микрофон (первый вызов спрашивает пользователя).
  Future<bool> hasPermission();

  /// Начать запись WAV по пути [path] (16 кГц / mono / 16 бит, D6).
  ///
  /// [path] - путь ДЛЯ ПЛЕГИНА: на IO контроллер передаёт абсолютный путь
  /// файла от [CaptureAudioStore.recordingPath] (плагин открывает его как
  /// есть - без резолва и без создания каталогов; логический путь
  /// `thoughts/<id>.wav` здесь запрещён: на устройстве это отказ старта),
  /// на web плагин путь игнорирует (пишет в blob). Бросает при отказе
  /// старта (5.2.4) - это НЕ отказ в праве, контроллер различает их.
  Future<void> start(String path);

  /// Остановить запись и вернуть байты. null в [AudioStopResult.bytes] -
  /// исходника нет (лечит recoverInterrupted).
  Future<AudioStopResult> stop();

  /// Отменить запись без сохранения (отброс дубля, отказ финализации).
  Future<void> cancel();

  /// Амплитуда микрофона в dBFS (~100 мс): волна пульсирует только пока
  /// микрофон пишет (D12 - декоративная анимация врала бы при отказе).
  Stream<double> get amplitudeDbFs;

  /// Запись кончилась не по воле пользователя - финализировать (D8).
  Stream<CaptureInterruption> get interruptions;

  /// Освободить ресурсы (закрыть подписки; экран закрыт).
  Future<void> dispose();
}

/// Прод-реализация: плагин `record` + `audio_session` (потоки Android) +
/// `wakelock_plus` (экран не гаснет при удержании, 5.3).
class RecordAudioCaptureService implements AudioCaptureService {
  RecordAudioCaptureService();

  final _recorder = AudioRecorder();

  StreamController<double>? _amplitude;
  StreamSubscription<Amplitude>? _amplitudeSub;
  StreamController<CaptureInterruption>? _interruptions;
  StreamSubscription<RecordStop>? _recordStopSub;
  StreamSubscription<AudioInterruptionEvent>? _sessionSub;
  bool _disposed = false;

  /// Файл, отданный платформой без вызова stop() (iOS-прерывание, ошибка):
  /// stop() дочитывает из него.
  String? _platformStoppedPath;

  @override
  Future<bool> hasPermission() => _recorder.hasPermission();

  @override
  Future<void> start(String path) async {
    // follow: гарнитура отключилась - запись едет на дефолтный микрофон
    // с минимальной паузой в том же файле (дизайн 5.3); interruption:
    // платформа ставит запись на паузу - финализируем сами по событию
    // audio_session (Android) или onStopped (iOS).
    final config = RecordConfig(
      encoder: AudioEncoder.wav,
      sampleRate: 16000,
      numChannels: 1,
      audioRouteChange: AudioRouteChangeMode.follow,
      audioInterruption: AudioInterruptionMode.pause,
    );
    // Путь - от хранилища: IO - абсолютный путь файла (плагин открывает
    // как есть, без резолва и каталогов), web - логический (плагин его
    // игнорирует, stop() вернёт blob URL).
    await _recorder.start(config, path: path);
    _platformStoppedPath = null;
    _listenInterruptions();
    _listenAmplitude();
    _keepScreenOn(true);
  }

  void _listenInterruptions() {
    _interruptions ??= StreamController<CaptureInterruption>.broadcast();
    // iOS/macOS: платформа сама закончила take (звонок, ошибка) - берём
    // её путь и сообщаем причину (5.3).
    _recordStopSub ??= _recorder.onStopped().listen((stop) {
      if (_disposed) return;
      if (stop.reason == RecordStopReason.interruption) {
        _platformStoppedPath = stop.path;
        _interruptions!.add(CaptureInterruption.call);
      } else if (stop.reason == RecordStopReason.error) {
        _platformStoppedPath = stop.path;
        _interruptions!.add(CaptureInterruption.error);
      }
      // routeChange при follow-режиме take не заканчивает - не событие.
    });
    // Android: поток прерываний audio_session (звонок глушит микрофон без
    // события записи на части OEM - R4); на iOS сессией владеет record (R6).
    if (!kIsWeb && defaultTargetPlatform == TargetPlatform.android) {
      _subscribeAndroidInterruptions();
    }
  }

  /// Отдельный метод: подписка плагина audio_session только на Android
  /// (R14: guard по платформе - на Linux/Windows реализации нет).
  void _subscribeAndroidInterruptions() {
    () async {
      try {
        final session = await AudioSession.instance;
        _sessionSub = session.interruptionEventStream.listen((event) {
          if (_disposed || !event.begin) return;
          _interruptions?.add(CaptureInterruption.call);
        });
      } catch (_) {
        // Плагин недоступен/ОС отказала - прерывания не наблюдаются.
      }
    }();
  }

  void _listenAmplitude() {
    _amplitude ??= StreamController<double>.broadcast();
    // Подписка после старта: stream плагина опрашивает амплитуду, пока
    // запись идёт; после остановки события прекращаются сами.
    _amplitudeSub?.cancel();
    _amplitudeSub = _recorder
        .onAmplitudeChanged(const Duration(milliseconds: 100))
        .listen((amplitude) {
      if (_disposed) return;
      _amplitude!.add(amplitude.current);
    }, onError: (_) {});
  }

  @override
  Stream<double> get amplitudeDbFs =>
      (_amplitude ??= StreamController<double>.broadcast()).stream;

  @override
  Stream<CaptureInterruption> get interruptions =>
      (_interruptions ??= StreamController<CaptureInterruption>.broadcast())
          .stream;

  @override
  Future<AudioStopResult> stop() async {
    // Путь: отданный stop() или платформой (прерывание/ошибка).
    final path = await _recorder.stop() ?? _platformStoppedPath;
    _keepScreenOn(false);
    _amplitudeSub?.cancel();
    _amplitudeSub = null;
    final bytes = path == null ? null : await readTakeBytes(path);
    return AudioStopResult(bytes: bytes);
  }

  @override
  Future<void> cancel() async {
    await _recorder.cancel();
    _keepScreenOn(false);
    _amplitudeSub?.cancel();
    _amplitudeSub = null;
    _platformStoppedPath = null;
  }

  void _keepScreenOn(bool on) {
    // Экран не гаснет при удержании (5.3); плагин недоступен на части
    // платформ - MissingPluginException глотается (wakelock - UX, не данные).
    () async {
      try {
        if (on) {
          await WakelockPlus.enable();
        } else {
          await WakelockPlus.disable();
        }
      } catch (_) {}
    }();
  }

  @override
  Future<void> dispose() async {
    _disposed = true;
    try {
      if (await _recorder.isRecording()) await _recorder.cancel();
    } catch (_) {}
    await _amplitudeSub?.cancel();
    await _recordStopSub?.cancel();
    await _sessionSub?.cancel();
    await _amplitude?.close();
    await _interruptions?.close();
    _keepScreenOn(false);
  }
}
