// What happens to the stored session, and to a refresh token that was just
// replaced, when something else comes in between: dispose(), a sign-in that
// can't be saved, a sign-out or another tab.

import 'dart:async';
import 'dart:convert';

import 'package:logging/logging.dart';
import 'package:oidc_core/oidc_core.dart';
import 'package:test/test.dart';

import 'harness.dart';

const OidcStoreNamespace _secure = OidcStoreNamespace.secureTokens;

class _Store extends OidcMemoryStore {
  /// Runs before a secure write, a secure read of the session or a secure
  /// removal, and may hold it or throw.
  Future<void> Function(Set<String> keys)? beforeWrite;
  Future<void> Function()? beforeRead;
  void Function(Set<String> keys)? beforeReadOf;
  Future<void> Function()? beforeDiscoveryRead;
  Future<void> Function(Set<String> keys)? beforeRemove;

  /// The keys of every secure write that worked.
  final List<Set<String>> written = [];

  void refuseWrites() => beforeWrite = (_) => throw StateError('stored-text');

  /// Holds the next secure write that has the session's token in it.
  Completer<void> holdNextSave({bool thenRefuse = false}) {
    final gate = Completer<void>();
    beforeWrite = (keys) async {
      if (!keys.contains(OidcConstants_Store.currentToken)) return;
      beforeWrite = null;
      await gate.future;
      if (thenRefuse) throw StateError('stored-text');
    };
    return gate;
  }

  @override
  Future<Map<String, String>> getMany(
    OidcStoreNamespace namespace, {
    required Set<String> keys,
    String? managerId,
  }) async {
    if (namespace == _secure) {
      beforeReadOf?.call(keys);
      await beforeRead?.call();
    }
    if (namespace == OidcStoreNamespace.discoveryDocument) {
      await beforeDiscoveryRead?.call();
    }
    return super.getMany(namespace, keys: keys, managerId: managerId);
  }

  @override
  Future<void> setMany(
    OidcStoreNamespace namespace, {
    required Map<String, String> values,
    String? managerId,
  }) async {
    if (namespace == _secure) await beforeWrite?.call(values.keys.toSet());
    await super.setMany(namespace, values: values, managerId: managerId);
    if (namespace == _secure) written.add(values.keys.toSet());
  }

  @override
  Future<void> removeMany(
    OidcStoreNamespace namespace, {
    required Set<String> keys,
    String? managerId,
  }) async {
    if (namespace == _secure) await beforeRemove?.call(keys);
    await super.removeMany(namespace, keys: keys, managerId: managerId);
  }
}

/// A provider whose refresh tokens work once. It answers a used one with
/// `invalid_grant`, which deletes the session.
Harness _harness(Scenario scenario) =>
    Harness(scenario, store: _Store())..rotating = true;

Scenario _expired({
  Refresh refresh = Refresh.ok,
  bool storedKeys = true,
  bool offlineAuth = false,
  OidcUserManagerHooks? hooks,
}) => Scenario(
  accessTokenExpired: true,
  storedKeys: storedKeys,
  refresh: refresh,
  offlineAuth: offlineAuth,
  hooks: hooks,
);

OidcUserManagerHooks _countTokenHook(void Function() onCall) =>
    OidcUserManagerHooks(
      token: OidcHook(
        modifyRequest: (request) async {
          onCall();
          return request;
        },
      ),
    );

Future<void> _wait([int seconds = 1]) =>
    Future<void>.delayed(Duration(seconds: seconds));

void _test(String name, Future<void> Function(OidcInitMode mode) body) {
  for (final mode in OidcInitMode.values) {
    test('$name, ${mode.name}', () => inFakeTime(() => body(mode)));
  }
}

extension on Harness {
  _Store get s => store as _Store;

  /// Starts without waiting for the end of `init()`.
  Future<void> begin(OidcInitMode mode) async {
    await prepare(mode);
    unawaited(manager.init());
    await _wait();
  }

  Future<Map<String, String>> content() async =>
      store.getMany(_secure, keys: await store.getAllKeys(_secure));

  /// Changes the stored token as another tab or manager would.
  Future<void> changeStoredToken(Map<String, Object?> values) async {
    final raw = await store.get(_secure, key: OidcConstants_Store.currentToken);
    await store.set(
      _secure,
      key: OidcConstants_Store.currentToken,
      value: jsonEncode({
        ...jsonDecode(raw!) as Map<String, dynamic>,
        ...values,
      }),
    );
  }

  /// Disposes the manager, lets [then] happen, and expects no event since.
  Future<void> disposeAnd(FutureOr<void> Function() then) async {
    final before = events.length;
    await manager.dispose();
    await then();
    await settle();
    expect(events.skip(before), isEmpty);
  }

  /// The next start signs user-1 in, and no refresh token was sent twice.
  Future<void> expectNextStartSignsIn(OidcInitMode mode) async {
    expect(revoked, isEmpty);
    expect(events.whereType<OidcPreLogoutEvent>(), isEmpty);
    await restart(mode);
    expectSignedIn();
    await manager.dispose();
  }

  void expectSignedIn() {
    expect(manager.currentUser?.uid, 'user-1');
    expect(manager.currentUser?.keystore, isNotNull);
    expect(manager.keptSession, isNull);
    expect(sentRefreshTokens.toSet(), hasLength(sentRefreshTokens.length));
  }

  /// Signs in as somebody else, which fails because it can't be saved.
  Future<void> failToSignIn() async {
    s.refuseWrites();
    await expectLater(signInAsOther(), throwsA(isA<StateError>()));
    s.beforeWrite = null;
  }

  /// Leaves a kept session whose newest refresh token `rt-2` is only
  /// remembered, with `rt` still stored.
  Future<void> startWithUnsavedToken(OidcInitMode mode) async {
    await prepare(mode);
    onRequest = (request) async {
      if (request.url.path == '/token') s.refuseWrites();
    };
    await manager.init();
    await settle();
    onRequest = null;
    s.beforeWrite = null;
    expect(signedIn, isFalse);
    expect(kept, [OidcStoredSessionKeptReason.storeWriteFailed]);
    expect(sentRefreshTokens, ['rt']);
    expect(await storedRefreshToken(), 'rt');
    expect(manager.debugRememberedRefreshTokenCount, 1);
  }
}

void _dispose() {
  _test('during the write before the refresh', (mode) async {
    var hookCalls = 0;
    final h = _harness(_expired(hooks: _countTokenHook(() => hookCalls++)));
    await h.prepare(mode);
    final gate = Completer<void>();
    h.s.beforeWrite = (_) => gate.future;
    unawaited(h.manager.init());
    await _wait();
    await h.disposeAnd(gate.complete);

    expect(hookCalls, 0);
    expect(h.sentRefreshTokens, isEmpty);
    expect(await h.storedRefreshToken(), 'rt');
    h.s.beforeWrite = null;
    await h.expectNextStartSignsIn(mode);
  });

  _test('while the keys load', (mode) async {
    final h = _harness(_expired(storedKeys: false))..keysGate = Completer();
    await h.begin(mode);
    expect(h.requests, contains('GET /jwks'));
    await h.disposeAnd(h.keysGate!.complete);

    expect(h.sentRefreshTokens, isEmpty);
    expect(await h.storedRefreshToken(), 'rt');
    await h.expectNextStartSignsIn(mode);
  });

  _test('while a token hook prepares the refresh', (mode) async {
    final gate = Completer<void>();
    var prepared = 0;
    final h = _harness(
      _expired(
        hooks: OidcUserManagerHooks(
          token: OidcHook(
            modifyRequest: (request) async {
              prepared++;
              await gate.future;
              return request;
            },
          ),
        ),
      ),
    );
    await h.begin(mode);
    expect(prepared, 1);
    await h.disposeAnd(gate.complete);

    expect(h.sentRefreshTokens, isEmpty);
    expect(await h.storedRefreshToken(), 'rt');
    await h.expectNextStartSignsIn(mode);
  });

  _test('while the refresh is out', (mode) async {
    final h = _harness(_expired())..refreshGate = Completer();
    await h.begin(mode);
    expect(h.sentRefreshTokens, ['rt']);
    await h.disposeAnd(h.refreshGate!.complete);

    expect(h.requests.last, 'POST /token');
    expect(await h.storedRefreshToken(), 'rt-2');
    await h.expectNextStartSignsIn(mode);
    expect(h.sentRefreshTokens, ['rt', 'rt-2']);
  });

  _test('while the refresh of restoreSession() is out', (mode) async {
    final h = _harness(_expired());
    h.scenario.refresh = Refresh.status503;
    h.rotating = false;
    await h.start(mode);
    expect(h.kept, [OidcStoredSessionKeptReason.refreshUnavailable]);
    h
      ..scenario.refresh = Refresh.ok
      ..sentRefreshTokens.clear()
      ..rotating = true
      ..refreshGate = Completer();
    final restoring = h.manager.restoreSession();
    await _wait();
    await h.disposeAnd(h.refreshGate!.complete);

    expect(await restoring, isNull);
    expect(await h.storedRefreshToken(), 'rt-2');
    await h.expectNextStartSignsIn(mode);
  });

  _test("while the keys for the answer's ID token load", (mode) async {
    final h = _harness(_expired(refresh: Refresh.rotatedSigner));
    h.onRequest = (request) async {
      if (request.url.path == '/token') h.keysGate = Completer();
    };
    await h.begin(mode);
    h.onRequest = null;
    expect(h.sentRefreshTokens, ['rt']);
    expect(h.requests.last, 'GET /jwks');
    await h.disposeAnd(h.keysGate!.complete);

    expect(await h.storedRefreshToken(), 'rt-2');
    h.scenario.refresh = Refresh.ok;
    await h.expectNextStartSignsIn(mode);
  });

  _test('while the answer is being saved', (mode) async {
    final h = _harness(_expired());
    await h.prepare(mode);
    final gate = h.s.holdNextSave();
    unawaited(h.manager.init());
    await _wait();
    expect(h.sentRefreshTokens, ['rt']);
    await h.disposeAnd(gate.complete);

    expect(await h.storedRefreshToken(), 'rt-2');
    await h.expectNextStartSignsIn(mode);
  });

  _test('while an answer that then cannot be saved is written', (mode) async {
    final h = _harness(_expired());
    await h.prepare(mode);
    final gate = h.s.holdNextSave(thenRefuse: true);
    unawaited(h.manager.init());
    await _wait();
    expect(h.sentRefreshTokens, ['rt']);
    await h.disposeAnd(gate.complete);

    expect(await h.storedRefreshToken(), 'rt-2');
    await h.expectNextStartSignsIn(mode);
  });

  for (final MapEntry(key: call, value: refresh)
      in <String, Future<Object?> Function(Harness h)>{
        'refreshToken()': (h) => h.manager.refreshToken(),
        'getAccessToken()': (h) => h.manager.getAccessToken(forceRefresh: true),
      }.entries) {
    _test('while $call waits for its answer', (mode) async {
      final h = _harness(Scenario(storedKeys: true));
      await h.start(mode);
      h.refreshGate = Completer();
      final refreshed = refresh(h);
      await _wait();
      expect(h.sentRefreshTokens, ['rt']);
      await h.disposeAnd(h.refreshGate!.complete);
      await refreshed;

      expect(await h.storedRefreshToken(), 'rt-2');
      await h.expectNextStartSignsIn(mode);
    });

    _test('while a token hook prepares $call', (mode) async {
      final gate = Completer<void>();
      final h = _harness(
        Scenario(
          storedKeys: true,
          hooks: OidcUserManagerHooks(
            token: OidcHook(
              modifyRequest: (request) async {
                await gate.future;
                return request;
              },
            ),
          ),
        ),
      );
      await h.start(mode);
      final refreshed = refresh(h);
      await _wait();
      await h.disposeAnd(gate.complete);
      await refreshed;
      expect(h.sentRefreshTokens, isEmpty);
      expect(await h.storedRefreshToken(), 'rt');
    });

    _test('$call afterwards sends nothing', (mode) async {
      var hookCalls = 0;
      final h = _harness(
        Scenario(
          storedKeys: true,
          hooks: _countTokenHook(() => hookCalls++),
        ),
      );
      await h.start(mode);
      await h.disposeAnd(() async => refresh(h));
      expect(hookCalls, 0);
      expect(h.sentRefreshTokens, isEmpty);
      expect(await h.storedRefreshToken(), 'rt');
    });
  }

  _test('a token that was only remembered is replaced in the store', (
    mode,
  ) async {
    final h = _harness(_expired());
    await h.startWithUnsavedToken(mode);
    h.refreshGate = Completer();
    final restoring = h.manager.restoreSession();
    await _wait();
    expect(h.sentRefreshTokens, ['rt', 'rt-2']);
    await h.disposeAnd(h.refreshGate!.complete);
    await restoring;

    expect(h.manager.debugRememberedRefreshTokenCount, 0);
    expect(await h.storedRefreshToken(), 'rt-3');
    await h.expectNextStartSignsIn(mode);
  });

  for (final MapEntry(key: name, value: change)
      in <String, Future<void> Function(Harness h)>{
        'another refresh token': (h) =>
            h.changeStoredToken({'refresh_token': 'rt-tab'}),
        "somebody else's session": (h) => h.changeStoredToken({
          'id_token': h.idToken(signingKey, claims: {'sub': 'user-tab'}),
        }),
        "another provider's session": (h) => h.changeStoredToken({
          'id_token': h.idToken(signingKey, claims: {'iss': 'https://tab'}),
        }),
        'nothing': (h) => h.store.removeMany(
          _secure,
          keys: {OidcConstants_Store.currentToken},
        ),
      }.entries) {
    for (final web in [false, true]) {
      _test('leaves $name alone that was stored meanwhile'
          '${web ? ', on the web' : ''}', (mode) async {
        final h = _harness(_expired())..refreshGate = Completer();
        await h.begin(mode);
        h.manager.web = web;
        expect(h.sentRefreshTokens, ['rt']);
        await change(h);
        final before = await h.content();
        await h.disposeAnd(h.refreshGate!.complete);

        expect(await h.content(), before);
        // After a sign-out in another tab they are nobody's.
        final isSignOut = web && name == 'nothing';
        expect(h.revoked, isSignOut ? ['rt-2', 'at-2'] : isEmpty);
      });
    }
  }

  _test('after a sign-out, the answer is still revoked', (mode) async {
    final h = _harness(Scenario(storedKeys: true));
    await h.start(mode);
    h.refreshGate = Completer();
    final refreshed = h.manager.refreshToken();
    await _wait();
    await h.manager.forgetUser();
    await h.disposeAnd(h.refreshGate!.complete);
    await refreshed;

    expect(await h.content(), isEmpty);
    expect(h.revoked, ['rt-2', 'at-2']);
  });

  _test('raises no event once it was called', (mode) async {
    final h = _harness(Scenario(storedKeys: true));
    await h.start(mode);
    h.manager.disposeGate = Completer();
    final before = h.events.length;
    final disposing = h.manager.dispose();
    await h.manager.forgetUser();
    h.manager.disposeGate!.complete();
    await disposing;
    await h.settle();
    expect(h.events.skip(before), isEmpty);
  });
}

void _signInThatIsNotSaved() {
  test('while the check refreshes', () async {
    await inFakeTime(() async {
      final h = _harness(_expired())..refreshGate = Completer();
      await h.begin(OidcInitMode.cacheFirst);
      expect(h.sentRefreshTokens, ['rt']);
      await h.failToSignIn();
      h.refreshGate!.complete();
      await h.settle();

      h.expectSignedIn();
      expect(await h.storedRefreshToken(), 'rt-2');
      await h.expectNextStartSignsIn(OidcInitMode.cacheFirst);
    });
  });

  test('while the check writes before its refresh', () async {
    await inFakeTime(() async {
      final h = _harness(_expired());
      await h.prepare(OidcInitMode.cacheFirst);
      final gate = Completer<void>();
      h.s.beforeWrite = (_) => gate.future;
      unawaited(h.manager.init());
      await _wait();
      await h.failToSignIn();
      gate.complete();
      await h.settle();

      h.expectSignedIn();
      await h.expectNextStartSignsIn(OidcInitMode.cacheFirst);
    });
  });

  test('while the keys of the check load', () async {
    await inFakeTime(() async {
      final h = _harness(Scenario())..keysGate = Completer();
      await h.begin(OidcInitMode.cacheFirst);
      h.s.refuseWrites();
      final signIn = expectLater(h.signInAsOther(), throwsA(anything));
      h.keysGate!.complete();
      await signIn;
      h.s.beforeWrite = null;
      await h.settle();

      // The store refused the check's own write too, or worked again by then.
      if (h.signedIn) {
        h.expectSignedIn();
      } else {
        expect(h.kept, [OidcStoredSessionKeptReason.storeWriteFailed]);
        expect((await h.manager.restoreSession())?.uid, 'user-1');
      }
      await h.expectNextStartSignsIn(OidcInitMode.cacheFirst);
    });
  });

  _test('while restoreSession() refreshes', (mode) async {
    final h = _harness(_expired(refresh: Refresh.status503))..rotating = false;
    await h.start(mode);
    h
      ..scenario.refresh = Refresh.ok
      ..sentRefreshTokens.clear()
      ..rotating = true
      ..refreshGate = Completer();
    final restoring = h.manager.restoreSession();
    await _wait();
    await h.failToSignIn();
    h.refreshGate!.complete();

    expect((await restoring)?.uid, 'user-1');
    h.expectSignedIn();
    expect(await h.storedRefreshToken(), 'rt-2');
    await h.expectNextStartSignsIn(mode);
  });

  _test('while a signed-in refresh is out', (mode) async {
    final h = _harness(Scenario(storedKeys: true))..signInSubject = 'user-1';
    await h.start(mode);
    h.refreshGate = Completer();
    final refreshed = h.manager.refreshToken();
    await _wait();
    await h.failToSignIn();
    h.refreshGate!.complete();

    expect((await refreshed)?.token.refreshToken, 'rt-2');
    expect(h.manager.currentUser?.token.refreshToken, 'rt-2');
    await h.expectNextStartSignsIn(mode);
  });

  _test('and a sign-out while an older write is open', (mode) async {
    final h = _harness(Scenario(storedKeys: true))..signInSubject = 'user-1';
    await h.start(mode);
    final gate = h.s.holdNextSave();
    final refreshed = h.manager.refreshToken();
    await _wait();
    expect(h.sentRefreshTokens, ['rt']);
    h.s.refuseWrites();
    final signedIn = h.signInAsOther();
    await _wait();
    await h.manager.forgetUser();
    gate.complete();
    await refreshed;
    expect(await signedIn, isNull);
    await h.settle();

    expect(await h.content(), isEmpty);
    expect(h.signedIn, isFalse);
    await h.manager.dispose();
  });
}

/// A sign-in whose write is open while the check reaches its next step.
void _signInBeingSaved() {
  for (final saved in [false, true]) {
    final outcome = saved ? 'is saved' : 'is not saved';

    Future<void> run(
      Scenario scenario, {
      required Future<void> Function(Harness h) check,
    }) => inFakeTime(() async {
      final h = _harness(scenario)..refreshGate = Completer();
      await h.begin(OidcInitMode.cacheFirst);
      expect(h.sentRefreshTokens, ['rt']);
      final gate = h.s.holdNextSave(thenRefuse: !saved);
      final signIn = h.signInAsOther().then<Object?>(
        (user) => user?.uid,
        onError: (Object error) => error,
      );
      await _wait();
      h.refreshGate!.complete();
      await _wait();
      // The check waits for what becomes of the sign-in.
      expect(h.kept, isEmpty);
      expect(h.events.whereType<OidcTokenRefreshFailedEvent>(), isEmpty);
      expect(h.events.whereType<OidcPreLogoutEvent>(), isEmpty);
      expect(h.revoked, isEmpty);
      expect(await h.storedRefreshToken(), 'rt');
      gate.complete();
      expect(await signIn, saved ? 'user-2' : isA<StateError>());
      await h.settle();
      await check(h);
      await h.manager.dispose();
    });

    void expectOther(Harness h) {
      expect(h.manager.currentUser?.uid, 'user-2');
      expect(h.kept, isEmpty);
      expect(h.events.whereType<OidcTokenRefreshFailedEvent>(), isEmpty);
      expect(h.events.whereType<OidcPreLogoutEvent>(), isEmpty);
    }

    test('the refresh works, the sign-in $outcome', () async {
      await run(
        _expired(),
        check: (h) async {
          if (saved) {
            expectOther(h);
            expect(await h.storedRefreshToken(), 'rt-pw');
            // The refresh got a token that no session holds.
            expect(h.revoked, ['rt-2']);
          } else {
            h.expectSignedIn();
            expect(await h.storedRefreshToken(), 'rt-2');
            await h.expectNextStartSignsIn(OidcInitMode.cacheFirst);
          }
        },
      );
    });

    test('the refresh is refused for good, the sign-in $outcome', () async {
      await run(
        _expired(refresh: Refresh.invalidGrant),
        check: (h) async {
          if (saved) {
            expectOther(h);
            expect(await h.storedRefreshToken(), 'rt-pw');
          } else {
            expect(h.signedIn, isFalse);
            expect(await h.sessionKept, isFalse);
          }
        },
      );
    });

    test('the refresh fails for now, the sign-in $outcome', () async {
      await run(
        _expired(refresh: Refresh.status503),
        check: (h) async {
          if (saved) {
            expectOther(h);
            expect(await h.storedRefreshToken(), 'rt-pw');
          } else {
            expect(h.signedIn, isFalse);
            expect(h.kept, [OidcStoredSessionKeptReason.refreshUnavailable]);
            expect(await h.storedRefreshToken(), 'rt');
          }
        },
      );
    });

    test(
      "the answer's ID token can't be checked, the sign-in $outcome",
      () async {
        final scenario = _expired(refresh: Refresh.rotatedSigner)
          ..keys = Keys.connectionError;
        await run(
          scenario,
          check: (h) async {
            if (saved) {
              expectOther(h);
              expect(await h.storedRefreshToken(), 'rt-pw');
              expect(h.revoked, ['rt-2']);
            } else {
              expect(h.signedIn, isFalse);
              expect(h.kept, [OidcStoredSessionKeptReason.keysNotCurrent]);
              expect(await h.storedRefreshToken(), 'rt-2');
            }
          },
        );
      },
    );

    test('no refresh is sent before the sign-in $outcome', () async {
      await inFakeTime(() async {
        final h = _harness(_expired());
        await h.prepare(OidcInitMode.cacheFirst);
        final first = Completer<void>();
        h.s.beforeWrite = (_) => first.future;
        unawaited(h.manager.init());
        await _wait();
        final gate = h.s.holdNextSave(thenRefuse: !saved);
        final signIn = h.signInAsOther().then<void>(
          (_) {},
          onError: (Object _) {},
        );
        await _wait();
        first.complete();
        await _wait();
        expect(h.sentRefreshTokens, isEmpty);
        gate.complete();
        await signIn;
        await h.settle();

        if (saved) {
          expectOther(h);
          expect(h.sentRefreshTokens, isEmpty);
          expect(await h.storedRefreshToken(), 'rt-pw');
        } else {
          h.expectSignedIn();
          expect(h.sentRefreshTokens, ['rt']);
        }
        await h.manager.dispose();
      });
    });
  }

  for (final MapEntry(key: name, value: (break_, reason))
      in <String, (void Function(Harness h), OidcStoredSessionKeptReason)>{
        'cannot read the store': (
          (h) => h.s.beforeRead = () => throw StateError('stored-text'),
          OidcStoredSessionKeptReason.storeUnavailable,
        ),
        'finds a session the app refuses': (
          (h) {},
          OidcStoredSessionKeptReason.sessionRejected,
        ),
      }.entries) {
    for (final saved in [false, true]) {
      test('a check that $name says so only if the sign-in fails, '
          'saved $saved', () async {
        await inFakeTime(() async {
          final h = _harness(
            Scenario(
              storedKeys: true,
              isLoadedTokenAcceptable: (_, _) => false,
              shouldRemoveInvalidToken: (_, _) => false,
            ),
          );
          await h.start(OidcInitMode.blockingValidate);
          expect(h.kept, [OidcStoredSessionKeptReason.sessionRejected]);
          final reading = Completer<void>();
          h.s.beforeRead = () async {
            h.s.beforeRead = null;
            await reading.future;
            await h.s.beforeRead?.call();
          };
          final restoring = h.manager.restoreSession();
          await _wait();
          final gate = h.s.holdNextSave(thenRefuse: !saved);
          final signIn = h.signInAsOther().then<Object?>(
            (user) => user?.uid,
            onError: (Object error) => error,
          );
          await _wait();
          break_(h);
          reading.complete();
          await _wait(20);
          expect(h.kept, hasLength(1));
          gate.complete();
          expect(await signIn, saved ? 'user-2' : isA<StateError>());
          expect((await restoring)?.uid, saved ? 'user-2' : null);
          await _wait();

          if (saved) {
            expect(h.kept, hasLength(1));
            expect(h.manager.keptSession, isNull);
          } else {
            expect(h.kept.skip(1), [reason]);
          }
          await h.manager.dispose();
        });
      });
    }
  }

  test('a check that ends with an error says so only if the sign-in fails', () {
    return inFakeTime(() async {
      final h = _harness(Scenario(storedKeys: true));
      final reading = Completer<void>();
      await h.prepare(OidcInitMode.cacheFirst);
      await h.manager.init();
      // The check looks up how old the discovery document is.
      h.s.beforeDiscoveryRead = () async {
        await reading.future;
        throw StateError('stored-text');
      };
      final gate = h.s.holdNextSave();
      final signIn = h.signInAsOther();
      await _wait();
      reading.complete();
      await _wait();
      expect(h.kept, isEmpty);
      gate.complete();
      expect((await signIn)?.uid, 'user-2');
      await h.settle();
      expect(h.kept, isEmpty);
      expect(h.manager.keptSession, isNull);
      expect(h.manager.currentUser?.uid, 'user-2');
      await h.manager.dispose();
    });
  });

  test('a refresh token is saved while somebody starts to sign in', () async {
    await inFakeTime(() async {
      final h = _harness(_expired(refresh: Refresh.rotatedSigner));
      h.onRequest = (request) async {
        if (request.url.path == '/token') {
          h.scenario.keys = Keys.connectionError;
        }
      };
      await h.prepare(OidcInitMode.cacheFirst);
      // The new refresh token alone.
      final first = h.s.holdNextSave();
      await h.manager.init();
      await _wait();
      expect(h.sentRefreshTokens, ['rt']);
      h
        ..onRequest = null
        ..scenario.keys = Keys.ok;
      final second = h.s.holdNextSave();
      final signIn = h.signInAsOther();
      await _wait();
      first.complete();
      await _wait();
      expect(h.kept, isEmpty);
      expect(h.events.whereType<OidcTokenRefreshFailedEvent>(), isEmpty);
      second.complete();
      expect((await signIn)?.uid, 'user-2');
      await h.settle();

      expect(h.kept, isEmpty);
      expect(h.events.whereType<OidcTokenRefreshFailedEvent>(), isEmpty);
      expect(await h.storedRefreshToken(), 'rt-pw');
      expect(h.revoked, ['rt-2']);
      await h.manager.dispose();
    });
  });

  for (final MapEntry(key: call, value: refresh)
      in <String, Future<Object?> Function(Harness h)>{
        'refreshToken()': (h) async =>
            (await h.manager.refreshToken())?.token.accessToken,
        'getAccessToken()': (h) => h.manager.getAccessToken(forceRefresh: true),
      }.entries) {
    for (final answer in [Refresh.invalidGrant, Refresh.status503]) {
      test(
        '$call that fails with ${answer.name} gives the new token',
        () async {
          await inFakeTime(() async {
            final h = _harness(Scenario(storedKeys: true, refresh: answer))
              ..signInSubject = 'user-1';
            await h.start(OidcInitMode.blockingValidate);
            h.refreshGate = Completer();
            final refreshed = refresh(h);
            await _wait();
            final gate = h.s.holdNextSave();
            final signIn = h.signInAsOther();
            await _wait();
            h.refreshGate!.complete();
            await _wait();
            gate.complete();

            expect(await refreshed, 'at-pw');
            expect((await signIn)?.token.accessToken, 'at-pw');
            expect(h.events.whereType<OidcTokenRefreshFailedEvent>(), isEmpty);
            await h.manager.dispose();
          });
        },
      );
    }
  }

  // An app may call the manager from its own saveUser(). Waiting there for the
  // sign-in, or for work that waits for it, would never end. And a refresh of
  // the earlier session would be saved over the new one.
  for (final MapEntry(key: other, value: (scenario, mode, start))
      in <
            String,
            (
              Scenario Function(),
              OidcInitMode,
              Future<Object?> Function(Harness h)?,
            )
          >{
            'nothing else runs': (
              () => Scenario(storedKeys: true),
              OidcInitMode.blockingValidate,
              null,
            ),
            'the start-up check refreshes': (
              _expired,
              OidcInitMode.cacheFirst,
              (h) => h.manager.init(),
            ),
            'another call refreshes': (
              () => Scenario(storedKeys: true),
              OidcInitMode.blockingValidate,
              (h) => h.manager.getAccessToken(forceRefresh: true),
            ),
            'restoreSession() refreshes': (
              () => _expired(refresh: Refresh.status503),
              OidcInitMode.blockingValidate,
              (h) => h.manager.restoreSession(),
            ),
          }
          .entries) {
    for (final MapEntry(key: name, value: call)
        in <String, Future<Object?> Function(OidcUserManagerBase manager)>{
          'getAccessToken()': (manager) => manager.getAccessToken(),
          'getAccessToken(forceRefresh: true)': (manager) =>
              manager.getAccessToken(forceRefresh: true),
          'signInSilent()': (manager) => manager.signInSilent(),
          'restoreSession()': (manager) => manager.restoreSession(),
          'refreshToken()': (manager) => manager.refreshToken(),
        }.entries) {
      for (final last in [false, true]) {
        test("$name in saveUser(), ${last ? 'after' : 'before'} the manager's, "
            'while $other', () async {
          await inFakeTime(() async {
            final h = _harness(scenario())
              ..rotating = false
              ..signInSubject = 'user-1';
            Future<Object?>? running;
            if (mode == OidcInitMode.cacheFirst) {
              h.refreshGate = Completer();
              await h.prepare(mode);
              await h.manager.init();
            } else {
              await h.start(mode);
              h
                ..scenario.refresh = Refresh.ok
                ..refreshGate = Completer();
              running = start?.call(h);
            }
            await _wait();
            expect(h.sentRefreshTokens, start == null ? isEmpty : isNotEmpty);
            final sent = h.sentRefreshTokens.length;
            final before = h.manager.currentUser;

            var calls = 0;
            Object? result;
            h.manager
              ..overrideRunsLast = last
              ..inOverride = () async {
                calls++;
                unawaited(_wait(2).then((_) => h.refreshGate!.complete()));
                result = await call(h.manager);
              };
            final user = await h.signInAsOther();
            await running;
            await h.settle();

            expect(calls, 1);
            expect(user?.token.accessToken, 'at-pw');
            expect(h.manager.currentUser, same(user));
            expect(h.manager.keptSession, isNull);
            expect(await h.storedRefreshToken(), 'rt-pw');
            // The earlier session, as long as it needs no refresh.
            expect(result, switch (name) {
              'restoreSession()' => same(before),
              'getAccessToken()'
                  when before != null && !before.token.isAccessTokenExpired() =>
                before.token.accessToken,
              _ => isNull,
            });
            expect(h.sentRefreshTokens, hasLength(sent));
            await h.manager.dispose();
          });
        });
      }
    }
  }

  test('a refresh behind two sign-ins waits for both', () async {
    await inFakeTime(() async {
      final h = _harness(Scenario(storedKeys: true))..signInSubject = 'user-1';
      await h.start(OidcInitMode.blockingValidate);
      final gates = [Completer<void>(), Completer<void>()];
      final next = gates.iterator;
      h.s.beforeWrite = (keys) async {
        if (keys.contains(OidcConstants_Store.currentToken) &&
            next.moveNext()) {
          await next.current.future;
        }
      };
      final first = h.signInAsOther();
      await _wait();
      final second = h.signInAsOther();
      await _wait();
      gates.first.complete();
      await first;
      // The second one is being saved now.
      final token = h.manager.getAccessToken(forceRefresh: true);
      await _wait();
      expect(h.sentRefreshTokens, isEmpty);
      gates.last.complete();
      final user = await second;

      expect(await token, 'at-pw');
      expect(h.sentRefreshTokens, isEmpty);
      expect(h.manager.currentUser, same(user));
      await h.manager.dispose();
    });
  });

  test('a refresh the app makes later waits for the next sign-in', () async {
    await inFakeTime(() async {
      final h = _harness(Scenario(storedKeys: true))..signInSubject = 'user-1';
      await h.start(OidcInitMode.blockingValidate);
      Future<Object?>? later;
      h.manager.inOverride = () async {
        later = _wait(10).then((_) => h.manager.refreshToken());
      };
      await h.signInAsOther();
      final gate = h.s.holdNextSave();
      final signIn = h.signInAsOther();
      await _wait(20);
      expect(h.sentRefreshTokens, isEmpty);
      gate.complete();
      final user = await signIn;

      expect(await later, same(user));
      expect(h.sentRefreshTokens, isEmpty);
      await h.manager.dispose();
    });
  });

  for (final web in [false, true]) {
    test('a sign-out during a refresh the app makes while the session is '
        'deleted${web ? ', on the web' : ''}', () async {
      await inFakeTime(() async {
        final h = _harness(Scenario(storedKeys: true, refreshToken: null));
        await h.start(OidcInitMode.blockingValidate);
        h.manager
          ..web = web
          ..inOverride = () async {
            final gate = h.s.holdNextSave();
            final refreshed = h.manager.refreshToken(
              overrideRefreshToken: 'rt',
            );
            await _wait();
            await h.manager.forgetUser();
            gate.complete();
            await refreshed;
          };
        await _wait(3600);
        await h.settle();

        expect(h.signedIn, isFalse);
        expect(await h.content(), isEmpty);
        expect((await h.signInAsOther())?.uid, 'user-2');
        await h.manager.dispose();
      }, seconds: 8000);
    });
  }

  test('a sign-out meanwhile wins', () async {
    await inFakeTime(() async {
      final h = _harness(Scenario(storedKeys: true))..signInSubject = 'user-1';
      await h.start(OidcInitMode.blockingValidate);
      final gate = h.s.holdNextSave();
      final signIn = h.signInAsOther();
      await _wait();
      await h.manager.forgetUser();
      gate.complete();

      expect(await signIn, isNull);
      expect(h.signedIn, isFalse);
      expect(await h.content(), isEmpty);
      await h.settle();
      expect(h.revoked, ['rt-pw', 'at-pw']);
      await h.manager.dispose();
    });
  });

  test('a write that a sign-out undoes does not hit it', () async {
    await inFakeTime(() async {
      final h = _harness(Scenario(storedKeys: true));
      await h.start(OidcInitMode.blockingValidate);
      final gate = h.s.holdNextSave();
      final refreshed = h.manager.refreshToken();
      await _wait();
      await h.manager.forgetUser();
      final removing = Completer<void>();
      h.s.beforeRemove = (_) async {
        if (!removing.isCompleted) removing.complete();
        await _wait();
      };
      gate.complete();
      await removing.future;
      await h.signInAsOther();
      await refreshed;
      await h.settle();

      expect(h.manager.currentUser?.uid, 'user-2');
      expect(await h.storedRefreshToken(), 'rt-pw');
      await h.manager.dispose();
    });
  });

  // The session's removal takes a while, and somebody signs in meanwhile.
  for (final MapEntry(key: name, value: (scenario, end))
      in <String, (Scenario, Future<void> Function(Harness h))>{
        'a check that deletes the session': (
          _expired(refresh: Refresh.status503),
          (h) async {
            h.scenario.refresh = Refresh.invalidGrant;
            await h.manager.restoreSession();
          },
        ),
        'an expired token that forgets the user': (
          Scenario(storedKeys: true, refreshToken: null),
          (h) => _wait(3600),
        ),
      }.entries) {
    test('$name does not hit a sign-in that starts meanwhile', () async {
      await inFakeTime(() async {
        final h = _harness(scenario)
          ..rotating = false
          ..signInSubject = 'user-1';
        await h.start(OidcInitMode.blockingValidate);
        final removing = Completer<void>();
        h.s.beforeRemove = (keys) async {
          if (!keys.contains(OidcConstants_Store.currentToken)) return;
          if (!removing.isCompleted) removing.complete();
          await _wait(5);
        };
        final ending = end(h);
        await removing.future;
        final user = await h.signInAsOther();
        await ending;
        await h.settle();

        expect(user, isNotNull);
        expect(h.manager.currentUser, same(user));
        expect(await h.storedRefreshToken(), 'rt-pw');
        await h.manager.dispose();
      }, seconds: 8000);
    });
  }

  test('a call that waited for it returns the new user', () async {
    await inFakeTime(() async {
      final h = _harness(_expired(refresh: Refresh.status503))
        ..rotating = false;
      await h.start(OidcInitMode.blockingValidate);
      h.refreshGate = Completer();
      final restoring = h.manager.restoreSession();
      await _wait();
      final gate = h.s.holdNextSave();
      final signIn = h.signInAsOther();
      await _wait();
      h.refreshGate!.complete();
      await _wait();
      gate.complete();

      expect((await restoring)?.uid, 'user-2');
      await signIn;
      await h.manager.dispose();
    });
  });

  test('a sign-out and another sign-in follow', () async {
    await inFakeTime(() async {
      final h = _harness(Scenario(storedKeys: true))..signInSubject = 'user-1';
      await h.start(OidcInitMode.blockingValidate);
      final gate = h.s.holdNextSave();
      final first = h.signInAsOther();
      await _wait();
      await h.manager.forgetUser();
      h.signInSubject = 'user-3';
      final second = h.signInAsOther();
      await _wait();
      gate.complete();

      expect(await first, isNull);
      expect((await second)?.uid, 'user-3');
      await h.settle();
      expect(h.manager.currentUser?.uid, 'user-3');
      expect(
        _subjectOf(await h.storedIdToken()),
        'user-3',
      );
      await h.manager.dispose();
    });
  });
}

/// The `sub` in [idToken].
String? _subjectOf(String? idToken) {
  final payload = idToken!.split('.')[1];
  final claims = jsonDecode(
    utf8.decode(base64Url.decode(base64Url.normalize(payload))),
  );
  return (claims as Map<String, dynamic>)['sub'] as String?;
}

void _overtakenWhileWriting() {
  test('forgetUser() during the write before the refresh', () async {
    await inFakeTime(() async {
      final h = _harness(_expired());
      await h.prepare(OidcInitMode.cacheFirst);
      final gate = Completer<void>();
      h.s.beforeWrite = (_) => gate.future;
      unawaited(h.manager.init());
      await _wait();
      await h.manager.forgetUser();
      gate.complete();
      await h.settle();

      expect(h.sentRefreshTokens, isEmpty);
      expect(await h.content(), isEmpty);
      await h.manager.dispose();
    });
  });

  test('a sign-in during the write before the refresh', () async {
    await inFakeTime(() async {
      final h = _harness(_expired());
      await h.prepare(OidcInitMode.cacheFirst);
      final gate = Completer<void>();
      h.s.beforeWrite = (_) => gate.future;
      unawaited(h.manager.init());
      await _wait();
      h.s.beforeWrite = null;
      await h.signInAsOther();
      gate.complete();
      await h.settle();

      expect(h.manager.currentUser?.uid, 'user-2');
      expect(await h.storedRefreshToken(), 'rt-pw');
      expect(h.sentRefreshTokens, isEmpty);
      await h.manager.dispose();
    });
  });

  _test('forgetUser() during the refresh after a UserInfo 401', (mode) async {
    final h = _harness(
      Scenario(storedKeys: true, userInfo: UserInfo.rejectsStoredToken),
    )..refreshGate = Completer();
    await h.begin(mode);
    expect(h.sentRefreshTokens, ['rt']);
    await h.manager.forgetUser();
    h.refreshGate!.complete();
    await h.settle();

    expect(h.events.whereType<OidcUserInfoFailedEvent>(), isEmpty);
    expect(h.kept, isEmpty);
    expect(h.signedIn, isFalse);
    expect(await h.content(), isEmpty);
    await h.manager.dispose();
  });

  test('forgetUser() while init() refreshes', () async {
    await inFakeTime(() async {
      final h = _harness(_expired())..refreshGate = Completer();
      await h.begin(OidcInitMode.blockingValidate);
      await h.manager.forgetUser();
      h.refreshGate!.complete();
      await h.settle();

      expect(h.signedIn, isFalse);
      expect(await h.content(), isEmpty);
      expect(h.revoked, ['rt-2', 'at-2']);
      await h.manager.dispose();
    });
  });
}

/// A refresh token that couldn't be saved is only remembered.
void _rememberedToken() {
  _test('logout() revokes it, not the used one', (mode) async {
    final h = _harness(_expired());
    await h.startWithUnsavedToken(mode);
    await h.manager.logout();
    await h.settle();

    expect(h.revoked, ['rt-2', 'at']);
    expect(await h.content(), isEmpty);
    expect(h.manager.debugRememberedRefreshTokenCount, 0);
    await h.manager.dispose();
  });

  _test('forgetUser() forgets it', (mode) async {
    final h = _harness(_expired());
    await h.prepare(mode);
    final before = await h.content();
    await h.startWithUnsavedToken(mode);
    await h.manager.forgetUser();
    expect(h.manager.debugRememberedRefreshTokenCount, 0);

    await h.store.setMany(_secure, values: before);
    await h.manager.restoreSession();
    expect(h.sentRefreshTokens, ['rt', 'rt']);
    await h.manager.dispose();
  });

  _test('a sign-in forgets it once it is saved', (mode) async {
    final h = _harness(_expired());
    await h.startWithUnsavedToken(mode);
    await h.failToSignIn();
    expect(h.manager.debugRememberedRefreshTokenCount, 1);

    await h.signInAsOther();
    expect(h.manager.debugRememberedRefreshTokenCount, 0);
    expect(await h.storedRefreshToken(), 'rt-pw');
    await h.manager.dispose();
  });

  _test('a provider that issues an earlier one again', (mode) async {
    final h = _harness(_expired());
    await h.startWithUnsavedToken(mode);
    h
      ..rotating = false
      ..nextRefreshToken = 'rt'
      ..onRequest = (request) async {
        if (request.url.path == '/token') h.s.refuseWrites();
      };
    expect(await h.manager.restoreSession(), isNull);
    h
      ..onRequest = null
      ..s.beforeWrite = null;
    expect(await h.manager.restoreSession(), isNotNull);
    expect(h.sentRefreshTokens, ['rt', 'rt-2', 'rt']);
    await h.manager.dispose();
  });

  _test('dispose() forgets it', (mode) async {
    final h = _harness(_expired());
    await h.startWithUnsavedToken(mode);
    await h.manager.dispose();
    expect(h.manager.debugRememberedRefreshTokenCount, 0);
  });

  _test('a session that is refused for good takes it along', (mode) async {
    final h = _harness(_expired());
    await h.startWithUnsavedToken(mode);
    h.scenario.refresh = Refresh.invalidGrant;
    expect(await h.manager.restoreSession(), isNull);
    expect(h.sentRefreshTokens, ['rt', 'rt-2']);
    expect(await h.content(), isEmpty);
    expect(h.manager.debugRememberedRefreshTokenCount, 0);
    await h.manager.dispose();
  });
}

/// The write before the refresh, which shows that the store takes one.
void _firstWrite() {
  Future<Harness> holdFirstWrite(
    OidcInitMode mode,
    Future<void> Function(Harness h) meanwhile,
  ) async {
    final h = _harness(_expired(refresh: Refresh.status503));
    await h.prepare(mode);
    await h.store.set(
      _secure,
      key: OidcConstants_Store.currentUserAttributes,
      value: '{"of":"user-1"}',
    );
    final gate = Completer<void>();
    h.s.beforeWrite = (_) => gate.future;
    unawaited(h.manager.init());
    await _wait();
    h.s.beforeWrite = null;
    await meanwhile(h);
    gate.complete();
    await h.settle();
    return h;
  }

  _test("leaves another tab's session as it is", (mode) async {
    late Map<String, String> stored;
    final h = await holdFirstWrite(mode, (h) async {
      await h.changeStoredToken({
        'refresh_token': 'rt-tab',
        'id_token': h.idToken(signingKey, claims: {'sub': 'user-tab'}),
      });
      await h.store.set(
        _secure,
        key: OidcConstants_Store.currentUserAttributes,
        value: '{"of":"user-tab"}',
      );
      stored = await h.content();
    });
    expect(await h.content(), stored);
    await h.manager.dispose();
  });

  _test('stores nothing after another tab signed out', (mode) async {
    final h = await holdFirstWrite(
      mode,
      (h) async => h.store.removeMany(
        _secure,
        keys: await h.store.getAllKeys(_secure),
      ),
    );
    expect(await h.content(), isEmpty);
    await h.manager.dispose();
  });

  _test('leaves nothing behind', (mode) async {
    final h = _harness(_expired());
    await h.prepare(mode);
    h.s.written.clear();
    await h.manager.init();
    await h.settle();

    h.expectSignedIn();
    const session = {
      OidcConstants_Store.currentToken,
      OidcConstants_Store.currentUserInfo,
      OidcConstants_Store.currentUserAttributes,
    };
    expect((await h.content()).keys.toSet(), session);
    // One write of its own, and two for the refresh, the first of them only for
    // the new refresh token.
    expect(h.s.written, hasLength(3));
    expect(h.s.written.first.intersection(session), isEmpty);
    expect(h.s.written[1], {OidcConstants_Store.currentToken});
    expect(h.s.written.last, session);
    await h.manager.dispose();
  });

  _test('goes on when it cannot be removed, and a sign-out removes it', (
    mode,
  ) async {
    final records = <LogRecord>[];
    final logs = Logger.root.onRecord.listen(records.add);
    addTearDown(logs.cancel);
    final h = _harness(_expired());
    await h.prepare(mode);
    h.s.beforeRemove = (_) => throw StateError('stored-text');
    await h.manager.init();
    await h.settle();
    h.expectSignedIn();
    expect(await h.content(), hasLength(4));
    expect(
      records.map((r) => '${r.message} ${r.error}').join(),
      isNot(contains('stored-text')),
    );

    h.s.beforeRemove = null;
    await h.manager.forgetUser();
    expect(await h.content(), isEmpty);
    await h.manager.dispose();
  });
}

void main() {
  group('dispose()', _dispose);
  group('a sign-in that cannot be saved', _signInThatIsNotSaved);
  group('a sign-in that is being saved', _signInBeingSaved);
  group('overtaken:', _overtakenWhileWriting);
  group('a refresh token that is only remembered:', _rememberedToken);
  group('the write before a refresh', _firstWrite);

  _test('a failed read is not reported once somebody is signed in', (
    mode,
  ) async {
    final h = _harness(_expired(refresh: Refresh.status503))..rotating = false;
    await h.start(mode);
    expect(h.kept, [OidcStoredSessionKeptReason.refreshUnavailable]);
    h.scenario.refresh = Refresh.ok;
    final gate = Completer<void>();
    h.s.beforeRead = () async {
      h.s.beforeRead = null;
      await gate.future;
      throw StateError('stored-text');
    };
    final restoring = h.manager.restoreSession();
    await _wait();
    final user = await h.manager.refreshToken(overrideRefreshToken: 'mine');
    expect(user, isNotNull);
    gate.complete();

    expect(await restoring, same(user));
    expect(h.kept, hasLength(1));
    expect(h.manager.keptSession, isNull);
    await h.manager.dispose();
  });

  _test("the app's own refresh of a kept session whose new ID token can't be "
      'checked keeps the new refresh token', (mode) async {
    final h = _harness(Scenario(keys: Keys.connectionError));
    await h.start(mode);
    expect(h.kept, [OidcStoredSessionKeptReason.keysUnavailable]);
    await expectLater(
      h.manager.refreshToken(overrideRefreshToken: 'rt'),
      throwsA(isA<OidcKeySetUnavailableException>()),
    );
    expect(h.sentRefreshTokens, ['rt']);
    expect(await h.storedRefreshToken(), 'rt-2');
    await h.manager.dispose();
  });

  // The registration can still be read, so the result isn't left for the next
  // start.
  _test('with a registered client a pending sign-in result whose verifier '
      'cannot be read makes init() throw', (mode) async {
    final h = Harness(
      Scenario(storedKeys: true),
      store: _Store(),
      registersClient: true,
    )..rotating = true;
    await h.start(mode);
    late OidcAuthorizeRequest sent;
    h.manager.onAuthorize = (request) {
      sent = request;
      h.codeNonce = request.nonce;
      throw StateError('the app ended');
    };
    await expectLater(
      h.manager.loginAuthorizationCodeFlow(),
      throwsA(isA<StateError>()),
    );
    await h.store.setStateResponseData(
      state: sent.state!,
      stateData: 'app://cb?code=code&state=${sent.state}',
    );
    final before = await h.storedIdToken();
    h.s.beforeReadOf = (keys) {
      if (keys.any((key) => key.startsWith('code_verifier'))) {
        throw StateError('stored-text');
      }
    };
    await expectLater(h.restart(mode), throwsA(anything));
    expect(await h.store.getStatesWithResponses(), isEmpty);
    expect(h.kept, isEmpty);

    h.s.beforeReadOf = null;
    expect(await h.storedIdToken(), before);
    await h.restart(mode);
    h.expectSignedIn();
    await h.manager.dispose();
  });

  _test('a pending sign-in result whose verifier cannot be read leaves the '
      'stored session', (mode) async {
    final h = _harness(Scenario(storedKeys: true));
    await h.start(mode);
    late OidcAuthorizeRequest sent;
    h.manager.onAuthorize = (request) {
      sent = request;
      h.codeNonce = request.nonce;
      throw StateError('the app ended');
    };
    await expectLater(
      h.manager.loginAuthorizationCodeFlow(),
      throwsA(isA<StateError>()),
    );
    await h.store.setStateResponseData(
      state: sent.state!,
      stateData: 'app://cb?code=code&state=${sent.state}',
    );
    final before = await h.storedIdToken();
    h.s.beforeRead = () => throw StateError('stored-text');
    await expectLater(h.restart(mode), throwsA(anything));

    h.s.beforeRead = null;
    expect(await h.storedIdToken(), before);
    await h.restart(mode);
    h.expectSignedIn();
    await h.manager.dispose();
  });
}
