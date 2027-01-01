import 'dart:typed_data';

// Тестовая сборка WAV-байтов (тесты capture/wav_header/recovery): 44-байтный
// PCM-заголовок, опциональный LIST-чанк перед data, нулевые размеры
// (недописанный при краше файл). Не прод-код.
//
// Раскладка: 'RIFF' (4+4) 'WAVE' (4) [LIST (4+4+4)] 'fmt ' (4+4+16)
//            'data' (4+4) data (dataBytes)

Uint8List buildWavBytes({
  required int sampleRate,
  required int channels,
  required int dataBytes,
  bool withListChunk = false,
  bool zeroSizes = false,
}) {
  final listChunk = withListChunk ? 12 : 0; // tag + size + 4 байта INFO
  final total = 12 + listChunk + 24 + 8 + dataBytes;
  final bytes = Uint8List(total);
  var pos = 0;
  void writeTag(String tag) {
    for (var i = 0; i < 4; i++) {
      bytes[pos + i] = tag.codeUnitAt(i);
    }
    pos += 4;
  }

  void writeU32(int value) {
    bytes[pos] = value & 0xFF;
    bytes[pos + 1] = (value >> 8) & 0xFF;
    bytes[pos + 2] = (value >> 16) & 0xFF;
    bytes[pos + 3] = (value >> 24) & 0xFF;
    pos += 4;
  }

  void writeU16(int value) {
    bytes[pos] = value & 0xFF;
    bytes[pos + 1] = (value >> 8) & 0xFF;
    pos += 2;
  }

  writeTag('RIFF');
  final riffSizePos = pos;
  writeU32(zeroSizes ? 0 : total - 8);
  writeTag('WAVE');
  if (withListChunk) {
    writeTag('LIST');
    writeU32(4);
    // 'INFO' - произвольные 4 байта полезной нагрузки.
    bytes[pos] = 0x49;
    bytes[pos + 1] = 0x4E;
    bytes[pos + 2] = 0x46;
    bytes[pos + 3] = 0x4F;
    pos += 4;
  }
  writeTag('fmt ');
  writeU32(16);
  writeU16(1); // PCM
  writeU16(channels);
  writeU32(sampleRate);
  writeU32(sampleRate * channels * 2); // byte rate
  writeU16(channels * 2); // block align
  writeU16(16); // bits per sample
  writeTag('data');
  final dataSizePos = pos;
  writeU32(zeroSizes ? 0 : dataBytes);
  // dataBytes байтов данных оставляем нулями: тестам размеров достаточно.
  if (zeroSizes) {
    bytes.setRange(riffSizePos, riffSizePos + 4, [0, 0, 0, 0]);
    bytes.setRange(dataSizePos, dataSizePos + 4, [0, 0, 0, 0]);
  }
  return bytes;
}
