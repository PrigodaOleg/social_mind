/// Унифицированное push-сообщение - независимо от канала доставки.
class PushMessage {
  /// Идентификатор провайдера, доставившего сообщение ('gms', 'rustore', ...).
  final String providerId;

  /// Заголовок/текст notification-пуша; null для data-only сообщений.
  final String? title;
  final String? body;

  final Map<String, String> data;

  /// Уведомление уже показано провайдером (SDK/система канала) - локальный
  /// show не нужен, иначе пользователь увидит дубль. Data-only сообщения
  /// всегда false: их никто, кроме нас, не показывает.
  ///   - gms: false (FCM на Android notification-пуши в форграунде не
  ///     показывает - нужен наш show);
  ///   - rustore: true для notification-пушей (SDK показывает сам, включая
  ///     форграунд; канал ru.mail.vkpns.default_notification_channel).
  final bool displayedByProvider;

  const PushMessage({
    required this.providerId,
    this.title,
    this.body,
    this.data = const {},
    this.displayedByProvider = false,
  });
}

/// Один канал доставки пушей (FCM/GMS, RuStore; позже Huawei, Appwrite).
///
/// Реализации регистрируются в PushNotificationService: инициализируются все
/// доступные провайдеры, каждый сохраняет свой токен в RTDB
/// (`push_tokens/<userId>/<deviceId>` с полем provider), отправитель выбирает
/// канал доставки по этому полю. Провайдеры независимы: ошибка одного не
/// мешает остальным.
abstract class PushProvider {
  /// Идентификатор канала - пишется в RTDB рядом с токеном (поле provider).
  String get id;

  /// Доступен ли провайдер на этом устройстве: платформа, наличие
  /// GMS/RuStore-окружения, конфигурация сборки. Без побочных эффектов.
  Future<bool> isAvailable();

  /// Регистрирует подписки на сообщения и обновления токена.
  Future<void> start({
    required void Function(PushMessage message) onMessage,
    required void Function(String token) onTokenRefresh,
  });

  /// Текущий push-токен (создаётся при первом вызове); null при ошибке.
  Future<String?> getToken();
}
