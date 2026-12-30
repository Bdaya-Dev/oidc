// 2.x copied its values from the legacy shared_preferences API to the async one
// and left the originals. A sign-out deleted only the copy.
//
// The web never reaches these paths, and has no secure storage to stand in for.
@TestOn('vm')
library;

// ignore_for_file: depend_on_referenced_packages

import 'package:flutter/foundation.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:logging/logging.dart';
import 'package:oidc_core/oidc_core.dart';
import 'package:oidc_default_store/oidc_default_store.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:shared_preferences_platform_interface/in_memory_shared_preferences_async.dart';
import 'package:shared_preferences_platform_interface/shared_preferences_async_platform_interface.dart';
import 'package:shared_preferences_platform_interface/shared_preferences_platform_interface.dart';

const _tokens = OidcStoreNamespace.secureTokens;
const _list = 'oidc.keys.secureTokens';
const _token = 'oidc.secureTokens.currentToken';
const _info = 'oidc.secureTokens.userInfo';
const _copied = 'oidc.__oidc_async_migration_done';
const _done = 'oidc.__oidc_legacy_tokens_removed';

/// The legacy store. Its removals stop working after [removals] of them.
class _Legacy extends InMemorySharedPreferencesStore {
  _Legacy(Map<String, Object> values)
    : super.withData({
        for (final MapEntry(:key, :value) in values.entries)
          'flutter.$key': value,
      });

  int? removals;

  @override
  Future<bool> remove(String key) async {
    if (removals case final left?) {
      if (left == 0) {
        throw StateError('no more removals of $key');
      }
      removals = left - 1;
    }
    return super.remove(key);
  }

  Future<Map<String, Object>> get values async => {
    for (final MapEntry(:key, :value) in (await getAll()).entries)
      key.substring('flutter.'.length): value,
  };
}

/// Secure storage, which can be locked.
class _Secure extends FlutterSecureStorage {
  final data = <String, String>{};
  bool isLocked = false;

  void _check() {
    if (isLocked) {
      throw StateError('locked');
    }
  }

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
    _check();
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
    _check();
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
    _check();
    data.remove(key);
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  late _Legacy legacy;
  late _Secure secure;
  late SharedPreferencesAsync prefs;

  /// A device with [old] in the legacy store and [now] in the async one.
  Future<void> useDevice({
    required Map<String, Object> old,
    required Map<String, Object> now,
  }) async {
    SharedPreferencesStorePlatform.instance = legacy = _Legacy(old);
    SharedPreferencesAsyncPlatform.instance =
        InMemorySharedPreferencesAsync.withData(now);
    prefs = SharedPreferencesAsync();
    secure = _Secure();
  }

  Future<OidcDefaultStore> start({bool isInsecure = false}) async {
    SharedPreferences.resetStatic();
    final store =
        (isInsecure
              ? OidcDefaultStore.insecure()
              : OidcDefaultStore(secureStorageInstance: secure))
          ..testIsWeb = false
          ..testHostSharesPrefsFile = false;
    await store.init();
    return store;
  }

  const oldSession = {
    _list: ['currentToken', 'userInfo'],
    _token: 'old token',
    _info: 'old info',
  };

  for (final isInsecure in [false, true]) {
    final name = isInsecure ? 'insecure()' : 'the default store';

    test('$name deletes the tokens of a user who signed out in 2.x, and '
        'nothing else', () async {
      const others = {
        'oidc.keys.state': ['s'],
        'oidc.state.s': 'state',
        'oidc.theme': 'dark',
        'other.keys.secureTokens': ['currentToken'],
        'other.secureTokens.currentToken': 'of another store',
        'secureTokens.currentToken': 'of the app',
      };
      await useDevice(
        old: {...oldSession, ...others},
        now: {_copied: true, _list: <String>[], 'app': 1},
      );

      await start(isInsecure: isInsecure);

      expect(await legacy.values, {_list: oldSession[_list], ...others});
      expect(await prefs.getAll(), {
        _copied: true,
        _done: true,
        _list: <String>[],
        'app': 1,
      });
    });

    test('$name leaves what is still listed', () async {
      await useDevice(
        old: oldSession,
        now: {
          _copied: true,
          _list: ['currentToken'],
          _token: 'token',
        },
      );

      await start(isInsecure: isInsecure);

      expect((await legacy.values).keys, unorderedEquals([_list, _token]));
      expect(await prefs.getString(_token), 'token');
      expect(await prefs.getBool(_done), isTrue);
    });
  }

  test('while secure storage is locked, a signed-in user keeps every copy, and '
      'the token is moved later', () async {
    await useDevice(
      old: oldSession,
      now: {_copied: true, ...oldSession, _token: 'token'},
    );
    secure.isLocked = true;

    final store = await start();
    await expectLater(
      store.get(_tokens, key: 'currentToken'),
      throwsA(isA<OidcException>()),
    );
    expect(await legacy.values, oldSession);

    secure.isLocked = false;
    final next = await start();
    expect(await next.get(_tokens, key: 'currentToken'), 'token');
    expect((await legacy.values).keys, unorderedEquals([_list, _info]));
  });

  test('it goes by the list of each manager. Without a list, nothing of a '
      'manager is deleted, and the next start tries again', () async {
    final old = {
      for (final manager in ['out', 'in', 'unknown']) ...{
        'oidc.$manager.keys.secureTokens': ['currentToken'],
        'oidc.$manager.secureTokens.currentToken': 'of $manager',
      },
    };
    await useDevice(
      old: old,
      now: {
        _copied: true,
        'oidc.out.keys.secureTokens': <String>[],
        'oidc.in.keys.secureTokens': ['currentToken'],
      },
    );
    final left = {...old}..remove('oidc.out.secureTokens.currentToken');

    await start();
    expect(await legacy.values, left);
    expect(await prefs.getBool(_done), isNull);

    await prefs.setStringList('oidc.unknown.keys.secureTokens', []);
    await start();
    left.remove('oidc.unknown.secureTokens.currentToken');
    expect(await legacy.values, left);
    expect(await prefs.getBool(_done), isTrue);
  });

  test("a list that can't be read deletes nothing", () async {
    await useDevice(old: oldSession, now: {_copied: true, _list: 'not a list'});

    await start();

    expect(await legacy.values, oldSession);
    expect(await prefs.getBool(_done), isNull);
  });

  test("another manager's list that can't be read does not sign out a user "
      'whose session 0.x left in secure storage', () async {
    debugDefaultTargetPlatformOverride = TargetPlatform.iOS;
    addTearDown(() => debugDefaultTargetPlatformOverride = null);
    const gone = 'oidc.gone.keys.secureTokens';
    await useDevice(
      old: {
        gone: ['currentToken'],
      },
      now: {
        _copied: true,
        _list: ['currentToken'],
        gone: 'not a list',
      },
    );
    FlutterSecureStorage.setMockInitialValues({_token: 'token'});
    SharedPreferences.resetStatic();
    final store = OidcDefaultStore()
      ..testIsWeb = false
      ..testHostSharesPrefsFile = false;
    await store.init();

    expect(await store.get(_tokens, key: 'currentToken'), 'token');
    expect(await prefs.getBool(_done), isNull);
  });

  test('a start that is cut off or fails in between is finished by the next '
      'one, and init() works', () async {
    final messages = <String>[];
    final logs = Logger.root.onRecord.listen(
      (record) => messages.add('${record.message} ${record.error}'),
    );
    addTearDown(logs.cancel);
    for (var removals = 0; removals < 2; removals++) {
      await useDevice(old: oldSession, now: {_copied: true, _list: <String>[]});
      legacy.removals = removals;

      await start();
      expect(await legacy.values, hasLength(3 - removals));
      expect(await prefs.getBool(_done), isNull);

      legacy.removals = null;
      await start();
      expect((await legacy.values).keys, [_list]);
      expect(await prefs.getBool(_done), isTrue);
    }
    expect(messages.where((m) => m.contains('old plaintext')), hasLength(2));
    expect(messages.join(), isNot(contains('currentToken')));
  });

  test('the run that makes the copy deletes nothing, and the session goes '
      'on', () async {
    await useDevice(old: oldSession, now: {});

    final store = await start();
    expect(await legacy.values, oldSession);
    expect(await prefs.getBool(_done), isNull);

    await start();
    expect(await legacy.values, oldSession);
    expect(await store.get(_tokens, key: 'currentToken'), 'old token');
  });

  test('it runs once', () async {
    await useDevice(
      old: oldSession,
      now: {_copied: true, _done: true, _list: <String>[]},
    );

    await start();

    expect(await legacy.values, oldSession);
  });

  test('without a prefix, and with preferences of the app, the legacy store is '
      "the app's own", () async {
    for (final (prefix, isInjected) in [
      (null, false),
      ('', false),
      ('oidc', true),
    ]) {
      const old = {
        ...oldSession,
        'keys.secureTokens': ['currentToken'],
        'secureTokens.currentToken': 'token',
      };
      await useDevice(
        old: old,
        now: {
          _copied: true,
          _list: <String>[],
          'keys.secureTokens': <String>[],
        },
      );
      SharedPreferences.resetStatic();
      final store =
          OidcDefaultStore(
              secureStorageInstance: secure,
              storagePrefix: prefix,
              sharedPreferencesAsync: isInjected ? prefs : null,
            )
            ..testIsWeb = false
            ..testHostSharesPrefsFile = false;
      await store.init();

      expect(await legacy.values, old, reason: '$prefix, $isInjected');
    }
  });
}
