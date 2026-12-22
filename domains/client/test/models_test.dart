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
    test('copyWith без аргументов сохраняет capability-поля', () {
      final task = Task(
        title: 'T',
        originatorId: 'u1',
        timeRange: TimeRange(
            start: DateTime(2026, 12, 22, 10),
            end: DateTime(2026, 12, 22, 11)),
        prepBuffer: const TimeBuffer(duration: Duration(minutes: 20)),
        recoveryDuration: const Duration(minutes: 15),
        participantIds: ['u2'],
        geoPoint: const GeoPoint(lat: 55.75, lng: 37.62, label: 'Дом'),
        geoRadiusMeters: 250,
      );
      final copy = task.copyWith();
      // Дефолты конструктора (Duration.zero, 500) не должны затирать
      // значения: copyWith обязан переносить capability-поля примесей.
      expect(copy.prepBuffer?.duration, const Duration(minutes: 20));
      expect(copy.recoveryDuration, const Duration(minutes: 15));
      expect(copy.geoPoint, const GeoPoint(lat: 55.75, lng: 37.62));
      expect(copy.geoRadiusMeters, 250);
      expect(copy.participantIds, ['u2']);
      expect(copy.timeRange, task.timeRange);
    });
    test('copyWith меняет только своё поле', () {
      final task = Task(
        title: 'T',
        originatorId: 'u1',
        prepBuffer: const TimeBuffer(duration: Duration(minutes: 20)),
        recoveryDuration: const Duration(minutes: 15),
        geoPoint: const GeoPoint(lat: 55.75, lng: 37.62),
        geoRadiusMeters: 250,
      );
      final copy = task.copyWith(title: 'Другое');
      expect(copy.title, 'Другое');
      expect(copy.prepBuffer?.duration, task.prepBuffer!.duration);
      expect(copy.recoveryDuration, task.recoveryDuration);
      expect(copy.geoPoint, task.geoPoint);
      expect(copy.geoRadiusMeters, task.geoRadiusMeters);
      expect(copy.isCompleted, task.isCompleted);
    });
    test('JSON round-trip не меняется после copyWith', () {
      // Завершение чекбоксом (copyWith(isCompleted: true)) не должно
      // стирать prep-буфер и гео ни в модели, ни в сохранённом JSON.
      final task = Task(
        title: 'T',
        originatorId: 'u1',
        prepBuffer: const TimeBuffer(duration: Duration(minutes: 20)),
        recoveryDuration: const Duration(minutes: 15),
        geoPoint: const GeoPoint(lat: 55.75, lng: 37.62),
        geoRadiusMeters: 250,
      );
      final restored = Task.fromJson(task.copyWith(isCompleted: true).toJson());
      expect(restored.isCompleted, true);
      expect(restored.prepBuffer?.duration, const Duration(minutes: 20));
      expect(restored.recoveryDuration, const Duration(minutes: 15));
      expect(restored.geoPoint, const GeoPoint(lat: 55.75, lng: 37.62));
      expect(restored.geoRadiusMeters, 250);
    });
    test('notificationPolicy переживает toJson/fromJson', () {
      // Правка политики в шторке слота сохраняется штатным путём
      // (saveModels + TimelineInit) - JSON должен переносить её без потерь.
      // notificationPolicy - мутабельное поле примеси Schedulable, в
      // конструкторе Task его нет: присваивается каскадом, как в шторке.
      final task = Task(title: 'T', originatorId: 'u1')
        ..notificationPolicy = const NotificationPolicy(
          mode: NotificationMode.criticalOnly,
          allowedDomainIds: {'d1'},
          allowUrgentBreakthrough: false,
        );
      final restored = Task.fromJson(task.toJson());
      expect(restored.notificationPolicy, task.notificationPolicy);
      expect(restored.notificationPolicy?.mode, NotificationMode.criticalOnly);
      expect(restored.notificationPolicy?.allowUrgentBreakthrough, false);
    });
  });
}