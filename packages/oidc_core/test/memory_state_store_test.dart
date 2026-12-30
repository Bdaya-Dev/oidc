import 'package:oidc_core/oidc_core.dart';
import 'package:test/test.dart';

void main() {
  group('OidcStore state/stateResponse extensions', () {
    late OidcMemoryStore store;

    setUp(() async {
      store = OidcMemoryStore();
      await store.init();
    });

    test(
      'setStateData/setStateResponseData write to separate namespaces',
      () async {
        await store.setStateData(state: 's1', stateData: 'data1');
        await store.setStateResponseData(state: 's1', stateData: 'resp1');

        expect(await store.getStateData('s1'), 'data1');
        expect(await store.getStateResponseData('s1'), 'resp1');
      },
    );

    test(
      'removeStateResponseData clears ONLY the stateResponse namespace '
      '(regression: previously cleared the state namespace)',
      () async {
        await store.setStateData(state: 's1', stateData: 'data1');
        await store.setStateResponseData(state: 's1', stateData: 'resp1');

        await store.removeStateResponseData('s1');

        // The state-response must be gone...
        expect(await store.getStateResponseData('s1'), isNull);
        // ...but the state data must be untouched.
        expect(await store.getStateData('s1'), 'data1');
      },
    );
  });

  group('OidcState.clearStaleState', () {
    test('an answer without its state is deleted, one with it stays', () async {
      final store = OidcMemoryStore();
      await store.setStateData(
        state: 'open',
        stateData: OidcEndSessionState(
          postLogoutRedirectUri: Uri.parse('app://out'),
          originalUri: null,
          options: null,
        ).toStorageString(),
      );
      await store.setStateResponseData(state: 'open', stateData: 'resp');
      await store.setStateResponseData(state: 'gone', stateData: 'resp');

      await OidcState.clearStaleState(
        store: store,
        age: const Duration(days: 1),
      );

      expect(await store.getAllKeys(OidcStoreNamespace.stateResponse), {
        'open',
      });
    });

    test('a failing verifier delete keeps the state key; a later sweep '
        'finishes the cleanup', () async {
      final store = _SecureRemoveFailingStore();
      await store.setStateData(state: 'old', stateData: 'not-json');
      await store.setStateResponseData(state: 'old', stateData: 'resp');
      await store.setStateCodeVerifier(state: 'old', codeVerifier: 'v');

      store.fail = true;
      for (var i = 0; i < 2; i++) {
        await OidcState.clearStaleState(
          store: store,
          age: const Duration(days: 1),
        );
        expect(await store.getStateData('old'), isNotNull, reason: 'sweep $i');
        expect(await store.getStateCodeVerifier('old'), 'v');
      }

      store.fail = false;
      await OidcState.clearStaleState(
        store: store,
        age: const Duration(days: 1),
      );
      expect(await store.getStateData('old'), isNull);
      expect(await store.getStateResponseData('old'), isNull);
      expect(await store.getStateCodeVerifier('old'), isNull);
    });
  });
}

/// A store whose secureTokens removals fail while [fail] is set.
class _SecureRemoveFailingStore extends OidcMemoryStore {
  bool fail = false;

  @override
  Future<void> removeMany(
    OidcStoreNamespace namespace, {
    required Set<String> keys,
    String? managerId,
  }) async {
    if (fail && namespace == OidcStoreNamespace.secureTokens) {
      throw StateError('the keychain is locked');
    }
    return super.removeMany(namespace, keys: keys, managerId: managerId);
  }
}
