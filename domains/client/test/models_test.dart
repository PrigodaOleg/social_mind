import 'package:flutter_test/flutter_test.dart';
import 'package:kinnee/repository/models/models.dart';


void main() {
  group('JsonHelper', () {
    test('set deep field in map and read it back', () {
      Map<String, dynamic> map = {};
      map.setDeep('1.2.3', 4);
      expect(map.getDeep('1.2.3'), 4);
    });
    test('overwrite existing nested values', () {
      Map<String, dynamic> map = {'a': <String, dynamic>{'b': <String, dynamic>{'c': 1}}};
      map.setDeep('a.b.c', 2);
      expect(map.getDeep('a.b.c'), 2);
    });
    test('overwrite existing nested values with new structure', () {
      Map<String, dynamic> map = {'a': <String, dynamic>{'b': 1}};
      map.setDeep('a.b.c.d', 2);
      expect(map.getDeep('a.b.c.d'), 2);
    });
    test('overwrite with null', () {
      Map<String, dynamic> map = {'a': <String, dynamic>{'b': 1}};
      map.setDeep('a.b', null);
      expect(map.getDeep('a.b'), null);
    });
    test('overwrite with other type', () {
      Map<String, dynamic> map = {'a': <String, dynamic>{'b': 1}};
      map.setDeep('a.b', 'string');
      expect(map.getDeep('a.b'), 'string');
    });
    test('write other structure', () {
      Map<String, dynamic> map = {'a': <String, dynamic>{'b': 1}};
      map.setDeep('a.c', 2);
      expect(map.getDeep('a.c'), 2);
    });    test('overwrite second time', () {
      Map<String, dynamic> map = {'a': <String, dynamic>{'b': 1}};
      map.setDeep('a.b', 2);
      map.setDeep('a.b', 3);
      expect(map.getDeep('a.b'), 3);
    });
  });

  group('Task', () {
    test('copyWith sets executorId and keeps links', () {
      final list = TaskList(id: 'list-1', title: 'Список');
      final task = Task(title: 'Купить хлеб', originatorId: 'user-1');
      list.addTask(task);
      final updated = task.copyWith(executorId: 'user-2');
      expect(updated.executorId, 'user-2');
      // Связь со списком переносится копией (copyWithLinks) - иначе задача
      // сохранится как сирота в хранилище юзера, и вторая сторона не увидит
      // ни задачу, ни смену исполнителя (кейс e2e acquaintance).
      expect(updated.parents['list-1'], 'TaskList');
      expect(updated.title, 'Купить хлеб');
    });
    test('copyWith does not mutate original', () {
      final task = Task(title: 'T', originatorId: 'u1', executorId: 'u2');
      task.copyWith(executorId: '');
      expect(task.executorId, 'u2');
    });
    test('toJson/fromJson roundtrip keeps executor fields', () {
      final task = Task(
        title: 'T',
        originatorId: 'u1',
        executorId: 'u2',
        dueAt: DateTime(2026, 12, 20, 18),
        participantIds: ['u2', 'u3'],
      );
      final restored = Task.fromJson(task.toJson());
      expect(restored.executorId, 'u2');
      expect(restored.originatorId, 'u1');
      expect(restored.dueAt, DateTime(2026, 12, 20, 18));
      // Исполнитель попадает в участников (шторка деталей, PR #102) -
      // без этого карточка не встанет на нить исполнителя в групповом виде.
      expect(restored.participantIds, ['u2', 'u3']);
    });
    test('executorId defaults to empty', () {
      final task = Task(originatorId: 'u1');
      expect(task.executorId, '');
    });
    test('fromJson accepts RTDB sparse participantIds (map form)', () {
      // RTDB хранит списки с дырками словарём {id: ''}: раньше
      // List.from(map) бросал «_Map is not a subtype of Iterable» и
      // чтение модели падало (prod: задача 1e8272ad).
      final json = Task(
        title: 'T',
        originatorId: 'u1',
        participantIds: ['u1', 'u2'],
      ).toJson();
      json['participantIds'] = {'u1': '', 'u2': ''};
      final restored = Task.fromJson(json);
      expect(restored.participantIds, ['u1', 'u2']);
      // Совсем отсутствующее поле - пустой список
      json.remove('participantIds');
      expect(Task.fromJson(json).participantIds, isEmpty);
    });
  });
}