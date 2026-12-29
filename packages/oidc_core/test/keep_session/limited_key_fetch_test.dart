// The limits on a key set fetch (https, no redirect to http, 10 seconds, 1 MiB,
// a 2xx status) say nothing about a stored session: it is kept, nobody is signed
// in, and the user is signed in once the keys can be loaded.
//
// An `http` key URL in the app's own key store must not hide what happened to
// the other keys: a failure that may pass is what gets reported.

import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:jose_plus/jose.dart';
import 'package:oidc_core/oidc_core.dart';
import 'package:oidc_core/src/models/key_verdict.dart';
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

/// The app's own key store with an `http` key URL and the [others].
JsonWebKeyStore _appStore([List<String> others = const []]) {
  final store = JsonWebKeyStore();
  for (final url in ['http://keys.app.example.com/jwks', ...others]) {
    store.addKeySetUrl(Uri.parse(url));
  }
  return store;
}

/// A key the app registers itself. It signed none of the ID tokens.
final JsonWebKey _appKey = JsonWebKey.fromJson({
  ...rotatedKey.toJson(),
  'kid': 'app-own-key',
})!;

void main() {
  test(
    'a signed ID token without claims is rejected, also when an http key URL '
    'was refused before its key was found',
    () async {
      final store = OidcMemoryStore();
      await store.init();
      final idToken =
          (JsonWebSignatureBuilder()
                ..stringContent = 'no claims'
                ..addRecipient(signingKey, algorithm: 'RS256'))
              .build()
              .toCompactSerialization();

      await expectLater(
        OidcUser.fromIdToken(
          token: OidcToken(creationTime: DateTime.now(), idToken: idToken),
          keystore: _appStore(['https://op.example.com/jwks']),
          cacheStore: store,
          httpClient: MockClient(
            (request) async => http.Response(Harness.jwks(signingKey), 200),
          ),
        ),
        throwsA(
          allOf(
            isNot(isA<OidcKeySetUnavailableException>()),
            predicate<Object>((e) => oidcIsMarked(oidcTokenRejected, e)),
          ),
        ),
      );
    },
  );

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
        expect(await h.sessionKept, isTrue);
        expect(h.kept, [reason]);
        expect(h.manager.keptSession?.reason, reason);
        expect(h.manager.keptSession?.retryMayHelp, reason != _refused);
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
            expect(await h.storedRefreshToken(), 'rt');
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

      // The provider signs a new ID token with the keys that are refused, so a
      // refresh can't help.
      for (final (keys, name, store) in [
        (Keys.httpUrl, 'a key of its own', JsonWebKeyStore.new),
        (Keys.httpUrl, 'a key of its own and an http URL', _appStore),
        // Then the URL of the app is where the provider's keys are.
        (Keys.noUrl, 'a key of its own and an http URL', _appStore),
      ]) {
        for (final refresh in [Refresh.ok, Refresh.invalidGrant]) {
          test('${keys.name}: no refresh is sent when the app has $name '
              '(${refresh.name}, $how)', () async {
            await inFakeTime(() async {
              final h = Harness(
                Scenario(
                  keys: keys,
                  refresh: refresh,
                  offlineAuth: offlineAuth,
                  keyStore: store()..addKey(_appKey),
                ),
              )..rotating = true;
              await h.start(mode);

              await expectKept(h, _refused);
              expect(await h.storedRefreshToken(), 'rt');

              expect(await h.manager.restoreSession(), isNull);
              expect(h.sentRefreshTokens, isEmpty);
              expect(await h.storedRefreshToken(), 'rt');
              await h.manager.dispose();
            });
          });
        }
      }

      group('an http URL in the keyStore of the app ($how):', () {
        Scenario withAppUrl(
          Keys keys, {
          Refresh refresh = Refresh.ok,
          String? refreshToken = 'rt',
          JsonWebKey? storedSigner,
          bool storedKeys = false,
          List<String> otherUrls = const [],
        }) => Scenario(
          keys: keys,
          refresh: refresh,
          refreshToken: refreshToken,
          storedSigner: storedSigner,
          storedKeys: storedKeys,
          offlineAuth: offlineAuth,
          keyStore: _appStore(otherUrls),
        );

        test("the provider's keys sign the user in", () async {
          await withStarted(withAppUrl(Keys.ok), mode, (h) async {
            expect(h.manager.currentUser?.uid, 'user-1');
            expect(h.manager.currentUser?.keystore, isNotNull);
            expect(h.kept, isEmpty);
          });
        });

        test("the provider's keys can't be loaded", () async {
          await withStarted(withAppUrl(Keys.connectionError), mode, (h) async {
            await expectKept(h, _unavailable);
            await expectLater(
              h.signInAsOther(),
              throwsA(
                allOf(
                  isA<OidcKeySetUnavailableException>(),
                  isNot(isA<OidcKeySetUrlRefusedException>()),
                ),
              ),
            );

            h.scenario.keys = Keys.ok;
            expect((await h.manager.restoreSession())?.uid, 'user-1');
            expect(h.manager.keptSession, isNull);
          });
        });

        test('the provider publishes no keys', () async {
          await withStarted(withAppUrl(Keys.empty), mode, (h) async {
            await expectKept(h, _unavailable);

            h.scenario.keys = Keys.ok;
            expect((await h.manager.restoreSession())?.uid, 'user-1');
          });
        });

        test("another URL of the app can't be loaded", () async {
          await inFakeTime(() async {
            final h =
                Harness(
                    withAppUrl(
                      Keys.rotated,
                      otherUrls: ['https://keys.app.example.com/jwks'],
                    ),
                  )
                  ..onRequest = (request) async {
                    if (request.url.host == 'keys.app.example.com') {
                      throw http.ClientException('down', request.url);
                    }
                  };
            await h.start(mode);

            await expectKept(h, _unavailable);
            await h.manager.dispose();
          });
        });

        test('only an old copy of the keys is at hand', () async {
          await withStarted(
            withAppUrl(
              Keys.connectionError,
              storedKeys: true,
              storedSigner: rotatedKey,
              refreshToken: null,
            ),
            mode,
            (h) async {
              await expectKept(h, OidcStoredSessionKeptReason.keysNotCurrent);

              h.scenario.keys = Keys.rotated;
              expect((await h.manager.restoreSession())?.uid, 'user-1');
              expect(h.manager.keptSession, isNull);
            },
          );
        });

        test(
          'the signing key was replaced: the refresh token is used',
          () async {
            await withStarted(
              withAppUrl(Keys.rotated, refresh: Refresh.rotatedSigner),
              mode,
              (h) async {
                expect(h.manager.currentUser?.uid, 'user-1');
                expect(h.manager.currentUser?.keystore, isNotNull);
                expect(h.sentRefreshTokens, ['rt']);
                expect(await h.storedRefreshToken(), 'rt-2');
                expect(h.kept, isEmpty);
              },
            );
          },
        );

        test('the signing key was replaced and the refresh brings no ID token: '
            'the new refresh token is kept', () async {
          await withStarted(
            withAppUrl(Keys.rotated, refresh: Refresh.noIdToken),
            mode,
            (h) async {
              expect(h.signedIn, isFalse);
              expect(h.sentRefreshTokens, ['rt']);
              expect(await h.storedRefreshToken(), 'rt-2');
              expect(h.kept, [_refused]);
              expect(h.events.whereType<OidcPreLogoutEvent>(), isEmpty);
            },
          );
        });

        // The keys that weren't requested may be the ones that fit.
        test('the signing key was replaced and there is no refresh token: the '
            'session is kept', () async {
          await withStarted(
            withAppUrl(Keys.rotated, refreshToken: null),
            mode,
            (h) => expectKept(h, _refused),
          );
        });

        test('a refresh brings an ID token that no key fits: it counts as '
            'unchecked', () async {
          await withStarted(
            withAppUrl(Keys.ok, refresh: Refresh.forgedSigner),
            mode,
            (h) async {
              final before = await h.storedIdToken();
              await expectLater(
                h.manager.refreshToken(),
                offlineAuth
                    ? completion(h.manager.currentUser)
                    : throwsA(isA<OidcKeySetUrlRefusedException>()),
              );

              expect(h.signedIn, isTrue);
              expect(await h.storedIdToken(), before);
              expect(await h.storedRefreshToken(), 'rt-2');
              // A rejected ID token would not start it.
              expect(h.manager.isInOfflineMode, offlineAuth);
            },
          );
        });

        test('a wrong signature: the session is kept', () async {
          await withStarted(
            withAppUrl(Keys.ok, storedSigner: forgedKey),
            mode,
            (h) => expectKept(h, _refused),
          );
        });
      });
    }
  }
}
