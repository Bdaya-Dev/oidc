@TestOn('vm')
library;

import 'dart:convert';
import 'dart:io';

import 'package:http/io_client.dart';
import 'package:jose_plus/jose.dart';
import 'package:test/test.dart';

final _jwks = json.encode({
  'keys': [
    {'kty': 'oct', 'alg': 'A128KW', 'k': 'GawgguFyGrWKav7AX4VKUg'},
  ],
});

/// A loopback server that redirects the paths in [redirects] and serves the
/// key set on every other path.
Future<(HttpServer, List<String>)> _serve(Map<String, String> redirects) async {
  final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
  final paths = <String>[];
  server.listen((request) async {
    paths.add(request.uri.path);
    final location = redirects[request.uri.path];
    if (location == null) {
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

void main() {
  late HttpServer elsewhere;
  late List<String> elsewhereRequests;
  late IOClient client;

  setUp(() async {
    (elsewhere, elsewhereRequests) = await _serve({});
    // `jwks.invalid` never resolves (RFC 6761). A connection to it goes to
    // [elsewhere] instead, so a request that reaches it is seen.
    client = IOClient(HttpClient()
      ..findProxy = ((_) => 'DIRECT')
      ..connectionFactory = (url, proxyHost, proxyPort) => Socket.startConnect(
            url.host == 'jwks.invalid'
                ? InternetAddress.loopbackIPv4
                : url.host,
            url.host == 'jwks.invalid' ? elsewhere.port : url.port,
          ));
    addTearDown(client.close);
  });

  Uri on(HttpServer server, String path) =>
      Uri.parse('http://127.0.0.1:${server.port}$path');

  test('refuses a redirect to a non-loopback http host before sending to it',
      () async {
    final (origin, requests) =
        await _serve({'/jwks': 'http://jwks.invalid/jwks'});
    final loader = DefaultJsonWebKeySetLoader(httpClient: client);

    for (var i = 0; i < 2; i++) {
      await expectLater(
        loader.readAsString(on(origin, '/jwks')),
        throwsA(isA<JoseException>().having(
            (e) => e.message,
            'message',
            'The key set URL http://jwks.invalid/jwks must use https. http is '
                'only accepted for a loopback host.')),
      );
    }
    expect(elsewhereRequests, isEmpty);
    // Asked again, so nothing was cached.
    expect(requests, ['/jwks', '/jwks']);
  });

  test('follows a redirect from loopback to loopback', () async {
    final (origin, requests) =
        await _serve({'/jwks': '${on(elsewhere, '/moved')}'});
    final loader = DefaultJsonWebKeySetLoader(httpClient: client);
    expect(await loader.readAsString(on(origin, '/jwks')), _jwks);
    expect(requests, ['/jwks']);
    expect(elsewhereRequests, ['/moved']);
  });

  test('follows a relative Location', () async {
    final (origin, requests) = await _serve({'/a/jwks': '../b/jwks'});
    final loader = DefaultJsonWebKeySetLoader(httpClient: client);
    expect(await loader.readAsString(on(origin, '/a/jwks')), _jwks);
    expect(requests, ['/a/jwks', '/b/jwks']);
  });

  test('stops a redirect loop', () async {
    final (origin, requests) = await _serve({'/jwks': '/jwks'});
    final loader = DefaultJsonWebKeySetLoader(httpClient: client);
    await expectLater(
      loader.readAsString(on(origin, '/jwks')),
      throwsA(isA<JoseException>()),
    );
    expect(requests, hasLength(6));
  });
}
