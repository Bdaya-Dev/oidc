// A sign-in or a sign-out while init() is still using the stored session wins
// over it, in both start modes.

import 'dart:async';

import 'package:oidc_core/oidc_core.dart';
import 'package:test/test.dart';

import 'harness.dart';

/// Holds a delete of the session, or the read of one that is started locally.
class _GatedStore extends OidcMemoryStore {
  Completer<void>? deleteGate;
  Completer<void>? readGate;

  @override
  Future<void> removeMany(
    OidcStoreNamespace namespace, {
    required Set<String> keys,
    String? managerId,
  }) async {
    if (namespace == OidcStoreNamespace.secureTokens) {
      await deleteGate?.future;
    }
    await super.removeMany(namespace, keys: keys, managerId: managerId);
  }

  @override
  Future<Map<String, String>> getMany(
    OidcStoreNamespace namespace, {
    required Set<String> keys,
    String? managerId,
  }) async {
    final found = await super.getMany(
      namespace,
      keys: keys,
      managerId: managerId,
    );
    // The read of the whole session, whose result is out of date when the gate
    // opens.
    if (keys.contains(OidcConstants_Store.currentUserInfo)) {
      await readGate?.future;
    }
    return found;
  }
}

/// How the start would end if nothing happened meanwhile.
const _endings = <String, Scenario Function()>{
  'signed in': Scenario.new,
  'deleted': _forged,
  'kept': _keysDown,
  'kept by the refresh': _refreshDown,
};

Scenario _forged() => Scenario(storedSigner: forgedKey);

Scenario _keysDown() => Scenario(keys: Keys.connectionError);

Scenario _refreshDown() =>
    Scenario(refresh: Refresh.status503, accessTokenExpired: true);

void main() {
  test('the endings, when nothing happens meanwhile', () async {
    final found = <String, String>{};
    for (final MapEntry(key: ending, value: scenario) in _endings.entries) {
      await withStarted(scenario(), OidcInitMode.blockingValidate, (h) async {
        found[ending] = h.signedIn
            ? 'signed in'
            : h.manager.keptSession != null && await h.sessionKept
            ? 'kept'
            : 'deleted';
      });
    }
    expect(found, {
      for (final ending in _endings.keys)
        ending: ending.startsWith('kept') ? 'kept' : ending,
    });
  });

  for (final MapEntry(key: ending, value: scenario) in _endings.entries) {
    for (final MapEntry(key: name, value: signOut)
        in <String, Future<void> Function(Harness h)>{
          'forgetUser()': (h) => h.manager.forgetUser(),
          'logout()': (h) => h.manager.logout(),
        }.entries) {
      test('blocking start that would end $ending: $name', () async {
        await inFakeTime(() async {
          final h = Harness(scenario())..keysGate = Completer();
          await h.prepare(OidcInitMode.blockingValidate);
          final started = h.manager.init();
          await Future<void>.delayed(const Duration(seconds: 1));

          await signOut(h);
          h.keysGate!.complete();
          await started;
          await h.settle();

          expect(h.signedIn, isFalse);
          expect(await h.sessionKept, isFalse);
          expect(h.manager.keptSession, isNull);
          expect(h.events.whereType<OidcPreLogoutEvent>(), hasLength(1));
          expect(h.events.whereType<OidcStoredSessionKeptEvent>(), isEmpty);
          await h.manager.dispose();
        });
      });
    }

    test('blocking start that would end $ending: a sign-in', () async {
      await inFakeTime(() async {
        final h = Harness(scenario())..refreshGate = Completer();
        final keys = h.keysGate = Completer();
        await h.prepare(OidcInitMode.blockingValidate);
        final started = h.manager.init();
        await Future<void>.delayed(const Duration(seconds: 1));

        // Only the start's own key request waits.
        h.keysGate = null;
        final keysOfStart = h.scenario.keys;
        h.scenario.keys = Keys.ok;
        final user = await h.signInAsOther();
        h.scenario.keys = keysOfStart;
        keys.complete();
        await started;
        await h.settle();

        expect(user?.uid, 'user-2');
        expect(h.manager.currentUser?.uid, 'user-2');
        expect(await h.storedRefreshToken(), 'rt-pw');
        expect(h.manager.keptSession, isNull);
        expect(h.users.map((u) => u?.uid), isNot(contains('user-1')));
        // The session of the earlier user is gone, who never was signed in.
        final replaced = h.events.whereType<OidcPreLogoutEvent>().single;
        expect(replaced.currentUser, isNull);
        expect(replaced.unverifiedSubject, 'user-1');
        await h.manager.dispose();
      });
    });
  }

  test('a start does not use a session that is being deleted', () async {
    await inFakeTime(() async {
      final store = _GatedStore()..deleteGate = Completer();
      final h = Harness(Scenario());
      await h.prepare(OidcInitMode.blockingValidate, secureStore: store);
      final forgotten = h.manager.forgetUser();
      final started = h.manager.init();
      await h.settle();
      store.deleteGate!.complete();
      await forgotten;
      await started;
      await h.settle();

      expect(h.signedIn, isFalse);
      expect(h.users.whereType<OidcUser>(), isEmpty);
      expect(await h.sessionKept, isFalse);
      await h.manager.dispose();
    });
  });

  test('cache-first: forgetUser() before the user is restored', () async {
    await inFakeTime(() async {
      final store = _GatedStore()..readGate = Completer();
      final h = Harness(Scenario());
      await h.prepare(OidcInitMode.cacheFirst, secureStore: store);
      final started = h.manager.init();
      await Future<void>.delayed(const Duration(seconds: 1));
      await h.manager.forgetUser();
      store.readGate!.complete();
      store.readGate = null;
      await started;
      await h.settle();

      expect(h.users.whereType<OidcUser>(), isEmpty);
      expect(h.manager.didInit, isTrue);
      expect(h.manager.keptSession, isNull);
      expect(await h.sessionKept, isFalse);
      await h.manager.dispose();
    });
  });
}
