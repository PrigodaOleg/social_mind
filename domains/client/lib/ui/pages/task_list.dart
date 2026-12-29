import 'dart:async' as async;

import 'package:flutter/foundation.dart' show ValueListenable;
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart' show RenderAbstractViewport;
import 'package:flutter/scheduler.dart' show Ticker;
import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:intl/date_symbol_data_local.dart';
import 'package:intl/intl.dart';
import 'package:kinnee/state/task_list/task_list.dart';
import 'package:kinnee/repository/repository.dart';
import 'package:kinnee/ui/widgets/task_details_sheet.dart';
import 'package:kinnee/ui/widgets/sync_pending_watcher.dart';
import 'package:kinnee/ui/widgets/task_list_tile.dart';
import 'package:kinnee/ui/theme/app_theme.dart';
import '../keys.dart';
import '../l10n/app_localizations.dart';

class TaskListPage extends StatelessWidget {
  static const routeName = '/tasklist';

  const TaskListPage(this.repository, {super.key, this.id, this.highlightTaskId});
  final Repository repository;
  final String? id;

  /// id задачи, чей тайл подсвечивается после открытия (тап по уведомлению,
  /// шаг 36): делегат передаёт его из query-параметра маршрута (см.
  /// highlightTaskIdQueryParam в notification_navigation.dart). null/пусто -
  /// без подсветки.
  final String? highlightTaskId;

  @override
  Widget build(BuildContext context) {
    return BlocProvider(
      create: (_) => TaskListBloc(repository: repository, parentId: id ?? '')
        ..add(const TaskListStateInitRequested()),
      child: TaskListView(highlightTaskId: highlightTaskId),
    );
  }
}

class TaskListView extends StatefulWidget {
  const TaskListView({super.key, this.highlightTaskId});

  final String? highlightTaskId;

  @override
  State<TaskListView> createState() => _TaskListViewState();
}

class _TaskListViewState extends State<TaskListView>
    with SingleTickerProviderStateMixin, WidgetsBindingObserver {
  /// Ключ тайла подсвечиваемой задачи: по нему Scrollable.ensureVisible
  /// прокручивает список после того, как задача приехала в state.
  final GlobalKey _highlightKey = GlobalKey();

  final ScrollController _scrollController = ScrollController();

  /// Прокрутка к подсвеченному тайлу выполняется один раз: guard от повторов
  /// на каждой эмиссии bloc'а.
  bool _scrolledToHighlight = false;

  /// Полное время пульса - только на переднем плане: окно считается по
  /// кадрам тикера (кадры не выпускаются, пока приложение скрыто), а не по
  /// настенным часам. Иначе пульс сгорает невидимым: iOS при тапе по
  /// уведомлению строит страницу ещё во время системного перехода на
  /// передний план, плюс переход маршрута и дотяжка списка (user-scenario
  /// #190: на iPhone подсветки не было видно, на Android успевала).
  static const _highlightTotal = Duration(milliseconds: 2500);

  /// Период пульса «туда-обратно» (600 мс в каждую сторону).
  static const _pulsePeriod = Duration(milliseconds: 1200);

  /// Фаза пульса 0..1; null - подсветка не идёт (ещё не началась или снята).
  final ValueNotifier<double?> _highlightPhase = ValueNotifier(null);

  /// Тайл подсвечиваемой задачи стоит на своём месте (дотяжка выполнена или
  /// не нужна) - пульс можно начинать; ждёт переднего плана, если приложение
  /// ещё скрыто.
  bool _highlightArmed = false;

  /// Накопленное время пульса на переднем плане.
  Duration _highlightSeen = Duration.zero;
  Duration _lastHighlightTick = Duration.zero;

  /// Создаётся лениво: страница без подсветки тикера не держит.
  Ticker? _highlightTicker;

  Ticker get _ticker => _highlightTicker ??= createTicker(_onHighlightTick);

  String get _highlightId => widget.highlightTaskId ?? '';

  /// Диагностика тестов: накопленное время пульса и состояние тикера.
  @visibleForTesting
  Map<String, Object> get debugHighlight => {
        'armed': _highlightArmed,
        'seenMs': _highlightSeen.inMilliseconds,
        'ticker': _highlightTicker?.isActive ?? false,
        'phase': _highlightPhase.value?.toStringAsFixed(2) ?? 'null',
        'foreground': _foreground,
        'scrolled': _scrolledToHighlight,
      };

  /// Приложение на переднем плане и видно. lifecycleState null - состояние
  /// ещё не сообщалось (виртуальное окружение тестов): считается передним
  /// планом, чтобы пульс вёл себя как прежде.
  bool get _foreground =>
      WidgetsBinding.instance.lifecycleState == null ||
      WidgetsBinding.instance.lifecycleState == AppLifecycleState.resumed;

  @override
  void initState() {
    super.initState();
    if (_highlightId.isNotEmpty) {
      WidgetsBinding.instance.addObserver(this);
    }
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    _highlightTicker?.dispose();
    _highlightPhase.dispose();
    _scrollController.dispose();
    super.dispose();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    // Уход с переднего плана останавливает отсчёт, возврат - продолжает с
    // накопленного: пульс горит свои 2,5 с именно на глазах у пользователя.
    if (!_highlightArmed || _highlightSeen >= _highlightTotal) return;
    if (_foreground) {
      if (!_ticker.isActive) _startHighlight();
    } else if (_ticker.isActive) {
      _ticker.stop();
    }
  }

  /// Подсветка тайла задачи из тапа по уведомлению: задача могла ещё не
  /// доехать до устройства (список открывается раньше синка) - прокрутка
  /// откладывается до её появления в state.
  void _scheduleScrollToHighlight(TaskListState state) {
    if (_highlightId.isEmpty || _scrolledToHighlight) return;
    final index = state.orderedTasks.indexWhere((task) => task.id == _highlightId);
    if (index < 0) return;
    _scrolledToHighlight = true;
    WidgetsBinding.instance.addPostFrameCallback((_) => _scrollToHighlight(index));
  }

  /// Тайл [target] целиком в окне списка (по вертикали): дотяжка не нужна,
  /// пульс начинается сразу - без лишних 300 мс анимации прокрутки.
  static bool _tileFullyVisible(BuildContext target) {
    final box = target.findRenderObject();
    if (box is! RenderBox || !box.hasSize) return false;
    final viewportObject = RenderAbstractViewport.of(box);
    // RenderAbstractViewport - интерфейс; вьюпорт списка - RenderBox
    // (иначе видимость по геометрии не проверить).
    if (viewportObject is! RenderBox) return false;
    final viewport = viewportObject as RenderBox;
    if (!viewport.hasSize) return false;
    final tileTop = box.localToGlobal(Offset.zero).dy;
    final tileBottom = tileTop + box.size.height;
    final viewportTop = viewport.localToGlobal(Offset.zero).dy;
    // Нижняя зона занята FAB «добавить задачу» (отступ списка снизу 88):
    // тайл за ней считаем невидимым - дотяжка выведет его из-под кнопки.
    final viewportBottom = viewportTop + viewport.size.height - 96;
    // Допуск в пару пикселей - сглаживание краёв (антиалиасинг рамки).
    return tileTop >= viewportTop - 2 && tileBottom <= viewportBottom + 2;
  }

  void _scrollToHighlight(int index) {
    if (!mounted) return;
    var jumped = false;
    if (_highlightKey.currentContext == null &&
        _scrollController.hasClients &&
        index > 0) {
      // Тайл ниже окна сборки ListView.builder (не построен - контекста нет):
      // грубый прыжок к оценённому смещению строит его, точную дотяжку делает
      // ensureVisible после прыжка. Тайл ~48px + 4px отступ - оценка с запасом.
      const estimatedExtent = 52.0;
      _scrollController.jumpTo(
        (index * estimatedExtent)
            .clamp(0.0, _scrollController.position.maxScrollExtent),
      );
      jumped = true;
    }
    WidgetsBinding.instance.addPostFrameCallback((_) async {
      final target = _highlightKey.currentContext;
      if (!mounted) return;
      if (target == null) {
        // Оценка высоты тайла занижена - после прыжка тайл всё ещё за
        // окном сборки. Снимаем guard: itemBuilder перезапустит постановку,
        // когда тайл построится (прыжок мог уйти недостаточно далеко).
        _scrolledToHighlight = false;
        return;
      }
      // Тайл был виден сразу (без прыжка) - подсветка без дотяжки; иначе -
      // явная дотяжка (после прыжка тайл стоит у верхнего края).
      if (!jumped && _tileFullyVisible(target)) {
        _armHighlight();
        return;
      }
      await Scrollable.ensureVisible(
        target,
        alignment: 0.3,
        duration: const Duration(milliseconds: 300),
        curve: Curves.easeOut,
      );
      _armHighlight();
    });
  }

  /// Тайл на месте: пульс начинается на переднем плане (или с возврата на
  /// него - didChangeAppLifecycleState), не раньше.
  void _armHighlight() {
    if (!mounted || _highlightArmed) return;
    _highlightArmed = true;
    if (_foreground) _startHighlight();
  }

  void _startHighlight() {
    _lastHighlightTick = Duration.zero;
    _ticker.start();
  }

  void _onHighlightTick(Duration elapsed) {
    // Отсчёт ведётся кадрами: за время, пока приложение скрыто, кадров нет.
    _highlightSeen += elapsed - _lastHighlightTick;
    _lastHighlightTick = elapsed;
    if (_highlightSeen >= _highlightTotal) {
      _ticker.stop();
      _highlightPhase.value = null;
      return;
    }
    final cycle = (_highlightSeen.inMicroseconds % _pulsePeriod.inMicroseconds) /
        _pulsePeriod.inMicroseconds;
    // Треугольная волна 0 → 1 → 0 (как repeat(reverse: true) у контроллера).
    _highlightPhase.value = cycle <= 0.5 ? cycle * 2 : (1 - cycle) * 2;
  }

  @override
  Widget build(BuildContext context) {
    final l = AppLocalizations.of(context);
    final palette = TimelinePalette.of(Theme.of(context).brightness);
    final bloc = context.read<TaskListBloc>();
    // Метки «не подтверждено» по событиям очереди синка - без опросов
    // (docs/ai/11-ui-background-work.md).
    return SyncPendingWatcher(
      repository: bloc.repository,
      builder: (context, pendingIds) =>
          BlocBuilder<TaskListBloc, TaskListState>(
        builder: (context, state) {
        final list = state.list;
        final tasks = state.orderedTasks;
        _scheduleScrollToHighlight(state);
        // Честное пустое состояние (шаг 36): тап по уведомлению ведёт в
        // список, которого на устройстве ещё нет (или подсвечиваемая задача
        // не доехала) - страница ждёт синк, а не выглядит пустой ошибкой.
        final showSyncHint = list == null ||
            (_highlightId.isNotEmpty && !state.tasks.containsKey(_highlightId));
        return Scaffold(
          appBar: AppBar(
            title: Text(list != null && list.title.isNotEmpty
                ? list.title
                : l.taskListPageName),
            actions: [
              PopupMenuButton<TaskListViewMode>(
                tooltip: l.changeTaskListViewMode,
                initialValue: list?.viewMode,
                onSelected: (mode) => bloc.add(TaskListViewModeChanged(mode)),
                itemBuilder: (_) => [
                  PopupMenuItem(
                      value: TaskListViewMode.creation,
                      child: Text(l.taskListViewAll)),
                  PopupMenuItem(
                      value: TaskListViewMode.activeOnly,
                      child: Text(l.taskListViewActiveOnly)),
                  PopupMenuItem(
                      value: TaskListViewMode.activeFirst,
                      child: Text(l.taskListViewActiveFirst)),
                  PopupMenuItem(
                      value: TaskListViewMode.dueTime,
                      child: Text(l.taskListViewDueTime)),
                ],
              ),
              IconButton(
                tooltip: l.editTaskListSettings,
                icon: const Icon(Icons.settings_outlined),
                onPressed:
                    list == null ? null : () => _editSettings(context, list),
              ),
            ],
          ),
          body: tasks.isEmpty && showSyncHint
              ? _SyncPendingHint(text: l.taskListSyncPendingHint)
              : ListView.builder(
                  controller: _scrollController,
                  padding: EdgeInsets.fromLTRB(
                      16, 12, 16, 88 + MediaQuery.of(context).padding.bottom),
                  itemCount: tasks.length,
                  itemBuilder: (_, index) {
                    final task = tasks[index];
                    Widget tile = Material(
                      color: palette.card,
                      // Клип обязателен: внутренний Container/colorField тайла
                      // квадратный и без клипа вылезает за скруглённые углы
                      // (белые уголки на скруглениях).
                      clipBehavior: Clip.antiAlias,
                      shape: RoundedRectangleBorder(
                        borderRadius: BorderRadius.circular(14),
                        side: BorderSide(color: palette.border),
                      ),
                      child: TaskListTile(
                        title: task.title,
                        value: task.isCompleted,
                        executorName: _executorLabel(bloc, l, task),
                        dueAt: task.dueAt,
                        dueLabel: task.dueAt == null
                            ? null
                            : taskDueLabel(task.dueAt!, l.localeName),
                        backgroundColor: palette.card,
                        pending: pendingIds.contains(task.id),
                        pendingTooltip: l.taskNotConfirmedTooltip,
                        onValueChanged: (value) =>
                            bloc.add(TaskCompletionRequested(
                                task: task, isComplited: value)),
                        onTitleSubmitted: (value) => bloc.add(
                            TaskSubmitionRequested(task: task, submittedText: value)),
                        // «Назначить» - явная точка входа с тайла (P1-8):
                        // та же шторка деталей с пикером исполнителя, что
                        // открывается иконкой деталей.
                        onAssign: () => _openTaskDetails(context, bloc, task),
                        assignTooltip: l.taskDetailsAssign,
                        onDetails: () => _openTaskDetails(context, bloc, task),
                        detailsTooltip: l.taskListOpenDetails,
                        detailsKey: UiKeys.taskDetailsButton,
                      ),
                    );
                    // Пульс-подсветка тайла задачи из тапа по уведомлению
                    // (шаг 36): время пульса ведёт страница (_highlightPhase).
                    if (task.id == _highlightId) {
                      // Тайл построился позже прыжка (оценка высоты занижена
                      // или пользователь доскроллил сам): поставить на место
                      // и вооружить пульс - guard в _scheduleScrollToHighlight
                      // уже снят, если прошлая попытка не нашла тайл.
                      if (!_highlightArmed) _scheduleScrollToHighlight(state);
                      tile = _HighlightBox(
                        key: _highlightKey,
                        phase: _highlightPhase,
                        child: tile,
                      );
                    }
                    return Padding(
                      padding: const EdgeInsets.only(bottom: 4),
                      child: Dismissible(
                        key: ValueKey(task.id),
                        onDismissed: (_) => bloc.add(TaskDeleteRequested(task)),
                        background: Container(
                          decoration: BoxDecoration(
                            color: TimelinePalette.error,
                            borderRadius: BorderRadius.circular(14),
                          ),
                          alignment: Alignment.centerLeft,
                          padding: const EdgeInsets.only(left: 16),
                          child:
                              const Icon(Icons.delete_outline, color: Colors.white),
                        ),
                        child: tile,
                      ),
                    );
                  },
                ),
          floatingActionButton: FloatingActionButton(
            key: UiKeys.taskListAddTaskFab,
            tooltip: l.addTaskHint,
            onPressed: () => bloc.add(const TaskAddRequested()),
            child: const Icon(Icons.add_task),
          ),
        );
        },
      ),
    );
  }

  /// Подпись исполнителя на тайле (P1-1): своё имя — «Вы» (ARB), чужое —
  /// из карточки профиля участника домена; пока профиль не приехал —
  /// плейсхолдер «Исполнитель» (taskDetailsExecutor). Пустая строка —
  /// исполнитель не назначен.
  String _executorLabel(TaskListBloc bloc, AppLocalizations l, Task task) {
    final executorId = task.executorId;
    if (executorId.isEmpty) return '';
    if (executorId == bloc.selfUserId) return l.taskTileYou;
    final name = bloc.userName(executorId);
    return name.isNotEmpty ? name : l.taskDetailsExecutor;
  }

  /// Шторка деталей задачи: исполнитель (участники домена списка), дедлайн,
  /// время. Сохранение — TaskDetailsSaved в bloc (local-first).
  void _openTaskDetails(
      BuildContext context, TaskListBloc bloc, Task task) {
    final repo = bloc.repository;
    final me = repo.me;
    final list = bloc.state.list;
    // Домен списка: родители списка -> первый Domain (личный список лежит
    // под пользователем - домена нет, кандидат в исполнители один).
    // Фильтруем по типу связи: getModel<Domain> на User-ид бросил бы каст.
    Domain? domain;
    if (list != null) {
      for (final entry in list.parents.entries) {
        if (entry.value != 'Domain') continue;
        final d = repo.getModel<Domain>(entry.key);
        if (d != null) {
          domain = d;
          break;
        }
      }
    }
    final candidates = <User>[
      me,
      if (domain != null)
        for (final pid in domain.participantsIds)
          if (pid != me.id)
            // Подписка через bloc: без subscriberId getModel молча не
            // подписывается - чужая User-модель не скачается никогда.
            if (bloc.subscribeUser(pid) case final User u) u,
    ];
    showTaskDetailsSheet(
      context: context,
      task: task,
      meId: me.id,
      candidates: candidates,
      onSave: (result) => bloc.add(TaskDetailsSaved(
        task: task,
        executorId: result.executorId,
        dueAt: result.dueAt,
        timeRange: result.timeRange,
      )),
    );
  }

  Future<void> _editSettings(BuildContext context, TaskList list) async {
    final bloc = context.read<TaskListBloc>();
    // Контроллер принадлежит виджету диалога, а не вызывающему коду:
    // dispose после await showDialog срабатывает, пока exit-переход ещё
    // строит TextField с этим контроллером, что приводит к ассерту
    // фреймворка '_dependents.isEmpty'. State.dispose() вызывается только
    // после полного удаления маршрута.
    final result = await showDialog<String>(
      context: context,
      builder: (dialogContext) =>
          _EditSettingsDialog(initialTitle: list.title),
    );
    if (result == null || result.isEmpty) return;
    bloc.add(TaskListTitleChanged(result));
  }
}

/// Компактная метка дедлайна на тайле (P1-6): «5 фев»; если время задано
/// (не полночь) — «5 фев · 14:00». Формат времени совпадает с шторкой
/// деталей (HH:mm, табличные цифры задаёт тайл).
/// initializeDateFormatting — как в week_strip.dart: список задач можно
/// открыть до таймлайна, данные локали intl никто другой мог не грузить.
String taskDueLabel(DateTime due, String locale) {
  initializeDateFormatting(locale);
  final date = DateFormat('d MMM', locale).format(due);
  if (due.hour == 0 && due.minute == 0) return date;
  return '$date · ${DateFormat('HH:mm').format(due)}';
}

class _EditSettingsDialog extends StatefulWidget {
  const _EditSettingsDialog({required this.initialTitle});
  final String initialTitle;

  @override
  State<_EditSettingsDialog> createState() => _EditSettingsDialogState();
}

class _EditSettingsDialogState extends State<_EditSettingsDialog> {
  late final TextEditingController _controller;

  @override
  void initState() {
    super.initState();
    _controller = TextEditingController(text: widget.initialTitle);
  }

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final l = AppLocalizations.of(context);
    return AlertDialog(
      title: Text(l.editTaskListSettings),
      content: TextField(
          controller: _controller,
          autofocus: true,
          decoration: InputDecoration(labelText: l.taskListName)),
      actions: [
        TextButton(
            onPressed: () => Navigator.pop(context),
            child: Text(l.cancel)),
        FilledButton(
            onPressed: () => Navigator.pop(context, _controller.text.trim()),
            child: Text(l.save)),
      ],
    );
  }
}

/// Честное пустое состояние (шаг 36): тап по уведомлению ведёт в список,
/// которого на устройстве ещё нет (или подсвечиваемая задача не доехала) -
/// страница ждёт синк и наполняется сама. Текст показывается после короткой
/// паузы: локальные модели грузятся синхронно, и на обычном открытии списка
/// подсказка не успевает мелькнуть.
class _SyncPendingHint extends StatefulWidget {
  const _SyncPendingHint({required this.text});

  final String text;

  @override
  State<_SyncPendingHint> createState() => _SyncPendingHintState();
}

class _SyncPendingHintState extends State<_SyncPendingHint> {
  static const _grace = Duration(milliseconds: 600);

  // dart:async под префиксом: repository.dart экспортирует свой класс Timer
  // (затеняет таймер платформы - см. sync_activity_indicator.dart).
  async.Timer? _timer;
  bool _visible = false;

  @override
  void initState() {
    super.initState();
    _timer = async.Timer(_grace, () {
      if (mounted) setState(() => _visible = true);
    });
  }

  @override
  void dispose() {
    _timer?.cancel();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    if (!_visible) return const SizedBox.shrink();
    return Center(
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 32),
        child: Text(
          widget.text,
          textAlign: TextAlign.center,
          style: Theme.of(context)
              .textTheme
              .bodyMedium
              ?.copyWith(color: Theme.of(context).hintColor),
        ),
      ),
    );
  }
}

/// Пульс-подсветка тайла задачи после тапа по уведомлению (шаг 36): рамка
/// акцентного цвета пульсирует ~2,5 с. Время ведёт страница ([phase]:
/// фаза 0..1, null - подсветка снята или ещё не началась) - окно пульса
/// считается только на переднем плане и после дотяжки списка, см.
/// _TaskListViewState. Без новых зависимостей: foregroundDecoration -
/// рамка рисуется поверх тайла и не меняет его раскладку.
class _HighlightBox extends StatelessWidget {
  const _HighlightBox({super.key, required this.child, required this.phase});

  final Widget child;

  final ValueListenable<double?> phase;

  @override
  Widget build(BuildContext context) {
    return ValueListenableBuilder<double?>(
      valueListenable: phase,
      child: child,
      builder: (context, t, child) {
        if (t == null) return child!;
        final eased = Curves.easeInOut.transform(t);
        return Container(
          key: UiKeys.taskTileHighlight,
          foregroundDecoration: BoxDecoration(
            borderRadius: BorderRadius.circular(14),
            border: Border.fromBorderSide(BorderSide(
              color: TimelinePalette.accent.withValues(alpha: 0.35 + 0.65 * eased),
              width: 2.0 + 1.5 * eased,
            )),
          ),
          child: child,
        );
      },
    );
  }
}
