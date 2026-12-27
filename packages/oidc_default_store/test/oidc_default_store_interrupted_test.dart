// The web paths are covered by the browser suite; these tests put in-memory
// stores behind the plugins, which the web branches never read.
@TestOn('vm')
library;

import 'package:flutter/services.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:oidc_core/oidc_core.dart';
import 'package:oidc_default_store/oidc_default_store.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:shared_preferences_platform_interface/in_memory_shared_preferences_async.dart';
import 'package:shared_preferences_platform_interface/shared_preferences_async_platform_interface.dart';
import 'package:shared_preferences_platform_interface/shared_preferences_platform_interface.dart';
import 'package:shared_preferences_platform_interface/types.dart';

const _tokens = OidcStoreNamespace.secureTokens;
const _keys = {'currentToken', 'userInfo'};
const _index = 'oidc.keys.secureTokens';

/// What one device keeps on disk: secure storage, `SharedPreferencesAsync` and
/// the legacy `SharedPreferences`. [start] opens it with a new store, as an app
/// launch does.
class _Device {
  _Device({
    this.insecure = false,
    String? secure,
    String? plaintext,
    String? legacy,
    bool migrated = true,
  }) {
    if (secure != null) {
      this.secure.addAll({for (final k in _keys) _name(k): secure});
    }
    prefs = _Prefs(this, {
      if (secure != null || plaintext != null) _index: _keys.toList(),
      if (plaintext != null)
        for (final k in _keys) _name(k): plaintext,
      if (migrated) 'oidc.__oidc_async_migration_done': true,
    });
    this.legacy = _Legacy(this, {
      if (legacy != null) ...{
        for (final k in _keys) 'flutter.${_name(k)}': legacy,
        'flutter.$_index': _keys.toList(),
      },
    });
  }

  static String _name(String key) => 'oidc.secureTokens.$key';

  final bool insecure;
  final secure = <String, String>{};
  late final _Prefs prefs;
  late final _Legacy legacy;

  /// How many changes the stores were asked for, and which of them fail. A
  /// change that fails leaves the data as it was.
  int changes = 0;
  bool Function(int change) fails = _never;
  static bool _never(int _) => false;

  bool nextChangeFails() => fails(changes++);

  void change() {
    if (nextChangeFails()) {
      throw PlatformException(code: 'io', message: 'store unavailable');
    }
  }

  Future<OidcDefaultStore> start() async {
    SharedPreferencesAsyncPlatform.instance = prefs;
    SharedPreferencesStorePlatform.instance = legacy;
    SharedPreferences.resetStatic();
    final store =
        insecure
              ? OidcDefaultStore.insecure()
              : OidcDefaultStore(secureStorageInstance: _Secure(this))
          // Android, iOS and macOS: a separate legacy store.
          ..testHostSharesPrefsFile = false;
    await store.init();
    return store;
  }

  /// Every token value left anywhere on the device.
  Future<Set<String>> leftovers() async => {
    ...secure.values,
    ...(await prefs.all()).values.whereType<String>(),
    ...(await legacy.getAll()).values.whereType<String>(),
  };
}

class _Secure extends FlutterSecureStorage {
  const _Secure(this.device);

  final _Device device;

  @override
  Future<String?> read({
    required String key,
    AppleOptions? iOptions,
    AndroidOptions? aOptions,
    LinuxOptions? lOptions,
    WebOptions? webOptions,
    AppleOptions? mOptions,
    WindowsOptions? wOptions,
  }) async => device.secure[key];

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
    device.change();
    device.secure[key] = value!;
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
    device.change();
    device.secure.remove(key);
  }
}

base class _Prefs extends InMemorySharedPreferencesAsync {
  _Prefs(this.device, super.data) : super.withData();

  final _Device device;

  Future<Map<String, Object>> all() => getPreferences(
    const GetPreferencesParameters(filter: PreferencesFilters()),
    const SharedPreferencesOptions(),
  );

  @override
  Future<bool> setString(
    String key,
    String value,
    SharedPreferencesOptions options,
  ) async {
    device.change();
    return super.setString(key, value, options);
  }

  @override
  Future<bool> setStringList(
    String key,
    List<String> value,
    SharedPreferencesOptions options,
  ) async {
    device.change();
    return super.setStringList(key, value, options);
  }

  @override
  Future<bool> setBool(
    String key,
    bool value,
    SharedPreferencesOptions options,
  ) async {
    device.change();
    return super.setBool(key, value, options);
  }

  // SharedPreferencesAsync.remove() ends up here.
  @override
  Future<bool> clear(
    ClearPreferencesParameters parameters,
    SharedPreferencesOptions options,
  ) async {
    device.change();
    return super.clear(parameters, options);
  }
}

class _Legacy extends InMemorySharedPreferencesStore {
  _Legacy(this.device, super.data) : super.withData();

  final _Device device;

  // Android reports a failed commit as `false`; nothing is thrown.
  @override
  Future<bool> remove(String key) async =>
      !device.nextChangeFails() && await super.remove(key);
}

/// What `OidcUserManager.forgetUser()` does with the store.
Future<void> _signOut(OidcDefaultStore store) async {
  final keys = await store.getAllKeys(_tokens);
  if (keys.isNotEmpty) {
    await store.removeMany(_tokens, keys: keys);
  }
}

/// Signs out, and once more if that throws.
Future<void> _signOutWithRetry(OidcDefaultStore store) async {
  try {
    await _signOut(store);
  } on Object catch (_) {
    await _signOut(store);
  }
}

/// The values a start of the app finds, by the fixed keys it asks for.
Future<Set<String>> _session(OidcDefaultStore store) async =>
    (await store.getMany(_tokens, keys: _keys)).values.toSet();

/// Runs [action] on a new device again and again, each time with trouble at the
/// next change, until it ran once without any. With [stop] the app is gone from
/// that change on; otherwise only that one change fails.
Future<void> _troubleAtEveryChange(
  _Device Function() newDevice, {
  required bool stop,
  required Future<void> Function(OidcDefaultStore store) action,
  required Future<void> Function(_Device device, {required bool failed}) then,
}) async {
  for (var n = 0; ; n++) {
    final device = newDevice()
      ..fails = stop ? (change) => change >= n : (change) => change == n;
    var failed = false;
    try {
      await action(await device.start());
    } on Object catch (_) {
      failed = true;
    }
    final happened = device.changes > n;
    device.fails = _Device._never;
    printOnFailure('trouble at change $n, action failed: $failed');
    await then(device, failed: failed);
    if (!happened) {
      expect(n, greaterThan(0), reason: 'the action changed nothing');
      return;
    }
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  Future<void> expectSignOutLeavesNothing(_Device device) async {
    await _signOut(await device.start());
    expect(await _session(await device.start()), isEmpty);
    expect(await device.leftovers(), isEmpty);
  }

  final devices = <String, _Device Function()>{
    'secure storage, with an older plaintext copy': () =>
        _Device(secure: 'new', plaintext: 'old', legacy: 'old'),
    'secure storage, with an older legacy copy that is not migrated yet': () =>
        _Device(secure: 'new', legacy: 'old', migrated: false),
    'insecure(), with an older legacy copy': () => _Device(
      insecure: true,
      plaintext: 'new',
      legacy: 'old',
      migrated: false,
    ),
  };

  for (final MapEntry(key: name, value: newDevice) in devices.entries) {
    group(name, () {
      test('a sign-out that fails once and is tried again removes every copy, '
          'and the session stays gone', () async {
        await _troubleAtEveryChange(
          newDevice,
          stop: false,
          action: _signOutWithRetry,
          then: (device, {required failed}) async {
            expect(failed, isFalse);
            expect(await _session(await device.start()), isEmpty);
            expect(await device.leftovers(), isEmpty);
          },
        );
      });

      for (final stop in [true, false]) {
        test(
          'a sign-out that ${stop ? 'is cut off' : 'fails once'} never '
          'brings the older copy back, and the next one finishes it',
          () async {
            await _troubleAtEveryChange(
              newDevice,
              stop: stop,
              action: _signOut,
              then: (device, {required failed}) async {
                final session = await _session(await device.start());
                expect(session, failed ? isNot(contains('old')) : isEmpty);
                await expectSignOutLeavesNothing(device);
              },
            );
          },
        );
      }

      for (final stop in [true, false]) {
        test('a write that ${stop ? 'is cut off' : 'fails once'} keeps a '
            'session, and sign-out still reaches it', () async {
          await _troubleAtEveryChange(
            newDevice,
            stop: stop,
            action: (store) => store.setMany(
              _tokens,
              values: {for (final k in _keys) k: 'newest'},
            ),
            then: (device, {required failed}) async {
              final session = await _session(await device.start());
              expect(session, isNotEmpty);
              expect(session, isNot(contains('old')));
              if (!failed) {
                expect(session, {'newest'});
              }
              await expectSignOutLeavesNothing(device);
            },
          );
        });
      }
    });
  }

  for (final insecure in [false, true]) {
    for (final stop in [true, false]) {
      test(
        'a first sign-in that ${stop ? 'is cut off' : 'fails once'} stores '
        'no token that sign-out misses${insecure ? ', insecure()' : ''}',
        () async {
          await _troubleAtEveryChange(
            () => _Device(insecure: insecure),
            stop: stop,
            action: (store) => store.setMany(
              _tokens,
              values: {for (final k in _keys) k: 'new'},
            ),
            then: (device, {required failed}) async {
              if (!failed) {
                expect(await _session(await device.start()), {'new'});
              }
              await expectSignOutLeavesNothing(device);
            },
          );
        },
      );
    }
  }

  final upgrades = <String, _Device Function()>{
    'plaintext from 2.x': () => _Device(plaintext: 'old'),
    'plaintext in the legacy store': () =>
        _Device(legacy: 'old', migrated: false),
    'plaintext in the legacy store, insecure()': () =>
        _Device(insecure: true, legacy: 'old', migrated: false),
  };

  for (final MapEntry(key: name, value: newDevice) in upgrades.entries) {
    group('moving $name', () {
      for (final stop in [true, false]) {
        test('${stop ? 'cut off' : 'failing once'} at any point keeps the '
            'session, and sign-out still reaches it', () async {
          await _troubleAtEveryChange(
            newDevice,
            stop: stop,
            action: _session,
            then: (device, {required failed}) async {
              final store = await device.start();
              expect(await store.getMany(_tokens, keys: _keys), {
                for (final k in _keys) k: 'old',
              });
              await expectSignOutLeavesNothing(device);
            },
          );
        });
      }

      test('failing once does not undo a sign-out in the same run', () async {
        var signedOut = false;
        await _troubleAtEveryChange(
          newDevice,
          stop: false,
          action: (store) async {
            signedOut = false;
            try {
              signedOut = (await _session(store)).isNotEmpty;
            } on OidcException catch (_) {}
            if (signedOut) {
              await _signOutWithRetry(store);
            }
          },
          then: (device, {required failed}) async {
            expect(failed, isFalse);
            // A run that could not read the session has nobody to sign out, so
            // the session has to be there on the next start.
            expect(
              await _session(await device.start()),
              signedOut ? isEmpty : {'old'},
            );
          },
        );
        expect(signedOut, isTrue);
      });
    });
  }

  test('moving a plaintext value that no key list has any more lists it again, '
      'so sign-out reaches it', () async {
    // 2.x took a key off the list before it deleted the value.
    final device = _Device(plaintext: 'old');
    await device.prefs.setStringList(
      _index,
      [],
      const SharedPreferencesOptions(),
    );

    expect(await _session(await device.start()), {'old'});
    await expectSignOutLeavesNothing(device);
  });

  test('an insecure() sign-out that fails once never brings the legacy copy '
      'back when init() copies it again', () async {
    for (var n = 0; n < 2 * _keys.length; n++) {
      final device = _Device(insecure: true, plaintext: 'new', legacy: 'old');
      final store = await device.start();
      // An init() that could not write its marker copies again next time.
      await device.prefs.clear(
        const ClearPreferencesParameters(
          filter: PreferencesFilters(
            allowList: {'oidc.__oidc_async_migration_done'},
          ),
        ),
        const SharedPreferencesOptions(),
      );
      final before = device.changes;
      device.fails = (change) => change == before + n;

      await expectLater(_signOut(store), throwsA(anything));

      device.fails = _Device._never;
      expect(await _session(await device.start()), isNot(contains('old')));
    }
  });

  test('a removal tries every key, but leaves the newer copies of a key alone '
      'when an older one stays, then throws an OidcException and keeps the keys '
      'listed', () async {
    final device = _Device(secure: 'new', plaintext: 'old', legacy: 'old');
    final store = await device.start();
    final before = device.changes;
    device.fails = (_) => true;

    await expectLater(_signOut(store), throwsA(isA<OidcException>()));

    // Only the oldest copy of each key.
    expect(device.changes - before, _keys.length);
    expect(await store.getAllKeys(_tokens), _keys);
  });

  test('a removal in another namespace never leaves a value whose key is not '
      'listed', () async {
    const state = OidcStoreNamespace.state;
    for (final trouble in [0, 1]) {
      final device = _Device();
      final store = await device.start();
      await store.set(state, key: 's1', value: 'v');
      final before = device.changes;
      device.fails = (change) => change == before + trouble;
      await expectLater(
        store.remove(state, key: 's1'),
        throwsA(isA<PlatformException>()),
      );
      device.fails = _Device._never;
      if (await store.get(state, key: 's1') != null) {
        expect(await store.getAllKeys(state), {'s1'});
      }
      await store.remove(state, key: 's1');
      expect(await store.getAllKeys(state), isEmpty);
    }
  });

  group('overlapping calls keep the key list right', () {
    test('writes of different keys', () async {
      final device = _Device();
      final store = await device.start();
      await Future.wait([
        for (final k in _keys) store.set(_tokens, key: k, value: 'new'),
      ]);
      expect(await store.getAllKeys(_tokens), _keys);
      await expectSignOutLeavesNothing(device);
    });

    test('a write that starts while the same key is being removed', () async {
      final device = _Device(secure: 'new');
      final store = await device.start();
      final removal = store.removeMany(_tokens, keys: _keys);
      final write = store.set(_tokens, key: 'currentToken', value: 'newer');
      await Future.wait([removal, write]);
      expect(await _session(store), {'newer'});
      expect(await store.getAllKeys(_tokens), {'currentToken'});
    });
  });
}
