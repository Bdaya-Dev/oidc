// With offline auth, a refresh answer that fails verification ends the way
// invalid_grant does. An answer that can't be checked yet is temporary.

import 'package:oidc_core/oidc_core.dart';
import 'package:test/test.dart';

import 'harness.dart';

final _rejected = <String, (Refresh, Map<String, dynamic>)>{
  'a forged signature': (Refresh.forgedSigner, {}),
  'a wrong iss': (Refresh.ok, {'iss': 'https://other.example.com'}),
  'a wrong aud': (Refresh.ok, {'aud': 'another-client'}),
  'a changed sub': (Refresh.ok, {'sub': 'user-2'}),
  'a sub of the wrong type': (Refresh.ok, {'sub': 5}),
  'an exp of the wrong type': (Refresh.ok, {'exp': 'later'}),
};

void main() {
  for (final mode in OidcInitMode.values) {
    for (final MapEntry(key: name, value: (refresh, claims))
        in _rejected.entries) {
      test('${mode.name}: $name at start-up', () async {
        await inFakeTime(() async {
          final h = Harness(
            Scenario(
              accessTokenExpired: true,
              refresh: refresh,
              refreshClaims: claims,
              offlineAuth: true,
            ),
          )..rotating = true;
          await h.start(mode);
          await Future<void>.delayed(const Duration(hours: 3));

          expect(h.sentRefreshTokens, ['rt']);
          expect(h.signedIn, isFalse);
          expect(await h.storedRefreshToken(), 'rt-2');
          expect(h.manager.isInOfflineMode, isFalse);
          expect(
            h.manager.keptSession?.reason,
            OidcStoredSessionKeptReason.newIdTokenRejected,
          );
          await h.manager.dispose();
        }, seconds: 12000);
      });

      test('${mode.name}: $name in a running app', () async {
        await inFakeTime(() async {
          final h = Harness(Scenario(storedKeys: true, offlineAuth: true))
            ..rotating = true;
          await h.start(mode);
          h.scenario.refresh = refresh;
          h.scenario.refreshClaims.addAll(claims);
          await Future<void>.delayed(const Duration(hours: 3));

          expect(h.sentRefreshTokens, ['rt']);
          expect(h.signedIn, isTrue);
          expect(await h.storedRefreshToken(), 'rt-2');
          expect(h.manager.isInOfflineMode, isFalse);
          await h.manager.dispose();
        }, seconds: 12000);
      });
    }

    test(
      '${mode.name}: an ID token that cannot be decoded, at start-up',
      () async {
        await inFakeTime(() async {
          final h = Harness(
            Scenario(
              accessTokenExpired: true,
              refreshIdToken: 'not-a-jwt',
              offlineAuth: true,
            ),
          )..rotating = true;
          await h.start(mode);
          await Future<void>.delayed(const Duration(hours: 3));

          expect(h.sentRefreshTokens, ['rt']);
          expect(h.signedIn, isFalse);
          expect(await h.storedRefreshToken(), 'rt-2');
          expect(h.manager.isInOfflineMode, isFalse);
          await h.manager.dispose();
        }, seconds: 12000);
      },
    );

    test(
      '${mode.name}: an ID token that cannot be decoded, in a running app',
      () async {
        await inFakeTime(() async {
          final h = Harness(Scenario(storedKeys: true, offlineAuth: true))
            ..rotating = true;
          await h.start(mode);
          h.scenario.refreshIdToken = 'not-a-jwt';
          await Future<void>.delayed(const Duration(hours: 3));

          expect(h.sentRefreshTokens, ['rt']);
          expect(h.signedIn, isTrue);
          expect(await h.storedRefreshToken(), 'rt-2');
          expect(h.manager.isInOfflineMode, isFalse);
          await h.manager.dispose();
        }, seconds: 12000);
      },
    );

    test('${mode.name}: an answer without an ID token is accepted', () async {
      await inFakeTime(() async {
        final h = Harness(
          Scenario(
            accessTokenExpired: true,
            refresh: Refresh.noIdToken,
            offlineAuth: true,
          ),
        )..rotating = true;
        await h.start(mode);

        expect(h.sentRefreshTokens, ['rt']);
        expect(h.signedIn, isTrue);
        expect(await h.storedRefreshToken(), 'rt-2');
        await h.manager.dispose();
      });
    });

    // Not a failed check: there is no user to take the ID token from.
    test(
      '${mode.name}: an answer without an ID token, with nobody signed in',
      () async {
        await inFakeTime(() async {
          final h = Harness(
            Scenario(refresh: Refresh.noIdToken, offlineAuth: true),
          );
          await h.prepare(mode);
          await h.store.removeMany(
            OidcStoreNamespace.secureTokens,
            keys: {OidcConstants_Store.currentToken},
            managerId: h.manager.id,
          );
          await h.manager.init();

          expect(
            await h.manager.refreshToken(overrideRefreshToken: 'mine'),
            isNull,
          );
          await Future<void>.delayed(const Duration(seconds: 1));
          final failure = h.events
              .whereType<OidcTokenRefreshFailedEvent>()
              .single;
          expect(failure.kind, OidcTokenRefreshFailureKind.transient);
          // There is no session to try again for, so nothing would end it.
          expect(failure.willRetry, isFalse);
          expect(h.manager.isInOfflineMode, isFalse);
          await h.manager.dispose();
        });
      },
    );

    test(
      '${mode.name}: a key that cannot be fetched stays temporary',
      () async {
        await inFakeTime(() async {
          final h = Harness(
            Scenario(
              accessTokenExpired: true,
              storedKeys: true,
              keys: Keys.connectionError,
              refresh: Refresh.rotatedSigner,
              offlineAuth: true,
            ),
          )..rotating = true;
          await h.start(mode);

          expect(
            h.sentRefreshTokens.toSet().length,
            h.sentRefreshTokens.length,
          );
          expect(await h.storedRefreshToken(), isNotNull);
          expect(h.signedIn, isTrue);
          await h.manager.dispose();
        });
      },
    );
  }

  // Until the start-up check is over, the restored user has no keys.
  test('an ID token that cannot be decoded, during the check', () async {
    await inFakeTime(() async {
      late Harness h;
      Object? error;
      var first = true;
      h = Harness(
        Scenario(
          accessTokenExpired: true,
          storedKeys: true,
          refreshIdToken: 'not-a-jwt',
          offlineAuth: true,
          hooks: OidcUserManagerHooks(
            token: OidcHook(
              modifyRequest: (request) async {
                if (first) {
                  first = false;
                  expect(h.manager.currentUser!.keystore, isNull);
                  try {
                    await h.manager.refreshToken(overrideRefreshToken: 'mine');
                  } on Object catch (e) {
                    error = e;
                  }
                  expect(h.manager.isInOfflineMode, isFalse);
                }
                return request;
              },
            ),
          ),
        ),
      );
      await h.start(OidcInitMode.cacheFirst);

      expect(h.sentRefreshTokens, ['mine', 'rt']);
      expect(error, isNotNull);
      await h.manager.dispose();
    });
  });
}
