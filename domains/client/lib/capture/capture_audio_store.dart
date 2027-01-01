import 'dart:typed_data';

/// Хранилище исходников аудио (шаг 16, 5.1): аудио - НЕ модель (D5),
/// живёт на устройстве записи под ЛОГИЧЕСКИМ путём `thoughts/<id>.wav`.
/// Абсолютный путь на устройстве меняется (переустановка на iOS) - модель
/// хранит логический путь, платформенная реализация резолвит сама.
///
/// Платформы выбираются условным импортом (как web_idb_* в IsarStorage),
/// см. `createPlatformAudioStore` в capture_audio_store_io/web/stub.dart:
///   - IO (Android/iOS/macOS): файлы в Application Support/thoughts;
///   - web: реестр blob в памяти вкладки (эфемерно - до перезагрузки, D15,
///     с beforeunload-предупреждением D20).
///
/// Тесты подставляют [MemoryCaptureAudioStore]
/// (capture_audio_store_stub.dart).
abstract class CaptureAudioStore {
  const CaptureAudioStore();

  /// Сохранить [bytes] под логическим путём [logicalPath]. Возвращает URL
  /// для плеера (IO - путь файла, web - blob URL).
  Future<String> save(String logicalPath, Uint8List bytes);

  /// Прочитать исходник; null - нет (web после перезагрузки, чужое
  /// устройство, удалённый исходник).
  Future<Uint8List?> read(String logicalPath);

  /// Есть ли исходник (web - по реестру blob; IO - проверкой файла).
  Future<bool> has(String logicalPath);

  /// Удалить исходник (удаление мысли, отброс дубля, отказ старта).
  Future<void> delete(String logicalPath);

  /// URL исходника для плеера; null - исходника нет.
  Future<String?> url(String logicalPath);

  /// Куда писать исходник плагину записи (IO): АБСОЛЮТНЫЙ путь файла,
  /// каталог создаётся. Web и стаб отвечают null - там плагин пишет в
  /// blob и путь игнорирует, контроллер передаёт логический.
  ///
  /// Плагин открывает путь как есть, без резолва и без создания каталогов
  /// (`RandomAccessFile(path)`): логический `thoughts/<id>.wav` он открыл
  /// бы относительно корня процесса - отказ старта на устройстве (Fold 7,
  /// сборка test7). Логический путь живёт только в модели (D5).
  Future<String?> recordingPath(String logicalPath) async => null;

  /// Предупреждение перед уходом со страницы с живыми нерасшифрованными
  /// исходниками (D20): на web - beforeunload-обработчик; на остальных
  /// платформах no-op.
  void setUnloadWarning(bool active) {}
}
