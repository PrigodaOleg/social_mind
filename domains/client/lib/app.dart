import 'dart:async';

import 'package:connectivity_plus/connectivity_plus.dart';
import 'package:flutter/material.dart';
import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:kinnee/capture/capture_audio_store_factory.dart';
import 'package:kinnee/capture/thought_capture.dart';
import 'package:kinnee/capture/thought_recovery.dart';
import 'package:kinnee/stt/stt_gate.dart';
import 'package:kinnee/stt/stt_model_store.dart';
import 'package:kinnee/stt/stt_selector.dart';
import 'package:kinnee/stt/stt_language.dart';
import 'package:kinnee/stt/stt_transcribe_stage.dart';
import 'package:kinnee/capture/thought_pipeline.dart';
import 'ui/ui.dart';
import 'ui/capture/capture_overlay.dart';
import 'ui/navigation.dart';
import 'ui/theme/app_preferences.dart';
import 'repository/repository.dart';
import 'notifications/push_notification_service.dart';
import 'notifications/push_intent_publisher.dart';
import 'state/capture/capture.dart';
import 'state/workshop/workshop.dart';

class App extends StatefulWidget {
  const App({super.key});

  @override
  State<App> createState() => _AppState();
}

class _AppState extends State<App> {
  late final AppRouterDelegate _routerDelegate = _createRouterDelegate();
  DeepLinkHandler? _deepLinks;
  AppLifecycleListener? _lifecycle;

  // Захват мысли (шаг 16): контроллер и app-scoped bloc'и живут весь
  // запуск (создание лениво - при первой сборке builder'а, когда готов
  // контекст локализаций для заголовка «Личное»).
  ThoughtCaptureController? _captureController;
  CaptureBloc? _captureBloc;
  WorkshopBloc? _workshopBloc;

  // Шаг 17: конвейер расшифровки, лоадер моделей и гейт переднего плана.
  ThoughtPipeline? _sttPipeline;
  SttModelStore? _sttModelStore;
  final ForegroundTracker _sttForeground = ForegroundTracker();
  final ValueNotifier<bool> _sttModelMissing = ValueNotifier<bool>(false);

  @override
  void initState() {
    super.initState();
    // Deeplink-ссылки: холодный старт (initial link) и теплый старт (поток).
    // На платформах без поддержки app_links обработчик молча отключается.
    try {
      _deepLinks = DeepLinkHandler()..start(mapDeepLinkToRouterUri, _onLink);
    } catch (_) {
      _deepLinks = null;
    }
    // Тап по уведомлению: маршрут строится как deeplink и проходит через
    // штатный роутер - setNewRoutePath сам откладывает цель до готовности
    // репозитория и входа (_pendingLink), холодный старт тапа не теряется
    // (тот же механизм, что у join-ссылок).
    PushNotificationService.onNotificationTap = (Uri routeUri) {
      unawaited(_routerDelegate.setNewRoutePath(routeUri));
    };
    // Возврат приложения на передний план: собственный трекер сети SDK RTDB
    // может не заметить возврат сети (.info/connected молчит минутами на
    // OEM-прошивках) - кикаем транспорты и будим синхронизацию.
    // Repository.instance - late static (присваивается в init()): до
    // готовности репозитория обращение бросает LateInitializationError -
    // глотаем, сигнал придёт и при следующем resume.
    _lifecycle = AppLifecycleListener(onResume: () {
      _sttForeground.foreground = true;
      try {
        Repository.instance.wakeRemoteStorages();
      } catch (_) {}
      // Шаг 17 (3.1): onResume - kick (свернувшиеся мысли разгребаются).
      unawaited(_sttPipeline?.kick());
    }, onPause: () {
      // Свернули/заблокировали экран при записи (5.3): финализировать,
      // не терять. bloc игнорирует в idle-фазе - без записи no-op.
      _sttForeground.foreground = false;
      _captureBloc?.add(const CaptureLifecyclePaused());
    });
  }

  void _onLink(Uri uri) {
    _routerDelegate.setNewRoutePath(uri);
  }

  /// Конвейер расшифровки (шаг 17, 8.1): стадии, saver = Repository.saveModel,
  /// reader = getModelNow (3.5.8), кандидаты - голосовые raw_audio инбокса
  /// личного домена (3.1), гейты - передний план / не идёт запись (3.2).
  void _ensureSttPipeline(Repository repo) {
    if (_sttPipeline != null) return;
    final modelStore = _sttModelStore ??= SttModelStore(
      isWifi: _checkWifi,
    );
    final stage = TranscribeStage(
      selector: SttEngineSelector.forPlatform(modelStore: modelStore),
      audioStore: createPlatformAudioStore(),
      settingsProvider: () {
        try {
          return SttSettings(
            language: sttLanguageFromOperational(
              repo.localStorage.getOperational(kSttLanguageSettingKey),
            ),
          );
        } catch (_) {
          return const SttSettings();
        }
      },
      modelMissingSignal: _sttModelMissing,
      uiLanguage:
          WidgetsBinding
                  .instance.platformDispatcher.locale.languageCode ==
              'en'
          ? 'en'
          : 'ru',
    );
    _sttPipeline = ThoughtPipeline(
      stages: [stage],
      saver: (copy) => repo.saveModel(copy),
      reader: (id) => repo.getModelNow<RawThought>(id),
      candidates: () async {
        try {
          final domain = repo.personalDomain();
          final inbox = repo.thoughtInboxOf(domain);
          if (inbox == null) return const <RawThought>[];
          final thoughts = repo
              .getModels<RawThought>(inbox.children.keys.toList())
              .values
              .toList();
          return thoughts
              .where((t) =>
                  t.status == RawThought.statusRawAudio &&
                  t.source == RawThought.sourceVoice)
              .toList();
        } catch (error) {
          print('SttPipeline: candidates failed: $error');
          return const <RawThought>[];
        }
      },
      newTasksAllowed: SttGates.all(
        isForeground: () => _sttForeground.isForeground,
        isRecording: () => _captureBloc?.controller.isRecording ?? false,
      ),
    );
    // kick после финализации (2.2): контроллер создаётся в builder'е -
    // конвейер подставляется при следующей сборке и в locateUser ниже.
    _captureController?.pipeline = _sttPipeline;
  }

  /// Гейт Wi-Fi для загрузки small (Q2): connectivity_plus; сбой - true
  /// (не блокировать загрузку ложным «не Wi-Fi»).
  Future<bool> _checkWifi() async {
    try {
      final results = await Connectivity().checkConnectivity();
      return results.contains(ConnectivityResult.wifi) ||
          results.contains(ConnectivityResult.ethernet);
    } catch (_) {
      return true;
    }
  }

  @override
  void dispose() {
    _deepLinks?.dispose();
    _lifecycle?.dispose();
    super.dispose();
  }

  Future<List<NavStackEntry>?> locateUser(Repository repository) async {
    // This is the origin point of working with repository
    // Провал инициализации хранилищ (сеть недоступна, хранилище не отвечает,
    // конфигурация битая) не должен замораживать переход splash -> home:
    // приложение способно работать офлайн, а ошибки синхронизации проявятся
    // при действиях пользователя.
    // Тайминг-инструментарий (шаг 16, Fold 7 test7): фриз задачи старта -
    // без меток не видно, какой шаг висит; print (logcat standalone APK).
    final splashWatch = Stopwatch()..start();
    void splashMark(String stage) {
      alphaLog('startup.splash_mark', status: stage, count: splashWatch.elapsedMilliseconds);
    }

    splashMark('task begin');
    try {
      await repository.init();
    } catch (error) {
      alphaLog('repository.init.failed', error: error);
    }
    splashMark('repository.init done');
    // Персональные настройки устройства (тема, язык, шаг 43): OperationalBox
    // готов к чтению после init() - до этого приложение работает с
    // умолчаниями (тема и язык «как в системе»).
    try {
      await AppPreferences.load(repository.localStorage);
    } catch (error) {
      alphaLog('app.preferences_load.failed', error: error);
    }
    splashMark('preferences loaded');
    // Нет локального пользователя - на дефолтный маршрут логина; сохраненный
    // стек (в т.ч. с других устройств) восстановится после входа.
    if (repository.myId == null) {
      splashMark('no local user -> login (total)');
      return null;
    }
    splashMark('local user found');
    // FCM: регистрация токена после того, как репозиторий знает пользователя.
    // Пуши не критичны для старта: requestPermission/getToken могут ждать сети
    // или ответа пользователя на диалог, поэтому не блокируем ими переход на
    // экран приложения - инициализация едет в фоне, ошибки глотаются.
    unawaited(
      PushNotificationService.instance.initOnLogin(repository).catchError(
        (Object error) {
          alphaLog('push.init.failed', error: error);
        },
      ),
    );

    // Экспонирование: сверка оригиналов и копий (восстанавливает
    // отсутствующие копии - профиль, «Занят», расшаренные статусы).
    // Идемпотентна, ошибок не роняет.
    repository.reconcileExposition();
    // Захват мысли (шаг 16): восстановление прерванных записей (краш
    // события не даёт - строка лечится на старте устройства записи).
    unawaited(ThoughtRecovery.run(repository));
    // Шаг 17 (3.1): конвейер расшифровки - kick сразу после ThoughtRecovery
    // (лечит зависшие transcribing и подхватывает raw_audio).
    _ensureSttPipeline(repository);
    unawaited(_sttPipeline?.kick());
    // Публикатор push-интертов: мои модели уехали в облако -> интент для
    // релея (см. lib/notifications/push_intent_publisher.dart). Самозакрепляется
    // подпиской в репозитории; пуш-фича не критична, ошибки пишутся в логи.
    PushIntentPublisher(repository);
    splashMark('post-login hooks done');

    // Trying to get user and set it as actual local user
    // User account can be stored locally or remotely
    // (we can take it if we have an actual authorization from remote storage)
    final saved = repository.lastNavStack;
    if (saved == null || saved.isEmpty) {
      // Первый вход при пустой истории - «Сводка» (D2 дизайн-дока шага 32).
      splashMark('task done -> summary (total)');
      return [NavStackEntry(HomePage.routeName, {})];
    }
    splashMark('task done -> restored stack (total)');
    return saved;
  }

  AppRouterDelegate _createRouterDelegate() {
    return AppRouterDelegate(
      loginRoutePath: LoginPage.routeName,
      initialRoute: (
        path: SplashScreen.routeName,
        constructor: SplashScreen.new,
        args: {
          'nextRoute': LoginPage.routeName,
          // Таймаут задачи старта не разлогинивает локального пользователя:
          // открывается сохранённый стек, а без него - «Сводка».
          'homeRoute': HomePage.routeName,
          'lottieAsset': "assets/Lottie/Animation - 1719759862682.json",
          'backgroundTask': locateUser
        }
        ), unknownRoute: (
        args: {},
        constructor: UnknownPage.new,
        path: UnknownPage.routeName
      ), routes: {
        LoginPage.routeName: LoginPage.new,
        HomePage.routeName: HomePage.new,
        DomainListPage.routeName: DomainListPage.new,
        DomainContentPage.routeName: DomainContentPage.new,
        TaskListPage.routeName: TaskListPage.new,
        TaskListsPage.routeName: TaskListsPage.new,
        ContactListPage.routeName: ContactListPage.new,
        UserProfilePage.routeName: UserProfilePage.new,
        InvitationPage.routeName: InvitationPage.new,
        NotificationsPage.routeName: NotificationsPage.new,
        LifeTimelinePage.routeName: LifeTimelinePage.new,
        SettingsPage.routeName: SettingsPage.new,
        WorkshopPage.routeName: WorkshopPage.new,
        // Диплинк-маршрут сопряжения mesh (шаг 51 PR 4, дизайн 2.7): своя
        // страница, НЕ экран приглашений. kinnee://meshPair маппится в
        // '/meshPair' (deep_links.dart); зарегистрированный маршрут -
        // свёртка «последний сегмент = id» к нему не применяется.
        MeshPage.routeName: MeshPage.new,
        kMeshPairRouteName: MeshPage.new,
      });
  }

  // This widget is the root of your application.
  @override
  Widget build(BuildContext context) {
    // Тема и язык (шаг 43): значения живут в AppPreferences (OperationalBox,
    // per-device); переключение на странице настроек уведомляет слушателей
    // и MaterialApp перестраивается с новой темой без перезапуска.
    return ListenableBuilder(
      listenable: Listenable.merge(
          [AppPreferences.themeMode, AppPreferences.locale]),
      builder: (context, _) => MaterialApp.router(
        onGenerateTitle: (context) =>
            AppLocalizations.of(context).applicationTitle,
        theme: AppTheme.light(),
        darkTheme: AppTheme.dark(),
        // Тёмная тема таймлайна давно написана. Умолчание — «как в системе»;
        // пользователь переключает явно на странице настроек (шаг 43).
        themeMode: AppPreferences.themeMode.value,
        // null = язык системы (localeResolutionCallback ниже).
        locale: AppPreferences.locale.value,
        localizationsDelegates: AppLocalizations.localizationsDelegates,
        supportedLocales: AppLocalizations.supportedLocales,
        // Единая точка амбиентного индикатора сетевой работы
        // (docs/ai/11-ui-background-work.md): одна вставка над Navigator'ом
        // покрывает все экраны - Scaffold'ы каждого экрана не оборачиваем.
        // Рядом - захват мысли (шаг 16): app-scoped bloc'и над деревом
        // (кнопка «Ядро» в каркасе, бейдж «Мастерской») и корневой оверлей
        // захвата (D11). Лист текстового захвата живёт на корневом
        // навигаторе - ВЫШЕ этих провайдеров, bloc передаётся аргументом.
        builder: (context, child) {
          final captureBloc = _captureBloc ??= CaptureBloc(
            repository: _routerDelegate.repository,
            controller: _captureController ??= ThoughtCaptureController(
              repository: _routerDelegate.repository,
            ),
            personalDomainTitle:
                AppLocalizations.of(context).personalDomainTitle,
            // Кнопка «Ядро» и оверлей живут НАД pages-Navigator'ом -
            // переходы только через ключ делегата (см. Navigator-гочи
            // MeshPairingListener).
            navigatorKey: _routerDelegate.navigatorKey,
          );
          final workshopBloc = _workshopBloc ??= WorkshopBloc(
            repository: _routerDelegate.repository,
            captureController: captureBloc.controller,
          );
          // Шаг 17: контроллеру захвата нужен конвейер для kick после
          // финализации - подставляем на первой сборке (bloc создаётся
          // лениво, locateUser мог отработать раньше).
          if (_sttPipeline != null) {
            captureBloc.controller.pipeline ??= _sttPipeline;
          }
          return Stack(
            children: [
              MultiBlocProvider(
                providers: [
                  BlocProvider<CaptureBloc>.value(value: captureBloc),
                  BlocProvider<WorkshopBloc>.value(value: workshopBloc),
                ],
                child: child ?? const SizedBox.shrink(),
              ),
              SyncActivityIndicator(repository: _routerDelegate.repository),
              // Диалог подтверждения входящего запроса сопряжения mesh (D6):
              // виден на любом экране. navigatorKey делегата обязателен:
              // builder живёт НАД Router'ом, у этого context предка-Navigator
              // нет (баг фермы 31.12.2026: showDialog бросал, запрос сопряжения
              // терялся, обе стороны висели до таймаута одобрения).
              MeshPairingListener(
                repository: _routerDelegate.repository,
                navigatorKey: _routerDelegate.navigatorKey,
              ),
              // Корневой оверлей захвата: скрим/дуги/результат; в idle -
              // SizedBox.shrink.
              CaptureOverlay(bloc: captureBloc),
            ],
          );
        },
        // Браузеры могут отдавать локали без языка (und/ничего) или локали,
        // не входящие в supportedLocales с непарсимым для Intl кодом —
        // intl.Intl.canonicalizedLocale бросает RangeError и приложение
        // остаётся на splash-экране. Фолбэк на английский решает это.
        localeResolutionCallback: (locale, supportedLocales) {
          if (locale == null) return const Locale('en');
          for (final supported in supportedLocales) {
            if (supported.languageCode == locale.languageCode) return supported;
          }
          return const Locale('en');
        },
        routerDelegate: _routerDelegate,
        routeInformationParser: AppRouteInformationParser(),
      ),
    );
  }
}
