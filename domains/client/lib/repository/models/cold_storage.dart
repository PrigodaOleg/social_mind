part of 'models.dart';

/// Запись «что лежит в копии» (RFC #211, D1/4.1): один зашифрованный CAS-
/// блок (`blobHash` -> путь `cas/ab/<hash>.blob`) с цепочкой, по которой
/// устройство восстановит своё состояние и курсоры. Op-item в
/// `OperationalBox`, id per-user: `cold.entry.<uid>.<acct>.<kind>.<hash8>`.
///
/// Синком не ездит (D1 - CloudAccountMeta выше); курсоры `packedTo` и
/// `lastSeq` контура - соседний op-item `cold.state.<uid>.<acct>`,
/// перезаписывается после подтверждённой публикации (I2).
// ignore: must_be_immutable
class ColdStorageEntry extends Model {
  static const kindSnapshot = 'snapshot';
  static const kindDelta = 'delta';
  static const kindPending = 'pending';

  ColdStorageEntry({
    super.id,
    this.accountId = '',
    this.kind = kindSnapshot,
    this.blobHash = '',
    this.sizeBytes = 0,
    this.modelCount = 0,
    List<String>? modelIds,
    this.registryId,
    this.fromIdx,
    this.toIdx,
    List<String>? tombstones,
    DateTime? packedAt,
    this.seq = 0,
  })  : modelIds = modelIds ?? <String>[],
        tombstones = tombstones ?? <String>[],
        packedAt = packedAt ?? DateTime.now();

  ColdStorageEntry.fromJson(super.json)
      : accountId = (json['accountId'] ?? '') as String,
        kind = (json['kind'] ?? kindSnapshot) as String,
        blobHash = (json['blobHash'] ?? '') as String,
        sizeBytes = (json['sizeBytes'] as num?)?.toInt() ?? 0,
        modelCount = (json['modelCount'] as num?)?.toInt() ?? 0,
        modelIds = [
          for (final id in (json['modelIds'] ?? []) as List) id?.toString() ?? '',
        ],
        registryId = (json['registryId']) as String?,
        fromIdx = (json['fromIdx'] as num?)?.toInt(),
        toIdx = (json['toIdx'] as num?)?.toInt(),
        tombstones = [
          for (final id in (json['tombstones'] ?? []) as List) id?.toString() ?? '',
        ],
        packedAt = DateTime.tryParse(json['packedAt']?.toString() ?? '') ??
            DateTime.now(),
        seq = (json['seq'] as num?)?.toInt() ?? 0,
        super.fromJson();

  @override
  // ignore: overridden_fields
  final String type = 'ColdStorageEntry';

  /// List-пути формы JSON (см. [ModelFactory.jsonListPaths]): списки -
  /// только скалярные строки (id моделей и tombstones).
  static const jsonListPaths = ['modelIds', 'tombstones'];

  /// Аккаунт (`CloudAccountMeta.id`), в котором лежит блок.
  final String accountId;

  /// [kindSnapshot]/[kindDelta]/[kindPending].
  final String kind;

  /// hex SHA-256 файла -> путь `cas/ab/<hash>.blob` (D5: читатель всегда
  /// сверяет хэш имени с содержимым до расшифровки, I3).
  final String blobHash;

  final int sizeBytes;

  /// Сколько моделей в блоке (для сводки и прогресса).
  final int modelCount;

  /// id моделей в блоке - known-набор копии (D8: tombstones = known − cur).
  final List<String> modelIds;

  /// [kindDelta]: реестр диапазона.
  final String? registryId;

  /// [kindDelta]: диапазон `(from, to]` транзакций реестра.
  final int? fromIdx;
  final int? toIdx;

  /// [kindDelta]: удалённые модели (реестр удалений не журналирует, Ф4).
  final List<String> tombstones;

  /// Когда блок упакован.
  final DateTime packedAt;

  /// seq манифеста, в котором запись впервые опубликована.
  final int seq;

  /// id: `cold.entry.<uid>.<acct>.<kind>.<hash8>` (D1).
  static String idFor(
          String userId, String accountId, String kind, String blobHash) =>
      'cold.entry.$userId.$accountId.$kind.${blobHash.substring(0, blobHash.length >= 8 ? 8 : blobHash.length)}';

  ColdStorageEntry copyWith({
    String? id,
    String? accountId,
    String? kind,
    String? blobHash,
    int? sizeBytes,
    int? modelCount,
    List<String>? modelIds,
    String? registryId,
    int? fromIdx,
    int? toIdx,
    List<String>? tombstones,
    DateTime? packedAt,
    int? seq,
  }) {
    return ColdStorageEntry(
      id: id ?? this.id,
      accountId: accountId ?? this.accountId,
      kind: kind ?? this.kind,
      blobHash: blobHash ?? this.blobHash,
      sizeBytes: sizeBytes ?? this.sizeBytes,
      modelCount: modelCount ?? this.modelCount,
      modelIds: modelIds ?? List<String>.from(this.modelIds),
      registryId: registryId ?? this.registryId,
      fromIdx: fromIdx ?? this.fromIdx,
      toIdx: toIdx ?? this.toIdx,
      tombstones: tombstones ?? List<String>.from(this.tombstones),
      packedAt: packedAt ?? this.packedAt,
      seq: seq ?? this.seq,
    );
  }

  @override
  Map<String, dynamic> toJson() => super.toJson()
    ..addAll({
      'accountId': accountId,
      'kind': kind,
      'blobHash': blobHash,
      'sizeBytes': sizeBytes,
      'modelCount': modelCount,
      'modelIds': modelIds,
      'registryId': registryId,
      'fromIdx': fromIdx,
      'toIdx': toIdx,
      'tombstones': tombstones,
      'packedAt': packedAt.toIso8601String(),
      'seq': seq,
    });

  @override
  List<Object> get props => super.props + [
        accountId,
        kind,
        blobHash,
        sizeBytes,
        modelCount,
        modelIds,
        registryId ?? '',
        fromIdx ?? -1,
        toIdx ?? -1,
        tombstones,
        packedAt.millisecondsSinceEpoch,
        seq,
      ];
}
