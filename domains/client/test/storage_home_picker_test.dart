import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:kinnee/repository/repository.dart';
import 'package:kinnee/remote_storage/remote_storage.dart';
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

// Репозиторий с усеченным набором фабрик (тот же прием, что TestRepository
// в repository_test.dart): каталог пикера показывается пересеченным с
// известными типами (homeStorageChoices).
class PickerTestRepository extends Repository {
  PickerTestRepository({super.localStorage, super.remoteStorages});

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
    'create user: home defaults to RTDB; Appwrite/Supabase shown unavailable, no Firestore',
    (tester) async {
      final repo = Repository(localStorage: FakeLocalStorage());

      await tester.pumpWidget(_page(CreateUserPage(repo)));

      // Ввод имени создает пользователя с «домом» по умолчанию (RTDB).
      await tester.enterText(find.byType(TextField).first, 'newbie');
      await tester.pump();

      // Каталог пикера: Firebase, Appwrite, Supabase. Firestore (D9)
      // и неизвестные каталогу типы не показываются.
      final radios = find.byType(RadioListTile<String>);
      expect(radios, findsNWidgets(3));
      expect(find.widgetWithText(RadioListTile<String>, 'Firestore'), findsNothing);
      expect(find.text('CloudFirestore'), findsNothing);

      final firebase = find.widgetWithText(RadioListTile<String>, 'Firebase');
      final appwrite = find.widgetWithText(RadioListTile<String>, 'Appwrite');
      final supabase = find.widgetWithText(RadioListTile<String>, 'Supabase');

      // RTDB выбран по умолчанию и активен.
      expect(tester.widget<RadioListTile<String>>(firebase).groupValue,
          'FirebaseRealtimeDatabase');
      expect(
        tester.widget<RadioListTile<String>>(firebase).onChanged,
        isNotNull,
      );
      // Appwrite и Supabase - недействующие (D10): не выбраны, радио погашено.
      expect(tester.widget<RadioListTile<String>>(appwrite).groupValue,
          isNot('Appwrite'));
      expect(tester.widget<RadioListTile<String>>(appwrite).onChanged, isNull);
      expect(tester.widget<RadioListTile<String>>(supabase).onChanged, isNull);
      // Подписи недействующих строк (D10) и пуши (D11) - по одной на строку.
      expect(
        find.textContaining('after strict access rules'),
        findsNWidgets(2),
      );
      expect(find.textContaining('no push notifications'), findsNWidgets(2));

      // Выбор «дома» применен к модели (D1-D2): storageKey указывает на
      // RTDB, в remote_storages остался только он - учетка создается
      // только в «доме».
      final state = tester.state<CreateUserPageState>(
        find.byType(CreateUserPage),
      );
      expect(state.user!.storageKey, 'FirebaseRealtimeDatabase');
      final storages =
          state.user!.settings.getDeep('remote_storages') as Map;
      expect(storages.keys, ['FirebaseRealtimeDatabase']);
      expect(
        state.user!.settings
            .getDeep('remote_storages.FirebaseRealtimeDatabase.instance'),
        'closers-cd24f',
      );
    },
  );

  testWidgets(
    'create user: unavailable storages cannot be picked as home',
    (tester) async {
      final repo = Repository(localStorage: FakeLocalStorage());

      await tester.pumpWidget(_page(CreateUserPage(repo)));
      await tester.enterText(find.byType(TextField).first, 'newbie');
      await tester.pump();

      // Тап по погашенному радио ничего не делает (D10).
      await tester.tap(find.widgetWithText(RadioListTile<String>, 'Appwrite'));
      await tester.pump();

      final firebase = find.widgetWithText(RadioListTile<String>, 'Firebase');
      expect(tester.widget<RadioListTile<String>>(firebase).groupValue,
          'FirebaseRealtimeDatabase');
      final state = tester.state<CreateUserPageState>(
        find.byType(CreateUserPage),
      );
      expect(state.user!.storageKey, 'FirebaseRealtimeDatabase');
    },
  );

  testWidgets(
    'existing user: picker reflects stored enabled state; home cannot be deselected',
    (tester) async {
      final storage = FakeLocalStorageWithSettings();
      final repo = PickerTestRepository(localStorage: storage);
      // Заранее персистим настройки: «дом» ОТКЛЮЧЕН (enabled=false).
      // Явные <String, dynamic> - как реальная прод-ветка (json из Isar
      // декодируется в Map<String, dynamic>): setDeep кладет Map<String,
      // dynamic> в слот, и литерал с выводом Map<String, Object> уронил бы
      // запись TypeError'ом - артефакт фикстуры, не прод-пути.
      await storage.setUserSettings('user123', {
        'remote_storages': <String, dynamic>{
          'FirebaseRealtimeDatabase': <String, dynamic>{
            'instance': 'inst1',
            'enabled': false,
          },
        },
      });

      await tester.pumpWidget(_page(LoginUserExistingPage(repo)));

      // Ввод ID подтягивает настройки до нажатия кнопки логина.
      await tester.enterText(find.byType(TextField).first, 'user123');
      await tester.pump();

      // Отключенный «дом» не выбран (галку снять нельзя, D4 - здесь
      // включенных offered-типов нет вовсе).
      final firebase = find.widgetWithText(RadioListTile<String>, 'Firebase');
      expect(firebase, findsOneWidget);
      expect(
        tester.widget<RadioListTile<String>>(firebase).groupValue,
        isNull,
      );

      // Выбор «дома» включает хранилище: настройки, сессия, инстанс
      // сохраненный (не перезаписан дефолтом).
      await tester.tap(firebase);
      await tester.pump();
      expect(tester.widget<RadioListTile<String>>(firebase).groupValue,
          'FirebaseRealtimeDatabase');
      expect(
        Repository.isRemoteStorageEnabled(
          repo.loginSettings!,
          'FirebaseRealtimeDatabase',
        ),
        isTrue,
      );
      expect(repo.connectedStorages.keys, contains('FirebaseRealtimeDatabase'));
      expect(
        repo.loginSettings!
            .getDeep('remote_storages.FirebaseRealtimeDatabase.instance'),
        'inst1',
      );

      // Повторный тап по выбранному «дому» не снимает его (D4) - выбор
      // идемпотентен.
      await tester.tap(firebase);
      await tester.pump();
      expect(tester.widget<RadioListTile<String>>(firebase).groupValue,
          'FirebaseRealtimeDatabase');
      expect(
        Repository.isRemoteStorageEnabled(
          repo.loginSettings!,
          'FirebaseRealtimeDatabase',
        ),
        isTrue,
      );
    },
  );

  testWidgets(
    'existing user: legacy entries stay untouched, unknown types do not break the picker',
    (tester) async {
      final storage = FakeLocalStorageWithSettings();
      final repo = PickerTestRepository(localStorage: storage);
      // Легаси-настройки: RTDB включен + неизвестный этой сборке тип
      // (настройки от новее клиента). Явные <String, dynamic> - как
      // реальная прод-ветка (см. комментарий в предыдущем тесте).
      await storage.setUserSettings('user123', {
        'remote_storages': <String, dynamic>{
          'FirebaseRealtimeDatabase': <String, dynamic>{'instance': 'inst1'},
          'StorageFromNewerBuild': <String, dynamic>{
            'instance': 'https://example.invalid'
          },
        },
      });

      await tester.pumpWidget(_page(LoginUserExistingPage(repo)));
      await tester.enterText(find.byType(TextField).first, 'user123');
      await tester.pump();

      // Неизвестный тип не показывается; текущий «дом» - включенный RTDB.
      expect(find.textContaining('StorageFromNewerBuild'), findsNothing);
      final firebase = find.widgetWithText(RadioListTile<String>, 'Firebase');
      expect(tester.widget<RadioListTile<String>>(firebase).groupValue,
          'FirebaseRealtimeDatabase');

      // Повторный выбор «дома» не трогает легаси-записи (D5).
      await tester.tap(firebase);
      await tester.pump();
      expect(
        repo.loginSettings!.getDeep('remote_storages.StorageFromNewerBuild'),
        {'instance': 'https://example.invalid'},
      );
    },
  );

  testWidgets(
    'existing user: known-but-unoffered storage (Firestore) is hidden and preserved',
    (tester) async {
      final storage = FakeLocalStorageWithSettings();
      // Полный набор фабрик - Firestore известен сборке, но в пикере его
      // нет (D9).
      final repo = Repository(localStorage: storage);
      await storage.setUserSettings('user123', {
        'remote_storages': <String, dynamic>{
          'FirebaseRealtimeDatabase': <String, dynamic>{'instance': 'inst1'},
          'CloudFirestore': <String, dynamic>{'instance': 'closers-cd24f'},
        },
      });

      await tester.pumpWidget(_page(LoginUserExistingPage(repo)));
      await tester.enterText(find.byType(TextField).first, 'user123');
      await tester.pump();

      // Firestore не предлагается; текущий «дом» - RTDB (первый включенный
      // offered-тип каталога).
      expect(find.widgetWithText(RadioListTile<String>, 'Firestore'), findsNothing);
      final firebase = find.widgetWithText(RadioListTile<String>, 'Firebase');
      expect(tester.widget<RadioListTile<String>>(firebase).groupValue,
          'FirebaseRealtimeDatabase');

      // Легаси-запись Firestore сохраняется (D5).
      await tester.tap(firebase);
      await tester.pump();
      expect(
        repo.loginSettings!.getDeep('remote_storages.CloudFirestore'),
        {'instance': 'closers-cd24f'},
      );
    },
  );

  testWidgets(
    'existing user: legacy with only non-offered storage enabled - nothing selected',
    (tester) async {
      final storage = FakeLocalStorageWithSettings();
      final repo = Repository(localStorage: storage);
      // Легаси: RTDB явно выключен, Appwrite включен (инстанс сохранен).
      await storage.setUserSettings('user123', {
        'remote_storages': <String, dynamic>{
          'FirebaseRealtimeDatabase': <String, dynamic>{
            'instance': 'inst1',
            'enabled': false,
          },
          'Appwrite': <String, dynamic>{
            'instance': 'https://fra.cloud.appwrite.io/v1',
          },
        },
      });

      await tester.pumpWidget(_page(LoginUserExistingPage(repo)));
      await tester.enterText(find.byType(TextField).first, 'user123');
      await tester.pump();

      // «Домом» может быть только offered-тип: включенный Appwrite не выбор
      // - ничего не выбрано, Firebase невыбран и доступен.
      final firebase = find.widgetWithText(RadioListTile<String>, 'Firebase');
      expect(
        tester.widget<RadioListTile<String>>(firebase).groupValue,
        isNull,
      );
      expect(
        tester.widget<RadioListTile<String>>(firebase).onChanged,
        isNotNull,
      );
      // Легаси-подключенный Appwrite показывает инстанс, а не подпись D10;
      // подпись D10 - только у Supabase.
      final appwrite = find.widgetWithText(RadioListTile<String>, 'Appwrite');
      expect(
        tester.widget<RadioListTile<String>>(appwrite).groupValue,
        isNot('Appwrite'),
      );
      expect(tester.widget<RadioListTile<String>>(appwrite).onChanged, isNull);
      expect(find.text('https://fra.cloud.appwrite.io/v1'), findsOneWidget);
      expect(find.textContaining('after strict access rules'), findsOneWidget);

      // Тап по Firebase делает его «домом».
      await tester.tap(firebase);
      await tester.pump();
      expect(
        tester.widget<RadioListTile<String>>(firebase).groupValue,
        'FirebaseRealtimeDatabase',
      );
      expect(
        Repository.isRemoteStorageEnabled(
          repo.loginSettings!,
          'FirebaseRealtimeDatabase',
        ),
        isTrue,
      );
    },
  );

  test('selectLoginHomeStorage rejects an unknown storage type', () async {
    // Образец «unknown-type»: явное подключение типа вне knownRemoteStorages
    // - ошибка, настройки не меняются.
    final storage = FakeLocalStorageWithSettings();
    final repo = PickerTestRepository(localStorage: storage);
    repo.loadUserSettings('user123');

    final ok = await repo.selectLoginHomeStorage('user123', 'NoSuchStorage');

    expect(ok, isFalse);
    expect(
      repo.loginSettings!.getDeep('remote_storages.NoSuchStorage'),
      isNull,
    );
    expect(repo.connectedStorages, isEmpty);
  });

  test('applyHomeStorage replaces default settings with the home only', () {
    // Новый пользователь получает дефолт (только RTDB); выбор не-дефолтного
    // offered-типа (когда появится) вычищает прочие записи из remote_storages.
    final user = User(name: 'someone');
    expect(
      (user.settings.getDeep('remote_storages') as Map).keys,
      ['FirebaseRealtimeDatabase'],
    );

    Repository.applyHomeStorage(user, Repository.defaultHomeStorageType);

    expect(user.storageKey, 'FirebaseRealtimeDatabase');
    final storages = user.settings.getDeep('remote_storages') as Map;
    expect(storages.keys, ['FirebaseRealtimeDatabase']);
    expect(
      user.settings.getDeep('remote_storages.FirebaseRealtimeDatabase.instance'),
      'closers-cd24f',
    );
  });
}
