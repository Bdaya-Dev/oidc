// forgetUser() called by the app from a hook or callback is a sign-out, also
// while the stored session is being checked.

import 'dart:async';

import 'package:oidc_core/oidc_core.dart';
import 'package:test/test.dart';

import 'harness.dart';
import 'tabs.dart';

enum _From { hook, hookNotAwaited, getIdToken, userInfo, laterTimer }

Future<void> _expectSignedOut(Harness h) async {
  expect(h.manager.currentUser, isNull);
  expect(await h.storedRefreshToken(), isNull);
  expect(h.manager.forgets, 1);
}

void main() {
  for (final mode in OidcInitMode.values) {
    for (final from in _From.values) {
      test('${mode.name}: forgetUser() from ${from.name} signs out', () async {
        await inFakeTime(() async {
          late Harness h;
          var made = false;
          Future<void> signOut() async {
            if (!made) {
              made = true;
              await h.manager.forgetUser();
            }
          }

          h =
              Harness(
                  Scenario(
                    accessTokenExpired: true,
                    storedKeys: true,
                    userInfo: from == _From.userInfo
                        ? UserInfo.ok
                        : UserInfo.off,
                    getIdToken: from != _From.getIdToken
                        ? null
                        : (token) async {
                            await signOut();
                            return null;
                          },
                    hooks: OidcUserManagerHooks(
                      token: OidcHook(
                        modifyRequest: (request) async {
                          if (from == _From.hook) {
                            await signOut();
                          } else if (from == _From.hookNotAwaited) {
                            unawaited(signOut());
                          } else if (from == _From.laterTimer) {
                            Timer(const Duration(minutes: 1), signOut);
                          }
                          return request;
                        },
                      ),
                    ),
                  ),
                )
                ..onRequest = (request) async {
                  if (from == _From.userInfo &&
                      request.url.path == '/userinfo') {
                    await signOut();
                  }
                };

          await h.start(mode);
          await Future<void>.delayed(const Duration(minutes: 2));

          await _expectSignedOut(h);
          await h.manager.dispose();
        });
      });
    }
  }

  test('forgetUser() from a hook of restoreSession() signs out', () async {
    await inFakeTime(() async {
      late Harness h;
      var armed = false;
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
                  await h.manager.forgetUser();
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

      expect(await h.manager.restoreSession(), isNull);
      await h.settle();

      await _expectSignedOut(h);
      await h.manager.dispose();
    });
  });

  test("an app's forgetUser() override runs for the manager's own sign-out "
      'too', () async {
    await inFakeTime(() async {
      final h = Harness(Scenario(storedKeys: true, refreshToken: null));
      await h.start(OidcInitMode.cacheFirst);
      expect(h.signedIn, isTrue);

      await Future<void>.delayed(const Duration(hours: 2));

      expect(h.manager.currentUser, isNull);
      expect(h.manager.forgets, 1);
      await h.manager.dispose();
    }, seconds: 8000);
  });

  test("the manager's own cleanup doesn't stop a sign-in under way", () async {
    await inFakeTime(() async {
      final h = Harness(Scenario(storedKeys: true, refreshToken: null));
      await h.start(OidcInitMode.cacheFirst);
      // Just short of the stored token's expiry, which is when the manager
      // cleans up: the sign-in's request must not reach its time limit first.
      await Future<void>.delayed(
        const Duration(hours: 1) - const Duration(seconds: 32),
      );
      expect(h.manager.forgets, 0);
      final answer = Completer<void>();
      h.onRequest = (request) async {
        if (request.url.path == '/token') {
          await answer.future;
        }
      };
      final signIn = h.signInAsOther();

      await Future<void>.delayed(const Duration(seconds: 4));
      expect(h.manager.forgets, 1);
      answer.complete();

      expect(await signIn, isNotNull);
      expect(h.signedIn, isTrue);
      await h.manager.dispose();
    }, seconds: 8000);
  });

  test("a timer an app's forgetUser() override started during the manager's "
      'cleanup signs out when it fires later', () async {
    await inFakeTime(() async {
      final h = Harness(Scenario(storedKeys: true, refreshToken: null));
      await h.start(OidcInitMode.cacheFirst);
      var started = false;
      var fired = false;
      h.manager.onForget = () {
        if (started) return;
        started = true;
        Timer(const Duration(minutes: 30), () {
          fired = true;
          unawaited(h.manager.forgetUser());
        });
      };

      await Future<void>.delayed(const Duration(hours: 1));
      expect(h.manager.currentUser, isNull);
      expect(await h.signInAsOther(), isNotNull);
      expect(h.signedIn, isTrue);

      await Future<void>.delayed(const Duration(minutes: 31));
      expect(fired, isTrue);
      expect(h.manager.currentUser, isNull);
      expect(await h.storedRefreshToken(), isNull);
      await h.manager.dispose();
    }, seconds: 8000);
  });

  for (final MapEntry(key: name, value: signIn)
      in <String, Future<OidcUser?> Function(Harness h)>{
        'sign-in': (h) => h.signInAsOther(),
        'refresh with a token of its own': (h) =>
            h.manager.refreshToken(overrideRefreshToken: 'rt-app'),
      }.entries) {
    test("a $name that an app's forgetUser() override makes during the "
        "manager's cleanup can be signed out from its hook", () async {
      await inFakeTime(() async {
        late Harness h;
        var signsOut = false;
        h = Harness(
          Scenario(
            storedKeys: true,
            refresh: Refresh.invalidGrant,
            hooks: OidcUserManagerHooks(
              token: OidcHook(
                modifyRequest: (request) async {
                  if (signsOut) {
                    signsOut = false;
                    await h.manager.forgetUser();
                  }
                  return request;
                },
              ),
            ),
          ),
        );
        await h.start(OidcInitMode.blockingValidate);
        var ran = false;
        h.manager.afterForgetUser = () async {
          ran = signsOut = true;
          h.scenario.refresh = Refresh.ok;
          await signIn(h).then((_) {}, onError: (_) {});
          expect(signsOut, isFalse);
        };
        await expectLater(
          h.manager.getAccessToken(forceRefresh: true),
          throwsA(isA<OidcInteractionRequiredException>()),
        );
        await h.settle();
        expect(ran, isTrue);
        expect(h.signedIn, isFalse);
        expect(await h.sessionKept, isFalse);
        await h.manager.dispose();
      });
    });
  }

  test("the cleanup after a refresh that failed for good doesn't stop a "
      'sign-in under way', () async {
    await inFakeTime(() async {
      final h = Harness(
        Scenario(
          storedKeys: true,
          refresh: Refresh.invalidGrant,
          refreshOnlyAtExpiry: true,
        ),
      );
      await h.start(OidcInitMode.cacheFirst);
      h.manager.locks = FakeLocks()..exist = false;
      // The refresh was refused eight seconds ago. The cleanup follows when no
      // other tab has saved a session within ten.
      await Future<void>.delayed(
        const Duration(hours: 1) - const Duration(seconds: 22),
      );
      expect(h.manager.forgets, 0);
      final answer = Completer<void>();
      h.onRequest = (request) async {
        if (request.url.path == '/token' &&
            request.bodyFields['grant_type'] == 'password') {
          await answer.future;
        }
      };
      final signIn = h.signInAsOther();

      await Future<void>.delayed(const Duration(seconds: 4));
      expect(h.manager.forgets, 1);
      answer.complete();

      expect(await signIn, isNotNull);
      expect(h.signedIn, isTrue);
      await h.manager.dispose();
    }, seconds: 8000);
  });

  for (final mode in OidcInitMode.values) {
    for (final from in [_From.hook, _From.getIdToken, _From.userInfo]) {
      test('${mode.name}: forgetUser() from ${from.name} signs out while '
          'init() completes a redirect sign-in', () async {
        await inFakeTime(() async {
          late Harness h;
          var made = 0;
          Future<void> signOut() async {
            if (made++ == 0) {
              await h.manager.forgetUser();
            }
          }

          h =
              Harness(
                  Scenario(
                    storedKeys: true,
                    userInfo: from == _From.userInfo
                        ? UserInfo.ok
                        : UserInfo.off,
                    getIdToken: from != _From.getIdToken
                        ? null
                        : (token) async {
                            await signOut();
                            return null;
                          },
                    hooks: from != _From.hook
                        ? null
                        : OidcUserManagerHooks(
                            token: OidcHook(
                              modifyRequest: (request) async {
                                await signOut();
                                return request;
                              },
                            ),
                          ),
                  ),
                )
                ..codeNonce = 'n'
                ..onRequest = (request) async {
                  if (from == _From.userInfo &&
                      request.url.path == '/userinfo') {
                    await signOut();
                  }
                };
          await h.prepare(mode);
          final state = OidcAuthorizeState(
            redirectUri: Uri.parse('app://cb'),
            extraTokenHeaders: null,
            extraTokenParams: null,
            options: null,
            codeChallenge: 'challenge',
            originalUri: null,
            nonce: 'n',
            clientId: 'client-1',
            managerId: h.manager.id,
          );
          await h.store.setStateData(
            state: state.id,
            stateData: state.toStorageString(),
          );
          await h.store.setStateResponseData(
            state: state.id,
            stateData: 'app://cb?code=c&state=${state.id}',
          );

          await h.manager.init();
          await h.settle();

          expect(h.requests, contains('POST /token'));
          expect(made, isPositive);
          await _expectSignedOut(h);
          await h.manager.dispose();
        });
      });
    }
  }
}
