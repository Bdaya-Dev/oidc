// Whoever signs in next doesn't wait for work of the session before, such as a
// refresh or the revocation of its tokens. Neither may ever be answered: there
// is no httpTimeout by default.

import 'dart:async';

import 'package:clock/clock.dart';
import 'package:oidc_core/oidc_core.dart';
import 'package:test/test.dart';

import 'harness.dart';

void main() {
  Scenario scenario({
    bool accessTokenExpired = false,
    bool refreshOnlyAtExpiry = false,
    Refresh refresh = Refresh.ok,
  }) => Scenario(
    storedKeys: true,
    accessTokenExpired: accessTokenExpired,
    refreshOnlyAtExpiry: refreshOnlyAtExpiry,
    refresh: refresh,
    httpTimeout: null,
  );

  /// The next session is the same person's, whose tokens are the easiest to mix
  /// up.
  Harness harness(Scenario scenario) =>
      Harness(scenario)..signInSubject = 'user-1';

  /// Expects [call] to answer without waiting for anything. Returns the answer.
  Future<T> atOnce<T>(Future<T> call) async {
    final watch = clock.stopwatch()..start();
    final answer = await call.timeout(const Duration(seconds: 60));
    expect(watch.elapsed, lessThan(const Duration(seconds: 1)));
    return answer;
  }

  /// What the next user, who has just signed in, can call.
  final calls = <String, Future<Object?> Function(OidcUserManagerBase m)>{
    'getAccessToken(forceRefresh: true)': (m) =>
        m.getAccessToken(forceRefresh: true),
    'refreshToken()': (m) => m.refreshToken(),
    'signInSilent()': (m) => m.signInSilent(),
  };

  /// How the session before ends.
  final ends = <String, Future<void> Function(Harness h)>{
    'a sign-out and a sign-in': (h) async {
      await h.manager.forgetUser();
      await h.signInAsOther();
    },
    'a sign-in alone': (h) => h.signInAsOther(),
  };

  for (final MapEntry(key: name, value: call) in calls.entries) {
    for (final MapEntry(key: ending, value: end) in ends.entries) {
      test('$name after $ending: a refresh from before is still out', () async {
        await inFakeTime(() async {
          final h = harness(scenario());
          await h.start(OidcInitMode.blockingValidate);
          h.refreshGate = Completer();
          final old = h.manager.getAccessToken(forceRefresh: true);
          await Future<void>.delayed(const Duration(seconds: 1));
          await end(h);
          final gate = h.refreshGate!;
          h.refreshGate = null;

          await atOnce(call(h.manager));
          expect(h.sentRefreshTokens, ['rt', 'rt-pw']);
          expect(h.manager.currentUser?.token.accessToken, 'at-2');

          // The one from before ends late, and changes nothing.
          h.nextRefreshToken = 'rt-late';
          final user = h.manager.currentUser;
          gate.complete();
          await old;
          await h.settle();
          expect(h.manager.currentUser, same(user));
          expect(await h.storedRefreshToken(), 'rt-2');
          await h.manager.dispose();
        });
      });

      for (final rotates in [true, false]) {
        test('$name after $ending: the revocation is never answered, '
            'new refresh token $rotates', () async {
          await inFakeTime(() async {
            final h = harness(scenario());
            if (!rotates) h.nextRefreshToken = 'rt';
            await h.start(OidcInitMode.blockingValidate);
            h
              ..refreshGate = Completer()
              ..revocationGate = Completer();
            final old = h.manager.getAccessToken(forceRefresh: true);
            await Future<void>.delayed(const Duration(seconds: 1));
            await end(h);
            h.refreshGate!.complete();

            // The call from before ends too.
            await atOnce(old);
            await atOnce(call(h.manager));
            expect(h.sentRefreshTokens, ['rt', 'rt-pw']);
            if (rotates) expect(h.revoked, ['rt-2']);
            await h.manager.dispose();
          });
        });
      }
    }

    test('$name after a sign-in during the start-up check', () async {
      await inFakeTime(() async {
        final h = harness(scenario(accessTokenExpired: true));
        await h.prepare(OidcInitMode.cacheFirst);
        h.refreshGate = Completer();
        await h.manager.init();
        await Future<void>.delayed(const Duration(seconds: 1));
        expect(h.sentRefreshTokens, ['rt']);
        await h.manager.forgetUser();
        await h.signInAsOther();
        h.refreshGate = null;

        await atOnce(call(h.manager));
        expect(h.sentRefreshTokens, ['rt', 'rt-pw']);
        expect(
          await atOnce(h.manager.restoreSession()),
          h.manager.currentUser,
        );
        await h.manager.dispose();
      });
    });
  }

  test('calls of the next user still share one refresh when the one from '
      'before ends', () async {
    await inFakeTime(() async {
      final h = harness(scenario());
      await h.start(OidcInitMode.blockingValidate);
      final before = h.refreshGate = Completer();
      final old = h.manager.getAccessToken(forceRefresh: true);
      await Future<void>.delayed(const Duration(seconds: 1));
      await h.signInAsOther();
      final next = h.refreshGate = Completer();
      final first = h.manager.getAccessToken(forceRefresh: true);
      await Future<void>.delayed(const Duration(seconds: 1));
      before.complete();
      await old;
      final second = h.manager.getAccessToken(forceRefresh: true);
      await Future<void>.delayed(const Duration(seconds: 1));
      next.complete();

      expect(await first, 'at-2');
      expect(await second, 'at-2');
      expect(h.sentRefreshTokens, ['rt', 'rt-pw']);
      await h.manager.dispose();
    });
  });

  test('after a sign-out nobody waits for the start-up check', () async {
    await inFakeTime(() async {
      final h = harness(scenario(accessTokenExpired: true));
      await h.prepare(OidcInitMode.cacheFirst);
      h.refreshGate = Completer();
      await h.manager.init();
      await Future<void>.delayed(const Duration(seconds: 1));
      await h.manager.forgetUser();

      expect(await atOnce(h.manager.getAccessToken()), isNull);
      expect(await atOnce(h.manager.refreshToken()), isNull);
      expect(await atOnce(h.manager.restoreSession()), isNull);
      expect(h.sentRefreshTokens, ['rt']);
      await h.manager.dispose();
    });
  });

  for (final refreshOnlyAtExpiry in [false, true]) {
    for (final mode in OidcInitMode.values) {
      test('the next session is refreshed by itself while a refresh from '
          'before is still out, ${mode.name}, at expiry '
          '$refreshOnlyAtExpiry', () async {
        await inFakeTime(seconds: 5000, () async {
          final h = harness(
            scenario(
              accessTokenExpired: mode == OidcInitMode.cacheFirst,
              refreshOnlyAtExpiry: refreshOnlyAtExpiry,
            ),
          );
          await h.prepare(mode);
          if (mode == OidcInitMode.cacheFirst) {
            h.refreshGate = Completer();
            await h.manager.init();
          } else {
            await h.manager.init();
            h.refreshGate = Completer();
            unawaited(h.manager.getAccessToken(forceRefresh: true));
          }
          await Future<void>.delayed(const Duration(seconds: 1));
          await h.manager.forgetUser();
          await h.signInAsOther();
          h.refreshGate = null;

          await Future<void>.delayed(const Duration(minutes: 61));
          expect(h.sentRefreshTokens, ['rt', 'rt-pw']);
          expect(h.manager.currentUser?.token.accessToken, 'at-2');
          await h.manager.dispose();
        });
      });
    }
  }

  group('a revocation endpoint that never answers', () {
    /// [call] ends, although it may wait a little.
    Future<T> ends<T>(Future<T> call) =>
        call.timeout(const Duration(seconds: 30));

    test("doesn't stop a logout()", () async {
      await inFakeTime(() async {
        final h = harness(scenario());
        await h.start(OidcInitMode.blockingValidate);
        h.revocationGate = Completer();

        await ends(h.manager.logout());
        expect(h.revoked, ['rt']);
        expect(h.endSessions, hasLength(1));
        expect(h.signedIn, isFalse);
        expect(await h.sessionKept, isFalse);
        await h.manager.dispose();
      });
    });

    test("doesn't stop a logout() of a session that is waiting", () async {
      await inFakeTime(() async {
        final h = harness(
          scenario(accessTokenExpired: true, refresh: Refresh.status503),
        );
        await h.start(OidcInitMode.blockingValidate);
        expect(h.manager.keptSession, isNotNull);
        h.revocationGate = Completer();

        await ends(h.manager.logout());
        expect(h.revoked, ['rt']);
        expect(h.endSessions, hasLength(1));
        expect(await h.sessionKept, isFalse);
        await h.manager.dispose();
      });
    });

    test(
      "doesn't stop a logout() with tokens a refresh got meanwhile",
      () async {
        await inFakeTime(() async {
          final h = harness(scenario());
          await h.start(OidcInitMode.blockingValidate);
          h.refreshGate = Completer();
          final refreshed = h.manager.getAccessToken(forceRefresh: true);
          await Future<void>.delayed(const Duration(seconds: 1));
          h.manager.endSessionGate = Completer();
          final loggedOut = h.manager.logout(
            postLogoutRedirectUriOverride: Uri.parse('app://bye'),
          );
          await Future<void>.delayed(const Duration(seconds: 1));
          h.refreshGate!.complete();
          expect(await refreshed, 'at-2');
          h.revoked.clear();
          h.revocationGate = Completer();
          h.manager.endSessionGate!.complete();

          await ends(loggedOut);
          expect(h.revoked, ['rt-2']);
          expect(h.signedIn, isFalse);
          await h.manager.dispose();
        });
      },
    );

    test("doesn't stop a sign-in that a sign-out overtook", () async {
      await inFakeTime(() async {
        final h = harness(scenario());
        await h.start(OidcInitMode.blockingValidate);
        h
          ..signInGate = Completer()
          ..revocationGate = Completer();
        final signedIn = h.signInAsOther();
        await Future<void>.delayed(const Duration(seconds: 1));
        await h.manager.forgetUser();
        h.signInGate!.complete();

        expect(await atOnce(signedIn), isNull);
        await h.settle();
        expect(h.revoked, ['rt-pw']);
        expect(h.signedIn, isFalse);
        await h.manager.dispose();
      });
    });
  });

  test('logout() waits for a revocation that takes a few seconds', () async {
    await inFakeTime(() async {
      final h = harness(scenario());
      await h.start(OidcInitMode.blockingValidate);
      h.revocationGate = Completer();
      final loggedOut = h.manager.logout();
      await Future<void>.delayed(const Duration(seconds: 5));
      expect(h.endSessions, isEmpty);
      h.revocationGate!.complete();
      await loggedOut;
      expect(h.revoked, ['rt', 'at']);
      expect(h.endSessions, hasLength(1));
      await h.manager.dispose();
    });
  });
}
