@TestOn('vm')
library;

import 'dart:convert';
import 'dart:io';

import 'package:clock/clock.dart';
import 'package:http/http.dart' as http;
import 'package:http/io_client.dart';
import 'package:jose_plus/jose.dart';
import 'package:oidc_core/oidc_core.dart';
// The retry client is internal; these tests compose it as the manager does.
import 'package:oidc_core/src/utils/retry_http_client.dart';
import 'package:test/test.dart';

final _key = JsonWebKey.generate('RS256');
final String _jwks = jsonEncode({
  'keys': [_key.toJson()],
});

class _ResponseFrom extends http.StreamedResponse
    implements http.BaseResponseWithUrl {
  _ResponseFrom(this.url, super.stream, super.statusCode);

  @override
  final Uri url;
}

/// Answers every request with the key set, as if it came from [url]. `MockClient`
/// would drop the URL.
class _AnswersFrom extends http.BaseClient {
  _AnswersFrom(this.url);

  final Uri url;

  @override
  Future<http.StreamedResponse> send(http.BaseRequest request) async =>
      _ResponseFrom(url, Stream.value(utf8.encode(_jwks)), 200);
}

Future<(HttpServer, List<String>)> _serve(String? location) async {
  final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
  final paths = <String>[];
  server.listen((request) async {
    paths.add(request.uri.path);
    if (location == null || request.uri.path != '/jwks') {
      request.response.write(_jwks);
    } else {
      request.response
        ..statusCode = 302
        ..headers.set('location', location);
    }
    await request.response.close();
  });
  addTearDown(() => server.close(force: true));
  return (server, paths);
}

Future<OidcUser> _verify(
  Uri jwksUri,
  http.Client client, {
  OidcStore? cacheStore,
}) {
  final now = clock.now().millisecondsSinceEpoch ~/ 1000;
  return OidcUser.fromIdToken(
    token: OidcToken(
      creationTime: clock.now(),
      idToken:
          (JsonWebSignatureBuilder()
                ..jsonContent = {
                  'iss': 'https://op.example.com',
                  'sub': 'user-1',
                  'aud': 'client-1',
                  'exp': now + 3600,
                  'iat': now,
                }
                ..addRecipient(_key, algorithm: 'RS256'))
              .build()
              .toCompactSerialization(),
      accessToken: 'at',
      tokenType: 'Bearer',
    ),
    keystore: JsonWebKeyStore()..addKeySetUrl(jwksUri),
    allowedAlgorithms: const ['RS256'],
    httpClient: client,
    cacheStore: cacheStore,
  );
}

OidcRetryHttpClient _retry(http.Client inner) => OidcRetryHttpClient(
  retry: OidcHttpRetrySettings(
    maxAttempts: 3,
    initialDelay: Duration.zero,
    jitter: false,
  ),
  inner: inner,
);

void main() {
  late HttpServer elsewhere;
  late List<String> elsewhereRequests;
  late IOClient client;

  setUp(() async {
    (elsewhere, elsewhereRequests) = await _serve(null);
    client = IOClient(
      HttpClient()
        ..findProxy = ((_) => 'DIRECT')
        ..connectionFactory = (url, proxyHost, proxyPort) =>
            Socket.startConnect(
              url.host == 'jwks.invalid'
                  ? InternetAddress.loopbackIPv4
                  : url.host,
              url.host == 'jwks.invalid' ? elsewhere.port : url.port,
            ),
    );
    addTearDown(client.close);
  });

  Uri jwksOn(HttpServer server) =>
      Uri.parse('http://127.0.0.1:${server.port}/jwks');

  test('a redirect to a non-loopback http host is refused, not retried, and '
      'nothing is stored', () async {
    final (origin, requests) = await _serve('http://jwks.invalid/jwks');
    final store = OidcMemoryStore();
    await store.init();
    await expectLater(
      _verify(jwksOn(origin), _retry(client), cacheStore: store),
      throwsA(
        // A failed fetch of the `https` or loopback URL, not a refusal of it.
        allOf(
          isNot(isA<OidcKeySetUrlRefusedException>()),
          isA<OidcKeySetUnavailableException>().having(
            (e) => e.internalException,
            'internalException',
            isA<JoseException>().having(
              (e) => e.message,
              'message',
              'The key set URL http://jwks.invalid/jwks must use https. http '
                  'is only accepted for a loopback host.',
            ),
          ),
        ),
      ),
    );
    expect(elsewhereRequests, isEmpty);
    // The first read and OidcUser's one-off refetch, one request each.
    expect(requests, ['/jwks', '/jwks']);
    expect(
      await store.getMany(
        OidcStoreNamespace.discoveryDocument,
        keys: {'${jwksOn(origin)}'},
      ),
      isEmpty,
    );
  });

  test('keys stored by an earlier fetch are used when a redirect is '
      'refused', () async {
    final (origin, _) = await _serve('http://jwks.invalid/jwks');
    final store = OidcMemoryStore();
    await store.init();
    await store.setMany(
      OidcStoreNamespace.discoveryDocument,
      values: {
        '${jwksOn(origin)}': _jwks,
        '${jwksOn(origin)}::oidc_jwks_fetched_at':
            '${clock.now().toUtc().millisecondsSinceEpoch}',
      },
    );
    final user = await _verify(
      jwksOn(origin),
      _retry(client),
      cacheStore: store,
    );
    expect(user.claims.subject, 'user-1');
    expect(elsewhereRequests, isEmpty);
  });

  test('a redirect between loopback hosts verifies', () async {
    final (origin, _) = await _serve('${jwksOn(elsewhere)}-moved');
    final user = await _verify(jwksOn(origin), _retry(client));
    expect(user.claims.subject, 'user-1');
    expect(elsewhereRequests, ['/jwks-moved']);
  });

  // What a browser, or a client that ignores followRedirects, returns.
  for (final withRetry in [false, true]) {
    test('the URL a response came from is still known through the client stack '
        '${withRetry ? 'with' : 'without'} a retry', () async {
      final follows = _AnswersFrom(Uri.parse('http://op.example.com/jwks'));
      await expectLater(
        _verify(
          Uri.parse('https://op.example.com/jwks'),
          withRetry ? _retry(follows) : follows,
        ),
        throwsA(isA<JoseException>()),
      );
    });
  }
}
