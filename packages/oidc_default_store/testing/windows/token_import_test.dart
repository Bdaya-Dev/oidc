// What the first start with the store's own token file on Windows does with the
// tokens of older versions. The real flutter_secure_storage plugin writes them.
@TestOn('windows')
library;

import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:logging/logging.dart';
import 'package:oidc_core/oidc_core.dart';
import 'package:oidc_default_store/oidc_default_store.dart';
import 'package:oidc_default_store/src/token_file.dart';
import 'package:oidc_default_store/src/windows_dpapi.dart';
import 'package:oidc_default_store/src/windows_token_file.dart';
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
      "app's own values stay in the plugin's file", () async {
    const plugin = FlutterSecureStorage();
    await signInWithOldVersion();
    await signInWithOldVersion(scope: 'oidc.second.');
    await plugin.write(key: 'of the app', value: 'ä€"');

    expect(await session(await app.start()), old);
    expect(await plugin.readAll(), {
      'of the app': 'ä€"',
      // Until this manager reads or writes.
      for (final key in old.keys) 'oidc.second.secureTokens.$key': 'old',
    });

    expect(await session(await app.start(), managerId: 'second'), old);
    expect(await plugin.readAll(), {'of the app': 'ä€"'});
    await plugin.write(key: 'more', value: 'x');
    expect(await plugin.readAll(), {'of the app': 'ä€"', 'more': 'x'});
    expect(await session(await app.start()), old);
  });

  group("taking the old tokens out of the plugin's file", () {
    const prefix = 'oidc.secureTokens.';
    const plugin = FlutterSecureStorage();

    WindowsTokenFile open() => WindowsTokenFile(() async => app.folder.path);

    /// Starts the app until the store doesn't look into the file any more.
    Future<void> expectCleanAfterwards() async {
      for (var run = 0; run < 2; run++) {
        expect(await session(await app.start()), old);
      }
      expect(await plugin.readAll(), {'of the app': 'x'});
    }

    test('an earlier user does not come back if the tokens of the next one '
        'are lost', () async {
      await signInWithOldVersion();
      // A sign-out in 2.x, if the app passed no storage.
      final legacy = await SharedPreferences.getInstance();
      await legacy.setStringList('oidc.keys.secureTokens', []);

      await (await app.start()).set(_tokens, key: 'currentToken', value: 'new');
      app.tokenFile.deleteSync();
      await expectLater(
        session(await app.start()),
        throwsA(isA<OidcException>()),
      );
    });

    test('changes nothing if it is not a list of texts, and is done at a later '
        'start', () async {
      final log = <String>[];
      final listener = Logger.root.onRecord.listen((r) => log.add(r.message));
      addTearDown(listener.cancel);
      Uint8List encrypted(Object content) =>
          dpapiProtect(utf8.encode(jsonEncode(content)));
      final contents = <Uint8List Function(Uint8List)>[
        (whole) => whole.sublist(0, whole.length ~/ 2),
        (whole) => whole..last ^= 1,
        (_) => encrypted(['${prefix}currentToken']),
        (_) => encrypted({'${prefix}currentToken': 'old', 'of the app': 1}),
      ];
      for (final damage in contents) {
        app = WindowsApp();
        await signInWithOldVersion();
        await plugin.write(key: 'of the app', value: 'x');
        final whole = app.pluginFile.readAsBytesSync();
        // Taken over, but the values are still there.
        expect(await session(await app.start()), old);
        final damaged = damage(Uint8List.fromList(whole));
        app.pluginFile.writeAsBytesSync(damaged);

        log.clear();
        expect(await session(await app.start()), old);
        expect(log, [contains('The store leaves it as it is.')]);
        expect(await open().removePluginValues(prefix), isFalse);
        expect(app.pluginFile.readAsBytesSync(), damaged);

        app.pluginFile.writeAsBytesSync(whole);
        await expectCleanAfterwards();
      }
    });

    test('takes a damaged value of the session out, too', () async {
      app.pluginFile.writeAsBytesSync(
        dpapiProtect(
          utf8.encode(jsonEncode({'${prefix}userInfo': 1, 'of the app': 'x'})),
        ),
      );
      expect(await open().removePluginValues(prefix), isFalse);
      expect(await plugin.readAll(), {'of the app': 'x'});

      // Another store in the same run doesn't call the file clean either: the
      // plugin could still put the values back.
      expect(await open().removePluginValues(prefix), isFalse);
      WindowsTokenFile.removedInThisRun.clear();
      expect(await open().removePluginValues(prefix), isTrue);
    });

    test('makes no file if there is none', () async {
      expect(await open().removePluginValues(prefix), isTrue);
      expect(app.folder.listSync(), isEmpty);
    });

    test('stops nobody if it fails, leaves the file as it was, and is done at '
        'a later start', () async {
      final log = <String>[];
      final listener = Logger.root.onRecord.listen((r) => log.add(r.message));
      addTearDown(listener.cancel);
      await signInWithOldVersion();
      await plugin.write(key: 'of the app', value: 'x');
      final whole = app.pluginFile.readAsBytesSync();
      // Without a lock, as a backup program opens it.
      final other = app.pluginFile.openSync();

      expect(await session(await app.start()), old);
      expect(log, [contains('the next start tries again')]);
      expect(log.single, isNot(contains(app.folder.path)));
      other.closeSync();
      expect(app.pluginFile.readAsBytesSync(), whole);
      expect(File('${app.pluginFile.path}.tmp').existsSync(), isFalse);

      await expectCleanAfterwards();
    });

    test('is tried again while something has the file open for a '
        'moment', () async {
      await signInWithOldVersion();
      final other = app.pluginFile.openSync();
      Timer(const Duration(milliseconds: 150), other.closeSync);
      expect(await open().removePluginValues(prefix), isFalse);
      expect(await plugin.readAll(), isEmpty);
    });

    test('replaces the file and never changes it in place', () async {
      await signInWithOldVersion();
      final before = app.pluginFile.readAsBytesSync();
      final link = '${app.folder.path}\\link';
      final made = Process.runSync('cmd', [
        '/c',
        'mklink',
        '/H',
        link,
        app.pluginFile.path,
      ]);
      expect(made.exitCode, 0);

      expect(await open().removePluginValues(prefix), isFalse);
      expect(File(link).readAsBytesSync(), before);
      expect(await plugin.readAll(), isEmpty);
    });

    test('lets nothing else of the app run in between', () async {
      await signInWithOldVersion();
      var hasRun = false;
      Timer.run(() => hasRun = true);
      expect(await open().removePluginValues(prefix), isFalse);
      expect(hasRun, isFalse);
    });

    test('loses no value that the app saves with the plugin at the same '
        'moment', () async {
      await plugin.write(key: 'before', value: 'x');
      for (var i = 0; i < 50; i++) {
        await plugin.write(key: '${prefix}currentToken', value: 'old');
        final saving = plugin.write(key: 'of the app', value: '$i');
        // Another step of the plugin each time.
        final waited = Stopwatch()..start();
        while (waited.elapsedMicroseconds < i * 500) {
          await Future<void>.delayed(Duration.zero);
        }
        try {
          await open().removePluginValues(prefix);
        } on TokenFileException {
          // The plugin has the file open.
        }
        await saving;
        expect((await plugin.readAll())..remove('${prefix}currentToken'), {
          'before': 'x',
          'of the app': '$i',
        });
      }
    });

    test('does not bring the values of the app back if it deletes them all at '
        'the same moment', () async {
      final content = dpapiProtect(
        utf8.encode(
          jsonEncode({'${prefix}currentToken': 'old', 'of the app': 'x'}),
        ),
      );
      for (var i = 0; i < 100; i++) {
        app.pluginFile.writeAsBytesSync(content);
        final deleting = plugin.deleteAll();
        // Until the plugin has started to delete the file.
        for (var turn = 0; turn <= i % 7; turn++) {
          await Future<void>.value();
        }
        try {
          await open().removePluginValues(prefix);
        } on TokenFileException {
          // Windows has not finished deleting it.
        }
        await deleting;
        expect(await plugin.readAll(), isEmpty, reason: 'round $i');
      }
    });

    test('looks again at the next start if the plugin puts the values back '
        'after a sign-out', () async {
      await signInWithOldVersion();
      await plugin.write(key: 'of the app', value: 'x');
      final before = app.pluginFile.readAsBytesSync();
      final store = await app.start();
      expect(await session(store), old);
      await store.removeMany(_tokens, keys: await store.getAllKeys(_tokens));

      // A save of the app that had read the file before the store changed it.
      app.pluginFile.writeAsBytesSync(before);
      expect(await session(await app.start()), isEmpty);
      expect(await plugin.readAll(), {'of the app': 'x'});
    });

    test(
      'looks again if the file is only half written, also if that is not the '
      'first look',
      () async {
        final log = <String>[];
        final listener = Logger.root.onRecord.listen((r) => log.add(r.message));
        addTearDown(listener.cancel);
        await signInWithOldVersion();
        final whole = app.pluginFile.readAsBytesSync();
        app.pluginFile.writeAsBytesSync(whole.sublist(0, whole.length ~/ 2));
        final other = app.pluginFile.openSync(mode: FileMode.append)
          ..lockSync();

        // One after each look that fails.
        final steps = [
          other.closeSync,
          () => app.pluginFile.writeAsBytesSync(whole),
        ];
        final removal = runZoned(
          () => open().removePluginValues(prefix),
          zoneSpecification: ZoneSpecification(
            createTimer: (_, parent, zone, pause, next) {
              steps.removeAt(0)();
              return parent.createTimer(zone, pause, next);
            },
          ),
        );
        expect(await removal, isFalse);
        expect(steps, isEmpty);
        expect(await plugin.readAll(), isEmpty);
        expect(log, isEmpty);
      },
    );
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
      'is never the older one at the next start, even if the app stops right '
      'after its key is listed', () async {
    const registration = 'clientRegistration';
    for (final hasList in [true, false]) {
      app = WindowsApp();
      await const FlutterSecureStorage().write(
        key: 'oidc.secureTokens.$registration',
        value: 'old',
      );
      if (hasList) {
        await prefs().setStringList('oidc.keys.secureTokens', ['nonce']);
      }
      final other = app.pluginFile.openSync(mode: FileMode.append)..lockSync();
      final store = await app.start();
      app.prefs.stopsAfterList = true;
      await expectLater(
        store.set(_tokens, key: registration, value: 'new'),
        throwsA(isA<ProcessException>()),
      );
      other.closeSync();
      // Without a list the store doesn't need the plugin's file, so the key is
      // listed before the value is stored.
      expect(
        await (await app.start()).get(_tokens, key: registration),
        hasList ? 'new' : isNull,
      );
    }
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

        for (var run = 0; run < 2; run++) {
          final store = await app.start();
          if (writesFirst) {
            await store.set(_tokens, key: 'nonce', value: 'n');
          }
          expect(await session(store), newerInPlugin);
          expect(await session(store, managerId: 'second'), newerInPlaintext);
          expect(await plaintextTokens(), isEmpty);
          expect(await const FlutterSecureStorage().readAll(), isEmpty);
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
          final reading = session(await app.start());
          // A token that the list names is never reported as missing.
          await (damaged == list
              ? expectLater(reading, completion(isEmpty))
              : expectLater(reading, throwsA(isA<OidcException>())));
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
        await expectLater(session(store), throwsA(isA<OidcException>()));

        app.prefs.refusesStrings = false;
        expect(
          await session(sameRun ? store : await app.start()),
          newerInPlaintext,
        );
        expect(await plaintextTokens(), isEmpty);
      }
    });

    test("if the older one can't be deleted, a read throws, a write for a "
        'sign-in works, and the next start finds the newer one', () async {
      // Two removals for each of three keys: the value that only plaintext has
      // stays until it is in the new file.
      for (var removals = 0; removals < 6; removals++) {
        app = WindowsApp();
        await signInWithOldVersion(token: newer);
        await signInWithPlaintext(older);
        await addLastingValues();
        final store = await app.start();
        app.prefs.removalsLeft = removals;
        await expectLater(session(store), throwsA(isA<OidcException>()));
        expect(app.tokenFile.existsSync(), isFalse);
        app.prefs.removalsLeft = 0;
        await store.set(_tokens, key: 'nonce', value: 'n');
        expect(await store.get(_tokens, key: 'nonce'), 'n');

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

    final other = await app.start(prefix: 'b', storage: const PluginStorage());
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
            (e) => '${e.internalException}',
            'internalException',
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
      await expectLater(session(store), throwsA(isA<OidcException>()));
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
    expect(await session(next, managerId: 'second'), {'currentToken': 'other'});
    // It can be in the file that was set aside.
    await expectLater(session(next), throwsA(isA<OidcException>()));
    await next.set(_tokens, key: 'currentToken', value: 'newer');
    expect(await session(await app.start()), {'currentToken': 'newer'});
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

  group("a damaged value in the plugin's file", () {
    // What Windows decrypts was stored like that, so trying again doesn't help.
    void damage(String key) {
      final values = {
        for (final key in old.keys) 'oidc.secureTokens.$key': 'old',
        'oidc.secureTokens.$key': 1,
      };
      app.pluginFile.writeAsBytesSync(
        dpapiProtect(utf8.encode(jsonEncode(values))),
      );
    }

    test('is an error if it is the token, so an older plaintext session is not '
        'used, and the user can sign in', () async {
      await signInWithOldVersion();
      await signInWithPlaintext('plaintext');
      damage('currentToken');
      for (var run = 0; run < 2; run++) {
        await expectLater(
          session(await app.start()),
          throwsA(isA<OidcException>()),
        );
      }

      await (await app.start()).set(_tokens, key: 'currentToken', value: 'new');
      expect(await session(await app.start()), {'currentToken': 'new'});
    });

    test('counts as missing if it is another one, and the log says '
        'so', () async {
      final log = <String>[];
      final listener = Logger.root.onRecord.listen((r) => log.add(r.message));
      addTearDown(listener.cancel);
      await signInWithOldVersion();
      damage('userInfo');

      expect(await session(await app.start()), {'currentToken': 'old'});
      expect(log, [contains('1 of the values that flutter_secure_storage')]);
    });
  });

  test("once a session is only in the store's own file, the plugin's file is "
      'not read for it', () async {
    await signInWithOldVersion();
    // The second start notes that nothing is left there.
    for (var run = 0; run < 2; run++) {
      expect(await session(await app.start()), old);
    }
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

  test('an app that passes the plugin as its storage keeps using '
      'it', () async {
    final store = await app.start(storage: const PluginStorage());
    await store.set(_tokens, key: 'currentToken', value: 'new');
    expect(app.tokenFile.existsSync(), isFalse);
    expect(
      await const FlutterSecureStorage().read(
        key: 'oidc.secureTokens.currentToken',
      ),
      'new',
    );
  });
}
