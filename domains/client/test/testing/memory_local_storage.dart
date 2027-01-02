// Тестовая инфраструктура: in-memory LocalStorage для Repository в тестах
// и e2e-сценариях. Прод-код этот файл не импортирует.
library;

import 'dart:convert';
import 'dart:typed_data';

import 'package:kinnee/local_storage/local_storage.dart';
import 'package:kinnee/repository/models/models.dart';

/// Minimal in-memory LocalStorage (same trick as auth_e2e_test.dart):
/// only what Repository actually touches in this scenario.
class MemoryLocalStorage extends LocalStorage {
  final modelsMap = <String, Model>{};
  final registriesMap = <String, Registry>{};
  final historyQueue = <String, Model>{};
  final operational = <String, String>{};
  String? _userId;

  /// Синхронный сеев моделей (тестовый seed): кладёт модели в память.
  /// Тело storeItems синхронно мутирует map до первого await, поэтому
  /// вызов без await сразу виден читателям (getItem).
  void seed(Iterable<Model> models) {
    for (final model in models) {
      modelsMap[model.id] = model;
    }
  }

  @override
  Uint8List? getImage(String id) => null;

  @override
  String? getUserId() => _userId;

  @override
  String? getOperational(String key) => operational[key];

  @override
  Future<void> setOperational(String key, String value) async {
    operational[key] = value;
  }

  @override
  Future<void> setUserId(String userId) async {
    _userId = userId;
  }

  @override
  dynamic getItem({required String id}) => modelsMap[id];

  @override
  Map<String, T> getItems<T>(List<String> ids) {
    final items = <String, T>{};
    for (final id in ids) {
      final item = modelsMap[id];
      if (item is T) items[id] = item as T;
    }
    return items;
  }

  @override
  Future<void> storeItem(dynamic item) async {
    // Зеркало IsarStorage: storeItem принимает и реестры (replaceRegistry
    // досылает копию удалённого реестра), не только модели.
    if (item is Model) {
      await storeItems({item.id: item});
    } else if (item is Registry) {
      await storeItems({item.id!: item});
    }
  }

  @override
  Future<int> storeItems(Map<String, dynamic> items) async {
    // Счётчик записей - зеркало IsarStorage: по нему экспонирование видит
    // поздний приезд задачи (наполнение поддерева), которого не замечают
    // ни дети пользователя, ни дети доменов.
    countWrites(items.length);
    for (final item in items.values) {
      if (item is Model) {
        // База для 3-way ребейза на коллизии: состояние ДО изменения (так же
        // снимает head-пакет IsarStorage). Для новой модели база - само
        // создание. putIfAbsent: база окна синхронизации - первое состояние,
        // повторные записи в окне ее не затирают (иначе базой ребейза станет
        // само новое состояние, ребейз сочтет поля неизмененными локально и
        // приоритет отдаст remote - локальные правки терялись: rename домена
        // не доезжал до второй стороны).
        historyQueue.putIfAbsent(item.id, () => modelsMap[item.id] ?? item);
        modelsMap[item.id] = item;
      }
      if (item is Registry) registriesMap[item.id!] = item;
    }
    return items.length;
  }

  @override
  Future<void> deleteItem(String id) async {
    modelsMap.remove(id);
  }

  @override
  Registry? getRegistry({String? id, String? parentId, int count = 5}) {
    if (id != null) return registriesMap[id];
    if (parentId != null) {
      // Зеркало IsarStorage: реестры ищутся по родителю (строки registryBox
      // с этим parentId), а не по registryId модели - он мог остаться от
      // несинкнутой попытки.
      for (final registry in registriesMap.values) {
        if (registry.parentId == parentId) return registry;
      }
      // The parent's registry id is stored on Domain/User.registryId.
      final parent = modelsMap[parentId];
      final regId = parent is Domain
          ? parent.registryId
          : parent is User
              ? parent.registryId
              : null;
      return regId == null ? null : registriesMap[regId];
    }
    return null;
  }

  @override
  Map<String, dynamic> getNextItemsFromHistoryQueue() {
    // Неразрушающее чтение head-пакета (как в IsarStorage): пакет живет до
    // clearHistoryQueueHead после успешной отправки, повторный getNext до
    // того вернет ту же базу ребейза.
    return Map<String, dynamic>.from(historyQueue);
  }

  @override
  dynamic getHistoryHeadItem(String id) {
    // Зеркало IsarStorage.getHistoryHeadItem: адресная строка head-пакета -
    // база 3-way приёма mesh-пакета (шаг 51, правила 3-4).
    return historyQueue[id];
  }

  @override
  void clearHistoryQueueHead() {
    // Зеркало IsarStorage (blocker-2 ревью): слитое/отправленное состояние
    // становится базой следующего окна, а не пустой базой - иначе второй
    // раунд синхронизации давал ложный конфликт и rollback терял правки.
    for (final id in modelsMap.keys) {
      final model = modelsMap[id];
      if (model != null) historyQueue[id] = model;
    }
  }

  @override
  void confirmHistoryQueueHead(Iterable<String> modelIds) {
    // Зеркало IsarStorage (шаг 57, изоляция частичной отправки): pend -> base
    // для перечисленных id - базой становится текущая копия (success-path/
    // откат только что записали в неё то же, что лежит в pend); без копии
    // (удаление подтверждено) строка снимается. Базы прочих моделей (в том
    // числе удержанных правок) не трогаются - иначе тесты на этом стабе
    // воспроизводили бы баг #199 (замороженная база удержанных).
    // Внимание: в базу кладётся ССЫЛКА на cur (Isar хранит JSON-копию) -
    // тесты на стабе обязаны править НОВЫМИ экземплярами (C-тесты шага 57
    // так и делают), иначе база изменилась бы вместе с cur.
    for (final id in modelIds.toSet()) {
      final cur = modelsMap[id];
      if (cur != null) {
        historyQueue[id] = cur;
      } else {
        historyQueue.remove(id);
      }
    }
  }

  @override
  Future<void> replaceRegistry({required String parentId, Registry? registry}) async {
    // Зеркало IsarStorage: реестры контейнера заменяются целиком; замена
    // чужого контейнера (расхождение parentId) отклоняется - иначе ложный
    // «ahead» сверки удалял бы подтверждённые строки (прод 17.12.2026).
    if (registry != null && registry.parentId != parentId) return;
    registriesMap.removeWhere((_, r) => r.parentId == parentId);
    if (registry != null) registriesMap[registry.id!] = registry;
  }

  // # Зеркала read-примитивов холодного контура (RFC #211, дизайн 4.2) -
  // обязательны: рассинхрон маскирует баги пакера (грабли знакомства).

  @override
  void forEachCurrentModel(void Function(String id, String modelData) visit) {
    // Зеркало IsarStorage: modelData-строка как хранится (jsonEncode) -
    // байт-стабильность для дедупа корзин (D6).
    for (final model in modelsMap.values) {
      visit(model.id, jsonEncode(model.toJson()));
    }
  }

  @override
  ColdRegistryTail readRegistryTail(Map<String, int> packedTo) {
    final heads = <String, int>{};
    final parentIds = <String, String>{};
    final tail = <String, List<Transaction>>{};
    for (final registry in registriesMap.values) {
      final rid = registry.id!;
      parentIds[rid] = registry.parentId ?? '';
      final indexes = registry.transactions.keys.toList()..sort();
      if (indexes.isNotEmpty) heads[rid] = indexes.last;
      final cursor = packedTo[rid];
      if (cursor == null) continue; // реестра нет в курсорах - только голова
      tail[rid] = [
        for (final idx in indexes)
          if (idx > cursor) registry.transactions[idx]!,
      ];
    }
    return ColdRegistryTail(heads: heads, tail: tail, parentIds: parentIds);
  }

  @override
  Set<String> historyWindowIds() {
    // Зеркало IsarStorage: у стаба очередь истории сама и есть окно (H/H+1)
    // - id моделей head-пакета.
    return historyQueue.keys.toSet();
  }

  // # Зеркала op-items (OperationalBox, D1/4.1): холодный контур пишет
  // метаданные копии (ColdStorageEntry) и курсоры через getOpItem/storeOpItem.

  final opItems = <String, dynamic>{};

  @override
  dynamic getOpItem(String id) => opItems[id];

  @override
  Future<void> storeOpItem(String id, dynamic item) async {
    opItems[id] = item;
  }
}
