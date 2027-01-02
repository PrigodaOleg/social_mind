/// dart:io-ветка фабрики селектора (шаг 17, 2.2): Android — [whisper];
/// iOS — PR 3 (xcframework, пусто в PR 1); прочие — пусто (D13).
library;

import 'package:flutter/foundation.dart' show TargetPlatform, defaultTargetPlatform;

import 'stt_model_store.dart';
import 'stt_selector.dart';
import 'whisper_engine.dart';

SttEngineSelector createPlatformSelector(Object modelStore) {
  if (defaultTargetPlatform == TargetPlatform.android) {
    return SttEngineSelector(
        registry: [WhisperSttEngine(modelStore: modelStore as SttModelStore)]);
  }
  return const SttEngineSelector(registry: []);
}
