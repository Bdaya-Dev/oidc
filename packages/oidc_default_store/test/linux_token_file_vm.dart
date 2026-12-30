// The tests of linux_token_file_test.dart, with the libsecret of the system.
//
// On their own they use the file that libsecret has for Flatpak and Snap. With
// GNOME Keyring they run through
//
//     python3 ../oidc/example/tool/keyring_restart.py test flutter test \
//       test/linux_token_file_test.dart
//
// and with `lookalike` instead of `test` with a service that answers as KWallet
// and KeePassXC do. That sets KEYRING_CONTROL and KEYRING_KIND, which the last
// two groups need. If KEYRING_KIND is set, nothing else is skipped, so CI sets
// it to `file` for the first way.
import 'dart:convert';
import 'dart:ffi' hide Size;
import 'dart:io';
import 'dart:isolate';

import 'package:ffi/ffi.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:logging/logging.dart';
import 'package:oidc_core/oidc_core.dart';
import 'package:oidc_default_store/oidc_default_store.dart';
import 'package:oidc_default_store/src/file_lock.dart';
import 'package:oidc_default_store/src/linux_libsecret.dart';
import 'package:oidc_default_store/src/linux_token_file.dart';
import 'package:oidc_default_store/src/token_file.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:shared_preferences_platform_interface/in_memory_shared_preferences_async.dart';
import 'package:shared_preferences_platform_interface/shared_preferences_async_platform_interface.dart';

final String? _control = Platform.environment['KEYRING_CONTROL'];
final String? _kind = Platform.environment['KEYRING_KIND'];

/// The file of libsecret, if there is no KEYRING_CONTROL.
late final String _testKeyring;

/// Sends a line to `keyring_restart.py`, which lists what it knows.
Future<void> _tell(String command) async =>
    expect(await _ask(command), 'ok', reason: command);

Future<String> _ask(String command) async {
  final address = InternetAddress(_control!, type: InternetAddressType.unix);
  final socket = await Socket.connect(address, 0);
  socket.writeln(command);
  final answer = await utf8.decodeStream(socket);
  await socket.close();
  return answer.trim();
}

/// Sets a variable for libsecret, or removes it.
void _setEnvironment(String name, String? value) => using((arena) {
  final process = DynamicLibrary.process();
  final cName = name.toNativeUtf8(allocator: arena);
  if (value == null) {
    process.lookupFunction<
      Int Function(Pointer<Utf8>),
      int Function(Pointer<Utf8>)
    >('unsetenv')(cName);
  } else {
    process.lookupFunction<
      Int Function(Pointer<Utf8>, Pointer<Utf8>, Int),
      int Function(Pointer<Utf8>, Pointer<Utf8>, int)
    >('setenv')(cName, value.toNativeUtf8(allocator: arena), 1);
  }
});

/// What is in the keyring, as schema and label of an entry with its secret.
Map<(String?, String), String> _entries(Map<String, String> attributes) =>
    using(
      (arena) => {
        for (final entry in Libsecret(arena).search(attributes))
          (entry.schema, entry.label): utf8.decode(entry.read()),
      },
    );

/// The secret of every entry, in no order.
List<String> _secrets(Map<String, String> attributes) => using(
  (arena) => [
    for (final entry in Libsecret(arena).search(attributes))
      utf8.decode(entry.read()),
  ],
);

/// The number and the id of every entry, in no order.
List<({String? number, String? id})> _numbers(Map<String, String> attributes) =>
    using(
      (arena) => [
        for (final entry in Libsecret(arena).search(attributes))
          (number: entry.attribute('number'), id: entry.attribute('id')),
      ],
    );

void _delete(Map<String, String> attributes) =>
    using((arena) => Libsecret(arena).search(attributes).single.delete());

/// How the store writes [values].
String _encoded(Map<String, String> values) =>
    'v1.${base64Url.encode(utf8.encode(jsonEncode(values)))}';

void _store(
  Map<String, String> attributes,
  String secret, {
  String label = 'label',
}) => using(
  (arena) => Libsecret(arena).store(attributes, label, utf8.encode(secret)),
);

Matcher _throwsFailure({required bool unreadable}) => throwsA(
  isA<TokenFileException>().having(
    (e) => e.unreadable,
    'unreadable',
    unreadable,
  ),
);

/// Adds twenty values, one at a time.
Future<void> _addTwenty((String folder, String app, String name) message) {
  final (folder, app, name) = message;
  final file = LinuxTokenFile(() async => folder, applicationId: app);
  return Future.wait([
    for (var i = 0; i < 20; i++) file.change({'$name$i': '$i'}),
  ]);
}

/// Does everything in turns, also with an app that has no entry.
Future<void> _useOften((String folder, String app, String name) message) async {
  final (folder, app, name) = message;
  final file = LinuxTokenFile(() async => folder, applicationId: app);
  // In the same folder, because a process has only one lock.
  final newApp = LinuxTokenFile(() async => folder, applicationId: '$app.new');
  for (var i = 0; i < 10; i++) {
    await file.change({name: '$i'});
    // `expect` only works in the isolate of the test.
    if ((await file.read())[name] != '$i' ||
        (await file.readPluginValues('oidc.')).isNotEmpty ||
        !await file.removePluginValues('oidc.') ||
        // The number in the folder is the one of the first app.
        (await newApp.read())[TokenFile.startedOver] != '1') {
      throw StateError('Round $i of $name found something else.');
    }
  }
}

/// The connection to the keyring service that everybody in the process gets from
/// libsecret, such as a plugin.
int _sharedConnection() => using((arena) {
  final libsecret = DynamicLibrary.open('libsecret-1.so.0');
  return libsecret
      .lookupFunction<
        Pointer<Void> Function(Int, Pointer<Void>, Pointer<Void>),
        Pointer<Void> Function(int, Pointer<Void>, Pointer<Void>)
      >('secret_service_get_sync')(0, nullptr, nullptr)
      .address;
});

/// Longer than any call takes that doesn't hang.
const _soon = Duration(seconds: 20);

// For an isolate of their own, because they block it if they hang.

Future<void> _openDefaultKeyring(Map<String, String> _) async =>
    using((arena) => Libsecret(arena).openDefaultKeyring());

Future<void> _storeAnother(Map<String, String> attributes) async =>
    _store({...attributes, 'id': 'another'}, '');

Future<void> _deleteAll(Map<String, String> attributes) async => using((arena) {
  for (final entry in Libsecret(arena).search(attributes)) {
    entry.delete();
  }
});

Future<void> _storeAfterASecond(Map<String, String> attributes) async =>
    using((arena) {
      final keyring = Libsecret(arena);
      sleep(const Duration(seconds: 1));
      keyring.store(attributes, 'label', []);
    });

/// Until the end of the test, a critical message of GLib doesn't end the run.
/// libsecret has one if the keyring service ends while its question is open.
void _allowCriticals() {
  final setFatal = DynamicLibrary.open('libsecret-1.so.0')
      .lookupFunction<Int Function(Int), int Function(int)>(
        'g_log_set_always_fatal',
      );
  const errors = 1 << 2;
  final before = setFatal(errors);
  addTearDown(() => setFatal(before));
}

void main() {
  final skip = !Platform.isLinux
      ? 'It needs Linux.'
      : () {
          try {
            Libsecret.applicationId;
            return null;
          } on TokenFileException catch (e) {
            // The jobs that are there for them have to run them.
            return _kind == null ? e.problem : null;
          }
        }();

  late Directory folder;
  late String app;
  late LinuxTokenFile file;
  var count = 0;

  /// Every app has a folder of its own, as on a real system.
  LinuxTokenFile open(String id) => LinuxTokenFile(
    () async => id == app ? folder.path : '${folder.path}/$id',
    applicationId: id,
  );

  Map<String, String> ownEntry({int? number, String id = ''}) => {
    'xdg:schema': 'oidc_default_store',
    'application': app,
    if (number != null) ...{'number': '$number', 'id': id},
  };
  Map<String, String> pluginEntry() => {'account': '$app.secureStorage'};

  setUpAll(() {
    if (skip == null && _control == null) {
      final folder = Directory.systemTemp.createTempSync('oidc_keyring');
      addTearDown(() => folder.deleteSync(recursive: true));
      _setEnvironment('SECRET_BACKEND', 'file');
      _testKeyring = '${folder.path}/keyring';
      _setEnvironment('SECRET_FILE_TEST_PATH', _testKeyring);
      _setEnvironment('SECRET_FILE_TEST_PASSWORD', 'a password');
    }
  });

  setUp(() {
    folder = Directory.systemTemp.createTempSync('oidc_linux');
    addTearDown(() => folder.deleteSync(recursive: true));
    // Every test has an entry of its own.
    app = 'com.example.test$pid.n${count++}';
    file = open(app);
  });

  // For the groups with a keyring that can be locked.
  const prefix = 'oidc.a.secureTokens.';
  final failure = _throwsFailure(unreadable: false);

  Future<void> storeBoth() async {
    await file.change({'a': '1'});
    _store(pluginEntry(), '{"${prefix}currentToken":"a"}');
  }

  Future<void> expectAllFail() async {
    await expectLater(file.read(), failure);
    await expectLater(file.change({'b': '2'}, startOver: true), failure);
    await expectLater(file.readPluginValues(prefix), failure);
    await expectLater(file.removePluginValues(prefix), failure);
  }

  group('LinuxTokenFile', skip: skip, () {
    group('its own entry', () {
      Set<String?> numbers() => {
        for (final (:number, id: _) in _numbers(ownEntry())) number,
      };

      /// Hides the entry with [number], as KeePassXC does with a locked
      /// database, or as if the user had deleted it. The result shows it again.
      void Function() hide(int number) {
        final attributes = {...ownEntry(), 'number': '$number'};
        final id = _numbers(attributes).single.id!;
        final content = _secrets(attributes).single;
        _delete(attributes);
        return () => _store(ownEntry(number: number, id: id), content);
      }

      test('is empty at first and gives every value back', () async {
        expect(await file.read(), isEmpty);
        final values = {
          'long': 'a' * 300000,
          'other': 'Zoë "Z" \\ 北\n\u0001{}',
          '': '',
        };
        expect(await file.change(values), isFalse);
        expect(await open(app).read(), values);
      });

      test('holds nothing that a text keyring damages', () async {
        await file.change({r'"\': 'Zoë "Z" \\\n'});
        expect(_secrets(ownEntry()).single, matches(RegExp(r'^v1\.[\w=-]+$')));
      });

      test('changes in one step, and only without a given value', () async {
        await file.change({'a': '1', 'b': '2'});
        await file.change({'a': null, 'c': '3'}, unless: 'x');
        await file.change({'d': '4'}, unless: 'b');
        expect(await file.read(), {'b': '2', 'c': '3'});
        expect(_secrets(ownEntry()), hasLength(1));
      });

      test('is apart from the one of another app', () async {
        await open('$app.b').change({'a': '1'});
        expect(await file.read(), isEmpty);
      });

      test('keeps what two isolates store at the same time', () async {
        await Future.wait([
          for (final name in ['a', 'b'])
            Isolate.run(
              // Only the message is sent.
              _bind(_addTwenty, (folder.path, app, name)),
            ),
        ]);
        expect(await file.read(), hasLength(40));
      });

      for (final (name, call) in <(String, Future<void> Function())>[
        ('read', () => file.read()),
        ('change', () => file.change({'a': '1'})),
        ('readPluginValues', () => file.readPluginValues('oidc.')),
        ('removePluginValues', () => file.removePluginValues('oidc.')),
      ]) {
        test('is used by nobody else during $name', () async {
          var isFree = false;
          late final Future<bool> wasFree;
          await withFileLock(
            '${folder.path}/oidc_default_store.lock',
            const Duration(seconds: 5),
            () async {
              wasFree = call().then((_) => isFree);
              await Future<void>.delayed(const Duration(milliseconds: 500));
              isFree = true;
            },
          );
          expect(await wasFree, isTrue);
        });
      }

      test('has what another copy of the app stores', () async {
        await file.change({'a': '1'});
        final keyring = File(_testKeyring);
        final before = keyring.readAsBytesSync();
        await file.change({'a': '2'});
        // As if the other copy had stored 1 again.
        keyring.writeAsBytesSync(before);
        expect(await file.read(), {'a': '1'});
      }, skip: _control == null ? null : 'It is about the file of libsecret.');

      test('leaves the main context of the thread as it was', () {
        // A plugin on the same thread would never get an answer otherwise.
        final context = DynamicLibrary.open('libsecret-1.so.0')
            .lookupFunction<Pointer<Void> Function(), Pointer<Void> Function()>(
              'g_main_context_get_thread_default',
            );
        _store(ownEntry(), _encoded({'a': '1'}));
        expect(context(), nullptr);
      });

      test('can be used by several isolates at the same time', () async {
        await Future.wait([
          for (final name in ['a', 'b', 'c'])
            Isolate.run(_bind(_useOften, (folder.path, app, name))),
        ]);
        expect(await file.read(), {'a': '9', 'b': '9', 'c': '9'});
      }, timeout: const Timeout(Duration(minutes: 1)));

      test('runs the calls in the order in which they were made', () async {
        await Future.wait([
          // A call that comes after the next one does nothing.
          for (var i = 0; i < 20; i++)
            open(app).change({'$i': ''}, unless: '${i + 1}'),
        ]);
        expect(await file.read(), hasLength(20));
      });

      for (final (name, content) in [
        ('empty', ''),
        ('damaged', 'v1.no base64'),
        ('of a later version', 'v2.e30='),
        ('of somebody else', '{"a": "1"}'),
      ]) {
        test('stays as it is if it is $name', () async {
          _store(ownEntry(), content);
          final failure = _throwsFailure(unreadable: true);
          await expectLater(file.read(), failure);
          await expectLater(file.change({'a': '1'}), failure);
          expect(_secrets(ownEntry()), [content]);
        });
      }

      test('starts over next to the one it could not read', () async {
        _store(ownEntry(number: 10), 'v2.e30=');
        expect(await file.change({'a': '1'}, startOver: true), isTrue);
        expect(await file.read(), {TokenFile.startedOver: '10', 'a': '1'});

        expect(await file.change({'b': '2'}, startOver: true), isFalse);
        expect(await file.read(), hasLength(3));
        expect(
          _secrets(ownEntry()),
          unorderedEquals(['v2.e30=', startsWith('v1.')]),
        );
      });

      test('keeps the last three it could not read', () async {
        for (var i = 1; i <= 4; i++) {
          _store(ownEntry(number: i), 'v2.$i');
        }
        expect(await file.change({'a': '1'}, startOver: true), isTrue);
        expect(
          _secrets(ownEntry()),
          unorderedEquals(['v2.4', 'v2.3', 'v2.2', startsWith('v1.')]),
        );
      });

      test('is the one with the highest number', () async {
        const session = 'oidc.a.secureTokens.';
        String content(int number) =>
            _encoded({importMark(session): '', '${session}a': '$number'});
        // 10, so that they are not compared as text.
        for (final number in [2, 4, 10, 3, 1]) {
          _store(ownEntry(number: number), content(number));
        }
        expect(await file.read(), containsPair('${session}a', '10'));

        // As if it was hidden when the other one with the number was made.
        await Future<void>.delayed(const Duration(seconds: 1));
        _store(ownEntry(number: 10, id: 'other'), content(11));
        expect(await file.read(), containsPair('${session}a', '11'));
      });

      test('never replaces one that was hidden', () async {
        // Only the id differs from the one of a first entry that is hidden, for
        // which the one of another app stands here.
        await file.change({'a': '1'});
        await open('$app.b').change({'a': '1'});
        final (:number, :id) = _numbers(ownEntry()).single;
        final other = _numbers({...ownEntry(), 'application': '$app.b'}).single;
        expect(number, '1');
        expect(other.number, '1');
        expect(other.id, isNot(anyOf(isNull, id)));
      });

      for (final (name, content) in [
        ('empty', ''),
        ('half', _encoded({'c': '3' * 30}).substring(0, 20)),
      ]) {
        test('of which there is only $name still counts', () async {
          // Somebody signed out in it, which nobody can see any more.
          const token = 'oidc.a.secureTokens.currentToken';
          _store(ownEntry(number: 1), _encoded({token: 'old'}));
          _store(ownEntry(number: 2), content);
          await expectLater(file.read(), _throwsFailure(unreadable: true));
          expect(await file.change({'b': '2'}, startOver: true), isTrue);
          expect(await file.read(), {TokenFile.startedOver: '2', 'b': '2'});
          expect(_secrets(ownEntry()), hasLength(3));
        });
      }

      test('is not an older one if the current one is gone', () async {
        _store(ownEntry(number: 1), _encoded({'a': '1'}));
        _store(ownEntry(number: 2), 'v2.e30=');
        await file.change({'b': '2'}, startOver: true);
        _delete(ownEntry(number: 2));
        final show = hide(3);
        final failure = _throwsFailure(unreadable: true);
        await expectLater(file.read(), failure);
        await expectLater(file.change({'c': '3'}), failure);

        expect(await file.change({'c': '3'}, startOver: true), isTrue);
        // Higher than the one that is gone, which can come back.
        expect(numbers(), {'1', '4'});
        expect(await file.read(), {TokenFile.startedOver: '3', 'c': '3'});

        show();
        await file.change({'d': '4'});
        // The one that was made because 2 could not be read is merged. What is
        // behind 2 still doesn't count.
        expect(numbers(), {'1', '4'});
        expect(await file.read(), {
          TokenFile.startedOver: '2',
          'b': '2',
          'c': '3',
          'd': '4',
        });
      });

      test(
        'that is missing counts later, also if a merged one stays',
        () async {
          for (final (number, content) in [
            (1, {'a': '1'}),
            (2, {'b': '2'}),
            (3, {'c': '3', TokenFile.startedOver: '2'}),
            (4, {'d': '4', TokenFile.startedOver: '3'}),
          ]) {
            _store(ownEntry(number: number), _encoded(content));
          }
          final showSecond = hide(2);
          final showThird = hide(3);
          showThird();
          await file.change({'e': '5'});
          expect(numbers(), {'1', '4'});
          // As if it could not be deleted.
          showThird();
          final merged = {'c': '3', 'd': '4', 'e': '5'};
          expect(await file.read(), {TokenFile.startedOver: '2', ...merged});

          showSecond();
          final all = {'a': '1', 'b': '2', ...merged};
          expect(await file.read(), all);
          await file.change({'f': '6'});
          expect(await file.read(), {...all, 'f': '6'});
          expect(numbers(), {'3', '4'});
          // What is removed does not come back out of the one that stays.
          await file.change({'c': null});
          expect(await file.read(), {...all, 'f': '6'}..remove('c'));
        },
      );

      test(
        'that is missing counts later, also if it was the only one',
        () async {
          await file.change({'a': '1'});
          final show = hide(1);
          expect(await file.read(), {TokenFile.startedOver: '1'});
          expect(await file.change({'b': '2'}), isFalse);
          expect(await file.read(), {TokenFile.startedOver: '1', 'b': '2'});
          show();
          expect(await file.read(), {'a': '1', 'b': '2'});
        },
      );

      test('that is older stays out after a sign-in is given up', () async {
        const token = '${prefix}currentToken';
        const nonce = '${prefix}nonce';
        final signedOut = {importMark(prefix): ''};
        await file.change({...signedOut, token: 'old'});
        final showFirst = hide(1);
        await file.change({...signedOut, token: 'new'});
        await file.change({token: null});
        showFirst();
        final showSecond = hide(2);

        expect(await file.change({nonce: 'a'}, startOver: true), isTrue);
        expect(await file.read(), {TokenFile.startedOver: '2', nonce: 'a'});
        // Another change must not forget it.
        await file.change({nonce: null});
        expect(await file.read(), {TokenFile.startedOver: '2'});
        expect(numbers(), {'1', '3'});

        showSecond();
        expect(await file.read(), signedOut);
        await file.change({'a': '1'});
        expect(await file.read(), {...signedOut, 'a': '1'});
        expect(numbers(), {'3'});
      });

      test('that is older stays out for the other managers', () async {
        SharedPreferences.setMockInitialValues({});
        SharedPreferencesAsyncPlatform.instance =
            InMemorySharedPreferencesAsync.empty();
        const tokens = OidcStoreNamespace.secureTokens;
        late OidcDefaultStore store;
        Future<void> start() =>
            (store = OidcDefaultStore()..testTokenFile = open(app)).init();
        Future<void> signIn(String token) => store.set(
          tokens,
          key: 'currentToken',
          value: token,
          // The first letter of the token.
          managerId: token[0],
        );
        Future<String?> token(String id) =>
            store.get(tokens, key: 'currentToken', managerId: id);
        final isError = throwsA(isA<OidcException>());

        await start();
        for (final token in ['a1', 'b1', 'c1']) {
          await signIn(token);
        }
        final showFirst = hide(1);
        await start();
        for (final token in ['a2', 'b2', 'c2']) {
          await signIn(token);
        }
        await store.remove(tokens, key: 'currentToken', managerId: 'b');
        showFirst();
        final showSecond = hide(2);

        await start();
        await expectLater(token('a'), isError);
        await signIn('a3');
        for (var i = 0; i < 2; i++) {
          expect(await token('a'), 'a3');
          expect(await token('b'), isNull);
          await expectLater(token('c'), isError);
          await start();
        }
        showSecond();
        expect(await token('a'), 'a3');
        expect(await token('b'), isNull);
        expect(await token('c'), 'c2');
      });

      test('is the newest one there if its number is not known', () async {
        await file.change({'a': '1'});
        _store(ownEntry(number: 0), _encoded({'b': '2'}));
        _delete({...ownEntry(), 'number': '1'});
        final number = File('${folder.path}/oidc_default_store.number');
        expect(number.readAsStringSync(), '1');
        number.deleteSync();
        expect(await file.read(), {'b': '2'});
      });

      test('comes back once it can be read again', () async {
        const a = 'oidc.a.secureTokens.';
        const b = 'oidc.b.secureTokens.';
        final older = {
          importMark(a): '',
          '${a}currentToken': 'old',
          importMark(b): '',
          '${b}currentToken': 'b',
        };
        final newer = {importMark(a): '', '${a}currentToken': 'new'};
        final merged = {...older, ...newer};
        // Stored first, so that nothing but the number tells which is newer.
        _store(ownEntry(number: 2), _encoded(newer));
        _store(ownEntry(number: 1), _encoded(older));
        expect(await file.read(), merged);
        expect(_secrets(ownEntry()), hasLength(2));

        expect(await file.change({'c': '3'}), isFalse);
        expect(await file.read(), {...merged, 'c': '3'});
        expect(_secrets(ownEntry()), hasLength(1));
      });

      test('stays if a newer one cannot be read', () async {
        _store(ownEntry(number: 1), _encoded({'a': '1'}));
        _store(ownEntry(number: 2), 'v2.e30=');
        _store(ownEntry(number: 3), _encoded({'b': '2'}));
        await file.change({'c': '3'});
        expect(await file.read(), {
          TokenFile.startedOver: '2',
          'b': '2',
          'c': '3',
        });
        expect(_secrets(ownEntry()), hasLength(3));
      });
    });

    group("the plugin's entry", () {
      const values = {
        '${prefix}currentToken': 'old "token"',
        'oidc.b.secureTokens.currentToken': 'b',
        // Of a manager with the id `a.secureTokens`.
        '${prefix}secureTokens.currentToken': 'c',
        'key of the app': r'Zoë \',
      };

      /// The schema name that the plugin really stores up to 3.0.3.
      Map<String, String> withWrongName() => {
        ...pluginEntry(),
        'xdg:schema': '+',
      };
      String rightName() => '$app/FlutterSecureStorage';
      Map<String, String> withRightName() => {
        ...pluginEntry(),
        'xdg:schema': rightName(),
      };

      test('gives the values of one manager, and stays as it is', () async {
        _store(withWrongName(), jsonEncode(values), label: rightName());
        expect(await file.readPluginValues(prefix), {
          '${prefix}currentToken': 'old "token"',
        });
        expect(_entries(pluginEntry()), {
          ('+', rightName()): jsonEncode(values),
        });
      });

      for (final content in ['', 'null', '{}']) {
        test('has nothing if it is "$content"', () async {
          _store(withWrongName(), content);
          expect(await file.readPluginValues(prefix), isEmpty);
          expect(await file.removePluginValues(prefix), isTrue);
          expect(_secrets(pluginEntry()), [content]);
        });
      }

      test('has nothing if there is none', () async {
        expect(await file.readPluginValues(prefix), isEmpty);
        expect(await file.removePluginValues(prefix), isTrue);
        expect(_entries(pluginEntry()), isEmpty);
      });

      test('counts with the right name if there are two', () async {
        String entry(String token) =>
            jsonEncode({...values, '${prefix}currentToken': token});
        _store(withRightName(), entry('new'), label: rightName());
        // Changed last, for example by removePluginValues.
        await Future<void>.delayed(const Duration(seconds: 1));
        _store(withWrongName(), entry('old'), label: rightName());
        expect(await file.readPluginValues(prefix), {
          '${prefix}currentToken': 'new',
        });
      });

      test('loses the values of one manager, and nothing else', () async {
        final left = {...values}..remove('${prefix}currentToken');
        // Up to 1.1.3 the plugin writes with tabs.
        const spaced = JsonEncoder.withIndent('\t');
        _store(withRightName(), jsonEncode(values), label: rightName());
        _store(withWrongName(), spaced.convert(values), label: rightName());
        expect(await file.removePluginValues(prefix), isFalse);
        expect(_entries(pluginEntry()), {
          (rightName(), rightName()): jsonEncode(left),
          ('+', rightName()): jsonEncode(left),
        });
        expect(await file.readPluginValues(prefix), isEmpty);
        expect(await file.removePluginValues(prefix), isTrue);
      });

      for (final (name, content) in [
        ('damaged', '{"${prefix}currentToken": "a'),
        ('no object', '["${prefix}currentToken"]'),
        ('not only text', '{"${prefix}currentToken": "a", "b": 1}'),
      ]) {
        test('stays as it is if it is $name', () async {
          _store(withWrongName(), content);
          final warnings = <LogRecord>[];
          final logs = Logger.root.onRecord.listen(warnings.add);
          addTearDown(logs.cancel);
          expect(await file.removePluginValues(prefix), isFalse);
          expect(_secrets(pluginEntry()), [content]);
          expect(warnings.single.message, isNot(contains('currentToken')));
        });
      }

      test('is an error if the token itself is damaged', () async {
        _store(
          withWrongName(),
          '{"${prefix}currentToken":1,"${prefix}currentUserInfo":"a","b":"c"}',
        );
        await expectLater(
          file.readPluginValues(prefix),
          _throwsFailure(unreadable: true),
        );
        // That is about one manager.
        expect(await file.readPluginValues('oidc.b.secureTokens.'), isEmpty);
        expect(await file.removePluginValues(prefix), isFalse);
        expect(_secrets(pluginEntry()), ['{"b":"c"}']);
        expect(await file.readPluginValues(prefix), isEmpty);
      });

      test('goes without another value that is damaged, and says so', () async {
        _store(
          withWrongName(),
          '{"${prefix}currentToken":"a","${prefix}currentUserInfo":1,"b":2}',
        );
        final warnings = <LogRecord>[];
        final logs = Logger.root.onRecord.listen(warnings.add);
        addTearDown(logs.cancel);
        expect(await file.readPluginValues(prefix), {
          '${prefix}currentToken': 'a',
        });
        expect(warnings.single.message, contains('1 of the values'));
      });

      // GNOME Keyring does that to a quote if the keyring has no password.
      test('has nothing if it is damaged, and says so', () async {
        _store(withWrongName(), '{');
        final warnings = <LogRecord>[];
        final logs = Logger.root.onRecord.listen(warnings.add);
        addTearDown(logs.cancel);
        expect(await file.readPluginValues(prefix), isEmpty);
        expect(warnings.single.message, contains('damaged'));
      });

      /// What 0.5 to 2.x store by default.
      void storePlaintext() {
        SharedPreferences.setMockInitialValues({});
        SharedPreferencesAsyncPlatform.instance =
            InMemorySharedPreferencesAsync.withData({
              'oidc.keys.secureTokens': ['currentToken'],
              'oidc.secureTokens.currentToken': 'plaintext',
            });
      }

      for (final (ending, newToken) in [
        ('sign-in', 'new'),
        ('sign-out', null),
      ]) {
        test(
          'wins with a damaged token over plaintext, until a $ending',
          () async {
            storePlaintext();
            _store(withWrongName(), '{"oidc.secureTokens.currentToken":1}');
            const tokens = OidcStoreNamespace.secureTokens;
            const key = 'currentToken';
            Future<OidcDefaultStore> start() async {
              final store = OidcDefaultStore()..testTokenFile = open(app);
              await store.init();
              return store;
            }

            Future<String?> token(OidcDefaultStore store) =>
                store.get(tokens, key: key);
            await expectLater(
              start().then(token),
              throwsA(isA<OidcException>()),
            );
            final store = await start();
            await (newToken == null
                ? store.remove(tokens, key: key)
                : store.set(tokens, key: key, value: newToken));
            expect(await token(store), newToken);
            expect(await token(await start()), newToken);
            expect(_secrets(pluginEntry()), ['{}']);
          },
        );
      }

      test('does not end a session in plaintext if it is damaged', () async {
        storePlaintext();
        _store(withWrongName(), '{');
        for (var start = 0; start < 2; start++) {
          final store = OidcDefaultStore()..testTokenFile = open(app);
          await store.init();
          expect(
            await store.get(
              OidcStoreNamespace.secureTokens,
              key: 'currentToken',
            ),
            'plaintext',
          );
        }
        expect(await file.read(), containsValue('plaintext'));
      });

      test('is not looked for without a GApplication', () async {
        final file = LinuxTokenFile(() async => folder.path);
        final warnings = <LogRecord>[];
        final logs = Logger.root.onRecord.listen(warnings.add);
        addTearDown(logs.cancel);
        expect(await file.readPluginValues(prefix), isEmpty);
        expect(warnings.single.message, contains('GApplication'));
        expect(await file.removePluginValues(prefix), isTrue);
      });
    });
  });

  group(
    'with GNOME Keyring',
    skip: skip ?? (_kind != 'gnome' ? 'It needs keyring_restart.py.' : null),
    () {
      setUp(storeBoth);

      // The next two have to be first and in this order. The script closes every
      // question for a password, and after that the store doesn't ask again in
      // this process.
      test('a keyring that can be opened gives its entries back', () async {
        addTearDown(() => _tell('default'));
        await _tell('plain-default');
        final newApp = open('$app.b');
        for (final number in [2, 4, 5, 3, 1]) {
          _store({
            ...ownEntry(number: number),
            'application': '$app.b',
          }, _encoded({'a': '$number', importMark('a'): ''}));
        }
        await _tell('lock-other');
        expect(await newApp.read(), containsPair('a', '5'));
        // Also if the search finds nothing in it.
        await _tell('lock-other');
        expect(await open('$app.c').read(), isEmpty);
      });

      test('a locked keyring is an error, and is asked for once', () async {
        addTearDown(() => _tell('unlock'));
        final before = int.parse(await _ask('questions'));
        await _tell('lock');
        await expectAllFail();
        // Also without an entry: KeePassXC does not show it then.
        await expectLater(open('$app.b').read(), failure);
        await expectLater(open('$app.b').readPluginValues(prefix), failure);
        expect(int.parse(await _ask('questions')) - before, 1);
        await _tell('unlock');
        expect(await file.read(), {'a': '1'});
        expect(await file.readPluginValues(prefix), hasLength(1));
      });

      test('a locked keyring is an error in Snap without a portal', () async {
        addTearDown(() => _tell('unlock'));
        _setEnvironment('SNAP_NAME', 'a');
        addTearDown(() => _setEnvironment('SNAP_NAME', null));
        await _tell('lock');
        await expectLater(open('$app.b').read(), failure);
      });

      test('an entry in a locked keyring can be the current one', () async {
        addTearDown(() => _tell('unlock'));
        addTearDown(() => _tell('default'));
        await _tell('other-default');
        _store(ownEntry(number: 0), _encoded({'old': '1'}));
        _store({
          ...pluginEntry(),
          'xdg:schema': 'other',
        }, '{"${prefix}currentToken":"b"}');
        await _tell('lock');
        await expectAllFail();
        await _tell('unlock');
        expect(await file.read(), {'a': '1', 'old': '1'});
      });

      test('without a default keyring only a new app has nothing', () async {
        addTearDown(() => _tell('default'));
        await _tell('no-default');
        expect(await file.read(), {'a': '1'});
        final newApp = open('$app.b');
        expect(await newApp.read(), isEmpty);
        await expectLater(newApp.readPluginValues(prefix), failure);
        await expectLater(newApp.removePluginValues(prefix), failure);
        // The user is asked to create one.
        await expectLater(newApp.change({'a': '1'}), failure);
      });

      test('an entry stays in its keyring if another is the default', () async {
        addTearDown(() => _tell('default'));
        await _tell('other-default');
        await file.change({'b': '2'});
        expect(_secrets(ownEntry()), hasLength(1));
        expect(await file.read(), {'a': '1', 'b': '2'});
        await file.removePluginValues(prefix);
        expect(_secrets(pluginEntry()), ['{}']);
      });

      test('goes on after the keyring service was gone', () async {
        // Has to be cleaned up in any case, or the other tests fail as well.
        var isRunning = true;
        addTearDown(() async => isRunning ? null : await _tell('start'));
        await _tell('stop');
        isRunning = false;
        await expectAllFail();
        await _tell('start');
        isRunning = true;
        expect(await file.read(), {'a': '1'});
        await file.change({'b': '2'});
        expect(await file.read(), {'a': '1', 'b': '2'});
      });

      test('the connection of a plugin stays as it is', () async {
        final before = _sharedConnection();
        await file.change({'b': '2'});
        await file.removePluginValues(prefix);
        expect(_sharedConnection(), before);
      });
    },
  );

  group(
    'with a service like KWallet and KeePassXC',
    skip:
        skip ?? (_kind != 'lookalike' ? 'It needs keyring_restart.py.' : null),
    () {
      Future<int> questionsIn(Future<void> Function() body) async {
        final before = int.parse(await _ask('questions'));
        await body();
        return int.parse(await _ask('questions')) - before;
      }

      setUp(() async {
        await _tell('kwallet');
        await storeBoth();
      });
      tearDown(() async {
        await _tell('unlock');
        await _tell('kwallet');
      });

      // The last test has to be the last one: after it, the store doesn't ask
      // again in this process.
      test('KWallet opens a locked wallet', () async {
        await _tell('accept');
        await _tell('lock');
        final questions = await questionsIn(() async {
          expect(await file.read(), {'a': '1'});
          expect(await file.readPluginValues(prefix), hasLength(1));
        });
        expect(questions, 1);
      });

      test('KeePassXC asks for the database, then for the entry', () async {
        await _tell('accept');
        await _tell('keepassxc');
        await _tell('lock');
        final questions = await questionsIn(() async {
          expect(await file.read(), {'a': '1'});
          await file.change({'b': '2'});
          expect(await file.read(), {'a': '1', 'b': '2'});
        });
        expect(questions, 2);
      });

      test('KeePassXC asks only once before an old entry is deleted', () async {
        _store(ownEntry(number: 0), _encoded({'old': '1'}));
        await _tell('accept');
        await _tell('keepassxc');
        // The user allows the use of the entries.
        expect(await file.read(), {'a': '1', 'old': '1'});
        await _tell('refuse');
        final questions = await questionsIn(() async {
          for (var i = 0; i < 3; i++) {
            await file.change({'b': '$i'});
          }
        });
        expect(questions, 1);
        expect(await file.read(), {'a': '1', 'old': '1', 'b': '2'});
        expect(_numbers(ownEntry()), hasLength(2));
      });

      test('nobody is asked where that would freeze the app', () async {
        await _tell('accept');
        await _tell('lock');
        final questions = await questionsIn(() async {
          using((arena) {
            final keyring = Libsecret(arena);
            final isLocked = throwsA(isA<TokenFileException>());
            expect(() => keyring.openDefaultKeyring(ask: false), isLocked);
            expect(() => keyring.search(ownEntry(), ask: false), isLocked);
          });
        });
        expect(questions, 0);
      });

      for (final (ending, command) in [
        ('before it asks', 'end-before'),
        ('while it asks', 'end-during'),
        ('and answers later', 'answer-late'),
      ]) {
        for (final (action, isLocked, use) in [
          ('open the keyring', true, _openDefaultKeyring),
          ('store an entry', false, _storeAnother),
          ('delete an entry', false, _deleteAll),
        ]) {
          test('no wait to $action if the service ends $ending', () async {
            _allowCriticals();
            addTearDown(() => _tell('restart'));
            await _tell('accept');
            await _tell('keepassxc');
            // The user allows the use of the entries, so that this isn't the
            // question at which the service ends.
            await file.read();
            if (isLocked) {
              await _tell('lock');
            }
            await _tell(command);
            await expectLater(
              Isolate.run(_bind(use, pluginEntry())).timeout(_soon),
              failure,
            );
            // For an answer that comes when nobody waits any more.
            await Future<void>.delayed(const Duration(seconds: 1));
            await _tell('restart');
            await _tell('unlock');
            await _tell('kwallet');
            expect(await file.read(), containsPair('a', '1'));
            await file.change({'b': '2'});
            expect(await file.read(), {'a': '1', 'b': '2'});
          });
        }
      }

      test('no wait if the service ended before it was asked', () async {
        addTearDown(() => _tell('restart'));
        await _tell('stop-soon');
        await expectLater(
          Isolate.run(_bind(_storeAfterASecond, ownEntry())).timeout(_soon),
          failure,
        );
      });

      test('an entry that the user refuses is not stored', () async {
        await _tell('keepassxc');
        await _tell('refuse');
        final newApp = open('$app.new');
        await expectLater(newApp.change({'a': '1'}), failure);
        expect(await newApp.read(), isEmpty);
      });

      test('a refusal is an error, and nobody is asked again', () async {
        await _tell('refuse');
        await _tell('lock');
        final questions = await questionsIn(() async {
          await expectAllFail();
          await expectLater(open('$app.new').read(), failure);
          // It asks at every search in a locked database.
          await _tell('keepassxc');
          await expectAllFail();
          await expectLater(open('$app.new').read(), failure);
        });
        expect(questions, 1);
        await _tell('kwallet');
        await _tell('unlock');
        expect(await file.read(), {'a': '1'});
        expect(await file.readPluginValues(prefix), hasLength(1));
      });
    },
  );
}

Future<void> Function() _bind<T>(Future<void> Function(T) run, T message) =>
    () => run(message);
