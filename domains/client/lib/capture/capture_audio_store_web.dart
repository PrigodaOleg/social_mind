import 'dart:js_interop';
import 'dart:typed_data';

import 'package:web/web.dart' as web;

import 'capture_audio_store.dart';

/// Web-реализация (D15): реестр blob в памяти вкладки. Исходник эфемерен -
/// живёт до перезагрузки вкладки (осознанное решение Q7); модель хранит
/// тот же логический путь как ключ реестра, URL blob в модель не пишется
/// (устройство- и сессия-специфичен).
///
/// Предупреждение перед уходом (D20): пока в реестре есть живые blob'и
/// (голосовые мысли до расшифровки), включён beforeunload-обработчик -
/// браузер спрашивает «Уйти?». Обработчик ставится при первом blob и
/// снимается при последнем.
class WebCaptureAudioStore extends CaptureAudioStore {
  /// Реестр blob: логический путь -> blob URL. Ключ - `thoughts/<id>.wav`,
  /// тот же, что в `RawThought.audioPath`.
  final Map<String, String> _blobs = {};

  bool _unloadWarningArmed = false;

  @override
  Future<String> save(String logicalPath, Uint8List bytes) async {
    final blob = web.Blob(
      [bytes.toJS].toJS,
      web.BlobPropertyBag(type: 'audio/wav'),
    );
    final url = web.URL.createObjectURL(blob);
    _blobs[logicalPath] = url;
    _updateWarning();
    return url;
  }

  @override
  Future<Uint8List?> read(String logicalPath) async {
    final url = _blobs[logicalPath];
    if (url == null) return null;
    // Читаем blob по URL: fetch blob:-URL синхронен по сути, но API async.
    final response = await web.window.fetch(url.toJS).toDart;
    final buffer = await response.arrayBuffer().toDart;
    return buffer.toDart.asUint8List();
  }

  @override
  Future<bool> has(String logicalPath) async => _blobs.containsKey(logicalPath);

  @override
  Future<void> delete(String logicalPath) async {
    final url = _blobs.remove(logicalPath);
    if (url != null) web.URL.revokeObjectURL(url);
    _updateWarning();
  }

  @override
  Future<String?> url(String logicalPath) async => _blobs[logicalPath];

  /// Живых blob'ов нет - предупреждение перед уходом не нужно.
  @override
  void setUnloadWarning(bool active) {
    if (!active) {
      // Явное снятие (мысли расшифрованы/удалены): гасим независимо от
      // остатка реестра - решает тот, кто знает статусы.
      _disarm();
    }
  }

  void _updateWarning() {
    if (_blobs.isEmpty) {
      _disarm();
    } else {
      _arm();
    }
  }

  void _arm() {
    if (_unloadWarningArmed) return;
    _unloadWarningArmed = true;
    web.window.addEventListener('beforeunload', _onBeforeUnload);
  }

  void _disarm() {
    if (!_unloadWarningArmed) return;
    _unloadWarningArmed = false;
    web.window.removeEventListener('beforeunload', _onBeforeUnload);
  }

  final _onBeforeUnload = ((web.BeforeUnloadEvent event) {
    // Стандартный вопрос браузера «Уйти?» (D20): returnValue активирует
    // диалог; текст сообщения современные браузеры игнорируют.
    event.preventDefault();
    event.returnValue = '';
  }).toJS as web.EventListener;

  /// Тестам и отладке: сколько живых blob'ов.
  int get liveBlobs => _blobs.length;
}

CaptureAudioStore createPlatformAudioStore() => WebCaptureAudioStore();
