// When the new ID token of a refresh can't be checked, the new refresh token is
// saved and nothing else from the answer is.

import 'dart:async';

import 'package:jose_plus/jose.dart';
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

/// Refuses to write the session while [broken] is set.
class _BrokenStore extends OidcMemoryStore {
  bool broken = false;

  @override
  Future<void> setMany(
    OidcStoreNamespace namespace, {
    required Map<String, String> values,
    String? managerId,
  }) async {
    if (broken && namespace == OidcStoreNamespace.secureTokens) {
      throw StateError('write');
    }
    await super.setMany(namespace, values: values, managerId: managerId);
  }
}

/// A start whose refresh answers with an ID token that needs a key that can't
/// be fetched.
Scenario _atStart({required bool offlineAuth}) => Scenario(
  accessTokenExpired: true,
  storedKeys: true,
  keys: Keys.connectionError,
  refresh: Refresh.rotatedSigner,
  offlineAuth: offlineAuth,
);

/// From now on the keys can't be fetched and a refresh needs a new one.
void _loseKeys(Harness h) => h.scenario
  ..keys = Keys.connectionError
  ..refresh = Refresh.rotatedSigner;

void _recoverKeys(Harness h) => h.scenario
  ..keys = Keys.ok
  ..refresh = Refresh.ok;

void main() {
  for (final offlineAuth in [false, true]) {
    for (final mode in OidcInitMode.values) {
      test('${mode.name}: a refresh at start-up, offline auth $offlineAuth, '
          'through the next start', () async {
        await inFakeTime(() async {
          final h = Harness(_atStart(offlineAuth: offlineAuth));
          await h.prepare(mode);
          final before = await h.storedIdToken();
          await h.manager.init();
          await h.settle();

          expect(await h.storedRefreshToken(), 'rt-2');
          expect(await h.storedIdToken(), before);
          expect(h.sentRefreshTokens.where((t) => t == 'rt'), hasLength(1));
          expect(h.signedIn, offlineAuth);
          expect(h.events.whereType<OidcPreLogoutEvent>(), isEmpty);
          expect(
            h.users.map((u) => u?.token.accessToken),
            isNot(contains('at-2')),
          );

          _recoverKeys(h);
          h.sentRefreshTokens.clear();
          await h.restart(mode);
          expect(h.sentRefreshTokens, ['rt-2']);
          expect(h.manager.currentUser?.keystore, isNotNull);
          await h.manager.dispose();
        });
      });
    }

    for (final MapEntry(key: name, value: call)
        in <String, Future<Object?> Function(Harness h)>{
          'refreshToken()': (h) => h.manager.refreshToken(),
          'getAccessToken(forceRefresh)': (h) =>
              h.manager.getAccessToken(forceRefresh: true),
        }.entries) {
      test('a signed-in $name, offline auth $offlineAuth', () async {
        await inFakeTime(() async {
          final h = Harness(
            Scenario(storedKeys: true, offlineAuth: offlineAuth),
          );
          await h.start(OidcInitMode.blockingValidate);
          final before = await h.storedIdToken();
          _loseKeys(h);

          Future<void> attempt() async {
            try {
              await call(h);
            } on Object catch (_) {
              // With offline auth off the caller gets the error.
            }
            await h.settle();
          }

          await attempt();
          expect(await h.storedRefreshToken(), 'rt-2');
          expect(await h.storedIdToken(), before);
          expect(h.manager.currentUser?.token.accessToken, 'at');

          // The next one sends what was saved.
          await attempt();
          expect(h.sentRefreshTokens, ['rt', 'rt-2']);

          _recoverKeys(h);
          h.sentRefreshTokens.clear();
          await h.restart(OidcInitMode.blockingValidate);
          expect(await h.manager.refreshToken(), isNotNull);
          expect(h.sentRefreshTokens, ['rt-2']);
          await h.manager.dispose();
        });
      });
    }

    test(
      'the refresh when the token expires, offline auth $offlineAuth',
      () async {
        await inFakeTime(() async {
          final h = Harness(
            Scenario(storedKeys: true, offlineAuth: offlineAuth),
          );
          await h.start(OidcInitMode.blockingValidate);
          _loseKeys(h);
          await Future<void>.delayed(const Duration(hours: 1));
          await h.settle();

          expect(h.sentRefreshTokens, isNotEmpty);
          expect(h.sentRefreshTokens.where((t) => t == 'rt'), hasLength(1));
          expect(await h.storedRefreshToken(), 'rt-2');
          await h.manager.dispose();
        }, seconds: 4000);
      },
    );
  }

  test('a sign-out that overtakes the write wins', () async {
    await inFakeTime(() async {
      final store = _GatedStore();
      final h = Harness(Scenario(storedKeys: true));
      await h.prepare(OidcInitMode.blockingValidate, secureStore: store);
      await h.manager.init();
      _loseKeys(h);
      store.gate = Completer();
      final refreshed = h.manager.refreshToken().then(
        (_) {},
        onError: (Object _) {},
      );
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

  test("a write that fails leaves the refresh's own error", () async {
    await inFakeTime(() async {
      final store = _BrokenStore();
      final h = Harness(Scenario(storedKeys: true));
      await h.prepare(OidcInitMode.blockingValidate, secureStore: store);
      await h.manager.init();
      _loseKeys(h);
      store.broken = true;

      await expectLater(
        h.manager.refreshToken(),
        throwsA(isA<JoseException>()),
      );
      await h.settle();

      expect(h.events.whereType<OidcTokenRefreshFailedEvent>(), hasLength(1));
      await h.manager.dispose();
    });
  });

  for (final mode in OidcInitMode.values) {
    test(
      '${mode.name}: a write that fails at start-up keeps the session',
      () async {
        await inFakeTime(() async {
          final store = _BrokenStore();
          final h = Harness(_atStart(offlineAuth: false));
          await h.prepare(mode, secureStore: store);
          store.broken = true;
          await h.manager.init();
          await h.settle();

          expect(
            h.manager.keptSession?.reason,
            OidcStoredSessionKeptReason.keysNotCurrent,
          );
          expect(h.events.whereType<OidcPreLogoutEvent>(), isEmpty);
          expect(
            await store.get(
              OidcStoreNamespace.secureTokens,
              key: OidcConstants_Store.currentToken,
              managerId: h.manager.id,
            ),
            isNotNull,
          );
          await h.manager.dispose();
        });
      },
    );
  }

  // Each refresh token works once here, so sending `rt` twice ends the session.
  for (final mode in OidcInitMode.values) {
    test('${mode.name}: restoreSession() after a write that failed sends the '
        'new refresh token', () async {
      await inFakeTime(() async {
        final store = _BrokenStore();
        final h = Harness(Scenario(accessTokenExpired: true))..rotating = true;
        await h.prepare(mode, secureStore: store);
        store.broken = true;
        await h.manager.init();
        await h.settle();
        expect(
          h.manager.keptSession?.reason,
          OidcStoredSessionKeptReason.checkFailed,
        );
        expect(await h.storedRefreshToken(), 'rt');

        store.broken = false;
        expect((await h.manager.restoreSession())?.uid, 'user-1');
        expect(h.sentRefreshTokens, ['rt', 'rt-2']);
        expect(await h.storedRefreshToken(), 'rt-3');
        await h.manager.dispose();
      });
    });

    test('${mode.name}: the one after it is saved, when only the write before '
        'failed', () async {
      await inFakeTime(() async {
        final store = _BrokenStore();
        final h = Harness(_atStart(offlineAuth: false))..rotating = true;
        await h.prepare(mode, secureStore: store);
        store.broken = true;
        await h.manager.init();
        await h.settle();
        expect(await h.storedRefreshToken(), 'rt');

        // The new ID token still can't be checked.
        store.broken = false;
        expect(await h.manager.restoreSession(), isNull);
        expect(h.sentRefreshTokens, ['rt', 'rt-2']);
        expect(await h.storedRefreshToken(), 'rt-3');

        _recoverKeys(h);
        await h.restart(mode);
        expect(h.manager.currentUser?.uid, 'user-1');
        await h.manager.dispose();
      });
    });

    test('${mode.name}: also when the signing key of the stored ID token is '
        'gone', () async {
      await inFakeTime(() async {
        final store = _BrokenStore();
        final h = Harness(
          Scenario(keys: Keys.rotated, refresh: Refresh.rotatedSigner),
        )..rotating = true;
        await h.prepare(mode, secureStore: store);
        store.broken = true;
        await h.manager.init();
        await h.settle();
        expect(h.manager.keptSession?.retryMayHelp, isTrue);

        store.broken = false;
        expect((await h.manager.restoreSession())?.uid, 'user-1');
        expect(h.sentRefreshTokens, ['rt', 'rt-2']);
        await h.manager.dispose();
      });
    });
  }

  test(
    'a sign-in made after a sign-out, while the write is held, stays stored',
    () async {
      await inFakeTime(() async {
        final store = _GatedStore();
        final h = Harness(Scenario(storedKeys: true));
        await h.prepare(OidcInitMode.blockingValidate, secureStore: store);
        await h.manager.init();
        _loseKeys(h);
        store.gate = Completer();
        final refreshed = h.manager.refreshToken().then(
          (_) {},
          onError: (Object _) {},
        );
        await Future<void>.delayed(const Duration(seconds: 1));
        await h.manager.forgetUser();
        _recoverKeys(h);
        final signingIn = h.signInAsOther();
        await Future<void>.delayed(const Duration(seconds: 1));
        store.gate!.complete();
        await refreshed;
        await signingIn;
        await h.settle();

        expect(h.manager.currentUser?.uid, 'user-2');
        final stored = await store.get(
          OidcStoreNamespace.secureTokens,
          key: OidcConstants_Store.currentToken,
          managerId: h.manager.id,
        );
        expect(stored, contains('rt-pw'));
        await h.manager.dispose();
      });
    },
  );

  test('revokeRefreshToken() revokes the saved token', () async {
    await inFakeTime(() async {
      final h = Harness(Scenario(storedKeys: true));
      await h.start(OidcInitMode.blockingValidate);
      _loseKeys(h);
      await expectLater(h.manager.refreshToken(), throwsA(anything));

      await h.manager.revokeRefreshToken(forgetUser: false);

      expect(h.revoked, ['rt-2']);
      await h.manager.dispose();
    });
  });

  test("another refresh token's answer is not saved", () async {
    await inFakeTime(() async {
      final h = Harness(Scenario(storedKeys: true));
      await h.start(OidcInitMode.blockingValidate);
      _loseKeys(h);
      await expectLater(
        h.manager.refreshToken(overrideRefreshToken: 'mine'),
        throwsA(anything),
      );

      expect(await h.storedRefreshToken(), 'rt');
      await h.manager.dispose();
    });
  });
}
