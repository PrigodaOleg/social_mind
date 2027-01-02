import 'package:bloc/bloc.dart';
import 'package:equatable/equatable.dart';
import 'package:kinnee/repository/models/models.dart';
import 'package:kinnee/repository/repository.dart';

class TaskListBloc extends Bloc<TaskEvent, TaskListState> {
  TaskListBloc({required this.repository, required this.parentId})
      : super(const TaskListState()) {
    on<TaskListStateInitRequested>(_onInit);
    on<TaskAddRequested>(_onAdd);
    on<TaskDeleteRequested>(_onDelete);
    on<TaskCompletionRequested>(_onComplete);
    on<TaskSubmitionRequested>(_onSubmit);
    on<TaskDetailsSaved>(_onDetailsSaved);
    on<TaskListViewModeChanged>(_onModeChanged);
    on<TaskListTitleChanged>(_onTitleChanged);
    _subscriberId = repository.addSyncListener(_onRemoteChange, (_, __) {});
  }

  final Repository repository;
  final String parentId;
  late final int _subscriberId;
  String get selfUserId => repository.myId ?? '';

  /// Домен списка (null - личный список под пользователем): по нему ищем
  /// профили участников.
  String? _domainId;

  /// Карточка участника домена: своя User-модель целиком; чужая - из
  /// профиля-копии (экспонирование: id + имя), null, если профиль ещё не
  /// приехал. Настоящую чужую User-модель не читает никто.
  User? _participantCard(String userId) {
    final domainId = _domainId;
    if (domainId == null) {
      return userId == selfUserId ? repository.getModel<User>(userId) : null;
    }
    return Exposition.profileCard(repository, domainId, userId, _subscriberId);
  }

  /// Имя пользователя по id (подпись исполнителя на плитке задачи в списке);
  /// пустая строка, если пользователь не найден или исполнитель не назначен.
  String userName(String userId) => _participantCard(userId)?.name ?? '';

  void _onRemoteChange(String id, dynamic value) {
    if (value is TaskList || value is Task || value is MemberProfile) {
      add(const TaskListStateInitRequested());
    }
  }

  Future<void> _onInit(
      TaskListStateInitRequested event, Emitter<TaskListState> emit) async {
    final list = repository.getModel<TaskList>(parentId, _subscriberId);
    if (list == null) return;
    final tasks = repository.getModels<Task>(list.taskIds, _subscriberId);
    final ordered = list.order(tasks.values);
    final taskMap = <String, Task>{for (final task in ordered) task.id: task};
    emit(TaskListState(list: list, tasks: taskMap));
    _subscribeDomainParticipants(list);
  }

  /// Участники домена списка - кандидаты в исполнители (см. шторку деталей).
  /// Подписываем их ПРОФИЛИ (маскированные копии в домене) на синк:
  /// subscribeToSync при subscriberId == null молча не подписывается, а
  /// getModel без подписки не добавляет id в очередь закачки - профили
  /// никогда не попадут в локальное хранилище, и пикер исполнителя
  /// показывает только «Я». Чужие User-модели приватны и не читаются.
  void _subscribeDomainParticipants(TaskList list) {
    // Домен - предок списка на любом уровне (Project -> TaskList и т.п.);
    // личный список лежит под пользователем (parents {me: User}).
    final domainId = repository.ancestorIdOf<Domain>(list);
    if (domainId == null) return;
    final domain = repository.getModel<Domain>(domainId);
    if (domain == null) return;
    _domainId = domainId;
    for (final pid in domain.participantsIds) {
      if (pid.isEmpty || pid == selfUserId) continue;
      repository.getModel<MemberProfile>(
          Exposition.profileId(pid, domainId), _subscriberId);
    }
  }

  /// Карточка участника для пикера исполнителя (вызывается UI при открытии
  /// шторки: профиль мог не доехать к моменту init списка) - с подпиской
  /// на профиль.
  User? subscribeUser(String userId) {
    final domainId = _domainId;
    if (domainId != null && userId != selfUserId) {
      repository.getModel<MemberProfile>(
          Exposition.profileId(userId, domainId), _subscriberId);
    }
    return _participantCard(userId);
  }

  Future<void> _onAdd(
      TaskAddRequested event, Emitter<TaskListState> emit) async {
    // Local-first fallback: список мог еще не доехать в локальное хранилище
    // (например, только что создан на другом устройстве) - пробуем достать
    // его напрямую, прежде чем молча отказаться от добавления задачи.
    var list = state.list;
    if (list == null) {
      try {
        list = await repository.getModelNow<TaskList>(parentId);
      } catch (e) {
        alphaLog('task_list.load.failed', id: parentId, error: e);
      }
    }
    if (list == null) return;
    final task = Task(originatorId: selfUserId);
    list.addTask(task);
    try {
      await repository.saveModels([list, task], _subscriberId);
    } catch (e) {
      // Local-first: показываем задачу сразу, даже если сохранение (или
      // его синхронизация) упало - иначе нажатие кнопки выглядит как no-op.
      alphaLog('task_list.save.failed', id: task.id, error: e);
    }
    final updated = Map<String, Task>.from(state.tasks)..[task.id] = task;
    emit(state.copyWith(list: list, tasks: updated));
  }

  Future<void> _onDelete(
      TaskDeleteRequested event, Emitter<TaskListState> emit) async {
    final list = state.list;
    if (list == null) return;
    list.removeTask(event.task);
    try {
      await repository.saveModel(list, _subscriberId);
      repository.deleteModel(event.task, _subscriberId);
    } catch (e) {
      alphaLog('task_list.delete.failed', id: event.task.id, error: e);
    }
    final updated = Map<String, Task>.from(state.tasks)..remove(event.task.id);
    emit(state.copyWith(list: list, tasks: updated));
  }

  Future<void> _onComplete(
      TaskCompletionRequested event, Emitter<TaskListState> emit) async {
    final list = state.list;
    // Пустое название - не повод отказывать в завершении: молчаливый guard
    // делал чекбокс тихим no-op для безымянной задачи (ферма A4: тап по
    // чекбоксу не давал ни статуса, ни ошибки).
    if (list == null) return;
    final task = event.task.copyWith(
        isCompleted: event.isComplited,
        completedAt: event.isComplited ? DateTime.now() : null);
    try {
      await repository.saveModel(task, _subscriberId);
    } catch (e) {
      alphaLog('task.complete.failed', id: task.id, error: e);
    }
    final updated = Map<String, Task>.from(state.tasks)..[task.id] = task;
    emit(state.copyWith(tasks: updated));
  }

  Future<void> _onSubmit(
      TaskSubmitionRequested event, Emitter<TaskListState> emit) async {
    final list = state.list;
    if (list == null || event.submittedText.trim().isEmpty) return;
    final task = event.task.copyWith(title: event.submittedText);
    try {
      await repository.saveModel(task, _subscriberId);
    } catch (e) {
      alphaLog('task.submit.failed', id: task.id, error: e);
    }
    final updated = Map<String, Task>.from(state.tasks)..[task.id] = task;
    emit(state.copyWith(list: list, tasks: updated));
  }

  // Детали задачи (исполнитель/дедлайн/время): редактируются из шторки
  // деталей. Local-first: состояние обновляется сразу, сеть не ждёт.
  Future<void> _onDetailsSaved(
      TaskDetailsSaved event, Emitter<TaskListState> emit) async {
    // Участников задачи ведёт модель (Task.withExecutor): новый
    // исполнитель входит в них, прежний - уходит. Иначе участники
    // накапливали всех, кому задача назначалась раньше. Без смены
    // исполнителя (null) список не пересобирается - без лишнего расхождения
    // в JSON.
    final executorId = event.executorId;
    final task = (executorId == null
            ? event.task
            : event.task.withExecutor(executorId))
        .copyWith(dueAt: event.dueAt, timeRange: event.timeRange);
    try {
      await repository.saveModel(task, _subscriberId);
    } catch (e) {
      alphaLog('task.details_save.failed', id: task.id, error: e);
    }
    final updated = Map<String, Task>.from(state.tasks)..[task.id] = task;
    emit(state.copyWith(tasks: updated));
  }

  Future<void> _onModeChanged(
      TaskListViewModeChanged event, Emitter<TaskListState> emit) async {
    final list = state.list;
    if (list == null) return;
    final changed = list.copyWith(viewMode: event.mode);
    await repository.saveModel(changed, _subscriberId);
    emit(state.copyWith(list: changed));
  }

  Future<void> _onTitleChanged(
      TaskListTitleChanged event, Emitter<TaskListState> emit) async {
    final list = state.list;
    if (list == null) return;
    final changed = list.copyWith(title: event.title);
    await repository.saveModel(changed, _subscriberId);
    emit(state.copyWith(list: changed));
  }

  @override
  Future<void> close() {
    repository.removeSyncListener(_subscriberId);
    return super.close();
  }
}

class TaskListState extends Equatable {
  const TaskListState({this.list, this.tasks = const {}});
  final TaskList? list;
  final Map<String, Task> tasks;
  List<Task> get orderedTasks =>
      list?.order(tasks.values) ?? tasks.values.toList();
  TaskListState copyWith({TaskList? list, Map<String, Task>? tasks}) =>
      TaskListState(list: list ?? this.list, tasks: tasks ?? this.tasks);
  @override
  List<Object?> get props => [list, tasks];
}

sealed class TaskEvent extends Equatable {
  const TaskEvent();
  @override
  List<Object> get props => [];
}

class TaskListStateInitRequested extends TaskEvent {
  const TaskListStateInitRequested();
}

class TaskAddRequested extends TaskEvent {
  const TaskAddRequested();
}

class TaskDeleteRequested extends TaskEvent {
  const TaskDeleteRequested(this.task);
  final Task task;
}

class TaskCompletionRequested extends TaskEvent {
  const TaskCompletionRequested(
      {required this.task, required this.isComplited});
  final Task task;
  final bool isComplited;
}

class TaskSubmitionRequested extends TaskEvent {
  const TaskSubmitionRequested(
      {required this.task, required this.submittedText});
  final Task task;
  final String submittedText;
}

/// Сохранение деталей задачи из шторки редактора (исполнитель, дедлайн,
/// время). Поля nullable: null = «не менялось» (copyWith оставляет старое).
/// Участники не передаются - их выводит модель (`Task.withExecutor`).
class TaskDetailsSaved extends TaskEvent {
  const TaskDetailsSaved({
    required this.task,
    this.executorId,
    this.dueAt,
    this.timeRange,
  });
  final Task task;
  final String? executorId;
  final DateTime? dueAt;
  final TimeRange? timeRange;
}

class TaskListViewModeChanged extends TaskEvent {
  const TaskListViewModeChanged(this.mode);
  final TaskListViewMode mode;
}

class TaskListTitleChanged extends TaskEvent {
  const TaskListTitleChanged(this.title);
  final String title;
}
