import 'dart:io' show Platform;

import 'package:flutter/foundation.dart';
import 'package:flutter_rustore_push/flutter_rustore_push.dart';

import 'package:kinnee/notifications/push_provider.dart';
import 'package:kinnee/repository/alpha_log.dart';

/// Провайдер пушей через RuStore Push Kit - канал доставки для Android-устройств
/// без GMS (Google Play Services).
///
/// Дистрибьютор пушей - само приложение RuStore (пакет ru.vk.store): без
/// установленного и авторизованного RuStore токены не работают в принципе.
///
/// Включается только при сборке с --dart-define=RUSTORE_PROJECT_ID=<ID проекта
/// из консоли RuStore>. На CI dart-define нет: isAvailable() = false, методы
/// плагина не вызываются. ID также вшивается в нативный манифест тем же
/// dart-define'ом (android/app/build.gradle -> manifestPlaceholder).
class RuStorePushProvider implements PushProvider {
  static const _projectId = String.fromEnvironment('RUSTORE_PROJECT_ID');

  @override
  String get id => 'rustore';

  @override
  Future<bool> isAvailable() async {
    if (kIsWeb || !Platform.isAndroid) return false;
    if (_projectId.isEmpty) return false;
    try {
      // Проверяет условия: RuStore установлен и поддерживает пуши,
      // пользователь авторизован, приложению разрешена работа в фоне.
      return await RustorePushClient.available();
    } catch (e) {
      alphaLog('push.rustore_available.failed', error: e);
      return false;
    }
  }

  @override
  Future<void> start({
    required void Function(PushMessage message) onMessage,
    required void Function(String token) onTokenRefresh,
  }) async {
    await RustorePushClient.attachCallbacks(
      onMessageReceived: (message) {
        // Плагин маппит поля notification с orEmpty() - пустые строки
        // нормализуем в null, чтобы семантика совпадала с PushMessage.
        // Notification-пуш SDK показывает сам (в т.ч. в форграунде,
        // канал ru.mail.vkpns.default_notification_channel) - отмечаем
        // displayedByProvider, чтобы сервис не дублировал показ.
        final notification = message.notification;
        final hasNotification = notification != null;
        onMessage(PushMessage(
          providerId: id,
          title: hasNotification && notification.title.isNotEmpty ? notification.title : null,
          body: hasNotification && notification.body.isNotEmpty ? notification.body : null,
          data: {
            for (final entry in (message.data ?? const {}).entries)
              if (entry.key != null) entry.key!: entry.value ?? '',
          },
          displayedByProvider: hasNotification,
        ));
      },
      onNewToken: (token) => onTokenRefresh(token),
    );
  }

  @override
  Future<String?> getToken() async {
    // Ошибка прокидывается: null означал бы «провайдер готов», и токен
    // никогда не был бы запрошен повторно (симметрично GMS-провайдеру).
    return RustorePushClient.getToken();
  }
}
