// RFC #211 PR-3: SigV4-подпись S3 на dart, без AWS SDK (запрет тяжёлых
// зависимостей). Чистые функции без сети - тестируются публичными векторами
// AWS (test/cold_s3_signer_test.dart). HMAC-SHA256 - hashlib (уже в
// зависимостях, sync-API), SHA-256 - hashlib.
library;

import 'dart:convert';

import 'package:hashlib/hashlib.dart';

const _algo = 'AWS4-HMAC-SHA256';
const _emptyPayloadHash =
    'e3b0c44298fc1c149afbf4c8996fb92427ae41e4649b934ca495991b7852b855';

String _hmacHex(List<int> key, String message) =>
    sha256.hmac.by(key).convert(utf8.encode(message)).hex();

/// Подписанные заголовки SigV4 для запроса к S3 (path-style URI включает
/// бакет в пути). [payloadHashHex] - hex SHA-256 тела ('' -> SHA-256 пустого
/// тела); [timestamp] - UTC-время запроса.
Map<String, String> s3SigV4Headers({
  required String method,
  required Uri uri,
  required String accessKey,
  required String secretKey,
  required DateTime timestamp,
  String region = 'us-east-1',
  String service = 's3',
  List<int> payload = const [],
  Map<String, String> extraHeaders = const {},
}) {
  final payloadHash = payload.isEmpty
      ? _emptyPayloadHash
      : sha256.convert(payload).hex();
  final amzDate =
      '${timestamp.toUtc().toIso8601String().replaceAll(RegExp(r'[-:.]'), '').substring(0, 15)}Z';
  final dateStamp = amzDate.substring(0, 8);

  // Канонический запрос (AWS SigV4): метод, канонический URI, канонический
  // запрос, канонические заголовки, подписанные заголовки, хэш тела.
  final canonicalHeaders = <String, String>{
    'host': uri.host + (uri.hasPort ? ':${uri.port}' : ''),
    'x-amz-content-sha256': payloadHash,
    'x-amz-date': amzDate,
  };
  // Дополнительные подписываемые заголовки (например Range).
  for (final e in extraHeaders.entries) {
    canonicalHeaders[e.key.toLowerCase()] = e.value.trim();
  }
  final sortedHeaderNames = canonicalHeaders.keys.toList()..sort();
  final canonicalHeadersBlock =
      sortedHeaderNames.map((n) => '$n:${canonicalHeaders[n]}\n').join();
  final signedHeaders = sortedHeaderNames.join(';');

  final canonicalRequest = [
    method,
    uri.path.isEmpty ? '/' : uri.path,
    _canonicalQuery(uri),
    canonicalHeadersBlock,
    signedHeaders,
    payloadHash,
  ].join('\n');

  final scope = '$dateStamp/$region/$service/aws4_request';
  final stringToSign = [
    _algo,
    amzDate,
    scope,
    sha256.convert(utf8.encode(canonicalRequest)).hex(),
  ].join('\n');

  // KSigning = HMAC(HMAC(HMAC(HMAC(kSecret, date), region), service), 'aws4_request').
  var key = sha256.hmac.by(utf8.encode('AWS4$secretKey')).convert(utf8.encode(dateStamp)).bytes;
  key = sha256.hmac.by(key).convert(utf8.encode(region)).bytes;
  key = sha256.hmac.by(key).convert(utf8.encode(service)).bytes;
  key = sha256.hmac.by(key).convert(utf8.encode('aws4_request')).bytes;
  final signature = _hmacHex(key, stringToSign);

  return {
    'x-amz-date': amzDate,
    'x-amz-content-sha256': payloadHash,
    'Authorization':
        '$_algo Credential=$accessKey/$scope, SignedHeaders=$signedHeaders, Signature=$signature',
  };
}

/// Каноническая строка query: параметры по алфавиту, RFC3986-кодирование
/// (пробел - %20, не '+'; S3-специфика).
String _canonicalQuery(Uri uri) {
  final params = uri.queryParametersAll.entries
      .map((e) => MapEntry(_rfc3986(e.key), e.value.map(_rfc3986).toList()))
      .toList()
    ..sort((a, b) => a.key.compareTo(b.key));
  return params
      .expand((e) => e.value.map((v) => '${e.key}=${v == '' ? '' : v}'))
      .join('&');
}

String _rfc3986(String s) => Uri.encodeQueryComponent(s)
    .replaceAll('+', '%20')
    .replaceAll('%7E', '~')
    .replaceAll('*', '%2A')
    .replaceAll('(', '%28')
    .replaceAll(')', '%29')
    .replaceAll('!', '%21')
    .replaceAll("'", '%27');
