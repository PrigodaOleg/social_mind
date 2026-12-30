part of 'models.dart';

/// Клиентский манифест иерархии моделей: «какой тип под каким родителем
/// бывает». Шаг 22 («конверт без типов»): таблица пар ушла из правил RTDB -
/// правила связи по типам больше не проверяют (только существование
/// родителя и обратную ссылку по одной из четырёх link-карт), поэтому
/// новый тип модели = только клиент: класс + фабрика + jsonListPaths +
/// фикстура (test/testing/model_samples.dart) + строка здесь. Ни правки
/// правил, ни матрицы, ни деплоя; kStorageProtocolVersion новый тип не
/// поднимает никогда (ломающего изменения контракта нет).
///
/// Роли манифеста: (1) debug-assert в `Model.link` - клиент и после шага 22
/// не производит связей вне манифеста (сегодня то же обеспечивал отказ
/// правил); (2) полнота по фикстурам - `test/hierarchy_manifest_test.dart`;
/// (3) общий для облака и mesh - получатель mesh-передачи валидирует
/// конверт по нему. Сторож «правила не называют имён типов, кроме 'User'» -
/// `test/firebase_rules_test.dart`.
///
/// Ключ — тип ребёнка, значения — допустимые типы родителя: «`'Domain':
/// ['User', …]`» читается как «Domain лежит ребёнком под User (и других
/// перечисленных родителях)». Пользователь — корень иерархии: ключа 'User'
/// нет, он никогда не бывает чьим-то ребёнком. Новый тип связывается через
/// `children` (домен пользователя - `domainsIds`); новая link-карта -
/// изменение контракта хранилища (правила + матрица + деплой).
const Map<String, List<String>> kAllowedParentTypes = {
  'Domain': ['User'],
  'TaskList': ['User', 'Domain', 'Project'],
  'Task': ['Domain', 'TaskList'],
  'Project': ['Domain'],
  'TimelineEvent': ['Domain'],
  'FatigueState': ['User', 'Domain'],
  'MoodState': ['User', 'Domain'],
  'SleepState': ['User', 'Domain'],
  'HungerState': ['User', 'Domain'],
  'LifePhaseState': ['User', 'Domain'],
  'ContactList': ['User'],
  'Contact': ['ContactList'],
  'MemberProfile': ['Domain'],
  'ThoughtInbox': ['Domain'],
  'RawThought': ['ThoughtInbox'],
};

/// Разрешена ли связь «ребёнок [childType] под родителем [parentType]».
bool canLink({required String parentType, required String childType}) =>
    kAllowedParentTypes[childType]?.contains(parentType) ?? false;
