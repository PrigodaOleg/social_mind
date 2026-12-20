part of 'models.dart';

/// Единственный источник таблицы пар «тип родителя -> тип ребёнка» иерархии
/// моделей. Правила RTDB (`database/database.rules.json`, `.validate` узла
/// `models/$mid/parents/$pid`) обязаны разрешать ровно эти пары: сверка
/// множеств в обе стороны — `test/rules_pairs_test.dart`. Новая пара здесь
/// без строки в правилах (и наоборот) ловится тестом до деплоя.
///
/// Ключ — тип ребёнка, значения — допустимые типы родителя: «`'Domain':
/// ['User', …]`» читается как «Domain лежит ребёнком под User (и других
/// перечисленных родителях)». Пользователь — корень иерархии: ключа 'User'
/// нет, он никогда не бывает чьим-то ребёнком.
///
/// Новый тип модели в иерархии = запись здесь + строка в таблице правил +
/// сценарий в `tool/check_rules_backward_compatibility.py`.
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
};

/// Разрешена ли связь «ребёнок [childType] под родителем [parentType]».
bool canLink({required String parentType, required String childType}) =>
    kAllowedParentTypes[childType]?.contains(parentType) ?? false;

/// Готовое выражение таблицы пар для `.validate` узла
/// `models/$mid/parents/$pid` в `database/database.rules.json`: в форме
/// правил — блоки по родителю («newData.val() == '<тип родителя>'» и список
/// детей в «child('type').val()»). Используется тестом-сверкой, чтобы при
/// расхождении напечатать блок для вставки в правила.
String buildParentsValidateExpression() {
  final byParent = <String, List<String>>{};
  kAllowedParentTypes.forEach((childType, parentTypes) {
    for (final parent in parentTypes) {
      byParent.putIfAbsent(parent, () => []).add(childType);
    }
  });
  final blocks = <String>[];
  byParent.forEach((parentType, childTypes) {
    final conditions = childTypes
        .map((c) => "newData.parent().parent().child('type').val() == '$c'")
        .join('\n                       || ');
    blocks.add("(newData.val() == '$parentType'\n                   && ($conditions))");
  });
  return blocks.join('\n                  || ');
}
