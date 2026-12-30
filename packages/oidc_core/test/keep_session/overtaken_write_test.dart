// What a sign-out stops while it is still under way, and what a pass leaves
// alone when somebody else is signed in by the time it ends.

import 'dart:async';

import 'package:oidc_core/oidc_core.dart';
import 'package:test/test.dart';

import 'harness.dart';

bool _isTokenRequest(String request) => request == 'POST /token';

/// Holds a write of the session while [gate] is set.
class _GatedStore extends OidcMemoryStore {
  Completer<void>? gate;

  @override
  Future<void> setMany(
    OidcStoreNamespace namespace, {
    required Map<String, String> values,
    String? managerId,
  }) async {
    if (namespace == OidcStoreNamespace.secureTokens) {
      await gate?.future;
    }
    await super.setMany(namespace, values: values, managerId: managerId);
  }
}

void main() {
  test('a write that a sign-out overtakes is removed again', () async {
    await inFakeTime(() async {
      final store = _GatedStore();
      final h = Harness(Scenario());
      await h.prepare(OidcInitMode.blockingValidate, secureStore: store);
      await h.manager.init();
      expect(h.signedIn, isTrue);

      store.gate = Completer();
      final refreshed = h.manager.refreshToken();
      await Future<void>.delayed(const Duration(seconds: 1));
      await h.manager.forgetUser();
      store.gate!.complete();
      await refreshed;

      expect(
        await store.get(
          OidcStoreNamespace.secureTokens,
          key: OidcConstants_Store.currentToken,
          managerId: h.manager.id,
        ),
        isNull,
      );
      await h.manager.dispose();
    });
  });

  test('a sign-in that logout() ends while it is saved is not stored, also '
      'when no browser can be opened', () async {
    await inFakeTime(() async {
      final store = _GatedStore();
      final h = Harness(Scenario(), store: store)..signInSubject = 'user-1';
      await h.start(OidcInitMode.blockingValidate);

      store.gate = Completer();
      final signingIn = h.signInAsOther();
      await Future<void>.delayed(const Duration(seconds: 1));
      h.manager.endSessionError = Exception('no browser');
      await expectLater(
        h.manager.logout(
          postLogoutRedirectUriOverride: Uri.parse('app://out'),
        ),
        throwsA(isA<Exception>()),
      );
      store.gate!.complete();

      expect(await signingIn, isNull);
      expect(h.manager.currentUser?.token.accessToken, 'at');
      // The logout failed, so the user stays, also after a restart.
      expect(await h.storedRefreshToken(), 'rt');
      await h.restart(OidcInitMode.blockingValidate);
      expect(h.manager.currentUser?.token.accessToken, 'at');
      await h.manager.dispose();
    });
  });

  test('a sign-in that ends while a user signs out brings neither of the two '
      'sessions back', () async {
    await inFakeTime(() async {
      final store = _GatedStore();
      final h = Harness(Scenario(), store: store)..signInSubject = 'user-1';
      await h.start(OidcInitMode.blockingValidate);

      final signInWrite = store.gate = Completer();
      final signingIn = h.signInAsOther();
      await Future<void>.delayed(const Duration(seconds: 1));
      final revocation = Completer<void>();
      h.onRequest = (request) async {
        if (request.url.path == '/revoke') await revocation.future;
      };
      final signedOut = h.manager.logout();
      await Future<void>.delayed(const Duration(seconds: 1));

      // The earlier session is written back, and forgotten meanwhile.
      final writeBack = store.gate = Completer();
      signInWrite.complete();
      await Future<void>.delayed(const Duration(seconds: 1));
      final forgotten = h.manager.forgetUser();
      await Future<void>.delayed(const Duration(seconds: 1));
      writeBack.complete();
      await forgotten;
      expect(h.signedIn, isFalse);
      revocation.complete();
      await signedOut;

      expect(await signingIn, isNull);
      await h.settle();
      expect(await h.storedRefreshToken(), isNull);
      expect(h.signedIn, isFalse);
      await h.manager.dispose();
    });
  });

  for (final (name, signOut) in [
    ('nothing', null),
    ('forgetUser()', (OidcUserManagerBase m) => m.forgetUser()),
    ('logout()', (OidcUserManagerBase m) => m.logout()),
  ]) {
    test('$name while the browser page of a sign-in is open', () async {
      await withStarted(Scenario(), OidcInitMode.blockingValidate, (h) async {
        h.signInSubject = 'user-1';
        final page = h.manager.authorizationGate = Completer();
        final signingIn = h.manager.loginAuthorizationCodeFlow();
        await Future<void>.delayed(const Duration(seconds: 1));
        expect(h.manager.authorizations, 1);
        await signOut?.call(h.manager);
        page.complete();
        final user = await signingIn;
        await h.settle();

        final signsIn = signOut == null;
        expect(user?.token.accessToken, signsIn ? 'at-pw' : null);
        expect(
          h.manager.currentUser?.token.accessToken,
          user?.token.accessToken,
        );
        expect(await h.storedRefreshToken(), signsIn ? 'rt-pw' : null);
        // After a sign-out the code stays unused, so there are no new tokens.
        expect(h.requests.where(_isTokenRequest), hasLength(signsIn ? 1 : 0));
        expect(h.revoked, isNot(anyOf(contains('rt-pw'), contains('at-pw'))));
      });
    });

    test('$name while the code of a sign-in is being exchanged', () async {
      await withStarted(Scenario(), OidcInitMode.blockingValidate, (h) async {
        h
          ..signInSubject = 'user-1'
          ..signInGate = Completer();
        h.manager.authorizationGate = Completer()..complete();
        final signingIn = h.manager.loginAuthorizationCodeFlow();
        await Future<void>.delayed(const Duration(seconds: 1));
        expect(h.requests.where(_isTokenRequest), hasLength(1));
        await signOut?.call(h.manager);
        h.signInGate!.complete();
        final user = await signingIn;
        await h.settle();

        final signsIn = signOut == null;
        expect(user?.token.accessToken, signsIn ? 'at-pw' : null);
        expect(
          h.manager.currentUser?.token.accessToken,
          user?.token.accessToken,
        );
        expect(await h.storedRefreshToken(), signsIn ? 'rt-pw' : null);
        // After a sign-out nobody holds what the sign-in got.
        expect(
          h.revoked,
          signsIn ? isEmpty : containsAll(['rt-pw', 'at-pw']),
        );
      });
    });
  }

  test('a refresh that answers while logout() runs signs nobody in, and its '
      'tokens are revoked', () async {
    await inFakeTime(() async {
      final h = Harness(Scenario());
      await h.start(OidcInitMode.blockingValidate);

      h
        ..refreshGate = Completer()
        ..revocationGate = Completer();
      final refreshed = h.manager.refreshToken();
      await Future<void>.delayed(const Duration(seconds: 1));
      final loggedOut = h.manager.logout();
      await Future<void>.delayed(const Duration(seconds: 1));
      h.refreshGate!.complete();
      await Future<void>.delayed(const Duration(seconds: 1));

      // logout() is still revoking, so the user is still signed in.
      expect(h.manager.currentUser?.token.accessToken, 'at-2');
      h.revocationGate!.complete();
      await refreshed;
      await loggedOut;
      expect(h.signedIn, isFalse);
      expect(await h.sessionKept, isFalse);
      // The tokens the refresh got are nobody's.
      expect(h.revoked, ['rt', 'at', 'rt-2', 'at-2']);
      await h.manager.dispose();
    });
  });

  test('a pass that fails leaves a user signed in meanwhile alone', () async {
    await inFakeTime(() async {
      late Harness h;
      var first = true;
      h = Harness(
        Scenario(
          accessTokenExpired: true,
          storedKeys: true,
          hooks: OidcUserManagerHooks(
            token: OidcHook(
              modifyRequest: (request) async {
                if (first) {
                  first = false;
                  await h.manager.refreshToken(overrideRefreshToken: 'mine');
                  h.scenario.refresh = Refresh.status503;
                }
                return request;
              },
            ),
          ),
        ),
      );
      await h.start(OidcInitMode.blockingValidate);

      expect(h.signedIn, isTrue);
      expect(h.manager.currentUser?.keystore, isNotNull);
      expect(h.manager.keptSession, isNull);
      expect(h.events.whereType<OidcStoredSessionKeptEvent>(), isEmpty);
      await h.manager.dispose();
    });
  });

  for (final offlineAuth in [false, true]) {
    test(
      'a check that fails after a refresh from its own hook leaves nobody '
      'without keys, offline auth $offlineAuth',
      () async {
        await inFakeTime(() async {
          late Harness h;
          var first = true;
          h = Harness(
            Scenario(
              refresh: Refresh.noIdToken,
              accessTokenExpired: true,
              storedKeys: true,
              offlineAuth: offlineAuth,
              hooks: OidcUserManagerHooks(
                token: OidcHook(
                  modifyRequest: (request) async {
                    if (first) {
                      first = false;
                      await h.manager.refreshToken();
                      h.scenario.refresh = Refresh.status503;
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

          final user = h.manager.currentUser;
          if (user != null) {
            expect(user.keystore, isNotNull);
          }
          expect(h.signedIn && h.manager.keptSession != null, isFalse);
          await h.manager.dispose();
        });
      },
    );
  }
}
