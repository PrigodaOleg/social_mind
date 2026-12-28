part of 'models.dart';
// ignore: must_be_immutable
class Domain extends Model {
  Domain({
    super.title,
    super.id,
    super.description,
    this.isPersonal = false,
    required this.originatorId,
    registryId,
    List<String>? participantsIds,
    List<String>? observersIds,
    Map<String, String>? models,
    this.storageKey = '',
    this.notificationPolicy,
  }) :
    participantsIds = participantsIds ?? <String>[],
    observersIds = observersIds ?? <String>[],
    registryId = registryId ?? '',
    models = models ?? <String, String>{};

  Domain.fromJson(super.json) :
    isPersonal = (json['isPersonal'] ?? json['isCompleted'] ?? false) as bool,
    originatorId = (json['originatorId'] ?? '') as String,
    registryId = (json['registryId'] ?? '') as String,
    participantsIds = List<String>.from(json['participantsIds'] ?? []),
    observersIds = List<String>.from(json['observersIds'] ?? []),
    models = Map<String, String>.from(json['models'] ?? {}),
    storageKey = (json['storageKey'] ?? '') as String,
    notificationPolicy = NotificationPolicy.fromJson(json['notificationPolicy']),
    super.fromJson();
    
  @override
  // ignore: overridden_fields
  final String type = "Domain";

  /// List-пути формы JSON (см. [ModelFactory.jsonListPaths]): поля-списки
  /// этой модели. Новое list-поле объявляется здесь - транспорт о полях
  /// моделей не знает.
  static const jsonListPaths = [
    'participantsIds',
    'observersIds',
    ...kNotificationPolicyListPaths,
  ];
  final bool isPersonal;
  final String originatorId;
  /// Участники ДОМЕНА - id User-моделей людей, входящих в домен (вместе с
  /// [observersIds] - аудитория событий домена). Не путать с
  /// `participantIds` у Task/TimelineEvent (Schedulable): те - участники
  /// одной задачи/события внутри домена. Разница в одном символе - «s» после
  /// participant - историческая; поля хранятся в JSON под этими именами,
  /// переименование требует миграции данных.
  List<String> participantsIds = <String>[];
  /// Наблюдатели домена - id User-моделей, получающих события без права записи.
  List<String> observersIds;

  String registryId;

  // Model ID: Model Type
  Map<String, String> models;

  /// Ключ удаленного хранилища (remote_storages.<storageKey> в настройках
  /// пользователя), в котором синхронизируется домен. Модель существует ровно
  /// в одном удаленном хранилище. Пустая строка - только локально.
  String storageKey;

  /// Базовая политика оповещений домена (например, «коллеги с 9 до 18»);
  /// перекрывается политикой конкретного слота.
  NotificationPolicy? notificationPolicy;

  Domain copyWith({
    String? id,
    String? title,
    String? description,
    bool? isPersonal,
    String? originatorId,
    String? registryId,
    List<String>? participantsIds,
    List<String>? observersIds,
    Map<String, String>? models,
    String? storageKey,
    NotificationPolicy? notificationPolicy,
  }) {
    // Связи переносятся копией из родительского Model.copyWithLinks: без них
    // копия писалась в remote без parents -> правило models/$mid требовало
    // registryId-ветку, а записи детей (domainsIds на этот домен) отвергались
    // - rename домена не доезжал до второй стороны (e2e acquaintance).
    return copyWithLinks(Domain(
      id: id ?? this.id,
      title: title ?? this.title,
      description: description ?? this.description,
      isPersonal: isPersonal ?? this.isPersonal,
      originatorId: originatorId ?? this.originatorId,
      registryId: registryId ?? this.registryId,
      participantsIds: participantsIds ?? this.participantsIds,
      observersIds: observersIds ?? this.observersIds,
      models: models ?? this.models,
      storageKey: storageKey ?? this.storageKey,
      notificationPolicy: notificationPolicy ?? this.notificationPolicy,
    ));
  }

  @override
  bool get isUserCluster => true;

  @override
  Model clusterCopy({Model? owner, Model? previous}) {
    final copy = copyWith();
    if (previous != null) copy.parents.remove(previous.id);
    if (owner != null) copy.parents[owner.id] = owner.type;
    return copy;
  }

  @override
  Model? rebindUserRefs(String fromId, String toId) {
    final participants = rebindUserIds(participantsIds, fromId, toId);
    final observers = rebindUserIds(observersIds, fromId, toId);
    final originator = originatorId == fromId ? toId : null;
    if (participants == null && observers == null && originator == null) {
      return null;
    }
    return copyWith(
      originatorId: originator,
      participantsIds: participants,
      observersIds: observers,
    );
  }

  @override
  Map<String, dynamic> toJson() => super.toJson()..addAll({
    "isPersonal": isPersonal,
    "originatorId": originatorId,
    "registryId": registryId,
    "participantsIds": participantsIds,
    "observersIds": observersIds,
    "models": models,
    "storageKey": storageKey,
    "notificationPolicy": notificationPolicy?.toJson(),
  });

  // @override
  // void link(Model to) {
  //   switch (to) {
  //     case User():
  //       observersIds.add(to.id);
  //     default:
  //       models[to.id] = to.type;
  //   }
  // }

  // @override
  // void unlink(Model from) {
  // }

  @override
  List<Object> get props => super.props + [isPersonal, originatorId, registryId, participantsIds, observersIds, models, storageKey, notificationPolicy ?? const {}];
}
