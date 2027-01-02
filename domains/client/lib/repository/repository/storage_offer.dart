import 'invitations.dart';

/// Строгий allowlist для ID, попадающих в пути удаленного хранилища.
/// Защита от path injection через поля QR-кодов (/, ., $, #, [, ] - спецсимволы путей).
/// Живет здесь: им пользуются и разбор QR ([parseStorageJoinQr]),
/// и репозиторий ([Repository.connectStorage]), а invitations.dart
/// импортирует этот файл.
final _safeIdRegExp = RegExp(r'^[A-Za-z0-9_-]+$');

bool isSafeRemotePathId(String? id) {
  if (id == null || id.isEmpty || id.length > 128) return false;
  return _safeIdRegExp.hasMatch(id);
}

/// Оффер хранилища из QR-кода `storageJoin` (шаг 11 ред. 2, K5): тип
/// транспорта, инстанс (id проекта) и публичные параметры подключения
/// проекта. Тот же QR-конверт, что у знакомства: URL лендинга
/// [acquaintanceLinkBaseUrl] (или схема [acquaintanceAppScheme], или голый
/// payload) с `d` = base64url от JSON
/// `{v: 1, type: 'storageJoin', storage: {storageKey, instance, params},
/// originatorId, originatorName}`.
///
/// На сервер ничего нового не пишется: оффер живет только в QR (K5).
class StorageOffer {
  StorageOffer({
    required this.storageType,
    required this.instance,
    this.params = const {},
    this.originatorId = '',
    this.originatorName = '',
  })  : assert(storageType.isNotEmpty),
        assert(instance.isNotEmpty);

  /// Ключ [Repository.knownRemoteStorages] -
  /// тип транспорта ('FirebaseRealtimeDatabase').
  final String storageType;

  /// Инстанс (для Firebase - id проекта).
  final String instance;

  /// Публичные параметры подключения проекта (для Firebase - apiKey, appId,
  /// messagingSenderId, databaseURL). Из его id не выводятся - приносит QR.
  final Map<String, String> params;

  /// Кто предлагает хранилище (для листа подтверждения).
  final String originatorId;
  final String originatorName;

  /// Ключ подключения второго инстанса: «тип@инстанс» (K2). Он же адрес в
  /// карте User.domainStorages и ключ remote_storages в настройках.
  String get connectKey => '$storageType@$instance';
}

/// Разобрать QR-данные storageJoin (URL-форма или голый payload, общий
/// конверт с знакомством - см. [parseQrPayloadJson]). Неизвестный/чужой тип,
/// неизвестная версия, кривые id - null («QR-код не распознан»). Знание
/// типа транспортом ([Repository.knownRemoteStorages]) проверяется при
/// подключении - парсер от типа сборки не зависит.
StorageOffer? parseStorageJoinQr(String qrData) {
  try {
    final json = parseQrPayloadJson(qrData);
    if (json == null) return null;
    if (json['type'] != 'storageJoin') return null;
    if (json['v'] != 1) return null;
    final storage = json['storage'];
    if (storage is! Map) return null;
    final storageType = storage['storageKey'];
    final instance = storage['instance'];
    if (storageType is! String ||
        instance is! String ||
        // Оба попадают в пути настроек и ключи карт (не в пути БД, но
        // allowlist общий): без него ключ 'a@b@c' и пустые строки
        // порождают нечитаемые адреса.
        !isSafeRemotePathId(storageType) ||
        !isSafeRemotePathId(instance)) {
      return null;
    }
    final rawParams = storage['params'];
    final params = <String, String>{};
    if (rawParams is Map) {
      for (final entry in rawParams.entries) {
        if (entry.key is! String || entry.value is! String) return null;
        // Значения параметров едут в конфигурацию FirebaseApp и в настройки
        // (getDeep путей не строит), ключи - в имена полей опций: разрешены
        // только простые идентификаторы.
        if (!isSafeRemotePathId(entry.key as String)) return null;
        final value = entry.value as String;
        if (value.isEmpty || value.length > 512) return null;
        params[entry.key as String] = value;
      }
    }
    final originatorId = (json['originatorId'] ?? '') as String;
    return StorageOffer(
      storageType: storageType,
      instance: instance,
      params: params,
      originatorId: originatorId,
      originatorName: (json['originatorName'] ?? '') as String,
    );
  } catch (_) {
    return null;
  }
}

/// Собрать payload QR-оффера хранилища (см. [parseStorageJoinQr]):
/// `<acquaintanceLinkBaseUrl>?d=<base64url(utf8(json))>`. Генерирующая
/// сторона - владелец хранилища (показать QR своего «дома» или второго
/// инстанса); публичные параметры проекта берет вызывающий.
String storageJoinQrPayload({
  required String storageType,
  required String instance,
  Map<String, String> params = const {},
  String originatorId = '',
  String originatorName = '',
}) {
  return buildQrPayloadUrl({
    'v': 1,
    'type': 'storageJoin',
    'storage': {
      'storageKey': storageType,
      'instance': instance,
      'params': params,
    },
    'originatorId': originatorId,
    'originatorName': originatorName,
  });
}
