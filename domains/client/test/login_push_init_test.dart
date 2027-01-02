import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:kinnee/notifications/push_notification_service.dart';
import 'package:kinnee/repository/repository.dart';
import 'package:kinnee/remote_storage/remote_storage.dart';
import 'package:kinnee/ui/keys.dart';
import 'package:kinnee/ui/l10n/app_localizations.dart';
import 'package:kinnee/ui/pages/home.dart';
import 'package:kinnee/ui/pages/login.dart';

import 'fake_local_storage.dart';

/// Транспорт без сети: init/auth/create отвечают заглушками базового класса,
/// как реальный транспорт без Firebase-приложения.
class _OfflineRemoteStorage extends RemoteStorage {}

class _TestRepository extends Repository {
  _TestRepository({super.localStorage}) : super(remoteStorages: {});

  @override
  late final knownRemoteStorages = <String, Function()>{
    'FirebaseRealtimeDatabase': () => _OfflineRemoteStorage(),
  };
}

void main() {
  // Провайдеры пушей инициализировались только при старте приложения
  // (App.locateUser): токен push_tokens/<uid> появлялся в remote лишь после
  // перезапуска. Теперь - сразу после входа, во всех трёх ветках логина.
  testWidgets('blank user login initializes push providers without a restart', (tester) async {
    final repository = _TestRepository(localStorage: FakeLocalStorage());
    Repository.instance = repository;
    final loggedIn = <String>[];
    await tester.pumpWidget(
      MaterialApp(
        localizationsDelegates: AppLocalizations.localizationsDelegates,
        supportedLocales: AppLocalizations.supportedLocales,
        locale: const Locale('ru'),
        home: LoginPage(
          repository,
          onLoggedIn: (r) async => loggedIn.add(r.myId ?? 'null'),
        ),
        routes: {
          HomePage.routeName: (_) => const Scaffold(body: Text('home stub')),
        },
      ),
    );

    await tester.tap(find.text('Попробовать'));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(UiKeys.saveCredentialsConfirmCheckbox));
    await tester.pump();
    await tester.tap(find.byIcon(Icons.arrow_forward));
    await tester.pumpAndSettle();

    expect(find.text('home stub'), findsOneWidget);
    // Фоновая настройка логина (хранилища, учетка, очередь) идёт после
    // перехода - даем ей завершиться.
    for (var i = 0; i < 40 && loggedIn.isEmpty; i++) {
      await tester.pump(const Duration(milliseconds: 50));
    }
    expect(loggedIn, [repository.myId]);
    // Модель пользователя поставлена в очередь на синк: на сервере она
    // появляется без первого изменения и без перезапуска.
    expect(
      repository.outgoingChanges.where((m) => m is User && m.id == repository.myId),
      hasLength(1),
    );
  });

  test('push init is skipped for a non-RTDB home storage', () async {
    // Пуши - только при «доме» RTDB (шаг 40 v1, D11): релей читает
    // push_intents/push_tokens только RTDB. При не-RTDB «доме» initOnLogin
    // завершается, не касаясь провайдеров (в VM-тесте касание плагинов
    // упало бы MissingPluginException).
    final repository = _TestRepository(localStorage: FakeLocalStorage());
    Repository.instance = repository;
    final user = User(name: 'home-appwrite');
    repository.me = user;
    user.storageKey = 'Appwrite';

    await expectLater(
      PushNotificationService.instance.initOnLogin(repository),
      completes,
    );
  });
}
