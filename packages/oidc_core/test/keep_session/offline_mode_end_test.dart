// Offline mode is on only while a user is signed in and a retry is scheduled.
// So it ends with the user, and one that a failed UserInfo request began ends
// without the app's help.

import 'dart:async';

import 'package:oidc_core/oidc_core.dart';
import 'package:test/test.dart';

import 'harness.dart';
import 'tabs.dart';

const _second = Duration(seconds: 1);
Future<void> _wait(Duration duration) => Future<void>.delayed(duration);

Iterable<OidcOfflineModeEnteredEvent> _entered(Harness h) =>
    h.events.whereType<OidcOfflineModeEnteredEvent>();
Iterable<OidcOfflineModeExitedEvent> _exited(Harness h) =>
    h.events.whereType<OidcOfflineModeExitedEvent>();

/// Prepares a manager without a stored session.
Future<void> _prepareSignedOut(Harness h) async {
  h.signInSubject = 'user-1';
  await h.prepare(OidcInitMode.blockingValidate);
  await _removeSession(h);
  await h.manager.init();
}

/// Deletes the stored session, as a sign-out in another tab does.
Future<void> _removeSession(Harness h) => h.store.removeMany(
  OidcStoreNamespace.secureTokens,
  keys: {OidcConstants_Store.currentToken},
  managerId: h.manager.id,
);

/// Starts with a valid session, and fails a refresh so that offline mode begins.
Future<void> _offline(
  Future<void> Function(Harness h) check, {
  Scenario? scenario,
}) => inFakeTime(seconds: 4000, () async {
  final h = Harness(scenario ?? Scenario(storedKeys: true, offlineAuth: true));
  await h.start(OidcInitMode.blockingValidate);
  h
    ..events.clear()
    ..signInSubject = 'user-1'
    ..scenario.refresh = Refresh.status503;
  await h.manager.refreshToken();
  await _wait(_second);
  expect(h.manager.isInOfflineMode, isTrue);
  expect(_entered(h), hasLength(1));
  await check(h);
  await h.manager.dispose();
});

/// Offline mode never began, and the app heard that the user information may be
/// out of date.
void _expectOnlyTheWarning(Harness h) {
  expect(h.manager.isInOfflineMode, isFalse);
  expect(_entered(h), isEmpty);
  expect(
    h.events.whereType<OidcOfflineAuthWarningEvent>().single.warningType,
    OfflineAuthWarningType.staleUserInfo,
  );
}

/// Offline mode is over and doesn't come back, and nothing is sent any more.
Future<void> _expectOver(Harness h, {required bool networkRestored}) async {
  expect(h.manager.isInOfflineMode, isFalse);
  final sent = h.sentRefreshTokens.length;
  await _wait(const Duration(minutes: 30));
  expect(h.manager.isInOfflineMode, isFalse);
  expect(h.sentRefreshTokens, hasLength(sent));
  final exit = _exited(h).single;
  expect(exit.networkRestored, networkRestored);
  expect(exit.newToken, isNull);
}

void main() {
  group('with nobody signed in any more, and nothing known about the '
      'provider:', () {
    for (final (name, end) in <(String, Future<void> Function(Harness h))>[
      ('forgetUser()', (h) => h.manager.forgetUser()),
      (
        'logout()',
        (h) => h.manager.logout(
          postLogoutRedirectUriOverride: Uri.parse('app://out'),
        ),
      ),
      (
        'a sign-out that the app publishes itself',
        (h) async {
          h.manager.dropUser();
          await _wait(_second);
        },
      ),
    ]) {
      test(name, () async {
        await _offline((h) async {
          await end(h);
          expect(h.signedIn, isFalse);
          await _expectOver(h, networkRestored: false);
        });
      });

      test('$name while a retry is running', () async {
        await _offline((h) async {
          h.refreshGate = Completer<void>();
          await _wait(_second * 31);
          expect(h.sentRefreshTokens, hasLength(2));
          await end(h);
          h.refreshGate!.complete();
          await _wait(_second);
          await _expectOver(h, networkRestored: false);
        });
      });
    }

    test('a sign-out in another tab', () async {
      await _offline((h) async {
        h.manager.web = true;
        await _removeSession(h);
        await _wait(_second * 31);
        expect(h.signedIn, isFalse);
        await _expectOver(h, networkRestored: false);
      });
    });

    test('it is over by the time that userChanges() reports it, also to an app '
        'that listens since before init()', () async {
      await inFakeTime(seconds: 4000, () async {
        final h = Harness(Scenario(storedKeys: true, offlineAuth: true));
        await h.prepare(OidcInitMode.blockingValidate);
        final seen = <(bool, bool)>[];
        h.manager.userChanges().listen(
          (user) => seen.add((user != null, h.manager.isInOfflineMode)),
        );
        await h.manager.init();
        h.scenario.refresh = Refresh.status503;
        await h.manager.refreshToken();
        expect(h.manager.isInOfflineMode, isTrue);
        seen.clear();
        await h.manager.forgetUser();
        expect(h.manager.isInOfflineMode, isFalse);
        await _wait(_second);
        expect(seen, [(false, false)]);
        await h.manager.dispose();
      });
    });

    test('restoreSession() that signs nobody in after all', () async {
      await inFakeTime(seconds: 4000, () async {
        final h = Harness(
          Scenario(
            storedKeys: true,
            offlineAuth: true,
            accessTokenExpired: true,
            refresh: Refresh.status503,
          ),
        );
        await h.prepare(OidcInitMode.blockingValidate);
        for (final start in [h.manager.init, h.manager.restoreSession]) {
          h.events.clear();
          h.manager.inOverride = () => throw StateError('no space left');
          await start();
          expect(h.signedIn, isFalse);
          await _wait(_second);
          expect(_entered(h), hasLength(1));
          await _expectOver(h, networkRestored: false);
        }
        await h.manager.dispose();
      });
    });

    for (final mode in OidcInitMode.values) {
      test('a start that signs nobody in after all, ${mode.name}', () async {
        await inFakeTime(seconds: 4000, () async {
          final h = Harness(
            Scenario(
              storedKeys: true,
              offlineAuth: true,
              accessTokenExpired: true,
              refresh: Refresh.status503,
            ),
          );
          await h.prepare(mode);
          h.manager.inOverride = () => throw StateError('no space left');
          await h.manager.init();
          await h.settle();
          expect(h.signedIn, isFalse);
          expect(await h.sessionKept, isTrue);
          expect(_entered(h), hasLength(1));
          await _expectOver(h, networkRestored: false);
          await h.manager.dispose();
        });
      });
    }
  });

  test('a session that invalid_grant ends: the provider was reached', () async {
    await _offline((h) async {
      h.scenario.refresh = Refresh.invalidGrant;
      await _wait(_second * 31);
      expect(h.signedIn, isFalse);
      await _expectOver(h, networkRestored: true);
    });
  });

  group('somebody else signs in,', () {
    test('with new tokens from the provider', () async {
      await _offline((h) async {
        await h.signInAsOther();
        expect(h.manager.isInOfflineMode, isFalse);
        await _wait(_second);
        expect(_exited(h).single.networkRestored, isTrue);
        expect(_exited(h).single.newToken, same(h.manager.currentUser?.token));
      });
    });

    test('and UserInfo is down: it starts again for them, and ends', () async {
      await _offline(
        scenario: Scenario(
          storedKeys: true,
          offlineAuth: true,
          userInfo: UserInfo.ok,
        ),
        (h) async {
          h.scenario.userInfo = UserInfo.connectionError;
          await h.signInAsOther();
          await _wait(_second);
          expect(_exited(h), hasLength(1));
          expect(_entered(h).map((e) => e.reason), [
            OfflineModeReason.tokenRefreshFailed,
            OfflineModeReason.userInfoUnavailable,
          ]);
          expect(
            _entered(h).last.currentToken,
            same(h.manager.currentUser?.token),
          );
          expect(h.manager.isInOfflineMode, isTrue);
          h.scenario
            ..userInfo = UserInfo.ok
            ..refresh = Refresh.ok;
          await _wait(_second * 31);
          expect(h.manager.isInOfflineMode, isFalse);
          expect(h.sentRefreshTokens, ['rt', 'rt-pw']);
        },
      );
    });

    test('while a start is going offline', () async {
      await inFakeTime(seconds: 4000, () async {
        final h = Harness(
          Scenario(
            storedKeys: true,
            offlineAuth: true,
            accessTokenExpired: true,
            refresh: Refresh.status503,
          ),
        );
        await h.prepare(OidcInitMode.cacheFirst);
        h
          ..signInSubject = 'user-1'
          ..refreshGate = Completer<void>();
        await h.manager.init();
        await _wait(_second);
        expect(h.sentRefreshTokens, ['rt']);
        await h.signInAsOther();
        final user = h.manager.currentUser;
        h.refreshGate!.complete();
        await _wait(_second * 2);
        expect(h.manager.currentUser, same(user));
        expect(h.manager.isInOfflineMode, isFalse);
        expect(_entered(h), isEmpty);
        await h.manager.dispose();
      });
    });
  });

  group('UserInfo is down', () {
    for (final (userInfo, reason) in [
      (UserInfo.connectionError, OfflineModeReason.userInfoUnavailable),
      (UserInfo.hangs, OfflineModeReason.userInfoUnavailable),
      (UserInfo.status503, OfflineModeReason.serverUnavailable),
    ]) {
      for (final mode in OidcInitMode.values) {
        test(
          'at start-up, ${userInfo.name}, ${mode.name}: the retry refreshes, '
          'which asks for it again',
          () async {
            await inFakeTime(seconds: 4000, () async {
              final h = Harness(
                Scenario(
                  storedKeys: true,
                  offlineAuth: true,
                  userInfo: userInfo,
                ),
              );
              await h.prepare(mode);
              await h.manager.init();
              await _wait(_second * 10);
              expect(h.signedIn, isTrue);
              expect(h.manager.isInOfflineMode, isTrue);
              expect(_entered(h).single.reason, reason);
              expect(
                h.events.whereType<OidcOfflineAuthWarningEvent>().map(
                  (e) => e.warningType,
                ),
                [OfflineAuthWarningType.staleUserInfo],
              );
              expect(h.sentRefreshTokens, isEmpty);

              h.scenario.userInfo = UserInfo.ok;
              await _wait(_second * 30);
              expect(h.sentRefreshTokens, ['rt']);
              expect(h.manager.isInOfflineMode, isFalse);
              expect(_exited(h).single.networkRestored, isTrue);
              expect(h.manager.currentUser?.userInfo, {'sub': 'user-1'});
              await _wait(const Duration(minutes: 30));
              expect(h.sentRefreshTokens, ['rt']);
              await h.manager.dispose();
            });
          },
        );
      }

      test('at a sign-in, ${userInfo.name}', () async {
        await inFakeTime(seconds: 4000, () async {
          final h = Harness(
            Scenario(storedKeys: true, offlineAuth: true, userInfo: userInfo),
          );
          await _prepareSignedOut(h);
          await h.signInAsOther();
          expect(h.manager.isInOfflineMode, isTrue);
          h.scenario.userInfo = UserInfo.ok;
          await _wait(_second * 31);
          expect(h.sentRefreshTokens, ['rt-pw']);
          expect(h.manager.isInOfflineMode, isFalse);
          await h.manager.dispose();
        });
      });
    }

    test('and the token endpoint too: the retries go on', () async {
      await inFakeTime(seconds: 4000, () async {
        final h = Harness(
          Scenario(
            storedKeys: true,
            offlineAuth: true,
            userInfo: UserInfo.connectionError,
            refresh: Refresh.connectionError,
          ),
        );
        await h.start(OidcInitMode.blockingValidate);
        await _wait(const Duration(minutes: 4));
        expect(h.sentRefreshTokens.length, greaterThan(2));
        expect(h.manager.isInOfflineMode, isTrue);
        h.scenario
          ..refresh = Refresh.ok
          ..userInfo = UserInfo.ok;
        await _wait(const Duration(minutes: 5));
        expect(h.manager.isInOfflineMode, isFalse);
        expect(_entered(h), hasLength(1));
        expect(_exited(h), hasLength(1));
        await h.manager.dispose();
      });
    });

    test('for longer than the token endpoint: one refresh, and offline mode '
        'does not start again', () async {
      await inFakeTime(seconds: 4000, () async {
        final h = Harness(
          Scenario(
            storedKeys: true,
            offlineAuth: true,
            userInfo: UserInfo.connectionError,
          ),
        );
        await h.start(OidcInitMode.blockingValidate);
        await _wait(const Duration(minutes: 30));
        expect(h.sentRefreshTokens, ['rt']);
        expect(h.manager.isInOfflineMode, isFalse);
        expect(_entered(h), hasLength(1));
        expect(_exited(h), hasLength(1));
        await h.manager.dispose();
      });
    });

    for (final userInfo in [UserInfo.connectionError, UserInfo.status503]) {
      for (final mode in OidcInitMode.values) {
        test('without a refresh token nothing could end offline mode, so only '
            'the warning comes, ${userInfo.name}, ${mode.name}', () async {
          await inFakeTime(seconds: 4000, () async {
            final h = Harness(
              Scenario(
                storedKeys: true,
                offlineAuth: true,
                refreshToken: null,
                userInfo: userInfo,
              ),
            );
            await h.start(mode);
            expect(h.signedIn, isTrue);
            _expectOnlyTheWarning(h);
            await h.manager.dispose();
          });
        });
      }

      test('after a refresh in a running app: only the warning comes, '
          '${userInfo.name}', () async {
        await inFakeTime(seconds: 4000, () async {
          final h = Harness(
            Scenario(
              storedKeys: true,
              offlineAuth: true,
              userInfo: UserInfo.ok,
            ),
          );
          await h.start(OidcInitMode.blockingValidate);
          h.scenario.userInfo = userInfo;
          await h.manager.refreshToken();
          await _wait(const Duration(minutes: 10));
          expect(h.manager.currentUser?.token.accessToken, 'at-2');
          expect(h.sentRefreshTokens, ['rt']);
          _expectOnlyTheWarning(h);
          await h.manager.dispose();
        });
      });
    }

    test("at start-up, and the retry is due before the app's own part of it "
        'has ended', () async {
      await inFakeTime(seconds: 4000, () async {
        final h = Harness(
          Scenario(
            storedKeys: true,
            offlineAuth: true,
            userInfo: UserInfo.connectionError,
          ),
        );
        await h.prepare(OidcInitMode.blockingValidate);
        h.manager.afterLoad = () => _wait(_second * 40);
        await h.manager.init();
        expect(h.manager.isInOfflineMode, isTrue);
        expect(h.sentRefreshTokens, isEmpty);
        h.scenario.userInfo = UserInfo.ok;
        await _wait(_second);
        expect(h.sentRefreshTokens, ['rt']);
        expect(h.manager.isInOfflineMode, isFalse);
        await h.manager.dispose();
      });
    });

    group(
      'and offlineRefreshRetryDelay throws: the default delay is used,',
      () {
        Scenario scenario() => Scenario(
          storedKeys: true,
          offlineAuth: true,
          userInfo: UserInfo.connectionError,
          retryDelay: (_) => throw StateError('no delay'),
        );

        Future<void> expectRetry(Harness h, String refreshToken) async {
          expect(h.signedIn, isTrue);
          expect(h.manager.isInOfflineMode, isTrue);
          h.scenario.userInfo = UserInfo.ok;
          await _wait(_second * 31);
          expect(h.sentRefreshTokens, [refreshToken]);
          expect(h.manager.isInOfflineMode, isFalse);
          await h.manager.dispose();
        }

        test('at a sign-in', () async {
          await inFakeTime(seconds: 4000, () async {
            final h = Harness(scenario());
            await _prepareSignedOut(h);
            await h.signInAsOther();
            await expectRetry(h, 'rt-pw');
          });
        });

        for (final mode in OidcInitMode.values) {
          test('at start-up, ${mode.name}', () async {
            await inFakeTime(seconds: 4000, () async {
              final h = Harness(scenario());
              await h.prepare(mode);
              await h.manager.init();
              await _wait(_second * 10);
              await expectRetry(h, 'rt');
            });
          });
        }
      },
    );

    test('and the sign-in cannot be saved: nobody is offline', () async {
      await inFakeTime(seconds: 4000, () async {
        final h = Harness(
          Scenario(
            storedKeys: true,
            offlineAuth: true,
            userInfo: UserInfo.connectionError,
          ),
        );
        await _prepareSignedOut(h);
        h.manager.inOverride = () => throw StateError('no space left');
        await expectLater(h.signInAsOther(), throwsA(anything));
        await _wait(_second);
        expect(h.signedIn, isFalse);
        expect(h.manager.isInOfflineMode, isFalse);
        expect(_entered(h), isEmpty);
        await h.manager.dispose();
      });
    });
  });

  test('an app that saves the current user again stays offline until the '
      'retry', () async {
    await _offline((h) async {
      await h.manager.saveCurrentUserAgain();
      expect(h.manager.isInOfflineMode, isTrue);
      expect(_exited(h), isEmpty);
      h.scenario.refresh = Refresh.ok;
      await _wait(_second * 31);
      expect(h.sentRefreshTokens, ['rt', 'rt']);
      expect(_exited(h).single.networkRestored, isTrue);
    });
  });

  for (final hasRefreshToken in [true, false]) {
    test('an app that loads the stored session itself, which cannot be saved: '
        'the user stays, with a refresh token $hasRefreshToken', () async {
      await inFakeTime(seconds: 4000, () async {
        final h = Harness(
          Scenario(
            storedKeys: true,
            offlineAuth: true,
            refreshToken: hasRefreshToken ? 'rt' : null,
          ),
        );
        await h.start(OidcInitMode.blockingValidate);
        final user = h.manager.currentUser;
        await h.saveInAnotherTab(accessTokenExpired: true);
        h.scenario.refresh = Refresh.status503;
        h.manager.inOverride = () => throw StateError('no space left');
        await h.manager.loadCachedTokens(forceRebuild: true);
        await _wait(_second);
        expect(h.manager.currentUser, same(user));
        expect(_entered(h), hasLength(1));
        // Only a retry ends it later.
        expect(h.manager.isInOfflineMode, hasRefreshToken);
        h.scenario.refresh = Refresh.ok;
        await _wait(_second * 31);
        expect(h.manager.isInOfflineMode, isFalse);
        expect(_exited(h).single.networkRestored, hasRefreshToken);
        await h.manager.dispose();
      });
    });
  }

  group('a session that another tab has renewed', () {
    /// This tab is offline when another one renews the session.
    Future<void> takeOver(
      UserInfo userInfo,
      Future<void> Function(Harness h) check,
    ) => _offline(
      scenario: Scenario(
        storedKeys: true,
        offlineAuth: true,
        userInfo: UserInfo.ok,
      ),
      (h) async {
        h.manager
          ..web = true
          ..locks = FakeLocks();
        h.scenario.userInfo = userInfo;
        await h.saveInAnotherTab();
        await _wait(_second * 31);
        expect(h.manager.currentUser?.token.accessToken, 'at-tab');
        expect(h.sentRefreshTokens, ['rt']);
        await check(h);
      },
    );

    test('ends offline mode, also when UserInfo works', () async {
      await takeOver(UserInfo.ok, (h) async {
        expect(h.manager.isInOfflineMode, isFalse);
        expect(_exited(h).single.newToken, same(h.manager.currentUser?.token));
      });
    });

    for (final accepted in [false, true]) {
      test('ends the offline mode of a start under way, accepted by the app '
          '$accepted', () async {
        await inFakeTime(seconds: 4000, () async {
          final h = Harness(
            Scenario(
              storedKeys: true,
              offlineAuth: true,
              accessTokenExpired: true,
              userInfo: UserInfo.hangs,
              refresh: Refresh.status503,
              isLoadedTokenAcceptable: (user, errors) =>
                  accepted && user.token.accessToken == 'at-tab' ? true : null,
            ),
          );
          await h.prepare(OidcInitMode.blockingValidate);
          h.manager
            ..web = true
            ..locks = FakeLocks();
          final started = h.manager.init();
          await _wait(_second * 2);
          expect(h.manager.isInOfflineMode, isTrue);
          h.scenario.userInfo = UserInfo.ok;
          await h.saveInAnotherTab();
          await started;
          await _wait(_second);
          expect(h.manager.currentUser?.token.accessToken, 'at-tab');
          expect(h.manager.isInOfflineMode, isFalse);
          expect(_exited(h).single.networkRestored, isTrue);
          await h.manager.dispose();
        });
      });
    }

    test('does not when UserInfo is down, and the retry does', () async {
      await takeOver(UserInfo.connectionError, (h) async {
        expect(h.manager.isInOfflineMode, isTrue);
        expect(_exited(h), isEmpty);
        h.scenario
          ..refresh = Refresh.ok
          ..userInfo = UserInfo.ok;
        await _wait(_second * 61);
        expect(h.sentRefreshTokens, ['rt', 'rt-tab']);
        expect(h.manager.isInOfflineMode, isFalse);
      });
    });
  });
}
