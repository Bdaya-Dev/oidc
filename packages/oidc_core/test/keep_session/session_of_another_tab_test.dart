// What becomes of the user when another tab has saved a session that nothing
// tells the owner of, or that the app refuses.

import 'dart:async';

import 'package:clock/clock.dart';
import 'package:oidc_core/oidc_core.dart';
import 'package:test/test.dart';

import 'harness.dart';
import 'tabs.dart';

/// Starts a tab with a provider that sends no ID tokens. The app makes its own
/// from the access token: the one of the other tab is of [other].
Future<Harness> _startWithoutIdTokens({
  String other = 'user-9',
  bool offlineAuth = false,
}) async {
  late final Harness h;
  h = Harness(
    Scenario(
      offlineAuth: offlineAuth,
      storesIdToken: false,
      refresh: Refresh.noIdToken,
      getIdToken: (token) async => h.idToken(
        signingKey,
        claims: {'sub': token.accessToken == 'at-tab' ? other : 'user-1'},
      ),
    ),
  )..rotating = true;
  await h.start(OidcInitMode.blockingValidate);
  expect(h.signedIn, isTrue);
  h.manager.web = true;
  return h;
}

void main() {
  group('the same person signs in again in another tab during a refresh:', () {
    for (final MapEntry(key: name, value: refresh)
        in <String, Future<String?> Function(TestManager m)>{
          'refreshToken()': (m) async =>
              (await m.refreshToken())?.token.accessToken,
          'getAccessToken()': (m) => m.getAccessToken(forceRefresh: true),
          'signInSilent()': (m) async =>
              (await m.signInSilent())?.token.accessToken,
        }.entries) {
      test('$name returns the new session', () async {
        await inFakeTime(() async {
          final h = Harness(Scenario(storedKeys: true));
          await h.start(OidcInitMode.blockingValidate);
          h.onRequest = (request) async {
            if (request.url.path == '/token') {
              h.onRequest = null;
              await h.saveInAnotherTab();
            }
          };
          expect(await refresh(h.manager), 'at-tab');
          expect(h.manager.currentUser?.token.accessToken, 'at-tab');
          expect(h.manager.currentUser?.token.refreshToken, 'rt-tab');
          expect(await h.storedRefreshToken(), 'rt-tab');
          expect(h.sentRefreshTokens, ['rt']);
          expect(h.revoked, isEmpty);
          await h.manager.dispose();
        });
      });
    }
  });

  group('without ID tokens of the provider', () {
    test("a call never gets somebody else's token", () async {
      await inFakeTime(seconds: 900, () async {
        final h = await _startWithoutIdTokens();
        await h.saveInAnotherTab(subject: null);
        expect(await h.manager.getAccessToken(forceRefresh: true), isNull);
        expect(h.manager.currentUser?.uid, 'user-9');
        await h.manager.dispose();
      });
    });

    test('nothing is revoked when a session is saved during a refresh: it may '
        "be the same person's", () async {
      await inFakeTime(seconds: 900, () async {
        final h = await _startWithoutIdTokens();
        h.onRequest = (request) async {
          if (request.url.path != '/token') return;
          h.onRequest = null;
          await h.saveInAnotherTab(subject: null);
        };
        await h.manager.getAccessToken(forceRefresh: true);
        await h.settle();
        expect(h.sentRefreshTokens, ['rt']);
        expect(await h.storedRefreshToken(), 'rt-tab');
        expect(h.revoked, isEmpty);
        await h.manager.dispose();
      });
    });

    test('the user is signed out when the newer session can not be used now, '
        'and restoreSession() helps', () async {
      await inFakeTime(seconds: 9000, () async {
        final h = await _startWithoutIdTokens(other: 'user-1');
        final user = h.manager.currentUser;
        h.onRequest = (request) async {
          if (request.url.path != '/token') return;
          h
            ..onRequest = ((_) async =>
                h.scenario.refresh = Refresh.connectionError)
            ..spend('rt');
          await h.saveInAnotherTab(subject: null, accessTokenExpired: true);
        };
        await expectLater(
          h.manager.getAccessToken(forceRefresh: true),
          throwsA(isA<OidcException>()),
        );
        await h.settle();
        expect(h.sentRefreshTokens, ['rt', 'rt-tab']);
        expect(h.signedIn, isFalse);
        // It may be somebody else's.
        expect(user?.token.refreshToken, 'rt');
        expect(await h.storedRefreshToken(), 'rt-tab');
        expect(h.manager.keptSession?.retryMayHelp, isTrue);

        h.onRequest = null;
        h.scenario.refresh = Refresh.noIdToken;
        await Future<void>.delayed(const Duration(hours: 1));
        expect(h.signedIn, isFalse);
        expect(await h.manager.restoreSession(), isNotNull);
        await h.manager.dispose();
      });
    });

    test('with offline auth the user goes on with the newer session', () async {
      await inFakeTime(seconds: 9000, () async {
        final h = await _startWithoutIdTokens(
          other: 'user-1',
          offlineAuth: true,
        );
        h.onRequest = (request) async {
          if (request.url.path != '/token') return;
          h
            ..onRequest = ((_) async =>
                h.scenario.refresh = Refresh.connectionError)
            ..spend('rt');
          await h.saveInAnotherTab(subject: null, accessTokenExpired: true);
        };
        await h.manager
            .getAccessToken(forceRefresh: true)
            .then((_) {}, onError: (_) {});
        await h.settle();
        expect(h.manager.currentUser?.token.refreshToken, 'rt-tab');
        expect(await h.storedRefreshToken(), 'rt-tab');
        await h.manager.dispose();
      });
    });
  });

  test('without Web Locks, the wait for another tab ends although the clock is '
      'set back', () async {
    await inFakeTime(() async {
      final h = Harness(Scenario(storedKeys: true));
      await h.start(OidcInitMode.blockingValidate);
      h.manager
        ..web = true
        ..locks = (FakeLocks()..exist = false);
      h.scenario.refresh = Refresh.invalidGrant;

      final usual = clock;
      var setBack = Duration.zero;
      await withClock(Clock(() => usual.now().subtract(setBack)), () async {
        final token = expectLater(
          h.manager.getAccessToken(forceRefresh: true),
          throwsA(isA<OidcInteractionRequiredException>()),
        );
        await wait(const Duration(seconds: 2));
        setBack = const Duration(hours: 1);
        expect(h.signedIn, isTrue);
        await token;
      });
      expect(h.signedIn, isFalse);
      await h.manager.dispose();
    });
  });

  test('the user stays when the newer session can not be read for a '
      'moment', () async {
    await inFakeTime(() async {
      final store = SlowStore();
      final h = Harness(Scenario(storedKeys: true), store: store)
        ..rotating = true;
      await h.start(OidcInitMode.blockingValidate);
      h.manager.web = true;
      h.spend('rt');
      await h.saveInAnotherTab();
      h.users.clear();
      var reads = 0;
      store.afterRead = () async {
        // Found with the first, and loaded with the second.
        if (++reads == 2) throw StateError('unreadable');
      };
      expect(await h.manager.getAccessToken(forceRefresh: true), 'at-2');
      expect(reads, greaterThan(2));
      expect(h.users, isNot(contains(isNull)));
      expect(h.sentRefreshTokens, ['rt-tab']);
      await h.manager.dispose();
    });
  });

  for (final offlineAuth in [false, true]) {
    for (final refused in [false, true]) {
      test('the user is signed out when the app refuses the newer session, '
          '${refused ? 'after' : 'before'} the refresh is sent, offline auth '
          '$offlineAuth', () async {
        await inFakeTime(seconds: 9000, () async {
          var refuses = false;
          final h = Harness(
            Scenario(
              storedKeys: true,
              offlineAuth: offlineAuth,
              isLoadedTokenAcceptable: (_, _) => refuses ? false : null,
            ),
          )..rotating = true;
          await h.start(OidcInitMode.blockingValidate);
          h.manager.web = true;

          Future<void> renewElsewhere() async {
            refuses = true;
            h.spend('rt');
            await h.saveInAnotherTab();
          }

          if (refused) {
            h.onRequest = (request) async {
              if (request.url.path != '/token') return;
              h.onRequest = null;
              await renewElsewhere();
            };
          } else {
            await renewElsewhere();
          }
          await h.manager
              .getAccessToken(forceRefresh: true)
              .then((token) => expect(token, isNull), onError: (_) {});
          await Future<void>.delayed(const Duration(hours: 2));

          expect(h.signedIn, isFalse);
          // The refresh token of the session that the app refused isn't sent.
          expect(h.sentRefreshTokens, refused ? ['rt'] : isEmpty);
          expect(await h.storedRefreshToken(), offlineAuth ? 'rt-tab' : null);
          expect(
            h.manager.keptSession?.reason,
            offlineAuth ? OidcStoredSessionKeptReason.sessionRejected : null,
          );
          await h.manager.dispose();
        });
      });
    }
  }
}
