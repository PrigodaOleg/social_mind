/// Экран Life & Energy в стиле Structured/Linear: колонка времени с
/// табличными цифрами, вертикальная «ось жизни» с бейджами событий,
/// карточки с prep-буферами и умными окнами, компактные чипы состояний.
///
/// Геометрия канвы описана в [TimelineGeometry] (timeline_painters.dart).
library;

import 'dart:ui' show FontFeature;

import 'package:flutter/material.dart';

import 'package:closers/repository/models/models.dart';
import 'package:closers/repository/repository.dart';
import 'package:closers/timeline/coordinate_mapper.dart';
import 'package:closers/timeline/context_evaluators.dart';
import 'package:closers/timeline/graph_resolver.dart';
import 'package:closers/timeline/notification_router.dart';
import 'package:closers/timeline/schedule_engine.dart';
import 'package:closers/ui/ui.dart';
import 'timeline_painters.dart';

const double _defaultPxPerHour = 76;
const double _minPxPerHour = 50;
const double _maxPxPerHour = 160;
const int _snapMinutes = 15;

/// Верхний отступ зоны нитей/канвы.
const double _threadsTopInset = 40;

/// Реалистичные демо-данные: пользователь в двух доменах («Семья»,
/// «Музыкальная группа»), 3 участника со статусами, спортзал с дорогой,
/// репетиция с буфером мимо магазина, список покупок семьи.
List<Model> buildDemoGraph(String myId) {
  final me = User(id: myId, name: 'Дима');
  final wife = User(id: 'user-anya', name: 'Аня');
  final drummer = User(id: 'user-olya', name: 'Оля');
  final guitarist = User(id: 'user-lev', name: 'Лёв');

  final family = Domain(
    id: 'domain-family',
    title: 'Семья',
    originatorId: myId,
    participantsIds: [myId, wife.id],
  );
  final band = Domain(
    id: 'domain-music',
    title: 'Музыкальная группа',
    originatorId: myId,
    participantsIds: [myId, drummer.id, guitarist.id],
  );
  me.children[family.id] = family.type;
  me.children[band.id] = band.type;

  DateTime today(int hour, [int minute = 0]) {
    final now = DateTime.now();
    return DateTime(now.year, now.month, now.day, hour, minute);
  }

  // --- События дня ---
  final gym = DomainEvent(
    id: 'event-gym',
    title: 'Спортзал',
    originatorId: myId,
    timeRange: TimeRange(start: today(8), end: today(9, 30)),
    prepBuffer: TimeBuffer(
      duration: const Duration(minutes: 30),
      startGeo: const GeoPoint(lat: 55.7558, lng: 37.6173, label: 'Дом'),
      endGeo: const GeoPoint(lat: 55.7522, lng: 37.6156, label: 'Зал'),
      routeLabel: 'Дорога в зал',
    ),
    recoveryDuration: const Duration(minutes: 20),
  );

  final shop = DomainEvent(
    id: 'event-rehearsal',
    title: 'Репетиция группы',
    originatorId: myId,
    timeRange: TimeRange(start: today(19), end: today(21, 30)),
    prepBuffer: TimeBuffer(
      duration: const Duration(minutes: 40),
      startGeo: const GeoPoint(lat: 55.7558, lng: 37.6173, label: 'Дом'),
      endGeo: const GeoPoint(lat: 55.7601, lng: 37.6181, label: 'Студия'),
      routeLabel: 'Дорога в студию',
    ),
    participantIds: [drummer.id, guitarist.id],
  );

  final dinner = DomainEvent(
    id: 'event-dinner',
    title: 'Семейный ужин',
    originatorId: myId,
    timeRange: TimeRange(start: today(17, 30), end: today(18, 45)),
    participantIds: [wife.id],
  );

  final deepWork = DomainEvent(
    id: 'event-deep-work',
    title: 'Фокус-блок: демо трека',
    originatorId: myId,
    timeRange: TimeRange(start: today(11), end: today(13)),
  );

  // --- Список покупок семьи (бэклог; часть задач «по пути») ---
  final groceries = TaskList(
    id: 'list-groceries',
    title: 'Покупки семьи',
  );
  final shopPoint = const GeoPoint(
      lat: 55.7580, lng: 37.6175, label: 'Супермаркет у студии');
  final bread = Task(
    id: 'task-bread',
    title: 'Хлеб',
    originatorId: myId,
  )
    ..geoPoint = shopPoint
    ..geoRadiusMeters = 300;
  final milk = Task(
    id: 'task-milk',
    title: 'Молоко',
    originatorId: myId,
  )
    ..geoPoint = shopPoint
    ..geoRadiusMeters = 300;
  final cheese = Task(
    id: 'task-cheese',
    title: 'Сыр',
    originatorId: myId,
  )
    ..geoPoint = shopPoint
    ..geoRadiusMeters = 300;
  final callGrandma = Task(
    id: 'task-grandma',
    title: 'Позвонить бабушке',
    originatorId: myId,
  );
  groceries
    ..addTask(bread)
    ..addTask(milk)
    ..addTask(cheese)
    ..addTask(callGrandma);
  me.children[groceries.id] = groceries.type;
  for (final t in [bread, milk, cheese, callGrandma]) {
    groceries.children[t.id] = t.type;
    t.parents[groceries.id] = groceries.type;
  }

  // --- События участников для группового вида ---
  // Аня: приватная йога (busyOnly - «Занят • Личное время»).
  final yoga = DomainEvent(
    id: 'event-yoga-anya',
    title: 'Йога',
    originatorId: wife.id,
    timeRange: TimeRange(start: today(6, 30), end: today(7, 30)),
  );
  wife.children[yoga.id] = yoga.type;
  // Оля: сведение трека в другом домене с разрешённой меткой
  // (categoryOnly - «Занят • На репетиции»).
  final mastering = DomainEvent(
    id: 'event-mastering-olya',
    title: 'Сведение трека',
    originatorId: drummer.id,
    timeRange: TimeRange(start: today(15), end: today(16, 30)),
  )
    ..categoryLabel = 'На репетиции';
  drummer.children[mastering.id] = mastering.type;

  // --- Состояния участников ---
  final sleepMe = SleepState(
    id: 'state-sleep-me',
    ownerId: myId,
    intensity: 0.2,
    minutesAsleep: 480,
    quality: 0.85,
  );
  // Интервал сна: движок вердиктом sleep исключает окно из SmartGap,
  // painters рисуют штриховку вместо «Окна отдыха».
  sleepMe.validRange = TimeRange(start: today(0), end: today(7, 30));
  final moodMe = MoodState(
    id: 'state-mood-me',
    ownerId: myId,
    intensity: 0.75,
  );
  final hungerMe = HungerState(
    id: 'state-hunger-me',
    ownerId: myId,
    intensity: 0.35,
    lastMealAt: today(8, 40),
  );
  final moodWife = MoodState(
    id: 'state-mood-anya',
    ownerId: wife.id,
    intensity: 0.9,
  );
  moodWife.parents[family.id] = 'Domain';
  family.children[moodWife.id] = moodWife.type;
  // Сон Ани: общий в семье (для сквозных окон синхронизации).
  final sleepWife = SleepState(
    id: 'state-sleep-anya',
    ownerId: wife.id,
    intensity: 0.2,
    minutesAsleep: 450,
    quality: 0.8,
  );
  sleepWife.validRange = TimeRange(start: today(0), end: today(7, 30));
  sleepWife.parents[family.id] = 'Domain';
  family.children[sleepWife.id] = sleepWife.type;
  final fatigueDrummer = FatigueState(
    id: 'state-fatigue-olya',
    ownerId: drummer.id,
    intensity: 0.75,
  );
  fatigueDrummer.parents[band.id] = 'Domain';
  band.children[fatigueDrummer.id] = fatigueDrummer.type;
  // Сны участников группы: тоже интервалы, расшарены в домен.
  final sleepDrummer = SleepState(
    id: 'state-sleep-olya',
    ownerId: drummer.id,
    intensity: 0.2,
    minutesAsleep: 420,
    quality: 0.7,
  );
  sleepDrummer.validRange = TimeRange(start: today(0), end: today(7));
  sleepDrummer.parents[band.id] = 'Domain';
  band.children[sleepDrummer.id] = sleepDrummer.type;
  final sleepGuitarist = SleepState(
    id: 'state-sleep-lev',
    ownerId: guitarist.id,
    intensity: 0.2,
    minutesAsleep: 480,
    quality: 0.75,
  );
  sleepGuitarist.validRange = TimeRange(start: today(0), end: today(8));
  sleepGuitarist.parents[band.id] = 'Domain';
  band.children[sleepGuitarist.id] = sleepGuitarist.type;
  final moodGuitarist = MoodState(
    id: 'state-mood-lev',
    ownerId: guitarist.id,
    intensity: 0.6,
  );
  moodGuitarist.parents[band.id] = 'Domain';
  band.children[moodGuitarist.id] = moodGuitarist.type;

  // Прогноз усталости на вечер (после репетиции): isPredicted=true,
  // тап по пунктирной части нити / чипу показывает обоснование.
  final predictedFatigue = FatigueState(
    id: 'state-fatigue-me-predicted',
    ownerId: myId,
    intensity: 0.8,
    isPredicted: true,
    description: 'Прогноз: 2 встречи и дорога днём, репетиция вечером',
  )..validRange = TimeRange(start: today(21, 30), end: today(23, 59));

  // --- Политики оповещений ---
  // Репетиция: тишина, пуши только от «Семьи», срочные сквозь, сводка по
  // окончании («🔕 Только Семья» на карточке).
  shop.notificationPolicy = NotificationPolicy(
    mode: NotificationMode.whitelistOnly,
    allowedDomainIds: {family.id},
    allowUrgentBreakthrough: true,
    digestOnFinish: true,
  );
  // Базовые правила доменов: у группы всё открыто.
  band.notificationPolicy = const NotificationPolicy(mode: NotificationMode.allowAll);

  // --- Привязка событий к доменам (цвета + видимость) ---
  family.children[dinner.id] = dinner.type;
  dinner.parents[family.id] = 'Domain';
  dinner.categoryLabel = 'Семейные дела';
  band.children[shop.id] = shop.type;
  shop.parents[band.id] = 'Domain';

  // Сон «меня» виден и в группе (нить синхронизации бенда).
  sleepMe.parents[band.id] = 'Domain';
  band.children[sleepMe.id] = sleepMe.type;

  for (final e in [gym, shop, dinner, deepWork]) {
    me.children[e.id] = e.type;
  }
  for (final s in [sleepMe, moodMe, hungerMe]) {
    me.children[s.id] = s.type;
  }

  return [
    me,
    wife,
    drummer,
    guitarist,
    family,
    band,
    groceries,
    bread,
    milk,
    cheese,
    callGrandma,
    gym,
    shop,
    dinner,
    deepWork,
    yoga,
    mastering,
    sleepMe,
    moodMe,
    hungerMe,
    moodWife,
    sleepWife,
    fatigueDrummer,
    sleepDrummer,
    sleepGuitarist,
    moodGuitarist,
    predictedFatigue,
  ];
}

/// Палитра и рамки в стиле Structured (Linear-like): без сиреневой
/// тонировки Material и без теней - только тонкие рамки.
class TimelinePalette {
  const TimelinePalette({
    required this.background,
    required this.card,
    required this.border,
    required this.textPrimary,
    required this.textSecondary,
    required this.chipBg,
  });

  final Color background;
  final Color card;
  final Color border;
  final Color textPrimary;
  final Color textSecondary;
  final Color chipBg;

  static TimelinePalette of(Brightness brightness) => brightness == Brightness.dark
      ? const TimelinePalette(
          background: Color(0xFF111215),
          card: Color(0xFF1A1C22),
          border: Color(0x14FFFFFF), // white 8%
          textPrimary: Color(0xFFF5F5F7),
          textSecondary: Color(0xFF9BA0AA),
          chipBg: Color(0xFF22252D),
        )
      : const TimelinePalette(
          background: Color(0xFFF6F7F9),
          card: Color(0xFFFFFFFF),
          border: Color(0x14000000), // black 8%
          textPrimary: Color(0xFF1C1E22),
          textSecondary: Color(0xFF7A8090),
          chipBg: Color(0xFFEEF0F4),
        );
}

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
  bool _mockSeeded = false;

  /// Активный домен в режиме «Группа» (переключатель в шапке / свайп).
  String? _activeDomainId;

  /// Выбранный участник в режиме «Группа»: карточки справа - только его.
  String? _selectedUserId;

  /// Страницы PageView: 0 = «Лично», 1..N = домены (страницы свайпа).
  final PageController _pageController = PageController();

  /// Режим шкалы: честная или сжатая.
  TimelineScaleMode _scaleMode = TimelineScaleMode.scaled;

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

  /// Нода, которую тащат (long-press + move).
  SchedulableRef? _dragging;
  double _longPressPrevDy = 0;
  int _dragOffsetMinutes = 0;
  int? _dragNewStartMinutes;

  /// Нода, у которой тянут нижний ресайз-хэндл (длительность, шаг 15 мин).
  SchedulableRef? _resizing;
  int _resizeOffsetMinutes = 0;
  int? _resizeNewEndMinutes;

  /// Пинч-zoom двумя пальцами: пока _pinching, вертикальный скролл заблокирован.
  bool _pinching = false;
  double? _pinchStartSpan;
  double? _pinchStartPxPerHour;

  /// Focal-point zoom: якорная точка (время под пальцами) не смещается.
  double? _pinchFocalY;
  double? _pinchStartScrollOffset;
  ScrollController? _scrollController;

  /// Мок-хранилище нод: id -> модель. В проде источником будет Repository.
  final Map<String, Model> _mockStore = {};

  late final GraphResolver _resolver =
      GraphResolver(<T extends Model>(String id) => _mockStore[id] as T?);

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
    _pageController.dispose();
    _scrollController?.dispose();
    super.dispose();
  }

  void _seedMockGraph() {
    if (_mockSeeded) return;
    _mockSeeded = true;
    final models = buildDemoGraph(widget.repository.me.id);
    for (final m in models) {
      _mockStore[m.id] = m;
    }
    _activeDomainId = 'domain-music';
    _selectedUserId = widget.repository.me.id;
  }

  DateTime _dayStart() {
    final now = DateTime.now();
    return DateTime(now.year, now.month, now.day);
  }

  ResolvedContext _resolve() {
    _seedMockGraph();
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

  // --- Пинч-zoom с focal point: два пальца меняют hourHeight (50..160),
  // точка времени под пальцами остаётся на месте ---

  void _handlePinchPointerDown(PointerDownEvent event) {
    _pinching = true;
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
      final pts = _activePointers.values.toList();
      final box = _canvasGlobalBox();
      if (box == null) return;
      _pinchFocalY = ((pts[0].dy + pts[1].dy) / 2) - box.top;
      _pinchStartSpan = (pts[0] - pts[1]).distance;
      _pinchStartPxPerHour = _pxPerHour;
      _pinchStartScrollOffset = _scrollController?.hasClients ?? false
          ? _scrollController!.offset
          : 0;
    }
  }

  /// Глобальные границы канвы (для пересчёта focalY в локальные координаты);
  /// кэш на кадр пинча.
  Rect? _canvasBox;

  Rect? _canvasGlobalBox() {
    if (_canvasBox != null) return _canvasBox;
    final context = this.context;
    final box = context.findRenderObject();
    if (box is! RenderBox) return null;
    return _canvasBox = box.localToGlobal(Offset.zero) & box.size;
  }

  void _trackPointer(PointerMoveEvent event) {
    _activePointers[event.pointer] = event.position;
    if (_activePointers.length < 2) return;
    final pts = _activePointers.values.toList();
    final span = (pts[0] - pts[1]).distance;
    if (span <= 0 ||
        _pinchStartSpan == null ||
        _pinchStartPxPerHour == null) {
      return;
    }
    final scale = span / _pinchStartSpan!;
    final newHourHeight =
        (_pinchStartPxPerHour! * scale).clamp(_minPxPerHour, _maxPxPerHour);
    setState(() {
      _pxPerHour = newHourHeight;
      // Focal-point: время под пальцами (anchorHour) остаётся под пальцами.
      final focalY = _pinchFocalY ?? 0;
      final startOffset = _pinchStartScrollOffset ?? 0;
      final anchorHour = (startOffset + focalY) / _pinchStartPxPerHour!;
      final controller = _scrollController;
      if (controller != null && controller.hasClients) {
        controller.jumpTo(
          (anchorHour * newHourHeight - focalY)
              .clamp(0.0, controller.position.maxScrollExtent),
        );
      }
    });
  }

  void _handlePinchPointerUp(PointerEvent event) {
    _activePointers.remove(event.pointer);
    if (_activePointers.length < 2) {
      _pinching = false;
      _pinchStartSpan = null;
      _pinchStartPxPerHour = null;
      _pinchFocalY = null;
      _pinchStartScrollOffset = null;
    }
  }

  // --- Перетаскивание начала события (long-press + move) ---

  void _handleDragStart(SchedulableRef ref) {
    if (ref.timeRange == null) return;
    setState(() {
      _dragging = ref;
      _longPressPrevDy = 0;
      _dragOffsetMinutes = 0;
      _dragNewStartMinutes = null;
    });
  }

  void _handleDragUpdate(LongPressMoveUpdateDetails details) {
    if (_dragging == null) return;
    final deltaDy = details.offsetFromOrigin.dy - _longPressPrevDy;
    _longPressPrevDy = details.offsetFromOrigin.dy;
    final deltaMinutes = (deltaDy / _pxPerHour * 60).round();
    setState(() {
      _dragOffsetMinutes += deltaMinutes;
      final tr = _dragging!.timeRange!;
      final origStartMinutes = tr.start.difference(_dayStart()).inMinutes;
      final raw = origStartMinutes + _dragOffsetMinutes;
      _dragNewStartMinutes = (raw / _snapMinutes).round() * _snapMinutes;
    });
  }

  void _handleDragEnd([LongPressEndDetails? details]) {
    _commitDrag();
  }
  void _commitDrag() {
    final node = _dragging;
    final newStart = _dragNewStartMinutes;
    _dragging = null;
    _longPressPrevDy = 0;
    _dragOffsetMinutes = 0;
    _dragNewStartMinutes = null;
    if (node == null || newStart == null) return;
    final tr = node.timeRange!;
    final newStartDateTime = _dayStart().add(Duration(minutes: newStart));
    final duration = tr.end.difference(tr.start);
    final newRange = TimeRange(
      start: newStartDateTime,
      end: newStartDateTime.add(duration),
    );
    setState(() {
      // Мутация в мок-хранилище (в проде - Repository.update).
      final model = node.model;
      if (model is DomainEvent) {
        _mockStore[model.id] = model..timeRange = newRange;
      } else if (model is Task) {
        _mockStore[model.id] = model..timeRange = newRange;
      }
    });
  }

  // --- Ресайз длительности за нижний хэндл (шаг 15 мин) ---

  void _handleResizeStart(SchedulableRef ref) {
    if (ref.timeRange == null) return;
    setState(() {
      _resizing = ref;
      _resizeOffsetMinutes = 0;
      _resizeNewEndMinutes = null;
    });
  }

  void _handleResizeUpdate(DragUpdateDetails details) {
    if (_resizing == null) return;
    final deltaDy = details.delta.dy;
    final deltaMinutes = (deltaDy / _pxPerHour * 60).round();
    setState(() {
      _resizeOffsetMinutes += deltaMinutes;
      final tr = _resizing!.timeRange!;
      final origEndMinutes = tr.end.difference(_dayStart()).inMinutes;
      final raw = origEndMinutes + _resizeOffsetMinutes;
      final startMinutes = tr.start.difference(_dayStart()).inMinutes;
      final snapped =
          ((raw / _snapMinutes).round() * _snapMinutes).clamp(
        startMinutes + _snapMinutes,
        24 * 60,
      );
      _resizeNewEndMinutes = snapped;
    });
  }

  void _handleResizeEnd(DragEndDetails details) {
    final node = _resizing;
    final newEnd = _resizeNewEndMinutes;
    _resizing = null;
    _resizeOffsetMinutes = 0;
    _resizeNewEndMinutes = null;
    if (node == null || newEnd == null) return;
    final tr = node.timeRange!;
    final newRange = TimeRange(
      start: tr.start,
      end: _dayStart().add(Duration(minutes: newEnd)),
    );
    setState(() {
      final model = node.model;
      if (model is DomainEvent) {
        _mockStore[model.id] = model..timeRange = newRange;
      } else if (model is Task) {
        _mockStore[model.id] = model..timeRange = newRange;
      }
    });
  }

  double _dragShiftPx(SchedulableRef ref) {
    final tr = ref.timeRange!;
    final orig = tr.start.difference(_dayStart()).inMinutes;
    return ((_dragNewStartMinutes ?? orig) - orig) / 60.0 * _pxPerHour;
  }

  double _resizeShiftPx(SchedulableRef ref) {
    final tr = ref.timeRange!;
    final orig = tr.end.difference(_dayStart()).inMinutes;
    return ((_resizeNewEndMinutes ?? orig) - orig) / 60.0 * _pxPerHour;
  }

  @override
  Widget build(BuildContext context) {
    final resolved = _resolve();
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

    final activeDomain = _mode == TimelineMode.domainOverview
        ? resolved.domainsById[_activeDomainId]
        : null;

    return Scaffold(
      backgroundColor: palette.background,
      appBar: AppBar(
        backgroundColor: palette.background,
        surfaceTintColor: Colors.transparent,
        scrolledUnderElevation: 0,
        elevation: 0,
        title: Text(
          _mode == TimelineMode.personalFocus
              ? l.lifeTimelineTitle
              : '${l.lifeTimelineTitle} · ${activeDomain?.title ?? l.lifeTimelineModeGroup}',
          style: TextStyle(
            color: palette.textPrimary,
            fontWeight: FontWeight.w600,
            fontSize: 16,
          ),
        ),
        actions: [
          // Переключатель шкалы: «Шкала» (честная) / «Сжатый».
          _ScaleSwitch(
            palette: palette,
            mode: _scaleMode,
            onScaled: () => setState(() {
              _scaleMode = TimelineScaleMode.scaled;
            }),
            onCompressed: () => setState(() {
              _scaleMode = TimelineScaleMode.compressed;
            }),
          ),
          const SizedBox(width: 8),
          // Горизонт обзора: «День» / «Неделя».
          _ScopeSwitch(
            palette: palette,
            week: _weekMode,
            onDay: () => setState(() => _weekMode = false),
            onWeek: () => setState(() => _weekMode = true),
          ),
          const SizedBox(width: 8),
          _ModeSwitch(
            palette: palette,
            mode: _mode,
            personalLabel: l.lifeTimelineModePersonal,
            groupLabel: l.lifeTimelineModeGroup,
            onPersonal: () => _animateToPage(0),
            onGroup: () {
              if (_mode == TimelineMode.personalFocus) {
                _animateToPage(1);
              } else {
                setState(() => _selectedUserId = widget.repository.me.id);
              }
            },
          ),
          const SizedBox(width: 8),
        ],
      ),
      body: _weekMode
          ? _buildWeekView(resolved, plan, palette, brightness)
          : Column(
              children: [
                // Компактный переключатель домена в режиме «Группа».
                if (_mode == TimelineMode.domainOverview &&
                    resolved.domainsById.length > 1)
                  _DomainSwitcher(
                    palette: palette,
                    domains: resolved.domainsById.values.toList(),
                    activeDomainId: _activeDomainId,
                    onSelect: (id) => _animateToDomain(id),
                  ),
                Expanded(
                  child: LayoutBuilder(
                    builder: (context, constraints) {
                      final isWide = constraints.maxWidth >= 760;
                      // Страницы свайпа: «Лично» + домены (по активности).
                      final domains = _domainsByActivity(resolved);
                      final Widget pager;
                      if (domains.isEmpty) {
                        pager = _buildTimeline(
                          resolved,
                          plan,
                          palette,
                          brightness,
                          group: false,
                        );
                      } else {
                        pager = PageView(
                          controller: _pageController,
                          onPageChanged: (i) => _onPageChanged(i, domains),
                          children: [
                            for (final domain in domains)
                              Builder(builder: (context) {
                                final pageResolved =
                                    domain == null ? resolved : _resolveFor(domain.id);
                                final pagePlan = domain == null
                                    ? plan
                                    : _engine.evaluateDay(
                                        day: _dayStart(),
                                        activeNodes: pageResolved.schedulables,
                                        states: pageResolved.states,
                                        geoNodes: pageResolved.geoNodes,
                                        focusUserId: widget.repository.me.id,
                                      );
                                return _buildTimeline(
                                  pageResolved,
                                  pagePlan,
                                  palette,
                                  brightness,
                                  group: domain != null,
                                );
                              }),
                          ],
                        );
                      }
                      if (isWide) {
                        return Row(
                          crossAxisAlignment: CrossAxisAlignment.stretch,
                          children: [
                            Expanded(flex: 7, child: pager),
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
                      return pager;
                    },
                  ),
                ),
              ],
            ),
    );
  }

  /// Количество страниц PageView: «Лично» + домены.
  ///
  /// Домены отранжированы по числу событий (активности).
  List<Domain?> _domainsByActivity(ResolvedContext resolved) {
    final domains = resolved.domainsById.values.toList()
      ..sort((a, b) => b.children.length.compareTo(a.children.length));
    return [null, ...domains];
  }

  /// Контекст для конкретного домена (страница свайпа «Группа»).
  ResolvedContext _resolveFor(String domainId) {
    _seedMockGraph();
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
    final index = _domainsByActivity(_resolve())
        .indexWhere((d) => d?.id == domainId);
    setState(() {
      _mode = TimelineMode.domainOverview;
      _activeDomainId = domainId;
      _selectedUserId = widget.repository.me.id;
    });
    if (index > 0) _pageController.jumpToPage(index);
  }

  void _onPageChanged(int index, List<Domain?> domains) {
    setState(() {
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

    final scrollController = _scrollController ??= ScrollController();

    return Column(
      children: [
        Padding(
          padding: const EdgeInsets.fromLTRB(16, 0, 16, 8),
          child: Row(
            children: [
              for (final day in days)
                Expanded(
                  child: Text(
                    '${_weekdayShort(day)} ${day.day}',
                    textAlign: day == today ? TextAlign.center : TextAlign.start,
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
                            onTap: () => setState(() => _weekMode = false),
                            child: Padding(
                              padding: const EdgeInsets.only(right: 2),
                              child: CustomPaint(
                                size: Size(dayWidth, 24 * _pxPerHour + 40),
                                painter: WeekDayPainter(
                                  dayStart: day,
                                  pxPerHour: _pxPerHour,
                                  slots: day == today ? plan.slots : const [],
                                  schedulables: dayResolved.schedulables,
                                  threadWidth: group
                                      ? TimelineGeometry.trackColumnWidthWeek
                                      : null,
                                  participants:
                                      group ? participants : const <User>[],
                                  nowMoment: day == today ? now : null,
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

  static String _weekdayShort(DateTime day) => const [
        'Пн',
        'Вт',
        'Ср',
        'Чт',
        'Пт',
        'Сб',
        'Вс',
      ][day.weekday - 1];

  /// Участники активного домена (режим «Группа»): я первым, затем участники.
  List<User> _participantsOf(ResolvedContext resolved) {
    final domain = resolved.domainsById[_activeDomainId];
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
      } else if (gap.isFree && gap.duration > const Duration(minutes: 90)) {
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
      labels[TimelineCoordinateMapper.keyFor(
          CompressOrigin.event, clipped.start)] = ref.model.title;
    }
    return TimelineCoordinateMapper(
      mode: _scaleMode,
      dayStart: from ?? dayStart,
      pxPerHour: _pxPerHour,
      typed: {
        CompressOrigin.sleep: sleep,
        CompressOrigin.event: events,
        CompressOrigin.freeGap: free,
      },
      labelsByKey: labels,
      expandedKeys: _expandedSegments,
    );
  }

  Widget _buildTimeline(
    ResolvedContext resolved,
    TimelinePlan plan,
    TimelinePalette palette,
    Brightness brightness, {
    required bool group,
  }) {
    final now = DateTime.now();
    final dayStart = _dayStart();
    final mapper = _makeMapper(resolved, plan, dayStart);
    final dayHeight = mapper.heightForRange();
    final canvasHeight = (group ? 0 : _threadsTopInset) + dayHeight + 80;

    final gaps = plan.smartGaps
        .where((g) => g.isFree && g.duration >= const Duration(minutes: 45))
        .toList();
    final sleepGaps =
        plan.smartGaps.where((g) => g.kind == SmartGapKind.sleep).toList();

    final Widget canvas;
    if (group) {
      canvas = _buildGroupCanvas(resolved, plan, palette, mapper);
    } else {
      canvas = _buildPersonalCanvas(
        resolved: resolved,
        plan: plan,
        palette: palette,
        canvasHeight: canvasHeight,
        mapper: mapper,
        gaps: gaps,
        sleepGaps: sleepGaps,
        now: now,
        dayStart: dayStart,
      );
    }

    final Widget timeline = Column(
      children: [
        if (!group)
          Padding(
            padding: const EdgeInsets.fromLTRB(16, 0, 16, 8),
            child: _DayHeader(
              palette: palette,
              states: resolved.states
                  .where((s) => s.ownerId == widget.repository.me.id)
                  .toList(),
              usersById: resolved.usersById,
              onStateTap: (state) => _showStateEditor(state),
              rationaleFor: _predictionRationaleFor,
            ),
          ),
        Expanded(
          child: Listener(
            onPointerDown: _handlePinchPointerDown,
            onPointerMove: _handlePinchPointerMove,
            onPointerUp: _handlePinchPointerUp,
            onPointerCancel: _handlePinchPointerUp,
            child: SingleChildScrollView(
              // Пока пинч двумя пальцами - скролл не перехватывает жест.
              controller: _scrollController ??= ScrollController(),
              physics: _pinching
                  ? const NeverScrollableScrollPhysics()
                  : const ClampingScrollPhysics(),
              child: Padding(
                padding: const EdgeInsets.only(top: 8, bottom: 120),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    // Липкая шапка аватаров: закреплена над вертикальным
                    // скроллом (при скролле вниз остаётся сверху), сетка
                    // та же, что у нитей: timeAxisWidth + trackColumnWidth.
                    if (group) ...[
                      _GroupAvatarHeader(
                        participants: _participantsOf(resolved),
                        palette: palette,
                        selectedId: _selectedUserId ?? widget.repository.me.id,
                        effectivePolicy: (userId) => _effectivePolicyFor(
                          resolved,
                          userId,
                          now: DateTime.now(),
                        ),
                        onSelect: (id) =>
                            setState(() => _selectedUserId = id),
                      ),
                      const SizedBox(height: 4),
                    ],
                    SizedBox(
                      height: canvasHeight,
                      child: canvas,
                    ),
                  ],
                ),
              ),
            ),
          ),
        ),
      ],
    );
    return timeline;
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
    required DateTime now,
    required DateTime dayStart,
  }) {
    final compressed = _scaleMode == TimelineScaleMode.compressed;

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
                drawCompressed: const {
                  CompressOrigin.sleep,
                  CompressOrigin.event,
                },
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
              ),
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
            suggestedTask: _suggestTaskFor(gap, resolved),
            onAddTask: (_) => _showTaskPicker(gap),
          ),
        // Слой 5: prep-буферы + карточки событий + бейджи на оси.
        for (final ref in resolved.schedulables)
          if (ref.timeRange != null)
            _EventBlock(
              node: ref,
              dayStart: dayStart,
              pxPerHour: _pxPerHour,
              mapper: mapper,
              palette: palette,
              usersById: resolved.usersById,
              domainsById: resolved.domainsById,
              geoTasks: _geoTasksFor(resolved, ref),
              otherRanges: [
                // Диапазоны, с которыми prep-буфер мог бы столкнуться:
                // prep всегда пристёгивается сверху своего события, но если
                // над ним чужое событие вплотную - сдвигаем не ниже него.
                for (final other in resolved.schedulables)
                  if (!identical(other, ref) && other.timeRange != null)
                    other.occupiedRange,
              ],
              dragging: _dragging != null && identical(_dragging, ref),
              dragShiftPx: _dragging != null && identical(_dragging, ref)
                  ? _dragShiftPx(ref)
                  : 0.0,
              resizing: _resizing != null && identical(_resizing, ref),
              resizeShiftPx: _resizing != null && identical(_resizing, ref)
                  ? _resizeShiftPx(ref)
                  : 0.0,
              visibility: null,
              onTap: () {
                final tr = ref.timeRange!;
                final key = TimelineCoordinateMapper.keyFor(
                  CompressOrigin.event,
                  tr.start,
                );
                if (compressed &&
                    tr.duration > const Duration(minutes: 90) &&
                    !_expandedSegments.contains(key)) {
                  // Сжатый блок: первый тап разворачивает.
                  setState(() => _expandedSegments.add(key));
                } else {
                  _showEventDetails(ref, resolved);
                }
              },
              onToggleExpanded: compressed
                  ? () => setState(() {
                        final key = TimelineCoordinateMapper.keyFor(
                          CompressOrigin.event,
                          ref.timeRange!.start,
                        );
                        if (!_expandedSegments.add(key)) {
                          _expandedSegments.remove(key);
                        }
                      })
                  : null,
              onDragStart: () => _handleDragStart(ref),
              onDragUpdate: _handleDragUpdate,
              onDragEnd: _handleDragEnd,
              onResizeStart: () => _handleResizeStart(ref),
              onResizeUpdate: _handleResizeUpdate,
              onResizeEnd: _handleResizeEnd,
              onNotificationTap: () => _showPolicyEditor(ref),
            ),
        // Линия «сейчас» (только в пределах дня).
        if (now.isAfter(dayStart) &&
            now.isBefore(dayStart.add(const Duration(days: 1))))
          Positioned(
            left: TimelineGeometry.bgLeft,
            right: 0,
            top: _threadsTopInset + mapper.yFor(now),
            child: Row(
              children: [
                Container(
                  width: 8,
                  height: 8,
                  decoration: BoxDecoration(
                    color: const Color(0xFFFF375F),
                    shape: BoxShape.circle,
                    border: Border.all(
                      color: palette.background,
                      width: 1.5,
                    ),
                  ),
                ),
                Expanded(
                  child: Container(height: 1.5, color: const Color(0xFFFF375F)),
                ),
              ],
            ),
          ),
      ],
    );
  }

  /// Групповой режим: параллельные градиентные нити всех участников + сквозные
  /// окна синхронизации + карточки только выбранного участника.
  ///
  /// Геометрия: колонка времени [TimelineGeometry.timeAxisWidth], нити в
  /// колонках [TimelineGeometry.trackColumnWidth]; центр i-й нити =
  /// timeAxisWidth + i * trackColumnWidth + trackColumnWidth / 2. Шапка
  /// аватаров синхронизирована с той же сеткой.
  Widget _buildGroupCanvas(
    ResolvedContext resolved,
    TimelinePlan plan,
    TimelinePalette palette,
    TimelineCoordinateMapper mapper,
  ) {
    final dayStart = _dayStart();
    final now = DateTime.now();
    final dayHeight = mapper.heightForRange();
    final domain = resolved.domainsById[_activeDomainId];
    final participants = <User>[
      if (resolved.usersById[widget.repository.me.id] != null)
        resolved.usersById[widget.repository.me.id]!,
      for (final id in domain?.participantsIds ?? const <String>[])
        if (id != widget.repository.me.id && resolved.usersById[id] != null)
          resolved.usersById[id]!,
    ];

    // Данные нитей: занятость/сон каждого участника для сквозных окон.
    final busyByUser = <String, List<TimeRange>>{};
    final capsByUser = <String, List<(TimeRange, Color, bool)>>{};
    final sleepByUser = <String, TimeRange?>{};
    for (final user in participants) {
      final busy = <TimeRange>[];
      final caps = <(TimeRange, Color, bool)>[];
      for (final ref in resolved.schedulables) {
        if (ref.ownerUserId != user.id && ref.model.parents[user.id] == null) {
          if (ref.ownerUserId != user.id) continue;
        }
        final tr = ref.timeRange;
        if (tr == null) continue;
        busy.add(ref.occupiedRange);
        final color = domainColorFor(ref.model, resolved.domainsById, const Color(0xFF7C5CFF));
        final masked =
            slotVisibilityFor(ref, domainId: _activeDomainId ?? '') != SlotVisibility.full;
        caps.add((tr, color, masked));
      }
      // Сон: интервалы SleepState участника.
      for (final state in resolved.states) {
        if (state.ownerId != user.id || state is! SleepState) continue;
        final range = state.validRange;
        if (range == null) continue;
        busy.add(range);
        sleepByUser[user.id] = range;
      }
      busyByUser[user.id] = busy;
      capsByUser[user.id] = caps;
    }

    final syncWindows = groupSyncWindows(
      busyByUser,
      window: TimeRange(start: dayStart, end: dayStart.add(const Duration(hours: 24))),
    );

    final threadsWidth =
        participants.length * TimelineGeometry.trackColumnWidth +
            TimelineGeometry.timeAxisWidth;

    double threadCenter(int i) =>
        TimelineGeometry.timeAxisWidth +
        i * TimelineGeometry.trackColumnWidth +
        TimelineGeometry.trackColumnWidth / 2;

    Widget threadsZone = Stack(
      clipBehavior: Clip.none,
      children: [
        // Часовые линии + подписи (с сжатыми блоками).
        Positioned.fill(
          child: IgnorePointer(
            child: CustomPaint(
              painter: HoursPainter(
                dayStart: dayStart,
                pxPerHour: _pxPerHour,
                lineColor: palette.border,
                labelColor: palette.textSecondary,
                mapper: mapper,
                drawCompressed: const {
                  CompressOrigin.sleep,
                  CompressOrigin.event,
                  CompressOrigin.freeGap,
                },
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
                  stops: _threadStops(participants[i], sleepByUser[participants[i].id]),
                  capsules: capsByUser[participants[i].id] ?? const [],
                  hatchColor: palette.textSecondary.withValues(alpha: 0.35),
                  nowMoment: now,
                  mapper: mapper,
                  columnCenterX: TimelineGeometry.trackColumnWidth / 2,
                ),
              ),
            ),
          ),
        // Сквозные окна синхронизации: зелёная полоса поперёк всех нитей
        // (left >= timeAxisWidth - не наезжает на цифры часов).
        for (final window in syncWindows)
          Positioned(
            left: TimelineGeometry.timeAxisWidth + 2,
            width: participants.length * TimelineGeometry.trackColumnWidth,
            top: mapper.yFor(window.start),
            height: mapper.heightForRange(
              from: window.start,
              to: window.end,
            ),
            child: _SyncWindowBand(
              start: window.start,
              end: window.end,
              palette: palette,
            ),
          ),
        // Линия «сейчас» в зоне нитей.
        if (now.isAfter(dayStart) &&
            now.isBefore(dayStart.add(const Duration(days: 1))))
          Positioned(
            left: TimelineGeometry.timeAxisWidth,
            right: 0,
            top: mapper.yFor(now),
            child: Container(height: 1, color: const Color(0xFFFF375F)),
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
    final cardsLeft = threadsWidth + 12;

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
                  physics: _pinching ? const NeverScrollableScrollPhysics() : null,
                  child: threadsZone,
                )
              : SizedBox(
                  width: threadsWidth.clamp(0.0, double.infinity),
                  child: threadsZone,
                ),
        ),
        // Карточки выбранного участника - правее зоны нитей: расширенная
        // зона, чтобы «Занят • Личное время» не обрезался.
        ..._groupCards(
          resolved: resolved,
          plan: plan,
          palette: palette,
          selectedId: selectedId,
          dayStart: dayStart,
          mapper: mapper,
          cardsLeft: cardsLeft,
          cardWidth: 240,
          sleepGaps: plan.smartGaps.where((g) => g.kind == SmartGapKind.sleep),
        ),
      ],
    );
  }

  /// Градиент нити участника: indigo (сон) / изумруд (бодрость) / янтарь
  /// (усталость) / коралл (голод) - остановки на каждый час суток.
  List<ThreadStop> _threadStops(User user, TimeRange? sleepRange) {
    final states = _resolve()
        .states
        .where((s) => s.ownerId == user.id)
        .toList();
    double fatigue = 0;
    DateTime? lastMeal;
    for (final s in states) {
      if (s is FatigueState) fatigue = s.intensity;
      if (s is HungerState) lastMeal = s.lastMealAt;
    }
    const indigo = Color(0xFF5C6BC0);
    const emerald = Color(0xFF30D158);
    const amber = Color(0xFFFF9F0A);
    const coral = Color(0xFFFF7043);

    Color hourColor(DateTime hour) {
      if (sleepRange != null && sleepRange.contains(hour)) return indigo;
      final hoursSinceMeal = lastMeal == null
          ? null
          : hour.difference(lastMeal).inMinutes / 60.0;
      if (fatigue >= 0.5 && hour.hour >= 14) return coral;
      if (hoursSinceMeal != null && hoursSinceMeal >= 4) return amber;
      return emerald;
    }

    return [
      for (var h = 0; h <= 24; h++)
        ThreadStop(h, hourColor(_dayStart().add(Duration(hours: h)))),
    ];
  }

  /// Карточки группового режима: только события выбранного участника, с
  /// маскировкой чужих доменов. Карточки занимают фиксированную ширину
  /// [cardWidth] от зоны нитей - «Занят • Личное время» не обрезается.
  List<Widget> _groupCards({
    required ResolvedContext resolved,
    required TimelinePlan plan,
    required TimelinePalette palette,
    required String selectedId,
    required DateTime dayStart,
    required TimelineCoordinateMapper mapper,
    required double cardsLeft,
    required double cardWidth,
    required Iterable<SmartGap> sleepGaps,
  }) {
    final compressed = _scaleMode == TimelineScaleMode.compressed;
    final cards = <Widget>[];
    for (final ref in resolved.schedulables) {
      final tr = ref.timeRange;
      if (tr == null) continue;
      final isOwned = ref.ownerUserId == selectedId;
      // Чужие события выбранного участника не рисуем: нить уже показала
      // маскированную занятость.
      if (!isOwned) continue;
      final visibility = slotVisibilityFor(
        ref,
        domainId: _activeDomainId ?? '',
      );
      final top = mapper.yFor(tr.start);
      final height =
          mapper.heightForRange(from: tr.start, to: tr.end).clamp(30.0, double.infinity);
      final key = TimelineCoordinateMapper.keyFor(
        CompressOrigin.event,
        tr.start,
      );
      cards.add(
        Positioned(
          left: cardsLeft,
          width: cardWidth,
          top: top,
          height: height,
          child: _GroupEventCard(
            node: ref,
            palette: palette,
            usersById: resolved.usersById,
            visibility: visibility,
            expanded: !compressed || _expandedSegments.contains(key),
            onTap: visibility != SlotVisibility.full
                ? null
                : compressed && tr.duration > const Duration(minutes: 90)
                    ? () => setState(() {
                          if (!_expandedSegments.add(key)) {
                            _expandedSegments.remove(key);
                          }
                        })
                    : () => _showEventDetails(ref, resolved),
            onNotificationTap: () => _showPolicyEditor(ref),
          ),
        ),
      );
    }
    // Сон выбранного участника в групповом виде: приглушённые зоны,
    // в сжатом режиме - тапабельные блоки.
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
      if (ref.ownerUserId != userId) continue;
      final tr = ref.timeRange;
      if (tr == null) continue;
      if (tr.contains(now)) {
        return effectivePolicy(
          ref.asSchedulable.notificationPolicy,
          resolved.domainsById[_activeDomainId]?.notificationPolicy,
        );
      }
    }
    return resolved.domainsById[_activeDomainId]?.notificationPolicy;
  }

  /// Задача-кандидат для умного окна: первая незанятая из бэклога.
  SchedulableRef? _suggestTaskFor(SmartGap gap, ResolvedContext resolved) {
    final busyIds = resolved.schedulables.map((n) => n.model.id).toSet();
    final backlog = _resolver.collectBacklog(
      focusUserId: widget.repository.me.id,
      domainIds: resolved.domainIds,
    );
    for (final ref in backlog) {
      if (!busyIds.contains(ref.model.id) &&
          ref.timeRange == null &&
          ref.occupiedRange.duration <= gap.duration) {
        // Гео-задачи привязываются ТОЛЬКО к дорожным буферам (prep) рядом с
        // локацией - в обычных умных окнах их не предлагаем.
        if (ref.model is GeoTagged && (ref.model as GeoTagged).hasGeo) {
          continue;
        }
        return ref;
      }
    }
    return null;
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
            ref.ownerUserId == user.id &&
            ref.timeRange != null &&
            ref.timeRange!.start.isAfter(now))
        .length;

    showModalBottomSheet<void>(
      context: context,
      backgroundColor: Colors.transparent,
      builder: (sheetContext) {
        final palette = TimelinePalette.of(Theme.of(sheetContext).brightness);
        return Container(
          margin: const EdgeInsets.all(12),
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

  /// Детали события/задачи: тап по карточке (вместо перетаскивания,
  /// которое теперь на long-press).
  void _showEventDetails(SchedulableRef ref, ResolvedContext resolved) {
    final tr = ref.timeRange;
    showModalBottomSheet<void>(
      context: context,
      backgroundColor: Colors.transparent,
      builder: (sheetContext) {
        final palette = TimelinePalette.of(Theme.of(sheetContext).brightness);
        final owner = resolved.usersById[ref.ownerUserId];
        return Container(
          margin: const EdgeInsets.all(12),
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
          margin: const EdgeInsets.all(12),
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
                        setState(() {
                          ref.asSchedulable.notificationPolicy =
                              NotificationPolicy(
                            mode: mode,
                            allowedDomainIds: current?.allowedDomainIds ??
                                const <String>{},
                            allowedUserIds:
                                current?.allowedUserIds ?? const <String>{},
                            allowUrgentBreakthrough:
                                current?.allowUrgentBreakthrough ?? true,
                            digestOnFinish: current?.digestOnFinish ?? true,
                          );
                        });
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
        final candidates = _suggestTaskFor(gap, resolved);
        return Container(
          margin: const EdgeInsets.all(12),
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
              if (candidates == null)
                Text('Подходящих задач из бэклога нет',
                    style: TextStyle(color: palette.textSecondary)),
              if (candidates != null)
                ListTile(
                  contentPadding: EdgeInsets.zero,
                  leading: Icon(
                    Icons.check_circle_outline,
                    color: domainColor(candidates.model.id),
                  ),
                  title: Text(candidates.model.title,
                      style: TextStyle(color: palette.textPrimary)),
                  subtitle: Text(
                    '${candidates.occupiedRange.duration.inMinutes} мин',
                    style: TextStyle(color: palette.textSecondary),
                  ),
                  trailing: Text(
                    'Поставить',
                    style: TextStyle(
                      color: const Color(0xFF30D158),
                      fontWeight: FontWeight.w600,
                    ),
                  ),
                  onTap: () {
                    Navigator.of(sheetContext).pop();
                    _scheduleTask(candidates, gap);
                  },
                ),
            ],
          ),
        );
      },
    );
  }

  void _scheduleTask(SchedulableRef task, SmartGap gap) {
    final model = task.model;
    final duration = model is Task
        ? (model.prepBuffer?.duration ?? const Duration(minutes: 30))
        : const Duration(minutes: 30);
    final newRange = TimeRange(
      start: gap.start,
      end: gap.start.add(duration < gap.duration ? duration : gap.duration),
    );
    setState(() {
      if (model is Task) {
        _mockStore[model.id] = model..timeRange = newRange;
      }
    });
  }

  void _showStateEditor(ContextStateNode state) {
    showModalBottomSheet<void>(
      context: context,
      backgroundColor: Colors.transparent,
      builder: (sheetContext) {
        final palette = TimelinePalette.of(Theme.of(sheetContext).brightness);
        var intensity = state.intensity;
        final domains = _resolve().domainsById.values.toList();
        var sharedDomainId = state.sharedWithDomainIds.firstOrNull;
        return StatefulBuilder(
          builder: (context, setSheetState) => Container(
            margin: const EdgeInsets.all(12),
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
                  stateLabel(state),
                  style: TextStyle(
                    color: palette.textPrimary,
                    fontWeight: FontWeight.w600,
                  ),
                ),
                const SizedBox(height: 12),
                Row(
                  children: [
                    const Icon(Icons.tune, size: 18),
                    Expanded(
                      child: Slider(
                        value: intensity,
                        onChanged: (v) => setSheetState(() => intensity = v),
                      ),
                    ),
                    Text('${(intensity * 100).round()}%'),
                  ],
                ),
                const SizedBox(height: 8),
                Text('Шаринг состояния',
                    style: TextStyle(
                        color: palette.textSecondary, fontSize: 12)),
                const SizedBox(height: 4),
                Wrap(
                  spacing: 8,
                  children: [
                    for (final domain in domains)
                      ChoiceChip(
                        label: Text(domain.title),
                        selected: sharedDomainId == domain.id,
                        onSelected: (_) => setSheetState(
                          () => sharedDomainId = domain.id,
                        ),
                      ),
                    ChoiceChip(
                      label: const Text('Лично'),
                      selected: sharedDomainId == null,
                      onSelected: (_) => setSheetState(() {
                        sharedDomainId = null;
                      }),
                    ),
                  ],
                ),
                const SizedBox(height: 8),
                FilledButton(
                  style: FilledButton.styleFrom(
                    backgroundColor: const Color(0xFF30D158),
                    foregroundColor: Colors.black,
                  ),
                  onPressed: () {
                    Navigator.of(sheetContext).pop();
                    setState(() {
                      state.intensity = intensity;
                      final me = _mockStore[widget.repository.me.id] as User?;
                      final domain = sharedDomainId == null
                          ? null
                          : _mockStore[sharedDomainId] as Domain?;
                      // Расшаривание через штатный механизм связи:
                      // parents-ссылка на Domain.
                      if (domain != null) {
                        state.parents[domain.id] = 'Domain';
                        domain.children[state.id] = state.type;
                      } else {
                        for (final domainId
                            in state.sharedWithDomainIds.toList()) {
                          state.parents.remove(domainId);
                          (_mockStore[domainId] as Domain?)
                              ?.children
                              .remove(state.id);
                        }
                      }
                      me?.children[state.id] = state.type;
                    });
                  },
                  child: const Text('Сохранить'),
                ),
              ],
            ),
          ),
        );
      },
    );
  }
}

/// Переключатель шкалы «Шкала / Сжатый» в шапке.
class _ScaleSwitch extends StatelessWidget {
  const _ScaleSwitch({
    required this.palette,
    required this.mode,
    required this.onScaled,
    required this.onCompressed,
  });

  final TimelinePalette palette;
  final TimelineScaleMode mode;
  final VoidCallback onScaled;
  final VoidCallback onCompressed;

  @override
  Widget build(BuildContext context) {
    return Container(
      padding: const EdgeInsets.all(3),
      decoration: BoxDecoration(
        color: palette.chipBg,
        borderRadius: BorderRadius.circular(10),
        border: Border.all(color: palette.border),
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          _segment('Шкала', mode == TimelineScaleMode.scaled, onScaled),
          _segment('Сжатый', mode == TimelineScaleMode.compressed, onCompressed),
        ],
      ),
    );
  }

  Widget _segment(String label, bool selected, VoidCallback onTap) {
    return GestureDetector(
      onTap: onTap,
      child: AnimatedContainer(
        duration: const Duration(milliseconds: 150),
        padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 5),
        decoration: BoxDecoration(
          color: selected ? palette.card : Colors.transparent,
          borderRadius: BorderRadius.circular(8),
          border: selected
              ? Border.all(color: palette.border)
              : Border.all(color: Colors.transparent),
        ),
        child: Text(
          label,
          style: TextStyle(
            fontSize: 12,
            fontWeight: FontWeight.w600,
            color: selected ? palette.textPrimary : palette.textSecondary,
          ),
        ),
      ),
    );
  }
}

/// Переключатель горизонта «День / Неделя» в шапке.
class _ScopeSwitch extends StatelessWidget {
  const _ScopeSwitch({
    required this.palette,
    required this.week,
    required this.onDay,
    required this.onWeek,
  });

  final TimelinePalette palette;
  final bool week;
  final VoidCallback onDay;
  final VoidCallback onWeek;

  @override
  Widget build(BuildContext context) {
    return Container(
      padding: const EdgeInsets.all(3),
      decoration: BoxDecoration(
        color: palette.chipBg,
        borderRadius: BorderRadius.circular(10),
        border: Border.all(color: palette.border),
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          _segment('День', !week, onDay),
          _segment('Неделя', week, onWeek),
        ],
      ),
    );
  }

  Widget _segment(String label, bool selected, VoidCallback onTap) {
    return GestureDetector(
      onTap: onTap,
      child: AnimatedContainer(
        duration: const Duration(milliseconds: 150),
        padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 5),
        decoration: BoxDecoration(
          color: selected ? palette.card : Colors.transparent,
          borderRadius: BorderRadius.circular(8),
          border: selected
              ? Border.all(color: palette.border)
              : Border.all(color: Colors.transparent),
        ),
        child: Text(
          label,
          style: TextStyle(
            fontSize: 12,
            fontWeight: FontWeight.w600,
            color: selected ? palette.textPrimary : palette.textSecondary,
          ),
        ),
      ),
    );
  }
}

/// Переключатель «Лично / Группа» в шапке.
class _ModeSwitch extends StatelessWidget {
  const _ModeSwitch({
    required this.palette,
    required this.mode,
    required this.personalLabel,
    required this.groupLabel,
    required this.onPersonal,
    required this.onGroup,
  });

  final TimelinePalette palette;
  final TimelineMode mode;
  final String personalLabel;
  final String groupLabel;
  final VoidCallback onPersonal;
  final VoidCallback onGroup;

  @override
  Widget build(BuildContext context) {
    return Container(
      padding: const EdgeInsets.all(3),
      decoration: BoxDecoration(
        color: palette.chipBg,
        borderRadius: BorderRadius.circular(10),
        border: Border.all(color: palette.border),
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          _segment(personalLabel, mode == TimelineMode.personalFocus, onPersonal),
          _segment(groupLabel, mode == TimelineMode.domainOverview, onGroup),
        ],
      ),
    );
  }

  Widget _segment(String label, bool selected, VoidCallback onTap) {
    return GestureDetector(
      onTap: onTap,
      child: AnimatedContainer(
        duration: const Duration(milliseconds: 150),
        padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 5),
        decoration: BoxDecoration(
          color: selected ? palette.card : Colors.transparent,
          borderRadius: BorderRadius.circular(8),
          border: selected
              ? Border.all(color: palette.border)
              : Border.all(color: Colors.transparent),
        ),
        child: Text(
          label,
          style: TextStyle(
            fontSize: 12,
            fontWeight: FontWeight.w600,
            color: selected ? palette.textPrimary : palette.textSecondary,
          ),
        ),
      ),
    );
  }
}

/// Шапка дня: дата + компактный ряд чипов состояний (Энергия, Настроение,
/// Сон, Голод). Тап по чипу открывает шторку редактирования и шаринга.
class _DayHeader extends StatelessWidget {
  const _DayHeader({
    required this.palette,
    required this.states,
    required this.usersById,
    required this.onStateTap,
    this.rationaleFor,
  });

  final TimelinePalette palette;
  final List<ContextStateNode> states;
  final Map<String, User> usersById;
  final void Function(ContextStateNode) onStateTap;

  /// Обоснование прогноза (для состояний с isPredicted); тап по такому чипу
  /// показывает текст алгоритма.
  final String? Function(ContextStateNode)? rationaleFor;

  @override
  Widget build(BuildContext context) {
    final now = DateTime.now();
    final weekday = const [
      'Понедельник',
      'Вторник',
      'Среда',
      'Четверг',
      'Пятница',
      'Суббота',
      'Воскресенье',
    ][now.weekday - 1];

    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 16),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(
            '$weekday, ${now.day} ${const [
              'января',
              'февраля',
              'марта',
              'апреля',
              'мая',
              'июня',
              'июля',
              'августа',
              'сентября',
              'октября',
              'ноября',
              'декабря',
            ][now.month - 1]}',
            style: TextStyle(
              color: palette.textPrimary,
              fontSize: 22,
              fontWeight: FontWeight.w700,
              fontFeatures: const [FontFeature.tabularFigures()],
            ),
          ),
          const SizedBox(height: 10),
          Wrap(
            spacing: 8,
            runSpacing: 8,
            children: [
              for (final state in states) _stateChip(context, state),
            ],
          ),
        ],
      ),
    );
  }

  Widget _stateChip(BuildContext context, ContextStateNode state) {
    final user = usersById[state.ownerId];
    final color = Color(state.visualHint.argb);
    final rationale = rationaleFor?.call(state);
    return GestureDetector(
      onTap: () {
        if (state.isPredicted && rationale != null) {
          showDialog<void>(
            context: context,
            builder: (dialogContext) => AlertDialog(
              backgroundColor: palette.card,
              surfaceTintColor: Colors.transparent,
              title: const Text('Почему такой прогноз'),
              content: Text(rationale),
              actions: [
                TextButton(
                  onPressed: () => Navigator.of(dialogContext).pop(),
                  child: const Text('Понятно'),
                ),
              ],
            ),
          );
          return;
        }
        onStateTap(state);
      },
      child: Container(
        padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
        constraints: const BoxConstraints(maxWidth: 260),
        decoration: BoxDecoration(
          color: palette.chipBg,
          borderRadius: BorderRadius.circular(999),
          border: Border.all(color: palette.border),
        ),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            Container(
              width: 8,
              height: 8,
              decoration: BoxDecoration(color: color, shape: BoxShape.circle),
            ),
            const SizedBox(width: 6),
            Flexible(
              child: Text(
                '${user == null || user.name.isEmpty ? 'Я' : user.name} · ${stateLabel(state)}',
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: TextStyle(
                  color: palette.textPrimary,
                  fontSize: 12,
                ),
              ),
            ),
            if (state.isPredicted) ...[
              const SizedBox(width: 5),
              Icon(Icons.auto_awesome, size: 11, color: palette.textSecondary),
            ],
          ],
        ),
      ),
    );
  }
}

/// Умное окно: тихая плашка «Свободно 2ч 30м · Окно фокуса» с кнопкой
/// «+ Задача» и предложением из бэклога. В сжатом режиме Y через [mapper].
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
    final height =
        m?.heightForRange(from: gap.start, to: gap.end) ??
            gap.duration.inMinutes / 60.0 * pxPerHour;
    if (height < 40) return const SizedBox.shrink();

    final left = TimelineGeometry.contentLeft;
    final right = TimelineGeometry.contentRight;

    final hours = gap.duration.inMinutes ~/ 60;
    final minutes = gap.duration.inMinutes % 60;
    final durationLabel = hours > 0
        ? (minutes > 0 ? '$hours ч $minutes мин' : '$hours ч')
        : '$minutes мин';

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

  @override
  Widget build(BuildContext context) {
    const indigo = Color(0xFF5C6BC0);
    final minutes = gap.duration.inMinutes;
    final hours = minutes ~/ 60;
    final mins = minutes % 60;
    final durLabel =
        hours > 0 ? (mins > 0 ? '$hours ч $mins мин' : '$hours ч') : '$mins мин';

    if (compressed) {
      final top = cardLeft == null ? mapper.yFor(gap.start) : mapper.yFor(gap.start);
      final height = mapper.heightForRange(from: gap.start, to: gap.end);
      final isExpandedBlock = height > 60 && height > minutes / 60.0 * 40;
      final blockHeight = isExpandedBlock
          ? height
          : TimelineCoordinateMapper.compressedHeightDefault;
      final Widget inner = Container(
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
/// вертикального скролла), сетка колонок та же, что у нитей:
/// timeAxisWidth + i * trackColumnWidth + trackColumnWidth / 2.
class _GroupAvatarHeader extends StatelessWidget {
  const _GroupAvatarHeader({
    required this.participants,
    required this.palette,
    required this.selectedId,
    required this.effectivePolicy,
    required this.onSelect,
  });

  final List<User> participants;
  final TimelinePalette palette;
  final String selectedId;
  final NotificationPolicy? Function(String userId) effectivePolicy;
  final void Function(String userId) onSelect;

  @override
  Widget build(BuildContext context) {
    return SizedBox(
      height: 52,
      child: Row(
        children: [
          const SizedBox(width: TimelineGeometry.timeAxisWidth),
          for (final user in participants)
            SizedBox(
              width: TimelineGeometry.trackColumnWidth,
              child: Center(
                child: GestureDetector(
                  onTap: () => onSelect(user.id),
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
    required this.dragging,
    required this.dragShiftPx,
    required this.onDragStart,
    required this.onDragUpdate,
    required this.onDragEnd,
    this.mapper,
    this.otherRanges = const [],
    this.resizing = false,
    this.resizeShiftPx = 0.0,
    this.onResizeStart,
    this.onResizeUpdate,
    this.onResizeEnd,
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
  final bool dragging;
  final double dragShiftPx;
  final VoidCallback onDragStart;
  final void Function(LongPressMoveUpdateDetails) onDragUpdate;
  final VoidCallback onDragEnd;

  /// Сжатая раскладка дня: null - линейная шкала.
  final TimelineCoordinateMapper? mapper;

  /// Занятость других узлов (prep-буфер не наезжает на соседнее событие
  /// сверху: если prep упирается в чужой диапазон, он прижимается к нему).
  final List<TimeRange> otherRanges;
  final bool resizing;
  final double resizeShiftPx;
  final VoidCallback? onResizeStart;
  final void Function(DragUpdateDetails)? onResizeUpdate;
  final void Function(DragEndDetails)? onResizeEnd;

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
    final top = (m?.yFor(tr.start) ?? timeToY(dayStart, tr.start, pxPerHour)) +
        dragShiftPx;
    final bottom =
        (m?.yFor(tr.end) ?? timeToY(dayStart, tr.end, pxPerHour)) +
            dragShiftPx +
            resizeShiftPx;
    final height = (bottom - top).clamp(30.0, double.infinity);
    final prep = node.prepBuffer;
    final hasPrep = prep != null && prep.duration > Duration.zero;
    // Prep всегда пристёгнут строго сверху своего события (prepTop = top -
    // prepHeight). Если над ним вплотную чужое занятое время - prep не
    // уезжает ниже его конца (не наезжает на «ужин»).
    var prepTop = hasPrep ? top - prep.duration.inMinutes / 60.0 * pxPerHour : top;
    if (hasPrep && m == null) {
      for (final other in otherRanges) {
        if (other.start.isAtSameMomentAs(tr.start) ||
            other.end.isAtSameMomentAs(tr.end)) {
          continue;
        }
        final otherBottom =
            timeToY(dayStart, other.end, pxPerHour);
        if (otherBottom <= top &&
            otherBottom > prepTop &&
            other.end.isBefore(tr.start)) {
          prepTop = otherBottom;
        }
      }
    }
    final prepHeight = top - prepTop;

    final domainColor =
        domainColorFor(node.model, domainsById, const Color(0xFF7C5CFF));
    final accent = dragging ? const Color(0xFF64D2FF) : domainColor;
    final masked = visibility != null && visibility != SlotVisibility.full;

    return Positioned(
      left: TimelineGeometry.axisX - TimelineGeometry.badgeSize / 2 + 1,
      right: 0,
      top: hasPrep ? prepTop : top,
      height: prepHeight + height,
      child: Stack(
        clipBehavior: Clip.none,
        children: [
          // Бейдж события на оси.
          Positioned(
            left: 0,
            top: top - prepTop,
            child: _AxisBadge(
              size: TimelineGeometry.badgeSize,
              color: accent,
              icon: badgeIconFor(node.model),
              palette: palette,
            ),
          ),
          // Prep-буфер (пунктирная карточка над событием) - тап открывает
          // гео-чипы/задачи prep.
          if (hasPrep)
            Positioned(
              left: TimelineGeometry.contentLeft - TimelineGeometry.axisX,
              top: 0,
              height: prepHeight.clamp(30.0, double.infinity),
              child: Container(
                width: MediaQuery.of(context).size.width -
                    TimelineGeometry.contentLeft -
                    TimelineGeometry.contentRight,
                child: _PrepCard(
                  buffer: prep,
                  geoTasks: geoTasks,
                  palette: palette,
                  accent: accent,
                  onTap: onToggleExpanded,
                ),
              ),
            ),
          // Основная карточка события.
          Positioned(
            left: TimelineGeometry.contentLeft - TimelineGeometry.axisX,
            top: top - prepTop,
            height: height,
            child: Container(
              width: MediaQuery.of(context).size.width -
                  TimelineGeometry.contentLeft -
                  TimelineGeometry.contentRight,
              child: masked
                  ? _MaskedEventCard(
                      node: node,
                      color: accent,
                      palette: palette,
                      visibility: visibility!,
                    )
                  : _EventCard(
                      node: node,
                      color: accent,
                      palette: palette,
                      usersById: usersById,
                      dragging: dragging,
                      showTime: height >= 44,
                      onDragStart: onDragStart,
                      onDragUpdate: onDragUpdate,
                      onDragEnd: onDragEnd,
                      onTap: onTap,
                      policy: node.asSchedulable.notificationPolicy,
                      onPolicyTap: onNotificationTap,
                    ),
            ),
          ),
          // Нижний хэндл ресайза: интерактивная зона 16px, визуальная пилюля.
          if (!masked && onResizeStart != null)
            Positioned(
              left: TimelineGeometry.contentLeft - TimelineGeometry.axisX + 12,
              top: bottom - prepTop - 16,
              height: 16,
              child: GestureDetector(
                behavior: HitTestBehavior.opaque,
                onVerticalDragStart: (_) => onResizeStart!(),
                onVerticalDragUpdate: onResizeUpdate,
                onVerticalDragEnd: onResizeEnd,
                child: Center(
                  child: Container(
                    width: 36,
                    height: 5,
                    decoration: BoxDecoration(
                      color: accent.withValues(alpha: 0.45),
                      borderRadius: BorderRadius.circular(3),
                    ),
                  ),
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
  });

  final SchedulableRef node;
  final Color color;
  final TimelinePalette palette;
  final SlotVisibility visibility;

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
            child: Row(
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
          ),
        ],
      ),
    );
  }
}

/// Круглый бейдж события поверх оси жизни (32x32).
class _AxisBadge extends StatelessWidget {
  const _AxisBadge({
    required this.size,
    required this.color,
    required this.icon,
    required this.palette,
  });

  final double size;
  final Color color;
  final IconData icon;
  final TimelinePalette palette;

  @override
  Widget build(BuildContext context) {
    return Container(
      width: size,
      height: size,
      decoration: BoxDecoration(
        shape: BoxShape.circle,
        color: color,
        border: Border.all(
          color: palette.background,
          width: 2.5,
        ),
      ),
      child: Icon(icon, size: 16, color: Colors.white),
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
    required this.dragging,
    required this.showTime,
    required this.onDragStart,
    required this.onDragUpdate,
    required this.onDragEnd,
    this.onTap,
    this.policy,
    this.onPolicyTap,
  });

  final SchedulableRef node;
  final Color color;
  final TimelinePalette palette;
  final Map<String, User> usersById;
  final bool dragging;
  final bool showTime;
  final VoidCallback onDragStart;
  final void Function(LongPressMoveUpdateDetails) onDragUpdate;
  final VoidCallback onDragEnd;
  final VoidCallback? onTap;
  final NotificationPolicy? policy;
  final VoidCallback? onPolicyTap;

  @override
  Widget build(BuildContext context) {
    final tr = node.timeRange!;
    final model = node.model;
    final participants = node.participantIds
        .map((id) => usersById[id])
        .whereType<User>()
        .toList();

    final card = Opacity(
      opacity: dragging ? 0.85 : 1,
      child: Container(
        margin: const EdgeInsets.only(left: 12, right: 4, bottom: 3),
        padding: const EdgeInsets.symmetric(horizontal: 12),
        decoration: BoxDecoration(
          color: palette.card,
          borderRadius: BorderRadius.circular(16),
          border: Border.all(
            color: dragging
                ? const Color(0xFF64D2FF)
                : palette.border,
            width: dragging ? 1.5 : 1,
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
                  Text(
                    model.title,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(
                      color: palette.textPrimary,
                      fontSize: 14,
                      fontWeight: FontWeight.w600,
                    ),
                  ),
                  if (showTime)
                    Text(
                      '${_hm(tr.start)}–${_hm(tr.end)}',
                      style: TextStyle(
                        color: palette.textSecondary,
                        fontSize: 12,
                        fontFeatures: const [FontFeature.tabularFigures()],
                      ),
                    ),
                ],
              ),
            ),
            if (policy != null && policy!.mode != NotificationMode.allowAll)
              GestureDetector(
                onTap: onPolicyTap,
                child: _PolicyBadge(policy: policy!, palette: palette),
              ),
            if (participants.isNotEmpty) ...[
              const SizedBox(width: 8),
              _AvatarStack(users: participants, palette: palette),
            ],
          ],
        ),
      ),
    );

    // Long-press + move - перенос; короткий тап - детали/чеклист.
    return GestureDetector(
      onTap: onTap,
      child: LongPressDraggable<SchedulableRef>(
        data: node,
        delay: const Duration(milliseconds: 350),
        onDragStarted: onDragStart,
        onDragUpdate: (details) => onDragUpdate(
          LongPressMoveUpdateDetails(
            offsetFromOrigin: details.globalPosition,
            globalPosition: details.globalPosition,
          ),
        ),
        onDragEnd: (_) => onDragEnd(),
        feedback: card,
        childWhenDragging: const SizedBox.shrink(),
        child: card,
      ),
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
  const _Avatar({required this.user, required this.palette, this.selected = false});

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
        margin: const EdgeInsets.only(left: 12, right: 4, bottom: 2),
        padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 6),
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
            padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
            decoration: BoxDecoration(
              color: accent.withValues(alpha: 0.05),
              borderRadius: BorderRadius.circular(14),
            ),
            child: Row(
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
                      fontSize: 12,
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
                          fontSize: 11,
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
            text:
                '${_hm(gap.start)}–${_hm(gap.end)} · ${gap.title}',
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
class _SyncWindowBand extends StatelessWidget {
  const _SyncWindowBand({
    required this.start,
    required this.end,
    required this.palette,
  });

  final DateTime start;
  final DateTime end;
  final TimelinePalette palette;

  @override
  Widget build(BuildContext context) {
    final minutes = end.difference(start).inMinutes;
    final hours = minutes ~/ 60;
    final mins = minutes % 60;
    return IgnorePointer(
      child: Container(
        decoration: BoxDecoration(
          color: const Color(0xFF30D158).withValues(alpha: 0.10),
          border: Border(
            top: BorderSide(
              color: const Color(0xFF30D158).withValues(alpha: 0.5),
              width: 1,
            ),
            bottom: BorderSide(
              color: const Color(0xFF30D158).withValues(alpha: 0.5),
              width: 1,
            ),
          ),
        ),
        alignment: Alignment.topLeft,
        padding: const EdgeInsets.fromLTRB(8, 2, 8, 0),
        child: Container(
          padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 2),
          decoration: BoxDecoration(
            color: const Color(0xFF30D158).withValues(alpha: 0.18),
            borderRadius: BorderRadius.circular(6),
          ),
          child: Text(
            'Все свободны • ${hours}ч ${mins.toString().padLeft(2, '0')}м',
            style: const TextStyle(
              color: Color(0xFF30D158),
              fontSize: 10,
              fontWeight: FontWeight.w700,
              fontFeatures: [FontFeature.tabularFigures()],
            ),
          ),
        ),
      ),
    );
  }
}

String _hm(DateTime t) =>
    '${t.hour.toString().padLeft(2, '0')}:${t.minute.toString().padLeft(2, '0')}';

/// Переключатель домена в режиме «Группа» (появляется в шапке).
class _DomainSwitcher extends StatelessWidget {
  const _DomainSwitcher({
    required this.palette,
    required this.domains,
    required this.activeDomainId,
    required this.onSelect,
  });

  final TimelinePalette palette;
  final List<Domain> domains;
  final String? activeDomainId;
  final void Function(String) onSelect;

  @override
  Widget build(BuildContext context) {
    return Container(
      height: 42,
      padding: const EdgeInsets.symmetric(horizontal: 12),
      decoration: BoxDecoration(
        border: Border(bottom: BorderSide(color: palette.border)),
      ),
      child: Row(
        children: [
          for (final domain in domains)
            Padding(
              padding: const EdgeInsets.only(right: 8),
              child: GestureDetector(
                onTap: () => onSelect(domain.id),
                child: Container(
                  padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 5),
                  decoration: BoxDecoration(
                    color: domain.id == activeDomainId
                        ? palette.card
                        : Colors.transparent,
                    borderRadius: BorderRadius.circular(9),
                    border: Border.all(
                      color: domain.id == activeDomainId
                          ? domainColorFor(domain, const {}, const Color(0xFF7C5CFF))
                          : palette.border,
                    ),
                  ),
                  child: Row(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Container(
                        width: 7,
                        height: 7,
                        decoration: BoxDecoration(
                          shape: BoxShape.circle,
                          color: domainColorFor(
                              domain, const {}, const Color(0xFF7C5CFF)),
                        ),
                      ),
                      const SizedBox(width: 5),
                      Text(
                        domain.title,
                        style: TextStyle(
                          fontSize: 12,
                          fontWeight: FontWeight.w600,
                          color: domain.id == activeDomainId
                              ? palette.textPrimary
                              : palette.textSecondary,
                        ),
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
        border: Border.all(color: Colors.white, width: 1.2),
      ),
      alignment: Alignment.center,
      child: dnd
          ? const Icon(Icons.notifications_off,
              size: 8, color: Color(0xFFFF9F0A))
          : null,
    );
  }
}

/// Карточка события выбранного участника в групповом режиме.
class _GroupEventCard extends StatelessWidget {
  const _GroupEventCard({
    required this.node,
    required this.palette,
    required this.usersById,
    required this.visibility,
    required this.onTap,
    required this.onNotificationTap,
    this.expanded = true,
  });

  final SchedulableRef node;
  final TimelinePalette palette;
  final Map<String, User> usersById;
  final SlotVisibility visibility;
  final VoidCallback? onTap;
  final VoidCallback? onNotificationTap;

  /// Сжатый режим: блок свёрнут (компактная высота с бейджем длительности).
  final bool expanded;

  @override
  Widget build(BuildContext context) {
    if (visibility != SlotVisibility.full) {
      return _MaskedEventCard(
        node: node,
        color: palette.textSecondary,
        palette: palette,
        visibility: visibility,
      );
    }
    if (!expanded) {
      // Свёрнутый сжатый блок: компактная карточка с бейджем длительности.
      final tr = node.timeRange!;
      final minutes = tr.duration.inMinutes;
      final hours = minutes ~/ 60;
      final mins = minutes % 60;
      final durLabel = hours > 0
          ? (mins > 0 ? '$hours ч $mins мин' : '$hours ч')
          : '$mins мин';
      return GestureDetector(
        onTap: onTap,
        child: Container(
          padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 6),
          decoration: BoxDecoration(
            color: palette.chipBg,
            borderRadius: BorderRadius.circular(12),
            border: Border.all(color: palette.border),
          ),
          child: Row(
            children: [
              const Text('⏱', style: TextStyle(fontSize: 12)),
              const SizedBox(width: 6),
              Expanded(
                child: Text(
                  '${node.model.title} · $durLabel',
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(
                    color: palette.textPrimary,
                    fontSize: 11,
                    fontWeight: FontWeight.w600,
                  ),
                ),
              ),
            ],
          ),
        ),
      );
    }
    final policy = node.asSchedulable.notificationPolicy;
    return _EventCard(
      node: node,
      color: domainColor(node.model.id),
      palette: palette,
      usersById: usersById,
      dragging: false,
      showTime: true,
      onDragStart: () {},
      onDragUpdate: (_) {},
      onDragEnd: () {},
      onTap: onTap,
      policy: policy,
      onPolicyTap: onNotificationTap,
    );
  }
}
