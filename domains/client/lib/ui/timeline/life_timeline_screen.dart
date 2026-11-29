/// Экран интерактивного таймлайна Life & Energy: канва с 4 слоями
/// (градиент энергии, smart-gaps, prep-буферы, карточки событий),
/// drag&drop событий со snap 15 минут и быстрой сменой состояний.
library;

import 'package:flutter/material.dart';

import 'package:closers/repository/models/models.dart';
import 'package:closers/repository/repository.dart';
import 'package:closers/timeline/context_evaluators.dart';
import 'package:closers/timeline/graph_resolver.dart';
import 'package:closers/timeline/schedule_engine.dart';
import 'package:closers/ui/ui.dart';
import 'timeline_painters.dart';

const double _minPxPerHour = 45;
const double _maxPxPerHour = 160;
const double _defaultPxPerHour = 72;
const int _snapMinutes = 15;

  /// Мок-граф «Семья» + «Группа» для демо (пока нет UI редактирования событий).
  List<Model> buildMockGraph(String myId) {
    final me = User(id: myId, name: 'Я');
    final partner = User(id: 'user-partner', name: 'Маша');
    final colleague = User(id: 'user-colleague', name: 'Костя');

    final family = Domain(
      id: 'domain-family',
      originatorId: myId,
      title: 'Семья',
      participantsIds: [myId, 'user-partner'],
    );
    final team = Domain(
      id: 'domain-team',
      originatorId: myId,
      title: 'Группа',
      participantsIds: [myId, 'user-colleague'],
    );
    me.children[family.id] = family.id;
    me.children[team.id] = team.id;

    DateTime today(int hour, [int minute = 0]) {
      final now = DateTime.now();
      return DateTime(now.year, now.month, now.day, hour, minute);
    }

    final gym = DomainEvent(
      id: 'event-gym',
      title: 'Спортзал',
      originatorId: myId,
      timeRange: TimeRange(start: today(8), end: today(9, 30)),
      prepBuffer: TimeBuffer(
        duration: const Duration(minutes: 30),
        startGeo: const GeoPoint(lat: 55.7558, lng: 37.6173),
        endGeo: const GeoPoint(lat: 55.7522, lng: 37.6156),
        routeLabel: 'Дорога в зал',
      ),
      recoveryDuration: const Duration(minutes: 20),
    );
    final standup = DomainEvent(
      id: 'event-standup',
      title: 'Стендап группы',
      originatorId: myId,
      timeRange: TimeRange(start: today(11), end: today(11, 30)),
      participantIds: ['user-colleague'],
    );
    final familyDinner = DomainEvent(
      id: 'event-dinner',
      title: 'Семейный ужин',
      originatorId: myId,
      timeRange: TimeRange(start: today(19), end: today(20, 30)),
      participantIds: ['user-partner'],
    );

    final breadTask = Task(
      id: 'task-bread',
      title: 'Купить хлеб по дороге',
      originatorId: myId,
    )
      ..geoPoint = const GeoPoint(lat: 55.751, lng: 37.614)
      ..geoRadiusMeters = 400;

    final states = <Model>[
      SleepState(
        id: 'state-sleep',
        ownerId: myId,
        intensity: 0.2,
        minutesAsleep: 480,
        quality: 0.85,
      ),
      FatigueState(
          id: 'state-fatigue', ownerId: 'user-colleague', intensity: 0.75),
      MoodState(
          id: 'state-mood-partner', ownerId: 'user-partner', intensity: 0.85),
      MoodState(id: 'state-mood-me', ownerId: myId, intensity: 0.7),
      HungerState(
        id: 'state-hunger',
        ownerId: myId,
        intensity: 0.4,
        lastMealAt: today(8, 30),
      ),
    ];

    me.children[gym.id] = gym.id;
    me.children[standup.id] = standup.id;
    me.children[familyDinner.id] = familyDinner.id;
    me.children[breadTask.id] = breadTask.id;
    for (final s in states) {
      me.children[s.id] = s.id;
    }

    return [
      me,
      partner,
      colleague,
      family,
      team,
      gym,
      standup,
      familyDinner,
      breadTask,
      ...states,
    ];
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

  /// Нода, которую тащат: смещение в минутах относительно её старта.
  SchedulableRef? _dragging;
  int _dragOffsetMinutes = 0;
  int? _dragNewStartMinutes;

  // Мок-хранилище нод: id -> модель. В проде источником будет Repository.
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
    final models = buildMockGraph(widget.repository.me.id);
    for (final m in models) {
      _mockStore[m.id] = m;
    }
  }

  TimelinePlan _computePlan() {
    _seedMockGraph();
    final meId = widget.repository.me.id;
    final context = _resolver.resolve(
      mode: _mode,
      focusUserId: meId,
      domainId: _mode == TimelineMode.domainOverview ? 'domain-team' : null,
      window: TimeRange(
        start: _dayStart().add(const Duration(hours: 4)),
        end: _dayStart().add(const Duration(hours: 20)),
      ),
    );
    return _engine.evaluateDay(
      day: _dayStart(),
      activeNodes: context.schedulables,
      states: context.states,
      geoNodes: context.geoNodes,
      focusUserId: meId,
    );
  }

  DateTime _dayStart() {
    final now = DateTime.now();
    return DateTime(now.year, now.month, now.day);
  }

  void _handleDragUpdate(DragUpdateDetails details) {
    if (_dragging == null) return;
    final deltaMinutes = (details.delta.dy / _pxPerHour * 60).round();
    setState(() {
      _dragOffsetMinutes += deltaMinutes;
      // Snap к [_snapMinutes].
      final tr = _dragging!.timeRange!;
      final origStartMinutes =
          tr.start.difference(_dayStart()).inMinutes;
      final raw = origStartMinutes + _dragOffsetMinutes;
      _dragNewStartMinutes =
          (raw / _snapMinutes).round() * _snapMinutes;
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
    final newStartDateTime =
        _dayStart().add(Duration(minutes: newStart));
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

  void _toggleMode() {
    setState(() {
      _mode = _mode == TimelineMode.personalFocus
          ? TimelineMode.domainOverview
          : TimelineMode.personalFocus;
    });
  }

  @override
  Widget build(BuildContext context) {
    final plan = _computePlan();
    final meId = widget.repository.me.id;
    final resolved = _resolver.resolve(
      mode: _mode,
      focusUserId: meId,
      domainId: _mode == TimelineMode.domainOverview ? 'domain-team' : null,
    );
    final l = AppLocalizations.of(context);
    final colorScheme = Theme.of(context).colorScheme;

    return Scaffold(
      appBar: AppBar(
        title: Text(_mode == TimelineMode.personalFocus
            ? l.lifeTimelineTitle
            : '${l.lifeTimelineTitle}: Группа'),
        actions: [
          IconButton(
            onPressed: _toggleMode,
            icon: Icon(_mode == TimelineMode.personalFocus
                ? Icons.person
                : Icons.group),
            tooltip: 'Режим: я / группа',
          ),
        ],
      ),
      body: LayoutBuilder(
        builder: (context, constraints) {
          final isWide = constraints.maxWidth >= 760;
          final timeline = _buildTimeline(plan, resolved, colorScheme);
          if (isWide) {
            return Row(
              children: [
                Expanded(flex: 5, child: timeline),
                Container(width: 1, color: colorScheme.outlineVariant),
                Expanded(
                  flex: 3,
                  child: _SidePanel(plan: plan, states: resolved.states),
                ),
              ],
            );
          }
          return Column(
            children: [
              Expanded(child: timeline),
              _QuickStateSwitcher(ownerId: meId),
            ],
          );
        },
      ),
    );
  }

  Widget _buildTimeline(
    TimelinePlan plan,
    ResolvedContext resolved,
    ColorScheme colorScheme,
  ) {
    final now = DateTime.now();
    final dayStart = _dayStart();
    final canvasHeight = 24 * _pxPerHour;

    return GestureDetector(
      onVerticalDragUpdate: (details) {
        setState(() {
          _pxPerHour = (_pxPerHour - details.delta.dy * 0.15)
              .clamp(_minPxPerHour, _maxPxPerHour);
        });
      },
      child: SingleChildScrollView(
        child: SizedBox(
          height: canvasHeight,
          child: Stack(
            children: [
              // Слой 1: градиент энергии.
              Positioned.fill(
                child: CustomPaint(
                  painter: EnergyGradientPainter(
                    dayStart: dayStart,
                    pxPerHour: _pxPerHour,
                    slots: plan.slots,
                    colorScheme: colorScheme,
                  ),
                ),
              ),
              // Слой 2: smart gaps.
              Positioned.fill(
                child: CustomPaint(
                  painter: SmartGapPainter(
                    dayStart: dayStart,
                    pxPerHour: _pxPerHour,
                    gaps: plan.freeGaps(),
                    colorScheme: colorScheme,
                  ),
                ),
              ),
              // Слой 3: prep-буферы.
              Positioned.fill(
                child: CustomPaint(
                  painter: PrepBufferPainter(
                    dayStart: dayStart,
                    pxPerHour: _pxPerHour,
                    nodes: _resolver
                        .resolve(
                          mode: _mode,
                          focusUserId: widget.repository.me.id,
                        )
                        .schedulables,
                    colorScheme: colorScheme,
                  ),
                ),
              ),
              // Часовые линии и подписи.
              Positioned.fill(
                child: CustomPaint(
                  painter: _HourLinesPainter(
                    dayStart: dayStart,
                    pxPerHour: _pxPerHour,
                    colorScheme: colorScheme,
                  ),
                ),
              ),
              // Слой 4: нити настроений.
              Positioned.fill(
                child: CustomPaint(
                  painter: MoodThreadsPainter(
                    dayStart: dayStart,
                    pxPerHour: _pxPerHour,
                    states: resolved.states,
                    colorScheme: colorScheme,
                  ),
                ),
              ),
              // Слой 5: карточки событий.
              ..._buildCards(plan, dayStart, colorScheme),
              // Линия «сейчас».
              Positioned(
                left: 0,
                right: 0,
                top: timeToY(dayStart, now, _pxPerHour),
                child: Container(height: 1.5, color: colorScheme.error),
              ),
            ],
          ),
        ),
      ),
    );
  }

  List<Widget> _buildCards(
    TimelinePlan plan,
    DateTime dayStart,
    ColorScheme colorScheme,
  ) {
    final nodes = _resolver
        .resolve(mode: _mode, focusUserId: widget.repository.me.id)
        .schedulables;
    final cards = <Widget>[];
    for (final node in nodes) {
      final tr = node.timeRange;
      if (tr == null) continue;
      final top = timeToY(dayStart, tr.start, _pxPerHour);
      final bottom = timeToY(dayStart, tr.end, _pxPerHour);
      final height = (bottom - top).clamp(28.0, double.infinity);
      final isDragging = _dragging != null && identical(_dragging, node);
      final shiftMinutes = isDragging ? (_dragNewStartMinutes! -
          tr.start.difference(dayStart).inMinutes) : 0;

      cards.add(
        Positioned(
          left: 12,
          right: isDragging ? 60 : 12,
          top: top + shiftMinutes / 60.0 * _pxPerHour,
          height: height,
          child: GestureDetector(
            onVerticalDragUpdate: _handleDragUpdate,
            onVerticalDragEnd: _handleDragEnd,
            onVerticalDragStart: (_) {
              setState(() {
                _dragging = node;
                _dragOffsetMinutes = 0;
                _dragNewStartMinutes = null;
              });
            },
            child: _EventCard(
              node: node,
              colorScheme: colorScheme,
              dragging: isDragging,
            ),
          ),
        ),
      );
    }
    return cards;
  }
}

/// Карточка события/задачи на канве.
class _EventCard extends StatelessWidget {
  const _EventCard({
    required this.node,
    required this.colorScheme,
    this.dragging = false,
  });

  final SchedulableRef node;
  final ColorScheme colorScheme;
  final bool dragging;

  @override
  Widget build(BuildContext context) {
    final tr = node.timeRange!;
    final timeFormat =
        '${tr.start.hour.toString().padLeft(2, '0')}:${tr.start.minute.toString().padLeft(2, '0')}'
        '–${tr.end.hour.toString().padLeft(2, '0')}:${tr.end.minute.toString().padLeft(2, '0')}';
    return Opacity(
      opacity: dragging ? 0.75 : 1,
      child: Card(
        elevation: dragging ? 6 : 1,
        margin: const EdgeInsets.symmetric(horizontal: 8, vertical: 2),
        color: colorScheme.surfaceContainerHighest,
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 10),
          child: Row(
            children: [
              Container(
                width: 3,
                margin: const EdgeInsets.symmetric(vertical: 8),
                decoration: BoxDecoration(
                  color: colorScheme.primary,
                  borderRadius: BorderRadius.circular(2),
                ),
              ),
              const SizedBox(width: 8),
              Expanded(
                child: Column(
                  mainAxisAlignment: MainAxisAlignment.center,
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      node.model.title,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: Theme.of(context).textTheme.bodyMedium,
                    ),
                    if (height(context) > 40)
                      Text(
                        timeFormat,
                        style: Theme.of(context).textTheme.bodySmall?.copyWith(
                              color:
                                  Theme.of(context).colorScheme.outline,
                            ),
                      ),
                  ],
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }

  // Высота карточки в px (для условия отображения времени).
  double height(BuildContext context) {
    final tr = node.timeRange!;
    final hourPx = 72;
    return (tr.end.difference(tr.start).inMinutes / 60.0 * hourPx)
        .clamp(28.0, double.infinity);
  }
}

/// Быстрая смена состояний (усталость/настроение/голод) - полоса внизу.
class _QuickStateSwitcher extends StatefulWidget {
  const _QuickStateSwitcher({required this.ownerId});

  final String ownerId;

  @override
  State<_QuickStateSwitcher> createState() => _QuickStateSwitcherState();
}

class _QuickStateSwitcherState extends State<_QuickStateSwitcher> {
  double _fatigue = 0.3;
  double _mood = 0.7;

  @override
  Widget build(BuildContext context) {
    final colorScheme = Theme.of(context).colorScheme;
    return SafeArea(
      top: false,
      child: Container(
        padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 8),
        decoration: BoxDecoration(
          color: colorScheme.surfaceContainerHighest,
          borderRadius: const BorderRadius.vertical(top: Radius.circular(16)),
        ),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Row(
              children: [
                const Icon(Icons.battery_alert, size: 18),
                Expanded(
                  child: Slider(
                    value: _fatigue,
                    onChanged: (v) => setState(() => _fatigue = v),
                  ),
                ),
                Text('${(_fatigue * 100).round()}%'),
              ],
            ),
            Row(
              children: [
                const Icon(Icons.emoji_emotions, size: 18),
                Expanded(
                  child: Slider(
                    value: _mood,
                    onChanged: (v) => setState(() => _mood = v),
                  ),
                ),
                Text('${(_mood * 100).round()}%'),
              ],
            ),
          ],
        ),
        // todo: запись состояний через Repository (ContextStateNode);
        // сейчас слайдеры меняют локальные значения для демо.
      ),
    );
  }
}

/// Правая панель: подсказки движка (теги) и список участников с состояниями.
class _SidePanel extends StatelessWidget {
  const _SidePanel({required this.plan, required this.states});

  final TimelinePlan plan;
  final List<ContextStateNode> states;

  @override
  Widget build(BuildContext context) {
    final colorScheme = Theme.of(context).colorScheme;
    final tagCounts = plan.tagCounts;
    return ListView(
      padding: const EdgeInsets.all(12),
      children: [
        Text('Подсказки контекста', style: Theme.of(context).textTheme.titleSmall),
        const SizedBox(height: 4),
        if (tagCounts.isEmpty)
          Text('Движок не нашёл подсказок', style: Theme.of(context).textTheme.bodySmall),
        for (final entry in tagCounts.entries)
          Card(
            margin: const EdgeInsets.symmetric(vertical: 4),
            color: colorScheme.surfaceContainerHighest,
            child: Padding(
              padding: const EdgeInsets.all(10),
              child: Row(
                children: [
                  Icon(Icons.lightbulb, size: 16, color: colorScheme.primary),
                  const SizedBox(width: 8),
                  Expanded(child: Text(entry.key)),
                  Text('×${entry.value}',
                      style: Theme.of(context).textTheme.bodySmall),
                ],
              ),
            ),
          ),
        const SizedBox(height: 12),
        Text('Участники', style: Theme.of(context).textTheme.titleSmall),
        const SizedBox(height: 4),
        for (final state in states)
          Card(
            margin: const EdgeInsets.symmetric(vertical: 4),
            color: colorScheme.surfaceContainerHighest,
            child: Padding(
              padding: const EdgeInsets.all(10),
              child: Row(
                children: [
                  Container(
                    width: 10,
                    height: 10,
                    decoration: BoxDecoration(
                      color: Color(state.visualHint.argb),
                      shape: BoxShape.circle,
                    ),
                  ),
                  const SizedBox(width: 8),
                  Expanded(child: Text(state.runtimeType.toString())),
                  Text('${(state.intensity * 100).round()}%'),
                ],
              ),
            ),
          ),
      ],
    );
  }
}

/// Часовые линии и подписи 00..23.
class _HourLinesPainter extends CustomPainter {
  _HourLinesPainter({
    required this.dayStart,
    required this.pxPerHour,
    required this.colorScheme,
  });

  final DateTime dayStart;
  final double pxPerHour;
  final ColorScheme colorScheme;

  @override
  void paint(Canvas canvas, Size size) {
    final linePaint = Paint()
      ..color = colorScheme.outlineVariant.withOpacity(0.4)
      ..strokeWidth = 1;
    final textPainter = TextPainter(
      textDirection: TextDirection.ltr,
    );

    for (var hour = 0; hour < 24; hour++) {
      final y = hour * pxPerHour;
      canvas.drawLine(Offset(48, y), Offset(size.width, y), linePaint);
      textPainter.text = TextSpan(
        text: hour.toString().padLeft(2, '0'),
        style: TextStyle(
          fontSize: 11,
          color: colorScheme.outline,
        ),
      );
      textPainter.layout();
      textPainter.paint(canvas, Offset(12, y - 6));
    }
  }

  @override
  bool shouldRepaint(_HourLinesPainter oldDelegate) =>
      pxPerHour != oldDelegate.pxPerHour ||
      dayStart != oldDelegate.dayStart;
}
