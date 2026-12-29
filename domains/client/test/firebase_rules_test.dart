
// Unit tests for the Firebase RTDB rules file.
//
// The production rules file
// (database/database.rules.json) contains
// // comments and literal newlines inside string values, which the Firebase
// CLI and the RTDB emulator cannot parse (the emulator silently falls back to
// fully permissive rules in that case). tool/prepare_firebase_rules.py
// produces a sanitized strict-JSON copy. These tests make sure the sanitized
// rules stay parseable and keep the invariants the client relies on, so that
// deploying them (see tool/check_rules_backward_compatibility.py and the
// firebase-rules-compat CI job) cannot silently break the app.
import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:kinnee/repository/repository.dart';

void main() {
  // Directory.current is the package root (domains/client) when running
  // `flutter test`.
  final rulesFile = File(
      'database/database.rules.json');
  final prepareScript = File('tool/prepare_firebase_rules.py');

  // tool/prepare_firebase_rules.py prints a status line to stdout, so the
  // sanitized output is written to a temp file instead of /dev/stdout.
  final tmpDir = Directory.systemTemp.createTempSync('firebase_rules_test');
  final sanitizedPath = '${tmpDir.path}/rules.json';
  tearDownAll(() {
    tmpDir.deleteSync(recursive: true);
  });

  ProcessResult runSanitize() => Process.runSync('python3', [
        prepareScript.path,
        rulesFile.path,
        sanitizedPath,
      ]);

  test('rules file exists', () {
    expect(rulesFile.existsSync(), isTrue,
        reason: 'rules file must exist at '
            'database/database.rules.json');
    expect(prepareScript.existsSync(), isTrue,
        reason: 'tool/prepare_firebase_rules.py must exist');
  });

  test('sanitized rules are valid JSON with a top-level "rules" node', () {
    final sanitized = runSanitize();
    expect(sanitized.exitCode, 0,
        reason: 'prepare_firebase_rules.py must succeed: '
            '${sanitized.stderr}');
    final decoded = jsonDecode(File(sanitizedPath).readAsStringSync())
        as Map<String, dynamic>;
    expect(decoded, contains('rules'));
    final rules = decoded['rules'] as Map<String, dynamic>;
    expect(rules, isNotEmpty);
  });

  test('sanitized rules keep the client-critical nodes and invariants', () {
    final sanitized = runSanitize();
    expect(sanitized.exitCode, 0, reason: 'sanitize must succeed');
    final rules = (jsonDecode(File(sanitizedPath).readAsStringSync())
        as Map<String, dynamic>)['rules'] as Map<String, dynamic>;

    // The client reads/writes these paths (see
    // lib/remote_storage/firebase_realtime_database.dart).
    for (final node in ['models', 'registries']) {
      expect(rules.keys, contains(node),
          reason: 'rules must cover the "$node" subtree');
    }
    final registries = rules['registries'] as Map<String, dynamic>;
    expect(registries.keys, contains('\$rid'),
        reason: 'registries must be parameterized by \$rid');
    final rid = registries['\$rid'] as Map<String, dynamic>;
    expect(rid.keys, contains('transactions'),
        reason: 'registries/\$rid must contain transactions');

    // Transactions are sequential: $tidx must be validated against the
    // registry's lastIdx counter (the client's transaction log protocol).
    final transactions = rid['transactions'] as Map<String, dynamic>;
    expect(transactions.keys, contains('\$tidx'),
        reason: 'transactions must be parameterized by \$tidx');
    final tidx = transactions['\$tidx'] as Map<String, dynamic>;
    final validate = tidx['.validate'].toString();
    expect(validate, contains('lastIdx'),
        reason: 'transaction validation must reference the registry lastIdx '
            'counter');

    // Models belong to a registry and are created through the transaction
    // log (changes/$mid must exist in the referenced transaction).
    final models = rules['models'] as Map<String, dynamic>;
    expect(models.keys, contains('\$mid'),
        reason: 'models must be parameterized by \$mid');
    final modelsValidate =
        (models['\$mid'] as Map<String, dynamic>)['.validate'].toString();
    expect(modelsValidate, contains('registryId'),
        reason: 'model validation must tie the model to a registry');
    expect(modelsValidate, contains('transactions'),
        reason: 'model validation must require the creating transaction to '
            'exist in the registry log');

    // Auth is enforced for every write: the root .validate requires an
    // authenticated user (see the root rule in the rules file).
    final rootValidate = rules['.validate'];
    expect(rootValidate, isNotNull, reason: 'root .validate rule must exist');
    expect(rootValidate.toString(), contains('auth'),
        reason: 'root .validate must depend on auth');
  });

  // Шаг 22 («конверт без типов»): правила кодируют доступ и форму конверта,
  // а не схему типов. Единственное имя типа модели в правилах - 'User' -
  // граница владения (модель пользователя пишет только владелец, прежний и
  // новый type). Таблица пар «тип родителя -> тип ребёнка» ушла из правил:
  // новый тип модели = только клиент (манифест kAllowedParentTypes +
  // debug-assert Model.link + фабрика), ни правки правил, ни деплоя.
  test('rules name exactly one model type: User (the ownership boundary)', () {
    final sanitized = runSanitize();
    expect(sanitized.exitCode, 0, reason: 'sanitize must succeed');
    final rules = (jsonDecode(File(sanitizedPath).readAsStringSync())
        as Map<String, dynamic>)['rules'] as Map<String, dynamic>;

    // Имена типов в правилах - литералы сравнения '[!=]= \'Имя\'' в
    // выражениях узла models (записи приглашений и маркера схемы - строки
    // в нижнем регистре и вне models, их не касаемся).
    final found = <String, List<String>>{};
    void scan(Map<String, dynamic> node, String path) {
      node.forEach((key, value) {
        if (key.startsWith('.')) {
          if (value is String) {
            for (final m
                in RegExp(r"[!=]=\s*'([A-Za-z][A-Za-z0-9]*)'")
                    .allMatches(value)) {
              found.putIfAbsent(m.group(1)!, () => []).add('$path/$key');
            }
          }
        } else if (value is Map<String, dynamic>) {
          scan(value, '$path/$key');
        }
      });
    }

    scan(rules['models'] as Map<String, dynamic>, 'models');
    expect(
      found.keys.toSet(),
      {'User'},
      reason: 'rules must not encode the model type schema - the only type '
          'name allowed is \'User\' (the ownership boundary): $found',
    );
    // Граница владения жива: и прежний, и новый type проверяются по
    // владельцу.
    final models = rules['models'] as Map<String, dynamic>;
    final write = (models['\$mid'] as Map<String, dynamic>)['.write']
        .toString();
    expect(write, contains("data.child('type').val() != 'User'"));
    expect(write, contains("newData.child('type').val() == 'User'"),
        reason: 'the owner may replace a squatted model on his own uid path '
            'with his User model');
    // Форма конверта: type обязателен и ограничен.
    final validate = (models['\$mid'] as Map<String, dynamic>)['.validate']
        .toString();
    expect(validate, contains("hasChildren(['id', 'type'])"));
    expect(validate, contains("child('type').isString()"));
    expect(validate, contains("child('type').val().length <= 64"));
    // Обратные ссылки - только по четырём замороженным link-картам.
    final parents = ((models['\$mid'] as Map<String, dynamic>)['parents']
            as Map<String, dynamic>)['\$pid'] as Map<String, dynamic>;
    for (final link in ['children', 'domainsIds', 'tasks', 'contactList']) {
      expect(parents['.validate'].toString(), contains("hasChild('$link')"),
          reason: 'the frozen link-map $link must stay in parents/$pid');
    }
  });

  // Доступ по путям (16.12.2026). До 31.12.2026 корневые .read/.write были
  // открыты по времени («бета-окно»): после этой даты любая запись и любое
  // чтение закрывались бы целиком. Доступ выдают только правила на путях;
  // поведенческие проверки (кто что может) - в
  // tool/check_rules_backward_compatibility.py на эмуляторе.
  Map<String, dynamic> sanitizedRules() {
    final sanitized = runSanitize();
    expect(sanitized.exitCode, 0, reason: 'sanitize must succeed');
    return (jsonDecode(File(sanitizedPath).readAsStringSync())
        as Map<String, dynamic>)['rules'] as Map<String, dynamic>;
  }

  test('root stays closed: no time-based catch-all access', () {
    final rules = sanitizedRules();
    expect(rules['.read'], false, reason: 'root .read must be closed');
    expect(rules['.write'], false, reason: 'root .write must be closed');
    expect(rules['.validate'].toString(), contains('auth'),
        reason: 'every write still requires an app account');
  });

  test('schema marker node: monotonic integer version, no deletion', () {
    // Замок схемы (шаг 10): клиент читает schema/version до первой записи;
    // «слишком новое» хранилище он ставит на паузу сам. Форма записи
    // ограничена правилами (деплой раньше клиента): целое >= 1, не ниже
    // стоящей версии, БЕЗ ПОТОЛКА СВЕРХ kStorageProtocolVersion - иначе
    // любой аккаунт приложения ставил бы всем клиентам персистентную паузу
    // (DoS-ревью #199). Подъём версии - деплой-акт: этот инвариант заставляет
    // править потолок правил в том же PR, где растёт kStorageProtocolVersion.
    final rules = sanitizedRules();
    expect(rules.keys, contains('schema'),
        reason: 'the schema marker node must exist');
    final schema = rules['schema'] as Map<String, dynamic>;
    final write = schema['.write'].toString();
    expect(write, contains('newData.exists()'),
        reason: '.validate is not checked on null writes - deletion must be '
            'denied by .write');
    expect(write, contains('newData.child(\'version\').val() >= data.child(\'version\').val()'),
        reason: 'downgrading the marker must be denied');
    // Потолок = текущая версия контракта клиента (единый источник - Dart).
    expect(
      write,
      contains("newData.child('version').val() <= $kStorageProtocolVersion"),
      reason: 'the rules must cap the writable version at '
          'kStorageProtocolVersion ($kStorageProtocolVersion) - raising the '
          'version is a deploy act (rules first, then the app release)',
    );
    final versionValidate = ((schema['version'] as Map<String, dynamic>)['.validate']
            as String)
        .toString();
    expect(versionValidate, contains('isNumber'));
    expect(versionValidate, contains('>= 1'),
        reason: 'the version is a positive integer');
  });

  test('every rule expression has balanced parentheses', () {
    // Эмулятор отвергает файл правил целиком из-за одной лишней скобки
    // (missed ; before statement) - и молча fallback'ит на permissive.
    // Скобки внутри строковых литералов не считаются.
    final rules = sanitizedRules();
    bool balanced(String expression) {
      var depth = 0;
      var inString = false;
      for (final ch in expression.split('')) {
        if (ch == "'") inString = !inString;
        if (inString) continue;
        if (ch == '(') depth++;
        if (ch == ')') depth--;
        if (depth < 0) return false;
      }
      return depth == 0;
    }

    void check(Map<String, dynamic> node, String path) {
      for (final entry in node.entries) {
        if (entry.key.startsWith('.')) {
          final value = entry.value;
          if (value is String) {
            expect(balanced(value), isTrue,
                reason: 'unbalanced parentheses in $path/${entry.key}');
          }
        } else if (entry.value is Map<String, dynamic>) {
          check(entry.value as Map<String, dynamic>, '$path/${entry.key}');
        }
      }
    }

    check(rules, '');
  });

  test('every path the client uses has its own access rule', () {
    final rules = sanitizedRules();
    // Чтение и запись моделей/реестров - любой аккаунт приложения (структуру
    // и связи проверяет .validate); модель пользователя пишет только владелец.
    for (final node in ['models', 'registries']) {
      final nodeRules = rules[node] as Map<String, dynamic>;
      final access =
          (nodeRules['\$rid'] ?? nodeRules['\$mid']) as Map<String, dynamic>;
      expect(access['.read'].toString(), contains('auth'),
          reason: '$node read must depend on auth');
      expect(access['.write'].toString(), contains('auth'),
          reason: '$node write must depend on auth');
    }
    final userWrite = ((rules['models'] as Map<String, dynamic>)['\$mid']
        as Map<String, dynamic>)['.write'].toString();
    expect(userWrite, contains("'User'"));
    expect(userWrite, contains(r"$mid + '@a.aa' == auth.token.email"),
        reason: 'a user model is written by its owner only');
    // И прежний, и новый тип: иначе чужую модель перезаписывают с другим
    // type (обход правила владельца).
    expect(userWrite, contains("data.child('type').val() != 'User'"));
    expect(userWrite, contains("newData.child('type').val()"));

    // push_tokens/<uid>, notification_rules/<uid> - владелец.
    for (final node in ['push_tokens', 'notification_rules']) {
      final owner = (rules[node] as Map<String, dynamic>)['\$uid']
          as Map<String, dynamic>;
      expect(owner['.read'].toString(), contains(r"$uid + '@a.aa'"),
          reason: '$node read is owner-only');
      expect(owner['.write'].toString(), contains(r"$uid + '@a.aa'"),
          reason: '$node write is owner-only');
    }
    // push_intents - пишут авторизованные, читает только релей (Admin SDK).
    final intents = (rules['push_intents'] as Map<String, dynamic>)['\$id']
        as Map<String, dynamic>;
    expect(intents['.read'], false, reason: 'push intents are not for clients');
    expect(intents['.write'].toString(), contains('auth'));
    expect(intents['.validate'].toString(), contains('targetUid'));

    // invitations/by-user/<uid> - инбокс читает владелец.
    final inbox =
        (rules['invitations'] as Map<String, dynamic>)['by-user']
            as Map<String, dynamic>;
    expect((inbox['\$uid'] as Map<String, dynamic>)['.read'].toString(),
        contains(r"$uid + '@a.aa'"));
    // invitations/<id> - автор, адресат и участники домена приглашения.
    final invitation = (rules['invitations'] as Map<String, dynamic>)['\$iid']
        as Map<String, dynamic>;
    for (final kind in ['.read', '.write']) {
      final rule = invitation[kind].toString();
      expect(rule, contains('originatorId'), reason: kind);
      expect(rule, contains('inviteeId'), reason: kind);
      expect(rule, contains('participantsIds'), reason: kind);
    }
    // Доступ к существующему приглашению - по данным в базе, а не по newData
    // (иначе приглашение захватывают, зная id); автор неизменен.
    expect(invitation['.write'].toString(), contains('data.exists()'));
    expect(invitation['.write'].toString(),
        contains("data.child('originatorId').val() == newData.child('originatorId').val()"));
    // Автор записи в чужом инбоксе неизменен.
    final inboxRecord = ((rules['invitations'] as Map<String, dynamic>)['by-user']
            as Map<String, dynamic>)['\$uid'] as Map<String, dynamic>;
    expect((inboxRecord['\$iid'] as Map<String, dynamic>)['.write'].toString(),
        contains("data.child('originatorId').val() == newData.child('originatorId').val()"));
  });
}
