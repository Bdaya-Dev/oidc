// Somebody else signs in, and one write to the store fails: for the token, the
// user info or the attributes. The earlier session stays as it was, and at no
// moment are values of both users stored.
@TestOn('vm')
library;

import 'dart:async';
import 'dart:collection';
import 'dart:convert';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:jose_plus/jose.dart';
import 'package:oidc_core/oidc_core.dart';
import 'package:oidc_default_store/oidc_default_store.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:shared_preferences_platform_interface/in_memory_shared_preferences_async.dart';
import 'package:shared_preferences_platform_interface/shared_preferences_async_platform_interface.dart';

import 'support/map_secure_storage.dart';
import 'support/memory_token_file.dart';
import 'support/signed_in_app.dart';

const _secure = OidcStoreNamespace.secureTokens;
const _token = OidcConstants_Store.currentToken;
const _userInfo = OidcConstants_Store.currentUserInfo;
const _attributes = OidcConstants_Store.currentUserAttributes;
const _session = {_token, _userInfo, _attributes};

/// What goes wrong in the store.
class _Faults {
  bool readsFail = false;

  /// The key whose next write fails once, before a token is written or from then
  /// on.
  ({String key, bool afterToken})? next;

  int failures = 0;
  bool _tokenWritten = false;

  /// The owners of the stored values, whenever there was more than one.
  final List<Set<String>> mixed = [];

  /// Runs after every key that is written, with all that is stored.
  void check(Map<String, String> values) {
    final owners = {
      for (final MapEntry(:key, :value) in values.entries)
        ?_ownerOf(key, jsonDecode(value)),
    };
    if (owners.length > 1) mixed.add(owners);
  }

  static String? _ownerOf(String name, Object? value) => switch (value) {
    {'id_token': final String idToken} when name.endsWith(_token) =>
      JsonWebToken.unverified(idToken).claims.subject,
    {'sub': final String owner} when name.endsWith(_userInfo) => owner,
    {'of': final String owner} when name.endsWith(_attributes) => owner,
    _ => null,
  };

  void onRead() {
    if (readsFail) throw PlatformException(code: 'read');
  }

  void onWrite(String name) {
    final fault = next;
    if (fault == null) return;
    if (name.endsWith(_token)) _tokenWritten = true;
    if (name.endsWith(fault.key) && _tokenWritten == fault.afterToken) {
      next = null;
      failures++;
      throw PlatformException(code: 'write');
    }
  }
}

/// Writes one key after the other, as the default store does.
class _PlainStore extends OidcMemoryStore {
  _PlainStore(this.faults);

  final _Faults faults;

  @override
  Future<Map<String, String>> getMany(
    OidcStoreNamespace namespace, {
    required Set<String> keys,
    String? managerId,
  }) async {
    if (namespace == _secure) faults.onRead();
    return super.getMany(namespace, keys: keys, managerId: managerId);
  }

  @override
  Future<void> setMany(
    OidcStoreNamespace namespace, {
    required Map<String, String> values,
    String? managerId,
  }) async {
    for (final MapEntry(:key, :value) in values.entries) {
      if (namespace == _secure) faults.onWrite(key);
      await super.setMany(
        namespace,
        values: {key: value},
        managerId: managerId,
      );
      if (namespace == _secure) {
        faults.check(
          await super.getMany(_secure, keys: _session, managerId: managerId),
        );
      }
    }
  }
}

/// The store's own storage. It changes everything in one step or nothing.
class _OwnStorage extends MemoryTokenFile {
  _OwnStorage(this.faults);

  final _Faults faults;

  @override
  Future<Map<String, String>> read({bool patient = false}) {
    faults.onRead();
    return super.read(patient: patient);
  }

  @override
  Future<bool> change(
    Map<String, String?> changes, {
    String? unless,
    bool startOver = false,
  }) async {
    for (final MapEntry(:key, :value) in changes.entries) {
      if (value != null) faults.onWrite(key);
    }
    final startedOver = await super.change(
      changes,
      unless: unless,
      startOver: startOver,
    );
    faults.check({
      for (final MapEntry(:key, :value) in tokens.entries)
        if (_session.any(key.endsWith)) key: value,
    });
    return startedOver;
  }
}

/// The values in a storage of the app.
class _Values extends MapBase<String, String> {
  _Values(this.faults);

  final _Faults faults;
  final _values = <String, String>{};

  @override
  String? operator [](Object? key) {
    faults.onRead();
    return _values[key];
  }

  @override
  void operator []=(String key, String value) {
    faults.onWrite(key);
    _values[key] = value;
    faults.check({
      for (final MapEntry(:key, :value) in _values.entries)
        if (_session.any(key.endsWith)) key: value,
    });
  }

  @override
  String? remove(Object? key) => _values.remove(key);

  @override
  void clear() => _values.clear();

  @override
  Iterable<String> get keys => _values.keys;
}

/// The earlier session when somebody else signs in.
enum _Earlier {
  signedIn('is signed in'),

  /// The check in the background isn't through yet.
  fromCache('is shown from the cache'),

  /// The store couldn't be read at the start. Nobody is signed in.
  kept('is kept');

  const _Earlier(this.text);
  final String text;
}

enum _SignIn { redirect, password, device }

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late _Faults faults;

  setUp(() {
    faults = _Faults();
    SharedPreferencesAsyncPlatform.instance =
        InMemorySharedPreferencesAsync.empty();
    SharedPreferences.setMockInitialValues({});
  });

  /// Starts the app and runs [signIn], while one write fails.
  Future<void> run(SignedInApp app, _Earlier earlier, _SignIn signIn) async {
    app.mode = earlier == _Earlier.fromCache
        ? OidcInitMode.cacheFirst
        : OidcInitMode.blockingValidate;
    if (signIn != _SignIn.redirect) {
      faults.readsFail = earlier == _Earlier.kept;
      await app.restart();
      faults.readsFail = false;
      await switch (signIn) {
        _SignIn.device => app.manager.loginDeviceCodeFlow(),
        _ => app.manager.loginPassword(username: 'b', password: 'b'),
      };
      return;
    }
    // It comes back when the app has started again. No call waits for it then.
    await app.signInInterrupted();
    final redirects = {...app.redirects};
    if (earlier == _Earlier.fromCache) app.redirects.clear();
    faults.readsFail = earlier == _Earlier.kept;
    await app.restart();
    faults.readsFail = false;
    switch (earlier) {
      case _Earlier.signedIn:
        break;
      case _Earlier.fromCache:
        app.redirects.addAll(redirects);
        app.announceRedirect();
        await pumpEventQueue(times: 200);
      case _Earlier.kept:
        await app.manager.restoreSession();
    }
  }

  void expectEarlierUser(OidcUser? user) {
    expect(user?.claims.subject, 'A');
    expect(user?.userInfo['sub'], 'A');
    expect(user?.attributes['of'], 'A');
  }

  OidcStore Function() plainStore() {
    final store = _PlainStore(faults);
    return () => store;
  }

  OidcStore Function() defaultStore() {
    final file = _OwnStorage(faults);
    return () => OidcDefaultStore()
      ..testHostSharesPrefsFile = false
      ..testTokenFile = file;
  }

  OidcStore Function() appStorage() {
    final storage = MapSecureStorage(_Values(faults));
    return () =>
        OidcDefaultStore(secureStorageInstance: storage)
          ..testHostSharesPrefsFile = false;
  }

  for (final (store, newStore) in [
    ('a plain store', plainStore),
    ('the default store', defaultStore),
    ("the default store with the app's own storage", appStorage),
  ]) {
    for (final earlier in _Earlier.values) {
      for (final signIn in _SignIn.values) {
        for (final key in _session) {
          for (final afterToken in [if (key != _token) false, true]) {
            test(
              '$store: the earlier session ${earlier.text}, a ${signIn.name} '
              'sign-in, $key fails${key == _token
                  ? ''
                  : afterToken
                  ? ' after the token'
                  : ' before the token'}',
              () async {
                final app = SignedInApp(
                  OidcInitMode.blockingValidate,
                  registersClient: false,
                  hasUserInfo: true,
                  newStore: newStore(),
                )..subject = 'A';
                Future<Map<String, String>> stored() =>
                    app.manager.store.getMany(_secure, keys: _session);

                await app.start();
                await app.manager.loginAuthorizationCodeFlow();
                await app.manager.store.set(
                  _secure,
                  key: _attributes,
                  value: jsonEncode({'of': 'A'}),
                );
                final before = await stored();
                expect(before, hasLength(3));

                app.subject = 'B';
                faults.next = (key: key, afterToken: afterToken);
                final check = Completer<void>();
                if (earlier == _Earlier.fromCache) {
                  app
                    ..slowSubject = 'A'
                    ..userInfoGate = check;
                }
                final signingIn = run(app, earlier, signIn);
                if (signIn == _SignIn.redirect) {
                  await signingIn;
                } else {
                  await expectLater(signingIn, throwsException);
                }
                expect(faults.failures, 1);
                faults.next = null;
                expect(faults.mixed, isEmpty);
                expect(await stored(), before);
                if (earlier == _Earlier.kept && signIn != _SignIn.redirect) {
                  expect(app.manager.currentUser, isNull);
                } else {
                  expectEarlierUser(app.manager.currentUser);
                }
                check.complete();
                await pumpEventQueue();

                // As it is stored, without asking the provider.
                app
                  ..mode = OidcInitMode.cacheFirst
                  ..isOffline = true;
                await app.restart();
                expectEarlierUser(app.manager.currentUser);
                await app.manager.dispose();
              },
            );
          }
        }
      }
    }
  }
}
