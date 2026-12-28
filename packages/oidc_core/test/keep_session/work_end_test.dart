// The time between the outcome of the cache-first check, or of an automatic
// refresh, and its end. An app's override of loadCachedTokens() or
// validateAndSaveUser() can make it long. Compiled to WebAssembly by Dart 3.14
// it is never zero, because each async function returns a microtask later there.

import 'dart:async';

import 'package:http/http.dart' as http;
import 'package:oidc_core/oidc_core.dart';
import 'package:test/test.dart';

import 'harness.dart';
import 'tabs.dart';

/// Reads the session once, to restore it, and then fails.
class _FailingStore extends OidcMemoryStore {
  var _reads = 0;

  @override
  Future<Map<String, String>> getMany(
    OidcStoreNamespace namespace, {
    required Set<String> keys,
    String? managerId,
  }) async {
    if (keys.contains(OidcConstants_Store.currentUserInfo) && _reads++ > 0) {
      throw StateError('the store can not be read');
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
            await h.settle();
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
