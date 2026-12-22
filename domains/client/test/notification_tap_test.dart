// Тап по уведомлению -> навигация к задаче/списку (шаг 28).
//
// Без реальных пушей: тап имитируется вызовом
// PushNotificationService.handleNotificationTap с собранным
// NotificationResponse; навигация - штатный AppRouterDelegate с
// подставными страницами и In-memory локальным хранилищем.
import 'dart:async' show unawaited;
import 'dart:convert' show jsonEncode;
import 'dart:typed_data' show Uint8List;

import 'package:flutter/material.dart';
import 'package:flutter_local_notifications/flutter_local_notifications.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:kinnee/local_storage/local_storage.dart' show LocalStorage;
import 'package:kinnee/notifications/notification_navigation.dart';
import 'package:kinnee/notifications/notification_payload.dart';
import 'package:kinnee/notifications/push_notification_service.dart';
import 'package:kinnee/repository/repository.dart';
import 'package:kinnee/ui/navigation.dart';

/// Локальное хранилище без Isar: известен только id пользователя
/// (Repository.myId для ветки «пользователь есть» в setNewRoutePath).
class _StubLocalStorage extends LocalStorage {
  _StubLocalStorage(this.userId);

  final String? userId;

  @override
  String? getUserId() => userId;

  @override
  Uint8List? getImage(String id) => null;
}

AppRouterDelegate _delegate() {
  return AppRouterDelegate(
    loginRoutePath: '/login',
    initialRoute: (path: '/splash', constructor: (Repository r) => const Text('splash-page'), args: {}),
    unknownRoute: (path: '/unknown', constructor: (Repository r) => const Text('unknown-page'), args: {}),
    routes: {
      '/tasklist': (Repository r, {String? id}) => Text('tasklist-page:$id'),
      '/tasklists': (Repository r) => const Text('tasklists-page'),
      '/login': (Repository r) => const Text('login-page'),
    },
  );
}

/// Подключение маршрутизатора - ровно как в app.dart.
void _connectHook(AppRouterDelegate delegate) {
  PushNotificationService.onNotificationTap = (Uri routeUri) {
    unawaited(delegate.setNewRoutePath(routeUri));
  };
}

void _tap(String? payload) {
  PushNotificationService.handleNotificationTap(NotificationResponse(
    notificationResponseType: NotificationResponseType.selectedNotification,
    payload: payload,
  ));
}

void main() {
  tearDown(() {
    PushNotificationService.onNotificationTap = null;
  });

  group('Payload уведомления: парсинг', () {
    test('валидный payload со всеми полями', () {
      final p = parseNotificationPayload(
          '{"type":"task_assigned","modelId":"m1","domainId":"d1","actorId":"a1","taskListId":"l1"}');
      expect(p, isNotNull);
      expect(p!.type, 'task_assigned');
      expect(p.modelId, 'm1');
      expect(p.domainId, 'd1');
      expect(p.actorId, 'a1');
      expect(p.taskListId, 'l1');
    });

    test('незнакомые поля игнорируются, недостающие дают \'\' (аддитивный протокол)', () {
      final p = parseNotificationPayload('{"type":"task_completed","futureField":123}');
      expect(p, isNotNull);
      expect(p!.type, 'task_completed');
      expect(p.modelId, '');
      expect(p.taskListId, '');
    });

    test('мусор / пусто / null дают null', () {
      expect(parseNotificationPayload(null), isNull);
      expect(parseNotificationPayload(''), isNull);
      expect(parseNotificationPayload('not json'), isNull);
      expect(parseNotificationPayload('{'), isNull);
      expect(parseNotificationPayload('42'), isNull); // JSON, но не объект
      expect(parseNotificationPayload('[]'), isNull);
      expect(parseNotificationPayload('null'), isNull);
    });

    test('encode -> parse roundtrip', () {
      const source = NotificationPayload(
        type: 'task_completed',
        modelId: 'm2',
        domainId: 'd2',
        actorId: 'a2',
        taskListId: 'l2',
      );
      final p = parseNotificationPayload(encodeNotificationPayload(source))!;
      expect(p.type, source.type);
      expect(p.modelId, source.modelId);
      expect(p.domainId, source.domainId);
      expect(p.actorId, source.actorId);
      expect(p.taskListId, source.taskListId);
    });

    test('payloadFromPushData читает data-карту интента релея', () {
      final p = payloadFromPushData({
        'kind': 'task_completed',
        'title': 'Заголовок',
        'body': 'Текст',
        'modelId': 'm3',
        'domainId': 'd3',
        'actorId': 'a3',
      });
      expect(p.type, 'task_completed');
      expect(p.modelId, 'm3');
      expect(p.domainId, 'd3');
      expect(p.actorId, 'a3');
      expect(p.taskListId, '');
    });
  });

  group('encodePushDataPayload', () {
    test('в пуше есть событие - JSON-строка с полями', () {
      final raw = PushNotificationService.encodePushDataPayload({'kind': 'task_assigned', 'modelId': 'm1'});
      expect(raw, isNotNull);
      final p = parseNotificationPayload(raw);
      expect(p!.type, 'task_assigned');
      expect(p.modelId, 'm1');
    });

    test('в пуше нет события - null', () {
      expect(PushNotificationService.encodePushDataPayload({}), isNull);
      expect(PushNotificationService.encodePushDataPayload({'title': 'привет'}), isNull);
    });
  });

  group('Выбор маршрута по типу события', () {
    test('task_assigned со списком -> список задач', () {
      final p = const NotificationPayload(type: 'task_assigned', modelId: 'm1');
      expect(notificationTapRouteUri(p, taskListId: 'l1'), Uri(path: '/tasklist/l1'));
    });

    test('task_completed без списка -> все списки задач', () {
      final p = const NotificationPayload(type: 'task_completed', modelId: 'm1');
      expect(notificationTapRouteUri(p, taskListId: ''), Uri(path: '/tasklists'));
    });

    test('неизвестный тип события -> навигации нет', () {
      final p = const NotificationPayload(type: 'invitation', modelId: 'm1');
      expect(notificationTapRouteUri(p, taskListId: 'l1'), isNull);
    });

    test('null payload -> навигации нет', () {
      expect(notificationTapRouteUri(null, taskListId: 'l1'), isNull);
    });
  });

  group('resolveNotificationTapRoute (обратный поиск предка)', () {
    test('taskListId из payload - lookup не зовётся', () {
      var lookupCalled = false;
      final uri = resolveNotificationTapRoute(
        jsonEncode({'type': 'task_assigned', 'modelId': 'm1', 'taskListId': 'l1'}),
        taskListLookup: (taskId) {
          lookupCalled = true;
          return 'other';
        },
      );
      expect(lookupCalled, isFalse);
      expect(uri, Uri(path: '/tasklist/l1'));
    });

    test('без taskListId - обратный поиск предка по задаче', () {
      final uri = resolveNotificationTapRoute(
        jsonEncode({'type': 'task_assigned', 'modelId': 'm1'}),
        taskListLookup: (taskId) {
          expect(taskId, 'm1');
          return 'found-list';
        },
      );
      expect(uri, Uri(path: '/tasklist/found-list'));
    });

    test('модель не подгружена (lookup вернул null) -> fallback /tasklists', () {
      final uri = resolveNotificationTapRoute(
        jsonEncode({'type': 'task_completed', 'modelId': 'm1'}),
        taskListLookup: (taskId) => null,
      );
      expect(uri, Uri(path: '/tasklists'));
    });

    test('lookup упал (репозиторий не готов) -> fallback /tasklists, тап не роняется', () {
      final uri = resolveNotificationTapRoute(
        jsonEncode({'type': 'task_assigned', 'modelId': 'm1'}),
        taskListLookup: (taskId) => throw StateError('no repository'),
      );
      expect(uri, Uri(path: '/tasklists'));
    });

    test('мусорный payload -> навигации нет, lookup не зовётся', () {
      var lookupCalled = false;
      final uri = resolveNotificationTapRoute(
        'garbage',
        taskListLookup: (taskId) {
          lookupCalled = true;
          return 'l1';
        },
      );
      expect(lookupCalled, isFalse);
      expect(uri, isNull);
    });
  });

  group('Тап по уведомлению: навигация', () {
    testWidgets('тёплый старт: тап открывает список задач', (tester) async {
      final delegate = _delegate();
      delegate.repository = Repository(localStorage: _StubLocalStorage('me'), remoteStorages: {})..late = false;
      _connectHook(delegate);

      await tester.pumpWidget(MaterialApp.router(
        routerDelegate: delegate,
        routeInformationParser: AppRouteInformationParser(),
      ));
      await tester.pumpAndSettle();
      expect(find.text('splash-page'), findsOneWidget);

      _tap(jsonEncode({
        'type': 'task_assigned',
        'modelId': 't1',
        'domainId': 'd1',
        'actorId': 'a1',
        'taskListId': 'abc',
      }));
      await tester.pumpAndSettle();

      // Делегат перестроил стек: цель ложится поверх головы истории (D8,
      // шаг 32); корневой маршрут с id в аргументах. Голова до тапа -
      // стартовый сплэш.
      expect(
        delegate.navStack.map((e) => e.path).toList(),
        ['/splash', '/tasklist'],
        reason: 'navStack после тапа',
      );

      expect(find.text('tasklist-page:abc'), findsOneWidget);
      expect(find.text('splash-page'), findsNothing);
    });

    testWidgets('холодный старт: тап до готовности репозитория не теряется - применяется вместе со splash-restore', (tester) async {
      final delegate = _delegate();
      // Репозиторий ещё не инициализирован (splash выполняет locateUser).
      delegate.repository = Repository(localStorage: _StubLocalStorage('me'), remoteStorages: {});
      expect(delegate.repository.late, isTrue);
      _connectHook(delegate);

      await tester.pumpWidget(MaterialApp.router(
        routerDelegate: delegate,
        routeInformationParser: AppRouteInformationParser(),
      ));
      await tester.pumpAndSettle();

      _tap(jsonEncode({
        'type': 'task_completed',
        'modelId': 't1',
        'taskListId': 'abc',
      }));
      await tester.pumpAndSettle();

      // Цель отложена, стек не тронут.
      expect(find.text('tasklist-page:abc'), findsNothing);
      expect(find.text('splash-page'), findsOneWidget);

      // Splash завершился: репозиторий готов, стек восстановлен - отложенная
      // цель применяется поверх восстановленного стека.
      delegate.repository.late = false;
      delegate.replaceNavigationStack([NavStackEntry('/tasklists', {})]);
      await tester.pumpAndSettle();

      // Делегат хранит корневой маршрут, id списка - в аргументах записи.
      expect(delegate.navStack.last.path, '/tasklist',
          reason: 'navStack после splash-restore');
      expect(delegate.navStack.last.args['id'], 'abc');
      expect(find.text('tasklist-page:abc'), findsOneWidget);
    });

    testWidgets('мусорный payload: тап не навигирует и не роняет приложение', (tester) async {
      final delegate = _delegate();
      delegate.repository = Repository(localStorage: _StubLocalStorage('me'), remoteStorages: {})..late = false;
      _connectHook(delegate);

      await tester.pumpWidget(MaterialApp.router(
        routerDelegate: delegate,
        routeInformationParser: AppRouteInformationParser(),
      ));
      await tester.pumpAndSettle();

      _tap('not a json');
      _tap(jsonEncode({'type': 'invitation', 'modelId': 'i1'})); // не задачный тип
      await tester.pumpAndSettle();

      expect(find.text('splash-page'), findsOneWidget);
      expect(find.text('tasklist-page'), findsNothing);
      expect(delegate.navStack.single.path, '/splash');
    });

    test('нет маршрутизатора (роутер ещё не подключен) - тап молча игнорируется', () {
      expect(
        () => _tap('{"type":"task_assigned","modelId":"m1","taskListId":"l1"}'),
        returnsNormally,
      );
    });
  });
}
