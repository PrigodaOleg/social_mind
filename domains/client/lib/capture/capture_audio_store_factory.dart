/// Платформенный выбор хранилища аудио (условный экспорт, как web_idb_*):
///   - VM/IO (Android/iOS/macOS/десктоп): файлы в Application Support;
///   - web (dart.library.html): реестр blob в памяти вкладки.
///
/// Абстрактный интерфейс - из capture_audio_store.dart (общий для обеих
/// веток); фабрика [createPlatformAudioStore] - из выбранной ветки.
export 'capture_audio_store.dart';
export 'capture_audio_store_io.dart'
    if (dart.library.html) 'capture_audio_store_web.dart';
