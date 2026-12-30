part of 'models.dart';

/// Контейнер «Неразобранные мысли» личного домена (шаг 16, D4).
///
/// Папка без собственных полей: ребёнок - [RawThought] (мысли конвейера),
/// родитель - личный [Domain] ([Domain.isPersonal]). Один на домен; id
/// детерминирован по домену ([idFor]) - на любом устройстве один и тот же
/// контейнер, синк не плодит дубли. Пустой `title` - подпись рендерит UI
/// из ARB («Неразобранные мысли»), контейнер системный.
///
/// Новый тип модели - только клиент (шаг 22): манифест
/// (`kAllowedParentTypes`), фабрики обеих таблиц, фикстура
/// (test/testing/model_samples.dart); правила, матрица и замок схемы
/// не трогаются. Не `isUserCluster`: при слиянии учёток уезжает вместе
/// с доменом (Domain.clusterCopy обходом children) - проверить тестом
/// в шаге 52 (дизайн 16, 3.6 п.9).
class ThoughtInbox extends Model {
  ThoughtInbox({super.id, super.title, super.description});

  ThoughtInbox.fromJson(super.json) : super.fromJson();

  @override
  // ignore: overridden_fields
  final String type = 'ThoughtInbox';

  /// Детерминированный id контейнера домена [domainId]. Прецедент -
  /// Exposition.copyId (Uuid v5 по стабильной строке). Удаление домена
  /// и пересоздание дают НОВЫЙ домен с новым id - контейнер не наследует
  /// старые мысли (осознанно, D3).
  static String idFor(String domainId) =>
      const Uuid().v5(Uuid.NAMESPACE_URL, 'kinnee/thought-inbox/$domainId');

  ThoughtInbox copyWith({
    String? id,
    String? title,
    String? description,
  }) {
    // Связи переносятся копией из Model.copyWithLinks: маршрутизация
    // синка (Repository._getParent) идет по parents копии.
    return copyWithLinks(ThoughtInbox(
      id: id ?? this.id,
      title: title ?? this.title,
      description: description ?? this.description,
    ));
  }

  @override
  Map<String, dynamic> toJson() => super.toJson();

  // props - базовые (id, title, description, location, children, parents):
  // своих полей у контейнера нет.
}
