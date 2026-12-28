part of 'models.dart';

/// Событие календаря (встреча, поездка, тренировка): занимает слот на шкале
/// времени, в отличие от [Task], у которой `timeRange` может быть null
/// (задача в бэклоге). Имя нейтрально к контейнеру: событие может жить у
/// пользователя без домена и у любых вложенных моделей (проекты и т.п.).
// ignore: must_be_immutable
class TimelineEvent extends Model with Schedulable, GeoTagged {
  TimelineEvent({
    super.id,
    super.title,
    super.description,
    this.originatorId = '',
    TimeRange? timeRange,
    TimeBuffer? prepBuffer,
    Duration? recoveryDuration,
    List<String>? participantIds,
    GeoPoint? geoPoint,
    double? geoRadiusMeters,
  }) {
    // Поля capability-примесей присваиваем в теле: Model не объявляет
    // их именованными super-параметрами.
    this.timeRange = timeRange;
    this.prepBuffer = prepBuffer;
    this.recoveryDuration = recoveryDuration ?? Duration.zero;
    this.participantIds = participantIds ?? <String>[];
    this.geoPoint = geoPoint;
    this.geoRadiusMeters = geoRadiusMeters ?? 500;
  }

  TimelineEvent.fromJson(Map<String, dynamic> json)
      : originatorId = json['originatorId']?.toString() ?? '',
        super.fromJson(json) {
    readSchedulableFromJson(json);
    readGeoFromJson(json);
  }

  @override
  // ignore: overridden_fields
  final String type = 'TimelineEvent';

  /// List-пути формы JSON (см. [ModelFactory.jsonListPaths]): вносит примесь.
  static const jsonListPaths = Schedulable.jsonListPaths;

  /// id модели User, создавшей событие.
  final String originatorId;

  @override
  Model? rebindUserRefs(String fromId, String toId) {
    // Копия экспонирования: хозяин - прежний владелец оригинала, которого
    // слияние не переносит.
    if (isExpositionCopy) return null;
    final participants = rebindUserIds(participantIds, fromId, toId);
    return participants == null
        ? null
        : copyWith(participantIds: participants);
  }

  TimelineEvent copyWith({
    String? title,
    String? description,
    TimeRange? timeRange,
    TimeBuffer? prepBuffer,
    Duration? recoveryDuration,
    List<String>? participantIds,
  }) {
    final copy = TimelineEvent(
      id: id,
      title: title ?? this.title,
      description: description ?? this.description,
      originatorId: originatorId,
      timeRange: timeRange ?? this.timeRange,
      prepBuffer: prepBuffer ?? this.prepBuffer,
      recoveryDuration: recoveryDuration ?? this.recoveryDuration,
      participantIds: participantIds ?? this.participantIds,
    );
    copy
      ..sync = sync
      ..children = Map<String, String>.from(children)
      ..parents = Map<String, String>.from(parents)
      ..sourceId = sourceId
      ..copyExpiresAt = copyExpiresAt;
    return copy;
  }

  @override
  Map<String, dynamic> toJson() => super.toJson()
    ..addAll(schedulableToJson())
    ..addAll(geoToJson())
    ..addAll({
      'originatorId': originatorId,
      'recoveryMinutes': recoveryDuration.inMinutes,
      'participantIds': participantIds,
    });

  @override
  List<Object> get props => super.props +
      [originatorId, timeRange ?? '', prepBuffer?.toJson() ?? const {}, recoveryDuration, participantIds, geoPoint ?? ''];
}
