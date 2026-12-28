// The stored copies of the provider's documents are only a cache: a store that
// can't take them doesn't stop the start-up.

import 'package:oidc_core/oidc_core.dart';
import 'package:test/test.dart';

import 'harness.dart';

/// Refuses writes: all of them, or only those of the provider's documents.
class _Store extends OidcMemoryStore {
  bool broken = false;
  bool secureToo = false;

  @override
  Future<void> setMany(
    OidcStoreNamespace namespace, {
    required Map<String, String> values,
    String? managerId,
  }) async {
    if (broken &&
        (secureToo || namespace == OidcStoreNamespace.discoveryDocument)) {
      throw StateError('write');
    }
    return super.setMany(namespace, values: values, managerId: managerId);
  }
}

void main() {
  for (final mode in OidcInitMode.values) {
    for (final withDiscovery in [false, true]) {
      final name =
          '${mode.name}, ${withDiscovery ? 'an old' : 'no'} discovery document '
          'stored';

      Future<(Harness, _Store)> start({required bool secureToo}) async {
        final store = _Store()..secureToo = secureToo;
        final h = Harness(
          Scenario(staleDiscovery: true, discoveryLoads: true),
          store: store,
        );
        await h.prepare(mode, withDiscovery: withDiscovery);
        store.broken = true;
        await h.manager.init();
        await h.settle();
        return (h, store);
      }

      test('$name: the documents cannot be stored', () async {
        await inFakeTime(() async {
          final (h, _) = await start(secureToo: false);
          expect(h.manager.currentUser?.keystore, isNotNull);
          expect(h.manager.keptSession, isNull);
          expect(h.requests, contains('GET /.well-known/openid-configuration'));
          await h.restart(mode);
          expect(h.manager.currentUser?.keystore, isNotNull);
          await h.manager.dispose();
        });
      });

      test('$name: nothing can be stored', () async {
        await inFakeTime(() async {
          final (h, store) = await start(secureToo: true);
          expect(h.signedIn, isFalse);
          expect(
            h.events.whereType<OidcStoredSessionKeptEvent>().single.reason,
            OidcStoredSessionKeptReason.storeWriteFailed,
          );
          expect(await h.sessionKept, isTrue);

          store.broken = false;
          expect(await h.manager.restoreSession(), isNotNull);
          await h.restart(mode);
          expect(h.manager.currentUser?.keystore, isNotNull);
          await h.manager.dispose();
        });
      });
    }
  }
}
