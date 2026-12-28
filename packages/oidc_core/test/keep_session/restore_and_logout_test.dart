// `restoreSession()` tries a kept session again, and `logout()` removes one.

import 'dart:async';

import 'package:oidc_core/oidc_core.dart';
import 'package:test/test.dart';

import 'harness.dart';

/// A kept session: the provider's keys could not be loaded at start-up.
Future<Harness> _waiting([
  OidcInitMode mode = OidcInitMode.blockingValidate,
]) async {
  final h = Harness(Scenario(keys: Keys.connectionError));
  await h.start(mode);
  expect(h.signedIn, isFalse);
  expect(h.manager.keptSession, isNotNull);
  return h;
}

/// A store whose session namespace cannot be read or deleted.
class _UnreadableStore extends OidcMemoryStore {
  @override
  Future<Map<String, String>> getMany(
    OidcStoreNamespace namespace, {
    required Set<String> keys,
    String? managerId,
  }) => namespace == OidcStoreNamespace.secureTokens
      ? throw StateError('locked')
      : super.getMany(namespace, keys: keys, managerId: managerId);

  @override
  Future<void> removeMany(
    OidcStoreNamespace namespace, {
    required Set<String> keys,
    String? managerId,
  }) => namespace == OidcStoreNamespace.secureTokens
      ? throw StateError('locked')
      : super.removeMany(namespace, keys: keys, managerId: managerId);
}

void main() {
  group('restoreSession', () {
    for (final mode in OidcInitMode.values) {
      test('signs in once the keys load (${mode.name})', () async {
        await inFakeTime(() async {
          final h = await _waiting(mode);
          h.scenario.keys = Keys.ok;

          final user = await h.manager.restoreSession();
          await h.settle();

          expect(user?.uid, 'user-1');
          expect(h.signedIn, isTrue);
          expect(h.manager.keptSession, isNull);
          await h.manager.dispose();
        });
      });
    }

    test('returns null and keeps the session while it still fails', () async {
      await inFakeTime(() async {
        final h = await _waiting();

        expect(await h.manager.restoreSession(), isNull);
        expect(await h.manager.restoreSession(), isNull);

        expect(
          h.manager.keptSession?.reason,
          OidcStoredSessionKeptReason.keysUnavailable,
        );
        expect(await h.sessionKept, isTrue);
        await h.manager.dispose();
      });
    });

    test('concurrent calls share one pass', () async {
      await inFakeTime(() async {
        final h = await _waiting();
        h.scenario.keys = Keys.ok;
        h.requests.clear();

        final both = await Future.wait([
          h.manager.restoreSession(),
          h.manager.restoreSession(),
        ]);

        expect(both.map((u) => u?.uid), ['user-1', 'user-1']);
        expect(h.requests.where((r) => r == 'GET /jwks'), hasLength(1));
        await h.manager.dispose();
      });
    });

    test('returns the signed-in user without a request', () async {
      await inFakeTime(() async {
        final h = Harness(Scenario());
        await h.start(OidcInitMode.blockingValidate);
        h.requests.clear();

        expect((await h.manager.restoreSession())?.uid, 'user-1');
        expect(h.requests, isEmpty);
        await h.manager.dispose();
      });
    });

    test('a sign-in while it runs wins', () async {
      await inFakeTime(() async {
        final h = Harness(
          Scenario(
            refresh: Refresh.status503,
            accessTokenExpired: true,
            storedKeys: true,
          ),
        );
        await h.start(OidcInitMode.blockingValidate);
        h.scenario.refresh = Refresh.ok;
        h.refreshGate = Completer();
        final restoring = h.manager.restoreSession();
        await Future<void>.delayed(const Duration(seconds: 1));

        await h.signInAsOther();
        h.refreshGate!.complete();
        await restoring;
        await h.settle();

        expect(h.manager.currentUser?.uid, 'user-2');
        expect(h.users.map((u) => u?.uid), isNot(contains('user-1')));
        expect(await h.storedRefreshToken(), 'rt-pw');
        await h.manager.dispose();
      });
    });

    test('after dispose it returns null and writes nothing', () async {
      await inFakeTime(() async {
        final h = await _waiting();
        h.scenario.keys = Keys.ok;
        final restoring = h.manager.restoreSession();
        await h.manager.dispose();

        await restoring;
        expect(await h.manager.restoreSession(), isNull);
        expect(await h.storedRefreshToken(), 'rt');
      });
    });

    test('before init it throws', () async {
      final h = Harness(Scenario());
      await h.prepare(OidcInitMode.blockingValidate);

      await expectLater(
        h.manager.restoreSession(),
        throwsA(isA<OidcException>()),
      );
    });

    test('after a failed init it throws and keeps nothing to report', () async {
      await inFakeTime(() async {
        final h = Harness(Scenario());
        await h.prepare(OidcInitMode.blockingValidate, withDiscovery: false);
        await expectLater(h.manager.init(), throwsA(anything));

        await expectLater(h.manager.restoreSession(), throwsA(anything));
        expect(h.manager.keptSession, isNull);
        expect(await h.sessionKept, isTrue);
        await h.manager.dispose();
      });
    });
  });

  test('a failed sign-in return leaves the session untouched', () async {
    await inFakeTime(() async {
      final h = Harness(Scenario());
      await h.prepare(OidcInitMode.blockingValidate);
      final state = OidcAuthorizeState(
        redirectUri: Uri.parse('app://cb'),
        extraTokenHeaders: null,
        extraTokenParams: null,
        options: null,
        codeChallenge: 'challenge',
        originalUri: null,
        nonce: 'n',
        clientId: 'client-1',
        managerId: h.manager.id,
      );
      await h.store.setStateData(
        state: state.id,
        stateData: state.toStorageString(),
      );
      await h.store.setStateResponseData(
        state: state.id,
        stateData: 'app://cb?error=access_denied&state=${state.id}',
      );

      await expectLater(h.manager.init(), throwsA(isA<OidcException>()));

      expect(await h.storedRefreshToken(), 'rt');
      expect(h.manager.keptSession, isNull);
      await expectLater(h.manager.restoreSession(), throwsA(anything));

      await h.manager.logout();
      expect(await h.sessionKept, isFalse);
      await h.manager.dispose();
    });
  });

  test(
    'a cancelled sign-in during a retry leaves the retry its result',
    () async {
      await inFakeTime(() async {
        final h = Harness(
          Scenario(
            refresh: Refresh.status503,
            accessTokenExpired: true,
            storedKeys: true,
          ),
        );
        await h.start(OidcInitMode.blockingValidate);
        h.scenario.refresh = Refresh.ok;
        h
          ..refreshGate = Completer()
          ..signInGate = Completer();
        final restoring = h.manager.restoreSession();
        await Future<void>.delayed(const Duration(seconds: 1));
        final signingIn = h.signInAsOther();
        final failure = expectLater(signingIn, throwsA(anything));
        await Future<void>.delayed(const Duration(seconds: 1));

        h.signInGate!.completeError(const OidcException('cancelled'));
        await failure;
        h.refreshGate!.complete();

        expect((await restoring)?.uid, 'user-1');
        expect(await h.storedRefreshToken(), 'rt-2');
        expect(h.revoked, isEmpty);
        await h.manager.dispose();
      });
    },
  );

  test('keptSession stands while a retry is running', () async {
    await inFakeTime(() async {
      final h = Harness(
        Scenario(
          refresh: Refresh.status503,
          accessTokenExpired: true,
          storedKeys: true,
        ),
      );
      await h.start(OidcInitMode.blockingValidate);
      h.refreshGate = Completer();
      final restoring = h.manager.restoreSession();
      await Future<void>.delayed(const Duration(seconds: 1));

      expect(h.manager.keptSession, isNotNull);

      h.refreshGate!.complete();
      await restoring;
      await h.manager.dispose();
    });
  });

  group('logout of a waiting session', () {
    test('deletes it, revokes its tokens and ends the session', () async {
      await inFakeTime(() async {
        final h = await _waiting();

        await h.manager.logout();
        await h.settle();

        expect(await h.sessionKept, isFalse);
        expect(h.manager.keptSession, isNull);
        expect(h.revoked, ['rt', 'at']);
        expect(h.endSessions.single.idTokenHint, isNotNull);
        final event = h.events.whereType<OidcPreLogoutEvent>().single;
        expect(event.unverifiedSubject, 'user-1');
        await h.manager.dispose();
      });
    });

    test('still deletes it when the provider cannot be reached', () async {
      await inFakeTime(() async {
        final h = await _waiting();
        h.revocationFails = true;

        await h.manager.logout();

        expect(await h.sessionKept, isFalse);
        await h.manager.dispose();
      });
    });

    test('does not wait for a retry that is stuck', () async {
      await inFakeTime(() async {
        final h = Harness(
          Scenario(
            refresh: Refresh.status503,
            accessTokenExpired: true,
            storedKeys: true,
          ),
        );
        await h.start(OidcInitMode.blockingValidate);
        h.scenario.refresh = Refresh.ok;
        h.refreshGate = Completer();
        final restoring = h.manager.restoreSession();
        await Future<void>.delayed(const Duration(seconds: 1));

        await h.manager.logout();
        expect(await h.sessionKept, isFalse);

        h.refreshGate!.complete();
        expect(await restoring, isNull);
        await h.settle();
        expect(await h.sessionKept, isFalse);
        expect(h.signedIn, isFalse);
        await h.manager.dispose();
      });
    });

    test('after an init that found no discovery document', () async {
      await inFakeTime(() async {
        final h = Harness(Scenario());
        await h.prepare(OidcInitMode.blockingValidate, withDiscovery: false);
        await expectLater(h.manager.init(), throwsA(anything));
        h.requests.clear();

        await h.manager.logout();

        expect(await h.sessionKept, isFalse);
        expect(h.requests, isEmpty);
        await h.manager.dispose();
      });
    });

    test('throws when the session cannot be deleted', () async {
      await inFakeTime(() async {
        final h = Harness(Scenario());
        final locked = _UnreadableStore();
        await h.prepare(OidcInitMode.blockingValidate, secureStore: locked);
        await expectLater(h.manager.init(), throwsA(anything));

        await expectLater(h.manager.logout(), throwsA(isA<StateError>()));
        await h.manager.dispose();
      });
    });

    test('before init it throws', () async {
      final h = Harness(Scenario());
      await h.prepare(OidcInitMode.blockingValidate);

      await expectLater(h.manager.logout(), throwsA(isA<OidcException>()));
      expect(await h.sessionKept, isTrue);
    });
  });
}
