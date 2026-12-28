// The limits on a key set fetch (https, no redirect to http, 10 seconds, 1 MiB,
// a 2xx status) say nothing about a stored session: it is kept, nobody is signed
// in, and the user is signed in once the keys can be loaded.

import 'package:oidc_core/oidc_core.dart';
import 'package:test/test.dart';

import 'harness.dart';

const OidcStoredSessionKeptReason _unavailable =
    OidcStoredSessionKeptReason.keysUnavailable;
const OidcStoredSessionKeptReason _refused =
    OidcStoredSessionKeptReason.keyUrlRefused;

/// What the key set URL does, and why the session is then kept.
const Map<Keys, OidcStoredSessionKeptReason> _failures = {
  Keys.httpUrl: _refused,
  Keys.httpRedirect: _unavailable,
  Keys.slow: _unavailable,
  Keys.tooLarge: _unavailable,
  Keys.status503: _unavailable,
};

void main() {
  for (final offlineAuth in [false, true]) {
    for (final mode in OidcInitMode.values) {
      final how = '${mode.name}, supportOfflineAuth: $offlineAuth';

      Scenario scenario(Keys keys, {bool storedKeys = false}) => Scenario(
        keys: keys,
        offlineAuth: offlineAuth,
        storedKeys: storedKeys,
        // The limit is the one that holds without this setting.
        httpTimeout: null,
      );

      Future<void> expectKept(
        Harness h,
        OidcStoredSessionKeptReason reason,
      ) async {
        expect(h.signedIn, isFalse);
        expect(await h.storedRefreshToken(), 'rt');
        expect(h.kept, [reason]);
        expect(h.manager.keptSession?.reason, reason);
        expect(h.events.whereType<OidcPreLogoutEvent>(), isEmpty);
        expect(h.sentRefreshTokens, isEmpty);
      }

      for (final MapEntry(key: keys, value: reason) in _failures.entries) {
        test('${keys.name} keeps the session ($how)', () async {
          await inFakeTime(() async {
            final h = Harness(scenario(keys));
            final requested = <Uri>[];
            h.onRequest = (request) async => requested.add(request.url);
            await h.start(mode);

            await expectKept(h, reason);
            expect(requested.where((url) => url.scheme == 'http'), isEmpty);
            await h.manager.dispose();
          });
        });

        if (keys == Keys.httpUrl) continue;

        test('${keys.name}: restoreSession() signs in once the keys load '
            '($how)', () async {
          await withStarted(scenario(keys), mode, (h) async {
            h.scenario.keys = Keys.ok;
            expect((await h.manager.restoreSession())?.uid, 'user-1');
            expect(h.signedIn, isTrue);
            expect(h.manager.keptSession, isNull);
            expect(await h.storedRefreshToken(), 'rt');
          });
        });

        test('${keys.name}: a stored copy of the keys is used '
            '($how)', () async {
          await withStarted(scenario(keys, storedKeys: true), mode, (h) async {
            expect(h.manager.currentUser?.uid, 'user-1');
            expect(h.kept, isEmpty);
            expect(await h.storedRefreshToken(), 'rt');
          });
        });
      }

      test('httpUrl: a stored copy of the keys is not used ($how)', () async {
        await withStarted(
          scenario(Keys.httpUrl, storedKeys: true),
          mode,
          (h) async {
            await expectKept(h, _refused);
            expect(h.manager.keptSession?.retryMayHelp, isFalse);
          },
        );
      });

      test('httpUrl: a sign-in throws and leaves the session alone '
          '($how)', () async {
        await withStarted(scenario(Keys.httpUrl), mode, (h) async {
          await expectLater(
            h.signInAsOther(),
            throwsA(isA<OidcKeySetUrlRefusedException>()),
          );
          expect(h.signedIn, isFalse);
          expect(await h.storedRefreshToken(), 'rt');
        });
      });

      test('httpUrl: a start with the new discovery document signs in '
          '($how)', () async {
        await inFakeTime(() async {
          final h = Harness(
            Scenario(
              keys: Keys.httpUrl,
              offlineAuth: offlineAuth,
              discoveryLoads: true,
            ),
          );
          await h.start(mode);
          await expectKept(h, _refused);

          // The provider now names an https URL, and the stored document is
          // old enough to be fetched again.
          h.scenario.keys = Keys.ok;
          await h.store.set(
            OidcStoreNamespace.discoveryDocument,
            key: '${h.wellKnown}::oidc_discovery_fetched_at',
            value: '0',
          );
          await h.restart(mode);

          expect(h.manager.currentUser?.uid, 'user-1');
          expect(h.manager.keptSession, isNull);
          expect(await h.storedRefreshToken(), 'rt');
          await h.manager.dispose();
        });
      });
    }
  }
}
