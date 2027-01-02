/// Селектор движков (шаг 17, дизайн 2.2): первый доступный по платформенному
/// порядку. Фабрика платформы — условный импорт: dart:io — whisper на
/// Android; web — пусто (D13; iOS получит [apple, whisper] в PR 3).
/// «Уточнить» (PR 2/3) = принудительно whisper с языком из листа.
///
/// dart:ffi-граф (whisper_engine/worker/ffi) не импортируется в web-ветке
/// вообще — web-сборка его не компилирует (фикс CI: dart:ffi is not
/// available on this platform).
library;

import 'stt_engine.dart';
import 'stt_model_store.dart';
import 'stt_model_factory_stub.dart'
    if (dart.library.io) 'stt_model_factory_io.dart';

class SttEngineSelector {
  const SttEngineSelector({required List<SttEngine> registry})
      : _registry = registry;

  final List<SttEngine> _registry;

  /// Реестр (сторож приватности: все движки реестра onDeviceOnly).
  List<SttEngine> get engines => List.unmodifiable(_registry);

  /// Первый ДОСТУПНЫЙ движок платформенного порядка; null — движка нет
  /// (стадия вернёт false и подаст сигнал «нет модели», документ не тронут).
  Future<SttEngine?> pick() async {
    for (final engine in _registry) {
      if (await engine.available()) return engine;
    }
    return null;
  }

  /// PR 1: Android — [whisper]; прочие платформы — пусто (iOS — PR 3).
  static SttEngineSelector forPlatform({required SttModelStore modelStore}) =>
      createPlatformSelector(modelStore);
}
