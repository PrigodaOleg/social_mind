// Шаг 43: страница настроек — тема (светлая/тёмная/системная) с
// персистентностью в OperationalBox, язык, маршрут из меню ⋮ «Сводки»,
// секции хранилищ и «О приложении».
//
// Кириллические подписи в widget-тестах: ширина 800 + textScale 0.75
// (грабли AGENTS «Widget-тесты с кириллическими подписями»).
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:kinnee/repository/repository.dart';
import 'package:kinnee/ui/l10n/app_localizations.dart';
import 'package:kinnee/ui/navigation.dart';
import 'package:kinnee/ui/pages/home.dart';
import 'package:kinnee/ui/pages/settings_page.dart';
import 'package:kinnee/ui/theme/app_preferences.dart';
import 'package:kinnee/ui/theme/app_theme.dart';
import 'package:package_info_plus/package_info_plus.dart';

import 'fake_local_storage.dart';

Repository _repo({
  String? userId = 'me',
  Map<String, dynamic>? remoteStorages,
}) {
  final storage = FakeLocalStorage();
  final id = userId ?? 'me';
  final user = User(id: id, name: 'Маша');
  if (remoteStorages != null) {
    user.settings['remote_storages'] = remoteStorages;
  }
  // Синхронная посадка модели в память (storeItem асинхронный, а настройки
  // страницы читаются на сборку — грабли AGENTS «живой Repository»).
  storage.storedModels[id] = user;
  final repo = Repository(localStorage: storage);
  repo.knownRemoteStorages.clear();
  repo.myId = userId;
  // late остаётся true: postponeSync из сборки страницы — no-op, тест не
  // оставляет таймеров синка (грабли AGENTS «живой Repository» в тестах).
  return repo;
}

/// MaterialApp как в app.dart: тема и язык из AppPreferences
/// (ListenableBuilder), под страницей — проба, запоминающая яркость темы
/// и активную локаль (что реально применил MaterialApp).
Brightness? seenBrightness;
Locale? seenLocale;

Future<void> _pumpSettings(WidgetTester tester, Repository repo) async {
  seenBrightness = null;
  seenLocale = null;
  tester.view.physicalSize = const Size(800, 1400);
  tester.view.devicePixelRatio = 1.0;
  addTearDown(tester.view.reset);
  tester.platformDispatcher.textScaleFactorTestValue = 0.75;
  addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);
  // Локаль тестового раннера по умолчанию en-US — без этого страница
  // рендерится с английскими подписями и ru-тексты не находятся.
  tester.platformDispatcher.localesTestValue = const [Locale('ru')];
  addTearDown(tester.platformDispatcher.clearLocalesTestValue);

  await tester.pumpWidget(ListenableBuilder(
    listenable: Listenable.merge(
        [AppPreferences.themeMode, AppPreferences.locale]),
    builder: (context, _) => MaterialApp(
      theme: AppTheme.light(),
      darkTheme: AppTheme.dark(),
      themeMode: AppPreferences.themeMode.value,
      locale: AppPreferences.locale.value,
      localizationsDelegates: AppLocalizations.localizationsDelegates,
      supportedLocales: AppLocalizations.supportedLocales,
      // Как в app.dart: фолбэк на английский для неподдерживаемых локалей.
      localeResolutionCallback: (locale, supportedLocales) {
        if (locale == null) return const Locale('en');
        for (final supported in supportedLocales) {
          if (supported.languageCode == locale.languageCode) return supported;
        }
        return const Locale('en');
      },
      home: Builder(
        builder: (context) {
          seenBrightness = Theme.of(context).brightness;
          seenLocale = Localizations.localeOf(context);
          return SettingsPage(repo);
        },
      ),
    ),
  ));
  await tester.pumpAndSettle();
}

void main() {
  setUp(() {
    // Статические ValueNotifier-ы переживают тесты — сбрасываем.
    AppPreferences.themeMode.value = ThemeMode.system;
    AppPreferences.locale.value = null;
  });

  testWidgets('переключение темы применяется сразу и персистится',
      (tester) async {
    final repo = _repo();
    await _pumpSettings(tester, repo);

    // Умолчание — «как в системе»: светлая MaterialApp-тема (проба под
    // страницей), секция темы отрисована.
    expect(find.byKey(SettingsPage.themeSectionKey), findsOneWidget);
    expect(seenBrightness, Brightness.light);

    // «Тёмная»: MaterialApp перестраивается с darkTheme без перезапуска.
    await tester.tap(find.text('Тёмная'));
    await tester.pumpAndSettle();
    expect(AppPreferences.themeMode.value, ThemeMode.dark);
    expect(seenBrightness, Brightness.dark);
    expect(
      (repo.localStorage as FakeLocalStorage).operational['ui.themeMode'],
      'dark',
    );

    // Обратно в светлую, затем «Системная» — та же цепочка.
    await tester.tap(find.text('Светлая'));
    await tester.pumpAndSettle();
    expect(AppPreferences.themeMode.value, ThemeMode.light);
    expect(seenBrightness, Brightness.light);
    await tester.tap(find.text('Системная'));
    await tester.pumpAndSettle();
    expect(AppPreferences.themeMode.value, ThemeMode.system);
    expect(
      (repo.localStorage as FakeLocalStorage).operational['ui.themeMode'],
      'system',
    );
  });

  testWidgets('тема восстанавливается из OperationalBox при запуске',
      (tester) async {
    // Сохранённый ранее выбор: тёмная тема. Укладка — синхронной записью
    // в карту: await FakeLocalStorage.setOperational (Future.delayed(0))
    // ДО первого pump под FakeAsync висит вечно — fake-таймеры стреляют
    // только в elapse() из binding.pump (fake_async 1.3.3), тело теста
    // упиралось в 10-минутный таймаут биндинга.
    final storage = FakeLocalStorage();
    storage.operational['ui.themeMode'] = 'dark';
    final repo = Repository(localStorage: storage);
    repo.knownRemoteStorages.clear();
    repo.myId = 'me';

    // Как в app.dart: AppPreferences.load после готовности хранилища.
    await AppPreferences.load(storage);
    await _pumpSettings(tester, repo);
    expect(AppPreferences.themeMode.value, ThemeMode.dark);
    expect(seenBrightness, Brightness.dark);

    // Неизвестное значение — фолбэк «как в системе» (после pump
    // fake-время идёт, await здесь безопасен).
    storage.operational['ui.themeMode'] = 'auto';
    await AppPreferences.load(storage);
    expect(AppPreferences.themeMode.value, ThemeMode.system);
  });

  testWidgets('язык интерфейса переключается и персистится', (tester) async {
    final repo = _repo();
    // Системная локаль раннера — русская (задаётся в _pumpSettings):
    // «Системный» даёт ru (через localeResolutionCallback, как в app.dart),
    // English — en.
    await _pumpSettings(tester, repo);

    // Старт: язык системы (ru) — заголовок «Настройки».
    expect(find.byKey(SettingsPage.languageSectionKey), findsOneWidget);
    expect(seenLocale, const Locale('ru'));
    expect(find.text('Настройки'), findsOneWidget);

    await tester.tap(find.text('English'));
    await tester.pumpAndSettle();
    expect(AppPreferences.locale.value, const Locale('en'));
    expect(seenLocale, const Locale('en'));
    expect(
      (repo.localStorage as FakeLocalStorage).operational['ui.locale'],
      'en',
    );
    // Заголовок страницы перелокализовался; метка «системного» языка
    // тоже («System» — ключ languageSystem локализован).
    expect(find.text('Settings'), findsOneWidget);

    // «System» (сегмент языка) возвращает язык системы (null —
    // resolutionCallback). Строго внутри секции языка: слово «System»
    // есть и в сегментах темы после перелокализации.
    await tester.tap(find.descendant(
      of: find.byKey(SettingsPage.languageSectionKey),
      matching: find.text('System'),
    ));
    await tester.pumpAndSettle();
    expect(AppPreferences.locale.value, isNull);
    expect(seenLocale, const Locale('ru'));
    expect(
      (repo.localStorage as FakeLocalStorage).operational['ui.locale'],
      'system',
    );
    expect(find.text('Настройки'), findsOneWidget);
  });

  testWidgets('маршрут /settings доступен из навигации', (tester) async {
    final repo = _repo();
    tester.view.physicalSize = const Size(800, 1400);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.reset);
    tester.platformDispatcher.textScaleFactorTestValue = 0.75;
    addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);

    final delegate = AppRouterDelegate(
      loginRoutePath: '/login',
      initialRoute: (
        path: '/splash',
        constructor: (Repository r) => const Text('splash-page'),
        args: {},
      ),
      unknownRoute: (
        path: '/unknown',
        constructor: (Repository r) => const Text('unknown-page'),
        args: {},
      ),
      routes: {'/settings': (Repository r) => SettingsPage(r)},
    );
    delegate.repository = repo;
    await tester.pumpWidget(MaterialApp.router(
      locale: const Locale('ru'),
      localizationsDelegates: AppLocalizations.localizationsDelegates,
      supportedLocales: AppLocalizations.supportedLocales,
      routerDelegate: delegate,
      routeInformationParser: AppRouteInformationParser(),
    ));
    await tester.pumpAndSettle();

    await delegate.pushNamed('/settings');
    await tester.pumpAndSettle();
    expect(delegate.navStack.last.path, '/settings');
    expect(find.text('Настройки'), findsOneWidget);
  });

  testWidgets('меню ⋮ «Сводки» ведёт в настройки', (tester) async {
    final repo = _repo();
    tester.view.physicalSize = const Size(800, 1400);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.reset);
    tester.platformDispatcher.textScaleFactorTestValue = 0.75;
    addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);

    final delegate = AppRouterDelegate(
      loginRoutePath: '/login',
      initialRoute: (
        path: '/splash',
        constructor: (Repository r) => const Text('splash-page'),
        args: {},
      ),
      unknownRoute: (
        path: '/unknown',
        constructor: (Repository r) => const Text('unknown-page'),
        args: {},
      ),
      routes: {
        '/home': (Repository r) => HomePage(r),
        '/settings': (Repository r) => SettingsPage(r),
      },
    );
    delegate.repository = repo;
    await tester.pumpWidget(MaterialApp.router(
      locale: const Locale('ru'),
      localizationsDelegates: AppLocalizations.localizationsDelegates,
      supportedLocales: AppLocalizations.supportedLocales,
      routerDelegate: delegate,
      routeInformationParser: AppRouteInformationParser(),
    ));
    await tester.pumpAndSettle();
    await delegate.pushNamed('/home');
    await tester.pumpAndSettle();

    await tester.tap(find.byKey(HomePage.moreMenuKey));
    await tester.pumpAndSettle();
    expect(find.text('Настройки'), findsOneWidget);
    await tester.tap(find.text('Настройки'));
    await tester.pumpAndSettle();
    expect(delegate.navStack.last.path, '/settings');
    expect(find.text('Настройки'), findsOneWidget);
  });

  testWidgets('секция хранилищ: подключения пользователя с признаком enabled',
      (tester) async {
    final repo = _repo(remoteStorages: {
      'FirebaseRealtimeDatabase': {
        'instance': 'https://closers-cd24f.firebaseio.com',
        'enabled': true,
      },
      'Appwrite': {
        'instance': 'https://cloud.appwrite.io/v1',
        'enabled': false,
      },
    });
    await _pumpSettings(tester, repo);

    expect(find.byKey(SettingsPage.storagesSectionKey), findsOneWidget);
    // Включённое хранилище — инстанс; выключенное — пометка «отключено».
    expect(find.text('FirebaseRealtimeDatabase'), findsOneWidget);
    expect(find.text('https://closers-cd24f.firebaseio.com'), findsOneWidget);
    expect(find.text('Appwrite'), findsOneWidget);
    expect(find.textContaining('отключено'), findsOneWidget);
  });

  testWidgets('секция хранилищ без пользователя: честное пустое состояние',
      (tester) async {
    final repo = _repo(userId: null);
    await _pumpSettings(tester, repo);

    expect(find.byKey(SettingsPage.storagesSectionKey), findsOneWidget);
    expect(find.textContaining('подключаются при входе'), findsOneWidget);
  });

  testWidgets('о приложении: приложение, версия, метка сборки',
      (tester) async {
    final repo = _repo();
    await _pumpSettings(tester, repo);

    expect(find.byKey(SettingsPage.aboutSectionKey), findsOneWidget);
    expect(find.text('Приложение'), findsOneWidget);
    expect(find.text('Близкие'), findsOneWidget);
    expect(find.text('Версия'), findsOneWidget);
    // Тестовая сборка без dart-define: версия dev, метка — прочерк
    // (ферма сверяет сборки по BUILD_HASH).
    expect(find.text('dev'), findsOneWidget);
    expect(find.text('—'), findsOneWidget);
  });

  testWidgets('о приложении: без PackageInfo версия — dart-define',
      (tester) async {
    // Явный фолбэк строки «Версия»: платформенный канал в widget-тестах
    // недоступен (MissingPluginException), строка остаётся на dart-define
    // APP_VERSION (сборки фермы передают его, локальный flutter run — нет).
    // Идёт ДО мок-теста ниже: setMockInitialValues кешируется статически
    // на весь файл.
    final repo = _repo();
    await _pumpSettings(tester, repo);

    expect(find.text('Версия'), findsOneWidget);
    expect(find.text(appBuildVersion), findsOneWidget);
  });

  testWidgets('о приложении: «Версия» показывает versionName сборки',
      (tester) async {
    // versionName (pubspec / --build-name) - тот же источник, что видят
    // системные настройки и витрины; сборки без dart-define APP_VERSION
    // больше не показывают 'dev' вместо настоящей версии.
    PackageInfo.setMockInitialValues(
      appName: 'Kinnee',
      packageName: 'app.kinnee',
      version: '2.7.8',
      buildNumber: '42',
      buildSignature: '',
    );
    final repo = _repo();
    await _pumpSettings(tester, repo);

    expect(find.text('Версия'), findsOneWidget);
    expect(find.text('2.7.8'), findsOneWidget);
  });
}
