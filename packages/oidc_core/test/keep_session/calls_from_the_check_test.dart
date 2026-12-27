// Calls made from inside work that reads the stored session: hooks and settings
// callbacks it runs, and whatever they start without awaiting it. They answer
// at once and leave the stored refresh token to that work.

import 'dart:async';

import 'package:oidc_core/oidc_core.dart';
import 'package:test/test.dart';

import 'harness.dart';

final _calls = <String, Future<Object?> Function(OidcUserManagerBase m)>{
  'refreshToken()': (m) => m.refreshToken(),
  'refreshToken(the stored one)': (m) =>
      m.refreshToken(overrideRefreshToken: 'rt'),
  'getAccessToken()': (m) => m.getAccessToken(),
  'getAccessToken(forceRefresh)': (m) => m.getAccessToken(forceRefresh: true),
  'signInSilent()': (m) => m.signInSilent(),
};

/// Where in the check a call is made from.
enum _From {
  /// The fetch of a stale discovery document, before the refresh.
  discovery,

  /// `getIdToken`, before the refresh.
  getIdToken,

  /// The token hook, awaited by it.
  hook,

  /// The token hook, which does not await it.
  hookNotAwaited,

  /// A timer the token hook arms, which fires while the refresh is out.
  timer,

  /// The UserInfo request, after the refresh.
  userInfo,
}

typedef _Answer = ({bool done, Object? value, Object? error});

/// A harness whose check makes [call] once, from [from].
({Harness h, _Answer Function() answer}) _making(
  _From from,
  Future<Object?> Function(OidcUserManagerBase m) call, {
  Keys keys = Keys.ok,
  String? refreshToken = 'rt',
  bool accessTokenExpired = true,
}) {
  late Harness h;
  var made = false;
  var answer = (done: false, value: null as Object?, error: null as Object?);
  Future<void> make() async {
    if (made) {
      return;
    }
    made = true;
    try {
      final value = await call(h.manager);
      answer = (done: true, value: value, error: null);
    } on Object catch (e) {
      answer = (done: true, value: null, error: e);
    }
  }

  h =
      Harness(
          Scenario(
            keys: keys,
            refreshToken: refreshToken,
            accessTokenExpired: accessTokenExpired,
            // With no stored copy, keys that can't be loaded stop the work
            // before its refresh.
            storedKeys: keys == Keys.ok,
            userInfo: from == _From.userInfo ? UserInfo.ok : UserInfo.off,
            staleDiscovery: from == _From.discovery,
            getIdToken: from != _From.getIdToken
                ? null
                : (token) async {
                    await make();
                    return null;
                  },
            hooks: switch (from) {
              _From.hook ||
              _From.hookNotAwaited ||
              _From.timer => OidcUserManagerHooks(
                token: OidcHook(
                  modifyRequest: (request) async {
                    if (from == _From.hook) {
                      await make();
                    } else if (from == _From.hookNotAwaited) {
                      unawaited(make());
                    } else {
                      Timer(const Duration(milliseconds: 500), make);
                    }
                    return request;
                  },
                ),
              ),
              _ => null,
            },
          ),
        )
        ..rotating = true
        ..refreshGate = Completer()
        ..onRequest = (request) async {
          final path = request.url.path;
          if (from == _From.userInfo && path == '/userinfo' ||
              from == _From.discovery && path.contains('well-known')) {
            await make();
          }
        };
  return (h: h, answer: () => answer);
}

/// Runs `init()`, holding the refresh back for two seconds.
Future<void> _init(Harness h, OidcInitMode mode) async {
  await h.prepare(mode);
  final initialized = h.manager.init();
  await Future<void>.delayed(const Duration(seconds: 2));
  h.refreshGate!.complete();
  await initialized;
  await h.settle();
}

void main() {
  for (final mode in OidcInitMode.values) {
    for (final keys in [Keys.ok, Keys.connectionError]) {
      for (final from in _From.values) {
        for (final MapEntry(key: name, value: call) in _calls.entries) {
          // Keys that can't be loaded end the check before these.
          if (keys != Keys.ok && from != _From.discovery) {
            continue;
          }
          test(
            '${mode.name}, keys ${keys.name}: $name from ${from.name}',
            () async {
              await inFakeTime(() async {
                final (:h, :answer) = _making(from, call, keys: keys);
                await _init(h, mode);

                expect(answer(), (done: true, value: null, error: null));
                expect(
                  h.sentRefreshTokens,
                  keys == Keys.ok ? ['rt'] : isEmpty,
                );
                final user = h.manager.currentUser;
                expect(user == null || user.keystore != null, isTrue);
                await h.manager.dispose();
              });
            },
          );
        }
      }
    }
  }

  test('an unforced getAccessToken() returns a fresh token', () async {
    await inFakeTime(() async {
      final (:h, :answer) = _making(
        _From.getIdToken,
        (m) => m.getAccessToken(),
        accessTokenExpired: false,
      );
      await _init(h, OidcInitMode.cacheFirst);

      expect(answer(), (done: true, value: 'at', error: null));
      expect(h.sentRefreshTokens, isEmpty);
      await h.manager.dispose();
    });
  });

  test('refreshToken() with another refresh token sends that one', () async {
    await inFakeTime(() async {
      final (:h, :answer) = _making(
        _From.hookNotAwaited,
        (m) => m.refreshToken(overrideRefreshToken: 'mine'),
      );
      await _init(h, OidcInitMode.cacheFirst);

      expect(answer().error, isNull);
      expect(answer().value, isNotNull);
      expect(h.sentRefreshTokens, unorderedEquals(['rt', 'mine']));
      await h.manager.dispose();
    });
  });

  for (final web in [true, false]) {
    for (final from in [_From.getIdToken, _From.userInfo]) {
      test('signInSilent() without a refresh token, web $web, from '
          '${from.name}: no request', () async {
        await inFakeTime(() async {
          final (:h, :answer) = _making(
            from,
            (m) => m.signInSilent(),
            refreshToken: null,
            accessTokenExpired: false,
          );
          await h.prepare(OidcInitMode.cacheFirst);
          h.manager.web = web;
          await h.manager.init();
          await h.settle();

          expect(answer(), (done: true, value: null, error: null));
          expect(h.manager.authorizations, 0);
          await h.manager.dispose();
        });
      });
    }
  }

  group('restoreSession() answers at once with whoever is signed in', () {
    OidcUserManagerHooks once(Future<void> Function() body) {
      var done = false;
      return OidcUserManagerHooks(
        token: OidcHook(
          modifyRequest: (request) async {
            if (!done) {
              done = true;
              await body();
            }
            return request;
          },
        ),
      );
    }

    test('during a blockingValidate init()', () async {
      await inFakeTime(() async {
        late Harness h;
        Object? answer = 'none';
        var initialized = false;
        h = Harness(
          Scenario(
            accessTokenExpired: true,
            storedKeys: true,
            hooks: once(() async {
              answer = await h.manager.restoreSession();
            }),
          ),
        );
        await h.prepare(OidcInitMode.blockingValidate);
        unawaited(h.manager.init().then((_) => initialized = true));
        await h.settle();

        expect(answer, isNull);
        expect(initialized, isTrue);
        expect(h.signedIn, isTrue);
        await h.manager.dispose();
      });
    });

    test('during its own pass', () async {
      await inFakeTime(() async {
        late Harness h;
        var armed = false;
        Object? answer = 'none';
        OidcUser? restored;
        h = Harness(
          Scenario(
            refresh: Refresh.status503,
            accessTokenExpired: true,
            storedKeys: true,
            hooks: OidcUserManagerHooks(
              token: OidcHook(
                modifyRequest: (request) async {
                  if (armed) {
                    armed = false;
                    answer = await h.manager.restoreSession();
                  }
                  return request;
                },
              ),
            ),
          ),
        );
        await h.start(OidcInitMode.blockingValidate);
        h.scenario.refresh = Refresh.ok;
        armed = true;
        unawaited(h.manager.restoreSession().then((u) => restored = u));
        await h.settle();

        expect(answer, isNull);
        expect(restored, isNotNull);
        await h.manager.dispose();
      });
    });

    test('during the cache-first check it answers the restored user', () async {
      await inFakeTime(() async {
        late Harness h;
        OidcUser? answer;
        OidcUser? restored;
        h = Harness(
          Scenario(
            accessTokenExpired: true,
            storedKeys: true,
            hooks: once(() async {
              restored = h.manager.currentUser;
              answer = await h.manager.restoreSession();
            }),
          ),
        );
        await h.start(OidcInitMode.cacheFirst);

        expect(restored, isNotNull);
        expect(answer, same(restored));
        await h.manager.dispose();
      });
    });
  });
}
