part of 'models.dart';

enum TaskListViewMode { creation, activeOnly, activeFirst, dueTime }

TaskListViewMode taskListViewModeFromString(String? value) =>
    TaskListViewMode.values.firstWhere(
      (mode) => mode.name == value,
      orElse: () => TaskListViewMode.creation,
    );
// ignore: must_be_immutable
class TaskList extends Model {
  TaskList({
    super.id,
    super.title,
    super.description,
    super.parents,
    super.children,
    Map<String, String>? tasks,
    this.viewMode = TaskListViewMode.creation,
  }) : tasks = tasks ?? <String, String>{};

  TaskList.fromJson(super.json)
      : tasks = Map<String, String>.from(json['tasks'] ?? {}),
        viewMode = taskListViewModeFromString(json['viewMode'] as String?),
        super.fromJson();

  @override
  final String type = 'TaskList';

  /// Идентификатор модели-задачи: тип модели-задачи (всегда 'Task').
  Map<String, String> tasks;
  TaskListViewMode viewMode;

  List<String> get taskIds => tasks.keys.toList(growable: false);

  /// Задачи связаны со списком list-полем [tasks], не связью children:
  /// обход кластера в репозитории ходит по [clusterLinkedIds] обезличенно.
  @override
  Set<String> get clusterLinkedIds => taskIds.toSet();

  @override
  bool get isUserCluster => true;

  @override
  Model clusterCopy({Model? owner, Model? previous}) {
    final copy = copyWith();
    if (previous != null) copy.parents.remove(previous.id);
    if (owner != null) copy.parents[owner.id] = owner.type;
    return copy;
  }

  void addTask(Task task) {
    tasks[task.id] = task.type;
    task.parents[id] = type;
  }

  void removeTask(Task task) {
    tasks.remove(task.id);
    task.parents.remove(id);
  }

  // Задачи с неизвестной датой считаются "старше" всех остальных
  // и оказываются в конце списка.
  int _compareDates(DateTime? a, DateTime? b) {
    if (a == null && b == null) return 0;
    if (a == null) return 1;
    if (b == null) return -1;
    return a.compareTo(b);
  }

  List<Task> order(Iterable<Task> values) {
    final result = values.where((task) => tasks.containsKey(task.id)).toList();
    switch (viewMode) {
      case TaskListViewMode.creation:
        result.sort((a, b) => _compareDates(a.createdAt, b.createdAt));
      case TaskListViewMode.activeOnly:
        result.removeWhere((task) => task.isCompleted);
        result.sort((a, b) => _compareDates(a.createdAt, b.createdAt));
      case TaskListViewMode.activeFirst:
        result.sort((a, b) {
          final group = (a.isCompleted ? 1 : 0).compareTo(
            b.isCompleted ? 1 : 0,
          );
          if (group != 0) return group;
          final aTime =
              a.isCompleted ? (a.completedAt ?? a.createdAt) : a.createdAt;
          final bTime =
              b.isCompleted ? (b.completedAt ?? b.createdAt) : b.createdAt;
          return _compareDates(aTime, bTime);
        });
      case TaskListViewMode.dueTime:
        result.sort((a, b) => _compareDates(a.dueAt, b.dueAt));
    }
    return result;
  }

  TaskList copyWith({
    String? id,
    String? title,
    String? description,
    Map<String, String>? tasks,
    TaskListViewMode? viewMode,
  }) =>
      // Связи переносятся копией из Model.copyWithLinks (см. там же, почему).
      copyWithLinks(TaskList(
        id: id ?? this.id,
        title: title ?? this.title,
        description: description ?? this.description,
        tasks: tasks ?? Map.from(this.tasks),
        viewMode: viewMode ?? this.viewMode,
      ));

  @override
  Map<String, dynamic> toJson() =>
      super.toJson()..addAll({'tasks': tasks, 'viewMode': viewMode.name});

  @override
  List<Object> get props => super.props + [tasks, viewMode];
}
