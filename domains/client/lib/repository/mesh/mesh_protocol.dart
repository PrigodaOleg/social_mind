/// Кадры протокола MeshStorage (шаг 51, D11/D12).
///
/// Слой не знает ни репозитория, ни типов его данных: полезная нагрузка
/// сообщений (`heads`, `txs`, `models`, `edits`) — непрозрачные JSON-значения,
/// которые интерпретирует верхний слой (`MeshStorage` и его поставщик
/// конвертов). Файл безопасно выносится в нейтральный слой вместе с линком.
///
/// Формат кадра: [длина u32 BE][UTF-8 JSON {"v": <версия>, "t": "<тип>", ...}].
/// Кадр с неизвестным типом разбирается, но игнорируется получателем —
/// как неизвестный тип модели у фабрики (раздел 10 дизайна).
library;

import 'dart:convert';
import 'dart:typed_data';

/// Версия протокола mesh. Растёт при ломающих изменениях кадров.
const int kMeshProtocolVersion = 1;

/// Лимит кадра — 4 МиБ (раздел 2.3): и на кодировании (guard), и на разборе.
const int kMeshMaxFrameBytes = 4 * 1024 * 1024;

/// Магия маяка (D7): payload UDP-датаграммы с этим полем разбирается маяком.
const String kMeshBeaconMagic = 'kinnee-mesh-beacon-v1';

/// Payload UDP-маяка: магия, порт TCP, метки попарных ключей. Личности
/// (userId, deviceId) маяк не раскрывает — только непрозрачные метки (D7).
/// Тип живёт в протоколе: им пользуются и линк, и хранилище.
class MeshBeaconPayload {
  final int tcpPort;
  final List<String> labels;

  const MeshBeaconPayload({required this.tcpPort, required this.labels});

  Map<String, dynamic> toJson() => {
        'm': kMeshBeaconMagic,
        'p': tcpPort,
        'l': labels,
      };

  String encode() => jsonEncode(toJson());

  static MeshBeaconPayload? tryParse(List<int> bytes) {
    try {
      final json = jsonDecode(utf8.decode(bytes));
      if (json is! Map<String, dynamic>) return null;
      if (json['m'] != kMeshBeaconMagic) return null;
      final port = json['p'];
      final labels = json['l'];
      if (port is! int || labels is! List) return null;
      return MeshBeaconPayload(
        tcpPort: port,
        labels: labels.whereType<String>().toList(),
      );
    } on FormatException {
      return null;
    }
  }
}


/// Типы кадров канального уровня (plaintext).
const String kFrameHandshakeInit = 'hs1';
const String kFrameHandshakeReply = 'hs2';
const String kFrameEncrypted = 'enc';
const String kFrameError = 'error';

/// Типы прикладных кадров (внутри шифрованного конверта).
const String kFrameHello = 'hello';
const String kFrameAnnounce = 'announce';
const String kFrameTailRequest = 'tailRequest';
const String kFrameTail = 'tail';
const String kFrameModelsRequest = 'modelsRequest';
const String kFrameModels = 'models';
const String kFramePackage = 'package';
const String kFrameAck = 'ack';
const String kFramePairRequest = 'pairRequest';
const String kFramePairAccept = 'pairAccept';

/// Коды ошибок прикладного кадра [kFrameError]. Совпадают с кодами
/// [MeshUnavailable] (mesh_storage.dart, D3).
const String kErrorCodeRejected = 'rejected';

/// Исключение разбора кадра. Канальное — соединение закрывается.
class MeshFrameFormatException implements Exception {
  final String message;
  MeshFrameFormatException(this.message);
  @override
  String toString() => 'MeshFrameFormatException: $message';
}

/// Кадр превысил [kMeshMaxFrameBytes] — соединение считается враждебным
/// и закрывается (лимит кадра, раздел 2.3).
class MeshFrameOverflowException extends MeshFrameFormatException {
  MeshFrameOverflowException(int size)
      : super('frame size $size exceeds limit $kMeshMaxFrameBytes');
}

/// Нелетальный лог слоя mesh: сбои пишутся в лог и не роняют процесс (D12).
/// print (а не только developer.log): у standalone-APK на устройстве фермы
/// developer.log в logcat НЕ попадает - путь сопряжения/доставки был
/// невидим для диагностики (ферма PR 4, 31.12.2026). События редки,
/// объём мал; наружу идут только факты и коды, без ключей и payload'ов.
void meshLog(String message, [Object? error]) {
  // ignore: avoid_print
  print('mesh: ${error == null ? message : '$message ($error)'}');
}

/// Голый кадр протокола: тип, версия, поля. Прикладные сообщения читаются
/// типизированными view-классами ниже; неизвестный тип остаётся [MeshFrame]
/// и игнорируется диспетчером `MeshStorage`.
class MeshFrame {
  final String type;
  final int version;
  final Map<String, dynamic> fields;

  const MeshFrame(this.type, this.version, this.fields);

  MeshFrame.v1(Map<String, dynamic> fields)
      : this(fields['t'] as String? ?? '', kMeshProtocolVersion, fields);

  bool get isEncrypted => type == kFrameEncrypted;

  /// Кадр с неизвестным типом — должен игнорироваться, не роняя сессию.
  bool get isKnownType => _knownTypes.contains(type);

  static const Set<String> _knownTypes = {
    kFrameHandshakeInit,
    kFrameHandshakeReply,
    kFrameEncrypted,
    kFrameError,
    kFrameHello,
    kFrameAnnounce,
    kFrameTailRequest,
    kFrameTail,
    kFrameModelsRequest,
    kFrameModels,
    kFramePackage,
    kFrameAck,
    kFramePairRequest,
    kFramePairAccept,
  };

  String? stringField(String name) => fields[name] is String ? fields[name] as String : null;
  int? intField(String name) => fields[name] is int ? fields[name] as int : null;

  @override
  String toString() => 'MeshFrame($type v$version)';
}

/// Кодирование/разбор кадров + префикс длины.
class MeshFrameCodec {
  const MeshFrameCodec._();

  /// Кодирует кадр вместе с префиксом длины. Кадр больше
  /// [kMeshMaxFrameBytes] — ошибка программиста (guard на отправке).
  static Uint8List encode(MeshFrame frame) {
    final body = encodeBody(frame);
    final total = body.length + 4;
    if (total > kMeshMaxFrameBytes) {
      throw ArgumentError.value(total, 'frame', 'exceeds kMeshMaxFrameBytes');
    }
    final out = Uint8List(total);
    ByteData.view(out.buffer).setUint32(0, body.length, Endian.big);
    out.setRange(4, total, body);
    return out;
  }

  /// Тело кадра (JSON) без префикса длины — то, что шифрует сессия и что
  /// возвращает [decodeBody].
  static Uint8List encodeBody(MeshFrame frame) {
    final body = utf8.encode(jsonEncode({
      'v': frame.version,
      't': frame.type,
      ...frame.fields,
    }));
    if (body.length + 4 > kMeshMaxFrameBytes) {
      throw ArgumentError.value(body.length, 'frame', 'exceeds kMeshMaxFrameBytes');
    }
    return Uint8List.fromList(body);
  }

  /// Разбирает тело кадра в JSON-map. Тяжёлая часть (jsonDecode тел до
  /// 4 МиБ) исполняется в CPU-воркере (PR 2) — здесь только проверка формы.
  static Map<String, dynamic> decodeBodyJson(List<int> body) {
    if (body.isEmpty) {
      throw MeshFrameFormatException('empty frame');
    }
    dynamic decoded;
    try {
      decoded = jsonDecode(utf8.decode(body));
    } on FormatException catch (e) {
      throw MeshFrameFormatException('bad json: ${e.message}');
    }
    if (decoded is! Map<String, dynamic>) {
      throw MeshFrameFormatException('frame is not a json object');
    }
    final type = decoded['t'];
    final version = decoded['v'];
    if (type is! String || type.isEmpty) {
      throw MeshFrameFormatException('frame without type');
    }
    if (version is! int) {
      throw MeshFrameFormatException('frame without version');
    }
    return decoded;
  }

  /// Разбирает один кадр из тела без префикса длины.
  static MeshFrame decodeBody(List<int> body) {
    final decoded = decodeBodyJson(body);
    return MeshFrame(decoded['t'] as String, decoded['v'] as int, decoded);
  }
}

/// Инкрементальный ридер потока линка: копит байты, отдаёт полные кадры.
/// Первый же кадр с длиной больше [kMeshMaxFrameBytes] — фатально
/// ([MeshFrameOverflowException]): читатель ломается и не восстанавливается.
class MeshFrameReader {
  final List<int> _buffer = <int>[];
  bool broken = false;

  /// Добавляет байты и возвращает ПОЛНЫЕ тела кадров — байты без
  /// JSON-разбора (он исполняется в CPU-воркере, PR 2; ридеру остаётся
  /// дешёвая работа с префиксами длины). Бросает
  /// [MeshFrameFormatException]/[MeshFrameOverflowException].
  List<List<int>> addRaw(List<int> bytes) {
    if (broken) {
      throw StateError('MeshFrameReader is broken');
    }
    _buffer.addAll(bytes);
    final bodies = <List<int>>[];
    while (true) {
      if (_buffer.length < 4) break;
      final bd = ByteData.sublistView(
          Uint8List.fromList(_buffer.sublist(0, 4)));
      final len = bd.getUint32(0, Endian.big);
      if (len > kMeshMaxFrameBytes - 4) {
        broken = true;
        throw MeshFrameOverflowException(len + 4);
      }
      if (_buffer.length < 4 + len) break;
      final body = _buffer.sublist(4, 4 + len);
      _buffer.removeRange(0, 4 + len);
      bodies.add(body);
    }
    return bodies;
  }

  /// Совместимый синхронный разбор (тесты/заглушка): тела разбираются
  /// локально, без воркера.
  List<MeshFrame> add(List<int> bytes) =>
      addRaw(bytes).map(MeshFrameCodec.decodeBody).toList();
}

// ---------------------------------------------------------------------------
// Типизированные view-классы прикладных кадров. Поля — непрозрачные JSON
// значения (D11): модели и транзакции здесь не разбираются.
// ---------------------------------------------------------------------------

/// Кто на другом конце канала. `deviceId` — fingerprint (mesh_secure.dart),
/// не deviceId пушей (Н3).
class MeshDeviceInfo {
  final String deviceId;
  final String userId;
  final String name;

  const MeshDeviceInfo({
    required this.deviceId,
    required this.userId,
    required this.name,
  });

  Map<String, dynamic> toJson() => {'id': deviceId, 'u': userId, 'n': name};

  static MeshDeviceInfo? tryParse(Map<String, dynamic> json) {
    final id = json['id'];
    final u = json['u'];
    final n = json['n'];
    if (id is String && id.isNotEmpty && u is String && u.isNotEmpty) {
      return MeshDeviceInfo(
          deviceId: id, userId: u, name: n is String ? n : '');
    }
    return null;
  }
}

/// Голова реестра в объявлении (аналог `watchRegistries` — 2.7).
/// `lastHash` — непрозрачная строка верхнего слоя.
class MeshRegistryHead {
  final String registryId;
  final int lastIdx;
  final String? lastHash;

  const MeshRegistryHead({
    required this.registryId,
    required this.lastIdx,
    this.lastHash,
  });

  Map<String, dynamic> toJson() => {
        'rid': registryId,
        'idx': lastIdx,
        if (lastHash != null) 'h': lastHash,
      };

  static MeshRegistryHead? tryParse(Map<String, dynamic> json) {
    final rid = json['rid'];
    final idx = json['idx'];
    if (rid is String && rid.isNotEmpty && idx is int) {
      final h = json['h'];
      return MeshRegistryHead(
          registryId: rid, lastIdx: idx, lastHash: h is String ? h : null);
    }
    return null;
  }

  static List<MeshRegistryHead> parseList(List<dynamic>? raw) {
    if (raw == null) return const [];
    return raw
        .whereType<Map<String, dynamic>>()
        .map(MeshRegistryHead.tryParse)
        .whereType<MeshRegistryHead>()
        .toList();
  }

  static List<Map<String, dynamic>> encodeList(List<MeshRegistryHead> heads) =>
      heads.map((h) => h.toJson()).toList();
}

/// `Hello{v, device, heads[]}` (раздел 2.3).
class MeshHelloData {
  final MeshDeviceInfo device;
  final List<MeshRegistryHead> heads;

  const MeshHelloData({required this.device, this.heads = const []});

  MeshFrame toFrame() => MeshFrame(kFrameHello, kMeshProtocolVersion, {
        'device': device.toJson(),
        'heads': MeshRegistryHead.encodeList(heads),
      });

  static MeshHelloData? tryParse(MeshFrame frame) {
    final deviceJson = frame.fields['device'];
    if (deviceJson is! Map<String, dynamic>) return null;
    final device = MeshDeviceInfo.tryParse(deviceJson);
    if (device == null) return null;
    return MeshHelloData(
      device: device,
      heads: MeshRegistryHead.parseList(frame.fields['heads'] as List<dynamic>?),
    );
  }
}

/// `Announce{heads[]}` — объявление пирам о подтверждённых головах.
class MeshAnnounceData {
  final List<MeshRegistryHead> heads;

  const MeshAnnounceData({required this.heads});

  MeshFrame toFrame() => MeshFrame(kFrameAnnounce, kMeshProtocolVersion, {
        'heads': MeshRegistryHead.encodeList(heads),
      });

  static MeshAnnounceData? tryParse(MeshFrame frame) => MeshAnnounceData(
        heads: MeshRegistryHead.parseList(frame.fields['heads'] as List<dynamic>?),
      );
}

/// `TailRequest{rid, from, to}`: запрос хвоста реестра. `to == null` — до головы.
class MeshTailRequestData {
  final String registryId;
  final int from;
  final int? to;

  const MeshTailRequestData({
    required this.registryId,
    required this.from,
    this.to,
  });

  MeshFrame toFrame() => MeshFrame(kFrameTailRequest, kMeshProtocolVersion, {
        'rid': registryId,
        'from': from,
        if (to != null) 'to': to,
      });

  static MeshTailRequestData? tryParse(MeshFrame frame) {
    final rid = frame.stringField('rid');
    final from = frame.intField('from');
    if (rid == null || rid.isEmpty || from == null) return null;
    return MeshTailRequestData(
        registryId: rid, from: from, to: frame.intField('to'));
  }
}

/// `Tail{rid, txs[], models{}}` — хвост цепочки (не более 100 транзакций —
/// окно задает запрашивающий) и сопутствующие модели. `txs` и модели —
/// непрозрачные JSON значения канонического формата облака (D1).
/// [meta] — непрозрачные метаданные верхнего слоя (репозиторий кладёт
/// parentId реестра); протокол их не разбирает (D11).
class MeshTailData {
  final String registryId;
  final List<dynamic> transactions;
  final Map<String, Map<String, dynamic>> models;
  final Map<String, dynamic> meta;

  const MeshTailData({
    required this.registryId,
    required this.transactions,
    this.models = const {},
    this.meta = const {},
  });

  MeshFrame toFrame() => MeshFrame(kFrameTail, kMeshProtocolVersion, {
        'rid': registryId,
        'txs': transactions,
        'models': models,
        if (meta.isNotEmpty) 'meta': meta,
      });

  static MeshTailData? tryParse(MeshFrame frame) {
    final rid = frame.stringField('rid');
    if (rid == null || rid.isEmpty) return null;
    final rawModels = frame.fields['models'];
    final models = <String, Map<String, dynamic>>{};
    if (rawModels is Map<String, dynamic>) {
      rawModels.forEach((key, value) {
        if (value is Map<String, dynamic>) models[key] = value;
      });
    }
    final rawMeta = frame.fields['meta'];
    return MeshTailData(
      registryId: rid,
      transactions:
          (frame.fields['txs'] as List<dynamic>?) ?? const <dynamic>[],
      models: models,
      meta: rawMeta is Map<String, dynamic> ? rawMeta : const {},
    );
  }
}

/// Запрос конкретных моделей (адресные чтения — repository :3303-3334,
/// в v1 добавочные кадры к списку раздела 2.3).
class MeshModelsRequestData {
  final List<String> modelIds;
  final String ref;

  const MeshModelsRequestData({required this.modelIds, required this.ref});

  MeshFrame toFrame() => MeshFrame(kFrameModelsRequest, kMeshProtocolVersion, {
        'ids': modelIds,
        'ref': ref,
      });

  static MeshModelsRequestData? tryParse(MeshFrame frame) {
    final ref = frame.stringField('ref');
    final ids =
        (frame.fields['ids'] as List<dynamic>?)?.whereType<String>().toList();
    if (ref == null || ref.isEmpty || ids == null) return null;
    return MeshModelsRequestData(modelIds: ids, ref: ref);
  }
}

/// Ответ на [MeshModelsRequestData].
class MeshModelsData {
  final String ref;
  final Map<String, Map<String, dynamic>> models;

  const MeshModelsData({required this.ref, required this.models});

  MeshFrame toFrame() => MeshFrame(kFrameModels, kMeshProtocolVersion, {
        'ref': ref,
        'models': models,
      });

  static MeshModelsData? tryParse(MeshFrame frame) {
    final ref = frame.stringField('ref');
    if (ref == null) return null;
    final rawModels = frame.fields['models'];
    final models = <String, Map<String, dynamic>>{};
    if (rawModels is Map<String, dynamic>) {
      rawModels.forEach((key, value) {
        if (value is Map<String, dynamic>) models[key] = value;
      });
    }
    return MeshModelsData(ref: ref, models: models);
  }
}

/// `Package{deviceId, seq, edits[], deletes[]}` — пакет пересылки (D4).
/// Содержимое — непрозрачные конверты: последняя версия модели, её база
/// (снимок из очереди истории) и удаления. Идемпотентность приёма — по
/// паре `(deviceId, seq)` (раздел 2.5).
class MeshPackageFrame {
  final String deviceId;
  final int seq;
  final String ref;
  final List<Map<String, dynamic>> edits;
  final List<Map<String, dynamic>> deletes;

  const MeshPackageFrame({
    required this.deviceId,
    required this.seq,
    required this.ref,
    required this.edits,
    required this.deletes,
  });

  MeshFrame toFrame() => MeshFrame(kFramePackage, kMeshProtocolVersion, {
        'device': deviceId,
        'seq': seq,
        'ref': ref,
        'edits': edits,
        'deletes': deletes,
      });

  static MeshPackageFrame? tryParse(MeshFrame frame) {
    final device = frame.stringField('device');
    final seq = frame.intField('seq');
    final ref = frame.stringField('ref');
    if (device == null || device.isEmpty || seq == null || ref == null) {
      return null;
    }
    List<Map<String, dynamic>> mapList(dynamic raw) => (raw as List<dynamic>?)
            ?.whereType<Map<String, dynamic>>()
            .toList() ??
        const <Map<String, dynamic>>[];
    return MeshPackageFrame(
      deviceId: device,
      seq: seq,
      ref: ref,
      edits: mapList(frame.fields['edits']),
      deletes: mapList(frame.fields['deletes']),
    );
  }
}

/// `Ack{ref, head, headHash}` — квитанция пира (D3): пир принял конверт
/// (для верхнего слоя — записал в Isar) и отвечает головой своей копии
/// реестра. В PR 1 голова опциональна и непрозрачна.
class MeshAckData {
  final String ref;
  final int? head;
  final String? headHash;

  const MeshAckData({required this.ref, this.head, this.headHash});

  MeshFrame toFrame() => MeshFrame(kFrameAck, kMeshProtocolVersion, {
        'ref': ref,
        if (head != null) 'head': head,
        if (headHash != null) 'h': headHash,
      });

  static MeshAckData? tryParse(MeshFrame frame) {
    final ref = frame.stringField('ref');
    if (ref == null || ref.isEmpty) return null;
    return MeshAckData(
      ref: ref,
      head: frame.intField('head'),
      headHash: frame.stringField('h'),
    );
  }
}

/// Запрос сопряжения (D6): сканирующее устройство представляется по ключам
/// из QR-оффера. Канал к этому моменту уже рукопожатием привязан к заявленной
/// идентичности, поэтому идентичность дублируется для сверки.
class MeshPairRequestData {
  final MeshDeviceInfo device;

  const MeshPairRequestData({required this.device});

  MeshFrame toFrame() => MeshFrame(kFramePairRequest, kMeshProtocolVersion, {
        'device': device.toJson(),
      });

  static MeshPairRequestData? tryParse(MeshFrame frame) {
    final deviceJson = frame.fields['device'];
    if (deviceJson is! Map<String, dynamic>) return null;
    final device = MeshDeviceInfo.tryParse(deviceJson);
    if (device == null) return null;
    return MeshPairRequestData(device: device);
  }
}

/// Подтверждение сопряжения офферившей стороной.
class MeshPairAcceptData {
  final MeshDeviceInfo device;

  const MeshPairAcceptData({required this.device});

  MeshFrame toFrame() => MeshFrame(kFramePairAccept, kMeshProtocolVersion, {
        'device': device.toJson(),
      });

  static MeshPairAcceptData? tryParse(MeshFrame frame) {
    final deviceJson = frame.fields['device'];
    if (deviceJson is! Map<String, dynamic>) return null;
    final device = MeshDeviceInfo.tryParse(deviceJson);
    if (device == null) return null;
    return MeshPairAcceptData(device: device);
  }
}

/// Прикладной кадр ошибки. Код — [kErrorCodeRejected] и коды D3.
class MeshErrorData {
  final String code;

  const MeshErrorData({required this.code});

  MeshFrame toFrame() =>
      MeshFrame(kFrameError, kMeshProtocolVersion, {'code': code});

  static MeshErrorData? tryParse(MeshFrame frame) {
    final code = frame.stringField('code');
    if (code == null || code.isEmpty) return null;
    return MeshErrorData(code: code);
  }
}
