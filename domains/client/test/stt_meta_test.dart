import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:kinnee/stt/stt_meta.dart';

// Ключ metaJson.stt (шаг 17, дизайн 4.1, Q6): набор ровно по контракту,
// RMW сохраняет чужие ключи, v обязателен, неизвестные поля игнорируются.
void main() {
  group('SttMeta', () {
    test('toJson - ровно контрактный набор', () {
      final meta = const SttMeta(
        engine: 'whisper.cpp',
        model: 'small-q5_1',
        lang: 'ru',
        ms: 18300,
        durMs: 61000,
        p: 0.86,
        seg: 14,
        attempt: 1,
      ).toJson();
      expect(
        meta.keys.toSet(),
        {'v', 'engine', 'model', 'lang', 'ms', 'durMs', 'p', 'seg', 'attempt'},
      );
      expect(meta['v'], kSttMetaVersion);
    });

    test('ошибка - без lang/model, с error', () {
      final meta = const SttMeta(
        engine: 'whisper.cpp',
        attempt: 1,
        error: 'nospeech',
        ms: 120,
      ).toJson();
      expect(meta.containsKey('lang'), isFalse);
      expect(meta.containsKey('model'), isFalse);
      expect(meta['error'], 'nospeech');
    });

    test('write - RMW сохраняет чужой ключ (cls шага 18)', () {
      const original =
          '{"cls":{"kind":"task"},"stt":{"v":1,"engine":"whisper.cpp","attempt":1}}';
      final written = SttMeta.write(
          original,
          const SttMeta(
              engine: 'whisper.cpp', model: 'base-q5_1', attempt: 2));
      final map = jsonDecode(written) as Map;
      expect((map['cls'] as Map)['kind'], 'task');
      expect((map['stt'] as Map)['attempt'], 2);
      expect((map['stt'] as Map)['model'], 'base-q5_1');
    });

    test('read - форма документа 4.1', () {
      const doc =
          '{"stt":{"v":1,"engine":"whisper.cpp","model":"small-q5_1","lang":"ru","ms":18300,"durMs":61000,"p":0.86,"seg":14,"attempt":1}}';
      final meta = SttMeta.read(doc)!;
      expect(meta.v, 1);
      expect(meta.engine, 'whisper.cpp');
      expect(meta.model, 'small-q5_1');
      expect(meta.lang, 'ru');
      expect(meta.ms, 18300);
      expect(meta.durMs, 61000);
      expect(meta.p, closeTo(0.86, 1e-9));
      expect(meta.seg, 14);
      expect(meta.attempt, 1);
    });

    test('read - без metaJson -> null; битая -> null (не роняет разбор)',
        () {
      expect(SttMeta.read(''), isNull);
      expect(SttMeta.read(null), isNull);
      expect(SttMeta.read('not json {'), isNull);
      expect(SttMeta.read('{"other":1}'), isNull);
    });

    test('fromJson - документ клиента 18 читает клиент 17 и наоборот '
        '(неизвестный ключ stt игнорируется)', () {
      final meta = SttMeta.fromJson({
        'v': 2,
        'engine': 'apple',
        'unknownFutureField': 42,
        'attempt': 3,
      });
      expect(meta.v, 2);
      expect(meta.attempt, 3);
    });

    test('write поверх пустой/битой меты даёт валидный JSON', () {
      final written = SttMeta.write('', const SttMeta(engine: 'x', attempt: 1));
      expect(jsonDecode(written), isA<Map>());
      final broken = SttMeta.write(
          'oops', const SttMeta(engine: 'x', attempt: 1));
      expect(jsonDecode(broken), isA<Map>());
    });
  });
}
