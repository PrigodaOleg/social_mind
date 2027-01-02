// RFC #211, D10/D4.4: координатор цикла бэкапа холодного контура (PR-2).
//
// Цикл (D-раздел 4.4, PR-2 scope - снапшот + pending; дельты/компакция/GC -
// follow-up, CAS-дедуп делает полный снапшот дешёвым: неизменные корзины
// дают тот же хэш и не перезаливаются, D6):
//   0. MK из SecretStore, нет -> authRequired («нужна фраза», D11).
//   1. Чтение локального состояния (read-примитивы 4.2).
//   2. Упаковка снапшота + pending-пака (packer).
//   3. Загрузка блоков, пропуская известные облаку (CAS-адресация).
//   4. Публикация манифеста (D10): seq+1, CAS-указатель, при конфликте -
//      слияние и повтор (≤ 2, затем отложить - курсоры не двигаются, I2).
//   5. Read-your-write: перечитать указатель -> только потом курсоры и
//      op-записи ColdStorageEntry / cold.state (I2).
//
// Privacy (RG1/I9): контур шифрует ДО провайдера (KCB1); в логах - только
// счётчики и 8-символьные префиксы хэшей, содержание моделей не печатается.
library;

import 'dart:convert';
import 'dart:typed_data';

import 'package:hashlib/hashlib.dart';

import '../../local_storage/local_storage.dart';
import '../models/models.dart';
import 'cold_blob_provider.dart';
import 'cold_format.dart';
import 'cold_keys.dart';
import 'cold_manifest.dart';
import 'cold_packer.dart';
import 'secret_store.dart';

/// Ключ secure storage мастер-ключа (D14).
String coldMkKey(String userId) => 'cold.$userId.mk';

/// Ключ op-item курсоров контура (4.1): `cold.state.<uid>.<acct>`.
String coldStateId(String userId, String accountId) =>
    'cold.state.$userId.$accountId';

/// Итог одного цикла бэкапа. [status] - машинный код для UI (D16):
/// `published` (цикл подтверждён), `paused`, `key-required` (authRequired),
/// `idle`, `pointer-conflict` (отложено), `error`.
class ColdBackupResult {
  ColdBackupResult({
    required this.status,
    this.seq,
    this.uploadedBlobs = 0,
    this.skippedBlobs = 0,
    this.snapshotModels = 0,
    this.pendingModels = 0,
    this.detail,
  });

  final String status;
  final int? seq;
  final int uploadedBlobs;
  final int skippedBlobs;
  final int snapshotModels;
  final int pendingModels;
  final String? detail;

  @override
  String toString() =>
      'ColdBackupResult($status, seq: $seq, up: $uploadedBlobs, '
      'skip: $skippedBlobs, snapshot: $snapshotModels, pending: $pendingModels)';
}

/// Курсоры контура одного аккаунта (I2): двигаются только после
/// read-your-write подтверждения публикации.
class ColdLoopState {
  ColdLoopState({this.packedTo = const {}, this.lastSeq = 0});

  /// registryId -> голова реестра, упакованная в последний снапшот.
  /// Мутабельно: координатор двигает курсоры только после read-your-write
  /// подтверждения публикации (I2).
  Map<String, int> packedTo;

  /// seq последнего подтверждённого манифеста (I2).
  int lastSeq;

  Map<String, dynamic> toJson() => {'packedTo': packedTo, 'lastSeq': lastSeq};

  factory ColdLoopState.fromJson(Map<String, dynamic> json) => ColdLoopState(
        packedTo: (json['packedTo'] ?? {}).cast<String, int>(),
        lastSeq: (json['lastSeq'] as num?)?.toInt() ?? 0,
      );

  /// Чтение из op-item `cold.state.<uid>.<acct>` (отсутствует - нулевое).
  static ColdLoopState read(LocalStorage storage, String opId) {
    final raw = storage.getOperational(opId);
    if (raw == null || raw.isEmpty) return ColdLoopState();
    try {
      return ColdLoopState.fromJson(
          jsonDecode(raw) as Map<String, dynamic>);
    } on FormatException {
      return ColdLoopState();
    }
  }

  Future<void> write(LocalStorage storage, String opId) =>
      storage.setOperational(opId, jsonEncode(toJson()));
}

/// Координатор цикла бэкапа одного аккаунта (D2: контур в repository,
/// провайдер - только пути-байты). Тесты - на [MemoryColdBlobProvider];
/// реальные WebDAV/S3 - PR-3.
class ColdBackup {
  ColdBackup({
    required this.storage,
    required this.provider,
    required this.secretStore,
    required this.userId,
    required this.accountId,
    required this.deviceId,
    this.userName = '',
    this.dataVersion = 0,
    this.appVersion = '',
  });

  final LocalStorage storage;
  final ColdBlobProvider provider;
  final SecretStore secretStore;
  final String userId;
  final String accountId;

  /// Идентификатор устройства в манифесте (`writtenBy`, `pending.by`).
  final String deviceId;
  final String userName;
  final int dataVersion;
  final String appVersion;

  /// Часы цикла (инъекция - для тестов); дефолт - системные.
  DateTime Function() now = () => DateTime.now();

  /// Состояние контура (курсоры) - читается лениво в каждом цикле.
  ColdLoopState readState() => ColdLoopState.read(storage, coldStateId(userId, accountId));

  Future<ColdBackupResult> run({bool paused = false}) async {
    if (paused) return ColdBackupResult(status: 'paused');
    // 0. MK (D11): нет - authRequired, «нужна фраза».
    final mk = await secretStore.read(coldMkKey(userId));
    if (mk == null || mk.isEmpty) {
      return ColdBackupResult(status: 'key-required');
    }
    final masterKey = Uint8List.fromList(base64Decode(mk));
    final subkeys = await deriveSubkeys(masterKey);

    // 1-2. Упаковка: снапшот (полный - CAS дедупирует неизменные корзины)
    // + pending-пак (Q5).
    final snapshot = await packColdSnapshot(
      storage,
      dataKey: subkeys.dataKey,
      nonceKey: subkeys.nonceKey,
    );
    final pendingIds = storage.historyWindowIds();
    final pendingPack = await packColdPending(
      storage,
      modelIds: pendingIds,
      dataKey: subkeys.dataKey,
      nonceKey: subkeys.nonceKey,
    );
    if (snapshot.blobs.isEmpty && pendingPack == null) {
      return ColdBackupResult(status: 'idle');
    }

    // 3. Загрузка блоков, пропуская известные облаку (CAS: имя = хэш
    // содержимого - совпадение имени = совпадение байтов, D4).
    final known = await _knownCloudHashes();
    var uploaded = 0;
    var skipped = 0;
    final newBlobs = <String, ColdPackedBlob>{};
    final allBlobs = <ColdPackedBlob>[
      ...snapshot.blobs,
      ?pendingPack?.blob,
    ];
    for (final blob in allBlobs) {
      final path = ColdCloudLayout.casPath(blob.hash);
      if (known.contains(blob.hash)) {
        skipped += 1;
        continue;
      }
      await provider.put(path, blob.bytes);
      uploaded += 1;
      newBlobs[blob.hash] = blob;
    }

    // 4. Публикация манифеста (D10): указатель -> коммутативное слияние
    // при чужой публикации (I6) -> seq+1 -> CAS-указатель -> перечитать
    // (≤ 2 повторов, затем отложить - курсоры не двигаются, I2).
    var attempts = 0;
    while (true) {
      final remote = await _readRemoteManifest(dataKey: subkeys.dataKey);
      final seq = (remote?.seq ?? 0) + 1;
      // Мой снапшот - полный срез истины на этот цикл: seq выше чужого -
      // слияние выберет его (ColdManifest.merge берёт snapshot с max seq).
      // Pending - свой (по deviceId); чужие записи сохраняет слияние (D9).
      final draft = _withSeq(_myManifest(snapshot, pendingPack), seq);
      final mine =
          remote == null ? draft : ColdManifest.merge(remote, draft);
      final sealed = await sealColdManifest(
        mine,
        dataKey: subkeys.dataKey,
        nonceKey: subkeys.nonceKey,
      );
      final manifestHash = coldBlobName(sealed);
      final path = ColdCloudLayout.manifestPath(mine.seq, manifestHash);
      await provider.put(path, sealed);
      final pointerBytes = await provider.get(ColdCloudLayout.pointerPath);
      final ok = await provider.replacePointer(
        ColdCloudLayout.pointerPath,
        sealed,
        ifMatchHex: pointerBytes == null
            ? null
            : sha256.convert(pointerBytes).hex(),
      );
      if (!ok) {
        attempts += 1;
        if (attempts > 2) {
          // Чужое устройство публикует подряд: отложить (D10 шаг 7).
          // Курсоры не двигаются - следующий цикл переупакует (I2).
          return ColdBackupResult(
            status: 'pointer-conflict',
            uploadedBlobs: uploaded,
            skippedBlobs: skipped,
            snapshotModels: snapshot.modelIds.length,
            pendingModels: pendingPack?.blob.modelCount ?? 0,
          );
        }
        continue;
      }
      // 5. Read-your-write (I2): указатель читается и открывается моим seq.
      final verifyBytes = await provider.get(ColdCloudLayout.pointerPath);
      if (verifyBytes == null) {
        return ColdBackupResult(status: 'error', detail: 'pointer-missing');
      }
      ColdManifest published;
      try {
        published = await openColdManifest(verifyBytes, dataKey: subkeys.dataKey);
      } on ColdFormatException catch (e) {
        return ColdBackupResult(status: 'error', detail: e.code);
      }
      if (published.seq != mine.seq) {
        attempts += 1;
        if (attempts > 2) {
          return ColdBackupResult(
            status: 'pointer-conflict',
            uploadedBlobs: uploaded,
            skippedBlobs: skipped,
          );
        }
        continue;
      }
      await _confirmPublished(mine, snapshot, pendingPack, allBlobs);
      return ColdBackupResult(
        status: 'published',
        seq: mine.seq,
        uploadedBlobs: uploaded,
        skippedBlobs: skipped,
        snapshotModels: snapshot.modelIds.length,
        pendingModels: pendingPack?.blob.modelCount ?? 0,
      );
    }
  }

  ColdManifest _myManifest(
    ColdPackedSnapshot snapshot,
    ColdPackedPending? pendingPack,
  ) {
    // Мой снапшот - полный срез истины на этот цикл. Pending - только свой
    // (по deviceId); чужие сохраняет ColdManifest.merge при публикации.
    return ColdManifest(
      seq: 0,
      writtenBy: deviceId,
      at: now(),
      identity: ColdManifestIdentity(
        userId: userId,
        name: userName,
        dataVersion: dataVersion,
        app: appVersion,
      ),
      wrappers: const [],
      snapshot: ColdSnapshotRef(
        seq: 0,
        blobs: [for (final b in snapshot.blobs) b.hash],
        models: snapshot.modelIds.length,
        registries: snapshot.registryHeads,
      ),
      pending: [
        if (pendingPack != null)
          ColdPendingRef(
            by: deviceId,
            blobs: [pendingPack.blob.hash],
            models: pendingPack.blob.modelCount,
            at: now(),
          ),
      ],
      domainStorages: _domainStoragesOfMe(),
    );
  }

  /// Карта «домен -> хранилище» (2.2): из модели пользователя (снапшот несёт
  /// её сам - восстановленное устройство знает маршрутизацию кластеров).
  Map<String, String> _domainStoragesOfMe() {
    final me = storage.getItem(id: userId);
    if (me is User) {
      return Map<String, String>.from(me.domainStorages);
    }
    return const {};
  }

  ColdManifest _withSeq(ColdManifest manifest, int seq) {
    final snapshot = ColdSnapshotRef(
      seq: seq,
      blobs: manifest.snapshot.blobs,
      models: manifest.snapshot.models,
      registries: manifest.snapshot.registries,
    );
    return ColdManifest(
      seq: seq,
      writtenBy: manifest.writtenBy,
      at: manifest.at,
      identity: manifest.identity,
      wrappers: manifest.wrappers,
      snapshot: snapshot,
      deltas: manifest.deltas,
      pending: manifest.pending,
      domainStorages: manifest.domainStorages,
    );
  }

  /// Хэши блоков, уже лежащих в облаке: листинг `cas/` - истина для скипа
  /// (чужое устройство могло залить те же корзины; имя = хэш содержимого).
  Future<Set<String>> _knownCloudHashes() async {
    final paths = await provider.list('cas/');
    return {
      for (final p in paths)
        p.split('/').last.replaceAll('.blob', ''),
    };
  }

  /// Манифест облака: указатель -> валиден; иначе листинг manifests/ и
  /// максимальный seq, который открывается (D4).
  Future<ColdManifest?> _readRemoteManifest(
      {required Uint8List dataKey}) async {
    final pointer = await provider.get(ColdCloudLayout.pointerPath);
    if (pointer != null) {
      try {
        return await openColdManifest(pointer, dataKey: dataKey);
      } on ColdFormatException {
        // Указатель бит/устарел - листим иммутабельные манифесты (D4).
      }
    }
    final paths = await provider.list('manifests/');
    ColdManifest? best;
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
    return best;
  }

  /// Подтверждённая публикация (I2): op-записи контура. Содержание в логах
  /// не печатается (RG1) - только счётчики и префиксы хэшей.
  Future<void> _confirmPublished(
    ColdManifest manifest,
    ColdPackedSnapshot snapshot,
    ColdPackedPending? pendingPack,
    List<ColdPackedBlob> blobs,
  ) async {
    final state = readState();
    state.packedTo = Map<String, int>.from(snapshot.registryHeads);
    state.lastSeq = manifest.seq;
    await state.write(storage, coldStateId(userId, accountId));

    for (final blob in blobs) {
      final entry = ColdStorageEntry(
        id: ColdStorageEntry.idFor(userId, accountId,
            blob.kind == kColdKindPending
                ? ColdStorageEntry.kindPending
                : ColdStorageEntry.kindSnapshot,
            blob.hash),
        accountId: accountId,
        kind: blob.kind == kColdKindPending
            ? ColdStorageEntry.kindPending
            : ColdStorageEntry.kindSnapshot,
        blobHash: blob.hash,
        sizeBytes: blob.bytes.length,
        modelCount: blob.modelCount,
        modelIds: pendingPack != null && pendingPack.blob.kind == kColdKindPending
            ? pendingPack.modelIds
            : snapshot.modelIds,
        packedAt: now(),
        seq: manifest.seq,
      );
      await storage.storeOpItem(entry.id, entry);
    }
    print('Cold backup published: seq ${manifest.seq}, '
        'models ${snapshot.modelIds.length}, '
        'pending ${pendingPack?.blob.modelCount ?? 0}, '
        'account ${_short(accountId)}');
  }

  static String _short(String id) =>
      id.length <= 8 ? id : id.substring(0, 8);
}
