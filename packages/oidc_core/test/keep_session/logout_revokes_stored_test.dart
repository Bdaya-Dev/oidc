// logout() deletes the stored session, which may be newer than the one of the
// user on screen. Its tokens are revoked too.

import 'dart:async';

import 'package:oidc_core/oidc_core.dart';
import 'package:test/test.dart';

import 'harness.dart';

final Uri _out = Uri.parse('app://out');

Future<Harness> _signedIn({bool revokes = true, OidcMemoryStore? store}) async {
  final h = Harness(
    Scenario(storedKeys: true, revokeTokensOnLogout: revokes),
    store: store,
  );
  await h.start(OidcInitMode.blockingValidate);
  return h;
}

/// Refuses to write or to remove the session.
class _BrokenStore extends OidcMemoryStore {
  bool refusesWrites = false;
  bool refusesRemovals = false;

  /// While set, reading what the provider sent back waits for it.
  Completer<void>? answers;

  @override
  Future<Set<String>> getAllKeys(
    OidcStoreNamespace namespace, {
    String? managerId,
  }) async {
    if (namespace == OidcStoreNamespace.stateResponse) await answers?.future;
    return super.getAllKeys(namespace, managerId: managerId);
  }

  @override
  Future<void> setMany(
    OidcStoreNamespace namespace, {
    required Map<String, String> values,
    String? managerId,
  }) async {
    if (refusesWrites && namespace == OidcStoreNamespace.secureTokens) {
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
  test('tokens that the provider gives out again are revoked again', () async {
    await withStarted(
      Scenario(storedKeys: true, httpTimeout: null),
      OidcInitMode.blockingValidate,
      (h) async {
        h.signInSubject = 'user-1';
        for (var i = 0; i < 2; i++) {
          await h.signInAsOther();
          h.revoked.clear();
          h.refreshGate = Completer();
          final refreshed = h.manager.refreshToken();
          await h.settle();
          await h.manager.logout();
          h.refreshGate!.complete();
          h.refreshGate = null;
          await refreshed;
          await h.settle();
          expect(h.revoked, ['rt-pw', 'at-pw', 'rt-2', 'at-2']);
        }
      },
    );
  });

  for (final revokes in [true, false]) {
    test('another tab has saved a newer session, revokeTokensOnLogout '
        '${revokes ? 'on' : 'off'}', () async {
      await inFakeTime(() async {
        final h = await _signedIn(revokes: revokes);
        await h.saveInAnotherTab();
        await h.manager.logout(postLogoutRedirectUriOverride: _out);

        expect(h.signedIn, isFalse);
        expect(await h.sessionKept, isFalse);
        expect(
          h.revoked,
          revokes ? ['rt', 'at', 'rt-tab', 'at-tab'] : isEmpty,
        );
        await h.manager.dispose();
      });
    });
  }

  test('the store fails to remove the newer session', () async {
    await inFakeTime(() async {
      final store = _BrokenStore();
      final h = await _signedIn(store: store);
      await h.saveInAnotherTab();
      store.refusesRemovals = true;
      await expectLater(
        h.manager.logout(postLogoutRedirectUriOverride: _out),
        throwsStateError,
      );

      expect(h.signedIn, isFalse);
      expect(h.revoked, ['rt', 'at', 'rt-tab', 'at-tab']);
      await h.manager.dispose();
    });
  });

  test('the stored session is behind, because it could not be saved', () async {
    await inFakeTime(() async {
      final store = _BrokenStore();
      final h = await _signedIn(store: store);
      store.refusesWrites = true;
      try {
        await h.manager.refreshToken();
      } on Object catch (_) {}
      store.refusesWrites = false;
      expect(h.manager.currentUser?.token.refreshToken, 'rt-2');
      expect(await h.storedRefreshToken(), 'rt');
      await h.manager.logout(postLogoutRedirectUriOverride: _out);

      // The refresh token that was replaced is used up.
      expect(h.revoked, contains('rt-2'));
      expect(h.revoked, isNot(contains('rt')));
      expect(h.revoked.toSet(), hasLength(h.revoked.length));
      await h.manager.dispose();
    });
  });

  test('forgetUser() revokes nothing', () async {
    await inFakeTime(() async {
      final h = await _signedIn();
      await h.saveInAnotherTab();
      await h.manager.forgetUser();
      await h.settle();

      expect(await h.sessionKept, isFalse);
      expect(h.revoked, isEmpty);
      await h.manager.dispose();
    });
  });

  group('logout() in the same page on the web:', () {
    /// The page leaves for the provider, after [meanwhile].
    Future<Harness> left({
      bool revokes = true,
      Future<void> Function(Harness h)? meanwhile,
      OidcMemoryStore? store,
    }) async {
      final h = await _signedIn(revokes: revokes, store: store);
      h.manager.web = true;
      h.revocationGate = Completer();
      final loggedOut = h.manager.logout(
        postLogoutRedirectUriOverride: _out,
        options: const OidcPlatformSpecificOptions(
          web: OidcPlatformSpecificOptions_Web(
            navigationMode:
                OidcPlatformSpecificOptions_Web_NavigationMode.samePage,
          ),
        ),
      );
      await Future<void>.delayed(const Duration(seconds: 1));
      await meanwhile?.call(h);
      h.revocationGate!.complete();
      h.revocationGate = null;
      await loggedOut;
      expect(h.signedIn, isTrue);
      final state = h.endSessions.single.state!;
      await h.store.setStateResponseData(
        state: state,
        stateData: '$_out?state=$state',
      );
      return h;
    }

    for (final revokes in [true, false]) {
      test('a refresh ended before the page left, revokeTokensOnLogout '
          '${revokes ? 'on' : 'off'}', () async {
        await inFakeTime(() async {
          final h = await left(
            revokes: revokes,
            meanwhile: (h) => h.manager.refreshToken(),
          );
          expect(await h.storedRefreshToken(), 'rt-2');

          await h.restart(OidcInitMode.blockingValidate);
          expect(h.signedIn, isFalse);
          expect(await h.sessionKept, isFalse);
          expect(h.revoked, revokes ? ['rt', 'at', 'rt-2', 'at-2'] : isEmpty);
          await h.manager.dispose();
        });
      });
    }

    test('init() does not wait for the revocation when the page is '
        'back', () async {
      await inFakeTime(() async {
        final h = await left(meanwhile: (h) => h.manager.refreshToken());
        h.revocationGate = Completer();
        unawaited(h.restart(OidcInitMode.cacheFirst));
        await Future<void>.delayed(const Duration(seconds: 1));
        var started = false;
        unawaited(h.manager.initFuture.then((_) => started = true));
        await Future<void>.delayed(const Duration(seconds: 1));

        expect(started, isTrue);
        expect(h.signedIn, isFalse);
        expect(h.revoked.last, 'rt-2');
        await h.manager.dispose();
      });
    });

    test('the store fails to remove the session when the page is '
        'back', () async {
      await inFakeTime(() async {
        final store = _BrokenStore();
        final h = await left(
          store: store,
          meanwhile: (h) => h.manager.refreshToken(),
        );
        store.refusesRemovals = true;
        await h.restart(OidcInitMode.blockingValidate);

        expect(h.signedIn, isFalse);
        expect(h.revoked, ['rt', 'at', 'rt-2', 'at-2']);
        await h.manager.dispose();
      });
    });

    test('a sign-in while the new page starts stays', () async {
      await inFakeTime(() async {
        final store = _BrokenStore();
        final h = await left(store: store);
        // What the provider sent back isn't read yet.
        store.answers = Completer();
        final restarted = h.restart(OidcInitMode.blockingValidate);
        await Future<void>.delayed(const Duration(seconds: 1));
        final user = await h.signInAsOther();
        expect(user?.token.accessToken, 'at-pw');
        store.answers!.complete();
        await restarted;

        expect(h.manager.currentUser, same(user));
        expect(await h.storedRefreshToken(), 'rt-pw');
        // By the old page, and again for the sign-in of somebody else: the new
        // page doesn't know what the old one did.
        expect(h.revoked, ['rt', 'at', 'rt', 'at']);
        expect(await h.store.getAllKeys(OidcStoreNamespace.state), isEmpty);
        await h.manager.dispose();
      });
    });
  });
}
