// What the default constructor does while its own storage works, is locked or is
// damaged, and the storage of an app that takes its place. The web never reaches
// these paths; maps stand in for the storage.
@TestOn('vm')
library;

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:logging/logging.dart';
import 'package:oidc_core/oidc_core.dart';
import 'package:oidc_default_store/oidc_default_store.dart';
import 'package:oidc_default_store/src/token_file.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:shared_preferences_platform_interface/in_memory_shared_preferences_async.dart';
import 'package:shared_preferences_platform_interface/shared_preferences_async_platform_interface.dart';

import 'support/map_secure_storage.dart';
import 'support/memory_token_file.dart';

const _tokens = OidcStoreNamespace.secureTokens;

String _name(String key) => 'oidc.secureTokens.$key';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  late MemoryTokenFile file;
  late SharedPreferencesAsync prefs;
  late List<LogRecord> records;

  setUp(() {
    file = MemoryTokenFile();
    SharedPreferencesAsyncPlatform.instance =
        InMemorySharedPreferencesAsync.empty();
    SharedPreferences.setMockInitialValues({});
    prefs = SharedPreferencesAsync();
    records = [];
    final subscription = Logger.root.onRecord.listen(records.add);
    addTearDown(subscription.cancel);
  });

  Future<OidcDefaultStore> start([OidcSecureStorage? storage]) async {
    final store = OidcDefaultStore(secureStorageInstance: storage)
      ..testTokenFile = file;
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

  Matcher throwsNaming(String text) => throwsA(
    isA<OidcException>().having((e) => e.message, 'message', contains(text)),
  );

  test('tokens are in the storage, and not in shared_preferences', () async {
    final store = await start();
    await signIn(store);
    expect(file.tokens, {
      _name('currentToken'): 'session',
      _name('userInfo'): 'session',
    });
    final inPrefs = await prefs.getAll();
    expect(inPrefs.values, isNot(contains('session')));
    expect(inPrefs['oidc.keys.secureTokens'], ['currentToken', 'userInfo']);
    expect(await token(await start()), 'session');
  });

  test('a new user causes one change per write, and no read changes '
      'anything', () async {
    final changes = <Map<String, String>>[];
    file.onChange = (change) {
      change();
      changes.add({...file.values});
    };
    final store = await start();
    expect(await token(store), isNull);
    expect(changes, isEmpty);

    await signIn(store);
    expect(
      changes,
      hasLength(2),
      reason: 'the marks that there is nothing old, and the values',
    );
    await signIn(store, 'renewed');
    expect(changes, hasLength(3));
    expect(await token(await start()), 'renewed');
    expect(changes, hasLength(3));
  });

  test('a refresh that throws although a change was stored leaves a whole '
      'session', () async {
    const keys = {'currentToken', 'userInfo'};
    for (final (n, left) in [(0, 'from 2.x'), (2, 'renewed')]) {
      file = MemoryTokenFile();
      await prefs.clear();
      await prefs.setStringList('oidc.keys.secureTokens', [...keys]);
      for (final key in keys) {
        await prefs.setString(_name(key), 'from 2.x');
      }
      var changes = 0;
      file.onChange = (change) {
        change();
        if (changes++ == n) {
          throw MemoryTokenFile.locked;
        }
      };
      await expectLater(
        signIn(await start(), 'renewed'),
        throwsNaming('write the tokens'),
      );

      file.onChange = null;
      expect(await (await start()).getMany(_tokens, keys: keys), {
        for (final key in keys) key: left,
      });
    }
  });

  group('while the storage is locked', () {
    test('a read throws, names the causes, and keeps the session', () async {
      await signIn(await start());
      final store = await start();
      file.trouble = MemoryTokenFile.locked;

      for (final cause in [
        'macOsDataProtectionKeychain: false',
        'Keychain Sharing',
        'libsecret',
        'Keystore',
        'on Windows',
        'OidcDefaultStore.insecure()',
      ]) {
        await expectLater(token(store), throwsNaming(cause));
      }

      file.trouble = null;
      expect(await token(store), 'session', reason: 'later in the same run');
      expect(await token(await start()), 'session', reason: 'next start');
    });

    test('a write throws and keeps the session', () async {
      await signIn(await start());
      final store = await start();
      file.trouble = MemoryTokenFile.locked;

      await expectLater(signIn(store, 'new'), throwsNaming('write the tokens'));

      file.trouble = null;
      expect(await token(await start()), 'session');
    });

    test('a removal throws, and can be repeated', () async {
      await signIn(await start());
      final store = await start();
      file.trouble = MemoryTokenFile.locked;

      await expectLater(
        store.removeMany(_tokens, keys: {'currentToken', 'userInfo'}),
        throwsA(isA<OidcException>()),
      );
      expect(file.tokens, hasLength(2));

      file.trouble = null;
      await store.removeMany(_tokens, keys: await store.getAllKeys(_tokens));
      expect(file.tokens, isEmpty);
    });
  });

  group('damaged storage', () {
    test('does not block the next sign-in, which starts over and logs '
        'that', () async {
      await signIn(await start());
      file.trouble = MemoryTokenFile.damaged;

      final store = await start();
      await expectLater(token(store), throwsA(isA<OidcException>()));
      expect(file.tokens, hasLength(2), reason: 'reads delete none');
      expect(records, isEmpty);

      await signIn(store, 'new session');

      expect(records.single.level, Level.WARNING);
      expect(records.single.message, contains('started over'));
      expect(await token(await start()), 'new session');
    });

    test('makes a removal throw', () async {
      await signIn(await start());
      file.trouble = MemoryTokenFile.damaged;
      final store = await start();
      await expectLater(
        store.removeMany(_tokens, keys: await store.getAllKeys(_tokens)),
        throwsA(isA<OidcException>()),
      );
      expect(file.tokens, hasLength(2));
    });

    test('is not started over by a read that takes old tokens '
        'over', () async {
      await prefs.setStringList('oidc.keys.secureTokens', ['currentToken']);
      await prefs.setString(_name('currentToken'), 'plaintext');
      final store = await start();
      expect(await token(store), 'plaintext');
      await store.remove(_tokens, key: 'nonce');
      expect(file.mayStartOver, 0);
    });
  });

  test('each store in a unit test keeps its tokens in memory, and a log names '
      'OidcMemoryStore', () async {
    final stores = [OidcDefaultStore(), OidcDefaultStore.secure()];
    for (final store in stores) {
      await store.init();
      expect(await token(store), isNull);
      await signIn(store);
      expect(await token(store), 'session');
      await store.removeMany(_tokens, keys: await store.getAllKeys(_tokens));
      expect(await token(store), isNull);
    }
    expect(records.map((r) => r.level), [Level.INFO, Level.INFO]);
    expect(
      records.map((r) => r.message),
      everyElement(contains('OidcMemoryStore')),
    );
    expect((await prefs.getAll()).values, isNot(contains('session')));
    expect(
      (await prefs.getKeys()).where((name) => name.contains('taken over')),
      isEmpty,
    );
  });

  group('while a content that was set aside cannot be read', () {
    const keys = {'currentToken', 'userInfo'};
    late OidcDefaultStore store;

    Future<Map<String, String>> session(OidcDefaultStore store, String id) =>
        store.getMany(_tokens, keys: keys, managerId: id);

    Future<void> save(String id, String user, [OidcDefaultStore? by]) =>
        (by ?? store).setMany(
          _tokens,
          values: {for (final key in keys) key: user},
          managerId: id,
        );

    Future<void> signOut(String id) async => store.removeMany(
      _tokens,
      keys: await store.getAllKeys(_tokens, managerId: id),
      managerId: id,
    );

    final throwsException = throwsA(isA<OidcException>());

    /// Two managers are signed in, then the content is damaged and the first
    /// one refreshes its token, also in the run in which that happens.
    Future<void> refreshOneOfTwo({required bool sameRun}) async {
      store = await start();
      await save('a', 'a1');
      await store.set(_tokens, key: 'extra', value: 'a1', managerId: 'a');
      await save('b', 'b1');
      file.trouble = MemoryTokenFile.damaged;
      if (!sameRun) {
        store = await start();
      }
      await store.set(
        _tokens,
        key: 'currentToken',
        value: 'a2',
        managerId: 'a',
      );
      if (!sameRun) {
        store = await start();
      }
    }

    for (final sameRun in [true, false]) {
      final when = sameRun ? 'in the same run' : 'at the next start';

      test('the manager that refreshed keeps the new token, and the other one '
          'is signed in again once it can be read, $when', () async {
        await refreshOneOfTwo(sameRun: sameRun);
        expect(await session(store, 'a'), {'currentToken': 'a2'});
        await expectLater(session(store, 'b'), throwsException);
        expect(records.last.message, contains('started over'));

        file.canReadSetAside = true;
        for (var run = 0; run < 2; run++) {
          expect(await session(store, 'a'), {'currentToken': 'a2'});
          expect(await session(store, 'b'), {for (final k in keys) k: 'b1'});
          store = await start();
        }

        // The next change stores both, and nothing is kept aside any more.
        await save('a', 'a3');
        expect(file.setAside, isEmpty);
        expect(file.values.keys, isNot(contains(TokenFile.startedOver)));
        expect(await session(await start(), 'a'), {
          for (final k in keys) k: 'a3',
        });
        expect(await session(await start(), 'b'), {
          for (final k in keys) k: 'b1',
        });
      });

      test(
        'nothing of a session comes back after its sign-out, $when',
        () async {
          for (final signsOut in ['a', 'b']) {
            file = MemoryTokenFile();
            await refreshOneOfTwo(sameRun: sameRun);
            await signOut(signsOut);
            expect(await session(store, signsOut), isEmpty);

            file.canReadSetAside = true;
            store = await start();
            expect(
              await store.getMany(
                _tokens,
                keys: {...keys, 'extra'},
                managerId: signsOut,
              ),
              isEmpty,
            );
            expect(
              (await session(
                store,
                signsOut == 'a' ? 'b' : 'a',
              ))['currentToken'],
              signsOut == 'a' ? 'b1' : 'a2',
            );
          }
        },
      );

      test('the other manager can sign in, and keeps that session, '
          '$when', () async {
        await refreshOneOfTwo(sameRun: sameRun);
        await store.set(_tokens, key: 'nonce', value: 'n', managerId: 'b');
        await store.set(
          _tokens,
          key: 'currentToken',
          value: 'b2',
          managerId: 'b',
        );
        for (final canRead in [false, true]) {
          file.canReadSetAside = canRead;
          store = await start();
          expect(await session(store, 'a'), {'currentToken': 'a2'});
          expect(await session(store, 'b'), {'currentToken': 'b2'});
        }
      });
    }

    test('a sign-in that is not finished can be finished after a restart, and '
        'costs no session', () async {
      store = await start();
      await save('a', 'a1');
      file.trouble = MemoryTokenFile.damaged;
      store = await start();
      await store.set(_tokens, key: 'nonce', value: 'n', managerId: 'a');

      // The user can also cancel it. Nobody is signed out by that.
      for (final opened in [store, store = await start()]) {
        expect(await opened.get(_tokens, key: 'nonce', managerId: 'a'), 'n');
        await expectLater(session(opened, 'a'), throwsException);
      }

      file.canReadSetAside = true;
      expect(await session(store, 'a'), {for (final k in keys) k: 'a1'});
    });

    test('a new token keeps the client registration it was made with, although '
        'the earlier session can be read again just before it is '
        'saved', () async {
      const client = 'client_registration.https://op.example.com';
      Future<String?> registration() async =>
          (await start()).get(_tokens, key: client, managerId: 'a');

      // Whether the app is started again between the two.
      for (final restarts in [true, false]) {
        file = MemoryTokenFile();
        store = await start();
        await store.set(_tokens, key: client, value: 'old', managerId: 'a');
        await save('a', 'a1');
        file.trouble = MemoryTokenFile.damaged;
        store = await start();
        await store.set(_tokens, key: client, value: 'new', managerId: 'a');
        if (restarts) {
          store = await start();
          expect(await store.get(_tokens, key: client, managerId: 'a'), 'new');
        }

        file.canReadSetAside = true;
        // Something else that is saved meanwhile stores the earlier session.
        await store.set(_tokens, key: 'nonce', value: 'n');
        await save('a', 'a2');
        expect(await registration(), 'new');
        expect(await session(await start(), 'a'), {
          for (final k in keys) k: 'a2',
        });
      }
    });

    test('a session that can be read again keeps its client registration when '
        'its token is renewed', () async {
      const client = 'client_registration.https://op.example.com';
      store = await start();
      await store.set(_tokens, key: client, value: 'a', managerId: 'a');
      await save('a', 'a1');
      file.trouble = MemoryTokenFile.damaged;
      await (await start()).set(_tokens, key: 'nonce', value: 'n');

      file.canReadSetAside = true;
      store = await start();
      expect(await session(store, 'a'), {for (final k in keys) k: 'a1'});
      await save('a', 'a2');
      expect(await store.get(_tokens, key: client, managerId: 'a'), 'a');
    });

    test('a client registration that was removed does not come back with the '
        'next token', () async {
      const client = 'client_registration.https://op.example.com';
      for (final byAnotherCopy in [false, true]) {
        store = await start();
        await store.set(_tokens, key: client, value: 'a', managerId: 'a');
        final remover = byAnotherCopy ? await start() : store;
        await remover.remove(_tokens, key: client, managerId: 'a');
        if (byAnotherCopy) {
          expect(await store.get(_tokens, key: client, managerId: 'a'), isNull);
        }
        await save('a', 'a1');
        expect(await store.get(_tokens, key: client, managerId: 'a'), isNull);
      }
    });

    test('an older session in flutter_secure_storage does not take the place '
        'of one that may be in there', () async {
      file
        ..keepsPluginValues = true
        ..pluginValues['oidc.b.secureTokens.currentToken'] = 'older';
      await refreshOneOfTwo(sameRun: false);
      await expectLater(session(store, 'b'), throwsException);

      file.canReadSetAside = true;
      expect(await session(await start(), 'b'), {
        for (final k in keys) k: 'b1',
      });
    });

    test('a manager without a session has none', () async {
      await refreshOneOfTwo(sameRun: false);
      expect(await session(store, 'new'), isEmpty);
    });

    test('what is damaged later is set aside too, and both come '
        'back', () async {
      await refreshOneOfTwo(sameRun: false);
      await save('c', 'c1');
      file.trouble = MemoryTokenFile.damaged;
      store = await start();
      await save('d', 'd1');
      for (final id in ['a', 'b', 'c']) {
        await expectLater(session(store, id), throwsException);
      }

      file.canReadSetAside = true;
      store = await start();
      expect(
        [
          for (final id in ['a', 'b', 'c', 'd'])
            (await session(store, id))['currentToken'],
        ],
        ['a2', 'b1', 'c1', 'd1'],
      );
    });
  });

  group('the storage of an app', () {
    test('has the names of 2.x, and the own one stays unused', () async {
      final app = MapSecureStorage({_name('currentToken'): 'from 2.x'});
      final store = await start(app);
      expect(await token(store), 'from 2.x');
      await signIn(store);
      expect(app.values, {
        _name('currentToken'): 'session',
        _name('userInfo'): 'session',
      });
      await store.removeMany(_tokens, keys: await store.getAllKeys(_tokens));
      expect(app.values, isEmpty);
      expect(file.values, isEmpty);
    });

    test('gets a call that fails only once, and its error does not name '
        'platforms', () async {
      final app = MapSecureStorage();
      final store = await start(app);
      final error = PlatformException(code: 'locked');
      app
        ..readError = error
        ..writeError = error
        ..deleteError = error;

      final calls = <String, Future<void> Function()>{
        'read': () => token(store),
        'write': () => store.set(_tokens, key: 'nonce', value: 'secret'),
        'remove': () => store.remove(_tokens, key: 'nonce'),
      };
      for (final MapEntry(key: name, value: call) in calls.entries) {
        app.calls = 0;
        await expectLater(
          call(),
          throwsA(
            isA<OidcException>()
                .having(
                  (e) => e.message,
                  'message',
                  allOf(
                    contains('secureStorageInstance'),
                    contains(name),
                    isNot(contains('macOS')),
                    isNot(contains('secret')),
                  ),
                )
                .having((e) => e.internalException, 'cause', same(error)),
          ),
        );
        expect(app.calls, 1);
      }
    });
  });
}
