import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:oidc_core/oidc_core.dart';
import 'package:oidc_default_store/oidc_default_store.dart';
import 'package:oidc_default_store/src/html_stub.dart'
    if (dart.library.js_interop) 'package:oidc_default_store/src/html_web.dart'
    as html;
import 'package:shared_preferences/shared_preferences.dart';
import 'package:shared_preferences_platform_interface/in_memory_shared_preferences_async.dart';
import 'package:shared_preferences_platform_interface/shared_preferences_async_platform_interface.dart';

import 'support/two_tabs.dart';

const _session = OidcStoreNamespace.session;

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUp(() {
    SharedPreferences.setMockInitialValues({});
    SharedPreferencesAsyncPlatform.instance =
        InMemorySharedPreferencesAsync.empty();
    Tab.reset();
  });

  Future<OidcDefaultStore> newStore({
    OidcDefaultStoreWebSessionManagementLocation location =
        OidcDefaultStoreWebSessionManagementLocation.sessionStorage,
  }) async {
    // .insecure(): only the session namespace is under test, and the strict
    // default needs the real encrypted web store, which the VM doesn't have.
    final store = OidcDefaultStore.insecure(
      webSessionManagementLocation: location,
    )..testIsWeb = true;
    await store.init();
    return store;
  }

  group('session index is scoped to the tab that holds the values', () {
    test('a removeMany in one tab does not drop the other tab keys', () async {
      final tabA = Tab();
      final tabB = Tab();
      final store = await newStore();

      // Both tabs hold the same key, as they do with a real session.
      tabA.activate();
      await store.setMany(_session, values: {'user': 'a', 'a-only': '1'});
      tabB.activate();
      await store.setMany(_session, values: {'user': 'b'});

      tabA.activate();
      await store.removeMany(_session, keys: {'user'});
      expect(await store.getAllKeys(_session), {'a-only'});

      tabB.activate();
      expect(await store.get(_session, key: 'user'), 'b');
      expect(await store.getAllKeys(_session), {'user'});
    });

    test('keys of a closed tab do not leak into later tabs', () async {
      final store = await newStore();
      final closed = Tab()..activate();
      await store.setMany(_session, values: {'old1': '1', 'old2': '2'});
      closed.close();

      Tab().activate();
      expect(await store.getAllKeys(_session), isEmpty);
      await store.set(_session, key: 'fresh', value: 'x');
      expect(await store.getAllKeys(_session), {'fresh'});
    });

    test('keeps a per-manager index per tab', () async {
      final store = await newStore();
      final tabA = Tab()..activate();
      await store.setMany(_session, values: {'user': 'a'}, managerId: 'm');
      final tabB = Tab()..activate();
      await store.setMany(_session, values: {'user': 'b'}, managerId: 'm');
      tabA.activate();
      await store.removeMany(_session, keys: {'user'}, managerId: 'm');
      tabB.activate();
      expect(await store.getAllKeys(_session, managerId: 'm'), {'user'});
    });

    test('localStorage location keeps the shared index', () async {
      final store = await newStore(
        location: OidcDefaultStoreWebSessionManagementLocation.localStorage,
      );
      Tab().activate();
      await store.setMany(_session, values: {'k': '1'});
      Tab().activate();
      expect(await store.getAllKeys(_session), {'k'});
      expect(await store.get(_session, key: 'k'), '1');
    });

    test('other namespaces keep their shared localStorage index', () async {
      final store = await newStore();
      Tab().activate();
      await store.setMany(OidcStoreNamespace.state, values: {'s': '1'});
      Tab().activate();
      expect(await store.getAllKeys(OidcStoreNamespace.state), {'s'});
    });
  });

  group('migration of the legacy localStorage session index', () {
    test('an upgraded open tab keeps the keys it holds, per manager, and drops '
        'the shared entries on the first read', () async {
      // State written by the previous version: values in this tab's
      // sessionStorage, the index in the shared localStorage, including a
      // key that only a closed tab ever held.
      Tab().activate();
      html.window.sessionStorage
        ..setItem('oidc.session.user', 'u')
        ..setItem('oidc.m.session.mkey', 'mu')
        ..setItem('oidc.session.', 'empty key')
        ..setItem('other.session.foreign', 'f')
        ..setItem('unrelated', 'x');
      html.window.localStorage
        ..setItem('oidc.keys.session', jsonEncode(['user', 'gone']))
        ..setItem('oidc.m.keys.session', jsonEncode(['mkey']));

      final store = await newStore();
      expect(await store.getAllKeys(_session), {'user'});
      expect(html.window.localStorage.getItem('oidc.keys.session'), isNull);
      expect(await store.getAllKeys(_session, managerId: 'm'), {'mkey'});
      expect(html.window.localStorage.getItem('oidc.m.keys.session'), isNull);
    });

    test(
      'a second tab upgraded after the first still finds its keys',
      () async {
        final tabA = Tab()..activate();
        html.window.sessionStorage.setItem('oidc.session.user', 'a');
        final tabB = Tab()..activate();
        html.window.sessionStorage.setItem('oidc.session.user', 'b');
        html.window.localStorage.setItem(
          'oidc.keys.session',
          jsonEncode(['user']),
        );

        final store = await newStore();
        tabA.activate();
        expect(await store.getAllKeys(_session), {'user'});
        tabB.activate();
        expect(await store.getAllKeys(_session), {'user'});
        await store.removeMany(_session, keys: {'user'});
        expect(await store.getAllKeys(_session), isEmpty);
        tabA.activate();
        expect(await store.getAllKeys(_session), {'user'});
      },
    );

    test('merges legacy keys into an index the tab already has', () async {
      Tab().activate();
      html.window.sessionStorage
        ..setItem('oidc.session.old', 'o')
        ..setItem('oidc.session.new', 'n')
        ..setItem('oidc.keys.session', jsonEncode(['new', 'ghost']));
      html.window.localStorage.setItem(
        'oidc.keys.session',
        jsonEncode(['old']),
      );

      final store = await newStore();
      // `ghost` has no value but was in the tab's own index: it is kept.
      expect(await store.getAllKeys(_session), {'old', 'new', 'ghost'});
      expect(html.window.localStorage.getItem('oidc.keys.session'), isNull);
    });

    test('writing keys leaves no session index in localStorage', () async {
      Tab().activate();
      final store = await newStore();
      await store.setMany(_session, values: {'k': '1'});
      expect(html.window.localStorage.getItem('oidc.keys.session'), isNull);
      await store.removeMany(_session, keys: {'k'});
      expect(html.window.localStorage.getItem('oidc.keys.session'), isNull);
    });

    test('does not touch the shared index when sessions live in '
        'localStorage', () async {
      html.window.localStorage.setItem('oidc.keys.session', jsonEncode(['k']));
      final store = await newStore(
        location: OidcDefaultStoreWebSessionManagementLocation.localStorage,
      );
      expect(await store.getAllKeys(_session), {'k'});
      expect(html.window.localStorage.getItem('oidc.keys.session'), isNotNull);
    });
  });
}
