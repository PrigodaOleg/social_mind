import 'dart:io' show Platform;

import 'package:flutter/foundation.dart';
import 'package:firebase_messaging/firebase_messaging.dart';

import 'package:kinnee/notifications/push_provider.dart';
import 'package:kinnee/notifications/push_notification_service.dart';

/// Фоновая изоляция firebase_messaging: handler обязан быть топ-левел
/// функцией с entry-point. Показывает локальное уведомление - без него
/// data-only пуш при свернутом приложении доставляется FCM, но молча
/// теряется (диагностика 13.12: POCO, приложение в фоне - шторка пуста).
@pragma('vm:entry-point')
Future<void> gmsMessagingBackgroundHandler(RemoteMessage message) async {
  await PushNotificationService.showPushFromBackground(
    title: message.data['title'] as String? ?? message.notification?.title,
    body: message.data['body'] ?? message.notification?.body ?? '',
    // Данные события для тапа (kind/modelId/domainId/actorId интента релея):
    // тап по показанному из фоновой изоляции уведомлению обрабатывает
    // основной изолят (см. PushNotificationService.handleNotificationTap).
    payload: PushNotificationService.encodePushDataPayload(message.data),
  );
}

/// Провайдер пушей через Firebase Cloud Messaging (требует GMS-сервисы).
/// Платформы: android/ios/macos - как и прежде (см. PushNotificationService).
///
/// На Android-устройствах без GMS getToken() падает - провайдер не
/// инициализируется, токен пишет RuStorePushProvider.
class GmsPushProvider implements PushProvider {
  @override
  String get id => 'gms';

  @override
  Future<bool> isAvailable() async =>
      !kIsWeb && (Platform.isAndroid || Platform.isIOS || Platform.isMacOS);

  @override
  Future<void> start({
    required void Function(PushMessage message) onMessage,
    required void Function(String token) onTokenRefresh,
  }) async {
    final messaging = FirebaseMessaging.instance;
    // Запрашиваем разрешения (на iOS/macOS - обязательно)
    await messaging.requestPermission(alert: true, badge: true, sound: true);

    // Форграунд-показ notification-пушей: баннер показывает сам Firebase.
    // Важно: flutter_local_notifications здесь помочь не может - firebase_messaging
    // перехватывает delegate UNUserNotificationCenter и для чужих (локальных)
    // уведомлений возвращает пустые presentation options, iOS молча их подавляет
    // (диагностика 12.12, iPhone 14 Pro: request добавлялся, баннера не было).
    await messaging.setForegroundNotificationPresentationOptions(
      alert: true,
      badge: true,
      sound: true,
    );

    FirebaseMessaging.onMessage.listen((RemoteMessage message) {
      onMessage(PushMessage(
        providerId: id,
        title: message.notification?.title,
        body: message.notification?.body,
        data: {
          for (final entry in message.data.entries)
            entry.key: entry.value?.toString() ?? '',
        },
      ));
    });

    // Фоновая доставка: при свернутом приложении data-only пуш приходит в
    // фоновую изоляцию - без зарегистрированного обработчика теряется.
    FirebaseMessaging.onBackgroundMessage(gmsMessagingBackgroundHandler);

    messaging.onTokenRefresh.listen(onTokenRefresh);
  }

  @override
  Future<String?> getToken() async => FirebaseMessaging.instance.getToken();
}
