import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:just_audio/just_audio.dart';

/// Минимальный плеер мысли (шаг 16, D18/Q5): play/pause + прогресс в
/// карточке. `just_audio` (тот же автор, что audio_session;
/// handleInterruptions встроен); источник - URL из [CaptureAudioStore.url]
/// (IO - путь файла, web - blob URL). На время записи плеер останавливается
/// (владелец сессии один, R6).
///
/// Обертка с интерфейсом для тестов (фейк-плеер в workshop_test): реальный
/// плагин отсутствует на Linux/Windows - факт неработоспособности даёт
/// [supported] (гвард по платформе, R14), конструктор ленивый.
abstract class ThoughtPlayer {
  /// Платформа умеет воспроизводить (Android/iOS/macOS/web).
  static bool get supported =>
      kIsWeb ||
      defaultTargetPlatform == TargetPlatform.android ||
      defaultTargetPlatform == TargetPlatform.iOS ||
      defaultTargetPlatform == TargetPlatform.macOS;

  factory ThoughtPlayer.forUrl(String url) => _JustAudioThoughtPlayer(url);

  String get url;

  /// Играет ли прямо сейчас.
  bool get playing;

  /// Длительность исходника (null - ещё не известна).
  Duration? get duration;

  /// Позиция воспроизведения.
  Duration get position;

  /// Обновления состояния (playing/position/duration) - одна подписка
  /// на карточку.
  Stream<void> get changes;

  /// Включить/выключить воспроизведение.
  Future<void> toggle();

  /// Остановить (уходит с экрана, началась запись).
  Future<void> stop();

  /// Освободить плеер.
  Future<void> dispose();
}

class _JustAudioThoughtPlayer implements ThoughtPlayer {
  _JustAudioThoughtPlayer(this.url);

  @override
  final String url;

  AudioPlayer? _player;
  final _changes = StreamController<void>.broadcast();
  StreamSubscription? _playerSub;

  bool _playing = false;
  Duration? _duration;
  Duration _position = Duration.zero;

  @override
  bool get playing => _playing;

  @override
  Duration? get duration => _duration;

  @override
  Duration get position => _position;

  @override
  Stream<void> get changes => _changes.stream;

  AudioPlayer _ensurePlayer() {
    final existing = _player;
    if (existing != null) return existing;
    final player = AudioPlayer(handleInterruptions: true);
    _player = player;
    _playerSub = player.playerStateStream.listen((state) {
      final playing = state.playing && state.processingState != ProcessingState.completed;
      if (playing != _playing || state.processingState == ProcessingState.ready) {
        _playing = playing;
        _changes.add(null);
      }
      if (state.processingState == ProcessingState.completed) {
        _playing = false;
        _changes.add(null);
      }
    });
    player.positionStream.listen((position) {
      _position = position;
      _changes.add(null);
    });
    player.durationStream.listen((duration) {
      if (duration != null) {
        _duration = duration;
        _changes.add(null);
      }
    });
    return player;
  }

  @override
  Future<void> toggle() async {
    if (!ThoughtPlayer.supported) return;
    final player = _ensurePlayer();
    if (_playing) {
      await player.pause();
      return;
    }
    await player.setUrl(url);
    await player.play();
  }

  @override
  Future<void> stop() async {
    final player = _player;
    if (player == null) return;
    await player.stop();
    _playing = false;
  }

  @override
  Future<void> dispose() async {
    await _playerSub?.cancel();
    await _player?.dispose();
    await _changes.close();
  }
}
