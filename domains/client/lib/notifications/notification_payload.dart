// Payload локального уведомления - данные события, которые тап доносит до
// маршрутизатора (навигация к задаче; см. notification_navigation.dart и
// PushNotificationService.handleNotificationTap).
//
// Формат - плоская JSON-строка с полями события, по образцу data-карты
// интента PushIntentPublisher: релей (domains/push-relay, intents.js) кладёт
// в data пуша kind/modelId/domainId/actorId как есть, формат интента и релея
// не меняется. Протокол аддитивен: незнакомые поля парсер игнорирует,
// недостающие дают '' - пуши старых версий и новые поля будущих шагов
// совместимы. Кодирование/парсинг - чистые функции (unit-тесты без моков).
import 'dart:convert';

/// Типы событий, тап по которым ведёт к задаче/списку задач. Прочие
/// (будущие 'invitation', ...) тапом просто открывают приложение.
const notificationTapTaskEventTypes = {'task_assigned', 'task_completed'};

/// Данные события из пуша, достаточные для навигации по тапу.
class NotificationPayload {
  const NotificationPayload({
    this.type = '',
    this.modelId = '',
    this.domainId = '',
    this.actorId = '',
    this.taskListId = '',
  });

  /// Тип события ('task_assigned', 'task_completed', ...). Код-константа,
  /// как kind в интенте PushIntentPublisher.
  final String type;

  /// id модели-субъекта события (задача).
  final String modelId;

  /// id домена-предка субъекта ('' - отправителю не известен).
  final String domainId;

  /// Кто внёс изменение.
  final String actorId;

  /// id списка задач-предка. Кладётся в интент отправителем
  /// (PushIntentPublisher, при наличии объявленной связи parents); старые
  /// интенты и пуши без поля совместимы - тогда тап ищет список обратным
  /// поиском предка (см. resolveNotificationTapRoute).
  final String taskListId;
}

String _asString(Object? value) => value?.toString() ?? '';

/// Разобрать payload уведомления. null/пусто/мусор/не-объект - null: тап по
/// такому уведомлению просто открывает приложение (см. resolveNotificationTapRoute).
NotificationPayload? parseNotificationPayload(String? raw) {
  if (raw == null || raw.isEmpty) return null;
  final Object? decoded;
  try {
    decoded = jsonDecode(raw);
  } catch (_) {
    return null;
  }
  if (decoded is! Map) return null;
  return NotificationPayload(
    type: _asString(decoded['type']),
    modelId: _asString(decoded['modelId']),
    domainId: _asString(decoded['domainId']),
    actorId: _asString(decoded['actorId']),
    taskListId: _asString(decoded['taskListId']),
  );
}

/// Закодировать payload в JSON-строку (payload локального уведомления).
String encodeNotificationPayload(NotificationPayload payload) {
  return jsonEncode({
    'type': payload.type,
    'modelId': payload.modelId,
    'domainId': payload.domainId,
    'actorId': payload.actorId,
    'taskListId': payload.taskListId,
  });
}

/// Payload из data-карты доставленного пуша (`PushMessage.data` /
/// `RemoteMessage.data`): релей кладёт туда kind/modelId/domainId/actorId
/// интента, тексты - title/body. Поля интента не переименовываются и не
/// двигаются (обратная совместимость с релеем и правилами RTDB). Значения
/// в карте читаются как строки (`RemoteMessage.data` — `Map<String, dynamic>`).
NotificationPayload payloadFromPushData(Map<String, dynamic> data) {
  return NotificationPayload(
    type: data['kind']?.toString() ?? '',
    modelId: data['modelId']?.toString() ?? '',
    domainId: data['domainId']?.toString() ?? '',
    actorId: data['actorId']?.toString() ?? '',
    taskListId: data['taskListId']?.toString() ?? '',
  );
}
