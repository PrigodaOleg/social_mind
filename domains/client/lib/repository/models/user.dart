part of 'models.dart';

// ignore: must_be_immutable
class User extends Model {
  User({
    super.id,
    required this.name,
    registryId,
    List<String>? domainsIds,
    Map<String, String>? domainStorages,
    avatarId,
    firstName,
    lastName,
    description,
    this.storageKey = '',
  })  : domainsIds = domainsIds ?? <String>[],
        domainStorages = domainStorages ?? <String, String>{},
        registryId = registryId ?? '',
        firstName = firstName ?? '',
        lastName = lastName ?? '',
        description = description ?? '',
        settings = defaultSettings(),
        secrets = defaultSecrets() {
    this.avatarId = avatarId ?? 'avatarId+$id';
  }

  User.fromJson(super.json)
      : name = json['name'] as String,
        domainsIds = List<String>.from(json['domainsIds'] ?? []),
        domainStorages = json['domainStorages'] is Map
            ? Map<String, String>.fromEntries(
                (json['domainStorages'] as Map).entries.map(
                  (entry) => MapEntry(
                    entry.key.toString(),
                    entry.value?.toString() ?? '',
                  ),
                ),
              )
            : <String, String>{},
        registryId = (json['registryId'] ?? '') as String,
        avatarId = (json['avatarId'] ?? '') as String,
        firstName = (json['firstName'] ?? '') as String,
        lastName = (json['lastName'] ?? '') as String,
        description = (json['description'] ?? '') as String,
        storageKey = (json['storageKey'] ?? '') as String,
        settings = json['settings'] is Map
            ? Map<String, dynamic>.from(json['settings'] as Map)
            : User.defaultSettings(),
        secrets = json['secrets'] is Map
            ? Map<String, dynamic>.from(json['secrets'] as Map)
            : User.defaultSecrets(),
        super.fromJson();

  @override
  // ignore: overridden_fields
  final String type = "User";

  /// List-пути формы JSON (см. [ModelFactory.jsonListPaths]).
  static const jsonListPaths = ['domainsIds'];

  final String name;
  List<String> domainsIds;

  /// Карта «домен → хранилище» (шаг 11 ред. 2): {domainId: адрес}, адрес =
  /// ключ подключения (storageKey; для чужого инстанса - storageKey@instance).
  /// Нет записи (или пусто) - доменное хранилище не задано картой, маршрут
  /// легаси-поля Domain.storageKey, для пустых - основной слот (RTDB «дом»)
  /// как раньше. Поле аддитивно: старые данные без него читаются пустой
  /// картой, текущие данные не мигрируются. Едет с записью пользователя
  /// через домашнее хранилище - все устройства видят, где что лежит.
  Map<String, String> domainStorages;

  String registryId;

  /// Хранилище по умолчанию для новых доменов этого пользователя
  /// (remote_storages.<storageKey> в настройках).
  String storageKey;

  late final String avatarId;
  String firstName;
  String lastName;
  String description;

  Map<String, dynamic> settings; 

  Map<String, dynamic> secrets;

  // Дефолтные настройки remote_storages: только RTDB («дом» по умолчанию,
  // шаг 40 v1). Используются как стартовая заготовка нового пользователя и
  // как источник дефолтного инстанса «дома» (Repository.applyHomeStorage);
  // дальше настройки перезаписываются из локального хранилища
  // (getUserSettings) и выбором на экране логина. Инстанса коллаборатора
  // в дефолте больше нет (находка Н2 шага 40): Appwrite/Supabase
  // подключаются отдельным шагом включения, конфиги - dart-define.
  static Map<String, dynamic> defaultSettings() => {
        'remote_storages': <String, dynamic>{
          'FirebaseRealtimeDatabase': <String, dynamic>{
            'instance': 'closers-cd24f'
          }
        }
      };

  static Map<String, dynamic> defaultSecrets() => {
        'remote_storages': <String, dynamic>{
          'FirebaseRealtimeDatabase': <String, dynamic>{'hashed_password': null}
        }
      };

  // Введенный человеком секрет храним в оперативной памяти до завершения сессии или до экспорта учетных данных во вне.
  // Да, пока выглядит ужасно, нужно полностью отказаться от хранения секрета.
  // Можно писать его в файл или отправлять в мессенджер.
  String? secret;

  @override
  Map<String, dynamic> toJson() => super.toJson()
    ..addAll({
      "name": name,
      "domainsIds": domainsIds,
      // Всегда пишем поле (и пустой картой): транспорт кладёт map-поля
      // поключево, пустая карта ничего не пишет на сервер, а удаление
      // последней записи доносится tombstone'ом (_buildMapDeletions
      // считает исчезнувшие map-ключи по полям нового JSON).
      'domainStorages': domainStorages,
      "registryId": registryId,
      'avatarId': avatarId,
      'firstName': firstName,
      'lastName': lastName,
      'description': description,
      'storageKey': storageKey,
    });

  @override
  void link({Model? to, Model? from}) {
    switch (to) {
      case Domain():
        domainsIds.add(to.id);
      default:
        super.link(to: to, from: from);
        break;
    }
  }

  /// Id моделей, которые пользователь считает своими: домены ([domainsIds])
  /// и прямые дети (среди них - списки задач). Для слияния данных учёток:
  /// какие из них - кластеры, объявляют сами модели ([Model.isUserCluster]).
  Set<String> get ownedModelIds => <String>{
        ...domainsIds,
        ...children.keys,
      };

  /// Держит ли пользователь модель [id] у себя: домен или ребёнок.
  bool ownsModel(String id) =>
      domainsIds.contains(id) || children.containsKey(id);

  @override
  void unlink({Model? to, Model? from}) {
    switch (from) {
      case Domain():
        domainsIds.remove(from.id);
        // Карта «домен → хранилище» следует за списком доменов: запись без
        // домена становится tombstone'ом на транспорте (шаг 11 ред. 2).
        domainStorages.remove(from.id);
      default:
        super.unlink(to: to, from: from);
        break;
    }
  }

  User copyWith({
    String? id,
    String? name,
    String? registryId,
    List<String>? domainsIds,
    Map<String, String>? domainStorages,
    String? avatarId,
    String? firstName,
    String? lastName,
    String? description,
    String? storageKey,
  }) {
    // Связи переносятся копией из Model.copyWithLinks: без них копия
    // писалась в remote с пустыми parents/children/domainsIds-бэклинками
    // доменов, и связки отвергались/терялись (см. комментарий в TaskList).
    return copyWithLinks(User(
      id: id ?? this.id,
      name: name ?? this.name,
      registryId: registryId ?? this.registryId,
      domainsIds: domainsIds ?? this.domainsIds,
      domainStorages: domainStorages ?? this.domainStorages,
      avatarId: avatarId ?? this.avatarId,
      firstName: firstName ?? this.firstName,
      lastName: lastName ?? this.lastName,
      description: description ?? this.description,
      storageKey: storageKey ?? this.storageKey,
    ));
  }

  List<Map<String, dynamic>> propsList() {
    return [
      {'propId': 'id', 'value': id, 'isEditable': false},
      {'propId': 'name', 'value': name, 'isEditable': true},
      {'propId': 'avatarId', 'value': avatarId, 'isEditable': true},
      {'propId': 'firstName', 'value': firstName, 'isEditable': true},
      {'propId': 'lastName', 'value': lastName, 'isEditable': true},
      {'propId': 'description', 'value': description, 'isEditable': true},
    ];
  }

  User copyWithList(List<Map<String, dynamic>> list) {
    String? name;
    String? avatarId;
    String? firstName;
    String? lastName;
    String? description;

    for (final record in list) {
      final propId = record['propId'];
      switch (propId) {
        case 'name':
          name = record['value'];
        case 'avatarId':
          avatarId = record['value'];
        case 'firstName':
          firstName = record['value'];
        case 'lastName':
          lastName = record['value'];
        case 'description':
          description = record['value'];
      }
    }
    return copyWith(
      name: name,
      avatarId: avatarId,
      firstName: firstName,
      lastName: lastName,
      description: description,
    );
  }

  @override
  List<Object> get props =>
      super.props + [name, domainsIds, registryId, storageKey];
}
