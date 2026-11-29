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
import 'package:closers/timeline/context_evaluators.dart';
import 'package:closers/timeline/graph_resolver.dart';
import 'package:closers/timeline/schedule_engine.dart';
import 'package:closers/ui/ui.dart';
import 'timeline_painters.dart';

const double _defaultPxPerHour = 76;
const int _snapMinutes = 15;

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

  // --- Состояния участников ---
  final sleepMe = SleepState(
    id: 'state-sleep-me',
    ownerId: myId,
    intensity: 0.2,
    minutesAsleep: 480,
    quality: 0.85,
  );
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
  final fatigueDrummer = FatigueState(
    id: 'state-fatigue-olya',
    ownerId: drummer.id,
    intensity: 0.75,
  );
  fatigueDrummer.parents[band.id] = 'Domain';
  band.children[fatigueDrummer.id] = fatigueDrummer.type;
  final moodGuitarist = MoodState(
    id: 'state-mood-lev',
    ownerId: guitarist.id,
    intensity: 0.6,
  );
  moodGuitarist.parents[band.id] = 'Domain';
  band.children[moodGuitarist.id] = moodGuitarist.type;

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
    sleepMe,
    moodMe,
    hungerMe,
    moodWife,
    fatigueDrummer,
    moodGuitarist,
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

class _LifeTimelineViewState extends State<LifeTimelineView> {
  double _pxPerHour = _defaultPxPerHour;
  TimelineMode _mode = TimelineMode.personalFocus;
  bool _mockSeeded = false;

  /// Нода, которую тащат.
  SchedulableRef? _dragging;
  int _dragOffsetMinutes = 0;
  int? _dragNewStartMinutes;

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

  void _seedMockGraph() {
    if (_mockSeeded) return;
    _mockSeeded = true;
    final models = buildDemoGraph(widget.repository.me.id);
    for (final m in models) {
      _mockStore[m.id] = m;
    }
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
      domainId: _mode == TimelineMode.domainOverview ? 'domain-music' : null,
      window: TimeRange(
        start: _dayStart().subtract(const Duration(hours: 4)),
        end: _dayStart().add(const Duration(hours: 28)),
      ),
    );
  }

  void _handleDragUpdate(DragUpdateDetails details) {
    if (_dragging == null) return;
    final deltaMinutes = (details.delta.dy / _pxPerHour * 60).round();
    setState(() {
      _dragOffsetMinutes += deltaMinutes;
      final tr = _dragging!.timeRange!;
      final origStartMinutes = tr.start.difference(_dayStart()).inMinutes;
      final raw = origStartMinutes + _dragOffsetMinutes;
      _dragNewStartMinutes = (raw / _snapMinutes).round() * _snapMinutes;
    });
  }

  void _handleDragEnd(DragEndDetails details) {
    final node = _dragging;
    final newStart = _dragNewStartMinutes;
    _dragging = null;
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
              : '${l.lifeTimelineTitle} · ${l.lifeTimelineModeGroup}',
          style: TextStyle(
            color: palette.textPrimary,
            fontWeight: FontWeight.w600,
            fontSize: 16,
          ),
        ),
        actions: [
          _ModeSwitch(
            palette: palette,
            mode: _mode,
            personalLabel: l.lifeTimelineModePersonal,
            groupLabel: l.lifeTimelineModeGroup,
            onPersonal: () => setState(() => _mode = TimelineMode.personalFocus),
            onGroup: () => setState(() => _mode = TimelineMode.domainOverview),
          ),
          const SizedBox(width: 8),
        ],
      ),
      body: LayoutBuilder(
        builder: (context, constraints) {
          final isWide = constraints.maxWidth >= 760;
          final timeline = _buildTimeline(resolved, plan, palette, brightness);
          if (isWide) {
            return Row(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Expanded(flex: 7, child: timeline),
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
          return timeline;
        },
      ),
    );
  }

  Widget _buildTimeline(
    ResolvedContext resolved,
    TimelinePlan plan,
    TimelinePalette palette,
    Brightness brightness,
  ) {
    final now = DateTime.now();
    final dayStart = _dayStart();
    final canvasHeight = 24 * _pxPerHour + 80;

    final gaps = plan.smartGaps.where((g) => g.isFree).toList();

    return SingleChildScrollView(
      child: Padding(
        padding: const EdgeInsets.only(top: 8, bottom: 120),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            _DayHeader(
              palette: palette,
              states: resolved.states
                  .where((s) => s.ownerId == widget.repository.me.id)
                  .toList(),
              usersById: resolved.usersById,
              onStateTap: (state) => _showStateEditor(state),
            ),
            const SizedBox(height: 8),
            SizedBox(
              height: canvasHeight,
              child: Stack(
                clipBehavior: Clip.none,
                children: [
                  // Слой 1: часовые линии + колонка времени.
                  Positioned.fill(
                    child: CustomPaint(
                      painter: HoursPainter(
                        dayStart: dayStart,
                        pxPerHour: _pxPerHour,
                        lineColor: palette.border,
                        labelColor: palette.textSecondary,
                      ),
                    ),
                  ),
                  // Слой 2: фоновая подложка энергии (от x = 64).
                  Positioned.fill(
                    child: CustomPaint(
                      painter: EnergyBackgroundPainter(
                        dayStart: dayStart,
                        pxPerHour: _pxPerHour,
                        slots: plan.slots,
                        borderColor: palette.border,
                      ),
                    ),
                  ),
                  // Слой 3: ось жизни на x = 58.
                  Positioned.fill(
                    child: CustomPaint(
                      painter: LifeAxisPainter(
                        dayStart: dayStart,
                        pxPerHour: _pxPerHour,
                        slots: plan.slots,
                      ),
                    ),
                  ),
                  // Слой 4: умные окна (плашки между карточками).
                  for (final gap in gaps)
                    if (gap.duration >= const Duration(minutes: 45))
                      _SmartGapBlock(
                        gap: gap,
                        dayStart: dayStart,
                        pxPerHour: _pxPerHour,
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
                        palette: palette,
                        usersById: resolved.usersById,
                        domainsById: resolved.domainsById,
                        geoTasks: _geoTasksFor(resolved, ref),
                        dragging: _dragging != null && identical(_dragging, ref),
                        dragShiftPx: _dragging != null && identical(_dragging, ref)
                            ? _dragShiftPx(ref)
                            : 0.0,
                        onDragStart: () {
                          setState(() {
                            _dragging = ref;
                            _dragOffsetMinutes = 0;
                            _dragNewStartMinutes = null;
                          });
                        },
                        onDragUpdate: _handleDragUpdate,
                        onDragEnd: _handleDragEnd,
                      ),
                  // Линия «сейчас» (только в пределах дня).
                  if (now.isAfter(dayStart) &&
                      now.isBefore(dayStart.add(const Duration(days: 1))))
                    Positioned(
                      left: TimelineGeometry.bgLeft,
                      right: 0,
                      top: timeToY(dayStart, now, _pxPerHour),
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
              ),
            ),
          ],
        ),
      ),
    );
  }

  double _dragShiftPx(SchedulableRef ref) {
    final tr = ref.timeRange!;
    final orig = tr.start.difference(_dayStart()).inMinutes;
    return ((_dragNewStartMinutes ?? orig) - orig) / 60.0 * _pxPerHour;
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
        return ref;
      }
    }
    return null;
  }

  List<GeoNodeRef> _geoTasksFor(ResolvedContext resolved, SchedulableRef ref) {
    final buffer = ref.prepBuffer;
    if (buffer == null || !buffer.hasRoute) return const [];
    return const GeoRouteEvaluator().geoTasksForBuffer(
      buffer,
      resolved.geoNodes.where((n) => n.model.id != ref.model.id),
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
  });

  final TimelinePalette palette;
  final List<ContextStateNode> states;
  final Map<String, User> usersById;
  final void Function(ContextStateNode) onStateTap;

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
              for (final state in states) _stateChip(state),
            ],
          ),
        ],
      ),
    );
  }

  Widget _stateChip(ContextStateNode state) {
    final user = usersById[state.ownerId];
    final color = Color(state.visualHint.argb);
    return GestureDetector(
      onTap: () => onStateTap(state),
      child: Container(
        padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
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
            Text(
              '${user == null || user.name.isEmpty ? 'Я' : user.name} · ${stateLabel(state)}',
              style: TextStyle(
                color: palette.textPrimary,
                fontSize: 12,
              ),
            ),
          ],
        ),
      ),
    );
  }
}

/// Умное окно: тихая плашка «Свободно 2ч 30м · Окно фокуса» с кнопкой
/// «+ Задача» и предложением из бэклога.
class _SmartGapBlock extends StatelessWidget {
  const _SmartGapBlock({
    required this.gap,
    required this.dayStart,
    required this.pxPerHour,
    required this.palette,
    required this.suggestedTask,
    required this.onAddTask,
  });

  final SmartGap gap;
  final DateTime dayStart;
  final double pxPerHour;
  final TimelinePalette palette;
  final SchedulableRef? suggestedTask;
  final void Function(SmartGap) onAddTask;

  @override
  Widget build(BuildContext context) {
    final top = timeToY(dayStart, gap.start, pxPerHour);
    final height = gap.duration.inMinutes / 60.0 * pxPerHour;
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
                Text(
                  '$durationLabel · ${gap.title}',
                  style: TextStyle(
                    color: palette.textPrimary,
                    fontSize: 12,
                    fontWeight: FontWeight.w600,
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
  final void Function(DragUpdateDetails) onDragUpdate;
  final void Function(DragEndDetails) onDragEnd;

  @override
  Widget build(BuildContext context) {
    final tr = node.timeRange!;
    final top = timeToY(dayStart, tr.start, pxPerHour) + dragShiftPx;
    final bottom = timeToY(dayStart, tr.end, pxPerHour) + dragShiftPx;
    final height = (bottom - top).clamp(30.0, double.infinity);
    final prep = node.prepBuffer;
    final hasPrep = prep != null && prep.duration > Duration.zero;
    final prepTop = hasPrep
        ? top - prep.duration.inMinutes / 60.0 * pxPerHour
        : top;

    final domainColor = domainColorFor(node.model, domainsById, const Color(0xFF7C5CFF));
    final accent = dragging ? const Color(0xFF64D2FF) : domainColor;

    return Positioned(
      left: TimelineGeometry.axisX - TimelineGeometry.badgeSize / 2 + 1,
      right: 0,
      top: hasPrep ? prepTop : top,
      height: (top - prepTop) + height,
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
          // Prep-буфер (пунктирная карточка над событием).
          if (hasPrep)
            Positioned(
              left: TimelineGeometry.contentLeft - TimelineGeometry.axisX,
              top: 0,
              height: (top - prepTop).clamp(30.0, double.infinity),
              child: Container(
                width: MediaQuery.of(context).size.width -
                    TimelineGeometry.contentLeft -
                    TimelineGeometry.contentRight,
                child: _PrepCard(
                  buffer: prep,
                  geoTasks: geoTasks,
                  palette: palette,
                  accent: accent,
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
              child: _EventCard(
                node: node,
                color: accent,
                palette: palette,
                usersById: usersById,
                dragging: dragging,
                showTime: height >= 44,
                onDragStart: onDragStart,
                onDragUpdate: onDragUpdate,
                onDragEnd: onDragEnd,
              ),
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
  });

  final SchedulableRef node;
  final Color color;
  final TimelinePalette palette;
  final Map<String, User> usersById;
  final bool dragging;
  final bool showTime;
  final VoidCallback onDragStart;
  final void Function(DragUpdateDetails) onDragUpdate;
  final void Function(DragEndDetails) onDragEnd;

  @override
  Widget build(BuildContext context) {
    final tr = node.timeRange!;
    final model = node.model;
    final participants = node.participantIds
        .map((id) => usersById[id])
        .whereType<User>()
        .toList();

    return GestureDetector(
      onVerticalDragStart: (_) => onDragStart(),
      onVerticalDragUpdate: onDragUpdate,
      onVerticalDragEnd: onDragEnd,
      child: Opacity(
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
              if (participants.isNotEmpty) ...[
                const SizedBox(width: 8),
                _AvatarStack(users: participants, palette: palette),
              ],
            ],
          ),
        ),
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
  const _Avatar({required this.user, required this.palette});

  final User user;
  final TimelinePalette palette;

  @override
  Widget build(BuildContext context) {
    final initial = user.name.isEmpty ? '?' : user.name[0].toUpperCase();
    final color = domainColor(user.id);
    return Container(
      width: 22,
      height: 22,
      decoration: BoxDecoration(
        shape: BoxShape.circle,
        color: color.withValues(alpha: 0.25),
        border: Border.all(color: palette.card, width: 1.5),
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
  });

  final TimeBuffer buffer;
  final List<GeoNodeRef> geoTasks;
  final TimelinePalette palette;
  final Color accent;

  @override
  Widget build(BuildContext context) {
    final minutes = buffer.duration.inMinutes;
    final label = buffer.routeLabel.isEmpty ? 'Подготовка' : buffer.routeLabel;

    return Container(
      margin: const EdgeInsets.only(left: 12, right: 4, bottom: 2),
      padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 6),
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
                  onTap: () {},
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

String _hm(DateTime t) =>
    '${t.hour.toString().padLeft(2, '0')}:${t.minute.toString().padLeft(2, '0')}';
