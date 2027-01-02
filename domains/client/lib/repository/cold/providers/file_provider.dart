// RFC #211, PR-4, D13/Q2: файловый провайдер холодного контура (.kcb).
// Универсальный запасной путь переноса копии (и единственный для web без
// облака): экспорт = цикл контура (ColdBackup, PR-2) поверх файла-контейнера,
// импорт = restore контура (PR-2) с того же контейнера. Это операции контура,
// НЕ транспорт синка: ColdBlobProvider знает только пути-байты.
//
// Контейнер .kcb (D5-семейство): та же магия «KCB1» и правило «новее -
// fail-closed» в шапке, целостность тела - SHA-256 в заголовке; внутри -
// виртуальная раскладка облака (D4): manifest.enc, manifests/, cas/.
// Крипто-защита содержимого - сам KCB1 (AES-GCM, I3), заголовок контейнера
// ловит обрезку и подмену ДО попытки расшифровки.
//
// Ошибки - ColdFormatException с машинными кодами (маппинг на ARB - PR-6):
// `bad-header`, `container-too-new`, `container-truncated`, `hash-mismatch`.
// Импорт дополнительно (ColdRestoreException; `blob-missing` и коды restore -
// из cold_restore.dart): `key-required` (нет/бит MK в secure storage),
// `no-copy` (в контейнере нет манифестов), `auth-fail` (ключ не открыл
// ни один манифест), `identity-mismatch` (копия другой личности).
//
// Privacy (RG1): содержание моделей не печатается никогда - только счётчики.
library;

import 'dart:convert';
import 'dart:typed_data';

import 'package:hashlib/hashlib.dart';

import '../../../local_storage/local_storage.dart';
import '../cold_backup.dart';
import '../cold_blob_provider.dart';
import '../cold_format.dart';
import '../cold_keys.dart';
import '../cold_manifest.dart';
import '../cold_restore.dart';
import '../secret_store.dart';

/// Версия формата контейнера .kcb. Аддитивные изменения версию не меняют;
/// контейнер с версией выше сборки отклоняется целиком (D5: fail-closed).
const int kColdContainerVersion = 1;

// Шапка контейнера (48 байт):
// 0..4   magic «KCB1»
// 4      версия контейнера
// 5      флаги (0)
// 6..8   резерв
// 8..12  число записей (uint32 LE)
// 12..44 SHA-256 тела
// 44..48 длина тела (uint32 LE)
/// Длина шапки контейнера .kcb (48 байт) - публично: тесты валидации
/// подменяют байт в теле, начиная с этой позиции.
const int kColdContainerHeaderLength = 48;
final Uint8List _magic = Uint8List.fromList(kColdMagic.codeUnits);

Uint8List _u32(int value) {
  final b = ByteData(4)..setUint32(0, value, Endian.little);
  return b.buffer.asUint8List();
}

int _readU32(Uint8List bytes, int offset) =>
    ByteData.sublistView(bytes, offset, offset + 4).getUint32(0, Endian.little);

/// Провайдер холодного контура поверх файла .kcb: виртуальная раскладка
/// облака (D4) в памяти + (де)сериализация в один файл. Держит пути-байты,
/// ни моделей, ни репозитория (D2).
///
/// [put]/[replacePointer]/[delete]/[list]/[get] - контракт
/// [ColdBlobProvider]; файл собирается [toContainerBytes] и разбирается
/// [parseContainer] (валидация шапки и SHA-256 - при разборе).
class FileBlobProvider implements ColdBlobProvider {
  FileBlobProvider.empty() : _files = {};

  FileBlobProvider._(this._files);

  /// path -> байты (cas-блоки, манифесты, указатель).
  final Map<String, Uint8List> _files;

  /// Разобрать .kcb-контейнер. Ошибки - [ColdFormatException]:
  /// `bad-header` (магия), `container-too-new` (версия выше сборки),
  /// `container-truncated` (обрезан), `hash-mismatch` (подменён байт).
  static FileBlobProvider parseContainer(List<int> raw) {
    final bytes = Uint8List.fromList(raw);
    if (bytes.length < kColdContainerHeaderLength) {
      throw ColdFormatException('container-truncated');
    }
    for (var i = 0; i < _magic.length; i++) {
      if (bytes[i] != _magic[i]) {
        throw ColdFormatException('bad-header');
      }
    }
    final version = bytes[4];
    if (version < 1 || version > kColdContainerVersion) {
      throw ColdFormatException('container-too-new',
          'container version $version, supported 1..$kColdContainerVersion');
    }
    // Флаги/резерв пишутся нулями; неизвестный флаг при известной версии -
    // fail-closed (D5): собрать такой контейнер могла бы только будущая
    // сборка, которой мы не доверяем.
    if (bytes[5] != 0 || bytes[6] != 0 || bytes[7] != 0) {
      throw ColdFormatException('bad-header', 'unknown flags/reserved');
    }
    final bodyLength = _readU32(bytes, 44);
    if (bytes.length != kColdContainerHeaderLength + bodyLength) {
      throw ColdFormatException('container-truncated');
    }
    final body = Uint8List.sublistView(bytes, kColdContainerHeaderLength);
    final actualHash = bytes.sublist(12, 44);
    if (!_byteListsEqual(sha256.convert(body).bytes, actualHash)) {
      throw ColdFormatException('hash-mismatch');
    }
    return FileBlobProvider._(_parseBody(body, _readU32(bytes, 8)));
  }

  /// Собрать байты .kcb: шапка (магия, версия, число записей, SHA-256 тела,
  /// длина тела) + тело (записи «путь → байты»).
  Uint8List toContainerBytes() {
    final body = BytesBuilder(copy: false);
    var count = 0;
    for (final entry in _files.entries) {
      final path = utf8.encode(entry.key);
      final data = entry.value;
      body.add(_u32(path.length));
      body.add(path);
      body.add(_u32(data.length));
      body.add(data);
      count += 1;
    }
    final bodyBytes = body.toBytes();
    final header = Uint8List(kColdContainerHeaderLength);
    header.setAll(0, _magic);
    header[4] = kColdContainerVersion;
    header[5] = 0; // флаги
    header.setAll(8, _u32(count));
    header.setAll(12, Uint8List.fromList(sha256.convert(bodyBytes).bytes));
    header.setAll(44, _u32(bodyBytes.length));
    final out = BytesBuilder(copy: false)
      ..add(header)
      ..add(bodyBytes);
    return out.toBytes();
  }

  static Map<String, Uint8List> _parseBody(Uint8List body, int count) {
    final files = <String, Uint8List>{};
    var offset = 0;
    Uint8List take(int n, String what) {
      if (offset + n > body.length) {
        throw ColdFormatException('container-truncated',
            'unexpected end of body at $what');
      }
      final chunk = Uint8List.sublistView(body, offset, offset + n);
      offset += n;
      return chunk;
    }

    for (var i = 0; i < count; i++) {
      final pathLength = _readU32(take(4, 'path length'), 0);
      final path = utf8.decode(take(pathLength, 'path'));
      final dataLength = _readU32(take(4, 'data length'), 0);
      files[path] = Uint8List.fromList(take(dataLength, 'data'));
    }
    if (offset != body.length) {
      throw ColdFormatException('container-truncated',
          'trailing bytes after last entry');
    }
    return files;
  }

  @override
  Future<Uint8List?> get(String path) async {
    final bytes = _files[path];
    return bytes == null ? null : Uint8List.fromList(bytes);
  }

  @override
  Future<void> put(String path, List<int> bytes) async {
    // Пути CAS-блоков неизменяемы (D4): перезапись другим содержимым -
    // ошибка вызывающего кода.
    final existing = _files[path];
    if (existing != null && !_byteListsEqual(existing, bytes)) {
      throw StateError('immutable path overwritten: ${_shortPath(path)}');
    }
    _files[path] = Uint8List.fromList(bytes);
  }

  @override
  Future<bool> replacePointer(String path, List<int> bytes,
      {String? ifMatchHex}) async {
    if (ifMatchHex != null) {
      final current = _files[path];
      if (current != null &&
          sha256.convert(current).hex() != ifMatchHex.toLowerCase()) {
        return false;
      }
    }
    _files[path] = Uint8List.fromList(bytes);
    return true;
  }

  @override
  Future<List<String>> list(String prefix) async =>
      (_files.keys.where((p) => p.startsWith(prefix)).toList()..sort());

  @override
  Future<void> delete(String path) async {
    _files.remove(path);
  }

  static String _shortPath(String path) =>
      path.length <= 24 ? path : '${path.substring(0, 21)}…';
}

bool _byteListsEqual(List<int> a, List<int> b) {
  if (a.length != b.length) return false;
  for (var i = 0; i < a.length; i++) {
    if (a[i] != b[i]) return false;
  }
  return true;
}

/// Итог экспорта в файл: результат цикла контура + байты .kcb (null, если
/// цикл не опубликовал: `key-required` (нет MK), `idle`, `paused`,
/// `pointer-conflict` (чужое устройство публикует), `error`).
class ColdFileExportResult {
  ColdFileExportResult({required this.result, this.bytes});

  final ColdBackupResult result;

  /// Сериализованный контейнер .kcb; null, когда публикации не было
  /// (экспортировать нечего/нельзя - UI это PR-6).
  final Uint8List? bytes;

  bool get ok => bytes != null && result.status == 'published';

  @override
  String toString() => 'ColdFileExportResult(${result.status}, '
      'bytes: ${bytes?.length ?? 0})';
}

/// Экспорт копии в .kcb (PR-4, Q2): один цикл контура (ColdBackup, PR-2)
/// поверх пустого файла-контейнера, затем сериализация в байты файла.
/// Курсоры контура двигаются штатно (op-item `cold.state.*`, I2).
/// Не хватает MK в secure storage - [ColdBackupResult.status] =
/// `key-required`, файл не собирается (UI «нужна фраза» - PR-6).
Future<ColdFileExportResult> exportColdCopyToFile({
  required LocalStorage storage,
  required SecretStore secretStore,
  required String userId,
  required String accountId,
  required String deviceId,
  String userName = '',
  int dataVersion = 0,
  String appVersion = '',
  DateTime Function()? now,
}) async {
  final provider = FileBlobProvider.empty();
  final backup = ColdBackup(
    storage: storage,
    provider: provider,
    secretStore: secretStore,
    userId: userId,
    accountId: accountId,
    deviceId: deviceId,
    userName: userName,
    dataVersion: dataVersion,
    appVersion: appVersion,
  );
  if (now != null) backup.now = now;
  final result = await backup.run();
  if (result.status != 'published') {
    return ColdFileExportResult(result: result);
  }
  return ColdFileExportResult(result: result, bytes: provider.toContainerBytes());
}

/// Импорт копии из .kcb (PR-4): разбор контейнера (валидация шапки/хэша) ->
/// MK пользователя из secure storage -> обнаружение манифеста (D4: указатель,
/// иначе листинг manifests/) -> restore контура (PR-2, Fresh/Merge).
/// Ошибки - [ColdFormatException] (`bad-header`, `container-too-new`,
/// `container-truncated`, `hash-mismatch`) и [ColdRestoreException]
/// (`key-required` - нет/бит MK, `no-copy` - в контейнере нет манифестов,
/// `auth-fail` - ключ не открыл ни один манифест, `identity-mismatch` -
/// копия другой личности, коды restore). Сбой до записи локальное
/// хранилище не трогает (I5).
Future<ColdRestoreResult> importColdCopyFromFile({
  required LocalStorage storage,
  required SecretStore secretStore,
  required String userId,
  required List<int> bytes,
  ColdRestoreMode? mode,
  Future<void> Function()? pending,
}) async {
  final provider = FileBlobProvider.parseContainer(bytes);

  final mkRaw = await secretStore.read(coldMkKey(userId));
  if (mkRaw == null || mkRaw.isEmpty) {
    throw ColdRestoreException('key-required');
  }
  final Uint8List mk;
  try {
    mk = Uint8List.fromList(base64Decode(mkRaw));
  } on FormatException {
    // Повреждённая запись MK: контур не обязан понимать секрет в чужом
    // формате - дальше вести нечего (UI: «нужна фраза», PR-6).
    throw ColdRestoreException('key-required', 'master key is not base64');
  }
  final subkeys = await deriveSubkeys(mk);

  final found = await _discoverManifest(provider, dataKey: subkeys.dataKey);
  if (found.manifest == null) {
    throw ColdRestoreException(found.hasCopy ? 'auth-fail' : 'no-copy');
  }
  final manifest = found.manifest!;
  if (manifest.identity.userId != userId) {
    // Копия другой личности в контейнер не импортируется: restore строит
    // Fresh/Merge вокруг личности манифеста (D12), а MK мы взяли для [userId].
    throw ColdRestoreException(
        'identity-mismatch', 'copy owner: ${manifest.identity.userId}');
  }
  return restoreColdCopy(
    storage,
    provider: provider,
    manifest: manifest,
    dataKey: subkeys.dataKey,
    mode: mode,
    pending: pending,
  );
}

/// Обнаружение манифеста в контейнере (D4): указатель валиден - он; иначе
/// листинг manifests/ и максимальный открывшийся seq. [hasCopy] - есть ли в
/// контейнере хоть один кандидат на манифест: false - «копии нет» (`no-copy`),
/// true при null-манифесте - «ключ не открыл ни один» (`auth-fail`).
Future<({bool hasCopy, ColdManifest? manifest})> _discoverManifest(
  FileBlobProvider provider, {
  required Uint8List dataKey,
}) async {
  final paths = await provider.list('manifests/');
  final hasPointer = (await provider.get(ColdCloudLayout.pointerPath)) != null;
  if (paths.isEmpty && !hasPointer) return (hasCopy: false, manifest: null);
  return (
    hasCopy: true,
    manifest: await discoverColdManifest(provider, dataKey: dataKey),
  );
}
