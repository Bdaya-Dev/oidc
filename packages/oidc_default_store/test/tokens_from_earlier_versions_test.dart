// 0.1 to 0.4 kept tokens in flutter_secure_storage. 0.5 to 2.x used
// shared_preferences by default and left the old ones there. The other way
// round, they left plaintext behind when the app began to pass a storage.
//
// The web never reaches these paths; maps stand in for the storage.
@TestOn('vm')
library;

import 'dart:convert';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:logging/logging.dart';
import 'package:oidc_core/oidc_core.dart';
import 'package:oidc_default_store/oidc_default_store.dart';
import 'package:oidc_default_store/src/token_file.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:shared_preferences_platform_interface/in_memory_shared_preferences_async.dart';
import 'package:shared_preferences_platform_interface/shared_preferences_async_platform_interface.dart';
import 'package:shared_preferences_platform_interface/types.dart';

import 'support/map_secure_storage.dart';
import 'support/memory_token_file.dart';

const _tokens = OidcStoreNamespace.secureTokens;
const _key = 'currentToken';
const _name = 'oidc.secureTokens.$_key';
const _list = 'oidc.keys.secureTokens';
const _note = 'oidc.secureTokens taken over';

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

base class _Prefs extends InMemorySharedPreferencesAsync {
  _Prefs() : super.empty();

  /// Whether the file can't be parsed.
  bool damaged = false;
  bool failsSetString = false;
  bool failsRemove = false;

  /// Whether the note that a session was taken over can't be written.
  bool failsNote = false;

  /// Runs before a list is read.
  Future<void> Function()? beforeList;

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
  ) async {
    await beforeList?.call();
    _check();
    return super.getStringList(key, options);
  }

  @override
  Future<bool> setStringList(
    String key,
    List<String> value,
    SharedPreferencesOptions options,
  ) => failsNote && key == _note
      ? throw PlatformException(code: 'io', message: 'disk full')
      : super.setStringList(key, value, options);
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  late MemoryTokenFile file;
  late _Prefs prefs;

  void newDevice() {
    file = MemoryTokenFile();
    prefs = _Prefs();
    SharedPreferencesAsyncPlatform.instance = prefs;
    SharedPreferences.setMockInitialValues({});
  }

  setUp(newDevice);

  /// What 0.5 to 2.x left in shared_preferences.
  Future<void> from2x({required bool listed, String? plaintext}) async {
    await SharedPreferencesAsync().setStringList(_list, [if (listed) _key]);
    if (plaintext != null) {
      await SharedPreferencesAsync().setString(_name, plaintext);
    }
  }

  /// One session in flutter_secure_storage, and another one in plaintext. All
  /// keys are listed, also those that only the older one has.
  Future<({Map<String, String> newer, Map<String, String> older})> twoCopies({
    required bool pluginIsNewer,
    Set<String> newerHas = _all,
    String? manager,
  }) async {
    final newer = _savedAt(DateTime.utc(2026, 2), 'newer')
      ..removeWhere((key, _) => !newerHas.contains(key));
    final older = _savedAt(DateTime.utc(2026), 'older');
    final (inPlugin, inPlaintext) = pluginIsNewer
        ? (newer, older)
        : (older, newer);
    final id = manager == null ? '' : '$manager.';
    final async = SharedPreferencesAsync();
    await async.setStringList('oidc.${id}keys.secureTokens', [..._all]);
    for (final MapEntry(:key, :value) in inPlugin.entries) {
      file.pluginValues['oidc.${id}secureTokens.$key'] = value;
    }
    for (final MapEntry(:key, :value) in inPlaintext.entries) {
      await async.setString('oidc.${id}secureTokens.$key', value);
    }
    return (newer: newer, older: older);
  }

  Future<Iterable<String>> plaintextValues() async =>
      (await SharedPreferencesAsync().getAll()).values.whereType<String>();

  /// A new start of an app.
  Future<OidcDefaultStore> start([OidcSecureStorage? own]) async {
    SharedPreferences.resetStatic();
    final store = OidcDefaultStore(secureStorageInstance: own)
      ..testHostSharesPrefsFile = false
      ..testTokenFile = file;
    await store.init();
    return store;
  }

  Future<String?> token(OidcDefaultStore store, {String? managerId}) =>
      store.get(_tokens, key: _key, managerId: managerId);

  Future<void> signOut(OidcDefaultStore store) async =>
      store.removeMany(_tokens, keys: await store.getAllKeys(_tokens));

  for (final stay in [false, true]) {
    group('where the old values of the plugin ${stay ? 'stay' : 'go'}', () {
      setUp(() => file.keepsPluginValues = stay);

      void expectOldValues(Iterable<String> old) =>
          expect(file.pluginValues.values, stay ? old : isEmpty);

      test('signed in on 2.x: that token is used, and never the older one of '
          'the plugin', () async {
        file.pluginValues[_name] = 'from 0.x';
        await from2x(listed: true, plaintext: 'from 2.x');

        expect(await token(await start()), 'from 2.x');
        expect(await token(await start()), 'from 2.x');
        expect(file.tokens, {_name: 'from 2.x'});
        expect(await SharedPreferencesAsync().getString(_name), isNull);
        expectOldValues(['from 0.x']);

        await signOut(await start());
        expect(await token(await start()), isNull);
        expect(file.tokens, isEmpty);
      });

      test('signed out on 2.x: still signed out, and the older token goes with '
          'the next sign-in', () async {
        file.pluginValues[_name] = 'from 0.x';
        await from2x(listed: false);

        expect(await token(await start()), isNull);
        expect(file.values, isEmpty);

        await (await start()).set(_tokens, key: _key, value: 'from 3.0');
        expect(await token(await start()), 'from 3.0');
        expectOldValues(['from 0.x']);

        await signOut(await start());
        expect(await token(await start()), isNull);
      });

      test('own storage in 2.x, none in 3.0: the user stays signed in, until '
          'they sign out', () async {
        file.pluginValues[_name] = 'in own storage';
        await from2x(listed: true);

        expect(await token(await start()), 'in own storage');
        expect(await token(await start()), 'in own storage');
        expect(file.tokens, {_name: 'in own storage'});
        expectOldValues(['in own storage']);

        await signOut(await start());
        expect(await token(await start()), isNull);
        expect(file.tokens, isEmpty);
      });

      test('keeps the newer of two stored copies', () async {
        for (final manager in [null, 'a']) {
          for (final pluginIsNewer in [true, false]) {
            final (:newer, older: _) = await twoCopies(
              manager: manager,
              pluginIsNewer: pluginIsNewer,
            );

            for (var run = 0; run < 2; run++) {
              final store = await start();
              expect(
                await store.getMany(_tokens, keys: _all, managerId: manager),
                newer,
              );
              expect(file.tokens.values, unorderedEquals(newer.values));
              expect(await plaintextValues(), isEmpty);
            }
            newDevice();
            file.keepsPluginValues = stay;
          }
        }
      });

      test('straight from 0.x: signed in if the key list there names the '
          'token, else signed out', () async {
        for (final listed in [true, false]) {
          newDevice();
          file
            ..keepsPluginValues = stay
            ..pluginValues[_name] = 'from 0.x';
          SharedPreferences.setMockInitialValues({
            _list: [if (listed) _key],
          });

          for (var run = 0; run < 2; run++) {
            expect(await token(await start()), listed ? 'from 0.x' : isNull);
          }
          expect(file.tokens, hasLength(listed ? 1 : 0));
        }
      });
    });
  }

  test('own storage in 2.x and in 3.0: the token stays where it is, with or '
      'without a list, and wins over plaintext', () async {
    for (final listed in [true, false]) {
      final own = MapSecureStorage({_name: 'in own storage'});
      await from2x(listed: listed, plaintext: 'older');

      for (var run = 0; run < 2; run++) {
        expect(await token(await start(own)), 'in own storage');
        expect(own.values, {_name: 'in own storage'});
      }
      expect(await plaintextValues(), isEmpty);
    }
    expect(file.values, isEmpty);
  });

  test('a takeover also deletes a plaintext token that only the older API of '
      'shared_preferences has', () async {
    file.pluginValues[_name] = 'in own storage';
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

  for (final passesOwn in [false, true]) {
    group('plaintext, ${passesOwn ? 'own' : 'no'} storage in 3.0', () {
      late MapSecureStorage? own;
      setUp(() => own = passesOwn ? MapSecureStorage() : null);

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
        expect(own?.values ?? file.values, isEmpty);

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

  group("the store's own storage", () {
    test('each key of each manager goes by the key list of that '
        'manager', () async {
      const keys = {_key, 'nonce', _registration};
      for (final manager in ['', 'a.', 'b.']) {
        for (final key in keys) {
          file.pluginValues['oidc.${manager}secureTokens.$key'] =
              '$manager$key';
        }
      }
      file.pluginValues['pin'] = 'a value of the app';
      final prefs = SharedPreferencesAsync();
      await prefs.setStringList(_list, [_registration]);
      await prefs.setStringList('oidc.a.keys.secureTokens', [_key]);
      await prefs.setStringList('oidc.b.keys.secureTokens', ['nonce']);
      await prefs.setString('oidc.b.secureTokens.nonce', 'from 2.x');

      for (var run = 0; run < 2; run++) {
        final store = await start();
        expect(await store.getMany(_tokens, keys: keys), {
          _registration: _registration,
        });
        expect(await store.getMany(_tokens, keys: keys, managerId: 'a'), {
          _key: 'a.$_key',
        });
        expect(await store.getMany(_tokens, keys: keys, managerId: 'b'), {
          'nonce': 'from 2.x',
        });
      }
      expect(file.tokens, hasLength(3));
      expect(file.pluginValues.keys, ['pin']);
    });

    test('taking one manager over and signing it out leaves the old values of '
        'another one alone', () async {
      const names = ['oidc.a.secureTokens.$_key', 'oidc.b.secureTokens.$_key'];
      for (final (i, name) in names.indexed) {
        file.pluginValues[name] = 'session $i';
      }
      final prefs = SharedPreferencesAsync();
      for (final manager in ['a', 'b']) {
        await prefs.setStringList('oidc.$manager.keys.secureTokens', [_key]);
      }

      final store = await start();
      expect(await token(store, managerId: 'a'), 'session 0');
      expect(file.pluginValues, {names[1]: 'session 1'});
      await store.removeMany(_tokens, keys: {_key}, managerId: 'a');
      expect(file.pluginValues, {names[1]: 'session 1'});

      expect(await token(await start(), managerId: 'a'), isNull);
      expect(await token(await start(), managerId: 'b'), 'session 1');
      expect(file.tokens, {names[1]: 'session 1'});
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

      file.pluginValues[_name] = 'from 0.x';
      await (await insecure()).set(_tokens, key: _key, value: 'plaintext');
      expect(await token(await start()), 'plaintext');
      expect(file.tokens, {_name: 'plaintext'});
      expect(await token(await insecure()), isNull);

      await signOut(await start());
      expect(await token(await insecure()), isNull);
      expect(await token(await start()), isNull);
    });

    test('the whole session comes from the newer copy, whichever key is read '
        'first, and a client registration that only the older one has '
        'stays', () async {
      for (final pluginIsNewer in [true, false]) {
        for (final first in _all) {
          for (final newerHas in [
            _all,
            _session,
            {_key},
          ]) {
            newDevice();
            final (:newer, :older) = await twoCopies(
              pluginIsNewer: pluginIsNewer,
              newerHas: newerHas,
            );
            final kept = {_registration: older[_registration]!, ...newer};

            // The two calls overlap.
            final store = await start();
            final alone = store.get(_tokens, key: first);
            final rest = store.getMany(_tokens, keys: _all.difference({first}));
            expect({first: ?await alone, ...await rest}, kept);
            expect(file.tokens.values, unorderedEquals(kept.values));
            expect(file.pluginValues, isEmpty);
            expect(await plaintextValues(), isEmpty);
          }
        }
      }
    });

    test('the whole session comes from the only copy with a token, and other '
        'values from either', () async {
      for (final isInPlugin in [true, false]) {
        for (final has in [
          _all,
          {_key},
        ]) {
          newDevice();
          final (newer: session, older: rest) = await twoCopies(
            pluginIsNewer: isInPlugin,
            newerHas: has,
          );
          if (isInPlugin) {
            await SharedPreferencesAsync().remove(_name);
          } else {
            file.pluginValues.remove(_name);
          }
          final plaintext = isInPlugin ? rest : session;
          final kept = {
            ...session,
            _registration: plaintext[_registration] ?? rest[_registration]!,
          };

          for (var run = 0; run < 2; run++) {
            expect(await (await start()).getMany(_tokens, keys: _all), kept);
            expect(file.tokens.values, unorderedEquals(kept.values));
            expect(file.pluginValues, isEmpty);
            expect(await plaintextValues(), isEmpty);
          }
        }
      }
    });

    test('without a date on both copies, or with the same one, the plaintext '
        'copy stays', () async {
      final dated = _savedAt(DateTime.utc(2026, 2), 'dated')[_key]!;
      final sameDate = _savedAt(DateTime.utc(2026, 2), 'other')[_key]!;
      for (final (inPlugin, plaintext) in [
        (dated, '{"access_token":"no date"}'),
        (dated, '{"expiresInReferenceDate":"not a date"}'),
        (dated, 'not JSON'),
        ('{"access_token":"no date"}', dated),
        ('not JSON', dated),
        ('[]', dated),
        (dated, sameDate),
      ]) {
        newDevice();
        file.pluginValues[_name] = inPlugin;
        await from2x(listed: true, plaintext: plaintext);

        expect(await token(await start()), plaintext);
        expect(file.tokens, {_name: plaintext});
        expect(await plaintextValues(), isEmpty);
      }
    });

    test('two copies stay while the key list cannot be read', () async {
      for (final pluginIsNewer in [true, false]) {
        newDevice();
        final (:newer, :older) = await twoCopies(pluginIsNewer: pluginIsNewer);
        await SharedPreferencesAsync().setString(_list, 'not a list');

        expect(await (await start()).getMany(_tokens, keys: _all), isEmpty);
        expect([
          ...file.pluginValues.values,
          ...await plaintextValues(),
        ], unorderedEquals([...newer.values, ...older.values, 'not a list']));

        await SharedPreferencesAsync().setStringList(_list, [..._all]);
        expect(await (await start()).getMany(_tokens, keys: _all), newer);
      }
    });

    final troubles = <String, void Function({required bool on})>{
      'the storage is locked': ({required on}) =>
          file.trouble = on ? MemoryTokenFile.locked : null,
      'the values of the plugin cannot be read': ({required on}) =>
          file.pluginTrouble = on ? MemoryTokenFile.locked : null,
      'the older copy, in plaintext, cannot be deleted': ({required on}) =>
          prefs.failsRemove = on,
    };
    for (final MapEntry(key: name, value: trouble) in troubles.entries) {
      test('two copies stay while $name', () async {
        for (final pluginIsNewer in [true, false]) {
          newDevice();
          if (name.contains('plaintext') && !pluginIsNewer) {
            continue;
          }
          final (:newer, :older) = await twoCopies(
            pluginIsNewer: pluginIsNewer,
          );
          trouble(on: true);
          final store = await start();
          await expectLater(token(store), throwsA(isA<OidcException>()));
          expect(file.values, isEmpty);
          expect([
            ...file.pluginValues.values,
            ...await plaintextValues(),
          ], unorderedEquals([...newer.values, ...older.values]));

          trouble(on: false);
          expect(await store.getMany(_tokens, keys: _all), newer);
          expect(file.tokens.values, unorderedEquals(newer.values));
          expect(file.pluginValues, isEmpty);
          expect(await plaintextValues(), isEmpty);
        }
      });
    }

    test('shared_preferences that cannot be read decide nothing', () async {
      for (final plaintext in ['from 2.x', null]) {
        newDevice();
        file.pluginValues[_name] = 'from 0.x';
        await from2x(listed: true, plaintext: plaintext);

        prefs.damaged = true;
        expect(await token(await start()), isNull);
        expect(file.values, isEmpty);
        expect(file.pluginValues, {_name: 'from 0.x'});

        prefs.damaged = false;
        expect(await token(await start()), plaintext ?? 'from 0.x');
      }
    });

    test('a new user gets nothing of the one before, whose plaintext could not '
        'be read at the sign-out', () async {
      const newUser = {_key: 'new', 'userInfo': 'new'};
      await (await start()).set(_tokens, key: _key, value: 'old');
      final async = SharedPreferencesAsync();
      await async.setStringList(_list, [..._session]);
      await async.setString('oidc.secureTokens.userAttributes', 'old');

      prefs.damaged = true;
      final store = await start();
      expect(await token(store), 'old');
      await expectLater(
        store.removeMany(_tokens, keys: _session),
        throwsA(isA<OidcException>()),
      );
      await store.setMany(_tokens, values: newUser);

      prefs.damaged = false;
      expect(await (await start()).getMany(_tokens, keys: _session), newUser);
    });

    test('a copy from the older shared_preferences API that stopped halfway '
        'decides nothing', () async {
      file.pluginValues[_name] = 'from 0.x';
      SharedPreferences.setMockInitialValues({
        _list: [_key],
        _name: 'from 2.x',
      });

      prefs.failsSetString = true;
      await expectLater(token(await start()), throwsA(isA<OidcException>()));
      expect(file.values, isEmpty);
      expect(file.pluginValues, {_name: 'from 0.x'});

      prefs.failsSetString = false;
      expect(await token(await start()), 'from 2.x');
      expect(file.tokens, {_name: 'from 2.x'});
    });

    test('old values that cannot be deleted are ignored, a log says so, and no '
        'call fails', () async {
      final records = <LogRecord>[];
      final subscription = Logger.root.onRecord.listen(records.add);
      addTearDown(subscription.cancel);
      file
        ..pluginValues[_name] = 'from 0.x'
        ..pluginRemovalTrouble = MemoryTokenFile.locked;
      await from2x(listed: true);

      final store = await start();
      expect(await token(store), 'from 0.x');
      expect(await token(store), 'from 0.x');
      await store.set(_tokens, key: _key, value: 'renewed');
      expect(file.removals, 1, reason: 'once in each run');
      expect(records.single.level, Level.WARNING);
      expect(records.single.message, contains('could not delete'));
      expect('${records.single}', isNot(contains('from 0.x')));

      await signOut(store);
      expect(file.removals, 2, reason: 'and before a sign-out');
      expect(file.tokens, isEmpty);
      expect(await token(await start()), isNull);
      expect(await (await start()).getAllKeys(_tokens), isEmpty);
      expect(file.pluginValues, {_name: 'from 0.x'});
    });

    test('each start tries to delete the old values, also after a sign-out, '
        'until there are none', () async {
      for (final signsOut in [true, false]) {
        newDevice();
        file
          ..pluginValues[_name] = 'from 0.x'
          ..keepsPluginValues = true;
        await from2x(listed: true);
        await token(await start());
        if (signsOut) {
          await signOut(await start());
        }

        for (var run = 0; run < 2; run++) {
          file.removals = 0;
          await token(await start());
          expect(file.removals, 1);
        }
        file
          ..keepsPluginValues = false
          ..removals = 0;
        await token(await start());
        expect(file.pluginValues, isEmpty);
        for (var run = 0; run < 3; run++) {
          await token(await start());
        }
        expect(file.removals, 2, reason: 'the second one found nothing');

        await (await start()).set(_tokens, key: _key, value: 'new');
        await signOut(await start());
        expect(file.removals, 2);
      }
    });

    test(
      'nothing is deleted if the storage did not keep the session',
      () async {
        for (final pluginIsNewer in [true, false]) {
          newDevice();
          final (:newer, older: _) = await twoCopies(
            pluginIsNewer: pluginIsNewer,
          );
          final inPlugin = {...file.pluginValues};
          file.onChange = (_) {};
          await expectLater(
            token(await start()),
            throwsA(isA<OidcException>()),
          );
          expect(file.pluginValues, inPlugin);
          // The older copy goes before the newer one is stored.
          expect(
            await plaintextValues(),
            pluginIsNewer ? isEmpty : unorderedEquals(newer.values),
          );

          file.onChange = null;
          expect(await (await start()).getMany(_tokens, keys: _all), newer);
        }
      },
    );

    test('nor if it did not keep the mark that a sign-in ended the '
        'session', () async {
      file.pluginValues[_name] = 'from 0.x';
      await from2x(listed: true);
      prefs.damaged = true;
      final store = await start();
      file.onChange = (_) {};
      await store.set(_tokens, key: _key, value: 'lost').catchError((_) {});
      expect(file.pluginValues, {_name: 'from 0.x'});
    });

    test('a session of the plugin comes back with its own client registration, '
        'not with the one of an unfinished sign-in', () async {
      await SharedPreferencesAsync().setStringList(_list, [
        _key,
        _registration,
      ]);
      file.pluginValues.addAll({
        _name: 'old',
        'oidc.secureTokens.$_registration': 'old',
      });
      file.pluginTrouble = MemoryTokenFile.locked;
      final store = await start();
      await store.set(_tokens, key: _registration, value: 'new');

      // Not in the middle of the sign-in, although it could be read by then.
      file.pluginTrouble = null;
      await store.set(_tokens, key: 'nonce', value: 'n');
      expect(await store.get(_tokens, key: _registration), 'new');
      await expectLater(token(store), throwsA(isA<OidcException>()));

      // The app stops, and the sign-in can be finished.
      file.pluginTrouble = MemoryTokenFile.locked;
      final next = await start();
      expect(await next.get(_tokens, key: _registration), 'new');
      await expectLater(token(next), throwsA(isA<OidcException>()));

      file.pluginTrouble = null;
      final last = await start();
      expect(await last.get(_tokens, key: _registration), 'old');
      expect(await token(last), 'old');
    });

    test('if another copy of the app takes the session over first and renews '
        'it, the new token stays', () async {
      file.pluginValues[_name] = 'old';
      await from2x(listed: true);
      final store = await start();
      final other = await start()
        ..testAsAnotherCopy();
      var calls = 0;
      file.beforeCall = () async {
        // Both reads are done, and the change comes next.
        if (++calls == 3) {
          file.beforeCall = null;
          await other.set(_tokens, key: _key, value: 'renewed');
        }
      };
      expect(await token(store), 'renewed');
      expect(calls, 3);
      expect(await token(await start()), 'renewed');
    });

    test('two copies of the app that start at the same time both find the '
        'session', () async {
      for (final isInPlugin in [true, false]) {
        for (final beforeList in [true, false]) {
          newDevice();
          if (isInPlugin) {
            file.pluginValues[_name] = 'old';
          }
          await from2x(listed: true, plaintext: isInPlugin ? null : 'old');
          final (store, other) = (await start(), await start());
          other.testAsAnotherCopy();

          // The first one has read the content of the store by then, and goes on
          // with the list of keys or with the values of the plugin.
          Future<void> takeOver() async {
            file.beforeCall = null;
            prefs.beforeList = null;
            expect(await token(other), 'old');
          }

          var calls = 0;
          if (beforeList) {
            prefs.beforeList = takeOver;
          } else {
            file.beforeCall = () async {
              if (++calls == 2) {
                await takeOver();
              }
            };
          }
          expect(
            await token(store),
            'old',
            reason: 'in the plugin: $isInPlugin, before the list: $beforeList',
          );
          expect(prefs.beforeList ?? file.beforeCall, isNull);
        }
      }
    });

    test('a save while the storage is locked for a moment throws, or stays and '
        'costs nothing of the old session', () async {
      const old = {_key: 'old', _registration: 'old'};
      for (final key in old.keys) {
        for (var lockedAt = 0; lockedAt < 6; lockedAt++) {
          newDevice();
          await SharedPreferencesAsync().setStringList(_list, [...old.keys]);
          for (final MapEntry(:key, :value) in old.entries) {
            file.pluginValues['oidc.secureTokens.$key'] = value;
          }
          final store = await start();
          var calls = 0;
          file.beforeCall = () => file.trouble = calls++ == lockedAt
              ? MemoryTokenFile.locked
              : null;
          var isSaved = true;
          try {
            await store.set(_tokens, key: key, value: 'new');
          } on OidcException {
            isSaved = false;
          }
          file
            ..beforeCall = null
            ..trouble = null;
          for (final opened in [store, await start()]) {
            expect(await opened.getMany(_tokens, keys: _all), {
              ...old,
              if (isSaved) key: 'new',
            }, reason: '$key, locked at call $lockedAt');
          }
        }
      }
    });

    test('flutter_secure_storage is not asked without a listed key, unless the '
        'list cannot be read', () async {
      Future<void> save() async =>
          (await start()).set(_tokens, key: 'nonce', value: 'n');
      final mark = importMark('oidc.secureTokens.');

      await save();
      expect(file.pluginReads, 0);
      expect(file.values, contains(mark));

      // An empty list is from a sign-out.
      newDevice();
      file.pluginValues[_name] = 'old';
      await from2x(listed: false);
      await save();
      expect(file.pluginReads, 0);
      expect(file.pluginValues, isEmpty);

      newDevice();
      file.pluginValues[_name] = 'old';
      await SharedPreferencesAsync().setString(_list, 'not a list');
      await save();
      expect(file.pluginReads, 1);
      expect(file.values, isNot(contains(mark)));
    });

    // As on a new phone: the preferences and the plugin's values can be moved
    // to it, the store's own content can't.
    for (final (before, listed) in [
      ('no list, as after a new installation', null),
      ('signed out', false),
      ('signed in', true),
    ]) {
      test(
        'an earlier user of the plugin does not come back if the store loses '
        'its content after somebody else has signed in, $before',
        () async {
          for (final stay in [false, true]) {
            for (final first in ['nonce', _key]) {
              final reason = 'values stay: $stay, first: $first';
              newDevice();
              file
                ..keepsPluginValues = stay
                ..pluginValues[_name] = 'earlier user';
              if (listed != null) {
                await from2x(listed: listed);
              }
              if (listed ?? false) {
                await signOut(await start());
              }
              await (await start()).set(_tokens, key: first, value: 'n');
              await (await start()).set(_tokens, key: _key, value: 'new user');
              expect(await token(await start()), 'new user', reason: reason);

              file.values = {};
              for (var run = 0; run < 2; run++) {
                final store = await start();
                for (final cancels in [false, true]) {
                  if (cancels) {
                    await store.set(_tokens, key: 'nonce', value: 'n');
                    await store.remove(_tokens, key: 'nonce');
                  }
                  await expectLater(
                    token(store),
                    throwsA(isA<OidcException>()),
                    reason: '$reason, after a cancelled sign-in: $cancels',
                  );
                }
              }
              await (await start()).set(_tokens, key: _key, value: 'again');
              expect(await token(await start()), 'again', reason: reason);
            }
          }
        },
      );
    }

    test('that also goes for a session whose note could only be written at the '
        'next start', () async {
      file
        ..keepsPluginValues = true
        ..pluginValues[_name] = 'earlier user';
      await from2x(listed: false);
      prefs.failsNote = true;
      await (await start()).set(_tokens, key: _key, value: 'new user');
      expect(await SharedPreferencesAsync().getKeys(), isNot(contains(_note)));

      prefs.failsNote = false;
      expect(await token(await start()), 'new user');
      file.values = {};
      await expectLater(token(await start()), throwsA(isA<OidcException>()));
    });

    test('what else is listed can be read and saved after the store has lost '
        'its content while nobody was signed in', () async {
      await from2x(listed: true, plaintext: 'from 2.x');
      await signOut(await start());
      await (await start()).set(_tokens, key: _registration, value: 'client');

      file
        ..values = {}
        ..pluginValues['oidc.secureTokens.$_registration'] = 'earlier client';
      expect(await (await start()).getMany(_tokens, keys: _all), isEmpty);
      await (await start()).set(_tokens, key: _registration, value: 'new');
      expect(await (await start()).getMany(_tokens, keys: _all), {
        _registration: 'new',
      });
    });

    test('a sign-in over damaged content gets nothing of an older session in '
        'plaintext', () async {
      final async = SharedPreferencesAsync();
      await async.setStringList(_list, [_key, 'userInfo']);
      await async.setString(_name, 'older');
      await async.setString('oidc.secureTokens.userInfo', 'info of older');
      file.trouble = MemoryTokenFile.damaged;
      await (await start()).set(_tokens, key: _key, value: 'new');
      for (var run = 0; run < 2; run++) {
        expect(await (await start()).getMany(_tokens, keys: _all), {
          _key: 'new',
        });
      }
    });

    test('a client registration that an unfinished sign-in has stored stays '
        'when the older one can be read again', () async {
      await SharedPreferencesAsync().setStringList(_list, [_registration]);
      file
        ..pluginValues['oidc.secureTokens.$_registration'] = 'older'
        ..pluginTrouble = MemoryTokenFile.locked;
      await (await start()).set(_tokens, key: _registration, value: 'new');
      file.pluginTrouble = null;
      expect(await (await start()).get(_tokens, key: _registration), 'new');
    });

    test('plaintext that a sign-out has left and that cannot be deleted does '
        'not come back with a sign-in that breaks off', () async {
      for (var stopAt = 0; stopAt < 5; stopAt++) {
        newDevice();
        await from2x(listed: false, plaintext: 'left behind');
        prefs.failsRemove = true;
        final store = await start();
        var changes = 0;
        file.onChange = (change) =>
            changes++ >= stopAt ? throw MemoryTokenFile.locked : change();
        try {
          await store.set(_tokens, key: _key, value: 'new');
        } on OidcException {
          // Stopped.
        }
        file.onChange = null;
        expect(
          await token(await start()),
          anyOf(isNull, 'new'),
          reason: 'stopped at change $stopAt',
        );
      }
    });

    test('a session that another copy of the app takes over during a sign-in '
        'is not marked as one that nobody could read', () async {
      file
        ..pluginValues[_name] = 'from the plugin'
        ..pluginTrouble = MemoryTokenFile.locked;
      await from2x(listed: true);
      final (store, other) = (await start(), await start());
      other.testAsAnotherCopy();
      var calls = 0;
      file.beforeCall = () async {
        // After the reads of the store's own content and of the plugin.
        if (++calls == 3) {
          file
            ..beforeCall = null
            ..pluginTrouble = null;
          expect(await token(other), 'from the plugin');
        }
      };
      await store.set(_tokens, key: _key, value: 'new');
      expect(calls, 3);
      expect(file.values[importMark('oidc.secureTokens.')], '');
      expect(await token(await start()), 'new');
    });

    test('calls for different keys of a session take it over only '
        'once', () async {
      file.pluginValues[_name] = 'from the plugin';
      await from2x(listed: true);
      final store = await start();
      await Future.wait([
        token(store),
        store.set(_tokens, key: 'nonce', value: 'n'),
        store.get(_tokens, key: 'userInfo'),
      ]);
      expect(file.pluginReads, 1);
      expect(await token(await start()), 'from the plugin');
    });

    test('a damaged token in flutter_secure_storage: an older plaintext one '
        'does not take its place, and a sign-in ends that', () async {
      file
        ..pluginValues[_name] = 'damaged'
        ..damagedPluginNames = {_name};
      await from2x(listed: true, plaintext: 'older');
      for (var run = 0; run < 2; run++) {
        await expectLater(token(await start()), throwsA(isA<OidcException>()));
        expect(await plaintextValues(), contains('older'));
      }

      await (await start()).set(_tokens, key: _key, value: 'new');
      for (var run = 0; run < 2; run++) {
        expect(await token(await start()), 'new');
      }
      expect(file.pluginValues, isEmpty);
    });

    test('a damaged token that is not listed does not stop other '
        'reads', () async {
      const name = 'oidc.secureTokens.$_registration';
      file
        ..pluginValues.addAll({_name: 'damaged', name: 'client'})
        ..damagedPluginNames = {_name};
      await SharedPreferencesAsync().setStringList(_list, [
        _registration,
        'userInfo',
      ]);
      for (var run = 0; run < 2; run++) {
        final found = await (await start()).getMany(_tokens, keys: _all);
        expect(found, {_registration: 'client'});
      }
      expect(file.pluginValues, isEmpty);
    });

    test('a new app leaves what flutter_secure_storage has under the same '
        'names alone, because another app can share it', () async {
      final changes = <String, Future<void> Function(OidcDefaultStore)>{
        'saves a nonce': (store) =>
            store.set(_tokens, key: 'nonce', value: 'n'),
        'signs in': (store) => store.set(_tokens, key: _key, value: 'new'),
        'signs out': (store) => store.remove(_tokens, key: _key),
      };
      for (final MapEntry(key: name, value: change) in changes.entries) {
        newDevice();
        file.pluginValues[_name] = 'of another app';
        await change(await start());
        for (var run = 0; run < 2; run++) {
          final store = await start();
          expect(
            await token(store),
            name == 'signs in' ? 'new' : isNull,
            reason: name,
          );
          await store.set(_tokens, key: 'nonce', value: 'n');
        }
        await signOut(await start());
        expect((file.pluginReads, file.removals), (0, 0), reason: name);
        expect(file.pluginValues, {_name: 'of another app'}, reason: name);
      }
    });

    test('a plaintext session is used although the values of the plugin are '
        'damaged for good', () async {
      file
        ..pluginValues[_name] = 'damaged'
        ..pluginTrouble = MemoryTokenFile.damaged;
      await from2x(listed: true, plaintext: 'from 2.x');
      for (var run = 0; run < 2; run++) {
        expect(await token(await start()), 'from 2.x');
        expect(file.pluginValues, isEmpty);
        expect(await plaintextValues(), isEmpty);
      }
    });

    test('a manager whose id contains secureTokens keeps its own '
        'values', () async {
      const id = 'secureTokens';
      const other = 'oidc.$id.secureTokens.$_key';
      file.pluginValues.addAll({_name: 'first', other: 'second'});
      await from2x(listed: true);
      await SharedPreferencesAsync().setStringList(
        'oidc.$id.keys.secureTokens',
        [_key],
      );

      final store = await start();
      expect(await token(store), 'first');
      await signOut(store);
      expect(file.pluginValues, {other: 'second'});
      expect(await token(store, managerId: id), 'second');
      expect(await token(await start(), managerId: id), 'second');
      expect(file.pluginValues, isEmpty);
    });

    test('a sign-in works although the older copy, in plaintext, can never be '
        'deleted, and a sign-out before it throws and loses nothing', () async {
      final (:newer, older: _) = await twoCopies(pluginIsNewer: true);
      prefs.failsRemove = true;
      final before = {...file.pluginValues};

      final store = await start();
      await expectLater(token(store), throwsA(isA<OidcException>()));
      await expectLater(signOut(store), throwsA(isA<OidcException>()));
      expect(file.values, isEmpty);
      expect(file.pluginValues, before);

      // Something for the sign-in first. A sign-in that ends here costs nothing.
      await store.set(_tokens, key: 'nonce', value: 'n');
      expect(await store.get(_tokens, key: 'nonce'), 'n');
      expect(file.pluginValues, before);
      await expectLater(token(await start()), throwsA(isA<OidcException>()));

      final session = {for (final key in _session) key: 'new'};
      await store.setMany(_tokens, values: session);
      for (var run = 0; run < 2; run++) {
        expect(await (await start()).getMany(_tokens, keys: _all), session);
      }
      expect(newer.values, isNot(contains('new')));
    });

    test('a sign-in works although plaintext that a sign-out left behind can '
        'never be deleted', () async {
      final async = SharedPreferencesAsync();
      await async.setStringList(_list, []);
      for (final key in {..._session, 'nonce'}) {
        await async.setString('oidc.secureTokens.$key', 'left behind');
      }
      prefs.failsRemove = true;

      final store = await start();
      expect(await store.getMany(_tokens, keys: _all), isEmpty);
      await store.set(_tokens, key: 'nonce', value: 'n');
      await store.set(_tokens, key: _key, value: 'new');
      for (var run = 0; run < 2; run++) {
        expect(await (await start()).getMany(_tokens, keys: _all), {
          _key: 'new',
        });
      }
    });

    test('removing something else than the token leaves the old values '
        'alone', () async {
      file.pluginValues[_name] = 'from 0.x';
      await from2x(listed: true);
      file.pluginRemovalTrouble = MemoryTokenFile.locked;
      final store = await start();
      await token(store);

      file.pluginRemovalTrouble = null;
      await store.remove(_tokens, key: 'nonce');
      expect(file.pluginValues, hasLength(1));
      expect(await token(store), 'from 0.x');
    });
  });

  // Some systems hide what is in a locked keychain or keyring and report no
  // error.
  group('a token that is listed but nowhere', () {
    final throwsException = throwsA(isA<OidcException>());
    final newSession = {for (final key in _session) key: 'new'};
    late Map<String, String> old;

    /// A start of the app while the plugin hides [old].
    Future<OidcDefaultStore> startHidden() async {
      newDevice();
      old = _savedAt(DateTime.utc(2026), 'old');
      await SharedPreferencesAsync().setStringList(_list, [..._all]);
      return start();
    }

    void show() => file.pluginValues.addAll({
      for (final MapEntry(:key, :value) in old.entries)
        'oidc.secureTokens.$key': value,
    });

    Future<Map<String, String>> all(OidcDefaultStore store) =>
        store.getMany(_tokens, keys: _all);

    test('is not signed out: reads throw and change nothing, and the session '
        'is back once it shows again', () async {
      for (final sameRun in [true, false]) {
        var store = await startHidden();
        const plaintext = 'oidc.secureTokens.userInfo';
        await SharedPreferencesAsync().setString(plaintext, 'left behind');
        final before = await SharedPreferencesAsync().getAll();
        for (var run = 0; run < 2; run++) {
          await expectLater(token(store), throwsException);
          await expectLater(all(store), throwsException);
          expect(file.values, isEmpty);
          expect(await SharedPreferencesAsync().getAll(), {
            ...before,
            // The second start has looked for tokens of users who signed out.
            if (run == 1 && !sameRun) 'oidc.__oidc_legacy_tokens_removed': true,
          });
          store = sameRun ? store : await start();
        }

        show();
        expect(await all(store), old);
        expect(await all(await start()), old);
      }
    });

    test('is over for good after a sign-in or a sign-out', () async {
      for (final signsIn in [true, false]) {
        final store = await startHidden();
        await (signsIn
            ? store.setMany(_tokens, values: newSession)
            : signOut(store));
        final left = signsIn ? newSession : isEmpty;
        expect(await all(store), left);

        show();
        for (var run = 0; run < 3; run++) {
          expect(await all(await start()), left);
          expect(file.pluginValues, isEmpty);
        }
        expect(
          await store.getAllKeys(_tokens),
          signsIn ? containsAll(_session) : isEmpty,
        );
      }
    });

    test('is not over after a sign-in that stops before its token, which can '
        'still be finished', () async {
      const secrets = {'nonce': 'n', 'code_verifier.s': 'v'};
      for (final finishes in [true, false]) {
        final store = await startHidden();
        for (final MapEntry(:key, :value) in secrets.entries) {
          await store.set(_tokens, key: key, value: value);
        }
        final next = await start();
        for (final opened in [store, next]) {
          expect(
            await opened.getMany(_tokens, keys: secrets.keys.toSet()),
            secrets,
          );
          await expectLater(token(opened), throwsException);
        }

        if (finishes) {
          await next.setMany(_tokens, values: newSession);
        }
        show();
        for (var run = 0; run < 2; run++) {
          expect(await all(await start()), finishes ? newSession : old);
        }
      }
    });

    test('because it is damaged for good: a sign-in or a sign-out works and '
        'ends it', () async {
      for (final signsIn in [true, false]) {
        final store = await startHidden();
        show();
        file.pluginTrouble = MemoryTokenFile.damaged;
        for (final opened in [store, await start()]) {
          await expectLater(token(opened), throwsException);
        }
        await (signsIn
            ? store.setMany(_tokens, values: newSession)
            : signOut(store));
        for (final opened in [store, await start(), await start()]) {
          expect(await all(opened), signsIn ? newSession : isEmpty);
        }
        expect(file.pluginValues, isEmpty);
      }
    });

    test('after a backup without the tokens was restored: a sign-in or a '
        'sign-out ends it', () async {
      for (final signsIn in [true, false]) {
        newDevice();
        await (await start()).setMany(_tokens, values: newSession);
        file = MemoryTokenFile();
        final store = await start();
        await expectLater(token(store), throwsException);

        await (signsIn
            ? store.set(_tokens, key: _key, value: 'newer')
            : signOut(store));
        for (var run = 0; run < 2; run++) {
          expect(await token(await start()), signsIn ? 'newer' : isNull);
        }
      }
    });

    test("in the store's own storage, which shows it again later", () async {
      await (await start()).setMany(_tokens, values: newSession);
      final hidden = file.values;
      file.values = {};
      final store = await start();
      await expectLater(token(store), throwsException);
      expect(file.values, isEmpty);

      file.values = hidden;
      expect(await all(store), newSession);
    });
  });
}
