/// Публичная точка лоадера моделей: условный импорт — dart:io реализация,
/// web — заглушка (D13). Обе ветки экспортируют `SttModelStore` с одной
/// поверхностью API; сам каталог — [stt_models.dart] (чистый Dart).
library;

export 'stt_model_store_stub.dart'
    if (dart.library.io) 'stt_model_store_io.dart';
export 'stt_models.dart';
