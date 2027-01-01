import 'dart:math' as math;
import 'dart:ui' show FontFeature;

import 'package:flutter/material.dart';
import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:kinnee/state/state.dart';

import '../keys.dart';
import '../l10n/app_localizations.dart';
import '../pages/workshop.dart';

/// Корневой оверлей захвата (шаг 16, D11/D12): скрим, волна от реальной
/// амплитуды, три дуги-сектора вокруг пальца, лента маркеров, карточка
/// результата. Живёт в MaterialApp.builder НАД Navigator'ом; распознаватель
/// жеста - в кнопке (pointer routing по hit-test'у на down), скрим только
/// рисует и поглощает указатели (AbsorbPointer). Системный back во время
/// записи = финализировать (PopScope).
///
/// Анимации ticker-driven (repeat) - pumpAndSettle в тестах не завершится:
/// тесты ждут явными pump().
class CaptureOverlay extends StatelessWidget {
  const CaptureOverlay({super.key, required this.bloc});

  final CaptureBloc bloc;

  /// Формат 1:32.
  static String formatDuration(int ms) {
    final totalSeconds = ms ~/ 1000;
    return '${totalSeconds ~/ 60}:${(totalSeconds % 60).toString().padLeft(2, '0')}';
  }

  @override
  Widget build(BuildContext context) {
    return BlocBuilder<CaptureBloc, CaptureState>(
      bloc: bloc,
      buildWhen: (previous, current) =>
          previous.phase != current.phase ||
          previous.elapsedMs != current.elapsedMs ||
          previous.zone != current.zone ||
          previous.anchor != current.anchor ||
          previous.markers.length != current.markers.length,
      builder: (context, state) {
        final l = AppLocalizations.of(context);
        // Карточка результата и тост живут поверх каркаса всегда; скрим -
        // только в активных фазах.
        final showScrim = state.phase == CapturePhase.recording ||
            state.phase == CapturePhase.finalizing;
        if (!showScrim &&
            state.phase != CapturePhase.saved &&
            state.phase != CapturePhase.failed) {
          return const SizedBox.shrink();
        }
        // Material-обёртка ОБЯЗАТЕЛЬНА: оверлей живёт в builder НАД
        // Navigator'ом, без предка-Material все Text рисуются
        // диагностическим стилем - огромный красный шрифт с жёлтым двойным
        // подчёркиванием (Fold 7 test8; в «Мастерской» текст нормальный -
        // там Scaffold). Тип transparency ничего не красит, но даёт
        // текстам тематический DefaultTextStyle (карточка успеха -
        // нейтральные цвета темы, красный остаётся только у ошибок).
        return Material(
          type: MaterialType.transparency,
          child: Semantics(
            key: UiKeys.captureOverlay,
            liveRegion: true,
            label: state.phase == CapturePhase.recording
                ? l.captureRecordingStarted
                : null,
            child: _overlayStack(context, state, l, showScrim),
          ),
        );
      },
    );
  }

  Stack _overlayStack(
    BuildContext context,
    CaptureState state,
    AppLocalizations l,
    bool showScrim,
  ) {
    return Stack(
      children: [
        if (showScrim) ...[
          // Системный back = финализировать (D11); скрим поглощает
          // указатели (второй палец игнорируется, 6.3).
          Positioned.fill(
            child: PopScope(
              canPop: false,
              onPopInvokedWithResult: (didPop, _) {
                if (didPop) return;
                bloc.add(const CapturePointerReleased());
              },
              child: AbsorbPointer(
                child: ColoredBox(
                  color: Colors.black.withValues(alpha: 0.72),
                  child: const SizedBox.expand(),
                ),
              ),
            ),
          ),
          // Таймер сверху: СВОЯ фоновая пилюля - без неё цифры наезжают на
          // шапку таймлайна под скримом (Fold 7 test8). Под status bar
          // (SafeArea top), не в углу системного mic-индикатора.
          Positioned(
            top: MediaQuery.of(context).padding.top + 8,
            left: 0,
            right: 0,
            child: Center(
              child: Container(
                padding:
                    const EdgeInsets.symmetric(horizontal: 16, vertical: 6),
                decoration: BoxDecoration(
                  color: Colors.black.withValues(alpha: 0.6),
                  borderRadius: BorderRadius.circular(20),
                ),
                child: Text(
                  formatDuration(state.elapsedMs),
                  style: const TextStyle(
                    color: Colors.white,
                    fontSize: 22,
                    fontWeight: FontWeight.w600,
                    fontFeatures: [FontFeature.tabularFigures()],
                  ),
                ),
              ),
            ),
          ),
          // Дуги-маркеры вокруг КЛАМПНУТОГО якоря + волна: палец у нижнего
          // края - круг целиком над нижним баром (clampAnchor в кнопке),
          // метки секторов не обрезаются.
          Positioned(
            left: state.anchor.dx,
            top: state.anchor.dy,
            child: _CaptureArcs(state: state, bloc: bloc),
          ),
          // Лента поставленных маркеров снизу (6.1).
          if (state.markers.isNotEmpty)
            Positioned(
              left: 0,
              right: 0,
              bottom: MediaQuery.of(context).padding.bottom + 96,
              child: _MarkerStrip(markers: state.markers),
            ),
        ],
        if (state.phase == CapturePhase.saved)
          _SavedCard(state: state, bloc: bloc),
        if (state.phase == CapturePhase.failed)
          _FailureToast(failure: state.failure, bloc: bloc),
      ],
    );
  }
}

/// Дуги-сектора вокруг пальца (верх = важно, лево = ветка, право =
/// вопрос) + пульс от амплитуды. Радиус дуг 48dp, сектора 70°.
class _CaptureArcs extends StatelessWidget {
  const _CaptureArcs({required this.state, required this.bloc});

  final CaptureState state;
  final CaptureBloc bloc;

  @override
  Widget build(BuildContext context) {
    final l = AppLocalizations.of(context);
    final radius = CaptureBloc.zoneRadius + 12;
    return IgnorePointer(
      child: SizedBox(
        width: radius * 2,
        height: radius * 2,
        child: Stack(
          clipBehavior: Clip.none,
          children: [
            // Волна от реальной амплитуды (D12): пульс только пока микрофон
            // пишет - подписка на ValueNotifier контроллера.
            Center(
              child: ValueListenableBuilder<double>(
                valueListenable: bloc.controller.amplitudeDbFs,
                builder: (context, dbFs, _) {
                  // dBFS от -60 (тишина) до 0: нормируем в 0..1.
                  final level = ((dbFs + 60) / 60).clamp(0.0, 1.0);
                  return Container(
                    width: 72 + level * 56,
                    height: 72 + level * 56,
                    decoration: BoxDecoration(
                      shape: BoxShape.circle,
                      color: Colors.white.withValues(alpha: 0.12 + level * 0.18),
                    ),
                  );
                },
              ),
            ),
            Positioned(
              left: 0,
              top: 0,
              child: CustomPaint(
                size: Size(radius * 2, radius * 2),
                painter: _ArcPainter(activeZone: state.zone),
              ),
            ),
            // Подписи секторов.
            ..._zoneLabels(l, radius),
          ],
        ),
      ),
    );
  }

  List<Widget> _zoneLabels(AppLocalizations l, double radius) {
    Widget label(String text, Offset offset, bool active) => Positioned(
          left: radius + offset.dx - 30,
          top: radius + offset.dy - 10,
          child: Container(
            width: 60,
            alignment: Alignment.center,
            child: Text(
              text,
              textAlign: TextAlign.center,
              style: TextStyle(
                color: active ? Colors.amberAccent : Colors.white70,
                fontSize: 11,
                fontWeight: active ? FontWeight.w700 : FontWeight.w500,
              ),
            ),
          ),
        );
    return [
      label(l.captureMarkerImportant, Offset(0, -radius - 14),
          state.zone == CaptureZone.important),
      label(l.captureMarkerBranch, Offset(-radius - 14, 0),
          state.zone == CaptureZone.branch),
      label(l.captureMarkerQuestion, Offset(radius + 14, 0),
          state.zone == CaptureZone.question),
    ];
  }
}

/// Три сектора по 70° вокруг центра (верх/лево/право), активный - янтарём.
class _ArcPainter extends CustomPainter {
  const _ArcPainter({required this.activeZone});

  final CaptureZone activeZone;

  @override
  void paint(Canvas canvas, Size size) {
    final center = Offset(size.width / 2, size.height / 2);
    final radius = CaptureBloc.zoneRadius + 12;
    final paint = Paint()
      ..style = PaintingStyle.stroke
      ..strokeWidth = 4
      ..strokeCap = StrokeCap.round;
    void arc(double startDeg, double sweepDeg, CaptureZone zone) {
      final active = zone == activeZone;
      paint.color =
          active ? Colors.amberAccent : Colors.white.withValues(alpha: 0.35);
      // Экранная система: y вниз, поэтому углы зеркалим по вертикали.
      canvas.drawArc(
        Rect.fromCircle(center: center, radius: radius),
        _toRad(-startDeg - sweepDeg / 2),
        _toRad(sweepDeg),
        false,
        paint,
      );
    }

    arc(90, 70, CaptureZone.important); // верх
    arc(180, 70, CaptureZone.branch); // лево
    arc(0, 70, CaptureZone.question); // право
  }

  double _toRad(double deg) => deg * math.pi / 180;

  @override
  bool shouldRepaint(_ArcPainter oldDelegate) =>
      oldDelegate.activeZone != activeZone;
}

/// Лента поставленных маркеров: «• Ветка 0:12 • Важно 0:47».
class _MarkerStrip extends StatelessWidget {
  const _MarkerStrip({required this.markers});

  final List<String> markers;

  @override
  Widget build(BuildContext context) {
    final l = AppLocalizations.of(context);
    String label(String encoded) {
      final kind = encoded.split(':').first;
      final atMs = int.tryParse(encoded.split(':').length > 1
              ? encoded.split(':')[1]
              : '') ??
          0;
      final name = switch (kind) {
        'branch' => l.captureMarkerBranch,
        'important' => l.captureMarkerImportant,
        'question' => l.captureMarkerQuestion,
        _ => kind,
      };
      return '$name ${CaptureOverlay.formatDuration(atMs)}';
    }

    return Wrap(
      key: UiKeys.captureMarkerStrip,
      alignment: WrapAlignment.center,
      spacing: 12,
      runSpacing: 6,
      children: [
        for (final marker in markers)
          Container(
            padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 4),
            decoration: BoxDecoration(
              color: Colors.white.withValues(alpha: 0.14),
              borderRadius: BorderRadius.circular(12),
            ),
            child: Text(
              label(marker),
              style: const TextStyle(color: Colors.white, fontSize: 12),
            ),
          ),
      ],
    );
  }
}

/// Карточка «Мысль сохранена · 1:32 · N маркеров» + «Открыть Мастерскую».
class _SavedCard extends StatelessWidget {
  const _SavedCard({required this.state, required this.bloc});

  final CaptureState state;
  final CaptureBloc bloc;

  @override
  Widget build(BuildContext context) {
    final l = AppLocalizations.of(context);
    // Автозакрытие через 2 с (6.2) - таймер в initState карточки.
    return _AutoDismiss(
      bloc: bloc,
      child: Positioned(
        left: 24,
        right: 24,
        bottom: MediaQuery.of(context).padding.bottom + 96,
        child: Semantics(
          liveRegion: true,
          label: l.captureSavedAnnouncement(
            CaptureOverlay.formatDuration(state.savedDurationMs),
          ),
          child: Container(
            key: UiKeys.captureResult,
            padding: const EdgeInsets.all(16),
            decoration: BoxDecoration(
              color: Theme.of(context).colorScheme.surface,
              borderRadius: BorderRadius.circular(14),
            ),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Text(
                  '${l.captureSavedTitle} · '
                  '${CaptureOverlay.formatDuration(state.savedDurationMs)}'
                  ' · ${l.captureMarkersCount(state.savedMarkersCount)}',
                  style: const TextStyle(fontWeight: FontWeight.w600),
                ),
                const SizedBox(height: 8),
                TextButton(
                  onPressed: () {
                    // Оверлей - в builder НАД Navigator'ом: переход через
                    // navigatorKey делегата (Navigator.of от контекста
                    // оверлея бросает «does not include a Navigator»).
                    final navContext = bloc.navigatorContext;
                    if (navContext != null) {
                      Navigator.of(navContext)
                          .pushNamed(WorkshopPage.routeName);
                    }
                  },
                  child: Text(l.captureOpenWorkshop),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

/// Тост неудачи с причиной (6.2).
class _FailureToast extends StatelessWidget {
  const _FailureToast({required this.failure, required this.bloc});

  final CaptureFailure failure;
  final CaptureBloc bloc;

  @override
  Widget build(BuildContext context) {
    final l = AppLocalizations.of(context);
    final text = switch (failure) {
      CaptureFailure.micDenied => l.captureErrorMicDenied,
      CaptureFailure.micStart => l.captureErrorMicStart,
      CaptureFailure.recording => l.captureErrorRecording,
      CaptureFailure.none => '',
    };
    return _AutoDismiss(
      bloc: bloc,
      child: Positioned(
        left: 24,
        right: 24,
        bottom: MediaQuery.of(context).padding.bottom + 96,
        child: Container(
          padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 12),
          decoration: BoxDecoration(
            color: Theme.of(context).colorScheme.errorContainer,
            borderRadius: BorderRadius.circular(12),
          ),
          child: Text(
            text,
            style: TextStyle(
              color: Theme.of(context).colorScheme.onErrorContainer,
            ),
          ),
        ),
      ),
    );
  }
}

/// Автозакрытие результата через 2 с (6.2): событие в bloc, не таймер UI.
class _AutoDismiss extends StatefulWidget {
  const _AutoDismiss({required this.bloc, required this.child});

  final CaptureBloc bloc;
  final Widget child;

  @override
  State<_AutoDismiss> createState() => _AutoDismissState();
}

class _AutoDismissState extends State<_AutoDismiss> {
  @override
  void initState() {
    super.initState();
    Future<void>.delayed(const Duration(seconds: 2), () {
      if (mounted) widget.bloc.add(const CaptureResultDismissed());
    });
  }

  @override
  Widget build(BuildContext context) => widget.child;
}
