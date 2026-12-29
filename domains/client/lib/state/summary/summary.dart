/// SummaryBloc: KPI-данные «Сводки» (RFC #191, этап 2).
///
/// Источники — только существующие, без AI и без новых полей схемы:
/// - «Сегодня»/«Просрочено» — локальный расчёт по `Task.dueAt` задач
///   списков (`TaskList.tasks` — основной путь, как в TaskListBloc и
///   collectBacklog таймлайна; в `children` списков задач нет);
/// - «Необработанные» — выборка таймлайна `GraphResolver.collectBacklog`
///   (дела без времени — те же, что предлагает «Вставить в окно»);
/// - «Входящие» считает InvitationBloc (actionable-предикат сервиса) —
///   здесь его не дублируем.
///
/// Пересборка — по sync-событиям (тот же механизм, что у TaskListsBloc и
/// TimelineBloc); таймеров нет. Чтения — локальный кэш (local-first), UI
/// сетевых операций не ждёт.
library;

import 'package:bloc/bloc.dart';
import 'package:equatable/equatable.dart';
import 'package:kinnee/repository/repository.dart';
import 'package:kinnee/timeline/graph_resolver.dart';

/// Задача «Сегодня»/«Просрочено» вместе со списком, где она лежит:
/// тайлу «Сводки» нужен список — тап ведёт на страницу списка задач.
class SummaryTaskEntry extends Equatable {
  const SummaryTaskEntry({
    required this.task,
    required this.listId,
    required this.listTitle,
    required this.domainId,
  });

  final Task task;

  /// Список задач, в котором лежит задача (переход по тапу).
  final String listId;

  /// Название списка (подпись источника на плитке).
  final String listTitle;

  /// Домен списка ('' — личный список): из него берутся карточки
  /// участников для имени исполнителя (см. [SummaryBloc.userName]).
  final String domainId;

  @override
  List<Object?> get props => [task, listId, listTitle, domainId];
}

class SummaryState extends Equatable {
  const SummaryState({
    this.today = const [],
    this.overdue = const [],
    this.backlogCount = 0,
  });

  /// Незавершённые задачи с дедлайном сегодня (по местному времени).
  final List<SummaryTaskEntry> today;

  /// Незавершённые задачи с дедлайном в прошлом (до начала сегодняшнего
  /// дня). Задача «сегодня 00:00» при «сейчас» 00:00 ещё не просрочена.
  final List<SummaryTaskEntry> overdue;

  /// «Необработанные» — размер бэклога таймлайна (дела без времени);
  /// collectBacklog таймлайна.
  final int backlogCount;

  @override
  List<Object?> get props => [today, overdue, backlogCount];
}

sealed class SummaryEvent extends Equatable {
  const SummaryEvent();

  @override
  List<Object?> get props => [];
}

/// Собрать KPI из локального хранилища (открытие «Сводки»).
final class SummaryStateInitRequested extends SummaryEvent {
  const SummaryStateInitRequested();
}

/// Пересобрать KPI (приехавшая с синком модель).
final class SummaryRefreshRequested extends SummaryEvent {
  const SummaryRefreshRequested();
}

/// Завершить/вернуть задачу прямо с «Сводки» (чекбокс тайла #168):
/// та же семантика, что TaskCompletionRequested в TaskListBloc.
final class SummaryTaskCompletionRequested extends SummaryEvent {
  const SummaryTaskCompletionRequested(this.task, this.isCompleted);

  final Task task;
  final bool isCompleted;

  @override
  List<Object?> get props => [task, isCompleted];
}

class SummaryBloc extends Bloc<SummaryEvent, SummaryState> {
  SummaryBloc({
    required Repository repository,
    DateTime Function()? nowSource,
  })  : _repo = repository,
        _now = nowSource ?? DateTime.now,
        super(const SummaryState()) {
    on<SummaryStateInitRequested>(_onInit);
    on<SummaryRefreshRequested>(_onRefresh);
    on<SummaryTaskCompletionRequested>(_onComplete);
    _subscriberId = repository.addSyncListener(_onRemoteChange, (_, __) {});
  }

  final Repository _repo;

  /// Точка «сейчас» для отбора «сегодня/просрочено»; в тестах —
  /// фиксированное время (тот же приём, что TaskListTile.now).
  final DateTime Function() _now;

  late final int _subscriberId;

  String get selfUserId => _repo.myId ?? '';

  void _onRemoteChange(String id, dynamic value) {
    if (!isClosed) add(const SummaryRefreshRequested());
  }

  Future<void> _onInit(
    SummaryStateInitRequested event,
    Emitter<SummaryState> emit,
  ) async {
    _collect(emit);
    // Карточки участников доменов — подписка на синк (см. TaskListBloc):
    // getModel без подписки не добавляет id в очередь закачки, профили
    // никогда не доедут, и имена исполнителей на плитках останутся
    // плейсхолдерами.
    _subscribeDomainParticipants();
  }

  Future<void> _onRefresh(
    SummaryRefreshRequested event,
    Emitter<SummaryState> emit,
  ) async {
    _collect(emit);
  }

  /// Списки задач «Сводки»: личные (children пользователя) + списки
  /// доменов (children доменов из domainsIds) — та же видимость, что у
  /// collectBacklog таймлайна. Карта `TaskList.tasks` — основной путь к
  /// задачам (UI-создание пишет tasks + parents, но не children).
  List<TaskList> _taskLists(User me) {
    final ids = <String>[
      for (final entry in me.children.entries)
        if (entry.value == (TaskList).toString()) entry.key,
    ];
    final domains = _repo.getModels<Domain>(me.domainsIds, _subscriberId);
    for (final domain in domains.values) {
      ids.addAll([
        for (final entry in domain.children.entries)
          if (entry.value == (TaskList).toString()) entry.key,
      ]);
    }
    final lists = _repo.getModels<TaskList>(ids, _subscriberId).values
        .toList()
      ..sort((a, b) => a.id.compareTo(b.id));
    return lists;
  }

  /// Отбор «сегодня/просрочено» + счётчик бэклога. Чистые чтения
  /// локального кэша: «Сводка» — точка входа, тяжёлых запросов нет.
  void _collect(Emitter<SummaryState> emit) {
    final me = _repo.me;
    final now = _now();
    final todayStart = DateTime(now.year, now.month, now.day);
    final todayEnd = todayStart.add(const Duration(days: 1));
    final today = <SummaryTaskEntry>[];
    final overdue = <SummaryTaskEntry>[];
    for (final list in _taskLists(me)) {
      final domainId = _repo.ancestorIdOf<Domain>(list) ?? '';
      final tasks = _repo.getModels<Task>(list.taskIds, _subscriberId);
      for (final task in list.order(tasks.values)) {
        final due = task.dueAt;
        if (task.isCompleted || due == null) continue;
        final entry = SummaryTaskEntry(
          task: task,
          listId: list.id,
          listTitle: list.title,
          domainId: domainId,
        );
        if (due.isBefore(todayStart)) {
          overdue.add(entry);
        } else if (due.isBefore(todayEnd)) {
          today.add(entry);
        }
      }
    }
    // «Необработанные» — та же выборка, что у таймлайна: дела без времени
    // (timeRange == null) из children пользователя, списков и доменов.
    final backlogCount = GraphResolver(<T extends Model>(String id) =>
            _repo.getModel<T>(id))
        .collectBacklog(focusUserId: me.id)
        .length;
    emit(SummaryState(
      today: today,
      overdue: overdue,
      backlogCount: backlogCount,
    ));
  }

  /// Домен списка (null — личный список под пользователем): по нему ищем
  /// профили участников (зеркало TaskListBloc._domainId).
  User? _participantCard(String userId, String domainId) {
    if (domainId.isEmpty) {
      return userId == selfUserId ? _repo.getModel<User>(userId) : null;
    }
    return Exposition.profileCard(_repo, domainId, userId, _subscriberId);
  }

  /// Имя пользователя по id для подписи исполнителя на плитке «Сводки»;
  /// пустая строка — исполнителя нет или профиль ещё не приехал.
  String userName(String userId, String domainId) =>
      _participantCard(userId, domainId)?.name ?? '';

  void _subscribeDomainParticipants() {
    final me = _repo.me;
    for (final domainId in me.domainsIds) {
      final domain = _repo.getModel<Domain>(domainId, _subscriberId);
      if (domain == null) continue;
      for (final pid in domain.participantsIds) {
        if (pid.isEmpty || pid == selfUserId) continue;
        _repo.getModel<MemberProfile>(
            Exposition.profileId(pid, domainId), _subscriberId);
      }
    }
  }

  /// Завершить/вернуть задачу с «Сводки»: copyWith + saveModel — та же
  /// семантика, что TaskListBloc._onComplete (локально-первое сохранение,
  /// отказ сети не делает чекбокс мёртвым).
  Future<void> _onComplete(
    SummaryTaskCompletionRequested event,
    Emitter<SummaryState> emit,
  ) async {
    final task = event.task.copyWith(
      isCompleted: event.isCompleted,
      completedAt: event.isCompleted ? DateTime.now() : null,
    );
    try {
      await _repo.saveModel(task, _subscriberId);
    } catch (e) {
      print('SummaryBloc._onComplete: save failed: $e');
    }
    _collect(emit);
  }

  @override
  Future<void> close() {
    _repo.removeSyncListener(_subscriberId);
    return super.close();
  }
}
