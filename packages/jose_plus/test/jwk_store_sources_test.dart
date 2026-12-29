import 'dart:convert';

import 'package:http/http.dart';
import 'package:http/testing.dart';
import 'package:jose_plus/jose.dart';
import 'package:test/test.dart';

// A key set URL that cannot be loaded must not stop JsonWebKeyStore from
// trying the URLs added after it.

JsonWebKey _newKey() => JsonWebKey.generate('RS256');

final _signer = _newKey();
final _other = _newKey();

final _down = Uri.parse('https://down.example.com/jwks');
final _down2 = Uri.parse('https://down2.example.com/jwks');
final _good = Uri.parse('https://good.example.com/jwks');

/// Verifies a JWS signed with [signer] against a store holding [urls], and
/// records the requested URLs in [requested].
Future<void> _verify(
  List<Uri> urls, {
  JsonWebKey? signer,
  List<Uri>? requested,
}) async {
  final jws = (JsonWebSignatureBuilder()
        ..jsonContent = {'sub': 'user-1'}
        ..addRecipient(signer ?? _signer, algorithm: 'RS256'))
      .build()
      .toCompactSerialization();
  final store = JsonWebKeyStore();
  urls.forEach(store.addKeySetUrl);
  await JsonWebKeySetLoader.runZoned(
    () => JsonWebSignature.fromCompactSerialization(jws).getPayload(store),
    loader: DefaultJsonWebKeySetLoader(
      httpClient: MockClient((request) async {
        requested?.add(request.url);
        if (request.url.host != _good.host) {
          throw ClientException('down', request.url);
        }
        return Response(
          jsonEncode({
            'keys': [_signer.toJson()],
          }),
          200,
        );
      }),
    ),
  );
}

Matcher _loadFailureOf(Uri url) => throwsA(
      isA<ClientException>().having((e) => e.uri, 'uri', url),
    );

void main() {
  test('the first URL is down and the second has the key', () async {
    await _verify([_down, _good]);
  });

  test('every URL is down: the first failure is thrown', () async {
    await expectLater(_verify([_down, _down2]), _loadFailureOf(_down));
  });

  test('a URL is down and no loaded key matches: a load failure', () async {
    await expectLater(
      _verify([_down, _good], signer: _other),
      _loadFailureOf(_down),
    );
  });

  test('every URL loads and none matches: a signature failure', () async {
    await expectLater(
      _verify([_good], signer: _other),
      throwsA(isA<JoseException>()),
    );
  });

  test('a refused http URL is not requested, and the next one is', () async {
    final requested = <Uri>[];
    await _verify(
      [Uri.parse('http://op.example.com/jwks'), _good],
      requested: requested,
    );
    expect(requested, [_good]);
  });

  test('a refused http URL alone stays refused', () async {
    final requested = <Uri>[];
    await expectLater(
      _verify(
        [Uri.parse('http://op.example.com/jwks')],
        requested: requested,
      ),
      throwsA(
        isA<JoseException>().having(
          (e) => e.message,
          'message',
          contains('must use https'),
        ),
      ),
    );
    expect(requested, isEmpty);
  });
}
