// 0.1 to 0.4 kept tokens in the storage that OidcDefaultStore() uses again since
// 3.0. 0.5 to 2.x used shared_preferences by default and left the old ones
// there. The other way round, they left plaintext behind when the app began to
// pass a storage.
//
// The web never reaches these paths; maps stand in for the plugins. Android,
// where the store has a file of its own now, is in
// oidc_default_store_android_keystore_test.dart.
@TestOn('vm')
library;

import 'dart:collection';
import 'dart:convert';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:oidc_core/oidc_core.dart';
import 'package:oidc_default_store/oidc_default_store.dart';
import 'package:oidc_default_store/src/keyring_value.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:shared_preferences_platform_interface/in_memory_shared_preferences_async.dart';
import 'package:shared_preferences_platform_interface/shared_preferences_async_platform_interface.dart';
import 'package:shared_preferences_platform_interface/types.dart';

const _tokens = OidcStoreNamespace.secureTokens;
const _key = 'currentToken';
const _name = 'oidc.secureTokens.$_key';
const _list = 'oidc.keys.secureTokens';

/// The keys a manager stores a session under.
const _session = {_key, 'userInfo', 'userAttributes'};

/// The key of a client registration. It is written once and outlives a session.
const _registration = 'client_registration.https://op.example.com';
const _all = {..._session, _registration};

/// The values of [_all] for a sign-in at [time].
Map<String, String> _savedAt(DateTime time, String user) => {
  _key: jsonEncode({
    'access_token': user,
    'expiresInReferenceDate': time.toIso8601String(),
  }),
  'userInfo': 'info of $user',
  'userAttributes': 'attributes of $user',
  _registration: 'registration of $user',
};

/// Secure storage whose reads or deletes can fail.
class _Secure extends MapBase<String, String> {
  final _values = <String, String>{};
  bool failsRead = false;
  bool failsRemove = false;

  static Never _fail() =>
      throw PlatformException(code: 'locked', message: 'storage unavailable');

  @override
  String? operator [](Object? key) => failsRead ? _fail() : _values[key];

  @override
  void operator []=(String key, String value) => _values[key] = value;

  @override
  String? remove(Object? key) => failsRemove ? _fail() : _values.remove(key);

  @override
  void clear() => _values.clear();

  @override
  Iterable<String> get keys => _values.keys;
}

base class _Prefs extends InMemorySharedPreferencesAsync {
  _Prefs() : super.empty();

  /// Whether the file can't be parsed.
  bool damaged = false;
  bool failsSetString = false;
  bool failsRemove = false;

  // SharedPreferencesAsync.remove() ends up here.
  @override
  Future<bool> clear(
    ClearPreferencesParameters parameters,
    SharedPreferencesOptions options,
  ) => failsRemove
      ? throw PlatformException(code: 'io', message: 'read-only')
      : super.clear(parameters, options);

  @override
  Future<bool> setString(
    String key,
    String value,
    SharedPreferencesOptions options,
  ) => failsSetString
      ? throw PlatformException(code: 'io', message: 'disk full')
      : super.setString(key, value, options);

  void _check() {
    if (damaged) {
      throw const FormatException('Unexpected character');
    }
  }

  @override
  Future<String?> getString(String key, SharedPreferencesOptions options) {
    _check();
    return super.getString(key, options);
  }

  @override
  Future<List<String>?> getStringList(
    String key,
    SharedPreferencesOptions options,
  ) {
    _check();
    return super.getStringList(key, options);
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  late _Secure secure;
  late _Prefs prefs;

  setUp(() {
    secure = _Secure();
    prefs = _Prefs();
    SharedPreferencesAsyncPlatform.instance = prefs;
    SharedPreferences.setMockInitialValues({});
    FlutterSecureStorage.setMockInitialValues(secure);
  });

  tearDown(() => debugDefaultTargetPlatformOverride = null);

  /// What 0.5 to 2.x left in shared_preferences.
  Future<void> from2x({required bool listed, String? plaintext}) async {
    await SharedPreferencesAsync().setStringList(_list, [if (listed) _key]);
    if (plaintext != null) {
      await SharedPreferencesAsync().setString(_name, plaintext);
    }
  }

  /// One session in secure storage under the old names, and another one in
  /// plaintext. All keys are listed, also those that only the older one has.
  Future<({Map<String, String> newer, Map<String, String> older})> twoCopies({
    required bool secureIsNewer,
    Set<String> newerHas = _all,
    String? manager,
  }) async {
    final newer = _savedAt(DateTime.utc(2026, 2), 'newer')
      ..removeWhere((key, _) => !newerHas.contains(key));
    final older = _savedAt(DateTime.utc(2026), 'older');
    final (inSecure, inPlaintext) = secureIsNewer
        ? (newer, older)
        : (older, newer);
    final id = manager == null ? '' : '$manager.';
    final async = SharedPreferencesAsync();
    await async.setStringList('oidc.${id}keys.secureTokens', [..._all]);
    for (final MapEntry(:key, :value) in inSecure.entries) {
      secure['oidc.${id}secureTokens.$key'] = value;
    }
    for (final MapEntry(:key, :value) in inPlaintext.entries) {
      await async.setString('oidc.${id}secureTokens.$key', value);
    }
    return (newer: newer, older: older);
  }

  Future<Iterable<String>> plaintextValues() async =>
      (await SharedPreferencesAsync().getAll()).values.whereType<String>();

  /// A new start of an app.
  Future<OidcDefaultStore> start([FlutterSecureStorage? own]) async {
    SharedPreferences.resetStatic();
    final store = OidcDefaultStore(secureStorageInstance: own)
      ..testHostSharesPrefsFile = false;
    await store.init();
    return store;
  }

  Future<String?> token(OidcDefaultStore store, {String? managerId}) =>
      store.get(_tokens, key: _key, managerId: managerId);

  Future<void> signOut(OidcDefaultStore store) async =>
      store.removeMany(_tokens, keys: await store.getAllKeys(_tokens));

  for (final platform in [
    TargetPlatform.iOS,
    TargetPlatform.macOS,
    TargetPlatform.linux,
    TargetPlatform.windows,
  ]) {
    group(platform.name, () {
      setUp(() => debugDefaultTargetPlatformOverride = platform);

      test('signed in on 2.x: that token is used, and the older one in secure '
          'storage is gone', () async {
        secure[_name] = 'from 0.x';
        await from2x(listed: true, plaintext: 'from 2.x');

        expect(await token(await start()), 'from 2.x');
        expect(await token(await start()), 'from 2.x');
        expect(secure.values.map(fromKeyringValue), ['from 2.x']);
        expect(await SharedPreferencesAsync().getString(_name), isNull);

        await signOut(await start());
        expect(await token(await start()), isNull);
        expect(secure, isEmpty);
      });

      test('signed out on 2.x: still signed out, and the older token is '
          'gone', () async {
        secure[_name] = 'from 0.x';
        await from2x(listed: false);

        expect(await token(await start()), isNull);
        expect(secure, isEmpty);

        await (await start()).set(_tokens, key: _key, value: 'from 3.0');
        expect(await token(await start()), 'from 3.0');
      });

      test('own storage in 2.x and in 3.0: the token stays where it is, with '
          'or without a list, and wins over plaintext', () async {
        for (final listed in [true, false]) {
          secure[_name] = 'in own storage';
          await from2x(listed: listed, plaintext: 'older');

          for (var run = 0; run < 2; run++) {
            final store = await start(const FlutterSecureStorage());
            expect(await token(store), 'in own storage');
            expect(secure, {_name: 'in own storage'});
          }
        }
      });

      test('a move also deletes a plaintext token that only the older API of '
          'shared_preferences has', () async {
        secure[_name] = 'in own storage';
        await from2x(listed: true);
        await SharedPreferencesAsync().setBool(
          'oidc.__oidc_async_migration_done',
          true,
        );
        SharedPreferences.setMockInitialValues({_name: 'older'});

        expect(await token(await start()), 'in own storage');
        SharedPreferences.resetStatic();
        final legacy = await SharedPreferences.getInstance();
        expect(legacy.getString(_name), isNull);
      });

      test('own storage in 2.x, none in 3.0: the user stays signed in, until '
          'they sign out', () async {
        secure[_name] = 'in own storage';
        await from2x(listed: true);

        expect(await token(await start()), 'in own storage');
        expect(await token(await start()), 'in own storage');
        expect(secure, hasLength(1));

        await signOut(await start());
        expect(await token(await start()), isNull);
        expect(secure, isEmpty);
      });

      test('keeps the newer of two stored copies', () async {
        for (final manager in [null, 'a']) {
          for (final secureIsNewer in [true, false]) {
            final (:newer, older: _) = await twoCopies(
              manager: manager,
              secureIsNewer: secureIsNewer,
            );

            for (var run = 0; run < 2; run++) {
              final store = await start();
              expect(
                await store.getMany(_tokens, keys: _all, managerId: manager),
                newer,
              );
              expect(
                secure.values.map(fromKeyringValue),
                unorderedEquals(newer.values),
              );
              expect(await plaintextValues(), isEmpty);
            }
            secure.clear();
          }
        }
      });

      test('straight from 0.x: signed in if the key list there names the '
          'token, else signed out', () async {
        for (final listed in [true, false]) {
          prefs = _Prefs();
          SharedPreferencesAsyncPlatform.instance = prefs;
          SharedPreferences.setMockInitialValues({
            _list: [if (listed) _key],
          });
          secure[_name] = 'from 0.x';

          for (var run = 0; run < 2; run++) {
            expect(await token(await start()), listed ? 'from 0.x' : isNull);
          }
          expect(secure, hasLength(listed ? 1 : 0));
          secure.clear();
        }
      });
    });
  }

  for (final (platform, own) in [
    (TargetPlatform.iOS, null),
    (TargetPlatform.iOS, const FlutterSecureStorage()),
    (TargetPlatform.android, null),
    (TargetPlatform.android, const FlutterSecureStorage()),
  ]) {
    group('plaintext on ${platform.name}, ${own == null ? 'no' : 'own'} '
        'storage in 3.0', () {
      setUp(() => debugDefaultTargetPlatformOverride = platform);

      // Recorded with the published 2.0.0: sign in without a storage, pass
      // FlutterSecureStorage() from then on, sign in again, sign out.
      test('of a user who signed out in 2.x is not used, and is '
          'deleted', () async {
        final async = SharedPreferencesAsync();
        await async.setBool('oidc.__oidc_async_migration_done', true);
        for (final manager in ['', 'm1.']) {
          await async.setStringList('oidc.${manager}keys.secureTokens', []);
          for (final key in [_key, 'userInfo']) {
            await async.setString('oidc.${manager}secureTokens.$key', 'P');
          }
        }

        for (final manager in [null, 'm1']) {
          for (var run = 0; run < 2; run++) {
            expect(
              await (await start(
                own,
              )).getMany(_tokens, keys: {_key, 'userInfo'}, managerId: manager),
              isEmpty,
            );
          }
        }
        expect((await async.getAll()).values, isNot(contains('P')));
        expect(secure, isEmpty);

        await (await start(own)).set(_tokens, key: _key, value: 'from 3.0');
        expect(await token(await start(own)), 'from 3.0');
      });

      test('is neither used nor deleted while the key list cannot be '
          'read', () async {
        await from2x(listed: true, plaintext: 'from 2.x');
        await SharedPreferencesAsync().setString(_list, 'not a list');

        expect(await token(await start(own)), isNull);
        expect(await SharedPreferencesAsync().getString(_name), 'from 2.x');

        await from2x(listed: true);
        expect(await token(await start(own)), 'from 2.x');
      });
    });
  }

  group('insecure()', () {
    setUp(() => debugDefaultTargetPlatformOverride = TargetPlatform.iOS);

    Future<OidcDefaultStore> startInsecure({String? prefix = 'oidc'}) async {
      SharedPreferences.resetStatic();
      final store = OidcDefaultStore.insecure(storagePrefix: prefix)
        ..testHostSharesPrefsFile = false;
      await store.init();
      return store;
    }

    /// Recorded with the published 2.0.0, for a manager without an id and one
    /// with: sign in, and sign out if not [signedIn].
    Future<void> recorded({
      required String? prefix,
      required bool signedIn,
    }) async {
      final async = SharedPreferencesAsync();
      final start = prefix == null ? '' : '$prefix.';
      if (prefix != null) {
        await async.setBool('$prefix.__oidc_async_migration_done', true);
      }
      for (final manager in ['', 'm1.']) {
        await async.setStringList('$start${manager}keys.secureTokens', [
          if (signedIn) ..._session,
        ]);
        if (signedIn) {
          for (final key in _session) {
            await async.setString('$start${manager}secureTokens.$key', key);
          }
        }
      }
    }

    test('a user who is signed in on 2.x stays signed in, until they sign '
        'out', () async {
      for (final prefix in ['oidc', null]) {
        await recorded(prefix: prefix, signedIn: true);
        final before = await SharedPreferencesAsync().getAll();

        for (final manager in [null, 'm1']) {
          for (var run = 0; run < 2; run++) {
            final store = await startInsecure(prefix: prefix);
            expect(
              await store.getMany(_tokens, keys: _session, managerId: manager),
              {for (final key in _session) key: key},
            );
          }
        }
        expect(await SharedPreferencesAsync().getAll(), {
          ...before,
          // It has looked for tokens of users who signed out.
          if (prefix != null) '$prefix.__oidc_legacy_tokens_removed': true,
        });

        for (final manager in [null, 'm1']) {
          final store = await startInsecure(prefix: prefix);
          await store.removeMany(
            _tokens,
            keys: await store.getAllKeys(_tokens, managerId: manager),
            managerId: manager,
          );
        }
        expect(await plaintextValues(), isEmpty);
      }
    });

    test('plaintext that the key list does not name is not used, and is '
        'deleted', () async {
      for (final prefix in ['oidc', null]) {
        for (final manager in [null, 'm1']) {
          await recorded(prefix: prefix, signedIn: false);
          final name = [prefix, manager, 'secureTokens', _key].nonNulls;
          final async = SharedPreferencesAsync();
          await async.setString(name.join('.'), 'left behind');

          for (var run = 0; run < 2; run++) {
            final store = await startInsecure(prefix: prefix);
            expect(await token(store, managerId: manager), isNull);
          }
          expect(await plaintextValues(), isEmpty);

          final store = await startInsecure(prefix: prefix);
          await store.set(
            _tokens,
            key: _key,
            value: 'from 3.0',
            managerId: manager,
          );
          expect(
            await token(
              await startInsecure(prefix: prefix),
              managerId: manager,
            ),
            'from 3.0',
          );
          await store.remove(_tokens, key: _key, managerId: manager);
        }
      }
    });

    test('nothing is deleted while the key list cannot be read', () async {
      await from2x(listed: true, plaintext: 'from 2.x');
      await SharedPreferencesAsync().setString(_list, 'not a list');

      expect(await token(await startInsecure()), isNull);
      expect(await SharedPreferencesAsync().getString(_name), 'from 2.x');

      prefs.failsSetString = true;
      await expectLater(
        (await startInsecure()).set(_tokens, key: _key, value: 'from 3.0'),
        throwsA(isA<PlatformException>()),
      );
      prefs.failsSetString = false;
      expect(await SharedPreferencesAsync().getString(_name), 'from 2.x');

      await from2x(listed: true);
      expect(await token(await startInsecure()), 'from 2.x');
    });
  });

  group('on iOS', () {
    setUp(() => debugDefaultTargetPlatformOverride = TargetPlatform.iOS);

    test('each key of each manager goes by the key list of that '
        'manager', () async {
      const registration = 'client_registration.https://op.example.com';
      const keys = {_key, 'nonce', registration};
      for (final manager in ['', 'a.', 'b.']) {
        for (final key in keys) {
          secure['oidc.${manager}secureTokens.$key'] = '$manager$key';
        }
      }
      final prefs = SharedPreferencesAsync();
      await prefs.setStringList(_list, [registration]);
      await prefs.setStringList('oidc.a.keys.secureTokens', [_key]);
      await prefs.setStringList('oidc.b.keys.secureTokens', ['nonce']);
      await prefs.setString('oidc.b.secureTokens.nonce', 'from 2.x');

      for (var run = 0; run < 2; run++) {
        final store = await start();
        expect(await store.getMany(_tokens, keys: keys), {
          registration: registration,
        });
        expect(await store.getMany(_tokens, keys: keys, managerId: 'a'), {
          _key: 'a.$_key',
        });
        expect(await store.getMany(_tokens, keys: keys, managerId: 'b'), {
          'nonce': 'from 2.x',
        });
      }
      expect(secure, hasLength(3));
    });

    test('a token that 3.0 stored counts without a key list, as after a new '
        'install or with a replaced shared_preferences file', () async {
      await (await start()).set(_tokens, key: _key, value: 'from 3.0');
      SharedPreferencesAsyncPlatform.instance = _Prefs();

      expect(await token(await start()), 'from 3.0');
    });

    test('an older plaintext copy that could not be deleted does not win over '
        'a token that 3.0 stored', () async {
      await (await start()).set(_tokens, key: _key, value: 'from 3.0');
      await from2x(listed: true, plaintext: 'from 2.x');

      expect(await token(await start()), 'from 3.0');
      expect(await SharedPreferencesAsync().getString(_name), isNull);
    });

    test('insecure() first, then the default: the plaintext token is current, '
        'and a sign-out holds in both', () async {
      Future<OidcDefaultStore> insecure() async {
        final store = OidcDefaultStore.insecure()
          ..testHostSharesPrefsFile = false;
        await store.init();
        return store;
      }

      secure[_name] = 'from 0.x';
      await (await insecure()).set(_tokens, key: _key, value: 'plaintext');
      expect(await token(await start()), 'plaintext');
      expect(secure.values, ['plaintext']);
      expect(await token(await insecure()), isNull);

      await signOut(await start());
      expect(await token(await insecure()), isNull);
      expect(await token(await start()), isNull);
    });

    test('the whole session comes from the newer copy, whichever key is read '
        'first, and a client registration that only the older one has '
        'stays', () async {
      for (final secureIsNewer in [true, false]) {
        for (final first in _all) {
          for (final newerHas in [
            _all,
            _session,
            {_key},
          ]) {
            final (:newer, :older) = await twoCopies(
              secureIsNewer: secureIsNewer,
              newerHas: newerHas,
            );
            final kept = {_registration: older[_registration]!, ...newer};

            // The two calls overlap.
            final store = await start();
            final alone = store.get(_tokens, key: first);
            final rest = store.getMany(_tokens, keys: _all.difference({first}));
            expect({first: ?await alone, ...await rest}, kept);
            expect(secure.values, unorderedEquals(kept.values));
            expect(await plaintextValues(), isEmpty);
            secure.clear();
          }
        }
      }
    });

    test('without a date on both copies, or with the same one, the plaintext '
        'copy stays', () async {
      final dated = _savedAt(DateTime.utc(2026, 2), 'dated')[_key]!;
      final sameDate = _savedAt(DateTime.utc(2026, 2), 'other')[_key]!;
      for (final (inSecure, plaintext) in [
        (dated, '{"access_token":"no date"}'),
        (dated, '{"expiresInReferenceDate":"not a date"}'),
        (dated, 'not JSON'),
        ('{"access_token":"no date"}', dated),
        ('not JSON', dated),
        ('[]', dated),
        (dated, sameDate),
      ]) {
        secure[_name] = inSecure;
        await from2x(listed: true, plaintext: plaintext);

        expect(await token(await start()), plaintext);
        expect(secure.values, [plaintext]);
        expect(await plaintextValues(), isEmpty);
        secure.clear();
      }
    });

    test('two copies stay while the key list cannot be read', () async {
      for (final secureIsNewer in [true, false]) {
        final (:newer, :older) = await twoCopies(secureIsNewer: secureIsNewer);
        await SharedPreferencesAsync().setString(_list, 'not a list');

        expect(await (await start()).getMany(_tokens, keys: _all), isEmpty);
        expect([
          ...secure.values,
          ...await plaintextValues(),
        ], unorderedEquals([...newer.values, ...older.values, 'not a list']));

        await SharedPreferencesAsync().setStringList(_list, [..._all]);
        expect(await (await start()).getMany(_tokens, keys: _all), newer);
        secure.clear();
      }
    });

    test('two copies stay while one of them cannot be read or '
        'deleted', () async {
      for (final secureIsNewer in [true, false]) {
        for (final cannotRead in [true, false]) {
          final (:newer, :older) = await twoCopies(
            secureIsNewer: secureIsNewer,
          );
          void trouble({required bool on}) => cannotRead
              ? secure.failsRead = on
              : secureIsNewer
              ? prefs.failsRemove = on
              : secure.failsRemove = on;

          trouble(on: true);
          final store = await start();
          await expectLater(token(store), throwsA(isA<OidcException>()));

          trouble(on: false);
          expect([
            ...secure.values,
            ...await plaintextValues(),
          ], unorderedEquals([...newer.values, ...older.values]));
          expect(await store.getMany(_tokens, keys: _all), newer);
          expect(secure.values, unorderedEquals(newer.values));
          expect(await plaintextValues(), isEmpty);
          secure.clear();
        }
      }
    });

    test('secure storage that cannot be read decides nothing', () async {
      for (final listed in [true, false]) {
        secure[_name] = 'from 0.x';
        await from2x(listed: listed);

        secure.failsRead = true;
        await expectLater(token(await start()), throwsA(isA<OidcException>()));
        secure.failsRead = false;
        expect(secure, {_name: 'from 0.x'});

        expect(await token(await start()), listed ? 'from 0.x' : isNull);
        secure.clear();
      }
    });

    test('shared_preferences that cannot be read decide nothing', () async {
      for (final plaintext in ['from 2.x', null]) {
        secure[_name] = 'from 0.x';
        await from2x(listed: true, plaintext: plaintext);

        prefs.damaged = true;
        expect(await token(await start()), isNull);
        expect(secure, {_name: 'from 0.x'});

        prefs.damaged = false;
        expect(await token(await start()), plaintext ?? 'from 0.x');
        await signOut(await start());
      }
    });

    test('a copy from the older shared_preferences API that stopped halfway '
        'decides nothing', () async {
      secure[_name] = 'from 0.x';
      SharedPreferences.setMockInitialValues({
        _list: [_key],
        _name: 'from 2.x',
      });

      prefs.failsSetString = true;
      expect(await token(await start()), isNull);
      expect(secure, {_name: 'from 0.x'});

      prefs.failsSetString = false;
      expect(await token(await start()), 'from 2.x');
      expect(secure.values, ['from 2.x']);
    });

    test('an older token that cannot be deleted is still ignored, and goes '
        'later', () async {
      secure
        ..[_name] = 'from 0.x'
        ..failsRemove = true;
      await from2x(listed: false);

      expect(await token(await start()), isNull);
      await expectLater(
        (await start()).set(_tokens, key: _key, value: 'from 3.0'),
        throwsA(isA<OidcException>()),
      );
      expect(await token(await start()), isNull);

      secure.failsRemove = false;
      expect(await token(await start()), isNull);
      expect(secure, isEmpty);
    });
  });
}
