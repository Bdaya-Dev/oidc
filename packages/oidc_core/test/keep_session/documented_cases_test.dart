// The cases that the migration page to 6.0 names, and that start_up_rows_test
// doesn't cover.

import 'package:oidc_core/oidc_core.dart';
import 'package:test/test.dart';

import 'harness.dart';

/// Refuses to read the session once [readsLeft] is used up.
class _UnreadableStore extends OidcMemoryStore {
  int? readsLeft;

  @override
  Future<Map<String, String>> getMany(
    OidcStoreNamespace namespace, {
    required Set<String> keys,
    String? managerId,
  }) {
    if (readsLeft case final left?
        when namespace == OidcStoreNamespace.secureTokens) {
      if (left == 0) throw StateError('read');
      readsLeft = left - 1;
    }
    return super.getMany(namespace, keys: keys, managerId: managerId);
  }
}

/// Starts that delete the session.
final Map<String, Scenario Function()> _deleting = {
  'the key that signed the ID token is no longer published': () =>
      Scenario(keys: Keys.rotated),
  'the new ID token of the refresh has a wrong signature': () =>
      Scenario(accessTokenExpired: true, refresh: Refresh.forgedSigner),
  'the access token has expired and there is no refresh token': () =>
      Scenario(accessTokenExpired: true, refreshToken: null),
  'isLoadedTokenAcceptable returns false': () =>
      Scenario(isLoadedTokenAcceptable: (_, _) => false),
};

void main() {
  for (final mode in OidcInitMode.values) {
    for (final MapEntry(key: name, value: scenario) in _deleting.entries) {
      test('deleted: $name (${mode.name})', () async {
        await withStarted(scenario(), mode, (h) async {
          expect(h.signedIn, isFalse);
          expect(await h.sessionKept, isFalse);
          expect(h.manager.keptSession, isNull);
          expect(h.events.whereType<OidcPreLogoutEvent>(), hasLength(1));
        });
      });
    }

    test('a session whose signing key is gone is not refreshed '
        '(${mode.name})', () async {
      await withStarted(Scenario(keys: Keys.rotated), mode, (h) async {
        expect(h.sentRefreshTokens, isEmpty);
      });
    });

    Future<void> endsWithAnError(
      Harness h, {
      required void Function() repair,
      OidcStore? store,
      void Function()? breakIt,
    }) => inFakeTime(() async {
      await h.prepare(mode, secureStore: store);
      breakIt?.call();
      final started = h.manager.init();
      if (mode == OidcInitMode.blockingValidate) {
        await expectLater(started, throwsA(isA<StateError>()));
        await expectLater(
          h.manager.restoreSession(),
          throwsA(isA<StateError>()),
        );
        expect(h.manager.keptSession, isNull);
        repair();
        expect(await h.sessionKept, isTrue);
      } else {
        await started;
        await h.settle();
        expect(
          h.manager.keptSession?.reason,
          OidcStoredSessionKeptReason.checkFailed,
        );
        await expectLater(
          h.manager.restoreSession(),
          throwsA(isA<StateError>()),
        );
        repair();
        expect(await h.sessionKept, isTrue);
        expect((await h.manager.restoreSession())?.uid, 'user-1');
      }
      expect(h.events.whereType<OidcPreLogoutEvent>(), isEmpty);
      await h.manager.dispose();
    });

    test('shouldRemoveInvalidToken throws (${mode.name})', () async {
      final h = Harness(
        Scenario(
          accessTokenExpired: true,
          refresh: Refresh.status503,
          shouldRemoveInvalidToken: (_, _) => throw StateError('app'),
        ),
      );
      await endsWithAnError(h, repair: () => h.scenario.refresh = Refresh.ok);
    });

    test('the store cannot be read (${mode.name})', () async {
      final store = _UnreadableStore();
      await endsWithAnError(
        Harness(Scenario()),
        store: store,
        // The cache-first start reads it twice before its check does.
        breakIt: () =>
            store.readsLeft = mode == OidcInitMode.cacheFirst ? 2 : 0,
        repair: () => store.readsLeft = null,
      );
    });

    test('the store cannot be read at all (${mode.name})', () async {
      await inFakeTime(() async {
        final store = _UnreadableStore();
        final h = Harness(Scenario());
        await h.prepare(mode, secureStore: store);
        store.readsLeft = 0;

        await expectLater(h.manager.init(), throwsA(isA<StateError>()));
        store.readsLeft = null;

        expect(h.events.whereType<OidcStoredSessionKeptEvent>(), isEmpty);
        expect(await h.sessionKept, isTrue);
        await h.manager.dispose();
      });
    });

    test(
      'no discovery document, not even a stored one (${mode.name})',
      () async {
        await inFakeTime(() async {
          final h = Harness(Scenario());
          await h.prepare(mode, withDiscovery: false);

          await expectLater(h.manager.init(), throwsA(anything));
          await expectLater(h.manager.restoreSession(), throwsA(anything));

          expect(h.manager.keptSession, isNull);
          expect(h.events.whereType<OidcStoredSessionKeptEvent>(), isEmpty);
          expect(await h.sessionKept, isTrue);
          await h.manager.dispose();
        });
      },
    );

    test('a cancelled logout() of a kept session deletes it all the same '
        '(${mode.name})', () async {
      await withStarted(Scenario(keys: Keys.connectionError), mode, (h) async {
        expect(h.manager.keptSession, isNotNull);
        h.manager.endSessionError = const OidcException('cancelled');

        await expectLater(
          h.manager.logout(
            postLogoutRedirectUriOverride: Uri.parse('app://out'),
          ),
          throwsA(isA<OidcException>()),
        );

        expect(await h.sessionKept, isFalse);
        expect(h.manager.keptSession, isNull);
        expect(h.revoked, ['rt', 'at']);
      });
    });
  }
}
