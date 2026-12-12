import 'package:bloc/bloc.dart';
import 'package:equatable/equatable.dart';
import 'package:kinnee/repository/repository.dart';

class TaskListBloc extends Bloc<TaskEvent, TaskListState> {
  TaskListBloc({required this.repository, required this.parentId})
      : super(const TaskListState()) {
    on<TaskListStateInitRequested>(_onInit);
    on<TaskAddRequested>(_onAdd);
    on<TaskDeleteRequested>(_onDelete);
    on<TaskCompletionRequested>(_onComplete);
    on<TaskSubmitionRequested>(_onSubmit);
    on<TaskExecutorChanged>(_onExecutorChanged);
    on<TaskListViewModeChanged>(_onModeChanged);
    on<TaskListTitleChanged>(_onTitleChanged);
    _subscriberId = repository.addSyncListener(_onRemoteChange, (_, __) {});
  }

  final Repository repository;
  final String parentId;
  late final int _subscriberId;
  String get selfUserId => repository.myId ?? '';

  void _onRemoteChange(String id, dynamic value) {
    if (value is TaskList || value is Task) {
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
        print('TaskListBloc._onAdd: failed to load list $parentId: $e');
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
      print('TaskListBloc._onAdd: save failed: $e');
    }
    final updated = Map<String, Task>.from(state.tasks)..[task.id] = task;
    emit(state.copyWith(list: list, tasks: updated));
  }

  Future<void> _onExecutorChanged(
      TaskExecutorChanged event, Emitter<TaskListState> emit) async {
    final list = state.list;
    if (list == null) return;
    // Пустая строка = исполнитель снят.
    final task = event.task.copyWith(executorId: event.executorId);
    try {
      await repository.saveModel(task, _subscriberId);
    } catch (e) {
      print('TaskListBloc._onExecutorChanged: save failed: $e');
    }
    final updated = Map<String, Task>.from(state.tasks)..[task.id] = task;
    emit(state.copyWith(list: list, tasks: updated));
  }

  /// Участники домена, в котором живёт список задач, - кандидаты в
  /// исполнители. Домен достаётся по parents списка; свой id включаем
  /// всегда (в личном домене participantsIds может быть пуст).
  List<User> domainParticipants() {
    final list = state.list;
    if (list == null) return const [];
    final domainId = list.parents.entries
        .where((e) => e.value == 'Domain')
        .map((e) => e.key)
        .firstOrNull;
    if (domainId == null) return const [];
    final domain = repository.getModel<Domain>(domainId, _subscriberId);
    if (domain == null) return const [];
    final ids = <String>{selfUserId, ...domain.participantsIds};
    final users = <User>[];
    for (final id in ids) {
      if (id.isEmpty) continue;
      final user = repository.getModel<User>(id, _subscriberId);
      if (user != null) users.add(user);
    }
    return users;
  }

  /// Имя пользователя по id (для подписи исполнителя на карточке задачи).
  String? userName(String userId) {
    if (userId.isEmpty) return null;
    final user = repository.getModel<User>(userId, _subscriberId);
    if (user == null) return null;
    if (user.firstName.isNotEmpty || user.lastName.isNotEmpty) {
      return [user.firstName, user.lastName].where((s) => s.isNotEmpty).join(' ');
    }
    return user.name;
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
      print('TaskListBloc._onDelete: save failed: $e');
    }
    final updated = Map<String, Task>.from(state.tasks)..remove(event.task.id);
    emit(state.copyWith(list: list, tasks: updated));
  }

  Future<void> _onComplete(
      TaskCompletionRequested event, Emitter<TaskListState> emit) async {
    final list = state.list;
    if (list == null || event.task.title.isEmpty) return;
    final task = event.task.copyWith(
        isCompleted: event.isComplited,
        completedAt: event.isComplited ? DateTime.now() : null);
    try {
      await repository.saveModel(task, _subscriberId);
    } catch (e) {
      print('TaskListBloc._onComplete: save failed: $e');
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
      print('TaskListBloc._onSubmit: save failed: $e');
    }
    final updated = Map<String, Task>.from(state.tasks)..[task.id] = task;
    emit(state.copyWith(list: list, tasks: updated));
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

class TaskExecutorChanged extends TaskEvent {
  const TaskExecutorChanged({required this.task, required this.executorId});
  final Task task;
  final String executorId;

  @override
  List<Object> get props => [task, executorId];
}

class TaskListViewModeChanged extends TaskEvent {
  const TaskListViewModeChanged(this.mode);
  final TaskListViewMode mode;
}

class TaskListTitleChanged extends TaskEvent {
  const TaskListTitleChanged(this.title);
  final String title;
}
