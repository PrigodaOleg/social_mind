import 'dart:async' as async;
import 'dart:math' as math;
import 'dart:ui' show Offset, Size;

import 'package:bloc/bloc.dart';
import 'package:equatable/equatable.dart';
import 'package:flutter/material.dart' show GlobalKey, NavigatorState;
import 'package:flutter/widgets.dart' show BuildContext;
import 'package:flutter/services.dart' show HapticFeedback;
import 'package:kinnee/capture/audio_capture_service.dart';
import 'package:kinnee/capture/thought_capture.dart';
import 'package:kinnee/repository/models/models.dart';
import 'package:kinnee/repository/repository.dart';

// # Захват мысли (шаг 16): машина состояний оверлея (дизайн 6.2).
// idle → recording → finalizing → saved | failed → idle; текстовый
// захват - без оверлея (лист). Контроллер persistence/аудио - в
// ThoughtCaptureController (lib/capture/thought_capture.dart); здесь -
// только UI-состояние и трекинг жеста. Амплитуда волны - мимо стейта
// (ValueNotifier контроллера: обновления чаще событий UI).

/// Фазы оверлея (6.2). Отдельной фазы «просим право» нет: скрим
/// показывается сразу, отказ права уводит в failed.
enum CapturePhase { idle, recording, finalizing, saved, failed }

/// Дуги-сектора вокруг пальца (6.1): три сектора по 70°, радиус от 48,
/// «перезарядка» в круге 24.
enum CaptureZone { none, branch, important, question }

/// Причина неудачи (тост с причиной, ARB).
enum CaptureFailure { none, micDenied, micStart, recording }

/// Состояние захвата: фаза, якорь (позиция пальца), таймер, активная
/// зона, поставленные маркеры, карточка результата.
class CaptureState extends Equatable {
  const CaptureState({
    this.phase = CapturePhase.idle,
    this.anchor = Offset.zero,
    this.elapsedMs = 0,
    this.zone = CaptureZone.none,
    this.markers = const <String>[],
    this.savedDurationMs = 0,
    this.savedMarkersCount = 0,
    this.savedThoughtId = '',
    this.failure = CaptureFailure.none,
  });

  final CapturePhase phase;
  final Offset anchor;
  final int elapsedMs;
  final CaptureZone zone;
  final List<String> markers;

  /// Карточка «Мысль сохранена · 1:32 · N маркеров» (2 с).
  final int savedDurationMs;
  final int savedMarkersCount;
  final String savedThoughtId;
  final CaptureFailure failure;

  bool get isBusy =>
      phase == CapturePhase.recording || phase == CapturePhase.finalizing;

  CaptureState copyWith({
    CapturePhase? phase,
    Offset? anchor,
    int? elapsedMs,
    CaptureZone? zone,
    List<String>? markers,
    int? savedDurationMs,
    int? savedMarkersCount,
    String? savedThoughtId,
    CaptureFailure? failure,
  }) {
    return CaptureState(
      phase: phase ?? this.phase,
      anchor: anchor ?? this.anchor,
      elapsedMs: elapsedMs ?? this.elapsedMs,
      zone: zone ?? this.zone,
      markers: markers ?? this.markers,
      savedDurationMs: savedDurationMs ?? this.savedDurationMs,
      savedMarkersCount: savedMarkersCount ?? this.savedMarkersCount,
      savedThoughtId: savedThoughtId ?? this.savedThoughtId,
      failure: failure ?? this.failure,
    );
  }

  @override
  List<Object?> get props => [
        phase,
        anchor,
        elapsedMs,
        zone,
        markers,
        savedDurationMs,
        savedMarkersCount,
        savedThoughtId,
        failure,
      ];
}

// -- События -----------------------------------------------------------------

/// Зажатие распознано (300 мс от down, D17): начать голосовой захват.
class CaptureHoldStarted extends CaptureEvent {
  const CaptureHoldStarted(this.anchor);

  /// Глобальная позиция пальца (якорь дуг = кнопка в баре).
  final Offset anchor;
}

/// Палец движется (не отпущен): пересчитать активную зону.
class CapturePointerMoved extends CaptureEvent {
  const CapturePointerMoved(this.position);

  final Offset position;
}

/// Отпускание = сохранить (никогда не отмена, 6.1).
class CapturePointerReleased extends CaptureEvent {
  const CapturePointerReleased();
}

/// Тик таймера оверлея (100 мс): elapsed, сигнал на 5-й минуте, потолок.
class CaptureTicked extends CaptureEvent {
  const CaptureTicked();
}

/// Текстовый сабмит листа: одна запись `transcribed`.
class CaptureTextSubmitted extends CaptureEvent {
  const CaptureTextSubmitted(this.text);

  final String text;
}

/// Приложение свёрнуто/экран заблокирован: финализировать (5.3).
class CaptureLifecyclePaused extends CaptureEvent {
  const CaptureLifecyclePaused();
}

/// Запись прервана платформой (звонок/ошибка/потолок): финализировать.
class CaptureInterrupted extends CaptureEvent {
  const CaptureInterrupted(this.reason);

  final CaptureInterruption reason;
}

/// Карточка результата показана (2 с) - назад в idle.
class CaptureResultDismissed extends CaptureEvent {
  const CaptureResultDismissed();
}

abstract class CaptureEvent {
  const CaptureEvent();
}

class CaptureBloc extends Bloc<CaptureEvent, CaptureState> {
  CaptureBloc({
    required Repository repository,
    required ThoughtCaptureController controller,
    required String personalDomainTitle,
    GlobalKey<NavigatorState>? navigatorKey,
  })  : _repository = repository,
        _controller = controller,
        _personalDomainTitle = personalDomainTitle,
        _navigatorKey = navigatorKey,
        super(const CaptureState()) {
    on<CaptureHoldStarted>(_onHoldStarted);
    on<CapturePointerMoved>(_onPointerMoved);
    on<CapturePointerReleased>(_onPointerReleased);
    on<CaptureTicked>(_onTicked);
    on<CaptureTextSubmitted>(_onTextSubmitted);
    on<CaptureLifecyclePaused>(_onLifecyclePaused);
    on<CaptureInterrupted>(_onInterrupted);
    on<CaptureResultDismissed>(_onResultDismissed);
  }

  final Repository _repository;
  final ThoughtCaptureController _controller;
  final String _personalDomainTitle;

  /// Ключ навигатора делегата: кнопка «Ядро» и корневой оверлей живут в
  /// builder/каркасе НАД pages-Navigator'ом - у их контекста предка-Navigator
  /// НЕТ (Navigator.of бросает «does not include a Navigator», ферма-репро
  /// шага 16), навигация только через этот ключ (прецедент - mesh-диалог
  /// #223). null - в widget-тестах (MaterialApp с home: даёт корневой
  /// Navigator и fallback на context работает).
  final GlobalKey<NavigatorState>? _navigatorKey;

  /// Репозиторий (оперативный флаг подсказки, «Открыть Мастерскую»).
  Repository get repository => _repository;

  /// Контекст навигатора для переходов из builder-слоя: ключ делегата,
  /// fallback - контекст вызова (тесты).
  BuildContext? get navigatorContext => _navigatorKey?.currentContext;

  async.Timer? _ticker;
  async.StreamSubscription<CaptureInterruption>? _interruptionSub;
  bool _halfLimitSignaled = false;

  /// Контроллер захвата (оверлей читает амплитуду, лист - контроллер).
  ThoughtCaptureController get controller => _controller;

  /// Радиусы зон (6.1, логические пиксели).
  static const double zoneRadius = 48;
  static const double rechargeRadius = 24;

  /// Радиус дуг вокруг якоря (зона + отступ колец).
  static const double arcRadius = zoneRadius + 12;

  /// Кламп якоря в безопасную зону (Fold 7 test8): пальцем у нижнего края
  /// круг наезжал на нижний бар (метки «Ветка»/«Вопрос» обрезались краем).
  /// Зоны считаются от КЛАМПНУТОГО якоря - геометрия отрисовки и математики
  /// секторов совпадает. [bottomPadding] - низ экрана, занятый баром
  /// (высота бара + SafeArea + запас).
  static Offset clampAnchor(Offset raw, Size size, double bottomPadding) {
    const double margin = 44; // подписи секторов за радиусом дуг (половина ширины)
    // Вырожденный экран (диапазон min > max) - центр без клампа: clamp
    // бросает Invalid argument.
    final minDx = arcRadius + margin;
    final maxDx = size.width - arcRadius - margin;
    final dx = maxDx < minDx ? size.width / 2 : raw.dx.clamp(minDx, maxDx);
    const double minDy = 96;
    final maxDy = size.height - bottomPadding - arcRadius;
    final dy = maxDy < minDy ? minDy : raw.dy.clamp(minDy, maxDy);
    return Offset(dx, dy);
  }

  /// Половина потолка - одноразовый сигнал (D13).
  static const int halfLimitMs = kMaxRecordingMs ~/ 2;

  /// Локализованный заголовок нового личного домена («Личное»/"Personal"
  /// на момент создания, D3).
  String get personalDomainTitle => _personalDomainTitle;

  /// Подписка на события контроллера (прерывания платформы - событиями
  /// bloc; амплитуда идёт мимо стейта - ValueNotifier контроллера). Лениво
  /// и повторно: сервис создаётся при первом зажатии - до него потоков
  /// нет, поэтому вызывается и до, и после startVoice.
  void _listenController() {
    if (_interruptionSub == null) {
      _interruptionSub = _controller.serviceInterruptions?.listen((reason) {
        add(CaptureInterrupted(reason));
      });
    }
  }

  Future<void> _onHoldStarted(
    CaptureHoldStarted event,
    Emitter<CaptureState> emit,
  ) async {
    if (state.isBusy) return;
    _listenController();
    _halfLimitSignaled = false;
    emit(state.copyWith(
      phase: CapturePhase.recording,
      anchor: event.anchor,
      elapsedMs: 0,
      zone: CaptureZone.none,
      markers: const <String>[],
      failure: CaptureFailure.none,
    ));
    final result = await _controller.startVoice(title: _personalDomainTitle);
    // Причина отказа - честная в UI: отказ старта рекордера не право
    // (Fold 7, test7: относительный путь файлу давал «start failed», а
    // лист говорил «Нужен доступ к микрофону» - грант не помогал бы).
    switch (result.outcome) {
      case VoiceOutcome.started:
        break;
      case VoiceOutcome.permissionDenied:
        // Отказ в праве: строка не создана - лист «Нужен микрофон» (5.2.1).
        emit(state.copyWith(
          phase: CapturePhase.failed,
          failure: CaptureFailure.micDenied,
        ));
        return;
      case VoiceOutcome.startFailed:
        emit(state.copyWith(
          phase: CapturePhase.failed,
          failure: CaptureFailure.micStart,
        ));
        return;
      case VoiceOutcome.failed:
      case VoiceOutcome.discarded:
      case VoiceOutcome.saved:
        emit(state.copyWith(
          phase: CapturePhase.failed,
          failure: CaptureFailure.recording,
        ));
        return;
    }
    // Сервис создан при старте - теперь есть поток прерываний.
    _listenController();
    _ticker?.cancel();
    // Тик 100 мс: таймер оверлея, сигнал на 5-й минуте, потолок 10.
    _ticker = async.Timer.periodic(const Duration(milliseconds: 100), (_) {
      add(const CaptureTicked());
    });
  }

  void _onTicked(CaptureTicked event, Emitter<CaptureState> emit) {
    if (state.phase != CapturePhase.recording) return;
    final elapsed = state.elapsedMs + 100;
    if (!_halfLimitSignaled && elapsed >= halfLimitMs) {
      // Сигнал на 5-й минуте (D13): один удар.
      _halfLimitSignaled = true;
      HapticFeedback.mediumImpact();
    }
    if (elapsed >= kMaxRecordingMs) {
      // Потолок: автостоп с endReason: limit (D13).
      add(const CaptureInterrupted(CaptureInterruption.limit));
      return;
    }
    emit(state.copyWith(elapsedMs: elapsed));
  }

  void _onPointerMoved(CapturePointerMoved event, Emitter<CaptureState> emit) {
    if (state.phase != CapturePhase.recording) return;
    final zone = _zoneFor(state.anchor, event.position);
    if (zone == state.zone) return;
    if (zone != CaptureZone.none) {
      // Вход в сектор: haptic + подсветка + маркер с таймкодом (6.1);
      // «перезарядка» - возврат в круг перезарядки (та же дуга снова).
      _controller.addMarker(_markerKind(zone));
      HapticFeedback.selectionClick();
    }
    emit(state.copyWith(zone: zone, markers: _controller.currentMarkers));
  }

  /// Сектор по позиции пальца относительно якоря (6.1): верх = important,
  /// лево = branch, право = question; сектора по 70° (±35° от оси).
  CaptureZone _zoneFor(Offset anchor, Offset position) {
    final dx = position.dx - anchor.dx;
    final dy = position.dy - anchor.dy;
    final distance = math.sqrt(dx * dx + dy * dy);
    if (distance < CaptureBloc.zoneRadius) return CaptureZone.none;
    // Экранная ось y вниз - угол против часовой от «вправо».
    final angleDeg = math.atan2(-dy, dx) * 180 / math.pi;
    double diff(double from) {
      var d = (angleDeg - from).abs() % 360;
      if (d > 180) d = 360 - d;
      return d;
    }

    if (diff(0) <= 35) return CaptureZone.question;
    if (diff(90) <= 35) return CaptureZone.important;
    if (diff(180) <= 35) return CaptureZone.branch;
    return CaptureZone.none;
  }

  String _markerKind(CaptureZone zone) => switch (zone) {
        CaptureZone.branch => ThoughtMarker.kindBranch,
        CaptureZone.important => ThoughtMarker.kindImportant,
        CaptureZone.question => ThoughtMarker.kindQuestion,
        CaptureZone.none => '',
      };

  Future<void> _onPointerReleased(
    CapturePointerReleased event,
    Emitter<CaptureState> emit,
  ) async {
    if (state.phase != CapturePhase.recording) return;
    emit(state.copyWith(phase: CapturePhase.finalizing));
    _stopWatchers();
    final result = await _controller.stopVoice();
    _finish(result, emit);
  }

  Future<void> _onLifecyclePaused(
    CaptureLifecyclePaused event,
    Emitter<CaptureState> emit,
  ) async {
    if (state.phase != CapturePhase.recording) return;
    emit(state.copyWith(phase: CapturePhase.finalizing));
    _stopWatchers();
    final result =
        await _controller.interrupt(RawThought.endReasonBackground);
    _finish(result, emit);
  }

  Future<void> _onInterrupted(
    CaptureInterrupted event,
    Emitter<CaptureState> emit,
  ) async {
    if (state.phase != CapturePhase.recording) return;
    emit(state.copyWith(phase: CapturePhase.finalizing));
    _stopWatchers();
    final endReason = switch (event.reason) {
      CaptureInterruption.call => RawThought.endReasonCall,
      CaptureInterruption.routeChange => RawThought.endReasonCall,
      CaptureInterruption.error => RawThought.endReasonError,
      CaptureInterruption.limit => RawThought.endReasonLimit,
    };
    final result = await _controller.interrupt(endReason);
    _finish(result, emit);
  }

  Future<void> _onTextSubmitted(
    CaptureTextSubmitted event,
    Emitter<CaptureState> emit,
  ) async {
    if (state.isBusy) return;
    // Пустой текст модель не создаёт; commit локальный, сеть - фоном.
    await _controller.saveText(event.text, title: _personalDomainTitle);
  }

  void _finish(VoiceResult result, Emitter<CaptureState> emit) {
    switch (result.outcome) {
      case VoiceOutcome.started:
        // Итог старта, не финализации: сюда не приходит.
        break;
      case VoiceOutcome.saved:
        // Карточка «Мысль сохранена · 1:32 · N маркеров» (2 с, 6.2).
        emit(state.copyWith(
          phase: CapturePhase.saved,
          savedDurationMs: result.durationMs,
          savedMarkersCount: result.markersCount,
          savedThoughtId: result.thoughtId,
        ));
        break;
      case VoiceOutcome.discarded:
        // tooShort - молча (Q4); прерывание без данных тихо уходит
        // (строка failed появится карточкой в «Мастерской»).
        emit(const CaptureState());
        break;
      case VoiceOutcome.failed:
        emit(state.copyWith(
          phase: CapturePhase.failed,
          failure: CaptureFailure.recording,
        ));
        break;
      case VoiceOutcome.startFailed:
        emit(state.copyWith(
          phase: CapturePhase.failed,
          failure: CaptureFailure.micStart,
        ));
        break;
      case VoiceOutcome.permissionDenied:
        emit(state.copyWith(
          phase: CapturePhase.failed,
          failure: CaptureFailure.micDenied,
        ));
        break;
    }
  }

  void _stopWatchers() {
    _ticker?.cancel();
    _ticker = null;
    // Амплитуда погашена контроллером; подписка остаётся на следующий
    // захват (переподписка в _listenController идемпотентна).
  }

  Future<void> _onResultDismissed(
    CaptureResultDismissed event,
    Emitter<CaptureState> emit,
  ) async {
    if (state.phase == CapturePhase.saved ||
        state.phase == CapturePhase.failed) {
      emit(const CaptureState());
    }
  }

  @override
  Future<void> close() {
    _ticker?.cancel();
    _interruptionSub?.cancel();
    return super.close();
  }
}

