part of 'models.dart';
// ignore: must_be_immutable
class Task extends Model with Schedulable, GeoTagged {
  Task({
    super.title,
    super.id,
    super.description,
    this.isCompleted = false,
    required this.originatorId,
    this.executorId = '',
    this.createdAt,
    this.dueAt,
    this.completedAt,
    TimeRange? timeRange,
    TimeBuffer? prepBuffer,
    Duration? recoveryDuration,
    List<String>? participantIds,
    GeoPoint? geoPoint,
    double? geoRadiusMeters,
  }) {
    // Поля capability-примесей не могут инициализироваться через super
    // (Model не объявляет их именованными параметрами) - присваиваем в теле.
    this.timeRange = timeRange;
    this.prepBuffer = prepBuffer;
    this.recoveryDuration = recoveryDuration ?? Duration.zero;
    this.participantIds = participantIds ?? <String>[];
    this.geoPoint = geoPoint;
    this.geoRadiusMeters = geoRadiusMeters ?? 500;
  }

  Task.fromJson(Map<String, dynamic> json)
      : isCompleted = (json['isCompleted'] ?? false) as bool,
        originatorId = json['originatorId']?.toString() ?? '',
        executorId = json['executorId']?.toString() ?? '',
        createdAt = DateTime.tryParse(json['createdAt']?.toString() ?? ''),
        dueAt = DateTime.tryParse(json['dueAt']?.toString() ?? ''),
        completedAt = DateTime.tryParse(json['completedAt']?.toString() ?? ''),
        super.fromJson(json) {
    readSchedulableFromJson(json);
    readGeoFromJson(json);
  }
    
  @override
  // ignore: overridden_fields
  final String type = "Task";

  /// List-пути формы JSON (см. [ModelFactory.jsonListPaths]): вносит примесь.
  static const jsonListPaths = Schedulable.jsonListPaths;

  /// Whether the `todo` is completed.
  ///
  /// Defaults to `false`.
  final bool isCompleted;
  final String originatorId;

  /// Исполнитель задачи (см. [Schedulable.executorId]).
  @override
  final String executorId;

  /// Когда задача была создана, или `null`, если дата неизвестна.
  final DateTime? createdAt;

  /// When the task is due, or `null` if the date is unknown.
  final DateTime? dueAt;

  /// When the task was completed, or `null` if it is not completed.
  final DateTime? completedAt;
  
  /// Returns a copy of this `todo` with the given values updated.
  ///
  /// {@macro todo_item}
  Task copyWith({
    String? id,
    String? title,
    String? description,
    bool? isCompleted,
    String? originatorId,
    String? executorId,
    DateTime? createdAt,
    DateTime? dueAt,
    DateTime? completedAt,
    TimeRange? timeRange,
    TimeBuffer? prepBuffer,
    Duration? recoveryDuration,
    List<String>? participantIds,
    GeoPoint? geoPoint,
    double? geoRadiusMeters,
  }) {
    // Связи переносятся копией из родительского Model.copyWithLinks:
    // маршрутизация синхронизации (Repository._getParent -> кластер домена)
    // идет по parents, и копия без связей писалась как сирота в хранилище
    // юзера, а не домена - вторая сторона никогда не видела завершение
    // задачи (e2e acquaintance). copyWith используется продуктом
    // (TaskListBloc._onComplete), поэтому чинится здесь, а не в месте вызова.
    //
    // Capability-поля примесей (prepBuffer/recoveryDuration/geo*) переносить
    // обязательно: у конструктора есть дефолты (Duration.zero, 500), и копия
    // без явного переноса молча затирала бы prep-буфер и гео задачи при
    // завершении чекбоксом или правке в шторке.
    return copyWithLinks(Task(
      id: id ?? this.id,
      title: title ?? this.title,
      description: description ?? this.description,
      isCompleted: isCompleted ?? this.isCompleted,
      originatorId: originatorId ?? this.originatorId,
      executorId: executorId ?? this.executorId,
      createdAt: createdAt ?? this.createdAt,
      dueAt: dueAt ?? this.dueAt,
      completedAt: completedAt ?? this.completedAt,
      timeRange: timeRange ?? this.timeRange,
      prepBuffer: prepBuffer ?? this.prepBuffer,
      recoveryDuration: recoveryDuration ?? this.recoveryDuration,
      participantIds: participantIds ?? this.participantIds,
      geoPoint: geoPoint ?? this.geoPoint,
      geoRadiusMeters: geoRadiusMeters ?? this.geoRadiusMeters,
    ))
      ..sourceId = sourceId
      ..copyExpiresAt = copyExpiresAt;
  }

  @override
  bool get isAssignable => true;

  @override
  Model? rebindUserRefs(String fromId, String toId) {
    // Копия экспонирования: хозяин - прежний владелец оригинала, которого
    // слияние не переносит.
    if (isExpositionCopy) return null;
    final participants = rebindUserIds(participantIds, fromId, toId);
    final originator = originatorId == fromId ? toId : null;
    final executor = executorId == fromId ? toId : null;
    if (participants == null && originator == null && executor == null) {
      return null;
    }
    return copyWith(
      originatorId: originator,
      executorId: executor,
      participantIds: participants,
    );
  }

  /// Назначить исполнителя (пустая строка - снять): он входит в участников,
  /// прежний исполнитель - уходит из них.
  ///
  /// Участники задачи не накапливают всех, кому она назначалась раньше:
  /// групповой вид ставит пилюлю на нити участников, и задача с одним
  /// исполнителем рисовалась парной в двух колонках (прод, 24.12.2026).
  Task withExecutor(String userId) {
    final kept = participantIds
        .where((id) => id.isNotEmpty && id != executorId && id != userId)
        .toList();
    return copyWith(
      executorId: userId,
      participantIds: [
        ...kept,
        if (userId.isNotEmpty) userId,
      ],
    );
  }

  @override
  Map<String, dynamic> toJson() => super.toJson()
    ..addAll(schedulableToJson())
    ..addAll(geoToJson())
    ..addAll({
      "isCompleted": isCompleted,
      "originatorId": originatorId,
      "executorId": executorId,
      "createdAt": createdAt?.toIso8601String(),
      "dueAt": dueAt?.toIso8601String(),
      "completedAt": completedAt?.toIso8601String(),
    });

  @override
  List<Object> get props => super.props + [
    isCompleted,
    originatorId,
    executorId,
    createdAt?.millisecondsSinceEpoch ?? -1,
    dueAt?.millisecondsSinceEpoch ?? -1,
    completedAt?.millisecondsSinceEpoch ?? -1,
    timeRange ?? '',
    geoPoint ?? '',
  ];
}
