/// Экран Life & Energy в стиле Structured/Linear: колонка времени с
/// табличными цифрами, вертикальная «ось жизни» с бейджами событий,
/// карточки с prep-буферами и умными окнами, компактные чипы состояний.
///
/// Геометрия канвы описана в [TimelineGeometry] (timeline_painters.dart).
library;

import 'dart:async' as async;
import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:flutter/services.dart' show HapticFeedback;
import 'package:flutter_bloc/flutter_bloc.dart';

import 'package:kinnee/repository/repository.dart';
import 'package:kinnee/state/timeline/timeline.dart';
import 'package:kinnee/timeline/collision_layout.dart';
import 'package:kinnee/timeline/coordinate_mapper.dart';
import 'package:kinnee/timeline/context_evaluators.dart';
import 'package:kinnee/timeline/graph_resolver.dart';
import 'package:kinnee/timeline/notification_router.dart';
import 'package:kinnee/timeline/schedule_engine.dart';
import 'package:kinnee/timeline/week_strip.dart';
import 'package:kinnee/ui/ui.dart';
import '../navigation.dart';
import 'timeline_painters.dart';

const double _defaultPxPerHour = 76;

/// Верхняя граница зума «Шкалы»: час не растягивается шире 120px
/// (15-минутная карточка = 30px).
const double _maxHourHeight = 120;

/// Верхний отступ зоны нитей/канвы.
const double _threadsTopInset = 40;


/// Человекочитаемая подпись состояния (вместо runtimeType в UI).
String stateLabel(ContextStateNode state) {
  final percent = (state.intensity * 100).round();
  switch (state) {
    case FatigueState _:
      return percent >= 70
          ? 'Устал ($percent%)'
          : percent >= 40
              ? 'Немного устал ($percent%)'
              : 'Бодрый ($percent%)';
    case MoodState _:
      return percent >= 70
          ? 'Отличное настроение'
          : percent >= 40
              ? 'Спокойное настроение'
              : 'На спаде';
    case SleepState s:
      return 'Сон ${s.quality >= 0.75 ? 'отличный' : s.quality >= 0.5 ? 'нормальный' : 'плохой'} (${(s.minutesAsleep / 60).round()}ч)';
    case HungerState h:
      return h.lastMealAt == null
          ? 'Голодает'
          : 'Ел в ${h.lastMealAt!.hour.toString().padLeft(2, '0')}:${h.lastMealAt!.minute.toString().padLeft(2, '0')}';
    case LifePhaseState _:
      return state.title.isEmpty ? 'Жизненный период' : state.title;
    default:
      return state.title.isEmpty ? 'Статус' : state.title;
  }
}

/// Экран таймлайна. Repository - первый позиционный аргумент (паттерн проекта).
class LifeTimelinePage extends StatelessWidget {
  static const routeName = '/life-timeline';

  const LifeTimelinePage(
    this.repository, {
    super.key,
  });

  final Repository repository;

  @override
  Widget build(BuildContext context) {
    return LifeTimelineView(repository: repository);
  }
}

class LifeTimelineView extends StatefulWidget {
  const LifeTimelineView({super.key, required this.repository});

  final Repository repository;

  @override
  State<LifeTimelineView> createState() => _LifeTimelineViewState();
}

class _LifeTimelineViewState extends State<LifeTimelineView>
    with TickerProviderStateMixin {
  double _pxPerHour = _defaultPxPerHour;
  TimelineMode _mode = TimelineMode.personalFocus;

  /// Активный домен в режиме «Группа» (переключатель в шапке / свайп).
  String? _activeDomainId;

  /// Выбранный участник в режиме «Группа»: карточки справа - только его.
  String? _selectedUserId;

  /// Страницы PageView: 0 = «Лично», 1..N = домены (страницы свайпа).
  final PageController _pageController = PageController();

  /// Режим шкалы: сжатый по умолчанию — спокойный обзор всего дня; в «Шкалу»
  /// ведут пинч-out и упор скролла. Режим не сохраняется между заходами,
  /// поэтому дефолт применяется при каждом запуске.
  TimelineScaleMode _scaleMode = TimelineScaleMode.compressed;

  /// Развёрнутые сжатые блоки (ключи TimelineCoordinateMapper.keyFor).
  final Set<String> _expandedSegments = {};

  /// Горизонт обзора: один день или неделя.
  bool _weekMode = false;

  /// Прогнозные состояния (isPredicted) - обоснования по тапу.
  String? _predictionRationaleFor(ContextStateNode state) {
    if (!state.isPredicted) return null;
    final percent = (state.intensity * 100).round();
    return switch (state) {
      FatigueState _ =>
        'Прогноз усталости $percent%: алгоритм учёл запланированные встречи '
            'и дорогу после них',
      SleepState _ =>
        'Прогноз сна на ${(state.validRange?.duration.inHours ?? 8)} ч '
            'по вашему обычному расписанию',
      _ => 'Прогноз алгоритма на будущий интервал дня ($percent%)',
    };
  }

  /// Пинч-zoom двумя пальцами: пока _pinching, вертикальный скролл заблокирован.
  bool _pinching = false;
  double? _pinchStartSpan;
  double? _pinchStartPxPerHour;

  /// Границы зума «Шкалы»: минимальный часовой шаг вычисляется от высоты
  /// вьюпорта ([_updateZoomBounds], LayoutBuilder), максимальный — константа.
  double _minHourHeight = 50;

  /// Обновляет границы зума: весь активный день бодрствования (16 часов)
  /// должен помещаться в вьюпорт целиком. Вызывается из LayoutBuilder во
  /// время компоновки, поэтому без setState — это кэш вёрстки для пинч-
  /// логики, а не состояние UI.
  void _updateZoomBounds(double viewportHeight) {
    _minHourHeight = (viewportHeight / 16.0).clamp(32.0, 56.0);
    if (_scaleMode == TimelineScaleMode.scaled) {
      _pxPerHour = _pxPerHour.clamp(_minHourHeight, _maxHourHeight);
    }
  }

  /// Пинч-переключение «Сжатый <-> Шкала»: разведение пальцев в сжатом
  /// режиме (scale > 1.25) уходит в «Шкалу», сжатие «Шкалы» до минимума
  /// (hourHeight <= 48) - в «Сжатый».
  bool _switchedFromPinch = false;

  /// Контроллер ленты доменов нижнего дока (автоцентрирование активного).
  final ScrollController _tabBarController = ScrollController();

  /// Смотримый день (personal + group): смена по упору скролла.
  DateTime _viewedDay = DateTime.now();

  /// Pull-to-next-day: индикатор «Потяните для перехода» + прогресс.
  double _pullIndicator = 0;
  int _pullDirection = 0; // Дельта по времени: -1 вчера, +1 завтра.
  int _pullGestureSign = 0; // Жестовый знак упора: +1 палец вниз, -1 вверх.
  bool _daySwitchArmed = false;

  /// Focal-point zoom: якорная точка (время под пальцами) не смещается.
  double? _pinchFocalY;
  double? _pinchStartScrollOffset;

  /// Вертикальные контроллеры канвы: по одному на страницу пейджера
  /// ('personal' и домены) и один на «Неделю». Один контроллер на все
  /// страницы нельзя: при сдвиге канвы посреди свайпа материализованы
  /// сразу две страницы — у контроллера две позиции, и `position`
  /// (assert на single) бросает StateError прямо в обработчиках пинча
  /// и сеттла (в release падает молча — зум и сеттл умирают).
  final Map<String, ScrollController> _verticalControllers = {};

  /// Ключ страницы пейджера, которая видна сейчас: пинч-zoom работает
  /// с контроллером именно её канвы.
  String _activePageKey = 'personal';

  ScrollController _verticalController(String key) =>
      _verticalControllers.putIfAbsent(key, ScrollController.new);

  ScrollController? get _activeVerticalController =>
      _verticalControllers[_activePageKey];

  /// Хранилище нод графа: id -> модель. Наполняется из TimelineBloc
  /// (BlocListener): локальное хранилище Repository — источник истины.
  Map<String, Model> _mockStore = {};

  /// Bloc таймлайна. Живёт в State (не в BlocProvider.create): шторки
  /// открываются через root navigator и мутации зовут его напрямую,
  /// мимо context.read (шторка вне провайдера).
  late final TimelineBloc _bloc;

  @override
  void initState() {
    super.initState();
    _bloc = TimelineBloc(repository: widget.repository)
      ..add(const TimelineInit());
  }

  late final GraphResolver _resolver =
      GraphResolver(<T extends Model>(String id) => _mockStore[id] as T?);

  /// Применить граф из bloc'а: заменить map, сбросить кэши, зависящие от
  /// данных (точки скраббера, free-слоты), перерисовать.
  void _applyGraph(TimelineState state) {
    _mockStore = state.modelsById;
    _weekDotCache.clear();
    _debugLastFreeSlots = const [];
    setState(() {});
  }

  late final PluggableScheduleEngine _engine = PluggableScheduleEngine(
    evaluators: const [
      SleepAndFatigueEvaluator(),
      HungerEvaluator(),
      GeoRouteEvaluator(),
      GroupMoodAggregator(),
    ],
  );

  @override
  void dispose() {
    _bloc.close();
    _pageController.dispose();
    for (final controller in _verticalControllers.values) {
      controller.dispose();
    }
    _tabBarController.dispose();
    _daySlide?.dispose();
    super.dispose();
  }

  DateTime _dayStart() {
    final d = _dayBuildOverride ?? _viewedDay;
    return DateTime(d.year, d.month, d.day);
  }

  /// Override дня при сборке канвы УХОДЯЩЕГО дня во время слайда (фикс 2):
  /// _buildTimeline строится для дня [_slideFromDay] — все внутренние
  /// обращения через [_dayStart] (маппер, resolve-окно) видят его.
  DateTime? _dayBuildOverride;

  ResolvedContext _resolve() {
    return _resolver.resolve(
      mode: _mode,
      focusUserId: widget.repository.me.id,
      domainId: _mode == TimelineMode.domainOverview ? _activeDomainId : null,
      window: TimeRange(
        start: _dayStart().subtract(const Duration(hours: 4)),
        end: _dayStart().add(const Duration(hours: 28)),
      ),
    );
  }

  /// Личный контекст: полный список доменов пользователя, не зависящий от
  /// текущего режима. В domainOverview резолвер отдаёт domainsById только
  /// активного домена — спискам, которые должны показывать ВСЕ домены
  /// (страницы свайпа пейджера, вкладки дока, индекс тапа по вкладке),
  /// нужен личный контекст. Иначе после первого свайпа с «Лично» все
  /// домены, кроме активного, пропадали из пейджера и дока — больше одного
  /// домена на таймлайне было недоступно (F5, #190). В личном режиме
  /// совпадает с [_resolve].
  ResolvedContext _resolvePersonal() {
    return _resolver.resolve(
      mode: TimelineMode.personalFocus,
      focusUserId: widget.repository.me.id,
      window: TimeRange(
        start: _dayStart().subtract(const Duration(hours: 4)),
        end: _dayStart().add(const Duration(hours: 28)),
      ),
    );
  }

  // --- Пинч-zoom с focal point: два пальца меняют hourHeight (50..160),
  // точка времени под пальцами остаётся на месте ---

  void _handlePinchPointerDown(PointerDownEvent event) {
    // ВАЖНО: _pinching НЕ ставится здесь — только со вторым пальцем
    // (_trackPointerDown). Флаг на первом пальце делал _handleDayPull
    // мёртвой (она выходит при _pinching) — упор-смена дня/режима не
    // работала вовсе, а одиночный скролл получал NeverScrollable.
    _canvasBox = null; // новый жест — свежий бокс вьюпорта
    _trackPointerDown(event);
  }

  void _handlePinchPointerMove(PointerMoveEvent event) {
    _trackPointer(event);
  }

  final Map<int, Offset> _activePointers = {};

  void _trackPointerDown(PointerDownEvent event) {
    _activePointers[event.pointer] = event.position;
    if (_activePointers.length == 2) {
      // Второй палец опустился: фиксируем якорь зума.
      _pinching = true;
      final pts = _activePointers.values.toList();
      final box = _canvasGlobalBox();
      if (box == null) return;
      _pinchFocalY = ((pts[0].dy + pts[1].dy) / 2) - box.top;
      _pinchStartSpan = (pts[0] - pts[1]).distance;
      _pinchStartPxPerHour = _pxPerHour;
      final controller = _activeVerticalController;
      _pinchStartScrollOffset =
          controller != null && controller.hasClients ? controller.offset : 0;
    }
  }

  /// Глобальные границы ВЬЮПОРТА скролла канвы (не всего экрана: focalY —
  /// координата от верха вьюпорта, и якорные расчёты складывают её со
  /// scroll offset'ом). Кэш на жест пинча.
  Rect? _canvasBox;

  /// Ключи вьюпортов скролла по страницам пейджера: бокс нужен пинчу
  /// (focalY относительно вьюпорта, а не всего экрана — иначе якорь
  /// смещён на высоту шапки, и пилюля «упрыгивает» из-под пальца).
  final Map<String, GlobalKey> _viewportKeys = {};

  GlobalKey _viewportKey(String pageKey) =>
      _viewportKeys.putIfAbsent(pageKey, GlobalKey.new);

  Rect? _canvasGlobalBox() {
    if (_canvasBox != null) return _canvasBox;
    // Активная страница; фолбэк — недельный вьюпорт (пинч работает и в
    // «Неделе», где страниц пейджера нет), затем любой смонтированный.
    final ctx = _viewportKeys[_activePageKey]?.currentContext ??
        _viewportKeys['week']?.currentContext;
    final box = (ctx ?? _anyViewportContext())?.findRenderObject();
    if (box is! RenderBox) return null;
    return _canvasBox = box.localToGlobal(Offset.zero) & box.size;
  }

  BuildContext? _anyViewportContext() {
    for (final key in _viewportKeys.values) {
      final ctx = key.currentContext;
      if (ctx != null && ctx.mounted) return ctx;
    }
    return null;
  }

  void _trackPointer(PointerMoveEvent event) {
    _activePointers[event.pointer] = event.position;
    if (_activePointers.length < 2) return;
    final pts = _activePointers.values.toList();
    final span = (pts[0] - pts[1]).distance;
    if (span <= 0 || _pinchStartSpan == null || _pinchStartPxPerHour == null) {
      return;
    }
    // Комфортный коэффициент: сырой span даёт слишком резкую тягу.
    // Сначала зона покоя (|raw - 1| <= 0.12 — мелкая дрожь пальцев не
    // дёргает пилюлю), дальше смягчение геометрически (корень 1.6).
    final raw = span / _pinchStartSpan!;
    final softened =
        (raw - 1).abs() <= _pinchRestBand ? 1.0 : 1 + (raw - 1) * _pinchGain;
    _applyPinchScale(softened);
  }

  /// Полоса покоя пинча (доля стартового span) и коэффициент тяги:
  /// зум движется в [_pinchGain] раз медленнее пальцев — комфортная скорость.
  static const double _pinchRestBand = 0.12;
  static const double _pinchGain = 0.7;

  /// Ядро пинч-логики: применяет масштаб [scale] (span/span0) к режиму и зуму.
  ///
  /// Pinch-to-switch: разведение пальцев в «Сжатом» (scale > 1.2) — переход
  /// в «Шкалу» с сохранением якоря (момент под пальцами не уходит); сжатие
  /// «Шкалы» (scale < 0.8 после pinch-перехода либо hourHeight <= min) —
  /// обратно в «Сжатый». Иначе — focal-point zoom.
  @visibleForTesting
  void debugApplyPinchScale(double scale) => _applyPinchScale(scale);

  /// Тестовый вход выделенной нити группового вида: тап по аватару в
  /// шапке в тестах ненадёжен (геометрия шапки поверх канвы).
  @visibleForTesting
  void debugSetSelectedUser(String userId) =>
      setState(() => _selectedUserId = userId);

  /// Тестовый доступ к рассматриваемому дню: регрессия «канва уезжает на
  /// пол-экрана» воспроизводится на дне ≠ сегодня (линия Now не рисуется).
  /// МГНОВЕННО, БЕЗ анимации: тестовый вход ставит день напрямую; активный
  /// слайд дня (если был) завершается сразу.
  @visibleForTesting
  void debugSetViewedDay(DateTime day) {
    _endDaySlide();
    // Живой драг дня тоже мгновенно сбрасывается (тестовый вход).
    _dayDragOffset = 0;
    _dayDragMotion = 0;
    _dayDragNeighborCanvas = null;
    _dayDragNeighborDay = null;
    setState(() => _viewedDay = day);
  }

  /// Тестовые геттеры пинч/упор-логики: зум и режим.
  @visibleForTesting
  double get debugPxPerHour => _pxPerHour;

  /// Рассматриваемый день (для проверки направления упор-смены дня).
  @visibleForTesting
  DateTime get debugViewedDay => _viewedDay;

  /// Зоны коллизий последней сборки личной канвы (зеркало для регресс-теста
  /// инварианта «граница карточек == центр зоны», пункт 1 итерации 4).
  @visibleForTesting
  List<CollisionZone> get debugLastZones => _debugLastZones;
  List<CollisionZone> _debugLastZones = const [];

  /// Финальная раскладка блоков (ключ события → layout с растяжением
  /// пилюль) последней сборки упаковщика Сжатого — зеркало для регресс-
  /// теста prep-коллизии «пилюля B не растягивается в зону».
  @visibleForTesting
  Map<String, TimelineBlockLayout> get debugPillLayouts =>
      _debugLastPillLayouts;
  Map<String, TimelineBlockLayout> _debugLastPillLayouts = const {};

  /// Свободные слоты последней сборки канвы (окна «все свободны» + серые
  /// «Свободно») — зеркало для регресс-теста одинарных общих окон.
  @visibleForTesting
  List<({TimeRange range, bool common})> get debugFreeSlots =>
      _debugLastFreeSlots;
  List<({TimeRange range, bool common})> _debugLastFreeSlots = const [];

  @visibleForTesting
  TimelineScaleMode get debugScaleMode => _scaleMode;

  /// Верхний отступ канвы в контенте скролла (Padding top:8 в _buildTimeline).
  /// Учитывается в якорных расчётах: момент времени [t] лежит в контенте
  /// на y = _canvasTopInset + mapper.yFor(t).
  static const double _canvasTopInset = 8;

  void _applyPinchScale(double scale) {
    // «Сжатый» — фиксированный масштаб по определению: пинч в нём не тянет
    // зум (иначе после возврата из «Шкалы» сжатый день оставался бы
    // растянутым), только переключает режимы: разведение > 1.2 → «Шкала».
    if (_scaleMode == TimelineScaleMode.compressed) {
      if (scale > 1.2) {
        _switchScaleMode(
          TimelineScaleMode.scaled,
          focalY: _pinchFocalY,
          pinchScale: scale,
        );
      }
      return;
    }
    // Pinch-to-switch назад: сжатие от точки pinch-перехода (scale < 0.8)
    // либо упор зума в нижнюю границу — обратно в «Сжатый».
    final newHourHeight = (_pinchStartPxPerHour ?? _pxPerHour) * scale;
    if ((_switchedFromPinch && scale < 0.8) ||
        (newHourHeight <= _minHourHeight && scale < 0.9)) {
      _switchScaleMode(
        TimelineScaleMode.compressed,
        focalY: _pinchFocalY,
        pinchScale: scale,
      );
      return;
    }
    setState(() {
      _pxPerHour = newHourHeight.clamp(_minHourHeight, _maxHourHeight);
      // Focal-point: время под пальцами (anchorMoment) остаётся под пальцами.
      final focalY = _pinchFocalY ?? 0;
      final startOffset = _pinchStartScrollOffset ?? 0;
      // Стартовый масштаб жеста может быть не задан (тест без живого пинча):
      // считаем от текущего зума.
      final startPxPerHour = _pinchStartPxPerHour ?? _pxPerHour;
      final anchorHour =
          (startOffset + focalY - _canvasTopInset) / startPxPerHour;
      final controller = _activeVerticalController;
      if (controller != null && controller.hasClients) {
        controller.jumpTo(
          (_canvasTopInset + anchorHour * newHourHeight - focalY)
              .clamp(0.0, controller.position.maxScrollExtent),
        );
      }
    });
  }

  /// Момент времени, который сейчас виден на [contentY] пикселей от верха
  /// канвы (в текущей раскладке активной страницы).
  DateTime _momentAtContentY(double contentY) =>
      _anchorMapper().timeFor(contentY - _canvasTopInset);

  /// Маппер активной страницы для якорных расчётов пинча/упора: та же
  /// сборка, что в _buildTimeline (личная канва — с упаковкой блоков).
  /// Активная страница может быть групповой (ключ = id домена) — контекст
  /// берётся по ней; упаковка/порог сжатия теперь едины для всех страниц.
  TimelineCoordinateMapper _anchorMapper() {
    final domainId = _activePageKey == 'personal' ? null : _activePageKey;
    final resolved = domainId == null ? _resolve() : _resolveFor(domainId);
    final plan = _engine.evaluateDay(
      day: _dayStart(),
      activeNodes: resolved.schedulables,
      states: resolved.states,
      geoNodes: resolved.geoNodes,
      focusUserId: widget.repository.me.id,
    );
    final dayStart = _dayStart();
    final mapper = _makeMapper(resolved, plan, dayStart, personalCanvas: true);
    return _packPersonalBlocks(resolved, plan, mapper, dayStart).$1;
  }

  /// Ставит момент [moment] на [viewportY] пикселей от верха вьюпорта
  /// (раскладка берётся на момент вызова — вызывать в пост-кадре после
  /// смены режима).
  void _scrollToMoment(DateTime moment, {required double viewportY}) {
    final controller = _activeVerticalController;
    if (controller == null || !controller.hasClients) return;
    final contentY = _canvasTopInset + _anchorMapper().yFor(moment);
    controller.jumpTo(
      (contentY - viewportY).clamp(0.0, controller.position.maxScrollExtent),
    );
  }

  /// Смена режима «Сжатый <-> Шкала» с якорем непрерывности: момент под
  /// [focalY] (пинч) или в центре вьюпорта (упор) фиксируется в ТЕКУЩЕЙ
  /// раскладке и после смены рисуется на том же месте — никакого скачка
  /// пилюли из-под пальца и никакого магнита к Now.
  ///
  /// [pinchScale] задан, когда смена происходит внутри пинч-жеста: жест
  /// продолжается в новом режиме, поэтому стартовые span/масштаб
  /// пересчитываются от точки перехода (иначе следующий шаг пинча считал бы
  /// час от старого зума — второй скачок).
  void _switchScaleMode(
    TimelineScaleMode target, {
    double? focalY,
    double? pinchScale,
  }) {
    if (target == _scaleMode) return;
    final controller = _activeVerticalController;
    final hasClients = controller != null && controller.hasClients;
    final anchorViewportY =
        focalY ?? (hasClients ? controller.position.viewportDimension / 2 : 0);
    final startOffset =
        _pinchStartScrollOffset ?? (hasClients ? controller.offset : 0);
    final anchorMoment = _momentAtContentY(startOffset + anchorViewportY);
    setState(() {
      _scaleMode = target;
      // «Сжатый» — дефолтный зум (фиксированный масштаб), «Шкала» стартует
      // от дефолтного зума: границы зума применит _updateZoomBounds.
      _pxPerHour = _defaultPxPerHour;
      _switchedFromPinch =
          pinchScale != null && target == TimelineScaleMode.scaled;
    });
    if (pinchScale != null && _pinchStartSpan != null) {
      _pinchStartSpan = _pinchStartSpan! * pinchScale;
      _pinchStartPxPerHour = _pxPerHour;
    }
    WidgetsBinding.instance.addPostFrameCallback((_) {
      _scrollToMoment(anchorMoment, viewportY: anchorViewportY);
      // Якорный оффсет — старт для последующего focal-point zoom (если жест
      // ещё жив: pointerUp обнуляет стартовые значения).
      if (_pinchStartSpan != null) {
        final c = _activeVerticalController;
        if (c != null && c.hasClients) _pinchStartScrollOffset = c.offset;
      }
    });
  }

  void _handlePinchPointerUp(PointerEvent event) {
    _activePointers.remove(event.pointer);
    if (_activePointers.length < 2) {
      // ФИКС (item 3, iter. 4): _pinching управляет физикой скролла
      // (NeverScrollable при пинче) — без setState виджет НЕ пересобирается,
      // физика ОСТАВАЛАСЬ NeverScrollable и скролл/упоры были мертвы до
      // ближайшей случайной пересборки («перезапуск»). Пересборка обязательна.
      final wasPinching = _pinching;
      _pinching = false;
      _pinchStartSpan = null;
      _pinchStartPxPerHour = null;
      _pinchFocalY = null;
      _pinchStartScrollOffset = null;
      if (wasPinching) setState(() {});
      if (_activePointers.isEmpty) {
        // Коммит дня СРАЗУ на отпускании пальца (device-фидбек: «сперва
        // упор, потом страничка возвращается на место, и через некоторое
        // время выезжает соседняя»): ScrollEnd приходит только после
        // баллистики/отката пружины (~0.5 c) — слайд стартовал поздно.
        // Порядок ВАЖЕН: _settleDayDrag захватывает scroll-смещение (шов)
        // ДО сеттла контроллеров, который откатит позицию к границе.
        if (_dayDragOffset > 0 || _dayDragMotion != 0) _settleDayDrag();
        // Принудительный снап — ТОЛЬКО после пинча: он обрывал баллистику
        // физик (день, вкладки) посреди жеста. Свайп вкладок с порогом 60px
        // (_TabSnapPhysics) коммитил соседнюю вкладку, а постфрейм-снап
        // возвращал позицию на БЛИЖАЙШУЮ страницу — коммит умирал в тот же
        // кадр, свайп снова требовал пол-экрана (device-фидбек). Обычное
        // отпускание сеттлят сами физики: _TabSnapPhysics тянет к выбранной
        // вкладке, Bouncing откатывает резинку за границами.
        if (wasPinching) _settleOverscrolledControllers();
      }
    }
  }

  /// Пинч переключает физику скроллов на NeverScrollable, пока жест в полёте:  /// если к этому моменту палец уже тащил PageView (сдвиг «Сжатый <-> домены»)
  /// или вертикальный скролл, активность обрывается и позиция может остаться
  /// где угодно — за границей диапазона ИЛИ посреди страницы (контент
  /// уезжает на пол-страницы и не возвращается). Когда оба пальца отпущены:
  /// PageView примагничивается к ближайшей странице, вертикальные скроллы
  /// возвращаются в диапазон.
  ///
  /// _verticalControllers: по контроллеру на страницу — сеттл-им каждую
  /// позицию каждой страницы напрямую (без `position` с его assert'ом
  /// на single, который уронил бы сеттл молча).
  void _settleOverscrolledControllers() {
    // Snap откладываем на пост-кадр: подъём пальца продолжает идти по
    // конвейеру событий (арена завершает драг, баллистика стартует) —
    // мгновенный snap на этом же кадре драг перебивает обратно.
    WidgetsBinding.instance.addPostFrameCallback((_) {
      final page = _pageController;
      if (page.hasClients) {
        for (final pos in page.positions) {
          final viewport = pos.viewportDimension;
          if (viewport <= 0) continue;
          final targetPage = (pos.pixels / viewport)
              .round()
              .clamp(0.0, pos.maxScrollExtent / viewport);
          final target = targetPage * viewport;
          if ((pos.pixels - target).abs() > 0.5) {
            pos.animateTo(
              target,
              duration: const Duration(milliseconds: 200),
              curve: Curves.easeOutCubic,
            );
          }
        }
      }

      for (final controller in _verticalControllers.values) {
        for (final pos in controller.positions) {
          if (pos.pixels < pos.minScrollExtent ||
              pos.pixels > pos.maxScrollExtent) {
            pos.animateTo(
              pos.pixels.clamp(pos.minScrollExtent, pos.maxScrollExtent),
              duration: const Duration(milliseconds: 200),
              curve: Curves.easeOutCubic,
            );
          }
        }
      }
    });
  }

  @override
  Widget build(BuildContext context) {
    // Провайдер внутри View: тесты качают LifeTimelineView напрямую
    // (минуя LifeTimelinePage); сам bloc живёт в State — шторки мутируют
    // его напрямую.
    return BlocProvider<TimelineBloc>.value(
      value: _bloc,
      child: BlocListener<TimelineBloc, TimelineState>(
        listener: (context, state) => _applyGraph(state),
        child: _buildView(context),
      ),
    );
  }

  /// Шапка таймлайна. С шага 32 (каркас) системный «назад», шеврон и упор
  /// от края - «история назад»: шеврон в каркасе живёт на обеих платформах,
  /// активен при наличии куда (в начале истории каркаса «назад» выходит из
  /// приложения - D3), рядом - «вперёд» при непустой ветке (D10). Вне каркаса
  /// (страница под обычным MaterialApp, изолированные тесты) - как раньше:
  /// шеврон только на iOS (на Android системный back есть всегда), обычный
  /// pop страницы.
  PreferredSizeWidget _timelineAppBar(
    BuildContext context,
    TimelinePalette palette,
  ) {
    final nav = Navigator.of(context);
    final appNav = nav is AppNavigatorState ? nav : null;
    if (appNav != null && appNav.historyListenable != null) {
      return _LiveHistoryAppBar(
        builder: (context) => _buildAppBar(context, palette, appNav),
      );
    }
    final isIos = Theme.of(context).platform == TargetPlatform.iOS;
    return _buildAppBar(context, palette, null, legacyIosBack: isIos);
  }

  AppBar _buildAppBar(
    BuildContext context,
    TimelinePalette palette,
    AppNavigatorState? history, {
    bool legacyIosBack = false,
  }) {
    final canBack = history?.canHistoryBack ?? false;
    final canForward = history?.canHistoryForward ?? false;
    final showBack = history != null || legacyIosBack;
    return AppBar(
      backgroundColor: palette.background,
      surfaceTintColor: Colors.transparent,
      scrolledUnderElevation: 0,
      elevation: 0,
      automaticallyImplyLeading: false,
      leadingWidth: showBack ? (canForward ? 96 : 48) : null,
      leading: showBack
          ? Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                if (history != null)
                  IconButton(
                    // История назад; в начале истории - неактивен (выход
                    // из приложения в каркасе делает только системный back).
                    onPressed: canBack ? history.historyBack : null,
                    icon: Icon(
                      Icons.arrow_back_ios_new,
                      size: 20,
                      color: canBack
                          ? palette.textPrimary
                          : palette.textSecondary,
                    ),
                  )
                else
                  IconButton(
                    onPressed: () => Navigator.of(context).maybePop(),
                    icon: Icon(
                      Icons.arrow_back_ios_new,
                      size: 20,
                      color: palette.textPrimary,
                    ),
                  ),
                if (canForward)
                  IconButton(
                    onPressed: history!.historyForward,
                    icon: Icon(
                      Icons.arrow_forward_ios,
                      size: 20,
                      color: palette.textPrimary,
                    ),
                  ),
              ],
            )
          : null,
      title: Text(
        _dayTitle(_viewedDay, isToday: _isToday(_viewedDay)),
        style: TextStyle(
          color: palette.textPrimary,
          fontWeight: FontWeight.w600,
          fontSize: 15,
          fontFeatures: const [FontFeature.tabularFigures()],
        ),
      ),
    );
  }

  bool _isToday(DateTime day) =>
      day.year == DateTime.now().year &&
      day.month == DateTime.now().month &&
      day.day == DateTime.now().day;

  Widget _buildView(BuildContext context) {
    // Граф ещё не приехал из bloc'а (первый кадр): рисуем пустой каркас.
    // _applyGraph перестроит канву, когда bloc отдаст модели.
    if (_mockStore.isEmpty) {
      return Scaffold(
        backgroundColor: TimelinePalette.of(Theme.of(context).brightness)
            .background,
        body: const Center(child: SizedBox.shrink()),
      );
    }
    final resolved = _resolve();
    // Полный список доменов (страницы свайпа пейджера + вкладки дока):
    // источник НЕ зависит от текущего режима — в domainOverview резолвер
    // отдаёт domainsById только активного домена, и после первого свайпа
    // пейджер и док теряли все домены, кроме активного (F5, #190).
    // В личном режиме это тот же resolved (без второго resolve).
    final pageListContext =
        _mode == TimelineMode.personalFocus ? resolved : _resolvePersonal();
    final plan = _engine.evaluateDay(
      day: _dayStart(),
      activeNodes: resolved.schedulables,
      states: resolved.states,
      geoNodes: resolved.geoNodes,
      focusUserId: widget.repository.me.id,
    );
    final l = AppLocalizations.of(context);
    final brightness = Theme.of(context).brightness;
    final palette = TimelinePalette.of(brightness);

    final viewedDay = _viewedDay;

    return Scaffold(
      backgroundColor: palette.background,
      // Верх: дата рассматриваемого дня (Minimal Top Header) + история
      // переходов (шеврон/«вперёд»).
      appBar: _timelineAppBar(context, palette),
      body: _weekMode
          // Недельный вид без дока: нижний системный отступ (бар кнопок
          // Android / home-indicator iOS) резервируем SafeArea — иначе канва
          // лежит под барами (Android 15 edge-to-edge).
          ? SafeArea(
              top: false,
              child: LayoutBuilder(
                builder: (context, constraints) {
                  // Умные границы зума недельного вида (см. дневной вариант).
                  _updateZoomBounds(constraints.maxHeight);
                  return _buildWeekView(resolved, plan, palette, brightness);
                },
              ),
            )
          : Column(
              children: [
                Expanded(
                  child: LayoutBuilder(
                    builder: (context, constraints) {
                      // Умные границы зума «Шкалы»: min часовой шаг = высота
                      // вьюпорта / 16 активных часов бодрствования — весь
                      // активный день помещается без скролла
                      // (clamp 32..56 для крайних экранов).
                      _updateZoomBounds(constraints.maxHeight);
                      final isWide = constraints.maxWidth >= 760;
                      // Страницы свайпа: «Лично» + домены, список — из
                      // pageListContext (см. объявление в _buildView).
                      final domains = _domainsByActivity(pageListContext);
                      final Widget pager;
                      if (domains.isEmpty) {
                        pager = _buildTimeline(
                          resolved,
                          plan,
                          palette,
                          brightness,
                          group: false,
                          viewportH: constraints.maxHeight,
                        );
                      } else {
                        // Listener над PageView: считает активные пальцы и
                        // блокирует горизонтальный свайп пейджера, как только
                        // на экране два пальца (щипок) — иначе щипок
                        // конкурирует со сменой страницы.
                        pager = Listener(
                          onPointerDown: _handlePinchPointerDown,
                          onPointerMove: _handlePinchPointerMove,
                          onPointerUp: _handlePinchPointerUp,
                          onPointerCancel: _handlePinchPointerUp,
                          child: PageView(
                            controller: _pageController,
                            // Два пальца на экране — пейджер мгновенно
                            // заблокирован, работает только пинч.
                            physics: _activePointers.length >= 2
                                ? const NeverScrollableScrollPhysics()
                                : const _TabSnapPhysics(),
                            // Снап к странице делает [_TabSnapPhysics]:
                            // порог 60px (как вертикальный упор), коммит
                            // на отпускании, резинка за границами.
                            pageSnapping: false,
                            onPageChanged: (i) {
                              _onPageChanged(i, domains);
                            },
                            children: [
                              for (final domain in domains)
                                Builder(builder: (context) {
                                  // Личная страница — ВСЕГДА личный контекст:
                                  // mode-coupled resolved в групповом режиме
                                  // содержит обзор активного домена, и её
                                  // канва рисовалась им как личной.
                                  final pageResolved = domain == null
                                      ? pageListContext
                                      : _resolveFor(domain.id);
                                  // Для страницы 0 в личном режиме resolved
                                  // и pageListContext — один инстанс, план
                                  // посчитан выше; для остальных — свой.
                                  final pagePlan =
                                      identical(pageResolved, resolved)
                                          ? plan
                                          : _engine.evaluateDay(
                                              day: _dayStart(),
                                              activeNodes:
                                                  pageResolved.schedulables,
                                              states: pageResolved.states,
                                              geoNodes: pageResolved.geoNodes,
                                              focusUserId:
                                                  widget.repository.me.id,
                                            );
                                  return _buildTimeline(
                                    pageResolved,
                                    pagePlan,
                                    palette,
                                    brightness,
                                    group: domain != null,
                                    pageKey: domain?.id ?? 'personal',
                                    domainId: domain?.id,
                                    viewportH: constraints.maxHeight,
                                  );
                                }),
                            ],
                          ),
                        );
                      }
                      if (isWide) {
                        return Row(
                          crossAxisAlignment: CrossAxisAlignment.stretch,
                          children: [
                            Expanded(flex: 7, child: _LeftPullBack(child: pager)),
                            Container(width: 1, color: palette.border),
                            Expanded(
                              flex: 3,
                              child: _SidePanel(
                                plan: plan,
                                states: resolved.states,
                                usersById: resolved.usersById,
                                palette: palette,
                              ),
                            ),
                          ],
                        );
                      }
                      return _LeftPullBack(child: pager);
                    },
                  ),
                ),
                if (_pullIndicator.abs() >= 8) ...[
                  Padding(
                    padding: const EdgeInsets.only(bottom: 4),
                    child:
                        _buildDayPullHint(palette) ?? const SizedBox.shrink(),
                  ),
                ],
                // Нижний закрепленный док (Thumb Zone): строка 1 — недельный
                // скраббер с микро-точками событий + кнопка недельного вида;
                // строка 2 — лента «Лично» + домены.
                _BottomControlDock(
                  palette: palette,
                  // «Лично» всегда слева (индекс 0), домены по алфавиту —
                  // порядок ленты фиксирован и не зависит от переключений.
                  // Порядок страниц пейджера отдельный: onDomainSelect
                  // маппит вкладку в страницу через _domainsByActivity.
                  domains: pageListContext.domainsById.values.toList()
                    ..sort((a, b) =>
                        a.title.toLowerCase().compareTo(b.title.toLowerCase())),
                  activeDomainId: _mode == TimelineMode.domainOverview
                      ? _activeDomainId
                      : null,
                  mode: _mode,
                  weekMode: _weekMode,
                  viewedDay: viewedDay,
                  personalLabel: l.lifeTimelineModePersonal,
                  eventsForWeek: _weekEventCounts,
                  onDomainSelect: (id) => _animateToDomain(id),
                  onPersonal: () => _animateToPage(0),
                  onWeek: () => setState(() => _weekMode = true),
                  onDayTap: (day) {
                    // Тап по скрабберу/календарю: БЕЗ недельного гарда
                    // _switchDayTo — произвольный день обязан открываться
                    // (лента недель бесконечная). Слайд в сторону тапа.
                    final current = _dayStart();
                    final target = DateTime(day.year, day.month, day.day);
                    if (target == current) return;
                    final motion =
                        target.isAfter(current) ? 1 : -1;
                    setState(() => _viewedDay = target);
                    _startDaySlide(fromDay: current, motion: motion);
                  },
                ),
              ],
            ),
    );
  }

  /// Строка даты «Пн, 30 ноя • Сегодня» (personal + group).
  static String _dayTitle(DateTime day, {required bool isToday}) {
    const weekdays = ['Пн', 'Вт', 'Ср', 'Чт', 'Пт', 'Сб', 'Вс'];
    const months = [
      'янв',
      'фев',
      'мар',
      'апр',
      'мая',
      'июн',
      'июл',
      'авг',
      'сен',
      'окт',
      'ноя',
      'дек',
    ];
    final base =
        '${weekdays[day.weekday - 1]}, ${day.day} ${months[day.month - 1]}';
    return isToday ? '$base • Сегодня' : base;
  }

  /// Количество страниц PageView: «Лично» + домены.
  ///
  /// Домены отранжированы по числу событий (активности); при равной
  /// активности первой идёт более многочисленная группа. Без тай-брейка
  /// порядок при ничьей зависел бы от порядка вставки в me.domainsIds и
  /// me.children и мог отличаться между устройствами.
  List<Domain?> _domainsByActivity(ResolvedContext resolved) {
    // Известная неточность: профили участников и копии «Занят» считаются
    // активностью наравне с событиями. Порядок полностью детерминирован:
    // активность, затем число участников, затем id.
    final domains = resolved.domainsById.values.toList()
      ..sort((a, b) {
        final byActivity = b.children.length.compareTo(a.children.length);
        if (byActivity != 0) return byActivity;
        final bySize =
            b.participantsIds.length.compareTo(a.participantsIds.length);
        return bySize != 0 ? bySize : a.id.compareTo(b.id);
      });

    return [null, ...domains];
  }

  /// Контекст для конкретного домена (страница свайпа «Группа»).
  ResolvedContext _resolveFor(String domainId) {
    return _resolver.resolve(
      mode: TimelineMode.domainOverview,
      focusUserId: widget.repository.me.id,
      domainId: domainId,
      window: TimeRange(
        start: _dayStart().subtract(const Duration(hours: 4)),
        end: _dayStart().add(const Duration(hours: 28)),
      ),
    );
  }

  // --- Честные счётчики событий для микро-точек скраббера ---
  // Точки под днями показывают события ЛЮБОГО дня недели. Считать по
  // снапшоту _resolve() нельзя: он режет окном «день−4ч..+28ч», и для
  // дней вне окна точки пропадали/врали (device-фидбек: «точки то
  // появляются, то пропадают»). Считаем отдельным resolve с НЕДЕЛЬНЫМ
  // окном; кэш по (контекст, начало недели), сбрасывается при мутациях
  // графа (композер, перенос задачи).
  final Map<String, Map<DateTime, int>> _weekDotCache = {};

  /// Счёт событий (Schedulable по timeRange) по каждому из 7 дней недели,
  /// начинающейся с [weekStart], в текущем контексте (режим/домен).
  Map<DateTime, int> _weekEventCounts(DateTime weekStart) {
    final ws =
        DateTime(weekStart.year, weekStart.month, weekStart.day);
    final contextKey = _mode == TimelineMode.domainOverview
        ? (_activeDomainId ?? '')
        : 'personal';
    return _weekDotCache.putIfAbsent('$contextKey|$ws', () {
        final ctx = _resolver.resolve(
        mode: _mode,
        focusUserId: widget.repository.me.id,
        domainId:
            _mode == TimelineMode.domainOverview ? _activeDomainId : null,
        window: TimeRange(start: ws, end: ws.add(const Duration(days: 7))),
      );
      final counts = <DateTime, int>{
        for (var i = 0; i < 7; i++) ws.add(Duration(days: i)): 0,
      };
      for (final ref in ctx.schedulables) {
        final tr = ref.timeRange;
        if (tr == null) continue;
        // Та же семантика [start, end), что у TimeRange.overlaps —
        // точки совпадают с тем, что реально нарисовано на канве дня.
        for (final day in counts.keys) {
          if (tr.overlaps(TimeRange(
              start: day, end: day.add(const Duration(hours: 24))))) {
            counts[day] = counts[day]! + 1;
          }
        }
      }
      return counts;
    });
  }

  /// Честный счёт событий дня (регресс-тест точек скраббера: старый
  /// подсчёт по окну «день−4ч..+28ч» давал 0 для дней вне окна).
  @visibleForTesting
  int debugEventCountForDay(DateTime day) {
    final d = DateTime(day.year, day.month, day.day);
    // Неделя от понедельника всегда содержит [d]; ключи counts —
    // абсолютные даты, поэтому выбор первого дня недели на результат
    // не влияет.
    return _weekEventCounts(weekStartFor(d, DateTime.monday))[d] ?? 0;
  }

  void _animateToPage(int index) {
    if (index == 0) {
      setState(() => _mode = TimelineMode.personalFocus);
    } else {
      setState(() {
        _mode = TimelineMode.domainOverview;
        _selectedUserId = widget.repository.me.id;
      });
    }
    _pageController.jumpToPage(index);
  }

  void _animateToDomain(String domainId) {
    // Индекс — по списку страниц пейджера (личный контекст): в групповом
    // режиме _resolve() отдаёт только активный домен, и индекс цели был -1 —
    // тап по вкладке другого домена не переключал страницу (F5, #190).
    final index = _domainsByActivity(_resolvePersonal())
        .indexWhere((d) => d?.id == domainId);
    setState(() {
      _mode = TimelineMode.domainOverview;
      _activeDomainId = domainId;
      _selectedUserId = widget.repository.me.id;
    });
    if (index > 0) _pageController.jumpToPage(index);
  }

  void _onPageChanged(int index, List<Domain?> domains) {
    // Смена вкладки коммитом свайпа: прерванный жест мог оставить хвост
    // упор-драга дня (оверлей соседней канвы + аккумуляторы) или слайда —
    // они застарелые: оверлей накрывал новую страницу и «глушил» её
    // вертикальные свайпы, страница «шаталась» (device-фидбек A15:
    // несколько горизонтальных свайпов подряд, потом вертикальные
    // не работают). onPageChanged срабатывает на коммите страницы —
    // гарантируем чистое состояние жестов. Дей-драг НЕ седлим (коммит
    // дня при свайпе вкладок и был источником «шатания») — сбрасываем.
    _endDaySlide();
    _dayDragOffset = 0;
    _dayDragMotion = 0;
    _dayDragNeighborCanvas = null;
    _dayDragNeighborDay = null;
    _daySwitchArmed = false;
    _modeSwitchArmed = false;
    _pullAccum = 0;
    _pullIndicator = 0;
    _pullDirection = 0;
    _pullGestureSign = 0;
    _commitPage(index, domains);
  }

  /// Смена состояния по факту коммита страницы (страницы свайпа).
  /// Выделено из [_onPageChanged]: тестам коммит доступен через
  /// [debugCommitPage] — событие onPageChanged из-под тестовых жестов
  /// (TestGesture + флинг) не доезжает, хотя физика пейджера страницу
  /// коммитит (диагностика 28.12: page ≈ 2, dock domains без изменений).
  void _commitPage(int index, List<Domain?> domains) {
    setState(() {
      // Ключ страницы — для контроллера канвы (фокальный зум, сеттл).
      _activePageKey = index == 0
          ? 'personal'
          : (index < domains.length && domains[index] != null
              ? domains[index]!.id
              : 'personal');
      if (index == 0) {
        _mode = TimelineMode.personalFocus;
      } else {
        _mode = TimelineMode.domainOverview;
        final domain = index < domains.length ? domains[index] : null;
        if (domain != null) _activeDomainId = domain.id;
        _selectedUserId = widget.repository.me.id;
      }
    });
  }

  /// Тестовый коммит страницы свайпа: тот же переход состояния, что в
  /// [_onPageChanged], без жестовой части. Индекс — номер страницы
  /// пейджера «Лично + домены» (0 = «Лично»).
  @visibleForTesting
  void debugCommitPage(int index) {
    _commitPage(index, _domainsByActivity(_resolvePersonal()));
  }

  /// Неделя: 7 вертикальных колонок дней в горизонтальном скролле, липкая
  /// ось часов слева, общий вертикальный скролл. Личный режим - компактная
  /// колонка дня (~190px); групповой - пучок нитей участников (12px на день).
  /// Тап по дню открывает этот день, тап по нити - участника.
  Widget _buildWeekView(
    ResolvedContext resolved,
    TimelinePlan plan,
    TimelinePalette palette,
    Brightness brightness,
  ) {
    final now = DateTime.now();
    final today = _dayStart();
    final group = _mode == TimelineMode.domainOverview;
    final participants = group ? _participantsOf(resolved) : const <User>[];

    // Дни недели: от понедельника текущей недели.
    final monday = today.subtract(Duration(days: today.weekday - 1));
    final days = [for (var i = 0; i < 7; i++) monday.add(Duration(days: i))];

    final dayWidth = group
        ? participants.length * TimelineGeometry.trackColumnWidthWeek + 8
        : 190.0;

    final scrollController = _verticalController('week');

    return Column(
      children: [
        Padding(
          padding: const EdgeInsets.fromLTRB(16, 0, 16, 8),
          child: Row(
            children: [
              for (final day in days)
                Expanded(
                  // Тап по метке дня в шапке — выход из «Недели» в «День»
                  // (как тап по колонке на канве).
                  child: GestureDetector(
                    behavior: HitTestBehavior.opaque,
                    onTap: () => setState(() {
                      _viewedDay = day;
                      _weekMode = false;
                    }),
                    child: Text(
                      '${_weekdayShort(day)} ${day.day}',
                      textAlign:
                          day == today ? TextAlign.center : TextAlign.start,
                      style: TextStyle(
                        color: day == today
                            ? palette.textPrimary
                            : palette.textSecondary,
                        fontSize: 11,
                        fontWeight:
                            day == today ? FontWeight.w700 : FontWeight.w500,
                        fontFeatures: const [FontFeature.tabularFigures()],
                      ),
                    ),
                  ),
                ),
            ],
          ),
        ),
        Expanded(
          child: Listener(
            onPointerDown: _handlePinchPointerDown,
            onPointerMove: _handlePinchPointerMove,
            onPointerUp: _handlePinchPointerUp,
            onPointerCancel: _handlePinchPointerUp,
            child: Row(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                // Липкая ось часов слева.
                SizedBox(
                  width: TimelineGeometry.timeAxisWidth,
                  child: CustomPaint(
                    painter: HoursPainter(
                      dayStart: today,
                      pxPerHour: _pxPerHour,
                      lineColor: Colors.transparent,
                      labelColor: palette.textSecondary,
                      showLabels: true,
                    ),
                  ),
                ),
                Expanded(
                  child: SingleChildScrollView(
                    key: _viewportKey('week'),
                    controller: scrollController,
                    physics: _pinching
                        ? const NeverScrollableScrollPhysics()
                        : const ClampingScrollPhysics(),
                    child: SizedBox(
                      height: 24 * _pxPerHour + 40,
                      child: ListView.builder(
                        scrollDirection: Axis.horizontal,
                        itemCount: days.length,
                        itemExtent: dayWidth,
                        itemBuilder: (context, index) {
                          final day = days[index];
                          final dayResolved = day == today
                              ? resolved
                              : _resolveForDay(day, resolved);
                          return GestureDetector(
                            behavior: HitTestBehavior.opaque,
                            onTap: () => setState(() {
                              _viewedDay = day;
                              _weekMode = false;
                            }),
                            child: Padding(
                              padding: const EdgeInsets.only(right: 2),
                              child: CustomPaint(
                                size: Size(dayWidth, 24 * _pxPerHour + 40),
                                painter: WeekDayPainter(
                                  dayStart: day,
                                  pxPerHour: _pxPerHour,
                                  slots: day == today
                                      ? plan.slots
                                      : const [], // (см. _isRealToday ниже)
                                  schedulables: dayResolved.schedulables,
                                  threadWidth: group
                                      ? TimelineGeometry.trackColumnWidthWeek
                                      : null,
                                  participants:
                                      group ? participants : const <User>[],
                                  nowMoment: _isRealToday(day) ? now : null,
                                ),
                              ),
                            ),
                          );
                        },
                      ),
                    ),
                  ),
                ),
              ],
            ),
          ),
        ),
      ],
    );
  }

  /// Контекст для произвольного дня недели (мок-стор один на все дни).
  ResolvedContext _resolveForDay(DateTime day, ResolvedContext base) {
    // Мок-данные живут в одном дне; для других дней отдаём тот же контекст,
    // но с окном этого дня.
    return _resolver.resolve(
      mode: base.mode,
      focusUserId: widget.repository.me.id,
      domainId: _activeDomainId,
      window: TimeRange(
        start: day.subtract(const Duration(hours: 4)),
        end: day.add(const Duration(hours: 28)),
      ),
    );
  }

  /// Реальная сегодняшняя дата (не тот день, что смотрим).
  static bool _isRealToday(DateTime day) {
    final now = DateTime.now();
    return day.year == now.year && day.month == now.month && day.day == now.day;
  }

  static String _weekdayShort(DateTime day) => const [
        'Пн',
        'Вт',
        'Ср',
        'Чт',
        'Пт',
        'Сб',
        'Вс',
      ][day.weekday - 1];

  /// Домен контекста страницы (режим «Группа»): в `resolved` групповой
  /// страницы ровно один домен - тот, чья это страница. Общий
  /// `_activeDomainId` не годится: прежняя страница остаётся смонтированной
  /// при переходе и перестраивается уже с новым активным доменом - по нему
  /// она не находила себя в своём `resolved` и схлопывалась до одной нити
  /// ещё на экране, а её события на глазах маскировались.
  Domain? _pageDomainOf(ResolvedContext resolved) {
    final domainIds = resolved.domainIds;
    return domainIds.length == 1
        ? resolved.domainsById[domainIds.first]
        : resolved.domainsById[_activeDomainId];
  }

  /// Участники домена страницы: я первым, затем участники.
  List<User> _participantsOf(ResolvedContext resolved) {
    final domain = _pageDomainOf(resolved);
    return [
      if (resolved.usersById[widget.repository.me.id] != null)
        resolved.usersById[widget.repository.me.id]!,
      for (final id in domain?.participantsIds ?? const <String>[])
        if (id != widget.repository.me.id && resolved.usersById[id] != null)
          resolved.usersById[id]!,
    ];
  }

  /// Сборка маппера координат: в сжатом режиме длинные интервалы (> 90 мин)
  /// сжимаются до 48px, разворот - по тапу (_expandedSegments).
  TimelineCoordinateMapper _makeMapper(
    ResolvedContext resolved,
    TimelinePlan plan,
    DateTime dayStart, {
    DateTime? from,
    bool personalCanvas = false,
  }) {
    final dayEnd = dayStart.add(const Duration(hours: 24));
    final labels = <String, String>{};
    final sleep = <TimeRange>[];
    final events = <TimeRange>[];
    final free = <TimeRange>[];
    for (final gap in plan.smartGaps) {
      final range = TimeRange(
        start: gap.start.isBefore(dayStart) ? dayStart : gap.start,
        end: gap.end.isAfter(dayEnd) ? dayEnd : gap.end,
      );
      if (gap.duration <= Duration.zero || range.duration <= Duration.zero) {
        continue;
      }
      if (gap.kind == SmartGapKind.sleep) {
        sleep.add(range);
        labels[TimelineCoordinateMapper.keyFor(
            CompressOrigin.sleep, range.start)] = 'Сон';
      } else if (gap.isFree && gap.duration >= const Duration(minutes: 30)) {
        // Free-слоты сжимаются уже с 30 минут (device-фидбек: окно 70 мин
        // «Свободно 1 ч 10 мин» рисовалось в реальном масштабе — вокруг
        // карточки 56px висела пустота в пол-слота; «промежутки между
        // карточками должны подчиняться правилу сжатия»). Порог совпадает
        // с minFree карточек freeTimeIntervals: каждый слот-карточка
        // занимает ровно один сжатый сегмент.
        free.add(range);
        labels[TimelineCoordinateMapper.keyFor(
            CompressOrigin.freeGap, range.start)] = gap.title;
      }
    }
    for (final ref in resolved.schedulables) {
      final tr = ref.timeRange;
      if (tr == null) continue;
      final clipped = TimeRange(
        start: tr.start.isBefore(dayStart) ? dayStart : tr.start,
        end: tr.end.isAfter(dayEnd) ? dayEnd : tr.end,
      );
      if (clipped.duration <= Duration.zero) continue;
      events.add(clipped);
      // Range-ключ КЛИПНУТОГО диапазона: segments строит CompressedSegment
      // по клипнутым range, метка/разворот читаются по тому же ключу.
      // keyFor(start) коллизировал при равных стартах разных событий
      // (Звонок 15:00 / Сведение 15:00 — «Сведение трека» подписывало и
      // звонок).
      labels[TimelineCoordinateMapper.keyForRange(
          CompressOrigin.event, clipped)] = ref.model.title;
    }
    // Порог сжатия: 30 мин ЕДИН для всех страниц (личный Сжатый и групповой;
    // device-фидбек: групповые страницы — те же сегменты, что у личного).
    final compressThreshold =
        personalCanvas && _scaleMode == TimelineScaleMode.compressed
            ? const Duration(minutes: 30)
            : const Duration(minutes: 90);
    return TimelineCoordinateMapper(
      mode: _scaleMode,
      dayStart: from ?? dayStart,
      pxPerHour: _pxPerHour,
      compressThreshold: compressThreshold,
      typed: {
        CompressOrigin.sleep: sleep,
        CompressOrigin.event: events,
        CompressOrigin.freeGap: free,
      },
      labelsByKey: labels,
      expandedKeys: _expandedSegments,
      // Последовательная вёрстка без наложений: зазор 10px между блоками
      // (TimelineBlockMetrics.blockGap), currentY += segmentHeight + gap.
      segmentGap: _scaleMode == TimelineScaleMode.compressed
          ? TimelineBlockMetrics.blockGap
          : 0.0,
    );
  }

  /// Личный режим: последовательная упаковка блоков событий (prep-буфер +
  /// карточка) в сжатом режиме. Сегментная сетка ставит событие на место по
  /// времени, но min-высоты карточек и prep-буферов складываются в «кашу»:
  /// карточка следующего события начинается внутри предыдущего блока.
  /// Упаковка идёт по событиям в порядке времени: каждый блок начинается
  /// строго после нижней границы предыдущего (+ blockGap); prep-буфер
  /// занимает место между карточками. Возвращает прибавку к высоте дня,
  /// если упаковка вытолкнула последний блок за естественную высоту канвы —
  /// её обязан добавить в canvasHeight вызывающий.
  (
    TimelineCoordinateMapper,
    double,
    List<CollisionZone>,
    List<_FreeCardLayout>,
    List<_SleepBlock>
  ) _packPersonalBlocks(
    ResolvedContext resolved,
    TimelinePlan plan,
    TimelineCoordinateMapper mapper,
    DateTime dayStart, {
    // Групповой вид: free-куски ВЫБРАННОГО участника (разрезанные окнами
    // «все свободны») вместо свободных интервалов всего resolved-контекста.
    // Задан — свободные карточки берутся отсюда (с флагом общей карточки).
    List<({TimeRange range, bool common})>? freeSlots,
    // Группы растяжки пилюль: на групповой канве растягиваются только
    // соседние ПО НИТИ события (список на каждого участника); null — одна
    // группа из всех событий (личный режим). Каждый список — события нити
    // в порядке времени.
    List<List<SchedulableRef>>? stretchGroups,
    // Групповой вид: приёмник пер-нитных оверрайдов растяжки пилюль
    // (ключ группы = индекс участника → range-ключ события → раскладка).
    // Растяжка пары живёт ТОЛЬКО на нити этой пары: запись в общую карту
    // раскладок растягивала пилюлю события на ВСЕХ нитях (пара «Личное
    // ∩ Репетиция» Оли накрывала prep-капсулы Димы и Ля — device-фидбек
    // «скрываются prep-пилюли»), т.к. layoutForRange по range-ключу
    // один на все нити. Карточная геометрия (top/height/prep) остаётся
    // общей — растягиваются только пилюли (pillTop/pillBottom).
    Map<int, Map<String, TimelineBlockLayout>>? threadPillOverrides,
  }) {
    if (mapper.mode != TimelineScaleMode.compressed) {
      return (mapper, 0, const [], const [], const []);
    }
    final refs = _visibleDayRefs(resolved)
        .where((r) => r.timeRange != null)
        .toList()
      ..sort((a, b) => a.timeRange!.start.compareTo(b.timeRange!.start));
    final dayEnd = dayStart.add(const Duration(hours: 24));
    // Сон на цепочке упаковки (device-фидбек «карточки накладываются»):
    // карточки сна ниже по дню (подсон 07:30–08:00 после события) стояли
    // на СЕТОЧНЫХ координатах, а соседние карточки — на УПАКОВАННЫХ
    // (курсор), и наезжали друг на друга. Теперь сон — полноправный блок
    // цепочки: сон -> free -> события по времени старта.
    final sleepRanges = [
      for (final gap in plan.smartGaps)
        if (gap.kind == SmartGapKind.sleep)
          TimeRange(
            start: gap.start.isBefore(dayStart) ? dayStart : gap.start,
            end: gap.end.isAfter(dayEnd) ? dayEnd : gap.end,
          ),
    ].where((r) => r.duration > Duration.zero).toList();
    if (refs.isEmpty &&
        (freeSlots == null || freeSlots.isEmpty) &&
        sleepRanges.isEmpty) {
      return (mapper, 0, const [], const [], const []);
    }

    final cardH = TimelineBlockMetrics.minCardHeight;

    // Занятость дня (события + prep + СОН) → свободные интервалы ≥ 30 мин
    // (чистая функция [freeTimeIntervals], теперь и краевые). Сон «держит»
    // своё время: интервалы сна добавлены в busy — free-карточка не рисуется
    // поверх зоны сна (зона сна остаётся сама по себе). Лента упаковки по
    // времени: события + free-карточки, отсортированные по началу. У событий,
    // пересекающихся по времени, свободного времени между ними нет —
    // объединённая занятость это гарантирует.
    final List<({TimeRange range, bool common})> slots;
    if (freeSlots != null) {
      // Групповой вид: общие окна «все свободны» уже вычислены вызывающим
      // (дополнение к объединению занятости всех нитей, без личных кусков).
      slots = freeSlots;
    } else {
      final busy = [
        for (final ref in refs)
          if (ref.occupiedRange.duration > Duration.zero) ref.occupiedRange,
        for (final gap in plan.smartGaps)
          if (gap.kind == SmartGapKind.sleep)
            TimeRange(
              start: gap.start,
              end: gap.end,
            ),
      ];
      slots = [
        for (final free in freeTimeIntervals(busy, dayStart))
          (range: free, common: false),
      ];
    }
    final entries = <({
      TimeRange tr,
      SchedulableRef? ref,
      bool isFree,
      bool isSleep,
      bool common
    })>[
      for (final r in sleepRanges)
        (tr: r, ref: null, isFree: false, isSleep: true, common: false),
      for (final slot in slots)
        (
          tr: slot.range,
          ref: null,
          isFree: true,
          isSleep: false,
          common: slot.common
        ),
      for (final ref in refs)
        (
          tr: ref.timeRange!,
          ref: ref,
          isFree: false,
          isSleep: false,
          common: false
        ),
    ]..sort((a, b) {
        final byStart = a.tr.start.compareTo(b.tr.start);
        if (byStart != 0) return byStart;
        // Стабильный порядок при равных стартах: сон (подсон) раньше free-
        // куска и события — List.sort в Dart не стабилен.
        int rank(e) => e.isSleep ? 0 : (e.isFree ? 1 : 2);
        return rank(a) - rank(b);
      });

    final zones = <CollisionZone>[];
    final overrides = <String, TimelineBlockLayout>{};
    final freeCards = <_FreeCardLayout>[];
    // Упакованные позиции карточек сна: топ/высота для _SleepZoneBlock
    // (та же цепочка курсора, что у free-карточек и событий).
    final sleepBlocks = <({TimeRange range, double top, double height})>[];
    var cursor = -1.0; // нижняя граница предыдущего блока (карточки)
    // Конец предыдущего СОБЫТИЯ по времени: коллизия с ним убирает зазор
    // упаковки — карточки коллайдеров идут ВПЛОТНУЮ («расстояние между
    // карточками при коллизиях слишком большое — должны быть вплотную»).
    // Между двумя коллайдерами free-интервала быть не может (free —
    // дополнение объединённой занятости), поэтому сброс на free-карточке
    // безопасен.
    DateTime? prevEventEnd;
    String? prevEventKey;
    // Групповой вид: события РАЗНЫХ нитей не конфликтуют (зоны и растяжка
    // пилюль уже пер-нитные, карточка видна только у выделенного) — и
    // положение карточек не должно зависеть друг от друга (device-фидбек:
    // «карточки раздвинуты, хотя не конфликтуют; резервировали место чужой
    // невидимой карточки»). Цепочка упаковки — НА НИТЬ: своя курсорная
    // последовательность у каждого участника; сон/free — общие блоки,
    // поднимают курсоры всех нитей. Пилюля в Сжатом = карточке, поэтому
    // пилюли каждой нити едут со своей цепочкой; на одной нити всё как
    // раньше (вплотную при коллизии, растяжка пар, зоны).
    final isGroup = stretchGroups != null;
    final Map<Object, int> chainOfRef = {};
    if (isGroup) {
      for (final (gi, g) in stretchGroups.indexed) {
        for (final r in g) {
          // Общая задача (participantIds) живёт на нескольких нитях:
          // раскладка одна (range-ключ) — берём первую нить.
          chainOfRef.putIfAbsent(r.model.id, () => gi);
        }
      }
    }
    // +1 — solo-цепочка для событий вне нитей (защитный fallback).
    final chainCount = isGroup ? stretchGroups.length + 1 : 0;
    final chainCursors = List<double>.filled(chainCount, -1.0);
    final chainPrevEnds = List<DateTime?>.filled(chainCount, null);
    final chainPrevKeys = List<String?>.filled(chainCount, null);
    // П5+П7: контекст головки последнего упакованного события (любой
    // нити) — единая хронология головок всех нитей (см. ветку событий).
    DateTime? headStart;
    double headY = -1;
    double headCardH = 0;
    DateTime? headEnd;
    TimeRange? headRange;
    String? headKey;
    int? headChain;
    var sharedCursor = -1.0; // общие блоки (сон/free) в групповом
    for (final entry in entries) {
      final tr = entry.tr;
      if (entry.isSleep) {
        // Карточка сна: первая — на своей сеточной позиции (cursor ещё
        // пуст, сетка согласована: сон — первый сегмент дня), следующие —
        // на курсоре. Высота: развёрнутый блок — честный масштаб сетки,
        // свёрнутый — компактные 48px (как рисует _SleepZoneBlock).
        final key =
            TimelineCoordinateMapper.keyFor(CompressOrigin.sleep, tr.start);
        final naturalTop = mapper.yFor(tr.start);
        final base = isGroup ? sharedCursor : cursor;
        final top =
            base >= 0 ? base + TimelineBlockMetrics.blockGap : naturalTop;
        final height = mapper.expandedKeys.contains(key)
            ? mapper.heightForRange(from: tr.start, to: tr.end)
            : TimelineCoordinateMapper.compressedHeightDefault;
        sleepBlocks.add((range: tr, top: top, height: height));
        if (isGroup) {
          sharedCursor = top + height;
          for (var i = 0; i < chainCount; i++) {
            if (chainCursors[i] < top + height) chainCursors[i] = top + height;
            chainPrevEnds[i] = null;
            chainPrevKeys[i] = null;
          }
        } else {
          cursor = top + height;
          prevEventEnd = null;
          prevEventKey = null;
        }
        continue;
      }
      if (entry.isFree) {
        // Free-карточка: та же единая высота, muted, БЕЗ пилюли, не
        // кликается. Последовательная упаковка: после первого блока курсор
        // — единственная истина (max с natural.top подпускал реальный
        // масштаб огрызков busy между сжатыми сегментами — recovery 20 мин
        // оставлял лишние ~10px зазора после карточки; device-фидбек
        // «промежутки между карточками должны подчиняться сжатию»).
        final natural = mapper.yFor(tr.start);
        final base = isGroup ? sharedCursor : cursor;
        final top =
            base >= 0 ? base + TimelineBlockMetrics.blockGap : natural;
        freeCards.add(_FreeCardLayout(
          range: tr,
          top: top,
          height: cardH,
          commonFree: entry.common,
        ));
        if (isGroup) {
          sharedCursor = top + cardH;
          for (var i = 0; i < chainCount; i++) {
            if (chainCursors[i] < top + cardH) chainCursors[i] = top + cardH;
            chainPrevEnds[i] = null;
            chainPrevKeys[i] = null;
          }
        } else {
          cursor = top + cardH;
          prevEventEnd = null;
          prevEventKey = null;
        }
        continue;
      }
      final ref = entry.ref!;
      final hasPrep =
          ref.prepBuffer != null && ref.prepBuffer!.duration > Duration.zero;
      // Range-ключ события (см. keyForRange): равные старты разных событий
      // (Звонок 15:00 / Сведение 15:00) делили keyFor(event, start), одна
      // запись затирала раскладку первого, и карточка рисовалась на месте
      // соседа. Range-ключ уникален — оба блока хранятся, курсор двигается
      // мимо обоих.
      final key =
          TimelineCoordinateMapper.keyForRange(CompressOrigin.event, tr);
      final natural = mapper.layoutForRange(tr);
      final expanded = mapper.expandedKeys.contains(key);
      // П1 (правила раскладки пилюль): минимум карточки — 2 строки.
      // ЕДИНАЯ компакт-высота остаётся: в Сжатом события — сжатые
      // сегменты, и natural.height для ПЕРЕСЕКАЮЩИХСЯ событий (звонок ∩
      // закупка) суммирует куски чужих сегментов (122px мусора) —
      // «время-истинность» несут ПИЛЮЛИ (pillBottom, П3/П6/П7), зоны и
      // головки (П5/П7), а не высота карточки. Развёрнутый блок —
      // честный масштаб.
      final height = expanded ? natural.height : cardH;
      // Цепочка этого события: групповой — нить участника (события вне
      // нитей — solo-цепочка, защитный fallback); личный — единственная.
      // Коллизия/вплотную — только внутри своей цепочки: события разных
      // нитей упаковываются независимо.
      final chain =
          isGroup ? (chainOfRef[ref.model.id] ?? stretchGroups.length) : 0;
      final chainCursor = isGroup ? chainCursors[chain] : cursor;
      final chainPrevEnd = isGroup ? chainPrevEnds[chain] : prevEventEnd;
      final chainPrevKey = isGroup ? chainPrevKeys[chain] : prevEventKey;
      // Верх карточки. Коллайдер с предыдущим событием — ВПЛОТНУЮ к его
      // нижней границе: зазор blockGap разрывал стык, и граница карточек
      // переставала совпадать с центром зоны. Неколлидирующая
      // последовательность — после предыдущего блока с зазором blockGap.
      // Коллизия: пересечение по времени ИЛИ пересечение prep-буфера с
      // предыдущим событием (prep «Дорога в студию» 18:20–19:00 ↔ «Семейный
      // ужин» до 18:45). Маскировать коллизию нельзя (device-фидбек): в
      // Шкале её режет движок, в Сжатом — вплотную упаковка + зона ниже.
      final prepStart =
          hasPrep ? tr.start.subtract(ref.prepBuffer!.duration) : tr.start;
      // Prep-стопка (семантика «А», утверждена рисунком): событие B с
      // prep-буфером, САМО СОБЫТИЕ пересекается с предыдущим. Карточки
      // стопки «серая → prep → красная» идут с обычным зазором blockGap
      // (не вплотную): головка B честна по времени, коллизию показывают
      // пилюли и зоны, а не растяжка карточек.
      final prepStack = hasPrep &&
          chainPrevEnd != null &&
          tr.start.isBefore(chainPrevEnd);
      final collides =
          chainPrevEnd != null && prepStart.isBefore(chainPrevEnd);
      var top = natural.top;
      if (chainCursor >= 0) {
        if (prepStack) {
          // Prep-карточка встраивается в стопку с зазором с обеих сторон.
          top = chainCursor +
              TimelineBlockMetrics.blockGap +
              TimelineBlockMetrics.prepMinHeight +
              TimelineBlockMetrics.blockGap;
        } else {
          // Последовательная упаковка: курсор — истина (см. free-ветку:
          // max с natural.top подпускал real-scale огрызки между сжатыми
          // сегментами — лишний зазор после free-карточки). Коллайдер —
          // вплотную к курсору.
          top =
              collides ? chainCursor : chainCursor + TimelineBlockMetrics.blockGap;
          if (collides && chainPrevKey != null) {
            // Предыдущая карточка убирает нижний container-margin (3px):
            // геометрическая стыковка без этого оставляла визуальную щель
            // (bug «расстояние слишком большое»).
            final prev = overrides[chainPrevKey]!;
            overrides[chainPrevKey] = TimelineBlockLayout(
              top: prev.top,
              height: prev.height,
              prepTop: prev.prepTop,
              prepHeight: prev.prepHeight,
              prepPillTop: prev.prepPillTop,
              prepPillBottom: prev.prepPillBottom,
              pillTop: prev.pillTop,
              pillBottom: prev.pillBottom,
              flushBottom: true,
              pillExtended: prev.pillExtended,
              pillTimeTrue: prev.pillTimeTrue,
            );
          }
        }
      }
      var prepTop = hasPrep
          ? (prepStack && chainCursor >= 0
              // Стопка: prep-карточка ровно через blockGap после серой
              // (top содержит prepMin + blockGap сверху — обратный расчёт
              // дал бы двойной зазор).
              ? chainCursor + TimelineBlockMetrics.blockGap
              : top - TimelineBlockMetrics.prepMinHeight)
          : null;
      if (hasPrep &&
          chainCursor >= 0 &&
          !prepStack &&
          prepTop! < chainCursor) {
        // Prep-буфер не наезжает на предыдущую карточку: пристыковывается
        // к ней (у коллайдера — ровно без зазора: prep — полноправный
        // кусок цепочки, см. инвариант границы ниже).
        prepTop = chainCursor;
        top = prepTop + TimelineBlockMetrics.prepMinHeight;
      }
      // Классическая prep-коллизия (события НЕ пересекаются, prep-буфер
      // заходит в предыдущее событие — «Занят» 17:30–18:45 ∩ «Дорога в
      // студию» 18:20–19:00): стопка КОМПАКТНА (prep-карточка встык после
      // серой, красная — после prep), вся в УПАКОВАННЫХ координатах
      // цепочки — как остальной Сжатый. Четыре транзиента по возрастанию Y:
      // верх серой пилюли (17:30), верх prep-пилюли (18:20), низ серой
      // пилюли (18:45), низ prep-пилюли (19:00) == головка красной == стык
      // с её карточкой; пилюльную геометрию ставит pair-проход ниже.
      // П16 пробовала якорить карточку B на yFor(19:00) (сетка), но при
      // дрейфе цепочки (компактные стопки коллайдеров выше) красная
      // карточка уезжала вниз, оставляя дыру до prep-карточки, а серая
      // пилюля тянулась через всю дыру (device-фидбек: «пилюля семейный
      // ужин так растянулась»). Метки транзиентов ставит колонка по
      // УПАКОВАННЫМ позициям — канва не заявляет сеточных времен здесь.
      double? prepPillTop;
      double? prepPillBottom;
      var prepHeight = hasPrep ? TimelineBlockMetrics.prepMinHeight : null;
      // — П5+П7 (правила раскладки пилюль): единая хронология головок
      // ВСЕХ нитей (фидбек «обед 14:00 и сведение 15:00 — головки на
      // одном уровне», «2 серые пилюли перед репетицией на одном
      // уровне»). Более поздний старт — головка строго ниже; старт
      // внутри предыдущей пилюли — головка пропорционально времени
      // внутри неё (обобщение формулы П18 на все пары нитей); равные
      // старты — головки на одной высоте. Движение только ВНИЗ: зазор в
      // своей цепочке легитимен, вверх — наезд на свою предыдущую
      // карточку.
      if (isGroup) {
        if (headStart != null) {
          final sameStart = !tr.start.isBefore(headStart) &&
              !tr.start.isAfter(headStart);
          if (sameStart) {
            // П5: равные старты — головки на одной высоте (max двух).
            if (top > headY + 0.5) {
              // Предыдущий блок едет вниз: его последователи по своей
              // цепочке ещё не упакованы (entries отсортированы по
              // старту), поэтому достаточно поднять его курсор.
              final prev = overrides[headKey!]!;
              final delta = top - prev.top;
              overrides[headKey] = _shiftLayoutBy(prev, delta);
              final c = headChain!;
              // Сдвиг обязан доехать и до карты нити: thread entry заменяет
              // shared wholesale при merge ({...overrides, ...threadMap}).
              final headPillMap = threadPillOverrides?[c];
              if (headPillMap != null && headPillMap.containsKey(headKey)) {
                headPillMap[headKey] =
                    _shiftLayoutBy(headPillMap[headKey]!, delta);
              }
              if (chainCursors[c] < top + prev.height) {
                chainCursors[c] = top + prev.height;
              }
              if (sharedCursor < top + prev.height) {
                sharedCursor = top + prev.height;
              }
              headY = top;
            } else if (top < headY - 0.5) {
              // Текущий блок едет вниз к головке предыдущего: поднимаем
              // курсор его цепочки, иначе последователи наедут сверху.
              top = headY;
              if (chainCursors[chain] < top + height) {
                chainCursors[chain] = top + height;
              }
              if (sharedCursor < top + height) {
                sharedCursor = top + height;
              }
            }
          } else {
            // П7: старт позже — головка строго ниже предыдущей. Внутри
            // предыдущей пилюли — пропорционально времени, вне — с
            // фиксированным шагом.
            final double minTop;
            if (!tr.start.isAfter(headEnd!)) {
              final frac = tr.start.difference(headStart).inMilliseconds /
                  headRange!.duration.inMilliseconds;
              minTop = headY + headCardH * frac.clamp(0.0, 1.0);
            } else {
              const headStep = 12.0;
              minTop = headY + headStep;
            }
            if (top < minTop) top = minTop;
          }
        }
        headStart = tr.start;
        headY = top;
        headCardH = height;
        headEnd = tr.end;
        headRange = tr;
        headKey = key;
        headChain = chain;
      }
      // Range-ключ уникален (см. выше): прямая запись, каждый блок
      // хранит свою раскладку.
      overrides[key] = TimelineBlockLayout(
        top: top,
        height: height,
        prepTop: prepTop,
        prepHeight: prepHeight,
        prepPillTop: prepPillTop,
        prepPillBottom: prepPillBottom,
      );
      if (isGroup) {
        chainCursors[chain] = top + height;
        chainPrevEnds[chain] = tr.end;
        chainPrevKeys[chain] = key;
        // Событие поднимает и общий курсор: free/сон — ОБЩИЕ блоки (видны
        // всегда, не привязаны к нити) и не имеют права наезжать на
        // карточки ЛЮБОЙ цепочки. Обратное направление (общие блоки
        // clamp-ят все chainCursors) — выше. Без этого late free-карточка
        // (10:00–11:00, 21:30–00:00) вставала на midday-позицию
        // sharedCursor поверх утренних блоков, а колонка меток — с
        // инверсиями («10:00»@58 рядом с «07:30»@48).
        if (top + height > sharedCursor) sharedCursor = top + height;
      } else {
        cursor = top + height;
        prevEventEnd = tr.end;
        prevEventKey = key;
      }
    }
    // — П19 «раздвижка под карточку в 2 строки» (фидбек пользователя,
    // ФИНАЛЬНАЯ семантика; ранняя версия со сжатием карточки отменена):
    // карточка при множественной коллизии НЕ сжимается — остаётся
    // минимальной в 2 строки (56px), а всё, что ВИДИМО ВМЕСТЕ с ней и
    // лежит ниже её головы в зоне наезда, сдвигается вниз на величину
    // наезда (растяжка). Проход стоит ДО pair/tail: пилюли, prep-капсулы
    // и зоны (стопка «А», 24px-линза) считаются уже на раздвинутой
    // геометрии; между транзиентами появляется расстояние на высоту
    // растяжки (принято пользователем). «Видимы вместе» = пересечение
    // «owner ∪ participants» — карточки, не видимые ни при одном
    // выбранном, друг друга не двигают (колонка Димы не ломается о
    // невидимую карточку Оли). Равные головки П5 не двигаются: граница
    // учитывается только СТРОГО ниже верхней границы карточки. Сдвиг
    // поднимает и курсоры цепочек (packedBottom = max(chainCursors)),
    // общие блоки (free-карточки, сон) едут вместе с колонкой.
    if (isGroup) {
      final visByKey = <String, Set<String>>{};
      final chainByKey = <String, int>{};
      final layKeys = <String>[];
      for (final ref in refs) {
        final tr = ref.timeRange!;
        final key =
            TimelineCoordinateMapper.keyForRange(CompressOrigin.event, tr);
        if (!overrides.containsKey(key)) continue;
        // Карточка видна вместе с другой только на нитях, где она
        // нарисована: у назначенной ноды домена это нити участников.
        visByKey[key] = ref.threadUserIds();
        final chain = chainOfRef[ref.model.id];
        if (chain != null) chainByKey[key] = chain;
        layKeys.add(key);
      }
      // Фикпойнт: раздвижка может открыть новый наезд ниже — повторяем
      // (сдвиги только вниз, зазоры растут — сходится; guard от патологий).
      for (var guard = 0; guard < 8; guard++) {
        var moved = false;
        final bounds = <({double top, Set<String> vis})>[
          for (final key in layKeys)
            ...[
              (top: overrides[key]!.top, vis: visByKey[key]!),
              if (overrides[key]!.prepTop != null)
                (top: overrides[key]!.prepTop!, vis: visByKey[key]!),
            ],
        ];
        for (final key in layKeys) {
          final lay = overrides[key]!;
          final cardBottom = lay.top + lay.height;
          double? limit;
          for (final b in bounds) {
            if (b.top <= lay.top + 0.5) continue;
            if (visByKey[key]!.intersection(b.vis).isEmpty) continue;
            if (limit == null || b.top < limit) limit = b.top;
          }
          if (limit == null || cardBottom <= limit + 0.5) continue;
          final stretch = cardBottom - limit;
          final limitV = limit;
          bool shifts(String k) =>
              overrides[k]!.top >= limitV - 0.5 &&
              visByKey[key]!.intersection(visByKey[k]!).isNotEmpty;
          // Старые верхние границы сдвигаемых записей (карточек и prep):
          // карточка, чей низ был впритык к стыку, дорисовывается вниз до
          // нового стыка (device-фидбек: «серая карточка оторвалась от
          // "дорога в студию" — должна заканчиваться на середине зоны
          // коллизии»). Только записи, реально поехавшие вниз.
          final shiftedOldTops = <double>{
            for (final k in layKeys)
              if (shifts(k)) ...[
                overrides[k]!.top,
                if (overrides[k]!.prepTop != null) overrides[k]!.prepTop!,
              ],
            for (final f in freeCards)
              if (f.top >= limitV - 0.5) f.top,
          };
          for (final k in layKeys) {
            if (!shifts(k)) continue;
            overrides[k] = _shiftLayoutBy(overrides[k]!, stretch);
            // Карточная геометрия ОБЩАЯ (П17): записи нитей едут вместе —
            // head-проход писал туда полные копии.
            final threadMaps = threadPillOverrides;
            if (threadMaps != null) {
              for (final pillMap in threadMaps.values) {
                if (pillMap.containsKey(k)) {
                  pillMap[k] = _shiftLayoutBy(pillMap[k]!, stretch);
                }
              }
            }
            final chain = chainByKey[k];
            if (chain != null && chainCursors[chain] < overrides[k]!.bottom) {
              chainCursors[chain] = overrides[k]!.bottom;
            }
            if (overrides[k]!.bottom > sharedCursor) {
              sharedCursor = overrides[k]!.bottom;
            }
          }
          // Дорисовка карточки НАД стыком: низ был впритык к старому
          // limit — теперь тянется до нового стыка (= середина зоны
          // коллизии, верх prep-карточки). Пилюля не трогается (время-
          // истинная/стопка «А» уже стоят, pair/tail посчитают их ниже).
          for (final k in layKeys) {
            if (shifts(k)) continue;
            final other = overrides[k]!;
            final bottom = other.top + other.height;
            if (!shiftedOldTops
                .any((t) => (t - bottom).abs() <= 0.5)) {
              continue;
            }
            final newBottom = bottom + stretch;
            overrides[k] = _withCardHeight(other, other.height + stretch,
                flushBottom: true);
            final threadMaps = threadPillOverrides;
            if (threadMaps != null) {
              for (final pillMap in threadMaps.values) {
                final tl = pillMap[k];
                if (tl != null) {
                  pillMap[k] = _withCardHeight(tl, tl.height + stretch,
                      flushBottom: true);
                }
              }
            }
            final chain = chainByKey[k];
            if (chain != null && chainCursors[chain] < newBottom) {
              chainCursors[chain] = newBottom;
            }
            if (newBottom > sharedCursor) {
              sharedCursor = newBottom;
            }
          }
          for (var i = 0; i < freeCards.length; i++) {
            final f = freeCards[i];
            if (f.top >= limitV - 0.5) {
              freeCards[i] = _FreeCardLayout(
                range: f.range,
                top: f.top + stretch,
                height: f.height,
                commonFree: f.commonFree,
              );
            }
          }
          for (var i = 0; i < sleepBlocks.length; i++) {
            final s = sleepBlocks[i];
            if (s.top >= limitV - 0.5) {
              sleepBlocks[i] = (
                range: s.range,
                top: s.top + stretch,
                height: s.height,
              );
            }
          }
          moved = true;
        }
        if (!moved) break;
      }
    }
    // Рост пилюль смежных коллайдеров (семантика коллизий): карточки не
    // наезжают, но пилюли соседних по раскладке событий, пересекающихся по
    // времени, растягиваются навстречу друг другу вокруг середины зазора —
    // пересечение пилюль показывает коллизию (зоны красит _buildTimeline).
    // Групповой день без событий (только free-куски): пилюли не растягиваются.
    //
    // Группы растяжки ([stretchGroups]): на групповой канве пилюля живёт на
    // НИТИ участника, и растягиваться могут только пилюли СОСЕДНИЕ ПО НИТИ —
    // пары сквозь участников (обед Оли ↔ звонок Димы) ломали структуру
    // своих коллизий: пилюли съезжали навстречу на нити, где их карточек
    // и зон нет («пилюли разъединились, карточки расползлись»). Группа на
    // участника = события его нити в порядке времени; null — одна группа
    // из всех событий (личный режим, прежнее поведение). Списки по ВСЕМ
    // участникам — геометрия НЕ зависит от выделенной нити (гоч §8).
    // Каждый список сортируется по времени: участники приходят в порядке
    // schedulables, «соседние по списку» ≠ «соседние по времени» — без
    // сортировки зонами становились пары ужин↔обед и репетиция↔утро.
    final groups = [
      for (final g in stretchGroups ?? [refs])
        [...g]
          ..sort((a, b) => a.timeRange!.start.compareTo(b.timeRange!.start)),
    ];
    for (final (gi, group) in groups.indexed) {
      if (group.isEmpty) continue;
      // Пил target: в групповом режиме растяжка пишется в карту СВОЕЙ
      // нити (см. threadPillOverrides); чтение — тоже из неё, чтобы
      // цепочка пар одной нити (A-B, B-C) видела растяжку предыдущей
      // пары. В личном режиме это прежняя общая карта.
      final Map<String, TimelineBlockLayout> pillTarget;
      if (threadPillOverrides != null) {
        pillTarget = threadPillOverrides.putIfAbsent(gi, () => {});
      } else {
        pillTarget = overrides;
      }
      var prevRef = group.first;
      for (var i = 1; i < group.length; i++) {
        final ref = group[i];
        final a = prevRef.timeRange!;
        final b = ref.timeRange!;
        // Зона коллизии и для prep-пересечения (b.start может быть ПОСЛЕ
        // a.end, но prep-буфер B заходит в A — маскировать нельзя).
        final bPrep = ref.prepBuffer;
        final bPrepStart = bPrep != null && bPrep.duration > Duration.zero
            ? b.start.subtract(bPrep.duration)
            : b.start;
        final aKey =
            TimelineCoordinateMapper.keyForRange(CompressOrigin.event, a);
        final bKey =
            TimelineCoordinateMapper.keyForRange(CompressOrigin.event, b);
        final aLayout = pillTarget[aKey] ?? overrides[aKey]!;
        final bLayout = pillTarget[bKey] ?? overrides[bKey]!;
        final pairColor = collisionZoneColor([
          _nodeColor(prevRef, resolved),
          _nodeColor(ref, resolved),
        ]);
        if (bPrep != null &&
            bPrep.duration > Duration.zero &&
            b.start.isBefore(a.end)) {
          // Prep-стопка: САМО СОБЫТИЕ B пересекается с A (не только его
          // prep-буфер). Семантика «А» (утверждена рисунком): головка B
          // честна по времени — НЕ тянется вверх (растяжка накрывала
          // prep-пилюлю «Дорога в студию»), пилюля A продолжается вниз
          // ВНУТРЬ пилюли B на 24px — линза пересечения серой и красной
          // капсул выглядит как стандартная одинарная коллизия («!» в
          // центре). Prep-пилюля B красится целиком: зона = её спан, а
          // пересечение серой и prep-капсул — сама prep-капсула (PathOps
          // в пейнтере даёт ровно её, «!» по центру). Пилюльная растяжка
          // A пишется в ОБЩУЮ карту: колонка меток (общая для всех нитей)
          // ставит «конец серой» на низ расширенной пилюли; карточная
          // геометрия (top/height/prep) не трогается.
          const stackOverlap = 12.0;
          overrides[aKey] = TimelineBlockLayout(
            top: aLayout.top,
            height: aLayout.height,
            prepTop: aLayout.prepTop,
            prepHeight: aLayout.prepHeight,
            prepPillTop: aLayout.prepPillTop,
            prepPillBottom: aLayout.prepPillBottom,
            pillTop: aLayout.pillTop,
            pillBottom: bLayout.pillTopY + 2 * stackOverlap,
            pillExtended: true,
            pillTimeTrue: aLayout.pillTimeTrue,
          );
          // Линза [головка B, головка B + 24], ширина пилюли.
          zones.add(CollisionZone(
            top: bLayout.pillTopY,
            bottom: bLayout.pillTopY + 2 * stackOverlap,
            width: TimelineGeometry.pillWidth,
            color: pairColor,
            pillKeys: [aKey, bKey],
          ));
          // Prep-пилюля целиком (ширина prep-капсулы).
          final pTop = bLayout.prepTop;
          final pH = bLayout.prepHeight;
          if (pTop != null && pH != null) {
            zones.add(CollisionZone(
              top: pTop,
              bottom: pTop + pH,
              width: TimelineGeometry.prepPillWidth,
              color: pairColor,
              pillKeys: [aKey, bKey],
            ));
          }
        } else if (b.start.isBefore(a.end) || bPrepStart.isBefore(a.end)) {
          final prepCollision = !b.start.isBefore(a.end);
          if (prepCollision) {
            // Классическая prep-коллизия (события не пересекаются, prep B
            // заходит в A): пилюли В УПАКОВАННЫХ координатах канвы, зона
            // СИММЕТРИЧНА вокруг стыка карточек S (низ серой == верх
            // prep-карточки, инвариант «граница == центр зоны» держится и
            // здесь): линза = [S−12 .. S+12] — честное пересечение
            // нарисованных капсул (серая до S+12, prep-пилюля с S−12).
            // Prep-карточка == середина зоны (правило П16), видимый хвост
            // prep-пилюли ниже зоны = prepMin−12 ≈ 26px — размером с саму
            // зону (device-фидбек «prep пилюля стала слишком короткой, хвост
            // едва виден»). Прежняя привязка к СЕТКЕ (yFor) и вариант
            // «зона = [S .. S+24]» давали хвост 14px и дыру при дрейфе
            // цепочки. Транзиенты монотонны: головка серой (17:30) → верх
            // линзы (18:20) → стык (центр «!») → низ линзы (18:45) →
            // головка красной (19:00).
            final styk = bLayout.prepTop;
            if (styk != null) {
              const zoneHalf = 12.0;
              final zoneTop = styk - zoneHalf;
              final zoneBottom = styk + zoneHalf;
              final grayPillBottom = math.max(
                zoneBottom,
                aLayout.top + aLayout.height,
              );
              final aNew = TimelineBlockLayout(
                top: aLayout.top,
                height: aLayout.height,
                prepTop: aLayout.prepTop,
                prepHeight: aLayout.prepHeight,
                pillTop: aLayout.pillTop,
                pillBottom: grayPillBottom,
                pillTimeTrue: true,
              );
              final bNew = TimelineBlockLayout(
                top: bLayout.top,
                height: bLayout.height,
                prepTop: bLayout.prepTop,
                prepHeight: bLayout.prepHeight,
                prepPillTop: zoneTop,
                prepPillBottom: bLayout.pillTopY,
                pillTop: bLayout.pillTop,
                pillBottom: bLayout.pillBottom,
              );
              overrides[aKey] = aNew;
              overrides[bKey] = bNew;
              if (!identical(pillTarget, overrides)) {
                // Чтение пар в цепочке — из карты своей нити: последующие
                // пары (B-C) обязаны видеть время-истинную геометрию.
                pillTarget[aKey] = aNew;
                pillTarget[bKey] = bNew;
              }
              zones.add(CollisionZone(
                top: zoneTop,
                bottom: zoneBottom,
                width: TimelineGeometry.prepPillWidth,
                color: pairColor,
                pillKeys: [aKey, bKey],
                // Зона — честное пересечение НАРИСОВАННЫХ капсул (PathOps
                // пейнтера даёт ровно её); центр == стыку карточек.
                timeTrue: true,
              ));
            }
          } else {
            // bc — СЕРЕДИНА ВИЗУАЛЬНОЙ границы между блоками A и B: у B блоком
            // считается и prep-карточка (она часть блока, гоч «prep-карточка —
            // полноправный кусок цепочки»). Инвариант: граница карточек ==
            // центр зоны пересечения — иначе зона съезжает с границы (баг
            // «граница не по центру зоны» у событий с prep-буфером).
            final bBlockTop = bLayout.prepTop ?? bLayout.top;
            final bc = (aLayout.bottom + bBlockTop) / 2;
            const overlap = 12.0;
            pillTarget[aKey] = TimelineBlockLayout(
              top: aLayout.top,
              height: aLayout.height,
              prepTop: aLayout.prepTop,
              prepHeight: aLayout.prepHeight,
              pillTop: aLayout.pillTop,
              pillBottom: bc + overlap,
            );
            pillTarget[bKey] = TimelineBlockLayout(
              top: bLayout.top,
              height: bLayout.height,
              prepTop: bLayout.prepTop,
              prepHeight: bLayout.prepHeight,
              // Головка с иконкой B спускается в свою карточку ниже зоны —
              // только при ПЕРЕСЕЧЕНИИ СОБЫТИЙ. При prep-коллизии (события не
              // пересекаются, prep B заходит в A) растягивать пилюлю B вверх
              // НЕЛЬЗЯ: она накрывала prep-пилюлю «Дорога в студию», и
              // коллизия выглядела как «Репетиция ∩ Ужин» (device-фидбек).
              // В prep-случае встречаются пилюля A и prep-пилюля B: пилюля A
              // растянута вниз до bc+overlap, prep-пилюля B начинается ровно
              // на границе (prepTop == cursor == bc) и уходит ниже зоны.
              pillTop: b.start.isBefore(a.end) ? bc - overlap : bLayout.pillTop,
              pillBottom: bLayout.pillBottom,
            );
            // Зона пересечения растянутых пилюль: ровно [bc-overlap, bc+overlap] —
            // пилюля A растянута до bc+overlap, B до bc-overlap, поэтому зона
            // СИММЕТРИЧНА вокруг точки встречи и её центр == границе карточек
            // (item 1, iter. 4: инвариант cardBoundary == collisionZoneCenter,
            // как в Шкале; прежний кламп к aPillTop/bPillBottom уезжал центром
            // зоны от границы на коротких карточках).
            final zoneTop = bc - overlap;
            final zoneBottom = bc + overlap;
            if (zoneBottom > zoneTop) {
              zones.add(CollisionZone(
                top: zoneTop,
                bottom: zoneBottom,
                width: TimelineGeometry.pillWidth,
                color: pairColor,
                pillKeys: [aKey, bKey],
              ));
            }
          }
        }
        prevRef = ref;
      }
    }
    // Прибавка к высоте дня: упаковка сдвинула блоки ниже естественной
    // сетки — последняя карточка не должна вылезать за канву. Групповой:
    // максимум пер-нитных курсоров (цепочки независимы).
    // — П3+П6+П7 (финальный проход, после pair-прохода растяжек): низы
    // пилюль — хронологичны по времени конца, в УПАКОВАННЫХ координатах.
    // Пилюля выступает ниже компактной карточки до упорядоченного хвоста
    // (фидбек «сведение 16:30 не должно заканчиваться выше звонка
    // 16:20»); более поздний конец — низ строго ниже; равные концы — на
    // одной высоте (max группы). Растяжки коллизий (pillExtended/
    // pillBottom из pair-прохода) не ужимаются: берём max. Карточки не
    // двигаются.
    if (isGroup) {
      final tailEntries = <({TimeRange tr, String key, int chain})>[];
      for (final ref in refs) {
        final tr = ref.timeRange!;
        final key =
            TimelineCoordinateMapper.keyForRange(CompressOrigin.event, tr);
        if (!overrides.containsKey(key)) continue;
        tailEntries.add((
          tr: tr,
          key: key,
          chain: chainOfRef[ref.model.id] ?? stretchGroups.length,
        ));
      }
      tailEntries.sort((a, b) => a.tr.end.compareTo(b.tr.end));
      // Равные концы — одна группа: сначала собираем максимум по группе.
      // ВАЖНО: только УПАКОВАННЫЕ координаты (низ карточки), НЕ сетка
      // mapper.yFor(конец) — в Сжатом yFor для поглощённого/пересекающегося
      // события (равные старты) выдаёт позицию ЧУЖОГО блока (урок 30б:
      // сеточные пилюли при дрейфе цепочек тянутся на чужие высоты).
      // В Шкале низ карточки и так время-истинен (= yFor конца).
      final groupMax = <DateTime, double>{};
      for (final e in tailEntries) {
        final lay = overrides[e.key]!;
        final natural = lay.bottom;
        final prev = groupMax[e.tr.end];
        groupMax[e.tr.end] = prev == null ? natural : math.max(prev, natural);
      }
      var lastEnd = DateTime.now();
      var lastBottom = -1.0;
      for (final e in tailEntries) {
        final equal = !e.tr.end.isAfter(lastEnd) && !e.tr.end.isBefore(lastEnd);
        final lay = overrides[e.key]!;
        var target = math.max(lay.pillBottomY, groupMax[e.tr.end]!);
        if (!equal && lastBottom >= 0 && target < lastBottom + 12.0) {
          target = lastBottom + 12.0;
        }
        if (target > lay.pillBottomY + 0.5) {
          final updated = _withPillBottom(lay, target);
          overrides[e.key] = updated;
          final pillMap = threadPillOverrides?[e.chain];
          if (pillMap != null && pillMap.containsKey(e.key)) {
            pillMap[e.key] = _withPillBottom(pillMap[e.key]!, target);
          }
        }
        lastEnd = e.tr.end;
        lastBottom = math.max(lastBottom, target);
      }
    }
    _debugLastPillLayouts = overrides;
    final naturalBottom = mapper.heightForRange();
    // Низы пилюль с время-истинными хвостами (правила П3/П6/П7) выступают
    // ниже карточек — высота дня должна вместить и их.
    var packedBottom =
        isGroup ? chainCursors.fold<double>(-1.0, math.max) : cursor;
    if (isGroup) {
      for (final l in overrides.values) {
        if (l.pillBottomY > packedBottom) packedBottom = l.pillBottomY;
      }
      for (final map
          in threadPillOverrides?.values ?? const <Map<String, TimelineBlockLayout>>[]) {
        for (final l in map.values) {
          if (l.pillBottomY > packedBottom) packedBottom = l.pillBottomY;
        }
      }
    }
    final extra = (packedBottom - naturalBottom).clamp(0.0, double.infinity);
    // Маппер с переопределениями: переиспользуем базовый, дописав overrides
    // (layoutForRange проверяет их первыми).
    return (
      mapper.withLayoutOverrides(overrides),
      extra,
      zones,
      freeCards,
      sleepBlocks,
    );
  }

  /// Сдвиг раскладки блока вниз на [delta] (выравнивание головок равных
  /// стартов, правила П5/П7): все Y-поля едут вместе, флаги сохраняются.
  TimelineBlockLayout _shiftLayoutBy(TimelineBlockLayout src, double delta) =>
      TimelineBlockLayout(
        top: src.top + delta,
        height: src.height,
        prepTop: src.prepTop == null ? null : src.prepTop! + delta,
        prepHeight: src.prepHeight,
        prepPillTop: src.prepPillTop == null ? null : src.prepPillTop! + delta,
        prepPillBottom:
            src.prepPillBottom == null ? null : src.prepPillBottom! + delta,
        pillTop: src.pillTop == null ? null : src.pillTop! + delta,
        pillBottom: src.pillBottom == null ? null : src.pillBottom! + delta,
        flushBottom: src.flushBottom,
        pillExtended: src.pillExtended,
        pillTimeTrue: src.pillTimeTrue,
      );

  /// Время-истинный низ пилюли без движения карточки (правило П3/П6:
  /// низы пилюль упорядочены по времени конца, карточка компактна).
  TimelineBlockLayout _withPillBottom(TimelineBlockLayout src, double bottom) =>
      TimelineBlockLayout(
        top: src.top,
        height: src.height,
        prepTop: src.prepTop,
        prepHeight: src.prepHeight,
        prepPillTop: src.prepPillTop,
        prepPillBottom: src.prepPillBottom,
        pillTop: src.pillTop,
        pillBottom: bottom,
        flushBottom: src.flushBottom,
        pillExtended: src.pillExtended,
        pillTimeTrue: true,
      );

  /// Карточка с дорисованной вниз высотой (П19: карточка над стыком
  /// тянется до нового стыка — середины зоны коллизии). Все пилюльные
  /// и prep-поля не трогаются: pair/tail считают их на новой геометрии.
  /// [flushBottom]: дорисованная карточка стоит ВПРИТЫК к prep-карточке —
  /// нижний container-margin 3px убирается (иначе визуальная щель —
  /// тот самый дефект «оторвалась»).
  TimelineBlockLayout _withCardHeight(
    TimelineBlockLayout src,
    double height, {
    bool? flushBottom,
  }) =>
      TimelineBlockLayout(
        top: src.top,
        height: height,
        prepTop: src.prepTop,
        prepHeight: src.prepHeight,
        prepPillTop: src.prepPillTop,
        prepPillBottom: src.prepPillBottom,
        pillTop: src.pillTop,
        pillBottom: src.pillBottom,
        flushBottom: flushBottom ?? src.flushBottom,
        pillExtended: src.pillExtended,
        pillTimeTrue: src.pillTimeTrue,
      );

  /// Моменты границ блоков для транзиентных меток в сжатом режиме:  /// начало/конец сжатых интервалов (сон, события > 90 мин, окна).
  /// Порог совпадает с compressThreshold маппера: личный Сжатый — 30 мин,
  /// групповой — 90.
  List<DateTime> _boundaryMoments(ResolvedContext resolved, TimelinePlan plan,
      {bool personalCanvas = false}) {
    if (_scaleMode != TimelineScaleMode.compressed) return const [];
    final threshold = personalCanvas
        ? const Duration(minutes: 30)
        : const Duration(minutes: 90);
    final dayStart = _dayStart();
    final dayEnd = dayStart.add(const Duration(hours: 24));
    final moments = <DateTime>{};
    void addRange(TimeRange range) {
      if (range.duration <= threshold) return;
      if (range.end.isBefore(dayStart) || range.start.isAfter(dayEnd)) return;
      moments.add(range.start.isBefore(dayStart) ? dayStart : range.start);
      moments.add(range.end.isAfter(dayEnd) ? dayEnd : range.end);
    }

    for (final gap in plan.smartGaps) {
      if (gap.kind == SmartGapKind.sleep ||
          (gap.isFree && gap.duration >= const Duration(minutes: 30))) {
        final clipped = TimeRange(
          start: gap.start.isBefore(dayStart) ? dayStart : gap.start,
          end: gap.end.isAfter(dayEnd) ? dayEnd : gap.end,
        );
        addRange(clipped);
      }
    }
    for (final ref in resolved.schedulables) {
      final tr = ref.timeRange;
      if (tr != null) addRange(tr);
    }
    final list = moments.toList()..sort();
    return list;
  }

  Widget _buildTimeline(
    ResolvedContext resolved,
    TimelinePlan plan,
    TimelinePalette palette,
    Brightness brightness, {
    required bool group,
    String pageKey = 'personal',
    bool contentFromEnd = false,
    double viewportH = 0,
    // Групповая страница: id домена (null — личная). Нужен соседней канве
    // бесшовного листа и канве слайда: они строят контекст ЭТОЙ страницы.
    String? domainId,
  }) {
    final now = DateTime.now();
    final dayStart = _dayStart();
    // Порог сжатия 30 мин ЕДИН для всех страниц (device-фидбек: групповые
    // страницы — те же пилюли/карточки, что у личного режима; прежний
    // групповой порог 90 давал другие сегменты и расхождение с личным).
    final mapper = _makeMapper(resolved, plan, dayStart, personalCanvas: true);
    // Раскладка карточек поверх маппера:
    // - «Сжатый» (личный): последовательная упаковка (prep+карточка строго
    //   друг за другом, без наложений) — ручные раскладки блока, их берут и
    //   карточка, и пейнтер капсул через layoutForRange;
    // - «Шкала» (личный): движок коллизий — карточки режутся границами по
    //   центру пересечения пилюль, пилюли остаются время-истинными, зоны
    //   пересечения рисуются контрастным цветом.
    List<CollisionZone> collisionZones = const [];
    List<_FreeCardLayout> freeCards = const [];
    var gaps = plan.smartGaps
        .where((g) => g.isFree && g.duration >= const Duration(minutes: 45))
        .toList();
    var packedMapper = mapper;
    // Пер-нитные мапперы растяжки пилюль (group, Сжатый): null = общий.
    var threadMappers = <TimelineCoordinateMapper?>[];
    var packExtra = 0.0;
    // Данные нитей групповой страницы: занятость участников нужна ДО
    // раскладки — свободные интервалы ВЫБРАННОГО и окна «все свободны»
    // задают его free-карточки (те же слоты, что у личного режима).
    _GroupThreadsData? threads;
    if (group) {
      threads = _collectGroupThreads(resolved);
    }
    // Свободные интервалы — карточками в ОБОИХ режимах (баг «слоты-облака»):
    // в Сжатом — через упаковку, в Шкале — время-истинные позиции.
    // Личный: события + prep + СОН контекста.
    final List<({TimeRange range, bool common})> freeSlots;
    final dayEnd = dayStart.add(const Duration(hours: 24));
    if (group) {
      // Зоны «все свободны» — ОДИНАРНЫЕ карточки с суммарным промежутком,
      // свободным от пилюль и карточек ВСЕХ нитей вместе (device-фидбек:
      // план-гэпы meal/rest дробили одно окно на пары «13:00–14:00 +
      // 14:00–17:30»). Занятость = busyByUser (occupiedRange с prep/
      // recovery + сон) — ровно то, что рисуют пилюли и карточки.
      // ТОЛЬКО общие окна: объединение занятости не зависит от выделенной
      // нити (гоч §8 «геометрия не зависит от выделения») — серые личные
      // куски (свободен выбранному, занят кто-то) в цепь не попадают:
      // они лежат внутри чужих busy-сегментов и карточкой там неоткуда
      // встать без наезда.
      final unionBusy = <TimeRange>[
        for (final list in threads!.busyByUser.values) ...list,
      ];
      freeSlots = [
        for (final r in freeTimeIntervals(unionBusy, dayStart))
          (range: r, common: true),
      ];
      _debugLastFreeSlots = freeSlots;
    } else {
      final freeBusy = [
        for (final ref in _visibleDayRefs(resolved))
          if (ref.timeRange != null) ref.occupiedRange,
        for (final gap in plan.smartGaps)
          if (gap.kind == SmartGapKind.sleep)
            TimeRange(
              start: gap.start.isBefore(dayStart) ? dayStart : gap.start,
              end: gap.end.isAfter(dayEnd) ? dayEnd : gap.end,
            ),
      ];
      freeSlots = [
        for (final free in freeTimeIntervals(freeBusy, dayStart))
          (range: free, common: false),
      ];
    }
    List<_SleepBlock> packedSleepBlocks = const [];
    // Пер-нитные растяжки пилюль (group): индекс участника → его оверрайды.
    final threadPillMaps = <int, Map<String, TimelineBlockLayout>>{};
    if (_scaleMode == TimelineScaleMode.compressed) {
      (packedMapper, packExtra, collisionZones, freeCards, packedSleepBlocks) =
          _packPersonalBlocks(resolved, plan, mapper, dayStart,
              freeSlots: freeSlots,
              // Растяжка пилюль — только СОСЕДНИЕ ПО НИТИ события (корень
              // B фидбека «групповой вид = личный»): пары сквозь участников
              // съезжали навстречу на нити без своих зон. Группа на КАЖДОГО
              // участника — геометрия не зависит от выделенной нити (гоч §8).
              stretchGroups: group
                  ? [
                      for (final user in threads!.participants)
                        [
                          for (final ref in _visibleDayRefs(resolved))
                            if (_nodeOnThread(ref, user.id)) ref
                        ]
                    ]
                  : null,
              // Растяжка пары меняет пилюли ТОЛЬКО на её нити: в общую
              // карту раскладок она не попадает (иначе пилюля события
              // растягивалась на всех нитях и накрывала чужие prep-
              // капсулы — device-фидбек «скрываются prep-пилюли»).
              threadPillOverrides: group ? threadPillMaps : null);
      // Пер-нитные мапперы: общая раскладка + растяжки этой нити.
      // null — растяжек у нити нет, работает общий packedMapper.
      threadMappers = [
        if (group)
          for (var i = 0; i < threads!.participants.length; i++)
            (threadPillMaps[i] == null || threadPillMaps[i]!.isEmpty)
                ? null
                : mapper.withLayoutOverrides({
                    ...packedMapper.layoutOverrides,
                    ...threadPillMaps[i]!,
                  }),
      ];
    } else {
      // Порядок ВАЖЕН (item 5): движок коллизий СНАЧАЛА — его карточки с
      // min-height растягиваются ВНИЗ за naturalBottom free-интервала;
      // free-карточки строим после движка и клампим их top/bottom между
      // фактическими границами карточек движка.
      final layout = resolveScaledCollisions(
        refs: _visibleDayRefs(resolved),
        dayStart: dayStart,
        pxPerHour: _pxPerHour,
        colorFor: (ref) => _nodeColor(ref, resolved),
      );
      collisionZones = layout.zones;
      packExtra = layout.extraHeight;
      packedMapper = mapper.withLayoutOverrides({
        for (final entry in layout.events.entries)
          entry.key: TimelineBlockLayout(
            top: entry.value.cardTop,
            height: entry.value.cardHeight,
            prepTop: entry.value.prepTop,
            prepHeight: entry.value.prepHeight,
            pillTop: entry.value.pillTop,
            pillBottom: entry.value.pillBottom,
          ),
      });
      // Free-карточки: кламп к фактическим границам карточек движка —
      // карточка движка с min-height может выходить за naturalBottom
      // free-интервала (наезд на time-истинную free-карточку).
      freeCards = [];
      for (final slot in freeSlots) {
        final free = slot.range;
        final naturalTop = mapper.yFor(free.start);
        final naturalBottom = mapper.yFor(free.end);
        var top = naturalTop;
        var bottom = math.max(
          naturalBottom,
          naturalTop + TimelineBlockMetrics.minCardHeight,
        );
        for (final e in layout.events.values) {
          // Верх карточки события в UI — prep-зона (prepTop), если есть:
          // rect карточки начинается с prepTop (item 1: bc учитывает prep).
          final eTop = e.prepTop ?? e.cardTop;
          final eBottom = e.cardTop + e.cardHeight;
          if (eBottom <= top + 0.5) {
            // Карточка выше free-интервала — её низ ограничивает top.
            top = math.max(top, eBottom);
          } else if (eTop >= bottom - 0.5) {
            // Карточка ниже — её верх ограничивает bottom.
            bottom = math.min(bottom, eTop);
          } else if (eTop > top) {
            // Событие НАЧИНАЕТСЯ внутри free-интервала (занятость шире
            // timeRange: prep/буферы, сон с событием внутри): free
            // заканчивается на начале события.
            bottom = math.min(bottom, eTop);
          } else {
            // Событие началось до интервала и кончается внутри: free
            // начинается с конца карточки события.
            top = math.max(top, eBottom);
          }
        }
        if (bottom - top >= TimelineBlockMetrics.minCardHeight) {
          freeCards.add(_FreeCardLayout(
            range: free,
            top: top,
            height: bottom - top,
            commonFree: slot.common,
          ));
        }
        // Слот меньше minCardHeight после резки (событие съело интервал)
        // не рисуем: item 6 — карточками интервалы ≥ 30 мин.
      }
    }
    // Free-карточки (интервалы ≥ 30 мин, включая краевые) заменяют в
    // ОБОИХ режимах все смарт-плашки свободного времени: «слотов-облаков»
    // не остаётся (баг «облако вместо карточки»). Зеркало для отладки —
    // зоны нужны регресс-тесту инварианта «граница == центр зоны».
    gaps = gaps
        .where((g) => !freeCards.any(
              (f) =>
                  !f.range.end.isBefore(g.start) &&
                  !f.range.start.isAfter(g.end),
            ))
        .toList();
    if (pageKey == 'personal') _debugLastZones = collisionZones;
    final dayHeight = packedMapper.heightForRange() + packExtra;
    // Без запаса снизу: высота канвы = высота дня (+ верхний inset лично);
    // последняя карточка при упоре скролла останавливается у границы вьюпорта.
    // Конец контента дня (личный): низ последней пилюли/карточки/свободной
    // карточки/зоны сна. Канва и вся графика (нить, сетка, тонировка)
    // заканчиваются вместе с ним — «метки и линия не тянутся в пустоту»
    // (device-фидбек). Пустой контент — прежняя высота дня.
    final visibleRefs = _visibleDayRefs(resolved);
    double contentBottom = 0;
    if (!group) {
      for (final span in drawnPillSpans(
        mapper: packedMapper,
        dayStart: dayStart,
        pxPerHour: _pxPerHour,
        ranges: [for (final ref in visibleRefs) ref.timeRange!],
      )) {
        contentBottom = math.max(contentBottom, span.bottom);
      }
      for (final ref in visibleRefs) {
        contentBottom = math.max(
          contentBottom,
          packedMapper.layoutForRange(ref.timeRange!).bottom,
        );
      }
      for (final free in freeCards) {
        contentBottom = math.max(contentBottom, free.top + free.height);
      }
      for (final sb in packedSleepBlocks) {
        contentBottom = math.max(contentBottom, sb.top + sb.height);
      }
      for (final gap
          in plan.smartGaps.where((g) => g.kind == SmartGapKind.sleep)) {
        // Сетка — fallback (упаковщик мог не дойти до сна: Шкала, пустая
        // упаковка).
        contentBottom = math.max(contentBottom, packedMapper.yFor(gap.end));
      }
    }
    final double? threadBottom =
        !group && contentBottom > 0 ? contentBottom : null;
    // Высота дня: контентная (нить/сетка/тонировка обрезаны по контенту,
    // «конец дня» у нижней границы вьюпорта), для пустого дня и группы —
    // полная высота суток.
    final canvasHeight = (group ? 0 : _threadsTopInset) +
        (group || contentBottom <= 0 ? dayHeight : contentBottom);
    // Высота канвы уходящего дня (для высоты слайд-стека).
    if (pageKey == 'slide-out') _slideOutMeasuredHeight = canvasHeight;
    // «Все свободны» при полностью пустом дне рисует смарт-плашка ниже.
    final sleepGaps =
        plan.smartGaps.where((g) => g.kind == SmartGapKind.sleep).toList();

    // Ride-компенсация живого драга motion>0 (device-фидбек «старая
    // стоит»): overscroll за нижней границей компенсируется сдвигом
    // контента ВНИЗ на ride = min(overscroll, стык) — скролл едет вверх,
    // translate вниз, старая страница стоит; после стыка (overscroll >
    // стык) обе страницы едут вместе вверх. motion<0 — нативный
    // rubber-band (обе едут вниз), ride = 0.
    double dragRide = 0;
    if (pageKey != 'slide-out' &&
        viewportH > 0 &&
        _daySlide == null &&
        _dayDragMotion > 0) {
      final vc = _verticalController(pageKey);
      if (vc.hasClients) {
        final ov = math.max(0.0, vc.offset - vc.position.maxScrollExtent);
        dragRide = math.min(ov, math.max(0.0, viewportH - canvasHeight));
      }
    }
    final Widget canvas;
    if (group) {
      canvas = _buildGroupCanvas(
        resolved,
        plan,
        palette,
        packedMapper,
        threads: threads!,
        // Зоны коллизий единого пайплайна (Сжатый — упаковщик, Шкала —
        // движок): фильтруются по нитям внутри (зона на нити, если оба
        // события зоны там живут).
        zones: collisionZones,
        freeCards: freeCards,
        canvasHeight: canvasHeight,
        sleepBlocks: packedSleepBlocks,
        // Пер-нитные растяжки пилюль (Сжатый): маппер нити = общая
        // раскладка + растяжки её пар; null — общий packedMapper.
        threadMappers: threadMappers,
      );
    } else {
      // Бесшовный лист (item 7): оверлей соседнего дня — строится лениво,
      // один раз за жест (кэш Widget'а: тот же инстанс → элемент ребёнка
      // живёт, драг не умирает), добавляется ПОСЛЕДНИМ ребёнком канвас-
      // Stack (префикс детей сохраняет элементы существующих детей).
      // Работает на ЛЮБОЙ странице пейджера (device-фидбек: вертикальные
      // свайпы групповых страниц — как на личной); сосед строится в
      // контексте ЭТОЙ страницы (domainId).
      Widget? neighborOverlay;
      if (pageKey != 'slide-out' &&
          _daySlide == null &&
          _dayDragMotion != 0 &&
          _dayDragNeighborDay != null) {
        _dayDragNeighborCanvas ??= _buildNeighborTimeline(
            _dayDragNeighborDay!, palette, brightness,
            domainId: domainId);
        final neighbor = _dayDragNeighborCanvas;
        if (neighbor != null) {
          final down = _dayDragMotion > 0;
          // Позиция оверлея (device-фидбек «бесшовный лист», Полировка 7):
          // motion<0 — сосед СВЕРХУ приклеен к верхнему краю канвы (едет
          // вниз нативным rubber-band вместе с канвой). motion>0 — сосед
          // СНИЗУ поднимается ОТ НИЗА ЭКРАНА (старая стоит, ride выше);
          // после стыка max() клеит его к низу канвы — обе едут вместе.
          double ov = 0;
          if (down && viewportH > 0) {
            final vc = _verticalController(pageKey);
            if (vc.hasClients) {
              ov = math.max(0.0, vc.offset - vc.position.maxScrollExtent);
            }
          }
          neighborOverlay = Positioned(
            left: 0,
            right: 0,
            top: down
                ? (viewportH > 0
                    ? math.max(canvasHeight, viewportH - ov)
                    : canvasHeight)
                : null,
            bottom: down ? null : canvasHeight,
            // Явная высота: канва соседа — Column с Expanded, при unbounded
            // height Positioned'а это краш; высота дня одинакова в режиме
            // (px/час фиксированы), стык остаётся на границе.
            child: SizedBox(height: canvasHeight, child: neighbor),
          );
        }
      }
      canvas = _buildPersonalCanvas(
        resolved: resolved,
        plan: plan,
        palette: palette,
        canvasHeight: canvasHeight,
        mapper: packedMapper,
        gaps: gaps,
        sleepGaps: sleepGaps,
        sleepBlocks: packedSleepBlocks,
        freeCards: freeCards,
        now: now,
        dayStart: dayStart,
        collisionZones: collisionZones,
        neighborOverlay: neighborOverlay,
        threadBottom: threadBottom,
      );
    }

    // Пinned-строка группового режима: аватары участников над их нитями.
    // Текстовые статус-пилюли с главного экрана убраны: статусы — в шторке
    // состояний (повторный тап по аватару/нити активного участника).
    final participants = group ? _participantsOf(resolved) : const <User>[];

    final Widget timeline = Column(
      children: [
        if (group)
          _GroupAvatarHeader(
            participants: participants,
            palette: palette,
            selectedId: _selectedUserId ?? widget.repository.me.id,
            effectivePolicy: (userId) => _effectivePolicyFor(
              resolved,
              userId,
              now: DateTime.now(),
            ),
            onSelect: (id) => setState(() => _selectedUserId = id),
            onReselect: (id) => _showStatesSheet(
              resolved,
              userId: id,
              palette: palette,
            ),
          ),
        Expanded(
          // Пинч обрабатывает общий Listener страницы (над PageView):
          // здесь остаётся только перехват упора скролла для смены дня.
          child: NotificationListener<ScrollNotification>(
            onNotification: _handleDayPull,
            child: SingleChildScrollView(
              // Пока на экране два пальца (пинч) - скролл не перехватывает жест.
              key: _viewportKey(pageKey),
              controller: _verticalController(pageKey),
              // contentFromEnd (только оверлей соседа СВЕРХУ): соседний
              // день показывается КОНЦОМ (шов = 24:00 соседа на верхнем
              // крае текущего), reverse ставит offset 0 на конец контента.
              reverse: contentFromEnd,
              physics: _activePointers.length >= 2
                  ? const NeverScrollableScrollPhysics()
                  // ВАЖНО: AlwaysScrollable — без него короткие дни (канва
                  // помещается во вьюпорт: min == max) отказывались от ЛЮБОГО
                  // драга (shouldAcceptUserOffset == false): ни скролла, ни
                  // нотификаций — упор-логика была мертва на пустые дни.
                  // AlwaysScrollable всегда принимает драг, а Bouncing
                  // позволяет позиции выходить за границу — из-вне-диапазонные
                  // ScrollUpdate-дельты и есть упор.
                  : const AlwaysScrollableScrollPhysics(
                      parent: BouncingScrollPhysics(),
                    ),
              child: Padding(
                // Нижний паддинг минимальный: при maxScrollExtent последняя
                // карточка дня останавливается у нижней границы вьюпорта
                // (над доком), без «пустой дыры» на пол-экрана.
                padding: const EdgeInsets.only(top: 8, bottom: 16),
                child: SizedBox(
                  // width: infinity — тугая ширина канве Stack'а: Stack без
                  // non-positioned детей берёт constraints.biggest, но при
                  // свободных ширинах любой случайно выживший
                  // non-positioned ребёнок (см. _NowLine, _SmartGapBlock)
                  // схлопывал бы канву в нулевую ширину.
                  width: double.infinity,
                  height: canvasHeight,
                  // Ride-компенсация (motion>0, живой драг): контент едет
                  // ВНИЗ на ride, скролл вверх на overscroll — старая
                  // короткая страница стоит, новая поднимается от низа.
                  child: dragRide > 0
                      ? Transform.translate(
                          offset: Offset(0, dragRide),
                          child: canvas,
                        )
                      : canvas,
                ),
              ),
            ),
          ),
        ),
      ],
    );
    // Слайд дня (фикс 2): упор/тап по скрабберу — плавный слайд. Уходящий
    // день рендерится отдельной канвой (pageKey 'slide-out', свой контроллер
    // с offset 0), поверх — входящий; оба сдвигаются AnimatedBuilder-ом.
    // Контент следует за пальцем: motion +1 — текущий уезжает ВВЕРХ,
    // следующий въезжает СНИЗУ; motion -1 — наоборот. Только личная
    // страница ('personal'), групповые страницы меняются мгновенно.
    // Слайд обёртывает ТУ страницу, где он начался (личная или групповая —
    // device-фидбек: вертикальные свайпы групповых страниц — как на личной).
    if (_daySlide != null && pageKey == _slidePageKey) {
      _slideOutCanvas ??= _buildSlideOutTimeline(palette, brightness);
      final out = _slideOutCanvas;
      if (out != null) {
        final motion = _slideMotion;
        return LayoutBuilder(builder: (context, box) {
          // Въезжающая канва (motion < 0, предыдущий день) живёт в боксе
          // ВЬЮПОРТА: travel = шов выводит уходящую за экран, въезжающая
          // доезжает до top = 0 (верх у верха). Внутри бокса скролл-вью:
          // offset = max (motion<0, _startDaySlide) — низ контента у низа
          // бокса («низ примагничен», длинный день); при коротком дне
          // max = 0 — весь день у верха («верх примагничен»).
          final viewportH = box.maxHeight;
          // Въезжающая канва (motion < 0, предыдущий день) живёт в боксе
          // ВЬЮПОРТА (не min(вьюпорт, контент)): travel = шов (см. ниже)
          // выводит уходящую за экран только если inHeight == вьюпорт —
          // при inHeight < вьюпорта под въезжающей оставалась полоса
          // уходящего дня, исчезавшая скачком на конце слайда. В боксе
          // вьюпорта maxScrollExtent = реальный хвост контента
          // (jumpTo(max) в _startDaySlide/_endDaySlide открывает день
          // концом; в Сжатом max ≈ 0 — день весь виден).
          final inBoxH = motion < 0
              ? viewportH
              : math.max(canvasHeight, _slideOutCanvasHeight ?? canvasHeight);
          final slideH = math.max(
            canvasHeight,
            _slideOutCanvasHeight ?? canvasHeight,
          );
          return AnimatedBuilder(
            animation: _daySlide!,
            builder: (context, _) {
              final slide = _daySlide;
              if (slide == null) return timeline;
              // Геометрия слайда (device-фидбек «бесшовный лист», Полировка 7):
              //
              // motion < 0 (жест ВНИЗ, предыдущий день СВЕРХУ): фаза 1 —
              // канвы СКЛЕЕНЫ швом и едут вниз вместе ([daySheetSlideGeometry],
              // travel = шов) до места новой (top = 0); фаза 2 (только
              // КОРОТКАЯ новая) — старая, видимая ниже шва, плавно уезжает
              // вниз при стоящей новой (travel2 = вьюпорт − новая).
              //
              // motion > 0 (жест ВВЕРХ, следующий день СНИЗУ): «стык» —
              // dDock = вьюпорт − высота старой. Во время ЖИВОГО драга
              // короткая старая стоит (ride-компенсация rubber-band, см.
              // оверлей), новая поднимается от низа экрана. На отпускании:
              // фаза 1 — новая едет ДО СТЫКА со старой (старая стоит),
              // фаза 2 — состыковавшись, обе вместе уезжают вверх, новая
              // магнитится верхом к верху (top = 0). Для ДЛИННОЙ старой
              // dDock = 0: p1 = 0, одна фаза — новая выезжает и едет на
              // место, старая штатно скрывается вверху (как раньше).
              final outH = _slideOutCanvasHeight ?? canvasHeight;
              final (:travel, :inStart, :travel2) = daySheetSlideGeometry(
                motion: motion,
                slideFrom: _slideFromOffset,
                outHeight: outH,
                inHeight: inBoxH,
                viewportH: viewportH,
              );
              // motion>0: p1 — добегание новой до стыка (старая стоит),
              // p2 — совместный выезд (новая магнитится верхом).
              final dDock = math.max(0.0, viewportH - outH);
              final rideRel = math.min(_slideOverscroll, dDock);
              final dock = rideRel - _slideFromOffset + outH;
              final newTopStart = motion > 0
                  ? math.max(outH, viewportH - _slideOverscroll) +
                      rideRel -
                      _slideFromOffset
                  : inStart;
              final p1 =
                  motion > 0 ? math.max(0.0, newTopStart - dock) : travel;
              final p2 = motion > 0 ? dock : travel2;
              final t1 = p1 > 0
                  ? Curves.easeOutCubic
                      .transform((slide.value / 0.65).clamp(0.0, 1.0))
                  : 1.0;
              final t2 = p1 > 0
                  ? Curves.easeOutCubic
                      .transform(((slide.value - 0.65) / 0.35).clamp(0.0, 1.0))
                  : Curves.easeOutCubic.transform(slide.value);
              return ClipRect(
                child: Stack(
                  clipBehavior: Clip.none,
                  children: [
                    // Уходящий день. motion>0: base translate (−slideFrom,
                    // в _buildSlideOutTimeline) + rideRel ставит его в
                    // позицию живого драга; −t2·p2 — совместный выезд.
                    // motion<0: +t1·travel (едет вниз со швом), +t2·travel2
                    // (хвост ниже шва уезжает при стоящей новой).
                    Positioned(
                      left: 0,
                      right: 0,
                      top: motion > 0
                          ? rideRel - t2 * p2
                          : t1 * travel + t2 * travel2,
                      height: slideH,
                      child: out,
                    ),
                    // Въезжающий день: от позиции оверлея на отпускании к
                    // стыку (фаза 1), затем совместный выезд до top = 0
                    // (фаза 2, магнит верхом). motion<0: от шва к 0 в
                    // фазе 1 и СТОИТ в фазе 2 (едет только старая).
                    Positioned(
                      left: 0,
                      right: 0,
                      top: motion > 0
                          ? newTopStart - t1 * p1 - t2 * p2
                          : newTopStart + t1 * p1,
                      height: inBoxH,
                      child: timeline,
                    ),
                  ],
                ),
              );
            },
          );
        });
      }
    }
    return timeline;
  }

  /// Канва СОСЕДНЕГО дня для бесшовного листа (item 7): та же сборка, что
  /// у личной страницы (pageKey 'slide-out' — свой контроллер, offset 0),
  /// день — [day] через [_dayBuildOverride]. Оверлей статичен: движение —
  /// нативный rubber-band скролла.
  Widget _buildNeighborTimeline(
    DateTime day,
    TimelinePalette palette,
    Brightness brightness, {
    String? domainId,
  }) {
    _dayBuildOverride = day;
    try {
      final r = domainId == null ? _resolve() : _resolveFor(domainId);
      final p = _engine.evaluateDay(
        day: _dayStart(),
        activeNodes: r.schedulables,
        states: r.states,
        geoNodes: r.geoNodes,
        focusUserId: widget.repository.me.id,
      );
      final out = _buildTimeline(
        r,
        p,
        palette,
        brightness,
        group: domainId != null,
        domainId: domainId,
        pageKey: 'slide-out',
        // Сосед СВЕРХУ (предыдущий день) примыкает швом своим КОНЦОМ
        // (24:00 соседа = 00:00 текущего): reverse-канва, иначе на шве
        // виден «кусок страницы» — начало соседа (Сон 00:00), device-
        // фидбек. Сосед снизу — с начала, как раньше.
        contentFromEnd: day.isBefore(_viewedDay),
      );
      return out;
    } finally {
      _dayBuildOverride = null;
    }
  }

  /// Канва УХОДЯЩЕГО дня для слайда: та же сборка, что у личной страницы
  /// ([_buildTimeline] c pageKey 'slide-out' — без обёртки слайда), день —
  /// [_slideFromDay] через [_dayBuildOverride]. Скролл-смещение уходящего дня
  /// восстанавливается трансформом (свой контроллер стартует с 0 — никаких
  /// assert'ов на initialScrollOffset за границами чужой раскладки).
  Widget _buildSlideOutTimeline(
      TimelinePalette palette, Brightness brightness) {
    final from = _slideFromDay;
    if (from == null) return const SizedBox.shrink();
    _dayBuildOverride = from;
    final domainId = _slidePageKey == 'personal' ? null : _slidePageKey;
    try {
      final r = domainId == null ? _resolve() : _resolveFor(domainId);
      final p = _engine.evaluateDay(
        day: _dayStart(),
        activeNodes: r.schedulables,
        states: r.states,
        geoNodes: r.geoNodes,
        focusUserId: widget.repository.me.id,
      );
      final Widget out = _buildTimeline(
        r,
        p,
        palette,
        brightness,
        group: domainId != null,
        domainId: domainId,
        pageKey: 'slide-out',
      );
      _slideOutCanvasHeight = _slideOutMeasuredHeight;
      // Воспроизведение живой позиции: delta от базы (offset 0) к
      // rubber-band позиции [slideFrom] — top edge = −slideFrom.
      return Transform.translate(
        offset: Offset(0, -(_slideFromOffset)),
        child: out,
      );
    } finally {
      _dayBuildOverride = null;
    }
  }

  // --- Pull-to-next-day: упор скролла вниз/вверх меняет день ---

  /// Порог упора (px), после которого день переключается.
  static const double _dayPullThreshold = 60;

  /// Порог переключения «Сжатый <-> Шкала» при упоре (px).
  ///
  /// ОСТАЛОСЬ только в пороговом пути (clamping-физика /
  /// debugPullOverscroll): живой драг дня возможен у ЛЮБОЙ границы (недельного
  /// гарда больше нет) и съедает порог 60 первым — на устройстве режим
  /// переключается пинчем, упор листает дни.
  static const double _modePullThreshold = 140;

  /// Режим-переключение по упору: одно срабатывание на жест.
  bool _modeSwitchArmed = false;

  /// Накопленный упор текущего жеста (px): OverscrollNotification приносит
  /// ДЕЛЬТУ за кадр — медленная тяга маленькими шажками никогда не набрала бы
  /// порог одной дельтой. Копим с момента старта overscroll, сбрасываем при
  /// смене направления и в конце жеста.
  double _pullAccum = 0;

  /// Под-пиксельный шум упора (мёртвая зона, уточнённая): дельта |d| < 1
  /// ПРОТИВ направления жеста — не замысел (не сбрасывает накопление и
  /// игнорируется), своего направления — легитимная часть медленной тяги.
  ///
  /// Корень «режим не переключается медленной тягой» (device A15): трение
  /// Bouncing за границей давало 0.5–0.9 px за событие, прежний гейт
  /// `delta.abs() >= 1` отбрасывал ВСЕ события такого жеста — аккумулятор
  /// стоял на нуле, ни день, ни режим не достигали порогов. Шум назад
  /// по-прежнему не обнуляет накопление (исходная причина гейта).
  bool _isPullCounterNoise(double delta) {
    if (delta.abs() >= 1) return false;
    if (_pullGestureSign == 0) return false;
    return (delta > 0 ? 1 : -1) != _pullGestureSign;
  }

  bool _handleDayPull(ScrollNotification notification) {
    if (_pinching || _activePointers.length >= 2) return false;
    // Во время слайда дня канвы вне скролла — упор-логика отдыхает
    // (нотификации уходящего скролла не считаются новым жестом).
    if (_daySlide != null) return false;
    if (notification is OverscrollNotification) {
      // Clamping-физика (Android-глоу): overscroll приходит явно. Знак
      // инвертирован относительно дельты упора: overscroll > 0 = палец
      // ВВЕРХ за нижнюю границу = направление -1 (у нас вверх = -1).
      // Только живой драг: откат баллистики — не замысел пользователя.
      if (notification.dragDetails != null) {
        final d = -notification.overscroll;
        if (!_isPullCounterNoise(d)) _processPullDelta(d);
      }
      return false;
    }
    if (notification is ScrollUpdateNotification) {
      // ВАЖНО (корень «упор не работает»): при BouncingScrollPhysics
      // OverscrollNotification при драге НЕ приходит вовсе — позиция
      // свободно выходит за границу, а упор виден как pixels вне диапазона.
      //
      // Дельту берём СЫРУЮ из dragDetails.delta: scrollDelta за границей
      // фрикционно демпфируется до ~0.5px за событие — пороги 60/140px в
      // демпфированных пикселях недостижимы (живая тяга на A15 давала
      // ~40px накопления за жест, а под-пиксельный шум назад ещё и
      // обнулял аккумулятор сменой направления). Сырой путь пальца
      // независимо от физики: палец вниз = dy > 0 = направление +1
      // (вчера), палец вверх = dy < 0 = направление -1 (завтра).
      //
      // GATE dragDetails: обновления без него (откат пружины и баллистика
      // после отпускания) упором не считаются — обратный ход пружины
      // успевал переключать режим обратно.
      if (notification.dragDetails == null) return false;
      final m = notification.metrics;
      final pixels = m.pixels;
      if (pixels < m.minScrollExtent || pixels > m.maxScrollExtent) {
        // Сырая дельта пальца: dy > 0 = вниз, dy < 0 = вверх. Совпадает с
        // _processPullDelta (инверсия семантики: см. фикс слайда дня).
        final delta = notification.dragDetails!.delta.dy;
        // Мёртвая зона против под-пиксельного шума — ТОЛЬКО против
        // направления жеста (см. _isPullCounterNoise): дельты СВОЕГО
        // направления копятся, иначе медленная тяга (A15, трение Bouncing:
        // 0.5–0.9 px за событие) не накапливала ни дня, ни режима.
        if (!_isPullCounterNoise(delta)) {
          // Бесшовный лист (item 7): живой драг за границу дня — соседняя
          // канва рендерится заранее и обе следуют за пальцем 1:1; коммит
          // дня — на отпускании (_settleDayDrag). Недельного гарда БОЛЬШЕ
          // НЕТ: сосед — любой соседний день, включая переход через
          // границу недели (Пн ↔ Вс соседних недель, фидбек). Старый
          // пороговый путь (_processPullDelta) остаётся для clamping-
          // физики (Overscroll-ветка) и тестового входа debugPullOverscroll;
          // режим-переключение по упору вытеснено пинчем (смена дня
          // возможна всюду и съедает порог 60 первым).
          _processLiveDayDrag(delta);
        }
      }
      return false;
    }
    if (notification is ScrollEndNotification) {
      // Отпускание при живом драге дня: доседить до смены дня или откатить
      // (бесшовный лист, item 7). Иначе — сброс индикатора упора.
      if (_dayDragOffset > 0 || _dayDragMotion != 0) {
        _settleDayDrag();
        _daySwitchArmed = false;
        _modeSwitchArmed = false;
        _pullAccum = 0;
        _pullGestureSign = 0;
        return false;
      }
      if (_pullIndicator != 0) {
        setState(() {
          _pullIndicator = 0;
          _pullDirection = 0;
        });
        _daySwitchArmed = false;
        _modeSwitchArmed = false;
        _pullAccum = 0;
        _pullGestureSign = 0;
      }
    }
    return false;
  }

  /// Ядро упор-логики: [delta] — дельта упора за кадр (может прийти серией
  /// мелких значений от живой тяги). Накопление, смена дня и режима.
  /// Тестовый вход — debugPullOverscroll.
  void _processPullDelta(double delta) {
    final overscroll = delta;
    // Жестовое направление: +1 = палец вниз, -1 = палец вверх.
    final sign = overscroll > 0 ? 1 : -1;
    // Смена направления — новый замысел, копим заново.
    if (_pullGestureSign != 0 && sign != _pullGestureSign) {
      _pullAccum = 0;
    }
    _pullGestureSign = sign;
    _pullAccum += overscroll;
    // Дельта по времени (бизнес-логика, семантика календаря — финальная,
    // после возврата из «инверсии 2025-12»): упор ВВЕРХ (палец вверх у
    // нижней границы) листает календарь на СЛЕДУЮЩИЙ день, упор ВНИЗ — на
    // ПРЕДЫДУЩИЙ. Режим-переходы при этом НЕ инвертированы: тяга вниз
    // «стягивает» день в «Сжатый», вверх — разворачивает в «Шкалу».
    final dayDelta = -sign;
    setState(() {
      _pullIndicator = overscroll;
      _pullDirection = dayDelta;
    });
    // Смена дня: порог 60px накопленного упора; если день переключился,
    // жест съеден (копим заново — одно действие за тягу).
    if (!_daySwitchArmed &&
        _pullAccum.abs() > _dayPullThreshold &&
        _switchDay(dayDelta)) {
      _daySwitchArmed = true;
      _pullAccum = 0;
      return;
    }
    // Режим: порог 140px, только если смена дня на этом жесте не сработала.
    // Палец вниз «стягивает» день в «Сжатый», вверх «разворачивает» в
    // «Шкалу».
    if (!_modeSwitchArmed && _pullAccum.abs() > _modePullThreshold) {
      _modeSwitchArmed = true;
      _switchScaleModeByPull(sign);
    }
  }

  /// Тестовый ввод упора: серия OverscrollNotification за один жест
  /// (как от живой пальцевой тяги — дельтами, а не одной большой).
  /// Через тот же фильтр шума, что и живой поток нотификаций.
  @visibleForTesting
  void debugPullOverscroll(List<double> deltas) {
    for (final d in deltas) {
      if (!_isPullCounterNoise(d)) _processPullDelta(d);
    }
  }

  /// Тестовый доступ к скролл-контроллеру личной канвы (offset/extent).
  @visibleForTesting
  ScrollController get debugPersonalScrollController =>
      _verticalControllers['personal']!;

  /// Тестовый конец упор-жеста (отпускание пальца): флаги жеста сбрасываются.
  @visibleForTesting
  void debugPullEnd() {
    // Живой драг дня (item 7): конец жеста — доседить/откатить как на
    // устройстве (ScrollEnd-путь), чтобы тесты шли тем же флоу.
    if (_dayDragOffset > 0 || _dayDragMotion != 0) {
      _settleDayDrag();
    }
    _daySwitchArmed = false;
    _modeSwitchArmed = false;
    _pullAccum = 0;
    _pullIndicator = 0;
    _pullDirection = 0;
    _pullGestureSign = 0;
  }

  /// Тестовый вход: ставит скролл активной страницы на нижнюю (или верхнюю)
  /// границу — позиция живого пользователя перед упором.
  @visibleForTesting
  void debugScrollToBoundary({bool bottom = true}) {
    final controller = _verticalController(_activePageKey);
    assert(controller.positions.length == 1);
    final position = controller.positions.single;
    position.jumpTo(
      bottom ? position.maxScrollExtent : position.minScrollExtent,
    );
  }

  /// Упор-переключение режима: упор вниз «стягивает» день в «Сжатый»,
  /// упор вверх «разворачивает» в «Шкалу». Якорь — центр вьюпорта: момент
  /// под ним остаётся на месте (без скачка и магнита к Now).
  @visibleForTesting
  void debugSwitchScaleModeByPull(int direction) =>
      _switchScaleModeByPull(direction);

  void _switchScaleModeByPull(int direction) {
    _switchScaleMode(
      direction > 0 ? TimelineScaleMode.compressed : TimelineScaleMode.scaled,
    );
  }

  /// Смена дня по упору: между ЛЮБЫМИ соседними днями (фидбек: свайп
  /// обязан работать и через границу недели — Пн ↔ Вс соседних недель).
  /// Возвращает true, если день действительно сменился.
  bool _switchDay(int direction) {
    final next = _dayStart().add(Duration(days: direction));
    return _switchDayTo(next, motion: direction);
  }

  // --- Слайд дня (фикс 2): смена дня по упору/скрабберу с плавным
  // слайдом ~350ms (easeOutCubic). Контент следует за пальцем: упор ВВЕРХ
  // — текущий день уезжает ВВЕРХ, следующий въезжает СНИЗУ; упор ВНИЗ —
  // наоборот. Направление слайда = направлению жеста. ---

  /// Длительность слайда дня.
  static const Duration _daySlideDuration = Duration(milliseconds: 350);

  /// Активный контроллер слайда; null — слайда нет (обычный мгновенный
  /// рендер дня).
  AnimationController? _daySlide;

  /// Уходящий день (в слайде рендерится отдельной канвой).
  DateTime? _slideFromDay;

  /// Направление движения контента: +1 — уезжает ВВЕРХ (следующий день),
  /// -1 — ВНИЗ (предыдущий).
  int _slideMotion = 0;

  /// Scroll-offset уходящего дня на момент старта слайда.
  double _slideFromOffset = 0;

  /// Ключ страницы, где начался слайд ('personal' или id домена): обёртка
  /// слайда и канва уходящего дня строятся в контексте этой страницы
  /// (device-фидбек: смена дня по упору — и на групповых страницах).
  String _slidePageKey = 'personal';

  /// Заранее собранная канва уходящего дня (кэш на время слайда).
  Widget? _slideOutCanvas;

  /// Высота канвы уходящего дня (для высоты слайд-стека).
  double? _slideOutCanvasHeight;

  /// Высота канвы, измеренная при сборке pageKey 'slide-out'.
  double _slideOutMeasuredHeight = 0;

  /// Overscroll (rubber-band за границей дня) на момент старта слайда:
  /// стартовая позиция новой страницы = вьюпорт − overscroll (видимая
  /// часть оверлея-соседа при отпускании), чтобы слайд не прыгал.
  double _slideOverscroll = 0;

  /// Запуск слайда: запоминаем уходящий день и его скролл-смещение,
  /// сбрасываем смещение основного контроллера (новый день въезжает с
  /// верха канвы) и стартуем контроллер анимации.
  void _startDaySlide({
    required DateTime fromDay,
    required int motion,
  }) {
    final controller = _activeVerticalController;
    if (controller != null && controller.hasClients) {
      _slideFromOffset = controller.offset;
      // Overscroll на момент отпускания (rubber-band за границей дня):
      // геометрия стыка motion>0 (см. слайд-обёртку) стартует новую
      // страницу с позиции оверлея = viewport − overscroll.
      _slideOverscroll = math.max(
        0.0,
        controller.offset - controller.position.maxScrollExtent,
      );
      // motion<0 (предыдущий день): въезжающая канва открывается КОНЦОМ —
      // offset = max СИНХРОННО, до первого кадра слайда (jumpTo(min) давал
      // первый кадр с НАЧАЛОМ дня на шве — «кусок страницы», device-фидбек;
      // постфрейм опаздывал на кадр). extent ещё старого дня — постфрейм
      // ниже уточняет после пересборки. Для короткого дня max ≈ 0 — день
      // весь виден у верха (примагничен верхом).
      controller.jumpTo(
        motion < 0
            ? controller.position.maxScrollExtent
            : controller.position.minScrollExtent,
      );
    } else {
      _slideFromOffset = 0;
      _slideOverscroll = 0;
    }
    setState(() {
      _slideFromDay = fromDay;
      _slideMotion = motion;
      _slidePageKey = _activePageKey;
      _slideOutCanvas = null;
      _slideOutCanvasHeight = null;
      _daySlide?.dispose();
      _daySlide = AnimationController(vsync: this, duration: _daySlideDuration)
        ..forward();
      _daySlide!.addStatusListener((status) {
        if (status == AnimationStatus.completed ||
            status == AnimationStatus.dismissed) {
          _endDaySlide();
        }
      });
    });
    // Уточнение offset после пересборки: extent въезжающего дня мог
    // отличаться от уходящего (jumpTo выше брал старый max).
    if (motion < 0) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        final c = _activeVerticalController;
        if (c != null && c.hasClients) {
          c.jumpTo(c.position.maxScrollExtent);
        }
      });
    }
  }

  /// Конец слайда: поля сброшены, обычный рендер нового дня. Гест-флаги
  /// упора (_daySwitchArmed/_pullAccum и пр.) НЕ трогаем: живая тяга может
  /// длиться дольше слайда — «смена дня съедает жест» должна остаться
  /// съеденной до конца ТЯГИ (ScrollEnd), иначе слайд перевооружит смену
  /// дня посреди того же жеста и второй упор сменит день ещё раз.
  void _endDaySlide() {
    if (_daySlide == null && _slideFromDay == null) return;
    _daySlide?.dispose();
    _daySlide = null;
    _slideFromDay = null;
    _slideMotion = 0;
    _slidePageKey = 'personal';
    _slideOutCanvas = null;
    _slideOutCanvasHeight = null;
    _slideFromOffset = 0;
    if (mounted) setState(() {});
    // Предыдущий день (motion<0) открывается концом — offset = max уже
    // поставлен синхронно в _startDaySlide (и уточнён постфреймом): здесь
    // прыжки НЕ нужны. Короткий день: max ≈ 0 — примагничен верхом.
  }

  // --- Бесшовный «бесконечный лист» (item 7, итерация 4): живой драг за
  // границу дня. Соседняя канва — оверлей-Positioned ВНУТРИ канвас-Stack
  // (Stack с Clip.none, viewport режет до reveal). Движение ОБЕИХ канв за
  // пальцем — нативное: физика Bouncing сама вывозит контент за границу
  // (rubber-band), дерево скролла НЕ перестраивается посреди жеста (гоч:
  // перестройка убивает драг). _dayDragOffset — накопитель порога (сырая
  // дельта пальца), НЕ геометрия. Откат за порогом — родной пружиной;
  // коммит на отпускании — существующим слайдом (_startDaySlide), день
  // коммитится в КОНЦЕ слайда. ---

  /// Направление живого драга дня: +1 — следующий день снизу (палец
  /// вверх у нижней границы), -1 — предыдущий сверху (палец вниз у
  /// верхней). Совпадает с dayDelta упор-семантики (-sign пальца).
  int _dayDragMotion = 0;

  /// Накопленный выезд пальца за границу (px, сырая дельта — гоч
  /// «scrollDelta демпфируется»; порог коммита дня).
  double _dayDragOffset = 0;

  /// Кэш канвы соседнего дня на время жеста (перестройка — дорога).
  Widget? _dayDragNeighborCanvas;
  DateTime? _dayDragNeighborDay;

  /// Живой драг за границу дня: копим порог и готовим соседнюю канву.
  /// [delta] — сырая дельта пальца (dragDetails.delta.dy, гоч §8).
  ///
  /// Без своей мёртвой зоны: шумы против жеста отфильтрованы до вызова
  /// (_isPullCounterNoise), дельты своего направления — честное движение
  /// пальца; медленная тяга даёт 0.5–0.9 px за событие и обязана копить
  /// порог (гейт >= 1 делал живой драг мёртвым на медленных жестах).
  void _processLiveDayDrag(double delta) {
    final motion = delta < 0 ? 1 : -1;
    setState(() {
      if (_dayDragMotion != motion && _dayDragOffset == 0) {
        _dayDragMotion = motion; // новое направление с нуля
      } else if (_dayDragMotion == motion) {
        _dayDragOffset += delta.abs();
      } else {
        // Палец вернул назад: выезд уменьшается; на нуле — смена направления.
        _dayDragOffset = math.max(0.0, _dayDragOffset - delta.abs());
        if (_dayDragOffset == 0) {
          _dayDragMotion = motion;
          _dayDragNeighborCanvas = null;
          _dayDragNeighborDay = null;
        }
      }
      // Кэш канвы соседа — лениво, один раз за жест (сборка — при рендере,
      // в _buildTimeline: там есть palette/brightness).
      if (_dayDragNeighborDay !=
          _dayStart().add(Duration(days: _dayDragMotion))) {
        _dayDragNeighborDay = _dayStart().add(Duration(days: _dayDragMotion));
        _dayDragNeighborCanvas = null;
      }
    });
  }

  /// Отпускание пальца при живом драге: за порогом — коммит дня слайдом
  /// (easeOut, коммит В КОНЦЕ слайда), иначе — сброс (откат делает родная
  /// пружина). Перестройка канвы при коммите — только здесь, не посреди жеста.
  void _settleDayDrag() {
    final commit = _dayDragOffset >= _dayPullThreshold;
    final motion = _dayDragMotion;
    final neighbor = _dayDragNeighborDay;
    _clearDayDrag();
    if (commit && motion != 0 && neighbor != null) {
      // Коммит слайдом (тот же механизм, что и тап по скрабберу):
      // _switchDayTo ставит _viewedDay и запускает easeOut-слайд —
      // уходящий день отдельной канвой (pageKey 'slide-out'), въезжающий
      // — основной. Позиция скролла была за границей (rubber-band) —
      // jumpTo в _startDaySlide гасит баллистику и ставит её в норму.
      _switchDayTo(neighbor, motion: motion);
    }
  }

  /// Полный сброс живого драга (канва соседа, флаги).
  void _clearDayDrag() {
    _dayDragOffset = 0;
    _dayDragMotion = 0;
    _dayDragNeighborCanvas = null;
    _dayDragNeighborDay = null;
    if (mounted) setState(() {});
  }

  /// Смена дня с указанием цели (тап по скрабберу, коммит живого драга):
  /// [motion] — направление слайда контента (+1 — вверх, для следующего
  /// дня). Цель — любой соседний день, включая переходы через границу
  /// недели (Пн ↔ Вс соседних недель, фидбек).
  bool _switchDayTo(DateTime target, {required int motion}) {
    final from = _dayStart();
    final normalized = DateTime(target.year, target.month, target.day);
    if (normalized == from) return false;
    setState(() => _viewedDay = normalized);
    _startDaySlide(fromDay: from, motion: motion);
    return true;
  }

  /// Плавная метка «Потяните для перехода ко вторнику, 1 дек».
  Widget? _buildDayPullHint(TimelinePalette palette) {
    if (_pullIndicator.abs() < 8 || _pullDirection == 0) return null;
    const weekdaysGen = [
      'понедельнику',
      'вторнику',
      'среде',
      'четвергу',
      'пятнице',
      'субботе',
      'воскресенью',
    ];
    const months = [
      'янв',
      'фев',
      'мар',
      'апр',
      'мая',
      'июн',
      'июл',
      'авг',
      'сен',
      'окт',
      'ноя',
      'дек',
    ];
    final target = _dayStart().add(Duration(days: _pullDirection));
    return Text(
      'Потяните для перехода к '
      '${weekdaysGen[target.weekday - 1]}, ${target.day} ${months[target.month - 1]}',
      style: TextStyle(
        color: palette.textSecondary,
        fontSize: 12,
        fontFeatures: const [FontFeature.tabularFigures()],
      ),
    );
  }

  /// Личный режим: одна ось жизни, окно энергии, карточки всех доменов.
  Widget _buildPersonalCanvas({
    required ResolvedContext resolved,
    required TimelinePlan plan,
    required TimelinePalette palette,
    required double canvasHeight,
    required TimelineCoordinateMapper mapper,
    required List<SmartGap> gaps,
    required List<SmartGap> sleepGaps,
    required List<_SleepBlock> sleepBlocks,
    required List<_FreeCardLayout> freeCards,
    required DateTime now,
    required DateTime dayStart,
    required List<CollisionZone> collisionZones,
    Widget? neighborOverlay,
    double? threadBottom,
  }) {
    final compressed = _scaleMode == TimelineScaleMode.compressed;

    // Дедупликация колонки времени (x 0..52): раскладка меток пилюль с
    // осевыми метками считается ОДИН раз здесь, до пейнтеров, и раздаётся
    // обоим слоям. Геометрия пилюль — общая функция [drawnPillSpans],
    // чтобы экран и пейнтер совпадали пиксель-в-пиксель.
    final dayRefs = _visibleDayRefs(resolved);
    final pillSpans = drawnPillSpans(
      mapper: mapper,
      dayStart: dayStart,
      pxPerHour: _pxPerHour,
      ranges: [for (final ref in dayRefs) ref.timeRange!],
    );
    final pillTexts = [
      for (final ref in dayRefs)
        (_hm(ref.timeRange!.start), _hm(ref.timeRange!.end)),
    ];
    final dayEnd = dayStart.add(const Duration(hours: 24));
    // Осевые моменты Сжатого = границы НАРИСОВАННЫХ блоков: события,
    // free-карточки, блоки сна, края дня. Границы свободных гэпов ПЛАНА,
    // не совпавшие ни с одним блоком (план режет свободное время иначе,
    // чем freeTimeIntervals: «10:00» при карточке «09:30–11:00»), —
    // фантомы: на сетке они указывают в пустоту между упакованными
    // блоками, и две осевые в 2px друг от друга («10:00»@210 и
    // «11:00»@212) сдвигали пилюльную метку до срабатывания дедупа по
    // тексту — «11:00» задваивалось (device-фидбек A15, регресс
    // labels_test «не дублируют текст»).
    List<DateTime> boundaryMoments = const [];
    if (compressed) {
      boundaryMoments = _drawnBoundaryMoments(
        resolved,
        plan,
        dayRefs,
        freeCards: freeCards,
        sleepBlocks: sleepBlocks,
        dayStart: dayStart,
        dayEnd: dayEnd,
      );
    }
    // Осевые метки Сжатого — по УПАКОВАННЫМ позициям, а не по сетке
    // маппера: упаковщик сдвигает блоки вниз (коллизии, prep-буферы), и
    // сеточная yFor расходится с нарисованной пилюлей > 12px — дедуп
    // меток не срабатывал, осевая «19:00» рисовалась рядом с пилюлей в
    // чужой позиции (device-фидбек «метка 19:00 после пилюли репетиции»).
    // Событие — верх/низ пилюли (совпадает с базой меток пилюль), free-
    // карточка — её границы, сон — упакованный блок (сон — полноправный
    // блок цепочки упаковки, сетка расходилась с его карточкой).
    // Спаны меток = КАРТОЧНЫЕ границы событий (не растянутых пилюль):
    // метки — моменты времени, их порядок обязан быть хронологическим, а
    // растянутая в зоне коллизии пилюля уводила свой конец ниже старта
    // следующего события («18:45 после 19:00», device-фидбек A15). Кламп
    // к карточным границам применяем К ОБОИМ видам меток (осевые и
    // пилюльные): метки одного момента сходятся в одну точку и склеиваются
    // текст-дедупом pillLabelLayout. Осевые метки Сжатого — по УПАКОВАННЫМ
    // позициям (карточки и есть упакованные позиции), free-карточка — её
    // границы, сон — упакованный блок.
    final labelSpans = <({double top, double bottom})>[];
    for (var i = 0; i < dayRefs.length; i++) {
      final l = mapper.layoutForRange(dayRefs[i].timeRange!);
      labelSpans.add((
        top: math.max(pillSpans[i].top, l.top),
        // Время-истинная пилюля (классическая prep-коллизия) и расширенная
        // (prep-стопка): низ пилюли — честный момент времени, метка на нём.
        bottom: l.pillExtended || l.pillTimeTrue
            ? pillSpans[i].bottom
            : math.min(pillSpans[i].bottom, l.bottom),
      ));
    }
    double yForMoment(DateTime m) {
      for (var i = 0; i < dayRefs.length; i++) {
        final ref = dayRefs[i];
        final tr = ref.timeRange!;
        if (m == tr.start) return labelSpans[i].top;
        if (m == tr.end) return labelSpans[i].bottom;
        // Prep-буфер: верх prep-ПИЛЮЛИ — транзиент «18:20» (классическая
        // prep-коллизия — время-истинная головка; prep-стопка — верх
        // prep-карточки). Каждый транзиент стопки имеет метку.
        final pr = ref.prepBuffer;
        if (pr != null &&
            pr.duration > Duration.zero &&
            m == tr.start.subtract(pr.duration)) {
          final l = mapper.layoutForRange(tr);
          return l.prepPillTop ?? l.prepTop ?? labelSpans[i].top;
        }
      }
      for (final f in freeCards) {
        if (m == f.range.start) return f.top;
        if (m == f.range.end) return f.top + f.height;
      }
      for (final sb in sleepBlocks) {
        if (m == sb.range.start) return sb.top;
        if (m == sb.range.end) return sb.top + sb.height;
      }
      return mapper.yFor(m);
    }

    final axisLabels = <({String text, double y})>[
      if (!compressed)
        for (var h = 0; h <= 24; h++)
          (
            text: '${(h % 24).toString().padLeft(2, '0')}:00',
            // «00:00» конца суток — кламп к низу контента (см. Сжатый
            // ниже): device-фидбек «пропала последняя метка 00:00».
            y: h == 24 && threadBottom != null
                ? math.min(h * _pxPerHour, threadBottom)
                : h * _pxPerHour,
          )
      else
        for (final m in boundaryMoments)
          (
            text: _hm(m),
            // Метка КОНЦА дня «00:00»: сеточная позиция конца суток всегда
            // ниже контентного низа канвы (контент сжат), paintLimit её
            // обрезал — день «заканчивался в 21:30 вместо 00:00» (device-
            // фидбек). Кламп к низу контента: конец дня виден всегда.
            y: m == dayEnd && threadBottom != null
                ? math.min(yForMoment(m), threadBottom)
                : yForMoment(m),
          ),
    ];
    final labelLayout = pillLabelLayout(
      // Метки — по карточным спанам (см. labelSpans), не по растянутым
      // пилюлям: база дедупа и пилюльных меток совпадает с осевыми.
      labelSpans,
      axisLabels: axisLabels,
      pillTexts: pillTexts,
    );
    final timeLabels = [
      for (final l in labelLayout.labels)
        if (l.visible)
          (
            text:
                l.isEnd ? pillTexts[l.pillIndex].$2 : pillTexts[l.pillIndex].$1,
            y: (l.isEnd
                    ? labelSpans[l.pillIndex].bottom
                    : labelSpans[l.pillIndex].top) +
                l.dy,
          ),
    ];
    // Подавленные осевые метки: в Шкале — часовые метки (линия остаётся),
    // в Сжатом — boundary-метки (фильтруются из списка моментов).
    // Готовые (текст, y) с УПАКОВАННОЙ позицией: HoursPainter больше не
    // считает y сам (см. _paintBoundaryLabels) — упаковщик сдвинул блоки,
    // сеточный yFor расходился с пилюлями, и финальная «00:00» терялась за
    // paintLimit (device-фидбек «день заканчивается в 21:30»).
    // В Шкале boundaryMoments ПУСТ (часовые линии рисует сетка HoursPainter):
    // осевые — сам цикл h<=24 выше; раньше boundary-канал строился из пустого
    // списка — колонка Шкалы оставалась без «00:00» (device-фидбек «пропала
    // последняя метка 00:00»).
    final visibleBoundaryLabels = compressed
        ? [
            for (final (i, m) in boundaryMoments.indexed)
              if (!labelLayout.suppressedAxis.contains(i))
                (text: _hm(m), y: axisLabels[i].y),
          ]
        : [
            for (final (i, l) in axisLabels.indexed)
              if (!labelLayout.suppressedAxis.contains(i)) l,
          ];
    // Монотонность колонки времени (device-фидбек «метки перемешиваются»,
    // Шкала с разрезанными карточками): фильтр по хронологии на ОБЪЕДИНЕНИИ
    // осевых и пилюльных меток; каждый пейнтер получает СВОЙ поднабор
    // выживших (колонка одна — пейнтера два). В Сжатом НЕ применяется:
    // цепочка упаковщика монотонна по построению, а мелкие dy-сдвиги
    // дедупа легитимны (тест «метки в хронологическом порядке»).
    final personalColumnSet = compressed
        ? null
        : Set.of(
            monotonicTimeLabels([...visibleBoundaryLabels, ...timeLabels]));
    final personalBoundaryLabels = personalColumnSet == null
        ? visibleBoundaryLabels
        : [
            for (final l in visibleBoundaryLabels)
              if (personalColumnSet.contains(l)) l,
          ];
    final personalPillLabels = personalColumnSet == null
        ? timeLabels
        : [
            for (final l in timeLabels)
              if (personalColumnSet.contains(l)) l,
          ];

    // Упакованные позиции блоков сна: старт гэпа клипается к началу дня так
    // же, как в цепочке упаковщика (сон через полночь).
    final packedSleepByStart = {
      for (final sb in sleepBlocks) sb.range.start: sb,
    };
    (double, double)? packedSleepFor(SmartGap gap) {
      final cs = gap.start.isBefore(dayStart) ? dayStart : gap.start;
      final sb = packedSleepByStart[cs];
      return sb == null ? null : (sb.top, sb.height);
    }

    return Stack(
      clipBehavior: Clip.none,
      children: [
        // Слой 1: часовые линии + колонка времени (с сжатыми блоками).
        // IgnorePointer: фоновые пейнтеры не должны глотать тапы у блоков
        // под ними (default hitTest у CustomPainter возвращает true).
        Positioned.fill(
          child: IgnorePointer(
            child: CustomPaint(
              painter: HoursPainter(
                dayStart: dayStart,
                pxPerHour: _pxPerHour,
                lineColor: palette.border,
                labelColor: palette.textSecondary,
                mapper: mapper,
                // Сон в личном сжатом режиме рисует только _SleepZoneBlock:
                // блок пейнтера с серой подписью дублировал его текст.
                // События не рисуются вовсе: полупрозрачный блок на всю
                // ширину канвы становился «призраком» за карточками.
                drawCompressed: const {},
                // Умный сжатый режим: без регулярной сетки, только
                // транзиентные метки на границах блоков.
                showHourLines: !compressed,
                boundaryLabels: personalBoundaryLabels,
                // Метки/линии ниже конца контента не рисуются: канва
                // заканчивается вместе с контентом (device-фидбек).
                paintLimit: threadBottom,
                hideHourLabelsAt: compressed
                    ? [
                        for (final i in labelLayout.suppressedAxis)
                          axisLabels[i].y,
                      ]
                    // Шкала: часовые метки рисует boundary-канал (цикл
                    // h<=24, 12b) — регулярная сетка часов даёт ТЕ ЖЕ
                    // метки в тех же точках, дубли колонки (device-
                    // фидбек «в режиме шкалы метки дублируются»).
                    // Линии часов остаются.
                    : [for (final l in axisLabels) l.y],
              ),
            ),
          ),
        ),
        // Слой 2: фоновая подложка энергии (от x = 64).
        Positioned.fill(
          child: IgnorePointer(
            child: CustomPaint(
              painter: EnergyBackgroundPainter(
                dayStart: dayStart,
                pxPerHour: _pxPerHour,
                slots: plan.slots,
                borderColor: palette.border,
                mapper: mapper,
                // Слоты под free-карточками не тонируются: сквозь
                // полупрозрачную карточку и правее её края была видна
                // расплывчатая полоса энергии.
                suppressRanges: [for (final f in freeCards) f.range],
                paintLimit: threadBottom,
              ),
            ),
          ),
        ),
        // Слой 2.5: зоны сна (диагональная штриховка, без подсказок задач).
        // В сжатом режиме - тапабельные блоки (разворот/сворачивание).
        for (final gap in sleepGaps)
          _SleepZoneBlock(
            gap: gap,
            dayStart: dayStart,
            mapper: mapper,
            palette: palette,
            compressed: compressed,
            // Упакованная позиция (цепочка упаковщика Сжатого): карточки
            // сна ниже по дню иначе стояли на сетке и наезжали на
            // упакованных соседей (device-фидбек «карточки накладываются»).
            packedTop: packedSleepFor(gap)?.$1,
            packedHeight: packedSleepFor(gap)?.$2,
            onToggle: compressed
                ? () => setState(() {
                      final key = TimelineCoordinateMapper.keyFor(
                        CompressOrigin.sleep,
                        gap.start,
                      );
                      if (!_expandedSegments.add(key)) {
                        _expandedSegments.remove(key);
                      }
                    })
                : null,
          ),
        // Слой 3: ось жизни на x = 58.
        Positioned.fill(
          child: IgnorePointer(
            child: CustomPaint(
              painter: LifeAxisPainter(
                dayStart: dayStart,
                pxPerHour: _pxPerHour,
                slots: plan.slots,
                mapper: mapper,
                widthFree: 5.0,
                widthBusy: 5.0,
                // Многоцветный градиент нити по состояниям (сон/усталость/
                // голод/бодрость), остановки на каждый час.
                threadStops: _threadStops(
                  resolved.usersById[widget.repository.me.id]!,
                  _sleepRangeOf(sleepGaps),
                ),
                // Пилюли событий на оси (Pill Nodes) с иконками в головке:
                // solid, у капсулы свой цвет (сейчас — домен, позже —
                // категория задачи).
                pills: [
                  for (final ref in dayRefs)
                    (
                      ref.timeRange!,
                      _nodeColor(ref, resolved),
                      _threadIcon(ref, masked: false),
                    ),
                ],
                // «Нужен исполнитель» — ореол вокруг пилюли.
                attentionKeys: _attentionKeys(dayRefs),
                // Мини-капсулы prep-буферов на оси — тот же цвет события.
                // Второй TimeRange — диапазон события: prep-капсула читает
                // упакованную геометрию по range-ключу своего события.
                prepPills: [
                  for (final ref in dayRefs)
                    if (ref.prepBuffer != null &&
                        ref.prepBuffer!.duration > Duration.zero)
                      (
                        TimeRange(
                          start: ref.timeRange!.start
                              .subtract(ref.prepBuffer!.duration),
                          end: ref.timeRange!.start,
                        ),
                        ref.timeRange!,
                        _nodeColor(ref, resolved),
                      ),
                ],
                // Зоны пересечения пилюль (движок коллизий «Шкалы»):
                // общая область коллизии — контрастно противоположный цвет.
                collisionZones: collisionZones,
                // Подписи времени у пилюль: готовая раскладка с экрана —
                // дубли с осевыми метками подавлены, близкие развезены.
                labelColor: palette.textSecondary,
                timeLabels: personalPillLabels,
                // Нить обрывается на нижней границе последнего контента.
                threadBottom: threadBottom,
                // Пунктир от «сейчас» вниз: будущее — только прогноз
                // (device-фидбек «линию состояния пунктиром»).
                nowMoment: now,
              ),
            ),
          ),
        ),
        // Слой 3.5: триггер шторки состояний — невидимая узкая зона градиентной
        // нити на оси (28px вокруг x=58). Лежит ПОД карточками: тап по нити
        // открывает состояния, тапы по карточкам работают как раньше.
        Positioned(
          left: TimelineGeometry.axisX - 14,
          top: 0,
          width: 28,
          height: canvasHeight,
          child: GestureDetector(
            behavior: HitTestBehavior.opaque,
            onTap: () => _showStatesSheet(
              resolved,
              userId: widget.repository.me.id,
              palette: palette,
            ),
          ),
        ),
        // Слой 4: умные окна (плашки между карточками).
        for (final gap in gaps)
          _SmartGapBlock(
            gap: gap,
            dayStart: dayStart,
            pxPerHour: _pxPerHour,
            mapper: mapper,
            palette: palette,
            // Плашка предпросмотра показывает первую задачу бэклога,
            // полный список - по тапу в шторке.
            suggestedTask: _suggestTasksFor(gap, resolved).isEmpty
                ? null
                : _suggestTasksFor(gap, resolved).first,
            onAddTask: (_) => _showTaskPicker(gap),
          ),
        // Слой 4.5: free-карточки свободного времени (gap ≥ 30 мин) —
        // та же единая высота, muted, БЕЗ пилюли на оси, не кликается
        // (Positioned — прямой ребёнок канвы Stack, гоч §8). Левый край —
        // как у карточек событий (contentLeft − badgeSize/2 + 1): прежний
        // left (contentLeft − axisX) ставил карточку на 43px левее — она
        // наезжала на нить состояний (device-фидбек).
        for (final free in freeCards)
          Positioned(
            left: TimelineGeometry.contentLeft -
                TimelineGeometry.badgeSize / 2 +
                1,
            top: free.top,
            height: free.height,
            child: SizedBox(
              width: MediaQuery.of(context).size.width -
                  TimelineGeometry.contentLeft -
                  TimelineGeometry.contentRight,
              child: _FreeTimeCard(
                range: free.range,
                palette: palette,
                // «+ Задача» со смарт-облака переехало на карточку (item 6).
                onAddTask: () => _showTaskPicker(
                  SmartGap(
                    start: free.range.start,
                    end: free.range.end,
                    kind: SmartGapKind.focus,
                    title: 'Свободно',
                  ),
                ),
              ),
            ),
          ),
        // Слой 5: prep-буферы + карточки событий + бейджи на оси.
        // Только события, пересекающие просматриваемый день: resolved может
        // содержать ноды соседних дней (например, вечер воскресенья), их
        // yFor клампится в 0 и их карточка-каркас накрывает верх канвы.
        for (final ref in resolved.schedulables)
          if (ref.timeRange != null &&
              !ref.timeRange!.end.isBefore(dayStart) &&
              !ref.timeRange!.start.isAfter(
                dayStart.add(const Duration(hours: 24)),
              ))
            _EventBlock(
              node: ref,
              dayStart: dayStart,
              pxPerHour: _pxPerHour,
              mapper: mapper,
              palette: palette,
              usersById: resolved.usersById,
              domainsById: resolved.domainsById,
              geoTasks: _geoTasksFor(resolved, ref),
              visibility: null,
              // Тап по карточке ВСЕГДА открывает шторку деталей (device-
              // фидбек: разворот по тапу работал только на «Репетициии
              // группы» (>90 мин), остальные карточки открывали шторку —
              // шторка и есть правильное поведение, карточку не удлинять).
              onTap: () => _showEventDetails(ref, resolved),
              onToggleExpanded: null,
              onNotificationTap: () => _showPolicyEditor(ref),
            ),
        // Линия «сейчас»: сама тикает (30 с) — позиция следует реальному
        // времени между пересборками экрана. Координаты — те же, что у
        // карточек и пейнтеров (mapper.yFor, день начинается с y=0).
        // Рисуется ДО тап-целей «!» (item 8, iter. 4): линия — фоновая
        // графика, её точка у зоны 16:00 не должна перекрывать тап-цель;
        // сам «!» (пейнтер) поверх неё не перекрашивается — точка остаётся
        // красной, зона рисуется раньше и ниже в z-порядке стека.
        _NowLine(
          yFor: (m) => packedNowY(
            m,
            eventRanges: [for (final ref in dayRefs) ref.timeRange!],
            pillSpans: pillSpans,
            freeCards: [
              for (final f in freeCards) (f.range, f.top, f.height),
            ],
            mapper: mapper,
          ),
          dayStart: dayStart,
          left: TimelineGeometry.bgLeft,
          withDot: true,
          dotBorderColor: palette.background,
          paintLimit: threadBottom,
        ),
        // Слой 5.5: тап-цели иконок «!» зон коллизий. Слой ПОВЕРХ карточек
        // (список детей Stack: позже = выше) — тап по «!» приоритетнее тапа
        // по карточке/пилюле. Порядок вложенности строго Positioned →
        // GestureDetector (AGENTS.md §8: ParentData проходит только через
        // компонентные виджеты). Сам «!» рисует LifeAxisPainter внутри зоны;
        // здесь — невидимая тап-зона по координатам зоны (мин. 24×24,
        // центрирована на зоне).
        for (final (zi, zone) in collisionZones.indexed)
          if (zone.pillKeys.length >= 2)
            Positioned(
              key: ValueKey('conflict-zone-$zi'),
              left: TimelineGeometry.axisX - 12,
              top: math.max(0, (zone.top + zone.bottom) / 2 - 12),
              width: math.max(zone.width, 24),
              height: math.max(zone.bottom - zone.top, 24),
              child: GestureDetector(
                behavior: HitTestBehavior.opaque,
                onTap: () => _showConflictResolveSheet(
                  resolved,
                  palette: palette,
                  zone: zone,
                ),
              ),
            ),
        // Слой 9: оверлей соседнего дня бесшовного листа (item 7) — за
        // границей дня, viewport режет до reveal (rubber-band вывозит обе
        // канвы за палец). Последний ребёнок: добавление в конец списка
        // сохраняет элементы существующих детей (драг живёт).
        if (neighborOverlay != null) neighborOverlay,
      ],
    );
  }

  /// Групповой режим: параллельные градиентные нити всех участников + сквозные
  /// окна синхронизации + карточки только выбранного участника.
  ///
  /// Геометрия: колонка времени [TimelineGeometry.timeAxisWidth], нити в
  /// колонках [TimelineGeometry.trackColumnWidth]; центр i-й нити =
  /// axisX + i * trackColumnWidth — центр крайней нити совпадает с центром
  /// личной пилюли (одинаковый отступ от края, device-фидбек A15). Шапка
  /// аватаров синхронизирована с той же сеткой.
  ///
  /// Раскладка — ЕДИНЫЙ пайплайн с личным режимом (device-фидбек «сделать
  /// все также как мы отполировали для личного режима»): [mapper] приходит
  /// УПАКОВАННЫМ (Сжатый — курсор упаковщика; Шкала — оверрайды движка
  /// коллизий), пилюли нитей и карточки выбранного читают одни и те же
  /// layoutForRange — положение карточки совпадает с пилюлей пиксель-в-
  /// пиксель, наездов карточек нет.
  Widget _buildGroupCanvas(
    ResolvedContext resolved,
    TimelinePlan plan,
    TimelinePalette palette,
    TimelineCoordinateMapper mapper, {
    required _GroupThreadsData threads,
    required List<CollisionZone> zones,
    required List<_FreeCardLayout> freeCards,
    required double canvasHeight,
    required List<_SleepBlock> sleepBlocks,
    // Пер-нитные мапперы растяжки (Сжатый, group): пилюли/капсулы нити
    // едут по растяжкам ЕЁ пар; null у нити — общий маппер.
    required List<TimelineCoordinateMapper?> threadMappers,
  }) {
    final compressed = _scaleMode == TimelineScaleMode.compressed;
    final dayStart = _dayStart();
    // Конец дня: фильтр иконок пилюль — тот же, что в _collectGroupThreads
    // (_refOnDay), чтобы иконки не разъезжались с капсулами нитей.
    final dayEnd = dayStart.add(const Duration(hours: 24));
    final now = DateTime.now();
    // Высота канвы (включая прибавку упаковщика) — высота зоны нитей:
    // пейнтеры и тап-цели нитей покрывают весь упакованный контент.
    final dayHeight = canvasHeight;
    final participants = threads.participants;

    // Пилюльные спаны всех событий домена — общая геометрия с карточками
    // (та же функция [drawnPillSpans], что в личном режиме): «сейчас»,
    // boundary-метки и пилюли нитей едут по одним Y.
    final dayRefs = _visibleDayRefs(resolved);
    final pillSpans = drawnPillSpans(
      mapper: mapper,
      dayStart: dayStart,
      pxPerHour: _pxPerHour,
      ranges: [for (final ref in dayRefs) ref.timeRange!],
    );
    // Низ контента дня группы: нить обрезается вместе с ним, как на
    // личной канве (threadBottom пейнтера) — device-фидбек A15 «нити
    // группы не должны уходить ниже карточек». Пустой контент — 24:00.
    double groupContentBottom = 0;
    for (final span in pillSpans) {
      groupContentBottom = math.max(groupContentBottom, span.bottom);
    }
    for (final ref in dayRefs) {
      final l = mapper.layoutForRange(ref.timeRange!);
      groupContentBottom = math.max(groupContentBottom, l.top + l.height);
    }
    for (final f in freeCards) {
      groupContentBottom = math.max(groupContentBottom, f.top + f.height);
    }
    for (final sb in sleepBlocks) {
      groupContentBottom = math.max(groupContentBottom, sb.top + sb.height);
    }
    for (final gap
        in plan.smartGaps.where((g) => g.kind == SmartGapKind.sleep)) {
      // Сетка — fallback (упаковщик мог не дойти до сна: Шкала, пустая
      // упаковка).
      groupContentBottom = math.max(groupContentBottom, mapper.yFor(gap.end));
    }
    final double? groupThreadBottom =
        groupContentBottom > 0 ? groupContentBottom : null;
    // Спаны меток = карточные границы (как на личной канве, см. там):
    // растянутая пилюля уводила конец ниже старта следующего события.
    final labelSpans = <({double top, double bottom})>[];
    for (var i = 0; i < dayRefs.length; i++) {
      final l = mapper.layoutForRange(dayRefs[i].timeRange!);
      labelSpans.add((
        top: math.max(pillSpans[i].top, l.top),
        // Время-истинная пилюля (классическая prep-коллизия) и расширенная
        // (prep-стопка): низ пилюли — честный момент времени.
        bottom: l.pillExtended || l.pillTimeTrue
            ? pillSpans[i].bottom
            : math.min(pillSpans[i].bottom, l.bottom),
      ));
    }
    double yForMoment(DateTime m) {
      for (var i = 0; i < dayRefs.length; i++) {
        final ref = dayRefs[i];
        final tr = ref.timeRange!;
        if (m == tr.start) return labelSpans[i].top;
        if (m == tr.end) return labelSpans[i].bottom;
        // Prep-буфер: верх prep-ПИЛЮЛИ — транзиент «18:20» (классическая
        // prep-коллизия — время-истинная головка; prep-стопка — верх
        // prep-карточки).
        final pr = ref.prepBuffer;
        if (pr != null &&
            pr.duration > Duration.zero &&
            m == tr.start.subtract(pr.duration)) {
          final l = mapper.layoutForRange(tr);
          return l.prepPillTop ?? l.prepTop ?? labelSpans[i].top;
        }
      }
      for (final f in freeCards) {
        if (m == f.range.start) return f.top;
        if (m == f.range.end) return f.top + f.height;
      }
      // Сон — упакованные блоки (сон — полноправный блок цепочки упаковки,
      // сеточный yFor расходился с карточками сна).
      for (final sb in sleepBlocks) {
        if (m == sb.range.start) return sb.top;
        if (m == sb.range.end) return sb.top + sb.height;
      }
      return mapper.yFor(m);
    }

    // Дедуп меток времени колонки (device-фидбек «наложения меток времени
    // слева») — ТА ЖЕ раскладка pillLabelLayout, что на личной канве:
    // видимость, dy-сдвиг, подавление осевых по совпадению текста.
    // Осевые моменты Сжатого — границы нарисованных блоков (_drawnBoundaryMoments),
    // «Шкала» — регулярные часы. Метки КОНЦА дня «00:00» клампятся к низу
    // контента (гоч §8): сеточный конец суток всегда за канвой.
    final pillTexts = [
      for (final ref in dayRefs)
        (_hm(ref.timeRange!.start), _hm(ref.timeRange!.end)),
    ];
    final drawnBoundaries = compressed
        ? _drawnBoundaryMoments(
            resolved,
            plan,
            dayRefs,
            freeCards: freeCards,
            sleepBlocks: sleepBlocks,
            dayStart: dayStart,
            dayEnd: dayEnd,
          )
        : const <DateTime>[];
    final groupAxisLabels = <({String text, double y})>[
      if (!compressed)
        for (var h = 0; h <= 24; h++)
          (
            text: '${(h % 24).toString().padLeft(2, '0')}:00',
            // «00:00» конца суток — кламп к низу канвы: сеточные сутки
            // всегда заканчиваются по контентному низу (device-фидбек
            // «пропала последняя метка 00:00»).
            y: math.min(h * _pxPerHour, dayHeight),
          )
      else
        for (final m in drawnBoundaries)
          (
            text: _hm(m),
            y: m == dayEnd ? math.min(yForMoment(m), dayHeight) : yForMoment(m),
          ),
    ];
    final labelLayout = pillLabelLayout(
      // Метки — по карточным спанам (см. labelSpans), как на личной канве.
      labelSpans,
      axisLabels: groupAxisLabels,
      pillTexts: pillTexts,
    );
    // Метки пилюль (видимые, со сдвигом dy) + не подавленные осевые —
    // HoursPainter рисует все в колонке времени (метки пилюль на личной
    // рисует LifeAxisPainter, у группы ось колонки — этот же пейнтер).
    final groupPillTimeLabels = [
      for (final l in labelLayout.labels)
        if (l.visible)
          (
            text:
                l.isEnd ? pillTexts[l.pillIndex].$2 : pillTexts[l.pillIndex].$1,
            y: (l.isEnd
                    ? labelSpans[l.pillIndex].bottom
                    : labelSpans[l.pillIndex].top) +
                l.dy,
          ),
    ];
    // В Шкале drawnBoundaries ПУСТ (часовые рисует сетка) — осевые берём
    // из groupAxisLabels (см. личную канву): иначе колонка группы без «00:00».
    final groupAxisBoundaryLabels = compressed
        ? [
            for (final (i, m) in drawnBoundaries.indexed)
              if (!labelLayout.suppressedAxis.contains(i))
                (text: _hm(m), y: groupAxisLabels[i].y),
          ]
        : [
            for (final (i, l) in groupAxisLabels.indexed)
              if (!labelLayout.suppressedAxis.contains(i)) l,
          ];
    // Ширина зоны нитей: от 0 до правого края последней колонки. Центр
    // крайней нити = axisX — левый край её пилюли совпадает с личной
    // (axisX − pillWidth/2 = 43): device-фидбек A15 «крайняя левая линия
    // группы — на том же отступе от края, что личная». Прежняя сетка
    // timeAxisWidth + i*tw + tw/2 ставила центр на 70 → пилюля на 55.
    final threadsWidth = TimelineGeometry.axisX +
        (participants.length - 0.5) * TimelineGeometry.trackColumnWidth;

    double threadCenter(int i) =>
        TimelineGeometry.axisX + i * TimelineGeometry.trackColumnWidth;

    // Зоны коллизий на нитях: зоны ЕДИНОГО пайплайна (Сжатый — упаковщик
    // с per-thread растяжкой, Шкала — движок коллизий), отфильтрованные
    // по нити: зона рисуется на нити, если ОБА её события там живут
    // (device-фидбек «показывать коллизии между пилюлями как в личном»).
    // Раньше зоны строились здесь из нарисованных капсул — при растяжке
    // пилюль упаковщиком (Сжатый) капсулы расходились с карточками, и
    // линзы выглядели рвано; prep-коллизии упаковщик уже включил в пары
    // растяжки (prep ∩ предыдущее событие), отдельных prep-зон не нужно.
    // Ключ события — range-ключ keyForRange: события с равными стартами
    // (Звонок 15:00 / Сведение 15:00) делили ключ, зона приписывалась
    // чужой нити, шторка показывала чужие заголовки.
    final refByKey = <String, SchedulableRef>{
      for (final ref in dayRefs)
        TimelineCoordinateMapper.keyForRange(
            CompressOrigin.event, ref.timeRange!): ref,
    };
    final keyThreads = <String, Set<int>>{};
    for (var i = 0; i < participants.length; i++) {
      for (final ref in dayRefs) {
        if (!_nodeOnThread(ref, participants[i].id)) continue;
        keyThreads
            .putIfAbsent(
              TimelineCoordinateMapper.keyForRange(
                  CompressOrigin.event, ref.timeRange!),
              () => <int>{},
            )
            .add(i);
      }
    }
    bool zoneOnThread(CollisionZone zone, int i) =>
        zone.pillKeys.every((k) => keyThreads[k]?.contains(i) ?? false);
    final threadZones = <List<CollisionZone>>[
      for (var i = 0; i < participants.length; i++)
        [
          for (final zone in zones)
            if (zone.pillKeys.length == 2 &&
                refByKey.containsKey(zone.pillKeys[0]) &&
                refByKey.containsKey(zone.pillKeys[1]) &&
                zoneOnThread(zone, i))
              zone,
        ],
    ];
    // Связи общих задач (participantIds > 1): тонкая линия на «шее» пилюль
    // между соседними нитями, где событие нарисовано (device-фидбек «пилюли
    // на нескольких нитях связаны между собой»). Скрытое событие связывается
    // серым — цвет скрытого не светим.
    final sharedLinks = <ThreadPillLink>[];
    for (final ref in dayRefs) {
      final tr = ref.timeRange!;
      final threadIdx = <int>[
        for (var i = 0; i < participants.length; i++)
          if (_nodeOnThread(ref, participants[i].id)) i,
      ];
      if (threadIdx.length < 2) continue;
      // «Шея» пилюли: ниже головки с иконкой (pillMinHeight от верха) —
      // линия не задевает иконку. Y — по готовому спану пилюли (та же
      // геометрия [drawnPillSpans], что рисует нить).
      final spanIdx = dayRefs.indexOf(ref);
      final y =
          (spanIdx >= 0 ? pillSpans[spanIdx].top : mapper.yFor(tr.start)) +
              TimelineGeometry.pillMinHeight;
      final masked = slotVisibilityFor(ref, domainId: _pageDomainOf(resolved)?.id ?? '') !=
          SlotVisibility.full;
      final color = masked
          ? palette.textSecondary
          : _nodeColor(ref, resolved);
      for (var k = 0; k + 1 < threadIdx.length; k++) {
        sharedLinks.add(ThreadPillLink(
          fromX: threadCenter(threadIdx[k]),
          toX: threadCenter(threadIdx[k + 1]),
          y: y,
          color: color.withValues(alpha: 0.8),
        ));
      }
    }

    Widget threadsZone = Stack(
      clipBehavior: Clip.none,
      children: [
        // Часовые линии + подписи. В групповом сжатом режиме блоки на нитях
        // рисуются БЕЗ текстовых подписей: колонка нитей - зона нитей, текст
        // дублировал карточки справа (drawCompressed: {}). Boundary-метки —
        // по УПАКОВАННЫМ позициям (гоч §8: сеточный yFor расходится с
        // упакованными пилюлями).
        Positioned.fill(
          child: IgnorePointer(
            child: CustomPaint(
              painter: HoursPainter(
                dayStart: dayStart,
                pxPerHour: _pxPerHour,
                lineColor: palette.border,
                labelColor: palette.textSecondary,
                mapper: mapper,
                drawCompressed: compressed
                    ? const <CompressOrigin>{}
                    : const {
                        CompressOrigin.sleep,
                        CompressOrigin.event,
                        CompressOrigin.freeGap,
                      },
                showHourLines: !compressed,
                // Метки колонки времени: не подавленные осевые + метки
                // пилюль (дедуп pillLabelLayout, как на личной канве).
                // СЛИЯНИЕ с сортировкой по Y: осевые уже хронологичны,
                // метки пилюль вставляются на место СВОЕГО момента — иначе
                // конкатенация давала «16:20» (конец звонка 15:00–16:20)
                // после осевой «16:00» (device-фидбек «18:45 после 19:00»,
                // группа). В Шкале осевые часы рисует сам HoursPainter —
                // подавленные часовые метки скрываются через hideHourLabelsAt.
                // Монотонность — только Шкала (в Сжатом цепочка упаковщика
                // монотонна, дедуп-сдвиги легитимны; сортировка по Y).
                boundaryLabels: compressed
                    ? ([...groupAxisBoundaryLabels, ...groupPillTimeLabels]
                      ..sort((a, b) => a.y.compareTo(b.y)))
                    : monotonicTimeLabels(
                        [
                          ...groupAxisBoundaryLabels,
                          ...groupPillTimeLabels,
                        ],
                      ),
                hideHourLabelsAt: compressed
                    ? [
                        for (final i in labelLayout.suppressedAxis)
                          groupAxisLabels[i].y,
                      ]
                    // Шкала: см. личный канал — часовые метки рисует
                    // boundary-канал, регулярную сетку меток прячем.
                    : [for (final l in groupAxisLabels) l.y],
              ),
            ),
          ),
        ),
        // Нити участников: градиент по состояниям + капсулы занятости.
        // До «сейчас» сплошная (факт), после - пунктир 0.55 (прогноз).
        // Кликабельна вся вертикальная колонка нити (32px на всю высоту дня).
        for (var i = 0; i < participants.length; i++)
          Positioned(
            left: threadCenter(i) - TimelineGeometry.trackColumnWidth / 2,
            top: 0,
            width: TimelineGeometry.trackColumnWidth,
            height: dayHeight,
            child: GestureDetector(
              behavior: HitTestBehavior.opaque,
              onTapUp: (details) {
                final tappedSeg = mapper.segmentAt(details.localPosition.dy);
                final isFuture = tappedSeg?.start.isAfter(now) ?? false;
                if (isFuture) {
                  _showForecastSheet(participants[i], resolved, now);
                }
                setState(() => _selectedUserId = participants[i].id);
              },
              child: CustomPaint(
                painter: ParticipantThreadPainter(
                  dayStart: dayStart,
                  pxPerHour: _pxPerHour,
                  stops: _threadStops(
                    participants[i],
                    threads.sleepByUser[participants[i].id],
                  ),
                  capsules: threads.capsByUser[participants[i].id] ?? const [],
                  hatchColor: palette.textSecondary.withValues(alpha: 0.35),
                  // «Нужен исполнитель» — ореол вокруг пилюли этой нити.
                  attentionKeys: _attentionKeys([
                    for (final ref in resolved.schedulables)
                      if (_nodeOnThread(ref, participants[i].id))
                        if (_refOnDay(ref, dayStart, dayEnd)) ref,
                  ]),
                  nowMoment: now,
                  // Пер-нитный маппер: пилюли этой нити едут по растяжкам
                  // ЕЁ пар (общий маппер тянул растяжку чужой пары на все
                  // нити — она накрывала prep-капсулы, device-фидбек
                  // «скрываются prep-пилюли»).
                  mapper: i < threadMappers.length
                      ? (threadMappers[i] ?? mapper)
                      : mapper,
                  columnCenterX: TimelineGeometry.trackColumnWidth / 2,
                  // Зоны коллизий этой нити: честное пересечение пилюль
                  // + «!», иконки спускаются ниже зоны (device-фидбек
                  // «сдвинуть иконку ниже пересечения»); тап-цель — ниже.
                  collisionZones: threadZones[i],
                  // Активная нить заметно толще: 5px свободно / 9px занято;
                  // остальные - тонкие 2.5 / 5.
                  widthFree: participants[i].id == _selectedUserId ? 5.0 : 2.5,
                  widthBusy: participants[i].id == _selectedUserId ? 9.0 : 5.0,
                  // Пилюли на ВСЕХ нитях, одинаковые с личным экраном —
                  // пилюли других участников не сжимаются в узкие полосы
                  // (device-фидбек). Толстой остаётся только нить выбранного.
                  pillWidth: TimelineGeometry.pillWidth,
                  // Иконки пилюль, параллельно capsByUser: на скрытых
                  // (masked) — «глаз закрыт» (скрыто/недоступно),
                  // на обычных — иконка события (device-фидбек: «на серых
                  // штрихованных пилюлях нужна иконка (скрыто/недоступно)»).
                  // Фильтр дня — ТОТ же, что в _collectGroupThreads:
                  // расхождение фильтров сдвигало иконки на чужие капсулы.
                  icons: [
                    for (final ref in resolved.schedulables)
                      if (_nodeOnThread(ref, participants[i].id))
                        if (_refOnDay(ref, dayStart, dayEnd))
                          _threadIcon(
                            ref,
                            masked: slotVisibilityFor(
                                      ref,
                                      domainId: _pageDomainOf(resolved)?.id ??
                                          '',
                                    ) !=
                                    SlotVisibility.full,
                          ),
                  ],
                  // Мини-капсулы prep-буферов — на ВСЕХ нитях (device-
                  // фидбек: «все prep пилюли отображались всегда,
                  // независимо от того, какой пользователь выбран»).
                  // Скрытые события рисуют капсулу цветом маскировки
                  // (цвет приходит из _collectGroupThreads).
                  prepCapsules:
                      threads.prepByUser[participants[i].id] ?? const [],
                  // Скрытые события выделенной нити — полные пилюли, но
                  // серым с диагональной штриховкой (device-фидбек).
                  maskedColor: palette.textSecondary,
                  // Нить — по контентный низ дня (не до 24:00), как на
                  // личной канве (device-фидбек A15).
                  threadBottom: groupThreadBottom,
                ),
              ),
            ),
          ),
        // Связки общих задач (participantIds > 1): тонкая линия на «шее»
        // пилюль между нитями, где событие нарисовано. Поверх нитей,
        // без хит-теста (device-фидбек «пилюли на нескольких нитях
        // связаны между собой»).
        Positioned.fill(
          child: IgnorePointer(
            child: CustomPaint(painter: ThreadLinksPainter(links: sharedLinks)),
          ),
        ),
        // Тап-цели «!» зон коллизий на нитях (device-фидбек «показывать
        // коллизии между пилюлями как в личном + шторка»): позиция — центр
        // колонки нити, ширина зоны. Шторка с текстом согласования.
        for (final (zi, zone) in [
          for (var i = 0; i < participants.length; i++)
            for (final zone in threadZones[i]) (i, zone),
        ].indexed)
          Positioned(
            key: ValueKey('group-conflict-zone-$zi'),
            left: threadCenter(zone.$1) - math.max(zone.$2.width, 24) / 2,
            top: math.max(0, (zone.$2.top + zone.$2.bottom) / 2 - 12),
            width: math.max(zone.$2.width, 24),
            height: math.max(zone.$2.bottom - zone.$2.top, 24),
            child: GestureDetector(
              behavior: HitTestBehavior.opaque,
              onTap: () => _showConflictResolveSheet(
                resolved,
                palette: palette,
                zone: zone.$2,
                groupContext: true,
              ),
            ),
          ),
      ],
    );

    final needsHScroll = threadsWidth > MediaQuery.of(context).size.width - 40;
    if (needsHScroll) {
      threadsZone = SizedBox(
        width: threadsWidth,
        child: threadsZone,
      );
    }

    // Карточки выбранного участника (справа от нитей).
    final selectedId = _selectedUserId ?? widget.repository.me.id;
    // Расстояние карточки от нити — как на личной странице: визуальный
    // край карточки (Positioned.left + внутренний margin 12) на 6px правее
    // края пилюли крайней нити (личный: box 67 + 12 = 79, пилюля до 73).
    // Крайняя нить: центр axisX + (n-1)*tw, правый край пилюли
    // = threadsWidth - 1 → cardsLeft = threadsWidth - 7.
    final cardsLeft = threadsWidth - 7;
    // Ширина карточек: вся ширина правее нитей (минимум 240), как в личном
    // режиме карточка тянется до правого края.
    final cardWidth = math.max(
      240.0,
      MediaQuery.of(context).size.width -
          cardsLeft -
          TimelineGeometry.contentRight,
    );

    return Stack(
      clipBehavior: Clip.none,
      children: [
        // Зона нитей.
        Positioned(
          left: 0,
          top: 0,
          height: dayHeight,
          child: needsHScroll
              ? SingleChildScrollView(
                  scrollDirection: Axis.horizontal,
                  physics:
                      _pinching ? const NeverScrollableScrollPhysics() : null,
                  child: threadsZone,
                )
              : SizedBox(
                  width: threadsWidth.clamp(0.0, double.infinity),
                  child: threadsZone,
                ),
        ),
        // Карточки выбранного участника - правее зоны нитей. Геометрия Y —
        // из УПАКОВАННОГО маппера/движка (та же, что у пилюль и у личных
        // карточек), свободные куски — из [freeCards] раскладки _buildTimeline.
        ..._groupCards(
          resolved: resolved,
          palette: palette,
          selectedId: selectedId,
          dayStart: dayStart,
          mapper: mapper,
          cardsLeft: cardsLeft,
          cardWidth: cardWidth,
          sleepGaps: plan.smartGaps.where((g) => g.kind == SmartGapKind.sleep),
          sleepBlocks: sleepBlocks,
          freeCards: freeCards,
        ),
        // Линия «сейчас» на ВСЮ канву (device-фидбек «красная линия — как
        // на личной»): тикает сама (30 с), УПАКОВАННЫЙ маппинг packedNowY
        // (гоч §8). Точка-маячок в колонке времени; линия проходит и через
        // карточки, как на личной странице. PaintLimit = низ контента.
        _NowLine(
          yFor: (m) => packedNowY(
            m,
            eventRanges: [for (final ref in dayRefs) ref.timeRange!],
            pillSpans: pillSpans,
            freeCards: [
              for (final f in freeCards) (f.range, f.top, f.height),
            ],
            mapper: mapper,
          ),
          dayStart: dayStart,
          left: 0,
          withDot: true,
          dotBorderColor: palette.background,
          paintLimit: dayHeight,
        ),
      ],
    );
  }

  /// Градиент нити участника: indigo (сон) / изумруд (бодрость) / янтарь
  /// (усталость) / коралл (голод) - остановки на каждый час суток.
  List<ThreadStop> _threadStops(User user, TimeRange? sleepRange) {
    final (fatigue, lastMeal) = _statusInputs(user);
    return [
      for (var h = 0; h <= 24; h++)
        ThreadStop(
          h,
          _statusColorAt(
            _dayStart().add(Duration(hours: h)),
            sleepRange,
            fatigue: fatigue,
            lastMeal: lastMeal,
          ),
        ),
    ];
  }

  /// Диапазон первой зоны сна дня (для статусного цвета) или null.
  TimeRange? _sleepRangeOf(List<SmartGap> sleepGaps) => sleepGaps.isEmpty
      ? null
      : TimeRange(start: sleepGaps.first.start, end: sleepGaps.first.end);

  /// События, пересекающие просматриваемый день: resolved может содержать
  /// ноды соседних дней, их координаты клампятся в верхний край канвы.
  List<SchedulableRef> _visibleDayRefs(ResolvedContext resolved) {
    final dayStart = _dayStart();
    final dayEnd = dayStart.add(const Duration(hours: 24));
    return [
      for (final ref in resolved.schedulables)
        if (ref.timeRange != null &&
            !ref.timeRange!.end.isBefore(dayStart) &&
            !ref.timeRange!.start.isAfter(dayEnd))
          ref,
    ];
  }

  /// Нода видна на нити участника: своя, расшаренная (parents[userId]) или
  /// общая задача с этим участником в participantIds (device-фидбек
  /// «общие задачи — пилюли на нескольких нитях, связаны между собой»).
  /// Нода домена с хозяевами (SchedulableRef.owners: исполнитель, если
  /// назван, иначе участники) - только на нитях хозяев: зритель не занят
  /// чужой задачей (правило - SchedulableRef.onThread).
  static bool _nodeOnThread(SchedulableRef ref, String userId) =>
      ref.onThread(userId);

  /// Цвет ноды на канве: «нужен исполнитель» (время стоит, исполнитель не
  /// назван) - янтарь статусной палитры (нужно действие - как голод и
  /// дедлайн ближе суток), прочее - цвет домена.
  static Color _nodeColor(SchedulableRef ref, ResolvedContext resolved) =>
      ref.needsExecutor
          ? TimelinePalette.statusHunger
          : domainColorFor(
              ref.model,
              resolved.domainsById,
              TimelinePalette.accent,
              domainIds: ref.domainIds,
            );

  /// Иконка пилюли нити: скрытая - «глаз закрыт», «нужен исполнитель» -
  /// поручение, прочее - иконка события.
  static IconData _threadIcon(SchedulableRef ref, {required bool masked}) =>
      masked
          ? Icons.visibility_off_outlined
          : ref.needsExecutor
              ? Icons.assignment_ind_outlined
              : badgeIconFor(ref.model);

  /// Range-ключи пилюль «нужен исполнитель» среди [refs] - для ореола.
  static Set<String> _attentionKeys(Iterable<SchedulableRef> refs) => {
        for (final ref in refs)
          if (ref.needsExecutor)
            TimelineCoordinateMapper.keyForRange(
                CompressOrigin.event, ref.timeRange!),
      };

  /// Событие попадает на канву рассматриваемого дня: окно резолвера
  /// ([dayStart]−4ч..+28ч) шире суток, и без этого фильтра события соседних
  /// суток рисовались пилюлями на ЧУЖИХ местах — layoutForRange отдаёт
  /// событию до начала дня top=0 (клэмп yFor) с реальномасштабной высотой
  /// (вне сжатых сегментов heightForRange считает по pxPerHour): пилюля
  /// «болталась» поверх сна и не совпадала ни с карточками, ни с осью
  /// (device-фидбек «пилюли неконтролируемо болтаются», A15).
  static bool _refOnDay(
      SchedulableRef ref, DateTime dayStart, DateTime dayEnd) {
    final tr = ref.timeRange;
    return tr != null &&
        !tr.end.isBefore(dayStart) &&
        !tr.start.isAfter(dayEnd);
  }

  /// Есть ли у момента [m] НАРИСОВАННАЯ граница блока: событие, free-
  /// карточка, блок сна или край дня. Осевые метки Сжатого строятся только
  /// из таких моментов — границы свободных гэпов плана, не совпавшие ни с
  /// одним блоком (план режет свободное время иначе, чем
  /// freeTimeIntervals), фантомны: на упакованной канве они указывают в
  /// пустоту, и две осевые в 2px друг от друга сдвигали пилюльные метки
  /// до срабатывания дедупа по тексту — время задваивалось (A15).
  bool _isDrawnBoundary(
    DateTime m,
    List<SchedulableRef> dayRefs, {
    required List<_FreeCardLayout> freeCards,
    required List<_SleepBlock> sleepBlocks,
    required DateTime dayStart,
    required DateTime dayEnd,
  }) {
    if (m == dayStart || m == dayEnd) return true;
    for (final ref in dayRefs) {
      final tr = ref.timeRange!;
      if (m == tr.start || m == tr.end) return true;
      // Prep-буфер: верх prep-карточки — нарисованная граница
      // (метка транзиента «18:20» в prep-стопке).
      final pr = ref.prepBuffer;
      if (pr != null &&
          pr.duration > Duration.zero &&
          m == tr.start.subtract(pr.duration)) {
        return true;
      }
    }
    for (final f in freeCards) {
      if (m == f.range.start || m == f.range.end) return true;
    }
    for (final sb in sleepBlocks) {
      if (m == sb.range.start || m == sb.range.end) return true;
    }
    return false;
  }

  /// Осевые моменты Сжатого: кандидаты [_boundaryMoments] + границы
  /// free-карточек, отфильтрованные до нарисованных границ
  /// ([_isDrawnBoundary]), отсортированные. Личная и групповая канвы.
  List<DateTime> _drawnBoundaryMoments(
    ResolvedContext resolved,
    TimelinePlan plan,
    List<SchedulableRef> dayRefs, {
    required List<_FreeCardLayout> freeCards,
    required List<_SleepBlock> sleepBlocks,
    required DateTime dayStart,
    required DateTime dayEnd,
  }) {
    final moments = <DateTime>{
      ..._boundaryMoments(resolved, plan, personalCanvas: true),
      // Prep-старты событий (верх prep-карточки): метка транзиента.
      for (final ref in dayRefs)
        if (ref.prepBuffer != null && ref.prepBuffer!.duration > Duration.zero)
          ref.timeRange!.start.subtract(ref.prepBuffer!.duration),
      for (final f in freeCards) ...[f.range.start, f.range.end],
    };
    return [
      for (final m in moments)
        if (_isDrawnBoundary(
          m,
          dayRefs,
          freeCards: freeCards,
          sleepBlocks: sleepBlocks,
          dayStart: dayStart,
          dayEnd: dayEnd,
        ))
          m,
    ]..sort();
  }

  /// Данные нитей групповой страницы (участники домена + их занятость/сон,
  /// капсулы и prep-буферы). Вызывается из [_buildTimeline] ДО раскладки:
  /// занятость выбранного задаёт его free-куски, окна «все свободны» режут
  /// их (единый пайплайн с личным режимом).
  _GroupThreadsData _collectGroupThreads(ResolvedContext resolved) {
    final domain = _pageDomainOf(resolved);
    final participants = <User>[
      if (resolved.usersById[widget.repository.me.id] != null)
        resolved.usersById[widget.repository.me.id]!,
      for (final id in domain?.participantsIds ?? const <String>[])
        if (id != widget.repository.me.id && resolved.usersById[id] != null)
          resolved.usersById[id]!,
    ];

    final dayStart = _dayStart();
    final dayEnd = dayStart.add(const Duration(hours: 24));
    final busyByUser = <String, List<TimeRange>>{};
    final capsByUser = <String, List<(TimeRange, Color, bool, String)>>{};
    final prepByUser =
        <String, List<(TimeRange, TimeRange, Color, bool, String)>>{};
    final sleepByUser = <String, TimeRange?>{};
    for (final user in participants) {
      final busy = <TimeRange>[];
      final caps = <(TimeRange, Color, bool, String)>[];
      final preps = <(TimeRange, TimeRange, Color, bool, String)>[];
      for (final ref in resolved.schedulables) {
        // Общая задача (participantIds) видна на нити каждого участника
        // (device-фидбек «общие задачи — пилюли на нескольких нитях»).
        if (!_nodeOnThread(ref, user.id)) continue;
        if (!_refOnDay(ref, dayStart, dayEnd)) continue;
        final tr = ref.timeRange!;
        busy.add(ref.occupiedRange);
        final color = _nodeColor(ref, resolved);
        final masked = slotVisibilityFor(
              ref,
              domainId: _pageDomainOf(resolved)?.id ?? '',
            ) !=
            SlotVisibility.full;
        // Ключ капсулы — range-ключ события (keyForRange): события могут
        // начинаться в одну минуту (Звонок 15:00 / Сведение 15:00), и зоны
        // коллизий искали капсулы по ключу — находили чужую.
        caps.add((
          tr,
          color,
          masked,
          TimelineCoordinateMapper.keyForRange(CompressOrigin.event, tr),
        ));
        final prep = ref.prepBuffer;
        if (prep != null && prep.duration > Duration.zero) {
          preps.add((
            TimeRange(start: tr.start.subtract(prep.duration), end: tr.start),
            tr,
            color,
            masked,
            TimelineCoordinateMapper.keyForRange(CompressOrigin.event, tr),
          ));
        }
      }
      // Сон: интервалы SleepState участника. Строгий фильтр по дню:
      // состояние, начинающееся ровно в полночь СЛЕДУЮЩЕГО дня, не на
      // этой канве (иначе сон среды двигал нить вторника).
      for (final state in resolved.states) {
        if (state.ownerId != user.id || state is! SleepState) continue;
        final range = state.validRange;
        if (range == null) continue;
        if (range.end.isBefore(dayStart) || !range.start.isBefore(dayEnd)) {
          continue;
        }
        busy.add(range);
        sleepByUser[user.id] = range;
      }
      busyByUser[user.id] = busy;
      capsByUser[user.id] = caps;
      prepByUser[user.id] = preps;
    }
    return _GroupThreadsData(
      participants: participants,
      busyByUser: busyByUser,
      capsByUser: capsByUser,
      prepByUser: prepByUser,
      sleepByUser: sleepByUser,
    );
  }

  /// (Усталость, время последнего приёма пищи) из состояний пользователя.
  (double, DateTime?) _statusInputs(User user) {
    var fatigue = 0.0;
    DateTime? lastMeal;
    for (final s in _resolve().states) {
      if (s.ownerId != user.id) continue;
      if (s is FatigueState) fatigue = s.intensity;
      if (s is HungerState) lastMeal = s.lastMealAt;
    }
    return (fatigue, lastMeal);
  }

  /// Цвет статуса человека в момент [moment] — та же метафора, что у нити:
  /// индиго (сон), изумруд (бодрость), янтарь (голод), коралл (усталость).
  /// Капсулы на оси и их prep-мини-капсулы повторяют этот цвет.
  Color _statusColorAt(
    DateTime moment,
    TimeRange? sleepRange, {
    double fatigue = 0,
    DateTime? lastMeal,
  }) {
    const indigo = TimelinePalette.statusSleep;
    const emerald = TimelinePalette.statusAwake;
    const amber = TimelinePalette.statusHunger;
    const coral = TimelinePalette.statusFatigue;

    if (sleepRange != null && sleepRange.contains(moment)) return indigo;
    final hoursSinceMeal =
        lastMeal == null ? null : moment.difference(lastMeal).inMinutes / 60.0;
    if (fatigue >= 0.5 && moment.hour >= 14) return coral;
    if (hoursSinceMeal != null && hoursSinceMeal >= 4) return amber;
    return emerald;
  }

  /// Карточки группового режима: только события выбранного участника, с
  /// маскировкой чужих доменов. Карточки занимают ширину [cardWidth] от
  /// зоны нитей.
  ///
  /// Геометрия Y — ЕДИНАЯ с личным режимом и пилюлями нитей: [mapper] здесь
  /// УПАКОВАННЫЙ (Сжатый — курсор упаковщика, Шкала — оверрайды движка
  /// коллизий), layoutForRange отдаёт те же top/height, что рисует пейнтер
  /// пилюль. Ни ручного сдвига «под предыдущую карточку», ни своей раскладки
  /// free-кусков: наезды и расхождение с пилюлями невозможны по построению
  /// (device-фидбек «положение карточек не совпадает с пилюлями; карточки
  /// наползают — сделать как в личном режиме»).
  List<Widget> _groupCards({
    required ResolvedContext resolved,
    required TimelinePalette palette,
    required String selectedId,
    required DateTime dayStart,
    required TimelineCoordinateMapper mapper,
    required double cardsLeft,
    required double cardWidth,
    required Iterable<SmartGap> sleepGaps,
    required List<_SleepBlock> sleepBlocks,
    required List<_FreeCardLayout> freeCards,
  }) {
    final compressed = _scaleMode == TimelineScaleMode.compressed;
    final cards = <Widget>[];
    // Свободные куски выбранного: раскладка готова в _buildTimeline
    // (Сжатый — последовательная упаковка, Шкала — кламп к границам карточек
    // движка). Внутри окна «все свободны» — зеленоватая общая, вне — своя
    // обычная карточка.
    for (final free in freeCards) {
      cards.add(
        Positioned(
          left: cardsLeft,
          width: cardWidth,
          top: free.top,
          height: free.height,
          child: free.commonFree
              ? _CommonFreeCard(
                  range: free.range,
                  onAddTask: () => _showSharedTaskComposer(free.range),
                )
              : _FreeTimeCard(range: free.range, palette: palette),
        ),
      );
    }
    // События выбранного: та же сборка блока, что у личного _EventBlock —
    // prep-зона строго сверху события, карточка под ней.
    final dayEnd = dayStart.add(const Duration(hours: 24));
    for (final ref in resolved.schedulables) {
      final tr = ref.timeRange;
      if (tr == null) continue;
      // Нить — тот же предикат, что у пилюль нитей (карточка и пилюля
      // всегда вместе), поэтому общая задача — карточка на странице
      // КАЖДОГО участника (device-фидбек: «если это общее событие, то и
      // карточка должна отображаться для всех участников»), а назначенная
      // другому задача домена — только на странице исполнителя.
      // Приватность остаётся: маскировка чужих доменов ниже.
      if (!_nodeOnThread(ref, selectedId)) continue;
      if (tr.end.isBefore(dayStart) || tr.start.isAfter(dayEnd)) continue;
      final visibility = slotVisibilityFor(
        ref,
        domainId: _pageDomainOf(resolved)?.id ?? '',
      );
      final layout = mapper.layoutForRange(tr);
      final top = layout.top;
      final height = layout.height;
      final prep = ref.prepBuffer;
      final hasPrep = prep != null && prep.duration > Duration.zero;
      final prepPx =
          prep != null ? prep.duration.inMinutes / 60.0 * _pxPerHour : 0.0;
      final prepTop = hasPrep ? top - (layout.prepHeight ?? prepPx) : top;
      final prepHeight = top - prepTop;
      final accent = _nodeColor(ref, resolved);
      cards.add(
        Positioned(
          left: cardsLeft,
          width: cardWidth,
          top: hasPrep ? prepTop : top,
          height: prepHeight + height,
          child: Stack(
            clipBehavior: Clip.none,
            children: [
              if (hasPrep)
                Positioned(
                  left: 0,
                  top: 0,
                  width: cardWidth,
                  height: prepHeight.clamp(30.0, double.infinity),
                  child: _PrepCard(
                    buffer: prep,
                    geoTasks: const [],
                    palette: palette,
                    accent: accent,
                    // Prep-карточка не интерактивна (гео-задачи — только
                    // в личном prep: гоч «гео-задачи ТОЛЬКО в prep-буферах
                    // у локации»).
                    onTap: null,
                  ),
                ),
              Positioned(
                left: 0,
                top: hasPrep ? prepHeight : 0.0,
                height: height,
                width: cardWidth,
                child: visibility != SlotVisibility.full
                    ? _MaskedEventCard(
                        node: ref,
                        color: accent,
                        palette: palette,
                        visibility: visibility,
                        showTime: height >= 44,
                      )
                    : _EventCard(
                        node: ref,
                        color: accent,
                        palette: palette,
                        usersById: resolved.usersById,
                        showTime: height >= 44,
                        attention: ref.needsExecutor,
                        // Тап всегда открывает шторку деталей — разворот
                        // карточки по тапу больше не нужен (device-фидбек).
                        onTap: () => _showEventDetails(ref, resolved),
                        policy: ref.asSchedulable.notificationPolicy,
                        onPolicyTap: () => _showPolicyEditor(ref),
                        flushBottom: layout.flushBottom,
                      ),
              ),
            ],
          ),
        ),
      );
    }
    // Сон выбранного участника в групповом виде: приглушённые зоны,
    // в сжатом режиме - тапабельные блоки.
    final packedSleepByStart = {
      for (final sb in sleepBlocks) sb.range.start: sb,
    };
    (double, double)? packedSleepFor(SmartGap gap) {
      final cs = gap.start.isBefore(dayStart) ? dayStart : gap.start;
      final sb = packedSleepByStart[cs];
      return sb == null ? null : (sb.top, sb.height);
    }

    for (final gap in sleepGaps) {
      final key = TimelineCoordinateMapper.keyFor(
        CompressOrigin.sleep,
        gap.start,
      );
      cards.add(
        _SleepZoneBlock(
          gap: gap,
          dayStart: dayStart,
          mapper: mapper,
          palette: palette,
          compressed: compressed,
          // Упакованная позиция: карточка сна на цепочке упаковщика, как
          // free-карточки и события (на сетке наезжала на «Все свободны»).
          packedTop: packedSleepFor(gap)?.$1,
          packedHeight: packedSleepFor(gap)?.$2,
          cardLeft: cardsLeft,
          cardWidth: cardWidth,
          subtle: true,
          onToggle: compressed
              ? () => setState(() {
                    if (!_expandedSegments.add(key)) {
                      _expandedSegments.remove(key);
                    }
                  })
              : null,
        ),
      );
    }
    return cards;
  }

  /// Эффективная политика участника «прямо сейчас»: политика события,
  /// накрывающего момент, иначе политика активного домена.
  NotificationPolicy? _effectivePolicyFor(
    ResolvedContext resolved,
    String userId, {
    required DateTime now,
  }) {
    for (final ref in resolved.schedulables) {
      // Нода на нити участника - общий предикат нитей (SchedulableRef.onThread):
      // назначенная задача домена задаёт политику исполнителю, а не зрителю.
      if (!ref.onThread(userId)) continue;
      final tr = ref.timeRange;
      if (tr == null) continue;
      if (tr.contains(now)) {
        return effectivePolicy(
          ref.asSchedulable.notificationPolicy,
          _pageDomainOf(resolved)?.notificationPolicy,
        );
      }
    }
    return _pageDomainOf(resolved)?.notificationPolicy;
  }

  /// Задачи-кандидаты для умного окна: незанятые из бэклога (все подряд —
  /// выбор за пользователем; раньше предлагалась только первая).
  /// Гео-задачи привязываются ТОЛЬКО к дорожным буферам (prep) рядом с
  /// локацией - в обычных умных окнах их не предлагаем.
  List<SchedulableRef> _suggestTasksFor(SmartGap gap, ResolvedContext resolved) {
    final busyIds = resolved.schedulables.map((n) => n.model.id).toSet();
    final backlog = _resolver.collectBacklog(
      focusUserId: widget.repository.me.id,
      domainIds: resolved.domainIds,
    );
    final fits = <SchedulableRef>[];
    for (final ref in backlog) {
      if (busyIds.contains(ref.model.id)) continue;
      if (ref.model is GeoTagged && (ref.model as GeoTagged).hasGeo) {
        continue;
      }
      fits.add(ref);
    }
    fits.sort((a, b) => a.model.title.compareTo(b.model.title));
    return fits;
  }

  /// Кандидаты в исполнители задачи: локальный пользователь + участники
  /// домена самой задачи (задача -> список -> домен; задача прямо в домене
  /// — на один уровень короче). Не зависит от активной страницы канвы.
  /// Пользователи читаются из [_mockStore]: usersById резолвера на личной
  /// странице содержит только me (участников собирает лишь режим overview).
  List<User> _taskAssigneeCandidates(Task task) {
    final meId = widget.repository.me.id;
    final domainIds = <String>{};
    for (final parentId in task.parents.keys) {
      final parent = _mockStore[parentId];
      if (parent is Domain) {
        domainIds.add(parent.id);
      } else if (parent is TaskList) {
        for (final grandId in parent.parents.keys) {
          if (_mockStore[grandId] is Domain) domainIds.add(grandId);
        }
      }
    }
    final candidateIds = <String>{meId};
    for (final domainId in domainIds) {
      final domain = _mockStore[domainId] as Domain?;
      if (domain != null) candidateIds.addAll(domain.participantsIds);
    }
    return <User>[
      for (final id in candidateIds)
        if (_mockStore[id] case final User u) u,
    ];
  }

  /// Пользователь по id из графа (мимо usersById резолвера: на личной
  /// странице он содержит только me).
  User? _userById(String id) => _mockStore[id] is User
      ? _mockStore[id] as User
      : null;

  /// Компактный чип исполнителя для строк шторок (имя или «Назначить»).
  Widget _assigneeChip(
    TimelinePalette palette, {
    required User? current,
    required VoidCallback onTap,
  }) {
    return GestureDetector(
      onTap: onTap,
      child: Container(
        padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
        decoration: BoxDecoration(
          color: current != null ? palette.chipBg : Colors.transparent,
          borderRadius: BorderRadius.circular(20),
          border: Border.all(color: palette.border),
        ),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(Icons.person_outline,
                size: 14, color: palette.textSecondary),
            const SizedBox(width: 4),
            Text(
              current != null && current.name.isNotEmpty
                  ? current.name
                  : 'Назначить',
              style: TextStyle(
                  color: palette.textSecondary, fontSize: 12),
            ),
          ],
        ),
      ),
    );
  }

  /// Выбор исполнителя задачи с канвы/из бэклога: чипы кандидатов.
  /// Сохранение — прямое (Repository + TimelineInit, паттерн статусных
  /// правок) через Task.withExecutor: исполнитель входит в участников,
  /// прежний уходит - карточка встанет только на нить исполнителя.
  void _showAssigneePicker(SchedulableRef ref, ResolvedContext resolved) {
    final task = ref.model;
    if (task is! Task) return;
    final candidates = _taskAssigneeCandidates(task);
    showModalBottomSheet<void>(
      context: context,
      backgroundColor: Colors.transparent,
      builder: (sheetContext) {
        final palette = TimelinePalette.of(Theme.of(sheetContext).brightness);
        return Container(
          margin: EdgeInsets.fromLTRB(
              12, 12, 12, 12 + MediaQuery.of(sheetContext).padding.bottom),
          padding: const EdgeInsets.all(16),
          decoration: BoxDecoration(
            color: palette.card,
            borderRadius: BorderRadius.circular(20),
            border: Border.all(color: palette.border),
          ),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(
                'Исполнитель · ${task.title}',
                style: TextStyle(
                  color: palette.textPrimary,
                  fontSize: 16,
                  fontWeight: FontWeight.w700,
                ),
              ),
              const SizedBox(height: 12),
              Wrap(
                spacing: 6,
                runSpacing: 6,
                children: [
                  FilterChip(
                    label: const Text('Никто'),
                    selected: task.executorId.isEmpty,
                    onSelected: (_) {
                      Navigator.of(sheetContext).pop();
                      // Снять исполнителя = убрать и из участников.
                      _persistStateMutation(task.withExecutor(''));
                    },
                  ),
                  for (final u in candidates)
                    FilterChip(
                      label: Text(u.name.isEmpty ? 'Я' : u.name),
                      selected: task.executorId == u.id,
                      onSelected: (_) {
                        Navigator.of(sheetContext).pop();
                        // Новый исполнитель входит в участники, прежний
                        // уходит: групповой вид ставит пилюлю только на
                        // его нити.
                        _persistStateMutation(task.withExecutor(u.id));
                      },
                    ),
                ],
              ),
            ],
          ),
        );
      },
    );
  }

  /// Шторка обоснования прогноза: тап по будущему участку нити.
  void _showForecastSheet(User user, ResolvedContext resolved, DateTime at) {
    final now = DateTime.now();
    final states = resolved.states
        .where((s) => s.ownerId == user.id && s.isValidAt(at))
        .toList();
    final predicted = states.where((s) => s.isPredicted).toList();
    final futureEvents = resolved.schedulables
        .where((ref) =>
            ref.onThread(user.id) &&
            ref.timeRange != null &&
            ref.timeRange!.start.isAfter(now))
        .length;

    showModalBottomSheet<void>(
      context: context,
      backgroundColor: Colors.transparent,
      builder: (sheetContext) {
        final palette = TimelinePalette.of(Theme.of(sheetContext).brightness);
        return Container(
          margin: EdgeInsets.fromLTRB(
              12, 12, 12, 12 + MediaQuery.of(sheetContext).padding.bottom),
          padding: const EdgeInsets.all(16),
          decoration: BoxDecoration(
            color: palette.card,
            borderRadius: BorderRadius.circular(20),
            border: Border.all(color: palette.border),
          ),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Row(
                children: [
                  const Icon(Icons.insights_outlined, size: 18),
                  const SizedBox(width: 8),
                  Text(
                    'Прогноз · ${user.name.isEmpty ? 'Я' : user.name}',
                    style: TextStyle(
                      color: palette.textPrimary,
                      fontSize: 16,
                      fontWeight: FontWeight.w700,
                    ),
                  ),
                ],
              ),
              const SizedBox(height: 10),
              if (predicted.isEmpty)
                Text(
                  'Участок после «сейчас» - прогноз алгоритма: сплошная часть '
                  'нити - факты, пунктирная - ожидаемое состояние.',
                  style: TextStyle(color: palette.textSecondary, fontSize: 13),
                ),
              for (final state in predicted) ...[
                Row(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Container(
                      width: 8,
                      height: 8,
                      margin: const EdgeInsets.only(top: 5),
                      decoration: BoxDecoration(
                        color: Color(state.visualHint.argb),
                        shape: BoxShape.circle,
                      ),
                    ),
                    const SizedBox(width: 8),
                    Expanded(
                      child: Text(
                        '${stateLabel(state)}'
                        ' · ${_predictionRationaleFor(state) ?? 'Прогноз алгоритма'}',
                        style: TextStyle(
                          color: palette.textPrimary,
                          fontSize: 13,
                        ),
                      ),
                    ),
                  ],
                ),
              ],
              if (futureEvents > 0) ...[
                const SizedBox(height: 8),
                Text(
                  'В остатке дня: $futureEvents ${_plural(futureEvents)} '
                  'и дорожные буферы',
                  style: TextStyle(color: palette.textSecondary, fontSize: 12),
                ),
              ],
              const SizedBox(height: 12),
              SizedBox(
                width: double.infinity,
                child: TextButton(
                  onPressed: () => Navigator.of(sheetContext).pop(),
                  child: const Text('Закрыть'),
                ),
              ),
            ],
          ),
        );
      },
    );
  }

  static String _plural(int n) {
    if (n % 10 == 1 && n % 100 != 11) return 'встреча';
    if ({2, 3, 4}.contains(n % 10) && !{12, 13, 14}.contains(n % 100)) {
      return 'встречи';
    }
    return 'встреч';
  }

  List<GeoNodeRef> _geoTasksFor(ResolvedContext resolved, SchedulableRef ref) {
    final buffer = ref.prepBuffer;
    if (buffer == null || !buffer.hasRoute) return const [];
    return const GeoRouteEvaluator().geoTasksForBuffer(
      buffer,
      resolved.geoNodes.where((n) => n.model.id != ref.model.id),
    );
  }

  /// Шторка «Разрешить коллизию»: тап по «!» в зоне пересечения пилюль.
  /// Варианты — ЗАГЛУШКИ (реальная логика разведения/двигания/отмены/разбива
  /// будет позже); в шторку переданы данные коллизии (id обоих событий,
  /// границы зоны) — пригодятся дальше.
  void _showConflictResolveSheet(
    ResolvedContext resolved, {
    required TimelinePalette palette,
    required CollisionZone zone,
    bool groupContext = false,
  }) {
    // Данные коллизии для будущей логики: zone.pillKeys (ключи/id обоих
    // событий), zone.top/bottom (границы зоны), zone.color — уже в замыкании.
    showModalBottomSheet<void>(
      context: context,
      backgroundColor: Colors.transparent,
      isScrollControlled: true,
      builder: (sheetContext) {
        final p = TimelinePalette.of(Theme.of(sheetContext).brightness);
        return Container(
          margin: EdgeInsets.fromLTRB(
              12, 12, 12, 12 + MediaQuery.of(sheetContext).padding.bottom),
          child: ConstrainedBox(
            constraints: BoxConstraints(
              maxHeight: MediaQuery.of(sheetContext).size.height * 0.8,
            ),
            child: SingleChildScrollView(
              child: Container(
                padding: const EdgeInsets.all(16),
                decoration: BoxDecoration(
                  color: p.card,
                  borderRadius: BorderRadius.circular(20),
                  border: Border.all(color: p.border),
                ),
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Row(
                      children: [
                        Icon(Icons.warning_amber_rounded,
                            size: 18, color: zone.color),
                        const SizedBox(width: 8),
                        Expanded(
                          child: Text(
                            'Разрешить коллизию',
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: TextStyle(
                              color: p.textPrimary,
                              fontSize: 16,
                              fontWeight: FontWeight.w700,
                            ),
                          ),
                        ),
                      ],
                    ),
                    const SizedBox(height: 6),
                    // События зоны: заголовки обоих (шторке переданы данные
                    // коллизии — ключи в pillKeys).
                    for (final title in _conflictEventTitles(resolved, zone))
                      Padding(
                        padding: const EdgeInsets.only(bottom: 2),
                        child: Text(
                          '· $title',
                          maxLines: 2,
                          overflow: TextOverflow.ellipsis,
                          style: TextStyle(
                            color: p.textPrimary,
                            fontSize: 13,
                            fontWeight: FontWeight.w600,
                          ),
                        ),
                      ),
                    const SizedBox(height: 6),
                    Text(
                      groupContext
                          ? 'События пересекаются по времени. В группе '
                              'перенос нужно согласовать со всеми '
                              'участниками — выбери, как предложить '
                              'развести их:'
                          : 'События пересекаются по времени. '
                              'Выбери, как развести их:',
                      style: TextStyle(color: p.textSecondary, fontSize: 13),
                    ),
                    const SizedBox(height: 6),
                    // Свои ряды вместо ListTile: внутри DecoratedBox с фоном
                    // ListTile бросает assertion «ink splashes may be
                    // invisible» (нет Material-предка ближе DecoratedBox).
                    for (final option in _conflictOptions)
                      Padding(
                        padding: const EdgeInsets.symmetric(vertical: 4),
                        child: GestureDetector(
                          behavior: HitTestBehavior.opaque,
                          onTap: () {
                            Navigator.of(sheetContext).pop();
                            ScaffoldMessenger.of(context).showSnackBar(
                              const SnackBar(content: Text('Скоро')),
                            );
                          },
                          child: Row(
                            children: [
                              Icon(option.$1, size: 20, color: p.textPrimary),
                              const SizedBox(width: 10),
                              Expanded(
                                child: Column(
                                  crossAxisAlignment: CrossAxisAlignment.start,
                                  children: [
                                    Text(
                                      option.$2,
                                      maxLines: 1,
                                      overflow: TextOverflow.ellipsis,
                                      style: TextStyle(
                                        color: p.textPrimary,
                                        fontSize: 14,
                                        fontWeight: FontWeight.w600,
                                      ),
                                    ),
                                    Text(
                                      option.$3,
                                      maxLines: 2,
                                      overflow: TextOverflow.ellipsis,
                                      style: TextStyle(
                                        color: p.textSecondary,
                                        fontSize: 12,
                                      ),
                                    ),
                                  ],
                                ),
                              ),
                            ],
                          ),
                        ),
                      ),
                    const SizedBox(height: 8),
                    SizedBox(
                      width: double.infinity,
                      child: TextButton(
                        onPressed: () => Navigator.of(sheetContext).pop(),
                        child: const Text('Закрыть'),
                      ),
                    ),
                  ],
                ),
              ),
            ),
          ),
        );
      },
    );
  }

  /// Заголовки событий зоны коллизии по ключам [zone.pillKeys] — шторка
  /// показывает, ЧТО пересекается (в группе — на чьих нитях).
  List<String> _conflictEventTitles(
    ResolvedContext resolved,
    CollisionZone zone,
  ) {
    final titles = <String>[];
    for (final key in zone.pillKeys) {
      for (final ref in resolved.schedulables) {
        // Ключ зоны — range-ключ события (keyForRange): события с равными
        // стартами делили ключ keyFor(start), и шторка показывала чужие
        // заголовки (звонку приписывалось «Сведение трека»).
        if (ref.timeRange == null) continue;
        if (TimelineCoordinateMapper.keyForRange(
              CompressOrigin.event,
              ref.timeRange!,
            ) !=
            key) {
          continue;
        }
        final owner = resolved.usersById[ref.ownerUserId]?.name;
        // Маскированное событие (чужое или копия «Занят») и в шторке
        // показываем маской: на канве оно скрыто, раскрывать заголовок
        // здесь нельзя (в копии экспонирования его и нет).
        final masked = slotVisibilityFor(ref,
                domainId: _pageDomainOf(resolved)?.id ?? '') !=
            SlotVisibility.full;
        titles.add(
          '${masked ? busyMaskLabel(ref) : ref.model.title}'
          '${owner == null || owner.isEmpty ? '' : ' · $owner'}',
        );
        break;
      }
    }
    return titles;
  }

  static const List<(IconData, String, String)> _conflictOptions = [
    (
      Icons.call_split_rounded,
      'Развести события',
      'Разнести по времени так, чтобы пилюли не пересекались',
    ),
    (
      Icons.open_with_rounded,
      'Двигать события',
      'Передвинуть одно из событий на свободное время',
    ),
    (
      Icons.event_busy_outlined,
      'Отменить событие',
      'Убрать одно из событий — коллизия исчезнет',
    ),
    (
      Icons.content_cut_rounded,
      'Разбить событие',
      'Разрезать событие на части вокруг пересечения',
    ),
  ];

  /// Детали события/задачи: тап по карточке (перенос - за drag-хэндл).
  void _showEventDetails(SchedulableRef ref, ResolvedContext resolved) {
    final tr = ref.timeRange;
    showModalBottomSheet<void>(
      context: context,
      backgroundColor: Colors.transparent,
      builder: (sheetContext) {
        final palette = TimelinePalette.of(Theme.of(sheetContext).brightness);
        final owner = resolved.usersById[ref.ownerUserId];
        return Container(
          margin: EdgeInsets.fromLTRB(
              12, 12, 12, 12 + MediaQuery.of(sheetContext).padding.bottom),
          padding: const EdgeInsets.all(16),
          decoration: BoxDecoration(
            color: palette.card,
            borderRadius: BorderRadius.circular(20),
            border: Border.all(color: palette.border),
          ),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Row(
                children: [
                  Icon(badgeIconFor(ref.model),
                      size: 18, color: palette.textSecondary),
                  const SizedBox(width: 8),
                  Expanded(
                    child: Text(
                      ref.model.title,
                      style: TextStyle(
                        color: palette.textPrimary,
                        fontSize: 16,
                        fontWeight: FontWeight.w700,
                      ),
                    ),
                  ),
                ],
              ),
              if (tr != null) ...[
                const SizedBox(height: 6),
                Text(
                  '${_hm(tr.start)} – ${_hm(tr.end)} · ${ref.timeRange!.duration.inMinutes} мин',
                  style: TextStyle(
                    color: palette.textSecondary,
                    fontSize: 13,
                    fontFeatures: const [FontFeature.tabularFigures()],
                  ),
                ),
              ],
              if (owner != null) ...[
                const SizedBox(height: 6),
                Text(
                  'Ответственный: ${owner.name}',
                  style: TextStyle(color: palette.textSecondary, fontSize: 13),
                ),
              ],
              if (ref.model is Task) ...[
                const SizedBox(height: 6),
                Row(
                  children: [
                    Text(
                      'Исполнитель:',
                      style: TextStyle(
                          color: palette.textSecondary, fontSize: 13),
                    ),
                    const SizedBox(width: 8),
                    _assigneeChip(
                      palette,
                      current:
                          _userById((ref.model as Task).executorId),
                      onTap: () {
                        // Шторка деталей закрывается: после сохранения
                        // пересобирается граф, ref устареет.
                        Navigator.of(sheetContext).pop();
                        _showAssigneePicker(ref, resolved);
                      },
                    ),
                  ],
                ),
              ],
              if (ref.prepBuffer != null &&
                  ref.prepBuffer!.duration > Duration.zero) ...[
                const SizedBox(height: 6),
                Text(
                  'Дорога/сборы: ${ref.prepBuffer!.duration.inMinutes} мин',
                  style: TextStyle(color: palette.textSecondary, fontSize: 13),
                ),
              ],
              const SizedBox(height: 12),
              SizedBox(
                width: double.infinity,
                child: TextButton(
                  onPressed: () => Navigator.of(sheetContext).pop(),
                  child: const Text('Закрыть'),
                ),
              ),
            ],
          ),
        );
      },
    );
  }

  /// Шторка выбора политики оповещений слота.
  void _showPolicyEditor(SchedulableRef ref) {
    showModalBottomSheet<void>(
      context: context,
      backgroundColor: Colors.transparent,
      builder: (sheetContext) {
        final palette = TimelinePalette.of(Theme.of(sheetContext).brightness);
        final current = ref.asSchedulable.notificationPolicy;
        return Container(
          margin: EdgeInsets.fromLTRB(
              12, 12, 12, 12 + MediaQuery.of(sheetContext).padding.bottom),
          padding: const EdgeInsets.all(16),
          decoration: BoxDecoration(
            color: palette.card,
            borderRadius: BorderRadius.circular(20),
            border: Border.all(color: palette.border),
          ),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(
                'Уведомления · ${ref.model.title}',
                style: TextStyle(
                  color: palette.textPrimary,
                  fontSize: 16,
                  fontWeight: FontWeight.w700,
                ),
              ),
              const SizedBox(height: 12),
              for (final mode in NotificationMode.values)
                Padding(
                  padding: const EdgeInsets.only(bottom: 6),
                  child: SizedBox(
                    width: double.infinity,
                    child: TextButton(
                      onPressed: () {
                        ref.asSchedulable.notificationPolicy =
                            NotificationPolicy(
                          mode: mode,
                          allowedDomainIds:
                              current?.allowedDomainIds ?? const <String>{},
                          allowedUserIds:
                              current?.allowedUserIds ?? const <String>{},
                          allowUrgentBreakthrough:
                              current?.allowUrgentBreakthrough ?? true,
                          digestOnFinish: current?.digestOnFinish ?? true,
                        );
                        // Штатный путь статусных правок (_persistStateMutation):
                        // saveModels + TimelineInit. Без него правка живёт
                        // только в кэше графа до перезапуска и теряется.
                        _persistStateMutation(ref.model);
                        Navigator.of(sheetContext).pop();
                      },
                      style: TextButton.styleFrom(
                        backgroundColor:
                            current?.mode == mode ? palette.chipBg : null,
                        alignment: Alignment.centerLeft,
                      ),
                      child: Text(
                        switch (mode) {
                          NotificationMode.allowAll => 'Все уведомления',
                          NotificationMode.whitelistOnly => 'Только выбранные',
                          NotificationMode.criticalOnly => 'Только срочные',
                          NotificationMode.muteAll => 'Не беспокоить',
                        },
                        style: TextStyle(
                          color: palette.textPrimary,
                          fontSize: 14,
                          fontWeight: FontWeight.w600,
                        ),
                      ),
                    ),
                  ),
                ),
            ],
          ),
        );
      },
    );
  }

  void _showTaskPicker(SmartGap gap) {
    showModalBottomSheet<void>(
      context: context,
      backgroundColor: Colors.transparent,
      builder: (sheetContext) {
        final palette = TimelinePalette.of(Theme.of(sheetContext).brightness);
        final resolved = _resolve();
        final candidates = _suggestTasksFor(gap, resolved);
        return Container(
          margin: EdgeInsets.fromLTRB(
              12, 12, 12, 12 + MediaQuery.of(sheetContext).padding.bottom),
          padding: const EdgeInsets.all(16),
          decoration: BoxDecoration(
            color: palette.card,
            borderRadius: BorderRadius.circular(20),
            border: Border.all(color: palette.border),
          ),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Text(
                'Вставить в окно '
                '${gap.start.hour.toString().padLeft(2, '0')}:${gap.start.minute.toString().padLeft(2, '0')}'
                '–${gap.end.hour.toString().padLeft(2, '0')}:${gap.end.minute.toString().padLeft(2, '0')}',
                style: TextStyle(
                  color: palette.textPrimary,
                  fontWeight: FontWeight.w600,
                ),
              ),
              const SizedBox(height: 12),
              if (candidates.isEmpty)
                Text('Подходящих задач из бэклога нет',
                    style: TextStyle(color: palette.textSecondary))
              else
                Flexible(
                  // ListTile красит фон/брызги на ближайший Material:
                  // карточка-контейнер шторки — DecoratedBox, без
                  // прозрачного Material ассерт фреймворка.
                  child: Material(
                    type: MaterialType.transparency,
                    child: ListView.builder(
                      shrinkWrap: true,
                      itemCount: candidates.length,
                      itemBuilder: (context, index) {
                      final candidate = candidates[index];
                      final task = candidate.model as Task;
                      final executor = _userById(task.executorId);
                      return ListTile(
                        contentPadding: EdgeInsets.zero,
                        leading: Icon(
                          Icons.check_circle_outline,
                          color: domainColor(candidate.model.id),
                        ),
                        title: Text(candidate.model.title,
                            style:
                                TextStyle(color: palette.textPrimary)),
                        subtitle: Text(
                          '${_estimatedDuration(task).inMinutes} мин',
                          style: TextStyle(color: palette.textSecondary),
                        ),
                        trailing: _assigneeChip(
                          palette,
                          current: executor,
                          onTap: () {
                            Navigator.of(sheetContext).pop();
                            _showAssigneePicker(candidate, resolved);
                          },
                        ),
                        onTap: () {
                          Navigator.of(sheetContext).pop();
                          _scheduleTask(candidate, gap);
                        },
                      );
                    },
                      ),
                  ),
                ),
            ],
          ),
        );
      },
    );
  }

  /// Оценка длительности задачи при постановке в окно: та же величина,
  /// которой окно и заполняется (см. [_scheduleTask]).
  Duration _estimatedDuration(Task task) =>
      task.prepBuffer?.duration ?? const Duration(minutes: 30);

  void _scheduleTask(SchedulableRef task, SmartGap gap) {
    final model = task.model;
    final duration = model is Task
        ? (model.prepBuffer?.duration ?? const Duration(minutes: 30))
        : const Duration(minutes: 30);
    final newRange = TimeRange(
      start: gap.start,
      end: gap.start.add(duration < gap.duration ? duration : gap.duration),
    );
    if (model is! Task) return;
    _weekDotCache.clear();
    // Мутация через bloc: сохранение в Repository + пересборка графа
    // (UI обновится BlocListener'ом). bloc — из State: шторка вне
    // провайдера (root navigator), context.read здесь не работает.
    _bloc.add(TimelineRescheduled(
      id: model.id,
      range: newRange,
    ));
  }

  /// Шторка создания ОБЩЕЙ задачи в окне «все свободны» (device-фидбек:
  /// «на + должна возникать нижняя шторка с меню для создания общей
  /// задачи»). Участники — участники активного домена (группы); событие
  /// встаёт в окно пилюлями на всех выбранных нитях и карточкой на
  /// странице каждого участника. Local-first: только _mockStore +
  /// setState, без ожидания сети.
  void _showSharedTaskComposer(TimeRange slot) {
    final resolved = _resolve();
    final domain = resolved.domainsById[_activeDomainId];
    final meId = widget.repository.me.id;
    final candidates = <User>[
      if (domain != null)
        for (final id in domain.participantsIds)
          if (id != meId && resolved.usersById[id] != null)
            resolved.usersById[id]!,
    ];
    showModalBottomSheet<void>(
      context: context,
      backgroundColor: Colors.transparent,
      isScrollControlled: true,
      builder: (sheetContext) {
        final palette = TimelinePalette.of(Theme.of(sheetContext).brightness);
        final titleController = TextEditingController();
        var chosen = <String>{for (final u in candidates) u.id};
        var duration = slot.duration < const Duration(hours: 1)
            ? slot.duration
            : const Duration(hours: 1);
        const durationOptions = <(String, Duration)>[
          ('30 мин', Duration(minutes: 30)),
          ('1 ч', Duration(hours: 1)),
          ('2 ч', Duration(hours: 2)),
          ('Всё окно', Duration.zero), // zero = весь слот
        ];
        return StatefulBuilder(
          builder: (context, setSheetState) {
            String humanDur(Duration d) {
              final h = d.inMinutes ~/ 60;
              final m = d.inMinutes % 60;
              return h > 0 ? (m > 0 ? '$h ч $m мин' : '$h ч') : '$m мин';
            }

            return Padding(
              padding: EdgeInsets.only(
                bottom: MediaQuery.of(sheetContext).viewInsets.bottom,
              ),
              child: Container(
                margin: EdgeInsets.fromLTRB(
              12, 12, 12, 12 + MediaQuery.of(sheetContext).padding.bottom),
                padding: const EdgeInsets.all(16),
                decoration: BoxDecoration(
                  color: palette.card,
                  borderRadius: BorderRadius.circular(20),
                  border: Border.all(color: palette.border),
                ),
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    Text(
                      'Новая общая задача',
                      style: TextStyle(
                        color: palette.textPrimary,
                        fontSize: 16,
                        fontWeight: FontWeight.w700,
                      ),
                    ),
                    const SizedBox(height: 4),
                    Text(
                      'Окно все свободны '
                      '${_hm(slot.start)}–${_hm(slot.end)}',
                      style: TextStyle(
                        color: const Color(0xFF30D158),
                        fontSize: 12,
                        fontFeatures: const [FontFeature.tabularFigures()],
                      ),
                    ),
                    const SizedBox(height: 12),
                    TextField(
                      controller: titleController,
                      autofocus: true,
                      style: TextStyle(color: palette.textPrimary),
                      decoration: InputDecoration(
                        hintText: 'Что сделать вместе?',
                        hintStyle: TextStyle(color: palette.textSecondary),
                        enabledBorder: OutlineInputBorder(
                          borderRadius: BorderRadius.circular(12),
                          borderSide: BorderSide(color: palette.border),
                        ),
                        focusedBorder: OutlineInputBorder(
                          borderRadius: BorderRadius.circular(12),
                          borderSide: BorderSide(
                            color: const Color(0xFF30D158),
                          ),
                        ),
                      ),
                      onChanged: (_) => setSheetState(() {}),
                    ),
                    const SizedBox(height: 12),
                    Text(
                      'Участники',
                      style: TextStyle(
                        color: palette.textSecondary,
                        fontSize: 12,
                      ),
                    ),
                    const SizedBox(height: 6),
                    Wrap(
                      spacing: 6,
                      runSpacing: 6,
                      children: [
                        for (final u in candidates)
                          FilterChip(
                            label: Text(u.name),
                            selected: chosen.contains(u.id),
                            onSelected: (on) => setSheetState(() {
                              on ? chosen.add(u.id) : chosen.remove(u.id);
                            }),
                          ),
                      ],
                    ),
                    const SizedBox(height: 12),
                    Text(
                      'Длительность',
                      style: TextStyle(
                        color: palette.textSecondary,
                        fontSize: 12,
                      ),
                    ),
                    const SizedBox(height: 6),
                    Wrap(
                      spacing: 6,
                      runSpacing: 6,
                      children: [
                        for (final (lbl, d) in durationOptions)
                          FilterChip(
                            label: Text(d == Duration.zero
                                ? 'Всё окно (${humanDur(slot.duration)})'
                                : lbl),
                            selected: duration == d,
                            onSelected: (_) => setSheetState(
                              () => duration = d,
                            ),
                          ),
                      ],
                    ),
                    const SizedBox(height: 16),
                    SizedBox(
                      width: double.infinity,
                      child: TextButton(
                        onPressed: titleController.text.trim().isEmpty ||
                                chosen.isEmpty
                            ? null
                            : () {
                                final dur = duration == Duration.zero
                                    ? slot.duration
                                    : duration;
                                final end = slot.start.add(dur).isBefore(slot.end)
                                    ? slot.start.add(dur)
                                    : slot.end;
                                final ev = TimelineEvent(
                                  id: 'event-shared-'
                                      '${DateTime.now().microsecondsSinceEpoch}',
                                  title: titleController.text.trim(),
                                  originatorId: meId,
                                  timeRange: TimeRange(
                                    start: slot.start,
                                    end: end,
                                  ),
                                  participantIds: chosen.toList(),
                                );
                                _weekDotCache.clear();
                                // Мутация через bloc: линковка в
                                // me.children/domain.children, сохранение
                                // в Repository, пересборка графа. bloc из
                                // State — шторка вне провайдера.
                                _bloc.add(
                                      TimelineSharedTaskCreated(
                                        event: ev,
                                        domainId: domain?.id,
                                      ),
                                    );
                                Navigator.of(sheetContext).pop();
                              },
                        style: TextButton.styleFrom(
                          backgroundColor: titleController.text
                                          .trim()
                                          .isEmpty ||
                                      chosen.isEmpty
                                  ? palette.chipBg
                                  : const Color(0xFF30D158)
                                      .withValues(alpha: 0.18),
                          padding: const EdgeInsets.symmetric(vertical: 12),
                          shape: RoundedRectangleBorder(
                            borderRadius: BorderRadius.circular(12),
                          ),
                        ),
                        child: Text(
                          'Создать',
                          style: TextStyle(
                            color: titleController.text.trim().isEmpty ||
                                    chosen.isEmpty
                                ? palette.textSecondary
                                : const Color(0xFF30D158),
                            fontWeight: FontWeight.w700,
                          ),
                        ),
                      ),
                    ),
                  ],
                ),
              ),
            );
          },
        );
      },
    );
  }

  /// Шторка состояний (States Bottom Sheet): личная — все прилинкованные
  /// ContextStateNode пользователя с пресетами и мгновенным шарингом по
  /// доменам; групповая — расшаренные статусы выбранного участника + обоснование
  /// прогноза. Мутации через [_mockStore] + setState.
  void _showStatesSheet(
    ResolvedContext resolved, {
    required String userId,
    required TimelinePalette palette,
  }) {
    final isMe = userId == widget.repository.me.id;
    showModalBottomSheet<void>(
      context: context,
      backgroundColor: Colors.transparent,
      isScrollControlled: true,
      builder: (sheetContext) {
        final sheetPalette =
            TimelinePalette.of(Theme.of(sheetContext).brightness);
        return StatefulBuilder(
          builder: (context, setSheetState) {
            // Свежий resolve на каждое изменение: шаринг/пресеты мутируют
            // _mockStore, и шторка должна показывать актуальные связи.
            final fresh = _resolve();
            final user = fresh.usersById[userId];
            // Дедупликация по id: resolve() собирает состояния и через
            // user.children, и через domain.children — нода с двумя связями
            // попадает в список дважды (на устройстве: «Сон» трижды).
            // Фильтр по просматриваемому дню: мок-стор (и в будущем реальный
            // стор) держит по ноде сна на каждый день недели — без фильтра
            // шторка показывает все 7 «Сон отличный (8ч)» вместо сегодняшнего.
            final dayStart = _dayStart();
            final dayEnd = dayStart.add(const Duration(hours: 24));
            bool inViewedDay(ContextStateNode s) =>
                s.validRange == null ||
                (s.validRange!.end.isAfter(dayStart) &&
                    s.validRange!.start.isBefore(dayEnd));
            final seenIds = <String>{};
            final states = [
              for (final s in fresh.states)
                if (s.ownerId == userId &&
                    (isMe || s.sharedWithDomainIds.isNotEmpty) &&
                    inViewedDay(s) &&
                    seenIds.add(s.id))
                  s,
            ];
            // Свободные домены пользователя (для чипов шаринга).
            final userDomains = [
              for (final d in fresh.domainsById.values)
                if (d.participantsIds.contains(userId)) d,
            ];
            return DraggableScrollableSheet(
              initialChildSize: 0.55,
              minChildSize: 0.3,
              maxChildSize: 0.92,
              expand: false,
              builder: (sheetCtx, scrollController) => Container(
                margin: EdgeInsets.fromLTRB(
              12, 12, 12, 12 + MediaQuery.of(sheetContext).padding.bottom),
                padding: const EdgeInsets.fromLTRB(16, 10, 16, 12),
                decoration: BoxDecoration(
                  color: sheetPalette.card,
                  borderRadius: BorderRadius.circular(20),
                  border: Border.all(color: sheetPalette.border),
                ),
                child: Column(
                  children: [
                    // Ручка перетаскивания.
                    Container(
                      width: 36,
                      height: 4,
                      margin: const EdgeInsets.only(bottom: 8),
                      decoration: BoxDecoration(
                        color: sheetPalette.border,
                        borderRadius: BorderRadius.circular(2),
                      ),
                    ),
                    Text(
                      isMe
                          ? 'Мои состояния'
                          : 'Состояния · ${user?.name ?? 'Участник'}',
                      style: TextStyle(
                        color: sheetPalette.textPrimary,
                        fontWeight: FontWeight.w700,
                        fontSize: 15,
                      ),
                    ),
                    const SizedBox(height: 8),
                    Expanded(
                      child: ListView(
                        controller: scrollController,
                        children: [
                          for (final state in states)
                            _StateSheetCard(
                              state: state,
                              palette: sheetPalette,
                              domains: userDomains,
                              // Пресеты (утверждённая таблица) или слайдер
                              // для произвольной интенсивности.
                              onPreset: (v) {
                                setSheetState(() {});
                                setState(() => _replaceStatePreset(state, v));
                              },
                              onToggleDomain: (domainId, share) {
                                setSheetState(() {});
                                setState(() => _toggleStateSharing(
                                    state, domainId, share));
                              },
                              rationale: state.isPredicted
                                  ? _predictionRationaleFor(state)
                                  : null,
                            ),
                          if (states.isEmpty)
                            Padding(
                              padding: const EdgeInsets.symmetric(vertical: 24),
                              child: Text(
                                isMe
                                    ? 'Пока нет состояний'
                                    : 'Участник не делится статусами',
                                textAlign: TextAlign.center,
                                style: TextStyle(
                                  color: sheetPalette.textSecondary,
                                  fontSize: 13,
                                ),
                              ),
                            ),
                          // «+ Добавить состояние»: новая LifePhaseState
                          // с заголовком (мутация _mockStore + setState).
                          if (isMe)
                            Padding(
                              padding: const EdgeInsets.only(top: 4, bottom: 8),
                              child: OutlinedButton.icon(
                                onPressed: () {
                                  Navigator.of(sheetCtx).pop();
                                  _addLifePhaseState();
                                },
                                icon: const Icon(Icons.add, size: 16),
                                label: const Text('+ Добавить состояние'),
                              ),
                            ),
                        ],
                      ),
                    ),
                  ],
                ),
              ),
            );
          },
        );
      },
    );
  }

  /// Пресет состояния: Sleep/Hunger имеют final-поля (minutesAsleep/quality,
  /// lastMealAt), поэтому пресет заменяет ноду в _mockStore новой того же
  /// класса с тем же id (с копированием children/parents); intensity/validRange/
  /// isPredicted мутабельны — применяются на месте.
  ///
  /// Правки статусов НЕ идут командами TimelineBloc (ввод статусов —
  /// отдельная нить): сохраняем напрямую через Repository (local-first)
  /// и просим bloc пересобрать граф.
  void _persistStateMutation(Model model, [List<Model> alsoSave = const []]) {
    setState(() {});
    async.unawaited(widget.repository.saveModels([model, ...alsoSave]).then((_) {
      if (!mounted) return;
      _bloc.add(const TimelineInit());
    }).catchError((Object e) {
      print('TimelineScreen: state save failed: $e');
    }));
  }

  void _replaceStatePreset(ContextStateNode state, double intensity) {
    final old = _mockStore[state.id];
    if (old == null) return;
    // Мутабельные поля — на месте.
    if (state.intensity != intensity) state.intensity = intensity;
    if (state is! SleepState && state is! HungerState) {
      _persistStateMutation(state);
      return;
    }
    // Final-поля: замена ноды с тем же id и связями. Собираем из JSON
    // оригинала - так переносятся и связи, и экспонирование (sourceId,
    // sharedDomainIds), какое бы поле ни добавили потом.
    final json = Map<String, dynamic>.from(state.toJson())
      ..['intensity'] = intensity;
    final ContextStateNode replacement;
    if (state is SleepState) {
      json['minutesAsleep'] = _presetSleepMinutes(intensity);
      json['quality'] = _presetSleepQuality(intensity);
      replacement = SleepState.fromJson(json);
    } else if (state is HungerState) {
      json['lastMealAt'] = DateTime.now().toIso8601String();
      replacement = HungerState.fromJson(json);
    } else {
      return;
    }
    _mockStore[state.id] = replacement;
    _persistStateMutation(replacement);
  }

  /// Пресеты SleepState (утверждённая таблица): intensity → minutesAsleep/quality.
  int _presetSleepMinutes(double intensity) => switch (intensity) {
        >= 0.85 => 450,
        >= 0.55 => 420,
        _ => 330,
      };

  double _presetSleepQuality(double intensity) => switch (intensity) {
        >= 0.85 => 0.9,
        >= 0.55 => 0.6,
        _ => 0.3,
      };

  /// Мгновенный toggle шаринга состояния на домен (экспонирование):
  /// оригинал остаётся в приватном кластере владельца, в домен кладётся
  /// маскированная копия - её создаёт и удаляет Repository.exposition после
  /// сохранения оригинала. Мутация _mockStore без открытия редактора.
  void _toggleStateSharing(
    ContextStateNode state,
    String domainId,
    bool share,
  ) {
    if (_mockStore[domainId] is! Domain) return;
    if (share) {
      if (!state.sharedDomainIds.contains(domainId)) {
        state.sharedDomainIds.add(domainId);
      }
    } else {
      state.sharedDomainIds.remove(domainId);
    }
    _persistStateMutation(state);
  }

  /// «+ Добавить состояние»: LifePhaseState с диалогом заголовка.
  void _addLifePhaseState() {
    final controller = TextEditingController(text: 'Новый период');
    showDialog<void>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        backgroundColor:
            TimelinePalette.of(Theme.of(dialogContext).brightness).card,
        surfaceTintColor: Colors.transparent,
        title: const Text('Новый период жизни'),
        content: TextField(
          controller: controller,
          autofocus: true,
          decoration: const InputDecoration(
            hintText: 'Например: Сессия, Отпуск, Проект X',
          ),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(dialogContext).pop(),
            child: const Text('Отмена'),
          ),
          FilledButton(
            onPressed: () {
              final me = _mockStore[widget.repository.me.id] as User?;
              final now = DateTime.now();
              final state = LifePhaseState(
                id: 'state-phase-${now.millisecondsSinceEpoch}',
                title: controller.text.trim().isEmpty
                    ? 'Новый период'
                    : controller.text.trim(),
                ownerId: widget.repository.me.id,
                intensity: 0.5,
              )..validRange = TimeRange(
                  start: DateTime(now.year, now.month, now.day),
                  end: DateTime(now.year, now.month, now.day)
                      .add(const Duration(days: 30)),
                );
              // Оригинал живёт в приватном кластере владельца: связь с
              // пользователем в обе стороны (правила RTDB требуют parents у
              // дочерней модели и бэклинк у родителя в той же пачке).
              state.parents[widget.repository.me.id] = 'User';
              _mockStore[state.id] = state;
              me?.children[state.id] = state.type;
              _persistStateMutation(state, [if (me != null) me]);
              Navigator.of(dialogContext).pop();
            },
            child: const Text('Добавить'),
          ),
        ],
      ),
    );
  }
}

/// Умное окно: тихая плашка «Свободно 2ч 30м · Окно фокуса» с кнопкой
/// «+ Задача» и предложением из бэклога. В сжатом режиме Y через [mapper].
/// Упакованная Y-позиция «сейчас» в личном Сжатом: момент внутри события —
/// интерполяция по нарисованному спану пилюли ([pillSpans]), внутри
/// free-карточки — по её границам, иначе (сон, хвосты) — сетка маппера.
/// Курсор упаковщика сдвигает блоки относительно сетки, поэтому сеточная
/// yFor для момента внутри события расходится с нарисованной пилюлей
/// (device-фидбек: линия «сейчас» на 19:46 стояла на позиции ~18:45).
double packedNowY(
  DateTime m, {
  required List<TimeRange> eventRanges,
  required List<({double top, double bottom})> pillSpans,
  required List<(TimeRange, double top, double height)> freeCards,
  required TimelineCoordinateMapper mapper,
}) {
  for (var i = 0; i < eventRanges.length; i++) {
    final tr = eventRanges[i];
    if (!m.isBefore(tr.start) && !m.isAfter(tr.end)) {
      final span = pillSpans[i];
      final duration = tr.end.difference(tr.start).inMilliseconds;
      final fraction =
          duration > 0 ? m.difference(tr.start).inMilliseconds / duration : 0.0;
      return span.top + (span.bottom - span.top) * fraction;
    }
  }
  for (final (range, top, height) in freeCards) {
    if (!m.isBefore(range.start) && !m.isAfter(range.end)) {
      final duration = range.end.difference(range.start).inMilliseconds;
      final fraction = duration > 0
          ? m.difference(range.start).inMilliseconds / duration
          : 0.0;
      return top + height * fraction;
    }
  }
  return mapper.yFor(m);
}

/// Линия «сейчас»: тикает собственным таймером (30 с), поэтому позиция
/// следует реальному времени между пересборками экрана. День начинается
/// с y=0 канвы: координата даётся [_yFor] (личный Сжатый — упакованный
/// маппинг [packedNowY], группы — сетка mapper.yFor).
class _NowLine extends StatefulWidget {
  const _NowLine({
    required double Function(DateTime) yFor,
    required this.dayStart,
    required this.left,
    this.withDot = false,
    this.dotBorderColor,
    this.paintLimit,
  }) : _yFor = yFor;

  /// Преобразование момента дня → Y канвы. Личный Сжатый передаёт
  /// УПАКОВАННЫЙ маппинг ([packedNowY]): контент нарисован в упакованных
  /// позициях (курсор упаковщика), сеточная yFor расходится с пилюлями
  /// на ~130px — линия «сейчас» оказывалась в чужом месте (device-фидбек
  /// «красная линия позже фактического времени»).
  final double Function(DateTime) _yFor;
  final DateTime dayStart;
  final double left;

  /// Личный режим: яркая точка-маячок на оси + линия на всю ширину.
  final bool withDot;
  final Color? dotBorderColor;

  /// Нижняя граница контента: линия «сейчас» ниже неё не рисуется
  /// (канва заканчивается вместе с контентом). null — без ограничения.
  final double? paintLimit;

  @override
  State<_NowLine> createState() => _NowLineState();
}

class _NowLineState extends State<_NowLine> {
  async.Timer? _ticker;
  late DateTime _now;

  @override
  void initState() {
    super.initState();
    _now = DateTime.now();
    _ticker = async.Timer.periodic(const Duration(seconds: 30), (_) {
      if (mounted) setState(() => _now = DateTime.now());
    });
  }

  @override
  void dispose() {
    _ticker?.cancel();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final dayEnd = widget.dayStart.add(const Duration(days: 1));
    if (_now.isBefore(widget.dayStart) || _now.isAfter(dayEnd)) {
      // Пустой возврат обязан оставаться Positioned-ребёнком канвы Stack:
      // non-positioned ребёнок переключает RenderStack с «biggest» на
      // «max ширины non-positioned детей», канва схлопывается в нулевую
      // ширину и весь контент (Positioned, Clip.none) уезжает на пол-экрана
      // вправо от центрирующей точки. Просмотр любого дня ≠ сегодня
      // воспроизводил это одним тапом.
      return const Positioned(
        left: 0,
        top: 0,
        child: SizedBox.shrink(),
      );
    }
    final nowY = widget._yFor(_now);
    final limit = widget.paintLimit;
    if (limit != null && nowY > limit) {
      // «Сейчас» ниже конца контента: линию в пустой хвост не рисуем.
      return const Positioned(
        left: 0,
        top: 0,
        child: SizedBox.shrink(),
      );
    }
    return Positioned(
      left: widget.left,
      right: 0,
      top: nowY,
      // IgnorePointer (item 8): полоса линии — фоновая графика, её
      // непрозрачные Container'ы не должны глотать тапы у тап-целей «!»
      // и карточек под ней.
      child: IgnorePointer(
        child: widget.withDot
            ? Row(
                children: [
                  Container(
                    width: 8,
                    height: 8,
                    decoration: BoxDecoration(
                      color: const Color(0xFFFF375F),
                      shape: BoxShape.circle,
                      border: Border.all(
                        color: widget.dotBorderColor!,
                        width: 1.5,
                      ),
                    ),
                  ),
                  Expanded(
                    child:
                        Container(height: 1.5, color: const Color(0xFFFF375F)),
                  ),
                ],
              )
            : Container(height: 1, color: const Color(0xFFFF375F)),
      ),
    );
  }
}

/// Упакованный блок сна (цепочка упаковщика Сжатого): клипнутый к дню
/// интервал и его позиция/высота на канве — те же координаты, что рисует
/// _SleepZoneBlock (сетка маппера расходилась с упакованными соседями).
typedef _SleepBlock = ({TimeRange range, double top, double height});

class _FreeCardLayout {
  const _FreeCardLayout({
    required this.range,
    required this.top,
    required this.height,
    this.commonFree = false,
  });

  final TimeRange range;
  final double top;
  final double height;

  /// Групповой вид: кусок свободного времени внутри окна «все свободны»
  /// (зеленоватая карточка _CommonFreeCard); false — обычная «Свободно».
  final bool commonFree;
}

/// Данные нитей группового вида, собранные один раз до раскладки:
/// занятость нужна упаковщику/окнам «все свободны», капсулы и prep —
/// пейнтеру нитей. Сбор в [_buildTimeline] (до раскладки карточек).
class _GroupThreadsData {
  const _GroupThreadsData({
    required this.participants,
    required this.busyByUser,
    required this.capsByUser,
    required this.prepByUser,
    required this.sleepByUser,
  });

  final List<User> participants;
  final Map<String, List<TimeRange>> busyByUser;
  final Map<String, List<(TimeRange, Color, bool, String)>> capsByUser;
  final Map<String, List<(TimeRange, TimeRange, Color, bool, String)>>
      prepByUser;
  final Map<String, TimeRange?> sleepByUser;
}

/// Карточка свободного времени в Сжатом режиме: gap ≥ 30 мин между событиями
/// — та же единая высота, что у карточек событий, muted-стиль, БЕЗ пилюли
/// на оси, не кликается. Заменяет «расплывчатые» пустые зоны между
/// карточками. Плашка «Все свободны» при полностью пустом дне — отдельно.
class _FreeTimeCard extends StatelessWidget {
  const _FreeTimeCard(
      {required this.range, required this.palette, this.onAddTask});

  final TimeRange range;
  final TimelinePalette palette;

  /// Быстрое действие «+ Задача» (переехало со смарт-облака: item 6
  /// итерации 4 — облака больше не рисуются, действие живёт на карточке).
  final VoidCallback? onAddTask;

  @override
  Widget build(BuildContext context) {
    final minutes = range.duration.inMinutes;
    final hours = minutes ~/ 60;
    final mins = minutes % 60;
    final label = hours > 0
        ? (mins > 0 ? 'Свободно $hours ч $mins мин' : 'Свободно $hours ч')
        : 'Свободно $mins мин';
    // Тело карточки тоже открывает шторку задач окна (была тапабельна
    // только кнопка «+» 24x24 — мимо неё легко попасть); вложенный «+»
    // выигрывает арену жестов как внутренний распознаватель.
    return GestureDetector(
      behavior: HitTestBehavior.opaque,
      onTap: onAddTask,
      child: Container(
        margin: const EdgeInsets.only(left: 12, right: 4, bottom: 3),
        padding: const EdgeInsets.symmetric(horizontal: 12),
        alignment: Alignment.centerLeft,
        decoration: BoxDecoration(
          color: palette.card.withValues(alpha: 0.45),
          borderRadius: BorderRadius.circular(16),
          border: Border.all(color: palette.border),
        ),
        child: Row(
          children: [
            Expanded(
              // Две строки, как у карточек событий: название + временной
              // интервал (device-фидбек: «на этих карточках нужно написать
              // временной интервал, как на остальных»).
              child: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    label,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(
                      color: palette.textSecondary,
                      fontSize: 13,
                      fontWeight: FontWeight.w500,
                      fontFeatures: const [FontFeature.tabularFigures()],
                    ),
                  ),
                  Text(
                    '${_hm(range.start)}–${_hm(range.end)}',
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(
                      color: palette.textSecondary.withValues(alpha: 0.75),
                      fontSize: 11,
                      fontFeatures: const [FontFeature.tabularFigures()],
                    ),
                  ),
                ],
              ),
            ),
            if (onAddTask != null)
              GestureDetector(
                behavior: HitTestBehavior.opaque,
                onTap: onAddTask,
                child: Container(
                  width: 24,
                  height: 24,
                  decoration: BoxDecoration(
                    shape: BoxShape.circle,
                    border: Border.all(color: palette.border),
                  ),
                  child: Icon(
                    Icons.add,
                    size: 16,
                    color: palette.textSecondary,
                  ),
                ),
              ),
          ],
        ),
      ),
    );
  }
}

/// Карточка общего свободного слота «все свободны» в групповом режиме:
/// как [_FreeTimeCard] в личном режиме, но зеленоватая (device-фидбек:
/// «общая карточка зеленоватая»). «+» открывает шторку создания общей
/// задачи в этом окне (device-фидбек: «на таких карточках нужно добавить
/// кнопку + как на карточках "свободно" личной страницы»).
class _CommonFreeCard extends StatelessWidget {
  const _CommonFreeCard({required this.range, this.onAddTask});

  final TimeRange range;

  /// Быстрое действие «+ общая задача» — шторка создания.
  final VoidCallback? onAddTask;

  @override
  Widget build(BuildContext context) {
    final minutes = range.duration.inMinutes;
    final hours = minutes ~/ 60;
    final mins = minutes % 60;
    final label = hours > 0
        ? (mins > 0
            ? 'Все свободны • $hours ч $mins мин'
            : 'Все свободны • $hours ч')
        : 'Все свободны • $mins мин';
    // Тело карточки открывает композер (как у _FreeTimeCard); вложенный
    // «+» выигрывает арену жестов как внутренний распознаватель.
    return GestureDetector(
      behavior: HitTestBehavior.opaque,
      onTap: onAddTask,
      child: Container(
        margin: const EdgeInsets.only(left: 12, right: 4, bottom: 3),
        padding: const EdgeInsets.symmetric(horizontal: 12),
        alignment: Alignment.centerLeft,
        decoration: BoxDecoration(
          color: const Color(0xFF30D158).withValues(alpha: 0.15),
          borderRadius: BorderRadius.circular(16),
          border: Border.all(
            color: const Color(0xFF30D158).withValues(alpha: 0.45),
          ),
        ),
        child: Row(
        children: [
          Expanded(
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  label,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: const TextStyle(
                    color: Color(0xFF30D158),
                    fontSize: 13,
                    fontWeight: FontWeight.w500,
                    fontFeatures: [FontFeature.tabularFigures()],
                  ),
                ),
                Text(
                  '${_hm(range.start)}–${_hm(range.end)}',
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(
                    color: const Color(0xFF30D158).withValues(alpha: 0.75),
                    fontSize: 11,
                    fontFeatures: const [FontFeature.tabularFigures()],
                  ),
                ),
              ],
            ),
          ),
          if (onAddTask != null)
            GestureDetector(
              behavior: HitTestBehavior.opaque,
              onTap: onAddTask,
              child: Container(
                width: 24,
                height: 24,
                decoration: BoxDecoration(
                  shape: BoxShape.circle,
                  border: Border.all(
                    color: const Color(0xFF30D158).withValues(alpha: 0.6),
                  ),
                ),
                child: const Icon(
                  Icons.add,
                  size: 16,
                  color: Color(0xFF30D158),
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }
}

class _SmartGapBlock extends StatelessWidget {
  const _SmartGapBlock({
    required this.gap,
    required this.dayStart,
    required this.pxPerHour,
    required this.palette,
    required this.suggestedTask,
    required this.onAddTask,
    this.mapper,
  });

  final SmartGap gap;
  final DateTime dayStart;
  final double pxPerHour;

  /// Сжатая раскладка: null - линейная шкала.
  final TimelineCoordinateMapper? mapper;
  final TimelinePalette palette;
  final SchedulableRef? suggestedTask;
  final void Function(SmartGap) onAddTask;

  @override
  Widget build(BuildContext context) {
    final m = mapper;
    final top = m?.yFor(gap.start) ?? timeToY(dayStart, gap.start, pxPerHour);
    final height = m?.heightForRange(from: gap.start, to: gap.end) ??
        gap.duration.inMinutes / 60.0 * pxPerHour;
    if (height < 40) {
      // То же правило, что и в _NowLine: пустой блок — только как
      // Positioned-ребёнок канвы Stack, иначе канва схлопывается в
      // нулевую ширину. Малое свободное окно (высота < 40 px: сжатый
      // режим, шаг зума < 40 px/час) воспроизводило это при смене
      // режима — в том числе «пинчем».
      return const Positioned(
        left: 0,
        top: 0,
        child: SizedBox.shrink(),
      );
    }

    final hours = gap.duration.inMinutes ~/ 60;
    final minutes = gap.duration.inMinutes % 60;
    final durationLabel = hours > 0
        ? (minutes > 0 ? '$hours ч $minutes мин' : '$hours ч')
        : '$minutes мин';

    // Сжатый режим: компактная строка «• Свободно 2 ч 30 мин» с кнопкой «+»
    // (полная карточка с двумя строками не влезает в сжатую высоту).
    if (m != null && m.mode == TimelineScaleMode.compressed) {
      return Positioned(
        left: TimelineGeometry.contentLeft,
        right: TimelineGeometry.contentRight,
        top: top + 2,
        height: height - 4,
        child: Row(
          children: [
            Expanded(
              child: Text(
                '• Свободно $durationLabel',
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: TextStyle(
                  color: palette.textSecondary,
                  fontSize: 11,
                  fontFeatures: const [FontFeature.tabularFigures()],
                ),
              ),
            ),
            const SizedBox(width: 8),
            GestureDetector(
              behavior: HitTestBehavior.opaque,
              onTap: () => onAddTask(gap),
              child: Container(
                width: 24,
                height: 24,
                decoration: BoxDecoration(
                  color: palette.chipBg,
                  shape: BoxShape.circle,
                  border: Border.all(color: palette.border),
                ),
                child: Icon(Icons.add, size: 14, color: palette.textPrimary),
              ),
            ),
          ],
        ),
      );
    }

    final left = TimelineGeometry.contentLeft;
    final right = TimelineGeometry.contentRight;

    final accent = switch (gap.kind) {
      SmartGapKind.highEnergy => const Color(0xFF30D158),
      SmartGapKind.meal => const Color(0xFFFFB300),
      SmartGapKind.rest => const Color(0xFFFF9F0A),
      _ => const Color(0xFF64D2FF),
    };

    return Positioned(
      left: left,
      right: right,
      top: top + 2,
      height: height - 4,
      child: Container(
        padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
        decoration: BoxDecoration(
          color: accent.withValues(alpha: 0.06),
          borderRadius: BorderRadius.circular(14),
          border: Border.all(color: accent.withValues(alpha: 0.22)),
        ),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              children: [
                Text(
                  '${_hm(gap.start)}–${_hm(gap.end)}',
                  style: TextStyle(
                    color: palette.textSecondary,
                    fontSize: 11,
                    fontFeatures: const [FontFeature.tabularFigures()],
                  ),
                ),
                const SizedBox(width: 8),
                Flexible(
                  child: Text(
                    '$durationLabel · ${gap.title}',
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(
                      color: palette.textPrimary,
                      fontSize: 12,
                      fontWeight: FontWeight.w600,
                    ),
                  ),
                ),
              ],
            ),
            const Spacer(),
            Row(
              children: [
                if (suggestedTask != null) ...[
                  Icon(
                    Icons.add_task,
                    size: 14,
                    color: palette.textSecondary,
                  ),
                  const SizedBox(width: 4),
                  Expanded(
                    child: Text(
                      suggestedTask!.model.title,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(
                        color: palette.textSecondary,
                        fontSize: 12,
                      ),
                    ),
                  ),
                ] else
                  const Spacer(),
                _AddTaskButton(
                  palette: palette,
                  onTap: () => onAddTask(gap),
                ),
              ],
            ),
          ],
        ),
      ),
    );
  }
}

/// Зона сна: в линейном режиме - штрихованная подложка с подписью; в сжатом -
/// тапабельный компактный блок (разворот по тапу).
class _SleepZoneBlock extends StatelessWidget {
  const _SleepZoneBlock({
    required this.gap,
    required this.dayStart,
    required this.mapper,
    required this.palette,
    required this.compressed,
    this.onToggle,
    this.cardLeft,
    this.cardWidth,
    this.subtle = false,
    this.packedTop,
    this.packedHeight,
  });

  final SmartGap gap;
  final DateTime dayStart;
  final TimelineCoordinateMapper mapper;
  final TimelinePalette palette;

  /// Сжатый режим: блок высотой 48px с подписью и длительностью.
  final bool compressed;
  final VoidCallback? onToggle;

  /// Позиция карточки в групповом режиме (правее нитей); null - слой канвы.
  final double? cardLeft;
  final double? cardWidth;
  final bool subtle;

  /// Упакованная позиция блока (цепочка упаковщика Сжатого): задана —
  /// сетка маппера не используется. Сон — полноправный блок цепочки:
  /// карточки сна ниже по дню на сетке наезжали на упакованных соседей
  /// (device-фидбек «карточки накладываются друг на друга»).
  final double? packedTop;
  final double? packedHeight;

  @override
  Widget build(BuildContext context) {
    const indigo = TimelinePalette.statusSleep;
    final minutes = gap.duration.inMinutes;
    final hours = minutes ~/ 60;
    final mins = minutes % 60;
    final durLabel = hours > 0
        ? (mins > 0 ? '$hours ч $mins мин' : '$hours ч')
        : '$mins мин';

    if (compressed) {
      final top = packedTop ?? mapper.yFor(gap.start);
      final height = mapper.heightForRange(from: gap.start, to: gap.end);
      final isExpandedBlock = height > 60 && height > minutes / 60.0 * 40;
      // packedHeight уже учитывает развёрнутость блока (упаковщик считает
      // её по той же expandedKeys): сетка — fallback (Шкала, пустая цепочка).
      final blockHeight = packedHeight ??
          (isExpandedBlock
              ? height
              : TimelineCoordinateMapper.compressedHeightDefault);
      final Widget inner = CustomPaint(
        // Штриховка зоны сна и в Сжатом — единый язык с «Шкалой»
        // (device-фидбек: в Сжатом штриховка пропадала). Штриховка = время
        // сна: отдых, подсказки задач здесь не предлагаются.
        foregroundPainter: DiagonalHatchPainter(
          color: indigo.withValues(alpha: subtle ? 0.10 : 0.20),
          radius: 12,
        ),
        child: Container(
          padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 6),
          decoration: BoxDecoration(
            color: indigo.withValues(alpha: subtle ? 0.06 : 0.12),
            borderRadius: BorderRadius.circular(12),
            border: Border.all(color: indigo.withValues(alpha: 0.25)),
          ),
          child: Row(
            children: [
              const Text('😴', style: TextStyle(fontSize: 12)),
              const SizedBox(width: 6),
              Expanded(
                child: Text(
                  'Сон · $durLabel  (${_hm(gap.start)}–${_hm(gap.end)})',
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(
                    color: palette.textPrimary,
                    fontSize: 11,
                    fontWeight: FontWeight.w600,
                    fontFeatures: const [FontFeature.tabularFigures()],
                  ),
                ),
              ),
            ],
          ),
        ),
      );
      final pos = cardLeft != null
          ? Positioned(
              left: cardLeft,
              width: cardWidth,
              top: top,
              height: blockHeight,
              child: GestureDetector(onTap: onToggle, child: inner),
            )
          : Positioned(
              left: TimelineGeometry.bgLeft,
              right: TimelineGeometry.contentRight,
              top: top,
              height: blockHeight,
              child: GestureDetector(onTap: onToggle, child: inner),
            );
      // Positioned обязан оборачивать GestureDetector, а не наоборот:
      // родительские данные Stack проходят только через компонентные
      // виджеты, GestureDetector же создаёт render object, и вложенный
      // в него Positioned падает с «ParentData is not StackParentData»,
      // ломая весь слой канвы (серый оверлей в release).
      return pos;
    }

    // Линейный режим: штрихованная зона на всю высоту интервала.
    final top = mapper.yFor(gap.start);
    final height = mapper.heightForRange(from: gap.start, to: gap.end);
    return Positioned(
      left: cardLeft ?? TimelineGeometry.bgLeft,
      width: cardWidth,
      right: cardLeft == null ? TimelineGeometry.contentRight : null,
      top: top,
      height: height,
      child: CustomPaint(
        painter: SleepZonePainter(
          color: indigo.withValues(alpha: subtle ? 0.08 : 0.14),
        ),
        child: Align(
          alignment: Alignment.topLeft,
          child: Padding(
            padding: const EdgeInsets.fromLTRB(14, 8, 14, 0),
            child: Text(
              '😴 Сон (${_hm(gap.start)} – ${_hm(gap.end)})',
              style: TextStyle(
                color: indigo,
                fontSize: 12,
                fontWeight: FontWeight.w600,
                fontFeatures: const [FontFeature.tabularFigures()],
              ),
            ),
          ),
        ),
      ),
    );
  }
}

/// Липкая шапка аватаров группового режима: закреплена над канвой (вне
/// вертикального скролла). Аватары+точки над нитями группового вида:
/// центр i-го аватара = axisX + i * trackColumnWidth — та же сетка, что
/// у нитей в канвасе (крайний аватар над крайней нитью, фидбек A15).
class _GroupAvatarHeader extends StatelessWidget {
  const _GroupAvatarHeader({
    required this.participants,
    required this.palette,
    required this.selectedId,
    required this.effectivePolicy,
    required this.onSelect,
    this.onReselect,
  });

  final List<User> participants;
  final TimelinePalette palette;
  final String selectedId;
  final NotificationPolicy? Function(String userId) effectivePolicy;
  final void Function(String userId) onSelect;

  /// Повторный тап на уже активный аватар: открыть шторку состояний.
  final void Function(String userId)? onReselect;

  @override
  Widget build(BuildContext context) {
    // Высота = аватар 22 + 2 + точка 14 = 38: без лишнего воздуха снизу,
    // зелёные точки прилегают к верхнему краю полотна нитей.
    return SizedBox(
      height: 38,
      child: Row(
        children: [
          // Центр i-го аватара = axisX + i * trackColumnWidth (сетка нитей):
          // отступ 42 = axisX − trackColumnWidth/2, дальше по колонке 32.
          SizedBox(
              width: TimelineGeometry.axisX -
                  TimelineGeometry.trackColumnWidth / 2),
          for (final user in participants)
            SizedBox(
              width: TimelineGeometry.trackColumnWidth,
              child: Center(
                child: GestureDetector(
                  onTap: () {
                    if (user.id == selectedId) {
                      onReselect?.call(user.id);
                    } else {
                      onSelect(user.id);
                    }
                  },
                  child: Column(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      _Avatar(
                        user: user,
                        palette: palette,
                        selected: user.id == selectedId,
                      ),
                      const SizedBox(height: 2),
                      _AvailabilityDot(
                        policy: effectivePolicy(user.id),
                      ),
                    ],
                  ),
                ),
              ),
            ),
        ],
      ),
    );
  }
}

/// Карточка состояния в шторке состояний: маркер цвета, метка, пресеты
/// интенсивности (утверждённая таблица), чипы доменов для мгновенного
/// шаринга и обоснование прогноза.
class _StateSheetCard extends StatelessWidget {
  const _StateSheetCard({
    required this.state,
    required this.palette,
    required this.domains,
    required this.onPreset,
    required this.onToggleDomain,
    this.rationale,
  });

  final ContextStateNode state;
  final TimelinePalette palette;
  final List<Domain> domains;
  final void Function(double intensity) onPreset;
  final void Function(String domainId, bool share) onToggleDomain;
  final String? rationale;

  /// Пресеты по классу состояния (утверждённая таблица).
  List<(String, double)> get presets {
    final s = state;
    if (s is SleepState) {
      return const [
        ('Отлично', 0.9),
        ('Нормально', 0.55),
        ('Плохо', 0.25),
      ];
    }
    if (s is FatigueState) {
      return const [
        ('Лёгкая', 0.15),
        ('Средняя', 0.45),
        ('Тяжёлая', 0.85),
      ];
    }
    if (s is HungerState) {
      // lastMealAt = now — единственный изменяемый аспект (final-поле).
      return const [('Только что поел', 0.05)];
    }
    if (s is MoodState) {
      return const [
        ('Отличное', 0.9),
        ('Нейтральное', 0.5),
        ('Плохое', 0.2),
      ];
    }
    if (s is LifePhaseState) {
      return const [
        ('Начало', 0.25),
        ('Разгар', 0.5),
        ('Завершение', 0.85),
      ];
    }
    return const [];
  }

  @override
  Widget build(BuildContext context) {
    final color = Color(state.visualHint.argb);
    final shared = state.sharedWithDomainIds;
    return Container(
      margin: const EdgeInsets.only(bottom: 8),
      padding: const EdgeInsets.all(12),
      decoration: BoxDecoration(
        color: palette.chipBg.withValues(alpha: 0.5),
        borderRadius: BorderRadius.circular(12),
        border: Border.all(color: palette.border, width: 1),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Container(
                width: 10,
                height: 10,
                decoration: BoxDecoration(color: color, shape: BoxShape.circle),
              ),
              const SizedBox(width: 8),
              Expanded(
                child: Text(
                  stateLabel(state),
                  style: TextStyle(
                    color: palette.textPrimary,
                    fontSize: 13,
                    fontWeight: FontWeight.w600,
                  ),
                ),
              ),
              if (state.isPredicted)
                Icon(Icons.auto_awesome,
                    size: 12, color: palette.textSecondary),
            ],
          ),
          const SizedBox(height: 8),
          // Пресеты: чипы интенсивности; каждый тап применяет пресет.
          Wrap(
            spacing: 6,
            runSpacing: 6,
            children: [
              for (final (label, value) in presets)
                ActionChip(
                  label: Text(label),
                  visualDensity: VisualDensity.compact,
                  onPressed: () => onPreset(value),
                ),
            ],
          ),
          if (rationale != null) ...[
            const SizedBox(height: 6),
            Text(
              rationale!,
              style: TextStyle(
                color: palette.textSecondary,
                fontSize: 11,
              ),
            ),
          ],
          // Чипы доменов: мгновенный toggle шаринга.
          if (domains.isNotEmpty) ...[
            const SizedBox(height: 8),
            Wrap(
              spacing: 6,
              runSpacing: 6,
              children: [
                for (final domain in domains)
                  FilterChip(
                    label: Text(domain.title),
                    visualDensity: VisualDensity.compact,
                    selected: shared.contains(domain.id),
                    onSelected: (selected) =>
                        onToggleDomain(domain.id, selected),
                  ),
              ],
            ),
          ],
        ],
      ),
    );
  }
}

/// Кнопка «+ Задача».
class _AddTaskButton extends StatelessWidget {
  const _AddTaskButton({required this.palette, required this.onTap});

  final TimelinePalette palette;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    return GestureDetector(
      onTap: onTap,
      child: Container(
        padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 5),
        decoration: BoxDecoration(
          color: palette.card,
          borderRadius: BorderRadius.circular(999),
          border: Border.all(color: palette.border),
        ),
        child: Text(
          '+ Задача',
          style: TextStyle(
            color: palette.textPrimary,
            fontSize: 12,
            fontWeight: FontWeight.w600,
          ),
        ),
      ),
    );
  }
}

/// Блок события: бейдж на оси (x = 58) + prep-буфер (пунктир) + карточка.
class _EventBlock extends StatelessWidget {
  const _EventBlock({
    required this.node,
    required this.dayStart,
    required this.pxPerHour,
    required this.palette,
    required this.usersById,
    required this.domainsById,
    required this.geoTasks,
    this.mapper,
    this.visibility,
    this.onTap,
    this.onNotificationTap,
    this.onToggleExpanded,
  });

  final SchedulableRef node;
  final DateTime dayStart;
  final double pxPerHour;
  final TimelinePalette palette;
  final Map<String, User> usersById;
  final Map<String, Domain> domainsById;
  final List<GeoNodeRef> geoTasks;

  /// Сжатая раскладка дня: null - линейная шкала.
  final TimelineCoordinateMapper? mapper;

  /// Приватность показа (групповой вид): null - полный показ (личный режим).
  final SlotVisibility? visibility;
  final VoidCallback? onTap;
  final VoidCallback? onNotificationTap;

  /// Тап по сжатому блоку: разворот/сворачивание.
  final VoidCallback? onToggleExpanded;

  @override
  Widget build(BuildContext context) {
    final tr = node.timeRange!;
    final m = mapper;
    // Единая геометрия блока (TimelineBlockLayout из layoutForRange): края
    // капсулы на оси и карточки совпадают пиксель-в-пиксель. В сжатом
    // режиме высота клампится в minCardHeight, prep-буфер фикс. 32px.
    // В «Шкале» раскладку коллизий даёт движок (resolveScaledCollisions):
    // карточки режутся границами по центру пересечения пилюль — маскировать
    // наезд больше не нужно.
    final layout = m?.layoutForRange(tr);
    final top = layout?.top ?? timeToY(dayStart, tr.start, pxPerHour);
    final height = layout?.height ??
        (timeToY(dayStart, tr.end, pxPerHour) - top)
            .clamp(30.0, double.infinity);
    final prep = node.prepBuffer;
    final hasPrep = prep != null && prep.duration > Duration.zero;
    // Prep всегда пристёгнут строго сверху своего события (prepTop = top -
    // prepHeight); в «Шкале» prep-карточка может занимать кусок до границы
    // коллизии — раскладку даёт движок (prepTop/prepHeight в override).
    final prepTop = hasPrep
        ? top -
            (layout?.prepHeight ?? prep.duration.inMinutes / 60.0 * pxPerHour)
        : top;
    final prepHeight = top - prepTop;

    // «Нужен исполнитель» — янтарь статусной палитры вместо цвета домена.
    final domainColor = node.needsExecutor
        ? TimelinePalette.statusHunger
        : domainColorFor(node.model, domainsById, TimelinePalette.accent,
            domainIds: node.domainIds);
    final accent = domainColor;
    final masked = visibility != null && visibility != SlotVisibility.full;

    return Positioned(
      left: TimelineGeometry.axisX - TimelineGeometry.badgeSize / 2 + 1,
      right: 0,
      top: hasPrep ? prepTop : top,
      height: prepHeight + height,
      child: Stack(
        clipBehavior: Clip.none,
        children: [
          // Бейдж события на оси заменён пилюлей Pill Nodes (LifeAxisPainter):
          // капсула с иконкой рисуется на оси пейнтером.
          // Prep-буфер (пунктирная карточка над событием) - тап открывает
          // гео-чипы/задачи prep.
          if (hasPrep)
            Positioned(
              left: TimelineGeometry.contentLeft - TimelineGeometry.axisX,
              top: 0,
              height: prepHeight.clamp(30.0, double.infinity),
              child: SizedBox(
                width: MediaQuery.of(context).size.width -
                    TimelineGeometry.contentLeft -
                    TimelineGeometry.contentRight,
                child: _PrepCard(
                  buffer: prep,
                  geoTasks: geoTasks,
                  palette: palette,
                  accent: accent,
                  // Prep-карточка НЕ раскрывает событие-родителя: expanded
                  // меняется только тапом по самой карточке события (fix:
                  // тап по «Дорога в студию» разворачивал «Репетицию
                  // группы», т.к. prep шарил onToggleExpanded родителя).
                  // Prep нерасширяем по дизайну — тап по нему ничего не
                  // делает (гео-чип «По пути» сохраняет свой тап внутри).
                  onTap: null,
                ),
              ),
            ),
          // Основная карточка события.
          Positioned(
            left: TimelineGeometry.contentLeft - TimelineGeometry.axisX,
            top: top - prepTop,
            height: height,
            child: SizedBox(
              width: MediaQuery.of(context).size.width -
                  TimelineGeometry.contentLeft -
                  TimelineGeometry.contentRight,
              child: masked
                  ? _MaskedEventCard(
                      node: node,
                      color: accent,
                      palette: palette,
                      visibility: visibility!,
                      showTime: height >= 44,
                    )
                  : _EventCard(
                      node: node,
                      color: accent,
                      palette: palette,
                      usersById: usersById,
                      showTime: height >= 44,
                      attention: node.needsExecutor,
                      onTap: onTap,
                      policy: node.asSchedulable.notificationPolicy,
                      onPolicyTap: onNotificationTap,
                      flushBottom: layout?.flushBottom ?? false,
                    ),
            ),
          ),
        ],
      ),
    );
  }
}

/// Карточка замаскированного события (categoryOnly / busyOnly): штриховка,
/// без деталей, не кликается.
class _MaskedEventCard extends StatelessWidget {
  const _MaskedEventCard({
    required this.node,
    required this.color,
    required this.palette,
    required this.visibility,
    this.showTime = false,
  });

  final SchedulableRef node;
  final Color color;
  final TimelinePalette palette;
  final SlotVisibility visibility;

  /// Строка интервала времени — как на обычных карточках (фидбек: «на
  /// карточках типа "занят" нужно писать временной промежуток»).
  final bool showTime;

  @override
  Widget build(BuildContext context) {
    final label = busyMaskLabel(node);
    final body = palette.card.withValues(alpha: 0.6);
    return Container(
      margin: const EdgeInsets.only(left: 12, right: 4, bottom: 3),
      decoration: BoxDecoration(
        color: body,
        borderRadius: BorderRadius.circular(16),
        border: Border.all(color: palette.border),
      ),
      child: Stack(
        children: [
          Positioned.fill(
            child: IgnorePointer(
              child: CustomPaint(
                painter: DiagonalHatchPainter(
                  color: palette.textSecondary.withValues(alpha: 0.12),
                ),
              ),
            ),
          ),
          Padding(
            padding: const EdgeInsets.symmetric(horizontal: 12),
            child: Column(
              mainAxisAlignment: MainAxisAlignment.center,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Row(
                  children: [
                    Icon(
                      visibility == SlotVisibility.categoryOnly
                          ? Icons.label_outline
                          : Icons.lock_outline,
                      size: 13,
                      color: palette.textSecondary,
                    ),
                    const SizedBox(width: 6),
                    Expanded(
                      child: Text(
                        label,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: TextStyle(
                          color: palette.textSecondary,
                          fontSize: 13,
                          fontWeight: FontWeight.w600,
                        ),
                      ),
                    ),
                  ],
                ),
                if (showTime)
                  Text(
                    '${_hm(node.timeRange!.start)}–${_hm(node.timeRange!.end)}',
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(
                      color: palette.textSecondary,
                      fontSize: 12,
                      fontFeatures: const [FontFeature.tabularFigures()],
                    ),
                  ),
              ],
            ),
          ),
        ],
      ),
    );
  }
}

/// Карточка события: заголовок, время, тег домена, аватарки участников.
class _EventCard extends StatelessWidget {
  const _EventCard({
    required this.node,
    required this.color,
    required this.palette,
    required this.usersById,
    required this.showTime,
    this.onTap,
    this.policy,
    this.onPolicyTap,
    this.attention = false,
    this.flushBottom = false,
  });

  final SchedulableRef node;
  final Color color;
  final TimelinePalette palette;
  final Map<String, User> usersById;
  final bool showTime;
  final VoidCallback? onTap;
  final NotificationPolicy? policy;
  final VoidCallback? onPolicyTap;

  /// «Нужен исполнитель»: время стоит, исполнитель не назван. Карточка
  /// подчёркнута янтарем статусной палитры, справа - значок поручения
  /// вместо пустого места аватаров.
  final bool attention;

  /// Визуальная стыковка с нижним коллайдером: нижний margin 3 → 0
  /// («карточки коллизий вплотную»). Иначе геометрическая стыковка
  /// оставляла container-щель.
  final bool flushBottom;

  @override
  Widget build(BuildContext context) {
    final tr = node.timeRange!;
    final model = node.model;
    // Хозяева дела (SchedulableRef.owners): исполнитель, если он назван,
    // иначе участники - прежние исполнители в стеке аватаров не остаются.
    final participants = node.owners
        .map((id) => usersById[id])
        .whereType<User>()
        .toList();

    final card = Opacity(
      opacity: 1,
      child: Container(
        margin:
            EdgeInsets.only(left: 12, right: 4, bottom: flushBottom ? 0 : 3),
        padding: const EdgeInsets.symmetric(horizontal: 12),
        decoration: BoxDecoration(
          color: palette.card,
          borderRadius: BorderRadius.circular(16),
          // «Нужен исполнитель»: рамка янтарем статусной палитры.
          border: Border.all(
            color: attention ? TimelinePalette.statusHunger : palette.border,
            width: attention ? 1.5 : 1,
          ),
        ),
        child: Row(
          children: [
            Container(
              width: 3,
              height: double.infinity,
              margin: const EdgeInsets.symmetric(vertical: 10),
              decoration: BoxDecoration(
                color: color,
                borderRadius: BorderRadius.circular(2),
              ),
            ),
            const SizedBox(width: 10),
            Expanded(
              child: Column(
                mainAxisAlignment: MainAxisAlignment.center,
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Flexible(
                    child: Text(
                      model.title,
                      // maxLines: 2: заголовок важнее бейджа — при длинном
                      // титуле + бейдже политики («Репетиция груп…») бейдж
                      // уходит в мета-строку, заголовок показывает максимум.
                      // Flexible внутри Column: строки эллипсизируются под
                      // оставшуюся высоту, переполнения карточки нет ни при
                      // каком textScale.
                      maxLines: 2,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(
                        color: palette.textPrimary,
                        fontSize: 14,
                        fontWeight: FontWeight.w600,
                      ),
                    ),
                  ),
                  // Мета-строка: время + бейдж политики. Бейдж ПЕРЕнесён
                  // с главного Row: со стеком аватаров справа Expanded
                  // заголовка сжимался до ~15px («Репетиция груп…»).
                  // Здесь конкуренция только с временем; Flexible сжимает
                  // время, бейдж остаётся тапабельным целиком.
                  Row(
                    children: [
                      if (showTime)
                        Flexible(
                          child: Text(
                            '${_hm(tr.start)}–${_hm(tr.end)}',
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: TextStyle(
                              color: palette.textSecondary,
                              fontSize: 12,
                              fontFeatures: const [
                                FontFeature.tabularFigures(),
                              ],
                            ),
                          ),
                        ),
                      if (policy != null &&
                          policy!.mode != NotificationMode.allowAll) ...[
                        const SizedBox(width: 6),
                        // Flexible: в узкой карточке группы время + бейдж
                        // не влезают в строку (overflow 63px в тестовой
                        // раскладке); FittedBox сжимает бейдж, тапабельность
                        // сохраняется.
                        Flexible(
                          child: GestureDetector(
                            onTap: onPolicyTap,
                            child: FittedBox(
                              child: _PolicyBadge(
                                policy: policy!,
                                palette: palette,
                              ),
                            ),
                          ),
                        ),
                      ],
                    ],
                  ),
                ],
              ),
            ),
            if (participants.isNotEmpty) ...[
              const SizedBox(width: 8),
              _AvatarStack(users: participants, palette: palette),
            ] else if (attention) ...[
              const SizedBox(width: 8),
              const Icon(
                Icons.assignment_ind_outlined,
                size: 20,
                color: TimelinePalette.statusHunger,
              ),
            ],
          ],
        ),
      ),
    );

    // Короткий тап - детали/разворот сжатого блока.
    return GestureDetector(
      onTap: onTap,
      child: card,
    );
  }
}

/// Компактный бейдж политики на карточке («🔕 Только Семья»).
class _PolicyBadge extends StatelessWidget {
  const _PolicyBadge({required this.policy, required this.palette});

  final NotificationPolicy policy;
  final TimelinePalette palette;

  @override
  Widget build(BuildContext context) {
    final icon = switch (policy.mode) {
      NotificationMode.muteAll => Icons.notifications_off_outlined,
      NotificationMode.criticalOnly => Icons.notifications_paused_outlined,
      _ => Icons.notifications_paused_outlined,
    };
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 3),
      decoration: BoxDecoration(
        color: palette.background,
        borderRadius: BorderRadius.circular(8),
        border: Border.all(color: palette.border),
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          Icon(icon, size: 11, color: palette.textSecondary),
          const SizedBox(width: 3),
          Text(
            policy.shortLabel,
            style: TextStyle(
              color: palette.textSecondary,
              fontSize: 10,
              fontWeight: FontWeight.w600,
            ),
          ),
        ],
      ),
    );
  }
}

/// Аватарки участников (стек кружков с инициалами).
class _AvatarStack extends StatelessWidget {
  const _AvatarStack({required this.users, required this.palette});

  final List<User> users;
  final TimelinePalette palette;

  @override
  Widget build(BuildContext context) {
    return SizedBox(
      width: users.length * 18.0 + 6,
      height: 22,
      child: Stack(
        children: [
          for (var i = 0; i < users.length; i++)
            Positioned(
              left: i * 18.0,
              child: _Avatar(user: users[i], palette: palette),
            ),
        ],
      ),
    );
  }
}

/// Аватарка: кружок с инициалом (или url-картинка, если есть).
class _Avatar extends StatelessWidget {
  const _Avatar(
      {required this.user, required this.palette, this.selected = false});

  final User user;
  final TimelinePalette palette;
  final bool selected;

  @override
  Widget build(BuildContext context) {
    final initial = user.name.isEmpty ? '?' : user.name[0].toUpperCase();
    final color = domainColor(user.id);
    return Container(
      width: 22,
      height: 22,
      decoration: BoxDecoration(
        shape: BoxShape.circle,
        color: color.withValues(alpha: selected ? 0.55 : 0.25),
        border: Border.all(
          color: selected ? color : palette.card,
          width: selected ? 2 : 1.5,
        ),
      ),
      alignment: Alignment.center,
      child: Text(
        initial,
        style: TextStyle(
          color: color,
          fontSize: 10,
          fontWeight: FontWeight.w700,
        ),
      ),
    );
  }
}

/// Prep-буфер: пунктирная карточка с чипом геолокации.
class _PrepCard extends StatelessWidget {
  const _PrepCard({
    required this.buffer,
    required this.geoTasks,
    required this.palette,
    required this.accent,
    this.onTap,
  });

  final TimeBuffer buffer;
  final List<GeoNodeRef> geoTasks;
  final TimelinePalette palette;
  final Color accent;

  /// Тап по гео-чипу: список гео-задач «по пути».
  final VoidCallback? onTap;

  @override
  Widget build(BuildContext context) {
    final minutes = buffer.duration.inMinutes;
    final label = buffer.routeLabel.isEmpty ? 'Подготовка' : buffer.routeLabel;

    return GestureDetector(
      onTap: onTap,
      behavior: HitTestBehavior.opaque,
      child: Container(
        // Без нижнего margin: prepBottom == eventTop, буфер прилегает к
        // карточке события вплотную как единая капсула.
        margin: const EdgeInsets.only(left: 12, right: 4),
        decoration: BoxDecoration(
          // Непрозрачный фон: prep визуально «пристёгнут» к своему событию
          // и не смешивается с карточками под ним.
          color: palette.card,
          borderRadius: BorderRadius.circular(14),
        ),
        child: CustomPaint(
          foregroundPainter: DashedBorderPainter(
            color: accent.withValues(alpha: 0.45),
          ),
          child: Container(
            decoration: BoxDecoration(
              color: accent.withValues(alpha: 0.05),
              borderRadius: BorderRadius.circular(14),
            ),
            child: Row(
              // Компактная строка: центр по вертикали без вертикального
              // padding'а — карточка занимает минимальную высоту ~30px.
              children: [
                Icon(Icons.route_outlined, size: 14, color: accent),
                const SizedBox(width: 6),
                Expanded(
                  child: Text(
                    '$label · $minutes мин',
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(
                      color: palette.textSecondary,
                      fontSize: 11,
                    ),
                  ),
                ),
                if (geoTasks.isNotEmpty)
                  GestureDetector(
                    onTap: onTap,
                    child: Container(
                      padding: const EdgeInsets.symmetric(
                          horizontal: 8, vertical: 3),
                      decoration: BoxDecoration(
                        color: accent.withValues(alpha: 0.14),
                        borderRadius: BorderRadius.circular(999),
                      ),
                      child: Text(
                        '📍 По пути: ${geoTasks.length} ${_plural(geoTasks.length)}',
                        style: TextStyle(
                          color: palette.textPrimary,
                          fontSize: 10,
                          fontWeight: FontWeight.w600,
                        ),
                      ),
                    ),
                  ),
              ],
            ),
          ),
        ),
      ),
    );
  }

  static String _plural(int n) {
    if (n % 10 == 1 && n % 100 != 11) return 'покупка';
    if ({2, 3, 4}.contains(n % 10) && !{12, 13, 14}.contains(n % 100)) {
      return 'покупки';
    }
    return 'покупок';
  }
}

/// Правая панель (широкие экраны): участники с состояниями + подсказки.
class _SidePanel extends StatelessWidget {
  const _SidePanel({
    required this.plan,
    required this.states,
    required this.usersById,
    required this.palette,
  });

  final TimelinePlan plan;
  final List<ContextStateNode> states;
  final Map<String, User> usersById;
  final TimelinePalette palette;

  @override
  Widget build(BuildContext context) {
    final gaps = plan.smartGaps.where((g) => g.isFree).toList();
    return ListView(
      padding: const EdgeInsets.all(16),
      children: [
        Text(
          AppLocalizations.of(context).lifeTimelineHints,
          style: TextStyle(
            color: palette.textSecondary,
            fontSize: 11,
            fontWeight: FontWeight.w600,
            letterSpacing: 0.5,
          ),
        ),
        const SizedBox(height: 8),
        for (final gap in gaps.take(4))
          _PanelRow(
            palette: palette,
            leading: Icon(
              switch (gap.kind) {
                SmartGapKind.highEnergy => Icons.bolt,
                SmartGapKind.meal => Icons.restaurant_outlined,
                SmartGapKind.rest => Icons.self_improvement,
                _ => Icons.center_focus_strong,
              },
              size: 15,
              color: palette.textSecondary,
            ),
            text: '${_hm(gap.start)}–${_hm(gap.end)} · ${gap.title}',
          ),
        const SizedBox(height: 16),
        Text(
          AppLocalizations.of(context).lifeTimelineParticipants,
          style: TextStyle(
            color: palette.textSecondary,
            fontSize: 11,
            fontWeight: FontWeight.w600,
            letterSpacing: 0.5,
          ),
        ),
        const SizedBox(height: 8),
        for (final state in states)
          _ParticipantRow(
            state: state,
            user: usersById[state.ownerId],
            palette: palette,
          ),
      ],
    );
  }
}

/// Простая строка панели.
class _PanelRow extends StatelessWidget {
  const _PanelRow({
    required this.leading,
    required this.text,
    required this.palette,
  });

  final Widget leading;
  final String text;
  final TimelinePalette palette;

  @override
  Widget build(BuildContext context) {
    return Container(
      margin: const EdgeInsets.only(bottom: 8),
      padding: const EdgeInsets.all(10),
      decoration: BoxDecoration(
        color: palette.card,
        borderRadius: BorderRadius.circular(14),
        border: Border.all(color: palette.border),
      ),
      child: Row(
        children: [
          leading,
          const SizedBox(width: 8),
          Expanded(
            child: Text(
              text,
              style: TextStyle(
                color: palette.textPrimary,
                fontSize: 13,
              ),
            ),
          ),
        ],
      ),
    );
  }
}

/// Строка участника: аватарка, имя, человекочитаемый статус.
class _ParticipantRow extends StatelessWidget {
  const _ParticipantRow({
    required this.state,
    required this.user,
    required this.palette,
  });

  final ContextStateNode state;
  final User? user;
  final TimelinePalette palette;

  @override
  Widget build(BuildContext context) {
    final color = Color(state.visualHint.argb);
    final name = user == null || user!.name.isEmpty ? 'Я' : user!.name;
    return Container(
      margin: const EdgeInsets.only(bottom: 8),
      padding: const EdgeInsets.all(10),
      decoration: BoxDecoration(
        color: palette.card,
        borderRadius: BorderRadius.circular(14),
        border: Border.all(color: palette.border),
      ),
      child: Row(
        children: [
          _Avatar(user: user ?? User(id: '', name: 'Я'), palette: palette),
          const SizedBox(width: 10),
          Expanded(
            child: Text(
              '$name · ${stateLabel(state)}',
              style: TextStyle(
                color: palette.textPrimary,
                fontSize: 13,
              ),
            ),
          ),
          Container(
            width: 8,
            height: 8,
            decoration: BoxDecoration(color: color, shape: BoxShape.circle),
          ),
        ],
      ),
    );
  }
}

/// Сквозная зелёная полоса окна «все свободны» через нити группы.
String _hm(DateTime t) =>
    '${t.hour.toString().padLeft(2, '0')}:${t.minute.toString().padLeft(2, '0')}';

/// Индикатор доступности рядом с аватаром: зелёная точка = «на связи»,
/// перечёркнутый колокольчик = «не беспокоить, доступны только срочные».
class _AvailabilityDot extends StatelessWidget {
  const _AvailabilityDot({required this.policy});

  final NotificationPolicy? policy;

  @override
  Widget build(BuildContext context) {
    final mode = policy?.mode ?? NotificationMode.allowAll;
    final dnd = mode == NotificationMode.muteAll ||
        mode == NotificationMode.criticalOnly;
    return Container(
      width: 14,
      height: 14,
      decoration: BoxDecoration(
        color: dnd ? const Color(0xFF1C1C1E) : const Color(0xFF30D158),
        shape: BoxShape.circle,
        // Обводка цветом фона: точка состыкована с концом нити (белая
        // рамка давала «отрыв» от нити на цветном фоне).
        border: Border.all(
          color: TimelinePalette.of(Theme.of(context).brightness).background,
          width: 1.2,
        ),
      ),
      alignment: Alignment.center,
      child: dnd
          ? const Icon(Icons.notifications_off,
              size: 8, color: Color(0xFFFF9F0A))
          : null,
    );
  }
}

/// Нижний закрепленный док (Thumb Zone): строка чипов состояний и
/// переключателей («День / Неделя», «Шкала / Сжатый») + горизонтальная
/// лента вкладок «Лично» + домены с автоцентрированием активного.
class _BottomControlDock extends StatefulWidget {
  const _BottomControlDock({
    required this.palette,
    required this.domains,
    required this.activeDomainId,
    required this.mode,
    required this.weekMode,
    required this.viewedDay,
    required this.personalLabel,
    required this.eventsForWeek,
    required this.onDomainSelect,
    required this.onPersonal,
    required this.onWeek,
    required this.onDayTap,
  });

  final TimelinePalette palette;
  final List<Domain> domains;
  final String? activeDomainId;
  final TimelineMode mode;
  final bool weekMode;
  final DateTime viewedDay;
  final String personalLabel;

  /// Счёт событий по каждому дню недели (ключ — дата, 7 дней от начала
  /// недели) — для микро-точек под датами недельного скраббера.
  final Map<DateTime, int> Function(DateTime weekStart) eventsForWeek;
  final void Function(String) onDomainSelect;
  final VoidCallback onPersonal;
  final VoidCallback onWeek;

  /// Тап по дню скраббера: смотрим этот день в дневном режиме.
  final void Function(DateTime day) onDayTap;

  @override
  State<_BottomControlDock> createState() => _BottomControlDockState();
}

class _BottomControlDockState extends State<_BottomControlDock> {
  final ScrollController _tabsController = ScrollController();

  // --- Недельный пейджер скраббера ---
  // Бесконечная лента недель: страница p — неделя, отстоящая от якорной
  // (неделя «сегодня» по локали телефона) на (p − _kWeekAnchor) недель.
  // Якорь и первый день недели фиксируются один раз в
  // didChangeDependencies — страницы не плывут между сборками.
  static const int _kWeekAnchor = 100000;
  PageController? _weekController;
  int _firstDayOfWeek = DateTime.monday;
  DateTime? _anchorWeek;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    if (_weekController != null) return;
    // MaterialLocalizations.firstDayOfWeekIndex: 0 = воскресенье,
    // иначе индекс = номеру дня недели (1=Пн..7=Вс) первого дня.
    final idx = MaterialLocalizations.of(context).firstDayOfWeekIndex;
    _firstDayOfWeek = idx == 0 ? DateTime.sunday : idx;
    _anchorWeek = weekStartFor(DateTime.now(), _firstDayOfWeek);
    _weekController = PageController(
      initialPage: _pageForWeek(widget.viewedDay),
    );
    WidgetsBinding.instance.addPostFrameCallback((_) => _centerActiveTab());
  }

  /// Индексы элементов ленты: «Лично» + домены (порядок фиксирован).
  int get _activeTabIndex =>
      widget.mode == TimelineMode.personalFocus ? 0 : _domainIndex + 1;

  int get _domainIndex =>
      widget.domains.indexWhere((d) => d.id == widget.activeDomainId);

  @override
  void didUpdateWidget(_BottomControlDock oldWidget) {
    super.didUpdateWidget(oldWidget);
    WidgetsBinding.instance.addPostFrameCallback((_) => _centerActiveTab());
    // День сменили не свайпом ленты (упор на канве, тап по дню другой
    // недели, календарь) — лента плавно едет к его неделе.
    _syncWeekPage();
  }

  @override
  void dispose() {
    _tabsController.dispose();
    _weekController?.dispose();
    super.dispose();
  }

  DateTime get _anchorWeekStart =>
      _anchorWeek ?? weekStartFor(DateTime.now(), _firstDayOfWeek);

  DateTime _weekStartForPage(int page) =>
      _anchorWeekStart.add(Duration(days: (page - _kWeekAnchor) * 7));

  int _pageForWeek(DateTime day) =>
      _kWeekAnchor +
      weekStartFor(day, _firstDayOfWeek).difference(_anchorWeekStart).inDays ~/
          7;

  /// День недели на странице [page], сохраняющий слот просматриваемого
  /// дня (вт → вт соседней недели): свайп ленты = прыжок на неделю.
  DateTime _dayForPage(int page) => _weekStartForPage(page)
      .add(Duration(days: weekDaySlot(widget.viewedDay, _firstDayOfWeek)));

  void _handleWeekPageChanged(int page) {
    final current = widget.viewedDay;
    final target = _dayForPage(page);
    if (target ==
        DateTime(current.year, current.month, current.day)) {
      return;
    }
    // Тактильный щелчок малой амплитуды на коммите недели.
    HapticFeedback.selectionClick();
    widget.onDayTap(target);
  }

  void _syncWeekPage() {
    final c = _weekController;
    if (c == null || !c.hasClients) return;
    final expected = _pageForWeek(widget.viewedDay);
    if (c.page?.round() == expected) return;
    c.animateToPage(
      expected,
      duration: const Duration(milliseconds: 260),
      curve: Curves.easeOutCubic,
    );
  }

  /// Долгий тап по кнопке недели: попап-календарь (месяц/год) с выбором
  /// произвольного дня.
  Future<void> _pickArbitraryDay() async {
    final picked = await showDatePicker(
      context: context,
      initialDate: widget.viewedDay,
      firstDate: DateTime(2000),
      lastDate: DateTime(2100),
    );
    if (picked == null || !mounted) return;
    HapticFeedback.selectionClick();
    widget.onDayTap(DateTime(picked.year, picked.month, picked.day));
  }

  /// Плавное центрирование активного домена по центру экрана (animateTo).
  void _centerActiveTab() {
    if (!_tabsController.hasClients) return;
    final viewport = _tabsController.position.viewportDimension;
    final itemWidth = _tabItemWidth;
    final target = (_activeTabIndex * itemWidth + itemWidth / 2 - viewport / 2)
        .clamp(0.0, _tabsController.position.maxScrollExtent);
    _tabsController.animateTo(
      target,
      duration: const Duration(milliseconds: 260),
      curve: Curves.easeOutCubic,
    );
  }

  static const double _tabItemWidth = 112;

  @override
  Widget build(BuildContext context) {
    final p = widget.palette;
    final viewed = widget.viewedDay;
    final today = DateTime.now();
    final realToday = DateTime(today.year, today.month, today.day);
    final normalizedViewed =
        DateTime(viewed.year, viewed.month, viewed.day);
    final localeName = AppLocalizations.of(context).localeName;

    return Container(
      decoration: BoxDecoration(
        color: p.card,
        border: Border(top: BorderSide(color: p.border)),
      ),
      child: SafeArea(
        top: false,
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            const SizedBox(height: 6),
            // Строка 1: недельный скраббер (бесконечный пейджер недель,
            // свайп как у страниц с нитями) + кнопка недельного вида
            // (тап — недельный вид, долгий тап — календарь).
            Padding(
              padding: const EdgeInsets.symmetric(horizontal: 8),
              child: Row(
                children: [
                  Expanded(
                    child: _weekController == null
                        ? const SizedBox.shrink()
                        // Горизонтальному PageView нужна явная высота:
                        // Row дока ограничивает только ширину.
                        : SizedBox(
                            height: 40,
                            child: PageView.builder(
                              // Конечное, но огромное число страниц
                              // («бесконечная» лента): itemBuilder ленив,
                              // а конечный maxScrollExtent нужен физике
                              // _TabSnapPhysics (она округляет его).
                              itemCount: _kWeekAnchor * 2 + 1,
                              controller: _weekController!,
                            // Та же тактильность, что у свайпа страниц
                            // с нитями: порог коммита 60px, флинг > 600.
                            physics: const _TabSnapPhysics(),
                            pageSnapping: false,
                            // Соседняя страница строится заранее — свайп
                            // без «пустой» половины.
                            allowImplicitScrolling: true,
                            onPageChanged: _handleWeekPageChanged,
                            itemBuilder: (context, page) {
                              final ws = _weekStartForPage(page);
                              final counts = widget.eventsForWeek(ws);
                              return Row(
                                children: [
                                  for (var i = 0; i < 7; i++)
                                    Expanded(
                                      child: _WeekScrubberDay(
                                        day: ws.add(Duration(days: i)),
                                        isToday:
                                            ws.add(Duration(days: i)) ==
                                                realToday,
                                        isActive:
                                            ws.add(Duration(days: i)) ==
                                                normalizedViewed,
                                        eventCount:
                                            (counts[ws.add(Duration(
                                                    days: i))] ??
                                                0)
                                            .clamp(0, 5),
                                        weekdayLabel: shortWeekdayLabel(
                                            ws.add(Duration(days: i)),
                                            localeName),
                                        palette: p,
                                        onTap: () {
                                          HapticFeedback.selectionClick();
                                          widget.onDayTap(ws
                                              .add(Duration(days: i)));
                                        },
                                      ),
                                    ),
                                ],
                              );
                            },
                          ),
                          ),
                  ),
                  GestureDetector(
                    // Долгий тап: попап-календарь (месяц/год) — выбор
                    // произвольного дня.
                    onLongPress: _pickArbitraryDay,
                    child: IconButton(
                      // Недельный вид: сетка на 7 дней.
                      onPressed: widget.onWeek,
                      icon: const Icon(Icons.calendar_view_week_rounded),
                      iconSize: 20,
                      constraints: const BoxConstraints.tightFor(
                          width: 36, height: 36),
                      padding: EdgeInsets.zero,
                      color: p.textSecondary,
                      // Tooltip НЕ ставить: его собственный
                      // LongPressGestureRecognizer съедает долгий тап
                      // календаря (арена гестов).
                      tooltip: null,
                    ),
                  ),
                ],
              ),
            ),
            const SizedBox(height: 6),
            // Строка 2: горизонтальная лента вкладок «Лично» + домены.
            // «Лично» слева, домены по алфавиту (порядок фиксирован),
            // активная центрируется.
            SizedBox(
              height: 44,
              child: ScrollConfiguration(
                behavior:
                    ScrollConfiguration.of(context).copyWith(scrollbars: false),
                child: ListView(
                  controller: _tabsController,
                  scrollDirection: Axis.horizontal,
                  padding: const EdgeInsets.symmetric(horizontal: 12),
                  children: [
                    _DockTab(
                      label: widget.personalLabel,
                      selected: widget.mode == TimelineMode.personalFocus,
                      palette: p,
                      color: const Color(0xFF30D158),
                      onTap: widget.onPersonal,
                    ),
                    for (final domain in widget.domains)
                      _DockTab(
                        label: domain.title,
                        selected: widget.mode == TimelineMode.domainOverview &&
                            domain.id == widget.activeDomainId,
                        palette: p,
                        color: domainColorFor(
                            domain, const {}, TimelinePalette.accent),
                        onTap: () => widget.onDomainSelect(domain.id),
                      ),
                  ],
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }
}

/// Шапка таймлайна с живой историей переходов: активность шеврона и наличие
/// «вперёд» зависят от веток истории — перерисовка при её изменении.
class _LiveHistoryAppBar extends StatelessWidget implements PreferredSizeWidget {
  const _LiveHistoryAppBar({required this.builder});

  final AppBar Function(BuildContext context) builder;

  @override
  Size get preferredSize => const Size.fromHeight(kToolbarHeight);

  @override
  Widget build(BuildContext context) {
    return AnimatedBuilder(
      animation: Router.of(context).routerDelegate as Listenable,
      builder: (context, _) => builder(context),
    );
  }
}

/// День недельного скраббера в доке: «Пн 30» + до 5 микро-точек событий.
/// Активный день выделен; тап смотрит этот день.
/// Упор влево на странице «Лично» (крайней левой пейджера «Лично + домены»)
/// = жест «назад»: тянешь за левую границу — резинка (BouncingScrollPhysics
/// в [_TabSnapPhysics]), отпустил за порогом — история назад. Левая
/// граница достижима только на странице 0, отдельная проверка страницы не
/// нужна. Решение о возврате — на отпускании пальца по последнему упору:
/// drag→ballistic не шлёт ScrollEndNotification, уведомления годятся только
/// для отслеживания величины упора. Горизонтальные скроллы внутри страниц
/// (нити) отфильтрованы depth != 0, пинч — счётчиком пальцев.
class _LeftPullBack extends StatefulWidget {
  const _LeftPullBack({required this.child});

  final Widget child;

  @override
  State<_LeftPullBack> createState() => _LeftPullBackState();
}

class _LeftPullBackState extends State<_LeftPullBack> {
  /// Порог срабатывания: доля ширины страницы, кламп в px.
  static const double _thresholdFraction = 0.2;
  static const double _minThreshold = 90;
  static const double _maxThreshold = 160;

  /// Активные пальцы: пинч (2+) не должен триггерить возврат.
  int _pointers = 0;

  /// Последний известный упор за левую границу, px (0 — за границей нет).
  /// Левая граница достижима только на странице 0 («Лично»).
  double _pull = 0;
  double _threshold = _minThreshold;

  /// Гаптик при пересечении порога — один раз за жест.
  bool _hapticFired = false;

  /// Уведомления самого пейджера: depth 0 (вложенные скроллы страниц —
  /// глубже), горизонтальная ось. Отпускание пальца через уведомления не
  /// ловится (drag→ballistic не шлёт ScrollEnd), поэтому решение о возврате
  /// — на onPointerUp по последнему известному упору.
  bool _onNotification(ScrollNotification n) {
    if (n.depth != 0 || n.metrics.axis != Axis.horizontal) return false;
    if (n is ScrollUpdateNotification) {
      _threshold = (n.metrics.viewportDimension * _thresholdFraction)
          .clamp(_minThreshold, _maxThreshold);
      _pull = math.max(0.0, n.metrics.minScrollExtent - n.metrics.pixels);
      if (!_hapticFired && _pull >= _threshold) {
        _hapticFired = true;
        HapticFeedback.mediumImpact();
      } else if (_pull <= 0) {
        _hapticFired = false;
      }
    }
    return false;
  }

  void _onPointerDown(PointerDownEvent e) {
    _pointers += 1;
    if (_pointers == 1) {
      _pull = 0;
      _hapticFired = false;
    }
  }

  void _onPointerUp(PointerUpEvent e) {
    _pointers = math.max(0, _pointers - 1);
    if (_pointers != 0 || _pull < _threshold) return;
    final nav = Navigator.of(context);
    // Каркас (шаг 32): упор = история назад, только когда есть куда.
    // Вне каркаса - прежний pop страницы.
    if (nav is AppNavigatorState) {
      if (nav.canHistoryBack) nav.historyBack();
    } else {
      nav.maybePop();
    }
  }

  void _onPointerCancel(PointerCancelEvent e) {
    _pointers = math.max(0, _pointers - 1);
    if (_pointers == 0) {
      _pull = 0;
      _hapticFired = false;
    }
  }

  @override
  Widget build(BuildContext context) {
    return Listener(
      // opaque: палец может лечь на «пустую» канву без ребёнка в хит-пути.
      behavior: HitTestBehavior.opaque,
      onPointerDown: _onPointerDown,
      onPointerUp: _onPointerUp,
      onPointerCancel: _onPointerCancel,
      child: NotificationListener<ScrollNotification>(
        onNotification: _onNotification,
        child: widget.child,
      ),
    );
  }
}

class _WeekScrubberDay extends StatelessWidget {
  const _WeekScrubberDay({
    required this.day,
    required this.isToday,
    required this.isActive,
    required this.eventCount,
    required this.weekdayLabel,
    required this.palette,
    required this.onTap,
  });

  final DateTime day;
  final bool isToday;
  final bool isActive;
  final int eventCount;
  final String weekdayLabel;
  final TimelinePalette palette;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final p = palette;
    final accent = isToday ? const Color(0xFF30D158) : p.textPrimary;
    return GestureDetector(
      behavior: HitTestBehavior.opaque,
      onTap: onTap,
      child: AnimatedContainer(
        duration: const Duration(milliseconds: 150),
        margin: const EdgeInsets.symmetric(horizontal: 2),
        padding: const EdgeInsets.symmetric(vertical: 4),
        decoration: BoxDecoration(
          color: isActive ? p.chipBg : Colors.transparent,
          borderRadius: BorderRadius.circular(10),
          border: Border.all(
            color: isActive ? TimelinePalette.accent : Colors.transparent,
            width: 1.2,
          ),
        ),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Text(
              '$weekdayLabel ${day.day}',
              maxLines: 1,
              style: TextStyle(
                color: isActive ? TimelinePalette.accent : accent,
                fontSize: 11,
                fontWeight:
                    isActive || isToday ? FontWeight.w700 : FontWeight.w500,
                fontFeatures: const [FontFeature.tabularFigures()],
              ),
            ),
            const SizedBox(height: 3),
            SizedBox(
              height: 4,
              child: Row(
                mainAxisAlignment: MainAxisAlignment.center,
                children: [
                  for (var i = 0; i < eventCount; i++)
                    Container(
                      width: 3,
                      height: 3,
                      margin: const EdgeInsets.symmetric(horizontal: 1),
                      decoration: BoxDecoration(
                        color: (isToday
                                ? const Color(0xFF30D158)
                                : p.textSecondary)
                            .withValues(alpha: 0.8),
                        shape: BoxShape.circle,
                      ),
                    ),
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }
}

/// Вкладка нижнего дока: имя домена с цветной точкой; активная выделена.
class _DockTab extends StatelessWidget {
  const _DockTab({
    required this.label,
    required this.selected,
    required this.palette,
    required this.color,
    required this.onTap,
  });

  final String label;
  final bool selected;
  final TimelinePalette palette;
  final Color color;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    return GestureDetector(
      onTap: onTap,
      child: AnimatedContainer(
        duration: const Duration(milliseconds: 150),
        alignment: Alignment.center,
        padding: const EdgeInsets.symmetric(horizontal: 14),
        margin: const EdgeInsets.symmetric(horizontal: 2),
        decoration: BoxDecoration(
          color: selected ? palette.chipBg : Colors.transparent,
          borderRadius: BorderRadius.circular(10),
          border: Border.all(
            color: selected ? color : Colors.transparent,
            width: selected ? 1.4 : 1,
          ),
        ),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            Container(
              width: 7,
              height: 7,
              decoration: BoxDecoration(shape: BoxShape.circle, color: color),
            ),
            const SizedBox(width: 5),
            Text(
              label,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: TextStyle(
                fontSize: 12,
                fontWeight: FontWeight.w600,
                color: selected ? palette.textPrimary : palette.textSecondary,
              ),
            ),
          ],
        ),
      ),
    );
  }
}

/// Тактильный пейджер вкладок «Лично/домены»: коммит соседней вкладки на
/// отпускании по порогу 60px — как вертикальный упор дня (device-фидбек:
/// «трудно делать горизонтальные свайпы, приходится вести палцем через пол
/// экрана»; стандартный PageScrollPhysics требует >50% ширины без флинга).
/// Сильный флинг листает без порога; за границами страниц — родная
/// резинка BouncingScrollPhysics.
class _TabSnapPhysics extends BouncingScrollPhysics {
  const _TabSnapPhysics({super.parent});

  /// Порог коммита вкладки, px — как [_dayPullThreshold] вертикального упора.
  static const double _commitPx = 60;

  /// Сильный флинг листает вкладку даже без порога.
  static const double _flingV = 600;

  @override
  _TabSnapPhysics applyTo(ScrollPhysics? ancestor) =>
      _TabSnapPhysics(parent: buildParent(ancestor));

  @override
  Simulation? createBallisticSimulation(
    ScrollMetrics position,
    double velocity,
  ) {
    // За границей списка страниц — родительская пружина (резинка).
    if ((velocity <= 0.0 && position.pixels <= position.minScrollExtent) ||
        (velocity >= 0.0 && position.pixels >= position.maxScrollExtent)) {
      return super.createBallisticSimulation(position, velocity);
    }
    final tolerance = toleranceFor(position);
    final w = position.viewportDimension;
    if (w <= 0) return super.createBallisticSimulation(position, velocity);
    final maxPage = (position.maxScrollExtent / w).round();
    final base = (position.pixels / w).roundToDouble();
    final delta = position.pixels - base * w; // сдвиг от ближайшей страницы
    int dir = 0;
    if (velocity.abs() > _flingV) {
      dir = velocity > 0 ? 1 : -1;
    } else if (delta.abs() >= _commitPx) {
      dir = delta > 0 ? 1 : -1;
    }
    final target = (base.toInt() + dir).clamp(0, maxPage);
    final targetPx = target * w;
    if ((targetPx - position.pixels).abs() < tolerance.distance) return null;
    return ScrollSpringSimulation(spring, position.pixels, targetPx, velocity);
  }
}

/// Тестовая точка входа: физика пейджера вкладок (тест не может обратиться
/// к приватному классу напрямую).
ScrollPhysics debugTabSnapPhysicsTestTarget() => const _TabSnapPhysics();
