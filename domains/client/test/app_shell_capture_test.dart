import 'package:flutter/material.dart';
import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:kinnee/capture/capture_audio_store_stub.dart';
import 'package:kinnee/capture/thought_capture.dart';
import 'package:kinnee/repository/models/models.dart';
import 'package:kinnee/repository/repository.dart';
import 'package:kinnee/state/capture/capture.dart';
import 'package:kinnee/state/workshop/workshop.dart';
import 'package:kinnee/ui/app_shell.dart';
import 'package:kinnee/ui/keys.dart';
import 'package:kinnee/ui/navigation.dart';
import 'package:kinnee/ui/l10n/app_localizations.dart';

import 'fake_local_storage.dart';

// # Каркас и захват (шаг 16, 8.3): центр бара - кнопка «Ядро» (не вкладка),
// тап открывает текстовый лист и НЕ переключает вкладку; вкладка
// «Мастерская» справа с бейджем неразобранных. Кириллица: ширина 800 +
// textScale 0.75, локаль ru (грабли AGENTS §3).

Repository _repo() {
  final repo = Repository(localStorage: FakeLocalStorage());
  repo.late = false;
  repo.me = User(id: 'me', name: 'me', storageKey: 'remote1');
  repo.myId = 'me';
  return repo;
}

CaptureBloc _captureBloc(Repository repo) => CaptureBloc(
      repository: repo,
      // Память-хранилище аудио: дефолтный IO-store в FakeAsync-зоне теста
      // виснет на path_provider/Directory.create - refresh bloc'а «Мастерской»
      // не доходит до emit'а (память «Widget-тесты каркаса»).
      controller: ThoughtCaptureController(
        repository: repo,
        audioStore: MemoryCaptureAudioStore(),
      ),
      personalDomainTitle: 'Личное',
    );

Future<void> _pumpShell(
  WidgetTester tester,
  Repository repo, {
  required CaptureBloc captureBloc,
  WorkshopBloc? workshopBloc,
}) async {
  tester.platformDispatcher.textScaleFactorTestValue = 0.75;
  addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);
  tester.platformDispatcher.localesTestValue = const [Locale('ru')];
  addTearDown(tester.platformDispatcher.clearLocalesTestValue);
  tester.view.physicalSize = const Size(800, 900);
  tester.view.devicePixelRatio = 1.0;
  addTearDown(tester.view.resetPhysicalSize);
  addTearDown(tester.view.resetDevicePixelRatio);

  await tester.pumpWidget(
    MultiBlocProvider(
      providers: [
        BlocProvider<CaptureBloc>.value(value: captureBloc),
        if (workshopBloc != null)
          BlocProvider<WorkshopBloc>.value(value: workshopBloc),
      ],
      child: MaterialApp(
        localizationsDelegates: AppLocalizations.localizationsDelegates,
        supportedLocales: AppLocalizations.supportedLocales,
        home: AppShell(
          repository: repo,
          selectedTabId: 'dashboard',
          onTabSelected: (_) {},
          child: const Scaffold(body: Center(child: Text('body-page'))),
        ),
      ),
    ),
  );
  // pump(Duration): elapse продавливает нулевые таймеры setup'а
  // (FakeLocalStorage.setUserId через repository.myId=/me=) - pump() без
  // Duration чистит только микротаски (память «pump(Duration)»).
  await tester.pump(const Duration(milliseconds: 16));
}

void main() {
  testWidgets('центр бара - кнопка «Ядро», не вкладка; «Мастерская» рядом',
      (tester) async {
    final repo = _repo();
    final captureBloc = _captureBloc(repo);
    addTearDown(captureBloc.close);
    await _pumpShell(tester, repo, captureBloc: captureBloc);

    // Кнопка на месте (слот capture), «Мастерская» - вкладка справа.
    expect(find.byKey(UiKeys.navTab('capture')), findsOneWidget);
    expect(find.byKey(UiKeys.navTab('workshop')), findsOneWidget);
    // Тап по «Ядру» не переключает вкладку: body-страница остаётся,
    // фаза не меняется.
    await tester.tap(find.byKey(UiKeys.navTab('capture')));
    await tester.pump();
    expect(find.text('body-page'), findsOneWidget);
    expect(captureBloc.state.phase, CapturePhase.idle);
  });

  testWidgets('тап по «Ядру» открывает текстовый лист, сабмит сохраняет',
      (tester) async {
    final repo = _repo();
    final captureBloc = _captureBloc(repo);
    addTearDown(captureBloc.close);
    await _pumpShell(tester, repo, captureBloc: captureBloc);

    await tester.tap(find.byKey(UiKeys.navTab('capture')));
    await tester.pumpAndSettle();

    // Лист с полем и кнопкой «Сохранить»; заголовок - «Записать мысль».
    expect(find.byKey(UiKeys.captureTextField), findsOneWidget);
    expect(find.byKey(UiKeys.captureSubmit), findsOneWidget);
    expect(find.text('Записать мысль'), findsOneWidget);

    // Сабмит по IME-действию: событие в bloc, лист закрыт, запись
    // transcribed локально.
    await tester.enterText(find.byKey(UiKeys.captureTextField), 'Купить хлеба');
    await tester.testTextInput.receiveAction(TextInputAction.send);
    await tester.pumpAndSettle();

    final inbox = captureBloc.repository.thoughtInboxOf(
      captureBloc.repository.personalDomain(),
    );
    expect(inbox, isNotNull);
    final thought = captureBloc.repository
        .getModel<RawThought>(inbox!.children.keys.single);
    expect(thought!.status, RawThought.statusTranscribed);
    expect(thought.text, 'Купить хлеба');
  });

  testWidgets('бейдж «Мастерской» показывает неразобранных', (tester) async {
    final repo = _repo();
    // Сид: личный домен с контейнером и одной неразобранной мыслью.
    final ensured = await repo.ensurePersonalDomain(title: 'Личное');
    final thought = RawThought(
      source: RawThought.sourceVoice,
      status: RawThought.statusRawAudio,
      audioPath: 'thoughts/x.wav',
      createdAt: DateTime.utc(2026, 12, 30),
    );
    final inboxCopy = ensured.inbox.copyWith();
    inboxCopy.link(to: thought);
    thought.link(from: inboxCopy);
    await repo.saveModels([inboxCopy, thought]);

    final captureBloc = _captureBloc(repo);
    final workshopBloc = WorkshopBloc(
      repository: repo,
      captureController: captureBloc.controller,
    );
    addTearDown(captureBloc.close);
    addTearDown(workshopBloc.close);
    await _pumpShell(
      tester,
      repo,
      captureBloc: captureBloc,
      workshopBloc: workshopBloc,
    );
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 16));
    await tester.pump();

    // Бейдж с числом 1 у вкладки «Мастерская».
    expect(find.text('1'), findsOneWidget);
  });

  testWidgets('router-режим: тап по «Ядру» открывает лист через navigatorKey делегата',
      (tester) async {
    // Регресс фермы шага 16: кнопка живёт в каркасе НАД pages-Navigator'ом
    // (MaterialApp.router, как в app.dart) - Navigator.of от её контекста
    // бросает «does not include a Navigator» и лист не открывался.
    // Переход - через navigatorKey делегата (как mesh-диалог #223).
    final repo = _repo();
    final delegate = AppRouterDelegate(
      loginRoutePath: '/login',
      // initialRoute - нейтральный барьер-путь: '/home' попал бы в
      // _isNonTabPath (initialRoute.path) и бар каркаса не рисовался бы.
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
        '/home': (Repository r) => const Text('home-page'),
      },
    );
    delegate.repository = repo;
    final captureBloc = CaptureBloc(
      repository: repo,
      controller: ThoughtCaptureController(
        repository: repo,
        audioStore: MemoryCaptureAudioStore(),
      ),
      personalDomainTitle: 'Личное',
      navigatorKey: delegate.navigatorKey,
    );
    addTearDown(captureBloc.close);
    tester.platformDispatcher.textScaleFactorTestValue = 0.75;
    addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);

    await tester.pumpWidget(
      MaterialApp.router(
        localizationsDelegates: AppLocalizations.localizationsDelegates,
        supportedLocales: AppLocalizations.supportedLocales,
        // Как в app.dart: провайдер захвата над деревом (кнопка без bloc
        // рендерит визуал без жестового слоя и ключа - маскировка бага).
        builder: (context, child) => BlocProvider<CaptureBloc>.value(
          value: captureBloc,
          child: child ?? const SizedBox.shrink(),
        ),
        routerDelegate: delegate,
        routeInformationParser: AppRouteInformationParser(),
      ),
    );
    await tester.pumpAndSettle();

    // Стек задаём явно (как nav_shell_test через delegate-методы): пустой
    // стек - бар не рисуется и кнопки «Ядро» нет. '/home' - корень вкладки
    // dashboard (метка таба из пути).
    await delegate.replaceNavigationStack([NavStackEntry('/home', {})]);
    await tester.pumpAndSettle();

    await tester.tap(find.byKey(UiKeys.navTab('capture')));
    await tester.pumpAndSettle();

    // Лист открылся (без navigatorKey здесь - исключение и пусто).
    expect(find.byKey(UiKeys.captureTextField), findsOneWidget);
    expect(tester.takeException(), isNull);
  });
}
