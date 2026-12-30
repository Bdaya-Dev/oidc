// What the first start with the store's own token file on Windows does with the
// tokens of older versions. The real flutter_secure_storage plugin writes them.
@TestOn('windows')
library;

import 'dart:async';
import 'dart:io';

import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:logging/logging.dart';
import 'package:oidc_core/oidc_core.dart';
import 'package:oidc_default_store/oidc_default_store.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'windows_app.dart';

const _tokens = OidcStoreNamespace.secureTokens;

void main() {
  const prefs = SharedPreferencesAsync.new;
  late WindowsApp app;

  setUp(() => app = WindowsApp());

  Future<Map<String, String>> session(
    OidcDefaultStore store, {
    String? managerId,
  }) => store.getMany(
    _tokens,
    keys: {'currentToken', 'userInfo'},
    managerId: managerId,
  );

  /// A session that a version up to 0.4.0+3 stored: tokens in the plugin's
  /// file, the key list in the legacy preferences.
  Future<void> signInWithOldVersion({
    String scope = 'oidc.',
    String token = 'old',
  }) async {
    const plugin = FlutterSecureStorage();
    await plugin.write(key: '${scope}secureTokens.currentToken', value: token);
    await plugin.write(key: '${scope}secureTokens.userInfo', value: 'old');
    final legacy = await SharedPreferences.getInstance();
    await legacy.setStringList('${scope}keys.secureTokens', [
      'currentToken',
      'userInfo',
    ]);
  }

  const old = {'currentToken': 'old', 'userInfo': 'old'};

  /// A session that a version from 0.5.0 to 2.0.0 stored. Its keys are listed
  /// already.
  Future<void> signInWithPlaintext(
    String token, {
    String scope = 'oidc.',
  }) async {
    await prefs().setString('${scope}secureTokens.currentToken', token);
    await prefs().setString('${scope}secureTokens.userInfo', 'plaintext');
  }

  Future<Map<String, Object?>> plaintextTokens() async => {
    for (final MapEntry(:key, :value) in (await prefs().getAll()).entries)
      if (key.contains('secureTokens.')) key: value,
  };

  test('a user who signed in with 0.4.0 or older stays signed in, and the '
      "plugin's file is not changed", () async {
    await signInWithOldVersion();
    await const FlutterSecureStorage().write(key: 'of the app', value: 'x');
    final before = app.pluginFile.readAsBytesSync();

    expect(await session(await app.start()), old);
    expect(app.pluginFile.readAsBytesSync(), before);

    // The tokens are in the new file now.
    app.pluginFile.deleteSync();
    expect(await session(await app.start()), old);
  });

  test('every manager keeps its session, also if one writes first', () async {
    await signInWithOldVersion();
    await signInWithOldVersion(scope: 'oidc.second.');
    final store = await app.start();
    await store.set(_tokens, key: 'nonce', value: 'n');
    expect(await session(store), old);
    expect(await session(store, managerId: 'second'), old);
  });

  test('a session that was signed out in a version between does not come '
      'back', () async {
    await signInWithOldVersion();
    // What a sign-out in 2.x leaves behind, if the app passed no storage.
    final legacy = await SharedPreferences.getInstance();
    await legacy.setStringList('oidc.keys.secureTokens', []);

    final store = await app.start();
    expect(await session(store), isEmpty);
    await store.set(_tokens, key: 'nonce', value: 'n');
    expect(await session(store), isEmpty);
    expect(await session(await app.start()), isEmpty);
  });

  test('nor does it after a sign-in that ends before its tokens are '
      'stored', () async {
    await signInWithOldVersion();
    final legacy = await SharedPreferences.getInstance();
    await legacy.setStringList('oidc.keys.secureTokens', []);

    final store = await app.start();
    app.prefs.stopsAfterList = true;
    await expectLater(
      store.set(_tokens, key: 'currentToken', value: 'new'),
      throwsA(isA<ProcessException>()),
    );
    expect(await store.getAllKeys(_tokens), {'currentToken'});
    expect(await session(await app.start()), isEmpty);
  });

  test('a sign-in that ends right after its key is listed stores only its own '
      'session, also while the older preferences cannot be marked as '
      'copied', () async {
    await signInWithPlaintext('old');
    await prefs().setStringList('oidc.keys.secureTokens', []);
    app.prefs.refusesBools = true;

    final store = await app.start();
    app.prefs.stopsAfterList = true;
    await expectLater(
      store.set(_tokens, key: 'currentToken', value: 'new'),
      throwsA(isA<ProcessException>()),
    );
    app.prefs.refusesBools = false;
    expect(await session(await app.start()), {'currentToken': 'new'});
  });

  test("a client registration that is stored while the plugin's file is locked "
      'is there at the next start, even if the app stops right after its key is '
      'listed', () async {
    const registration = 'clientRegistration';
    await const FlutterSecureStorage().write(
      key: 'oidc.secureTokens.$registration',
      value: 'old',
    );
    final other = app.pluginFile.openSync(mode: FileMode.append)..lockSync();
    final store = await app.start();
    app.prefs.stopsAfterList = true;
    await expectLater(
      store.set(_tokens, key: registration, value: 'new'),
      throwsA(isA<ProcessException>()),
    );
    other.closeSync();
    expect(await (await app.start()).get(_tokens, key: registration), 'new');
  });

  test('a call that finishes the copy from the older preferences while the '
      "plugin's file is imported does not cost the session", () async {
    await signInWithOldVersion();
    app.prefs.olderIsUnreadable = true;
    final store = await app.start();
    var isFinished = false;
    app.prefs.afterList = () async {
      app.prefs.olderIsUnreadable = false;
      await store.getAllKeys(OidcStoreNamespace.state);
      isFinished = true;
    };
    await store.set(_tokens, key: 'nonce', value: 'n');
    expect(isFinished, isTrue);
    // After such a write, the import waits for the next start.
    expect(await session(await app.start()), old);
  });

  test('a sign-in that is given up while the older preferences cannot be read '
      'does not cost the session', () async {
    for (final isPlaintext in [false, true]) {
      app = WindowsApp();
      if (isPlaintext) {
        final legacy = await SharedPreferences.getInstance();
        await legacy.setString('oidc.secureTokens.currentToken', 'old');
        await legacy.setString('oidc.secureTokens.userInfo', 'old');
        await legacy.setStringList('oidc.keys.secureTokens', [...old.keys]);
      } else {
        await signInWithOldVersion();
      }
      app.prefs.olderIsUnreadable = true;
      final store = await app.start();
      await store.set(_tokens, key: 'nonce', value: 'n');
      await store.remove(_tokens, key: 'nonce');
      expect(await session(store), isEmpty);

      app.prefs.olderIsUnreadable = false;
      final next = await app.start();
      expect(await session(next), old);
      expect(await next.getAllKeys(_tokens), old.keys);
    }
  });

  test('while shared_preferences cannot be read, nothing is '
      'decided', () async {
    await signInWithOldVersion();
    await app.start();
    app.prefs.damaged = true;
    expect(await session(await app.start()), isEmpty);
    expect(app.tokenFile.existsSync(), isFalse);

    app.prefs.damaged = false;
    expect(await session(await app.start()), old);
  });

  test('a key list that cannot be read keeps only its own session '
      'waiting', () async {
    for (final writesFirst in [false, true]) {
      app = WindowsApp();
      await signInWithOldVersion();
      await signInWithPlaintext('plaintext');
      await signInWithOldVersion(scope: 'oidc.second.');
      await app.start();
      await prefs().setInt('oidc.second.keys.secureTokens', 1);

      for (var run = 0; run < 2; run++) {
        final store = await app.start();
        expect(await session(store, managerId: 'second'), isEmpty);
        if (writesFirst) {
          await store.set(_tokens, key: 'nonce', value: 'n');
        }
        expect(await session(store), {
          'currentToken': 'plaintext',
          'userInfo': 'plaintext',
        });
      }

      await prefs().setStringList('oidc.second.keys.secureTokens', [
        'currentToken',
        'userInfo',
      ]);
      expect(await session(await app.start(), managerId: 'second'), old);
    }
  });

  group('two stored copies of a session:', () {
    const older = '{"expiresInReferenceDate":"2026-01-01T00:00:00.000Z"}';
    const newer = '{"expiresInReferenceDate":"2026-02-01T00:00:00.000Z"}';
    const newerInPlugin = {'currentToken': newer, 'userInfo': 'old'};
    const newerInPlaintext = {'currentToken': newer, 'userInfo': 'plaintext'};

    /// Adds values that outlive a session, as a client registration does: one to
    /// both copies, and one to each of them alone.
    Future<void> addLastingValues() async {
      const plugin = FlutterSecureStorage();
      await plugin.write(key: 'oidc.secureTokens.both', value: 'old');
      await plugin.write(key: 'oidc.secureTokens.in plugin', value: 'old');
      await prefs().setString('oidc.secureTokens.both', 'plaintext');
      await prefs().setString('oidc.secureTokens.in prefs', 'plaintext');
      final legacy = await SharedPreferences.getInstance();
      await legacy.setStringList('oidc.keys.secureTokens', [
        'currentToken',
        'userInfo',
        'both',
        'in plugin',
        'in prefs',
      ]);
    }

    Future<void> expectLastingValues(
      OidcDefaultStore store, {
      required bool pluginIsNewer,
    }) async => expect(
      await store.getMany(_tokens, keys: {'both', 'in plugin', 'in prefs'}),
      {
        'both': pluginIsNewer ? 'old' : 'plaintext',
        'in plugin': 'old',
        'in prefs': 'plaintext',
      },
    );

    test('the newer one stays, for each manager and whether a read or a write '
        'comes first', () async {
      for (final writesFirst in [false, true]) {
        app = WindowsApp();
        await signInWithOldVersion(token: newer);
        await signInWithPlaintext(older);
        await signInWithOldVersion(scope: 'oidc.second.', token: older);
        await signInWithPlaintext(newer, scope: 'oidc.second.');
        final pluginFile = app.pluginFile.readAsBytesSync();

        for (var run = 0; run < 2; run++) {
          final store = await app.start();
          if (writesFirst) {
            await store.set(_tokens, key: 'nonce', value: 'n');
          }
          expect(await session(store), newerInPlugin);
          expect(await session(store, managerId: 'second'), newerInPlaintext);
          expect(await plaintextTokens(), isEmpty);
          expect(app.pluginFile.readAsBytesSync(), pluginFile);
        }
      }
    });

    test('they are never mixed, whichever key is read first', () async {
      for (final pluginIsNewer in [true, false]) {
        for (final first in ['currentToken', 'userInfo']) {
          app = WindowsApp();
          await signInWithOldVersion(token: pluginIsNewer ? newer : older);
          await signInWithPlaintext(pluginIsNewer ? older : newer);
          // The newer copy has no user info.
          const userInfo = 'oidc.secureTokens.userInfo';
          await (pluginIsNewer
              ? const FlutterSecureStorage().delete(key: userInfo)
              : prefs().remove(userInfo));

          final store = await app.start();
          await store.get(_tokens, key: first);
          expect(await session(store), {'currentToken': newer});
          expect(await plaintextTokens(), isEmpty);
        }
      }
    });

    test('without a date on both, or with the same one, the plaintext copy '
        'stays', () async {
      for (final (inPlugin, inPlaintext) in [
        ('old', 'new'),
        (newer, 'new'),
        ('old', newer),
        (newer, newer),
      ]) {
        app = WindowsApp();
        await signInWithOldVersion(token: inPlugin);
        await signInWithPlaintext(inPlaintext);
        for (var run = 0; run < 2; run++) {
          expect(await session(await app.start()), {
            'currentToken': inPlaintext,
            'userInfo': 'plaintext',
          });
          expect(await plaintextTokens(), isEmpty);
        }
      }
    });

    test('a value that outlives a session, such as a client registration, is '
        'not lost if only the older one has it', () async {
      for (final pluginIsNewer in [true, false]) {
        app = WindowsApp();
        await signInWithOldVersion(token: pluginIsNewer ? newer : older);
        await signInWithPlaintext(pluginIsNewer ? older : newer);
        await addLastingValues();

        final store = await app.start();
        await expectLastingValues(store, pluginIsNewer: pluginIsNewer);
        expect(
          await session(store),
          pluginIsNewer ? newerInPlugin : newerInPlaintext,
        );
        expect(await plaintextTokens(), isEmpty);
      }
    });

    test('without a token on both sides, a value comes from plaintext, or else '
        "from the plugin's file", () async {
      const plugin = FlutterSecureStorage();
      await plugin.write(key: 'oidc.secureTokens.both', value: 'old');
      await plugin.write(key: 'oidc.secureTokens.in plugin', value: 'old');
      await prefs().setString('oidc.secureTokens.both', 'plaintext');
      await prefs().setStringList('oidc.keys.secureTokens', [
        'both',
        'in plugin',
      ]);
      for (var run = 0; run < 2; run++) {
        final store = await app.start();
        expect(await store.getMany(_tokens, keys: {'both', 'in plugin'}), {
          'both': 'plaintext',
          'in plugin': 'old',
        });
        expect(await plaintextTokens(), isEmpty);
      }
    });

    test("while the plugin's file cannot be read, a read throws and both "
        'stay', () async {
      for (final pluginIsNewer in [true, false]) {
        for (final locked in [true, false]) {
          app = WindowsApp();
          await signInWithOldVersion(token: pluginIsNewer ? newer : older);
          await signInWithPlaintext(pluginIsNewer ? older : newer);
          final whole = app.pluginFile.readAsBytesSync();
          final void Function() repair;
          if (locked) {
            final other = app.pluginFile.openSync(mode: FileMode.append)
              ..lockSync();
            repair = other.closeSync;
          } else {
            app.pluginFile.writeAsBytesSync([...whole]..last ^= 1);
            repair = () => app.pluginFile.writeAsBytesSync(whole);
          }

          final store = await app.start();
          await expectLater(session(store), throwsA(isA<OidcException>()));
          expect(await plaintextTokens(), hasLength(2));

          repair();
          expect(
            await session(store),
            pluginIsNewer ? newerInPlugin : newerInPlaintext,
          );
        }
      }
    });

    test('while its key list or its plaintext token cannot be read, or the '
        'list was not copied from the legacy preferences, both stay', () async {
      const list = 'oidc.keys.secureTokens';
      const plaintextToken = 'oidc.secureTokens.currentToken';
      for (final pluginIsNewer in [true, false]) {
        for (final (damaged, isCopied) in [
          (list, true),
          (list, false),
          (plaintextToken, true),
        ]) {
          app = WindowsApp();
          final token = pluginIsNewer ? older : newer;
          await signInWithOldVersion(token: pluginIsNewer ? newer : older);
          await signInWithPlaintext(token);
          if (isCopied) {
            await app.start();
          }
          await prefs().setInt(damaged, 1);
          expect(await session(await app.start()), isEmpty);
          expect(await plaintextTokens(), hasLength(2));
          expect(app.tokenFile.existsSync(), isFalse);

          await (damaged == list
              ? prefs().setStringList(list, ['currentToken', 'userInfo'])
              : prefs().setString(plaintextToken, token));
          expect(
            await session(await app.start()),
            pluginIsNewer ? newerInPlugin : newerInPlaintext,
          );
        }
      }
    });

    test('a write while the key list cannot be read decides nothing '
        'either', () async {
      const list = 'oidc.keys.secureTokens';
      for (final pluginIsNewer in [true, false]) {
        app = WindowsApp();
        await signInWithOldVersion(token: pluginIsNewer ? newer : older);
        await signInWithPlaintext(pluginIsNewer ? older : newer);
        await app.start();
        await prefs().setInt(list, 1);
        final store = await app.start();
        await store.set(_tokens, key: 'nonce', value: 'n');
        expect(await plaintextTokens(), hasLength(2));

        await prefs().setStringList(list, [
          'currentToken',
          'userInfo',
          'nonce',
        ]);
        final next = await app.start();
        expect(
          await session(next),
          pluginIsNewer ? newerInPlugin : newerInPlaintext,
        );
        expect(await next.get(_tokens, key: 'nonce'), 'n');
      }
    });

    test('if copying from the legacy preferences stops before the plaintext '
        "token, the one in the plugin's file is not used, and the newer one is "
        'there once the copy works', () async {
      for (final sameRun in [true, false]) {
        app = WindowsApp();
        await signInWithOldVersion(token: older);
        final legacy = await SharedPreferences.getInstance();
        await legacy.setString('oidc.secureTokens.currentToken', newer);
        await legacy.setString('oidc.secureTokens.userInfo', 'plaintext');
        app.prefs.refusesStrings = true;
        final store = await app.start();
        expect(await store.getAllKeys(_tokens), {'currentToken', 'userInfo'});
        expect(await session(store), isEmpty);

        app.prefs.refusesStrings = false;
        expect(
          await session(sameRun ? store : await app.start()),
          newerInPlaintext,
        );
        expect(await plaintextTokens(), isEmpty);
      }
    });

    test("if the older one can't be deleted, reads and writes throw, and the "
        'next read finds the newer one', () async {
      // Two removals for each of three keys: the value that only plaintext has
      // stays until it is in the new file.
      for (var removals = 0; removals < 6; removals++) {
        app = WindowsApp();
        await signInWithOldVersion(token: newer);
        await signInWithPlaintext(older);
        await addLastingValues();
        final store = await app.start();
        for (final call in [
          () => session(store),
          () => store.set(_tokens, key: 'nonce', value: 'n'),
        ]) {
          app.prefs.removalsLeft = removals;
          await expectLater(call(), throwsA(isA<OidcException>()));
          expect(app.tokenFile.existsSync(), isFalse);
        }

        app.prefs.removalsLeft = null;
        final next = await app.start();
        expect(await session(next), newerInPlugin);
        await expectLastingValues(next, pluginIsNewer: true);
        expect(await plaintextTokens(), isEmpty);
      }
    });

    test('if another copy of the app deletes the older one at the same time, '
        'the newer one stays whole', () async {
      await signInWithOldVersion(token: newer);
      await signInWithPlaintext(older);
      final store = await app.start();
      await prefs().setStringList('oidc.keys.secureTokens', [
        'userInfo',
        'currentToken',
      ]);
      app.prefs.afterRead = () async {
        await prefs().remove('oidc.secureTokens.userInfo');
        await prefs().remove('oidc.secureTokens.currentToken');
      };
      expect(await session(store), newerInPlugin);
    });

    test('if the new file cannot be written, the next read finds the newer '
        'one', () async {
      for (final pluginIsNewer in [true, false]) {
        app = WindowsApp();
        await signInWithOldVersion(token: pluginIsNewer ? newer : older);
        await signInWithPlaintext(pluginIsNewer ? older : newer);
        await addLastingValues();
        final inTheWay = Directory('${app.tokenFile.path}.tmp')..createSync();
        await expectLater(
          session(await app.start()),
          throwsA(isA<OidcException>()),
        );

        inTheWay.deleteSync();
        final next = await app.start();
        expect(
          await session(next),
          pluginIsNewer ? newerInPlugin : newerInPlaintext,
        );
        await expectLastingValues(next, pluginIsNewer: pluginIsNewer);
      }
    });
  });

  test("an app without tokens in the plugin's file does not wait for a list "
      'that cannot be read', () async {
    await const FlutterSecureStorage().write(key: 'of the app', value: 'x');
    await prefs().setStringList('oidc.keys.secureTokens', [
      'currentToken',
      'userInfo',
    ]);
    await signInWithPlaintext('new');
    await prefs().setInt('oidc.second.keys.secureTokens', 1);

    final store = await app.start();
    expect(await session(store, managerId: 'second'), isEmpty);
    expect(await session(store), {
      'currentToken': 'new',
      'userInfo': 'plaintext',
    });
  });

  test('a sign-out that ends right after deleting the tokens does not bring '
      'the old session back', () async {
    await signInWithOldVersion();
    final store = await app.start();
    expect(await session(store), old);
    final keys = await store.getAllKeys(_tokens);
    await store.removeMany(_tokens, keys: keys);
    await prefs().setStringList('oidc.keys.secureTokens', [...keys]);

    expect(await session(await app.start()), isEmpty);
  });

  test('a signed-out session does not come back when the app later stops '
      'passing its own storage', () async {
    await signInWithOldVersion(scope: 'a.');
    await signInWithOldVersion(scope: 'b.');
    expect(await session(await app.start(prefix: 'a')), old);

    final other = await app.start(
      prefix: 'b',
      storage: OidcDefaultStore.createHardenedSecureStorage(),
    );
    expect(await session(other), old);
    await other.removeMany(_tokens, keys: await other.getAllKeys(_tokens));
    expect(await session(await app.start(prefix: 'b')), isEmpty);
  });

  test('every store keeps its session, whichever starts first', () async {
    await signInWithOldVersion(scope: 'a.');
    await signInWithOldVersion(scope: 'b.');
    expect(await session(await app.start(prefix: 'a')), old);
    expect(await session(await app.start(prefix: 'b')), old);
  });

  group("while the plugin's file is locked,", () {
    late RandomAccessFile other;

    Future<OidcDefaultStore> startLocked() async {
      await signInWithOldVersion();
      await signInWithOldVersion(scope: 'oidc.second.');
      other = app.pluginFile.openSync(mode: FileMode.append)..lockSync();
      return app.start();
    }

    test('a read throws, names that file, and works later', () async {
      final store = await startLocked();
      await expectLater(
        session(store),
        throwsA(
          isA<OidcException>().having(
            (e) => e.message,
            'message',
            contains('flutter_secure_storage.dat'),
          ),
        ),
      );
      other.closeSync();
      expect(await session(store), old);
    });

    test('a sign-in replaces both old copies and costs no other manager its '
        'session', () async {
      await signInWithPlaintext('plaintext');
      final store = await startLocked();
      await store.set(_tokens, key: 'nonce', value: 'n');
      await store.set(_tokens, key: 'currentToken', value: 'new');
      expect(await session(store), {'currentToken': 'new'});
      other.closeSync();

      final next = await app.start();
      expect(await session(next), {'currentToken': 'new'});
      expect(await session(next, managerId: 'second'), old);
    });

    test('a sign-in that is not finished costs no session: it is back at the '
        'next start', () async {
      final store = await startLocked();
      await store.set(_tokens, key: 'nonce', value: 'n');
      other.closeSync();

      // Not before: it could replace what the sign-in stores.
      expect(await session(store), isEmpty);
      expect(await store.get(_tokens, key: 'nonce'), 'n');
      final next = await app.start();
      expect(await session(next), old);
      expect(await next.get(_tokens, key: 'nonce'), 'n');
    });

    test(
      'the old session comes back with its own client registration, not with '
      'the one of an unfinished sign-in',
      () async {
        const registration = 'clientRegistration';
        await const FlutterSecureStorage().write(
          key: 'oidc.secureTokens.$registration',
          value: 'old',
        );
        final store = await startLocked();
        await prefs().setStringList('oidc.keys.secureTokens', [
          ...old.keys,
          registration,
        ]);
        await store.set(_tokens, key: registration, value: 'new');
        expect(await store.get(_tokens, key: registration), 'new');
        other.closeSync();

        final next = await app.start();
        expect(await next.get(_tokens, key: registration), 'old');
        expect(await session(next), old);
      },
    );

    test('a sign-out that cannot delete the plaintext copy throws, brings '
        'neither copy back and can be repeated', () async {
      for (var removals = 0; removals < 4; removals++) {
        app = WindowsApp();
        await signInWithPlaintext('plaintext');
        final store = await startLocked();
        app.prefs.removalsLeft = removals;
        final keys = await store.getAllKeys(_tokens);
        await expectLater(
          store.removeMany(_tokens, keys: keys),
          throwsA(isA<OidcException>()),
        );
        other.closeSync();
        app.prefs.removalsLeft = null;

        final next = await app.start();
        expect(await session(next), isEmpty);
        expect(await next.getAllKeys(_tokens), isNotEmpty);
        await next.removeMany(_tokens, keys: keys);
        expect(await session(await app.start()), isEmpty);
        expect(await plaintextTokens(), isEmpty);
      }
    });

    test('a sign-out works, and the old session does not come back', () async {
      final store = await startLocked();
      await store.removeMany(_tokens, keys: await store.getAllKeys(_tokens));
      other.closeSync();
      final next = await app.start();
      expect(await session(next), isEmpty);
      expect(await session(next, managerId: 'second'), old);
    });
  });

  test('after the store had to start its own file over, a session that was '
      'replaced long ago does not come back', () async {
    await signInWithOldVersion();
    final store = await app.start();
    await store.set(_tokens, key: 'currentToken', value: 'new');
    expect((await session(store))['currentToken'], 'new');

    app.tokenFile.writeAsStringSync('not encrypted');
    await (await app.start()).set(
      _tokens,
      key: 'currentToken',
      value: 'other',
      managerId: 'second',
    );
    final next = await app.start();
    expect(await session(next), isEmpty);
    expect(await session(next, managerId: 'second'), {'currentToken': 'other'});
  });

  test("while the store's own file cannot be opened, a write throws, and no "
      'session is lost', () async {
    await signInWithOldVersion();
    await signInWithOldVersion(scope: 'oidc.second.');
    final lock = File('${app.tokenFile.path}.lock')..createSync();
    void attrib(String flag) =>
        expect(Process.runSync('attrib', [flag, lock.path]).exitCode, 0);

    attrib('+R');
    final store = await app.start();
    try {
      await expectLater(
        store.set(_tokens, key: 'nonce', value: 'n'),
        throwsA(isA<OidcException>()),
      );
    } finally {
      attrib('-R');
    }
    await store.set(_tokens, key: 'nonce', value: 'n');
    expect(await session(store), old);
    expect(await session(store, managerId: 'second'), old);
  });

  test('if another copy of the app has moved a plaintext session and stored a '
      'newer token meanwhile, that one stays', () async {
    for (final isImported in [false, true]) {
      for (var reads = 0; reads < 4; reads++) {
        app = WindowsApp();
        if (isImported) {
          final before = await app.start();
          await before.set(_tokens, key: 'nonce', value: 'n');
          await before.remove(_tokens, key: 'nonce');
        }
        await prefs().setStringList('oidc.keys.secureTokens', [
          'currentToken',
          'userInfo',
        ]);
        await signInWithPlaintext('1');
        final first = await app.start();
        final second = await app.start();
        app.prefs
          ..readsBefore = reads
          ..afterRead = () async {
            expect(await second.get(_tokens, key: 'currentToken'), '1');
            await second.set(_tokens, key: 'currentToken', value: '2');
          };
        const newer = {'currentToken': '2', 'userInfo': 'plaintext'};
        expect(await session(first), newer);
        expect(await session(second), newer);
        expect(await session(await app.start()), newer);
      }
    }
  });

  test("a plugin's file that is only half written at the first look is read "
      'again', () async {
    await signInWithOldVersion();
    final whole = app.pluginFile.readAsBytesSync();
    app.pluginFile.writeAsBytesSync(whole.sublist(0, whole.length ~/ 2));
    final store = await app.start();
    Timer(
      const Duration(milliseconds: 150),
      () => app.pluginFile.writeAsBytesSync(whole),
    );
    await store.set(_tokens, key: 'nonce', value: 'n');
    expect(await session(store), old);
  });

  test("a plugin's file that cannot be decrypted does not block a "
      'sign-in', () async {
    await signInWithOldVersion();
    await signInWithOldVersion(scope: 'oidc.second.');
    await signInWithPlaintext('new', scope: 'oidc.second.');
    final whole = app.pluginFile.readAsBytesSync();
    final damaged = [...whole]..last ^= 1;
    app.pluginFile.writeAsBytesSync(damaged);
    final store = await app.start();
    await expectLater(session(store), throwsA(isA<OidcException>()));

    await store.set(_tokens, key: 'currentToken', value: 'new');
    expect(await session(store), {'currentToken': 'new'});
    // Its plaintext could be older than the copy that cannot be read.
    await expectLater(
      session(store, managerId: 'second'),
      throwsA(isA<OidcException>()),
    );
    expect(app.pluginFile.readAsBytesSync(), damaged);

    app.pluginFile.writeAsBytesSync(whole);
    final next = await app.start();
    expect(await session(next), {'currentToken': 'new'});
    expect(await session(next, managerId: 'second'), {
      'currentToken': 'new',
      'userInfo': 'plaintext',
    });
  });

  test("once a session is in the store's own file, the plugin's file is not "
      'read for it', () async {
    await signInWithOldVersion();
    expect(await session(await app.start()), old);
    app.pluginFile.writeAsStringSync('not encrypted');

    final logs = <String>[];
    final listener = Logger.root.onRecord.listen((r) => logs.add(r.message));
    addTearDown(listener.cancel);
    final store = await app.start();
    await store.set(_tokens, key: 'nonce', value: 'n');
    expect(await session(store), old);
    expect(logs, isEmpty);
  });

  test("an app that never kept tokens in the plugin's file does not notice "
      'that it is damaged', () async {
    app.pluginFile.writeAsStringSync('not encrypted');
    final store = await app.start();
    expect(await session(store), isEmpty);
    await store.set(_tokens, key: 'currentToken', value: 'new');
    expect(await session(await app.start()), {'currentToken': 'new'});
    expect(app.pluginFile.readAsStringSync(), 'not encrypted');
  });

  test('plaintext tokens of 2.x move to the encrypted file', () async {
    await prefs().setString('oidc.secureTokens.currentToken', 'new');
    await prefs().setStringList('oidc.keys.secureTokens', ['currentToken']);

    expect(await session(await app.start()), {'currentToken': 'new'});
    expect((await prefs().getAll()).values, isNot(contains('new')));
    expect(app.pluginFile.existsSync(), isFalse);
    expect(await session(await app.start()), {'currentToken': 'new'});
  });

  test('so do the ones of a sign-in with 2.x after the app went back to it, '
      'and the read that moves them deletes the plaintext', () async {
    final store = await app.start();
    await store.set(_tokens, key: 'currentToken', value: 'old');
    await store.removeMany(_tokens, keys: {'currentToken'});
    await signInWithPlaintext('new');
    await prefs().setStringList('oidc.keys.secureTokens', [
      'currentToken',
      'userInfo',
    ]);

    const moved = {'currentToken': 'new', 'userInfo': 'plaintext'};
    expect(await session(await app.start()), moved);
    expect(await plaintextTokens(), isEmpty);
    expect(await session(await app.start()), moved);
  });

  test('a plaintext token whose key is not listed was left behind after a '
      'sign-out: it is deleted and not used', () async {
    for (final signsIn in [false, true]) {
      await prefs().setString('oidc.secureTokens.currentToken', 'left behind');
      await prefs().setStringList('oidc.keys.secureTokens', []);

      final store = await app.start();
      if (signsIn) {
        await store.set(_tokens, key: 'userInfo', value: 'new');
      }
      expect(await session(store), {if (signsIn) 'userInfo': 'new'});
      expect(await prefs().getString('oidc.secureTokens.currentToken'), isNull);
    }
  });

  test('a plaintext copy that could not be deleted does not win over the token '
      'in the encrypted file', () async {
    await (await app.start()).set(_tokens, key: 'currentToken', value: 'new');
    await prefs().setString('oidc.secureTokens.currentToken', 'older');

    expect(await session(await app.start()), {'currentToken': 'new'});
    expect(await prefs().getString('oidc.secureTokens.currentToken'), isNull);
  });

  test('while the list cannot be read, a plaintext token is neither used nor '
      'deleted', () async {
    await prefs().setString('oidc.secureTokens.currentToken', 'new');
    await prefs().setString('oidc.keys.secureTokens', 'not a list');
    expect(await session(await app.start()), isEmpty);

    await prefs().setStringList('oidc.keys.secureTokens', ['currentToken']);
    expect(await session(await app.start()), {'currentToken': 'new'});
  });

  test('if they cannot be moved, they stay, and the read throws', () async {
    await prefs().setString('oidc.secureTokens.currentToken', 'new');
    app.tokenFile.writeAsStringSync('not encrypted');
    final store = await app.start();
    await expectLater(session(store), throwsA(isA<OidcException>()));
    expect(await prefs().getString('oidc.secureTokens.currentToken'), 'new');
    expect(app.tokenFile.readAsStringSync(), 'not encrypted');
  });

  test('an app that passes a FlutterSecureStorage keeps using the '
      'plugin', () async {
    final store = OidcDefaultStore(
      secureStorageInstance: OidcDefaultStore.createHardenedSecureStorage(),
    )..testUsesWindowsTokenFile = true;
    await store.init();
    await store.set(_tokens, key: 'currentToken', value: 'new');
    expect(app.tokenFile.existsSync(), isFalse);
    expect(
      await const FlutterSecureStorage().read(
        key: 'oidc.secureTokens.currentToken',
      ),
      'new',
    );
    expect(store.secureStorage, isNotNull);
    expect((await app.start()).secureStorage, isNull);
  });

  test('flutter test uses the plugin, so that mocks work, unless a test asks '
      'for the file', () {
    expect(OidcDefaultStore().testUsesWindowsTokenFile, isFalse);
  });
}
