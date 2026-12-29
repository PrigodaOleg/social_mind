/// Замок схемы хранилища (шаг 10, дизайн - reports/10-schema-lock-design.md,
/// раздел 3.3). «Схема» здесь - контракт хранилища (расположение путей,
/// конверт записи, протокол реестров, несовместимые ужесточения правил), а не
/// форма документов (её ведает kCurrentDataVersion и миграции на устройстве)
/// и не контейнер Isar (заморожен).
///
/// Маркер - документ `schema` в корне КАЖДОГО хранилища:
///   { "version": 1, "updatedAt": <epoch ms>, "updatedBy": "<uid>" }
/// Клиент читает его до первой записи и подписок; «слишком новое» хранилище
/// (version больше [kStorageProtocolVersion]) ставится на паузу целиком - чтение,
/// запись, подписки - без откатов и без шторма permission-denied, очередь
/// ждёт обновления приложения, остальные хранилища работают. Хранилище без
/// маркера - легаси: совместимо, клиент лениво поднимает маркер до своей
/// версии. В User-модель маркер не кладётся сознательно: старый клиент,
/// перезаписав me, стёр бы его.
///
/// Замок в v1 - только RTDB (узел schema в database.rules.json, деплой
/// правил раньше клиента). Не-RTDB транспорта реализуют тот же контракт
/// «документ schema в корне хранилища» в своих шагах. Транспорт не
/// расширяется: маркер читается и пишется существующими примитивами
/// readRaw/saveRaw; логика состояний - в слое репозитория.

/// Версия контракта хранилища, которую умеет эта сборка. Поднимается ТОЛЬКО
/// при ломающем изменении контракта - когда клиент прежней версии больше не
/// может писать в хранилище правильно. Аддитивные изменения (необязательное
/// поле, новый тип модели с его парой правил, новый необязательный путь)
/// версию не меняют.
const int kStorageProtocolVersion = 1;

/// Путь маркера в корне хранилища.
const String kSchemaMarkerPath = 'schema';

/// Код блокировки синхронизации «хранилище обновлено новой версией» - того
/// же класса, что not-authenticated: сообщается один раз при переходе,
/// снимается, когда хранилище снова совместимо (syncBlockedCode, баннер
/// каркаса).
const String kSyncBlockedSchemaTooNew = 'schema-too-new';

/// Состояние замка по каждому хранилищу (ключ - ключ подключения).
enum StorageSchemaKind {
  /// До первого чтения / после запроса на перечитывание (событие соединения,
  /// системный сигнал, отказ прав): хранилище не используется - как неготовое.
  unchecked,

  /// Чтение маркера идёт (таймаут - на стороне репозитория).
  checking,

  /// Маркер стоит и не новее [kStorageProtocolVersion] - обычная работа.
  compatible,

  /// Маркера нет - легаси: совместимо, пишем как сегодня + попытка поднять
  /// маркер.
  legacy,

  /// Маркер новее [kStorageProtocolVersion] - пауза чтения/записи/подписок.
  locked,

  /// Отказ или таймаут чтения - совместимо на эту сессию (fail-open),
  /// перечитать по событию.
  unreadable,
}

/// Состояние замка одного хранилища. [version] - стоящая версия маркера
/// (0 - неизвестна: маркера нет или читать не удалось).
class StorageSchemaState {
  const StorageSchemaState(this.kind, {this.version = 0});

  final StorageSchemaKind kind;
  final int version;

  /// Строгий замок: хранилище на паузе чтения/записи/подписок.
  bool get isLocked => kind == StorageSchemaKind.locked;
}

/// Классификация прочитанного маркера (null - маркера нет). Незнакомая форма
/// (version не число) читается как «маркера нет»: аддитивная совместимость
/// будущего формата маркера.
StorageSchemaState classifySchemaMarker(Map<String, dynamic>? marker) {
  if (marker == null) {
    return const StorageSchemaState(StorageSchemaKind.legacy);
  }
  final version = marker['version'];
  if (version is! num) {
    return const StorageSchemaState(StorageSchemaKind.legacy);
  }
  if (version > kStorageProtocolVersion) {
    return StorageSchemaState(StorageSchemaKind.locked, version: version.toInt());
  }
  return StorageSchemaState(
    StorageSchemaKind.compatible,
    version: version.toInt(),
  );
}

/// Маркер для записи (бэкфилл прода или подъём версии до текущей).
Map<String, dynamic> schemaMarkerPayload({
  required String updatedBy,
  required int updatedAtMs,
}) => <String, dynamic>{
  'version': kStorageProtocolVersion,
  'updatedAt': updatedAtMs,
  'updatedBy': updatedBy,
};
