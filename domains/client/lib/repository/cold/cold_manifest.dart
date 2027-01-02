// RFC #211, D9: манифест v1 - сводка цепочки копии: identity, обёртки MK,
// снапшот, дельты, pending. Истина - неизменяемые
// `manifests/<seq>-<hash>.enc` (CAS), `manifest.enc` - лишь кэш-указатель
// (D4). Манифест хранится зашифрованным (KCB1 kind 4, случайный nonce,
// dataKey) - провайдер видит только хэши, размеры и время (I9).
library;

import 'dart:convert';
import 'dart:typed_data';

import 'cold_format.dart';
import 'cold_keys.dart';

/// identity манифеста: чья копия (D9).
class ColdManifestIdentity {
  ColdManifestIdentity({
    required this.userId,
    required this.name,
    required this.dataVersion,
    required this.app,
  });

  final String userId;
  final String name;
  final int dataVersion;
  final String app;

  Map<String, dynamic> toJson() => {
        'userId': userId,
        'name': name,
        'dataVersion': dataVersion,
        'app': app,
      };

  factory ColdManifestIdentity.fromJson(Map<String, dynamic> json) =>
      ColdManifestIdentity(
        userId: (json['userId'] ?? '') as String,
        name: (json['name'] ?? '') as String,
        dataVersion: (json['dataVersion'] as num?)?.toInt() ?? 0,
        app: (json['app'] ?? '') as String,
      );

  @override
  bool operator ==(Object other) =>
      other is ColdManifestIdentity &&
      other.userId == userId &&
      other.name == name &&
      other.dataVersion == dataVersion &&
      other.app == app;

  @override
  int get hashCode => Object.hash(userId, name, dataVersion, app);
}

/// Снапшот-запись манифеста (D9): `snapshot: {seq, blobs, models,
/// registries}` - registries = головы реестров на момент снапшота; после
/// компакции deltas/pending очищаются, курсоры устройства = эти головы.
class ColdSnapshotRef {
  ColdSnapshotRef({
    required this.seq,
    required this.blobs,
    required this.models,
    required this.registries,
  });

  final int seq;
  final List<String> blobs;
  final int models;
  final Map<String, int> registries;

  Map<String, dynamic> toJson() => {
        'seq': seq,
        'blobs': blobs,
        'models': models,
        'registries': registries,
      };

  factory ColdSnapshotRef.fromJson(Map<String, dynamic> json) =>
      ColdSnapshotRef(
        seq: (json['seq'] as num?)?.toInt() ?? 0,
        blobs: [for (final b in (json['blobs'] ?? []) as List) b.toString()],
        models: (json['models'] as num?)?.toInt() ?? 0,
        registries: {
          for (final entry
              in ((json['registries'] ?? {}) as Map).entries)
            entry.key as String: (entry.value as num?)?.toInt() ?? 0,
        },
      );
}

/// Дельта-запись манифеста (D9). key = `<rid>:from:to` - дедуп при слиянии.
class ColdDeltaRef {
  ColdDeltaRef({
    required this.key,
    required this.blobs,
    required this.models,
    required this.tombstones,
    required this.at,
    required this.by,
  });

  final String key;
  final List<String> blobs;
  final int models;
  final int tombstones;
  final DateTime at;
  final String by;

  Map<String, dynamic> toJson() => {
        'key': key,
        'blobs': blobs,
        'models': models,
        'tombstones': tombstones,
        'at': at.toIso8601String(),
        'by': by,
      };

  factory ColdDeltaRef.fromJson(Map<String, dynamic> json) => ColdDeltaRef(
        key: (json['key'] ?? '') as String,
        blobs: [for (final b in (json['blobs'] ?? []) as List) b.toString()],
        models: (json['models'] as num?)?.toInt() ?? 0,
        tombstones: (json['tombstones'] as num?)?.toInt() ?? 0,
        at: DateTime.tryParse(json['at']?.toString() ?? '') ??
            DateTime.fromMillisecondsSinceEpoch(0),
        by: (json['by'] ?? '') as String,
      );
}

/// Pending-запись манифеста (D9): один блок на устройство, заменяется при
/// следующем цикле. Q5 (31.12): pending-пак в v1.
class ColdPendingRef {
  ColdPendingRef({
    required this.by,
    required this.blobs,
    required this.models,
    required this.at,
  });

  final String by;
  final List<String> blobs;
  final int models;
  final DateTime at;

  Map<String, dynamic> toJson() => {
        'by': by,
        'blobs': blobs,
        'models': models,
        'at': at.toIso8601String(),
      };

  factory ColdPendingRef.fromJson(Map<String, dynamic> json) =>
      ColdPendingRef(
        by: (json['by'] ?? '') as String,
        blobs: [for (final b in (json['blobs'] ?? []) as List) b.toString()],
        models: (json['models'] as num?)?.toInt() ?? 0,
        at: DateTime.tryParse(json['at']?.toString() ?? '') ??
            DateTime.fromMillisecondsSinceEpoch(0),
      );
}

/// Манифест копии (D9). Стратегия шага 40 (раздел 2.2): снапшот несёт
/// карту «домен -> хранилище» ([domainStorages]) и все кластеры, куда бы
/// они ни маршрутизировались - холодный контур от выбора транспорта не
/// зависит. `relay` - этап 2: поле зарезервировано, читатель v1 игнорирует
/// (R17: не наполняется).
class ColdManifest {
  ColdManifest({
    this.v = kColdFormatVersion,
    required this.seq,
    required this.writtenBy,
    required this.at,
    required this.identity,
    this.wrappers = const [],
    required this.snapshot,
    this.deltas = const [],
    this.pending = const [],
    this.domainStorages = const {},
  }) : relay = const [];

  final int v;
  final int seq;
  final String writtenBy;
  final DateTime at;
  final ColdManifestIdentity identity;
  final List<ColdKeyWrapper> wrappers;
  final ColdSnapshotRef snapshot;
  final List<ColdDeltaRef> deltas;
  final List<ColdPendingRef> pending;

  /// Карта «домен -> хранилище» (из `User.domainStorages`): восстановленное
  /// устройство знает, какой кластер куда маршрутизируется (2.2).
  final Map<String, String> domainStorages;

  /// Этап 2 (FRIEND_RELAY): [{"ownerPeerId","blobHash","sizeBytes",
  /// "expiresAt"}]. Зарезервировано, всегда пусто в v1.
  final List<Map<String, dynamic>> relay;

  Map<String, dynamic> toJson() => {
        'v': v,
        'seq': seq,
        'writtenBy': writtenBy,
        'at': at.toIso8601String(),
        'identity': identity.toJson(),
        'wrappers': [for (final w in wrappers) w.toJson()],
        'snapshot': snapshot.toJson(),
        'deltas': [for (final d in deltas) d.toJson()],
        'pending': [for (final p in pending) p.toJson()],
        'domainStorages': domainStorages,
        'relay': relay,
      };

  factory ColdManifest.fromJson(Map<String, dynamic> json) => ColdManifest(
        v: (json['v'] as num?)?.toInt() ?? 0,
        seq: (json['seq'] as num?)?.toInt() ?? 0,
        writtenBy: (json['writtenBy'] ?? '') as String,
        at: DateTime.tryParse(json['at']?.toString() ?? '') ??
            DateTime.fromMillisecondsSinceEpoch(0),
        identity: ColdManifestIdentity.fromJson(
            Map<String, dynamic>.from(json['identity'] as Map)),
        wrappers: [
          for (final w in (json['wrappers'] ?? []) as List)
            ColdKeyWrapper.fromJson(Map<String, dynamic>.from(w as Map)),
        ],
        snapshot: ColdSnapshotRef.fromJson(
            Map<String, dynamic>.from(json['snapshot'] as Map)),
        deltas: [
          for (final d in (json['deltas'] ?? []) as List)
            ColdDeltaRef.fromJson(Map<String, dynamic>.from(d as Map)),
        ],
        pending: [
          for (final p in (json['pending'] ?? []) as List)
            ColdPendingRef.fromJson(Map<String, dynamic>.from(p as Map)),
        ],
        domainStorages: (json['domainStorages'] ?? {}).cast<String, String>(),
      );

  /// hex SHA-256(байт манифеста) - имя `manifests/<seq>-<hash>.enc`.
  String blobHashOf(Uint8List sealedBytes) => coldBlobName(sealedBytes);

  /// Слияние манифестов двух устройств (D9/I6): записи коммутативны -
  /// объединение deltas (дедуп по key, при дубле - поздняя по at),
  /// объединение pending (по by, поздняя по at), snapshot с максимальным
  /// seq, обёртки объединяются по id, identity/relay - от старшего seq.
  static ColdManifest merge(ColdManifest a, ColdManifest b) {
    final older = a.seq <= b.seq ? a : b;
    final newer = a.seq <= b.seq ? b : a;
    final deltasByKey = <String, ColdDeltaRef>{};
    for (final d in [...older.deltas, ...newer.deltas]) {
      final existing = deltasByKey[d.key];
      if (existing == null || !d.at.isBefore(existing.at)) {
        deltasByKey[d.key] = d;
      }
    }
    final pendingByDevice = <String, ColdPendingRef>{};
    for (final p in [...older.pending, ...newer.pending]) {
      final existing = pendingByDevice[p.by];
      if (existing == null || !p.at.isBefore(existing.at)) {
        pendingByDevice[p.by] = p;
      }
    }
    final wrappersById = <String, ColdKeyWrapper>{};
    for (final w in [...older.wrappers, ...newer.wrappers]) {
      wrappersById[w.id] = w;
    }
    final snapshot =
        newer.snapshot.seq >= older.snapshot.seq ? newer.snapshot : older.snapshot;
    return ColdManifest(
      v: kColdFormatVersion,
      seq: newer.seq,
      writtenBy: newer.writtenBy,
      at: newer.at,
      identity: newer.identity,
      wrappers: wrappersById.values.toList(),
      snapshot: snapshot,
      deltas: deltasByKey.values.toList(),
      pending: pendingByDevice.values.toList(),
      domainStorages: {
        ...older.domainStorages,
        ...newer.domainStorages,
      },
    );
  }
}

/// Запечатать манифест: KCB1 kind 4, случайный nonce, dataKey (D6/D9).
Future<Uint8List> sealColdManifest(
  ColdManifest manifest, {
  required Uint8List dataKey,
  required Uint8List nonceKey,
}) =>
    sealColdBlock(
      kind: kColdKindManifest,
      plaintext: utf8.encode(jsonEncode(manifest.toJson())),
      dataKey: dataKey,
      nonceKey: nonceKey,
      compress: true,
      nonceOverride: randomManifestNonce(),
    );

/// Прочитать манифест (валидность = AEAD-тег сошёлся + v <=
/// kColdFormatVersion, I4; blobs присутствуют - проверяет контур по
/// провайдеру).
Future<ColdManifest> openColdManifest(
  Uint8List sealedBytes, {
  required Uint8List dataKey,
}) async {
  final plaintext = await openColdBlock(sealedBytes, dataKey: dataKey);
  final json =
      jsonDecode(utf8.decode(plaintext)) as Map<String, dynamic>;
  if (((json['v'] as num?)?.toInt() ?? 0) > kColdFormatVersion) {
    throw ColdFormatException('format-too-new', 'manifest v');
  }
  return ColdManifest.fromJson(json);
}
