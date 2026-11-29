import 'dart:convert';
import 'dart:typed_data';
import 'package:closers/repository/navigation/navigation_stack.dart';
import 'package:flutter/foundation.dart' show kIsWeb;

import 'package:isar_plus/isar_plus.dart';
import 'package:path_provider/path_provider.dart';

import 'package:closers/repository/models/models.dart';

import '../local_storage.dart';

part 'isar_storage.g.dart';


// Вроде как для Isar нужно насоздавать нексолько коллекций. Коллекции - аналог боксов.
// Нам потребуются коллекции для хранения:
// - моделей (с индексацией по родителям, по времени, а также, возможно, по доменам/пользователям)
// - транзакций (с индексацией по доменам/пользователям, по сути по родителям), а где хранить метаданные реестров (в отдельной коллекции)?
// - оперативыных данных (пользователей, истории навигации)
// - секретов (паролей, ключей и т.п. на время, пока пользователь не соизволил их прикопать где-то у себя или запомнить); пароли тут хранить нельзя...

@embedded
class ModelContainer {}

@collection
class ModelBox {
  // Мы хотим хранить в базе модели либо в бинарном виде (что быстро в рантайме),
  // либо сериализованные модели (что медленней в рантайме и закрывает доступ к поиску по полям модели).
  // Сейчас (25.06.2026) на скорую руку делаем сериализованный подход.
  // todo: переделать на бинарный режим

  late int id;
  @Index(unique: true, hash: true, composite: ['historyIdx'])
  String? modelId;
  int? historyIdx;
  String? modelData; // serialized model
  ModelContainer? model; // binary
  String? rootParentId; // domain or used id

  ModelBox copyWith({
    int? id,
    String? modelId,
    int? historyIdx,
    String? modelData,
    ModelContainer? model,
    String? rootParentId
  }) {
    return ModelBox()
      ..id = id ?? this.id
      ..modelId = modelId ?? this.modelId
      ..historyIdx = historyIdx ?? this.historyIdx
      ..modelData = modelData ?? this.modelData
      ..model = model ?? this.model
      ..rootParentId = rootParentId ?? this.rootParentId;
  }
}

@collection
class OperationalBox {
  late int id;
  @Index(unique: true, name: 'byName')
  String? name;
  String? data;
}

@collection
class ImageBox {
  late int id;
  @Index(unique:true)
  String? name;
  List<byte>? imageBytes;
}



@collection
class RegistryBox {
  late int id;
  @Index(unique: true, hash: true, composite: ['transactionIndex'])
  String? registryId;
  String? parentId;
  int? transactionIndex;
  String? ttransaction;
}

@collection
class HistoryQueueHeadIdx {
  // Фиксируем ID = 0, чтобы в таблице всегда была ровно одна запись
  int id = 0; 
  // начальное значение 1, потому что 0 - обозначает актуальные данные
  int value = 1;
}

@collection
class HistoryQueueTailIdx {
  int id = 0; 
  int value = 1;
}

class IsarStorage extends LocalStorage {
  IsarStorage();

  late Isar isar;

  @override
  Future<void> init() async {
    // open storage
    final String dir = kIsWeb 
      ? '' 
      // ? Isar.sqliteInMemory 
      : (await getApplicationDocumentsDirectory()).path;
    const IsarEngine engine = kIsWeb 
      ? IsarEngine.sqlite 
      : IsarEngine.isar;
    if (kIsWeb) {
      // isar.js / isar.wasm в репозиторий НЕ коммитим (блобы в git — плохая
      // практика): Isar.initialize() без аргументов грузит их в рантайме
      // с CDN (unpkg.com/isar_plus@<version>/isar.wasm).
      await Isar.initialize();
    }
    isar = Isar.open(
      schemas: [
        OperationalBoxSchema,
        ModelBoxSchema,
        ImageBoxSchema,
        RegistryBoxSchema,
        HistoryQueueHeadIdxSchema,
        HistoryQueueTailIdxSchema],
      directory: dir,
      engine: engine
    );
  }

  // todo: Нужно уменьшить количество интерфейсов для operational box
  @override
  String? getUserId() {
    return isar.operationalBoxs.where().nameEqualTo('userId').findFirst()?.data.toString();
  }

  @override
  Future<void> setUserId(String userId) async {
    isar.write((isar) {
      isar.operationalBoxs.put(
        OperationalBox()
        ..id = isar.operationalBoxs.autoIncrement()
        ..name = 'userId'
        ..data = userId
      );
    });
  }

  @override
  String? getOperational(String key) {
    return isar.operationalBoxs.where().nameEqualTo(key).findFirst()?.data.toString();
  }

  @override
  Future<void> setOperational(String key, String value) async {
    isar.write((isar) {
      isar.operationalBoxs.put(
        OperationalBox()
        ..id = isar.operationalBoxs.autoIncrement()
        ..name = key
        ..data = value
      );
    });
  }

  // # Per-user settings/secrets (OperationalBox, local-only).
  Map<String, dynamic>? _getSettingsBox(String name) {
    final serialized = isar.operationalBoxs.where().nameEqualTo(name).findFirst()?.data;
    if (serialized == null) return null;
    final json = jsonDecode(serialized);
    return json is Map<String, dynamic> ? json : null;
  }

  @override
  Map<String, dynamic>? getUserSettings(String userId) => _getSettingsBox('settings.$userId');

  @override
  Future<void> setUserSettings(String userId, Map<String, dynamic> settings) async {
    isar.write((isar) {
      isar.operationalBoxs.put(
        OperationalBox()
        ..id = isar.operationalBoxs.autoIncrement()
        ..name = 'settings.$userId'
        ..data = jsonEncode(settings)
      );
    });
  }

  @override
  Map<String, dynamic>? getUserSecrets(String userId) => _getSettingsBox('secrets.$userId');

  @override
  Future<void> setUserSecrets(String userId, Map<String, dynamic> secrets) async {
    isar.write((isar) {
      isar.operationalBoxs.put(
        OperationalBox()
        ..id = isar.operationalBoxs.autoIncrement()
        ..name = 'secrets.$userId'
        ..data = jsonEncode(secrets)
      );
    });
  }

  @override
  Uint8List? getImage(String id) {
   List<byte>? imageBytes = isar.imageBoxs.where().nameEqualTo(id).findFirst()?.imageBytes;
   if(imageBytes == null){
   return null;
   }
   return Uint8List.fromList(imageBytes);
  }

@override
  Future<void> storeImage(String id, List<byte> imageBytes) async{
    isar.write((isar) {
      isar.imageBoxs.put(
        ImageBox()
        ..id = isar.imageBoxs.autoIncrement()
        ..name = id
        ..imageBytes = imageBytes
      );
    });
  }
  @override
  dynamic getOpItem(String id) {
    String? serializedItem = isar.operationalBoxs.where().nameEqualTo(id).findFirst()?.data;
    if (serializedItem != null) {
      final json = jsonDecode(serializedItem);
      if (json is List) {
        return json
          .map((e) => (models[e['type']] ?? NavStackEntry.fromJson).call(e))
          .where((e) => e != null)
          .toList();
      } else {
        return models[json['type']]?.call(json);
      }
    }
  }

  @override
  Future<void> storeOpItem(String id, dynamic item) async {
    isar.write((isar) {
      if (item is Model || item is NavStackEntry || item is List<NavStackEntry>) {
        String? serializedItem = jsonEncode(item);
        isar.operationalBoxs.put(
          OperationalBox()
          ..id = isar.operationalBoxs.autoIncrement()
          ..name = id
          ..data = serializedItem
        );
      }
    });
  }

  @override
  dynamic getItem({required String id}) {
    // Get item by ID
    String? serializedItem = isar.modelBoxs.where().modelIdEqualTo(id).historyIdxEqualTo(0).findFirst()?.modelData;
    if (serializedItem != null) {
      final json = jsonDecode(serializedItem);
      return models[json['type']]?.call(json);
    }
  }

   @override
  Map<String, T> getItems<T>(List<String> ids) {
    // Get item by ID
    Map<String, T> items = {};
    if (ids.isEmpty) return items;
    final List<ModelBox> rawModels = isar
      .modelBoxs
      .where()
      .anyOf(
        ids,
        (q, String id) => q.modelIdEqualTo(id).historyIdxEqualTo(0)
      )
      .findAll();
    final List<String?> serializedItems = rawModels.map((model) => model.modelData).toList();
    serializedItems.forEach((String? serializedItem) {
      if (serializedItem != null) {
        final json = jsonDecode(serializedItem);
        items[json['id']] = models[json['type']]?.call(json);
      }
    });
    return items;
  }

   @override
  Future<void> storeItem(dynamic item) async {
    if (item is Model) {
      String? serializedItem = jsonEncode(item);
      isar.write((isar) {
        isar.modelBoxs.put(
          ModelBox()
          ..id = isar.modelBoxs.autoIncrement()
          ..modelId = item.id
          ..historyIdx = 0
          ..modelData = serializedItem
        );
        final tailIdx = isar.historyQueueTailIdxs.get(0) ?? HistoryQueueTailIdx();
        isar.modelBoxs.put(
          ModelBox()
          ..id = isar.modelBoxs.autoIncrement()
          ..modelId = item.id
          ..historyIdx = tailIdx.value
          ..modelData = serializedItem
        );
      });
    } else if (item is Registry) {
      List<RegistryBox> rawRegistry = [];
      for (final t in item.transactions.entries) {
        rawRegistry.add(RegistryBox()
          ..id = isar.registryBoxs.autoIncrement()
          ..parentId = item.parentId
          ..registryId = item.id
          ..transactionIndex = t.key
          ..ttransaction = jsonEncode(t.value)
        );
      }
      isar.write((isar) {
        isar.registryBoxs.putAll(rawRegistry);
      });
    }
  }

  @override
  Future<int> storeItems(Map<String, dynamic> items) async {
    final rawModels = items
      .entries
      .where((entry) => entry.value is Model)
      .map((entry) => ModelBox()
        ..id = isar.modelBoxs.autoIncrement()
        ..modelId = entry.key
        ..historyIdx = 0
        ..modelData = jsonEncode(entry.value)
      ).toList();
    List<RegistryBox> rawRegistry = [];
    for (final r in items.entries.where((entry) => entry.value is Registry)) {
      for (final t in r.value.transactions.entries) {
        rawRegistry.add(RegistryBox()
          ..id = isar.registryBoxs.autoIncrement()
          ..parentId = r.value.metadata.parentId
          ..registryId = r.key
          ..transactionIndex = t.key
          ..ttransaction = jsonEncode(t.value)
        );
      }
    }
    isar.write((isar) {
      isar.modelBoxs.putAll(rawModels);
      isar.registryBoxs.putAll(rawRegistry);
      final tailIdx = isar.historyQueueTailIdxs.get(0) ?? HistoryQueueTailIdx();
      final rawHistoricalModels = rawModels.map((e) => e.copyWith(
        historyIdx: tailIdx.value,
        id: isar.modelBoxs.autoIncrement())
      ).toList();
      isar.modelBoxs.putAll(rawHistoricalModels);
    });
    return rawModels.length + rawRegistry.length;
  }

  @override
  Future<void> deleteItem(String id) async {
    isar.write((isar) => isar.modelBoxs.where().modelIdEqualTo(id).historyIdxEqualTo(0).deleteFirst());
  }

  /// Reads registry by [id] or [parentId] with [count] of last   s if these are exists.
  @override
  Registry? getRegistry({String? id, String? parentId, int count = 5}) {
    // Get item by parent ID
    String? registryId;
    String? registryParentId;
    Map<String, dynamic> transactions = Map.fromEntries(isar
      .registryBoxs
      .where()
      .parentIdEqualTo(parentId)
      // .registryIdEqualTo(id)
      // .sortByTransactionIndex()
      .sortByTransactionIndexDesc()
      .findAll(limit: count)
      .where((e) => e.ttransaction != null)
      .map((e) {
        registryId = e.registryId;
        registryParentId = e.parentId;
        return MapEntry(e.transactionIndex!.toString(), jsonDecode(e.ttransaction!));
      }));
    if (transactions.isNotEmpty) {
      return Registry.fromJson({
        'transactions': transactions,
        'metadata': <String, dynamic>{'id': registryId ?? id, 'parentId': registryParentId ?? parentId}}); // todo: bullshit
    }
  }

  @override
  Map<String, dynamic> getNextItemsFromHistoryQueue() {

    Map<String, dynamic> items = {};

    isar.write((isar) {
      var headIdx = isar.historyQueueHeadIdxs.get(0) ?? HistoryQueueHeadIdx();
      var tailIdx = isar.historyQueueTailIdxs.get(0) ?? HistoryQueueTailIdx();

      // Сперва извлекаем все элементы из базы
      final List<ModelBox> rawModels = isar.modelBoxs.where().historyIdxEqualTo(headIdx.value).findAll();

      // Если их нет, и счетчики равны - сбрасываем счетчики
      if (rawModels.isEmpty && headIdx.value >= tailIdx.value) {
        headIdx = HistoryQueueHeadIdx();
        tailIdx = HistoryQueueTailIdx();
      } else {
        // Инкрементируем tailIdx
        tailIdx.value += 1;
      }

      // Если они есть, конструируем из них объекты
      final List<String?> serializedItems = rawModels.map((model) => model.modelData).toList();
      serializedItems.forEach((String? serializedItem) {
        if (serializedItem != null) {
          final json = jsonDecode(serializedItem);
          items[json['id']] = models[json['type']]?.call(json);
        }
      });

      isar.historyQueueHeadIdxs.put(headIdx);
      isar.historyQueueTailIdxs.put(tailIdx);
    });
    return items;
  }

  // Increments history queue head index and deletes these historical data.
  @override
  void clearHistoryQueueHead() {
    isar.write((isar) {
      var headIdx = isar.historyQueueHeadIdxs.get(0) ?? HistoryQueueHeadIdx();
      var tailIdx = isar.historyQueueTailIdxs.get(0) ?? HistoryQueueTailIdx();

      // Удаляем все модели с текущим headIdx
      isar.modelBoxs.where().historyIdxEqualTo(headIdx.value).deleteAll();

      // Счетчик головы не может быть больше счетчика хвоста
      if (headIdx.value >= tailIdx.value) {
        // Если так, то накопленные элементы мы уже удалили, поэтому можно сбросить и счетчики
        headIdx = HistoryQueueHeadIdx();
        tailIdx = HistoryQueueTailIdx();
      } else {
        // В штатном режиме инкрементируем голову и пробуем сбросить счетчики
        headIdx.value += 1;
        if (headIdx.value == tailIdx.value) {
          // Если накопленных элементов больше нет, то сбрасываем счетчики
          if (isar.modelBoxs.where().historyIdxEqualTo(tailIdx.value).findFirst() != null) {
            headIdx = HistoryQueueHeadIdx();
            tailIdx = HistoryQueueTailIdx();
          }
        }
      }
      isar.historyQueueTailIdxs.put(tailIdx);
      isar.historyQueueHeadIdxs.put(headIdx);
    });
  }
}
