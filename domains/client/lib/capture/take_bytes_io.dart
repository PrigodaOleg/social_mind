import 'dart:io';
import 'dart:typed_data';

/// IO-ветка чтения исходника (stop/плеер/восстановление): файл по пути.
/// Выбирается условным экспортом take_bytes.dart (web - take_bytes_web).
Future<Uint8List?> readTakeBytes(String path) async {
  try {
    final file = File(path);
    if (!await file.exists()) return null;
    return await file.readAsBytes();
  } catch (_) {
    // Файл не читается (сбит при прерывании) - исходника нет.
    return null;
  }
}
