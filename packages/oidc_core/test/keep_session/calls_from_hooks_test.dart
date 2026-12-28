// Calls to the manager that an app makes from its own code while a refresh or a
// sign-in runs: from the token hook, a settings callback, its HTTP client or
// its own saveUser(). A sign-out made there is final, and a call for a token
// answers at once and leaves the refresh token to the refresh under way.

import 'dart:async';

import 'package:clock/clock.dart';
import 'package:oidc_core/oidc_core.dart';
import 'package:test/test.dart';

import 'harness.dart';

/// Where the app makes the call from.
enum _From {
  /// The token hook, before the request.
  requestHook,

  /// The same, without awaiting the call.
  requestHookNotAwaited,

  /// A timer the token hook starts, which fires while the request is out.
  timer,

  /// The token hook, after the answer.
  responseHook,

  /// `getIdToken`, after the answer.
  getIdToken,

  /// The app's HTTP client, when it sends the UserInfo request.
  userInfo,

  /// The app's own saveUser(), before it calls the manager's.
  saveUserBefore,

  /// The same, after the manager's.
  saveUserAfter;

  /// Whether the token request is only sent after the call was made.
  bool get isBeforeRequest =>
      this == requestHook || this == requestHookNotAwaited;

  /// Whether the answer to the token request was taken before the call was made.
  bool get isAfterAnswer => index > responseHook.index;
}

typedef _Call = Future<Object?> Function(OidcUserManagerBase m);

/// How a call that was made ended, and how long it took.
typedef _Answer = ({Object? value, Object? error, Duration took});

/// Signs `user-1` in with the tokens `at` and `rt`. The next refresh or sign-in
/// then makes [call] once, from [from].
Future<({Harness h, _Answer? Function() answer})> _signedIn(
  _From from,
  _Call call,
) async {
  late Harness h;
  var armed = false;
  _Answer? answer;
  Future<void> make([_From? at]) async {
    if (!armed || (at != null && at != from)) {
      return;
    }
    armed = false;
    final watch = clock.stopwatch()..start();
    try {
      final value = await call(h.manager);
      answer = (value: value, error: null, took: watch.elapsed);
    } on Object catch (e) {
      answer = (value: null, error: e, took: watch.elapsed);
    }
  }

  h =
      Harness(
          Scenario(
            storedKeys: true,
            userInfo: from == _From.userInfo ? UserInfo.ok : UserInfo.off,
            getIdToken: (token) async {
              await make(_From.getIdToken);
              return null;
            },
            hooks: OidcUserManagerHooks(
              token: OidcHook(
                modifyRequest: (request) async {
                  if (from == _From.timer) {
                    Timer(const Duration(milliseconds: 500), make);
                  }
                  unawaited(make(_From.requestHookNotAwaited));
                  await make(_From.requestHook);
                  return request;
                },
                modifyResponse: (response) async {
                  await make(_From.responseHook);
                  return response;
                },
              ),
            ),
          ),
        )
        ..rotating = true
        ..signInSubject = 'user-1'
        ..onRequest = (request) async {
          if (request.url.path == '/userinfo') {
            await make(_From.userInfo);
          } else if (request.url.path == '/token') {
            await Future<void>.delayed(const Duration(seconds: 2));
          }
        };
  await h.start(OidcInitMode.blockingValidate);
  expect(h.manager.currentUser?.token.accessToken, 'at');
  armed = true;
  if (from == _From.saveUserBefore || from == _From.saveUserAfter) {
    h.manager
      ..overrideRunsLast = from == _From.saveUserAfter
      ..inOverride = make;
  }
  return (h: h, answer: () => answer);
}

extension on Harness {
  Future<Map<String, String>> content() async => store.getMany(
    OidcStoreNamespace.secureTokens,
    keys: await store.getAllKeys(OidcStoreNamespace.secureTokens),
  );

  /// The access tokens of every user that was published.
  Set<String?> get published =>
      users.nonNulls.map((user) => user.token.accessToken).toSet();
}

void _signOuts() {
  final work = <String, _Call>{
    'getAccessToken(forceRefresh: true)': (m) =>
        m.getAccessToken(forceRefresh: true),
    'refreshToken()': (m) => m.refreshToken(),
    'a sign-in': (m) => m.loginPassword(username: 'other', password: 'pw'),
  };
  final signOuts = <String, Future<void> Function(OidcUserManagerBase m)>{
    'logout()': (m) => m.logout(),
    'forgetUser()': (m) => m.forgetUser(),
  };
  for (final MapEntry(key: during, value: start) in work.entries) {
    for (final MapEntry(key: name, value: signOut) in signOuts.entries) {
      for (final from in _From.values) {
        test('$name from ${from.name} during $during', () async {
          await inFakeTime(() async {
            final (:h, :answer) = await _signedIn(from, signOut);
            final before = h.manager.currentUser!;
            final isSignIn = during == 'a sign-in';
            final isLogout = name == 'logout()';

            // A refresh that ends while the sign-out is still running may
            // return the user who is being signed out.
            expect(
              await start(h.manager),
              from == _From.requestHookNotAwaited && !isSignIn
                  ? anyOf(isNull, 'at', same(before))
                  : isNull,
            );
            await h.settle();

            expect(answer(), isNotNull);
            expect(answer()!.error, isNull);
            expect(h.manager.currentUser, isNull);
            expect(h.published, {'at'});
            expect(h.users.last, isNull);
            expect(await h.content(), isEmpty);
            expect(h.manager.forgets, 1);
            expect(h.events.whereType<OidcPreLogoutEvent>(), hasLength(1));
            expect(
              h.sentRefreshTokens,
              isSignIn || from.isBeforeRequest ? isEmpty : ['rt'],
            );
            expect(
              h.revoked,
              unorderedEquals([
                // Once the new refresh token is saved, it is the user's.
                if (isLogout) ...[
                  if (from.isAfterAnswer && !isSignIn) 'rt-2' else 'rt',
                  'at',
                ],
                if (isSignIn) ...[
                  'rt-pw',
                  'at-pw',
                ] else if (!from.isBeforeRequest) ...[
                  if (!isLogout || !from.isAfterAnswer) 'rt-2',
                  'at-2',
                ],
              ]),
            );
            expect(
              h.endSessions.map((request) => request.idTokenHint),
              isLogout ? [before.idToken] : isEmpty,
            );

            // Nothing is left that a later sign-in would wait for.
            final user = await h.signInAsOther();
            expect(user?.token.accessToken, 'at-pw');
            expect(h.manager.currentUser, same(user));
            await h.manager.dispose();
          });
        });
      }
    }
  }

  for (final MapEntry(key: name, value: signOut) in signOuts.entries) {
    for (final from in [_From.requestHook, _From.saveUserAfter]) {
      test(
        '$name from ${from.name} during the refresh before expiry',
        () async {
          await inFakeTime(() async {
            final (:h, :answer) = await _signedIn(from, signOut);
            await Future<void>.delayed(const Duration(hours: 2));

            expect(answer()?.error, isNull);
            expect(h.signedIn, isFalse);
            expect(h.published, {'at'});
            expect(await h.content(), isEmpty);
            expect(
              h.sentRefreshTokens,
              from == _From.requestHook ? isEmpty : ['rt'],
            );
            await h.manager.dispose();
          }, seconds: 8000);
        },
      );
    }
  }

  for (final last in [false, true]) {
    test("logout() in saveUser(), ${last ? 'after' : 'before'} the manager's, "
        'during the first sign-in', () async {
      await inFakeTime(() async {
        final h = Harness(Scenario(storedKeys: true));
        await h.start(OidcInitMode.blockingValidate);
        await h.manager.forgetUser();
        h.manager
          ..overrideRunsLast = last
          ..inOverride = h.manager.logout;

        expect(await h.signInAsOther(), isNull);
        await h.settle();

        expect(h.signedIn, isFalse);
        expect(h.published, {'at'});
        expect(await h.content(), isEmpty);
        expect(h.revoked.toSet(), {'rt-pw', 'at-pw'});
        await h.manager.dispose();
      });
    });
  }
}

void _tokenCalls() {
  // The refresh under way, and the refresh token it sends.
  final refreshes = <String, (_Call, String)>{
    'getAccessToken(forceRefresh: true)': (
      (m) => m.getAccessToken(forceRefresh: true),
      'rt',
    ),
    'signInSilent()': ((m) => m.signInSilent(), 'rt'),
    'refreshToken()': ((m) => m.refreshToken(), 'rt'),
    'refreshToken(extraBodyFields: ...)': (
      (m) => m.refreshToken(extraBodyFields: {'tenant': 'a'}),
      'rt',
    ),
    "refreshToken(overrideRefreshToken: 'mine')": (
      (m) => m.refreshToken(overrideRefreshToken: 'mine'),
      'mine',
    ),
  };
  // `at` is valid for an hour.
  final calls = <String, _Call>{
    'getAccessToken()': (m) => m.getAccessToken(),
    'getAccessToken(minValidity: 2 hours)': (m) =>
        m.getAccessToken(minValidity: const Duration(hours: 2)),
    'getAccessToken(forceRefresh: true)': (m) =>
        m.getAccessToken(forceRefresh: true),
    'signInSilent()': (m) => m.signInSilent(),
    'refreshToken()': (m) => m.refreshToken(),
    'refreshToken(extraBodyFields: ...)': (m) =>
        m.refreshToken(extraBodyFields: {'tenant': 'a'}),
    "refreshToken(overrideRefreshToken: 'rt')": (m) =>
        m.refreshToken(overrideRefreshToken: 'rt'),
    'restoreSession()': (m) => m.restoreSession(),
  };
  for (final MapEntry(key: during, value: (start, sent)) in refreshes.entries) {
    for (final MapEntry(key: name, value: call) in calls.entries) {
      for (final from in _From.values) {
        test('$name from ${from.name} during $during', () async {
          await inFakeTime(() async {
            final (:h, :answer) = await _signedIn(from, call);
            final before = h.manager.currentUser;

            final result = await start(h.manager);
            await h.settle();

            expect(
              answer(),
              (
                value: switch (name) {
                  'getAccessToken()' => 'at',
                  'restoreSession()' => same(before),
                  _ => isNull,
                },
                error: isNull,
                took: Duration.zero,
              ).matches,
            );
            expect(h.sentRefreshTokens, [sent]);
            final user = h.manager.currentUser;
            expect(user?.token.accessToken, 'at-2');
            expect(
              result,
              during.startsWith('getAccessToken') ? 'at-2' : same(user),
            );
            expect(h.published, {'at', 'at-2'});
            expect(await h.storedRefreshToken(), 'rt-2');

            // The next one is a refresh like any other.
            expect(await h.manager.getAccessToken(forceRefresh: true), 'at-2');
            expect(h.sentRefreshTokens, [sent, 'rt-2']);
            await h.manager.dispose();
          });
        });
      }
    }
  }

  // The refresh tokens of the refresh under way: the one it sends, and the new
  // one, which the app sees in the answer.
  for (final MapEntry(key: during, value: (start, sent)) in refreshes.entries) {
    for (final from in _From.values) {
      final isAnswered = !from.isBeforeRequest && from != _From.timer;
      for (final token in [sent, if (isAnswered) 'rt-2']) {
        test("refreshToken(overrideRefreshToken: '$token') from ${from.name} "
            'during $during', () async {
          await inFakeTime(() async {
            final (:h, :answer) = await _signedIn(
              from,
              (m) => m.refreshToken(overrideRefreshToken: token),
            );
            await start(h.manager);
            await h.settle();

            expect(
              answer(),
              (value: isNull, error: isNull, took: Duration.zero).matches,
            );
            expect(h.sentRefreshTokens, [sent]);
            expect(h.manager.currentUser?.token.accessToken, 'at-2');
            expect(await h.storedRefreshToken(), 'rt-2');
            await h.manager.dispose();
          });
        });
      }
    }
  }

  test("refreshToken(overrideRefreshToken: 'mine') from a refresh with another "
      "token inside a refresh with 'mine'", () async {
    await inFakeTime(() async {
      late Harness h;
      final answers = <Object?>[];
      var asked = 0;
      h = Harness(
        Scenario(
          storedKeys: true,
          hooks: OidcUserManagerHooks(
            token: OidcHook(
              modifyRequest: (request) async {
                final next = switch (request.request.refreshToken) {
                  'mine' => 'other',
                  'other' => 'mine',
                  _ => null,
                };
                // Two are expected. More would go on without end.
                if (next != null &&
                    h.sentRefreshTokens.isEmpty &&
                    asked++ < 5) {
                  answers.add(
                    await h.manager.refreshToken(overrideRefreshToken: next),
                  );
                }
                return request;
              },
            ),
          ),
        ),
      );
      await h.start(OidcInitMode.blockingValidate);
      await h.manager.refreshToken(overrideRefreshToken: 'mine');

      expect(answers, [isNull, isNotNull]);
      expect(h.sentRefreshTokens, ['other', 'mine']);
      await h.manager.dispose();
    });
  });

  test('getAccessToken(forceRefresh: true) without a refresh token in the '
      'session', () async {
    await inFakeTime(() async {
      late Harness h;
      var armed = false;
      Object? answer = 'none';
      h = Harness(
        Scenario(
          storedKeys: true,
          refreshToken: null,
          hooks: OidcUserManagerHooks(
            token: OidcHook(
              modifyRequest: (request) async {
                if (armed) {
                  armed = false;
                  answer = await h.manager.getAccessToken(forceRefresh: true);
                }
                return request;
              },
            ),
          ),
        ),
      );
      await h.start(OidcInitMode.blockingValidate);
      armed = true;
      final user = await h.manager.refreshToken(overrideRefreshToken: 'mine');

      expect(answer, isNull);
      expect(user?.token.accessToken, 'at-2');
      await h.manager.dispose();
    });
  });
}

/// A session is kept with nobody signed in, and the app refreshes with a token
/// of its own.
void _withNobodySignedIn() {
  final calls = <String, _Call>{
    'restoreSession()': (m) => m.restoreSession(),
    'getAccessToken()': (m) => m.getAccessToken(),
    'signInSilent()': (m) => m.signInSilent(),
    'refreshToken()': (m) => m.refreshToken(),
  };
  for (final MapEntry(key: name, value: call) in calls.entries) {
    test('$name from the token hook', () async {
      await inFakeTime(() async {
        late Harness h;
        var armed = false;
        Object? answer = 'none';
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
                    answer = await call(h.manager);
                  }
                  return request;
                },
              ),
            ),
          ),
        );
        await h.start(OidcInitMode.blockingValidate);
        expect(h.signedIn, isFalse);
        expect(h.manager.keptSession, isNotNull);
        h
          ..scenario.refresh = Refresh.ok
          ..sentRefreshTokens.clear();
        armed = true;

        final user = await h.manager.refreshToken(overrideRefreshToken: 'mine');
        await h.settle();

        expect(answer, isNull);
        expect(h.sentRefreshTokens, ['mine']);
        expect(user, isNotNull);
        expect(h.manager.currentUser, same(user));
        await h.manager.dispose();
      });
    });
  }
}

/// Work that a refresh started and that runs on after it.
void _laterWork() {
  final refreshes = <String, _Call>{
    'getAccessToken(forceRefresh: true)': (m) =>
        m.getAccessToken(forceRefresh: true),
    'refreshToken()': (m) => m.refreshToken(),
  };
  for (final MapEntry(key: during, value: start) in refreshes.entries) {
    test('a timer from saveUser() during $during', () async {
      await inFakeTime(() async {
        final h = Harness(Scenario(storedKeys: true))..rotating = true;
        await h.start(OidcInitMode.blockingValidate);
        final answers = <Object?>[];
        Future<void> ask() async =>
            answers.add(await h.manager.getAccessToken(forceRefresh: true));
        h.manager.inOverride = () async {
          Timer(const Duration(seconds: 1), ask);
          Timer(const Duration(minutes: 1), ask);
          await Future<void>.delayed(const Duration(seconds: 5));
        };
        final result = start(h.manager);
        await Future<void>.delayed(const Duration(seconds: 2));
        // The refresh is still running, so the call left it alone.
        expect(answers, [null]);
        expect(h.sentRefreshTokens, ['rt']);
        expect(await result, isNotNull);

        await Future<void>.delayed(const Duration(minutes: 2));
        expect(answers, [null, 'at-2']);
        expect(h.sentRefreshTokens, ['rt', 'rt-2']);
        expect(await h.storedRefreshToken(), 'rt-3');
        await h.manager.dispose();
      });
    });

    test('a timer from a token hook during $during that fails', () async {
      await inFakeTime(() async {
        late Harness h;
        var armed = false;
        Object? answer;
        h = Harness(
          Scenario(
            storedKeys: true,
            hooks: OidcUserManagerHooks(
              token: OidcHook(
                modifyRequest: (request) async {
                  if (armed) {
                    armed = false;
                    Timer(const Duration(minutes: 1), () async {
                      answer = await h.manager.getAccessToken(
                        forceRefresh: true,
                      );
                    });
                  }
                  return request;
                },
              ),
            ),
          ),
        );
        await h.start(OidcInitMode.blockingValidate);
        h.scenario.refresh = Refresh.status503;
        armed = true;
        await expectLater(start(h.manager), throwsA(isA<OidcException>()));
        h.scenario.refresh = Refresh.ok;

        await Future<void>.delayed(const Duration(minutes: 2));
        expect(answer, 'at-2');
        expect(h.sentRefreshTokens, ['rt', 'rt']);
        await h.manager.dispose();
      });
    });
  }

  test('a timer from the token hook of every refresh', () async {
    await inFakeTime(() async {
      late Harness h;
      final depths = <int>[];
      h = Harness(
        Scenario(
          storedKeys: true,
          hooks: OidcUserManagerHooks(
            token: OidcHook(
              modifyRequest: (request) async {
                depths.add(h.manager.debugRunDepth);
                Timer(
                  const Duration(minutes: 1),
                  () => h.manager.getAccessToken(forceRefresh: true),
                );
                return request;
              },
            ),
          ),
        ),
      );
      await h.start(OidcInitMode.blockingValidate);
      await h.manager.getAccessToken(forceRefresh: true);
      await Future<void>.delayed(const Duration(minutes: 5, seconds: 30));

      // Refreshes that are over are not remembered.
      expect(depths, List.filled(6, 1));
      await h.manager.dispose();
    });
  });

  test('getAccessToken(forceRefresh: true) from every refresh before '
      'expiry', () async {
    await inFakeTime(() async {
      late Harness h;
      final answers = <Object?>[];
      h = Harness(
        Scenario(
          storedKeys: true,
          hooks: OidcUserManagerHooks(
            token: OidcHook(
              modifyRequest: (request) async {
                answers.add(await h.manager.getAccessToken(forceRefresh: true));
                return request;
              },
            ),
          ),
        ),
      )..rotating = true;
      await h.start(OidcInitMode.blockingValidate);
      await Future<void>.delayed(const Duration(minutes: 125));

      expect(answers, [null, null]);
      expect(h.sentRefreshTokens, ['rt', 'rt-2']);
      expect(h.signedIn, isTrue);
      expect(await h.storedRefreshToken(), 'rt-3');
      await h.manager.dispose();
    }, seconds: 9000);
  });
}

/// A refresh that the app makes, with a refresh token of its own, from a hook
/// of work on the stored session.
void _nested() {
  final calls = <String, _Call>{
    'getAccessToken(forceRefresh: true)': (m) =>
        m.getAccessToken(forceRefresh: true),
    'refreshToken()': (m) => m.refreshToken(),
    'signInSilent()': (m) => m.signInSilent(),
  };
  // Starts the work, which refreshes `rt`.
  final work = <String, Future<void> Function(Harness h)>{
    for (final mode in OidcInitMode.values)
      '${mode.name} init()': (h) async {
        await h.prepare(mode);
        await h.manager.init();
      },
    'restoreSession()': (h) async {
      h.scenario.refresh = Refresh.status503;
      await h.start(OidcInitMode.blockingValidate);
      expect(h.signedIn, isFalse);
      h.scenario.refresh = Refresh.ok;
      h.sentRefreshTokens.clear();
      await h.manager.restoreSession();
    },
  };
  for (final MapEntry(key: during, value: start) in work.entries) {
    for (final MapEntry(key: name, value: call) in calls.entries) {
      for (final outlives in [false, true]) {
        test(
          '$name from a refresh that ${outlives ? 'outlives' : 'ends before'} '
          'the $during it was made in',
          () async {
            await inFakeTime(() async {
              late Harness h;
              Object? answer = 'none';
              Duration? took;
              Future<void> make() async {
                final watch = clock.stopwatch()..start();
                answer = await call(h.manager);
                took = watch.elapsed;
              }

              h =
                  Harness(
                      Scenario(
                        accessTokenExpired: true,
                        storedKeys: true,
                        hooks: OidcUserManagerHooks(
                          token: OidcHook(
                            modifyRequest: (request) async {
                              if (h.scenario.refresh != Refresh.ok) {
                                return request;
                              }
                              final sent = request.request.refreshToken;
                              if (sent == 'rt' && answer == 'none') {
                                answer = null;
                                final refreshed = h.manager.refreshToken(
                                  overrideRefreshToken: 'mine',
                                );
                                if (!outlives) {
                                  await refreshed;
                                  // The work goes on when the timer below fires.
                                  await Future<void>.delayed(
                                    const Duration(seconds: 4),
                                  );
                                }
                              } else if (sent == 'mine' && !outlives) {
                                answer = 'not yet';
                                Timer(const Duration(seconds: 3), make);
                              }
                              return request;
                            },
                            modifyResponse: (response) async {
                              if (outlives &&
                                  response.refreshToken == 'mine-2') {
                                answer = 'not yet';
                                await make();
                              }
                              return response;
                            },
                          ),
                        ),
                      ),
                    )
                    ..onRequest = (request) async {
                      if (request.url.path != '/token') return;
                      final mine =
                          request.bodyFields['refresh_token'] == 'mine';
                      await Future<void>.delayed(
                        Duration(seconds: outlives && mine ? 4 : 1),
                      );
                      h.nextRefreshToken = mine ? 'mine-2' : 'rt-2';
                    };
              await start(h);
              await h.settle();

              expect(answer, isNull);
              expect(took, Duration.zero);
              // When the inner one saved a session first, that one is used.
              final sent = ['mine', if (outlives) 'rt'];
              expect(h.sentRefreshTokens, unorderedEquals(sent));
              expect(h.signedIn, isTrue);

              // Both are over, so the next one is a refresh like any other.
              expect(
                await h.manager.getAccessToken(forceRefresh: true),
                'at-2',
              );
              expect(h.sentRefreshTokens, hasLength(sent.length + 1));
              await h.manager.dispose();
            });
          },
        );
      }
    }
  }
}

extension on ({Object? value, Object? error, Duration took}) {
  /// Matches an [_Answer] whose fields match these.
  Matcher get matches => isA<_Answer>()
      .having((answer) => answer.value, 'value', value)
      .having((answer) => answer.error, 'error', error)
      .having((answer) => answer.took, 'took', took);
}

void main() {
  group('a sign-out is final:', _signOuts);
  group('a call for a token answers at once:', _tokenCalls);
  group('a refresh with nobody signed in:', _withNobodySignedIn);
  group('work that outlives a refresh:', _laterWork);
  group('a refresh inside other work:', _nested);
}
