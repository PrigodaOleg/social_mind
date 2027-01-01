import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:kinnee/capture/wav_header.dart';

import 'testing/wav_bytes.dart';

// # WAV-заголовок (шаг 16, 5.4): «истина» о записи и лечение недописанных
// файлов. Чистый Dart - без натива. 16 кГц / mono / 16 бит: 32 000 Б/с.

void main() {
  test('разбор 44-байтного заголовка: длительность и факты', () {
    // 1 секунда: 16000 сэмплов * 2 байта.
    final bytes = buildWavBytes(
      sampleRate: 16000,
      channels: 1,
      dataBytes: 32000,
    );
    final header = WavHeader.parse(bytes);
    expect(header, isNotNull);
    expect(header!.sampleRate, 16000);
    expect(header.channels, 1);
    expect(header.bitsPerSample, 16);
    expect(header.dataSize, 32000);
    expect(header.durationMs, 1000);
  });

  test('разбор с LIST-чанком (не 44 байта до данных)', () {
    final bytes = buildWavBytes(
      sampleRate: 16000,
      channels: 1,
      dataBytes: 16000,
      withListChunk: true,
    );
    final header = WavHeader.parse(bytes);
    expect(header, isNotNull);
    expect(header!.dataSize, 16000);
    expect(header.durationMs, 500);
    expect(header.dataOffset, greaterThan(44));
  });

  test('не WAV - null', () {
    expect(WavHeader.parse(Uint8List.fromList([1, 2, 3])), isNull);
    expect(
      WavHeader.parse(Uint8List.fromList('NOTAWAVE...'.codeUnits)),
      isNull,
    );
  });

  test('починка нулевых размеров (недописанный при краше файл)', () {
    final broken = buildWavBytes(
      sampleRate: 16000,
      channels: 1,
      dataBytes: 32000,
      zeroSizes: true,
    );
    // До починки: parse отдаёт dataSize 0 (заголовок недописан).
    final parsed = WavHeader.parse(broken);
    expect(parsed, isNotNull);
    expect(parsed!.dataSize, 0);

    final fixed = WavHeader.fixSizes(broken);
    final header = WavHeader.parse(fixed);
    expect(header, isNotNull);
    expect(header!.dataSize, 32000);
    expect(header.durationMs, 1000);
    // RIFF-размер по факту.
    expect(
      fixed[4] | (fixed[5] << 8) | (fixed[6] << 16) | (fixed[7] << 24),
      fixed.length - 8,
    );
  });

  test('починка оборванного файла (данных меньше заявленного)', () {
    final full = buildWavBytes(
      sampleRate: 16000,
      channels: 1,
      dataBytes: 32000,
    );
    // Краш оборвал запись: половина данных.
    final truncated = Uint8List.fromList(
      full.sublist(0, full.length - 16000),
    );
    final fixed = WavHeader.fixSizes(truncated);
    final header = WavHeader.parse(fixed);
    expect(header, isNotNull);
    expect(header!.dataSize, 16000);
    expect(header.durationMs, 500);
    // Данные не тронуты.
    expect(fixed.length, truncated.length);
  });

  test('уже целые размеры - те же байты (без копии)', () {
    final bytes = buildWavBytes(
      sampleRate: 16000,
      channels: 1,
      dataBytes: 32000,
    );
    final fixed = WavHeader.fixSizes(bytes);
    expect(identical(fixed, bytes), isTrue);
  });

  test('длительность: 10 минут = 19,2 МБ (потолок D13)', () {
    // Не собираем 19 МБ - считаем по формуле заголовка.
    final header = WavHeader.parse(buildWavBytes(
      sampleRate: 16000,
      channels: 1,
      dataBytes: 16000 * 2 * 600, // 600 с данных (19,2 МБ)
    ));
    expect(header!.durationMs, 600000);
    expect(header.dataSize, 16000 * 2 * 600);
  });
}
