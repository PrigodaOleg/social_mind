/// Селектор движков (шаг 17, дизайн 2.2): первый доступный по платформенному
/// порядку. PR 1 — только whisper на Android; iOS получит [apple, whisper]
/// в PR 3; web/desktop — пусто (UnavailableSttEngine, D13).
/// «Уточнить» (PR 2/3) = принудительно whisper с языком из листа.
library;

import 'package:flutter/foundation.dart';

import 'stt_engine.dart';
import 'stt_model_store.dart';
import 'whisper_engine.dart';

class SttEngineSelector {
  SttEngineSelector({
    required List<SttEngine> registry,
  }) : _registry = registry;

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
  static SttEngineSelector forPlatform({required SttModelStore modelStore}) {
    if (defaultTargetPlatform == TargetPlatform.android) {
      return SttEngineSelector(
          registry: [WhisperSttEngine(modelStore: modelStore)]);
    }
    return const SttEngineSelector._empty();
  }

  const SttEngineSelector._empty() : _registry = const [];
}
