// A new ID token is checked against the provider's keys, also when the user it
// replaces was restored from the store and never checked.

import 'package:oidc_core/oidc_core.dart';
import 'package:test/test.dart';

import 'harness.dart';

final _calls = <String, Future<Object?> Function(Harness h)>{
  'refreshToken()': (h) => h.manager.refreshToken(),
  'getAccessToken(forceRefresh)': (h) =>
      h.manager.getAccessToken(forceRefresh: true),
};

/// A restored user that stays, because `init()` failed.
Future<Harness> _afterFailedInit(Scenario scenario) async {
  final h = Harness(scenario);
  await h.prepare(OidcInitMode.cacheFirst);
  h.manager.failsToAttach = true;
  await expectLater(h.manager.init(), throwsStateError);
  await h.settle();
  expect(h.signedIn, isTrue);
  expect(h.manager.currentUser?.keystore, isNull);
  return h;
}

Future<void> _attempt(Future<Object?> Function() call) async {
  try {
    await call();
  } on Object catch (_) {
    // A refused ID token is thrown to the caller.
  }
}

void main() {
  for (final offlineAuth in [false, true]) {
    for (final MapEntry(key: name, value: call) in _calls.entries) {
      for (final refresh in [
        Refresh.forgedSigner,
        Refresh.ok,
        Refresh.noIdToken,
      ]) {
        test('after a failed init(), $name, ${refresh.name}, '
            'offline auth $offlineAuth', () async {
          await inFakeTime(() async {
            final h = await _afterFailedInit(
              Scenario(
                refresh: refresh,
                storedKeys: true,
                offlineAuth: offlineAuth,
              ),
            );
            final before = await h.storedIdToken();
            await _attempt(() => call(h));

            if (refresh == Refresh.forgedSigner) {
              expect(await h.storedIdToken(), before);
              expect(await h.storedRefreshToken(), 'rt-2');
              expect(h.manager.currentUser?.token.accessToken, 'at');
            } else {
              expect(await h.storedRefreshToken(), 'rt-2');
              expect(h.manager.currentUser?.token.accessToken, 'at-2');
              expect(h.manager.currentUser?.keystore, isNotNull);
              expect(h.manager.currentUser?.uid, 'user-1');
            }
            await h.manager.dispose();
          });
        });
      }

      test('after a failed init(), $name without the keys, '
          'offline auth $offlineAuth', () async {
        await inFakeTime(() async {
          final h = await _afterFailedInit(
            Scenario(
              refresh: Refresh.noIdToken,
              keys: Keys.connectionError,
              offlineAuth: offlineAuth,
            ),
          );
          final before = await h.storedIdToken();
          await _attempt(() => call(h));

          expect(await h.storedIdToken(), before);
          expect(await h.storedRefreshToken(), 'rt-2');
          expect(h.manager.currentUser?.token.accessToken, 'at');
          await h.manager.dispose();
        });
      });
    }

    for (final refresh in [Refresh.forgedSigner, Refresh.ok]) {
      test('refreshToken(override) from a hook of the check, ${refresh.name}, '
          'offline auth $offlineAuth', () async {
        await inFakeTime(() async {
          late Harness h;
          var first = true;
          String? stored;
          String? storedToken;
          OidcUser? published;
          h = Harness(
            Scenario(
              refresh: refresh,
              accessTokenExpired: true,
              storedKeys: true,
              offlineAuth: offlineAuth,
              hooks: OidcUserManagerHooks(
                token: OidcHook(
                  modifyRequest: (request) async {
                    if (first) {
                      first = false;
                      await _attempt(
                        () => h.manager.refreshToken(
                          overrideRefreshToken: 'mine',
                        ),
                      );
                      stored = await h.storedIdToken();
                      storedToken = await h.storedRefreshToken();
                      published = h.manager.currentUser;
                      h.scenario.refresh = Refresh.status503;
                    }
                    return request;
                  },
                ),
              ),
            ),
          );
          await h.prepare(OidcInitMode.cacheFirst);
          final before = await h.storedIdToken();
          await h.manager.init();
          await h.settle();

          if (refresh == Refresh.ok) {
            expect(stored, isNot(before));
            expect(storedToken, 'rt-2');
            expect(published?.keystore, isNotNull);
          } else {
            expect(stored, before);
            expect(storedToken, 'rt');
            expect(published?.token.accessToken, 'at');
          }
          await h.manager.dispose();
        });
      });
    }
  }
}
