// A provider that names or publishes no keys at all says nothing about the
// signature of a stored ID token.

import 'package:jose_plus/jose.dart';
import 'package:oidc_core/oidc_core.dart';
import 'package:oidc_core/src/models/key_verdict.dart';
import 'package:test/test.dart';

import 'harness.dart';

void main() {
  for (final mode in OidcInitMode.values) {
    final withoutKeys = <String, Scenario Function()>{
      'no jwks_uri': () => Scenario(keys: Keys.noUrl),
      'no jwks_uri, but a client secret': () => Scenario(
        keys: Keys.noUrl,
        clientCredentials: const OidcClientAuthentication.clientSecretPost(
          clientId: 'client-1',
          clientSecret: 'secret',
        ),
      ),
      'an empty key set': () => Scenario(keys: Keys.empty),
      'an empty key set and an expired access token': () =>
          Scenario(keys: Keys.empty, accessTokenExpired: true),
    };
    for (final MapEntry(key: name, value: scenario) in withoutKeys.entries) {
      test('$name keeps the session (${mode.name})', () async {
        await withStarted(scenario(), mode, (h) async {
          expect(h.signedIn, isFalse);
          expect(await h.storedRefreshToken(), 'rt');
          expect(h.manager.keptSession?.retryMayHelp, isTrue);
          expect(
            h.manager.keptSession?.reason,
            OidcStoredSessionKeptReason.keysUnavailable,
          );
          expect(h.events.whereType<OidcPreLogoutEvent>(), isEmpty);
          expect(h.sentRefreshTokens, isEmpty);
        });
      });
    }

    test('an empty key set is loaded again only once (${mode.name})', () async {
      await inFakeTime(() async {
        final h = Harness(Scenario(keys: Keys.empty))
          // Time passes, so that no cache answers a third request.
          ..onRequest = (_) => Future.delayed(const Duration(seconds: 1));
        await h.start(mode);
        expect(h.requests, ['GET /jwks', 'GET /jwks']);
        await h.manager.dispose();
      });
    });

    test('restoreSession() signs in once the keys are back '
        '(${mode.name})', () async {
      await withStarted(Scenario(keys: Keys.empty), mode, (h) async {
        h.scenario.keys = Keys.ok;
        expect((await h.manager.restoreSession())?.uid, 'user-1');
        expect(h.manager.keptSession, isNull);
      });
    });

    test('a refresh saves its new refresh token when the key set is empty '
        '(${mode.name})', () async {
      await withStarted(Scenario(), mode, (h) async {
        final user = h.manager.currentUser;
        h.scenario.keys = Keys.empty;
        await expectLater(h.manager.refreshToken(), throwsA(anything));

        expect(h.manager.currentUser, same(user));
        expect(await h.storedRefreshToken(), 'rt-2');
        expect(await h.storedIdToken(), user?.idToken);
      });
    });
  }

  // Keeping the session would not help: this ID token can never be checked
  // again, and only the refresh token leads to one that can.
  group('a key set with only a key of another type, under the same id', () {
    for (final mode in OidcInitMode.values) {
      test('the refresh token is used (${mode.name})', () async {
        await inFakeTime(() async {
          final h = Harness(Scenario(keys: Keys.otherType));
          // The new ID token is signed with a key the provider publishes.
          h.onRequest = (request) async {
            if (request.url.path == '/token') h.scenario.keys = Keys.ok;
          };
          await h.start(mode);

          expect(h.sentRefreshTokens, ['rt']);
          expect(h.manager.currentUser?.uid, 'user-1');
          expect(await h.storedRefreshToken(), 'rt-2');
          await h.manager.dispose();
        });
      });

      test('without a refresh token the session is deleted '
          '(${mode.name})', () async {
        await withStarted(
          Scenario(keys: Keys.otherType, refreshToken: null),
          mode,
          (h) async {
            expect(h.signedIn, isFalse);
            expect(await h.sessionKept, isFalse);
          },
        );
      });
    }
  });

  group('the verdict on an ID token', () {
    final secret = JsonWebKey.symmetric(
      key: BigInt.parse('1' * 80),
      keyId: 'secret',
    );
    final otherSecret = JsonWebKey.symmetric(
      key: BigInt.parse('2' * 80),
      keyId: 'secret',
    );

    Future<Object> check(
      JsonWebKey signer,
      List<JsonWebKey> keys, {
      String algorithm = 'RS256',
    }) async {
      final idToken =
          (JsonWebSignatureBuilder()
                ..jsonContent = {
                  // Its own issuer, because of the limit on forced refetches.
                  'iss': Harness(Scenario()).issuer,
                  'sub': 'user-1',
                }
                ..addRecipient(signer, algorithm: algorithm))
              .build()
              .toCompactSerialization();
      final store = JsonWebKeyStore();
      keys.forEach(store.addKey);
      try {
        await OidcUser.fromIdToken(
          token: OidcToken(creationTime: DateTime.now(), idToken: idToken),
          keystore: store,
        );
      } on Object catch (e) {
        return e;
      }
      fail('accepted');
    }

    test('no key: open', () async {
      final error = await check(signingKey, []);
      expect(oidcIsMarked(oidcKeysNotCurrent, error), isTrue);
    });

    test('no key of the right kind: open', () async {
      final error = await check(signingKey, [secret]);
      expect(oidcIsMarked(oidcKeysNotCurrent, error), isTrue);
    });

    test('a key with another id: definite', () async {
      final error = await check(signingKey, [rotatedKey]);
      expect(oidcIsMarked(oidcKeysNotCurrent, error), isFalse);
    });

    test('another key with the same id: definite', () async {
      final error = await check(signingKey, [forgedKey]);
      expect(oidcIsMarked(oidcKeysNotCurrent, error), isFalse);
    });

    test('a public key of another type: definite', () async {
      final error = await check(signingKey, [otherTypeKey]);
      expect(oidcIsMarked(oidcKeysNotCurrent, error), isFalse);
      expect(oidcUnknownSignerOf(error), isNotNull);
    });

    test('another client secret: definite', () async {
      final error = await check(secret, [otherSecret], algorithm: 'HS256');
      expect(oidcIsMarked(oidcKeysNotCurrent, error), isFalse);
    });
  });
}
