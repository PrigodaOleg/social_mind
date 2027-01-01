import 'dart:async';
import 'dart:typed_data';

import 'package:flutter/material.dart';
import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:kinnee/capture/audio_capture_service.dart';
import 'package:kinnee/capture/capture_audio_store_stub.dart';
import 'package:kinnee/capture/thought_capture.dart';
import 'package:kinnee/repository/models/models.dart';
import 'package:kinnee/repository/repository.dart';
import 'package:kinnee/state/capture/capture.dart';
import 'package:kinnee/ui/app_shell.dart';
import 'package:kinnee/ui/capture/capture_overlay.dart';
import 'package:kinnee/ui/keys.dart';
import 'package:kinnee/ui/l10n/app_localizations.dart';

import 'fake_local_storage.dart';
import 'testing/wav_bytes.dart';

// # Оверлей захвата (шаг 16, 8.3): зажатие 300 мс -> оверлей; движение в
// левую дугу -> маркер branch; отпускание -> оверлей закрыт, мысль
// raw_audio. Кириллица: ширина 800 + textScale 0.75, локаль ru; анимации
// ticker-driven - явные pump, не pumpAndSettle во время записи.

class _FakeAudioService implements AudioCaptureService {
  _FakeAudioService(this.bytes);

  final Uint8List bytes;

  // Контроллер с onCancel, возвращающим Future: const Stream.empty() и
  // broadcast-контроллеры под FakeAsync не возобновляют cancel() - финализация
  // виснет на await _stopAmplitude() (диагностика шага 16).
  final _amplitude = StreamController<double>(onCancel: () async {});

  @override
  Future<bool> hasPermission() async => true;

  @override
  Future<void> start(String logicalPath) async {}

  @override
  Future<AudioStopResult> stop() async => AudioStopResult(bytes: bytes);

  @override
  Future<void> cancel() async {}

  @override
  Stream<double> get amplitudeDbFs => _amplitude.stream;

  @override
  Stream<CaptureInterruption> get interruptions => const Stream.empty();

  @override
  Future<void> dispose() async {}
}

Future<({CaptureBloc bloc, Repository repo})> _pumpApp(WidgetTester tester) async {
  final repo = Repository(localStorage: FakeLocalStorage());
  repo.late = false;
  repo.me = User(id: 'me', name: 'me', storageKey: 'remote1');
  repo.myId = 'me';

  final controller = ThoughtCaptureController(
    repository: repo,
    audioService: _FakeAudioService(
      buildWavBytes(sampleRate: 16000, channels: 1, dataBytes: 32000),
    ),
    audioStore: MemoryCaptureAudioStore(),
    stopwatchFactory: () => Stopwatch(),
  );
  final bloc = CaptureBloc(
    repository: repo,
    controller: controller,
    personalDomainTitle: 'Личное',
  );

  tester.platformDispatcher.textScaleFactorTestValue = 0.75;
  addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);
  tester.platformDispatcher.localesTestValue = const [Locale('ru')];
  addTearDown(tester.platformDispatcher.clearLocalesTestValue);
  tester.view.physicalSize = const Size(800, 900);
  tester.view.devicePixelRatio = 1.0;
  addTearDown(tester.view.resetPhysicalSize);
  addTearDown(tester.view.resetDevicePixelRatio);

  await tester.pumpWidget(
    MaterialApp(
      localizationsDelegates: AppLocalizations.localizationsDelegates,
      supportedLocales: AppLocalizations.supportedLocales,
      builder: (context, child) => Stack(
        children: [
          BlocProvider<CaptureBloc>.value(
            value: bloc,
            child: child ?? const SizedBox.shrink(),
          ),
          CaptureOverlay(bloc: bloc),
        ],
      ),
      home: AppShell(
        repository: repo,
        selectedTabId: 'dashboard',
        onTabSelected: (_) {},
        child: const Scaffold(body: Center(child: Text('body-page'))),
      ),
    ),
  );
  // pump(Duration): elapse продавливает нулевые таймеры setup'а
  // (FakeLocalStorage.setUserId) - pump() без Duration чистит только
  // микротаски (память «Widget-тесты каркаса: pump(Duration)»).
  await tester.pump(const Duration(milliseconds: 16));
  return (bloc: bloc, repo: repo);
}

void main() {
  testWidgets('зажатие 300 мс -> оверлей; движение в левую дугу -> маркер',
      (tester) async {
    final app = await _pumpApp(tester);
    final bloc = app.bloc;
    final buttonCenter =
        tester.getCenter(find.byKey(UiKeys.navTab('capture')));

    // Зажатие: вниз, ожидание 300 мс (распознавание long press).
    final gesture = await tester.startGesture(buttonCenter);
    await tester.pump(const Duration(milliseconds: 350));
    await tester.pump();
    expect(bloc.state.phase, CapturePhase.recording);
    expect(find.byKey(UiKeys.captureOverlay), findsOneWidget);

    // Якорь оверлея - кнопка, КЛАМПНУТЫЙ в безопасную зону: палец у нижнего
    // края (874) - круг целиком над нижним баром (900 - бар 60 - радиус 60
    // = 780), метки секторов не обрезаются (Fold 7 test8).
    expect(bloc.state.anchor.dy, lessThanOrEqualTo(780.0));
    final anchor = bloc.state.anchor;

    // Движение в левую дугу (Ветка): 96 влево НА УРОВНЕ клампнутого якоря
    // (палец с кнопки сначала поднимается к якорю).
    await gesture.moveBy(anchor - buttonCenter + const Offset(-96, 0));
    await tester.pump();
    await tester.pump();
    expect(bloc.state.zone, CaptureZone.branch);
    expect(bloc.state.markers, isNotEmpty);
    expect(bloc.state.markers.single, startsWith('branch:'));

    // Перезарядка: возврат к якорю (в круг перезарядки), затем снова в
    // левую дугу.
    await gesture.moveBy(anchor - buttonCenter);
    await tester.pump();
    await tester.pump();
    expect(bloc.state.zone, CaptureZone.none);
    await gesture.moveBy(const Offset(-96, 0));
    await tester.pump();
    await tester.pump();
    expect(bloc.state.zone, CaptureZone.branch);
    expect(bloc.state.markers, hasLength(2));

    // Отпускание = сохранить (никогда не отмена).
    await gesture.up();
    // Финализация async: пара pump на микрозадачи.
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 50));
    await tester.pump();
    await tester.pump();

    expect(bloc.state.phase, CapturePhase.saved);
    // Оверлей закрылся, скрима нет - карточка результата.
    final repo = bloc.repository;
    final inbox = repo.thoughtInboxOf(repo.personalDomain())!;
    final stored = repo.getModel<RawThought>(inbox.children.keys.single)!;
    expect(stored.status, RawThought.statusRawAudio);
    expect(stored.markers, hasLength(2));

    // Верстка: тексты оверлея обязаны иметь предка-Material. Оверлей живёт
    // в builder НАД Navigator'ом (без Scaffold/Material): Text без
    // предка-Material рисуется диагностическим стилем - огромный красный
    // шрифт с жёлтым двойным подчёркиванием (Fold 7, test8; в «Мастерской»
    // текст нормальный - там Scaffold). Успех не рисуется error-красным.
    final savedTextFinder = find.textContaining('Мысль сохранена');
    expect(savedTextFinder, findsOneWidget);
    final savedElement = tester.element(savedTextFinder.first);
    expect(
      find.ancestor(of: savedTextFinder, matching: find.byType(Material)),
      findsWidgets,
      reason: 'тексты оверлея должны быть внутри Material, иначе - '
          'диагностический красно-жёлтый стиль',
    );
    final savedStyle = DefaultTextStyle.of(savedElement).style;
    expect(
      savedStyle.color,
      isNot(Theme.of(savedElement).colorScheme.error),
      reason: 'успех не должен рисоваться error-красным',
    );
    // Карточка автозакрывается через 2 с -> idle (6.2).
    await tester.pump(const Duration(seconds: 2));
    await tester.pump();
    await tester.pump();
    expect(bloc.state.phase, CapturePhase.idle);
  });

  testWidgets('короткий дубль (без маркеров) - молча в idle', (tester) async {
    // Контроллер с коротким аудио (200 мс данных).
    final repo = Repository(localStorage: FakeLocalStorage());
    repo.late = false;
    repo.me = User(id: 'me', name: 'me', storageKey: 'remote1');
    repo.myId = 'me';
    final controller = ThoughtCaptureController(
      repository: repo,
      audioService: _FakeAudioService(
        buildWavBytes(sampleRate: 16000, channels: 1, dataBytes: 6400),
      ),
      audioStore: MemoryCaptureAudioStore(),
    );
    final bloc = CaptureBloc(
      repository: repo,
      controller: controller,
      personalDomainTitle: 'Личное',
    );
    await tester.pumpWidget(
      MaterialApp(
        localizationsDelegates: AppLocalizations.localizationsDelegates,
        supportedLocales: AppLocalizations.supportedLocales,
        builder: (context, child) => Stack(
          children: [
            BlocProvider<CaptureBloc>.value(
              value: bloc,
              child: child ?? const SizedBox.shrink(),
            ),
            CaptureOverlay(bloc: bloc),
          ],
        ),
        home: AppShell(
          repository: repo,
          selectedTabId: 'dashboard',
          onTabSelected: (_) {},
          child: const Scaffold(body: Center(child: Text('body-page'))),
        ),
      ),
    );
    await tester.pump();

    final buttonCenter =
        tester.getCenter(find.byKey(UiKeys.navTab('capture')));
    final gesture = await tester.startGesture(buttonCenter);
    await tester.pump(const Duration(milliseconds: 350));
    await tester.pump();
    expect(bloc.state.phase, CapturePhase.recording);

    await gesture.up();
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 50));
    await tester.pump();
    await tester.pump();

    // tooShort - молча (Q4): фаза idle, никакого тоста, строки нет.
    expect(bloc.state.phase, CapturePhase.idle);
    final inbox = repo.thoughtInboxOf(repo.personalDomain());
    expect(inbox!.children, isEmpty);
  });
}
