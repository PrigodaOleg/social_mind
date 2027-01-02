// RFC #211 PR-3: WebDAV-провайдер холодного контура (D2/D4/D16). Тонкий
// адаптер: принимает УЖЕ зашифрованные KCB1-байты, знает только пути-байты
// (ни моделей, ни репозитория). Basic-auth (логин+пароль приложения),
// dart:io HttpClient без сторонних пакетов. Таймауты с запасом для
// РФ-сетей (умолчание 60 с). CAS-указатель - через ETag (If: (etag),
// RFC 4918); сервер без ETag - обычный PUT (дизайн D4 это допускает:
// истина - иммутабельные manifests/, указатель лишь кэш).
library;

import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:hashlib/hashlib.dart';

import '../cold_blob_provider.dart';
import 'cold_provider_exception.dart';

class WebDavProvider implements ColdBlobProvider {
  /// Базовый URL корня копии (например, DAV-папка приложения).
  final Uri baseUri;
  final String username;
  final String password;

  /// Таймаут одного запроса с запасом для медленных сетей (D16: offline -
  /// ретрай с бэкоффом, таймаут - тот же transient).
  final Duration timeout;
  final HttpClient _client;

  /// Последний увиденный ETag по пути (для CAS replacePointer).
  final Map<String, String> _knownEtags = {};

  WebDavProvider({
    required this.baseUri,
    required this.username,
    required this.password,
    this.timeout = const Duration(seconds: 60),
  }) : _client = HttpClient() {
    _client.connectionTimeout = timeout;
    _client.autoUncompress = false;
  }

  Uri _uri(String path) {
    final base = baseUri.pathSegments.where((s) => s.isNotEmpty).toList();
    final segments = path.split('/').where((s) => s.isNotEmpty).toList();
    return baseUri.replace(pathSegments: [...base, ...segments]);
  }

  void close() {
    _client.close(force: true);
  }

  // --- Прimitives (ColdBlobProvider-контракт) ---

  @override
  Future<Uint8List?> get(String path) async {
    final res = await _send('GET', path);
    if (res.statusCode == 200) {
      final bytes = await _drainBody(res);
      _rememberEtag(path, res.headers.value(HttpHeaders.etagHeader));
      return bytes;
    }
    if (res.statusCode == 404) {
      await _drainBody(res);
      return null;
    }
    throw _errorOf('GET', res, await _drainBody(res));
  }

  @override
  Future<void> put(String path, List<int> bytes) async {
    await _ensureParents(path);
    final res = await _send('PUT', path,
        body: bytes, extraHeaders: {'Content-Type': 'application/octet-stream'});
    final body = await _drainBody(res);
    if (res.statusCode != 200 && res.statusCode != 201 && res.statusCode != 204) {
      throw _errorOf('PUT', res, body);
    }
    _rememberEtag(path, res.headers.value(HttpHeaders.etagHeader));
  }

  @override
  Future<bool> replacePointer(String path, List<int> bytes,
      {String? ifMatchHex}) async {
    // CAS по контракту порта: ifMatchHex - hex SHA-256 байт указателя,
    // которые клиент видел. WebDAV не умеет проверять SHA-256 на сервере,
    // поэтому сверка локально (чужое устройство уже публиковало - false без
    // записи), а поверх - условный PUT с последним виденным ETag (412 -
    // тоже конфликт). Без известного хэша - обычный PUT (D4: указатель -
    // лишь кэш, истина - manifests/).
    if (ifMatchHex != null) {
      // Читаем для локальной сверки SHA-256, но НЕ обновляем кэш ETag -
      // иначе условный PUT всегда проходил бы со свежим ETag и CAS
      // никогда не конфликтовал.
      final prev = _knownEtags[path];
      final current = await get(path);
      if (prev != null) {
        _knownEtags[path] = prev;
      } else {
        _knownEtags.remove(path);
      }
      if (current != null && sha256.convert(current).hex() != ifMatchHex) {
        return false;
      }
    }
    await _ensureParents(path);
    final etag = _knownEtags[path];
    // RFC 4918: If: (<"etag">) - etag с сервера уже в кавычках.
    final extraHeaders = <String, String>{
      'Content-Type': 'application/octet-stream',
      if (etag != null) 'If': '($etag)',
    };
    final res = await _send('PUT', path, body: bytes, extraHeaders: extraHeaders);
    final body = await _drainBody(res);
    if (res.statusCode == 412) return false;
    if (res.statusCode != 200 && res.statusCode != 201 && res.statusCode != 204) {
      throw _errorOf('PUT', res, body);
    }
    _rememberEtag(path, res.headers.value(HttpHeaders.etagHeader));
    return true;
  }

  @override
  Future<List<String>> list(String prefix) async {
    // PROPFIND Depth 1 по папке префикса; href'ы детей, без самой папки.
    final dirPath = prefix.endsWith('/') ? prefix : '$prefix/';
    final res = await _send('PROPFIND', dirPath,
        extraHeaders: {'Depth': '1', 'Content-Type': 'application/xml'},
        body: utf8.encode(
            '<?xml version="1.0"?><d:propfind xmlns:d="DAV:"><d:prop><d:resourcetype/></d:prop></d:propfind>'));
    final body = await _drainBody(res);
    if (res.statusCode != 207) {
      if (res.statusCode == 404) return [];
      throw _errorOf('PROPFIND', res, body);
    }
    final hrefs = RegExp(
            r'<(?:[A-Za-z0-9]+:)?href>([^<]+)</(?:[A-Za-z0-9]+:)?href>')
        .allMatches(utf8.decode(body, allowMalformed: true))
        .map((m) => Uri.decodeComponent(m.group(1)!))
        .toList();
    final baseHref = _hrefOf(dirPath);
    final paths = <String>[];
    for (final href in hrefs) {
      final clean = href.endsWith('/') ? href.substring(0, href.length - 1) : href;
      if (clean == baseHref) continue;
      final name = clean.split('/').last;
      paths.add(dirPath + name);
    }
    paths.sort();
    return paths;
  }

  @override
  Future<void> delete(String path) async {
    final res = await _send('DELETE', path);
    final body = await _drainBody(res);
    // Файла нет - не ошибка (контракт ColdBlobProvider.delete).
    if (res.statusCode == 404) return;
    if (res.statusCode != 200 && res.statusCode != 204) {
      throw _errorOf('DELETE', res, body);
    }
  }

  // --- Внутреннее ---

  String _hrefOf(String path) {
    final base = baseUri.path.endsWith('/')
        ? baseUri.path.substring(0, baseUri.path.length - 1)
        : baseUri.path;
    return '$base/${path.split('/').where((s) => s.isNotEmpty).join('/')}';
  }

  void _rememberEtag(String path, String? etag) {
    if (etag != null && etag.isNotEmpty) _knownEtags[path] = etag;
  }

  /// MKCOL для всех недостающих родителей (405 «уже есть» - норм).
  Future<void> _ensureParents(String path) async {
    final parts = path.split('/')..removeWhere((s) => s.isEmpty);
    for (var i = 1; i < parts.length; i++) {
      final dir = parts.sublist(0, i).join('/');
      final res = await _send('MKCOL', dir);
      final body = await _drainBody(res);
      final ok = res.statusCode == 201 ||
          res.statusCode == 405 || // collection already exists
          res.statusCode == 301 || // редирект на слэшем - папка есть
          res.statusCode == 409; // частично создан родителем ранее
      if (!ok) throw _errorOf('MKCOL', res, body);
    }
  }

  /// Контракт: любой отказ сети/DNS/соединения (SocketException и прочие) -
  /// ColdProviderException(transient); таймаут - тоже transient. Замечание
  /// ревью: Future.timeout не отменяет in-flight I/O - сокет доживёт до
  /// естественного завершения; close() провайдера (force) гасит их, серия
  /// таймаутов без close не копится критично (контур ретраит с бэкоффом).
  Future<HttpClientResponse> _send(String method, String path,
      {List<int>? body, Map<String, String>? extraHeaders}) async {
    try {
      final uri = _uri(path);
      final request = await _client.openUrl(method, uri);
      request.headers.set(
          HttpHeaders.authorizationHeader,
          'Basic ${base64Encode(utf8.encode('$username:$password'))}');
      extraHeaders?.forEach(request.headers.set);
      if (body != null) {
        request.headers.contentLength = body.length;
        request.add(body);
      }
      return await request.close().timeout(timeout, onTimeout: () {
        throw ColdProviderException(
            ColdProviderErrorKind.transient, null, 'timeout: $method $path');
      });
    } on ColdProviderException {
      rethrow;
    } on Object catch (e) {
      throw ColdProviderException(
          ColdProviderErrorKind.transient, null, '$method $path failed: $e');
    }
  }

  /// Дренирование тела - тоже под таймаутом: сервер, отославший заголовки
  /// и зависший на теле, не подвешивает вызов (контракт «ответ или
  /// исключение»).
  Future<Uint8List> _drainBody(HttpClientResponse res) async {
    final builder = BytesBuilder(copy: false);
    try {
      await for (final chunk
          in res.timeout(timeout, onTimeout: (sink) {
        sink.addError(TimeoutException('body timeout'));
      })) {
        builder.add(chunk);
      }
    } on ColdProviderException {
      rethrow;
    } on Object catch (e) {
      throw ColdProviderException(
          ColdProviderErrorKind.transient, null, 'read body failed: $e');
    }
    return builder.takeBytes();
  }

  ColdProviderException _errorOf(
      String method, HttpClientResponse res, Uint8List body) {
    final message =
        '$method ${res.statusCode} ${utf8.decode(body, allowMalformed: true)}';
    return ColdProviderException(
        ColdProviderException.kindOfStatusCode(res.statusCode), res.statusCode, message);
  }
}
