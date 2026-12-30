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

import 'support/map_secure_storage.dart';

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

  final platforms = <String, void Function(String)>{
    'Windows': _installWindows,
    'Linux': _installLinux,
  };

  for (final MapEntry(key: name, value: install) in platforms.entries) {
    group('shared shared_preferences.json on $name', () {
      late Directory dir;
      late MapSecureStorage secure;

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
        await legacy.setStringList('oidc.keys.secureTokens', [
          for (final name in values.keys) name.split('.').last,
        ]);
        SharedPreferences.resetStatic();
      }

      setUp(() {
        dir = Directory.systemTemp.createTempSync('oidc_shared_file_');
        install(dir.path);
        SharedPreferences.resetStatic();
        secure = MapSecureStorage();
      });

      tearDown(() {
        dir.deleteSync(recursive: true);
      });

      // The knob stands in for the host OS, so these run on any CI host.
      OidcDefaultStore newStore() =>
          OidcDefaultStore.secure(secureStorageInstance: secure)
            ..testHostSharesPrefsFile = true;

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
        expect(secure.values['oidc.secureTokens.access_token'], 'new');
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
        expect(secure.values, isEmpty);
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
        expect(secure.values['oidc.secureTokens.refresh_token'], 'rt');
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

      // docs/oidc_default_store.md, "Tokens from earlier versions".
      test('an app with a prefix of its own can delete the old copies that '
          'stay', () async {
        void startApp() {
          install(dir.path);
          SharedPreferences.resetStatic();
          SharedPreferences.setPrefix('app.');
        }

        const id = 'some.id';
        Future<void> expectSignedIn(OidcDefaultStore store) async {
          for (final (managerId, value) in [(null, 'a'), (id, 'b')]) {
            expect(
              await store.get(
                tokens,
                key: 'currentToken',
                managerId: managerId,
              ),
              value,
            );
          }
        }

        bool isOldCopy(String name) => name.contains('secureTokens.');

        startApp();
        var legacy = await SharedPreferences.getInstance();
        for (final (prefix, value) in [('oidc.', 'a'), ('oidc.$id.', 'b')]) {
          await legacy.setString('${prefix}secureTokens.currentToken', value);
          await legacy.setStringList('${prefix}keys.secureTokens', [
            'currentToken',
          ]);
        }
        await legacy.setString('setting', 'x');

        startApp();
        var store = newStore();
        await store.init();
        await expectSignedIn(store);
        expect(disk().keys.where(isOldCopy), hasLength(2));

        startApp();
        legacy = await SharedPreferences.getInstance();
        for (final name in legacy.getKeys()) {
          if (name.startsWith('oidc.') && isOldCopy(name)) {
            await legacy.remove(name);
          }
        }
        store = newStore();
        await store.init();
        await store.set(OidcStoreNamespace.state, key: 's1', value: 'state-1');
        await expectSignedIn(store);
        expect(disk().keys.where(isOldCopy), isEmpty);
        expect(disk(), containsPair('app.setting', 'x'));
      });

      test('the tokens of a user who signed out in 2.x are deleted, and '
          'nothing else is, also when the app writes with the legacy API '
          'afterwards', () async {
        await seedLegacyPlaintext({
          'oidc.secureTokens.access_token': 'at',
          'oidc.secureTokens.refresh_token': 'rt',
        });
        // A new start of the app has no cache of the file yet.
        install(dir.path);
        final prefs = SharedPreferencesAsync();
        await prefs.setBool('oidc.__oidc_async_migration_done', true);
        await prefs.setStringList('oidc.keys.secureTokens', []);
        final before = disk();

        await newStore().init();
        expect(disk(), {
          for (final MapEntry(:key, :value) in before.entries)
            if (!key.startsWith('flutter.oidc.secureTokens.')) key: value,
          'oidc.__oidc_legacy_tokens_removed': true,
        });

        await prefs.setString('app.setting', 'x');
        await (await SharedPreferences.getInstance()).setString('app.old', 'y');
        final after = disk();
        expect(after['app.setting'], 'x');
        expect(after['flutter.app.old'], 'y');
        expect(after['oidc.__oidc_legacy_tokens_removed'], isTrue);
      });
    });
  }

  // debugDefaultTargetPlatformOverride (flutter run `o`, DevTools) changes the
  // UI platform, not the OS. The branch must follow the real OS, so the
  // override can never bring the legacy-remove clobber back. Only meaningful
  // where the host really shares the file.
  final hostShares = Platform.isWindows || Platform.isLinux;
  for (final fake in [
    TargetPlatform.android,
    TargetPlatform.iOS,
    TargetPlatform.macOS,
  ]) {
    test('a debugDefaultTargetPlatformOverride of $fake does not clobber async '
        'data', () async {
      final dir = Directory.systemTemp.createTempSync('oidc_shared_file_');
      addTearDown(() {
        debugDefaultTargetPlatformOverride = null;
        dir.deleteSync(recursive: true);
      });
      if (Platform.isWindows) {
        _installWindows(dir.path);
      } else {
        _installLinux(dir.path);
      }
      SharedPreferences.resetStatic();
      debugDefaultTargetPlatformOverride = fake;

      final secure = MapSecureStorage();
      final store = OidcDefaultStore.secure(secureStorageInstance: secure);
      await store.init();
      await store.set(OidcStoreNamespace.state, key: 's1', value: 'state-1');
      await SharedPreferencesAsync().setString('app.setting', 'x');
      await store.set(tokens, key: 'access_token', value: 'v');

      final d =
          (jsonDecode(
                    File(
                      '${dir.path}/shared_preferences.json',
                    ).readAsStringSync(),
                  )
                  as Map)
              .cast<String, Object?>();
      expect(d['oidc.state.s1'], 'state-1');
      expect(d['app.setting'], 'x');
      expect(d['oidc.__oidc_async_migration_done'], isTrue);
    }, skip: hostShares ? false : 'needs a Windows or Linux host');
  }
}
