// The tests of android_token_file_test.dart, with real files and a Keystore in
// memory. The Kotlin tests in android/src cover the real one.
import 'dart:convert';
import 'dart:io';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:logging/logging.dart';
import 'package:oidc_core/oidc_core.dart';
import 'package:oidc_default_store/oidc_default_store.dart';
import 'package:oidc_default_store/src/android_keystore.g.dart';
import 'package:oidc_default_store/src/android_token_file.dart';
import 'package:oidc_default_store/src/token_file.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:shared_preferences_platform_interface/in_memory_shared_preferences_async.dart';
import 'package:shared_preferences_platform_interface/shared_preferences_async_platform_interface.dart';

/// Encrypts like the Keystore as far as the file can tell: only the same key
/// gives the data back, and a change is noticed.
class _Keystore extends Fake implements AndroidKeystoreApi {
  _Keystore(this.path);

  final String path;

  /// The secret of every key, by its number.
  final keys = <int, int>{};
  var _nextSecret = 7;

  /// Every call, and what fails next. A `null` lets a call through.
  final calls = <String>[];
  final failures = <String?>[];
  String? alwaysFails;

  void _call(String name) {
    calls.add(name);
    final code = failures.isEmpty ? alwaysFails : failures.removeAt(0);
    if (code != null) {
      throw PlatformException(code: code, message: 'as told');
    }
  }

  @override
  Future<String> folder() async => path;

  @override
  Future<Uint8List> encrypt(int number, Uint8List data, bool createKey) async {
    _call(createKey ? 'encrypt $number, new key' : 'encrypt $number');
    if (createKey) {
      keys[number] = _nextSecret++;
    }
    final secret = _secret(number);
    return Uint8List.fromList([
      secret,
      data.fold<int>(0, (sum, byte) => sum + byte) % 251,
      for (final byte in data) byte ^ secret,
    ]);
  }

  @override
  Future<Uint8List> decrypt(int number, Uint8List encrypted) async {
    _call('decrypt $number');
    final secret = _secret(number);
    final data = [for (final byte in encrypted.skip(2)) byte ^ secret];
    if (encrypted.length < 2 ||
        encrypted[0] != secret ||
        encrypted[1] != data.fold<int>(0, (sum, byte) => sum + byte) % 251) {
      throw PlatformException(code: 'unreadable', message: 'bad tag');
    }
    return Uint8List.fromList(data);
  }

  int _secret(int number) =>
      keys[number] ??
      (throw PlatformException(code: 'keyMissing', message: 'no key'));

  /// What `flutter_secure_storage` has, with `null` for a damaged value.
  final plugin = <String, String?>{};

  /// Names that another isolate removes before their values are read.
  final removedMeanwhile = <String>[];

  @override
  Future<List<String>> pluginNames() async => [
    ...plugin.keys,
    ...removedMeanwhile,
  ];

  @override
  Future<Map<String, String?>> readPluginValues(List<String> names) async {
    _call('read plugin');
    return {
      for (final name in names)
        if (plugin.containsKey(name)) name: plugin[name],
    };
  }

  @override
  Future<bool> removePluginValues(List<String> names) async {
    _call('remove plugin');
    names.forEach(plugin.remove);
    return names.isEmpty;
  }
}

const _a = 'oidc.a.secureTokens.';
const _b = 'oidc.b.secureTokens.';

/// A session as the store keeps it.
Map<String, String> _session(String session, String user) => {
  '${session}currentToken': user,
  importMark(session): '',
};

Future<T> _noLock<T>(String path, Duration limit, Future<T> Function() body) =>
    body();

Matcher _throwsFailure({required bool unreadable}) => throwsA(
  isA<TokenFileException>().having(
    (e) => e.unreadable,
    'unreadable',
    unreadable,
  ),
);

void main() {
  late Directory folder;
  late _Keystore keystore;
  late AndroidTokenFile tokens;
  late File file;
  late File kept;

  AndroidTokenFile open(_Keystore keystore) => Platform.isWindows
      ? AndroidTokenFile(keystore, lock: _noLock)
      : AndroidTokenFile(keystore);

  setUp(() async {
    folder = Directory.systemTemp.createTempSync('oidc_android');
    addTearDown(() => folder.deleteSync(recursive: true));
    keystore = _Keystore(folder.path);
    tokens = open(keystore);
    file = File('${folder.path}/oidc_default_store.dat');
    kept = File('${folder.path}/oidc_default_store.dat.old1');
    // Forget what an earlier test waited for in vain.
    await tokens.change({'forget': ''});
    await tokens.read();
    await tokens.readPluginValues('');
    file.deleteSync();
    keystore
      ..calls.clear()
      ..keys.clear();
  });

  group('AndroidTokenFile', () {
    test('is empty, and makes neither a file nor a key for a read', () async {
      expect(await tokens.read(), isEmpty);
      expect(file.existsSync(), isFalse);
      expect(keystore.calls, isEmpty);
    });

    test('keeps values for the next start, with the first key', () async {
      expect(await tokens.change({'a': '1', 'b': 'ä€'}), isFalse);
      expect(await tokens.change({'a': null, 'c': '3'}), isFalse);

      expect(await open(keystore).read(), {'b': 'ä€', 'c': '3'});
      expect(file.readAsStringSync(), startsWith('v1.1.'));
      expect(keystore.calls, [
        'encrypt 1, new key',
        'decrypt 1',
        'encrypt 1',
        'decrypt 1',
      ]);
      expect(
        folder.listSync().map((entry) => entry.uri.pathSegments.last),
        isNot(contains(endsWith('.tmp'))),
      );
    });

    test('writes nothing if nothing changes, or for `unless`', () async {
      await tokens.change({'a': '1'});
      final before = file.readAsStringSync();
      keystore.calls.clear();

      await tokens.change({'a': '1', 'b': null});
      await tokens.change({'a': '2'}, unless: 'a');

      expect(file.readAsStringSync(), before);
      expect(keystore.calls, everyElement('decrypt 1'));
    });

    test('runs the calls of one isolate in their order', () async {
      await Future.wait([
        for (var i = 0; i < 20; i++) open(keystore).change({'a': '$i'}),
      ]);

      expect(await tokens.read(), {'a': '19'});
    });

    test('takes the lock before it looks for the file', () async {
      final locked = AndroidTokenFile(
        keystore,
        lock: <T>(path, limit, body) =>
            throw const TokenFileException('No access before the first unlock'),
      );

      await expectLater(locked.read(), _throwsFailure(unreadable: false));
      await expectLater(
        locked.change({'a': '1'}, startOver: true),
        _throwsFailure(unreadable: false),
      );
    });

    test('a file that cannot be opened is not an empty one', () async {
      Directory(file.path).createSync();

      await expectLater(tokens.read(), _throwsFailure(unreadable: false));
      await expectLater(
        tokens.change({'a': '1'}, startOver: true),
        _throwsFailure(unreadable: false),
      );
      expect(keystore.calls, isEmpty);
    });

    group('when the Keystore fails', () {
      setUp(() async {
        await tokens.change({'a': '1'});
        keystore.calls.clear();
      });

      test('tries again, also when the key seems to be missing', () async {
        keystore.failures.addAll(['failed', 'keyMissing', 'failed', null]);
        expect(await tokens.read(), {'a': '1'});

        keystore.failures.addAll(['unreadable', null, 'failed', null]);
        expect(await tokens.change({'b': '2'}, startOver: true), isFalse);
        expect(await tokens.read(), {'a': '1', 'b': '2'});
      });

      test('gives up, and never starts over or makes a key', () async {
        final before = file.readAsStringSync();
        keystore.alwaysFails = 'failed';

        await expectLater(tokens.read(), _throwsFailure(unreadable: false));
        await expectLater(
          tokens.change({'a': '2'}, startOver: true),
          _throwsFailure(unreadable: false),
        );

        expect(keystore.calls, isNot(contains(contains('new key'))));
        expect(file.readAsStringSync(), before);
        keystore.alwaysFails = null;
        expect(await tokens.read(), {'a': '1'});
        // It works again, so the next failure is worth waiting for.
        keystore.failures.addAll(['failed', null]);
        expect(await tokens.read(), {'a': '1'});
      });

      test('a change that fails to encrypt leaves the file alone', () async {
        final before = file.readAsStringSync();
        keystore
          ..failures.add(null)
          ..alwaysFails = 'unreadable';

        await expectLater(
          tokens.change({'a': '2'}, startOver: true),
          throwsA(isA<TokenFileException>()),
        );

        expect(file.readAsStringSync(), before);
        expect(kept.existsSync(), isFalse);
      });

      test('a read waits for a missing key only once', () async {
        keystore.keys.clear();
        await expectLater(tokens.read(), _throwsFailure(unreadable: true));
        expect(keystore.calls.length, greaterThan(5));

        keystore.calls.clear();
        await expectLater(tokens.read(), _throwsFailure(unreadable: true));
        expect(keystore.calls, ['decrypt 1']);

        keystore.calls.clear();
        await expectLater(
          tokens.read(patient: true),
          _throwsFailure(unreadable: true),
        );
        expect(keystore.calls.length, greaterThan(5));
      });

      test('a read gives up at once on damaged content', () async {
        keystore.alwaysFails = 'unreadable';

        await expectLater(tokens.read(), _throwsFailure(unreadable: true));

        expect(keystore.calls, ['decrypt 1']);
      });
    });

    group('with unreadable content', () {
      const damaged = {
        'empty': '',
        'not ours': 'hello',
        'of a later version': 'v2.5.AAAA',
        'without a number': 'v1.x.AAAA',
        'not Base64': 'v1.5.A*',
        'not from this key': 'v1.5.AAAA',
      };
      for (final MapEntry(key: name, value: content) in damaged.entries) {
        test('$name: only starting over replaces it, and keeps it', () async {
          keystore.keys[5] = 99;
          file.writeAsStringSync(content);

          await expectLater(tokens.read(), _throwsFailure(unreadable: true));
          await expectLater(
            tokens.change({'a': '1'}),
            _throwsFailure(unreadable: true),
          );
          expect(file.readAsStringSync(), content);
          expect(kept.existsSync(), isFalse);

          expect(await tokens.change({'a': '1'}, startOver: true), isTrue);

          expect(await tokens.read(), {'a': '1', TokenFile.startedOver: ''});
          expect(kept.readAsStringSync(), content);
          expect(keystore.keys[5], 99, reason: 'the old key stays');
          expect(keystore.keys, hasLength(2));
        });
      }

      test('bytes that are no text are kept as they are', () async {
        final content = [0xff, 0xfe, 0x00, 0x80];
        file.writeAsBytesSync(content);

        await expectLater(tokens.read(), _throwsFailure(unreadable: true));
        expect(await tokens.change({}, startOver: true), isTrue);

        expect(kept.readAsBytesSync(), content);
        expect(await tokens.read(), {TokenFile.startedOver: ''});
      });

      test('brings the other sessions back once the old key is back', () async {
        await tokens.change({..._session(_a, 'old'), ..._session(_b, 'b')});
        final secret = keystore.keys.remove(1)!;
        final content = file.readAsStringSync();

        expect(
          await tokens.change(_session(_a, 'new'), startOver: true),
          isTrue,
        );
        expect(file.readAsStringSync(), startsWith('v1.2.'));
        expect(await tokens.read(), {
          ..._session(_a, 'new'),
          TokenFile.startedOver: '',
        });

        keystore.keys[1] = secret;
        final both = {..._session(_a, 'new'), ..._session(_b, 'b')};
        expect(await tokens.read(), both);
        expect(kept.readAsStringSync(), content, reason: 'a read deletes none');

        expect(await tokens.change({'${_a}more': '1'}), isFalse);
        expect(kept.existsSync(), isFalse);
        expect(await tokens.read(), {...both, '${_a}more': '1'});
        expect(file.readAsStringSync(), startsWith('v1.2.'));
      });

      test('keeps the last three, the newest first', () async {
        final contents = <String>[];
        for (var i = 1; i <= 5; i++) {
          await tokens.change({'a': '$i'}, startOver: true);
          expect(file.readAsStringSync(), startsWith('v1.$i.'));
          contents.insert(0, file.readAsStringSync());
          keystore.keys.remove(i);
        }

        await tokens.change({}, startOver: true);

        expect([
          for (var i = 1; i <= 3; i++)
            File('${file.path}.old$i').readAsStringSync(),
        ], contents.take(3));
        expect(
          folder.listSync().where((entry) => entry.path.contains('.old')),
          hasLength(3),
        );
      });

      test('an older one stays while only a newer one can be read', () async {
        final older = File('${file.path}.old2');
        await tokens.change(_session(_a, 'a'));
        final secret = keystore.keys.remove(1)!;
        await tokens.change(_session(_b, 'b'), startOver: true);
        keystore.keys.remove(2);
        await tokens.change({}, startOver: true);
        kept.renameSync('${file.path}.tmp');
        final content = older.readAsStringSync();
        // In the place of the newer one: something that can be read.
        await tokens.change({'x': '1'});
        file.copySync(kept.path);

        await tokens.change({'y': '1'});

        expect(kept.existsSync(), isFalse);
        expect(older.readAsStringSync(), content);
        keystore.keys[1] = secret;
        expect(await tokens.read(), {'x': '1', 'y': '1', ..._session(_a, 'a')});
      });

      test('never takes a number that an older key still has', () async {
        await tokens.change({'a': '1'});
        kept.writeAsStringSync('v1.7.AAAA');
        file.writeAsStringSync('v1.1.damaged');

        await tokens.change({'a': '2'}, startOver: true);

        expect(file.readAsStringSync(), startsWith('v1.8.'));
        file.deleteSync();
        await tokens.change({'a': '3'});
        expect(file.readAsStringSync(), startsWith('v1.8.'));
      });

      test('a damaged number leads to one that can be read again', () async {
        file.writeAsStringSync('v1.99999999999999999.AAAA');

        await tokens.change({'a': '1'}, startOver: true);

        expect(await tokens.read(), {'a': '1', TokenFile.startedOver: ''});
      });

      test('waits for nothing that was set aside', () async {
        await tokens.change({'a': '1'});
        kept.writeAsStringSync('v1.5.AAAA');
        keystore.calls.clear();

        expect(await tokens.read(), {'a': '1', TokenFile.startedOver: ''});
        expect(keystore.calls, ['decrypt 1', 'decrypt 5']);

        kept.deleteSync();
        Directory(kept.path).createSync();
        expect(await tokens.read(), {'a': '1', TokenFile.startedOver: ''});
        expect(await tokens.change({'a': '2'}), isFalse);
      });

      test('can be repeated if the app stopped before the last step', () async {
        await tokens.change({'a': '1'});
        final content = file.readAsStringSync();
        keystore.keys.remove(1);
        await tokens.change({'a': '2'}, startOver: true);
        file.writeAsStringSync(content);

        expect(await tokens.change({'a': '3'}, startOver: true), isTrue);

        expect(await tokens.read(), {'a': '3', TokenFile.startedOver: ''});
        expect(kept.readAsStringSync(), content);
        expect(File('${file.path}.old2').existsSync(), isFalse);
      });

      test('nothing behind it comes back', () async {
        await tokens.change({
          ..._session(_a, 'old user'),
          ..._session(_b, 'b'),
        });
        final content = file.readAsStringSync();
        final secret = keystore.keys.remove(1)!;
        await tokens.change(_session(_a, 'new user'), startOver: true);
        // The first key is back, and now the second one is lost.
        keystore.keys[1] = secret;
        keystore.keys.remove(2);

        await tokens.change({'x': '1'}, startOver: true);

        expect(await tokens.read(), {'x': '1', TokenFile.startedOver: ''});
        expect(File('${file.path}.old2').readAsStringSync(), content);
      });

      test('keeps it before it is replaced', () async {
        await tokens.change({'a': '1'});
        final content = file.readAsStringSync();
        keystore.keys.remove(1);
        Directory('${kept.path}.tmp').createSync();

        await expectLater(
          tokens.change({'a': '2'}, startOver: true),
          _throwsFailure(unreadable: false),
        );

        expect(file.readAsStringSync(), content);
      });
    });

    test('a write that fails leaves the old content', () async {
      await tokens.change({'a': '1'});
      Directory('${file.path}.tmp').createSync();

      await expectLater(
        tokens.change({'a': '2'}, startOver: true),
        _throwsFailure(unreadable: false),
      );

      expect(await tokens.read(), {'a': '1'});
    });

    test('names neither the folder nor a value in its errors', () async {
      await tokens.change({'a': 'secret value'});
      Directory('${file.path}.tmp').createSync();
      final errors = <TokenFileException>[];
      Future<void> collect(Future<Object?> call) async {
        try {
          await call;
        } on TokenFileException catch (e) {
          errors.add(e);
        }
      }

      await collect(tokens.change({'a': 'secret value 2'}));
      file.writeAsStringSync('v1.1.secret value');
      await collect(tokens.read());
      file.deleteSync();
      Directory(file.path).createSync();
      await collect(tokens.read());

      expect(errors, hasLength(3));
      expect('$errors', isNot(contains('secret value')));
      expect('$errors', isNot(contains(folder.uri.pathSegments[1])));
    });

    test('old values of the plugin: only those of the session', () async {
      const none = 'oidc.secureTokens.';
      const others = {
        // The id of this manager contains the name of the namespace.
        '${none}x.secureTokens.currentToken': 'other',
        '${_a}currentToken': 'a',
        'app': 'value',
      };
      keystore.plugin.addAll({'${none}currentToken': 'old', ...others});

      expect(await tokens.readPluginValues(none), {
        '${none}currentToken': 'old',
      });
      expect(await tokens.removePluginValues(none), isFalse);
      expect(keystore.plugin, others);
      expect(await tokens.removePluginValues(none), isTrue);
    });

    test('old values of the plugin: an error is no empty answer', () async {
      keystore.plugin['${_a}currentToken'] = 'old';
      keystore.failures.addAll(['failed', null]);
      expect(await tokens.readPluginValues(_a), {'${_a}currentToken': 'old'});

      keystore.alwaysFails = 'failed';
      await expectLater(
        tokens.readPluginValues(_a),
        _throwsFailure(unreadable: false),
      );
      await expectLater(
        tokens.removePluginValues(_a),
        _throwsFailure(unreadable: false),
      );

      // The next start-up read doesn't wait as long again.
      keystore.calls.clear();
      await expectLater(
        tokens.readPluginValues(_a),
        _throwsFailure(unreadable: false),
      );
      expect(keystore.calls, hasLength(1));

      keystore
        ..alwaysFails = null
        ..failures.addAll(['failed', null]);
      expect(await tokens.removePluginValues(_a), isFalse);
      expect(keystore.plugin, isEmpty);
    });

    test('old values of the plugin: a damaged one is missing, and the log says '
        'so', () async {
      final log = <LogRecord>[];
      final records = Logger.root.onRecord.listen(log.add);
      addTearDown(records.cancel);
      keystore.plugin.addAll({'${_a}currentToken': 'a', '${_b}userInfo': null});
      expect(await tokens.readPluginValues(_a), {'${_a}currentToken': 'a'});
      expect(log, isEmpty);

      keystore.plugin['${_a}userInfo'] = null;
      expect(await tokens.readPluginValues(_a), {'${_a}currentToken': 'a'});
      expect(log.single.level, Level.WARNING);
      expect(log.single.message, contains(' 1 of the values '));
    });

    test('old values of the plugin: a damaged token is an error, and a missing '
        'one is not', () async {
      keystore.plugin.addAll({
        '${_a}currentToken': null,
        '${_a}userInfo': 'a',
        '${_b}userInfo': 'b',
      });
      await expectLater(
        tokens.readPluginValues(_a),
        _throwsFailure(unreadable: true),
      );
      expect(keystore.calls, ['read plugin'], reason: 'waiting does not help');

      expect(await tokens.readPluginValues(_b), {'${_b}userInfo': 'b'});
      keystore.removedMeanwhile.add('${_b}currentToken');
      expect(await tokens.readPluginValues(_b), {'${_b}userInfo': 'b'});
    });

    group('with a token of 2.x in plaintext, the store', () {
      const session = 'oidc.secureTokens.';
      const token = 'currentToken';
      const secure = OidcStoreNamespace.secureTokens;

      setUp(() async {
        TestWidgetsFlutterBinding.ensureInitialized();
        SharedPreferences.setMockInitialValues({});
        SharedPreferencesAsyncPlatform.instance =
            InMemorySharedPreferencesAsync.empty();
        await SharedPreferencesAsync().setStringList('oidc.keys.secureTokens', [
          token,
          'userInfo',
        ]);
        await SharedPreferencesAsync().setString('$session$token', 'from 2.x');
        keystore.plugin['${session}userInfo'] = 'from 0.x';
      });

      Future<OidcDefaultStore> start() async {
        final store = OidcDefaultStore()
          ..testHostSharesPrefsFile = false
          ..testTokenFile = tokens;
        await store.init();
        return store;
      }

      test('uses it if the plugin never had a token', () async {
        for (var run = 0; run < 2; run++) {
          expect(await (await start()).get(secure, key: token), 'from 2.x');
        }
        expect(keystore.plugin, isEmpty);
      });

      // Android never backs up the store's own file, but the rest.
      test('does not use the one in a restored backup, and the user can sign '
          'in', () async {
        await (await start()).get(secure, key: token);
        file.deleteSync();
        keystore.plugin['$session$token'] = 'from 0.x';
        await SharedPreferencesAsync().setString('$session$token', 'from 2.x');
        for (var run = 0; run < 2; run++) {
          await expectLater(
            (await start()).get(secure, key: token),
            throwsA(isA<OidcException>()),
          );
        }

        await (await start()).set(secure, key: token, value: 'from 3.0');

        expect(await (await start()).get(secure, key: token), 'from 3.0');
        expect(keystore.plugin, isEmpty);
      });

      test('does not use it instead of a damaged one of the plugin, and the '
          'user can sign in', () async {
        keystore.plugin['$session$token'] = null;
        for (var run = 0; run < 2; run++) {
          await expectLater(
            (await start()).get(secure, key: token),
            throwsA(isA<OidcException>()),
          );
        }
        expect(file.existsSync(), isFalse);
        expect(keystore.plugin, hasLength(2));

        await (await start()).set(secure, key: token, value: 'from 3.0');

        expect(await (await start()).get(secure, key: token), 'from 3.0');
        expect(keystore.plugin, isEmpty);
        expect(
          await SharedPreferencesAsync().getString('$session$token'),
          isNull,
        );
      });
    });

    test('the content is one line of text', () async {
      await tokens.change({'a': '1' * 5000});

      expect(
        file.readAsStringSync(),
        matches(RegExp(r'^v1\.1\.[A-Za-z0-9+/=]+$')),
      );
      expect(
        () => base64.decode(file.readAsStringSync().split('.').last),
        returnsNormally,
      );
    });
  });
}
