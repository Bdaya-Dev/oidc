// The tests of app_with_plugin_test.dart: the store doesn't use
// flutter_secure_storage itself, and an app can still pass it.
import 'dart:io';

import 'package:flutter/services.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:oidc_core/oidc_core.dart';
import 'package:oidc_default_store/oidc_default_store.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:shared_preferences_platform_interface/in_memory_shared_preferences_async.dart';
import 'package:shared_preferences_platform_interface/shared_preferences_async_platform_interface.dart';

import 'support/app_secure_storage.dart';
import 'support/memory_token_file.dart';

const _tokens = OidcStoreNamespace.secureTokens;

void main() {
  /// What the plugin holds.
  late Map<String, String> values;

  setUp(() {
    values = {};
    final messenger =
        TestWidgetsFlutterBinding.ensureInitialized().defaultBinaryMessenger;
    const channel = MethodChannel(
      'plugins.it_nomads.com/flutter_secure_storage',
    );
    messenger.setMockMethodCallHandler(channel, (call) async {
      final arguments = call.arguments as Map;
      final key = arguments['key'] as String?;
      switch (call.method) {
        case 'read':
          return values[key];
        case 'readAll':
          return {...values};
        case 'write':
          values[key!] = arguments['value'] as String;
        case 'delete':
          values.remove(key);
      }
      return null;
    });
    SharedPreferencesAsyncPlatform.instance =
        InMemorySharedPreferencesAsync.empty();
    SharedPreferences.setMockInitialValues({});
    addTearDown(() => messenger.setMockMethodCallHandler(channel, null));
  });

  test('no file in lib imports the plugin', () {
    final files = [
      for (final file in Directory('lib').listSync(recursive: true))
        if (file is File &&
            file.readAsStringSync().contains('package:flutter_secure_storage'))
          file.uri.pathSegments.last,
    ];
    expect(files, isEmpty);
  });

  group('an app that passes the plugin', () {
    Future<OidcDefaultStore> start(OidcDefaultStore store) async {
      SharedPreferences.resetStatic();
      await store.init();
      return store;
    }

    test('does it with the class in the docs', () {
      final code = File(
        'test/support/app_secure_storage.dart',
      ).readAsStringSync().replaceAll('\r\n', '\n');
      final docs = File(
        '../../docs/oidc-migrating-to-6.md',
      ).readAsStringSync().replaceAll('\r\n', '\n');
      expect(
        docs.contains(code.substring(code.indexOf('class AppSecureStorage'))),
        isTrue,
      );
    });

    test('finds the values of 2.x under their names', () async {
      values = {
        'oidc.secureTokens.currentToken': 'from 2.x',
        'of the app': 'x',
      };
      final store = await start(
        OidcDefaultStore(
          secureStorageInstance: const AppSecureStorage(FlutterSecureStorage()),
        ),
      );
      expect(await store.get(_tokens, key: 'currentToken'), 'from 2.x');
      await store.set(_tokens, key: 'currentToken', value: 'new');
      expect(values, {
        'oidc.secureTokens.currentToken': 'new',
        'of the app': 'x',
      });
      await store.remove(_tokens, key: 'currentToken');
      expect(values, {'of the app': 'x'});
    });

    test('keeps the session once it no longer does', () async {
      const session = {'currentToken': '"token"', 'userInfo': '{}'};
      values = {'of the app': 'x'};
      final before = await start(
        OidcDefaultStore(
          secureStorageInstance: const AppSecureStorage(FlutterSecureStorage()),
        ),
      );
      await before.setMany(_tokens, values: session);
      expect(values, hasLength(3));

      // What the plugin holds is where the store looks for old values.
      final file = MemoryTokenFile(pluginValues: values);
      for (var run = 0; run < 2; run++) {
        final store = await start(OidcDefaultStore()..testTokenFile = file);
        expect(
          await store.getMany(_tokens, keys: session.keys.toSet()),
          session,
        );
      }
      expect(values, {'of the app': 'x'});
    });
  });
}
