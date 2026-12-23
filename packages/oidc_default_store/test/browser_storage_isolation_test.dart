@TestOn('browser')
library;

import 'package:flutter_test/flutter_test.dart';
import 'package:oidc_core/oidc_core.dart';
import 'package:oidc_default_store/oidc_default_store.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:shared_preferences_platform_interface/in_memory_shared_preferences_async.dart';
import 'package:shared_preferences_platform_interface/shared_preferences_async_platform_interface.dart';
import 'package:web/web.dart' as web;

// Guards the per-test storage reset in flutter_test_config.dart. The two tests
// run in declaration order in the same page: the first leaves an entry in the
// session namespace's key index (stored in localStorage), exactly like the
// "session namespace ... does not leak into localStorage" test in
// oidc_default_store_web_and_secure_test.dart does. Without the reset, the
// second test reads it back, which is how the "Full test" in
// oidc_default_store_test.dart failed with `Set:['sessionKey']` whenever that
// file happened to run after the web_and_secure file.
void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUp(() {
    SharedPreferences.setMockInitialValues({});
    SharedPreferencesAsyncPlatform.instance =
        InMemorySharedPreferencesAsync.empty();
  });

  test('a test that writes to the real web storage', () async {
    final store = OidcDefaultStore();
    await store.init();
    await store.set(
      OidcStoreNamespace.session,
      key: 'leakedKey',
      value: 'leakedValue',
    );
    expect(web.window.localStorage.length, isNonZero);
    expect(web.window.sessionStorage.length, isNonZero);
  });

  test('the next test starts with empty web storage', () async {
    expect(web.window.localStorage.length, 0);
    expect(web.window.sessionStorage.length, 0);

    final store = OidcDefaultStore();
    await store.init();
    expect(await store.getAllKeys(OidcStoreNamespace.session), isEmpty);
  });
}
