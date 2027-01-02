// RFC #211 PR-1: read-примитивы холодного контура (дизайн 4.2) - реальный
// Isar (сторож истории живёт в local_database_test) и зеркало
// MemoryLocalStorage. Группы A (Isar) и B (стаб): семантика
// forEachCurrentModel / readRegistryTail / historyWindowIds.
import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:flutter/services.dart';
import 'package:kinnee/local_storage/local_storage.dart';
import 'package:kinnee/repository/models/models.dart';
import 'package:isar_plus/isar_plus.dart';

import 'testing/memory_local_storage.dart';

/// Группа на произвольном хранилище: семантика одинакова (дизайн 4.2:
/// зеркала обязательны - рассинхрон маскирует баги пакера).
void groupPrimitives(String label, Future<LocalStorage> Function() build,
    {required void Function(LocalStorage) cleanup}) {
  group('$label: read-примитивы холодного контура', () {
    late LocalStorage storage;
    setUpAll(() async {
      storage = await build();
    });
    tearDownAll(() => cleanup(storage));

    test('B1: forEachCurrentModel отдаёт только актуальные строки (idx 0)',
        () async {
      final domain = Domain(id: 'd1', originatorId: 'u1');
      await storage.storeItems({'d1': domain});
      final seen = <String, String>{};
      storage.forEachCurrentModel((id, data) => seen[id] = data);
      expect(seen.keys, contains('d1'));
      final decoded =
          jsonDecode(seen['d1']!) as Map<String, dynamic>;
      expect(decoded['type'], 'Domain');
    });

    test('B2: forEachCurrentModel отдаёт modelData-строку как хранится',
        () async {
      // Байт-стабильность для дедупа корзин (D6): строка до записи и после
      // чтения совпадает.
      final task = Task(id: 't-primitive', originatorId: 'u1');
      await storage.storeItems({'t-primitive': task});
      final before = jsonEncode(task.toJson());
      String? after;
      storage.forEachCurrentModel((id, data) {
        if (id == 't-primitive') after = data;
      });
      // Isar хранит JSON-строку; порядок ключей может отличаться - сверяем
      // структуру.
      expect(jsonDecode(after!), jsonDecode(before));
    });

    test('B3: readRegistryTail - головы и строки после курсора', () async {
      final registry = Registry(id: 'reg-p1', parentId: 'd1');
      for (var i = 0; i < 5; i++) {
        registry.addNewTransaction(Transaction.zero(
            'u1', 'change $i', 'change', ['d1'], 'd1'));
      }
      await storage.storeItems({'reg-p1': registry});

      // Реестра нет в курсорах - только голова (по дизайну).
      final empty = storage.readRegistryTail({});
      expect(empty.heads['reg-p1'], 4);
      expect(empty.tail['reg-p1'], isNull);
      expect(empty.parentIds['reg-p1'], 'd1');

      // Курсор 1 - строки 2,3,4 по возрастанию.
      final tail = storage.readRegistryTail({'reg-p1': 1});
      expect(tail.heads['reg-p1'], 4);
      expect(
          tail.tail['reg-p1']!.map((t) => t.changeDetails), ['change 2', 'change 3', 'change 4']);

      // Курсор == голове - пусто.
      final caughtUp = storage.readRegistryTail({'reg-p1': 4});
      expect(caughtUp.tail['reg-p1'] ?? const [], isEmpty);
    });

    test('B4: readRegistryTail - несколько реестров одновременно', () async {
      final other = Registry(id: 'reg-p2', parentId: 'u1');
      for (var i = 0; i < 3; i++) {
        other.addNewTransaction(
            Transaction.zero('u1', 'other $i', 'change', ['u1'], 'u1'));
      }
      await storage.storeItems({'reg-p2': other});
      final tail = storage.readRegistryTail({'reg-p1': 3, 'reg-p2': 0});
      expect(tail.heads.keys.toSet().contains('reg-p1'), isTrue);
      expect(tail.heads.keys.toSet().contains('reg-p2'), isTrue);
      expect(
          tail.tail['reg-p2']!.map((t) => t.changeDetails),
          ['other 1', 'other 2']);
      // Курсор 3 при голове 4: осталась транзакция 4.
      expect(tail.tail['reg-p1']!.map((t) => t.changeDetails), ['change 4']);
    });

    test('B5: historyWindowIds - окно истории (H/H+1)', () async {
      // Правка модели снимает cur в базу и кладёт pend.
      final domain = Domain(id: 'd-win', originatorId: 'u1');
      await storage.storeItems({'d-win': domain});
      // Новая копия той же модели: storeItems снимает старое состояние в
      // базу и кладёт новое в pend.
      await storage.storeItems({
        'd-win': Domain(id: 'd-win', originatorId: 'u1'),
      });
      final ids = storage.historyWindowIds();
      expect(ids, contains('d-win'));
      // Закрытие окна: продвинутая база остаётся строкой окна (Isar: pend ->
      // base на новом head; D8: pending-сигнал гаснет заменой pending-пака
      // следующего цикла, дедуп корзин по хэшу).
      storage.clearHistoryQueueHead();
      expect(storage.historyWindowIds(), contains('d-win'));
      // Актуальная копия при этом цела.
      final cur = await storage.getItem(id: 'd-win') as Domain?;
      expect(cur?.id, 'd-win');
    });
  });
}

void main() {
  // Группа A: реальный Isar (тот же рецепт, что local_database_test).
  groupPrimitives('IsarStorage', () async {
    final isarDir =
        await Directory.systemTemp.createTemp('kinnee_cold_primitives_test');
    TestWidgetsFlutterBinding.ensureInitialized();
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(
      const MethodChannel('plugins.flutter.io/path_provider'),
      (MethodCall methodCall) async {
        if (methodCall.method == 'getApplicationDocumentsDirectory') {
          return isarDir.path;
        }
        return null;
      },
    );
    if (Platform.isWindows) await Isar.initialize('test/isar_windows_x64.dll');
    if (Platform.isLinux) await Isar.initialize('test/libisar_linux_x64.so');
    if (Platform.isMacOS) await Isar.initialize('test/libisar_macos.dylib');
    final storage = IsarStorage();
    await storage.init();
    return storage;
  }, cleanup: (storage) {
    (storage as IsarStorage).isar.close(deleteFromDisk: true);
  });

  // Группа B: зеркало стаба.
  groupPrimitives('MemoryLocalStorage', () async => MemoryLocalStorage(),
      cleanup: (_) {});
}
