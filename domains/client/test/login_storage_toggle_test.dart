import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:kinnee/remote_storage/remote_storage.dart';
import 'package:kinnee/repository/repository.dart';
import 'package:kinnee/ui/l10n/app_localizations.dart';
import 'package:kinnee/ui/pages/login_user_create.dart';
import 'package:kinnee/ui/pages/login_user_existing.dart';

import 'fake_local_storage.dart';

// FakeLocalStorage + per-user settings/secrets в памяти (базовый фейк
// настройки не хранит - возвращает null).
class FakeLocalStorageWithSettings extends FakeLocalStorage {
  final Map<String, Map<String, dynamic>> settingsByUser = {};
  final Map<String, Map<String, dynamic>> secretsByUser = {};

  @override
  Map<String, dynamic>? getUserSettings(String userId) => settingsByUser[userId];

  @override
  Future<void> setUserSettings(String userId, Map<String, dynamic> settings) async {
    settingsByUser[userId] = settings;
  }

  @override
  Map<String, dynamic>? getUserSecrets(String userId) => secretsByUser[userId];

  @override
  Future<void> setUserSecrets(String userId, Map<String, dynamic> secrets) async {
    secretsByUser[userId] = secrets;
  }
}

// Заглушка удаленного хранилища: базовый RemoteStorage абстрактный, но все
// методы имеют no-op реализации - достаточно унаследоваться без логики.
class StubRemoteStorage extends RemoteStorage {}

// Репозиторий с заглушкой вместо реальной Firebase-фабрики (тот же прием,
// что TestRepository в repository_test.dart).
class ToggleTestRepository extends Repository {
  ToggleTestRepository({super.localStorage, super.remoteStorages});

  @override
  late final knownRemoteStorages = <String, Function()>{
    'FirebaseRealtimeDatabase': () => StubRemoteStorage(),
  };
}

Widget _page(Widget page) => MaterialApp(
      localizationsDelegates: AppLocalizations.localizationsDelegates,
      supportedLocales: AppLocalizations.supportedLocales,
      home: page,
    );

void main() {
  testWidgets(
    'existing user: checkbox reflects enabled flag and toggles repository state',
    (tester) async {
      final storage = FakeLocalStorageWithSettings();
      final repo = ToggleTestRepository(localStorage: storage);
      // Заранее персистим настройки: хранилище ОТКЛЮЧЕНО (enabled=false).
      await storage.setUserSettings('user123', {
        'remote_storages': {
          'FirebaseRealtimeDatabase': {'instance': 'inst1', 'enabled': false},
        },
      });

      await tester.pumpWidget(_page(LoginUserExistingPage(repo)));

      // Ввод ID подтягивает настройки до нажатия кнопки логина.
      await tester.enterText(find.byType(TextField).first, 'user123');
      await tester.pump();

      final checkbox = find.byType(CheckboxListTile);
      expect(checkbox, findsOneWidget);
      // Регрессия: ранее в isRemoteStorageEnabled передавалась вложенная
      // карта remote_storages вместо полных настроек - чекбокс всегда
      // показывал checked, хотя хранилище отключено.
      expect(tester.widget<CheckboxListTile>(checkbox).value, isFalse);
      expect(find.textContaining('disabled'), findsOneWidget);

      // Включение: чекбокс отмечен, состояние репозитория синхронно.
      await tester.tap(checkbox);
      await tester.pump();
      expect(tester.widget<CheckboxListTile>(checkbox).value, isTrue);
      expect(find.textContaining('disabled'), findsNothing);
      expect(
        Repository.isRemoteStorageEnabled(
          repo.loginSettings!,
          'FirebaseRealtimeDatabase',
        ),
        isTrue,
      );
      expect(repo.connectedStorages.keys, contains('FirebaseRealtimeDatabase'));

      // Выключение обратно: чекбокс снят, сессия хранилище забыла.
      await tester.tap(checkbox);
      await tester.pump();
      expect(tester.widget<CheckboxListTile>(checkbox).value, isFalse);
      expect(
        Repository.isRemoteStorageEnabled(
          repo.loginSettings!,
          'FirebaseRealtimeDatabase',
        ),
        isFalse,
      );
      expect(repo.connectedStorages, isEmpty);
      // Креды при этом не теряются.
      expect(
        repo.loginSettings!
            .getDeep('remote_storages.FirebaseRealtimeDatabase.instance'),
        'inst1',
      );
    },
  );

  testWidgets(
    'create user: checkbox unchecks the default storage and writes enabled=false',
    (tester) async {
      final storage = FakeLocalStorageWithSettings();
      final repo = ToggleTestRepository(localStorage: storage);

      await tester.pumpWidget(_page(CreateUserPage(repo)));

      // Ввод имени создает пользователя с дефолтными настройками
      // (FirebaseRealtimeDatabase включен).
      await tester.enterText(find.byType(TextField).first, 'newbie');
      await tester.pump();

      // Дефолтные настройки включают несколько хранилищ; работаем с Firebase-чекбоксом.
      final checkbox = find.widgetWithText(CheckboxListTile, 'FirebaseRealtimeDatabase');
      expect(checkbox, findsOneWidget);
      expect(tester.widget<CheckboxListTile>(checkbox).value, isTrue);

      await tester.tap(checkbox);
      await tester.pump();

      expect(tester.widget<CheckboxListTile>(checkbox).value, isFalse);
      expect(find.textContaining('disabled'), findsOneWidget);
      // Флаг доезжает до настроек модели пользователя.
      final user = tester
          .state<CreateUserPageState>(find.byType(CreateUserPage))
          .user;
      expect(
        Repository.isRemoteStorageEnabled(user!.settings, 'FirebaseRealtimeDatabase'),
        isFalse,
      );
      expect(
        user.settings.getDeep('remote_storages.FirebaseRealtimeDatabase.instance'),
        'closers-cd24f',
      );
    },
  );
}
