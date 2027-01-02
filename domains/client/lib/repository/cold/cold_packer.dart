// RFC #211, D7/D6/D8: пакер CAS-снапшота и pending-пака холодного контура.
//
// Снапшот (D7): все строки ModelBox с historyIdx == 0 (forEachCurrentModel -
// байт-стабильность дедупа) + все строки реестров (readRegistryTail с
// курсорами -1 - двухпроходное чтение: первый проход с пустыми курсорами
// даёт перечень реестров и головы, второй с курсором -1 для каждого -
// все строки). Шардирование по id (D6): корзина = старший байт
// SHA-256(modelId); plaintext корзины - NDJSON строк modelData, отсортиро-
// ванных по id. Неизменная корзина -> тот же plaintext -> тот же
// plaintextHash -> тот же детерминированный nonce -> тот же хэш файла:
// неизменные корзины не перезаливаются (CAS, I2/I9).
//
// Реестры кладутся в корзины теми же NDJSON-строками: объект реестра
// отличается от модели наличием ключа `metadata` (у модели - `type`).
//
// Pending-пак (D8, Q5): документы pending-идов (historyWindowIds ∪
// repository.pendingModelIds) отдельным блоком kind 3 - закрывает web-дыру
// для неподтверждённых облаком правок (Ф15: после рестарта окно истории -
// единственный источник pending).
//
// Privacy (RG1): содержимое не печатается никогда - только счётчики и
// 8-символьные префиксы хэшей.
library;

import 'dart:convert';
import 'dart:typed_data';

import 'package:hashlib/hashlib.dart';

import '../../local_storage/local_storage.dart';
import '../models/models.dart';
import 'cold_format.dart';

/// Целевой размер plaintext корзины (D5): ≤ 4 МиБ сжатого; корзина делится,
/// когда NDJSON-строки перестают помещаться.
const int kColdBucketTargetBytes = 4 * 1024 * 1024;

/// Один запечатанный CAS-блок пакера: байты KCB1 + счётчики для манифеста.
class ColdPackedBlob {
  ColdPackedBlob({
    required this.kind,
    required this.bytes,
    required this.modelCount,
  });

  /// [kColdKindSnapshotBucket] / [kColdKindPending].
  final int kind;

  final Uint8List bytes;

  /// Сколько документов (строк NDJSON) в блоке.
  final int modelCount;

  /// hex SHA-256 файла -> путь `cas/ab/<hash>.blob` ([ColdCloudLayout.casPath]).
  String get hash => coldBlobName(bytes);
}

/// Результат упаковки снапшота: блоки + головы реестров на момент снапшота
/// (манифест `snapshot.registries`, D9).
class ColdPackedSnapshot {
  ColdPackedSnapshot({
    required this.blobs,
    required this.registryHeads,
    this.modelIds = const [],
  });

  final List<ColdPackedBlob> blobs;

  /// registryId -> голова (max transactionIndex) на момент снапшота.
  final Map<String, int> registryHeads;

  /// Все id актуальных документов (known-набор копии, D8).
  final List<String> modelIds;
}

/// Текущие документы хранилища одним чтением: id -> modelData-строка
/// как хранится (байт-стабильность дедупа, Ф1).
Map<String, String> readCurrentDocuments(LocalStorage storage) {
  final docs = <String, String>{};
  storage.forEachCurrentModel((id, modelData) => docs[id] = modelData);
  return docs;
}

/// Все строки реестров хранилища (для снапшота, D7): двухпроходное чтение
/// [LocalStorage.readRegistryTail] - курсор -1 для каждого реестра означает
/// «все строки». Возвращает реестры с полными транзакциями и их головы.
({Map<String, int> heads, List<Registry> registries}) readAllRegistries(
    LocalStorage storage) {
  final overview = storage.readRegistryTail(const {});
  final full = storage.readRegistryTail({
    for (final rid in overview.heads.keys) rid: -1,
  });
  final registries = <Registry>[];
  for (final entry in full.tail.entries) {
    final parentId = full.parentIds[entry.key] ?? '';
    final rows = entry.value;
    // Примитив не несёт самих индексов - восстанавливаем их от головы:
    // tail при курсоре -1 это ВСЕ строки по возрастанию индекса, последняя
    // - голова (head из overview). Реальные индексы сохраняются, арбитраж
    // сверки реестров сравнивает головы (max index), а не содержимое.
    final head = overview.heads[entry.key] ?? rows.length - 1;
    final registry = Registry(
      id: entry.key,
      parentId: parentId,
      transactions: {
        for (var i = 0; i < rows.length; i++)
          head - rows.length + 1 + i: rows[i],
      },
    );
    registries.add(registry);
  }
  return (heads: overview.heads, registries: registries);
}

/// Строка NDJSON документа реестра: отличается от модели ключом `metadata`.
String registryLine(Registry registry) => jsonEncode(registry.toJson());

/// Упаковать CAS-снапшот (D7/D6): модели по корзинам-хэшам id + реестры.
/// [dataKey]/[nonceKey] - подключи MK (D6); корзина с тем же содержимым
/// даёт байт-в-байт тот же блок (детерминированный nonce).
Future<ColdPackedSnapshot> packColdSnapshot(
  LocalStorage storage, {
  required Uint8List dataKey,
  required Uint8List nonceKey,
  List<Registry>? registries,
  Map<String, int>? registryHeads,
}) async {
  final docs = readCurrentDocuments(storage);
  final resolved = registries != null && registryHeads != null
      ? (heads: registryHeads, registries: registries)
      : readAllRegistries(storage);

  // # Корзины моделей: старший байт SHA-256(id) - 256 корзин (D6).
  final modelBuckets = <int, List<MapEntry<String, String>>>{};
  final ids = docs.keys.toList()..sort();
  for (final id in ids) {
    modelBuckets
        .putIfAbsent(sha256.convert(utf8.encode(id)).bytes[0], () => [])
        .add(MapEntry(id, docs[id]!));
  }

  final blobs = <ColdPackedBlob>[];
  for (final bucket in modelBuckets.values) {
    blobs.addAll(await _packNdjson(
      lines: [for (final e in bucket) e.value],
      kind: kColdKindSnapshotBucket,
      dataKey: dataKey,
      nonceKey: nonceKey,
    ));
  }

  // # Реестры: объект с ключом `metadata` в тех же корзинах-хэшах
  // `registryId` (читатель различает по ключу: у модели - `type`). Строки
  // сортируются по registryId - байт-стабильность дедупа корзин (D6)
  // не зависит от порядка итерации хвоста.
  final registryBuckets = <int, List<MapEntry<String, String>>>{};
  for (final registry in resolved.registries) {
    registryBuckets
        .putIfAbsent(
            sha256.convert(utf8.encode(registry.metadata.id)).bytes[0], () => [])
        .add(MapEntry(registry.metadata.id, registryLine(registry)));
  }
  for (final lines in registryBuckets.values) {
    final sorted = [...lines]..sort((a, b) => a.key.compareTo(b.key));
    blobs.addAll(await _packNdjson(
      lines: [for (final e in sorted) e.value],
      kind: kColdKindSnapshotBucket,
      dataKey: dataKey,
      nonceKey: nonceKey,
    ));
  }

  return ColdPackedSnapshot(
    blobs: blobs,
    registryHeads: resolved.heads,
    modelIds: ids,
  );
}

/// Результат упаковки pending-пака: блок + перечень pending-идов
/// (метаданные ColdStorageEntry.modelIds - сводка restore, PR-6).
class ColdPackedPending {
  ColdPackedPending({required this.blob, required this.modelIds});

  final ColdPackedBlob blob;

  /// id моделей в pending-паке.
  final List<String> modelIds;
}

/// Упаковать pending-пак (D8/Q5): актуальные документы перечисленных
/// pending-идов одним блоком kind 3 (пустой pending - null).
Future<ColdPackedPending?> packColdPending(
  LocalStorage storage, {
  required Set<String> modelIds,
  required Uint8List dataKey,
  required Uint8List nonceKey,
}) async {
  if (modelIds.isEmpty) return null;
  final docs = readCurrentDocuments(storage);
  final ids = modelIds.intersection(docs.keys.toSet()).toList()..sort();
  if (ids.isEmpty) return null;
  final blobs = await _packNdjson(
    lines: [for (final id in ids) docs[id]!],
    kind: kColdKindPending,
    dataKey: dataKey,
    nonceKey: nonceKey,
  );
  return ColdPackedPending(blob: blobs.first, modelIds: ids);
}

/// NDJSON-строки -> корзины ≤ [kColdBucketTargetBytes] -> запечатанные блоки.
Future<List<ColdPackedBlob>> _packNdjson({
  required List<String> lines,
  required int kind,
  required Uint8List dataKey,
  required Uint8List nonceKey,
}) async {
  final blobs = <ColdPackedBlob>[];
  var chunk = <String>[];
  var chunkBytes = 0;
  Future<void> flush() async {
    if (chunk.isEmpty) return;
    final plaintext = utf8.encode(chunk.join('\n'));
    final sealed = await sealColdBlock(
      kind: kind,
      plaintext: plaintext,
      dataKey: dataKey,
      nonceKey: nonceKey,
    );
    blobs.add(ColdPackedBlob(kind: kind, bytes: sealed, modelCount: chunk.length));
    chunk = <String>[];
    chunkBytes = 0;
  }

  for (final line in lines) {
    final lineBytes = utf8.encode(line).length + 1;
    if (chunkBytes + lineBytes > kColdBucketTargetBytes && chunk.isNotEmpty) {
      await flush();
    }
    chunk.add(line);
    chunkBytes += lineBytes;
  }
  await flush();
  return blobs;
}
