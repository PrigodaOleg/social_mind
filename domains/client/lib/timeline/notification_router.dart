/// Чистый сервис маршрутизации уведомлений: связывает срез таймлайна
/// (политика слота/домена) с входящим уведомлением и выдаёт вердикт
/// доставки. Без сети, без мутаций - пригоден для unit-тестов и вызова
/// из фонового цикла синхронизации.
library;

import 'package:closers/repository/models/models.dart';

/// Вердикт доставки входящего уведомления.
enum NotificationVerdict {
  /// Доставить пушинем.
  deliverPush,

  /// Доставить тихо (в шторку, без звука/вибрации).
  deliverSilently,

  /// Придержать до конца слота и показать сводкой (digestOnFinish).
  holdForDigest,
}

/// Входящее уведомление в терминах графа: кто и из какого домена, есть ли
/// пометка «Срочно/Важно».
class IncomingNotification {
  const IncomingNotification({
    this.fromDomainId = '',
    this.fromUserId = '',
    this.urgent = false,
  });

  final String fromDomainId;
  final String fromUserId;

  /// Пометка «Срочно/Важно» - проходит сквозь тишину при
  /// allowUrgentBreakthrough.
  final bool urgent;
}

/// Эффективная политика среза: политика слота перекрывает политику домена.
NotificationPolicy? effectivePolicy(
  NotificationPolicy? slotPolicy,
  NotificationPolicy? domainPolicy,
) =>
    slotPolicy ?? domainPolicy;

/// Вердикт доставки [notification] по [policy].
NotificationVerdict routeNotification(
  IncomingNotification notification,
  NotificationPolicy? policy,
) {
  // Нет политики (и ни слот, ни домен её не задали) - обычная доставка.
  if (policy == null) return NotificationVerdict.deliverPush;

  // Срочное сквозь тишину/фильтры.
  if (notification.urgent && policy.allowUrgentBreakthrough) {
    return NotificationVerdict.deliverPush;
  }

  final quiet = policy.digestOnFinish
      ? NotificationVerdict.holdForDigest
      : NotificationVerdict.deliverSilently;

  switch (policy.mode) {
    case NotificationMode.allowAll:
      return NotificationVerdict.deliverPush;
    case NotificationMode.whitelistOnly:
      final allowed = (notification.fromDomainId.isNotEmpty &&
              policy.allowedDomainIds.contains(notification.fromDomainId)) ||
          (notification.fromUserId.isNotEmpty &&
              policy.allowedUserIds.contains(notification.fromUserId));
      return allowed ? NotificationVerdict.deliverPush : quiet;
    case NotificationMode.criticalOnly:
      return notification.urgent ? NotificationVerdict.deliverPush : quiet;
    case NotificationMode.muteAll:
      return quiet;
  }
}
