// The time between the outcome of the cache-first check, or of an automatic
// refresh, and its end. An app's override of loadCachedTokens() or
// validateAndSaveUser() can make it long. Compiled to WebAssembly by Dart 3.14
// it is never zero, because each async function returns a microtask later there.

import 'dart:async';
import 'dart:convert';

import 'package:http/http.dart' as http;
import 'package:oidc_core/oidc_core.dart';
import 'package:test/test.dart';

import 'harness.dart';
import 'tabs.dart';

/// Reads the session once, to restore it. After that it fails, or has lost the
/// session.
class _FailingStore extends OidcMemoryStore {
  _FailingStore({this.loses = false});

  final bool loses;
  var _reads = 0;

  @override
  Future<Map<String, String>> getMany(
    OidcStoreNamespace namespace, {
    required Set<String> keys,
    String? managerId,
  }) async {
    if (keys.contains(OidcConstants_Store.currentUserInfo) && _reads++ > 0) {
      if (!loses) throw StateError('the store can not be read');
      await removeMany(namespace, keys: keys, managerId: managerId);
    }
    return super.getMany(namespace, keys: keys, managerId: managerId);
  }
}

/// Starts [scenario] with a check that goes on with [end] after its outcome.
Future<void> _run(
  Scenario scenario, {
  required Future<void> Function(Harness h) end,
  required Future<void> Function(Harness h) check,
  void Function(Harness h)? prepare,
  OidcStore? store,
}) => inFakeTime(seconds: 12000, () async {
  final h = Harness(scenario);
  await h.prepare(OidcInitMode.cacheFirst, secureStore: store);
  h.manager.afterLoad = () => end(h);
  prepare?.call(h);
  await h.manager.init();
  await check(h);
  await h.manager.dispose();
});

const _second = Duration(seconds: 1);

/// The access tokens that [OidcUserManagerBase.userChanges] has given.
List<String?> _accessTokens(Harness h) => [
  for (final user in h.users) user?.token.accessToken,
];

/// The refresh of the check brings a token that has expired when [act] runs. The
/// check ends after that.
Future<void> _shortTokenOfCheck({
  required bool atExpiry,
  required Future<void> Function(Harness h) act,
  required void Function(Harness h) expectations,
}) => _run(
  Scenario(
    storedKeys: true,
    accessTokenExpired: true,
    refreshOnlyAtExpiry: atExpiry,
  ),
  prepare: (h) => h
    ..refreshAnswer = {'expires_in': 2}
    ..signInSubject = 'user-1',
  end: (h) async {
    h.refreshAnswer = const {};
    await wait(const Duration(seconds: 5));
  },
  check: (h) => _actOnShortToken(h, act, expectations),
);

/// Like [_shortTokenOfCheck], with an automatic refresh in place of the check.
Future<void> _shortTokenOfRefresh({
  required bool atExpiry,
  required Future<void> Function(Harness h) act,
  required void Function(Harness h) expectations,
}) => inFakeTime(seconds: 12000, () async {
  final h = Harness(Scenario(storedKeys: true, refreshOnlyAtExpiry: atExpiry))
    ..refreshAnswer = {'expires_in': 2}
    ..signInSubject = 'user-1';
  await h.start(OidcInitMode.blockingValidate);
  h.manager.afterValidateAndSave = () async {
    h.manager.afterValidateAndSave = null;
    h.refreshAnswer = const {};
    await wait(const Duration(seconds: 5));
  };
  while (h.sentRefreshTokens.isEmpty) {
    await wait(_second);
  }
  await _actOnShortToken(h, act, expectations);
  await h.manager.dispose();
});

Future<void> _actOnShortToken(
  Harness h,
  Future<void> Function(Harness h) act,
  void Function(Harness h) expectations,
) async {
  await wait(const Duration(seconds: 3));
  expect(h.manager.currentUser?.token.accessToken, 'at-2');
  expect(h.manager.currentUser?.token.isAccessTokenExpired(), isTrue);
  expect(h.sentRefreshTokens, ['rt']);
  await act(h);
  await h.settle();
  expectations(h);
}

void main() {
  group('a session that is kept', () {
    for (final (name, scenario, store, reason) in [
      (
        'the keys cannot be loaded',
        Scenario(keys: Keys.connectionError),
        null,
        OidcStoredSessionKeptReason.keysUnavailable,
      ),
      (
        'the refresh fails for now',
        Scenario(accessTokenExpired: true, refresh: Refresh.status503),
        null,
        OidcStoredSessionKeptReason.refreshUnavailable,
      ),
      (
        'the ID token is rejected, offline auth',
        Scenario(storedSigner: forgedKey, offlineAuth: true),
        null,
        OidcStoredSessionKeptReason.sessionRejected,
      ),
      (
        'the store cannot be read',
        Scenario(),
        _FailingStore(),
        OidcStoredSessionKeptReason.storeUnavailable,
      ),
    ]) {
      test('nobody is signed in when the app hears of it: $name', () async {
        final users = <OidcUser?>[];
        final sessions = <OidcStoredSessionKeptEvent?>[];
        await _run(
          scenario,
          store: store,
          prepare: (h) => h.manager.events().listen((event) {
            if (event is OidcStoredSessionKeptEvent) {
              users.add(h.manager.currentUser);
              sessions.add(h.manager.keptSession);
            }
          }),
          end: (h) => wait(_second),
          check: (h) async {
            await h.settle();
            expect(users, [isNull]);
            expect(h.manager.signedInWhenKept, [isNull]);
            expect(sessions, [
              h.events.whereType<OidcStoredSessionKeptEvent>().single,
            ]);
            expect(h.kept, [reason]);
            expect(_accessTokens(h), [null, 'at', null]);
            expect(h.signedIn, isFalse);
          },
        );
      });
    }

    // While the session is loaded, another tab saves a newer one. That one is
    // loaded as well, and then it can't be used for now.
    for (final mode in OidcInitMode.values) {
      for (final (moment, first, isRenewed, accessTokens) in [
        ('before the first refresh', 'rt', true, ['at-2', null]),
        ('after it', 'rt-2', true, ['at-2', 'at-2', null]),
        ('after it, and is not renewed', 'rt-2', false, ['at-2', null]),
      ]) {
        test(
          'nobody is signed in either when a newer one is saved $moment, '
          '${mode.name}',
          () async {
            await inFakeTime(() async {
              final h = Harness(
                Scenario(
                  storedKeys: true,
                  accessTokenExpired: true,
                  userInfo: UserInfo.rejectsEveryToken,
                ),
              )..rotating = true;
              await h.prepare(mode);
              h.manager.afterLoad = () => wait(_second);
              final heard = <OidcUser?>[];
              h.manager.events().listen((event) {
                if (event is OidcStoredSessionKeptEvent) {
                  heard.add(h.manager.currentUser);
                }
              });
              h.onRequest = (request) async {
                if (request.url.path != '/token') return;
                final sent = request.bodyFields['refresh_token'];
                if (sent == first) {
                  await h.saveInAnotherTab(accessTokenExpired: true);
                  h.refreshResponse = () => http.Response(
                    jsonEncode({'error': 'invalid_grant'}),
                    400,
                  );
                } else if (sent == 'rt' || (sent == 'rt-tab' && isRenewed)) {
                  h.refreshResponse = null;
                } else {
                  h.refreshResponse = () => http.Response('', 503);
                }
              };
              await h.manager.init();
              await h.settle();
              expect(
                h.sentRefreshTokens,
                containsAllInOrder([first, 'rt-tab']),
              );
              expect(h.kept, [OidcStoredSessionKeptReason.refreshUnavailable]);
              expect(heard, [isNull]);
              expect(h.manager.signedInWhenKept, [isNull]);
              expect(_accessTokens(h), [
                null,
                if (mode == OidcInitMode.cacheFirst) 'at',
                ...accessTokens,
              ]);
              await h.manager.dispose();
            });
          },
        );
      }
    }

    test(
      'userChanges() gives the restored user and then nobody, once',
      () async {
        await _run(
          Scenario(keys: Keys.connectionError),
          end: (h) async {},
          check: (h) async {
            await h.settle();
            expect(_accessTokens(h), [null, 'at', null]);
          },
        );
      },
    );

    for (final fails in [false, true]) {
      test(
        'a sign-in after that stays${fails ? ' when the override fails' : ''}',
        () async {
          await _run(
            Scenario(
              storedKeys: true,
              accessTokenExpired: true,
              refresh: Refresh.status503,
            ),
            prepare: (h) => h.signInSubject = 'user-1',
            end: (h) async {
              await wait(const Duration(seconds: 5));
              if (fails) throw StateError('app');
            },
            check: (h) async {
              await wait(const Duration(seconds: 2));
              expect(h.kept, [OidcStoredSessionKeptReason.refreshUnavailable]);
              expect(h.signedIn, isFalse);
              await h.signInAsOther();
              await h.settle();
              expect(h.manager.currentUser?.token.accessToken, 'at-pw');
              expect(await h.storedRefreshToken(), 'rt-pw');
              expect(_accessTokens(h), [null, 'at', null, 'at-pw']);
              expect(h.kept, hasLength(1));
              expect(h.manager.keptSession, isNull);
            },
          );
        },
      );
    }

    test('is reported once when the override fails after that', () async {
      await _run(
        Scenario(keys: Keys.connectionError),
        end: (h) async {
          await wait(_second);
          throw StateError('app');
        },
        check: (h) async {
          await h.settle();
          expect(h.kept, [OidcStoredSessionKeptReason.keysUnavailable]);
          expect(
            h.manager.keptSession?.reason,
            OidcStoredSessionKeptReason.keysUnavailable,
          );
          expect(h.signedIn, isFalse);
        },
      );
    });
  });

  group('a session that is gone', () {
    for (final fails in [false, true]) {
      for (final (how, scenario, store) in [
        ('is removed', Scenario(storedSigner: forgedKey), null),
        ('was lost by the store', Scenario(), _FailingStore(loses: true)),
      ]) {
        test('$how: nobody stays signed in and the app hears of no other '
            'session, override fails: $fails', () async {
          await _run(
            scenario,
            store: store,
            end: (h) async {
              expect(h.signedIn, isFalse);
              await wait(_second);
              if (fails) throw StateError('app');
            },
            check: (h) async {
              await h.settle();
              expect(_accessTokens(h), [null, 'at', null]);
              expect(await h.sessionKept, isFalse);
              expect(h.kept, isEmpty);
              expect(h.manager.keptSession, isNull);
            },
          );
        });
      }
    }

    for (final mode in OidcInitMode.values) {
      test('is removed after it was refreshed: nobody stays signed in, '
          '${mode.name}', () async {
        await inFakeTime(() async {
          final h = Harness(
            Scenario(
              storedKeys: true,
              accessTokenExpired: true,
              userInfo: UserInfo.rejectsEveryToken,
            ),
          )..rotating = true;
          await h.prepare(mode);
          h.manager.afterLoad = () async {
            expect(h.signedIn, isFalse);
            await wait(_second);
          };
          h.onRequest = (request) async {
            if (request.url.path == '/token' &&
                request.bodyFields['refresh_token'] == 'rt-2') {
              h.scenario.refresh = Refresh.invalidGrant;
            }
          };
          await h.manager.init();
          await h.settle();
          expect(h.sentRefreshTokens, ['rt', 'rt-2']);
          expect(_accessTokens(h), [
            null,
            if (mode == OidcInitMode.cacheFirst) 'at',
            'at-2',
            null,
          ]);
          expect(await h.sessionKept, isFalse);
          expect(h.kept, isEmpty);
          await h.manager.dispose();
        });
      });
    }

    test('the user stays until the next one when another tab signs in before '
        'the removal', () async {
      late final Harness harness;
      await _run(
        Scenario(
          storedClaims: const {'aud': 'another client'},
          shouldRemoveInvalidToken: (_, _) {
            unawaited(harness.saveInAnotherTab());
            return true;
          },
        ),
        prepare: (h) => harness = h,
        end: (h) async {},
        check: (h) async {
          await h.settle();
          expect(_accessTokens(h), [null, 'at', 'at-tab']);
        },
      );
    });
  });

  for (final atExpiry in [false, true]) {
    group('refreshOnlyAtExpiry $atExpiry:', () {
      test('with offline auth the automatic refresh comes after a failed '
          'start', () async {
        await _run(
          Scenario(
            storedKeys: true,
            offlineAuth: true,
            accessTokenExpired: true,
            refresh: Refresh.status503,
            refreshOnlyAtExpiry: atExpiry,
          ),
          end: (h) async {
            await wait(_second);
            expect(h.sentRefreshTokens, ['rt']);
            h.scenario.refresh = Refresh.ok;
          },
          check: (h) async {
            await wait(_second * 28);
            expect(h.sentRefreshTokens, ['rt']);
            await wait(_second * 3);
            expect(h.sentRefreshTokens, ['rt', 'rt']);
            expect(h.manager.currentUser?.token.accessToken, 'at-2');
            expect(h.manager.isInOfflineMode, isFalse);
          },
        );
      });

      test('it comes when the provider asked for it', () async {
        await _run(
          Scenario(
            storedKeys: true,
            offlineAuth: true,
            accessTokenExpired: true,
            refreshOnlyAtExpiry: atExpiry,
          ),
          prepare: (h) =>
              h.refreshResponse = () =>
                  http.Response('', 429, headers: {'retry-after': '600'}),
          end: (h) async {
            await wait(_second);
            h.refreshResponse = null;
          },
          check: (h) async {
            await wait(const Duration(seconds: 590));
            expect(h.sentRefreshTokens, ['rt']);
            await wait(const Duration(seconds: 20));
            expect(h.sentRefreshTokens, ['rt', 'rt']);
            expect(h.manager.currentUser?.token.accessToken, 'at-2');
          },
        );
      });

      for (final (work, withShortToken) in [
        ('the check', _shortTokenOfCheck),
        ('a refresh', _shortTokenOfRefresh),
      ]) {
        test('a token that expires before $work has ended is refreshed '
            'once', () async {
          await withShortToken(
            atExpiry: atExpiry,
            act: (h) async {},
            expectations: (h) {
              expect(h.sentRefreshTokens, ['rt', 'rt-2']);
              expect(
                h.manager.currentUser?.token.isAccessTokenExpired(),
                isFalse,
              );
            },
          );
        });

        test('it is tried once when that fails, $work', () async {
          await withShortToken(
            atExpiry: atExpiry,
            act: (h) async => h.scenario.refresh = Refresh.status503,
            expectations: (h) {
              expect(h.sentRefreshTokens, ['rt', 'rt-2']);
              expect(
                h.events.whereType<OidcTokenRefreshFailedEvent>(),
                hasLength(1),
              );
              expect(h.manager.currentUser?.token.accessToken, 'at-2');
            },
          );
        });

        for (final (what, act, accessToken)
            in <(String, Future<void> Function(Harness h), String?)>[
              ('a sign-out', (h) => h.manager.forgetUser(), null),
              ('a new sign-in', (h) => h.signInAsOther(), 'at-pw'),
              ('dispose()', (h) => h.manager.dispose(), 'at-2'),
            ]) {
          test('it is not refreshed after $what, $work', () async {
            await withShortToken(
              atExpiry: atExpiry,
              act: act,
              expectations: (h) {
                expect(h.sentRefreshTokens, ['rt']);
                expect(h.manager.currentUser?.token.accessToken, accessToken);
              },
            );
          });
        }
      }
    });
  }

  group('a token that expires before the check has ended, with', () {
    /// [ask] is called at [asked], while the check runs, and its request takes
    /// until [answered], both in seconds after the start of the check. The
    /// expiring event comes after 5 seconds, the check ends after 7, and the
    /// token expires after 10.
    Future<void> run(
      Future<Object?> Function(TestManager manager) ask, {
      required int answered,
      required Refresh refresh,
      required void Function(Harness h) expectations,
      int asked = 3,
    }) => _run(
      Scenario(storedKeys: true, accessTokenExpired: true),
      prepare: (h) => h
        ..rotating = true
        ..refreshAnswer = {'expires_in': 10},
      end: (h) async {
        h
          ..refreshAnswer = const {}
          ..refreshGate = Completer<void>()
          ..scenario.refresh = refresh;
        await wait(const Duration(seconds: 7));
      },
      check: (h) async {
        await wait(Duration(seconds: asked));
        expect(h.sentRefreshTokens, ['rt']);
        ask(h.manager).ignore();
        await wait(Duration(seconds: answered - asked));
        expect(h.events.whereType<OidcTokenExpiringEvent>(), hasLength(1));
        expect(h.sentRefreshTokens, ['rt', 'rt-2']);
        h.refreshGate!.complete();
        await h.settle();
        expectations(h);
      },
    );

    for (final (what, ask) in <(String, Future<Object?> Function(TestManager))>[
      ('refreshToken()', (m) => m.refreshToken()),
      ('getAccessToken()', (m) => m.getAccessToken()),
    ]) {
      for (final (asked, answered) in [(3, 9), (3, 12), (6, 12)]) {
        test('$what: the refresh token is sent once, called after $asked and '
            'answered after $answered seconds', () async {
          await run(
            ask,
            asked: asked,
            answered: answered,
            refresh: Refresh.ok,
            expectations: (h) {
              expect(h.sentRefreshTokens, ['rt', 'rt-2']);
              expect(h.manager.currentUser?.token.refreshToken, 'rt-3');
              expect(
                h.events.whereType<OidcTokenRefreshFailedEvent>(),
                isEmpty,
              );
            },
          );
        });
      }
    }

    for (final (what, ask) in <(String, Future<Object?> Function(TestManager))>[
      ('refreshToken()', (m) => m.refreshToken()),
      ('getAccessToken()', (m) => m.getAccessToken(forceRefresh: true)),
    ]) {
      test('$what: it is tried once when that fails', () async {
        await run(
          ask,
          answered: 12,
          refresh: Refresh.status503,
          expectations: (h) {
            expect(h.sentRefreshTokens, ['rt', 'rt-2']);
            expect(h.signedIn, isTrue);
          },
        );
      });
    }

    test('refreshToken() with fields of the app: it is tried again when that '
        'fails', () async {
      await run(
        (m) => m.refreshToken(extraBodyFields: {'tenant': 'a'}),
        answered: 12,
        refresh: Refresh.status503,
        expectations: (h) {
          expect(h.sentRefreshTokens, ['rt', 'rt-2', 'rt-2']);
          expect(h.signedIn, isTrue);
        },
      );
    });
  });

  test('a token that is only about to expire when the check ends is refreshed '
      'then', () async {
    await _run(
      Scenario(storedKeys: true, accessTokenExpired: true),
      // The expiring event comes after half of it.
      prepare: (h) => h.refreshAnswer = {'expires_in': 100},
      end: (h) => wait(const Duration(seconds: 60)),
      check: (h) async {
        await wait(const Duration(seconds: 70));
        expect(h.sentRefreshTokens, ['rt', 'rt-2']);
        expect(h.events.whereType<OidcTokenExpiredEvent>(), hasLength(1));
      },
    );
  });

  test('a token that expires while its own refresh runs is not refreshed again '
      'when that fails', () async {
    await inFakeTime(seconds: 12000, () async {
      final h = Harness(
        Scenario(
          storedKeys: true,
          refresh: Refresh.status503,
          httpTimeout: const Duration(minutes: 5),
        ),
      )..refreshGate = Completer<void>();
      await h.start(OidcInitMode.blockingValidate);
      while (h.sentRefreshTokens.isEmpty) {
        await wait(_second);
      }
      expect(h.events.whereType<OidcTokenExpiredEvent>(), isEmpty);
      await wait(const Duration(minutes: 2));
      expect(h.events.whereType<OidcTokenExpiredEvent>(), hasLength(1));
      h.refreshGate!.complete();
      await h.settle();
      expect(h.sentRefreshTokens, ['rt']);
      expect(h.events.whereType<OidcTokenRefreshFailedEvent>(), hasLength(1));
      expect(h.signedIn, isTrue);
      await h.manager.dispose();
    });
  });

  test('the token that was restored is refreshed by the check alone', () async {
    await _run(
      Scenario(storedKeys: true, accessTokenExpired: true),
      end: (h) => wait(_second),
      check: (h) async {
        await h.settle();
        expect(h.sentRefreshTokens, ['rt']);
        expect(h.manager.currentUser?.token.accessToken, 'at-2');
      },
    );
  });

  for (final (what, ask, sent)
      in <(String, Future<String?> Function(TestManager m), List<String>)>[
        ('getAccessToken()', (m) => m.getAccessToken(), ['rt']),
        (
          'signInSilent()',
          (m) => m.signInSilent().then((user) => user?.token.accessToken),
          ['rt'],
        ),
        // It always sends a request of its own.
        (
          'refreshToken()',
          (m) => m.refreshToken().then((user) => user?.token.accessToken),
          ['rt', 'rt-2'],
        ),
      ]) {
    test('$what as soon as the app sees the restored user waits for the '
        'check', () async {
      Future<String?>? asked;
      await _run(
        Scenario(storedKeys: true, accessTokenExpired: true),
        prepare: (h) {
          h.refreshGate = Completer<void>();
          h.manager.userChanges().listen((user) {
            if (user != null) asked ??= ask(h.manager);
          });
        },
        end: (h) async {},
        check: (h) async {
          await wait(_second);
          expect(asked, isNotNull);
          expect(h.sentRefreshTokens, ['rt']);
          h.refreshGate!.complete();
          h.refreshGate = null;
          expect(await asked, 'at-2');
          await h.settle();
          expect(h.sentRefreshTokens, sent);
        },
      );
    });
  }

  test('a user without a refresh token is signed out when the token expires '
      'meanwhile', () async {
    await _run(
      Scenario(storedKeys: true, refreshToken: null),
      end: (h) => wait(const Duration(minutes: 61)),
      check: (h) async {
        await wait(const Duration(seconds: 3630));
        expect(h.signedIn, isTrue);
        await wait(const Duration(minutes: 1));
        expect(h.signedIn, isFalse);
        expect(await h.sessionKept, isFalse);
        expect(h.events.whereType<OidcPreLogoutEvent>(), hasLength(1));
      },
    );
  });

  test('dispose() before the check has ended leaves the session of such a '
      'user in the store', () async {
    await _run(
      Scenario(storedKeys: true, refreshToken: null),
      end: (h) => wait(const Duration(minutes: 61)),
      check: (h) async {
        await wait(const Duration(seconds: 3630));
        await h.manager.dispose();
        await wait(const Duration(minutes: 1));
        expect(await h.sessionKept, isTrue);
        expect(h.manager.forgets, 0);
      },
    );
  });
}
