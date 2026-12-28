@TestOn('vm')
library;

import 'dart:convert';

import 'package:clock/clock.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:jose_plus/jose.dart';
import 'package:oidc_core/oidc_core.dart';
import 'package:test/test.dart';

final Uri _jwksUri = Uri.parse('https://op.example.com/jwks');
String get _key => _jwksUri.toString();
String get _sidecarKey => '$_key::oidc_jwks_fetched_at';

// Deliberately not canonical JSON (spacing), to prove the stored copy is kept
// byte for byte rather than re-encoded.
const _storedJwks =
    '{ "keys": [ {"kty":"oct","kid":"k1","alg":"HS256", '
    '"k":"GawgguFyGrWKav7AX4VKUg"} ] }';

Future<OidcStore> _seeded(DateTime at) async {
  final store = OidcMemoryStore();
  await store.init();
  await store.setMany(
    OidcStoreNamespace.discoveryDocument,
    values: {
      _key: _storedJwks,
      _sidecarKey: at.millisecondsSinceEpoch.toString(),
    },
  );
  return store;
}

Future<Map<String, String>> _stored(OidcStore store) => store.getMany(
  OidcStoreNamespace.discoveryDocument,
  keys: {_key, _sidecarKey},
);

/// The loader reports a key set it can't load, with what stopped it.
Matcher _unavailableBecause(Matcher cause) =>
    isA<OidcKeySetUnavailableException>().having(
      (e) => e.internalException,
      'internalException',
      cause,
    );

void main() {
  final t0 = DateTime.utc(2026, 1, 1, 12);
  final later = t0.add(const Duration(hours: 1));

  final badResponses = <String, http.Response>{
    '500 html': http.Response('<html>Internal Server Error</html>', 500),
    '404 json': http.Response('{"error":"not_found"}', 404),
    '503 valid-looking jwks': http.Response('{"keys":[]}', 503),
    '200 html': http.Response('<html>login page</html>', 200),
    '200 json without keys': http.Response('{"error":"nope"}', 200),
    '200 keys not a list': http.Response('{"keys":"x"}', 200),
  };

  group('OidcJwksStoreLoader keeps the stored JWKS when the fetch is bad', () {
    for (final entry in badResponses.entries) {
      test(
        '${entry.key}: stored copy unchanged, cached key still serves',
        () async {
          final store = await _seeded(t0);
          final before = await _stored(store);
          await withClock(Clock.fixed(later), () async {
            final loader = OidcJwksStoreLoader(
              store: store,
              httpClient: MockClient((_) async => entry.value),
            );
            // Within the TTL the cached copy is served, not the error body.
            final body = await loader.readAsString(_jwksUri);
            expect(body, _storedJwks);
            // Verification with the cached key still works.
            final set = await loader.read(_jwksUri);
            expect(set.keys.single.keyId, 'k1');
          });
          expect(await _stored(store), before);
        },
      );

      test('${entry.key}: without a stored copy the error surfaces and '
          'nothing is persisted', () async {
        final store = OidcMemoryStore();
        await store.init();
        await withClock(Clock.fixed(later), () async {
          final loader = OidcJwksStoreLoader(
            store: store,
            httpClient: MockClient((_) async => entry.value),
          );
          await expectLater(
            loader.readAsString(_jwksUri),
            throwsA(_unavailableBecause(isA<JoseException>())),
          );
        });
        expect(await _stored(store), isEmpty);
      });
    }

    test(
      'past the TTL a bad response is an error, stored copy intact',
      () async {
        final store = await _seeded(t0);
        final before = await _stored(store);
        await withClock(Clock.fixed(t0.add(const Duration(days: 2))), () async {
          final loader = OidcJwksStoreLoader(
            store: store,
            httpClient: MockClient((_) async => http.Response('boom', 500)),
          );
          await expectLater(
            loader.readAsString(_jwksUri),
            throwsA(_unavailableBecause(isA<JoseException>())),
          );
        });
        expect(await _stored(store), before);
      },
    );

    test('a good response still replaces the stored copy', () async {
      final store = await _seeded(t0);
      final fresh = json.encode({'keys': <Object>[]});
      await withClock(Clock.fixed(later), () async {
        final loader = OidcJwksStoreLoader(
          store: store,
          httpClient: MockClient((_) async => http.Response(fresh, 200)),
        );
        expect(await loader.readAsString(_jwksUri), fresh);
      });
      expect((await _stored(store))[_key], fresh);
    });
  });
}
