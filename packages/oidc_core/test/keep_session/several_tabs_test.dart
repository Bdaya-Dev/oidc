// Several tabs share one session with a provider that accepts each refresh token
// once. Only one tab refreshes, and the others use its session.

import 'dart:async';

import 'package:clock/clock.dart';
import 'package:oidc_core/oidc_core.dart';
import 'package:test/test.dart';

import 'harness.dart';
import 'tabs.dart';

void main() {
  group('tabs that refresh at the same moment stay signed in', () {
    for (final userInfo in [UserInfo.off, UserInfo.ok]) {
      for (final onlyAtExpiry in [false, true]) {
        test('UserInfo ${userInfo.name}, '
            '${onlyAtExpiry ? 'at' : 'before'} the expiry', () async {
          await withTwoTabs(
            () => Scenario(
              accessTokenExpired: true,
              storedKeys: true,
              userInfo: userInfo,
              refreshOnlyAtExpiry: onlyAtExpiry,
            ),
            (tabs, a, b) async {
              await a.manager.init();
              await wait(const Duration(seconds: 7));
              await b.manager.init();
              expect(tabs.sent, ['rt']);

              // Until each of them has seen three more.
              await wait(
                tabs.expiresIn * (onlyAtExpiry ? 3 : 1.5) +
                    const Duration(seconds: 5),
              );
              expect(tabs.reused, isEmpty);
              expect(tabs.sent, ['rt', 'rt-2', 'rt-3', 'rt-4']);
              expect(tabs.accessTokens, ['at-5', 'at-5']);
              expect(tabs.nobodyLeft, isTrue);
              expect(await a.storedRefreshToken(), 'rt-5');
              for (final tab in [a, b]) {
                expect(
                  tab.events.whereType<OidcTokenRefreshFailedEvent>(),
                  isEmpty,
                );
              }
              expect(tabs.locks.isIdle, isTrue);
            },
          );
        });
      }
    }
  });

  test(
    'tabs whose access tokens last six seconds share each new one',
    () async {
      await withTwoTabs(
        () => Scenario(accessTokenExpired: true, storedKeys: true),
        expiresIn: const Duration(seconds: 6),
        (tabs, a, b) async {
          await a.manager.init();
          await b.manager.init();
          await wait(const Duration(seconds: 31));
          // One refresh every three seconds, and not one per tab.
          expect(tabs.sent, hasLength(inInclusiveRange(9, 11)));
          expect(tabs.accessTokens.toSet(), {'at-${tabs.sent.length + 1}'});
          expect(tabs.reused, isEmpty);
          expect(tabs.nobodyLeft, isTrue);
        },
      );
    },
  );

  group('a tab that starts while another one refreshes stays signed in', () {
    for (final mode in OidcInitMode.values) {
      for (final userInfo in [UserInfo.off, UserInfo.ok]) {
        test('${mode.name}, UserInfo ${userInfo.name}', () async {
          for (final gap in [0, 25, 100, 200, 250, 400, 600]) {
            await withTwoTabs(
              () => Scenario(
                accessTokenExpired: true,
                storedKeys: true,
                userInfo: userInfo,
              ),
              mode: mode,
              (tabs, a, b) async {
                final first = a.manager.init();
                await wait(Duration(milliseconds: gap));
                await Future.wait([first, b.manager.init()]);
                await wait(const Duration(seconds: 3));
                final reason = 'The second tab opened after $gap ms.';
                expect(tabs.sent, ['rt'], reason: reason);
                expect(tabs.accessTokens, ['at-2', 'at-2'], reason: reason);
                expect(tabs.nobodyLeft, isTrue, reason: reason);
                expect(await a.storedRefreshToken(), 'rt-2', reason: reason);
              },
            );
          }
        });
      }
    }
  });

  test('getAccessToken() in every tab at once sends one refresh', () async {
    await withTwoTabs(
      () => Scenario(storedKeys: true),
      (tabs, a, b) async {
        await Future.wait([a.manager.init(), b.manager.init()]);
        final start = clock.now();
        expect(
          await Future.wait([
            a.manager.getAccessToken(forceRefresh: true),
            b.manager.getAccessToken(forceRefresh: true),
          ]),
          ['at-2', 'at-2'],
        );
        expect(tabs.sent, ['rt']);
        expect(since(start), lessThan(const Duration(seconds: 1)));
      },
    );
  });

  test('refreshToken() in every tab at once sends one refresh', () async {
    await withTwoTabs(
      () => Scenario(storedKeys: true),
      (tabs, a, b) async {
        await Future.wait([a.manager.init(), b.manager.init()]);
        final users = await Future.wait([
          a.manager.refreshToken(),
          b.manager.refreshToken(),
        ]);
        expect(users.map((user) => user?.token.accessToken), ['at-2', 'at-2']);
        expect(tabs.sent, ['rt']);
      },
    );
  });

  group('a tab that hangs while it refreshes', () {
    test('is replaced by one other tab after 30 seconds', () async {
      await inFineTime(() async {
        final tabs = Tabs(() => Scenario(storedKeys: true, httpTimeout: null));
        for (var i = 0; i < 4; i++) {
          await (await tabs.open()).manager.init();
        }
        final held = tabs.holdNextRefresh(answered: false);
        for (final tab in tabs.all) {
          unawaited(
            tab.manager.refreshToken().then((_) {}, onError: (Object _) {}),
          );
        }
        final hung = await held.arrived;
        await wait(const Duration(seconds: 29));
        expect(tabs.sent, isEmpty);
        await wait(const Duration(seconds: 3));
        expect(tabs.sent, ['rt']);
        expect(tabs.locks.takeOvers, 1);
        for (final tab in tabs.all) {
          expect(
            tab.manager.currentUser?.token.accessToken,
            tab == hung ? 'at' : 'at-2',
          );
        }

        // It comes back to life, and finds what the others have saved.
        held.breakOff();
        await wait(const Duration(seconds: 1));
        expect(await hung.manager.getAccessToken(forceRefresh: true), 'at-2');
        expect(tabs.accessTokens.toSet(), {'at-2'});
        expect(tabs.sent, ['rt']);
        expect(tabs.nobodyLeft, isTrue);
        await tabs.close();
      });
    });

    test('is given longer when requests may take longer', () async {
      await withTwoTabs(
        () => Scenario(
          storedKeys: true,
          accessTokenExpired: true,
          httpTimeout: const Duration(minutes: 1),
        ),
        (tabs, a, b) async {
          await a.manager.init();
          expect(
            tabs.locks.names[tabs.locks.refreshName],
            greaterThan(const Duration(minutes: 1)),
          );
        },
      );
    });

    test('sends nothing when another one has refreshed by then', () async {
      var hangs = true;
      await withTwoTabs(
        () => Scenario(
          storedKeys: true,
          hooks: OidcUserManagerHooks(
            token: OidcHook(
              modifyRequest: (request) async {
                if (hangs) {
                  hangs = false;
                  await wait(const Duration(seconds: 40));
                }
                return request;
              },
            ),
          ),
        ),
        (tabs, a, b) async {
          await Future.wait([a.manager.init(), b.manager.init()]);
          final users = await Future.wait([
            a.manager.refreshToken(),
            b.manager.refreshToken(),
          ]);
          expect(tabs.sent, ['rt']);
          expect(users.map((user) => user?.token.accessToken), [
            'at-2',
            'at-2',
          ]);
          expect(tabs.nobodyLeft, isTrue);
        },
      );
    });
  });

  test('without locks, the tab whose refresh came second waits for the '
      'session of the first', () async {
    for (final gap in [0, 50, 150]) {
      await withTwoTabs(
        () => Scenario(storedKeys: true, userInfo: UserInfo.ok),
        (tabs, a, b) async {
          tabs
            ..locks.exist = false
            ..toleratesReuse = true;
          await Future.wait([a.manager.init(), b.manager.init()]);
          // The first answer is slow, the refusal isn't.
          tabs.beforeAnswer = (tab, request) async {
            if (tab == a) await wait(const Duration(seconds: 3));
          };
          final first = a.manager.refreshToken();
          await wait(Duration(milliseconds: gap));
          await Future.wait([
            first,
            b.manager.refreshToken().then<void>((_) {}, onError: (_) {}),
          ]);
          await wait(const Duration(seconds: 2));
          expect(tabs.reused, ['rt']);
          expect(tabs.accessTokens, ['at-2', 'at-2'], reason: '$gap ms');
          expect(tabs.nobodyLeft, isTrue, reason: '$gap ms');
        },
      );
    }
  });

  test('a tab that lost its turn while it hung takes a new one before it sends '
      'anything', () async {
    var hangs = false;
    await withTwoTabs(
      () => Scenario(
        storedKeys: true,
        hooks: OidcUserManagerHooks(
          token: OidcHook(
            modifyRequest: (request) async {
              if (hangs) {
                hangs = false;
                await wait(const Duration(seconds: 33));
              }
              return request;
            },
          ),
        ),
      ),
      (tabs, a, b) async {
        await Future.wait([a.manager.init(), b.manager.init()]);
        hangs = true;
        final first = a.manager.getAccessToken(forceRefresh: true);
        await wait(const Duration(seconds: 1));
        // This one takes over, and is not answered yet when the first wakes up.
        final held = tabs.holdNextRefresh(answered: false);
        final second = b.manager.getAccessToken(forceRefresh: true);
        expect(await held.arrived, same(b));
        await wait(const Duration(seconds: 4));
        held.letGo();
        expect(await Future.wait([first, second]), ['at-2', 'at-2']);
        expect(tabs.locks.takeOvers, 1);
        expect(tabs.sent, ['rt']);
        expect(tabs.nobodyLeft, isTrue);
      },
    );
  });

  test('a sign-in gives the turn back while the refresh hangs', () async {
    await withTwoTabs(() => Scenario(storedKeys: true), (tabs, a, b) async {
      await Future.wait([a.manager.init(), b.manager.init()]);
      final held = tabs.holdNextRefresh(answered: false);
      final refreshed = a.manager.refreshToken();
      await held.arrived;
      a.signInSubject = 'user-1';
      await a.signInAsOther();
      expect(tabs.locks.isIdle, isTrue);
      held.letGo();
      await refreshed;
      expect(await a.storedRefreshToken(), 'rt-pw');
    });
  });

  test('a sign-out gives the turn back while the refresh hangs', () async {
    await withTwoTabs(() => Scenario(storedKeys: true), (tabs, a, b) async {
      await Future.wait([a.manager.init(), b.manager.init()]);
      final held = tabs.holdNextRefresh(answered: false);
      final refreshed = a.manager.refreshToken();
      await held.arrived;
      await a.manager.forgetUser();
      expect(tabs.locks.isIdle, isTrue);

      await b.manager.forgetUser();
      await b.signInAsOther();
      final start = clock.now();
      // The answer is for user-1. All that matters is how soon it comes.
      await b.manager.refreshToken().then((_) {}, onError: (_) {});
      expect(since(start), lessThan(const Duration(seconds: 4)));
      held.letGo();
      expect(await refreshed, isNull);
    });
  });

  group('while a tab refreshes and another one', () {
    for (final revokes in [true, false]) {
      final revoking = 'revokeTokensOnLogout ${revokes ? 'on' : 'off'}';

      test('signs out, nobody stays signed in, $revoking', () async {
        await withTwoTabs(
          () => Scenario(storedKeys: true, revokeTokensOnLogout: revokes),
          (tabs, a, b) async {
            await Future.wait([a.manager.init(), b.manager.init()]);
            final held = tabs.holdNextRefresh(answered: true);
            final refreshed = a.manager.refreshToken();
            await held.arrived;
            await b.manager.logout();
            expect(await b.storedRefreshToken(), isNull);
            held.letGo();
            expect(await refreshed, isNull);
            await wait(const Duration(seconds: 1));
            expect(await a.storedRefreshToken(), isNull);
            expect(tabs.accessTokens, ['nobody', 'nobody']);
            expect(a.revoked, revokes ? ['rt-2', 'at-2'] : ['rt-2']);
            // Nor does it come back with the next refresh.
            await wait(tabs.expiresIn * 3);
            expect(await a.storedRefreshToken(), isNull);
            expect(tabs.sent, ['rt']);
          },
        );
      });

      test('signs in as somebody else, that user stays, $revoking', () async {
        await withTwoTabs(
          () => Scenario(storedKeys: true, revokeTokensOnLogout: revokes),
          (tabs, a, b) async {
            await Future.wait([a.manager.init(), b.manager.init()]);
            final held = tabs.holdNextRefresh(answered: true);
            final refreshed = a.manager.refreshToken();
            await held.arrived;
            tabs.beforeAnswer = null;
            await b.manager.forgetUser();
            await b.signInAsOther();
            expect(await b.storedRefreshToken(), 'rt-pw');
            held.letGo();
            await refreshed;
            await wait(const Duration(seconds: 1));
            expect(await a.storedRefreshToken(), 'rt-pw');
            expect(tabs.accessTokens, ['at-pw', 'at-pw']);
            expect(a.manager.currentUser?.claims.subject, 'user-2');
            expect(a.revoked, contains('rt-2'));
            expect(a.revoked, isNot(contains('rt-pw')));
          },
        );
      });
    }

    test(
      'the user signs out and in again there, nobody waits for that refresh',
      () async {
        await withTwoTabs(
          () => Scenario(storedKeys: true),
          (tabs, a, b) async {
            await Future.wait([a.manager.init(), b.manager.init()]);
            final held = tabs.holdNextRefresh(answered: false);
            final refreshed = a.manager.refreshToken();
            await held.arrived;
            await a.manager.forgetUser();
            a.signInSubject = 'user-1';
            await a.signInAsOther();
            final start = clock.now();
            expect(await a.manager.getAccessToken(forceRefresh: true), 'at-2');
            expect(await b.manager.getAccessToken(forceRefresh: true), 'at-2');
            expect(since(start), lessThan(const Duration(seconds: 2)));
            expect(tabs.sent, ['rt-pw']);
            held.breakOff();
            await refreshed;
            expect(await a.storedRefreshToken(), 'rt-2');
            expect(tabs.accessTokens, ['at-2', 'at-2']);
          },
        );
      },
    );

    test('sends a token of the app, that one does not wait', () async {
      await withTwoTabs(
        () => Scenario(storedKeys: true),
        (tabs, a, b) async {
          await Future.wait([a.manager.init(), b.manager.init()]);
          final held = tabs.holdNextRefresh(answered: false);
          final refreshed = a.manager.refreshToken();
          await held.arrived;
          final start = clock.now();
          await b.manager.refreshToken(overrideRefreshToken: 'rt-own');
          expect(tabs.sent, ['rt-own']);
          expect(since(start), lessThan(const Duration(seconds: 1)));
          held.letGo();
          await refreshed;
        },
      );
    });
  });

  test('the new refresh token is saved before the rest of the answer is '
      'checked', () async {
    final gate = Completer<void>();
    await withTwoTabs(
      () => Scenario(
        accessTokenExpired: true,
        storedKeys: true,
        getIdToken: (token) async {
          if (token.accessToken == 'at-2') await gate.future;
          return token.idToken;
        },
      ),
      (tabs, a, b) async {
        final idToken = await a.storedIdToken();
        final started = a.manager.init();
        await wait(const Duration(seconds: 1));
        expect(tabs.sent, ['rt']);
        expect(a.signedIn, isFalse);
        expect(await a.storedRefreshToken(), 'rt-2');
        expect(await a.storedIdToken(), idToken);

        // The tab is closed now, and the app opened again.
        await a.manager.dispose();
        gate.complete();
        await started;
        await wait(tabs.expiresIn);
        await b.manager.init();
        expect(tabs.sent, ['rt', 'rt-2']);
        expect(b.signedIn, isTrue);
        expect(await b.storedRefreshToken(), 'rt-3');
      },
    );
  });

  test('the names of the locks tell nothing about the app', () async {
    await withTwoTabs(
      () => Scenario(storedKeys: true, accessTokenExpired: true),
      (tabs, a, b) async {
        await Future.wait([a.manager.init(), b.manager.init()]);
        expect(tabs.locks.names.keys, {
          matches(RegExp(r'^oidc\.refresh\.[0-9a-f]{64}$')),
          matches(RegExp(r'^oidc\.store\.[0-9a-f]{64}$')),
        });
      },
    );
  });
}
