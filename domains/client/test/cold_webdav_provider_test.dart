// RFC #211 PR-3: WebDAV-провайдер на фейковом сервере (bare dart:io
// HttpServer, эмуляция WebDAV-глаголов): PUT/GET/DELETE, MKCOL, Basic-auth,
// ETag-указатель (конфликт -> false), маппинг ошибок (401/507/5xx) и
// таймауты.
import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:hashlib/hashlib.dart';
import 'package:kinnee/repository/cold/providers/cold_provider_exception.dart';
import 'package:kinnee/repository/cold/providers/webdav_provider.dart';

/// Минимальный WebDAV-сервер для тестов: карта путь (относительно
/// /dav/cold) -> байты, ETag = "<len>-x", настраиваемые отказы.
class _FakeDavServer {
  final Map<String, List<int>> files = {};

  /// Переопределение кода ответа (тесты ошибок).
  int Function(String method, String path)? statusOverride;
  Duration delay = Duration.zero;
  bool requireAuth = true;
  HttpServer? _server;
  late Uri baseUri;

  Future<void> start() async {
    _server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    baseUri = Uri.parse('http://127.0.0.1:${_server!.port}/dav/cold/');
    _server!.listen((req) async {
      if (delay > Duration.zero) await Future<void>.delayed(delay);
      final auth = req.headers.value(HttpHeaders.authorizationHeader) ?? '';
      if (requireAuth && auth != 'Basic ${base64Encode(utf8.encode('u:p'))}') {
        req.response.statusCode = 401;
        await req.response.close();
        return;
      }
      final path = req.uri.path.replaceFirst('/dav/cold', '');
      if (statusOverride != null) {
        req.response.statusCode = statusOverride!(req.method, path);
        await req.response.close();
        return;
      }
      switch (req.method) {
        case 'GET':
          final f = files[path];
          if (f == null) {
            req.response.statusCode = 404;
          } else {
            req.response.statusCode = 200;
            req.response.headers.set('ETag', _etagOf(f));
            req.response.add(f);
          }
          break;
        case 'PUT':
          final body = await _body(req);
          final ifHeader = req.headers.value('If');
          if (ifHeader != null && files.containsKey(path)) {
            // Условная запись: клиент прислал ETag в If: (<etag>).
            final sent = Uri.decodeComponent(ifHeader);
            if (sent != '(${_etagOf(files[path]!)})') {
              req.response.statusCode = 412;
              break;
            }
          }
          files[path] = body;
          req.response.statusCode = 201;
          req.response.headers.set('ETag', _etagOf(body));
          break;
        case 'MKCOL':
          req.response.statusCode = files.containsKey(path) ? 405 : 201;
          files[path] = const [];
          break;
        case 'DELETE':
          req.response.statusCode = files.remove(path) == null ? 404 : 204;
          break;
        case 'PROPFIND':
          final dirNoSlash =
              req.uri.path.endsWith('/') ? req.uri.path.substring(0, req.uri.path.length - 1) : req.uri.path;
          if (!files.containsKey(dirNoSlash.replaceFirst('/dav/cold', ''))) {
            req.response.statusCode = 404;
            break;
          }
          final buffer = StringBuffer('<?xml version="1.0"?>'
              '<D:multistatus xmlns:D="DAV:"><D:response><D:href>'
              '$dirNoSlash/</D:href></D:response>');
          for (final key in files.keys) {
            final full = '/dav/cold$key';
            if (full.startsWith('$dirNoSlash/') && full != '$dirNoSlash/') {
              buffer.write('<D:response><D:href>$full</D:href></D:response>');
            }
          }
          buffer.write('</D:multistatus>');
          req.response.statusCode = 207;
          req.response.add(utf8.encode(buffer.toString()));
          break;
        default:
          req.response.statusCode = 405;
      }
      await req.response.close();
    });
  }

  String _etagOf(List<int> bytes) => '"${bytes.length}-x"';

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
  late _FakeDavServer server;
  late WebDavProvider provider;

  setUp(() async {
    server = _FakeDavServer();
    await server.start();
    provider = WebDavProvider(
        baseUri: server.baseUri,
        username: 'u',
        password: 'p',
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

  test('put создаёт родителей MKCOL-ом', () async {
    await provider.put('manifests/000001-h.enc', [1, 2, 3]);
    expect(server.files.containsKey('/manifests/000001-h.enc'), isTrue);
    expect(server.files.containsKey('/manifests'), isTrue);
  });

  test('Basic-auth: неверный пароль -> ColdProviderException auth', () async {
    final bad = WebDavProvider(
        baseUri: server.baseUri, username: 'u', password: 'wrong');
    await expectLater(
        bad.get('cas/ab/x.blob'),
        throwsA(isA<ColdProviderException>()
            .having((e) => e.kind, 'kind', ColdProviderErrorKind.auth)
            .having((e) => e.statusCode, 'status', 401)));
    bad.close();
  });

  test('507 -> quotaExceeded, 5xx -> transient', () async {
    server.statusOverride = (method, path) =>
        method == 'PUT' && path == '/cas/quota.blob'
            ? 507
            : (method == 'MKCOL' ? 201 : 503);
    await expectLater(
        provider.put('cas/quota.blob', [1]),
        throwsA(isA<ColdProviderException>()
            .having((e) => e.kind, 'kind', ColdProviderErrorKind.quota)));
    await expectLater(
        provider.get('cas/other.blob'),
        throwsA(isA<ColdProviderException>()
            .having((e) => e.kind, 'kind', ColdProviderErrorKind.transient)));
  });

  test('replacePointer: CAS-конфликт по ifMatchHex -> false без записи',
      () async {
    final p1 = utf8.encode('v1');
    expect(await provider.replacePointer('manifest.enc', p1), isTrue);
    // Другое устройство уже публиковало: локальный SHA-256 не совпал.
    expect(
        await provider.replacePointer('manifest.enc', utf8.encode('v2'),
            ifMatchHex: 'deadbeef'),
        isFalse);
    expect(utf8.decode(server.files['/manifest.enc']!), 'v1');
    // Совпал - записываем.
    final p2 = utf8.encode('v2');
    expect(
        await provider.replacePointer('manifest.enc', p2,
            ifMatchHex: _sha256Hex(server.files['/manifest.enc']!)),
        isTrue);
    expect(utf8.decode(server.files['/manifest.enc']!), 'v2');
  });

  test('replacePointer: stale ETag от другого устройства -> 412 -> false',
      () async {
    expect(await provider.replacePointer('manifest.enc', utf8.encode('v1')),
        isTrue);
    // Чужая публикация: файл на сервере другой (наш ETag устарел).
    server.files['/manifest.enc'] = utf8.encode('other-device');
    final sameSha = _sha256Hex(utf8.encode('other-device'));
    expect(
        await provider.replacePointer('manifest.enc', utf8.encode('v3'),
            ifMatchHex: sameSha),
        isFalse); // сервер отверг условный PUT (412)
    expect(utf8.decode(server.files['/manifest.enc']!), 'other-device');
  });

  test('list: PROPFIND возвращает детей префикса по возрастанию', () async {
    await provider.put('manifests/000002-b.enc', [2]);
    await provider.put('manifests/000001-a.enc', [1]);
    expect(await provider.list('manifests/'), [
      'manifests/000001-a.enc',
      'manifests/000002-b.enc',
    ]);
    expect(await provider.list('cas/'), isEmpty); // 404 папки - пусто
  });

  test('медленный сервер -> таймаут (transient)', () async {
    final slow = _FakeDavServer()..delay = const Duration(milliseconds: 400);
    await slow.start();
    final p = WebDavProvider(
        baseUri: slow.baseUri,
        username: 'u',
        password: 'p',
        timeout: const Duration(milliseconds: 80));
    await expectLater(
        p.get('cas/ab/x.blob'),
        throwsA(isA<ColdProviderException>()
            .having((e) => e.kind, 'kind', ColdProviderErrorKind.transient)
            .having((e) => e.statusCode, 'status', isNull)));
    p.close();
    await slow.stop();
  });
}

String _sha256Hex(List<int> bytes) => sha256.convert(bytes).hex();
