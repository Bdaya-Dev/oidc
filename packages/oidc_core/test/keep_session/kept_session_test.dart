// A stored session that is kept because it couldn't be checked: what the app is
// told, and what logout() and a retry do with its refresh token.

import 'dart:async';

import 'package:oidc_core/oidc_core.dart';
import 'package:test/test.dart';

import 'harness.dart';

/// Refuses to write or to remove the session.
class _BrokenStore extends OidcMemoryStore {
  bool refusesWrites = false;
  bool refusesRemovals = false;

  @override
  Future<void> setMany(
    OidcStoreNamespace namespace, {
    required Map<String, String> values,
    String? managerId,
  }) async {
    // It takes the small entry that start-up writes to try the store.
    if (refusesWrites && values.containsKey(OidcConstants_Store.currentToken)) {
      throw StateError('the store takes no write');
    }
    await super.setMany(namespace, values: values, managerId: managerId);
  }

  @override
  Future<void> removeMany(
    OidcStoreNamespace namespace, {
    required Set<String> keys,
    String? managerId,
  }) async {
    if (refusesRemovals && namespace == OidcStoreNamespace.secureTokens) {
      throw StateError('the store removes nothing');
    }
    await super.removeMany(namespace, keys: keys, managerId: managerId);
  }
}

void main() {
  for (final mode in OidcInitMode.values) {
    /// A session that is kept because its new refresh token couldn't be saved:
    /// the store holds `rt`, which is used up, and `rt-2` is only in memory.
    Future<void> withUnsavedToken(
      Future<void> Function(Harness h) body, {
      OidcUserManagerHooks? hooks,
    }) => inFakeTime(() async {
      final store = _BrokenStore();
      final h = Harness(Scenario(accessTokenExpired: true, hooks: hooks))
        ..rotating = true;
      await h.prepare(mode, secureStore: store);
      store.refusesWrites = true;
      await h.manager.init();
      await h.settle();
      store.refusesWrites = false;
      expect(
        h.manager.keptSession?.reason,
        OidcStoredSessionKeptReason.storeWriteFailed,
      );
      expect(await h.storedRefreshToken(), 'rt');
      await body(h);
      await h.manager.dispose();
    });

    test('logout() revokes the newest refresh token (${mode.name})', () async {
      await withUnsavedToken((h) async {
        await h.manager.logout();

        expect(h.revoked.first, 'rt-2');
        expect(h.revoked, isNot(contains('rt')));
        expect(await h.sessionKept, isFalse);
      });
    });

    for (final stored in [false, true]) {
      test('a hook that refreshes with the token of '
          '${stored ? 'the stored session' : 'its own request'} uses up '
          'nothing (${mode.name})', () async {
        late TestManager manager;
        var armed = false;
        await withUnsavedToken(
          hooks: OidcUserManagerHooks(
            token: OidcHook(
              modifyRequest: (request) async {
                if (armed) {
                  armed = false;
                  await manager.refreshToken(
                    overrideRefreshToken: stored
                        ? 'rt'
                        : request.request.refreshToken,
                  );
                }
                return request;
              },
            ),
          ),
          (h) async {
            manager = h.manager;
            armed = true;
            final user = await manager.restoreSession();

            expect(armed, isFalse);
            expect(h.sentRefreshTokens, ['rt', 'rt-2']);
            expect(user?.uid, 'user-1');
            expect(await h.storedRefreshToken(), user?.token.refreshToken);
          },
        );
      });
    }

    test('keptSession stays while a sign-out can not delete it '
        '(${mode.name})', () async {
      await inFakeTime(() async {
        final store = _BrokenStore()..refusesRemovals = true;
        final h = Harness(Scenario(keys: Keys.status503));
        await h.prepare(mode, secureStore: store);
        await h.manager.init();
        await h.settle();
        final kept = h.manager.keptSession;
        expect(kept, isNotNull);

        await expectLater(h.manager.forgetUser(), throwsStateError);
        expect(await h.sessionKept, isTrue);
        expect(h.manager.keptSession, same(kept));

        store.refusesRemovals = false;
        await h.manager.forgetUser();
        expect(await h.sessionKept, isFalse);
        expect(h.manager.keptSession, isNull);
        await h.manager.dispose();
      });
    });

    test('a hook can still refresh with the token of another session '
        '(${mode.name})', () async {
      late TestManager manager;
      var armed = false;
      await withUnsavedToken(
        hooks: OidcUserManagerHooks(
          token: OidcHook(
            modifyRequest: (request) async {
              if (armed) {
                armed = false;
                await manager.refreshToken(overrideRefreshToken: 'mine');
              }
              return request;
            },
          ),
        ),
        (h) async {
          manager = h.manager;
          armed = true;
          await manager.restoreSession();

          expect(h.sentRefreshTokens, ['rt', 'mine', 'rt-2']);
        },
      );
    });

    final kept = {
      'the keys cannot be loaded': Scenario(keys: Keys.connectionError),
      'the keys cannot be loaded, offline auth': Scenario(
        keys: Keys.connectionError,
        offlineAuth: true,
      ),
      'the refresh fails for now': Scenario(
        accessTokenExpired: true,
        refresh: Refresh.status503,
      ),
      'the ID token is rejected, offline auth': Scenario(
        storedSigner: forgedKey,
        offlineAuth: true,
      ),
    };
    for (final MapEntry(key: name, value: scenario) in kept.entries) {
      test('nobody is signed in when the app hears that the session is kept: '
          '$name (${mode.name})', () async {
        await inFakeTime(() async {
          final h = Harness(scenario);
          await h.prepare(mode);
          final users = <OidcUser?>[];
          final sessions = <OidcStoredSessionKeptEvent?>[];
          h.manager.events().listen((event) {
            if (event is OidcStoredSessionKeptEvent) {
              users.add(h.manager.currentUser);
              sessions.add(h.manager.keptSession);
            }
          });
          await h.manager.init();
          await h.settle();

          expect(users, everyElement(isNull));
          expect(sessions, everyElement(isNotNull));
          // With offline auth on, the user may be signed in without a check.
          expect(users, h.signedIn ? isEmpty : hasLength(1));
          await h.manager.dispose();
        });
      });
    }

    test('a refused session that the store cannot remove raises one event '
        '(${mode.name})', () async {
      await inFakeTime(() async {
        final store = _BrokenStore()..refusesRemovals = true;
        final h = Harness(
          Scenario(accessTokenExpired: true, refresh: Refresh.invalidGrant),
        );
        await h.prepare(mode, secureStore: store);
        await h.manager.init();
        await h.settle();

        expect(h.signedIn, isFalse);
        expect(
          h.events.where(
            (e) => e is OidcPreLogoutEvent || e is OidcStoredSessionKeptEvent,
          ),
          [isA<OidcPreLogoutEvent>()],
        );
        await h.manager.dispose();
      });
    });
  }
}
