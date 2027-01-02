import 'dart:io';
import 'dart:math' as math;
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:kinnee/capture/wav_header.dart';
import 'package:kinnee/stt/wav_pcm.dart';

// Подготовка сигнала (дизайн 3.4): mono-микс, ресемпл 48k/44.1k -> 16k
// (частота сохраняется), энергетический пред-чек - тишина/шум отсеиваются
// ДО Init (спайк 8.4: тишина «уверенно» детектируется как en).
Uint8List wavBytes(Float32List pcm, {int rate = 16000, int channels = 1}) {
  final data = Uint8List(pcm.length * channels * 2);
  final view = ByteData.sublistView(data);
  for (var i = 0; i < pcm.length; i++) {
    final v = (pcm[i].clamp(-1.0, 1.0) * 32767).round();
    for (var c = 0; c < channels; c++) {
      view.setInt16((i * channels + c) * 2, v, Endian.little);
    }
  }
  final total = 44 + data.length;
  final bytes = Uint8List(total);
  final b = ByteData.sublistView(bytes);
  void tag(int pos, String s) {
    for (var i = 0; i < 4; i++) {
      bytes[pos + i] = s.codeUnitAt(i);
    }
  }

  tag(0, 'RIFF');
  b.setUint32(4, total - 8, Endian.little);
  tag(8, 'WAVE');
  tag(12, 'fmt ');
  b.setUint32(16, 16, Endian.little);
  b.setUint16(20, 1, Endian.little);
  b.setUint16(22, channels, Endian.little);
  b.setUint32(24, rate, Endian.little);
  b.setUint32(28, rate * channels * 2, Endian.little);
  b.setUint16(32, channels * 2, Endian.little);
  b.setUint16(34, 16, Endian.little);
  tag(36, 'data');
  b.setUint32(40, data.length, Endian.little);
  bytes.setRange(44, total, data);
  return bytes;
}

void main() {
  test('preparePcm16k: 16k mono проходит как есть', () {
    final pcm = Float32List(1600);
    for (var i = 0; i < pcm.length; i++) {
      pcm[i] = 0.5 * (2 * 3.14159265 * 440 * i / 16000);
    }
    final prep = preparePcm16k(wavBytes(pcm))!;
    expect(prep.pcm16k.length, 1600);
    expect(prep.durationMs, 100);
    expect(prep.isSilent, isFalse);
  });

  test('preparePcm16k: стерео сводится в mono усреднением', () {
    final pcm = Float32List(800);
    for (var i = 0; i < pcm.length; i++) {
      pcm[i] = 0.5 * math.sin(2 * math.pi * 440 * i / 16000);
    }
    final bytes = wavBytes(pcm, channels: 2);
    final header = WavHeader.parse(bytes)!;
    expect(header.channels, 2);
    final prep = preparePcm16k(bytes)!;
    expect(prep.pcm16k, isNotEmpty);
    expect(prep.isSilent, isFalse);
  });

  test('ресемпл 48000 -> 16000 сохраняет частоту тона (sinc 16)', () {
    // Тон 440 Гц 1 с на 48 кГц: после ресемплa на 16 кГц - 440 Гц, т.е.
    // число периодов сохраняется (детект нулями через знакопеременную).
    final rate = 48000;
    final n = rate; // 1 s
    final src = Float32List(n);
    for (var i = 0; i < n; i++) {
      src[i] = 0.5 * math.sin(2 * math.pi * 440 * i / rate);
    }
    final prep = preparePcm16k(wavBytes(src, rate: rate))!;
    expect(prep.pcm16k.length, closeTo(16000, 20));
    // Считаем периоды: нулевые переходы / 2 / длительность.
    var crossings = 0;
    for (var i = 1; i < prep.pcm16k.length; i++) {
      if (prep.pcm16k[i - 1] < 0 && prep.pcm16k[i] >= 0) crossings++;
    }
    final freq = crossings / 1.0; // 1 s
    expect(freq, closeTo(440, 8));
  });

  test('ресемпл 44100 -> 16000', () {
    final rate = 44100;
    final n = rate; // 1 s
    final src = Float32List(n);
    for (var i = 0; i < n; i++) {
      src[i] = 0.5 * math.sin(2 * math.pi * 330 * i / rate);
    }
    final prep = preparePcm16k(wavBytes(src, rate: rate))!;
    var crossings = 0;
    for (var i = 1; i < prep.pcm16k.length; i++) {
      if (prep.pcm16k[i - 1] < 0 && prep.pcm16k[i] >= 0) crossings++;
    }
    expect(crossings / 1.0, closeTo(330, 8));
  });

  test('энергия: тишина и шум ниже порога - isSilent', () {
    final silence = Float32List(3200); // нули
    expect(preparePcm16k(wavBytes(silence))!.isSilent, isTrue);
    // −70 dBFS ~ 0.0003.
    final faint = Float32List(3200);
    for (var i = 0; i < faint.length; i++) {
      faint[i] = 0.0003 * math.sin(2 * math.pi * 440 * i / 16000);
    }
    expect(preparePcm16k(wavBytes(faint))!.isSilent, isTrue);
    // Шум малой амплитуды (спайк noise_2s ~0.01) - не тишина.
    final noise = Float32List(3200);
    for (var i = 0; i < noise.length; i++) {
      noise[i] = 0.01 * (i % 7 - 3) / 3.0;
    }
    expect(preparePcm16k(wavBytes(noise))!.isSilent, isFalse);
  });

  test('нечитаемый WAV - null (decode)', () {
    expect(preparePcm16k(Uint8List.fromList([1, 2, 3])), isNull);
    expect(preparePcm16k(Uint8List(44)), isNull); // нули - не RIFF
  });

  test('фикстуры test/fixtures/stt читаются (16 кГц mono)', () async {
    for (final name in ['ru_phrase', 'en_phrase', 'silence_2s', 'noise_2s']) {
      final bytes =
          await File('test/fixtures/stt/$name.wav').readAsBytes();
      final header = WavHeader.parse(bytes)!;
      expect(header.sampleRate, 16000, reason: name);
      expect(header.channels, 1, reason: name);
      final prep = preparePcm16k(bytes)!;
      expect(prep.pcm16k, isNotEmpty, reason: name);
      if (name == 'silence_2s') {
        expect(prep.isSilent, isTrue, reason: name);
      } else {
        expect(prep.isSilent, isFalse, reason: name);
      }
    }
  });
}
