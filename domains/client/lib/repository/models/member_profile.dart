part of 'models.dart';

/// Профиль участника домена - маскированная копия User-модели
/// (экспонирование, см. docs/ai/01-architecture.md).
///
/// Оригинальная User-модель приватна: её читает только владелец. То, что
/// участник готов показать домену - имя (first/last/name) - лежит отдельной
/// моделью в кластере домена (parents: Domain) и приходит соучастникам
/// обычным синком. Пишет копию только тот, кого она описывает; id
/// детерминированно выводится из id пользователя и домена
/// ([Exposition.profileId]), изменение оригинала подтягивает копию,
/// обратной связи нет.
// ignore: must_be_immutable
class MemberProfile extends Model {
  MemberProfile({
    super.id,
    required this.userId,
    this.name = '',
    this.firstName = '',
    this.lastName = '',
  });

  MemberProfile.fromJson(super.json)
      : userId = (json['userId'] ?? '') as String,
        name = (json['name'] ?? '') as String,
        firstName = (json['firstName'] ?? '') as String,
        lastName = (json['lastName'] ?? '') as String,
        super.fromJson();

  @override
  // ignore: overridden_fields
  final String type = 'MemberProfile';

  /// ID User-модели, которую копия описывает.
  final String userId;

  /// Маска профиля: те же поля имени, что у User. Описание, контакты,
  /// настройки и связи пользователя в копию не входят.
  String name;
  String firstName;
  String lastName;

  /// Отображаемое имя: имя и фамилия, если заданы, иначе `name`.
  String get displayName {
    final full = [firstName, lastName]
        .where((s) => s.trim().isNotEmpty)
        .join(' ')
        .trim();
    return full.isNotEmpty ? full : name.trim();
  }

  /// Карточка для читателей, работающих с `User` (id + имя): пикер
  /// исполнителя, групповой вид таймлайна. Настоящую User-модель читает
  /// только её владелец.
  User toUserCard() => User(id: userId, name: displayName);

  @override
  Map<String, dynamic> toJson() => super.toJson()
    ..addAll({
      'userId': userId,
      'name': name,
      'firstName': firstName,
      'lastName': lastName,
    });

  MemberProfile copyWith({
    String? id,
    String? userId,
    String? name,
    String? firstName,
    String? lastName,
  }) {
    return copyWithLinks(MemberProfile(
      id: id ?? this.id,
      userId: userId ?? this.userId,
      name: name ?? this.name,
      firstName: firstName ?? this.firstName,
      lastName: lastName ?? this.lastName,
    ));
  }

  @override
  List<Object> get props => super.props + [userId, name, firstName, lastName];
}
