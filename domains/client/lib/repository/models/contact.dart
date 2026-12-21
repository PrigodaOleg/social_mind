part of 'models.dart';

// ignore: must_be_immutable
class Contact extends Model {
  Contact({
    super.title,
    super.id,
    required this.userId,
    this.name = '',
    String? alias,
  }) : alias = _normalizeAlias(alias);

  Contact.fromJson(super.json)
      : userId = (json['userId'] ?? '') as String,
        name = (json['name'] ?? '') as String,
        alias = _normalizeAlias(json['alias'] as String?),
        super.fromJson();

  @override
  // ignore: overridden_fields
  final String type = "Contact";

  /// Пустой псевдоним — отсутствие псевдонима: JSON-протокол аддитивен,
  /// старые записи поля не имеют, наш [toJson] пустой не пишет вовсе.
  static String? _normalizeAlias(String? value) =>
      (value == null || value.isEmpty) ? null : value;

  /// ID of the [User] (a person who uses the same app) this contact refers to.
  final String userId;

  /// Display name of this contact as given by its owner at the time of
  /// the acquaintance. Not editable by the owner of the contact list
  /// (the name belongs to its carrier); use [alias] instead.
  String name;

  /// Псевдоним, который владелец списка контактов дал этому контакту
  /// для отображения вместо [name] (чужое имя не переименовывается).
  final String? alias;

  /// Имя контакта для всего UI: псевдоним, а без него — имя носителя.
  String get displayName => alias ?? name;

  @override
  Map<String, dynamic> toJson() {
    final json = super.toJson()
      ..addAll({
        "userId": userId,
        "name": name,
      });
    if (alias != null) json["alias"] = alias;
    return json;
  }

  Contact copyWith({
    String? id,
    String? title,
    String? userId,
    String? name,
    String? alias,
  }) {
    // Связи переносятся копией из Model.copyWithLinks (см. там же, почему).
    // Стереть псевдоним можно правкой alias: '' — конструктор нормализует
    // пустую строку в null.
    return copyWithLinks(Contact(
      id: id ?? this.id,
      title: title ?? this.title,
      userId: userId ?? this.userId,
      name: name ?? this.name,
      alias: alias ?? this.alias,
    ));
  }

  @override
  List<Object> get props => super.props + [userId, name, alias ?? ''];
}
