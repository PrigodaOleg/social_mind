// RFC #211, D12/D7/I5: восстановление из холодной копии. Два режима -
// Fresh (локально нет данных личности: полный импорт) и Merge (данные есть:
// аддитивно, локальное не трогается). Деструктивной замены в v1 НЕТ
// (решение Q4, 31.12). Модели новых типов, пропущенные старой фабрикой
// (factory возвращает null), считаются и отдаются повторному Merge после
// обновления приложения (подсказка UI - PR-6).
//
// I3: каждый блок до расшифровки сверяется с хэшем имени. I5: restore
// применяется только к скачанному и проверенному - сначала вся цепочка
// расшифрована в память, затем запись (частичного импорта нет: сбой до
// записи не трогает локальное).
library;

import 'dart:convert';
import 'dart:typed_data';

import '../../local_storage/local_storage.dart';
import '../models/models.dart';
import 'cold_blob_provider.dart';
import 'cold_format.dart';
import 'cold_manifest.dart';
import 'cold_packer.dart' show readCurrentDocuments;

/// Режим restore (D12).
enum ColdRestoreMode { fresh, merge }

/// Автоопределение режима (раздел 6, шаг 5): Fresh, если локально нет
/// User-модели личности копии; иначе Merge.
ColdRestoreMode resolveRestoreMode(
    LocalStorage storage, ColdManifestIdentity identity) {
  final local = storage.getItem(id: identity.userId);
  return local == null ? ColdRestoreMode.fresh : ColdRestoreMode.merge;
}

/// Итог restore (экран итога - PR-6): «Восстановлено N моделей,
/// M конфликтов оставлены локальными».
class ColdRestoreResult {
  ColdRestoreResult({
    required this.mode,
    this.restoredModels = 0,
    this.keptLocal = 0,
    this.skippedUnknownTypes = 0,
    this.restoredRegistries = 0,
  });

  final ColdRestoreMode mode;

  /// Моделей записано в локальное хранилище (счётчик, итог - PR-6).
  int restoredModels = 0;

  /// Merge: модель есть локально и отличается - оставлено локальное,
  /// cold-версия остаётся в облаке (I7, Q4).
  int keptLocal = 0;

  /// Модели неизвестных типов (фабрика вернула null) - повторный Merge
  /// после обновления приложения (D12).
  int skippedUnknownTypes = 0;

  /// Реестров восстановлено (Fresh).
  int restoredRegistries = 0;

  @override
  String toString() => 'ColdRestoreResult(${mode.name}, restored: '
      '$restoredModels, keptLocal: $keptLocal, skipped: $skippedUnknownTypes, '
      'registries: $restoredRegistries)';
}

/// Ошибка restore с машинным кодом для UI (маппинг на ARB - PR-6).
class ColdRestoreException implements Exception {
  ColdRestoreException(this.code, [this.message = '']);
  final String code;
  final String message;

  @override
  String toString() => 'ColdRestoreException($code) $message';
}

/// Обнаружение копии в облаке (раздел 6, шаг 2): указатель `manifest.enc`
/// валиден - берём; иначе листинг `manifests/` и максимальный открывшийся
/// seq (D4). Нет копии / ключ не подошёл - null / исключение.
Future<ColdManifest?> discoverColdManifest(
  ColdBlobProvider provider, {
  required Uint8List dataKey,
}) async {
  ColdManifest? best;
  ColdFormatException? pointerError;
  final pointer = await provider.get(ColdCloudLayout.pointerPath);
  if (pointer != null) {
    try {
      return await openColdManifest(pointer, dataKey: dataKey);
    } on ColdFormatException catch (e) {
      pointerError = e;
    }
  }
  final paths = await provider.list('manifests/');
  for (final path in paths.reversed) {
    final bytes = await provider.get(path);
    if (bytes == null) continue;
    try {
      final manifest = await openColdManifest(bytes, dataKey: dataKey);
      if (best == null || manifest.seq > best.seq) best = manifest;
    } on ColdFormatException {
      continue;
    }
  }
  if (best != null) return best;
  if (pointerError != null && pointerError.code == 'format-too-new') {
    // Формат новее сборки - fail-closed, копия не трогается (D5).
    throw pointerError;
  }
  return null;
}

/// Разобрать NDJSON-строки блока на документы и реестры.
({List<Map<String, dynamic>> models, List<Registry> registries})
    _parseNdjson(List<int> plaintext) {
  final text = utf8.decode(plaintext);
  final models = <Map<String, dynamic>>[];
  final registries = <Registry>[];
  for (final line in text.split('\n')) {
    if (line.isEmpty) continue;
    final json = jsonDecode(line) as Map<String, dynamic>;
    if (json.containsKey('metadata')) {
      // Реестр (пакер кладёт объект с ключом `metadata`).
      final transactions = <int, Map<String, dynamic>>{};
      for (final entry
          in ((json['transactions'] ?? {}) as Map).entries) {
        transactions[int.parse(entry.key as String)] =
            Map<String, dynamic>.from(entry.value as Map);
      }
      registries.add(Registry.fromMaps(
        metadata: Map<String, dynamic>.from(json['metadata'] as Map),
        transactions: transactions,
      ));
    } else {
      models.add(json);
    }
  }
  return (models: models, registries: registries);
}

/// Скачать и расшифровать цепочку блоков манифеста (I3/I5): снапшот +
/// pending-паки всех устройств. Сбой хэша/расшифровки - исключение ДО
/// любой записи в локальное хранилище.
Future<({List<Map<String, dynamic>> models, List<Registry> registries})>
    downloadColdChain(
  ColdBlobProvider provider,
  ColdManifest manifest, {
  required Uint8List dataKey,
}) async {
  final models = <Map<String, dynamic>>[];
  final registries = <Registry>[];
  // Порядок: снапшот, затем pending-паки - pending-документ переопределяет
  // строку снапшота той же модели (он новее, D8).
  final blobHashes = <String>[
    ...manifest.snapshot.blobs,
    for (final p in manifest.pending) ...p.blobs,
  ];
  for (final hash in blobHashes) {
    final path = ColdCloudLayout.casPath(hash);
    final bytes = await provider.get(path);
    if (bytes == null) {
      // I4: манифест валиден только когда все его блоки присутствуют.
      throw ColdRestoreException('blob-missing', path);
    }
    verifyColdBlockName(bytes, hash);
    final plaintext = await openColdBlock(bytes, dataKey: dataKey);
    final parsed = _parseNdjson(plaintext);
    models.addAll(parsed.models);
    registries.addAll(parsed.registries);
  }
  return (models: models, registries: registries);
}

/// Применить расшифрованную цепочку к локальному хранилищу (D12).
/// [pending] - callback репозитория (Fresh: `requestRegistryReconcile` -
/// дальнейшее решает штатная сверка реестров); может быть null (тесты).
Future<ColdRestoreResult> restoreColdChain(
  LocalStorage storage, {
  required ColdManifest manifest,
  required List<Map<String, dynamic>> models,
  required List<Registry> registries,
  required Uint8List dataKey,
  ColdRestoreMode? mode,
  Future<void> Function()? pending,
}) async {
  final resolvedMode = mode ?? resolveRestoreMode(storage, manifest.identity);
  final result = ColdRestoreResult(mode: resolvedMode);

  // Модели новых типов, пропущенные фабрикой (null) - считаются (D12).
  final parsed = <Model>[];
  for (final json in models) {
    final type = (json['type'] ?? '') as String;
    final factory = storage.models[type];
    if (factory == null) {
      result.skippedUnknownTypes += 1;
      continue;
    }
    final model = factory(json);
    if (model == null) {
      result.skippedUnknownTypes += 1;
      continue;
    }
    parsed.add(model);
  }

  if (resolvedMode == ColdRestoreMode.fresh) {
    // Fresh: полный импорт пачками (I5 - цепочка уже в памяти и проверена).
    const batch = 200;
    for (var i = 0; i < parsed.length; i += batch) {
      await storage.storeItems({
        for (final m in parsed.sublist(
            i, i + batch > parsed.length ? parsed.length : i + batch))
          m.id: m,
      });
    }
    result.restoredModels = parsed.length;
    // Реестры: replaceRegistry - копия несёт полные строки, сверка реестров
    // получает головы (D7: иначе сверка не знает голов).
    for (final registry in registries) {
      await storage.replaceRegistry(
        parentId: registry.metadata.parentId,
        registry: registry,
      );
      result.restoredRegistries += 1;
    }
    // Дальнейшее решает штатная сверка: сервер впереди - входящие,
    // сервер пуст/позади - кластер переотправится (D12).
    await pending?.call();
    return result;
  }

  // Merge (D12, Q4): аддитивно. Локальные текущие документы одним чтением.
  final local = readCurrentDocuments(storage);
  final localJson = <String, Map<String, dynamic>>{};
  final additions = <String, Model>{};
  for (final model in parsed) {
    final existing = local[model.id];
    if (existing == null) {
      additions[model.id] = model;
    } else {
      localJson[model.id] ??=
          jsonDecode(local[model.id]!) as Map<String, dynamic>;
      if (jsonEncode(localJson[model.id]) == jsonEncode(model.toJson())) {
        // Одинаково - ничего не делаем.
      } else {
        // Конфликт «есть локально и отличается» - оставить локальное,
        // посчитать (I7: cold-версия остаётся в облаке).
        result.keptLocal += 1;
      }
    }
  }
  if (additions.isNotEmpty) {
    await storage.storeItems(additions);
  }
  result.restoredModels = additions.length;
  // Merge реестры не трогает: головы локальных кластеров - истина локальной
  // сессии; недостающие кластеры доедут штатной сверкой (D12).
  return result;
}

/// Полный restore одним вызовом: обнаружение уже сделано вызывающим
/// (сводка и выбор режима - UI, PR-6), здесь - скачивание и импорт.
Future<ColdRestoreResult> restoreColdCopy(
  LocalStorage storage, {
  required ColdBlobProvider provider,
  required ColdManifest manifest,
  required Uint8List dataKey,
  ColdRestoreMode? mode,
  Future<void> Function()? pending,
}) async {
  final chain = await downloadColdChain(provider, manifest, dataKey: dataKey);
  return restoreColdChain(
    storage,
    manifest: manifest,
    models: chain.models,
    registries: chain.registries,
    dataKey: dataKey,
    mode: mode,
    pending: pending,
  );
}
