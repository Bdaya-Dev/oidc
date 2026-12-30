// The web paths are covered by the browser suite; these tests use storage in
// memory, which the web branches never read.
@TestOn('vm')
library;

import 'dart:async';
import 'dart:collection';
import 'dart:math';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:oidc_core/oidc_core.dart';
import 'package:oidc_default_store/oidc_default_store.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:shared_preferences_platform_interface/in_memory_shared_preferences_async.dart';
import 'package:shared_preferences_platform_interface/shared_preferences_async_platform_interface.dart';
import 'package:shared_preferences_platform_interface/shared_preferences_platform_interface.dart';
import 'package:shared_preferences_platform_interface/types.dart';

import 'support/map_secure_storage.dart';
import 'support/memory_token_file.dart';

const _tokens = OidcStoreNamespace.secureTokens;
const _keys = {'currentToken', 'userInfo'};

/// The key of a client registration. It is written once and outlives a session.
const _registration = 'client_registration.https://op.example.com';
const _index = 'oidc.keys.secureTokens';
const _migrationDone = 'oidc.__oidc_async_migration_done';

/// What one device keeps on disk: secure storage, `SharedPreferencesAsync` and
/// the legacy `SharedPreferences`. [start] opens it with a new store, as an app
/// launch does.
class _Device {
  /// [secure] is what the app's own storage holds. Without [ownStorage] that is
  /// what 0.x or 2.x left there, and [secure3] is what 3.0 stored. The key list
  /// has all [_keys], and what [secureKeys] and [plaintextKeys] add. Before the
  /// copy, not [migrated], only the legacy store has it, unless there is
  /// [plaintext]. [morePrefs] is also in `SharedPreferencesAsync`.
  _Device({
    this.insecure = false,
    this.ownStorage = true,
    this.isDesktop = false,
    this.migrated = true,
    String? secure,
    String? secure3,
    String? plaintext,
    String? legacy,
    bool signedOut = false,
    Set<String> secureKeys = _keys,
    Set<String> plaintextKeys = _keys,
    Map<String, Object> morePrefs = const {},
  }) {
    if (secure != null) {
      this.secure.addAll({for (final k in secureKeys) _name(k): secure});
    }
    if (secure3 != null) {
      file.values.addAll({
        for (final k in _keys) _name(k): secure3,
        'imported: ${_name('')}': '',
      });
    }
    final listed = {..._keys, ...secureKeys, ...plaintextKeys}.toList();
    // A sign-out leaves an empty list.
    final inLegacy = {
      if (legacy != null)
        for (final k in plaintextKeys) 'flutter.${_name(k)}': legacy,
      if (signedOut && !migrated)
        'flutter.$_index': <String>[]
      else if (legacy != null || (secure != null && !migrated))
        'flutter.$_index': listed,
    };
    // One for each value, and the marker.
    copyChanges = inLegacy.length + 1;
    prefs = _Prefs(this, {
      if (signedOut
          ? migrated
          : (plaintext ?? secure3 ?? (migrated ? secure : null)) != null)
        _index: signedOut ? <String>[] : listed,
      if (plaintext != null)
        for (final k in plaintextKeys) _name(k): plaintext,
      if (migrated) _migrationDone: true,
      ...morePrefs,
      if (isDesktop) ...inLegacy,
    });
    this.legacy = _Legacy(this, isDesktop ? {} : inLegacy);
  }

  static String _name(String key) => 'oidc.secureTokens.$key';

  final bool insecure;
  final bool ownStorage;

  /// Windows or Linux: both preferences are one file.
  final bool isDesktop;

  /// How many changes a whole copy from the legacy store makes.
  late final int copyChanges;

  /// Whether the copy from the legacy store was finished before.
  final bool migrated;
  final secure = <String, String>{};
  late final file = MemoryTokenFile(pluginValues: secure)
    ..onChange = (change) {
      this.change();
      change();
    };
  late final _Prefs prefs;
  late final _Legacy legacy;

  /// How many changes the stores were asked for, and which of them fail. A
  /// change that fails leaves the data as it was.
  int changes = 0;
  bool Function(int change) fails = _never;
  static bool _never(int _) => false;

  /// Which change of the copy from the legacy store fails in each run.
  int? failsInCopy;
  int? _copyChanges;

  /// Runs before a read of a value in `SharedPreferencesAsync`, by its name, and
  /// of the whole legacy store, as `legacy`.
  void Function(String name)? onRead;

  bool nextChangeFails() {
    final n = _copyChanges;
    if (n != null) {
      _copyChanges = n + 1;
    }
    return fails(changes++) || (n != null && n == failsInCopy);
  }

  /// Ends every trouble.
  void repair() {
    fails = _never;
    failsInCopy = null;
    onRead = null;
    file
      ..beforeCall = null
      ..trouble = null
      ..pluginTrouble = null;
  }

  /// Whether reads of the legacy store fail, or of the marker that its values
  /// are copied.
  bool legacyIsUnreadable = false;
  bool markerIsUnreadable = false;

  /// How many steps `SharedPreferencesAsync` takes to store a string.
  int stringSteps = 0;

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
              : OidcDefaultStore(
                  secureStorageInstance: ownStorage
                      ? MapSecureStorage(_AppValues(this))
                      : null,
                )
          ..testHostSharesPrefsFile = isDesktop
          ..testTokenFile = file;
    // Off the web, init() changes something only for that copy.
    _copyChanges = 0;
    await store.init();
    _copyChanges = null;
    return store;
  }

  /// Where the store keeps the tokens.
  Map<String, String> get stored => ownStorage ? secure : file.tokens;

  /// Every token value left anywhere on the device that should be gone.
  Future<Set<String>> leftovers() async => {
    ...secure.values,
    ...file.tokens.values,
    ...await plaintext(),
  };

  /// Every token value left outside secure storage.
  Future<Set<String>> plaintext() async => {
    for (final MapEntry(:key, :value) in <MapEntry<String, Object>>[
      ...(await prefs.all()).entries,
      ...(await legacy.getAll()).entries,
    ])
      if (key.contains('.secureTokens.')) '$value',
  };
}

/// The values in the app's own storage.
class _AppValues extends MapBase<String, String> {
  _AppValues(this.device);

  final _Device device;

  @override
  String? operator [](Object? key) => device.secure[key];

  @override
  void operator []=(String key, String value) {
    device.change();
    device.secure[key] = value;
  }

  @override
  String? remove(Object? key) {
    device.change();
    return device.secure.remove(key);
  }

  @override
  void clear() => throw UnimplementedError();

  @override
  Iterable<String> get keys => device.secure.keys;
}

base class _Prefs extends InMemorySharedPreferencesAsync {
  _Prefs(this.device, super.data) : super.withData();

  final _Device device;

  Future<Map<String, Object>> all() => getPreferences(
    const GetPreferencesParameters(filter: PreferencesFilters()),
    const SharedPreferencesOptions(),
  );

  @override
  Future<String?> getString(
    String key,
    SharedPreferencesOptions options,
  ) async {
    device.onRead?.call(key);
    return super.getString(key, options);
  }

  @override
  Future<List<String>?> getStringList(
    String key,
    SharedPreferencesOptions options,
  ) async {
    device.onRead?.call(key);
    return super.getStringList(key, options);
  }

  @override
  Future<bool?> getBool(String key, SharedPreferencesOptions options) async {
    device.onRead?.call(key);
    if (device.markerIsUnreadable) {
      throw PlatformException(code: 'io', message: 'store unavailable');
    }
    return super.getBool(key, options);
  }

  @override
  Future<bool> setString(
    String key,
    String value,
    SharedPreferencesOptions options,
  ) async {
    device.change();
    for (var i = 0; i < device.stringSteps; i++) {
      await null;
    }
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

  @override
  Future<Map<String, Object>> getAllWithParameters(
    GetAllParameters parameters,
  ) async {
    device.onRead?.call('legacy');
    if (device.legacyIsUnreadable) {
      throw PlatformException(code: 'io', message: 'store unavailable');
    }
    return device.isDesktop
        ? ((await device.prefs.all())
            ..removeWhere((key, _) => !key.startsWith('flutter.')))
        : super.getAllWithParameters(parameters);
  }

  // Android reports a failed commit as `false`; nothing is thrown.
  @override
  Future<bool> remove(String key) async =>
      !device.nextChangeFails() && await super.remove(key);
}

/// What `OidcUserManager.forgetUser()` does with the store. It also removes the
/// keys of a session that the list doesn't have.
Future<void> _signOut(OidcDefaultStore store) async => store.removeMany(
  _tokens,
  keys: {...await store.getAllKeys(_tokens), ..._keys},
);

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
/// that change on; otherwise only that one change fails. The change number
/// [alsoAt] fails every time. [mayChangeNothing] is for an action that can fail
/// before its first change.
Future<void> _troubleAtEveryChange(
  _Device Function() newDevice, {
  required bool stop,
  required Future<void> Function(OidcDefaultStore store) action,
  required Future<void> Function(_Device device, {required bool failed}) then,
  bool mayChangeNothing = false,
  int? alsoAt,
}) async {
  for (var n = 0; ; n++) {
    final device = newDevice()
      ..fails = (change) =>
          change == alsoAt || (stop ? change >= n : change == n);
    var failed = false;
    try {
      await action(await device.start());
    } on TestFailure {
      rethrow;
    } on Object catch (_) {
      failed = true;
    }
    final happened = device.changes > n;
    device.fails = _Device._never;
    printOnFailure('trouble at change $n, action failed: $failed');
    await then(device, failed: failed);
    if (!happened) {
      expect(
        n,
        mayChangeNothing ? anything : greaterThan(0),
        reason: 'the action changed nothing',
      );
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

    // What has to stay is not used either once the keys are listed again.
    await device.prefs.setStringList(_index, [
      ..._keys,
    ], const SharedPreferencesOptions());
    expect(await _session(await device.start()), isEmpty);
  }

  // The date decides between two copies, so every key holds a token here.
  const older = '{"expiresInReferenceDate":"2026-01-01T00:00:00.000Z"}';
  const newer = '{"expiresInReferenceDate":"2026-02-01T00:00:00.000Z"}';

  /// What the default constructor finds with copies in several places.
  final copies = <String, _Device Function()>{
    for (final isDesktop in [false, true]) ...{
      for (final secureIsNewer in [true, false])
        for (final migrated in [true, false])
          'two stored copies, the newer one in '
              '${secureIsNewer ? 'secure storage' : 'plaintext'}'
              '${migrated ? '' : ', the plaintext only in the legacy store'}'
              '${isDesktop ? ', on Windows and Linux' : ''}': () => _Device(
            ownStorage: false,
            isDesktop: isDesktop,
            secure: secureIsNewer ? newer : older,
            plaintext: !migrated
                ? null
                : secureIsNewer
                ? older
                : newer,
            legacy: secureIsNewer ? older : newer,
            migrated: migrated,
          ),
      "the store's own storage, with older copies everywhere"
          '${isDesktop ? ', on Windows and Linux' : ''}': () => _Device(
        ownStorage: false,
        isDesktop: isDesktop,
        secure3: newer,
        secure: older,
        plaintext: older,
        legacy: older,
      ),
    },
    'two stored copies, only the one in secure storage with a token': () =>
        _Device(
          ownStorage: false,
          secure: newer,
          plaintext: older,
          legacy: older,
          plaintextKeys: _keys.difference({'currentToken'}),
        ),
  };

  final devices = <String, _Device Function()>{
    'secure storage, with an older plaintext copy': () =>
        _Device(secure: newer, plaintext: older, legacy: older),
    'secure storage, with an older legacy copy that is not migrated yet': () =>
        _Device(secure: newer, legacy: older, migrated: false),
    'insecure(), with an older legacy copy': () => _Device(
      insecure: true,
      plaintext: newer,
      legacy: older,
      migrated: false,
    ),
    ...copies,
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
                expect(session, failed ? isNot(contains(older)) : isEmpty);
                if (stop && session.isEmpty) {
                  // Nobody is signed in, so no sign-out would come back to it.
                  expect(await device.leftovers(), isEmpty);
                }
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
              expect(session, isNot(contains(older)));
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

  const token = 'oidc.secureTokens.currentToken';
  Never unreachable() =>
      throw PlatformException(code: 'io', message: 'store unavailable');

  /// What can be wrong in the whole run of a removal. Each returns whether a
  /// sign-out has to throw then and leave the newer session, or `null` on a
  /// device where that can't happen.
  final troubles = <String, bool? Function(_Device device)>{
    for (final trouble in [MemoryTokenFile.locked, MemoryTokenFile.damaged])
      "the store's own storage is ${trouble.problem}": (device) {
        device.file.trouble = trouble;
        return true;
      },
    "the plugin's values are locked": (device) {
      device.file.pluginTrouble = MemoryTokenFile.locked;
      return false;
    },
    "the first read of the plugin's values fails": (device) {
      var calls = 0;
      // The store's own storage is read before.
      device.file.beforeCall = () => device.file.pluginTrouble = ++calls == 2
          ? MemoryTokenFile.locked
          : null;
      return false;
    },
    'shared_preferences cannot be reached': (device) {
      device.onRead = (_) => unreachable();
      return true;
    },
    'the legacy store cannot be reached': (device) {
      device.onRead = (name) => name == 'legacy' ? unreachable() : null;
      return device.migrated ? (device.isDesktop ? null : true) : false;
    },
    'the plaintext token cannot be reached': (device) {
      device.onRead = (name) => name == token ? unreachable() : null;
      return device.migrated && device.file.values.isEmpty;
    },
    for (final isOnce in [true, false])
      '${isOnce ? 'the first read of ' : ''}the plaintext token '
          '${isOnce ? 'fails' : 'cannot be read'}': (device) {
        device.onRead = (name) {
          if (name == token) {
            if (isOnce) device.onRead = null;
            throw TypeError();
          }
        };
        return false;
      },
  };

  /// Runs [action] on every device in [copies], or only on the [migrated] ones,
  /// with a trouble that [begin] starts and trouble at every change on top.
  /// [then] gets the session that the start after the trouble finds.
  Future<void> duringTrouble(
    bool? Function(_Device device) begin, {
    required Future<void> Function(OidcDefaultStore store) action,
    required void Function(
      Map<String, String> session, {
      required bool failed,
      required bool stop,
      required bool keeps,
    })
    then,
    bool migrated = false,
    bool staysUntilRemoval = false,
  }) async {
    for (final MapEntry(key: name, value: newDevice) in copies.entries) {
      if ((migrated && !newDevice().migrated) || begin(newDevice()) == null) {
        continue;
      }
      for (final stop in [true, false]) {
        printOnFailure('$name, stop: $stop');
        late bool keeps;
        await _troubleAtEveryChange(
          () {
            final device = newDevice();
            keeps = begin(device)!;
            return device;
          },
          stop: stop,
          mayChangeNothing: true,
          action: action,
          then: (device, {required failed}) async {
            Future<Map<String, String>> read() async =>
                (await device.start()).getMany(_tokens, keys: _keys);
            try {
              expect((await read()).values, isNot(contains(older)));
            } on OidcException catch (_) {
              // The trouble lasts.
            } on PlatformException catch (_) {}

            device.repair();
            var session = const <String, String>{};
            try {
              session = await read();
            } on OidcException {
              if (!staysUntilRemoval || !failed) {
                rethrow;
              }
            }
            expect(session.values, isNot(contains(older)));
            then(session, failed: failed, stop: stop, keeps: keeps);
            await expectSignOutLeavesNothing(device);
          },
        );
      }
    }
  }

  const whole = {'currentToken': newer, 'userInfo': newer};

  const notText = 'the plaintext token is not a text';
  for (final MapEntry(key: trouble, value: begin) in {
    ...troubles,
    notText: (_Device device) {
      unawaited(
        device.prefs.setInt(token, 7, const SharedPreferencesOptions()),
      );
      return false;
    },
    for (var n = 0; n < 4; n++)
      'change $n of the copy from the legacy store fails': (_Device device) {
        device.failsInCopy = n;
        return device.migrated ? null : false;
      },
  }.entries) {
    test('a sign-out while $trouble leaves the newer session or none, also if '
        'it stops halfway, and the next one finishes it', () async {
      await duringTrouble(
        begin,
        staysUntilRemoval: trouble == notText,
        action: _signOut,
        then: (session, {required failed, required stop, required keeps}) {
          if (keeps) {
            expect(failed, isTrue);
            expect(session, whole);
          } else if (!failed) {
            expect(session, isEmpty);
          } else if (stop) {
            expect(session, anyOf(whole, isEmpty));
          }
        },
      );
    });

    if (troubles.containsKey(trouble)) {
      test('removing another key while $trouble keeps the session', () async {
        await duringTrouble(
          begin,
          // Where the key list is in place.
          migrated: true,
          action: (store) => store.remove(_tokens, key: 'nonce'),
          then: (session, {required failed, required stop, required keeps}) =>
              expect(session, whole),
        );
      });
    }
  }

  test('a sign-out in which any one read fails leaves no token once the older '
      'copies are gone', () async {
    for (var n = 0, reads = 0; reads >= n; n++) {
      final device =
          copies["the store's own storage, with older copies everywhere"]!();
      final store = await device.start();
      reads = 0;
      device.onRead = (_) => reads++ == n ? unreachable() : null;
      try {
        await _signOut(store);
      } on Object catch (_) {}

      device.repair();
      if ((await device.plaintext()).isEmpty) {
        expect(device.file.tokens, isEmpty, reason: 'read $n');
      }
      await expectSignOutLeavesNothing(device);
    }
  });

  for (final (name, newDevice) in [
    ("the store's own storage", () => _Device(ownStorage: false)),
    ("the app's storage", _Device.new),
    ('insecure()', () => _Device(insecure: true)),
  ]) {
    for (final stop in [true, false]) {
      test('a first sign-in that ${stop ? 'is cut off' : 'fails once'} stores '
          'no token that sign-out misses, $name', () async {
        await _troubleAtEveryChange(
          newDevice,
          stop: stop,
          action: (store) =>
              store.setMany(_tokens, values: {for (final k in _keys) k: 'new'}),
          then: (device, {required failed}) async {
            final store = await device.start();
            if ((await device.leftovers()).isNotEmpty) {
              expect(await store.getAllKeys(_tokens), _keys);
            }
            if (!failed) {
              expect(await _session(store), {'new'});
            }
            await expectSignOutLeavesNothing(device);
          },
        );
      });
    }
  }

  final upgrades = <String, _Device Function()>{
    ...copies,
    'plaintext from 2.x': () => _Device(plaintext: 'old'),
    'plaintext in the legacy store': () =>
        _Device(legacy: 'old', migrated: false),
    'plaintext in the legacy store, insecure()': () =>
        _Device(insecure: true, legacy: 'old', migrated: false),
    'plaintext from 2.x, with an older token from 0.x': () =>
        _Device(ownStorage: false, plaintext: 'old', secure: 'from 0.x'),
    'plaintext in the legacy store, with an older token from 0.x': () =>
        _Device(
          ownStorage: false,
          legacy: 'old',
          secure: 'from 0.x',
          migrated: false,
        ),
    "tokens from an app's own storage in 2.x": () =>
        _Device(ownStorage: false, secure: 'old'),
  };

  for (final MapEntry(key: name, value: newDevice) in upgrades.entries) {
    final kept = copies.containsKey(name) ? newer : 'old';
    group('moving $name', () {
      for (final stop in [true, false]) {
        test('${stop ? 'cut off' : 'failing once'} at any point keeps the '
            'session, the next read finishes it, and sign-out still reaches '
            'it', () async {
          await _troubleAtEveryChange(
            newDevice,
            stop: stop,
            action: _session,
            then: (device, {required failed}) async {
              final store = await device.start();
              expect(await store.getMany(_tokens, keys: _keys), {
                for (final k in _keys) k: kept,
              });
              if (!device.insecure) {
                expect(await device.plaintext(), isEmpty);
                expect(device.stored.values, [kept, kept]);
              }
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
              signedOut ? isEmpty : {kept},
            );
          },
        );
        expect(signedOut, isTrue);
      });
    });
  }

  for (final (secureIsNewer, stop, migrated) in [
    for (final secureIsNewer in [true, false])
      for (final stop in [true, false])
        for (final migrated in [true, false]) (secureIsNewer, stop, migrated),
  ]) {
    test('the newer of two copies, in '
        '${secureIsNewer ? 'secure storage' : 'plaintext'}, never gets the '
        "other one's user info, and its client registration is not lost, even "
        'if the move${migrated ? '' : ' from the legacy store'} '
        '${stop ? 'is cut off' : 'fails once'}', () async {
      const tokenOnly = {'currentToken'};
      const tokenLast = {'userInfo', _registration, 'currentToken'};
      const kept = {'currentToken': newer, _registration: older};
      await _troubleAtEveryChange(
        () => _Device(
          ownStorage: false,
          secure: secureIsNewer ? newer : older,
          secureKeys: secureIsNewer ? tokenOnly : tokenLast,
          plaintext: !migrated
              ? null
              : secureIsNewer
              ? older
              : newer,
          legacy: secureIsNewer ? older : newer,
          plaintextKeys: secureIsNewer ? tokenLast : tokenOnly,
          migrated: migrated,
        ),
        stop: stop,
        action: (store) async {
          final read = {
            for (final key in tokenLast)
              key: ?await store.get(_tokens, key: key),
          };
          // Values can be missing if the copy from the legacy store failed.
          expect(migrated ? read : {...kept, ...read}, kept);
        },
        then: (device, {required failed}) async {
          final store = await device.start();
          expect(await store.getMany(_tokens, keys: tokenLast), kept);
          expect(device.stored.values, unorderedEquals(kept.values));
          expect(await device.plaintext(), isEmpty);
          await expectSignOutLeavesNothing(device);
        },
      );
    });
  }

  for (final stop in [true, false]) {
    test('taking two managers over and signing one out keeps the sessions '
        'apart, even if it ${stop ? 'is cut off' : 'fails once'}', () async {
      const managers = ['a', 'b'];
      Future<Set<String>> session(OidcDefaultStore store, String id) async =>
          (await store.getMany(
            _tokens,
            keys: _keys,
            managerId: id,
          )).values.toSet();
      Future<void> signOut(OidcDefaultStore store, String id) =>
          store.removeMany(_tokens, keys: _keys, managerId: id);

      await _troubleAtEveryChange(
        () =>
            _Device(
                ownStorage: false,
                morePrefs: {
                  for (final id in managers)
                    'oidc.$id.keys.secureTokens': [..._keys],
                },
              )
              ..secure.addAll({
                for (final id in managers)
                  for (final key in _keys) 'oidc.$id.secureTokens.$key': id,
              }),
        stop: stop,
        action: (store) async {
          for (final id in managers) {
            expect(await session(store, id), {id});
          }
          await signOut(store, 'a');
        },
        then: (device, {required failed}) async {
          final store = await device.start();
          expect(
            await session(store, 'a'),
            failed ? anyOf(isEmpty, {'a'}) : isEmpty,
          );
          expect(await session(store, 'b'), {'b'});

          await signOut(store, 'a');
          expect(await session(await device.start(), 'a'), isEmpty);
          expect(await session(await device.start(), 'b'), {'b'});
          expect(await device.leftovers(), {'b'});
          await signOut(await device.start(), 'b');
          expect(await device.leftovers(), isEmpty);
        },
      );
    });
  }

  for (final (secureIsNewer, stop, migrated, alsoAt) in [
    for (final secureIsNewer in [true, false])
      for (final stop in [true, false]) ...[
        (secureIsNewer, stop, true, null),
        for (final alsoAt in [null, 0, 1, 2, 3])
          (secureIsNewer, stop, false, alsoAt),
      ],
  ]) {
    test(
      'a removal before the first read that '
      '${stop ? 'is cut off' : 'fails once'} never brings the older of two '
      'copies back, with the newer one in '
      '${secureIsNewer ? 'secure storage' : 'plaintext'}'
      '${migrated ? '' : ', before the copy from the legacy store'}'
      '${alsoAt == null ? '' : ', whose change $alsoAt has failed'}',
      () async {
        await _troubleAtEveryChange(
          () => _Device(
            ownStorage: false,
            secure: secureIsNewer ? newer : older,
            plaintext: !migrated
                ? null
                : secureIsNewer
                ? older
                : newer,
            legacy: secureIsNewer ? older : newer,
            migrated: migrated,
          ),
          alsoAt: alsoAt,
          stop: stop,
          action: _signOut,
          then: (device, {required failed}) async {
            final session = await _session(await device.start());
            expect(session, failed ? isNot(contains(older)) : isEmpty);
            await expectSignOutLeavesNothing(device);
          },
        );
      },
    );
  }

  for (final stop in [true, false]) {
    final trouble = stop ? 'is cut off' : 'fails';

    for (final secureIsNewer in [true, false]) {
      final place = secureIsNewer ? 'secure storage' : 'the legacy store';
      const tokenOnly = {'currentToken'};
      _Device newDevice() => _Device(
        ownStorage: false,
        secure: secureIsNewer ? newer : older,
        secureKeys: tokenOnly,
        legacy: secureIsNewer ? older : newer,
        plaintextKeys: tokenOnly,
        migrated: false,
      );
      Future<void> signIn(OidcDefaultStore store) =>
          store.set(_tokens, key: 'currentToken', value: 'newest');
      Future<void> expectNewSession(
        _Device device, {
        required bool failed,
      }) async {
        final session = await _session(await device.start());
        expect(session, failed ? anyOf({newer}, {'newest'}) : {'newest'});
        await expectSignOutLeavesNothing(device);
      }

      // The key list, the token and the marker.
      for (var copy = 0; copy < 3; copy++) {
        test('a sign-in that $trouble after change $copy of the copy from the '
            'legacy store has failed never brings an older session back, with '
            'the newer one in $place', () async {
          await _troubleAtEveryChange(
            newDevice,
            alsoAt: copy,
            stop: stop,
            action: signIn,
            then: expectNewSession,
          );
        });
      }

      test('a sign-in that $trouble while the legacy store cannot be read '
          'never brings an older session back, with the newer one in '
          '$place', () async {
        await _troubleAtEveryChange(
          () => newDevice()..legacyIsUnreadable = true,
          stop: stop,
          action: signIn,
          then: (device, {required failed}) {
            device.legacyIsUnreadable = false;
            return expectNewSession(device, failed: failed);
          },
        );
      });
    }

    for (var copy = 0; copy < 3; copy++) {
      test('a sign-in that $trouble after change $copy of the copy from the '
          'legacy store has failed does not bring back tokens that no key list '
          'names', () async {
        await _troubleAtEveryChange(
          () => _Device(
            ownStorage: false,
            secure: 'gone',
            legacy: 'gone',
            migrated: false,
            signedOut: true,
          ),
          alsoAt: copy,
          stop: stop,
          action: (store) =>
              store.setMany(_tokens, values: {for (final k in _keys) k: 'new'}),
          then: (device, {required failed}) async {
            final session = await _session(await device.start());
            expect(session, isNot(contains('gone')));
            if (!failed) {
              expect(session, {'new'});
            }
            await expectSignOutLeavesNothing(device);
          },
        );
      });
    }
  }

  test('a start that cannot read the legacy store, after a copy from there '
      'that was cut off before the token, throws at each read until the copy '
      'has worked, in the same run or at the next start', () async {
    for (final (both, sameRun) in [
      for (final both in [true, false])
        for (final sameRun in [true, false]) (both, sameRun),
    ]) {
      const registrationFirst = {_registration, 'currentToken'};
      final device = _Device(
        ownStorage: false,
        secure: newer,
        secureKeys: both ? registrationFirst : {'currentToken'},
        legacy: older,
        plaintextKeys: registrationFirst,
        migrated: false,
      )..fails = (change) => change >= 2;
      await device.start();
      expect((await device.prefs.all()).values, contains(older));

      device
        ..fails = _Device._never
        ..legacyIsUnreadable = true;
      final store = await device.start();
      for (var read = 0; read < 2; read++) {
        await expectLater(
          store.getMany(_tokens, keys: registrationFirst),
          throwsA(isA<OidcException>()),
        );
      }

      device.legacyIsUnreadable = false;
      expect(
        await (sameRun ? store : await device.start()).getMany(
          _tokens,
          keys: registrationFirst,
        ),
        {_registration: both ? newer : older, 'currentToken': newer},
      );
      expect(await device.plaintext(), isEmpty);
      await expectSignOutLeavesNothing(device);
    }
  });

  /// Devices whose legacy store has the key list of a session with [keys], and
  /// where the copy from there has yet to run.
  final beforeCopy = <String, _Device Function(Set<String> keys)>{
    for (final isDesktop in [false, true])
      "the store's own storage"
          '${isDesktop ? ', on Windows and Linux' : ''}': (keys) => _Device(
        ownStorage: false,
        isDesktop: isDesktop,
        legacy: 'old',
        plaintextKeys: keys,
        migrated: false,
      ),
    "the store's own storage, with the tokens in the plugin": (keys) => _Device(
      ownStorage: false,
      secure: 'old',
      secureKeys: keys,
      migrated: false,
    ),
    for (final insecure in [false, true])
      insecure ? 'insecure()' : "the app's storage": (keys) => _Device(
        insecure: insecure,
        legacy: 'old',
        plaintextKeys: keys,
        migrated: false,
      ),
  };

  for (final (MapEntry(key: name, value: newDevice), nextCall) in [
    for (final device in beforeCopy.entries)
      for (final nextCall in [
        'read',
        'write',
        'removal',
        'look at the key list',
      ])
        (device, nextCall),
  ]) {
    test('a copy from the legacy store that fails once loses nothing, with a '
        '$nextCall as the next call, $name', () async {
      const keys = {..._keys, _registration};
      final kept = {for (final k in keys) k: 'old'};
      // Reading the store, then the key list, the values and the marker.
      for (var at = -1; at < newDevice(keys).copyChanges; at++) {
        final device = newDevice(keys)
          ..legacyIsUnreadable = at < 0
          ..fails = (change) => change == at;
        final store = await device.start();
        device.legacyIsUnreadable = false;
        if (nextCall == 'write') {
          await store.set(_tokens, key: 'nonce', value: 'n');
        } else if (nextCall == 'removal') {
          await store.remove(_tokens, key: 'nonce');
        } else if (nextCall == 'look at the key list') {
          expect(await store.getAllKeys(_tokens), keys);
        }
        final reason = 'trouble at change $at';
        expect(await store.getMany(_tokens, keys: keys), kept, reason: reason);
        expect(
          await (await device.start()).getMany(_tokens, keys: keys),
          kept,
          reason: reason,
        );
      }
    });
  }

  for (final MapEntry(key: name, value: newDevice) in beforeCopy.entries) {
    final isDefault = name.startsWith("the store's own storage");

    for (final stop in [true, false]) {
      final trouble = stop ? 'is cut off' : 'fails once';

      test('while the copy from the legacy store keeps failing, a sign-in that '
          'is begun, given up or $trouble does not cost the session, '
          '$name', () async {
        const keys = {..._keys, _registration};
        for (final givenUp in [false, true]) {
          for (final sameRun in [false, if (!isDefault) true]) {
            late OidcDefaultStore store;
            await _troubleAtEveryChange(
              () => newDevice(keys)..legacyIsUnreadable = true,
              stop: stop,
              action: (opened) async {
                store = opened;
                if (isDefault) {
                  // The manager registers a client if it finds none.
                  await store.set(_tokens, key: _registration, value: 'new');
                }
                await store.set(_tokens, key: 'nonce', value: 'n');
                if (givenUp) {
                  // It throws, because the older copy can't be looked at.
                  await store
                      .remove(_tokens, key: 'nonce')
                      .then((_) {}, onError: (_) {});
                }
              },
              then: (device, {required failed}) async {
                device.legacyIsUnreadable = false;
                if (isDefault) {
                  // After such a write, the import waits for the next start.
                  await expectLater(
                    store.getMany(_tokens, keys: keys),
                    throwsA(isA<OidcException>()),
                  );
                }
                final next = sameRun ? store : await device.start();
                expect(await next.getMany(_tokens, keys: keys), {
                  for (final k in keys) k: 'old',
                });
                // The app can stop before the nonce is listed. The manager's
                // sign-out removes it by its name.
                await next.remove(_tokens, key: 'nonce');
                await expectSignOutLeavesNothing(device);
              },
            );
          }
        }
      });

      test(
        'what a removal that $trouble takes off the key list while the copy '
        'from the legacy store keeps failing is not listed again, $name',
        () async {
          const removed = [_registration, 'other'];
          await _troubleAtEveryChange(
            () => newDevice({..._keys, ...removed})..markerIsUnreadable = true,
            stop: stop,
            action: (store) async {
              for (final key in removed) {
                await store.remove(_tokens, key: key);
              }
            },
            then: (device, {required failed}) async {
              device.markerIsUnreadable = false;
              final store = await device.start();
              expect(await _session(store), {'old'});
              final listed = await store.getAllKeys(_tokens);
              expect(listed, containsAll(_keys));
              if (!failed) {
                expect(listed, _keys);
              }
              // Nor by the copy of a later start.
              expect(await (await device.start()).getAllKeys(_tokens), listed);
              expect(
                (await device.prefs.all()).keys,
                isNot(contains('$_index.removed')),
              );
              await expectSignOutLeavesNothing(device);
            },
          );
        },
      );
    }

    test('a key list that was there before the copy from the legacy store '
        'failed replaces the older one, $name', () async {
      final device = newDevice(_keys)..legacyIsUnreadable = true;
      await device.prefs.setStringList(
        _index,
        [],
        const SharedPreferencesOptions(),
      );
      final store = await device.start();
      await store.set(_tokens, key: 'nonce', value: 'n');
      device.legacyIsUnreadable = false;
      for (final opened in [store, await device.start()]) {
        expect(await _session(opened), isEmpty);
        expect(await opened.getAllKeys(_tokens), {'nonce'});
      }
    });

    test('a session that is stored while the copy from the legacy store keeps '
        'failing gets nothing from the older one'
        '${isDefault ? '' : ', but the client registration stays'}, '
        '$name', () async {
      final device = newDevice({..._keys, _registration})
        ..legacyIsUnreadable = true;
      final store = await device.start();
      await store.set(_tokens, key: 'currentToken', value: 'new');
      device.legacyIsUnreadable = false;
      for (final opened in [store, await device.start()]) {
        expect(await opened.getMany(_tokens, keys: {..._keys, _registration}), {
          'currentToken': 'new',
          if (!isDefault) _registration: 'old',
        });
      }
      await expectSignOutLeavesNothing(device);
    });
  }

  test('a client registration that the copy from the legacy store has not '
      'brought over yet is taken over with the session', () async {
    const keys = {..._keys, _registration};
    final device = beforeCopy["the store's own storage"]!(keys)
      // The key list and both session values make it across.
      ..failsInCopy = 3;
    final store = await device.start();
    // Only the preferences keep failing.
    device
      ..file.onChange = null
      ..fails = (_) => true;
    // A token without its registration would make the manager register a new
    // client, so the session waits.
    await expectLater(
      store.getMany(_tokens, keys: keys),
      throwsA(isA<OidcException>()),
    );

    device.repair();
    expect(await (await device.start()).getMany(_tokens, keys: keys), {
      for (final k in keys) k: 'old',
    });
  });

  test('a sign-in that is begun while the copy from the legacy store fails and '
      'the plugin hides its tokens does not cost the session', () async {
    for (final givenUp in [false, true]) {
      final device =
          beforeCopy["the store's own storage, with the tokens in the plugin"]!(
            _keys,
          )..legacyIsUnreadable = true;
      final hidden = {...device.secure};
      device.secure.clear();
      final store = await device.start();
      await store.set(_tokens, key: 'nonce', value: 'n');
      if (givenUp) {
        // It throws, because the older copy can't be looked at.
        await store.remove(_tokens, key: 'nonce').then((_) {}, onError: (_) {});
      }

      device.legacyIsUnreadable = false;
      await expectLater(
        _session(await device.start()),
        throwsA(isA<OidcException>()),
      );
      device.secure.addAll(hidden);
      expect(await _session(await device.start()), {'old'});
      await expectSignOutLeavesNothing(device);
    }
  });

  for (final namespace in OidcStoreNamespace.values.where(
    (namespace) => namespace != _tokens,
  )) {
    test(
      'a removed value of ${namespace.value} stays removed after a copy from '
      'the legacy store that first failed',
      () async {
        final device = _Device(migrated: false)..markerIsUnreadable = true;
        await device.legacy.setValue(
          'String',
          'flutter.oidc.${namespace.value}.k',
          'old',
        );
        final store = await device.start();
        await store.remove(namespace, key: 'k');
        device.markerIsUnreadable = false;
        for (final opened in [store, await device.start()]) {
          expect(await opened.get(namespace, key: 'k'), isNull);
        }
        expect(await device.leftovers(), isEmpty);
      },
    );

    test('a value of ${namespace.value} can be removed while the legacy store '
        'cannot be read', () async {
      final device = _Device(migrated: false)..legacyIsUnreadable = true;
      final store = await device.start();
      await store.set(namespace, key: 'k', value: 'new');
      await store.remove(namespace, key: 'k');
      expect(await store.get(namespace, key: 'k'), isNull);
      expect(await store.getAllKeys(namespace), isEmpty);
    });
  }

  test('a start that once cannot tell whether the copy from the legacy store '
      'is done still uses a token from an earlier version', () async {
    final device = _Device(ownStorage: false, secure: 'old')
      ..markerIsUnreadable = true;
    final store = await device.start();
    device.markerIsUnreadable = false;
    expect(await _session(store), {'old'});
  });

  test('overlapping calls keep their order while the copy from the legacy '
      'store is repeated', () async {
    final device = _Device(legacy: 'old', migrated: false)
      ..legacyIsUnreadable = true;
    final store = await device.start();
    device.legacyIsUnreadable = false;
    await Future.wait([
      store.removeMany(_tokens, keys: _keys),
      store.set(_tokens, key: 'currentToken', value: 'newer'),
    ]);
    for (final opened in [store, await device.start()]) {
      expect(await _session(opened), {'newer'});
      expect(await opened.getAllKeys(_tokens), {'currentToken'});
    }
  });

  test('a copy from the legacy store that is repeated during a write does not '
      'replace the new value', () async {
    // The copy begins at every point of the write.
    for (var steps = 0; steps < 60; steps++) {
      final device = _Device(insecure: true, legacy: 'old', migrated: false)
        ..legacyIsUnreadable = true
        ..stringSteps = 60;
      final store = await device.start();
      final write = store.setMany(
        _tokens,
        values: {for (final k in _keys) k: 'new'},
      );
      for (var i = 0; i < steps; i++) {
        await null;
      }
      device.legacyIsUnreadable = false;
      await Future.wait([write, store.get(_tokens, key: 'nonce')]);
      for (final opened in [store, await device.start()]) {
        expect(await _session(opened), {'new'}, reason: 'after $steps steps');
      }
    }
  });

  test('random copies, trouble and read orders: a read gives the session of '
      'one copy, or throws, and no client registration is lost', () async {
    const options = SharedPreferencesOptions();
    const keys = {..._keys, 'userAttributes', _registration};
    for (var seed = 0; seed < 500; seed++) {
      final random = Random(seed);

      // A copy always has the token. It can lack anything else.
      Map<String, String> copy(String name, int month) => {
        for (final key in keys)
          if (key == 'currentToken')
            key:
                '{"access_token":"$name",'
                '"expiresInReferenceDate":"2026-0$month-01T00:00:00.000Z"}'
          else if (random.nextInt(3) > 0)
            key: '$key of $name',
      };
      final secureMonth = 1 + random.nextInt(3);
      final plaintextMonth = 1 + random.nextInt(3);
      final inSecure = copy('secure', secureMonth);
      final inPlaintext = copy('plaintext', plaintextMonth);
      final has = random.nextInt(4);
      if (has == 1) inSecure.clear();
      if (has == 2) inPlaintext.clear();
      final listed = random.nextInt(4) > 0;
      final secureWins =
          inPlaintext.isEmpty ||
          (inSecure.isNotEmpty && secureMonth > plaintextMonth);
      final (wins, loses) = secureWins
          ? (inSecure, inPlaintext)
          : (inPlaintext, inSecure);
      final kept = {
        if (listed) ...{_registration: ?loses[_registration], ...wins},
      };

      final migrated = random.nextBool();
      final device = _Device(ownStorage: false, migrated: migrated);
      for (final MapEntry(:key, :value) in inSecure.entries) {
        device.secure[_Device._name(key)] = value;
      }
      // Platforms don't keep an order, and the copy of the legacy store follows
      // the one it gets.
      for (final MapEntry(:key, :value)
          in inPlaintext.entries.toList()..shuffle(random)) {
        final name = _Device._name(key);
        await device.legacy.setValue('String', 'flutter.$name', value);
        if (migrated) await device.prefs.setString(name, value, options);
      }
      final list = [if (listed) ...keys];
      await device.legacy.setValue('StringList', 'flutter.$_index', list);
      if (migrated) await device.prefs.setStringList(_index, list, options);

      // Up to two starts with trouble, then one without.
      for (var left = random.nextInt(3); left >= 0; left--) {
        final at = random.nextInt(16);
        final stop = random.nextBool();
        device
          ..changes = 0
          ..fails = left == 0
              ? _Device._never
              : stop
              ? (change) => change >= at
              : (change) => change == at;
        final order = [...keys]..shuffle(random);
        final how = random.nextInt(3);
        final reason =
            'seed $seed, $left starts left, trouble at $at, '
            'stop: $stop, order: $order, how: $how';
        try {
          final store = await device.start();
          Future<String?> read(String key) => store.get(_tokens, key: key);
          final session = switch (how) {
            0 => await store.getMany(_tokens, keys: {...order}),
            1 => {for (final key in order) key: ?await read(key)},
            _ => await () async {
              final values = await Future.wait(order.map(read));
              return {for (final (i, key) in order.indexed) key: ?values[i]};
            }(),
          };
          if ((await device.prefs.all()).containsKey(_migrationDone)) {
            expect(session, kept, reason: reason);
          } else {
            // The copy from the legacy store failed, so values can be missing.
            expect({...kept, ...session}, kept, reason: reason);
          }
        } on TestFailure {
          rethrow;
        } on Object catch (e) {
          if (left == 0) fail('$reason: $e');
        }
      }
      expect(
        device.stored.values,
        unorderedEquals(kept.values),
        reason: 'seed $seed',
      );
      expect(await device.plaintext(), isEmpty, reason: 'seed $seed');
      await expectSignOutLeavesNothing(device);
    }
  });

  final signedOut = <String, _Device Function({bool migrated})>{
    'a token from 0.x': ({migrated = true}) => _Device(
      ownStorage: false,
      secure: 'gone',
      migrated: migrated,
      signedOut: true,
    ),
    'plaintext': ({migrated = true}) => _Device(
      ownStorage: false,
      plaintext: 'gone',
      legacy: 'gone',
      migrated: migrated,
      signedOut: true,
    ),
    "plaintext next to the app's own storage": ({migrated = true}) => _Device(
      plaintext: 'gone',
      legacy: 'gone',
      migrated: migrated,
      signedOut: true,
    ),
    'plaintext with insecure()': ({migrated = true}) => _Device(
      insecure: true,
      plaintext: 'gone',
      legacy: 'gone',
      migrated: migrated,
      signedOut: true,
    ),
  };

  for (final (MapEntry(key: name, value: newDevice), stop) in [
    for (final device in signedOut.entries) ...[
      (device, true),
      (device, false),
    ],
  ]) {
    final trouble = stop ? 'is cut off' : 'fails once';

    // A read leaves what the plugin holds alone while nobody is signed in.
    if (name.startsWith('plaintext')) {
      test('$name that no key list names never comes back, even if the read '
          'that removes it $trouble', () async {
        await _troubleAtEveryChange(
          newDevice,
          stop: stop,
          action: _session,
          then: (device, {required failed}) async {
            expect(failed, isFalse);
            expect(await _session(await device.start()), isEmpty);
            expect(await device.leftovers(), isEmpty);
          },
        );
      });
    }

    test('a sign-in that $trouble does not bring back $name that no key list '
        'names', () async {
      await _troubleAtEveryChange(
        newDevice,
        stop: stop,
        action: (store) =>
            store.setMany(_tokens, values: {for (final k in _keys) k: 'new'}),
        then: (device, {required failed}) async {
          final session = await _session(await device.start());
          expect(session, isNot(contains('gone')));
          if (!failed) {
            expect(session, {'new'});
          }
          await expectSignOutLeavesNothing(device);
        },
      );
    });

    for (final unread in ['the legacy store', 'its marker', 'another value']) {
      test('a sign-in that $trouble while $unread cannot be read stores only '
          'its own session, over $name', () async {
        await _troubleAtEveryChange(
          () => newDevice(migrated: unread != 'the legacy store')
            ..legacyIsUnreadable = unread == 'the legacy store'
            ..markerIsUnreadable = unread == 'its marker',
          stop: stop,
          action: (store) async {
            if (unread == 'another value') {
              await SharedPreferencesAsync().setInt('oidc.state.s', 7);
              await store.get(OidcStoreNamespace.state, key: 's');
            }
            await store.setMany(
              _tokens,
              values: {for (final k in _keys) k: 'new'},
            );
          },
          then: (device, {required failed}) async {
            device
              ..legacyIsUnreadable = false
              ..markerIsUnreadable = false;
            final session = await _session(await device.start());
            expect(session, failed ? anyOf(isEmpty, {'new'}) : {'new'});
            await expectSignOutLeavesNothing(device);
          },
        );
      });
    }
  }

  test('a read whose value is in secure storage deletes an older plaintext '
      'copy, gives the value even if that fails, and changes nothing when '
      'there is no copy', () async {
    final device = _Device(secure: 'new', plaintext: 'old', legacy: 'old');
    final store = await device.start();
    device.fails = (_) => true;
    expect(await _session(store), {'new'});
    expect(await device.plaintext(), {'old'});

    device.fails = _Device._never;
    expect(await _session(store), {'new'});
    expect(await device.plaintext(), isEmpty);

    final before = device.changes;
    expect(await _session(store), {'new'});
    expect(device.changes, before);
  });

  test('an insecure() sign-out that fails once never brings the legacy copy '
      'back when init() copies it again', () async {
    for (var n = 0; n < 2 * _keys.length; n++) {
      final device = _Device(insecure: true, plaintext: 'new', legacy: 'old');
      final store = await device.start();
      // An init() that could not write its marker copies again next time.
      await device.prefs.clear(
        const ClearPreferencesParameters(
          filter: PreferencesFilters(allowList: {_migrationDone}),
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
