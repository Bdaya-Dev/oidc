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
const _tokens = OidcStoreNamespace.secureTokens;
const _key = 'currentToken';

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

  // An operation on values can wait for code of the app, which can use another
  // store. Those don't take turns.
  test('a storage of the app can read from another store', () async {
    await first.set(_tokens, key: _key, value: 'token');
    final store = OidcDefaultStore(secureStorageInstance: _Moving(first));
    await store.init();

    expect(await store.get(_tokens, key: _key), 'token');
  }, timeout: const Timeout(Duration(seconds: 10)));

  test('a call that never ends holds up no other store', () async {
    final stuck = OidcDefaultStore(secureStorageInstance: _Stuck());
    await stuck.init();
    stuck.get(_tokens, key: _key).ignore();
    await pumpEventQueue();

    await second.set(_tokens, key: _key, value: 'token');

    expect(await second.get(_tokens, key: _key), 'token');
  }, timeout: const Timeout(Duration(seconds: 10)));
}

/// The storage of an app that moves a session over from [old] when it is asked
/// for it.
class _Moving implements OidcSecureStorage {
  _Moving(this.old);

  final OidcDefaultStore old;
  final values = <String, String>{};

  @override
  Future<String?> read(String name) async =>
      values[name] ??
      await old.get(_tokens, key: name.substring('oidc.secureTokens.'.length));

  @override
  Future<void> write(String name, String value) async => values[name] = value;

  @override
  Future<void> delete(String name) async => values.remove(name);
}

/// Its calls never end.
class _Stuck implements OidcSecureStorage {
  @override
  Future<String?> read(String name) => Completer<String?>().future;

  @override
  Future<void> write(String name, String value) => Completer<void>().future;

  @override
  Future<void> delete(String name) => Completer<void>().future;
}
