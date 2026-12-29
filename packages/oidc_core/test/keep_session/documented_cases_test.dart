// The cases that the migration page to 6.0 names, and that start_up_rows_test
// doesn't cover.

import 'package:oidc_core/oidc_core.dart';
import 'package:test/test.dart';

import 'harness.dart';

/// Refuses to read the session while [broken] is set.
class _UnreadableStore extends OidcMemoryStore {
  bool broken = false;

  @override
  Future<Map<String, String>> getMany(
    OidcStoreNamespace namespace, {
    required Set<String> keys,
    String? managerId,
  }) {
    if (broken && namespace == OidcStoreNamespace.secureTokens) {
      throw StateError('read');
    }
    return super.getMany(namespace, keys: keys, managerId: managerId);
  }
}

/// Starts that delete the session.
final Map<String, Scenario Function()> _deleting = {
  'the signing key is no longer published and there is no refresh token': () =>
      Scenario(keys: Keys.rotated, refreshToken: null),
  'the signing key is no longer published and the refresh brings no ID token':
      () => Scenario(
        keys: Keys.rotated,
        refresh: Refresh.rotatedSigner,
        refreshOmits: {'id_token'},
      ),
  'the ID token has expired and there is no refresh token': () =>
      Scenario(idTokenExpired: true, refreshToken: null),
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

    /// [Harness.manager] starts, tries again and keeps the session for [reason]
    /// each time, until [repair] has run.
    Future<void> keepsUntilRepaired(
      Harness h,
      OidcStoredSessionKeptReason reason, {
      required void Function() repair,
      OidcStore? store,
      void Function()? breakIt,
    }) => inFakeTime(() async {
      await h.prepare(mode, secureStore: store);
      breakIt?.call();
      await h.manager.init();
      await h.settle();
      expect(h.signedIn, isFalse);
      expect(h.kept, [reason]);

      expect(await h.manager.restoreSession(), isNull);
      await h.settle();
      expect(h.kept, [reason, reason]);
      repair();
      expect(await h.sessionKept, isTrue);
      expect((await h.manager.restoreSession())?.uid, 'user-1');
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
      await keepsUntilRepaired(
        h,
        OidcStoredSessionKeptReason.checkFailed,
        repair: () => h.scenario.refresh = Refresh.ok,
      );
    });

    test('the store cannot be read (${mode.name})', () async {
      final store = _UnreadableStore();
      await keepsUntilRepaired(
        Harness(Scenario()),
        OidcStoredSessionKeptReason.storeUnavailable,
        store: store,
        breakIt: () => store.broken = true,
        repair: () => store.broken = false,
      );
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
