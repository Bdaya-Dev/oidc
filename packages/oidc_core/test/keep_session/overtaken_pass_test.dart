// A background pass that finishes after a sign-in or a sign-out must not undo
// it, and the other way round a sign-out during a sign-in wins.

import 'dart:async';

import 'package:oidc_core/oidc_core.dart';
import 'package:test/test.dart';

import 'harness.dart';

/// A stored session whose cache-first revalidation is stuck in its refresh.
Future<Harness> _revalidating({Refresh refresh = Refresh.ok}) async {
  final h = Harness(
    Scenario(refresh: refresh, accessTokenExpired: true, storedKeys: true),
  )..refreshGate = Completer();
  await h.prepare(OidcInitMode.cacheFirst);
  await h.manager.init();
  await Future<void>.delayed(const Duration(seconds: 1));
  expect(h.requests, contains('POST /token'));
  return h;
}

/// A signed-in manager.
Future<Harness> _signedIn() async {
  final h = Harness(Scenario());
  await h.start(OidcInitMode.blockingValidate);
  expect(h.signedIn, isTrue);
  return h;
}

Future<void> _release(Harness h) async {
  h.refreshGate?.complete();
  h.signInGate?.complete();
  await h.settle();
}

void main() {
  group('a sign-in wins while a check with a valid token waits for', () {
    for (final path in ['/userinfo', '/jwks']) {
      for (final subject in ['user-1', 'user-2']) {
        test('$path, as $subject', () async {
          await inFakeTime(() async {
            final gate = Completer<void>();
            var held = false;
            final h = Harness(Scenario(userInfo: UserInfo.ok))
              ..signInSubject = subject
              ..onRequest = (request) async {
                if (!held && request.url.path == path) {
                  held = true;
                  await gate.future;
                }
              };
            await h.prepare(OidcInitMode.cacheFirst);
            unawaited(h.manager.init());
            await Future<void>.delayed(const Duration(seconds: 1));
            expect(held, isTrue);

            final signingIn = h.signInAsOther();
            await Future<void>.delayed(const Duration(seconds: 1));
            gate.complete();
            await h.settle();

            expect((await signingIn)?.uid, subject);
            expect(h.manager.currentUser?.uid, subject);
            expect(h.manager.currentUser?.token.accessToken, 'at-pw');
            expect(await h.storedRefreshToken(), 'rt-pw');
            expect(h.manager.keptSession, isNull);
            expect(h.sentRefreshTokens, isEmpty);
            await h.manager.dispose();
          });
        });
      }
    }
  });

  group('a sign-in during the cache-first revalidation wins', () {
    for (final refresh in [
      Refresh.ok,
      Refresh.invalidGrant,
      Refresh.status503,
    ]) {
      test('when the refresh answers ${refresh.name}', () async {
        await inFakeTime(() async {
          final h = await _revalidating(refresh: refresh);

          await h.signInAsOther();
          await _release(h);

          expect(h.manager.currentUser?.uid, 'user-2');
          expect(await h.storedRefreshToken(), 'rt-pw');
          expect(h.manager.keptSession, isNull);
          expect(
            h.events.whereType<OidcPreLogoutEvent>().single.currentUser?.uid,
            'user-1',
          );
          // The tokens of the dropped pass are nobody's.
          expect(
            h.revoked,
            unorderedEquals([
              'rt',
              'at',
              if (refresh == Refresh.ok) ...['rt-2', 'at-2'],
            ]),
          );
          await h.manager.dispose();
        });
      });
    }
  });

  group('a sign-in during the revalidation as the same person', () {
    for (final refresh in [
      Refresh.ok,
      Refresh.invalidGrant,
      Refresh.status503,
    ]) {
      test(
        'stays, with keys, when the refresh answers ${refresh.name}',
        () async {
          await inFakeTime(() async {
            final h = await _revalidating(refresh: refresh);
            h.signInSubject = 'user-1';

            await h.signInAsOther();
            await _release(h);

            expect(h.manager.currentUser?.uid, 'user-1');
            expect(h.manager.currentUser?.keystore, isNotNull);
            expect(await h.storedRefreshToken(), 'rt-pw');
            expect(h.manager.keptSession, isNull);
            await h.manager.dispose();
          });
        },
      );
    }
  });

  // The hook's refresh replaces the restored user while the check still runs.
  group("a sign-in after a refresh from the check's own hook", () {
    for (final subject in ['user-1', 'user-2']) {
      test('gets its keys and stays, as $subject', () async {
        await inFakeTime(() async {
          late Harness h;
          var first = true;
          final gate = Completer<void>();
          h = Harness(
            Scenario(
              refresh: Refresh.noIdToken,
              accessTokenExpired: true,
              storedKeys: true,
              hooks: OidcUserManagerHooks(
                token: OidcHook(
                  modifyRequest: (request) async {
                    if (first) {
                      first = false;
                      await h.manager.refreshToken();
                      await gate.future;
                      h.scenario.refresh = Refresh.status503;
                    }
                    return request;
                  },
                ),
              ),
            ),
          )..signInSubject = subject;
          await h.prepare(OidcInitMode.cacheFirst);
          await h.manager.init();
          await Future<void>.delayed(const Duration(seconds: 1));

          // Outside the hook's zone, as an app's own call is.
          await h.signInAsOther();
          gate.complete();
          await h.settle();

          expect(h.manager.currentUser?.uid, subject);
          expect(h.manager.currentUser?.keystore, isNotNull);
          expect(await h.storedRefreshToken(), 'rt-pw');
          expect(h.manager.keptSession, isNull);
          await h.manager.dispose();
        });
      });
    }
  });

  test('a sign-in during the revalidation is verified', () async {
    await inFakeTime(() async {
      final h = await _revalidating();
      h
        ..signInSubject = 'user-1'
        ..signInSigner = forgedKey;

      await expectLater(h.signInAsOther(), throwsA(isA<Exception>()));
      expect(await h.storedRefreshToken(), isNot('rt-pw'));
      await _release(h);
      await h.manager.dispose();
    });
  });

  group('a sign-out during a forced refresh wins', () {
    Future<void> run(Future<void> Function(Harness h) signOut) =>
        inFakeTime(() async {
          final h = await _signedIn();
          h.refreshGate = Completer();
          final refreshing = h.manager.getAccessToken(forceRefresh: true);
          await Future<void>.delayed(const Duration(seconds: 1));

          await signOut(h);
          await _release(h);

          expect(await refreshing, isNull);
          expect(h.signedIn, isFalse);
          expect(await h.sessionKept, isFalse);
          expect(h.revoked, contains('rt-2'));
          await h.manager.dispose();
        });

    test('forgetUser', () => run((h) => h.manager.forgetUser()));

    test('logout', () => run((h) => h.manager.logout()));
  });

  group('a sign-out during a sign-in wins', () {
    Future<void> run(
      Future<void> Function(Harness h) signOut, {
      required bool signedInBefore,
    }) => inFakeTime(() async {
      final Harness h;
      if (signedInBefore) {
        h = await _signedIn();
      } else {
        h = Harness(Scenario(storedClaims: {'aud': 'no'}));
        await h.start(OidcInitMode.blockingValidate);
      }
      h.signInGate = Completer();
      final signingIn = h.signInAsOther();
      await Future<void>.delayed(const Duration(seconds: 1));

      await signOut(h);
      await _release(h);

      expect(await signingIn, isNull);
      expect(h.signedIn, isFalse);
      expect(await h.sessionKept, isFalse);
      expect(h.revoked, containsAll(['rt-pw', 'at-pw']));
      await h.manager.dispose();
    });

    test(
      'forgetUser',
      () => run((h) => h.manager.forgetUser(), signedInBefore: true),
    );

    test(
      'logout with nobody signed in',
      () => run((h) => h.manager.logout(), signedInBefore: false),
    );
  });

  test('the forget after a token expired does not cancel a sign-in', () async {
    await inFakeTime(() async {
      final h = Harness(Scenario(refreshToken: null));
      await h.start(OidcInitMode.blockingValidate);
      h.signInGate = Completer();
      final signingIn = h.signInAsOther();
      await Future<void>.delayed(const Duration(seconds: 1));

      // ignore: invalid_use_of_protected_member
      h.manager.handleTokenExpired(h.manager.currentUser!.token);
      await Future<void>.delayed(const Duration(seconds: 1));
      await _release(h);

      expect((await signingIn)?.uid, 'user-2');
      expect(await h.storedRefreshToken(), 'rt-pw');
      await h.manager.dispose();
    });
  });

  test('forgetUser raises pre-logout for a session that is waiting', () async {
    await withStarted(
      Scenario(keys: Keys.connectionError),
      OidcInitMode.blockingValidate,
      (h) async {
        await h.manager.forgetUser();
        await h.settle();

        final event = h.events.whereType<OidcPreLogoutEvent>().single;
        expect(event.currentUser, isNull);
        expect(event.unverifiedSubject, 'user-1');
        expect(event.unverifiedIssuer, Uri.parse(h.issuer));
        expect(h.manager.keptSession, isNull);
        expect(await h.sessionKept, isFalse);
      },
    );
  });
}
