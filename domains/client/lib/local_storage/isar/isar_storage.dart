import 'dart:async';
import 'dart:convert';
import 'dart:typed_data';
import 'package:kinnee/repository/alpha_log.dart';
import 'package:kinnee/repository/navigation/navigation_stack.dart';
import 'package:flutter/foundation.dart' show kIsWeb;

import 'package:isar_plus/isar_plus.dart';
import 'package:path_provider/path_provider.dart';

import 'package:kinnee/repository/models/models.dart';

import '../local_storage.dart';

import 'web_idb_stub.dart' if (dart.library.html) 'web_idb_web.dart';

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

  // init() может упасть до присвоения isar (битые wasm-блобы, ошибка
  // открытия БД). locateUser ловит исключение init() и продолжает работу,
  // после чего читает getUserId() - чтение неинициализированного late-поля
  // роняло сплэш с LateInitializationError. Готовые к работе геттеры
  // возвращают null, как будто данных еще нет.
  bool _ready = false;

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
      // isar.js / isar.wasm вендорены в web/ (раньше грузились с CDN
      // unpkg.com, что вешало repository.init() при недоступном CDN:
      // сплэш держался до 30-секундного таймаута, хранилище оставалось
      // мертвым). Относительный путь резолвится от <base href>,
      // т.е. /social_mind/isar.wasm на GitHub Pages.
      await Isar.initialize('isar.wasm');
    }
    try {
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
      _ready = true;
    } catch (error) {
      // Несовместимая схема старой версии (или битая БД): на web можно
      // пересоздать - данные дорастут синком с remote. На нативе удалять
      // файлы документа вслепую опасно, оставляем как было (guard'ы _ready
      // деградируют до офлайн-режима).
      alphaLog('isar.open.failed', error: error);
      if (!kIsWeb) return;
      // deleteDatabase блокируется открытыми соединениями, а упавший
      // Isar.open оставляет свой коннект жить в этой сессии - удалить БД
      // и переоткрыть её в том же запуске нельзя. Перезагружаем страницу:
      // на свежей загрузке коннектов нет, удаление завершается, open
      // проходит. Флаг в sessionStorage защищает от цикла перезагрузок:
      // если и после пересоздания open падает - деградируем в офлайн.
      if (webRecreateAttempted()) {
        alphaLog('isar.recreate.already_attempted');
        return;
      }
      markWebRecreateAttempted();
      alphaLog('isar.recreate_web_database', id: _webIdbName);
      await _deleteWebDatabase();
      reloadWebPage();
      // Страница перезагружается; сюда не доходим.
      await Future<void>.delayed(const Duration(seconds: 5));
      return;
    }
  }

  // Web-специфика (sessionStorage/reload) - через условный импорт, чтобы
  // package:web не попадал в нативные сборки и VM-тесты (dart:js_interop
  // там недоступен и ломает компиляцию тестов).
  static bool webRecreateAttempted() => recreateAttempted();

  static void markWebRecreateAttempted() => markRecreateAttempted();

  static void reloadWebPage() => reloadPage();

  // БД, созданная старой версией приложения, не содержит новых индексов
  // (IsarError: "no such index: ModelBox_historyIdx" - история изменений
  // добавила составной индекс (modelId, historyIdx)). Isar при открытии
  // такие схемы НЕ мигрирует: open падает, init() у репозитория ловит
  // исключение и работает дальше с мёртвым хранилищем, а первый же запрос
  // к нему в рантайме (например getItem при открытии домена) кидает
  // LateInitializationError - в release это серый экран.
  // БД нечитаема при каждом следующем запуске, единственный путь
  // восстановить работу - пересоздать её: локальные данные - кеш remote
  // (доедут синком), теряются только несинхронизированные правки прошлых
  // сессий, которые и так были недоступны.
  static const _webIdbName = 'isar-relaxed-idb';

  Future<void> _deleteWebDatabase() => deleteIdbDatabase(_webIdbName);

  // todo: Нужно уменьшить количество интерфейсов для operational box
  @override
  String? getUserId() {
    if (!_ready) return null;
    return isar.operationalBoxs.where().nameEqualTo('userId').findFirst()?.data.toString();
  }

  @override
  Future<void> setUserId(String userId) async {
    if (!_ready) return;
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
    if (!_ready) return null;
    return isar.operationalBoxs.where().nameEqualTo(key).findFirst()?.data.toString();
  }

  @override
  Future<void> setOperational(String key, String value) async {
    if (!_ready) return;
    isar.write((isar) {
      // Upsert по name: OperationalBox без ключа-дубликата растёт
      // неограниченно, а findFirst() читает СТАРЕЙШУЮ строку (холодный
      // контур пишет cold.state каждый подтверждённый цикл - RFC #211
      // PR-2; ревью PR #240, замечание 1).
      final existing = isar.operationalBoxs.where().nameEqualTo(key).findFirst();
      isar.operationalBoxs.put(
        OperationalBox()
        ..id = existing?.id ?? isar.operationalBoxs.autoIncrement()
        ..name = key
        ..data = value
      );
    });
  }

  // # Per-user settings/secrets (OperationalBox, local-only).
  Map<String, dynamic>? _getSettingsBox(String name) {
    if (!_ready) return null;
    final serialized = isar.operationalBoxs.where().nameEqualTo(name).findFirst()?.data;
    if (serialized == null) return null;
    final json = jsonDecode(serialized);
    return json is Map<String, dynamic> ? json : null;
  }

  @override
  Map<String, dynamic>? getUserSettings(String userId) => _getSettingsBox('settings.$userId');

  @override
  Future<void> setUserSettings(String userId, Map<String, dynamic> settings) async {
    if (!_ready) return;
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
    if (!_ready) return;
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
   if (!_ready) return null;
   List<byte>? imageBytes = isar.imageBoxs.where().nameEqualTo(id).findFirst()?.imageBytes;
   if(imageBytes == null){
   return null;
   }
   return Uint8List.fromList(imageBytes);
  }

@override
  Future<void> storeImage(String id, List<byte> imageBytes) async{
    if (!_ready) return;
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
  Future<void> deleteImage(String id) async {
    if (!_ready) return;
    isar.write((isar) {
      isar.imageBoxs.where().nameEqualTo(id).deleteAll();
    });
  }
  @override
  dynamic getOpItem(String id) {
    if (!_ready) return null;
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
    if (!_ready) return;
    isar.write((isar) {
      if (item is Model || item is NavStackEntry || item is List<NavStackEntry>) {
        String? serializedItem = jsonEncode(item);
        // Upsert по name (см. setOperational): op-item с тем же id -
        // обновление, а не новая строка (findFirst читает старейшую).
        final existing =
            isar.operationalBoxs.where().nameEqualTo(id).findFirst();
        isar.operationalBoxs.put(
          OperationalBox()
          ..id = existing?.id ?? isar.operationalBoxs.autoIncrement()
          ..name = id
          ..data = serializedItem
        );
      }
    });
  }

  @override
  dynamic getItem({required String id}) {
    // Get item by ID
    if (!_ready) return null;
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
    if (!_ready) return items;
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
    if (!_ready) return;
    countWrites(1);
    if (item is Model) {
      String? serializedItem = jsonEncode(item);
      isar.write((isar) {
        final headIdx = isar.historyQueueHeadIdxs.get(0) ?? HistoryQueueHeadIdx();
        // Текущее состояние ДО записи - база для 3-way ребейза (_rebaseModel).
        final ModelBox? oldRow = isar.modelBoxs.where()
            .modelIdEqualTo(item.id)
            .historyIdxEqualTo(0)
            .findFirst();
        // Есть ли уже строка модели в head-пакете (база снята ранее в этом окне).
        final bool hasRowAtHead = oldRow != null &&
            isar.modelBoxs.where()
                .modelIdEqualTo(item.id)
                .historyIdxEqualTo(headIdx.value)
                .findFirst() != null;
        // Снимок СТАРОГО состояния в head-пакет: getNextItemsFromHistoryQueue
        // читает строки head-пакета как oldItems для ребейза. Без снимка базой
        // ребейза становится само новое состояние -> ребейз считает поля
        // "неизмененными локально" и отдает приоритет remote - локальные правки
        // терялись (e2e acquaintance: rename домена не доезжал до второй
        // стороны).
        if (oldRow != null && !hasRowAtHead) {
          isar.modelBoxs.put(
            ModelBox()
            ..id = isar.modelBoxs.autoIncrement()
            ..modelId = item.id
            ..historyIdx = headIdx.value
            ..modelData = oldRow.modelData
          );
        }
        // Строка нового состояния. Для СУЩЕСТВУЮЩЕЙ модели - в пакет head+1:
        // getNext берет последнюю строку модели в пакете, и новая строка
        // затерла бы базу ребейза в head. Для НОВОЙ модели (oldRow == null)
        // база - само создание: строка идет в пакет head (так же читает ее
        // getNext до clear). clearHistoryQueueHead потом продвигает head на
        // пакет пачки, и состояние этой записи становится базой следующего
        // окна (blocker-2 ревью). Существующую строку пакета перезаписываем
        // (составной индекс (modelId, historyIdx) уникален).
        isar.modelBoxs.where()
            .modelIdEqualTo(item.id)
            .historyIdxEqualTo(oldRow == null ? headIdx.value : headIdx.value + 1)
            .deleteAll();
        isar.modelBoxs.put(
          ModelBox()
          ..id = isar.modelBoxs.autoIncrement()
          ..modelId = item.id
          ..historyIdx = oldRow == null ? headIdx.value : headIdx.value + 1
          ..modelData = serializedItem
        );
        // Актуальная копия (historyIdx = 0).
        isar.modelBoxs.put(
          ModelBox()
          ..id = isar.modelBoxs.autoIncrement()
          ..modelId = item.id
          ..historyIdx = 0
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
    if (!_ready) return 0;
    countWrites(items.length);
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
      final tailIdx = isar.historyQueueTailIdxs.get(0) ?? HistoryQueueTailIdx();
      final headIdx = isar.historyQueueHeadIdxs.get(0) ?? HistoryQueueHeadIdx();
      for (final entry in rawModels) {
        final ModelBox? oldRow = isar.modelBoxs.where()
            .modelIdEqualTo(entry.modelId!)
            .historyIdxEqualTo(0)
            .findFirst();
        final bool hasRowAtHead = oldRow != null &&
            isar.modelBoxs.where()
                .modelIdEqualTo(entry.modelId!)
                .historyIdxEqualTo(headIdx.value)
                .findFirst() != null;
        // Снимок старого состояния в head - база для 3-way ребейза
        // (см. комментарий в storeItem).
        if (oldRow != null && !hasRowAtHead) {
          isar.modelBoxs.put(
            ModelBox()
            ..id = isar.modelBoxs.autoIncrement()
            ..modelId = entry.modelId
            ..historyIdx = headIdx.value
            ..modelData = oldRow.modelData
          );
        }
        // Строка нового состояния в пакете head+1 (пакет пачки, см.
        // комментарий в storeItem): clearHistoryQueueHead потом продвигает
        // head на этот пакет, и отправленное/слитое состояние становится
        // базой следующего окна (blocker-2 ревью). Строка локальной пачки
        // уже может сидеть в head+1 (storeItem при записи правки) -
        // success-path storeItems (слитое состояние) ПЕРЕЗАПИСЫВАЕТ её:
        // составной индекс (modelId, historyIdx) уникален, второй put с тем
        // же ключом бросил бы IsarError. Для НОВОЙ модели база - создание,
        // строка идет в пакет head (см. storeItem).
        final int packetIdx = oldRow == null ? headIdx.value : headIdx.value + 1;
        isar.modelBoxs.where()
            .modelIdEqualTo(entry.modelId!)
            .historyIdxEqualTo(packetIdx)
            .deleteAll();
        isar.modelBoxs.put(entry.copyWith(
          historyIdx: packetIdx,
          id: isar.modelBoxs.autoIncrement(),
        ));
        // Актуальная копия (historyIdx = 0).
        isar.modelBoxs.put(entry);
      }
      isar.historyQueueTailIdxs.put(tailIdx);
      isar.registryBoxs.putAll(rawRegistry);
    });
    return rawModels.length + rawRegistry.length;
  }

  @override
  Future<void> deleteItem(String id) async {
    if (!_ready) return;
    isar.write((isar) => isar.modelBoxs.where().modelIdEqualTo(id).historyIdxEqualTo(0).deleteFirst());
  }

  /// Reads registry by [id] or [parentId] with [count] of last   s if these are exists.
  /// [id] задан - строки ИМЕННО этого реестра (защита от развилок
  /// `_knownRegistryOf`, резолв хранилища по id); иначе - строки родителя.
  /// Раньше фильтр по id был закомментирован: любой вызов с id возвращал
  /// строки родителя или null, и fork-защита была мертва.
  @override
  Registry? getRegistry({String? id, String? parentId, int count = 5}) {
    // Get item by parent ID
    if (!_ready) return null;
    String? registryId;
    String? registryParentId;
    final rows = (id != null
            ? isar.registryBoxs.where().registryIdEqualTo(id)
            : isar.registryBoxs.where().parentIdEqualTo(parentId))
        .sortByTransactionIndexDesc()
        .findAll(limit: count);
    Map<String, dynamic> transactions = Map.fromEntries(rows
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
    if (!_ready) return items;

    isar.write((isar) {
      var headIdx = isar.historyQueueHeadIdxs.get(0) ?? HistoryQueueHeadIdx();
      var tailIdx = isar.historyQueueTailIdxs.get(0) ?? HistoryQueueTailIdx();

      // Сперва извлекаем все элементы из базы
      final List<ModelBox> rawModels = isar.modelBoxs.where().historyIdxEqualTo(headIdx.value).findAll();

      // Если их нет, и счетчики равны - сбрасываем счетчики
      if (rawModels.isEmpty && headIdx.value >= tailIdx.value) {
        headIdx = HistoryQueueHeadIdx();
        tailIdx = HistoryQueueTailIdx();
        isar.historyQueueHeadIdxs.put(headIdx);
        isar.historyQueueTailIdxs.put(tailIdx);
      }

      // Если они есть, конструируем из них объекты
      final List<String?> serializedItems = rawModels.map((model) => model.modelData).toList();
      serializedItems.forEach((String? serializedItem) {
        if (serializedItem != null) {
          final json = jsonDecode(serializedItem);
          items[json['id']] = models[json['type']]?.call(json);
        }
      });
    });
    return items;
  }

  // База 3-way приёма mesh-пакета для ОДНОЙ модели (шаг 51, PR 4): та же
  // строка head-пакета, что читает getNextItemsFromHistoryQueue, но адресно
  // и без обхода пакета. Неразрушающе: пакет живёт до clearHistoryQueueHead.
  @override
  dynamic getHistoryHeadItem(String id) {
    if (!_ready) return null;
    final headIdx = isar.historyQueueHeadIdxs.get(0) ?? HistoryQueueHeadIdx();
    final ModelBox? row = isar.modelBoxs.where()
        .modelIdEqualTo(id)
        .historyIdxEqualTo(headIdx.value)
        .findFirst();
    final String? data = row?.modelData;
    if (data == null) return null;
    final json = jsonDecode(data);
    return models[json['type']]?.call(json);
  }

  // Отработавший пакет head удаляется; слитое/отправленное состояние из
  // пакета head+1 становится базой следующего окна синхронизации (blocker-2
  // ревью): иначе базой оставалась pre-rebase состояние, второй раунд давал
  // детерминированный ложный конфликт -> rollback -> потеря правок.
  // Полный путь закрытия окна (шаг 57): продвигает окно ВСЕХ моделей разом
  // (H += 1). Частичная отправка (замок схемы, изоляция по дизайну 57) зовёт
  // [confirmHistoryQueueHead] - окно закрывается только для отправленной
  // пачки. Два пути закрытия: полный - здесь, по-модельный - там.
  @override
  void clearHistoryQueueHead() {
    if (!_ready) return;
    isar.write((isar) {
      var headIdx = isar.historyQueueHeadIdxs.get(0) ?? HistoryQueueHeadIdx();
      var tailIdx = isar.historyQueueTailIdxs.get(0) ?? HistoryQueueTailIdx();

      // База отработавшего окна больше не нужна.
      isar.modelBoxs.where().historyIdxEqualTo(headIdx.value).deleteAll();

      // Пакет пачки (head+1) со слитым состоянием становится новым head.
      headIdx.value += 1;
      if (isar.modelBoxs.where().historyIdxEqualTo(headIdx.value).findAll().isEmpty) {
        // Очередь пуста - сбрасываем счетчики (base следующего окна снимет
        // storeItem/storeItems снапшотом в head).
        headIdx = HistoryQueueHeadIdx();
        tailIdx = HistoryQueueTailIdx();
      }
      isar.historyQueueTailIdxs.put(tailIdx);
      isar.historyQueueHeadIdxs.put(headIdx);
    });
  }

  // По-модельное закрытие окна (шаг 57, изоляция частичной отправки):
  // pend -> base для перечисленных id, строки прочих моделей и индекс
  // головы не трогаются. Порядок «удалить, потом положить» обязателен:
  // составной индекс (modelId, historyIdx) уникален, put до удаления
  // строки (id, h) бросил бы IsarError. Одна транзакция isar.write,
  // синхронная на native и web (тот же механизм, что clearHistoryQueueHead).
  // Пара «storeItems состояния окна -> confirm» выполняется в одном
  // синхронном отрезке без await (инвариант I5): правка пользователя между
  // ними вклинилась бы в pend и уехала в базу как «не изменённая локально».
  // countWrites не зовётся (I11): содержимое cur не меняется - экспонированию
  // нечего пересобирать.
  @override
  void confirmHistoryQueueHead(Iterable<String> modelIds) {
    if (!_ready) return;
    isar.write((isar) {
      final h = (isar.historyQueueHeadIdxs.get(0) ?? HistoryQueueHeadIdx()).value;
      for (final id in modelIds.toSet()) {
        final pend = isar.modelBoxs.where().modelIdEqualTo(id).historyIdxEqualTo(h + 1).findFirst();
        final hasCur = isar.modelBoxs.where().modelIdEqualTo(id).historyIdxEqualTo(0).findFirst() != null;
        isar.modelBoxs.where().modelIdEqualTo(id).historyIdxEqualTo(h).deleteAll();
        isar.modelBoxs.where().modelIdEqualTo(id).historyIdxEqualTo(h + 1).deleteAll();
        // Базой становится подтверждённое состояние окна. Без cur (удаление
        // подтверждено) - строки снимаются целиком (I8), мёртвая строка
        // удалённой модели не задерживается в head-пакете. Degenerat - id из
        // пачки без строки окна (прямой вызов в тестах): база просто
        // снимается, следующая правка storeItem-ом снимет cur в базу.
        if (hasCur && pend != null) {
          isar.modelBoxs.put(
            ModelBox()
            ..id = isar.modelBoxs.autoIncrement()
            ..modelId = id
            ..historyIdx = h
            ..modelData = pend.modelData
          );
        }
      }
    });
  }

  // Реестры ищутся по родителю (parentId), а не по registryId: у контейнера
  // могла быть несинкнутая копия реестра с другим id.
  @override
  Future<void> replaceRegistry({required String parentId, Registry? registry}) async {
    if (!_ready) return;
    // Замена обязана принадлежать контейнеру parentId: сброс чужим реестром
    // (расхождение id или parentId после ложного 'ahead' сверки) удалил бы
    // подтверждённые строки контейнера (прод-инцидент 17.12.2026, POCO).
    if (registry != null && registry.parentId != parentId) {
      alphaLog(
        'isar.replace_registry.skipped',
        id: parentId,
        status: 'replacement_of_other_container',
      );
      return;
    }
    isar.write((isar) {
      isar.registryBoxs.where().parentIdEqualTo(parentId).deleteAll();
    });
    if (registry != null) await storeItem(registry);
  }

  // Read-примитив холодного контура (RFC #211, дизайн 4.2): поток строк
  // historyIdx == 0 как хранится (modelData) - байт-стабильность для дедупа
  // корзин (D6): пакер не пересериализует, кладёт строку как есть.
  @override
  void forEachCurrentModel(void Function(String id, String modelData) visit) {
    if (!_ready) return;
    final rows = isar.modelBoxs.where().historyIdxEqualTo(0).findAll();
    for (final row in rows) {
      if (row.modelId != null && row.modelData != null) {
        visit(row.modelId!, row.modelData!);
      }
    }
  }

  // Строки реестров после курсоров: реестра нет в packedTo - только голова
  // (первый цикл не переупаковывает всё; дизайн 4.2/D8). Один запрос, группи-
  // ровка в памяти: строки реестров - единицы МБ, честный поток-примитив
  // пришёл бы в PR-2 вместе с чанкированием пакера.
  @override
  ColdRegistryTail readRegistryTail(Map<String, int> packedTo) {
    if (!_ready) return ColdRegistryTail();
    final heads = <String, int>{};
    final parentIds = <String, String>{};
    final tail = <String, List<Transaction>>{};
    final pendingRows = <String, List<(int, Transaction)>>{};
    final rows = isar.registryBoxs.where().findAll();
    for (final row in rows) {
      final rid = row.registryId;
      if (rid == null) continue;
      final idx = row.transactionIndex ?? 0;
      parentIds[rid] ??= row.parentId ?? '';
      final head = heads[rid] ?? -1;
      if (idx > head) heads[rid] = idx;
      // Реестра нет в курсорах - только голова (по дизайну).
      final cursor = packedTo[rid];
      if (cursor == null) continue;
      if (idx <= cursor) continue;
      final data = row.ttransaction;
      if (data == null) continue;
      final tx = Transaction.fromJson(
          Map<String, dynamic>.from(jsonDecode(data) as Map));
      (pendingRows[rid] ??= <(int, Transaction)>[]).add((idx, tx));
    }
    // По возрастанию индекса (порядок хвоста реестра).
    for (final entry in pendingRows.entries) {
      entry.value.sort((a, b) => a.$1.compareTo(b.$1));
      tail[entry.key] = [for (final (_, tx) in entry.value) tx];
    }
    return ColdRegistryTail(heads: heads, tail: tail, parentIds: parentIds);
  }

  // Pending-сигнал (D8/Ф15): id моделей со строками окна истории (H или
  // H+1). Строки берем из modelBoxs, не из queue - Ф15: несинхронизированные
  // правки перезапущенного устройства живут в очереди истории.
  @override
  Set<String> historyWindowIds() {
    if (!_ready) return const {};
    final h = (isar.historyQueueHeadIdxs.get(0) ?? HistoryQueueHeadIdx()).value;
    final ids = <String>{};
    for (final idx in [h, h + 1]) {
      final rows = isar.modelBoxs.where().historyIdxEqualTo(idx).findAll();
      for (final row in rows) {
        final id = row.modelId;
        if (id != null && id.isNotEmpty) ids.add(id);
      }
    }
    return ids;
  }
}
