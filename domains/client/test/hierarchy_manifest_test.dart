// Шаг 22 («конверт без типов»): таблица пар «тип родителя -> тип ребёнка»
// ушла из правил RTDB - манифест kAllowedParentTypes стал КЛИЕНТСКИМ:
// debug-assert в Model.link (клиент и после шага 22 не производит связей
// вне манифеста) плюс эти тесты. Правила обратные ссылки по типам больше
// не проверяют; сторож «правила не называют имён типов, кроме 'User'» -
// test/firebase_rules_test.dart.
//
// Полнота манифеста: тип фабрик, у которого бывают parents (фикстуры
// test/testing/model_samples.dart), обязан быть объявлен в манифесте, а
// каждая подсказка родителя фикстуры - входить в его перечень. Новый тип
// модели = класс + фабрика + jsonListPaths + фикстура + строка манифеста;
// ни правил, ни матрицы, ни деплоя.
import 'package:flutter_test/flutter_test.dart';
import 'package:kinnee/local_storage/local_storage.dart';
import 'package:kinnee/remote_storage/remote_storage.dart' as rs;
import 'package:kinnee/repository/models/models.dart';

import 'testing/demo_graph.dart';
import 'testing/model_samples.dart';

void main() {
  test('сид demo_graph не создаёт связей вне манифеста', () {
    final models = buildDemoGraph('user-demo');
    final found = <String>{};
    final violations = <String>[];
    for (final model in models) {
      for (final entry in model.parents.entries) {
        final pair = '${entry.value}->${model.type}';
        found.add(pair);
        if (!canLink(parentType: entry.value, childType: model.type)) {
          violations.add('$pair (модель ${model.id} под ${entry.key})');
        }
      }
    }
    expect(found, isNotEmpty, reason: 'в сиде не нашлось ни одной связи parents');
    expect(violations, isEmpty,
        reason: 'связи сида вне манифеста: ${violations.join('; ')}');
  });

  test('тип фабрик с parents в фикстуре объявлен в манифесте', () {
    // Обе таблицы фабрик - локальная и транспортная - знают одни и те же
    // типы; сверяем манифест с каждой, чтобы расхождение таблиц не прятало
    // необъявленный тип.
    final localTypes = IsarStorage().models.keys.toSet();
    final remoteTypes = rs.FirebaseStorage().models.keys.toSet();
    expect(localTypes, remoteTypes,
        reason: 'таблицы фабрик LocalStorage и RemoteStorage расходятся');

    final violations = <String>[];
    for (final entry in samples.entries) {
      final type = entry.value.type;
      if (entry.value.parents.isEmpty) continue; // не бывает ребёнком
      if (!kAllowedParentTypes.containsKey(type)) {
        violations.add(
            '$type несёт parents в фикстуре, но не объявлен в '
            'kAllowedParentTypes (lib/repository/models/hierarchy.dart)');
        continue;
      }
      for (final hint in entry.value.parents.values) {
        if (!kAllowedParentTypes[type]!.contains(hint)) {
          violations.add(
              'фикстура $type под \'$hint\': родитель вне манифеста '
              '(kAllowedParentTypes[\'$type\'])');
        }
      }
    }
    expect(violations, isEmpty, reason: violations.join('\n'));
  });

  test('User ребёнком не бывает', () {
    // Пользователь - корень иерархии: ключа 'User' в манифесте нет и быть
    // не должно (манифест может называть и типы без фабрик - задел
    // иерархии, как 'Project'; полнота в другую сторону - тестом выше).
    expect(kAllowedParentTypes.keys, isNot(contains('User')));
  });

  // Сторож link-карт (шаг 22, п. 4 чек-листа нового типа): обратные ссылки
  // на сервере живут ТОЛЬКО в четырёх замороженных link-картах
  // (children/domainsIds/tasks/contactList - правила RTDB не итерируют ключи
  // произвольных полей). Новая link-карта = изменение контракта хранилища
  // (правила + матрица + деплой) и отдельное решение; неявная карта молча
  // ломала бы записи правилами раньше, чем это заметил эмулятор.
  //
  // Карта -> типы детей, которые она умеет держать. null - любой тип
  // (универсальная children); '*' в владельцах - карта есть у любой модели.
  const linkCards = <String, Map<String, Set<String>?>>{
    'children': {'*': null},
    'domainsIds': {'User': {'Domain'}},
    'tasks': {'TaskList': {'Task'}},
    'contactList': {'ContactList': {'Contact'}},
  };

  test('каждая пара манифеста доезжает link-картой родителя', () {
    final violations = <String>[];
    for (final entry in kAllowedParentTypes.entries) {
      final childType = entry.key;
      for (final parentType in entry.value) {
        final ok = linkCards.entries.any((card) {
          final ownerOk = card.value.keys.contains('*') ||
              card.value.keys.contains(parentType);
          final childTypes = card.value['*'] ??
              card.value[parentType];
          return ownerOk &&
              (childTypes == null || childTypes.contains(childType));
        });
        if (!ok) {
          violations.add(
              '$parentType -> $childType: ни одна link-карта не держит '
              'эту пару (замороженные карты: ${linkCards.keys.join(', ')})');
        }
      }
    }
    expect(violations, isEmpty,
        reason: 'пары манифеста без link-карты: ${violations.join('; ')}');
  });

  test('типизированные link-карты прикрыты парами манифеста', () {
    // Каждая карта с ограниченным типом ребёнка обязана иметь хотя бы одну
    // пару манифеста через себя - иначе карта мертва или манифест дыряв.
    final violations = <String>[];
    for (final card in linkCards.entries) {
      final childTypes = card.value.values
          .whereType<Set<String>>()
          .expand((s) => s);
      for (final childType in childTypes) {
        final manifestParents = kAllowedParentTypes[childType];
        if (manifestParents == null) {
          violations.add(
              'link-карта ${card.key} держит $childType, но типа $childType '
              'нет в kAllowedParentTypes');
          continue;
        }
        final owners = card.value.keys
            .where((o) => o != '*' && manifestParents.contains(o));
        if (owners.isEmpty) {
          violations.add(
              'link-карта ${card.key} держит $childType, но ни один её '
              'владелец не связан с ним в kAllowedParentTypes');
        }
      }
    }
    expect(violations, isEmpty, reason: violations.join('; '));
  });

  test('фикстуры не заводят новых link-карт молча', () {
    // Map-значения в JSON моделей - кандидат в link-карты (правила не
    // итерируют ключи произвольных полей). Разрешены:
    // - link-карты (children, tasks) и parents - обратный указатель;
    // - не-карты связей: notificationPolicy/visualHint - вложенные объекты
    //   политики/оформления; models/domainStorages/approvals - карты
    //   «ключ -> адрес/голос», не связи родитель-ребёнок.
    // Новая Map-форма = осознанное решение: link-карта (правила+матрица+
    // деплой) или не-карта (внести сюда с комментарием).
    final allowed = {
      'children', // link-карта (замороженная)
      'tasks', // link-карта (замороженная)
      'parents', // обратный указатель «id -> тип»
      'notificationPolicy', // вложенный объект политики
      'visualHint', // вложенный объект оформления статуса
      'models', // Domain.models: «ключ -> адрес», не связи
      'domainStorages', // User.domainStorages: «домен -> адрес хранилища»
      'approvals', // Invitation.approvals: «участник -> голос»
    };
    final violations = <String>[];
    for (final entry in samples.entries) {
      void walk(Map<String, dynamic> json, String prefix) {
        json.forEach((key, value) {
          final path = prefix.isEmpty ? key : '$prefix.$key';
          if (value is Map) {
            if (!allowed.contains(key)) {
              violations.add('${entry.key}: Map-поле "$path" - кандидат в '
                  'link-карты вне замороженных (${allowed.join(', ')})');
            } else {
              walk(Map<String, dynamic>.from(value), path);
            }
          }
        });
      }

      walk(entry.value.toJson(), '');
    }
    expect(violations, isEmpty, reason: violations.join('\n'));
  });
}
