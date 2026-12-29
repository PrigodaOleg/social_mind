import 'package:flutter_test/flutter_test.dart';
import 'package:kinnee/repository/models/models.dart';

import 'testing/memory_local_storage.dart';

// Зеркало confirmHistoryQueueHead в каноническом стабе (шаг 57, R2):
// no-op по умолчанию маскирует отсутствующее зеркало - здесь те же сценарии
// A1-A5, что в test/local_database_test.dart (группа «partial window») на
// реальном Isar, только на historyQueue/modelsMap стаба. Обе канонические
// реализации проверяются одними сценариями.

void main() {
  group('MemoryLocalStorage.confirmHistoryQueueHead (mirror of Isar)', () {
    test('B1: isolation - bases of other models are byte-in-byte the same',
        () async {
      final storage = MemoryLocalStorage();
      final a0 = User(id: 'a', name: 'a0');
      final l0 = User(id: 'l', name: 'l0');
      await storage.storeItems({'a': a0, 'l': l0});
      final l1 = User(id: 'l', name: 'l1');
      await storage.storeItem(l1);

      // Окно: правка a отправлена, правка l удержана.
      final baseBefore = storage.historyQueue['l'];
      storage.confirmHistoryQueueHead(['a']);

      // I6: подтверждение не трогает строки удержанной модели.
      expect(identical(storage.historyQueue['l'], baseBefore), isTrue);
      expect((storage.historyQueue['l'] as User?)?.name, 'l0',
          reason: 'база удержанной правки остаётся состоянием ДО правки');
      expect((storage.historyQueue['a'] as User?)?.name, 'a0',
          reason: 'a не подтверждена - её база тоже не тронута');
    });

    test('B2: new model - after storeItems and confirm base is the sent state',
        () async {
      final storage = MemoryLocalStorage();
      final n0 = User(id: 'n', name: 'n0');
      await storage.storeItem(n0); // создание - база окна
      final n1 = User(id: 'n', name: 'n1'); // success-path (слитое)
      await storage.storeItems({'n': n1});
      storage.confirmHistoryQueueHead(['n']);

      // I3: база следующего окна - отправленное состояние.
      expect((storage.historyQueue['n'] as User?)?.name, 'n1');
      expect(storage.getNextItemsFromHistoryQueue()['n']?.name, 'n1');
    });

    test('B3: deleted model - queue row is dropped (I8)', () async {
      final storage = MemoryLocalStorage();
      final d0 = User(id: 'd', name: 'd0');
      await storage.storeItem(d0);
      expect(storage.historyQueue.containsKey('d'), isTrue);
      await storage.deleteItem('d');
      storage.confirmHistoryQueueHead(['d']);
      expect(storage.historyQueue.containsKey('d'), isFalse,
          reason: 'мёртвая строка удалённой модели не задерживается');
      expect(storage.getNextItemsFromHistoryQueue(), isEmpty);
    });

    test('B4: after confirm the next window rebases from the confirmed state',
        () async {
      final storage = MemoryLocalStorage();
      final a0 = User(id: 'a', name: 'a0');
      await storage.storeItem(a0);
      final a1 = User(id: 'a', name: 'a1');
      await storage.storeItems({'a': a1}); // success-path
      storage.confirmHistoryQueueHead(['a']);

      // Повторная правка (S11): storeItem не переснимает базу - она остаётся
      // подтверждённым состоянием.
      final a2 = User(id: 'a', name: 'a2');
      await storage.storeItem(a2);
      expect((storage.historyQueue['a'] as User?)?.name, 'a1');
      // I4: чтение неразрушающее.
      expect(storage.getNextItemsFromHistoryQueue()['a']?.name, 'a1');
      expect(storage.getNextItemsFromHistoryQueue()['a']?.name, 'a1');
    });

    test('B5: partial confirm then edits then full clear stays consistent',
        () async {
      final storage = MemoryLocalStorage();
      final a0 = User(id: 'a', name: 'a0');
      final l0 = User(id: 'l', name: 'l0');
      await storage.storeItems({'a': a0, 'l': l0});

      // Окно: правка a отправлена (confirm), правка l удержана.
      await storage.storeItem(User(id: 'a', name: 'a1'));
      expect((storage.historyQueue['a'] as User?)?.name, 'a0');

      storage.confirmHistoryQueueHead(['a']);
      expect((storage.historyQueue['a'] as User?)?.name, 'a1',
          reason: 'подтверждённая правка стала базой следующего окна');
      expect((storage.historyQueue['l'] as User?)?.name, 'l0',
          reason: 'удержанная правка не подтверждена - база на месте');

      // Новое окно по a: база - подтверждённое состояние.
      await storage.storeItem(User(id: 'a', name: 'a2'));
      expect((storage.historyQueue['a'] as User?)?.name, 'a1');

      // Полное окно: обе базы продвигаются на pend (последние состояния).
      storage.clearHistoryQueueHead();
      expect((storage.historyQueue['a'] as User?)?.name, 'a2');
      expect((storage.historyQueue['l'] as User?)?.name, 'l0',
          reason: 'l не редактировалась в окне - её база и так актуальна');

      // Очередь стаба - карта баз (без индексов окна: сброс счётчиков -
      // семантика Isar, покрыта тестом A5 на реальном Isar). После полного
      // окна новая правка базу не переснимает.
      storage.clearHistoryQueueHead();
      await storage.storeItem(User(id: 'a', name: 'a3'));
      expect((storage.historyQueue['a'] as User?)?.name, 'a2',
          reason: 'база - состояние до правки (a2)');
    });

    test('B6: confirm with unknown id or empty list is a no-op', () async {
      final storage = MemoryLocalStorage();
      final a0 = User(id: 'a', name: 'a0');
      await storage.storeItem(a0);
      storage
        ..confirmHistoryQueueHead(['unknown'])
        ..confirmHistoryQueueHead(const <String>[]);
      expect((storage.historyQueue['a'] as User?)?.name, 'a0');
      expect(() => storage.confirmHistoryQueueHead(['unknown']), returnsNormally);
    });
  });
}
