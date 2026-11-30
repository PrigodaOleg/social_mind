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
///
/// События заполняют всю текущую неделю (Пн..Вс): сегодня - базовые ноды
/// с исходными id, остальные дни - копии с суффиксом `_d<N>`.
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

  final realNow = DateTime.now();
  final today = DateTime(realNow.year, realNow.month, realNow.day);
  final monday = today.subtract(Duration(days: today.weekday - 1));

  final models = <Model>[
    me, wife, drummer, guitarist, family, band,
  ];

  DateTime at(DateTime day, int hour, [int minute = 0]) =>
      DateTime(day.year, day.month, day.day, hour, minute);

  /// Сон участника на конкретную ночь.
  SleepState sleepFor(User owner, DateTime day, DateTime end, String idSuffix) {
    final s = SleepState(
      id: 'state-sleep-${owner.id}$idSuffix',
      ownerId: owner.id,
      intensity: 0.2,
      minutesAsleep: end.difference(at(day, 0)).inMinutes,
      quality: 0.8,
    );
    s.validRange = TimeRange(start: at(day, 0), end: end);
    return s;
  }

  void registerUserNode(User owner, Model node) {
    owner.children[node.id] = node.type;
  }

  // --- События недели ---
  for (var d = 0; d < 7; d++) {
    final day = monday.add(Duration(days: d));
    final isToday = day == today;
    final sfx = isToday ? '' : '_d$d';
    final isWeekend = d >= 5;

    // Сон всех участников: каждый день недели.
    final sleepMe = sleepFor(me, day, at(day, 7, 30), sfx);
    final sleepWife = sleepFor(wife, day, at(day, 7, 30), sfx);
    final sleepDrummer = sleepFor(drummer, day, at(day, 7), sfx);
    final sleepGuitarist = sleepFor(guitarist, day, at(day, 8), sfx);
    for (final (owner, sleep) in [
      (me, sleepMe), (wife, sleepWife),
      (drummer, sleepDrummer), (guitarist, sleepGuitarist),
    ]) {
      registerUserNode(owner, sleep);
      models.add(sleep);
    }
    // Сон «меня» и Ани виден в семье, участников группы - в группе.
    family.children[sleepMe.id] = sleepMe.type;
    sleepMe.parents[family.id] = 'Domain';
    family.children[sleepWife.id] = sleepWife.type;
    sleepWife.parents[family.id] = 'Domain';
    band.children[sleepMe.id] = sleepMe.type;
    sleepMe.parents[band.id] = 'Domain';
    band.children[sleepDrummer.id] = sleepDrummer.type;
    sleepDrummer.parents[band.id] = 'Domain';
    band.children[sleepGuitarist.id] = sleepGuitarist.type;
    sleepGuitarist.parents[band.id] = 'Domain';

    // Спортзал: Пн/Ср/Пт (или сегодня - базовые ноды).
    if (isToday || d == 0 || d == 2 || d == 4) {
      final gym = DomainEvent(
        id: 'event-gym$sfx',
        title: 'Спортзал',
        originatorId: myId,
        timeRange: TimeRange(start: at(day, 8), end: at(day, 9, 30)),
        prepBuffer: TimeBuffer(
          duration: const Duration(minutes: 30),
          startGeo: const GeoPoint(lat: 55.7558, lng: 37.6173, label: 'Дом'),
          endGeo: const GeoPoint(lat: 55.7522, lng: 37.6156, label: 'Зал'),
          routeLabel: 'Дорога в зал',
        ),
        recoveryDuration: const Duration(minutes: 20),
      );
      registerUserNode(me, gym);
      models.add(gym);
    }

    // Фокус-блок: будни 11:00-13:00.
    if (isToday || !isWeekend) {
      final deepWork = DomainEvent(
        id: 'event-deep-work$sfx',
        title: 'Фокус-блок: демо трека',
        originatorId: myId,
        timeRange: TimeRange(start: at(day, 11), end: at(day, 13)),
      );
      registerUserNode(me, deepWork);
      models.add(deepWork);
    }

    // Семейный ужин: ежедневно 17:30-18:45.
    final dinner = DomainEvent(
      id: 'event-dinner$sfx',
      title: 'Семейный ужин',
      originatorId: myId,
      timeRange: TimeRange(start: at(day, 17, 30), end: at(day, 18, 45)),
      participantIds: [wife.id],
    );
    family.children[dinner.id] = dinner.type;
    dinner.parents[family.id] = 'Domain';
    dinner.categoryLabel = 'Семейные дела';
    registerUserNode(me, dinner);
    models.add(dinner);

    // Репетиция: Пн и Чт 19:00-21:30 (сегодня - базовая нода с буфером).
    if (isToday || d == 0 || d == 3) {
      final rehearsal = DomainEvent(
        id: 'event-rehearsal$sfx',
        title: 'Репетиция группы',
        originatorId: myId,
        timeRange: TimeRange(start: at(day, 19), end: at(day, 21, 30)),
        prepBuffer: isToday
            ? TimeBuffer(
                duration: const Duration(minutes: 40),
                startGeo:
                    const GeoPoint(lat: 55.7558, lng: 37.6173, label: 'Дом'),
                endGeo:
                    const GeoPoint(lat: 55.7601, lng: 37.6181, label: 'Студия'),
                routeLabel: 'Дорога в студию',
              )
            : null,
        participantIds: [drummer.id, guitarist.id],
      );
      if (isToday) {
        rehearsal.notificationPolicy = NotificationPolicy(
          mode: NotificationMode.whitelistOnly,
          allowedDomainIds: {family.id},
          allowUrgentBreakthrough: true,
          digestOnFinish: true,
        );
      }
      band.children[rehearsal.id] = rehearsal.type;
      rehearsal.parents[band.id] = 'Domain';
      registerUserNode(me, rehearsal);
      models.add(rehearsal);
    }

    // Прогноз усталости на вечер (только сегодня): isPredicted=true.
    if (isToday) {
      final predictedFatigue = FatigueState(
        id: 'state-fatigue-me-predicted',
        ownerId: myId,
        intensity: 0.8,
        isPredicted: true,
        description: 'Прогноз: 2 встречи и дорога днём, репетиция вечером',
      )..validRange = TimeRange(start: at(day, 21, 30), end: at(day, 23, 59));
      registerUserNode(me, predictedFatigue);
      models.add(predictedFatigue);

      // Базовые состояния на сегодня (чипы «Энергия/Настроение/Сон»).
      final moodMe = MoodState(
        id: 'state-mood-me',
        ownerId: myId,
        intensity: 0.75,
      );
      final hungerMe = HungerState(
        id: 'state-hunger-me',
        ownerId: myId,
        intensity: 0.35,
        lastMealAt: at(day, 8, 40),
      );
      final moodWife = MoodState(
        id: 'state-mood-anya',
        ownerId: wife.id,
        intensity: 0.9,
      );
      registerUserNode(me, moodMe);
      registerUserNode(me, hungerMe);
      registerUserNode(wife, moodWife);
      family.children[moodWife.id] = moodWife.type;
      moodWife.parents[family.id] = 'Domain';
      models.addAll([moodMe, hungerMe, moodWife]);

      // Йога Ани сегодня 6:30-7:30.
      final yoga = DomainEvent(
        id: 'event-yoga-anya',
        title: 'Йога',
        originatorId: wife.id,
        timeRange: TimeRange(start: at(day, 6, 30), end: at(day, 7, 30)),
      );
      registerUserNode(wife, yoga);
      models.add(yoga);

      // Сведение трека Оли сегодня 15:00-16:30 (чужой домен, метка).
      final mastering = DomainEvent(
        id: 'event-mastering-olya',
        title: 'Сведение трека',
        originatorId: drummer.id,
        timeRange: TimeRange(start: at(day, 15), end: at(day, 16, 30)),
      )..categoryLabel = 'На репетиции';
      registerUserNode(drummer, mastering);
      models.add(mastering);
    }

    // Йога Ани по будням (кроме сегодня - уже добавлена).
    if (!isToday && !isWeekend) {
      final yoga = DomainEvent(
        id: 'event-yoga-anya$sfx',
        title: 'Йога',
        originatorId: wife.id,
        timeRange: TimeRange(start: at(day, 6, 30), end: at(day, 7, 30)),
      );
      registerUserNode(wife, yoga);
      models.add(yoga);
    }
  }

  // Политика домена группы: всё открыто.
  band.notificationPolicy = const NotificationPolicy(mode: NotificationMode.allowAll);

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
  models.addAll([groceries, bread, milk, cheese, callGrandma]);

  return models;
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

  /// Нода, которую тащат (за drag-хэндл на карточке).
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
  int _pullDirection = 0; // -1 = вверх (пред. день), +1 = вниз (след.).
  bool _daySwitchArmed = false;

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
    _tabBarController.dispose();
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
    final d = _viewedDay;
    return DateTime(d.year, d.month, d.day);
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
    // Pinch-to-switch: разведение пальцев в «Сжатом» (scale > 1.25) -
    // переход в «Шкалу»; сжатие «Шкалы» до минимума - обратно в «Сжатый».
    if (_scaleMode == TimelineScaleMode.compressed && scale > 1.25) {
      setState(() {
        _scaleMode = TimelineScaleMode.scaled;
        _pxPerHour = _defaultPxPerHour;
        _switchedFromPinch = true;
      });
      return;
    }
    if (_scaleMode == TimelineScaleMode.scaled &&
        _switchedFromPinch &&
        scale < 0.8) {
      setState(() {
        _scaleMode = TimelineScaleMode.compressed;
        _switchedFromPinch = false;
      });
      return;
    }
    final newHourHeight =
        (_pinchStartPxPerHour ?? _pxPerHour) * scale;
    if (_scaleMode == TimelineScaleMode.scaled &&
        newHourHeight <= _minPxPerHour &&
        scale < 0.9) {
      setState(() {
        _scaleMode = TimelineScaleMode.compressed;
        _switchedFromPinch = false;
      });
      return;
    }
    setState(() {
      _pxPerHour = newHourHeight.clamp(_minPxPerHour, _maxPxPerHour);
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

  // --- Перетаскивание события за drag-хэндл (шаг 15 мин) ---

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

    final viewedDay = _viewedDay;
    final isToday = viewedDay.year == DateTime.now().year &&
        viewedDay.month == DateTime.now().month &&
        viewedDay.day == DateTime.now().day;

    return Scaffold(
      backgroundColor: palette.background,
      // Верх: только дата рассматриваемого дня (Minimal Top Header).
      appBar: AppBar(
        backgroundColor: palette.background,
        surfaceTintColor: Colors.transparent,
        scrolledUnderElevation: 0,
        elevation: 0,
        automaticallyImplyLeading: false,
        title: Text(
          _dayTitle(viewedDay, isToday: isToday),
          style: TextStyle(
            color: palette.textPrimary,
            fontWeight: FontWeight.w600,
            fontSize: 15,
            fontFeatures: const [FontFeature.tabularFigures()],
          ),
        ),
      ),
      body: _weekMode
          ? _buildWeekView(resolved, plan, palette, brightness)
          : Column(
              children: [
                Expanded(
                  child: LayoutBuilder(
                    builder: (context, constraints) {
                      final isWide = constraints.maxWidth >= 760;
                      // Страницы свайпа: «Лично» + домены.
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
                if (_pullIndicator.abs() >= 8) ...[
                  Padding(
                    padding: const EdgeInsets.only(bottom: 4),
                    child: _buildDayPullHint(palette) ?? const SizedBox.shrink(),
                  ),
                ],
                // Нижний закрепленный док (Thumb Zone).
                _BottomControlDock(
                  palette: palette,
                  domains: resolved.domainsById.values.toList(),
                  stateChips: [
                    for (final state in resolved.states
                        .where((s) => s.ownerId == widget.repository.me.id))
                      _DayStateChip(
                        palette: palette,
                        state: state,
                        usersById: resolved.usersById,
                        rationaleFor: _predictionRationaleFor,
                        onTap: () => _showStateEditor(state),
                      ),
                  ],
                  activeDomainId:
                      _mode == TimelineMode.domainOverview ? _activeDomainId : null,
                  scaleMode: _scaleMode,
                  weekMode: _weekMode,
                  mode: _mode,
                  personalLabel: l.lifeTimelineModePersonal,
                  onDomainSelect: (id) => _animateToDomain(id),
                  onPersonal: () => _animateToPage(0),
                  onGroup: () => _animateToPage(1),
                  onScaled: () => setState(() {
                    _scaleMode = TimelineScaleMode.scaled;
                  }),
                  onCompressed: () => setState(() {
                    _scaleMode = TimelineScaleMode.compressed;
                  }),
                  onDay: () => setState(() => _weekMode = false),
                  onWeek: () => setState(() => _weekMode = true),
                ),
              ],
            ),
    );
  }

  /// Строка даты «Пн, 30 ноя • Сегодня» (personal + group).
  static String _dayTitle(DateTime day, {required bool isToday}) {
    const weekdays = ['Пн', 'Вт', 'Ср', 'Чт', 'Пт', 'Сб', 'Вс'];
    const months = [
      'янв', 'фев', 'мар', 'апр', 'мая', 'июн',
      'июл', 'авг', 'сен', 'окт', 'ноя', 'дек',
    ];
    final base = '${weekdays[day.weekday - 1]}, ${day.day} ${months[day.month - 1]}';
    return isToday ? '$base • Сегодня' : base;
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
                                  slots: day == today ? plan.slots : const [],  // (см. _isRealToday ниже)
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
      // Последовательная вёрстка без наложений: зазор 6px между блоками
      // (currentY += segmentHeight + 6.0).
      segmentGap: _scaleMode == TimelineScaleMode.compressed ? 6.0 : 0.0,
    );
  }

  /// Моменты границ блоков для транзиентных меток в сжатом режиме:
  /// начало/конец сжатых интервалов (сон, события > 90 мин, окна).
  List<DateTime> _boundaryMoments(ResolvedContext resolved, TimelinePlan plan) {
    if (_scaleMode != TimelineScaleMode.compressed) return const [];
    final dayStart = _dayStart();
    final dayEnd = dayStart.add(const Duration(hours: 24));
    final moments = <DateTime>{};
    void addRange(TimeRange range) {
      if (range.duration <= const Duration(minutes: 90)) return;
      if (range.end.isBefore(dayStart) || range.start.isAfter(dayEnd)) return;
      moments.add(range.start.isBefore(dayStart) ? dayStart : range.start);
      moments.add(range.end.isAfter(dayEnd) ? dayEnd : range.end);
    }

    for (final gap in plan.smartGaps) {
      if (gap.kind == SmartGapKind.sleep ||
          (gap.isFree && gap.duration > const Duration(minutes: 90))) {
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

    // Пinned-строка группового режима: аватары участников над их нитями +
    // заголовок выбранного участника над колонкой карточек.
    final participants = group ? _participantsOf(resolved) : const <User>[];
    final selectedUser = group
        ? resolved.usersById[_selectedUserId ?? widget.repository.me.id]
        : null;

    final Widget timeline = Column(
      children: [
        if (group)
          Row(
            crossAxisAlignment: CrossAxisAlignment.end,
            children: [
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
              ),
              Expanded(
                child: Padding(
                  padding: const EdgeInsets.only(left: 12, bottom: 5),
                  child: _SelectedUserHeader(
                    user: selectedUser,
                    palette: palette,
                    status: selectedUser == null
                        ? 'Нет статуса'
                        : _currentStatusLabel(resolved, selectedUser.id),
                  ),
                ),
              ),
            ],
          ),
        Expanded(
          child: Listener(
            onPointerDown: _handlePinchPointerDown,
            onPointerMove: _handlePinchPointerMove,
            onPointerUp: _handlePinchPointerUp,
            onPointerCancel: _handlePinchPointerUp,
            child: NotificationListener<ScrollNotification>(
              onNotification: _handleDayPull,
              child: SingleChildScrollView(
                // Пока пинч двумя пальцами - скролл не перехватывает жест.
                controller: _scrollController ??= ScrollController(),
                physics: _pinching
                    ? const NeverScrollableScrollPhysics()
                    : const ClampingScrollPhysics(),
                child: Padding(
                  padding: const EdgeInsets.only(top: 8, bottom: 120),
                  child: SizedBox(
                    height: canvasHeight + 8,
                    child: canvas,
                  ),
                ),
              ),
            ),
          ),
        ),
      ],
    );
    return timeline;
  }

  // --- Pull-to-next-day: упор скролла вниз/вверх меняет день ---

  /// Порог упора (px), после которого день переключается.
  static const double _dayPullThreshold = 60;

  bool _handleDayPull(ScrollNotification notification) {
    if (_pinching) return false;
    if (notification is OverscrollNotification) {
      final overscroll = notification.overscroll;
      setState(() {
        _pullIndicator = overscroll;
        _pullDirection = overscroll > 0 ? 1 : -1;
      });
      if (overscroll.abs() > _dayPullThreshold && !_daySwitchArmed) {
        _daySwitchArmed = true;
        _switchDay(_pullDirection);
      }
      return false;
    }
    if (notification is ScrollEndNotification && _pullIndicator != 0) {
      setState(() {
        _pullIndicator = 0;
        _pullDirection = 0;
      });
      _daySwitchArmed = false;
    }
    return false;
  }

  /// Смена дня по упору: в пределах текущей недели (там есть демо-данные).
  void _switchDay(int direction) {
    final next = _dayStart().add(Duration(days: direction));
    final today = DateTime.now();
    final realToday = DateTime(today.year, today.month, today.day);
    final monday = realToday.subtract(Duration(days: realToday.weekday - 1));
    final sunday = monday.add(const Duration(days: 6));
    if (next.isBefore(monday) || next.isAfter(sunday)) return;
    setState(() => _viewedDay = next);
  }

  /// Плавная метка «Потяните для перехода ко вторнику, 1 дек».
  Widget? _buildDayPullHint(TimelinePalette palette) {
    if (_pullIndicator.abs() < 8 || _pullDirection == 0) return null;
    const weekdaysGen = [
      'понедельнику', 'вторнику', 'среде', 'четвергу', 'пятнице', 'субботе', 'воскресенью',
    ];
    const months = [
      'янв', 'фев', 'мар', 'апр', 'мая', 'июн',
      'июл', 'авг', 'сен', 'окт', 'ноя', 'дек',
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
                // Сон в личном сжатом режиме рисует только _SleepZoneBlock:
                // блок пейнтера с серой подписью дублировал его текст.
                drawCompressed: const {
                  CompressOrigin.event,
                },
                // Умный сжатый режим: без регулярной сетки, только
                // транзиентные метки на границах блоков.
                showHourLines: !compressed,
                boundaryLabels:
                    compressed ? _boundaryMoments(resolved, plan) : const [],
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
                widthFree: 5.0,
                widthBusy: 5.0,
                // Мягкие подсветки занятых интервалов.
                highlights: [
                  for (final ref in resolved.schedulables)
                    if (ref.timeRange != null)
                      (
                        ref.occupiedRange,
                        domainColorFor(ref.model, resolved.domainsById,
                            const Color(0xFF7C5CFF)),
                      ),
                ],
                // Пилюли событий на оси (Pill Nodes) с иконками в головке.
                pills: [
                  for (final ref in resolved.schedulables)
                    if (ref.timeRange != null)
                      (
                        ref.timeRange!,
                        domainColorFor(ref.model, resolved.domainsById,
                            const Color(0xFF7C5CFF)),
                        badgeIconFor(ref.model),
                      ),
                ],
                // Мини-капсулы prep-буферов на оси.
                prepPills: [
                  for (final ref in resolved.schedulables)
                    if (ref.timeRange != null &&
                        ref.prepBuffer != null &&
                        ref.prepBuffer!.duration > Duration.zero)
                      (
                        TimeRange(
                          start: ref.timeRange!.start
                              .subtract(ref.prepBuffer!.duration),
                          end: ref.timeRange!.start,
                        ),
                        domainColorFor(ref.model, resolved.domainsById,
                            const Color(0xFF7C5CFF)),
                      ),
                ],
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
    final compressed = _scaleMode == TimelineScaleMode.compressed;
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
    final prepByUser = <String, List<(TimeRange, Color)>>{};
    final sleepByUser = <String, TimeRange?>{};
    for (final user in participants) {
      final busy = <TimeRange>[];
      final caps = <(TimeRange, Color, bool)>[];
      final preps = <(TimeRange, Color)>[];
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
        final prep = ref.prepBuffer;
        if (prep != null && prep.duration > Duration.zero) {
          preps.add((
            TimeRange(start: tr.start.subtract(prep.duration), end: tr.start),
            color,
          ));
        }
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
      prepByUser[user.id] = preps;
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
                showHourLines: !compressed,
                boundaryLabels:
                    compressed ? _boundaryMoments(resolved, plan) : const [],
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
                  // Активная нить заметно толще: 5px свободно / 9px занято;
                  // остальные - тонкие 2.5 / 5.
                  widthFree: participants[i].id == _selectedUserId ? 5.0 : 2.5,
                  widthBusy: participants[i].id == _selectedUserId ? 9.0 : 5.0,
                  // Пилюли только на выделенной нити: невыделенные остаются
                  // узкими полосами (Radius 4).
                  pillWidth: participants[i].id == _selectedUserId
                      ? TimelineGeometry.pillWidth
                      : 0.0,
                  // Иконки событий пилюлям: параллельно capsByUser.
                  icons: [
                    for (final ref in resolved.schedulables)
                      if (ref.ownerUserId == participants[i].id ||
                          ref.model.parents[participants[i].id] != null)
                        if (ref.timeRange != null) badgeIconFor(ref.model),
                  ],
                  // Мини-капсулы prep-буферов выделенной нити.
                  prepCapsules: participants[i].id == _selectedUserId
                      ? prepByUser[participants[i].id] ?? const []
                      : const [],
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
          syncWindows: syncWindows,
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
    required List<TimeRange> syncWindows,
  }) {
    final compressed = _scaleMode == TimelineScaleMode.compressed;
    final cards = <Widget>[];
    // Плашки «Все свободны • 1ч 10м»: в правой колонке, где достаточно
    // места (на нитях остаётся только зелёная подсветка).
    for (final window in syncWindows) {
      final minutes = window.duration.inMinutes;
      final hours = minutes ~/ 60;
      final mins = minutes % 60;
      cards.add(
        Positioned(
          left: cardsLeft,
          top: mapper.yFor(window.start) + 2,
          height: 20,
          child: Container(
            padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 2),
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

  /// Подпись текущего состояния участника: «Бодрый (82%)», настроение и т.п.
  /// Приоритет: усталость → настроение → любое активное состояние.
  String _currentStatusLabel(ResolvedContext resolved, String userId) {
    final now = DateTime.now();
    ContextStateNode? best;
    for (final s in resolved.states) {
      if (s.ownerId != userId || !s.isValidAt(now)) continue;
      if (s is FatigueState && best is! FatigueState) best = s;
      best ??= s;
    }
    return best == null ? 'Нет статуса' : stateLabel(best);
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
    // Высота = аватар 22 + 2 + точка 14 = 38: без лишнего воздуха снизу,
    // зелёные точки прилегают к верхнему краю полотна нитей.
    return SizedBox(
      height: 38,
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
          // Бейдж события на оси заменён пилюлей Pill Nodes (LifeAxisPainter):
          // капсула с иконкой рисуется на оси пейнтером.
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
          // Явная ручка растягивания: капсула-ползунок 36x4 внутри хит-зоны
          // 18px по центру нижней границы карточки; потягивание меняет
          // длительность с шагом 15 минут.
          if (!masked && onResizeStart != null)
            Positioned(
              left: TimelineGeometry.contentLeft - TimelineGeometry.axisX + 12,
              right: TimelineGeometry.contentRight + 24,
              top: bottom - prepTop - 18,
              height: 18,
              child: GestureDetector(
                behavior: HitTestBehavior.opaque,
                onVerticalDragStart: (_) => onResizeStart!(),
                onVerticalDragUpdate: onResizeUpdate,
                onVerticalDragEnd: onResizeEnd,
                child: Center(
                  child: Container(
                    width: 36,
                    height: 4,
                    decoration: BoxDecoration(
                      color: accent.withValues(alpha: 0.6),
                      borderRadius: BorderRadius.circular(2),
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
            // Явная хватка перемещения: потягивание за иконку двигает
            // карточку по сетке времени (шаг 15 мин); тап по остальной
            // части карточки открывает детали.
            GestureDetector(
              behavior: HitTestBehavior.opaque,
              onVerticalDragStart: (_) => onDragStart(),
              onVerticalDragUpdate: (details) => onDragUpdate(
                LongPressMoveUpdateDetails(
                  offsetFromOrigin: details.delta,
                  globalPosition: details.globalPosition,
                ),
              ),
              onVerticalDragEnd: (_) => onDragEnd(),
              child: SizedBox(
                width: 24,
                height: 24,
                child: Icon(
                  Icons.drag_indicator_rounded,
                  size: 18,
                  color: palette.textSecondary.withValues(alpha: 0.7),
                ),
              ),
            ),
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
        // Только подсветка синхронизации: текст «Все свободны • 1ч 10м»
        // выводится в правой колонке карточек, где достаточно места.
      ),
    );
  }
}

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


/// Заголовок выбранного участника в групповом режиме: компактная строка
/// «Дима • Бодрый (82%)» — имя и текущий статус, над колонкой карточек.
class _SelectedUserHeader extends StatelessWidget {
  const _SelectedUserHeader({
    required this.user,
    required this.palette,
    required this.status,
  });

  final User? user;
  final TimelinePalette palette;

  /// Подпись текущего состояния участника.
  final String status;

  @override
  Widget build(BuildContext context) {
    final name = user == null || user!.name.isEmpty ? 'Я' : user!.name;
    return Text(
      '$name • $status',
      maxLines: 1,
      overflow: TextOverflow.ellipsis,
      style: TextStyle(
        color: palette.textPrimary,
        fontSize: 12,
        fontWeight: FontWeight.w700,
      ),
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
    required this.scaleMode,
    required this.weekMode,
    required this.mode,
    required this.personalLabel,
    required this.stateChips,
    required this.onDomainSelect,
    required this.onPersonal,
    required this.onGroup,
    required this.onScaled,
    required this.onCompressed,
    required this.onDay,
    required this.onWeek,
  });

  final TimelinePalette palette;
  final List<Domain> domains;
  final String? activeDomainId;
  final TimelineScaleMode scaleMode;
  final bool weekMode;
  final TimelineMode mode;
  final String personalLabel;
  final List<Widget> stateChips;
  final void Function(String) onDomainSelect;
  final VoidCallback onPersonal;
  final VoidCallback onGroup;
  final VoidCallback onScaled;
  final VoidCallback onCompressed;
  final VoidCallback onDay;
  final VoidCallback onWeek;

  @override
  State<_BottomControlDock> createState() => _BottomControlDockState();
}

class _BottomControlDockState extends State<_BottomControlDock> {
  final ScrollController _tabsController = ScrollController();

  /// Индексы элементов ленты: «Лично» + домены (порядок фиксирован).
  int get _activeTabIndex =>
      widget.mode == TimelineMode.personalFocus ? 0 : _domainIndex + 1;

  int get _domainIndex => widget.domains
      .indexWhere((d) => d.id == widget.activeDomainId);

  @override
  void didUpdateWidget(_BottomControlDock oldWidget) {
    super.didUpdateWidget(oldWidget);
    WidgetsBinding.instance.addPostFrameCallback((_) => _centerActiveTab());
  }

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addPostFrameCallback((_) => _centerActiveTab());
  }

  @override
  void dispose() {
    _tabsController.dispose();
    super.dispose();
  }

  /// Плавное центрирование активного домена по центру экрана (animateTo).
  void _centerActiveTab() {
    if (!_tabsController.hasClients) return;
    final viewport = _tabsController.position.viewportDimension;
    final itemWidth = _tabItemWidth;
    final target =
        (_activeTabIndex * itemWidth + itemWidth / 2 - viewport / 2)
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
            // Чипы состояний (Энергия/Настроение/Сон) в собственной тонкой
            // скроллящейся строке: не обрезаются переключателями справа.
            SizedBox(
              height: 32,
              child: ScrollConfiguration(
                behavior:
                    ScrollConfiguration.of(context).copyWith(scrollbars: false),
                child: SingleChildScrollView(
                  scrollDirection: Axis.horizontal,
                  padding: const EdgeInsets.symmetric(horizontal: 12),
                  child: Row(children: widget.stateChips),
                ),
              ),
            ),
            const SizedBox(height: 4),
            // Переключатели горизонта и шкалы - отдельным рядом под чипами.
            Padding(
              padding: const EdgeInsets.symmetric(horizontal: 12),
              child: Row(
                children: [
                  _ScopeSwitch(
                    palette: p,
                    week: widget.weekMode,
                    onDay: widget.onDay,
                    onWeek: widget.onWeek,
                  ),
                  const Spacer(),
                  _ScaleSwitch(
                    palette: p,
                    mode: widget.scaleMode,
                    onScaled: widget.onScaled,
                    onCompressed: widget.onCompressed,
                  ),
                ],
              ),
            ),
            const SizedBox(height: 6),
            // Горизонтальная лента вкладок: «Лично» + домены, порядок
            // фиксирован, активный плавно центрируется.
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
                            domain, const {}, const Color(0xFF7C5CFF)),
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
        margin: const EdgeInsets.only(right: 8),
        decoration: BoxDecoration(
          color: selected ? palette.chipBg : Colors.transparent,
          borderRadius: BorderRadius.circular(10),
          border: Border.all(
            color: selected ? color : palette.border,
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

/// Компактный чип состояния (Энергия / Настроение / Сон) нижнего дока.
/// Тап по прогнозному чипу показывает обоснование, по обычному - редактор.
class _DayStateChip extends StatelessWidget {
  const _DayStateChip({
    required this.palette,
    required this.state,
    required this.usersById,
    required this.onTap,
    this.rationaleFor,
  });

  final TimelinePalette palette;
  final ContextStateNode state;
  final Map<String, User> usersById;
  final VoidCallback onTap;
  final String? Function(ContextStateNode)? rationaleFor;

  @override
  Widget build(BuildContext context) {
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
        onTap();
      },
      child: Container(
        padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
        margin: const EdgeInsets.only(right: 8),
        constraints: const BoxConstraints(maxWidth: 220),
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
                stateLabel(state),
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
