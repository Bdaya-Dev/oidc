import 'dart:async';
import 'dart:convert';

import 'package:fake_async/fake_async.dart';
import 'package:http/http.dart';
import 'package:http/testing.dart';
import 'package:jose_plus/jose.dart';
import 'package:test/test.dart';

final _jwks = json.encode({
  'keys': [
    {'kty': 'oct', 'alg': 'A128KW', 'k': 'GawgguFyGrWKav7AX4VKUg'},
  ],
});

/// [_jwks] padded with spaces (still a JWK Set) to exactly [length] bytes.
String _jwksOfLength(int length) => _jwks.padRight(length);

void main() {
  final httpsUri = Uri.parse('https://op.example.com/jwks');

  group('DefaultJsonWebKeySetLoader requires https', () {
    var requests = 0;
    DefaultJsonWebKeySetLoader loader() {
      requests = 0;
      return DefaultJsonWebKeySetLoader(
        httpClient: MockClient((_) async {
          requests++;
          return Response(_jwks, 200);
        }),
      );
    }

    for (final url in [
      'http://op.example.com/jwks',
      'http://10.0.2.2:8080/jwks',
      'http://192.168.1.10/jwks',
      'http://127.0.0.1.example.com/jwks',
      'http://localhost.example.com/jwks',
      'http://localhost@op.example.com/jwks',
      'http://[2001:db8::1]/jwks',
    ]) {
      test('rejects $url without sending a request', () async {
        await expectLater(
          loader().readAsString(Uri.parse(url)),
          throwsA(isA<JoseException>()),
        );
        expect(requests, 0);
      });
    }

    for (final url in [
      'https://op.example.com/jwks',
      'http://127.0.0.1:8080/jwks',
      'http://127.1.2.3/jwks',
      'http://[::1]:8080/jwks',
      'http://[0:0:0:0:0:0:0:1]/jwks',
      'http://localhost:8080/jwks',
      'http://LOCALHOST/jwks',
    ]) {
      test('fetches $url', () async {
        expect(await loader().readAsString(Uri.parse(url)), _jwks);
        expect(requests, 1);
      });
    }
  });

  group('DefaultJsonWebKeySetLoader timeout', () {
    /// The outcome of a fetch from a server that never answers, after [wait]
    /// of fake time. `null` while the fetch is still waiting.
    Object? stalled(
        DefaultJsonWebKeySetLoader Function(Client) loader, Duration wait) {
      Object? outcome;
      fakeAsync((async) {
        final client = MockClient((_) => Completer<Response>().future);
        unawaited(loader(client).readAsString(httpsUri).then(
              (value) => outcome = value,
              onError: (Object e) => outcome = e,
            ));
        async.elapse(wait);
      });
      return outcome;
    }

    DefaultJsonWebKeySetLoader defaults(Client c) =>
        DefaultJsonWebKeySetLoader(httpClient: c);

    test('gives up after 10 seconds by default', () {
      expect(stalled(defaults, const Duration(seconds: 9)), isNull);
      expect(
          stalled(defaults, const Duration(seconds: 10)), isA<JoseException>());
    });

    test('can be overridden', () {
      expect(
        stalled(
          (c) => DefaultJsonWebKeySetLoader(
              httpClient: c, timeout: const Duration(seconds: 2)),
          const Duration(seconds: 2),
        ),
        isA<JoseException>(),
      );
    });

    test('null disables it', () {
      expect(
        stalled(
          (c) => DefaultJsonWebKeySetLoader(httpClient: c, timeout: null),
          const Duration(hours: 1),
        ),
        isNull,
      );
    });
  });

  group('DefaultJsonWebKeySetLoader size cap', () {
    Client answering(String body) =>
        MockClient((_) async => Response(body, 200));

    test('accepts a body of 1 MiB and rejects one byte more', () async {
      final atCap = _jwksOfLength(1024 * 1024);
      expect(
        await DefaultJsonWebKeySetLoader(httpClient: answering(atCap))
            .readAsString(httpsUri),
        atCap,
      );
      await expectLater(
        DefaultJsonWebKeySetLoader(
          httpClient: answering(_jwksOfLength(1024 * 1024 + 1)),
        ).readAsString(httpsUri),
        throwsA(isA<JoseException>()),
      );
    });

    test('can be overridden, and an oversized body is not cached', () async {
      var calls = 0;
      final loader = DefaultJsonWebKeySetLoader(
        maxBytes: _jwks.length,
        httpClient: MockClient((_) async {
          calls++;
          return Response(calls == 1 ? '$_jwks ' : _jwks, 200);
        }),
      );
      await expectLater(
        loader.readAsString(httpsUri),
        throwsA(isA<JoseException>()),
      );
      expect(await loader.readAsString(httpsUri), _jwks);
      expect(calls, 2);
    });

    test('stops reading once the body is over the cap', () async {
      var chunks = 0;
      Stream<List<int>> body() async* {
        for (var i = 0; i < 100; i++) {
          chunks++;
          yield List.filled(10, 32);
        }
      }

      final loader = DefaultJsonWebKeySetLoader(
        maxBytes: 25,
        httpClient: MockClient.streaming(
          (_, __) async => StreamedResponse(body(), 200),
        ),
      );
      await expectLater(
        loader.readAsString(httpsUri),
        throwsA(isA<JoseException>()),
      );
      expect(chunks, lessThan(5));
    });
  });
}
