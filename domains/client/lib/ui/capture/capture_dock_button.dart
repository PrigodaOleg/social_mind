import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:kinnee/state/state.dart';

import '../keys.dart';
import '../l10n/app_localizations.dart';
import 'text_capture_sheet.dart';

/// «Ядро» — кнопка захвата в центральном слоте бара каркаса (шаг 16, D10)
/// и в [NavigationRail.leading]. Тап — текстовый лист «Записать мысль»,
/// зажатие 300 мс — голосовой оверлей (только зажатие, D17).
///
/// Распознаватель жеста живёт В КНОПКЕ (D11): pointer routing идёт по
/// hit-test'у на down — корневой оверлей не отбирает события. Долгое
/// удержание не должно проигрывать arena свайпу вкладок (память «Свайп
/// вкладок: arena slop»): LongPressGestureRecognizer(300 ms) — удержание
/// без смещения выигрывает arena; смещение до 300 мс — свайп вкладок,
/// долгое нажатие отменяется (захват не начинается).
///
/// Первое использование — одноразовая подсказка «Зажмите, чтобы наговорить»
/// над кнопкой (флаг в OperationalBox).
class CaptureDockButton extends StatefulWidget {
  const CaptureDockButton({super.key});

  /// Активный bloc над деревом; null — каркас без захвата (тесты-каркас).
  static CaptureBloc? maybeOf(BuildContext context) {
    try {
      return context.read<CaptureBloc>();
    } on Object {
      return null;
    }
  }

  @override
  State<CaptureDockButton> createState() => _CaptureDockButtonState();
}

class _CaptureDockButtonState extends State<CaptureDockButton> {
  bool _hintNeeded = false;
  bool _hintChecked = false;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    if (_hintChecked) return;
    _hintChecked = true;
    final bloc = CaptureDockButton.maybeOf(context);
    if (bloc == null) return;
    try {
      final stored = bloc.repository.localStorage
          .getOperational(kCaptureHoldHintKey);
      _hintNeeded = stored == null;
    } on Object {
      // Хранилище не открыто (тесты-каркас) - без подсказки.
      _hintNeeded = false;
    }
  }

  Future<void> _startHold(CaptureBloc bloc, Offset position) async {
    if (_hintNeeded) {
      _hintNeeded = false;
      try {
        await bloc.repository.localStorage
            .setOperational(kCaptureHoldHintKey, '1');
      } on Object {
        // Оперативный флаг не критичен.
      }
    }
    // Кламп якоря в безопасную зону (Fold 7 test8): палец у нижнего края -
    // круг не должен наезжать на нижний бар, метки секторов - обрезаться.
    // Зоны bloc считает от клампнутого якоря - геометрия совпадает.
    final media = MediaQuery.of(context);
    final anchor = CaptureBloc.clampAnchor(
      position,
      media.size,
      media.padding.bottom + 60, // бар каркаса (52) + запас
    );
    bloc.add(CaptureHoldStarted(anchor));
  }

  void _openTextSheet(CaptureBloc bloc) {
    // Тап не переключает вкладку (тест app_shell_capture): лист поверх.
    // Контекст - navigatorContext bloc'а: кнопка живёт в каркасе НАД
    // pages-Navigator'ом, у её собственного контекста предка-Navigator нет
    // (Navigator.of -> «does not include a Navigator», ферма-репро шага 16).
    final navContext = bloc.navigatorContext ?? context;
    showTextCaptureSheet(navContext, bloc);
  }

  @override
  Widget build(BuildContext context) {
    final palette = Theme.of(context);
    final l = AppLocalizations.of(context);
    final bloc = CaptureDockButton.maybeOf(context);
    final button = Semantics(
      button: true,
      label: l.captureCoreLabel,
      child: SizedBox(
        width: 64,
        height: 52,
        child: Center(
          child: Container(
            width: 44,
            height: 44,
            decoration: BoxDecoration(
              shape: BoxShape.circle,
              color: palette.colorScheme.primary.withValues(alpha: 0.12),
              border: Border.all(
                color: palette.colorScheme.primary.withValues(alpha: 0.35),
              ),
            ),
            child: Icon(
              Icons.mic_none,
              size: 22,
              color: palette.colorScheme.primary,
            ),
          ),
        ),
      ),
    );
    if (bloc == null) {
      // Каркас без bloc (тесты): кнопка как место слота, без поведения.
      return button;
    }
    return Stack(
      clipBehavior: Clip.none,
      children: [
        button,
        // Прозрачный жестовой слой поверх визуала: LongPressGestureRecognizer
        // (300 мс) + Listener для движения/отпускания (движение в дуги
        // идёт мимо arena - Listener ловит все pointer-события).
        Positioned.fill(
          child: RawGestureDetector(
            gestures: {
              LongPressGestureRecognizer:
                  GestureRecognizerFactoryWithHandlers<
                      LongPressGestureRecognizer>(
                () => LongPressGestureRecognizer(
                  duration: const Duration(milliseconds: 300),
                ),
                (instance) {
                  instance.onLongPressStart = (details) {
                    _startHold(bloc, details.globalPosition);
                  };
                  instance.onLongPressEnd = (_) {
                    bloc.add(const CapturePointerReleased());
                  };
                  instance.onLongPressCancel = () {
                    // Arena проиграна свайпу вкладок - захвата не было,
                    // отпускание в idle-фазе bloc проигнорирует.
                    bloc.add(const CapturePointerReleased());
                  };
                },
              ),
            },
            child: GestureDetector(
              key: UiKeys.navTab('capture'),
              onTap: () => _openTextSheet(bloc),
              child: Listener(
                // opaque: SizedBox.expand без ребёнка не даёт hit-target
                // (deferToChild-цепочка вся false) - жестовой слой не
                // участвовал бы в hit-test и кнопка была бы мертвой
                // (тап и зажатие ничего не делают). Listener - самый
                // нижний узел слоя: opaque здесь делает hit всех
                // deferToChild-предков; pointer routing по hit-test на
                // down (D11) сохраняется.
                behavior: HitTestBehavior.opaque,
                onPointerMove: (event) {
                  if (bloc.state.phase == CapturePhase.recording) {
                    bloc.add(CapturePointerMoved(event.position));
                  }
                },
                onPointerUp: (_) {
                  if (bloc.state.phase == CapturePhase.recording) {
                    // Параллельно с LongPressEnd - bloc игнорирует второй.
                    bloc.add(const CapturePointerReleased());
                  }
                },
                onPointerCancel: (_) {
                  if (bloc.state.phase == CapturePhase.recording) {
                    bloc.add(const CapturePointerReleased());
                  }
                },
                child: const SizedBox.expand(),
              ),
            ),
          ),
        ),
        if (_hintNeeded)
          Positioned(
            bottom: 54,
            left: -60,
            right: -60,
            child: Align(
              child: Container(
                padding:
                    const EdgeInsets.symmetric(horizontal: 12, vertical: 6),
                decoration: BoxDecoration(
                  color: palette.colorScheme.inverseSurface,
                  borderRadius: BorderRadius.circular(10),
                ),
                child: Text(
                  l.captureHoldHint,
                  style: TextStyle(
                    color: palette.colorScheme.onInverseSurface,
                    fontSize: 12,
                  ),
                ),
              ),
            ),
          ),
      ],
    );
  }
}

/// Оперативный флаг «подсказка про зажатие уже показана».
const kCaptureHoldHintKey = 'capture.hold_hint_shown';
