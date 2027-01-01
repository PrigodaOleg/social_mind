import 'dart:async';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:kinnee/capture/audio_capture_service.dart';
import 'package:kinnee/capture/capture_audio_store_stub.dart';
import 'package:kinnee/capture/thought_capture.dart';
import 'package:kinnee/repository/repository.dart';
import 'package:kinnee/state/capture/capture.dart';

import 'testing/memory_local_storage.dart';
import 'testing/wav_bytes.dart';

// # Причина отказа старта - честная в UI (регрессия Fold 7, сборка test7):
// зажатие при выданном гранте показывало «Нужен доступ к микрофону», хотя
// право было, а отказывал рекордер (относительный путь файлу). Контроллер
// различает исходы старта, bloc показывает каждый своей строкой и после
// отказа не остаётся «занятым» - повторное зажатие работает.

class _FakeAudioService implements AudioCaptureService {
  // Поля вместо параметров конструктора: тесты задают их каскадом.
  bool granted = true;
  Uint8List? bytes;
  Object? startError;

  int startCalls = 0;

  final _amplitude = StreamController<double>.broadcast();
  final _interruptions = StreamController<CaptureInterruption>.broadcast();

  @override
  Future<bool> hasPermission() async => granted;

  @override
  Future<void> start(String path) async {
    startCalls++;
    if (startError != null) throw startError!;
  }

  @override
  Future<AudioStopResult> stop() async => AudioStopResult(bytes: bytes);

  @override
  Future<void> cancel() async {}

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

Repository _repo() {
  final repo = Repository(localStorage: MemoryLocalStorage());
  repo.me = User(id: 'me', name: 'me', storageKey: 'remote1');
  return repo;
}

CaptureBloc _bloc(Repository repo, _FakeAudioService service) {
  return CaptureBloc(
    repository: repo,
    controller: ThoughtCaptureController(
      repository: repo,
      audioService: service,
      audioStore: MemoryCaptureAudioStore(),
    ),
    personalDomainTitle: 'Личное',
  );
}

Future<CaptureState> _holdUntilFailed(CaptureBloc bloc) async {
  bloc.add(const CaptureHoldStarted(Offset(100, 800)));
  return bloc.stream.firstWhere((s) => s.phase == CapturePhase.failed);
}

void main() {
  test('отказ старта рекордера: лист «Не удалось начать запись», не право',
      () async {
    final repo = _repo();
    final service = _FakeAudioService()
      ..startError = Exception('start failed: /thoughts/x.wav');
    final bloc = _bloc(repo, service);
    final failed = await _holdUntilFailed(bloc);
    expect(service.startCalls, 1);
    expect(failed.failure, CaptureFailure.micStart);
    expect(failed.isBusy, isFalse);
    await bloc.close();
  });

  test('отказ в праве: лист «Нужен доступ к микрофону», старт не вызван',
      () async {
    final repo = _repo();
    final service = _FakeAudioService()..granted = false;
    final bloc = _bloc(repo, service);
    final failed = await _holdUntilFailed(bloc);
    expect(service.startCalls, 0);
    expect(failed.failure, CaptureFailure.micDenied);
    await bloc.close();
  });

  test('после отказа старта bloc не занят: повторное зажатие записывает',
      () async {
    final repo = _repo();
    final service = _FakeAudioService()..startError = Exception('first');
    final bloc = _bloc(repo, service);
    final failed = await _holdUntilFailed(bloc);
    expect(failed.failure, CaptureFailure.micStart);
    expect(failed.isBusy, isFalse);

    // Второе зажатие - рекордер исправен: запись идёт, отпускание
    // сохраняет мысль.
    service
      ..startError = null
      ..bytes = buildWavBytes(
        sampleRate: 16000,
        channels: 1,
        dataBytes: 32000 * 2,
      );
    bloc.add(const CaptureHoldStarted(Offset(100, 800)));
    // Тик таймера идёт только после успешного старта (тикер заводится по
    // завершении startVoice): elapsedMs > 0 = рекордер стартовал.
    await bloc.stream
        .firstWhere((s) => s.phase == CapturePhase.recording && s.elapsedMs > 0);
    expect(service.startCalls, 2);
    bloc.add(const CapturePointerReleased());
    final saved =
        await bloc.stream.firstWhere((s) => s.phase == CapturePhase.saved);
    expect(saved.failure, CaptureFailure.none);
    expect(saved.savedDurationMs, greaterThan(0));
    await bloc.close();
  });
}
