import 'dart:ui' show Locale;

import 'package:flutter_test/flutter_test.dart';

import 'package:kinnee/notifications/push_notification_service.dart';

// Ревью PR #109: никаких хардкодов поверх локали. Сервис не имеет
// BuildContext - локализацию выбирает по языку устройства так же, как
// MaterialApp.localeResolutionCallback.
void main() {
  group('PushNotificationService.stringsFor', () {
    test('device language selects channel name, action and app title', () {
      final ru = PushNotificationService.stringsFor(const Locale('ru'));
      expect(ru.notificationsChannelName, 'События');
      expect(ru.notificationsOpenAction, 'Открыть');
      expect(ru.applicationTitle, 'Близкие');

      final en = PushNotificationService.stringsFor(const Locale('en', 'US'));
      expect(en.notificationsChannelName, 'Events');
      expect(en.notificationsOpenAction, 'Open');
      expect(en.applicationTitle, 'Kinnee');
    });

    test('unknown or missing locale falls back to English like MaterialApp', () {
      expect(PushNotificationService.stringsFor(const Locale('de')).notificationsChannelName, 'Events');
      expect(PushNotificationService.stringsFor(null).applicationTitle, 'Kinnee');
    });

    test('events channel id is stable (name is localized, id is not)', () {
      expect(PushNotificationService.channelId, 'kinnee_events');
    });
  });
}
