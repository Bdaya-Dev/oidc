// The REAL Windows/Linux shared_preferences implementations, pointed at a temp
// dir. There the legacy and async APIs share ONE shared_preferences.json, each
// with its own write-back cache that is loaded once, so a legacy write after an
// async write silently erases the async data. These tests make sure the secure
// store never does that.
// ignore_for_file: depend_on_referenced_packages, deprecated_member_use
@TestOn('vm')
library;

import 'dart:convert';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:oidc_core/oidc_core.dart';
import 'package:oidc_default_store/oidc_default_store.dart';
import 'package:path_provider_linux/path_provider_linux.dart';
import 'package:path_provider_windows/path_provider_windows.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:shared_preferences_linux/shared_preferences_linux.dart';
import 'package:shared_preferences_platform_interface/shared_preferences_async_platform_interface.dart';
import 'package:shared_preferences_platform_interface/shared_preferences_platform_interface.dart';
import 'package:shared_preferences_windows/shared_preferences_windows.dart';

class _WindowsDir extends PathProviderWindows {
  _WindowsDir(this.dir);
  final String dir;
  @override
  Future<String?> getApplicationSupportPath() async => dir;
}

class _LinuxDir extends PathProviderLinux {
  _LinuxDir(this.dir);
  final String dir;
  @override
  Future<String?> getApplicationSupportPath() async => dir;
}

class _MapSecureStorage extends FlutterSecureStorage {
  final Map<String, String> data = {};

  @override
  Future<String?> read({
    required String key,
    AppleOptions? iOptions,
    AndroidOptions? aOptions,
    LinuxOptions? lOptions,
    WebOptions? webOptions,
    AppleOptions? mOptions,
    WindowsOptions? wOptions,
  }) async => data[key];

  @override
  Future<void> write({
    required String key,
    required String? value,
    AppleOptions? iOptions,
    AndroidOptions? aOptions,
    LinuxOptions? lOptions,
    WebOptions? webOptions,
    AppleOptions? mOptions,
    WindowsOptions? wOptions,
  }) async => data[key] = value!;

  @override
  Future<void> delete({
    required String key,
    AppleOptions? iOptions,
    AndroidOptions? aOptions,
    LinuxOptions? lOptions,
    WebOptions? webOptions,
    AppleOptions? mOptions,
    WindowsOptions? wOptions,
  }) async => data.remove(key);
}

void _installWindows(String dir) {
  SharedPreferencesStorePlatform.instance = SharedPreferencesWindows()
    ..pathProvider = _WindowsDir(dir);
  SharedPreferencesAsyncPlatform.instance = SharedPreferencesAsyncWindows()
    ..pathProvider = _WindowsDir(dir);
}

void _installLinux(String dir) {
  SharedPreferencesStorePlatform.instance = SharedPreferencesLinux()
    ..pathProvider = _LinuxDir(dir);
  SharedPreferencesAsyncPlatform.instance = SharedPreferencesAsyncLinux()
    ..pathProvider = _LinuxDir(dir);
}

void main() {
  const tokens = OidcStoreNamespace.secureTokens;

  final platforms = <String, (TargetPlatform, void Function(String))>{
    'Windows': (TargetPlatform.windows, _installWindows),
    'Linux': (TargetPlatform.linux, _installLinux),
  };

  for (final MapEntry(key: name, value: (platform, install))
      in platforms.entries) {
    group('shared shared_preferences.json on $name', () {
      late Directory dir;
      late _MapSecureStorage secure;

      Map<String, Object?> disk() =>
          (jsonDecode(
                    File(
                      '${dir.path}/shared_preferences.json',
                    ).readAsStringSync(),
                  )
                  as Map)
              .cast();

      /// Seeds a plaintext copy written by a pre-1.1.0 store (legacy API, so
      /// under the `flutter.` prefix), then drops the legacy write-back cache
      /// as a fresh app launch would.
      Future<void> seedLegacyPlaintext(Map<String, String> values) async {
        final legacy = await SharedPreferences.getInstance();
        for (final e in values.entries) {
          await legacy.setString(e.key, e.value);
        }
        SharedPreferences.resetStatic();
      }

      setUp(() {
        dir = Directory.systemTemp.createTempSync('oidc_shared_file_');
        install(dir.path);
        SharedPreferences.resetStatic();
        debugDefaultTargetPlatformOverride = platform;
        secure = _MapSecureStorage();
      });

      tearDown(() {
        debugDefaultTargetPlatformOverride = null;
        dir.deleteSync(recursive: true);
      });

      OidcDefaultStore newStore() =>
          OidcDefaultStore.secure(secureStorageInstance: secure);

      test('a secure write keeps async-written data and clears the legacy '
          'plaintext copy', () async {
        await seedLegacyPlaintext({'oidc.secureTokens.access_token': 'old'});
        expect(disk()['flutter.oidc.secureTokens.access_token'], 'old');

        final store = newStore();
        await store.init();
        await store.set(OidcStoreNamespace.state, key: 's1', value: 'state-1');
        await SharedPreferencesAsync().setString('app.setting', 'x');
        await store.set(tokens, key: 'access_token', value: 'new');

        final d = disk();
        expect(d['oidc.state.s1'], 'state-1');
        expect(d['app.setting'], 'x');
        expect(d['oidc.__oidc_async_migration_done'], isTrue);
        expect(
          d.containsKey('flutter.oidc.secureTokens.access_token'),
          isFalse,
        );
        expect(d.containsKey('oidc.secureTokens.access_token'), isFalse);
        expect(secure.data['oidc.secureTokens.access_token'], 'new');
      });

      test('a secure removal keeps async-written data', () async {
        final store = newStore();
        await store.init();
        await store.set(tokens, key: 'access_token', value: 'v');
        await store.set(OidcStoreNamespace.state, key: 's1', value: 'state-1');
        await SharedPreferencesAsync().setString('app.setting', 'x');

        await store.remove(tokens, key: 'access_token');

        final d = disk();
        expect(d['oidc.state.s1'], 'state-1');
        expect(d['app.setting'], 'x');
        expect(secure.data, isEmpty);
      });

      test('migrating a plaintext token keeps async data and removes both '
          'plaintext copies', () async {
        await seedLegacyPlaintext({'oidc.secureTokens.refresh_token': 'rt'});

        final store = newStore();
        await store.init();
        await store.set(OidcStoreNamespace.state, key: 's1', value: 'state-1');
        await SharedPreferencesAsync().setString('app.setting', 'x');

        final read = await store.get(tokens, key: 'refresh_token');

        expect(read, 'rt');
        expect(secure.data['oidc.secureTokens.refresh_token'], 'rt');
        final d = disk();
        expect(d['oidc.state.s1'], 'state-1');
        expect(d['app.setting'], 'x');
        expect(d['oidc.__oidc_async_migration_done'], isTrue);
        expect(
          d.containsKey('flutter.oidc.secureTokens.refresh_token'),
          isFalse,
        );
        expect(d.containsKey('oidc.secureTokens.refresh_token'), isFalse);
      });
    });
  }
}
