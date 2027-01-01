import 'dart:typed_data';

/// Разбор и починка RIFF/WAVE-заголовка (шаг 16, 5.4): LinearPCM 16 бит.
///
/// «Истина» о записи (D6): длительность, фактические частота/каналы -
/// из заголовка, не из конфигурации (платформа может подменить). Идёт
/// по чанкам (`fmt `/`data`/возможные `LIST`), не предполагая 44 байта.
///
/// «Лечение» (D8): `fixSizes` выставляет RIFF/data размеры по фактическому
/// размеру файла - недописанный при краше заголовок чинится, данные целы
/// (LinearPCM переживает краш). Чистый Dart - юнит-тест без натива.
class WavHeader {
  WavHeader._({
    required this.sampleRate,
    required this.channels,
    required this.bitsPerSample,
    required this.dataSize,
    required this.dataOffset,
    required this.fileSize,
  });

  /// Частота сэмплов из `fmt `-чанка.
  final int sampleRate;

  /// Число каналов.
  final int channels;

  /// Бит на сэмпл (ожидаются 16 - WAV PCM из record).
  final int bitsPerSample;

  /// Заявленный в заголовке размер данных.
  final int dataSize;

  /// Смещение данных в файле (после `data`-чанка; LIST-чанки до него).
  final int dataOffset;

  /// Размер файла, для которого разбирался заголовок.
  final int fileSize;

  /// Длительность записи в мс: `dataSize·1000 / (sampleRate·channels·байт)`.
  /// Нулевые rate/channels (битый fmt) - 0, не деление на ноль.
  int get durationMs {
    final bytesPerFrame = sampleRate * channels * (bitsPerSample ~/ 8);
    if (bytesPerFrame <= 0) return 0;
    return dataSize * 1000 ~/ bytesPerFrame;
  }

  /// Разбор RIFF/WAVE: null - это не WAV (или нет `fmt `/`data`).
  static WavHeader? parse(Uint8List bytes) {
    if (bytes.length < 12) return null;
    // 'RIFF' .... 'WAVE'
    if (!_tag(bytes, 0, 'RIFF') || !_tag(bytes, 8, 'WAVE')) return null;
    int? sampleRate;
    int? channels;
    int? bitsPerSample;
    int? dataOffset;
    int? dataSize;
    var pos = 12;
    while (pos + 8 <= bytes.length) {
      final id = _tagAt(bytes, pos);
      final declared = _s32(bytes, pos + 4);
      // Размеры - unsigned little-endian; недописанный файл может нести
      // огромные значения - trunc до unsigned.
      final size = declared < 0 ? 0 : declared;
      if (id == 'fmt ' && pos + 8 + 16 <= bytes.length) {
        final format = _u16(bytes, pos + 8);
        // 1 = PCM, 0xFFFE = WAVE_FORMAT_EXTENSIBLE (record может писать
        // extensible-заголовок) - оба LinearPCM.
        if (format != 1 && format != 0xFFFE) return null;
        channels = _u16(bytes, pos + 10);
        sampleRate = _s32(bytes, pos + 12);
        bitsPerSample = _u16(bytes, pos + 22);
      } else if (id == 'data') {
        dataOffset = pos + 8;
        // Заявленный размер может быть нулевым (недописанный заголовок) -
        // фактический восстановит fixSizes; parse отдаёт как есть.
        dataSize = size;
      }
      // Чанки выровнены на чётные границы (LIST и прочие).
      pos += 8 + size + (size.isOdd ? 1 : 0);
    }
    if (sampleRate == null ||
        channels == null ||
        dataOffset == null ||
        sampleRate <= 0 ||
        channels <= 0) {
      return null;
    }
    return WavHeader._(
      sampleRate: sampleRate,
      channels: channels,
      bitsPerSample: bitsPerSample ?? 16,
      dataSize: dataSize ?? 0,
      dataOffset: dataOffset,
      fileSize: bytes.length,
    );
  }

  /// Починка размеров по фактическому размеру файла: `data`-размер и RIFF
  /// размер выставляются по длине [bytes]. Нечего чинить (уже совпадает) -
  /// те же байты; чинит - копия. Данные не трогаются.
  static Uint8List fixSizes(Uint8List bytes) {
    final header = parse(bytes);
    if (header == null) return bytes;
    final actualDataSize = bytes.length - header.dataOffset;
    if (actualDataSize < 0) return bytes;
    final declaredRiff = _s32(bytes, 4);
    if (header.dataSize == actualDataSize && declaredRiff == bytes.length - 8) {
      return bytes;
    }
    final fixed = Uint8List.fromList(bytes);
    // data-чанк: размер по факту (смещение dataOffset - 4 - поле размера).
    _patchU32(fixed, header.dataOffset - 4, actualDataSize);
    // RIFF: размер файла минус 8 байт ('RIFF' + поле размера).
    _patchU32(fixed, 4, bytes.length - 8);
    return fixed;
  }

  static bool _tag(Uint8List bytes, int offset, String tag) {
    if (offset + 4 > bytes.length) return false;
    return _tagAt(bytes, offset) == tag;
  }

  static String _tagAt(Uint8List bytes, int offset) =>
      String.fromCharCodes(bytes.sublist(offset, offset + 4));

  static int _u16(Uint8List bytes, int offset) =>
      bytes[offset] | (bytes[offset + 1] << 8);

  static int _s32(Uint8List bytes, int offset) =>
      bytes[offset] |
      (bytes[offset + 1] << 8) |
      (bytes[offset + 2] << 16) |
      (bytes[offset + 3] << 24);

  static void _patchU32(Uint8List bytes, int offset, int value) {
    bytes[offset] = value & 0xFF;
    bytes[offset + 1] = (value >> 8) & 0xFF;
    bytes[offset + 2] = (value >> 16) & 0xFF;
    bytes[offset + 3] = (value >> 24) & 0xFF;
  }
}
