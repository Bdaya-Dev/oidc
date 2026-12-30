// A shared_preferences file that cannot be read, on the REAL Windows/Linux
// implementations pointed at a temp dir: the app must still start, and the file
// is the app's, so it is never deleted or overwritten.
// ignore_for_file: depend_on_referenced_packages, deprecated_member_use
@TestOn('vm')
library;

import 'dart:async';
import 'dart:convert';
import 'dart:io';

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

import 'support/map_secure_storage.dart';
import 'support/memory_token_file.dart';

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

/// The store writes one bool: the marker that its older values are copied.
base mixin _MarkerFails on SharedPreferencesAsyncPlatform {
  @override
  Future<void> setBool(
    String key,
    bool value,
    SharedPreferencesOptions options,
  ) async => throw const FileSystemException('locked');
}

base class _WindowsMarkerFails = SharedPreferencesAsyncWindows
    with _MarkerFails;
base class _LinuxMarkerFails = SharedPreferencesAsyncLinux with _MarkerFails;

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
      late MapSecureStorage secure;
      late List<LogRecord> records;

      File file() => File('${dir.path}/shared_preferences.json');

      /// A new app run: new plugin instances, so nothing is cached.
      Future<OidcDefaultStore> start({
        bool strict = false,
        String prefix = 'flutter.',
        bool markerFails = false,
        MemoryTokenFile? tokenFile,
      }) async {
        install(dir.path);
        if (markerFails) {
          SharedPreferencesAsyncPlatform.instance = name == 'Windows'
              ? (_WindowsMarkerFails()..pathProvider = _WindowsDir(dir.path))
              : (_LinuxMarkerFails()..pathProvider = _LinuxDir(dir.path));
        }
        SharedPreferences.resetStatic();
        SharedPreferences.setPrefix(prefix);
        final store =
            (tokenFile != null
                  ? OidcDefaultStore()
                  : strict
                  ? OidcDefaultStore.secure(secureStorageInstance: secure)
                  : OidcDefaultStore.insecure())
              ..testHostSharesPrefsFile = true
              ..testTokenFile = tokenFile;
        await store.init();
        return store;
      }

      /// The same with the store's own storage.
      Future<OidcDefaultStore> startDefault(MemoryTokenFile tokenFile) =>
          start(tokenFile: tokenFile);

      List<LogRecord> warnings() =>
          records.where((r) => r.message.contains('cannot be read')).toList();

      setUp(() {
        dir = Directory.systemTemp.createTempSync('oidc_unreadable_');
        secure = MapSecureStorage();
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
            secure.values['oidc.secureTokens.refresh_token'] = _secret;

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
            expect(secure.values.isEmpty, strict);
          });
        }

        test('a sign-out with a file $damage throws, and no token is used any '
            'more, not even once the file is repaired', () async {
          const token = 'currentToken';
          for (final isStored in [true, false]) {
            final tokenFile = MemoryTokenFile(
              pluginValues: {'oidc.secureTokens.$token': _secret},
              keepsPluginValues: true,
            );
            if (isStored) {
              final store = await startDefault(tokenFile);
              await store.set(_tokens, key: token, value: 'from 3.0');
            }

            file().writeAsStringSync(content);
            for (var run = 0; run < 2; run++) {
              final store = await startDefault(tokenFile);
              await expectLater(
                store.remove(_tokens, key: token),
                throwsA(isA<OidcException>()),
              );
              expect(tokenFile.tokens, isEmpty);
            }

            file().writeAsStringSync(
              '{"oidc.keys.secureTokens":["$token"],'
              '"oidc.secureTokens.$token":"$_secret"}',
            );
            final store = await startDefault(tokenFile);
            expect(await store.get(_tokens, key: token), isNull);

            await store.remove(_tokens, key: token);
            expect(file().readAsStringSync(), isNot(contains(_secret)));
          }
        });

        test('a file $damage deletes no token from an earlier version in '
            "secure storage, and doesn't hide one from 3.0", () async {
          const earlier = {'oidc.secureTokens.refresh_token': _secret};
          final tokenFile = MemoryTokenFile(pluginValues: {...earlier});

          file().writeAsStringSync(content);
          final store = await startDefault(tokenFile);
          expect(await store.get(_tokens, key: 'refresh_token'), isNull);
          expect(tokenFile.pluginValues, earlier);
          await store.set(_tokens, key: 'id_token', value: 'from 3.0');

          file().writeAsStringSync(
            '{"oidc.keys.secureTokens":["refresh_token"]}',
          );
          final next = await startDefault(tokenFile);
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

      test('a file caught halfway through another write at the start loses no '
          'session that has yet to be copied', () async {
        const whole =
            '{"flutter.oidc.keys.secureTokens":["refresh_token"],'
            '"flutter.oidc.secureTokens.refresh_token":"$_secret"}';
        for (final (strict, tokenFile) in [
          (false, null),
          (true, null),
          (true, MemoryTokenFile()),
        ]) {
          file().writeAsStringSync(whole.substring(0, 10));
          final store = await start(strict: strict, tokenFile: tokenFile);
          final writer = Timer(
            const Duration(milliseconds: 10),
            () => file().writeAsStringSync(whole),
          );
          addTearDown(writer.cancel);

          await store.set(_tokens, key: 'nonce', value: 'n');
          for (final opened in [
            store,
            await start(strict: strict, tokenFile: tokenFile),
          ]) {
            expect(await opened.get(_tokens, key: 'refresh_token'), _secret);
          }
        }
      });

      for (final (strict, isOwn) in [
        (false, false),
        (true, false),
        (true, true),
      ]) {
        final kind = isOwn
            ? "the store's own storage"
            : strict
            ? 'strict'
            : 'insecure';

        test('values of the wrong type do not keep the others from being '
            'copied, whatever prefix the app has set ($kind)', () async {
          for (final prefix in ['flutter.', 'app.']) {
            secure.values.clear();
            final tokenFile = isOwn ? MemoryTokenFile() : null;
            file().writeAsStringSync(
              jsonEncode({
                'oidc.state.s': 7,
                '${prefix}oidc.state.s': 'older',
                '${prefix}oidc.keys.secureTokens': [7, 'refresh_token'],
                '${prefix}oidc.secureTokens.refresh_token': _secret,
              }),
            );
            for (var run = 0; run < 2; run++) {
              final store = await start(
                strict: strict,
                prefix: prefix,
                tokenFile: tokenFile,
              );
              expect(await store.get(_tokens, key: 'refresh_token'), _secret);
              expect(await store.getAllKeys(_tokens), {'refresh_token'});
              expect(await store.get(_state, key: 's'), isNull);
            }
            expect(
              jsonDecode(file().readAsStringSync()),
              containsPair('oidc.__oidc_async_migration_done', true),
            );
          }
        });

        test('a copy that is repeated does not bring back what a sign-out has '
            'removed ($kind)', () async {
          file().writeAsStringSync(
            '{"flutter.oidc.keys.secureTokens":["refresh_token"],'
            '"flutter.oidc.secureTokens.refresh_token":"$_secret"}',
          );
          final tokenFile = isOwn ? MemoryTokenFile() : null;
          var store = await start(
            strict: strict,
            markerFails: true,
            tokenFile: tokenFile,
          );
          await store.remove(_tokens, key: 'refresh_token');
          for (var run = 0; run < 2; run++) {
            expect(await store.get(_tokens, key: 'refresh_token'), isNull);
            expect(file().readAsStringSync(), isNot(contains(_secret)));
            store = await start(strict: strict, tokenFile: tokenFile);
          }
        });
      }

      test(
        'a copy that is repeated does not bring back a removed state',
        () async {
          for (final prefix in ['flutter.', 'app.']) {
            file().writeAsStringSync('{"${prefix}oidc.state.s":"used"}');
            final store = await start(markerFails: true, prefix: prefix);
            expect(await store.get(_state, key: 's'), 'used');
            await store.remove(_state, key: 's');
            expect(await store.get(_state, key: 's'), isNull);
          }
        },
      );

      test(
        'an older key list is added to one that began while the copy failed, '
        'unless it is gone from the file by then',
        () async {
          const newer = {
            'oidc.keys.state': ['new'],
            'oidc.keys.state.removed': ['removed'],
          };
          const older = {
            'flutter.oidc.keys.state': ['old', 'removed'],
          };
          for (final isGone in [false, true]) {
            file().writeAsStringSync(jsonEncode({...newer, ...older}));
            install(dir.path);
            SharedPreferences.resetStatic();
            SharedPreferences.setPrefix('flutter.');
            await SharedPreferences.getInstance();
            if (isGone) {
              file().writeAsStringSync(jsonEncode(newer));
            }
            final store = OidcDefaultStore.insecure()
              ..testHostSharesPrefsFile = true;
            await store.init();
            expect(await store.getAllKeys(_state), {'new', if (!isGone) 'old'});
          }
        },
      );

      test('what is gone from the file is not copied, also if another manager '
          'has the storage prefix as its id', () async {
        const gone = {
          'flutter.oidc.keys.state': ['s'],
          'flutter.oidc.state.s': 'gone',
        };
        const kept = {
          'flutter.oidc.oidc.keys.state': ['s'],
          'flutter.oidc.oidc.state.s': 'kept',
        };
        for (final all in [true, false]) {
          file().writeAsStringSync(jsonEncode({...gone, ...kept}));
          install(dir.path);
          SharedPreferences.resetStatic();
          SharedPreferences.setPrefix('flutter.');
          await SharedPreferences.getInstance();
          if (!all) {
            file().writeAsStringSync(jsonEncode(kept));
          }
          final store = OidcDefaultStore.insecure()
            ..testHostSharesPrefsFile = true;
          await store.init();
          expect(await store.get(_state, key: 's'), all ? 'gone' : isNull);
          expect(await store.getAllKeys(_state), {if (all) 's'});
          expect(await store.get(_state, key: 's', managerId: 'oidc'), 'kept');
          expect(await store.getAllKeys(_state, managerId: 'oidc'), {'s'});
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
