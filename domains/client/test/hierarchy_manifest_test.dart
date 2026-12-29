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
}
