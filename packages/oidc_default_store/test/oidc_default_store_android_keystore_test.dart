// The web never reaches these paths, and the fake below stands in for the
// Android plugin.
@TestOn('vm')
library;

import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:oidc_core/oidc_core.dart';
import 'package:oidc_default_store/oidc_default_store.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:shared_preferences_platform_interface/in_memory_shared_preferences_async.dart';
import 'package:shared_preferences_platform_interface/shared_preferences_async_platform_interface.dart';

const _tokens = OidcStoreNamespace.secureTokens;
const _channel = MethodChannel('plugins.it_nomads.com/flutter_secure_storage');

/// The plugin's file for storages without a namespace. An app's own
/// `FlutterSecureStorage()` uses it too.
const _sharedFile = 'FlutterSecureStorage';
const _ownFile = 'oidc_default_store';

String _name(String key) => 'oidc.secureTokens.$key';

/// The Android side of `flutter_secure_storage` 11.2, as far as errors go:
///
/// - The first call opens the file with its Keystore key. If that fails, the
///   plugin tries again at once. If it fails again, `resetOnError` deletes the
///   whole file and makes a new key. Without it the call throws, and the next
///   call tries to open the file again. Errors that don't come from the key
///   always throw.
/// - The options of the call that opened the file stay in force until the app
///   stops.
/// - A value that can't be decrypted is deleted with `resetOnError`, and throws
///   without it.
class _AndroidPlugin {
  final files = <String, Map<String, String>>{};
  final damaged = <String>{};

  /// How often opening a file fails before it works again.
  int openFailures = 0;

  /// Whether those failures are about the key.
  bool keyFails = true;

  /// The Keystore key of these files is gone for good.
  final brokenKeys = <String>{};

  /// Fails every write to an open file.
  bool writesFail = false;

  /// Runs after each call.
  void Function(MethodCall call)? afterCall;

  final _resetOnError = <String, bool>{};
  final calls = <MethodCall>[];

  void restartApp() => _resetOnError.clear();

  bool _opens(String file) {
    if (openFailures > 0) {
      openFailures--;
      return false;
    }
    return !brokenKeys.contains(file);
  }

  Never _fail(String message) =>
      throw PlatformException(code: 'Exception encountered', message: message);

  Future<Object?> handle(MethodCall call) async {
    calls.add(call);
    final arguments = call.arguments as Map<Object?, Object?>;
    final options = arguments['options']! as Map<Object?, Object?>;
    final namespace = options['storageNamespace'] as String? ?? '';
    final file = namespace.isEmpty ? _sharedFile : namespace;
    final values = files.putIfAbsent(file, () => {});
    if (!_resetOnError.containsKey(file)) {
      final reset = options['resetOnError'] == 'true';
      if (!_opens(file) && !(keyFails && _opens(file))) {
        if (!reset || !keyFails) {
          _fail('Migration failed after algorithm change');
        }
        values.clear();
        brokenKeys.remove(file);
      }
      _resetOnError[file] = reset;
    }
    try {
      if (call.method == 'readAll') {
        return {...values};
      }
      final key = arguments['key']! as String;
      switch (call.method) {
        case 'containsKey':
          return values.containsKey(key);
        case 'read':
          if (values.containsKey(key) && damaged.contains(key)) {
            if (!_resetOnError[file]!) {
              _fail('mac check in GCM failed');
            }
            values.remove(key);
          }
          return values[key];
        case 'write':
          if (writesFail) {
            _fail('write failed');
          }
          values[key] = arguments['value']! as String;
          damaged.remove(key);
        case 'delete':
          values.remove(key);
      }
      return null;
    } finally {
      afterCall?.call(call);
    }
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  late _AndroidPlugin plugin;
  late InMemorySharedPreferencesAsync prefs;

  setUp(() {
    debugDefaultTargetPlatformOverride = TargetPlatform.android;
    plugin = _AndroidPlugin();
    prefs = InMemorySharedPreferencesAsync.empty();
    SharedPreferencesAsyncPlatform.instance = prefs;
    SharedPreferences.setMockInitialValues({});
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(_channel, plugin.handle);
  });

  tearDown(() {
    debugDefaultTargetPlatformOverride = null;
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(_channel, null);
  });

  Future<OidcDefaultStore> start([FlutterSecureStorage? storage]) async {
    plugin
      ..restartApp()
      ..calls.clear();
    final store = OidcDefaultStore(secureStorageInstance: storage);
    await store.init();
    return store;
  }

  Future<void> signIn(OidcDefaultStore store, [String token = 'session']) =>
      store.setMany(
        _tokens,
        values: {'currentToken': token, 'userInfo': token},
      );

  Future<String?> token(OidcDefaultStore store) =>
      store.get(_tokens, key: 'currentToken');

  group('a temporary Keystore error', () {
    // Shorter than the store waits before its second try.
    void failBriefly() {
      plugin.openFailures = 1000;
      Timer(const Duration(milliseconds: 20), () => plugin.openFailures = 0);
    }

    test('that is over quickly goes unnoticed by a read', () async {
      await signIn(await start());
      final store = await start();
      failBriefly();

      expect(await token(store), 'session');
    });

    test('that is over quickly does not make a write start over', () async {
      await signIn(await start());
      final store = await start();
      failBriefly();

      await store.set(_tokens, key: 'nonce', value: 'n');

      expect(await store.get(_tokens, key: 'nonce'), 'n');
      expect(await token(store), 'session');
    });

    test('that is over quickly goes unnoticed by a removal', () async {
      await signIn(await start());
      final store = await start();
      failBriefly();

      await store.removeMany(_tokens, keys: {'currentToken', 'userInfo'});

      expect(plugin.files[_ownFile], isEmpty);
    });

    test('that lasts makes the read throw and keeps the session', () async {
      await signIn(await start());
      final store = await start();
      plugin.openFailures = 1000;

      await expectLater(token(store), throwsA(isA<OidcException>()));

      plugin.openFailures = 0;
      expect(await token(store), 'session', reason: 'later in the same run');
      expect(await token(await start()), 'session', reason: 'next start');
    });

    test('that lasts makes a removal throw, and it can be repeated', () async {
      await signIn(await start());
      final store = await start();
      plugin.openFailures = 1000;

      await expectLater(
        store.removeMany(_tokens, keys: {'currentToken', 'userInfo'}),
        throwsA(isA<OidcException>()),
      );
      expect(plugin.files[_ownFile], hasLength(2));

      plugin.openFailures = 0;
      await store.removeMany(_tokens, keys: await store.getAllKeys(_tokens));
      expect(plugin.files[_ownFile], isEmpty);
    });
  });

  test("an error that isn't about the key makes a write throw and keeps the "
      'session', () async {
    await signIn(await start());
    final store = await start();
    plugin
      ..keyFails = false
      ..openFailures = 1000;

    await expectLater(
      signIn(store, 'new session'),
      throwsA(isA<OidcException>()),
    );

    plugin.openFailures = 0;
    expect(await token(await start()), 'session');
  });

  group('a Keystore key that is gone', () {
    test(
      'does not block the next sign-in, which starts the file over',
      () async {
        final first = await start();
        await signIn(first);
        await first.set(
          _tokens,
          key: 'currentToken',
          value: 'other session',
          managerId: 'other',
        );
        plugin.brokenKeys.add(_ownFile);

        final store = await start();
        await expectLater(token(store), throwsA(isA<OidcException>()));
        expect(
          plugin.files[_ownFile],
          hasLength(3),
          reason: 'reads delete none',
        );

        await signIn(store, 'new session');

        expect(await token(store), 'new session');
        final next = await start();
        expect(await token(next), 'new session');
        expect(
          await next.get(_tokens, key: 'currentToken', managerId: 'other'),
          isNull,
          reason: 'the file is shared by every manager',
        );
      },
    );

    test("starting over leaves the app's own values alone", () async {
      const own = FlutterSecureStorage();
      await signIn(await start());
      await own.write(key: 'pin', value: '1234');
      plugin.brokenKeys.add(_ownFile);

      await signIn(await start(), 'new session');

      expect(await own.read(key: 'pin'), '1234');
    });

    test("in the app's own file does not cost the session", () async {
      const own = FlutterSecureStorage();
      await signIn(await start());
      await own.write(key: 'pin', value: '1234');
      plugin.brokenKeys.add(_sharedFile);

      final store = await start();
      expect(await own.read(key: 'pin'), isNull);

      expect(await token(store), 'session');
    });
  });

  group('an open file is never started over', () {
    test('because one value is damaged: only that value is missing', () async {
      await signIn(await start());
      plugin.damaged.add(_name('userInfo'));

      final store = await start();
      expect(await store.getMany(_tokens, keys: {'currentToken', 'userInfo'}), {
        'currentToken': 'session',
      });

      await store.set(_tokens, key: 'userInfo', value: 'new');
      expect(await store.get(_tokens, key: 'userInfo'), 'new');
      expect(await token(store), 'session');
      expect(plugin.calls.map((c) => c.method), isNot(contains('delete')));
    });

    test('because a write fails', () async {
      await signIn(await start());
      final store = await start();
      plugin.writesFail = true;

      await expectLater(
        signIn(store, 'new session'),
        throwsA(isA<OidcException>()),
      );

      expect(
        plugin.calls.map(
          (c) => ((c.arguments as Map)['options'] as Map)['resetOnError'],
        ),
        everyElement('false'),
      );
      plugin.writesFail = false;
      expect(await token(await start()), 'session');
    });
  });

  test('moving a plaintext token never starts the file over', () async {
    final first = await start();
    await signIn(first);
    await prefs.setString(
      _name('old'),
      'plaintext',
      const SharedPreferencesOptions(),
    );
    final store = await start();
    // The file opens for the read, and then the key is gone.
    plugin.afterCall = (call) {
      if (call.method == 'read') {
        plugin
          ..restartApp()
          ..brokenKeys.add(_ownFile);
      }
    };

    await expectLater(
      store.get(_tokens, key: 'old'),
      throwsA(isA<OidcException>()),
    );

    expect(plugin.files[_ownFile], hasLength(2));
    expect(
      await prefs.getString(_name('old'), const SharedPreferencesOptions()),
      'plaintext',
    );
  });

  group('the file', () {
    test("is the store's own unless a storage is passed", () async {
      await signIn(await start());
      expect(plugin.files.keys, [_ownFile]);
    });

    /// Stores a session the way 2.0.0 did for an app that passed
    /// `createHardenedSecureStorage()`: with the options of that release, and
    /// with the names of the keys in `shared_preferences`.
    Future<void> signInWith2x() async {
      const storage = FlutterSecureStorage(
        iOptions: OidcDefaultStore.recommendedIOSOptions,
        mOptions: OidcDefaultStore.recommendedMacOsOptions,
      );
      await storage.write(key: _name('currentToken'), value: 'from 2.x');
      await storage.write(key: _name('userInfo'), value: 'user');
      await prefs.setStringList('oidc.keys.secureTokens', [
        'currentToken',
        'userInfo',
      ], const SharedPreferencesOptions());
    }

    test('of an app that passed createHardenedSecureStorage in 2.0.0 stays the '
        'same, so its session is still there after the upgrade', () async {
      await signInWith2x();
      expect(plugin.files.keys, [_sharedFile]);

      final store = await start(OidcDefaultStore.createHardenedSecureStorage());

      final keys = await store.getAllKeys(_tokens);
      expect(await store.getMany(_tokens, keys: keys), {
        'currentToken': 'from 2.x',
        'userInfo': 'user',
      });

      await store.removeMany(_tokens, keys: keys);
      expect(plugin.files, {_sharedFile: isEmpty}, reason: 'after sign-out');
    });

    test('changes for an app that stops passing it, and the code in the docs '
        'deletes the old tokens', () async {
      const own = FlutterSecureStorage();
      await own.write(key: 'pin', value: '1234');
      await signInWith2x();

      final store = await start();
      expect(await token(store), isNull);
      expect(plugin.files[_sharedFile], hasLength(3));
      await signIn(store, 'new session');

      // As in docs/oidc_default_store.md, "Migrating from 2.x".
      final old = OidcDefaultStore.createHardenedSecureStorage();
      for (final key in (await old.readAll()).keys.where(
        (key) => key.startsWith('oidc.'),
      )) {
        await old.delete(key: key);
      }

      expect(plugin.files[_sharedFile], {'pin': '1234'});
      expect(await token(store), 'new session');
    });
  });

  test('createHardenedSecureStorage keeps the session through a temporary '
      'error and starts over at sign-in, like the default', () async {
    final storage = OidcDefaultStore.createHardenedSecureStorage();
    await signIn(await start(storage));
    plugin.openFailures = 1000;
    final store = await start(storage);

    await expectLater(token(store), throwsA(isA<OidcException>()));
    expect(plugin.files[_sharedFile], hasLength(2));

    await signIn(store, 'new session');
    expect(await token(store), 'new session');
  });

  group('a storage with other Android options decides for itself', () {
    test('and deletes its values when it is told to', () async {
      const storage = FlutterSecureStorage();
      await signIn(await start(storage));
      plugin.openFailures = 2;

      expect(await token(await start(storage)), isNull);
      expect(plugin.calls, hasLength(1));
    });

    test('or never starts over when it is not', () async {
      const storage = FlutterSecureStorage(
        aOptions: AndroidOptions(resetOnError: false, storageNamespace: 'app'),
      );
      await signIn(await start(storage));
      plugin.brokenKeys.add('app');
      final store = await start(storage);

      await expectLater(signIn(store), throwsA(isA<OidcException>()));

      expect(plugin.files['app'], hasLength(2));
      expect(plugin.calls, hasLength(1));
    });
  });

  test('other platforms get one call and no reset', () async {
    debugDefaultTargetPlatformOverride = TargetPlatform.iOS;
    final store = await start();
    plugin.openFailures = 1000;

    await expectLater(signIn(store), throwsA(isA<OidcException>()));

    expect(plugin.calls, hasLength(1));
  });
}
