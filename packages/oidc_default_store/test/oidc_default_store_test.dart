// ignore_for_file: prefer_const_constructors

import 'package:flutter_test/flutter_test.dart';
import 'package:oidc_core/oidc_core.dart';
import 'package:oidc_default_store/oidc_default_store.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:shared_preferences_platform_interface/in_memory_shared_preferences_async.dart';
import 'package:shared_preferences_platform_interface/shared_preferences_async_platform_interface.dart';

import 'support/memory_token_file.dart';
import 'support/web_storage.dart';

// These tests use test(), not testWidgets(): none of them builds a widget,
// and on the web init() awaits IndexedDB and WebCrypto, which never
// complete inside testWidgets' fake-async zone.
void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  group('OidcDefaultStore', () {
    // Suites share one browser page under `--platform chrome`, in a run-dependent
    // order, so start from and leave behind empty storage.
    setUp(clearBrowserStorage);
    tearDown(clearBrowserStorage);

    setUp(() {
      // The default (non-injected) backend is now SharedPreferencesAsync, so
      // register an in-memory async platform alongside the legacy mock.
      SharedPreferences.setMockInitialValues({});
      SharedPreferencesAsyncPlatform.instance =
          InMemorySharedPreferencesAsync.empty();
    });
    test('can be instantiated', () {
      expect(OidcDefaultStore(), isNotNull);
    });

    test('per-managerId key index survives multiple writes (register reads the '
        'managerId bucket, not the null bucket)', () async {
      final store = OidcDefaultStore()..testTokenFile = MemoryTokenFile();
      await store.init();
      const ns = OidcStoreNamespace.state;
      const managerId = 'mgrA';
      await store.setMany(ns, values: {'k1': 'v1'}, managerId: managerId);
      // A SEPARATE write for the SAME manager must not drop the previously
      // registered key. Before the fix, _registerKeyForNamespace read the
      // default (null) bucket instead of the managerId bucket, so this second
      // write overwrote the index with just {k2}, orphaning k1.
      await store.setMany(ns, values: {'k2': 'v2'}, managerId: managerId);
      final keys = await store.getAllKeys(ns, managerId: managerId);
      expect(keys, containsAll(<String>['k1', 'k2']));
    });

    final storeConfigs = [
      OidcDefaultStore()..testTokenFile = MemoryTokenFile(),
      OidcDefaultStore(
        webSessionManagementLocation:
            OidcDefaultStoreWebSessionManagementLocation.localStorage,
      )..testTokenFile = MemoryTokenFile(),
      OidcDefaultStore.insecure(),
      OidcDefaultStore.insecure(
        webSessionManagementLocation:
            OidcDefaultStoreWebSessionManagementLocation.localStorage,
      ),
    ];
    for (final store in storeConfigs) {
      test('Full test', () async {
        // final store = OidcDefaultStore();

        expect(store.didInit, false);
        await store.init();
        expect(store.didInit, true);
        const goldenValues = {'k1': 'v1', 'k2': 'v2'};
        for (final namespace in OidcStoreNamespace.values) {
          var allKeys = await store.getAllKeys(namespace);
          expect(allKeys, isEmpty);

          await store.setMany(namespace, values: goldenValues);
          allKeys = await store.getAllKeys(namespace);
          expect(allKeys, goldenValues.keys);

          var allValues = await store.getMany(
            namespace,
            keys: {...allKeys, 'k3'},
          );
          expect(allValues, allOf(hasLength(2), equals(goldenValues)));

          //test single entry methods.
          await expectLater(
            store.set(namespace, key: 'k1', value: 'nnv1'),
            completes,
          );
          await expectLater(
            store.get(namespace, key: 'k1'),
            completion('nnv1'),
          );
          await expectLater(store.remove(namespace, key: 'k1'), completes);
          await expectLater(store.get(namespace, key: 'k1'), completion(null));
          //test remove many.
          await store.removeMany(namespace, keys: allKeys);
          allValues = await store.getMany(namespace, keys: allKeys);
          expect(allValues, isEmpty);
        }
      });
    }
  });
}
