import 'package:flutter_test/flutter_test.dart';
import 'package:kinnee/remote_storage/remote_storage.dart' as rs;
import 'package:kinnee/repository/models/models.dart';

/// Фикстуры формы JSON: экземпляр каждого типа фабрики со ВСЕМИ list-полями
/// (включая вложенные объекты - notificationPolicy: по умолчанию он null, и
/// его списки иначе выпадут из формы). Новый тип в фабрике без фикстуры роняет
/// тест: декларация list-путей не может быть забыта молча.
final _samples = <String, Model>{
  'Domain': Domain(
    originatorId: 'u1',
    participantsIds: ['u1', 'u2'],
    observersIds: ['u3'],
    notificationPolicy: NotificationPolicy(
      allowedDomainIds: {'d1', 'd2'},
      allowedUserIds: {'u1', 'u2'},
    ),
  ),
  'User': User(name: 'n', domainsIds: ['d1', 'd2'])
    ..domainStorages['d1'] = 'FirebaseRealtimeDatabase',
  'Task': Task(originatorId: 'u1', participantIds: ['u1', 'u2'])
    ..notificationPolicy = NotificationPolicy(allowedDomainIds: {'d1', 'd2'}),
  'TaskList': TaskList(),
  'ContactList': ContactList(originatorId: 'u1', contactList: ['k1', 'k2']),
  'Contact': Contact(userId: 'u1'),
  'MemberProfile': MemberProfile(userId: 'u1'),
  'Invitation': Invitation(originatorId: 'u1'),
  'TimelineEvent': TimelineEvent(participantIds: ['u1', 'u2'])
    ..notificationPolicy = NotificationPolicy(allowedUserIds: {'u1', 'u2'}),
  'FatigueState': FatigueState()..sharedDomainIds = ['d1', 'd2'],
  'MoodState': MoodState()..sharedDomainIds = ['d1', 'd2'],
  'SleepState': SleepState()..sharedDomainIds = ['d1', 'd2'],
  'HungerState': HungerState()..sharedDomainIds = ['d1', 'd2'],
  'LifePhaseState': LifePhaseState()..sharedDomainIds = ['d1', 'd2'],
};

/// Словарь-формы, в которых хранилище может вернуть список.
final _forms = <String, Object? Function(List<Object?> list)>{
  'marker ""': (list) => {for (final v in list) '$v': ''},
  'marker true': (list) => {for (final v in list) '$v': true},
  // Транспорт пишет вложенные списки массивами; после удалений RTDB читает
  // их словарём с числовыми ключами.
  'holed array': (list) => {
    for (var i = 0; i < list.length; i++) '${i * 2}': list[i],
  },
};

/// Удаляет ключ по пути (см. [_withPath]).
const _absent = Object();

/// Все list-пути формы JSON (через '.'), рекурсивно по значению.
Set<String> _listPaths(dynamic value, [String prefix = '']) {
  final paths = <String>{};
  if (value is! Map) return paths;
  value.forEach((key, child) {
    final path = prefix.isEmpty ? '$key' : '$prefix.$key';
    if (child is List) {
      paths.add(path);
    } else {
      paths.addAll(_listPaths(child, path));
    }
  });
  return paths;
}

/// Копия [json] со значением-списком по [path], пропущенным через [convert]:
/// список заменяется результатом, [_absent] - ключ удаляется. Вдоль пути узлы
/// копируются, исходник не мутируется.
Map<String, dynamic> _withPath(
  Map<String, dynamic> json,
  String path,
  Object? Function(List<Object?> list) convert,
) {
  final segments = path.split('.');
  Map<String, dynamic> rewrite(Map<String, dynamic> node, int depth) {
    final result = Map<String, dynamic>.from(node);
    final key = segments[depth];
    if (depth < segments.length - 1) {
      final nested = result[key];
      if (nested is Map) {
        result[key] = rewrite(Map<String, dynamic>.from(nested), depth + 1);
      }
      return result;
    }
    final converted =
        result[key] is List ? convert(result[key] as List) : null;
    if (converted == _absent) {
      result.remove(key);
    } else {
      result[key] = converted;
    }
    return result;
  }

  return rewrite(json, 0);
}

/// Значение по [path] (через '.') или null, если пути нет.
Object? _at(Map<String, dynamic> json, String path) {
  Object? current = json;
  for (final segment in path.split('.')) {
    if (current is! Map || !current.containsKey(segment)) return null;
    current = current[segment];
  }
  return current;
}

void main() {
  final factories = rs.FirebaseStorage().models;

  test('every factory type has a sample of its JSON form, and vice versa', () {
    expect(factories.keys.toSet(), _samples.keys.toSet());
  });

  test('declared list paths are exactly the lists of the model JSON form', () {
    for (final entry in factories.entries) {
      final lists = _listPaths(_samples[entry.key]!.toJson());
      expect(entry.value.jsonListPaths.toSet(), lists, reason: entry.key);
    }
  });

  for (final form in _forms.entries) {
    test('every model reads its lists when stored as ${form.key}', () {
      for (final entry in factories.entries) {
        final sample = _samples[entry.key]!;
        var json = sample.toJson();
        for (final path in entry.value.jsonListPaths) {
          json = _withPath(json, path, form.value);
        }
        final model = entry.value(
          rs.normalizeRemoteLists(json, entry.value.jsonListPaths),
        );
        expect(model.toJson(), sample.toJson(), reason: entry.key);
      }
    });
  }

  test('an absent list reads as empty', () {
    for (final entry in factories.entries) {
      for (final path in entry.value.jsonListPaths) {
        final json = _withPath(
          _samples[entry.key]!.toJson(),
          path,
          (_) => _absent,
        );
        final model = entry.value(
          rs.normalizeRemoteLists(json, entry.value.jsonListPaths),
        );
        final value = _at(model.toJson(), path);
        expect(
          value == null || (value is List && value.isEmpty),
          isTrue,
          reason: '${entry.key}: $path',
        );
      }
    }
  });
}
