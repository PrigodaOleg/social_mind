/// Подготовка сигнала для STT (шаг 17, дизайн 3.4): WAV-байты → PCM mono
/// 16 кГц Float32 + энергетический пред-чек. Чистый Dart (тестируется в
/// VM); выполняется в воркер-изоляте ДО Init модели — тишина/шум не греют
/// CPU (D11), а спайк 8.4 показал, что тишина «уверенно» детектируется как
/// en — фильтровать надо до whisper.
library;

import 'dart:math' as math;
import 'dart:typed_data';

import 'package:kinnee/capture/wav_header.dart';

const int kSttSampleRate = 16000;

/// Порог тишины: RMS/пик тише −60 dBFS → nospeech до Init (дизайн 3.4).
const double kSilenceThresholdDbfs = -60.0;

class SttPcmPreparation {
  const SttPcmPreparation({required this.pcm16k, required this.durationMs});

  final Float32List pcm16k;
  final int durationMs;

  /// Пик/тишина: true — аудио тише порога (nospeech).
  bool get isSilent {
    if (pcm16k.isEmpty) return true;
    var peak = 0.0;
    for (final s in pcm16k) {
      final a = s.abs();
      if (a > peak) peak = a;
    }
    return toDbfs(peak) < kSilenceThresholdDbfs;
  }
}

double toDbfs(double amplitude) =>
    amplitude <= 0 ? -200.0 : 20 * math.log(amplitude) / math.ln10;

/// WAV-байты → Float32 mono 16 кГц. Заголовок парсит [WavHeader] (тот же
/// парсер шага 16 — истина в заголовке, D6); 16-бит PCM → [-1..1] →
/// усреднение каналов → ресемпл к 16 кГц (sinc 16 отводов — R4: OEM может
/// подменить частоту). Нечитаемый заголовок/формат — null (decode).
SttPcmPreparation? preparePcm16k(Uint8List wavBytes) {
  final header = WavHeader.parse(wavBytes);
  if (header == null) return null;
  if (header.channels < 1 || header.sampleRate < 1) return null;
  final data = Uint8List.sublistView(wavBytes, header.dataOffset);
  final samples = ByteData.sublistView(data);
  final frames = data.length ~/ (header.channels * 2);
  if (frames <= 0) return null;

  Float32List mono;
  if (header.sampleRate == kSttSampleRate) {
    mono = Float32List(frames);
    for (var f = 0; f < frames; f++) {
      var sum = 0.0;
      for (var c = 0; c < header.channels; c++) {
        final idx = (f * header.channels + c) * 2;
        if (idx + 1 >= data.length) break;
        sum += samples.getInt16(idx, Endian.little) / 32768.0;
      }
      mono[f] = sum / header.channels;
    }
  } else {
    final monoSrc = Float32List(frames);
    for (var f = 0; f < frames; f++) {
      var sum = 0.0;
      for (var c = 0; c < header.channels; c++) {
        final idx = (f * header.channels + c) * 2;
        if (idx + 1 >= data.length) break;
        sum += samples.getInt16(idx, Endian.little) / 32768.0;
      }
      monoSrc[f] = sum / header.channels;
    }
    mono = _resampleSinc16(monoSrc, header.sampleRate, kSttSampleRate);
  }
  return SttPcmPreparation(
    pcm16k: mono,
    durationMs: header.durationMs,
  );
}

/// Ресемпл окном sinc (16 отводов, окно Ханна): частота сохраняется
/// (тест `wav_pcm_test` — тон 440 Гц до и после остаётся 440 Гц).
Float32List _resampleSinc16(
    Float32List src, int fromRate, int toRate) {
  if (fromRate == toRate || src.isEmpty) return src;
  final ratio = fromRate / toRate;
  final outLen = (src.length / ratio).floor();
  final out = Float32List(math.max(outLen, 0));
  const taps = 16;
  const half = taps ~/ 2;
  for (var i = 0; i < outLen; i++) {
    final srcPos = i * ratio;
    final center = srcPos.floor();
    var acc = 0.0;
    var norm = 0.0;
    for (var k = -half; k < half; k++) {
      final idx = center + k;
      if (idx < 0 || idx >= src.length) continue;
      final dx = srcPos - idx;
      if (dx.abs() >= 1) continue;
      // windowed-sinc: sinc(dx) * hann(dx)
      final sinc = dx == 0
          ? 1.0
          : math.sin(math.pi * dx) / (math.pi * dx);
      final hann = 0.5 + 0.5 * math.cos(math.pi * dx);
      final w = sinc * hann;
      acc += src[idx] * w;
      norm += w;
    }
    out[i] = norm != 0 ? acc / norm : 0.0;
  }
  return out;
}
