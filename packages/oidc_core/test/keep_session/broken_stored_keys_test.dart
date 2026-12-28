// A stored copy of the key set that is not a key set says nothing about the
// stored session.

import 'package:http/http.dart' as http;
import 'package:oidc_core/oidc_core.dart';
import 'package:test/test.dart';

import 'harness.dart';

void main() {
  const documents = {
    'a web page': '<html>portal</html>',
    'other JSON': '{"error":"nope"}',
    'a JSON list': '[]',
    'nothing': '',
  };
  for (final mode in OidcInitMode.values) {
    // Shows that the stored copy is what the other cases replace.
    test('${mode.name}: offline with the key set stored', () async {
      await withStarted(
        Scenario(
          keys: Keys.connectionError,
          storedKeyDocument: Harness.jwks(signingKey),
        ),
        mode,
        (h) async => expect(h.signedIn, isTrue),
      );
    });

    test('${mode.name}: offline with a stored key set whose key cannot be '
        'read', () async {
      await withStarted(
        Scenario(
          keys: Keys.connectionError,
          storedKeyDocument: '{"keys":[{"kty":"RSA"}]}',
        ),
        mode,
        (h) async {
          expect(await h.storedRefreshToken(), 'rt');
          expect(h.signedIn, isFalse);
          expect(
            h.manager.keptSession?.reason,
            OidcStoredSessionKeptReason.keysNotCurrent,
          );
        },
      );
    });

    for (final MapEntry(key: name, value: document) in documents.entries) {
      test('${mode.name}: offline with $name stored as the key set', () async {
        await withStarted(
          Scenario(
            keys: Keys.connectionError,
            storedKeyDocument: document,
          ),
          mode,
          (h) async {
            expect(await h.storedRefreshToken(), 'rt');
            expect(h.signedIn, isFalse);
            // As without a stored copy.
            expect(
              h.manager.keptSession?.reason,
              OidcStoredSessionKeptReason.keysUnavailable,
            );
            expect(h.events.whereType<OidcPreLogoutEvent>(), isEmpty);
          },
        );
      });

      test('${mode.name}: a refresh with $name stored as the key set reports '
          'the failed key fetch', () async {
        await withStarted(Scenario(), mode, (h) async {
          h.scenario.keys = Keys.connectionError;
          final keySetUrl = '${h.issuer}/jwks';
          await h.store.setMany(
            OidcStoreNamespace.discoveryDocument,
            values: {keySetUrl: document},
          );

          await expectLater(
            h.manager.refreshToken(),
            throwsA(
              isA<OidcKeySetUnavailableException>().having(
                (e) => e.internalException,
                'internalException',
                isA<http.ClientException>(),
              ),
            ),
          );
          expect(h.signedIn, isTrue);
        });
      });
    }
  }
}
