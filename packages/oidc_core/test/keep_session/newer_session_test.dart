// Another tab of the app shares the store. When it has saved a newer session,
// that one is used, and not deleted because this tab's refresh token is refused.

import 'dart:async';

import 'package:oidc_core/oidc_core.dart';
import 'package:test/test.dart';

import 'harness.dart';

/// Reads the session slowly while [delay] is set, writes it slowly while
/// [writeDelay] is set, or fails.
class _Store extends OidcMemoryStore {
  Duration delay = Duration.zero;
  Duration writeDelay = Duration.zero;
  bool failsToRead = false;
  bool failsToWrite = false;

  @override
  Future<void> setMany(
    OidcStoreNamespace namespace, {
    required Map<String, String> values,
    String? managerId,
  }) async {
    if (namespace == OidcStoreNamespace.secureTokens) {
      if (writeDelay > Duration.zero) await Future<void>.delayed(writeDelay);
      if (failsToWrite) throw StateError('the store takes no write');
    }
    await super.setMany(namespace, values: values, managerId: managerId);
  }

  @override
  Future<Map<String, String>> getMany(
    OidcStoreNamespace namespace, {
    required Set<String> keys,
    String? managerId,
  }) async {
    if (namespace == OidcStoreNamespace.secureTokens) {
      if (delay > Duration.zero) await Future<void>.delayed(delay);
      if (failsToRead) throw StateError('the store cannot be read');
    }
    return super.getMany(namespace, keys: keys, managerId: managerId);
  }
}

/// Runs [act] when the refresh request number [number] arrives.
void _onRefresh(Harness h, int number, FutureOr<void> Function() act) {
  var count = 0;
  h.onRequest = (request) async {
    if (request.url.path == '/token' && ++count == number) await act();
  };
}

Future<void> _expectSession(
  Harness h, {
  required String accessToken,
  required String refreshToken,
}) async {
  expect(h.manager.currentUser?.token.accessToken, accessToken);
  expect(h.manager.currentUser?.token.refreshToken, refreshToken);
  expect(h.users.last, same(h.manager.currentUser));
  expect(await h.storedRefreshToken(), refreshToken);
  expect(h.manager.keptSession, isNull);
  expect(h.events.whereType<OidcPreLogoutEvent>(), isEmpty);
  expect(h.events.whereType<OidcStoredSessionKeptEvent>(), isEmpty);
}

void main() {
  for (final mode in OidcInitMode.values) {
    for (final offlineAuth in [false, true]) {
      group('at start-up, ${mode.name}, offline auth $offlineAuth:', () {
        Future<void> start(
          Scenario scenario,
          Future<void> Function(Harness h) check, {
          int number = 1,
          FutureOr<void> Function(Harness h)? meanwhile,
        }) => inFakeTime(() async {
          final h = Harness(scenario)..rotating = true;
          await h.prepare(mode);
          _onRefresh(h, number, () => meanwhile?.call(h));
          await h.manager.init();
          await h.settle();
          await check(h);
          await h.manager.dispose();
        });

        Scenario expired({
          Refresh refresh = Refresh.ok,
          OidcShouldRemoveInvalidTokenCallback? shouldRemoveInvalidToken,
        }) => Scenario(
          accessTokenExpired: true,
          storedKeys: true,
          offlineAuth: offlineAuth,
          refresh: refresh,
          shouldRemoveInvalidToken: shouldRemoveInvalidToken,
        );

        test('the session another tab saved is used', () async {
          var asked = 0;
          await start(
            expired(
              shouldRemoveInvalidToken: (user, errors) {
                asked++;
                return true;
              },
            ),
            meanwhile: (h) {
              h.spend('rt');
              return h.saveInAnotherTab();
            },
            (h) async {
              await _expectSession(
                h,
                accessToken: 'at-tab',
                refreshToken: 'rt-tab',
              );
              expect(h.sentRefreshTokens, ['rt']);
              expect(asked, 0);
            },
          );
        });

        test('it is refreshed when it has expired', () async {
          await start(
            expired(),
            meanwhile: (h) {
              h.spend('rt');
              return h.saveInAnotherTab(accessTokenExpired: true);
            },
            (h) async {
              await _expectSession(
                h,
                accessToken: 'at-2',
                refreshToken: 'rt-2',
              );
              expect(h.sentRefreshTokens, ['rt', 'rt-tab']);
            },
          );
        });

        test('it is used after a UserInfo 401 too', () async {
          await start(
            Scenario(
              userInfo: UserInfo.rejectsStoredToken,
              storedKeys: true,
              offlineAuth: offlineAuth,
            ),
            meanwhile: (h) {
              h.spend('rt');
              return h.saveInAnotherTab();
            },
            (h) async {
              await _expectSession(
                h,
                accessToken: 'at-tab',
                refreshToken: 'rt-tab',
              );
              expect(h.sentRefreshTokens, ['rt']);
            },
          );
        });

        test('it may be the session of somebody else', () async {
          await start(
            expired(),
            meanwhile: (h) {
              h.spend('rt');
              return h.saveInAnotherTab(subject: 'user-9');
            },
            (h) async {
              expect(h.users.nonNulls.map((user) => user.uid), [
                // The user of the cache is on screen already.
                if (mode == OidcInitMode.cacheFirst) 'user-1',
                'user-9',
              ]);
              await _expectSession(
                h,
                accessToken: 'at-tab',
                refreshToken: 'rt-tab',
              );
              expect(h.manager.currentUser?.uid, 'user-9');
            },
          );
        });

        test('nobody is signed in when it is refused as well', () async {
          await start(
            expired(refresh: Refresh.invalidGrant),
            meanwhile: (h) => h.saveInAnotherTab(accessTokenExpired: true),
            (h) async {
              expect(h.signedIn, isFalse);
              expect(h.sentRefreshTokens, ['rt', 'rt-tab']);
              expect(await h.storedRefreshToken(), isNull);
              expect(h.events.whereType<OidcPreLogoutEvent>(), hasLength(1));
            },
          );
        });

        test('the user of an earlier refresh does not stay when it is '
            'refused', () async {
          await start(
            Scenario(
              accessTokenExpired: true,
              userInfo: UserInfo.rejectsEveryToken,
              storedKeys: true,
              offlineAuth: offlineAuth,
            ),
            number: 2,
            meanwhile: (h) {
              h.scenario.refresh = Refresh.invalidGrant;
              return h.saveInAnotherTab();
            },
            (h) async {
              expect(h.sentRefreshTokens, ['rt', 'rt-2', 'rt-tab']);
              expect(h.signedIn, isFalse);
              expect(h.users.last, isNull);
              expect(await h.storedRefreshToken(), isNull);
            },
          );
        });

        test('dispose() while it is being checked leaves it alone', () async {
          await start(
            Scenario(
              accessTokenExpired: true,
              userInfo: UserInfo.rejectsEveryToken,
              storedKeys: true,
              offlineAuth: offlineAuth,
            ),
            number: 2,
            meanwhile: (h) {
              h.scenario.refresh = Refresh.invalidGrant;
              _onRefresh(h, 1, () {
                unawaited(h.manager.dispose());
                return Future<void>.delayed(const Duration(seconds: 1));
              });
              return h.saveInAnotherTab();
            },
            (h) async {
              expect(h.sentRefreshTokens, ['rt', 'rt-2', 'rt-tab']);
              expect(await h.storedRefreshToken(), 'rt-tab');
            },
          );
        });

        test('a new refresh token of this tab is not one of another '
            'tab', () async {
          await start(
            Scenario(
              accessTokenExpired: true,
              userInfo: UserInfo.rejectsEveryToken,
              storedKeys: true,
              offlineAuth: offlineAuth,
            ),
            number: 2,
            meanwhile: (h) {
              h.scenario.refresh = Refresh.invalidGrant;
            },
            (h) async {
              expect(h.sentRefreshTokens, ['rt', 'rt-2']);
              expect(h.signedIn, isFalse);
              expect(await h.storedRefreshToken(), isNull);
            },
          );
        });

        test('nobody is signed in when another tab signed out', () async {
          await start(
            expired(),
            meanwhile: (h) {
              h.spend('rt');
              return h.store.removeMany(
                OidcStoreNamespace.secureTokens,
                keys: {OidcConstants_Store.currentToken},
              );
            },
            (h) async {
              expect(h.signedIn, isFalse);
              expect(h.sentRefreshTokens, ['rt']);
              expect(await h.sessionKept, isFalse);
            },
          );
        });
      });
    }

    test('a store that cannot be read again counts as unchanged, '
        '${mode.name}', () async {
      await inFakeTime(() async {
        final store = _Store();
        final h = Harness(
          Scenario(
            accessTokenExpired: true,
            storedKeys: true,
            refresh: Refresh.invalidGrant,
          ),
          store: store,
        );
        await h.prepare(mode);
        _onRefresh(h, 1, () => store.failsToRead = true);
        await h.manager.init();
        await h.settle();
        store.failsToRead = false;

        expect(h.signedIn, isFalse);
        expect(await h.sessionKept, isFalse);
        await h.manager.dispose();
      });
    });
  }

  group('in a running app, when the access token has expired:', () {
    Future<void> run(
      Future<void> Function(Harness h) check, {
      required FutureOr<void> Function(Harness h) meanwhile,
      Future<void> Function(Harness h)? prepare,
      OidcMemoryStore? store,
      Scenario? scenario,
    }) => inFakeTime(seconds: 9000, () async {
      final h = Harness(
        scenario ?? Scenario(storedKeys: true, refreshOnlyAtExpiry: true),
        store: store,
      )..rotating = true;
      await h.start(OidcInitMode.blockingValidate);
      expect(h.signedIn, isTrue);
      await prepare?.call(h);
      _onRefresh(h, 1, () => meanwhile(h));
      h.users.clear();
      await Future<void>.delayed(const Duration(hours: 1));
      await check(h);
      await h.manager.dispose();
    });

    test('the session another tab saved is used', () async {
      await run(
        meanwhile: (h) {
          h.spend('rt');
          return h.saveInAnotherTab();
        },
        (h) async {
          await _expectSession(
            h,
            accessToken: 'at-tab',
            refreshToken: 'rt-tab',
          );
          expect(h.users, isNot(contains(isNull)));
          expect(h.sentRefreshTokens, ['rt']);

          // It is refreshed as usual.
          expect(await h.manager.getAccessToken(forceRefresh: true), 'at-2');
          expect(h.sentRefreshTokens, ['rt', 'rt-tab']);
        },
      );
    });

    test(
      'somebody else is signed in with nothing of the user before',
      () async {
        await run(
          meanwhile: (h) async {
            h.spend('rt');
            final user = h.manager.currentUser!;
            // ignore: invalid_use_of_protected_member
            h.manager.userSubject.add(
              user.setAttributes({'color': 'red'}).withUserInfo({'name': 'A'}),
            );
            await h.saveInAnotherTab(subject: 'user-9');
            await h.store.removeMany(
              OidcStoreNamespace.secureTokens,
              keys: {
                OidcConstants_Store.currentUserAttributes,
                OidcConstants_Store.currentUserInfo,
              },
            );
          },
          (h) async {
            await _expectSession(
              h,
              accessToken: 'at-tab',
              refreshToken: 'rt-tab',
            );
            expect(h.manager.currentUser?.uid, 'user-9');
            expect(h.manager.currentUser?.attributes, isEmpty);
            expect(h.manager.currentUser?.userInfo, isEmpty);
          },
        );
      },
    );

    test('the user stays, with its refresh token, when it cannot be refreshed '
        'now', () async {
      await run(
        meanwhile: (h) {
          h.spend('rt');
          _onRefresh(h, 1, () {
            h.scenario.refresh = Refresh.connectionError;
          });
          return h.saveInAnotherTab(accessTokenExpired: true);
        },
        (h) async {
          expect(h.manager.currentUser?.token.accessToken, 'at');
          expect(h.manager.currentUser?.token.refreshToken, 'rt-tab');
          expect(h.users, isEmpty);
          expect(await h.storedRefreshToken(), 'rt-tab');
          expect(h.manager.keptSession, isNull);
          expect(h.events.whereType<OidcStoredSessionKeptEvent>(), isEmpty);
          expect(h.events.whereType<OidcPreLogoutEvent>(), isEmpty);

          h.scenario.refresh = Refresh.ok;
          h.onRequest = null;
          h.sentRefreshTokens.clear();
          final user = await h.manager.refreshToken();
          expect(user?.token.accessToken, 'at-2');
          expect(h.sentRefreshTokens, ['rt-tab']);
        },
      );
    });

    test('the user is signed out when the store holds the refused '
        'one', () async {
      await run(
        meanwhile: (h) => h.spend('rt'),
        (h) async {
          expect(h.signedIn, isFalse);
          expect(h.sentRefreshTokens, ['rt']);
          expect(await h.sessionKept, isFalse);
          expect(h.events.whereType<OidcPreLogoutEvent>(), hasLength(1));
        },
      );
    });

    test('the user is signed out when another tab signed out', () async {
      await run(
        meanwhile: (h) {
          h.spend('rt');
          return h.store.removeMany(
            OidcStoreNamespace.secureTokens,
            keys: {OidcConstants_Store.currentToken},
          );
        },
        (h) async {
          expect(h.signedIn, isFalse);
          expect(h.sentRefreshTokens, ['rt']);
          expect(h.events.whereType<OidcPreLogoutEvent>(), hasLength(1));
        },
      );
    });

    test('a refresh token that could not be saved is not one of another '
        'tab', () async {
      final store = _Store();
      await run(
        store: store,
        meanwhile: (h) => h.spend('rt-2'),
        prepare: (h) async {
          h.scenario.refresh = Refresh.forgedSigner;
          store.failsToWrite = true;
          await expectLater(h.manager.refreshToken(), throwsA(anything));
          store.failsToWrite = false;
          expect(await h.storedRefreshToken(), 'rt');
          expect(h.manager.currentUser?.token.refreshToken, 'rt-2');
        },
        (h) async {
          expect(h.signedIn, isFalse);
          expect(h.sentRefreshTokens, ['rt', 'rt-2']);
          expect(await h.sessionKept, isFalse);
        },
      );
    });

    test('a refresh from a callback is not sent while it is being '
        'checked', () async {
      late Harness harness;
      final answers = <Future<OidcUser?>>[];
      await run(
        scenario: Scenario(
          storedKeys: true,
          refreshOnlyAtExpiry: true,
          isLoadedTokenAcceptable: (user, errors) {
            if (user.token.refreshToken == 'rt-tab') {
              answers.add(harness.manager.refreshToken());
            }
            return null;
          },
        ),
        meanwhile: (h) {
          harness = h..spend('rt');
          return h.saveInAnotherTab();
        },
        (h) async {
          await _expectSession(
            h,
            accessToken: 'at-tab',
            refreshToken: 'rt-tab',
          );
          expect(await Future.wait(answers), [isNull]);
          expect(h.sentRefreshTokens, ['rt']);
        },
      );
    });

    for (final (newer, saving) in [
      (false, false),
      (false, true),
      (true, false),
      (true, true),
    ]) {
      test('a sign-in ${saving ? 'being saved' : 'saved'} while the store is '
          'read again stays, another tab saved: $newer', () async {
        final store = _Store();
        await run(
          store: store,
          meanwhile: (h) async {
            h
              ..spend('rt')
              ..signInSubject = 'user-1';
            if (newer) await h.saveInAnotherTab();
            store.delay = const Duration(seconds: 5);
            unawaited(
              Future<void>.delayed(const Duration(seconds: 2), () async {
                h.onRequest = null;
                store.delay = Duration.zero;
                if (saving) store.writeDelay = const Duration(seconds: 10);
                await h.signInAsOther();
                store.writeDelay = Duration.zero;
              }),
            );
          },
          (h) async {
            await _expectSession(
              h,
              accessToken: 'at-pw',
              refreshToken: 'rt-pw',
            );
            expect(h.users, isNot(contains(isNull)));
            // An app's own forgetUser() may delete more than the session.
            expect(h.manager.forgets, 0);
          },
        );
      });
    }

    test('dispose() while the store is read again leaves it alone', () async {
      final store = _Store();
      await run(
        store: store,
        meanwhile: (h) {
          h.spend('rt');
          store.delay = const Duration(seconds: 5);
          unawaited(
            Future<void>.delayed(
              const Duration(seconds: 2),
              h.manager.dispose,
            ),
          );
        },
        (h) async {
          store.delay = Duration.zero;
          expect(await h.storedRefreshToken(), 'rt');
          expect(h.users, isEmpty);
          expect(h.manager.forgets, 0);
        },
      );
    });
  });
}
