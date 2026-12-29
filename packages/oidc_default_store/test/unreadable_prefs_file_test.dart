// A shared_preferences file that cannot be read, on the REAL Windows/Linux
// implementations pointed at a temp dir: the app must still start, and the file
// is the app's, so it is never deleted or overwritten.
// ignore_for_file: depend_on_referenced_packages, deprecated_member_use
@TestOn('vm')
library;

import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:logging/logging.dart';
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

class _LockedWindowsDir extends PathProviderWindows {
  @override
  Future<String?> getApplicationSupportPath() async =>
      throw const FileSystemException('locked');
}

const _tokens = OidcStoreNamespace.secureTokens;
const _state = OidcStoreNamespace.state;
const _secret = 'made-up-refresh-token';

/// Files whose content cannot be read. Each still holds a token.
const _unreadable = {
  'cut off': '{"oidc.secureTokens.refresh_token":"made-up-refresh-token',
  'filled with NUL bytes': '\u0000\u0000\u0000\u0000',
  'holding a null value':
      '{"app.setting":null,'
      '"oidc.secureTokens.refresh_token":"made-up-refresh-token"}',
};

void main() {
  final platforms = <String, void Function(String)>{
    'Windows': _installWindows,
    'Linux': _installLinux,
  };

  for (final MapEntry(key: name, value: install) in platforms.entries) {
    group('unreadable shared_preferences.json on $name', () {
      late Directory dir;
      late _MapSecureStorage secure;
      late List<LogRecord> records;

      File file() => File('${dir.path}/shared_preferences.json');

      /// A new app run: new plugin instances, so nothing is cached.
      Future<OidcDefaultStore> start({bool strict = false}) async {
        install(dir.path);
        SharedPreferences.resetStatic();
        final store =
            (strict
                  ? OidcDefaultStore.secure(secureStorageInstance: secure)
                  : OidcDefaultStore.insecure())
              ..testHostSharesPrefsFile = true;
        await store.init();
        return store;
      }

      List<LogRecord> warnings() =>
          records.where((r) => r.message.contains('cannot be read')).toList();

      setUp(() {
        dir = Directory.systemTemp.createTempSync('oidc_unreadable_');
        secure = _MapSecureStorage();
        records = [];
        final sub = Logger.root.onRecord.listen(records.add);
        addTearDown(sub.cancel);
      });

      tearDown(() {
        dir.deleteSync(recursive: true);
      });

      for (final MapEntry(key: damage, value: content) in _unreadable.entries) {
        for (final strict in [false, true]) {
          final kind = strict ? 'strict' : 'insecure';

          test('a file $damage is left alone and its values count as missing '
              '($kind, two starts), then works once repaired', () async {
            file().writeAsStringSync(content);

            for (var run = 0; run < 2; run++) {
              final store = await start(strict: strict);
              expect(await store.get(_tokens, key: 'refresh_token'), isNull);
              expect(await store.getAllKeys(_state), isEmpty);
              expect(await store.getStatesWithResponses(), isEmpty);

              await store.set(_state, key: 's', value: 'run $run');
              expect(await store.get(_state, key: 's'), 'run $run');
              expect(await store.getAllKeys(_state), {'s'});
              await store.remove(_state, key: 's');
              expect(await store.get(_state, key: 's'), isNull);

              expect(file().readAsStringSync(), content);
            }

            file().writeAsStringSync('{}');
            await (await start(
              strict: strict,
            )).set(_state, key: 's', value: 'saved');
            final next = await start(strict: strict);
            expect(await next.get(_state, key: 's'), 'saved');
          });

          test('removing tokens from a file $damage throws ($kind, two '
              'starts)', () async {
            file().writeAsStringSync(content);
            secure.data['oidc.secureTokens.refresh_token'] = _secret;

            for (var run = 0; run < 2; run++) {
              final store = await start(strict: strict);
              await expectLater(
                store.remove(_tokens, key: 'refresh_token'),
                throwsA(
                  isA<OidcException>().having(
                    (e) => '$e',
                    'text',
                    isNot(contains(_secret)),
                  ),
                ),
              );
              expect(file().readAsStringSync(), content);
            }
            expect(secure.data.isEmpty, strict);
          });
        }

        test('a file $damage deletes no token from an earlier version in '
            "secure storage, and doesn't hide one from 3.0", () async {
          debugDefaultTargetPlatformOverride = name == 'Windows'
              ? TargetPlatform.windows
              : TargetPlatform.linux;
          addTearDown(() => debugDefaultTargetPlatformOverride = null);
          const earlier = {'oidc.secureTokens.refresh_token': _secret};
          final values = {...earlier};
          FlutterSecureStorage.setMockInitialValues(values);
          Future<OidcDefaultStore> startDefault() async {
            install(dir.path);
            SharedPreferences.resetStatic();
            final store = OidcDefaultStore()..testHostSharesPrefsFile = true;
            await store.init();
            return store;
          }

          file().writeAsStringSync(content);
          final store = await startDefault();
          expect(await store.get(_tokens, key: 'refresh_token'), isNull);
          expect(values, earlier);
          await store.set(_tokens, key: 'id_token', value: 'from 3.0');

          file().writeAsStringSync(
            '{"oidc.keys.secureTokens":["refresh_token"]}',
          );
          final next = await startDefault();
          expect(
            await next.getMany(_tokens, keys: {'refresh_token', 'id_token'}),
            {'refresh_token': _secret, 'id_token': 'from 3.0'},
          );
        });

        test('warns once per run about a file $damage, with the error type '
            'only', () async {
          file().writeAsStringSync(content);
          final store = await start();
          await store.get(_tokens, key: 'refresh_token');
          await store.set(_state, key: 's', value: 'v');
          await store.get(_state, key: 's');

          final warning = warnings().single;
          expect(warning.message, isNot(matches('Error|Exception')));
          expect(warning.message, isNot(contains(_secret)));
          expect(warning.error, isNull);
        });
      }

      test('a file caught halfway through another write is read again, so '
          'nothing counts as damaged', () async {
        const whole = '{"oidc.state.s":"kept"}';
        for (final call in ['get', 'remove tokens']) {
          file().writeAsStringSync(whole.substring(0, 10));
          final store = await start();
          final writer = Timer(
            const Duration(milliseconds: 10),
            () => file().writeAsStringSync(whole),
          );
          addTearDown(writer.cancel);

          if (call == 'get') {
            expect(await store.get(_state, key: 's'), 'kept');
          } else {
            await store.remove(_tokens, key: 'refresh_token');
          }
          expect(warnings(), isEmpty);
        }
      });

      test('a value of the wrong type reads as missing and is replaced by the '
          'next write', () async {
        file().writeAsStringSync(
          '{"oidc.state.bad":7,"oidc.state.good":"kept",'
          '"oidc.secureTokens.refresh_token":7,"app.setting":true}',
        );

        for (var run = 0; run < 2; run++) {
          final store = await start();
          expect(await store.get(_state, key: 'bad'), isNull);
          expect(await store.get(_state, key: 'good'), 'kept');
        }
        final store = await start();
        await store.set(_state, key: 'bad', value: 'new');
        await store.remove(_tokens, key: 'refresh_token');
        final saved = jsonDecode(file().readAsStringSync()) as Map;
        expect(saved['oidc.state.bad'], 'new');
        expect(saved, isNot(contains('oidc.secureTokens.refresh_token')));
        expect(saved['app.setting'], isTrue);
      });
    });
  }

  test('an error that is not about the content still throws', () async {
    SharedPreferencesAsyncPlatform.instance = SharedPreferencesAsyncWindows()
      ..pathProvider = _LockedWindowsDir();
    final store = OidcDefaultStore.insecure(storagePrefix: '');
    await store.init();

    await expectLater(
      store.get(_state, key: 's'),
      throwsA(isA<FileSystemException>()),
    );
    await expectLater(
      store.set(_state, key: 's', value: 'v'),
      throwsA(isA<FileSystemException>()),
    );
  });
}
