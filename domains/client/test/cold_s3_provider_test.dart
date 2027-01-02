// RFC #211 PR-3: S3-провайдер на фейковом сервере (bare dart:io
// HttpServer): PUT/GET/DELETE, ListObjectsV2-листинг, SigV4-заголовки
// проверяются сервером по форме (Authorization/x-amz-content-sha256),
// маппинг ошибок (403-квота -> quota, 403 -> auth, 507 -> quota, 5xx),
// условный PUT (If-Match 412 -> false), таймаут.
import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:hashlib/hashlib.dart';
import 'package:kinnee/repository/cold/providers/cold_provider_exception.dart';
import 'package:kinnee/repository/cold/providers/s3_provider.dart';

class _FakeS3Server {
  final Map<String, List<int>> objects = {};
  int Function(String method, String key)? statusOverride;

  /// Тело, которое шлётся вместе со statusOverride (тест 403-квоты).
  String? overrideBody;
  Duration delay = Duration.zero;
  HttpServer? _server;
  late Uri endpoint;

  Future<void> start() async {
    _server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    endpoint = Uri.parse('http://127.0.0.1:${_server!.port}/bucket');
    _server!.listen((req) async {
      if (delay > Duration.zero) await Future<void>.delayed(delay);
      final auth = req.headers.value(HttpHeaders.authorizationHeader) ?? '';
      if (!auth.startsWith('AWS4-HMAC-SHA256 Credential=AKID/')) {
        req.response.statusCode = 403;
        await req.response.close();
        return;
      }
      final key = req.uri.path.replaceFirst('/bucket', '');
      final normalizedKey = key.startsWith('/') ? key.substring(1) : key;
      final body = await _body(req);
      // Тело подписано: x-amz-content-sha256 обязан совпасть с SHA-256.
      if (req.method == 'PUT' && body.isNotEmpty) {
        final declared = req.headers.value('x-amz-content-sha256');
        if (declared != sha256.convert(body).hex()) {
          req.response.statusCode = 400;
          await req.response.close();
          return;
        }
      }
      if (statusOverride != null) {
        req.response.statusCode = statusOverride!(req.method, normalizedKey);
        if (overrideBody != null) req.response.add(utf8.encode(overrideBody!));
        await req.response.close();
        return;
      }
      switch (req.method) {
        case 'GET':
          if (req.uri.queryParameters['list-type'] == '2') {
            final prefix = req.uri.queryParameters['prefix'] ?? '';
            final matches = objects.keys
                .where((k) => k.startsWith(prefix) && k != prefix)
                .toList()
              ..sort();
            final xml = StringBuffer(
                '<ListBucketResult><Name>bucket</Name><Prefix>$prefix</Prefix>');
            for (final k in matches) {
              xml.write('<Contents><Key>$k</Key></Contents>');
            }
            xml.write('</ListBucketResult>');
            req.response.statusCode = 200;
            req.response.add(utf8.encode(xml.toString()));
          } else {
            final f = objects[normalizedKey];
            if (f == null) {
              req.response.statusCode = 404;
            } else {
              req.response.statusCode = 200;
              req.response.headers.set('ETag', '"${f.length}"');
              req.response.add(f);
            }
          }
          break;
        case 'PUT':
          final ifMatch = req.headers.value(HttpHeaders.ifMatchHeader);
          if (ifMatch != null && objects[normalizedKey] != null) {
            if (ifMatch != '"${objects[normalizedKey]!.length}"') {
              req.response.statusCode = 412;
              break;
            }
          }
          objects[normalizedKey] = body;
          req.response.statusCode = 200;
          req.response.headers.set('ETag', '"${body.length}"');
          break;
        case 'DELETE':
          req.response.statusCode =
              objects.remove(normalizedKey) == null ? 404 : 204;
          break;
        default:
          req.response.statusCode = 405;
      }
      await req.response.close();
    });
  }

  Future<void> stop() async {
    await _server?.close(force: true);
  }
}

Future<Uint8List> _body(HttpRequest req) async {
  final builder = BytesBuilder(copy: false);
  await for (final chunk in req) {
    builder.add(chunk);
  }
  return builder.takeBytes();
}

void main() {
  late _FakeS3Server server;
  late S3Provider provider;

  setUp(() async {
    server = _FakeS3Server();
    await server.start();
    provider = S3Provider(
        endpoint: server.endpoint,
        accessKey: 'AKID',
        secretKey: 'secret',
        timeout: const Duration(seconds: 5));
  });

  tearDown(() async {
    provider.close();
    await server.stop();
  });

  test('put/get/delete: цикл блока', () async {
    await provider.put('cas/ab/abc.blob', utf8.encode('cold bytes'));
    final got = await provider.get('cas/ab/abc.blob');
    expect(utf8.decode(got!), 'cold bytes');
    expect(await provider.get('cas/ab/none.blob'), isNull);
    await provider.delete('cas/ab/abc.blob');
    expect(await provider.get('cas/ab/abc.blob'), isNull);
    await provider.delete('cas/ab/abc.blob'); // нет файла - не ошибка
  });

  test('list: ListObjectsV2 с префиксом', () async {
    await provider.put('manifests/000002-b.enc', [2]);
    await provider.put('manifests/000001-a.enc', [1]);
    await provider.put('cas/ab/other.blob', [9]);
    expect(await provider.list('manifests/'), [
      'manifests/000001-a.enc',
      'manifests/000002-b.enc',
    ]);
    expect(await provider.list('cas/ab/'), ['cas/ab/other.blob']);
  });

  test('replacePointer: конфликт ETag (If-Match) -> false без записи',
      () async {
    expect(await provider.replacePointer('manifest.enc', utf8.encode('v1')),
        isTrue);
    // Чужое устройство перезаписало: наш ETag устарел.
    server.objects['manifest.enc'] = utf8.encode('other-device');
    expect(
        await provider.replacePointer(
            'manifest.enc', utf8.encode('v3'),
            ifMatchHex: sha256.convert(utf8.encode('other-device')).hex()),
        isFalse);
    expect(utf8.decode(server.objects['manifest.enc']!), 'other-device');
  });

  test('ошибки: 403 -> auth, 403-квота -> quota, 507 -> quota, 5xx -> transient',
      () async {
    server.statusOverride = (method, key) => 403;
    await expectLater(
        provider.get('cas/quota403.blob'),
        throwsA(isA<ColdProviderException>()
            .having((e) => e.kind, 'kind', ColdProviderErrorKind.auth)));
    // 403 с кодом квоты в теле -> quotaExceeded (D16).
    server.overrideBody = '<Error><Code>QuotaExceeded</Code></Error>';
    await expectLater(
        provider.get('cas/403-quota.blob'),
        throwsA(isA<ColdProviderException>()
            .having((e) => e.kind, 'kind', ColdProviderErrorKind.quota)));
    server.overrideBody = null;
    server.statusOverride = (method, key) => key == 'cas/q.blob' ? 507 : 502;
    await expectLater(
        provider.put('cas/q.blob', [1]),
        throwsA(isA<ColdProviderException>()
            .having((e) => e.kind, 'kind', ColdProviderErrorKind.quota)));
    await expectLater(
        provider.get('cas/x.blob'),
        throwsA(isA<ColdProviderException>()
            .having((e) => e.kind, 'kind', ColdProviderErrorKind.transient)));
    server.statusOverride = null;
  });

  test('медленный сервер -> таймаут (transient)', () async {
    final slow = _FakeS3Server()..delay = const Duration(milliseconds: 400);
    await slow.start();
    final p = S3Provider(
        endpoint: slow.endpoint,
        accessKey: 'AKID',
        secretKey: 'secret',
        timeout: const Duration(milliseconds: 80));
    await expectLater(
        p.get('cas/ab/x.blob'),
        throwsA(isA<ColdProviderException>()
            .having((e) => e.kind, 'kind', ColdProviderErrorKind.transient)
            .having((e) => e.statusCode, 'status', isNull)));
    p.close();
    await slow.stop();
  });

  test('пустой ключ доступа отвергается сервером формой Authorization',
      () async {
    final bad = S3Provider(
        endpoint: server.endpoint,
        accessKey: 'NOTAKID',
        secretKey: 'secret');
    await expectLater(
        bad.get('cas/x.blob'),
        throwsA(isA<ColdProviderException>()
            .having((e) => e.kind, 'kind', ColdProviderErrorKind.auth)));
    bad.close();
  });
}
