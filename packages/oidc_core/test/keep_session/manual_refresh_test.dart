// A manual refresh waits for the cache-first start-up check, and a call made
// from inside that check does not wait for it.

import 'dart:async';

import 'package:oidc_core/oidc_core.dart';
import 'package:test/test.dart';

import 'harness.dart';

/// Starts [h] and returns while its cache-first check is still running.
Future<void> _startChecking(Harness h) async {
  await h.prepare(OidcInitMode.cacheFirst);
  await h.manager.init();
  await Future<void>.delayed(const Duration(seconds: 1));
}

void main() {
  group('refreshToken() during the cache-first check', () {
    for (final offlineAuth in [false, true]) {
      test('waits for it, offline auth $offlineAuth', () async {
        await inFakeTime(() async {
          final h = Harness(
            Scenario(
              keys: Keys.connectionError,
              refresh: Refresh.noIdToken,
              offlineAuth: offlineAuth,
            ),
          )..keysGate = Completer();
          await _startChecking(h);

          var done = false;
          final refreshed = h.manager.refreshToken().whenComplete(
            () => done = true,
          );
          await Future<void>.delayed(const Duration(seconds: 1));
          expect(done, isFalse);
          expect(h.sentRefreshTokens, isEmpty);

          h.keysGate!.complete();
          expect(await refreshed, isNull);
          await h.settle();
          expect(h.signedIn, isFalse);
          expect(h.manager.keptSession, isNotNull);
          expect(await h.storedRefreshToken(), 'rt');
          await h.manager.dispose();
        });
      });
    }

    test('sends the refresh token the check left', () async {
      await inFakeTime(() async {
        final h = Harness(
          Scenario(accessTokenExpired: true, storedKeys: true),
        )..refreshGate = Completer();
        await _startChecking(h);

        final refreshed = h.manager.refreshToken();
        h.refreshGate!.complete();
        await refreshed;
        expect(h.sentRefreshTokens, ['rt', 'rt-2']);
        await h.settle();
        await h.manager.dispose();
      });
    });

    test('returns null after a sign-out during the wait', () async {
      await inFakeTime(() async {
        final h = Harness(
          Scenario(accessTokenExpired: true, storedKeys: true),
        )..refreshGate = Completer();
        await _startChecking(h);

        final refreshed = h.manager.refreshToken(overrideRefreshToken: 'mine');
        await h.manager.forgetUser();
        h.refreshGate!.complete();
        expect(await refreshed, isNull);
        await h.settle();
        expect(h.signedIn, isFalse);
        expect(h.sentRefreshTokens, ['rt']);
        expect(await h.storedRefreshToken(), isNull);
        await h.manager.dispose();
      });
    });

    test('waits with an overrideRefreshToken too', () async {
      await inFakeTime(() async {
        final h = Harness(
          Scenario(accessTokenExpired: true, storedKeys: true),
        )..refreshGate = Completer();
        await _startChecking(h);

        final refreshed = h.manager.refreshToken(overrideRefreshToken: 'mine');
        await Future<void>.delayed(const Duration(seconds: 1));
        expect(h.sentRefreshTokens, ['rt']);
        h.refreshGate!.complete();
        await refreshed;
        expect(h.sentRefreshTokens, ['rt', 'mine']);
        await h.settle();
        await h.manager.dispose();
      });
    });
  });

  test(
    'with httpTimeout set, a request that never answers ends the wait',
    () async {
      await inFakeTime(() async {
        final h = Harness(Scenario(userInfo: UserInfo.hangs));
        await _startChecking(h);

        var done = 0;
        final calls = [
          h.manager.refreshToken(),
          h.manager.getAccessToken(forceRefresh: true),
        ].map((call) => call.whenComplete(() => done++)).toList();
        await Future<void>.delayed(const Duration(seconds: 1));
        expect(done, 0);
        await h.settle();
        await h.settle();
        expect(done, 2);
        await Future.wait(calls).then((_) {}, onError: (_) {});
        await h.manager.dispose();
      });
    },
  );

  test('restoreSession() from a timer armed during the check, run after it, '
      'tries the session again', () async {
    await inFakeTime(() async {
      late Harness h;
      var armed = false;
      OidcUser? restored;
      h = Harness(
        Scenario(
          refresh: Refresh.status503,
          accessTokenExpired: true,
          storedKeys: true,
          hooks: OidcUserManagerHooks(
            token: OidcHook(
              modifyRequest: (request) async {
                if (!armed) {
                  armed = true;
                  Timer(const Duration(seconds: 60), () async {
                    h.scenario.refresh = Refresh.ok;
                    restored = await h.manager.restoreSession();
                  });
                }
                return request;
              },
            ),
          ),
        ),
      );
      await h.prepare(OidcInitMode.cacheFirst);
      await h.manager.init();
      await h.settle();
      expect(h.signedIn, isFalse);
      expect(h.manager.keptSession, isNotNull);

      await h.settle();
      await h.settle();
      expect(restored, isNotNull);
      expect(h.signedIn, isTrue);
      await h.manager.dispose();
    });
  });

  group('a call from inside the check does not wait for it', () {
    final calls = <String, Future<Object?> Function(OidcUserManagerBase m)>{
      'refreshToken()': (m) => m.refreshToken(),
      'getAccessToken()': (m) => m.getAccessToken(forceRefresh: true),
      'signInSilent()': (m) => m.signInSilent(),
      'restoreSession()': (m) => m.restoreSession(),
    };
    for (final MapEntry(key: name, value: call) in calls.entries) {
      test('$name in a token hook', () async {
        await inFakeTime(() async {
          late Harness h;
          var first = true;
          var returned = false;
          h = Harness(
            Scenario(
              accessTokenExpired: true,
              storedKeys: true,
              hooks: OidcUserManagerHooks(
                token: OidcHook(
                  modifyRequest: (request) async {
                    if (first) {
                      first = false;
                      await call(h.manager);
                      returned = true;
                    }
                    return request;
                  },
                ),
              ),
            ),
          );
          await _startChecking(h);
          await h.settle();
          expect(returned, isTrue);
          expect(h.signedIn, isTrue);
          await h.manager.dispose();
        });
      });
    }

    for (final MapEntry(key: name, value: call) in calls.entries) {
      test('$name from a userChanges listener returns', () async {
        await inFakeTime(() async {
          final h = Harness(
            Scenario(accessTokenExpired: true, storedKeys: true),
          );
          await h.prepare(OidcInitMode.cacheFirst);
          Future<Object?>? called;
          h.manager.userChanges().listen((user) {
            if (user != null) called ??= call(h.manager);
          });
          await h.manager.init();
          await h.settle();
          expect(called, isNotNull);
          await called;
          await h.manager.dispose();
        });
      });
    }
  });
}
