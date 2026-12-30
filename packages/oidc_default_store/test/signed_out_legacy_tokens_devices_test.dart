// The clean-up of signed_out_legacy_tokens_test.dart on random devices: what an
// app reads and lists is the same as on a device where it has run already. The
// seeds are fixed, so every run checks the same devices.
//
// The web never reaches these paths, and has no secure storage to stand in for.
@TestOn('vm')
library;

// ignore_for_file: depend_on_referenced_packages

import 'dart:collection';
import 'dart:convert';
import 'dart:math';

import 'package:flutter/foundation.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:oidc_core/oidc_core.dart';
import 'package:oidc_default_store/oidc_default_store.dart';
import 'package:oidc_default_store/src/token_file.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:shared_preferences_platform_interface/in_memory_shared_preferences_async.dart';
import 'package:shared_preferences_platform_interface/shared_preferences_async_platform_interface.dart';
import 'package:shared_preferences_platform_interface/shared_preferences_platform_interface.dart';

const _seeds = 130;
const _tokens = OidcStoreNamespace.secureTokens;
const _copied = 'oidc.__oidc_async_migration_done';
const _done = 'oidc.__oidc_legacy_tokens_removed';
const _keys = ['currentToken', 'userInfo', 'client_registration.https://op'];
const _managers = [null, 'a'];

String _list(String? manager) =>
    ['oidc', ?manager, 'keys', 'secureTokens'].join('.');

String _name(String? manager, String key) =>
    ['oidc', ?manager, 'secureTokens', key].join('.');

enum _Kind { android, ios, linux, windows, passedStorage, insecure }

/// The values of `flutter_secure_storage`, which can be locked.
class _SecureValues extends MapBase<String, String> {
  _SecureValues(this._data);

  final Map<String, String> _data;
  bool isLocked = false;

  @override
  String? operator [](Object? key) =>
      isLocked ? throw StateError('locked') : _data[key];

  @override
  void operator []=(String key, String value) => _data[key] = value;

  @override
  Iterable<String> get keys => _data.keys;

  @override
  String? remove(Object? key) => _data.remove(key);

  @override
  void clear() => _data.clear();
}

/// The store's own file on Windows, next to that of the plugin.
class _File implements TokenFile {
  _File(this._ofPlugin);

  final Map<String, String> _ofPlugin;
  final _data = <String, String>{};
  bool isLocked = false;

  void _check() {
    if (isLocked) {
      throw const TokenFileException('locked');
    }
  }

  @override
  Future<Map<String, String>> read({bool patient = false}) async {
    _check();
    return {..._data};
  }

  @override
  Future<Map<String, String>> readPluginFile() async {
    _check();
    return {..._ofPlugin};
  }

  @override
  Future<bool> change(
    Map<String, String?> changes, {
    String? unless,
    bool startOver = false,
  }) async {
    _check();
    if (unless != null && _data.containsKey(unless)) {
      return false;
    }
    for (final MapEntry(:key, :value) in changes.entries) {
      if (value == null) {
        _data.remove(key);
      } else {
        _data[key] = value;
      }
    }
    return false;
  }
}

/// What the versions before 3.0 left on a device: in the legacy store, in the
/// async one and in secure storage.
class _Device {
  _Device(
    this._random, {
    required bool damagesOwnList,
    required bool damagesForeignList,
  }) : kind = _Kind.values[_random.nextInt(_Kind.values.length)] {
    if (_random.nextInt(8) != 0) {
      async[_copied] = true;
    }
    for (final manager in _managers) {
      if (_random.nextInt(6) != 0) {
        legacy[_list(manager)] = _some(4).toList();
      }
      for (final key in _some(3)) {
        legacy[_name(manager, key)] = _value(key, 'legacy');
      }
      switch (_random.nextInt(12)) {
        case 0:
          break;
        case 1 when damagesOwnList:
          async[_list(manager)] = 'not a list';
        default:
          async[_list(manager)] = _some(2 + _random.nextInt(3)).toList();
      }
      for (final key in _some(2)) {
        async[_name(manager, key)] = _value(key, 'async');
      }
      for (final key in _some(2)) {
        secure[_name(manager, key)] = _value(key, 'secure');
      }
    }
    if (damagesForeignList) {
      legacy[_list('gone')] = ['currentToken'];
      async[_list('gone')] = 'not a list';
    }
  }

  final Random _random;
  final _Kind kind;
  final legacy = <String, Object>{};
  final async = <String, Object>{};
  final secure = <String, String>{};

  Set<String> _some(int of) => {
    for (final key in _keys)
      if (_random.nextInt(of) != 0) key,
  };

  String _value(String key, String where) => key == 'currentToken'
      ? jsonEncode({
          'where': where,
          if (_random.nextInt(5) != 0)
            OidcConstants_Store.expiresInReferenceDate: DateTime.utc(
              2026,
              1 + _random.nextInt(5),
            ).toIso8601String(),
        })
      : '$key $where';
}

/// Starts the app three times on [device], where both managers read, sign in and
/// sign out. Returns what they saw, and which tokens the clean-up missed.
Future<({List<String> seen, List<String> missed})> _use(
  _Device device,
  int seed, {
  required bool isCleanedUp,
}) async {
  final random = Random(seed);
  final sharesFile = device.kind == _Kind.linux || device.kind == _Kind.windows;
  debugDefaultTargetPlatformOverride = switch (device.kind) {
    _Kind.ios => TargetPlatform.iOS,
    _Kind.linux => TargetPlatform.linux,
    _Kind.windows => TargetPlatform.windows,
    _ => TargetPlatform.android,
  };
  final ofLegacyApi = {
    for (final MapEntry(:key, :value) in device.legacy.entries)
      'flutter.$key': value,
  };
  final legacy = InMemorySharedPreferencesStore.withData({
    if (!sharesFile) ...ofLegacyApi,
  });
  SharedPreferencesStorePlatform.instance = legacy;
  SharedPreferencesAsyncPlatform.instance =
      InMemorySharedPreferencesAsync.withData({
        ...device.async,
        if (isCleanedUp) _done: true,
        if (sharesFile) ...ofLegacyApi,
      });
  final values = _SecureValues({...device.secure});
  final file = _File({...device.secure});

  final seen = <String>[];
  for (var start = 0; start < 3; start++) {
    FlutterSecureStorage.setMockInitialValues(values);
    values.isLocked = file.isLocked = start == 0 && random.nextInt(5) == 0;
    SharedPreferences.resetStatic();
    final store =
        (switch (device.kind) {
            _Kind.insecure => OidcDefaultStore.insecure(),
            _Kind.passedStorage => OidcDefaultStore(
              secureStorageInstance: const FlutterSecureStorage(),
            ),
            _ => OidcDefaultStore(),
          })
          ..testIsWeb = false
          ..testHostSharesPrefsFile = sharesFile
          ..testUsesWindowsTokenFile = device.kind == _Kind.windows
          ..testTokenFile = file;
    await store.init();

    for (final manager in _managers) {
      Future<void> step(String what, Future<Object?> Function() run) async {
        String result;
        try {
          result = '${await run()}';
        } on Object catch (e) {
          result = 'threw ${e.runtimeType}';
        }
        seen.add('start $start, manager $manager, $what: $result');
      }

      Future<void> read() => step(
        'read',
        () => store.getMany(_tokens, keys: _keys.toSet(), managerId: manager),
      );
      await read();
      switch (random.nextInt(4)) {
        case 0:
          await step(
            'sign-out',
            () => store.removeMany(
              _tokens,
              keys: {'currentToken', 'userInfo'},
              managerId: manager,
            ),
          );
          await read();
        case 1:
          await step(
            'sign-in',
            () => store.setMany(
              _tokens,
              values: {'currentToken': '{"where":"new"}', 'userInfo': 'new'},
              managerId: manager,
            ),
          );
          await read();
      }
      await step('keys', () => store.getAllKeys(_tokens, managerId: manager));
    }
  }

  final all = await SharedPreferencesAsync().getAll();
  final left = sharesFile ? all.keys : (await legacy.getAll()).keys;
  return (
    seen: seen,
    missed: [
      for (final manager in _managers)
        if ((device.legacy[_list(manager)], all[_list(manager)]) case (
          final List<String> once,
          final List<Object?> listed,
        ))
          for (final key in once)
            if (!listed.contains(key) &&
                left.contains('flutter.${_name(manager, key)}'))
              _name(manager, key),
    ],
  );
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  tearDown(() => debugDefaultTargetPlatformOverride = null);

  for (final (name, damagesOwnList, damagesForeignList) in [
    ('lists that can be read', false, false),
    ("a manager's own list that can't be read", true, false),
    ("a list of another manager that can't be read", false, true),
  ]) {
    test(
      'the clean-up changes nothing that the app reads, with $name',
      () async {
        final different = <String>[];
        final missed = <String>[];
        for (var seed = 0; seed < _seeds; seed++) {
          final device = _Device(
            Random(seed),
            damagesOwnList: damagesOwnList,
            damagesForeignList: damagesForeignList,
          );
          final before = await _use(device, seed, isCleanedUp: true);
          final now = await _use(device, seed, isCleanedUp: false);
          final at = '$seed (${device.kind.name})';
          for (final (i, step) in before.seen.indexed) {
            if (now.seen[i] != step) {
              different.add('seed $at: ${now.seen[i]}, should be $step');
              break;
            }
          }
          if (now.missed.isNotEmpty) {
            missed.add('seed $at: ${now.missed}');
          }
        }

        expect(different, isEmpty);
        expect(missed, isEmpty);
      },
    );
  }
}
