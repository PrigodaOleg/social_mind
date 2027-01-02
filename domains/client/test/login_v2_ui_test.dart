import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:kinnee/remote_storage/remote_storage.dart';
import 'package:kinnee/repository/repository.dart';
import 'package:kinnee/ui/keys.dart';
import 'package:kinnee/ui/l10n/app_localizations.dart';
import 'package:kinnee/ui/pages/home.dart';
import 'package:kinnee/ui/pages/login.dart';
import 'package:kinnee/ui/pages/login_storage_draft.dart';

import 'testing/memory_local_storage.dart';

// Транспорт без сети, но с отвечающими init/auth: вход существующего
// пользователя в UI-тестах должен проходить (слияние - после входа).
class _WorkingRemoteStorage extends RemoteStorage {
  @override
  Future<bool> init(String instance, {String? anonKey}) async => true;

  @override
  Future<bool> auth(String login, String password) async => true;
}

class _TestRepository extends Repository {
  _TestRepository({required MemoryLocalStorage localStorage})
      : super(localStorage: localStorage, remoteStorages: {});

  @override
  late final knownRemoteStorages = <String, Function()>{
    'FirebaseRealtimeDatabase': () => _WorkingRemoteStorage(),
  };
}

void main() {
  // Ширина 800 и масштаб 0.75 - из-за квадратного тестового шрифта
  // (glyph = 1em) подписи переполняют Row на ширине телефона, хотя на
  // устройстве помещаются (см. login_sheet_keyboard_test.dart).
  Future<(Repository, LoginStorageDraft)> pumpLogin(
    WidgetTester tester, {
    MemoryLocalStorage? storage,
    LoginStorageDraft? storageDraft,
  }) async {
    tester.view.physicalSize = const Size(800, 812);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.reset);
    tester.platformDispatcher.textScaleFactorTestValue = 0.75;
    addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);

    final repository = _TestRepository(
      localStorage: storage ?? MemoryLocalStorage(),
    );
    Repository.instance = repository;
    final draft = storageDraft ?? LoginStorageDraft();
    await tester.pumpWidget(
      MaterialApp(
        localizationsDelegates: AppLocalizations.localizationsDelegates,
        supportedLocales: AppLocalizations.supportedLocales,
        locale: const Locale('ru'),
        home: LoginPage(
          repository,
          onLoggedIn: (_) async {},
          storageDraft: draft,
        ),
        routes: {
          HomePage.routeName: (_) => const Scaffold(body: Text('home stub')),
        },
      ),
    );
    await tester.pumpAndSettle();
    return (repository, draft);
  }

  Finder inSheet(Finder finder) =>
      find.descendant(of: find.byType(BottomSheet), matching: finder);

  // Строит прежнего локального пользователя с доменом (для сценариев слияния).
  (User, Domain) seedPreviousUser(MemoryLocalStorage storage) {
    final temp = User(id: 'temp', name: '')
      ..storageKey = 'FirebaseRealtimeDatabase';
    final domain = Domain(
      originatorId: temp.id,
      title: 'Гости',
      storageKey: 'FirebaseRealtimeDatabase',
    );
    // Как в продукте: User.link(to: Domain) кладет домен в domainsIds.
    domain.link(from: temp);
    temp.link(to: domain);
    final existing = User(id: 'existing', name: 'Existing')
      ..storageKey = 'FirebaseRealtimeDatabase';
    storage.seed([temp, domain, existing]);
    return (temp, domain);
  }

  testWidgets('quick action «Попробовать» opens the credentials sheet and '
      'logs in', (tester) async {
    final (repository, draft) = await pumpLogin(tester);
    await tester.tap(find.text('Попробовать'));
    await tester.pumpAndSettle();
    // Заголовок шторки и кнопка «Сохранить ID пользователя?» - два виджета
    // с одним текстом в ru-локали (см. login_sheet_keyboard_test.dart).
    expect(inSheet(find.text('Сохранить ID пользователя?')), findsWidgets);
    await tester.tap(inSheet(find.byKey(UiKeys.saveCredentialsConfirmCheckbox)));
    await tester.pump();
    await tester.tap(inSheet(find.byIcon(Icons.arrow_forward)));
    await tester.pumpAndSettle();
    expect(find.text('home stub'), findsOneWidget);
    expect(repository.myId, isNotNull,
        reason: 'временный пользователь вошел без учётных данных');
  });

  testWidgets('quick actions «Войти» and «Новый пользователь» open their '
      'sheets', (tester) async {
    await pumpLogin(tester);
    await tester.tap(find.text('Существующий пользователь'));
    await tester.pumpAndSettle();
    expect(inSheet(find.text('ID')), findsWidgets);
    expect(inSheet(find.text('Secret')), findsOneWidget);
    // Поля - два TextFields (ID, Secret).
    expect(inSheet(find.byType(TextField)), findsNWidgets(2));

    await tester.tap(inSheet(find.byIcon(Icons.arrow_back)));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Новый пользователь'));
    await tester.pumpAndSettle();
    expect(inSheet(find.text('Name')), findsOneWidget);
    expect(inSheet(find.text('Secret')), findsOneWidget);
  });

  testWidgets('quiet storage modal: home picker, toggles, connection data; '
      'applies to the created user', (tester) async {
    final (repository, draft) = await pumpLogin(tester);

    // Незаметная кнопка в углу листа входа.
    await tester.tap(find.byIcon(Icons.dns_outlined));
    await tester.pumpAndSettle();

    // (а) Где хранить дом: каталог пикера «дома».
    expect(inSheet(find.text('Хранилища')), findsOneWidget);
    expect(inSheet(find.text('Домашнее хранилище')), findsOneWidget);
    expect(inSheet(find.text('Firebase')), findsWidgets);
    // (б) Используемые хранилища: тумблеры (в v1 RTDB закреплен «домом»,
    // недействующие типы погашены).
    expect(inSheet(find.text('Используемые хранилища')), findsOneWidget);
    // (в) Данные подключения: инстанс предзаполнен дефолтом каталога.
    expect(inSheet(find.text('Данные подключения')), findsOneWidget);
    expect(inSheet(find.text('closers-cd24f')), findsWidgets,
        reason: 'инстанс «дома» предзаполнен дефолтом');

    // Креды применяются сразу к подготовке логина (тихая модалка).
    await tester.enterText(inSheet(find.byType(TextField)).first,
        'kinnee-test');
    expect(
      draft.configOf('FirebaseRealtimeDatabase')?['instance'],
      'kinnee-test',
    );

    await tester.tap(inSheet(find.text('Готово')));
    await tester.pumpAndSettle();

    // Выбор модалки применяется к создаваемому пользователю: «Попробовать»
    // получает «дом» и креды подключения из подготовки логина.
    await tester.tap(find.text('Попробовать'));
    await tester.pumpAndSettle();
    await tester.tap(inSheet(find.byKey(UiKeys.saveCredentialsConfirmCheckbox)));
    await tester.pump();
    await tester.tap(inSheet(find.byIcon(Icons.arrow_forward)));
    await tester.pumpAndSettle();
    final blank = repository.me;
    expect(blank.storageKey, 'FirebaseRealtimeDatabase');
    expect(
      blank.settings.getDeep(
        'remote_storages.FirebaseRealtimeDatabase.instance',
      ),
      'kinnee-test',
    );
  });

  testWidgets('existing login offers merging the previous temporary user',
      (tester) async {
    final storage = MemoryLocalStorage();
    final (temp, domain) = seedPreviousUser(storage);
    final list = TaskList(title: 'Покупки');
    list.link(from: temp);
    temp.link(to: list);
    storage.seed([list]);
    await storage.setUserId(temp.id);

    final (repository, _) = await pumpLogin(tester, storage: storage);

    await tester.tap(find.text('Существующий пользователь'));
    await tester.pumpAndSettle();
    // Переключатель слияния появляется после ввода ID отличного пользователя.
    await tester.enterText(inSheet(find.byType(TextField)).first, 'existing');
    await tester.pumpAndSettle();
    expect(inSheet(find.text('Слить данные прежнего пользователя')),
        findsOneWidget,
        reason: 'прежний пользователь с данными был на устройстве');

    await tester.enterText(inSheet(find.byType(TextField)).at(1), 'pw');
    await tester.tap(inSheet(find.byType(SwitchListTile)));
    await tester.pumpAndSettle();
    await tester.tap(inSheet(find.text('Существующий пользователь')).last);
    await tester.pumpAndSettle();
    expect(find.text('home stub'), findsOneWidget);

    // Слияние идет в фоновой настройке логина (после asyncSetMe).
    for (var i = 0; i < 80; i++) {
      final model = storage.getItem(id: domain.id) as Domain?;
      if (model != null && model.parents.containsKey('existing')) break;
      await tester.pump(const Duration(milliseconds: 50));
    }
    final mergedDomain = storage.getItem(id: domain.id) as Domain;
    expect(mergedDomain.parents, contains('existing'),
        reason: 'домен временного переродитель в кластер вошедшего');
    expect(mergedDomain.parents, isNot(contains('temp')));
    final me = repository.me;
    expect(me.domainsIds, contains(domain.id));
    expect(me.children[list.id], (TaskList).toString());
    // Модель временного не тронута (дормантна).
    final fromAfter = storage.getItem(id: temp.id) as User;
    expect(fromAfter.domainsIds, [domain.id]);
  });

  testWidgets('existing login without the merge toggle leaves data alone',
      (tester) async {
    final storage = MemoryLocalStorage();
    final (_, domain) = seedPreviousUser(storage);
    await storage.setUserId('temp');

    final (repository, _) = await pumpLogin(tester, storage: storage);

    await tester.tap(find.text('Существующий пользователь'));
    await tester.pumpAndSettle();
    await tester.enterText(inSheet(find.byType(TextField)).first, 'existing');
    await tester.pumpAndSettle();
    expect(inSheet(find.text('Слить данные прежнего пользователя')),
        findsOneWidget);
    // Тумблер не включаем.
    await tester.enterText(inSheet(find.byType(TextField)).at(1), 'pw');
    await tester.tap(inSheet(find.text('Существующий пользователь')).last);
    await tester.pumpAndSettle();
    expect(find.text('home stub'), findsOneWidget);

    for (var i = 0; i < 40 && repository.myId != 'existing'; i++) {
      await tester.pump(const Duration(milliseconds: 50));
    }
    await tester.pumpAndSettle();
    expect(repository.me.domainsIds, isNot(contains(domain.id)),
        reason: 'без слияния домены временного остаются его');
    final untouched = storage.getItem(id: domain.id) as Domain;
    expect(untouched.parents, isNot(contains('existing')));
  });

  testWidgets('no merge switch without a previous user with data',
      (tester) async {
    final storage = MemoryLocalStorage();
    storage.seed([
      User(id: 'existing', name: 'Existing')
        ..storageKey = 'FirebaseRealtimeDatabase',
    ]);

    await pumpLogin(tester, storage: storage);
    await tester.tap(find.text('Существующий пользователь'));
    await tester.pumpAndSettle();
    await tester.enterText(inSheet(find.byType(TextField)).first, 'existing');
    await tester.pumpAndSettle();
    expect(inSheet(find.text('Слить данные прежнего пользователя')),
        findsNothing,
        reason: 'прежнего пользователя с данными нет (и это тот же ID)');
  });
}
