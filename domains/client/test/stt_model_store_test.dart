import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:crypto/crypto.dart';
import 'package:kinnee/stt/stt_model_store.dart';

// Лоадер моделей (дизайн 3.6): каталог (размер/хеш/URL), фейк-сеть -
// успех -> атомарный rename, битый хеш -> файл удалён + corrupt, гейт
// Wi-Fi, дефолт по RAM (спайк 8.4: < 6 ГБ -> base).

Directory _makeDir() {
  final dir = Directory.systemTemp.createTempSync('stt_model_store_test');
  addTearDown(() => dir.deleteSync(recursive: true));
  return dir;
}

Uint8List bytesOf(int size) => Uint8List.fromList(List.filled(size, 7));

String sha256Hex(List<int> bytes) => sha256.convert(bytes).toString();

/// Каталог из одной тестовой спеки с URL на локальный фейк-сервер.
List<SttModelSpec> fakeCatalog(Uri url, {required String sha256}) => [
      SttModelSpec(
        name: 'small-q5_1',
        fileName: 'ggml-small-q5_1.bin',
        bytes: 1024,
        sha256: sha256,
        url: url.toString(),
        wifiOnlyByDefault: true,
      ),
    ];

Future<HttpServer> startFakeServer(Uint8List payload) async {
  final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
  addTearDown(() { server.close(); });
  server.listen((request) async {
    request.response.contentLength = payload.length;
    request.response.add(payload);
    request.response.close();
  });
  return server;
}

SttModelStore storeWith(
  Directory dir,
  Uri url, {
  required String sha256,
  bool wifi = true,
  Future<int?> Function()? ramMb,
}) =>
    SttModelStore(
      directory: () async => dir,
      isWifi: () async => wifi,
      ramMb: ramMb ?? (() async => 8192),
      catalog: fakeCatalog(url, sha256: sha256),
    );

void main() {
  test('каталог: pinned URL HF, размеры и Wi-Fi умолчания (Q2)', () {
    final small = sttModelByName('small-q5_1');
    expect(small.bytes, 190085487);
    expect(small.sha256, hasLength(64));
    expect(
        small.url,
        startsWith(
            'https://huggingface.co/ggerganov/whisper.cpp/resolve/main/'));
    expect(small.wifiOnlyByDefault, isTrue);
    final base = sttModelByName('base-q5_1');
    expect(base.bytes, 59707625);
    expect(base.wifiOnlyByDefault, isFalse);
    expect(kSttModels, hasLength(2));
  });

  test('дефолт по RAM: < 6 ГБ -> base, иначе small; RAM неизвестна -> small',
      () async {
    final dir = _makeDir();
    Future<int?> ram(int? v) async => v;
    expect(
        await storeWith(dir, Uri.parse('http://x/'), sha256: 'x',
                ramMb: () => ram(4096))
            .defaultModelName(),
        'base-q5_1');
    expect(
        await storeWith(dir, Uri.parse('http://x/'), sha256: 'x',
                ramMb: () => ram(8192))
            .defaultModelName(),
        'small-q5_1');
    expect(
        await storeWith(dir, Uri.parse('http://x/'), sha256: 'x',
                ramMb: () => ram(null))
            .defaultModelName(),
        'small-q5_1');
    expect(
        await storeWith(dir, Uri.parse('http://x/'), sha256: 'x',
                ramMb: () => ram(6143))
            .defaultModelName(),
        'base-q5_1');
    expect(
        await storeWith(dir, Uri.parse('http://x/'), sha256: 'x',
                ramMb: () => ram(6144))
            .defaultModelName(),
        'small-q5_1');
  });

  test('гейт Wi-Fi: small без Wi-Fi - отказ с wifi-only', () async {
    final dir = _makeDir();
    final store = storeWith(dir, Uri.parse('http://x/'), sha256: 'x',
        wifi: false);
    await store.download('small-q5_1');
    expect(store.state.error, 'wifi-only');
    expect(await store.has('small-q5_1'), isFalse);
  });

  test('битый хеш -> corrupt, файл удалён, .part не остаётся', () async {
    final dir = _makeDir();
    final server = await startFakeServer(Uint8List(1024)); // нули
    final store = storeWith(dir,
        Uri.parse('http://127.0.0.1:${server.port}/f.bin'),
        sha256: 'f' * 64);
    await store.download('small-q5_1');
    expect(store.state.corrupt, isTrue);
    expect(await store.has('small-q5_1'), isFalse);
    final modelsDir = Directory('${dir.path}/stt-models');
    expect(
      modelsDir.existsSync()
          ? modelsDir.listSync().map((e) => e.path).toList()
          : <String>[],
      isEmpty,
    );
  });

  test('успех: поток -> .part -> атомарный rename, has -> true, прогресс',
      () async {
    final dir = _makeDir();
    final payload = bytesOf(1024);
    final server = await startFakeServer(payload);
    final store = storeWith(dir,
        Uri.parse('http://127.0.0.1:${server.port}/f.bin'),
        sha256: sha256Hex(payload));
    await store.download('small-q5_1');
    expect(store.state.corrupt, isFalse);
    expect(store.state.error, isEmpty);
    expect(store.state.progress, 100);
    expect(await store.has('small-q5_1'), isTrue);
    expect(
        await store.pathFor('small-q5_1'),
        endsWith(
            'stt-models${Platform.pathSeparator}ggml-small-q5_1.bin'));
    final modelsDir = Directory('${dir.path}/stt-models');
    expect(
        modelsDir.listSync().whereType<File>().map((f) => f.path),
        everyElement(endsWith('ggml-small-q5_1.bin')));
  });

  test('обрыв/короткий ответ -> не записан; .part-наследник не считается моделью',
      () async {
    final dir = _makeDir();
    // Сырой сокет: обещали content-length 1000, отдали 100 байт и закрыли
    // соединение. Исходы по платформам честно различаются: Windows может
    // читать FIN как конец потока -> хеш не сошёлся -> corrupt (.part
    // удалён); POSIX -> исключение чтения -> error (.part остаётся).
    // Общий инвариант: модель НЕ записана.
    final server = await ServerSocket.bind(InternetAddress.loopbackIPv4, 0);
    addTearDown(server.close);
    server.listen((sock) {
      sock.add(utf8.encode(
          'HTTP/1.1 200 OK\r\ncontent-length: 1000\r\n\r\n${'x' * 100}'));
      sock.destroy();
    });
    final store = storeWith(dir,
        Uri.parse('http://127.0.0.1:${server.port}/f.bin'),
        sha256: 'a' * 64);
    await store.download('small-q5_1');
    expect(
      store.state.error.isNotEmpty || store.state.corrupt,
      isTrue,
      reason: 'state: ${store.state.error} corrupt=${store.state.corrupt}',
    );
    expect(await store.has('small-q5_1'), isFalse);
    // Семантика .part-наследника (обрыв прошкого прогона): файл есть,
    // модели нет; повтор с нуля - v1.1.
    final modelsDir = Directory('${dir.path}/stt-models');
    await modelsDir.create(recursive: true);
    final leftover = File('${modelsDir.path}/ggml-small-q5_1.bin.part');
    await leftover.writeAsBytes(bytesOf(10));
    expect(await store.has('small-q5_1'), isFalse);
    expect(await store.pathFor('small-q5_1'), isNull);
  });

  test('SHA-256 каталога запинены значениями спайка 8.4', () {
    expect(
      sttModelByName('small-q5_1').sha256,
      'ae85e4a935d7a567bd102fe55afc16bb595bdb618e11b2fc7591bc08120411bb',
    );
    expect(
      sttModelByName('base-q5_1').sha256,
      '422f1ae452ade6f30a004d7e5c6a43195e4433bc370bf23fac9cc591f01a8898',
    );
  });
}
