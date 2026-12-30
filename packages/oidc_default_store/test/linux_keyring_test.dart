// `flutter_secure_storage` keeps all values of an app in one entry of a Linux
// keyring, so one write can cost all of them. That is what most storage of an app
// on Linux uses. The E2E job on Linux runs the store's own storage against the
// real daemon.
@TestOn('vm')
library;

import 'dart:collection';
import 'dart:convert';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:oidc_core/oidc_core.dart';
import 'package:oidc_default_store/oidc_default_store.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:shared_preferences_platform_interface/in_memory_shared_preferences_async.dart';
import 'package:shared_preferences_platform_interface/shared_preferences_async_platform_interface.dart';

import 'support/map_secure_storage.dart';
import 'support/memory_token_file.dart';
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

/// The entry of one app.
class _Keyring extends MapBase<String, String> {
  final _values = <String, String>{};

  /// What goes wrong after a write.
  void Function(String key)? afterWrite;
  bool failsRead = false;
  bool failsNextRead = false;

  /// Whether the plugin returns no empty value, as the one for Linux does.
  bool dropsEmpty = false;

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
  _App(super.mode, this.keyring)
    : super(registersClient: true, newStore: OidcDefaultStore.insecure);

  final _Keyring keyring;
  bool isUpdated = false;

  @override
  OidcStore Function() get newStore => isUpdated
      ? () => OidcDefaultStore(secureStorageInstance: MapSecureStorage(keyring))
      : super.newStore;
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  late _Keyring keyring;

  setUp(() {
    debugDefaultTargetPlatformOverride = TargetPlatform.linux;
    keyring = _Keyring();
    SharedPreferencesAsyncPlatform.instance =
        InMemorySharedPreferencesAsync.empty();
    SharedPreferences.setMockInitialValues({});
  });

  tearDown(() => debugDefaultTargetPlatformOverride = null);

  /// A new start of the app.
  Future<OidcDefaultStore> start({bool isWeb = false}) async {
    SharedPreferences.resetStatic();
    final store = OidcDefaultStore(
      secureStorageInstance: MapSecureStorage(keyring),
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

  group("an app's storage", () {
    test('keeps a session', () async {
      await (await start()).setMany(_tokens, values: session);
      expect(await readAll(await start()), session);
      expect(await readAll(await start()), session);
    });

    // As when the app saves a value of its own with a quote in between.
    test('a sign-in whose token is lost leaves nothing next to the earlier '
        'session', () async {
      await plaintext(session);
      final store = await start();
      keyring.afterWrite = (key) =>
          key.endsWith(_token) ? keyring.clear() : null;
      await expectLater(readAll(store), throwsA(isA<OidcException>()));
      await expectLater(
        store.setMany(_tokens, values: newer),
        throwsA(isA<OidcException>()),
      );
      expect(await leftInPlaintext(), session);

      keyring.afterWrite = null;
      final next = await start();
      expect(await next.getMany(_tokens, keys: _session), only(session));
      await next.setMany(_tokens, values: newer);
      expect(await leftInPlaintext(), isEmpty);
      expect(await readAll(await start()), newer);
    });

    for (final isThrown in [false, true]) {
      for (final isTokenMoved in [false, true]) {
        final fault = isThrown ? 'cannot be written' : 'is lost';
        final before = isTokenMoved ? ', after a move of the token' : '';
        test('a sign-in whose user info $fault keeps its token without the '
            'earlier user info$before', () async {
          await plaintext(session);
          final store = await start();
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
          final next = await readAll(await start());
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
      final store = await start();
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
      expect(await readAll(await start()), session);
    });

    test(
      'a sign-in whose token is lost keeps the client registration',
      () async {
        await plaintext(session);
        final store = await start();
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
        expect(await readAll(await start()), session);
      },
    );

    test('a refresh whose token cannot be written leaves the session as it '
        'was', () async {
      await plaintext(session);
      final store = await start();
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
      expect(await readAll(await start()), session);
    });

    test('a failed save keeps a token that another copy of the app has '
        'renewed', () async {
      await plaintext(session);
      final store = await start();
      final renewed = _savedAt(DateTime.utc(2026, 3))[_token]!;
      keyring.afterWrite = (key) {
        if (key.endsWith(_registration)) {
          keyring._values.remove(key);
          final name = keyring.keys.singleWhere((k) => k.endsWith(_token));
          keyring._values[name] = renewed;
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
      final store = await start();
      keyring.failsRead = true;
      await expectLater(
        store.setMany(_tokens, values: newer),
        throwsA(isA<OidcException>()),
      );
      expect(await leftInPlaintext(), session);
      keyring.failsRead = false;
      expect(await readAll(await start()), newer);
    });

    for (final isOnlyOne in [true, false]) {
      final reads = isOnlyOne ? 'one read' : 'every read';
      test('a refreshed token stays if $reads after saving fails', () async {
        await plaintext(session);
        final store = await start();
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
        expect(await readAll(await start()), newer);
      });
    }

    test(
      'a lost write brings no plaintext back that was already replaced',
      () async {
        final store = await start();
        await store.setMany(_tokens, values: newer);
        await plaintext(session);
        keyring.afterWrite = (_) => keyring.clear();
        await store.setMany(_tokens, values: newer);
        expect(await leftInPlaintext(), isEmpty);
      },
    );

    test('without an older copy, saving reads nothing back', () async {
      final store = await start();
      await store.setMany(_tokens, values: session);
      keyring.afterWrite = (_) => keyring.failsRead = true;
      await store.setMany(_tokens, values: newer);
      keyring
        ..afterWrite = null
        ..failsRead = false;
      expect(await readAll(await start()), newer);
    });

    test('keeps a session that is moved from plaintext', () async {
      await plaintext(session);
      expect(await readAll(await start()), session);
      expect(await leftInPlaintext(), isEmpty);
      expect(await readAll(await start()), session);
    });

    // Each at the first value that is moved, at the last and in between.
    for (var nth = 1; nth <= session.length; nth++) {
      for (final (fault, happens) in <(String, void Function(String))>[
        ('cannot be read back', (_) => keyring.failsRead = true),
        ('is lost with all others', (_) => keyring.clear()),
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
            readAll(await start()),
            throwsA(isA<OidcException>()),
          );
          expect(await leftInPlaintext(), session);

          keyring
            ..afterWrite = null
            ..failsRead = false;
          expect(await readAll(await start()), session);
          expect(await leftInPlaintext(), isEmpty);
          expect(await readAll(await start()), session);
        });
      }
    }

    for (final isMoved in [true, false]) {
      test('a ${isMoved ? 'moved' : 'present'} token that another copy of the '
          'app renews during a move wins', () async {
        final store = await start();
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
            final name = keyring.keys.singleWhere((k) => k.endsWith(_token));
            keyring._values[name] = newer[_token]!;
          }
        };
        final renewed = {...session, _token: newer[_token]!};
        expect(await readAll(await start()), renewed);
        expect(await leftInPlaintext(), isEmpty);
        keyring.afterWrite = null;
        expect(await readAll(await start()), renewed);
      });
    }

    test('a write that loses the other values is noticed, even if an earlier '
        'start moved those', () async {
      await plaintext(session);
      var writes = 0;
      keyring.afterWrite = (_) => keyring.failsRead = ++writes == 2;
      await expectLater(readAll(await start()), throwsA(isA<OidcException>()));

      keyring
        ..failsRead = false
        ..afterWrite = (key) => keyring
          ..afterWrite = null
          .._values.removeWhere((other, _) => other != key);
      await expectLater(readAll(await start()), throwsA(isA<OidcException>()));
      expect(await leftInPlaintext(), session);
      expect(await readAll(await start()), session);
    });

    test('gets names and values as they are, on every system', () async {
      const value = '"ü北🔑"\\\u0000\n\t oidcb64.v1.YQ==';
      const key = 'client_registration."https://op.example.com"';
      for (final (platform, isWeb) in [
        for (final platform in TargetPlatform.values) (platform, false),
        // A browser on Linux.
        (TargetPlatform.linux, true),
      ]) {
        debugDefaultTargetPlatformOverride = platform;
        final store = await start(isWeb: isWeb);
        await store.set(_tokens, key: key, value: value);
        expect(keyring, {'oidc.secureTokens.$key': value});
        expect(await store.get(_tokens, key: key), value);
        keyring.clear();
      }
    });
  });

  group('an app that passes no storage any more', () {
    /// A new start without a storage. The plugin still has what the app stored.
    Future<OidcDefaultStore> startWithoutStorage(MemoryTokenFile file) async {
      SharedPreferences.resetStatic();
      final store = OidcDefaultStore()
        ..testHostSharesPrefsFile = false
        ..testTokenFile = file;
      await store.init();
      return store;
    }

    test('keeps the session, also next to older plaintext', () async {
      for (final older in [null, session]) {
        await (await start()).setMany(_tokens, values: newer);
        if (older != null) {
          await plaintext(older);
        }
        final file = MemoryTokenFile(
          pluginValues: {...keyring},
          keepsPluginValues: true,
        );
        expect(await readAll(await startWithoutStorage(file)), newer);
        expect(await readAll(await startWithoutStorage(file)), newer);
        expect(await leftInPlaintext(), isEmpty);
        // A new device for the next one.
        keyring.clear();
        await SharedPreferencesAsync().clear();
      }
    });
  });

  for (final mode in OidcInitMode.values) {
    test('an update whose tokens cannot be read back keeps the session for the '
        'next start (${mode.name})', () async {
      final app = _App(mode, keyring);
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
        final app = _App(mode, keyring);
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
}
