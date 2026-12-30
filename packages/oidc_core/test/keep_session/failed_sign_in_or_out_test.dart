// A sign-in or a logout() that fails while start-up is still checking the
// stored session leaves the check to end what it began: the restored user is
// verified, or signed out.

import 'dart:async';

import 'package:oidc_core/oidc_core.dart';
import 'package:test/test.dart';

import 'harness.dart';

/// Can hold or refuse the writes of the session, and refuse to delete it.
class _Store extends OidcMemoryStore {
  bool failWrites = false;
  bool failDeletes = false;
  Completer<void>? writeGate;

  @override
  Future<void> setMany(
    OidcStoreNamespace namespace, {
    required Map<String, String> values,
    String? managerId,
  }) async {
    if (namespace == OidcStoreNamespace.secureTokens) {
      final fails = failWrites;
      await writeGate?.future;
      if (fails) throw StateError('write');
    }
    await super.setMany(namespace, values: values, managerId: managerId);
  }

  @override
  Future<void> removeMany(
    OidcStoreNamespace namespace, {
    required Set<String> keys,
    String? managerId,
  }) async {
    if (failDeletes && namespace == OidcStoreNamespace.secureTokens) {
      throw StateError('delete');
    }
    await super.removeMany(namespace, keys: keys, managerId: managerId);
  }
}

/// A cache-first start whose check waits for the keys. No later request for
/// them waits.
Future<(Harness, _Store, Completer<void>)> _checking({
  required bool signatureOk,
}) async {
  final store = _Store();
  final h = Harness(Scenario(storedSigner: signatureOk ? null : forgedKey));
  final gate = h.keysGate = Completer();
  await h.prepare(OidcInitMode.cacheFirst, secureStore: store);
  await h.manager.init();
  await Future<void>.delayed(const Duration(seconds: 1));
  expect(h.requests, contains('GET /jwks'));
  expect(h.manager.currentUser?.keystore, isNull);
  h.keysGate = null;
  return (h, store, gate);
}

Future<void> _endCheck(Harness h, Completer<void> gate) async {
  gate.complete();
  await h.settle();
}

/// With a redirect URI, logout() waits for what the browser page ends with.
Future<void> _logout(Harness h) =>
    h.manager.logout(postLogoutRedirectUriOverride: Uri.parse('app://out'));

/// The check has decided: a verified user, or nobody and nothing stored.
Future<void> _expectDecided(Harness h, {required bool signatureOk}) async {
  if (signatureOk) {
    expect(h.manager.currentUser?.uid, 'user-1');
    expect(h.manager.currentUser?.keystore, isNotNull);
    expect(await h.sessionKept, isTrue);
  } else {
    expect(h.signedIn, isFalse);
    expect(await h.sessionKept, isFalse);
    expect(h.events.whereType<OidcPreLogoutEvent>(), hasLength(1));
  }
  expect(h.manager.keptSession, isNull);
}

const _cancelled = OidcException('cancelled');

void main() {
  for (final signatureOk in [true, false]) {
    final signature = signatureOk ? 'a good signature' : 'a wrong signature';

    group('with $signature, the check goes on after', () {
      test('a logout() that the user cancels', () async {
        await inFakeTime(() async {
          final (h, _, gate) = await _checking(signatureOk: signatureOk);
          h.manager.endSessionError = _cancelled;

          await expectLater(_logout(h), throwsA(same(_cancelled)));
          await _endCheck(h, gate);

          await _expectDecided(h, signatureOk: signatureOk);
          await h.manager.dispose();
        });
      });

      test('a logout() cancelled after the check has ended', () async {
        await inFakeTime(() async {
          final (h, _, gate) = await _checking(signatureOk: signatureOk);
          h.manager
            ..endSessionError = _cancelled
            ..endSessionGate = Completer();
          final loggedOut = expectLater(
            _logout(h),
            throwsA(same(_cancelled)),
          );
          await Future<void>.delayed(const Duration(seconds: 1));
          await _endCheck(h, gate);
          h.manager.endSessionGate!.complete();
          await loggedOut;

          await _expectDecided(h, signatureOk: signatureOk);
          await h.manager.dispose();
        });
      });

      test('a sign-in that cannot be saved', () async {
        await inFakeTime(() async {
          final (h, store, gate) = await _checking(signatureOk: signatureOk);
          store.failWrites = true;
          await expectLater(h.signInAsOther(), throwsA(isA<StateError>()));
          store.failWrites = false;
          await _endCheck(h, gate);

          await _expectDecided(h, signatureOk: signatureOk);
          await h.manager.dispose();
        });
      });
    });
  }

  test('a cancelled logout() ends a sign-in that was being saved', () async {
    await inFakeTime(() async {
      final store = _Store();
      final h = Harness(Scenario())..signInSubject = 'user-1';
      await h.prepare(OidcInitMode.blockingValidate, secureStore: store);
      await h.manager.init();
      h.manager.endSessionError = _cancelled;
      final gate = store.writeGate = Completer();
      final signedIn = h.signInAsOther();
      await Future<void>.delayed(const Duration(seconds: 1));

      await expectLater(_logout(h), throwsA(same(_cancelled)));
      gate.complete();

      expect(await signedIn, isNull);
      await h.settle();
      // The user from before stays signed in, and their session is stored.
      expect(h.manager.currentUser?.token.accessToken, 'at');
      expect(await h.storedRefreshToken(), 'rt');
      await h.manager.dispose();
    });
  });

  test('a cancelled logout() ends a sign-in whose request was under '
      'way', () async {
    await inFakeTime(() async {
      final h = Harness(Scenario())
        ..signInSubject = 'user-1'
        ..signInGate = Completer();
      await h.start(OidcInitMode.blockingValidate);
      h.manager.endSessionError = _cancelled;
      final signedIn = h.signInAsOther().then<Object?>(
        (user) => user,
        onError: (Object _) => null,
      );
      await Future<void>.delayed(const Duration(seconds: 1));

      await expectLater(_logout(h), throwsA(same(_cancelled)));
      h.signInGate!.complete();

      expect(await signedIn, isNull);
      await h.settle();
      // The user from before stays signed in.
      expect(h.manager.currentUser?.token.accessToken, 'at');
      expect(await h.storedRefreshToken(), 'rt');
      await h.manager.dispose();
    });
  });

  test('a logout() that goes through ends the check', () async {
    await inFakeTime(() async {
      final (h, _, gate) = await _checking(signatureOk: true);

      await _logout(h);
      await _endCheck(h, gate);

      expect(h.signedIn, isFalse);
      expect(await h.sessionKept, isFalse);
      expect(h.manager.keptSession, isNull);
      expect(h.events.whereType<OidcPreLogoutEvent>(), hasLength(1));
      await h.manager.dispose();
    });
  });

  test('a cancelled logout() keeps what a refresh got meanwhile', () async {
    await inFakeTime(() async {
      final h = Harness(Scenario())..rotating = true;
      await h.start(OidcInitMode.blockingValidate);
      h
        ..manager.endSessionError = _cancelled
        ..refreshGate = Completer();
      final refreshed = h.manager.refreshToken();
      await Future<void>.delayed(const Duration(seconds: 1));
      await expectLater(_logout(h), throwsA(same(_cancelled)));
      h.refreshGate!.complete();
      h.refreshGate = null;

      expect((await refreshed)?.token.accessToken, 'at-2');
      expect(await h.storedRefreshToken(), 'rt-2');
      expect(h.revoked, isNot(contains('rt-2')));
      await h.manager.dispose();
    });
  });

  test(
    'a sign-in that cannot be saved leaves the kept session reported',
    () async {
      await inFakeTime(() async {
        final store = _Store();
        final h = Harness(
          Scenario(
            refresh: Refresh.status503,
            accessTokenExpired: true,
            storedKeys: true,
          ),
        );
        await h.prepare(OidcInitMode.blockingValidate, secureStore: store);
        await h.manager.init();
        final kept = h.manager.keptSession;
        expect(kept, isNotNull);

        store.failWrites = true;
        await expectLater(h.signInAsOther(), throwsA(isA<StateError>()));

        expect(h.manager.keptSession, same(kept));
        expect(await h.storedRefreshToken(), 'rt');
        await h.manager.dispose();
      });
    },
  );

  test('a session that cannot be deleted stays reported', () async {
    await inFakeTime(() async {
      final store = _Store();
      final h = Harness(Scenario(keys: Keys.connectionError));
      await h.prepare(OidcInitMode.blockingValidate, secureStore: store);
      await h.manager.init();
      store.failDeletes = true;

      await expectLater(h.manager.forgetUser(), throwsA(isA<StateError>()));

      expect(h.manager.keptSession, isNotNull);
      await h.manager.dispose();
    });
  });

  test('a forgetUser() that fails leaves nobody without keys', () async {
    await inFakeTime(() async {
      final (h, store, gate) = await _checking(signatureOk: false);
      store.failDeletes = true;
      await expectLater(h.manager.forgetUser(), throwsA(isA<StateError>()));
      await _endCheck(h, gate);

      expect(h.signedIn, isFalse);
      await h.manager.dispose();
    });
  });

  test('the check does not write over a sign-in that is being saved', () async {
    await inFakeTime(() async {
      final store = _Store();
      final h = Harness(Scenario(accessTokenExpired: true, storedKeys: true))
        ..refreshGate = Completer();
      await h.prepare(OidcInitMode.cacheFirst, secureStore: store);
      await h.manager.init();
      await Future<void>.delayed(const Duration(seconds: 1));

      store.writeGate = Completer();
      final signedIn = h.signInAsOther();
      await Future<void>.delayed(const Duration(seconds: 1));
      h.refreshGate!.complete();
      await Future<void>.delayed(const Duration(seconds: 1));
      store.writeGate!.complete();
      store.writeGate = null;

      expect((await signedIn)?.uid, 'user-2');
      await h.settle();
      expect(h.manager.currentUser?.uid, 'user-2');
      expect(await h.storedRefreshToken(), 'rt-pw');
      expect(h.users.last?.uid, 'user-2');
      expect(h.revoked, unorderedEquals(['rt', 'at', 'rt-2', 'at-2']));
      await h.manager.dispose();
    });
  });

  test('a token that expires does not delete a sign-in that is being '
      'saved', () async {
    await inFakeTime(seconds: 5000, () async {
      final store = _Store();
      // Without a refresh token, an expired token ends the session.
      final h = Harness(Scenario(refreshToken: null))..signInSubject = 'user-1';
      await h.prepare(OidcInitMode.blockingValidate, secureStore: store);
      await h.manager.init();
      await Future<void>.delayed(const Duration(minutes: 59, seconds: 50));
      expect(h.events.whereType<OidcTokenExpiredEvent>(), isEmpty);

      final gate = store.writeGate = Completer();
      final signedIn = h.signInAsOther();
      await Future<void>.delayed(const Duration(seconds: 30));
      expect(h.events.whereType<OidcTokenExpiredEvent>(), hasLength(1));
      store.writeGate = null;
      gate.complete();

      expect((await signedIn)?.token.accessToken, 'at-pw');
      await h.settle();
      expect(h.manager.currentUser?.token.accessToken, 'at-pw');
      expect(await h.storedRefreshToken(), 'rt-pw');
      await h.manager.dispose();
    });
  });
}
