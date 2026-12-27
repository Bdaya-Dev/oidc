import 'dart:convert';

import 'package:http/http.dart';
import 'package:http/testing.dart';
import 'package:jose_plus/jose.dart';
import 'package:test/test.dart';

void main() {
  final uri = Uri.parse('https://example.com/keys.json');
  // A body that is itself a valid JWKS, so a loader that ignores the status
  // would hand back a key set.
  final validBody = json.encode({
    'keys': [
      {'kty': 'oct', 'alg': 'A128KW', 'k': 'GawgguFyGrWKav7AX4VKUg'},
    ],
  });

  group('DefaultJsonWebKeySetLoader HTTP failures', () {
    final cases = <String, Response>{
      '404 html': Response('<html><body>Not Found</body></html>', 404),
      '500 html': Response('<html><body>Server Error</body></html>', 500),
      '500 json': Response('{"error":"server_error"}', 500),
      '503 valid jwks body': Response(validBody, 503),
      '302 without following': Response('', 302),
    };
    for (final c in cases.entries) {
      test('${c.key} is an error, never a key set', () async {
        final loader = DefaultJsonWebKeySetLoader(
          httpClient: MockClient((_) async => c.value),
        );
        await expectLater(loader.read(uri), throwsA(isA<JoseException>()));
        await expectLater(
          loader.readAsString(uri),
          throwsA(isA<JoseException>()),
        );
      });
    }

    test('an error response is not cached', () async {
      var calls = 0;
      final loader = DefaultJsonWebKeySetLoader(
        httpClient: MockClient((_) async {
          calls++;
          return calls == 1 ? Response('oops', 500) : Response(validBody, 200);
        }),
      );
      await expectLater(loader.read(uri), throwsA(isA<JoseException>()));
      final set = await loader.read(uri);
      expect(set.keys, hasLength(1));
      expect(calls, 2);
    });

    test('a 200 body that is not JSON is an error and is not cached', () async {
      var calls = 0;
      final loader = DefaultJsonWebKeySetLoader(
        httpClient: MockClient((_) async {
          calls++;
          return Response('<html>login</html>', 200);
        }),
      );
      await expectLater(
        loader.readAsString(uri),
        throwsA(isA<JoseException>()),
      );
      await expectLater(
        loader.readAsString(uri),
        throwsA(isA<JoseException>()),
      );
      expect(calls, 2);
    });

    test('a 200 JSON body without a "keys" list is an error', () async {
      for (final body in ['{"error":"x"}', '{"keys":"x"}', '[]', '"s"']) {
        final loader = DefaultJsonWebKeySetLoader(
          httpClient: MockClient((_) async => Response(body, 200)),
        );
        await expectLater(
          loader.readAsString(uri),
          throwsA(isA<JoseException>()),
          reason: body,
        );
      }
    });

    test('a network error propagates', () async {
      final loader = DefaultJsonWebKeySetLoader(
        httpClient: MockClient((_) async => throw ClientException('offline')),
      );
      await expectLater(
        loader.readAsString(uri),
        throwsA(isA<ClientException>()),
      );
    });

    test('a 200 valid key set still loads', () async {
      final loader = DefaultJsonWebKeySetLoader(
        httpClient: MockClient((_) async => Response(validBody, 200)),
      );
      expect((await loader.read(uri)).keys, hasLength(1));
    });
  });
}
