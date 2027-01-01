import 'dart:convert';
import 'dart:io';
import 'dart:math';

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

  // Группа «partial window» (шаг 57, изоляция частичной отправки):
  // по-модельное закрытие окна истории confirmHistoryQueueHead. Строки
  // очереди читаются напрямую из Isar: (modelId, historyIdx), составной
  // уникальный индекс; h - текущий head-индекс. Инварианты I1-I11 дизайна
  // 57; те же сценарии на стабе - test/memory_local_storage_test.dart (B).
  group('partial window: confirmHistoryQueueHead', () {
    int headOf(IsarStorage s) =>
        s.isar.historyQueueHeadIdxs.get(0)?.value ?? 1;

    List<ModelBox> rowsOf(IsarStorage s, String id) {
      final rows = s.isar.modelBoxs.where().modelIdEqualTo(id).findAll();
      rows.sort((x, y) => (x.historyIdx ?? 0).compareTo(y.historyIdx ?? 0));
      return rows;
    }

    String? dataAt(List<ModelBox> rows, int idx) {
      for (final r in rows) {
        if (r.historyIdx == idx) return r.modelData;
      }
      return null;
    }

    test('A1: confirm moves pend to base for listed ids only (I1, I6)',
        () async {
      storage = await resetStorage();
      final a0 = User(name: 'a0');
      final l0 = User(name: 'l0');
      await storage.storeItems({a0.id: a0, l0.id: l0});
      final a1 = User.fromJson(a0.toJson())..registryId = 'reg-a1';
      final l1 = User.fromJson(l0.toJson())..registryId = 'reg-l1';
      await storage.storeItems({a1.id: a1, l1.id: l1});
      final h = headOf(storage);
      final lBaseBefore = dataAt(rowsOf(storage, l0.id), h);
      final lCurBefore = dataAt(rowsOf(storage, l0.id), 0);

      storage.confirmHistoryQueueHead([a0.id]);

      // a: pend стал базой, строка окна свернута, cur не тронут.
      final aRows = rowsOf(storage, a0.id);
      expect(dataAt(aRows, h), jsonEncode(a1),
          reason: 'база ребейза - отправленное состояние');
      expect(dataAt(aRows, h + 1), isNull);
      expect(dataAt(aRows, 0), jsonEncode(a1));
      // I6: строки l байт-в-байт те же (удержанная правка не тронута).
      final lRows = rowsOf(storage, l0.id);
      expect(dataAt(lRows, h), lBaseBefore);
      expect(dataAt(lRows, 0), lCurBefore);
      // I1: индекс головы не меняется.
      expect(headOf(storage), h);
    });

    test('A2: new model - base becomes the merged state (I3)', () async {
      storage = await resetStorage();
      final n0 = User(name: 'n0');
      await storage.storeItem(n0); // создание: строка в пакете head
      final h = headOf(storage);
      expect(dataAt(rowsOf(storage, n0.id), h), isNotNull);
      final n1 = User.fromJson(n0.toJson())..registryId = 'reg-n1';
      await storage.storeItems({n1.id: n1}); // success-path: слитое состояние
      storage.confirmHistoryQueueHead([n0.id]);

      final rows = rowsOf(storage, n0.id);
      expect(dataAt(rows, h), jsonEncode(n1));
      expect(dataAt(rows, h + 1), isNull);
      expect(dataAt(rows, 0), jsonEncode(n1));
      final next = storage.getNextItemsFromHistoryQueue();
      expect((next[n0.id] as User).registryId, 'reg-n1',
          reason: 'getNext отдаёт подтверждённое состояние как базу');
    });

    test('A3: confirmed deletion removes window rows (I8)', () async {
      storage = await resetStorage();
      final d0 = User(name: 'd0');
      await storage.storeItem(d0);
      final h = headOf(storage);
      expect(dataAt(rowsOf(storage, d0.id), h), isNotNull);
      await storage.deleteItem(d0.id); // cur удалена: удаление подтверждено
      storage.confirmHistoryQueueHead([d0.id]);
      expect(rowsOf(storage, d0.id), isEmpty,
          reason: 'мёртвые строки удалённой модели сняты');
      expect(storage.getNextItemsFromHistoryQueue().containsKey(d0.id), isFalse);
    });

    test('A4: after confirm a re-edit does not re-snapshot the base (I3, I4)',
        () async {
      storage = await resetStorage();
      final a0 = User(name: 'a0');
      await storage.storeItem(a0);
      final a1 = User.fromJson(a0.toJson())..registryId = 'reg-a1';
      await storage.storeItems({a1.id: a1}); // success-path
      storage.confirmHistoryQueueHead([a0.id]);
      final h = headOf(storage);

      // Повторная правка отправленной (S11): база не переснимается.
      final a2 = User.fromJson(a1.toJson())..registryId = 'reg-a2';
      await storage.storeItem(a2);
      final rows = rowsOf(storage, a0.id);
      expect(dataAt(rows, h), jsonEncode(a1),
          reason: 'база - подтверждённое состояние окна 1');
      expect(dataAt(rows, h + 1), jsonEncode(a2));
      // I4: чтение неразрушающее, повторные чтения равны.
      expect((storage.getNextItemsFromHistoryQueue()[a0.id] as User).registryId,
          'reg-a1');
      expect((storage.getNextItemsFromHistoryQueue()[a0.id] as User).registryId,
          'reg-a1');
    });

    test('A5: partial confirm, edits, full clear, reset on empty (I1, I2, I9)',
        () async {
      storage = await resetStorage();
      final a0 = User(name: 'a0');
      final l0 = User(name: 'l0');
      await storage.storeItems({a0.id: a0, l0.id: l0});
      final a1 = User.fromJson(a0.toJson())..registryId = 'reg-a1';
      final l1 = User.fromJson(l0.toJson())..registryId = 'reg-l1';
      await storage.storeItems({a1.id: a1, l1.id: l1});

      final h1 = headOf(storage);
      storage.confirmHistoryQueueHead([a0.id]); // частичное окно
      expect(headOf(storage), h1, reason: 'I1: индекс головы не тронут');
      expect(dataAt(rowsOf(storage, a0.id), h1), jsonEncode(a1));
      expect(dataAt(rowsOf(storage, l0.id), h1), jsonEncode(l0),
          reason: 'l: база прежняя, pend жива');
      expect(dataAt(rowsOf(storage, l0.id), h1 + 1), jsonEncode(l1));

      // I2: pend существует только вместе с базой.
      final lRows = rowsOf(storage, l0.id);
      expect(dataAt(lRows, h1), isNotNull);
      expect(dataAt(lRows, h1 + 1), isNotNull);

      // Новое окно по a (S11): повторная правка не переснимает базу.
      final a2 = User.fromJson(a1.toJson())..registryId = 'reg-a2';
      await storage.storeItem(a2);
      expect(dataAt(rowsOf(storage, a0.id), h1), jsonEncode(a1));

      // Полное окно: все базы продвигаются на pend, H += 1.
      storage.clearHistoryQueueHead();
      final h2 = headOf(storage);
      expect(h2, h1 + 1);
      expect(dataAt(rowsOf(storage, a0.id), h2), jsonEncode(a2));
      expect(dataAt(rowsOf(storage, l0.id), h2), jsonEncode(l1));

      // Очередь пуста: полный clear сбрасывает счётчики, cur выживает.
      storage.clearHistoryQueueHead();
      expect(headOf(storage), 1, reason: 'сброс счётчиков при пустой очереди');
      expect(dataAt(rowsOf(storage, a0.id), 0), jsonEncode(a2));
      expect(rowsOf(storage, a0.id), hasLength(1), reason: 'I9');
      expect(rowsOf(storage, l0.id), hasLength(1), reason: 'I9');

      // После сброса правка снимает cur в базу заново.
      final a3 = User.fromJson(a2.toJson())..registryId = 'reg-a3';
      await storage.storeItem(a3);
      expect(dataAt(rowsOf(storage, a0.id), headOf(storage)), jsonEncode(a2));
    });

    test('A6: confirm with unknown id or empty list is a no-op', () async {
      storage = await resetStorage();
      final a0 = User(name: 'a0');
      await storage.storeItem(a0);
      final before = rowsOf(storage, a0.id)
          .map((r) => '${r.historyIdx}:${r.modelData}')
          .toList();
      final h = headOf(storage);

      storage
        ..confirmHistoryQueueHead(['unknown'])
        ..confirmHistoryQueueHead(const <String>[]);

      expect(headOf(storage), h);
      expect(
        rowsOf(storage, a0.id)
            .map((r) => '${r.historyIdx}:${r.modelData}')
            .toList(),
        before,
      );
    });

    test('A7: model-based - random ops keep the queue consistent', () async {
      storage = await resetStorage();
      // Известное ограничение сида (ревью #215): clear с шансом ~1/6 быстро
      // закрывает окна - длинные серии частичных окон (прод-форма долгого
      // замка) здесь редки; целевые сценарии - A5/B5 (частичное окно ->
      // правки -> полное окно) и C11 (несколько отправленных за окно).
      final ids = List<String>.generate(5, (i) => 'm$i');
      // Эталонная книга: ожидаемые состояния строк base (H), pend (H+1) и
      // cur (0) каждой модели; null - строки нет.
      final base = <String, Map<String, dynamic>?>{
        for (final id in ids) id: null,
      };
      final pend = <String, Map<String, dynamic>?>{
        for (final id in ids) id: null,
      };
      final cur = <String, Map<String, dynamic>?>{
        for (final id in ids) id: null,
      };
      final rng = Random(20261230);
      var version = 0;

      User makeVersion(String id) {
        version++;
        return User(id: id, name: 'v$version')..registryId = 'reg-$id-$version';
      }

      void assertInvariants(String reason) {
        final h = headOf(storage);
        for (final id in ids) {
          final rows = rowsOf(storage, id);
          // I9: не более трёх строк, индексы только 0, H, H+1.
          expect(rows.length, lessThanOrEqualTo(3), reason: 'I9 ($id) $reason');
          for (final r in rows) {
            expect([0, h, h + 1], contains(r.historyIdx),
                reason: 'I9 ($id) $reason');
          }
          final hasBase = rows.any((r) => r.historyIdx == h);
          final hasPend = rows.any((r) => r.historyIdx == h + 1);
          if (hasPend) {
            expect(hasBase, isTrue, reason: 'I2 ($id) $reason');
          }
          // I3: база - состояние на начало текущего окна (книга).
          final expectedBase = base[id] == null
              ? isNull
              : jsonEncode(base[id]);
          expect(dataAt(rows, h), expectedBase, reason: 'I3 ($id) $reason');
          final expectedPend = pend[id] == null
              ? isNull
              : jsonEncode(pend[id]);
          expect(dataAt(rows, h + 1), expectedPend, reason: 'pend ($id) $reason');
          final expectedCur =
              cur[id] == null ? isNull : jsonEncode(cur[id]);
          expect(dataAt(rows, 0), expectedCur, reason: 'cur ($id) $reason');
        }
      }

      void applyEdit(String id, User m) {
        final json = m.toJson();
        if (cur[id] != null) {
          // Правка существующей: переснимок базы только если строки окна нет.
          if (base[id] == null) base[id] = cur[id];
          pend[id] = json;
        } else {
          // Восстановление удалённой: строка в пакет H перезаписывает базу.
          base[id] = json;
        }
        cur[id] = json;
      }

      for (var step = 0; step < 300; step++) {
        final reason = 'step $step';
        final id = ids[rng.nextInt(ids.length)];
        switch (rng.nextInt(6)) {
          case 0: // storeItem правки
            final m = makeVersion(id);
            applyEdit(id, m);
            await storage.storeItem(m);
            break;
          case 1: // storeItems пачкой (1-3 модели)
            final batch = <String, User>{};
            final picked = ids.toList()..shuffle(rng);
            for (final bId in picked.take(1 + rng.nextInt(3))) {
              final m = makeVersion(bId);
              applyEdit(bId, m);
              batch[bId] = m;
            }
            await storage.storeItems(batch);
            break;
          case 2: // deleteItem
            await storage.deleteItem(id);
            cur[id] = null;
            break;
          case 3: // confirm случайного подмножества
            final subset = ids.where((_) => rng.nextBool()).toList();
            storage.confirmHistoryQueueHead(subset);
            for (final cId in subset) {
              if (cur[cId] != null && pend[cId] != null) {
                base[cId] = pend[cId];
              } else {
                base[cId] = null;
              }
              pend[cId] = null;
            }
            break;
          case 4: // полное окно
            storage.clearHistoryQueueHead();
            for (final cId in ids) {
              if (pend[cId] != null) {
                base[cId] = pend[cId];
              } else {
                base[cId] = null;
              }
              pend[cId] = null;
            }
            break;
          case 5: // getNext: неразрушающее; сброс при пустой очереди
            final anyBase = base.values.any((b) => b != null);
            final next = storage.getNextItemsFromHistoryQueue();
            for (final cId in ids) {
              if (base[cId] != null) {
                expect((next[cId] as User).toJson(), base[cId],
                    reason: 'getNext ($cId) $reason');
              } else {
                expect(next.containsKey(cId), isFalse,
                    reason: 'getNext ($cId) $reason');
              }
            }
            if (!anyBase) expect(headOf(storage), 1, reason: 'сброс $reason');
            break;
        }
        assertInvariants(reason);
      }
    });
  });
}
