// A stored copy of the key set that is not a key set says nothing about the
// stored session.

import 'package:oidc_core/oidc_core.dart';
import 'package:test/test.dart';

import 'harness.dart';

void main() {
  const documents = {
    'a web page': '<html>portal</html>',
    'other JSON': '{"error":"nope"}',
    'a JSON list': '[]',
    'nothing': '',
    'a key that cannot be read': '{"keys":[{"kty":"RSA"}]}',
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
            expect(h.manager.keptSession, isNotNull);
            expect(h.events.whereType<OidcPreLogoutEvent>(), isEmpty);
          },
        );
      });
    }
  }
}
