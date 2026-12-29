// GNOME Keyring keeps a keyring without a password as a text file and can't read
// a value with a quote back from it. `flutter_secure_storage` keeps all values of
// an app in one entry, so one such value costs all of them. The E2E job on Linux
// runs against the real daemon.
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

import 'support/signed_in_app.dart';

const _tokens = OidcStoreNamespace.secureTokens;
const _token = 'currentToken';
const _registration = 'client_registration.https://op.example.com';

/// What a manager stores for one sign-in.
Map<String, String> _savedAt(DateTime time) => {
  _token: jsonEncode({
    'access_token': 'token of $time',
    'expiresInReferenceDate': time.toIso8601String(),
  }),
  'userInfo': jsonEncode({'name': 'Zoë "Z" \\ 北\n', 'at': '$time'}),
  'userAttributes': jsonEncode({'at': '$time'}),
  _registration: jsonEncode({'client_id': 'app'}),
};

/// What a manager writes for one session.
const _session = {_token, 'userInfo', 'userAttributes'};

/// The entry of one app in a keyring without a password.
class _Keyring extends MapBase<String, String> {
  final _values = <String, String>{};

  /// What goes wrong after a write.
  void Function(String key)? afterWrite;
  bool failsRead = false;
  bool failsNextRead = false;

  /// Whether it has no password.
  bool isText = true;

  /// Whether the plugin returns no empty value, as the one for Linux does.
  bool dropsEmpty = false;

  /// The daemon reads its file again: after a restart, or after a write.
  void restart() {
    if (isText && jsonEncode(_values).contains(r'\')) {
      _values.clear();
    }
  }

  @override
  String? operator [](Object? key) {
    if (failsRead || failsNextRead) {
      failsNextRead = false;
      throw PlatformException(code: 'Libsecret error');
    }
    final value = _values[key];
    return dropsEmpty && value == '' ? null : value;
  }

  @override
  void operator []=(String key, String value) {
    _values[key] = value;
    afterWrite?.call(key);
  }

  @override
  String? remove(Object? key) => _values.remove(key);

  @override
  void clear() => _values.clear();

  @override
  Iterable<String> get keys => _values.keys;
}

/// An app that keeps its session in plaintext, as 2.x did, until [isUpdated].
class _App extends SignedInApp {
  _App(super.mode)
    : super(registersClient: true, newStore: OidcDefaultStore.insecure);

  bool isUpdated = false;

  @override
  OidcDefaultStore Function() get newStore =>
      isUpdated ? OidcDefaultStore.new : super.newStore;
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  late _Keyring keyring;

  setUp(() {
    debugDefaultTargetPlatformOverride = TargetPlatform.linux;
    keyring = _Keyring();
    FlutterSecureStorage.setMockInitialValues(keyring);
    SharedPreferencesAsyncPlatform.instance =
        InMemorySharedPreferencesAsync.empty();
    SharedPreferences.setMockInitialValues({});
  });

  tearDown(() => debugDefaultTargetPlatformOverride = null);

  /// A new start of the app, after a restart of the keyring.
  Future<OidcDefaultStore> start({
    FlutterSecureStorage? own,
    String prefix = 'oidc',
    bool isWeb = false,
  }) async {
    keyring.restart();
    SharedPreferences.resetStatic();
    final store = OidcDefaultStore(
      storagePrefix: prefix,
      secureStorageInstance: own,
    )..testHostSharesPrefsFile = false;
    await store.init();
    return store..testIsWeb = isWeb;
  }

  Future<Map<String, String>> readAll(OidcDefaultStore store) async =>
      store.getMany(_tokens, keys: _savedAt(DateTime(2026)).keys.toSet());

  /// What 2.x left in shared_preferences.
  Future<void> plaintext(Map<String, String> values) async {
    final prefs = SharedPreferencesAsync();
    await prefs.setStringList('oidc.keys.secureTokens', [...values.keys]);
    for (final MapEntry(:key, :value) in values.entries) {
      await prefs.setString('oidc.secureTokens.$key', value);
    }
  }

  Future<Map<String, String>> leftInPlaintext() async => {
    for (final MapEntry(:key, :value)
        in (await SharedPreferencesAsync().getAll()).entries)
      if (value is String && key.startsWith('oidc.secureTokens.'))
        key.substring('oidc.secureTokens.'.length): value,
  };

  Map<String, String> only(Map<String, String> values) => {
    for (final key in _session) key: values[key]!,
  };

  final session = _savedAt(DateTime.utc(2026));
  final newer = _savedAt(DateTime.utc(2026, 2));
  const own = FlutterSecureStorage();

  for (final storage in [null, own]) {
    group(storage == null ? "the store's own storage" : "an app's storage", () {
      test('keeps a session', () async {
        await (await start(own: storage)).setMany(_tokens, values: session);
        expect(await readAll(await start(own: storage)), session);
        expect(await readAll(await start(own: storage)), session);
      });

      test('keeps a session if the daemon reads its file again after each '
          'write', () async {
        keyring.afterWrite = (_) => keyring.restart();
        final store = await start(own: storage);
        await store.setMany(_tokens, values: session);
        expect(await readAll(store), session);
      });

      // As when the app saves a value of its own with a quote in between.
      test('a sign-in whose token is lost leaves nothing next to the earlier '
          'session', () async {
        await plaintext(session);
        final store = await start(own: storage);
        keyring.afterWrite = (key) =>
            key.endsWith(_token) ? keyring.clear() : null;
        await expectLater(readAll(store), throwsA(isA<OidcException>()));
        await expectLater(
          store.setMany(_tokens, values: newer),
          throwsA(isA<OidcException>()),
        );
        expect(await leftInPlaintext(), session);

        keyring.afterWrite = null;
        final next = await start(own: storage);
        expect(await next.getMany(_tokens, keys: _session), only(session));
        await next.setMany(_tokens, values: newer);
        expect(await leftInPlaintext(), isEmpty);
        expect(await readAll(await start(own: storage)), newer);
      });

      for (final isThrown in [false, true]) {
        for (final isTokenMoved in [false, true]) {
          final fault = isThrown ? 'cannot be written' : 'is lost';
          final before = isTokenMoved ? ', after a move of the token' : '';
          test('a sign-in whose user info $fault keeps its token without the '
              'earlier user info$before', () async {
            await plaintext(session);
            final store = await start(own: storage);
            if (isTokenMoved) {
              await store.get(_tokens, key: _token);
            }
            keyring.afterWrite = (key) {
              if (key.endsWith('userInfo')) {
                keyring.remove(key);
                if (isThrown) {
                  throw PlatformException(code: 'Libsecret error');
                }
              }
            };
            await expectLater(
              store.setMany(_tokens, values: newer),
              throwsA(isA<OidcException>()),
            );

            keyring.afterWrite = null;
            final next = await readAll(await start(own: storage));
            expect(next[_token], newer[_token]);
            expect(next['userInfo'], isNull);
            expect(next['userAttributes'], isNot(session['userAttributes']));
            expect(next[_registration], isNotNull);
          });
        }
      }

      test('a sign-in whose token is lost keeps user info of the earlier '
          'session that was moved already', () async {
        await plaintext(session);
        final store = await start(own: storage);
        await store.get(_tokens, key: 'userInfo');
        final before = {...keyring._values};
        keyring.afterWrite = (key) {
          keyring._values
            ..clear()
            ..addAll(before);
          if (key.endsWith('userInfo')) {
            throw PlatformException(code: 'Libsecret error');
          }
        };
        await expectLater(
          store.setMany(_tokens, values: newer),
          throwsA(isA<OidcException>()),
        );
        keyring.afterWrite = null;
        expect(await readAll(await start(own: storage)), session);
      });

      test(
        'a sign-in whose token is lost keeps the client registration',
        () async {
          await plaintext(session);
          final store = await start(own: storage);
          final registration = await store.get(_tokens, key: _registration);
          keyring.afterWrite = (key) => key.endsWith('userAttributes')
              ? keyring._values.removeWhere((name, _) => name.endsWith(_token))
              : null;
          await expectLater(
            store.setMany(
              _tokens,
              values: {_registration: registration!, ...only(newer)},
            ),
            throwsA(isA<OidcException>()),
          );
          keyring.afterWrite = null;
          expect(await readAll(await start(own: storage)), session);
        },
      );

      test('a refresh whose token cannot be written leaves the session as it '
          'was', () async {
        await plaintext(session);
        final store = await start(own: storage);
        await store.getMany(_tokens, keys: {_token, 'userInfo'});
        final before = {...keyring._values};
        keyring.afterWrite = (_) {
          keyring._values
            ..clear()
            ..addAll(before);
          throw PlatformException(code: 'Libsecret error');
        };
        await expectLater(
          store.setMany(
            _tokens,
            values: {...only(newer), 'userInfo': session['userInfo']!},
          ),
          throwsA(isA<OidcException>()),
        );
        keyring.afterWrite = null;
        expect(await readAll(await start(own: storage)), session);
      });

      test('a failed save keeps a token that another copy of the app has '
          'renewed', () async {
        await plaintext(session);
        final store = await start(own: storage);
        final renewed = _savedAt(DateTime.utc(2026, 3))[_token]!;
        keyring.afterWrite = (key) {
          if (key.endsWith(_registration)) {
            keyring._values.remove(key);
            final name = keyring.keys.singleWhere((k) => k.endsWith(_token));
            keyring._values[name] = toKeyringValue(renewed);
          }
        };
        await expectLater(
          store.setMany(_tokens, values: newer),
          throwsA(isA<OidcException>()),
        );
        keyring.afterWrite = null;
        expect(await store.get(_tokens, key: _token), renewed);
      });

      test('a save fails, and keeps the plaintext, while nothing can be read, '
          'not even before it', () async {
        await plaintext(session);
        final store = await start(own: storage);
        keyring.failsRead = true;
        await expectLater(
          store.setMany(_tokens, values: newer),
          throwsA(isA<OidcException>()),
        );
        expect(await leftInPlaintext(), session);
        keyring.failsRead = false;
        expect(await readAll(await start(own: storage)), newer);
      });

      for (final isOnlyOne in [true, false]) {
        final reads = isOnlyOne ? 'one read' : 'every read';
        test('a refreshed token stays if $reads after saving fails', () async {
          await plaintext(session);
          final store = await start(own: storage);
          keyring.afterWrite = (key) {
            if (key.endsWith(_registration)) {
              keyring
                ..failsNextRead = isOnlyOne
                ..failsRead = !isOnlyOne;
            }
          };
          await expectLater(
            store.setMany(_tokens, values: newer),
            throwsA(isA<OidcException>()),
          );
          keyring
            ..afterWrite = null
            ..failsRead = false;
          expect(await readAll(await start(own: storage)), newer);
        });
      }

      test(
        'a lost write brings no plaintext back that was already replaced',
        () async {
          final store = await start(own: storage);
          await store.setMany(_tokens, values: newer);
          await plaintext(session);
          keyring.afterWrite = (_) => keyring.clear();
          await store.setMany(_tokens, values: newer);
          expect(await leftInPlaintext(), isEmpty);
        },
      );

      test('without an older copy, saving reads nothing back', () async {
        final store = await start(own: storage);
        await store.setMany(_tokens, values: session);
        keyring.afterWrite = (_) => keyring.failsRead = true;
        await store.setMany(_tokens, values: newer);
        keyring
          ..afterWrite = null
          ..failsRead = false;
        expect(await readAll(await start(own: storage)), newer);
      });

      test('keeps a session that is moved from plaintext', () async {
        await plaintext(session);
        expect(await readAll(await start(own: storage)), session);
        expect(await leftInPlaintext(), isEmpty);
        expect(await readAll(await start(own: storage)), session);
      });

      // Each at the first value that is moved, at the last and in between.
      for (var nth = 1; nth <= session.length; nth++) {
        for (final (fault, happens) in <(String, void Function(String))>[
          ('cannot be read back', (_) => keyring.failsRead = true),
          ('is lost with all others', (_) => keyring.clear()),
          (
            'comes back damaged',
            (key) {
              keyring._values[key] = 'oidcb64.v1.damaged';
            },
          ),
        ]) {
          test('moved value $nth $fault: the plaintext stays, and the next '
              'start moves the session', () async {
            await plaintext(session);
            var writes = 0;
            keyring.afterWrite = (key) {
              if (++writes == nth) {
                happens(key);
              }
            };
            await expectLater(
              readAll(await start(own: storage)),
              throwsA(isA<OidcException>()),
            );
            expect(await leftInPlaintext(), session);

            keyring
              ..afterWrite = null
              ..failsRead = false;
            expect(await readAll(await start(own: storage)), session);
            expect(await leftInPlaintext(), isEmpty);
            expect(await readAll(await start(own: storage)), session);
          });
        }
      }

      for (final isMoved in [true, false]) {
        test(
          'a ${isMoved ? 'moved' : 'present'} token that another copy of the '
          'app renews during a move wins',
          () async {
            final store = await start(own: storage);
            if (!isMoved) {
              await store.set(_tokens, key: _token, value: session[_token]!);
            }
            await plaintext(isMoved ? session : ({...session}..remove(_token)));
            if (!isMoved) {
              await SharedPreferencesAsync().setStringList(
                'oidc.keys.secureTokens',
                [...session.keys],
              );
            }
            keyring.afterWrite = (key) {
              if (key.endsWith(_registration)) {
                final name = keyring.keys.singleWhere(
                  (k) => k.endsWith(_token),
                );
                keyring._values[name] = toKeyringValue(newer[_token]!);
              }
            };
            final renewed = {...session, _token: newer[_token]!};
            expect(await readAll(await start(own: storage)), renewed);
            expect(await leftInPlaintext(), isEmpty);
            keyring.afterWrite = null;
            expect(await readAll(await start(own: storage)), renewed);
          },
        );
      }

      test('a write that loses the other values is noticed, even if an earlier '
          'start moved those', () async {
        await plaintext(session);
        var writes = 0;
        keyring.afterWrite = (_) => keyring.failsRead = ++writes == 2;
        await expectLater(
          readAll(await start(own: storage)),
          throwsA(isA<OidcException>()),
        );

        keyring
          ..failsRead = false
          ..afterWrite = (key) => keyring
            ..afterWrite = null
            .._values.removeWhere((other, _) => other != key);
        await expectLater(
          readAll(await start(own: storage)),
          throwsA(isA<OidcException>()),
        );
        expect(await leftInPlaintext(), session);
        expect(await readAll(await start(own: storage)), session);
      });

      test('a value of its own form that is damaged counts as missing, and a '
          'sign-out removes it', () async {
        for (final damaged in [
          'oidcb64.v1.not base64',
          'oidcb64.v1.YQ',
          // Not UTF-8.
          'oidcb64.v1._w==',
          // From a later version.
          'oidcb64.v2.YQ==',
        ]) {
          await (await start(own: storage)).setMany(_tokens, values: session);
          for (final name in [...keyring.keys]) {
            keyring[name] = damaged;
          }
          expect(await readAll(await start(own: storage)), isEmpty);

          final store = await start(own: storage);
          await store.removeMany(
            _tokens,
            keys: await store.getAllKeys(_tokens),
          );
          expect(keyring, isEmpty);
        }
      });

      test('returns every value as it was', () async {
        for (final value in [
          '',
          ' ',
          '=',
          'nonce_-~',
          '"',
          r'\',
          '\u0000\n\t\u001f\u007f',
          'ü北🔑',
          'oidcb64.v1.',
          'oidcb64.v1.YQ==',
        ]) {
          await (await start(
            own: storage,
          )).set(_tokens, key: _token, value: value);
          final store = await start(own: storage);
          expect(await store.get(_tokens, key: _token), value);
        }
      });
    });
  }

  test(
    "a value that 2.x wrote into an app's storage is read as it is, and gets "
    'the new form when it is saved again',
    () async {
      // It has nothing to escape, so it is still there.
      keyring['oidc.secureTokens.nonce'] = 'raw';
      final store = await start(own: own);
      expect(await store.get(_tokens, key: 'nonce'), 'raw');
      expect(keyring['oidc.secureTokens.nonce'], 'raw');

      await store.set(_tokens, key: 'nonce', value: 'next');
      expect(keyring['oidc.secureTokens.nonce'], isNot('next'));
      expect(await (await start(own: own)).get(_tokens, key: 'nonce'), 'next');
    },
  );

  test('an app that passes no storage any more keeps the session, also next to '
      'older plaintext', () async {
    for (final older in [null, session]) {
      await (await start(own: own)).setMany(_tokens, values: newer);
      if (older != null) {
        await plaintext(older);
      }
      expect(await readAll(await start()), newer);
      expect(await readAll(await start()), newer);
      keyring.clear();
    }
  });

  test('a new session that is lost does not replace the one under the old '
      'names', () async {
    await (await start(own: own)).setMany(_tokens, values: session);
    final before = {...keyring};
    final store = await start();
    keyring.afterWrite = (key) => keyring._values.remove(key);
    await expectLater(
      store.setMany(_tokens, values: newer),
      throwsA(isA<OidcException>()),
    );
    expect(keyring, before);

    keyring.afterWrite = null;
    await store.setMany(_tokens, values: newer);
    expect(keyring.keys, everyElement(contains('.v3.')));
    expect(await readAll(await start()), newer);
  });

  test('a damaged value under an old name is not used either, and a sign-out '
      'removes it', () async {
    await (await start(own: own)).setMany(_tokens, values: session);
    for (final name in [...keyring.keys]) {
      keyring[name] = 'oidcb64.v1.damaged';
    }
    final store = await start();
    expect(await readAll(store), isEmpty);
    await store.removeMany(_tokens, keys: await store.getAllKeys(_tokens));
    expect(keyring, isEmpty);
  });

  group('names', () {
    for (final (prefix, id) in [
      ('my "app"', null),
      (r'C:\app', null),
      ('oidc', 'user "1"'),
      ('oidc', 'line\nbreak\u0001'),
    ]) {
      test('prefix ${jsonEncode(prefix)}, manager ${jsonEncode(id)}: a session '
          'is kept, moved and removed', () async {
        final session = {..._savedAt(DateTime.utc(2026)), r'a "\" key': 'a'};
        final newer = {..._savedAt(DateTime.utc(2026, 2)), r'a "\" key': 'b'};
        final keys = session.keys.toSet();
        final old = OidcDefaultStore.insecure(storagePrefix: prefix)
          ..testHostSharesPrefsFile = false;
        await old.init();
        await old.setMany(_tokens, values: session, managerId: id);

        for (var i = 0; i < 2; i++) {
          final store = await start(prefix: prefix);
          expect(
            await store.getMany(_tokens, keys: keys, managerId: id),
            session,
          );
        }
        var store = await start(prefix: prefix);
        await store.setMany(_tokens, values: newer, managerId: id);
        store = await start(prefix: prefix);
        expect(await store.getMany(_tokens, keys: keys, managerId: id), newer);

        expect(await store.getAllKeys(_tokens, managerId: id), keys);
        await store.removeMany(_tokens, keys: keys, managerId: id);
        expect(keyring, isEmpty);
      });
    }

    test("others stay readable, and so do all in an app's storage", () async {
      await (await start()).set(
        _tokens,
        key: _token,
        value: 'a',
        managerId: 'ü 1',
      );
      expect(keyring.keys, ['oidc.ü 1.secureTokens.v3.$_token']);
      keyring.clear();

      await (await start(
        own: own,
        prefix: '"',
      )).set(_tokens, key: _token, value: 'a');
      expect(keyring.keys, ['".secureTokens.$_token']);
    });
  });

  for (final mode in OidcInitMode.values) {
    test('an update whose tokens cannot be read back keeps the session for the '
        'next start (${mode.name})', () async {
      final app = _App(mode);
      await app.start();
      await app.manager.loginAuthorizationCodeFlow();
      final before = await leftInPlaintext();

      app.isUpdated = true;
      keyring.afterWrite = (_) => keyring.clear();
      await app.restart();
      expect(app.manager.currentUser, isNull);
      expect(app.manager.keptSession, isNotNull);
      expect(await leftInPlaintext(), before);

      keyring.afterWrite = null;
      await app.restart();
      expect(await app.signedInWith(), 'rt-1');
      expect(app.registrations, 1);
      // Nobody reads the nonce of a finished sign-in again.
      expect((await leftInPlaintext()).keys, ['nonce']);
    });

    for (final (fault, happens) in <(String, void Function(String))>[
      ('is lost', (key) => keyring.remove(key)),
      (
        'cannot be written',
        (key) {
          keyring.remove(key);
          throw PlatformException(code: 'Libsecret error');
        },
      ),
    ]) {
      test('a sign-in whose token $fault fails, and the next start has the '
          'earlier session (${mode.name})', () async {
        final app = _App(mode);
        await app.start();
        await app.manager.loginAuthorizationCodeFlow();
        app.isUpdated = true;
        keyring.afterWrite = (_) => keyring.clear();
        await app.restart();

        keyring.afterWrite = (key) =>
            key.endsWith(_token) ? happens(key) : null;
        await expectLater(
          app.manager.loginAuthorizationCodeFlow(),
          throwsA(isA<OidcException>()),
        );
        expect(app.manager.currentUser, isNull);

        keyring.afterWrite = null;
        await app.restart();
        expect(await app.signedInWith(), 'rt-1');
      });
    }
  }

  for (final platform in const [
    TargetPlatform.android,
    TargetPlatform.iOS,
    TargetPlatform.linux,
    TargetPlatform.macOS,
    TargetPlatform.windows,
  ]) {
    test('${platform.name}: moved values that are lost stay in plaintext until '
        'they can be read back', () async {
      debugDefaultTargetPlatformOverride = platform;
      keyring.isText = false;
      await plaintext(session);
      keyring.afterWrite = (key) =>
          key.endsWith(_registration) ? keyring.clear() : null;
      await expectLater(readAll(await start()), throwsA(isA<OidcException>()));
      expect(await leftInPlaintext(), session);

      keyring.afterWrite = null;
      expect(await readAll(await start()), session);
      expect(await leftInPlaintext(), isEmpty);
      expect(await readAll(await start()), session);
    });
  }

  test('an empty value can be moved where the plugin returns none', () async {
    debugDefaultTargetPlatformOverride = TargetPlatform.macOS;
    keyring.dropsEmpty = true;
    await plaintext({...session, 'userInfo': ''});
    expect(await readAll(await start()), {...session, 'userInfo': ''});
    expect(await leftInPlaintext(), isEmpty);
  });

  test('other platforms and the web store the values as they are', () async {
    for (final (platform, isWeb) in [
      (TargetPlatform.iOS, false),
      (TargetPlatform.macOS, false),
      (TargetPlatform.windows, false),
      (TargetPlatform.android, false),
      // A browser on Linux.
      (TargetPlatform.linux, true),
    ]) {
      debugDefaultTargetPlatformOverride = platform;
      final store = await start(own: own, isWeb: isWeb);
      await store.set(_tokens, key: 'nonce', value: 'oidcb64.v1.YQ==');
      expect(keyring, {'oidc.secureTokens.nonce': 'oidcb64.v1.YQ=='});
      expect(await store.get(_tokens, key: 'nonce'), 'oidcb64.v1.YQ==');
    }
  });
}
