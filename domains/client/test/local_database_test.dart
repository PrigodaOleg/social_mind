import 'dart:io';

import 'package:kinnee/local_storage/isar/isar_storage.dart';
import 'package:kinnee/repository/models/models.dart';
import 'package:kinnee/repository/navigation/navigation_stack.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:isar_plus/isar_plus.dart';

import 'testing/memory_local_storage.dart';

void main() async {

  late IsarStorage storage;

  // Уникальный temp-каталог на файл тестов: flutter test гоняет файлы
  // параллельно в изолятах одного процесса с общим CWD, и два файла,
  // открывающие Isar по одному пути ('.' -> default.isar), при наложении
  // setUpAll/resetStorage ловят MDBX_CORRUPTED - открытие/удаление файлов
  // под ногами другого изолята (CI-гонка 21.12: repository_test падал
  // с "Database is corrupted" и дальше null вместо данных).
  late Directory isarDir;

  TestWidgetsFlutterBinding.ensureInitialized();

  setUpAll(() async {
    isarDir = await Directory.systemTemp.createTemp('kinnee_local_db_test');
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(
      const MethodChannel('plugins.flutter.io/path_provider'),
      (MethodCall methodCall) async {
        // Intercept the specific method call
        if (methodCall.method == 'getApplicationDocumentsDirectory') {
          return isarDir.path; // уникальный каталог на весь прогон файла
        }
        return null;
      },
    );
    
    // https://github.com/ahmtydn/isar_plus/releases?q=1.2.6&expanded=true
    if (Platform.isWindows) await Isar.initialize('test/isar_windows_x64.dll');
    if (Platform.isLinux) await Isar.initialize('test/libisar_linux_x64.so');
    if (Platform.isMacOS) await Isar.initialize('test/libisar_macos.dylib');
    storage = IsarStorage();
    await storage.init();
  });

  tearDownAll(() {
    storage.isar.close(deleteFromDisk: true); // Assuming you have a close method in your storage class
    isarDir.deleteSync(recursive: true);
  });

  // Полный сброс хранилища: clearHistoryQueueHead очищает только head-пакет
  // очереди истории, строки прошлых тестов на других индексах остаются и
  // искажают семантику очереди. Тесты истории очереди должны начинаться
  // с чистой базы.
  Future<IsarStorage> resetStorage() async {
    await storage.isar.close(deleteFromDisk: true);
    final fresh = IsarStorage();
    await fresh.init();
    return fresh;
  }

  group('IsarStorage', () {

    test('Write and read userId', () async {
      storage.setUserId('test_id');
      final result = storage.getUserId();
      expect(result, 'test_id');
    });

    test('Write and read operational value', () async {
      storage.setOperational('test_key', 'test_value');
      final result = storage.getOperational('test_key');
      expect(result, 'test_value');
    });

    test('Write and read operational item', () async {
      final testItem = User(name: 'test_user');
      storage.storeOpItem('test_id', testItem);
      final result = storage.getOpItem('test_id');
      expect(result, testItem);
    });

    test('Write and read list to operational box', () async {
      final testOpItem = [
        NavStackEntry('test_nav_entry', {'test_arg': 'test_arg_value'})
      ];
      storage.storeOpItem('test_id', testOpItem);
      final result = storage.getOpItem('test_id');
      expect(result, testOpItem);
    });

    test('Write and read model item', () async {
      final testItem = User(name: 'test_user');
      await storage.storeItem(testItem);
      final result = await storage.getItem(id: testItem.id);
      expect(result, testItem);
    });

    test('Write and read multiple model items', () async {
      final testItem1 = User(name: 'test_user_1');
      final testItem2 = User(name: 'test_user_2');
      await storage.storeItem(testItem1);
      await storage.storeItem(testItem2);
      final result = storage.getItems([testItem1.id, testItem2.id]);
      expect(result.length, 2);
      expect(result[testItem1.id], testItem1);
      expect(result[testItem2.id], testItem2);
    });

    test('Write and read list of models', () async {
      final testItems = [
        User(name: 'test_user_1'),
        User(name: 'test_user_2')
      ];
      final testItemsMap = Map.fromEntries(testItems.map((item) => MapEntry(item.id, item)));
      final stored = await storage.storeItems(testItemsMap);
      expect(stored, testItemsMap.length);
      final result = storage.getItems(testItemsMap.keys.toList());
      expect(result, testItemsMap);
    });

    test('Write and delete model', () async {
      final testItem = User(name: 'test_user');
      await storage.storeItem(testItem);
      final read = await storage.getItem(id: testItem.id);
      expect(read, testItem);
      await storage.deleteItem(testItem.id);
      final result = await storage.getItem(id: testItem.id);
      expect(result, null);
    });

    test('Write multiple and read one model', () async {
      final testItems = [
        User(name: 'test_user_1'),
        Domain(originatorId: 'test_user_2'),
        User(name: 'test_user_3')
      ];
      final testItemsMap = Map.fromEntries(testItems.map((item) => MapEntry(item.id, item)));
      final stored = await storage.storeItems(testItemsMap);
      expect(stored, testItems.length);
      final getIds = testItemsMap.keys.toList().sublist(1, 2);
      final result = storage.getItems<Domain>(getIds);
      expect(result.length, 1);
      expect(result.values.toList()[0], testItemsMap[getIds[0]]);
    });

    test('Write and read nothing', () async {
      final testItem = User(name: 'test_user');
      await storage.storeItem(testItem);
      final result = storage.getItems([]);
      expect(result.length, 0);
    });

    test('Write, read, modify, write and read model item again', () async {
      final testItem = User(name: 'test_user');
      await storage.storeItem(testItem);
      var result = await storage.getItem(id: testItem.id);
      expect(result, testItem);
      testItem.domainsIds.add("test_domain_id");
      await storage.storeItem(testItem);
      result = await storage.getItem(id: testItem.id);
      expect(result, testItem);
    });

    test('Write item with registry', () async {
      final testItems = {
        'test_user_id': User(name: 'test_user_1'),
        'test_user_registry_id': Registry(
          id: 'test_user_registry_id',
          parentId: 'test_user_id',
          transactions: {
            0: Transaction.zero(
              'test_originator_id',
              'test_change_details',
              'test_change_type',
              <String>['test_change'],
              'test_path'
            )
          }
        )
      };
      final stored = await storage.storeItems(testItems);
      expect(stored, testItems.length);
      final result = storage.getRegistry(parentId: 'test_user_id');
      // final result = storage.getRegistry(id: 'test_user_registry_id');
      expect(result?.metadata, (testItems['test_user_registry_id'] as Registry).metadata);
      expect(result?.transactions, (testItems['test_user_registry_id'] as Registry).transactions);
    });

    test('getRegistry(id:) returns rows of exactly that registry', () async {
      // Сломанное состояние «поле модели указывает на чужой реестр»:
      // fork-защита _knownRegistryOf и маршрутизация ищут строки ПО id -
      // поиск не должен подменяться родительским.
      final own = Registry(
        id: 'reg-id-test-1',
        parentId: 'parent-id-test-1',
        transactions: {
          0: Transaction.zero('test_originator_id', 'test_change_details', 'test_change_type', <String>['test_change'], 'test_path')
        },
      );
      final other = Registry(
        id: 'reg-id-test-2',
        parentId: 'parent-id-test-1',
        transactions: {
          0: Transaction.zero('test_originator_id', 'test_change_details', 'test_change_type', <String>['test_change'], 'test_path')
        },
      );
      await storage.storeItems({'reg-id-test-1': own, 'reg-id-test-2': other});
      final byId = storage.getRegistry(id: 'reg-id-test-1');
      expect(byId?.metadata.id, 'reg-id-test-1');
      expect(byId?.parentId, 'parent-id-test-1');
      final byId2 = storage.getRegistry(id: 'reg-id-test-2');
      expect(byId2?.metadata.id, 'reg-id-test-2');
    });

    test('replaceRegistry rejects a replacement of another container', () async {
      final own = Registry(
        id: 'reg-repl-own',
        parentId: 'parent-repl',
        transactions: {
          0: Transaction.zero('test_originator_id', 'test_change_details', 'test_change_type', <String>['test_change'], 'test_path')
        },
      );
      await storage.storeItem(own);
      // Чужая замена (parentId другого контейнера): подтверждённые строки
      // не удаляются, чужой реестр под наш parentId не записывается.
      final foreign = Registry(
        id: 'reg-repl-foreign',
        parentId: 'parent-OTHER',
        transactions: {
          0: Transaction.zero('test_originator_id', 'test_change_details', 'test_change_type', <String>['test_change'], 'test_path')
        },
      );
      await storage.replaceRegistry(parentId: 'parent-repl', registry: foreign);
      expect(storage.getRegistry(id: 'reg-repl-own'), isNotNull);
      final byParent = storage.getRegistry(parentId: 'parent-repl');
      expect(byParent?.metadata.id, 'reg-repl-own');
      // Своя замена работает как раньше.
      final own2 = Registry(
        id: 'reg-repl-own-2',
        parentId: 'parent-repl',
        transactions: {
          0: Transaction.zero('test_originator_id', 'test_change_details', 'test_change_type', <String>['test_change'], 'test_path')
        },
      );
      await storage.replaceRegistry(parentId: 'parent-repl', registry: own2);
      expect(storage.getRegistry(id: 'reg-repl-own'), isNull);
      expect(storage.getRegistry(id: 'reg-repl-own-2'), isNotNull);
    });

    test('Write and read many transactions', () async {
      var registry = Registry(
        id: 'test_user_registry_id',
        parentId: 'test_parent_id',
        transactions: {
          0: Transaction.zero(
            'test_originator_id',
            'test_change_details',
            'test_change_type',
            <String>['test_first_change'],
            'test_path'
          )
        }
      );
      // First attempt
      var stored = await storage.storeItems({registry.id!: registry});
      expect(stored, 1);
      var readRegistry = storage.getRegistry(parentId: 'test_parent_id', count: 1);
      expect(readRegistry, registry);
      expect(readRegistry?.transactions.length, 1);
      expect(readRegistry?.lastTransaction, registry.lastTransaction);
      expect(readRegistry?.lastTransaction!.changes[0], 'test_first_change');

      // Second attempt
      registry = readRegistry!;
      var newIndex = registry.transactions.keys.last + 1;
      registry.addNewTransaction(Transaction.next(
        registry.lastTransaction,
        'test_originator_id',
        'test_change_details',
        'test_change_type',
        <String>['test_second_change'],
        'test_path'
      ));
      stored = await storage.storeItems({registry.id!: registry});
      expect(stored, 2);
      readRegistry = storage.getRegistry(parentId: 'test_parent_id', count: 1);
      // expect(readRegistry, registry);
      expect(readRegistry?.transactions.length, 1);
      expect(readRegistry?.lastTransaction, registry.lastTransaction);
      expect(readRegistry?.lastTransaction!.changes[0], 'test_second_change');

      // Third attempt
      registry = readRegistry!;
      newIndex = registry.transactions.keys.last + 1;
      registry.addNewTransaction(Transaction.next(
        registry.lastTransaction,
        'test_originator_id',
        'test_change_details',
        'test_change_type',
        <String>['test_third_change'],
        'test_path'
      ));
      stored = await storage.storeItems({registry.id!: registry});
      expect(stored, 2);
      readRegistry = storage.getRegistry(parentId: 'test_parent_id', count: 1);
      // expect(readRegistry, registry);
      expect(readRegistry?.transactions.length, 1);
      expect(readRegistry?.lastTransaction, registry.lastTransaction);
      expect(readRegistry?.lastTransaction!.changes[0], 'test_third_change');
    });

    test('Check history of one item', () async {
      storage = await resetStorage();
      storage.clearHistoryQueueHead();
      // Сперва просто пишем и читаем с проверкой истории
      final testItem0 = User(name: 'test_user');
      await storage.storeItem(testItem0);
      final result0 = storage.getItem(id: testItem0.id);
      expect(result0, testItem0);
      final historicalResult0 = storage.getNextItemsFromHistoryQueue();
      expect(historicalResult0.length, 1);
      expect(historicalResult0[testItem0.id], testItem0);

      // Потом меняем объект, и также проверяем историю, она должна сохраниться с первого раза
      final testItem1 = User.fromJson(testItem0.toJson())..registryId = 'changed_test_user_1';
      await storage.storeItem(testItem1);
      final result1 = storage.getItem(id: testItem0.id);
      expect(result1, testItem1);
      final historicalResult1 = storage.getNextItemsFromHistoryQueue();
      expect(historicalResult1.length, 1);
      expect(historicalResult1[testItem0.id], testItem0);
      storage.clearHistoryQueueHead();

      // Потом меняем 2 раза, а история должна сохраниться от первого, потом от третьего
      final testItem2 = User.fromJson(testItem0.toJson())..registryId = 'changed_test_user_2';
      await storage.storeItem(testItem2);
      final result2 = storage.getItem(id: testItem0.id);
      expect(result2, testItem2);
      final testItem3 = User.fromJson(testItem0.toJson())..registryId = 'changed_test_user_3';
      await storage.storeItem(testItem3);
      final result3 = storage.getItem(id: testItem0.id);
      expect(result3, testItem3);
      final historicalResult2 = storage.getNextItemsFromHistoryQueue();
      expect(historicalResult2.length, 1);
      expect(historicalResult2[testItem0.id], testItem1);
      storage.clearHistoryQueueHead();
      final historicalResult3 = storage.getNextItemsFromHistoryQueue();
      expect(historicalResult3.length, 1);
      expect(historicalResult3[testItem0.id], testItem3); // Тут должен быть последний
      storage.clearHistoryQueueHead();
    });

    test('Check history of many items', () async {
      storage = await resetStorage();
      storage.clearHistoryQueueHead();
      // Сперва просто пишем и читаем с проверкой истории
      final testItem0 = User(name: 'test_user');
      await storage.storeItems({testItem0.id: testItem0});
      final result0 = storage.getItems([testItem0.id]);
      expect(result0.length, 1);
      expect(result0[testItem0.id], testItem0);
      final historicalResult0 = storage.getNextItemsFromHistoryQueue();
      expect(historicalResult0.length, 1);
      expect(historicalResult0[testItem0.id], testItem0);

      // Потом меняем объект, и также проверяем историю, она должна сохраниться с первого раза
      final testItem1 = User.fromJson(testItem0.toJson())..registryId = 'changed_test_user_1';
      await storage.storeItems({testItem1.id: testItem1});
      final result1 = storage.getItems([testItem0.id]);
      expect(result1[testItem0.id], testItem1);
      final historicalResult1 = storage.getNextItemsFromHistoryQueue();
      expect(historicalResult1.length, 1);
      expect(historicalResult1[testItem0.id], testItem0);
      storage.clearHistoryQueueHead();

      // // Потом меняем 2 раза, а история должна сохраниться от первого, потом от третьего
      final testItem2 = User.fromJson(testItem0.toJson())..registryId = 'changed_test_user_2';
      await storage.storeItems({testItem2.id: testItem2});
      final result2 = storage.getItems([testItem0.id]);
      expect(result2[testItem0.id], testItem2);
      final testItem3 = User.fromJson(testItem0.toJson())..registryId = 'changed_test_user_3';
      await storage.storeItems({testItem3.id: testItem3});
      final result3 = storage.getItems([testItem0.id]);
      expect(result3[testItem0.id], testItem3);
      final historicalResult2 = storage.getNextItemsFromHistoryQueue();
      expect(historicalResult2.length, 1);
      expect(historicalResult2[testItem0.id], testItem1);
      storage.clearHistoryQueueHead();
      final historicalResult3 = storage.getNextItemsFromHistoryQueue();
      expect(historicalResult3.length, 1);
      expect(historicalResult3[testItem0.id], testItem3); // Тут должен быть последний
      storage.clearHistoryQueueHead();
    });

    test('full sync cycle: base advances to sent state after clear', () async {
      // Blocker 2 (ревью): после success-path (storeItems слитого состояния +
      // clear) базой следующего окна должно быть отправленное/слитое
      // состояние, а не pre-rebase (иначе второй раунд давал ложный
      // конфликт -> rollback -> потеря правок).
      storage = await resetStorage();

      // Окно 1: правка M1 -> M2, отправка, success-path storeItems + clear.
      final m1 = User(name: 'm1');
      await storage.storeItem(m1);
      final m2 = User.fromJson(m1.toJson())..registryId = 'reg-m2';
      await storage.storeItem(m2);
      // Ребейз/отправка: getNext возвращает базу M1.
      final base1 = storage.getNextItemsFromHistoryQueue();
      expect(base1[m1.id], m1);
      // Success-path: слитое состояние (здесь = m2) перезаписывает строку
      // пакета пачки, clear продвигает базу на него.
      await storage.storeItems({m2.id: m2});
      storage.clearHistoryQueueHead();

      // Окно 2: правка M2 -> M3. База обязана быть M2 (отправленное
      // состояние), а не M1.
      final m3 = User.fromJson(m2.toJson())..registryId = 'reg-m3';
      await storage.storeItem(m3);
      final base2 = storage.getNextItemsFromHistoryQueue();
      expect(base2[m2.id], m2);
      storage.clearHistoryQueueHead();
    });

    test('collision round: base stays pre-change, then advances to merged state', () async {
      // Коллизионный раунд (blocker-2 трасса ревью): getNext до ребейза
      // возвращает ДО-изменения состояние; после неудачи и повторного
      // getNext (без clear) - ту же базу; success-path storeItems слитого
      // состояния + clear делает слитое состояние базой следующего окна.
      storage = await resetStorage();

      final m1 = User(name: 'c1');
      await storage.storeItem(m1);
      final m2 = User.fromJson(m1.toJson())..registryId = 'reg-c1-v2';
      await storage.storeItem(m2);

      // Первый getNext - база M1 (до изменения).
      final base1 = storage.getNextItemsFromHistoryQueue();
      expect(base1[m1.id], m1);
      // Повторный getNext до clear (попытка отправки в цикле do-while) -
      // та же база (неразрушающее чтение).
      final base1again = storage.getNextItemsFromHistoryQueue();
      expect(base1again[m1.id], m1);

      // Success-path: слитое состояние R (rename пережил ребейз) + clear.
      final merged = User.fromJson(m2.toJson())..registryId = 'reg-c1-merged';
      await storage.storeItems({merged.id: merged});
      storage.clearHistoryQueueHead();

      // Следующее окно: база = слитое состояние, НЕ pre-rebase M2-до-ребейза
      // и не M1. Правка от слитого состояния видит корректную базу.
      final m4 = User.fromJson(merged.toJson())..registryId = 'reg-c1-v3';
      await storage.storeItem(m4);
      final base2 = storage.getNextItemsFromHistoryQueue();
      expect(base2[merged.id]?.registryId, 'reg-c1-merged');
      storage.clearHistoryQueueHead();
    });

    test('getHistoryHeadItem: адресная база одной модели (шаг 51 PR 4)', () async {
      storage = await resetStorage();

      // Новая модель: база - само создание (строка в head-пакете).
      final m1 = User(name: 'h1');
      await storage.storeItem(m1);
      expect(storage.getHistoryHeadItem(m1.id), m1);
      expect(storage.getHistoryHeadItem('no-such-model'), isNull);

      // Правка той же модели: базой остаётся до-изменение состояние -
      // та же строка, что читает getNextItemsFromHistoryQueue.
      final m2 = User.fromJson(m1.toJson())..registryId = 'reg-h1-v2';
      await storage.storeItem(m2);
      expect(storage.getHistoryHeadItem(m1.id), m1);
      final viaGetNext = storage.getNextItemsFromHistoryQueue();
      expect(storage.getHistoryHeadItem(m1.id), viaGetNext[m1.id]);

      // Вторая модель в том же окне читается адресно, без обхода пакета.
      final other = Task(title: 't1', originatorId: 'u1');
      await storage.storeItem(other);
      expect(storage.getHistoryHeadItem(other.id), other);
      expect(storage.getHistoryHeadItem(m1.id), m1);

      // Неразрушающе: повторное чтение до clear возвращает ту же базу.
      expect(storage.getHistoryHeadItem(m1.id), m1);
      storage.clearHistoryQueueHead();
    });

    test('memory mirror: getHistoryHeadItem == getNext по id', () async {
      // Зеркало MemoryLocalStorage обязано иметь ту же семантику, что и
      // IsarStorage (рассинхрон маскирует баги - см. AGENTS, знакомства).
      final memory = MemoryLocalStorage();
      final m1 = User(name: 'hm1');
      await memory.storeItem(m1);
      expect(memory.getHistoryHeadItem(m1.id), m1);
      expect(memory.getHistoryHeadItem('no-such-model'), isNull);
      final m2 = User.fromJson(m1.toJson())..registryId = 'reg-hm1-v2';
      await memory.storeItem(m2);
      expect(memory.getHistoryHeadItem(m1.id), m1);
      expect(memory.getHistoryHeadItem(m1.id),
          memory.getNextItemsFromHistoryQueue()[m1.id]);
      memory.clearHistoryQueueHead();
      expect(memory.getHistoryHeadItem(m1.id), m2);
    });

  });
}
