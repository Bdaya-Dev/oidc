@TestOn('browser')
library;

// ignore_for_file: lines_longer_than_80_chars, implementation_imports

import 'dart:convert';
import 'dart:js_interop';

import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_secure_storage_platform_interface/flutter_secure_storage_platform_interface.dart';
import 'package:flutter_secure_storage_web/flutter_secure_storage_web.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:oidc_core/oidc_core.dart';
import 'package:oidc_default_store/oidc_default_store.dart';
import 'package:oidc_web_core/src/oidc_web_crypto.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:shared_preferences_platform_interface/in_memory_shared_preferences_async.dart';
import 'package:shared_preferences_platform_interface/shared_preferences_async_platform_interface.dart';
import 'package:web/web.dart' as web;

@JS('eval')
external JSAny? _eval(String code);

/// In-memory [FlutterSecureStorage] used to prove an injected one wins on web.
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

void main() {
  const tokens = OidcStoreNamespace.secureTokens;
  const rawKey = 'oidc.secureTokens.access_token';
  const secret = 'super-secret-token-value';
  late SharedPreferencesAsync prefs;

  OidcDefaultStore secureStore({FlutterSecureStorage? injected}) =>
      OidcDefaultStore.secure(
        secureStorageInstance: injected,
        sharedPreferencesAsync: prefs,
      );

  setUp(() {
    web.window.localStorage.clear();
    web.window.sessionStorage.clear();
    OidcWebCrypto.debugReset();
    OidcWebCrypto.debugForceUnavailable = false;
    SharedPreferencesAsyncPlatform.instance =
        InMemorySharedPreferencesAsync.empty();
    SharedPreferences.setMockInitialValues({});
    prefs = SharedPreferencesAsync();
  });

  tearDown(() {
    OidcWebCrypto.debugForceUnavailable = false;
    // Leave nothing behind for the suites that share this page.
    web.window.localStorage.clear();
    web.window.sessionStorage.clear();
  });

  group('OidcDefaultStore.secure on web', () {
    test('encrypts secureTokens in localStorage and reads them back', () async {
      final store = secureStore();
      await store.init();
      expect(store.secureStorage, isNull);

      await store.set(tokens, key: 'access_token', value: secret);

      final raw = web.window.localStorage.getItem(rawKey);
      expect(raw, startsWith('oidcenc.v1.'));
      expect(raw, isNot(contains(secret)));
      expect(await store.get(tokens, key: 'access_token'), secret);
      expect(await store.getAllKeys(tokens), {'access_token'});
    });

    test('scopes keys by managerId like the other namespaces', () async {
      final store = secureStore();
      await store.init();
      await store.set(
        tokens,
        key: 'access_token',
        value: secret,
        managerId: 'm1',
      );

      expect(
        web.window.localStorage.getItem('oidc.m1.secureTokens.access_token'),
        startsWith('oidcenc.v1.'),
      );
      expect(
        await store.get(tokens, key: 'access_token', managerId: 'm1'),
        secret,
      );
      expect(await store.get(tokens, key: 'access_token'), isNull);
    });

    test('removal deletes the key and unregisters it', () async {
      final store = secureStore();
      await store.init();
      await store.set(tokens, key: 'access_token', value: secret);
      await store.remove(tokens, key: 'access_token');

      expect(web.window.localStorage.getItem(rawKey), isNull);
      expect(await store.get(tokens, key: 'access_token'), isNull);
      expect(await store.getAllKeys(tokens), isEmpty);
    });

    test('re-encrypts a legacy plaintext value on first read', () async {
      // Written by .insecure() / the deprecated constructor.
      web.window.localStorage.setItem(rawKey, secret);
      web.window.localStorage.setItem(
        'oidc.keys.secureTokens',
        '["access_token"]',
      );
      final store = secureStore();
      await store.init();

      expect(await store.get(tokens, key: 'access_token'), secret);

      final raw = web.window.localStorage.getItem(rawKey);
      expect(raw, startsWith('oidcenc.v1.'));
      expect(raw, isNot(contains(secret)));
      // And it still reads back, now from ciphertext.
      expect(await store.get(tokens, key: 'access_token'), secret);
    });

    test('a plaintext value that the key list does not name belongs to a user '
        'who signed out, so it is deleted', () async {
      for (final failsWrite in [false, true]) {
        // 2.x left this when the app began to pass a storage.
        web.window.localStorage.setItem(rawKey, secret);
        web.window.localStorage.setItem('oidc.keys.secureTokens', '[]');
        final store = secureStore();
        await store.init();

        if (failsWrite) {
          // init() has loaded the key, and a loaded key is kept.
          OidcWebCrypto.debugReset();
          OidcWebCrypto.debugForceUnavailable = true;
          await expectLater(
            store.set(tokens, key: 'access_token', value: 'new'),
            throwsA(isA<OidcException>()),
          );
          OidcWebCrypto.debugForceUnavailable = false;
        }
        expect(await store.get(tokens, key: 'access_token'), isNull);
        expect(web.window.localStorage.getItem(rawKey), isNull);
      }
    });

    test('a plaintext token of a manager whose id has the name of a namespace '
        'is converted, also when no key list can be read', () async {
      for (final id in ['secureTokens.customer', 'session', 'state']) {
        final name = 'oidc.$id.secureTokens.currentToken';
        web.window.localStorage.setItem(name, 'token');
        web.window.localStorage.setItem(
          'oidc.$id.keys.secureTokens',
          'damaged',
        );
        for (final namespace in OidcStoreNamespace.values) {
          web.window.localStorage.setItem(
            'oidc.keys.${namespace.value}',
            'damaged',
          );
        }

        final store = secureStore();
        await store.init();
        expect(
          await store.get(tokens, key: 'currentToken', managerId: id),
          'token',
          reason: id,
        );
        expect(
          web.window.localStorage.getItem(name),
          startsWith('oidcenc.v1.'),
          reason: id,
        );
      }
    });

    group('with another tab open', () {
      const list = 'oidc.keys.secureTokens';

      /// Lets another tab run [code] whenever this one has read the key list
      /// without the lock of the tokens, for the `count`th time. With the lock,
      /// the other tab waits. Returns what ends that and gives the count.
      int Function() otherTabAfterReadingTheList(String code) {
        _eval('''
          (() => {
            const {request} = LockManager.prototype;
            const {getItem} = Storage.prototype;
            let held = 0;
            let count = 0;
            LockManager.prototype.request = function (name, options, answer) {
              return request.call(this, name, options, (lock) => {
                const work = answer(lock);
                if (lock && name === 'oidc.tokens.oidc') {
                  held++;
                  Promise.resolve(work).finally(() => held--);
                }
                return work;
              });
            };
            Storage.prototype.getItem = function (name) {
              const value = getItem.call(this, name);
              if (name === '$list' && !held) {
                count++;
                $code
              }
              return value;
            };
            globalThis.oidcTestUndo = () => {
              LockManager.prototype.request = request;
              Storage.prototype.getItem = getItem;
              return count;
            };
          })()
        ''');
        int undo() =>
            (_eval('globalThis.oidcTestUndo()')! as JSNumber).toDartInt;
        addTearDown(undo);
        return undo;
      }

      test('keys that it lists meanwhile stay on the list', () async {
        final store = secureStore();
        await store.init();
        await store.set(tokens, key: 'old', value: secret);

        for (final (work, own) in [
          (() => store.set(tokens, key: 'new', value: secret), {'old', 'new'}),
          (() => store.remove(tokens, key: 'old'), {'new'}),
        ]) {
          final undo = otherTabAfterReadingTheList('''
            const keys = new Set([...JSON.parse(value), 'other' + count]);
            this.setItem(name, JSON.stringify([...keys]));
          ''');
          await work();
          final count = undo();
          expect(await store.getAllKeys(tokens), {
            ...own,
            for (var i = 1; i <= count; i++) 'other$i',
          });
          web.window.localStorage.setItem(list, jsonEncode([...own]));
        }
      });

      test('a token that an earlier version saves in it meanwhile stays, also '
          'where a user who signed out had left one', () async {
        for (final left in [null, 'left behind']) {
          web.window.localStorage.clear();
          web.window.localStorage.setItem(list, '[]');
          if (left != null) {
            web.window.localStorage.setItem(rawKey, left);
          }
          final store = secureStore();
          await store.init();
          final undo = otherTabAfterReadingTheList('''
            this.setItem(name, '["access_token"]');
            this.setItem('$rawKey', '$secret');
          ''');
          await store.get(tokens, key: 'access_token');
          if (undo() == 0) {
            // It didn't have to look at the list, so it deleted nothing.
            continue;
          }
          expect(
            await store.get(tokens, key: 'access_token'),
            secret,
            reason: '$left',
          );
        }
      });

      test('a sign-out in it while this one converts the token is '
          'final', () async {
        web.window.localStorage.setItem(rawKey, secret);
        web.window.localStorage.setItem(list, '["access_token"]');
        final (first, second) = (secureStore(), secureStore());
        await first.init();
        await second.init();

        await Future.wait([
          first.get(tokens, key: 'access_token'),
          second.remove(tokens, key: 'access_token'),
        ]);
        expect(web.window.localStorage.getItem(rawKey), isNull);
        expect(await first.getAllKeys(tokens), isEmpty);
      });
    });

    test('a value already encrypted is not re-written on read', () async {
      final store = secureStore();
      await store.init();
      await store.set(tokens, key: 'access_token', value: secret);
      final before = web.window.localStorage.getItem(rawKey);

      await store.get(tokens, key: 'access_token');

      // A fresh IV per write would change the envelope if it were rewritten.
      expect(web.window.localStorage.getItem(rawKey), before);
    });

    test(
      'an envelope from a newer version is a miss and is left in place',
      () async {
        // What a later release could write, read by this one after a
        // rollback. Treating it as plaintext would re-encrypt the envelope
        // string itself and destroy the real ciphertext.
        const newer = 'oidcenc.v2.AAAAAAAAAAAAAAAA.BBBBBBBBBBBBBBBB';
        web.window.localStorage.setItem(rawKey, newer);
        web.window.localStorage.setItem(
          'oidc.keys.secureTokens',
          '["access_token"]',
        );
        final store = secureStore();
        await store.init();

        expect(await store.get(tokens, key: 'access_token'), isNull);
        expect(web.window.localStorage.getItem(rawKey), newer);
      },
    );

    test('never writes plaintext when encryption is unavailable', () async {
      // Before init, which loads the key. A loaded key is kept.
      OidcWebCrypto.debugForceUnavailable = true;
      final store = secureStore();
      await store.init();

      await expectLater(
        store.set(tokens, key: 'access_token', value: secret),
        throwsA(isA<OidcException>()),
      );
      expect(web.window.localStorage.getItem(rawKey), isNull);
    });

    test('before init() the default store has no secure backend, so it '
        'throws instead of using flutter_secure_storage', () async {
      web.window.localStorage.setItem(rawKey, secret);
      final store = OidcDefaultStore(sharedPreferencesAsync: prefs);
      // flutter_secure_storage only obfuscates on web.
      expect(store.secureStorage, isNull);
      await expectLater(
        store.get(tokens, key: 'access_token'),
        throwsA(isA<OidcException>()),
      );
      expect(web.window.localStorage.getItem(rawKey), secret);
    });

    test('reading a 2.x plaintext token while encryption is unavailable '
        'throws and keeps the plaintext', () async {
      // What a 2.x store left in localStorage.
      web.window.localStorage.setItem(rawKey, secret);
      web.window.localStorage.setItem(
        'oidc.keys.secureTokens',
        '["access_token"]',
      );
      OidcWebCrypto.debugForceUnavailable = true;
      final store = secureStore();
      await store.init();

      await expectLater(
        store.get(tokens, key: 'access_token'),
        throwsA(isA<OidcException>()),
      );
      // Not deleted, so the user is still signed in once encryption works.
      expect(web.window.localStorage.getItem(rawKey), secret);
    });

    test('reading an encrypted token while its key cannot be loaded throws and '
        'keeps the token, and the same store reads it later', () async {
      final before = secureStore();
      await before.init();
      await before.set(tokens, key: 'access_token', value: secret);
      final envelope = web.window.localStorage.getItem(rawKey);

      // The next page load.
      OidcWebCrypto.debugReset();
      OidcWebCrypto.debugForceUnavailable = true;
      final store = secureStore();
      await store.init();
      await expectLater(
        store.get(tokens, key: 'access_token'),
        throwsA(isA<OidcException>()),
      );
      expect(web.window.localStorage.getItem(rawKey), envelope);

      OidcWebCrypto.debugForceUnavailable = false;
      expect(await store.get(tokens, key: 'access_token'), secret);
    });

    test(
      'an injected FlutterSecureStorage wins over the encrypted store',
      () async {
        final injected = _MapSecureStorage();
        final store = secureStore(injected: injected);
        await store.init();
        expect(store.secureStorage, same(injected));

        await store.set(tokens, key: 'access_token', value: secret);

        expect(injected.data[rawKey], secret);
        expect(web.window.localStorage.getItem(rawKey), isNull);
      },
    );

    test('an app that stops passing its 2.x storage is signed out once, and '
        'the code in the docs deletes the old tokens', () async {
      // flutter test doesn't register the web plugin.
      final plugin = FlutterSecureStoragePlatform.instance;
      FlutterSecureStoragePlatform.instance = FlutterSecureStorageWeb();
      addTearDown(() => FlutterSecureStoragePlatform.instance = plugin);

      Iterable<String> oldTokens() => [
        for (var i = 0; i < web.window.localStorage.length; i++)
          web.window.localStorage.key(i)!,
      ].where((key) => key.startsWith('FlutterSecureStorage.oidc.'));

      final old = OidcDefaultStore.createHardenedSecureStorage();
      final before = secureStore(injected: old);
      await before.init();
      await before.set(tokens, key: 'access_token', value: secret);
      expect(oldTokens(), hasLength(1));

      final store = secureStore();
      await store.init();
      expect(await store.get(tokens, key: 'access_token'), isNull);
      await store.set(tokens, key: 'access_token', value: 'new');
      expect(oldTokens(), hasLength(1));

      // As in docs/oidc_default_store.md, "Migrating from 2.x".
      for (final key in (await old.readAll()).keys.where(
        (key) => key.startsWith('oidc.'),
      )) {
        await old.delete(key: key);
      }

      expect(oldTokens(), isEmpty);
      expect(await store.get(tokens, key: 'access_token'), 'new');
    });

    test('other namespaces are not encrypted', () async {
      final store = secureStore();
      await store.init();
      await store.set(OidcStoreNamespace.state, key: 's', value: 'plain-state');

      expect(web.window.localStorage.getItem('oidc.state.s'), 'plain-state');
    });
  });

  group('OidcDefaultStore.insecure on web', () {
    test('keeps secureTokens as plaintext in localStorage', () async {
      final store = OidcDefaultStore.insecure(sharedPreferencesAsync: prefs);
      await store.init();
      await store.set(tokens, key: 'access_token', value: secret);

      expect(web.window.localStorage.getItem(rawKey), secret);
    });
  });

  // The widget-test advice in the store's docs: the secure store works inside
  // testWidgets when its calls run in tester.runAsync, and .insecure() works
  // without it.
  group('in testWidgets', () {
    testWidgets('the secure store works inside tester.runAsync', (
      tester,
    ) async {
      final store = secureStore();
      final read = await tester.runAsync(() async {
        await store.init();
        await store.set(tokens, key: 'access_token', value: secret);
        return store.get(tokens, key: 'access_token');
      });

      expect(read, secret);
      expect(web.window.localStorage.getItem(rawKey), startsWith('oidcenc.'));
    });

    testWidgets('.insecure() needs no runAsync', (tester) async {
      final store = OidcDefaultStore.insecure(sharedPreferencesAsync: prefs);
      await store.init();
      await store.set(tokens, key: 'access_token', value: secret);

      expect(await store.get(tokens, key: 'access_token'), secret);
    });
  });
}
