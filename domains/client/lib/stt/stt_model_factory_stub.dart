/// Web-ветка фабрики селектора (D13): движка нет, реестр пуст.
///
/// Требует Object в сигнатуре (см. [createPlatformSelector]) — dart:io
/// класс SttModelStore в web-граф не попадает.
library;

import 'stt_selector.dart';

SttEngineSelector createPlatformSelector(Object modelStore) =>
    const SttEngineSelector(registry: []);
