import 'dart:convert';

import 'package:jose_plus/jose.dart';
import 'package:test/test.dart';

const _secret = 'SECRETMARKER42';

String _b64(String text) =>
    base64Url.encode(utf8.encode(text)).replaceAll('=', '');

void main() {
  // A token that cannot be decoded is often still a real credential.
  final broken = {
    'one part': '${_secret}opaque',
    'two parts': '${_b64('{"alg":"RS256"}')}.$_secret',
    'a signature that is not base64':
        '${_b64('{"alg":"RS256"}')}.${_b64('{}')}.$_secret*!sig',
    'a header that is not JSON': '${_b64(_secret)}.${_b64('{}')}.c2ln',
    'a payload that is not JSON':
        '${_b64('{"alg":"RS256"}')}.${_b64(_secret)}.c2ln',
  };

  for (final MapEntry(key: name, value: token) in broken.entries) {
    test('$name is not quoted in the error', () {
      expect(
        () => JsonWebToken.unverified(token).claims,
        throwsA(predicate((e) => !'$e'.contains(_secret))),
      );
    });
  }

  test('a compact serialization of the wrong length is not quoted', () {
    for (final decode in [
      JsonWebSignature.fromCompactSerialization,
      JsonWebEncryption.fromCompactSerialization,
      JoseObject.fromCompactSerialization,
    ]) {
      expect(
        () => decode('a.$_secret'),
        throwsA(
          isA<ArgumentError>().having(
            (e) => '$e',
            'text',
            isNot(contains(_secret)),
          ),
        ),
      );
    }
  });

  test('a map that is neither a signature nor an encryption is not quoted', () {
    expect(
      () => JoseObject.fromJson({'access_token': _secret}),
      throwsA(
        isA<ArgumentError>()
            .having((e) => '$e', 'text', isNot(contains(_secret)))
            .having((e) => e.invalidValue, 'invalidValue', isNull),
      ),
    );
  });
}
