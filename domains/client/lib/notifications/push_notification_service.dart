import 'dart:async' show unawaited;
import 'dart:io' show Platform;
import 'dart:ui' show Locale, PlatformDispatcher;

import 'package:flutter/foundation.dart';
import 'package:flutter_local_notifications/flutter_local_notifications.dart';

import 'package:kinnee/repository/repository.dart';
import 'package:kinnee/notifications/notification_navigation.dart';
import 'package:kinnee/notifications/notification_payload.dart';
import 'package:kinnee/notifications/push_provider.dart';
import 'package:kinnee/notifications/providers/gms_push_provider.dart';
import 'package:kinnee/notifications/providers/rustore_push_provider.dart';
import 'package:kinnee/ui/l10n/app_localizations.dart';

/// Сервис пуш-уведомлений.
///
/// Каналы доставки - провайдеры (см. PushProvider); инициализируются все
/// доступные на устройстве, каждый сохраняет свой токен в RTDB:
/// `push_tokens/<userId>/<deviceId>` {token, platform, provider}. Отправитель
/// выбирает канал по полю provider.
///   - gms: firebase_messaging (android/ios/macos с GMS);
///   - rustore: RuStore Push Kit (android без GMS; требует сборку с
///     --dart-define=RUSTORE_PROJECT_ID).
/// linux/windows: FCM/RuStore не поддерживаются - только локальные
/// уведомления при запущенном приложении (события приходят по подписке на
/// реестры).
/// Пуши - только UX-уведомления, не транспорт данных.
class PushNotificationService {
  PushNotificationService._();
  static final PushNotificationService instance = PushNotificationService._();

  final FlutterLocalNotificationsPlugin _localNotifications = FlutterLocalNotificationsPlugin();
  final Set<String> _initializedProviders = {};
  bool _initialized = false;

  /// Провайдеры, доступные на этой платформе (доступность на устройстве
  /// дополнительно проверяет каждый провайдер в isAvailable()).
  static List<PushProvider> _providers() => [
        GmsPushProvider(),
        if (!kIsWeb && Platform.isAndroid) RuStorePushProvider(),
      ];

  /// Инициализация локальных уведомлений (вызывается один раз из main()).
  Future<void> initLocalNotifications() async {
    if (_initialized) return;
    _initialized = true;

    // Локальные уведомления - на всех платформах (форграунд и desktop).
    // Все видимые пользователю строки - из ARB на языке устройства.
    final androidSettings = AndroidInitializationSettings('@mipmap/ic_launcher');
    final iosSettings = DarwinInitializationSettings();
    final macosSettings = DarwinInitializationSettings();
    final linuxSettings = LinuxInitializationSettings(defaultActionName: strings.notificationsOpenAction);
    final initSettings = InitializationSettings(
      android: androidSettings,
      iOS: iosSettings,
      macOS: macosSettings,
      linux: linuxSettings,
    );
    await _localNotifications.initialize(
      settings: initSettings,
      onDidReceiveNotificationResponse: handleNotificationTap,
    );

    // Разрешение на уведомления на Android 13+ (POST_NOTIFICATIONS).
    // Запрос - только когда право еще НЕ выдано: повторный request при
    // выданном праве (patrol-грант в MainActivityTest, adb pm grant) гонка
    // с системой - колбэк диалога не приходит и future не завершается
    // никогда (A15, 25.12: тест замирал молча на initLocalNotifications).
    // Пользователю лишний запрос тоже не нужен.
    if (!kIsWeb && Platform.isAndroid) {
      final androidPlugin = _localNotifications.resolvePlatformSpecificImplementation<AndroidFlutterLocalNotificationsPlugin>();
      final granted = await androidPlugin?.areNotificationsEnabled() ?? true;
      if (!granted) {
        await androidPlugin?.requestNotificationsPermission();
      }
      // Имя канала показывается в системных настройках: после смены языка
      // устройства оно должно обновиться. Важность и звук канала неизменяемы,
      // а имя система обновляет при повторном createNotificationChannel -
      // поэтому канал пересоздаём на каждом старте с именем на текущем языке.
      await androidPlugin?.createNotificationChannel(_androidNotificationChannel);
      // Канал прежней версии приложения удаляем: иначе у уже установленных
      // приложений он навсегда остаётся в системных настройках со старым
      // именем и важностью.
      await androidPlugin?.deleteNotificationChannel(channelId: 'closers_events');
    }
  }

  /// Строки для [locale] (по умолчанию - язык устройства): сервис не имеет
  /// BuildContext, поэтому выбирает локализацию так же, как
  /// MaterialApp.localeResolutionCallback - незнакомая локаль дает
  /// английский. Работает и в фоновой изоляции пуши.
  static AppLocalizations stringsFor(Locale? locale) {
    final wanted = locale ?? const Locale('en');
    for (final supported in AppLocalizations.supportedLocales) {
      if (supported.languageCode == wanted.languageCode) return lookupAppLocalizations(supported);
    }
    return lookupAppLocalizations(const Locale('en'));
  }

  /// Строки на языке устройства (для сервиса без BuildContext и фоновой
  /// изоляции).
  /// Локаль устройства. Во фоновой изоляции пуши PlatformDispatcher может не
  /// знать локаль (пустой язык) - тогда берем имя локали платформы.
  static Locale? get _deviceLocale {
    final locale = PlatformDispatcher.instance.locale;
    if (locale.languageCode.isNotEmpty) return locale;
    if (kIsWeb) return null;
    final parts = Platform.localeName.replaceAll('_', '-').split('-');
    if (parts.isEmpty || parts.first.isEmpty) return null;
    return Locale(parts.first, parts.length > 1 ? parts[1] : null);
  }

  static AppLocalizations get strings => stringsFor(_deviceLocale);

  /// Заголовок уведомления: [title], а если он отсутствует или пуст - имя
  /// приложения на языке устройства (такой пуш не должен показываться с
  /// пустым заголовком).
  static String titleOrApp(String? title) =>
      (title == null || title.isEmpty) ? strings.applicationTitle : title;

  /// Маршрутизатор тапов по уведомлениям: App подключает делегата навигации
  /// (app.dart, при создании роутера). null - тап только открывает
  /// приложение (роутер ещё не подключен).
  static void Function(Uri routeUri)? onNotificationTap;

  /// Payload-строка для локального уведомления из data-карты доставленного
  /// пуша (см. payloadFromPushData); null, если события в пуше нет.
  static String? encodePushDataPayload(Map<String, dynamic> data) {
    final payload = payloadFromPushData(data);
    if (payload.type.isEmpty && payload.modelId.isEmpty) return null;
    return encodeNotificationPayload(payload);
  }

  /// Обработчик тапа по локальному уведомлению. Один на все инициализации
  /// плагина - форграунд (initLocalNotifications) и фоновая изоляция
  /// (showPushFromBackground). Некликабельные случаи (нет маршрутизатора,
  /// мусорный/чужой payload, не готов репозиторий) не роняют тап -
  /// приложение просто открывается.
  static void handleNotificationTap(NotificationResponse response) {
    final navigate = onNotificationTap;
    if (navigate == null) return;
    final uri = resolveNotificationTapRoute(
      response.payload,
      // Обратный поиск списка задач (Task -> TaskList, любая глубина) по
      // локальному хранилищу - local-first, модель обычно уже на устройстве.
      // Repository.instance не присвоен (ранний тап, фоновая изоляция) -
      // lookup бросит LateInitializationError, resolve вернёт fallback.
      taskListLookup: (taskId) {
        final repository = Repository.instance;
        final task = repository.getModel<Task>(taskId, null);
        return task == null ? null : repository.ancestorIdOf<TaskList>(task);
      },
    );
    if (uri != null) navigate(uri);
  }

  /// id канала событий Android (имя канала - локализованное, см. [_androidChannel]).
  static const channelId = 'kinnee_events';

  static AndroidNotificationChannel get _androidNotificationChannel => AndroidNotificationChannel(
        channelId,
        strings.notificationsChannelName,
        importance: Importance.defaultImportance,
      );

  static AndroidNotificationDetails get _androidChannel => AndroidNotificationDetails(
        channelId,
        strings.notificationsChannelName,
        importance: Importance.defaultImportance,
        priority: Priority.defaultPriority,
      );

  /// Инициализация провайдеров пушей после логина (когда репозиторий знает myId).
  /// Вызывается из App.locateUser после repository.init и из экрана логина
  /// (fire-and-forget - старт приложения и вход не ждут сеть).
  Future<void> initOnLogin(Repository repository) async {
    // Пуши - только при «доме» RTDB (шаг 40 v1, D11): релей читает
    // push_intents/push_tokens только RTDB проекта Firebase. При не-RTDB
    // «доме» пуши выключены (подпись в пикере экрана входа) - и при старте
    // (App.locateUser), и после входа (LoginPage). Легаси с пустым
    // storageKey не трогаются (D5): поведение как раньше.
    final homeKey =
        repository.myId == null ? '' : repository.me.storageKey;
    if (homeKey.isNotEmpty && homeKey != Repository.defaultHomeStorageType) {
      alphaLog(
        'push.disabled_non_rtdb_home',
        status: homeKey,
      );
      return;
    }
    // Слушатель возврата сети регистрируется ДО инициализации: офлайн она
    // занимает до 40 с (таймауты провайдеров), и событие, пришедшее в этом
    // окне, иначе терялось бы. При офлайн-логине провайдеры остаются без
    // токена (нет сети): повторяем инициализацию, когда хранилища снова
    // готовы. Идемпотентно по провайдерам.
    if (_reconnectWatched.add(repository)) {
      repository.addOnRemoteReadyListener(() {
        unawaited(_initProviders(repository).catchError(
          (Object error) {
            alphaLog('push.init_reconnect.failed', error: error);
          },
        ));
      });
    }
    await _initProviders(repository);
  }

  final Set<Repository> _reconnectWatched = {};

  /// Провайдеры, у которых уже оформлены подписки (start): повторные
  /// инициализации догоняют только токен, без дублирования onMessage.
  final Set<String> _startedProviders = {};

  Future<void> _initProviders(Repository repository) async {
    await initLocalNotifications();
    for (final provider in _providers()) {
      await _initProvider(provider, repository);
    }
  }

  Future<void> _initProvider(PushProvider provider, Repository repository) async {
    if (_initializedProviders.contains(provider.id)) return;
    try {
      // Сеть может не отвечать: не даём инициализации провайдера зависнуть.
      await _doInitProvider(provider, repository).timeout(
        const Duration(seconds: 20),
        onTimeout: () {
          alphaLog('push.provider_init.timeout', id: provider.id);
        },
      );
      _initializedProviders.add(provider.id);
    } catch (e) {
      alphaLog('push.provider_init.failed', id: provider.id, error: e);
    }
  }

  Future<void> _doInitProvider(PushProvider provider, Repository repository) async {
    if (!await provider.isAvailable()) return;
    // Подписки оформляются один раз: повторная инициализация (токен не
    // сохранён офлайн) не должна плодить дубли onMessage/onTokenRefresh.
    if (!_startedProviders.contains(provider.id)) {
      await provider.start(
        onMessage: _handlePushMessage,
        onTokenRefresh: (token) {
          _saveToken(repository, provider.id, token);
        },
      );
      _startedProviders.add(provider.id);
    }
    // Сохраняем токен устройства (по нему отправитель находит канал доставки).
    final token = await provider.getToken();
    if (token != null && !await _saveToken(repository, provider.id, token)) {
      // Токен получен, но в remote не записан (нет сети или аккаунта -
      // офлайн-логин: токен приходит раньше регистрации). Инициализация
      // считается незавершённой и повторится, когда хранилища снова готовы.
      throw StateError('Push provider ${provider.id}: token was not saved');
    }
  }

  void _handlePushMessage(PushMessage message) {
    // Payload тапа: поля события из data-карты пуша (kind/modelId/domainId/
    // actorId интента релея; формат интента не изменился). Для пуша без
    // события - null, тап по такому уведомлению просто открывает приложение.
    final payload = encodePushDataPayload(message.data);
    if (message.title != null || message.body != null) {
      // Notification-пуш при открытом приложении:
      //   - iOS/macOS: баннер показывает сам firebase_messaging через
      //     setForegroundNotificationPresentationOptions (см. GmsPushProvider);
      //   - Android + gms: firebase_messaging в форграунде notification-пуши
      //     НЕ показывает - без локального show пуш молча теряется
      //     (диагностика 12.12, POCO HyperOS / P20 EMUI: dumpsys notification
      //     новой записи не создает);
      //   - Android + rustore: SDK показывает сам (см. displayedByProvider) -
      //     локальный show дал бы дубль (диагностика 12.12, AYYA: две записи -
      //     каналы ru.mail.vkpns.* и kinnee_events).
      if (!kIsWeb && Platform.isAndroid && !message.displayedByProvider) {
        _showLocalNotification(
          title: titleOrApp(message.title ?? message.data['title']),
          body: message.body ?? message.data['body'] ?? '',
          payload: payload,
        );
      }
      return;
    }
    // Data-only сообщение: локальный show на всех платформах. На iOS баннер
    // в форграунде может подавляться (firebase_messaging перехватывает
    // delegate UNUserNotificationCenter и возвращает пустые presentation
    // options чужим локальным уведомлениям - диагностика 12.12, iPhone 14
    // Pro), уведомление остаётся в Центре; в фоне локальный show доходит
    // до показа (см. gmsMessagingBackgroundHandler).
    _showLocalNotification(
      title: titleOrApp(message.data['title']),
      body: message.data['body'] ?? '',
      payload: payload,
    );
  }

  /// Записывает токен в хранилища; true - хотя бы в одно записан.
  Future<bool> _saveToken(Repository repository, String providerId, String? token) async {
    if (token == null || repository.myId == null) return false;
    var saved = false;
    try {
      final deviceId = token.hashCode.toString(); // упрощенный deviceId по токену
      // Токены пишем только в хранилища, администрируемые самим пользователем
      // (его личное хранилище по storageKey). В доменные/чужие хранилища токены
      // не попадают: их читают другие участники - риск спуфинга уведомлений.
      final myStorageKey = repository.me.storageKey;
      final targetStorages = myStorageKey.isNotEmpty
          ? {if (repository.connectedStorages[myStorageKey] != null) myStorageKey: repository.connectedStorages[myStorageKey]!}
          : repository.connectedStorages;
      for (var storageEntry in targetStorages.entries) {
        // Замок схемы: в залоченное хранилище не-модели не пишутся (шаг 10).
        if (repository.isStorageSchemaLocked(storageEntry.value)) continue;
        try {
          saved = await storageEntry.value.saveRaw('push_tokens/${repository.myId}/$deviceId', {
            'token': token,
            'platform': defaultTargetPlatform.name,
            'provider': providerId,
          }) || saved;
        } catch (e) {
          alphaLog('push.token_save.failed', status: storageEntry.key, error: e);
        }
      }
    } catch (e) {
      alphaLog('push.token_save.failed', error: e);
    }
    return saved;
  }

  Future<void> _showLocalNotification({required String title, required String body, String? payload}) async {
    await _localNotifications.show(
      id: DateTime.now().millisecondsSinceEpoch.remainder(100000),
      title: title,
      body: body,
      notificationDetails: _notificationDetails,
      payload: payload,
    );
  }

  /// Показ пуша из фоновой изоляции (firebase_messaging onBackgroundMessage,
  /// см. gmsMessagingBackgroundHandler). Фоновая изоляция не наследует
  /// состояние приложения: плагин локальных уведомлений там не
  /// инициализирован - создаем и инициализируем свой инстанс. Без этого
  /// data-only пуш при свернутом приложении молча теряется (диагностика
  /// 13.12: POCO, приложение в фоне - в шторке пусто, FCM доставлен).
  ///
  /// [payload] - данные события для тапа (см. encodePushDataPayload): тап
  /// обрабатывает основной изолят через [handleNotificationTap].
  @pragma('vm:entry-point')
  static Future<void> showPushFromBackground({String? title, String? body, String? payload}) async {
    final plugin = FlutterLocalNotificationsPlugin();
    const initSettings = InitializationSettings(
      android: AndroidInitializationSettings('@mipmap/ic_launcher'),
      iOS: DarwinInitializationSettings(),
      macOS: DarwinInitializationSettings(),
    );
    await plugin.initialize(
      settings: initSettings,
      onDidReceiveNotificationResponse: handleNotificationTap,
    );
    await plugin.show(
      id: DateTime.now().millisecondsSinceEpoch.remainder(100000),
      // Заголовок отсутствует (пуш без title) - имя приложения на языке
      // устройства; фоновая изоляция знает только PlatformDispatcher.
      title: titleOrApp(title),
      body: body,
      notificationDetails: _notificationDetails,
      payload: payload,
    );
  }

  /// Детали уведомления. Имя Android-канала - на языке устройства; для уже
  /// созданного канала система обновляет имя при повторном
  /// createNotificationChannel (см. initLocalNotifications).
  static NotificationDetails get _notificationDetails => NotificationDetails(
    android: _androidChannel,
    // Без явных present-флагов плагин вернёт пустые presentation options -
    // iOS при открытом приложении молча не покажет уведомление ни баннером,
    // ни в центре (проверено на iOS 16: request добавлен, но suppressed).
    iOS: DarwinNotificationDetails(
      presentBanner: true,
      presentList: true,
      presentAlert: true,
      presentSound: true,
      presentBadge: true,
    ),
    macOS: DarwinNotificationDetails(
      presentBanner: true,
      presentList: true,
      presentAlert: true,
      presentSound: true,
      presentBadge: true,
    ),
  );

  /// Показ локального уведомления (для событий, обнаруженных по подписке на
  /// реестры). [payload] - данные события для тапа (см. encodePushDataPayload
  /// и handleNotificationTap): без него тап просто открывает приложение.
  Future<void> showEvent({
    required String title,
    required String body,
    String? payload,
  }) async {
    await _showLocalNotification(title: title, body: body, payload: payload);
  }
}
