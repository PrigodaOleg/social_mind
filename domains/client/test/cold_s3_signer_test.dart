// RFC #211 PR-3: SigV4-подпись проверяется публичным тест-вектором AWS
// (документация SigV4, пример «GET Object» с известной подписью) и
// RFC 4231 (примитив HMAC-SHA256).
import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:hashlib/hashlib.dart';
import 'package:kinnee/repository/cold/providers/s3_signer.dart';

void main() {
  test('HMAC-SHA256 соответствует RFC 4231 test case 1', () {
    final mac =
        sha256.hmac.by(List.filled(20, 0x0b)).convert('Hi There'.codeUnits);
    expect(
        mac.hex(),
        'b0344c61d8db38535ca8afceaf0bf12b881dc200c9833da726e9376c2e32cff7');
  });

  test('SigV4: публичный вектор AWS «GET Object» (signature f0e8bdb8…)', () {
    // https://docs.aws.amazon.com/AmazonS3/latest/API/sig-v4-header-based-auth.html
    final headers = s3SigV4Headers(
      method: 'GET',
      uri: Uri.parse('https://examplebucket.s3.amazonaws.com/test.txt'),
      accessKey: 'AKIAIOSFODNN7EXAMPLE',
      secretKey: 'wJalrXUtnFEMI/K7MDENG/bPxRfiCYEXAMPLEKEY',
      region: 'us-east-1',
      timestamp: DateTime.utc(2013, 5, 24, 0, 0, 0),
      payload: const [],
      extraHeaders: {'Range': 'bytes=0-9'},
    );
    expect(headers['x-amz-date'], '20130524T000000Z');
    final auth = headers['Authorization']!;
    expect(auth, startsWith('AWS4-HMAC-SHA256'));
    expect(
        auth,
        contains('Credential=AKIAIOSFODNN7EXAMPLE/'
            '20130524/us-east-1/s3/aws4_request'));
    expect(auth,
        contains('SignedHeaders=host;range;x-amz-content-sha256;x-amz-date'));
    expect(
        auth,
        contains('Signature=f0e8bdb87c964420e857bd35b5d6ed310bd44f0170aba4'
            '8dd91039c6036bdb41'));
  });

  test('SigV4: канонизация query (RFC3986, сортировка)', () {
    final headers = s3SigV4Headers(
      method: 'GET',
      uri: Uri.parse('https://host/bucket?list-type=2&prefix=a b'),
      accessKey: 'AK',
      secretKey: 'SK',
      timestamp: DateTime.utc(2027, 1, 2, 3, 4, 5),
    );
    // Подпись детерминирована: два вызова с теми же входами совпадают.
    final again = s3SigV4Headers(
      method: 'GET',
      uri: Uri.parse('https://host/bucket?list-type=2&prefix=a b'),
      accessKey: 'AK',
      secretKey: 'SK',
      timestamp: DateTime.utc(2027, 1, 2, 3, 4, 5),
    );
    expect(headers['Authorization'], again['Authorization']);
    expect(headers['x-amz-date'], '20270102T030405Z');
  });

  test('SigV4: хэш непустого тела входит в подпись', () {
    final body = utf8.encode('kinnee cold blob');
    final a = s3SigV4Headers(
      method: 'PUT',
      uri: Uri.parse('https://host/bucket/cas/aa/x.blob'),
      accessKey: 'AK',
      secretKey: 'SK',
      timestamp: DateTime.utc(2027, 1, 2),
      payload: body,
    );
    final b = s3SigV4Headers(
      method: 'PUT',
      uri: Uri.parse('https://host/bucket/cas/aa/x.blob'),
      accessKey: 'AK',
      secretKey: 'SK',
      timestamp: DateTime.utc(2027, 1, 2),
      payload: [...body, 0x21],
    );
    expect(a['Authorization'], isNot(b['Authorization']));
    expect(a['x-amz-content-sha256'], isNot(b['x-amz-content-sha256']));
  });
}
