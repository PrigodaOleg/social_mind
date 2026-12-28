/// CPU-воркер mesh — локальное исполнение (web и fallback). Тот же
/// контракт, что у изолят-реализации (mesh_worker_io.dart): вычисления
/// идут прямо на вызывающем изоляте. Подключается условным импортом из
/// mesh_secure.dart (на платформах без dart:isolate).
library;

import 'dart:typed_data';

import 'mesh_compute.dart';

/// Чистые вычисления слоя mesh без изолята.
class MeshCpuWorker {
  MeshCpuWorker._();

  /// Возвращает локальный воркер (изолята нет — web).
  static Future<MeshCpuWorker> spawn() async => MeshCpuWorker._();

  Future<Map<String, dynamic>> decodeBody(List<int> body) =>
      meshComputeDecodeBody(body);

  Future<Uint8List> sealFrame({
    required Uint8List key,
    required int seq,
    required List<int> aad,
    required String type,
    required int version,
    required Map<String, dynamic> fields,
  }) =>
      meshComputeSeal(
          key: key, seq: seq, aad: aad, type: type, version: version, fields: fields);

  Future<Map<String, dynamic>> openEnvelope({
    required Uint8List key,
    required int recvSeq,
    required List<int> aad,
    required Map<String, dynamic> fields,
  }) =>
      meshComputeOpen(key: key, recvSeq: recvSeq, aad: aad, fields: fields);

  Future<MeshHsRound1> hsRound1(MeshIdentitySeeds seeds) =>
      meshComputeHsRound1(seeds);

  Future<MeshHsKeys> hsInitiatorFinish({
    required MeshIdentitySeeds seeds,
    required Uint8List ephSeed,
    required Uint8List ephPub,
    required Uint8List edPub,
    required Uint8List xPub,
    required Uint8List peerEph,
    required Uint8List peerEd,
    required Uint8List peerX,
    required Uint8List peerSig,
  }) =>
      meshComputeHsFinish(
        seeds: seeds,
        ephSeed: ephSeed,
        ephPub: ephPub,
        edPub: edPub,
        xPub: xPub,
        peerEph: peerEph,
        peerEd: peerEd,
        peerX: peerX,
        peerSig: peerSig,
      );

  Future<MeshHsResponderOut> hsResponder({
    required MeshIdentitySeeds seeds,
    required Uint8List peerEph,
    required Uint8List peerEd,
    required Uint8List peerX,
    required Uint8List peerSig,
  }) =>
      meshComputeHsResponder(
        seeds: seeds,
        peerEph: peerEph,
        peerEd: peerEd,
        peerX: peerX,
        peerSig: peerSig,
      );

  Future<void> close() async {}
}
