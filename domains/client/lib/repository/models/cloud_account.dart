part of 'models.dart';

/// Подключённое облако для резервной копии (RFC #211, D1): метаданные без
/// секретов - креды живут в secure storage per-user
/// (`lib/repository/cold/secret_store.dart`), в Isar - только то, что
/// показывается в списке аккаунтов и управляет циклом.
///
/// Op-item в `OperationalBox`, per-user пространство id
/// (`idFor`): НЕ в `Domain.children`, не в RTDB, не в `User.settings`
/// синка. Чтение `models/$mid` в правилах открыто любому аккаунту (T3),
/// поэтому метаданные копии синком не ездят - новое устройство узнаёт
/// о копии из самого облака (листинг `manifests/`, дизайн раздел 6).
///
/// Чек-лист нового типа шага 22: part of models.dart, фабрики в обеих
/// таблицах (`LocalStorage.models`/`RemoteStorage.models`), `jsonListPaths`
/// (пусто - list-полей нет), фикстура в `test/testing/model_samples.dart`;
/// в `kAllowedParentTypes` НЕ входит (в иерархии не участвует,
/// `Model.link` к ним не зовётся), строка иерархии не нужна.
// ignore: must_be_immutable
class CloudAccountMeta extends Model {
  /// Виды провайдеров (D13): WebDAV -> S3 -> Яндекс -> Google -> Dropbox,
  /// Mail.ru исключён (решение Q6).
  static const kindWebdav = 'webdav';
  static const kindS3 = 's3';
  static const kindYandex = 'yandex';
  static const kindGdrive = 'gdrive';
  static const kindDropbox = 'dropbox';
  static const kindFile = 'file';

  /// Статусы контура копии ([ColdStorageStatus]-строки, D16): статус -
  /// строка, а не enum: новый статус старого клиента не роняет разбор
  /// документа (аддитивная эволюция).
  static const statusActive = 'active';
  static const statusAuthRequired = 'authRequired';
  static const statusQuotaExceeded = 'quotaExceeded';
  static const statusOffline = 'offline';
  static const statusError = 'error';
  static const statusPaused = 'paused';

  CloudAccountMeta({
    super.id,
    this.userId = '',
    this.kind = '',
    this.label = '',
    this.endpoint = '',
    this.region = '',
    this.bucket = '',
    this.prefix = '',
    this.wifiOnly = true,
    this.paused = false,
    this.status = statusActive,
    this.statusDetail,
    this.quotaUsed,
    this.quotaLimit,
    DateTime? createdAt,
    this.lastRunAt,
    this.lastOkAt,
  }) : createdAt = createdAt ?? DateTime.now();

  CloudAccountMeta.fromJson(super.json)
      : userId = (json['userId'] ?? '') as String,
        kind = (json['kind'] ?? '') as String,
        label = (json['label'] ?? '') as String,
        endpoint = (json['endpoint'] ?? '') as String,
        region = (json['region'] ?? '') as String,
        bucket = (json['bucket'] ?? '') as String,
        prefix = (json['prefix'] ?? '') as String,
        wifiOnly = (json['wifiOnly'] ?? true) as bool,
        paused = (json['paused'] ?? false) as bool,
        status = (json['status'] ?? statusActive) as String,
        statusDetail = (json['statusDetail']) as String?,
        quotaUsed = (json['quotaUsed'] as num?)?.toInt(),
        quotaLimit = (json['quotaLimit'] as num?)?.toInt(),
        createdAt =
            DateTime.tryParse(json['createdAt']?.toString() ?? '') ??
                DateTime.now(),
        lastRunAt = DateTime.tryParse(json['lastRunAt']?.toString() ?? ''),
        lastOkAt = DateTime.tryParse(json['lastOkAt']?.toString() ?? ''),
        super.fromJson();

  @override
  // ignore: overridden_fields
  final String type = 'CloudAccountMeta';

  /// List-пути формы JSON (см. [ModelFactory.jsonListPaths]): list-полей
  /// нет; объявлено по конвенции (полноту сверяет
  /// test/model_json_shape_test.dart).
  static const jsonListPaths = <String>[];

  /// Пользователь, которому принадлежит копия (per-user пространство id).
  final String userId;

  /// [kindWebdav]/[kindS3]/[kindYandex]/[kindGdrive]/[kindDropbox]/[kindFile].
  final String kind;

  /// «Яндекс Диск · olga@…» - только для списка, без секретов.
  final String label;

  /// WebDAV base URL / S3 endpoint; OAuth - пусто.
  final String endpoint;

  /// S3.
  final String region;

  /// S3.
  final String bucket;

  /// S3 / WebDAV подпапка (по умолчанию AppColdStorage).
  final String prefix;

  /// Wi-Fi only по умолчанию (решение Q8).
  final bool wifiOnly;

  /// Переключатель пользователя: [statusPaused] без запусков.
  final bool paused;

  /// [statusActive]/[statusAuthRequired]/[statusQuotaExceeded]/
  /// [statusOffline]/[statusError]/[statusPaused].
  final String status;

  /// Код последней ошибки (маппинг на ARB - в UI, не здесь).
  final String? statusDetail;

  final int? quotaUsed;
  final int? quotaLimit;

  final DateTime createdAt;

  /// null - цикл ещё не запускался.
  final DateTime? lastRunAt;

  /// null - ни одной подтверждённой публикации.
  final DateTime? lastOkAt;

  /// id: `cold.account.<uid>.<uuid>` (per-user пространство id, D1).
  static String idFor(String userId) => 'cold.account.$userId.${const Uuid().v4()}';

  CloudAccountMeta copyWith({
    String? id,
    String? userId,
    String? kind,
    String? label,
    String? endpoint,
    String? region,
    String? bucket,
    String? prefix,
    bool? wifiOnly,
    bool? paused,
    String? status,
    String? statusDetail,
    int? quotaUsed,
    int? quotaLimit,
    DateTime? createdAt,
    DateTime? lastRunAt,
    DateTime? lastOkAt,
  }) {
    // Связи не переносятся: копия - тот же op-item с обновлёнными полями;
    // в иерархии тип не участвует (parents/children пустые по смыслу).
    return CloudAccountMeta(
      id: id ?? this.id,
      userId: userId ?? this.userId,
      kind: kind ?? this.kind,
      label: label ?? this.label,
      endpoint: endpoint ?? this.endpoint,
      region: region ?? this.region,
      bucket: bucket ?? this.bucket,
      prefix: prefix ?? this.prefix,
      wifiOnly: wifiOnly ?? this.wifiOnly,
      paused: paused ?? this.paused,
      status: status ?? this.status,
      statusDetail: statusDetail ?? this.statusDetail,
      quotaUsed: quotaUsed ?? this.quotaUsed,
      quotaLimit: quotaLimit ?? this.quotaLimit,
      createdAt: createdAt ?? this.createdAt,
      lastRunAt: lastRunAt ?? this.lastRunAt,
      lastOkAt: lastOkAt ?? this.lastOkAt,
    );
  }

  @override
  Map<String, dynamic> toJson() => super.toJson()
    ..addAll({
      'userId': userId,
      'kind': kind,
      'label': label,
      'endpoint': endpoint,
      'region': region,
      'bucket': bucket,
      'prefix': prefix,
      'wifiOnly': wifiOnly,
      'paused': paused,
      'status': status,
      'statusDetail': statusDetail,
      'quotaUsed': quotaUsed,
      'quotaLimit': quotaLimit,
      'createdAt': createdAt.toIso8601String(),
      'lastRunAt': lastRunAt?.toIso8601String(),
      'lastOkAt': lastOkAt?.toIso8601String(),
    });

  @override
  List<Object> get props => super.props + [
        userId,
        kind,
        label,
        endpoint,
        region,
        bucket,
        prefix,
        wifiOnly,
        paused,
        status,
        statusDetail ?? '',
        quotaUsed ?? -1,
        quotaLimit ?? -1,
        createdAt.millisecondsSinceEpoch,
        lastRunAt?.millisecondsSinceEpoch ?? -1,
        lastOkAt?.millisecondsSinceEpoch ?? -1,
      ];
}
