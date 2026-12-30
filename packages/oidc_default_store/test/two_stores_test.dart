// An app can have several managers, each with a store of its own.
@TestOn('vm')
library;

import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:oidc_core/oidc_core.dart';
import 'package:oidc_default_store/oidc_default_store.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:shared_preferences_platform_interface/in_memory_shared_preferences_async.dart';
import 'package:shared_preferences_platform_interface/shared_preferences_async_platform_interface.dart';

const _state = OidcStoreNamespace.state;

void main() {
  late OidcDefaultStore first;
  late OidcDefaultStore second;

  setUp(() async {
    SharedPreferences.setMockInitialValues({});
    SharedPreferencesAsyncPlatform.instance =
        InMemorySharedPreferencesAsync.empty();
    first = OidcDefaultStore();
    second = OidcDefaultStore();
    await first.init();
    await second.init();
  });

  test('two stores that add at the same time list both keys', () async {
    await Future.wait([
      first.setMany(_state, values: {'one': '1'}),
      second.setMany(_state, values: {'two': '2'}),
    ]);

    expect(await first.getAllKeys(_state), {'one', 'two'});
  });

  test('a key added while another store removes one stays listed', () async {
    await first.setMany(_state, values: {'one': '1'});

    await Future.wait([
      first.removeMany(_state, keys: {'one'}),
      second.setMany(_state, values: {'two': '2'}),
    ]);

    expect(await first.getAllKeys(_state), {'two'});
  });

  test('an operation that never ends can be left behind by a test', () async {
    final stuck = OidcDefaultStore(secureStorageInstance: _HangingStorage());
    await stuck.init();
    stuck
        .setMany(OidcStoreNamespace.secureTokens, values: {'one': '1'})
        .ignore();
    await pumpEventQueue();

    OidcDefaultStore.resetTurnsForTesting();

    await second.setMany(OidcStoreNamespace.secureTokens, values: {'one': '2'});
  });
}

/// Its writes never end.
class _HangingStorage implements OidcSecureStorage {
  @override
  Future<String?> read(String name) async => null;

  @override
  Future<void> write(String name, String value) => Completer<void>().future;

  @override
  Future<void> delete(String name) async {}
}
