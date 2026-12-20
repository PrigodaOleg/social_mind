// Сверка таблицы пар «тип родителя -> тип ребёнка» из правил RTDB
// (database/database.rules.json, .validate узла models/$mid/parents/$pid)
// с манифестом kAllowedParentTypes (lib/repository/models/hierarchy.dart) —
// единственным источником перечня. Расхождение ловится до деплоя: пара,
// которой нет в правилах, роняет весь батч синка permission-denied (так
// терялись события таймлайна, статусы и пара ContactList -> Contact).
import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:kinnee/repository/models/models.dart';

import 'testing/demo_graph.dart';

void main() {
  // Directory.current — корень пакета (domains/client) при `flutter test`.
  final rulesFile = File('database/database.rules.json');
  final prepareScript = File('tool/prepare_firebase_rules.py');

  // Файл правил — не строгий JSON (комментарии // и literal-переводы строк
  // внутри строковых значений): санитизируем тем же скриптом, что и
  // firebase_rules_test.dart.
  final tmpDir = Directory.systemTemp.createTempSync('rules_pairs_test');
  final sanitizedPath = '${tmpDir.path}/rules.json';
  tearDownAll(() {
    tmpDir.deleteSync(recursive: true);
  });

  Map<String, dynamic> sanitizedRules() {
    final sanitized = Process.runSync(
        'python3', [prepareScript.path, rulesFile.path, sanitizedPath]);
    expect(sanitized.exitCode, 0,
        reason: 'prepare_firebase_rules.py must succeed: ${sanitized.stderr}');
    return (jsonDecode(File(sanitizedPath).readAsStringSync())
        as Map<String, dynamic>)['rules'] as Map<String, dynamic>;
  }

  String parentsValidate() =>
      ((((sanitizedRules()['models'] as Map<String, dynamic>)['\$mid']
                  as Map<String, dynamic>)['parents'] as Map<String, dynamic>)['\$pid']
              as Map<String, dynamic>)['.validate']
          .toString();

  /// Пары «родитель->ребёнок» из дизъюнкции `.validate`. Значение связи
  /// `newData.val()` — тип РОДИТЕЛЯ; блок — от «newData.val() == '<тип
  /// родителя>'» до следующего такого маркера, внутри блока проверки
  /// собственного типа модели: «child('type').val() == '<тип ребёнка>'».
  Set<String> pairsFromRules(String validate) {
    final parentRe = RegExp("newData\\.val\\(\\)\\s*==\\s*'([A-Za-z]+)'");
    final childRe =
        RegExp("child\\('type'\\)\\.val\\(\\)\\s*==\\s*'([A-Za-z]+)'");
    final pairs = <String>{};
    final markers = parentRe.allMatches(validate).toList();
    expect(markers, isNotEmpty, reason: 'таблица пар не найдена в правилах');
    for (var i = 0; i < markers.length; i++) {
      final parentType = markers[i].group(1)!;
      final end =
          i + 1 < markers.length ? markers[i + 1].start : validate.length;
      final segment = validate.substring(markers[i].end, end);
      final childMatches = childRe.allMatches(segment).toList();
      expect(childMatches, isNotEmpty,
          reason: "блок родителя '$parentType' не содержит ни одного ребёнка");
      for (final m in childMatches) {
        pairs.add('$parentType->${m.group(1)}');
      }
    }
    return pairs;
  }

  Set<String> pairsFromManifest() => {
        for (final entry in kAllowedParentTypes.entries)
          ...entry.value.map((parent) => '$parent->${entry.key}'),
      };

  String fmt(Iterable<String> pairs) => (pairs.toList()..sort()).join(', ');

  test('манифест и таблица правил совпадают множествами', () {
    final fromRules = pairsFromRules(parentsValidate());
    final fromManifest = pairsFromManifest();

    final missingInRules = fromManifest.difference(fromRules);
    final extraInRules = fromRules.difference(fromManifest);

    expect(missingInRules, isEmpty,
        reason: 'пары манифеста, которых нет в правилах: ${fmt(missingInRules)}\n'
            'вставьте в .validate узла models/\$mid/parents/\$pid:\n'
            '${buildParentsValidateExpression()}');
    expect(extraInRules, isEmpty,
        reason: 'пары правил, которых нет в манифесте: ${fmt(extraInRules)}\n'
            'добавьте их в kAllowedParentTypes '
            '(lib/repository/models/hierarchy.dart)');
  });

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
}
