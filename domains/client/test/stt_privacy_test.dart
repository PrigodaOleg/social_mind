import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:kinnee/capture/capture_audio_store_stub.dart';
import 'package:kinnee/repository/models/models.dart';
import 'package:kinnee/stt/stt_engine.dart';
import 'package:kinnee/stt/stt_language.dart';
import 'package:kinnee/stt/stt_meta.dart';
import 'package:kinnee/stt/stt_model_store.dart';
import 'package:kinnee/stt/stt_selector.dart';
import 'package:kinnee/stt/stt_transcribe_stage.dart';
import 'package:kinnee/stt/whisper_engine.dart';

// Приватность шага 17 (RG1 / раздел 5): только on-device движки; в логах
// lib/stt - никогда содержание (транскрипт/.text); сеть шага - только
// публичная модель.
void main() {
  group('сторож onDeviceOnly', () {
    test('все движки прод-реестра onDeviceOnly', () {
      // Реестр собирается тем же кодом, что и app.dart (forPlatform).
      final selector = SttEngineSelector.forPlatform(
          modelStore: SttModelStore());
      for (final engine in selector.engines) {
        expect(engine.onDeviceOnly, isTrue,
            reason: '${engine.id} обязан быть on-device (RG1)');
      }
    });

    test('whisper/apple/unavailable - onDeviceOnly, недоступен вне Android',
        () async {
      final whisper =
          WhisperSttEngine(modelStore: SttModelStore());
      expect(whisper.onDeviceOnly, isTrue);
      expect(whisper.id, 'whisper.cpp');
      // PR 1: движка вне Android нет - доступность false (не краш).
      expect(await const UnavailableSttEngine().available(), isFalse);
    });

    test('селектор не возвращает движок вне реестра', () async {
      final selector = SttEngineSelector(registry: []);
      expect(await selector.pick(), isNull);
    });
  });

  group('сторож логов: RG1 - содержание в логи не пишется', () {
    test('в lib/stt/** нет print/debugPrint с transcript/текстом', () {
      final dir = Directory('lib/stt');
      final offenders = <String>[];
      for (final file in dir
          .listSync(recursive: true)
          .whereType<File>()
          .where((f) => f.path.endsWith('.dart'))) {
        final lines = file.readAsLinesSync();
        for (var i = 0; i < lines.length; i++) {
          final line = lines[i];
          if (!line.contains('print(') && !line.contains('log(')) continue;
          // Лог, упоминающий содержание расшифровки, - нарушение RG1.
          if (line.contains('transcript') ||
              line.contains('.text') ||
              line.contains('segText')) {
            offenders.add('${file.path}:${i + 1}: $line');
          }
        }
      }
      expect(offenders, isEmpty);
    });

    test('мета stt не содержит текст расшифровки', () {
      final json = const SttMeta(
        engine: 'whisper.cpp',
        model: 'small-q5_1',
        lang: 'ru',
        ms: 18300,
        durMs: 61000,
        p: 0.86,
        seg: 14,
        attempt: 1,
      ).toJson();
      expect(json.containsKey('text'), isFalse);
      expect(json.containsKey('segments'), isFalse);
    });

    test('стадия пишет только статус/транскрипт/мету - поля документов '
        'v1 не несут сегментов', () {
      // Контракт Q6: набор ключей фиксирован; segments уходят sidecar'ом
      // только в шаге 19 (v1.1). Проверяем через toJson фикстуры.
      final thought = RawThought(
        source: RawThought.sourceVoice,
        status: RawThought.statusTranscribed,
        transcript: 'Купить билеты',
        metaJson: SttMeta.write(
            '',
            const SttMeta(
                engine: 'whisper.cpp',
                lang: 'ru',
                attempt: 1)),
      ).toJson();
      expect(thought.containsKey('segments'), isFalse);
    });
  });

    test('сторож импортов: lib/stt/** не импортирует local_storage/remote_storage',
        () {
      final dir = Directory('lib/stt');
      final offenders = <String>[];
      for (final file in dir
          .listSync(recursive: true)
          .whereType<File>()
          .where((f) => f.path.endsWith('.dart'))) {
        for (final line in file.readAsLinesSync()) {
          if (line.contains('local_storage') ||
              line.contains('remote_storage')) {
            offenders.add('${file.path}: $line');
          }
        }
      }
      expect(offenders, isEmpty);
    });

  test('стадия - from raw_audio, язык из настройки, не из хранилища', () {
    const settings = SttSettings(language: SttLanguageSetting.ru);
    expect(
      const SttLanguageResolver().requestLanguage(settings.language),
      'ru',
    );
    // lib/stt не знает хранилищ: селектор/стадия собираются инъекциями.
    final stage = TranscribeStage(
      selector: SttEngineSelector(registry: const []),
      audioStore: _NoAudioStore(),
    );
    expect(stage.from, RawThought.statusRawAudio);
    expect(stage.name, 'transcribe');
  });
}

class _NoAudioStore extends MemoryCaptureAudioStore {}
