import 'dart:js_interop';
import 'dart:typed_data';

import 'package:web/web.dart' as web;

/// Web-ветка чтения исходника (stop/плеер): blob URL, который вернул
/// плагин record (в памяти вкладки). Выбирается условным экспортом
/// take_bytes.dart.
Future<Uint8List?> readTakeBytes(String path) async {
  try {
    final response = await web.window.fetch(path.toJS).toDart;
    final buffer = await response.arrayBuffer().toDart;
    return buffer.toDart.asUint8List();
  } catch (_) {
    // Blob умер (перезагрузка вкладки не доходит сюда; revoke до чтения) -
    // исходника нет.
    return null;
  }
}
