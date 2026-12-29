// ignore_for_file: lines_longer_than_80_chars

// The web paths of .secure() are covered by the browser suite
// (oidc_default_store_web_secure_browser_test.dart); these tests inject an
// in-memory SharedPreferencesAsync, which the web branches never read.
@TestOn('vm')
library;

import 'dart:async';

import 'package:flutter/services.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:logging/logging.dart';
import 'package:oidc_core/oidc_core.dart';
import 'package:oidc_default_store/oidc_default_store.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:shared_preferences_platform_interface/in_memory_shared_preferences_async.dart';
import 'package:shared_preferences_platform_interface/shared_preferences_async_platform_interface.dart';

/// A [FlutterSecureStorage] backed by a map whose operations can be made to
/// fail, with an optional hook run just before each write.
class _FlakySecureStorage extends FlutterSecureStorage {
  _FlakySecureStorage({
    this.failRead = false,
    this.failWrite = false,
    this.failDelete = false,
    this.readError,
    this.onWrite,
  });

  final bool failRead;
  final PlatformException? readError;
  final bool failWrite;
  final bool failDelete;
  final Future<void> Function()? onWrite;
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
  }) async {
    if (failRead) throw PlatformException(code: '-34018', message: 'boom');
    if (readError case final error?) throw error;
    return data[key];
  }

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
  }) async {
    await onWrite?.call();
    if (failWrite) throw PlatformException(code: '-34018', message: 'boom');
    data[key] = value!;
  }

  @override
  Future<void> delete({
    required String key,
    AppleOptions? iOptions,
    AndroidOptions? aOptions,
    LinuxOptions? lOptions,
    WebOptions? webOptions,
    AppleOptions? mOptions,
    WindowsOptions? wOptions,
  }) async {
    if (failDelete) throw PlatformException(code: '-34018', message: 'boom');
    data.remove(key);
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  const tokens = OidcStoreNamespace.secureTokens;
  late SharedPreferencesAsync prefs;

  setUp(() {
    SharedPreferences.setMockInitialValues({});
    SharedPreferencesAsyncPlatform.instance =
        InMemorySharedPreferencesAsync.empty();
    FlutterSecureStorage.setMockInitialValues({});
    prefs = SharedPreferencesAsync();
  });

  /// Plaintext as 2.x stored it: the key is on the list.
  Future<void> storePlaintext(String key, String value) async {
    await prefs.setStringList('oidc.keys.secureTokens', [key]);
    await prefs.setString('oidc.secureTokens.$key', value);
  }

  group('OidcDefaultStore.secure', () {
    test('defaults to the hardened secure storage', () {
      expect(OidcDefaultStore.secure().secureStorage, isNotNull);
    });

    test('uses an injected secure storage', () {
      final injected = _FlakySecureStorage();
      expect(
        OidcDefaultStore.secure(secureStorageInstance: injected).secureStorage,
        same(injected),
      );
    });

    test('stores tokens in secure storage, not in plaintext prefs', () async {
      final secure = _FlakySecureStorage();
      final store = OidcDefaultStore.secure(
        secureStorageInstance: secure,
        sharedPreferencesAsync: prefs,
      );
      await store.init();
      await store.set(tokens, key: 'access_token', value: 'v');
      expect(secure.data['oidc.secureTokens.access_token'], 'v');
      expect(await prefs.getString('oidc.secureTokens.access_token'), isNull);
      expect(await store.get(tokens, key: 'access_token'), 'v');
      await store.remove(tokens, key: 'access_token');
      expect(secure.data, isEmpty);
    });

    test('migrates every plaintext key, then deletes the plaintext', () async {
      // Written by the pre-migration (plaintext) store, incl. key registry.
      final legacy = OidcDefaultStore.insecure(sharedPreferencesAsync: prefs);
      await legacy.init();
      await legacy.setMany(
        tokens,
        values: {'access_token': 'a', 'refresh_token': 'r'},
        managerId: 'm1',
      );
      await legacy.set(tokens, key: 'id_token', value: 'i');

      final secure = _FlakySecureStorage();
      final store = OidcDefaultStore.secure(
        secureStorageInstance: secure,
        sharedPreferencesAsync: prefs,
      );
      await store.init();

      expect(
        await store.getMany(
          tokens,
          keys: {'access_token', 'refresh_token', 'missing'},
          managerId: 'm1',
        ),
        {'access_token': 'a', 'refresh_token': 'r'},
      );
      expect(await store.get(tokens, key: 'id_token'), 'i');

      expect(secure.data, {
        'oidc.m1.secureTokens.access_token': 'a',
        'oidc.m1.secureTokens.refresh_token': 'r',
        'oidc.secureTokens.id_token': 'i',
      });
      expect(
        await prefs.getString('oidc.m1.secureTokens.access_token'),
        isNull,
      );
      expect(
        await prefs.getString('oidc.m1.secureTokens.refresh_token'),
        isNull,
      );
      expect(await prefs.getString('oidc.secureTokens.id_token'), isNull);
      // The key registry (names only) is preserved so cleanup still works.
      expect(await store.getAllKeys(tokens, managerId: 'm1'), {
        'access_token',
        'refresh_token',
      });
      // Idempotent: a second read is served from secure storage.
      expect(await store.get(tokens, key: 'id_token'), 'i');
    });

    test(
      'a value that secure storage already has wins over a plaintext copy',
      () async {
        await storePlaintext('k', 'old-plain');
        final secure = _FlakySecureStorage()
          ..data['oidc.secureTokens.k'] = 'new';
        final store = OidcDefaultStore.secure(
          secureStorageInstance: secure,
          sharedPreferencesAsync: prefs,
        );
        await store.init();
        expect(await store.get(tokens, key: 'k'), 'new');
        expect(secure.data['oidc.secureTokens.k'], 'new');
      },
    );

    test('a read error does not repeat text from the storage', () async {
      // The message of the Linux plugin when the keyring data can't be parsed.
      const problem =
          '[json.exception.parse_error.101] parse error at line 1, column 42: '
          'syntax error while parsing value - invalid string: missing closing '
          'quote';
      final store = OidcDefaultStore.secure(
        secureStorageInstance: _FlakySecureStorage(
          readError: PlatformException(
            code: 'StorageError',
            message: '$problem; last read: \'"stored-token\'',
          ),
        ),
        sharedPreferencesAsync: prefs,
      );
      await store.init();
      await expectLater(
        store.get(tokens, key: 'k'),
        throwsA(
          isA<OidcException>()
              .having(
                (e) => '$e ${e.internalException}',
                'text',
                allOf(contains(problem), isNot(contains('stored-token'))),
              )
              .having(
                (e) => (e.internalException! as PlatformException).code,
                'code',
                'StorageError',
              ),
        ),
      );
    });

    test(
      'a failed secure write during migration throws, plaintext intact',
      () async {
        await storePlaintext('k', 'plain');
        final store = OidcDefaultStore.secure(
          secureStorageInstance: _FlakySecureStorage(failWrite: true),
          sharedPreferencesAsync: prefs,
        );
        await store.init();
        await expectLater(
          store.get(tokens, key: 'k'),
          throwsA(isA<OidcException>()),
        );
        expect(await prefs.getString('oidc.secureTokens.k'), 'plain');
      },
    );

    test(
      'plaintext still exists while the secure write is in flight',
      () async {
        await storePlaintext('k', 'plain');
        String? plaintextDuringWrite;
        final store = OidcDefaultStore.secure(
          secureStorageInstance: _FlakySecureStorage(
            onWrite: () async {
              plaintextDuringWrite = await prefs.getString(
                'oidc.secureTokens.k',
              );
            },
          ),
          sharedPreferencesAsync: prefs,
        );
        await store.init();
        expect(await store.get(tokens, key: 'k'), 'plain');
        expect(plaintextDuringWrite, 'plain');
        expect(await prefs.getString('oidc.secureTokens.k'), isNull);
      },
    );

    test(
      'secure read failure throws OidcException naming the platform setup',
      () async {
        await storePlaintext('k', 'plain');
        final store = OidcDefaultStore.secure(
          secureStorageInstance: _FlakySecureStorage(failRead: true),
          sharedPreferencesAsync: prefs,
        );
        await store.init();
        await expectLater(
          store.get(tokens, key: 'k'),
          throwsA(
            isA<OidcException>().having(
              (e) => e.message,
              'message',
              allOf(contains('Keychain Sharing'), contains('libsecret')),
            ),
          ),
        );
      },
    );

    test('secure write failure throws and writes nothing to prefs', () async {
      final store = OidcDefaultStore.secure(
        secureStorageInstance: _FlakySecureStorage(failWrite: true),
        sharedPreferencesAsync: prefs,
      );
      await store.init();
      await expectLater(
        store.set(tokens, key: 'k', value: 'secret'),
        throwsA(isA<OidcException>()),
      );
      expect(await prefs.getString('oidc.secureTokens.k'), isNull);
    });

    test('secure delete failure throws OidcException', () async {
      final store = OidcDefaultStore.secure(
        secureStorageInstance: _FlakySecureStorage(failDelete: true),
        sharedPreferencesAsync: prefs,
      );
      await store.init();
      await expectLater(
        store.remove(tokens, key: 'k'),
        throwsA(isA<OidcException>()),
      );
    });

    test('native keeps the hardened storage after init', () async {
      final store = OidcDefaultStore.secure(sharedPreferencesAsync: prefs)
        ..testIsWeb = false;
      await store.init();
      expect(store.secureStorage, isNotNull);
      // Goes through the mocked FlutterSecureStorage platform channel, so a
      // plaintext fallback would show up in prefs.
      await store.set(tokens, key: 'k', value: 'v');
      expect(await prefs.getString('oidc.secureTokens.k'), isNull);
      expect(await store.get(tokens, key: 'k'), 'v');
    });

    test('a write clears a stale plaintext copy', () async {
      await storePlaintext('k', 'stale');
      final secure = _FlakySecureStorage();
      final store = OidcDefaultStore.secure(
        secureStorageInstance: secure,
        sharedPreferencesAsync: prefs,
      );
      await store.init();
      await store.set(tokens, key: 'k', value: 'new');
      expect(await prefs.getString('oidc.secureTokens.k'), isNull);
      expect(secure.data['oidc.secureTokens.k'], 'new');
    });

    test('a removal clears the plaintext copy as well', () async {
      await storePlaintext('k', 'stale');
      final secure = _FlakySecureStorage()..data['oidc.secureTokens.k'] = 'v';
      final store = OidcDefaultStore.secure(
        secureStorageInstance: secure,
        sharedPreferencesAsync: prefs,
      );
      await store.init();
      await store.remove(tokens, key: 'k');
      expect(await prefs.getString('oidc.secureTokens.k'), isNull);
      expect(secure.data, isEmpty);
    });

    test('migration also deletes the legacy SharedPreferences copy', () async {
      // An install from before the async API: tokens only in the legacy store
      // (on Android a different file than SharedPreferencesAsync).
      SharedPreferences.setMockInitialValues({
        'oidc.keys.secureTokens': ['k'],
        'oidc.secureTokens.k': 'plain',
      });
      final secure = _FlakySecureStorage();
      final store = OidcDefaultStore.secure(secureStorageInstance: secure)
        ..testHostSharesPrefsFile = false; // models Android/iOS/macOS
      await store.init();
      expect(await store.get(tokens, key: 'k'), 'plain');
      expect(secure.data['oidc.secureTokens.k'], 'plain');
      final legacy = await SharedPreferences.getInstance();
      expect(legacy.getString('oidc.secureTokens.k'), isNull);
      expect(
        await SharedPreferencesAsync().getString('oidc.secureTokens.k'),
        isNull,
      );
    });

    test('other namespaces stay in prefs', () async {
      final secure = _FlakySecureStorage();
      final store = OidcDefaultStore.secure(
        secureStorageInstance: secure,
        sharedPreferencesAsync: prefs,
      );
      await store.init();
      await store.set(OidcStoreNamespace.state, key: 's', value: 'v');
      expect(secure.data, isEmpty);
      expect(await prefs.getString('oidc.state.s'), 'v');
    });

    test(
      'on web the default storage is dropped, an injected one is kept',
      () async {
        final injected = _FlakySecureStorage();
        final explicit = OidcDefaultStore.secure(
          secureStorageInstance: injected,
          sharedPreferencesAsync: prefs,
        )..testIsWeb = true;
        await explicit.init();
        expect(explicit.secureStorage, same(injected));
      },
    );

    test('throws on init instead of writing plaintext when there is neither '
        'secure storage nor a web delegate', () async {
      // testIsWeb on the VM: the default storage is dropped, but the
      // encrypted web store factory yields nothing off the web.
      final store = OidcDefaultStore.secure(sharedPreferencesAsync: prefs)
        ..testIsWeb = true;

      await expectLater(store.init(), throwsA(isA<OidcException>()));
      expect(await prefs.getKeys(), isEmpty);
    });
  });

  group('OidcDefaultStore.insecure', () {
    test(
      'keeps secureTokens in plaintext prefs like the old constructor',
      () async {
        final store = OidcDefaultStore.insecure(sharedPreferencesAsync: prefs);
        await store.init();
        expect(store.secureStorage, isNull);
        await store.set(tokens, key: 'k', value: 'v');
        expect(await prefs.getString('oidc.secureTokens.k'), 'v');
        expect(await store.get(tokens, key: 'k'), 'v');
        await store.remove(tokens, key: 'k');
        expect(await prefs.getString('oidc.secureTokens.k'), isNull);
      },
    );
  });

  group('plaintext notice', () {
    Future<List<LogRecord>> recordsFor(OidcDefaultStore store) async {
      Logger.root.level = Level.ALL;
      final records = <LogRecord>[];
      final sub = Logger('Oidc.DefaultStore').onRecord.listen(records.add);
      await store.init();
      await store.set(tokens, key: 'k', value: 'v');
      await sub.cancel();
      return records;
    }

    test('.insecure() logs one info note, no warning', () async {
      final records = await recordsFor(
        OidcDefaultStore.insecure(sharedPreferencesAsync: prefs),
      );
      expect(records.where((r) => r.level >= Level.WARNING), isEmpty);
      expect(
        records.where((r) => r.level == Level.INFO).single.message,
        contains('as requested'),
      );
    });

    test('the default constructor logs no plaintext note', () async {
      final records = await recordsFor(
        OidcDefaultStore(
          secureStorageInstance: _FlakySecureStorage(),
          sharedPreferencesAsync: prefs,
        ),
      );
      expect(records.where((r) => r.level >= Level.INFO), isEmpty);
    });
  });

  group('OidcDefaultStore() is the secure store in 3.0.0', () {
    test('keeps tokens in the hardened secure storage by default', () async {
      final store = OidcDefaultStore(sharedPreferencesAsync: prefs);
      expect(store.secureStorage, isNotNull);
      await store.init();
      await store.set(tokens, key: 'k', value: 'v');
      expect(await prefs.getString('oidc.secureTokens.k'), isNull);
      expect(await store.get(tokens, key: 'k'), 'v');
    });

    test('throws instead of falling back to plaintext when secure storage '
        'fails', () async {
      final store = OidcDefaultStore(
        secureStorageInstance: _FlakySecureStorage(failWrite: true),
        sharedPreferencesAsync: prefs,
      );
      await store.init();
      await expectLater(
        store.set(tokens, key: 'k', value: 'v'),
        throwsA(isA<OidcException>()),
      );
      expect(await prefs.getString('oidc.secureTokens.k'), isNull);
    });

    test('moves a plaintext token a 2.x store wrote into secure storage on '
        'the first read', () async {
      // What the 2.x unnamed constructor wrote without a secure storage.
      await storePlaintext('k', 'v');
      final secure = _FlakySecureStorage();
      final store = OidcDefaultStore(
        secureStorageInstance: secure,
        sharedPreferencesAsync: prefs,
      );
      await store.init();
      expect(await store.get(tokens, key: 'k'), 'v');
      expect(secure.data['oidc.secureTokens.k'], 'v');
      expect(await prefs.getString('oidc.secureTokens.k'), isNull);
    });

    test('secureStorage is read-only, so nothing can switch a strict store to '
        'plaintext', () async {
      final secure = _FlakySecureStorage();
      final store = OidcDefaultStore(
        secureStorageInstance: secure,
        sharedPreferencesAsync: prefs,
      );
      await store.init();
      // 2.x code could assign this field; 3.0.0 has no setter.
      expect(
        () => (store as dynamic).secureStorage = null,
        throwsNoSuchMethodError,
      );
      await store.set(tokens, key: 'k', value: 'v');
      expect(secure.data['oidc.secureTokens.k'], 'v');
      expect(await prefs.getString('oidc.secureTokens.k'), isNull);
    });
  });

  group('secureTokens operations on one key run in order', () {
    test('a write that overlaps the first-read migration of the same key is '
        'not lost', () async {
      // 2.x left a plaintext refresh token behind.
      await storePlaintext('refresh_token', 'old-rt');
      final migrationStarted = Completer<void>();
      final releaseMigration = Completer<void>();
      var writes = 0;
      final secure = _FlakySecureStorage(
        onWrite: () async {
          // Hold the migration's secure write (the first one) until the new
          // value has been set.
          if (writes++ == 0) {
            migrationStarted.complete();
            await releaseMigration.future;
          }
        },
      );
      final store = OidcDefaultStore(
        secureStorageInstance: secure,
        sharedPreferencesAsync: prefs,
      );
      await store.init();

      // The first read migrates old-rt into secure storage.
      final read = store.get(tokens, key: 'refresh_token');
      await migrationStarted.future;
      // A refresh lands while the migration is still in flight.
      final write = store.set(tokens, key: 'refresh_token', value: 'new-rt');
      // Let the write run as far as it can before the migration finishes.
      await Future<void>.delayed(Duration.zero);
      releaseMigration.complete();

      expect(await read, 'old-rt');
      await write;
      expect(secure.data['oidc.secureTokens.refresh_token'], 'new-rt');
      expect(await store.get(tokens, key: 'refresh_token'), 'new-rt');
      expect(await prefs.getString('oidc.secureTokens.refresh_token'), isNull);
    });

    test(
      'a failed operation does not block the next one on the same key',
      () async {
        final secure = _FlakySecureStorage(failRead: true);
        final store = OidcDefaultStore(
          secureStorageInstance: secure,
          sharedPreferencesAsync: prefs,
        );
        await store.init();
        // The second read queues behind the first, which fails. If the queue
        // only moved on after a success, the second would never finish.
        final first = store.get(tokens, key: 'k');
        final second = store.get(tokens, key: 'k');
        await expectLater(first, throwsA(isA<OidcException>()));
        await expectLater(
          second.timeout(const Duration(seconds: 5)),
          throwsA(isA<OidcException>()),
        );
      },
    );

    test('operations on different keys do not wait for each other', () async {
      final held = Completer<void>();
      final release = Completer<void>();
      final secure = _FlakySecureStorage(
        onWrite: () async {
          if (!release.isCompleted) {
            held.complete();
            await release.future;
          }
        },
      );
      final store = OidcDefaultStore(
        secureStorageInstance: secure,
        sharedPreferencesAsync: prefs,
      );
      await store.init();
      final blocked = store.set(tokens, key: 'a', value: '1');
      // The write to 'a' is inside its queue slot and held there.
      await held.future;
      // Reading another key still finishes; one queue for every key would
      // leave it waiting behind 'a'.
      expect(
        await store.get(tokens, key: 'b').timeout(const Duration(seconds: 5)),
        isNull,
      );
      release.complete();
      await blocked;
    });
  });
}
