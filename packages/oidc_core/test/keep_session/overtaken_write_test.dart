// What a sign-out stops while it is still under way, and what a pass leaves
// alone when somebody else is signed in by the time it ends.

import 'dart:async';

import 'package:oidc_core/oidc_core.dart';
import 'package:test/test.dart';

import 'harness.dart';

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

  test('a refresh that answers while logout() runs signs nobody in', () async {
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
      await refreshed;

      expect(h.manager.currentUser?.token.accessToken, 'at');
      h.revocationGate!.complete();
      await loggedOut;
      expect(h.signedIn, isFalse);
      // The token the refresh got is nobody's.
      expect(h.revoked, contains('rt-2'));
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
