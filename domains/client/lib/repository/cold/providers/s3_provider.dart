// RFC #211 PR-3: S3-провайдер холодного контура (D2/D4/D16) - path-style
// endpoint (бакет в пути: https://host/bucket), SigV4-подпись руками
// (s3_signer.dart), без AWS SDK. Принимает УЖЕ зашифрованные KCB1-байты.
// CAS-указатель - If-Match с последним увиденным ETag (S3 conditional
// writes; сервер без поддержки - обычный PUT, D4 допускает). 403-квота
// и 507 -> quotaExceeded (D16), прочие 403 -> authRequired.
library;

import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:hashlib/hashlib.dart';

import '../cold_blob_provider.dart';
import 'cold_provider_exception.dart';
import 's3_signer.dart';

class S3Provider implements ColdBlobProvider {
  /// Path-style endpoint с бакетом: `https://s3.host/bucket` (или префикс
  /// внутри бакета - раскладка D4 начинается с него).
  final Uri endpoint;
  final String accessKey;
  final String secretKey;
  final String region;
  final Duration timeout;
  final HttpClient _client;

  /// Последний увиденный ETag по ключу (для If-Match replacePointer).
  final Map<String, String> _knownEtags = {};

  S3Provider({
    required this.endpoint,
    required this.accessKey,
    required this.secretKey,
    this.region = 'us-east-1',
    this.timeout = const Duration(seconds: 60),
  }) : _client = HttpClient() {
    assert(endpoint.pathSegments.isNotEmpty, 'path-style: бакет в пути');
    _client.connectionTimeout = timeout;
    _client.autoUncompress = false;
  }

  void close() {
    _client.close(force: true);
  }

  Uri _uri(String path, [Map<String, String>? query]) => endpoint.replace(
        pathSegments: [...endpoint.pathSegments, ...path.split('/')..removeWhere((s) => s.isEmpty)],
        queryParameters: (query == null || query.isEmpty)
            ? null
            : query,
      );

  /// Контракт: любой отказ сети/DNS/соединения - ColdProviderException
  /// (transient); таймаут - тоже. Замечание ревью: Future.timeout не
  /// отменяет in-flight I/O - close() провайдера (force) гасит такие сокеты.
  Future<HttpClientResponse> _send(String method, Uri uri,
      {List<int>? body, Map<String, String>? extraHeaders}) async {
    final payload = body ?? const [];
    final signed = s3SigV4Headers(
      method: method,
      uri: uri,
      accessKey: accessKey,
      secretKey: secretKey,
      region: region,
      timestamp: DateTime.now().toUtc(),
      payload: payload,
    );
    try {
      final request = await _client.openUrl(method, uri);
      request.headers.set(HttpHeaders.hostHeader,
          uri.host + (uri.hasPort ? ':${uri.port}' : ''));
      signed.forEach(request.headers.set);
      extraHeaders?.forEach(request.headers.set);
      if (payload.isNotEmpty) {
        request.headers.contentLength = payload.length;
        request.add(payload);
      }
      return await request.close().timeout(timeout, onTimeout: () {
        throw ColdProviderException(
            ColdProviderErrorKind.transient, null, 'timeout: $method $uri');
      });
    } on ColdProviderException {
      rethrow;
    } on Object catch (e) {
      throw ColdProviderException(
          ColdProviderErrorKind.transient, null, '$method $uri failed: $e');
    }
  }

  /// Дренирование тела под таймаутом: сервер, зависший на теле после
  /// заголовков, не подвешивает вызов.
  Future<Uint8List> _drainBody(HttpClientResponse res) async {
    final builder = BytesBuilder(copy: false);
    try {
      await for (final chunk in res.timeout(timeout, onTimeout: (sink) {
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

  /// 403 с кодом квоты в теле -> quotaExceeded (D16); прочие 403 - auth.
  ColdProviderException _errorOf(String method, HttpClientResponse res, Uint8List body) {
    final text = utf8.decode(body, allowMalformed: true);
    final quotaHint =
        text.contains('QuotaExceeded') || text.contains('EntityTooLarge');
    return ColdProviderException(
        ColdProviderException.kindOfStatusCode(res.statusCode, quotaHint: quotaHint),
        res.statusCode,
        '$method ${res.statusCode} $text');
  }

  String _key(String path) {
    // Ключ = весь путь (endpoint уже несёт бакет и, возможно, префикс).
    return path;
  }

  // --- Прimitives (ColdBlobProvider-контракт) ---

  @override
  Future<Uint8List?> get(String path) async {
    final uri = _uri(_key(path));
    final res = await _send('GET', uri);
    if (res.statusCode == 200) {
      final bytes = await _drainBody(res);
      _rememberEtag(path, res.headers.value(HttpHeaders.etagHeader));
      return bytes;
    }
    final body = await _drainBody(res);
    if (res.statusCode == 404) return null;
    throw _errorOf('GET', res, body);
  }

  @override
  Future<void> put(String path, List<int> bytes) async {
    final res = await _send('PUT', _uri(_key(path)), body: bytes);
    final body = await _drainBody(res);
    if (res.statusCode != 200) throw _errorOf('PUT', res, body);
    _rememberEtag(path, res.headers.value(HttpHeaders.etagHeader));
  }

  @override
  Future<bool> replacePointer(String path, List<int> bytes,
      {String? ifMatchHex}) async {
    final etag = _knownEtags[path];
    if (ifMatchHex != null) {
      // Читаем для локальной сверки SHA-256, но НЕ обновляем кэш ETag -
      // иначе If-Match всегда шёл бы со свежим ETag и CAS никогда
      // не конфликтовал.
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
    final res = await _send('PUT', _uri(_key(path)), body: bytes,
        extraHeaders: etag == null ? null : {HttpHeaders.ifMatchHeader: etag});
    final body = await _drainBody(res);
    if (res.statusCode == 412) return false; // PreconditionFailed - CAS-конфликт
    if (res.statusCode != 200) throw _errorOf('PUT', res, body);
    _rememberEtag(path, res.headers.value(HttpHeaders.etagHeader));
    return true;
  }

  @override
  Future<List<String>> list(String prefix) async {
    // Замечание ревью: канонизация query (RFC3986) может разойтись с
    // кодированием Dart на проводе для спецсимволов префикса — проверка
    // листинга на реальном S3/MinIO/R2 на ферме до прод-включения.
    final uri = _uri('', {'list-type': '2', 'prefix': prefix});
    final res = await _send('GET', uri);
    final body = await _drainBody(res);
    if (res.statusCode != 200) throw _errorOf('GET', res, body);
    final text = utf8.decode(body, allowMalformed: true);
    final keys = RegExp('<Key>([^<]*)</Key>')
        .allMatches(text)
        .map((m) => _xmlUnescape(m.group(1)!))
        .where((k) => k.startsWith(prefix) && k != prefix)
        .toList()
      ..sort();
    return keys;
  }

  @override
  Future<void> delete(String path) async {
    final res = await _send('DELETE', _uri(_key(path)));
    final body = await _drainBody(res);
    // Файла нет - не ошибка (контракт ColdBlobProvider.delete).
    if (res.statusCode == 404 || res.statusCode == 204) return;
    if (res.statusCode != 200) throw _errorOf('DELETE', res, body);
  }

  void _rememberEtag(String path, String? etag) {
    if (etag != null && etag.isNotEmpty) _knownEtags[path] = etag;
  }

  String _xmlUnescape(String s) => s
      .replaceAll('&lt;', '<')
      .replaceAll('&gt;', '>')
      .replaceAll('&quot;', '"')
      .replaceAll('&apos;', "'")
      .replaceAll('&amp;', '&');
}
