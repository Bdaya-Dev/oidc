// While a refresh runs, everybody who needs one for the same token gets its
// result. Many providers accept a refresh token only once, and may end the
// session when it is sent again.

import 'dart:async';

import 'package:clock/clock.dart';
import 'package:logging/logging.dart';
import 'package:oidc_core/oidc_core.dart';
import 'package:test/test.dart';

import 'harness.dart';
import 'tabs.dart';

const _refreshToken = 'refreshToken()';
const _getAccessToken = 'getAccessToken()';
const _signInSilent = 'signInSilent()';

/// The calls that ask for a refresh. Each gives the access token its caller ends
/// up with.
final Map<String, Future<String?> Function(TestManager manager)> _calls = {
  _refreshToken: (m) async => (await m.refreshToken())?.token.accessToken,
  _getAccessToken: (m) => m.getAccessToken(forceRefresh: true),
  _signInSilent: (m) async => (await m.signInSilent())?.token.accessToken,
};

const _second = Duration(seconds: 1);

/// Starts a manager that is signed in, and holds the answers to its refreshes.
Future<void> _run(
  Future<void> Function(Harness h) check, {
  bool offlineAuth = false,
  bool locks = false,
  bool web = false,
  bool refreshOnlyAtExpiry = true,
  bool storesIdToken = true,
  Refresh refresh = Refresh.ok,
  Duration? httpTimeout = const Duration(seconds: 5),
  OidcMemoryStore? store,
}) => inFakeTime(seconds: 12000, () async {
  late final String appIdToken;
  final h = Harness(
    Scenario(
      storedKeys: true,
      offlineAuth: offlineAuth,
      refresh: refresh,
      refreshOnlyAtExpiry: refreshOnlyAtExpiry,
      httpTimeout: httpTimeout,
      storesIdToken: storesIdToken,
      getIdToken: storesIdToken ? null : (_) async => appIdToken,
    ),
    store: store,
  )..rotating = true;
  if (!storesIdToken) appIdToken = h.idToken(signingKey);
  await h.prepare(OidcInitMode.blockingValidate);
  h.manager.web = web;
  if (locks) h.manager.locks = FakeLocks();
  await h.manager.init();
  await h.settle();
  h
    ..users.clear()
    ..events.clear()
    ..refreshGate = Completer<void>();
  await check(h);
  await h.manager.dispose();
});

/// Lets the provider answer, now and from now on.
void _answer(Harness h) {
  h.refreshGate!.complete();
  h.refreshGate = null;
}

/// Lets the provider answer what it was sent, and hold the next answer.
Future<void> _answerOne(Harness h) async {
  h.refreshGate!.complete();
  h.refreshGate = Completer<void>();
  await wait(_second);
}

Future<String?> _withFields(TestManager m) async =>
    (await m.refreshToken(extraBodyFields: {'tenant': 'a'}))?.token.accessToken;

Future<String?> Function(TestManager) _withToken(String refreshToken) =>
    (m) async => (await m.refreshToken(
      overrideRefreshToken: refreshToken,
    ))?.token.accessToken;

/// What a call came to: its access token, or what it threw.
Future<Object?> _resultOf(Future<String?> call) =>
    call.then<Object?>((token) => token, onError: (Object e) => e);

List<OidcTokenRefreshFailedEvent> _failures(Harness h) =>
    h.events.whereType<OidcTokenRefreshFailedEvent>().toList();

/// The refresh token of each refresh, and what the app added to the request.
List<String> _recordRefreshes(Harness h) {
  final refreshes = <String>[];
  h.onRequest = (request) async {
    if (request.url.path != '/token') return;
    final sent = request.bodyFields['refresh_token'];
    final added = [
      ?request.bodyFields['tenant'],
      ...request.url.queryParameters.values,
    ];
    refreshes.add([sent, ...added].join(' '));
  };
  return refreshes;
}

/// Another tab is refreshing until the result is completed. Its refresh token
/// is refused here from now on.
Future<Completer<void>> _refreshInAnotherTab(Harness h) async {
  // Only for the name of the lock.
  final first = _resultOf(_calls[_refreshToken]!(h.manager));
  await wait(_second);
  _answer(h);
  expect(await first, isA<OidcException>());

  final other = Completer<void>();
  final locks = h.manager.locks!;
  unawaited(
    locks.run<void>(
      locks.refreshName,
      (_) => other.future,
      takeOverAfter: const Duration(seconds: 30),
    ),
  );
  await wait(_second * 2);
  h
    ..sentRefreshTokens.clear()
    ..scenario.refresh = Refresh.invalidGrant
    ..refreshGate = Completer<void>();
  return other;
}

/// Another user, for [TestManager.publish].
Future<OidcUser> _somebodyElse(Harness h) => OidcUser.fromIdToken(
  token: OidcToken(
    creationTime: clock.now(),
    accessToken: 'at-9',
    refreshToken: 'rt-9',
    idToken: h.idToken(signingKey, claims: {'sub': 'user-9'}),
    expiresIn: const Duration(hours: 1),
  ),
);

/// The `invalid_grant` that a call threw, also as the cause of what
/// getAccessToken() throws.
final Matcher _isRefusal = isA<OidcException>().having(
  (e) => e.errorResponse?.error,
  'error',
  'invalid_grant',
);

void main() {
  for (final locks in [false, true]) {
    group('two calls at the same time, locks $locks:', () {
      for (final first in _calls.keys) {
        for (final second in _calls.keys) {
          for (final gap in [Duration.zero, _second]) {
            test('$first and then $second after ${gap.inSeconds} seconds get '
                'the result of one refresh', () async {
              await _run(locks: locks, (h) async {
                final results = [_resultOf(_calls[first]!(h.manager))];
                if (gap > Duration.zero) await wait(gap);
                results.add(_resultOf(_calls[second]!(h.manager)));
                await wait(_second);
                expect(h.sentRefreshTokens, ['rt']);
                _answer(h);

                expect(await Future.wait(results), ['at-2', 'at-2']);
                await wait(_second);
                expect(h.sentRefreshTokens, ['rt']);
                expect(
                  [for (final user in h.users) user?.token.accessToken],
                  ['at-2'],
                );
                expect(await h.storedRefreshToken(), 'rt-2');
                expect(h.events, isEmpty);

                // The new token is refreshed as usual.
                await wait(const Duration(hours: 1, seconds: 5));
                expect(h.sentRefreshTokens, ['rt', 'rt-2']);
              });
            });
          }
        }
      }
    });
  }

  group('a refresh that refreshToken() started and an automatic one joined:', () {
    /// Calls refreshToken() 2 seconds before the access token expires, and lets
    /// the provider answer 2 seconds after that. Without [joined] both happens
    /// before the token expires.
    Future<void> run(
      Future<void> Function(Harness h, Future<Object?> call) check, {
      required Refresh refresh,
      bool offlineAuth = true,
      bool joined = true,
    }) => _run(offlineAuth: offlineAuth, refresh: refresh, (h) async {
      // The access token is 30 seconds old.
      await wait(Duration(minutes: 59, seconds: joined ? 28 : 20));
      final call = _resultOf(_calls[_refreshToken]!(h.manager));
      await wait(joined ? const Duration(seconds: 4) : _second);
      expect(
        h.events.whereType<OidcTokenExpiredEvent>(),
        hasLength(joined ? 1 : 0),
      );
      expect(h.sentRefreshTokens, ['rt']);
      _answer(h);
      await wait(_second);
      await check(h, call);
    });

    test('its failure schedules the retry of offline mode', () async {
      await run(refresh: Refresh.status503, (h, call) async {
        expect(await call, 'at');
        expect(_failures(h).single.willRetry, isTrue);
        expect(_failures(h).single.source, OidcTokenRefreshSource.manual);
        expect(h.manager.isInOfflineMode, isTrue);
        // The last attempt is only seconds ago.
        expect(await h.manager.getAccessToken(), 'at');
        expect(h.sentRefreshTokens, ['rt']);

        h.scenario.refresh = Refresh.ok;
        await wait(const Duration(minutes: 1));
        expect(h.sentRefreshTokens, ['rt', 'rt']);
        expect(h.manager.currentUser?.token.accessToken, 'at-2');
        expect(h.manager.isInOfflineMode, isFalse);
      });
    });

    test('without the automatic one it schedules none, and the automatic one '
        'comes at the expiry', () async {
      await run(refresh: Refresh.status503, joined: false, (h, call) async {
        expect(await call, 'at');
        expect(_failures(h).single.willRetry, isFalse);

        h.scenario.refresh = Refresh.ok;
        await wait(const Duration(seconds: 20));
        expect(h.sentRefreshTokens, ['rt', 'rt']);
        expect(h.manager.currentUser?.token.accessToken, 'at-2');
      });
    });

    test('without offline auth its failure is thrown, and the user '
        'stays', () async {
      await run(refresh: Refresh.status503, offlineAuth: false, (
        h,
        call,
      ) async {
        expect(await call, isA<OidcException>());
        expect(_failures(h).single.willRetry, isFalse);
        expect(h.signedIn, isTrue);
        await wait(const Duration(minutes: 30));
        expect(h.sentRefreshTokens, ['rt']);
      });
    });

    test('invalid_grant signs the user out once', () async {
      await run(refresh: Refresh.invalidGrant, (h, call) async {
        expect(
          await call,
          isA<OidcException>().having(
            (e) => e.errorResponse?.error,
            'error',
            'invalid_grant',
          ),
        );
        expect(h.users, [isNull]);
        expect(_failures(h), hasLength(1));
        expect(h.sentRefreshTokens, ['rt']);
      });
    });
  });

  group('a failure is for everybody:', () {
    for (final (first, second) in [
      (_refreshToken, _refreshToken),
      (_refreshToken, _getAccessToken),
      (_getAccessToken, _refreshToken),
    ]) {
      Future<void> run(
        Refresh refresh,
        void Function(Harness h, Map<String, Object?> results) check, {
        bool rejected = false,
      }) => _run(refresh: refresh, (h) async {
        if (rejected) h.scenario.refreshClaims['aud'] = 'another client';
        final results = {
          '1 $first': _resultOf(_calls[first]!(h.manager)),
          '2 $second': _resultOf(_calls[second]!(h.manager)),
        };
        await wait(_second);
        _answer(h);
        await wait(_second);
        expect(h.sentRefreshTokens, ['rt']);
        check(h, {
          for (final MapEntry(:key, :value) in results.entries)
            key: await value,
        });
      });

      for (final (refresh, kind) in [
        (Refresh.status503, OidcTokenRefreshFailureKind.transient),
        (Refresh.invalidClient, OidcTokenRefreshFailureKind.terminal),
      ]) {
        test('$first and $second, ${refresh.name}', () async {
          await run(refresh, (h, results) {
            for (final MapEntry(:key, :value) in results.entries) {
              final isTerminal = kind == OidcTokenRefreshFailureKind.terminal;
              expect(
                value,
                isTerminal && key.endsWith(_getAccessToken)
                    ? isA<OidcInteractionRequiredException>()
                    : isA<OidcException>(),
                reason: key,
              );
            }
            expect(_failures(h).single.kind, kind);
            expect(h.signedIn, isTrue);
          });
        });
      }

      test('$first and $second, a rejected answer', () async {
        await run(rejected: true, Refresh.ok, (h, results) {
          for (final MapEntry(:key, :value) in results.entries) {
            expect(
              value,
              // As without anybody else.
              key.endsWith(_refreshToken)
                  ? isNull
                  : isA<OidcException>().having(
                      (e) => e.kind,
                      'kind',
                      OidcTokenRefreshFailureKind.transient,
                    ),
              reason: key,
            );
          }
          expect(_failures(h), hasLength(first == second ? 0 : 1));
          expect(h.manager.currentUser?.token.accessToken, 'at');
          expect(h.manager.currentUser?.token.refreshToken, 'rt-2');
        });
      });
    }

    for (final call in [_refreshToken, _getAccessToken]) {
      test(
        '$call when the app hears of the failure is a new refresh',
        () async {
          await _run(refresh: Refresh.status503, (h) async {
            Future<Object?>? again;
            h.manager.events().listen((event) {
              if (event is OidcTokenRefreshFailedEvent) {
                h.scenario.refresh = Refresh.ok;
                again ??= _resultOf(_calls[call]!(h.manager));
              }
            });
            final first = _resultOf(_calls[call]!(h.manager));
            await wait(_second);
            _answer(h);
            expect(await first, isA<OidcException>());
            await wait(_second);
            expect(await again, 'at-2');
            expect(h.sentRefreshTokens, ['rt', 'rt']);
          });
        },
      );

      // A log listener is called at once, while the failure is dealt with.
      test('$call when the app reads of the failure in the log is a new '
          'refresh', () async {
        await _run(offlineAuth: true, refresh: Refresh.status503, (h) async {
          Future<Object?>? again;
          final log = Logger.root.onRecord.listen((record) {
            if (record.message.contains('offline mode')) {
              h.scenario.refresh = Refresh.ok;
              again ??= _resultOf(_calls[call]!(h.manager));
            }
          });
          final first = _resultOf(_calls[call]!(h.manager));
          await wait(_second);
          _answer(h);
          expect(await first, 'at');
          await wait(_second);
          await log.cancel();
          expect(await again, 'at-2');
          expect(h.sentRefreshTokens, ['rt', 'rt']);
        });
      });
    }
  });

  group('a refresh that has signed in the new user but has not ended:', () {
    for (final (first, second) in [
      (_refreshToken, _refreshToken),
      (_refreshToken, _getAccessToken),
      (_getAccessToken, _refreshToken),
      (_getAccessToken, _getAccessToken),
    ]) {
      test('$first and $second refresh the new token, once', () async {
        await _run((h) async {
          h.manager.afterValidateAndSave = () {
            h.manager.afterValidateAndSave = null;
            return wait(const Duration(seconds: 5));
          };
          final call = _resultOf(_calls[first]!(h.manager));
          await wait(_second);
          _answer(h);
          await wait(_second);
          expect(h.manager.currentUser?.token.accessToken, 'at-2');
          h.refreshAnswer = const {'access_token': 'at-3'};
          final others = [
            _resultOf(_calls[first]!(h.manager)),
            _resultOf(_calls[second]!(h.manager)),
          ];
          // It is fresh, so nobody waits for it.
          expect(await h.manager.getAccessToken(), 'at-2');
          expect(await call, 'at-2');
          expect(await Future.wait(others), ['at-3', 'at-3']);
          expect(h.sentRefreshTokens, ['rt', 'rt-2']);
        });
      });

      test('$first and $second use what another refresh brought '
          'meanwhile', () async {
        await _run((h) async {
          h.manager.afterValidateAndSave = () {
            h.manager.afterValidateAndSave = null;
            return wait(const Duration(seconds: 5));
          };
          final call = _calls[first]!(h.manager);
          await wait(_second);
          _answer(h);
          await wait(_second);
          final other = _calls[second]!(h.manager);
          await wait(_second);
          h.refreshAnswer = const {'access_token': 'at-3'};
          await h.manager.refreshToken(extraBodyFields: {'tenant': 'a'});
          expect(h.manager.currentUser?.token.accessToken, 'at-3');
          await call;
          expect(await other, 'at-3');
          expect(h.sentRefreshTokens, ['rt', 'rt-2']);
        });
      });

      test(
        '$first and $second do nothing after a sign-out meanwhile',
        () async {
          await _run((h) async {
            h.manager.afterValidateAndSave = () {
              h.manager.afterValidateAndSave = null;
              return wait(const Duration(seconds: 5));
            };
            final call = _calls[first]!(h.manager);
            await wait(_second);
            _answer(h);
            await wait(_second);
            final other = _calls[second]!(h.manager);
            await wait(_second);
            await h.manager.forgetUser();
            await call;
            expect(await other, isNull);
            expect(h.sentRefreshTokens, ['rt']);
          });
        },
      );
    }
  });

  for (final locks in [false, true]) {
    group('a call that sends its own request, locks $locks:', () {
      for (final first in [..._calls.keys, 'fields']) {
        test('fields go to the provider after $first, with the new refresh '
            'token', () async {
          await _run(locks: locks, (h) async {
            final tenants = <String?>[];
            h.onRequest = (request) async {
              if (request.url.path == '/token') {
                tenants.add(request.bodyFields['tenant']);
              }
            };
            final running = _resultOf(
              (_calls[first] ?? _withFields)(h.manager),
            );
            final call = _resultOf(_withFields(h.manager));
            await wait(_second);
            expect(h.sentRefreshTokens, ['rt']);

            await _answerOne(h);
            expect(await running, 'at-2');
            expect(h.sentRefreshTokens, ['rt', 'rt-2']);
            expect(tenants, [if (first == 'fields') 'a' else null, 'a']);
            h.refreshAnswer = const {'access_token': 'at-3'};
            _answer(h);
            expect(await call, 'at-3');
            expect(h.manager.currentUser?.token.accessToken, 'at-3');
            expect(await h.storedRefreshToken(), 'rt-3');
          });
        });
      }

      for (final second in _calls.keys) {
        test('$second gets the result of a call with fields', () async {
          await _run(locks: locks, (h) async {
            final running = _resultOf(_withFields(h.manager));
            await wait(_second);
            final call = _resultOf(_calls[second]!(h.manager));
            await wait(_second);
            _answer(h);
            expect(await Future.wait([running, call]), ['at-2', 'at-2']);
            expect(h.sentRefreshTokens, ['rt']);
          });
        });
      }

      for (final (what, refresh) in [
        ('a new ID token', Refresh.ok),
        ('no ID token', Refresh.noIdToken),
        ('an ID token that is rejected', Refresh.forgedSigner),
        ('an outage', Refresh.status503),
      ]) {
        test(
          'a call with fields goes on with the user of the refresh before it, '
          'answered with $what',
          () async {
            await _run(locks: locks, offlineAuth: true, (h) async {
              final running = h.manager.refreshToken();
              final call = h.manager.refreshToken(
                extraBodyFields: {'tenant': 'a'},
              );
              final result = call.then<Object?>(
                (user) => user,
                onError: (Object e) => e,
              );
              await wait(_second);
              await _answerOne(h);
              final before = (await running)!;
              final idToken = before.idToken;
              expect(h.sentRefreshTokens, ['rt', 'rt-2']);
              h
                ..events.clear()
                ..scenario.refresh = refresh;
              _answer(h);

              final answer = await result;
              await wait(_second);
              final current = h.manager.currentUser!;
              switch (refresh) {
                case Refresh.ok || Refresh.noIdToken:
                  expect(answer, same(current));
                  expect(current, isNot(same(before)));
                  expect(
                    current.idToken,
                    refresh == Refresh.ok ? isNot(idToken) : idToken,
                  );
                  expect(current.token.refreshToken, 'rt-3');
                case Refresh.status503:
                  expect(answer, same(before));
                  expect(current, same(before));
                  expect(current.token.refreshToken, 'rt-2');
                  expect(
                    h.events
                        .whereType<OidcOfflineModeEnteredEvent>()
                        .single
                        .currentToken,
                    same(before.token),
                  );
                case _:
                  expect(answer, isA<Exception>());
                  expect(current, same(before));
                  expect(current.token.refreshToken, 'rt-3');
              }
              expect(
                await h.storedRefreshToken(),
                current.token.refreshToken,
              );
            });
          },
        );
      }

      for (final first in [..._calls.keys, 'fields']) {
        test('an overrideRefreshToken that $first sends goes to the provider '
            'after it, as it was given', () async {
          await _run(locks: locks, (h) async {
            h.rotating = false;
            final running = _resultOf(
              (_calls[first] ?? _withFields)(h.manager),
            );
            final call = _resultOf(_withToken('rt')(h.manager));
            await wait(_second);
            expect(h.sentRefreshTokens, ['rt']);
            await _answerOne(h);
            expect(await running, 'at-2');
            expect(h.sentRefreshTokens, ['rt', 'rt']);
            h.refreshAnswer = const {'access_token': 'at-3'};
            _answer(h);
            expect(await call, 'at-3');
          });
        });

        for (final isFirst in [true, false]) {
          test('another overrideRefreshToken does not wait for $first, or the '
              'other way round, first: $isFirst', () async {
            await _run(locks: locks, (h) async {
              final calls = [
                if (isFirst) _withToken('own'),
                _calls[first] ?? _withFields,
                if (!isFirst) _withToken('own'),
              ];
              final results = [
                for (final call in calls) _resultOf(call(h.manager)),
              ];
              await wait(_second);
              expect(h.sentRefreshTokens, unorderedEquals(['rt', 'own']));
              _answer(h);
              expect(await Future.wait(results), ['at-2', 'at-2']);
            });
          });
        }
      }

      test('the same overrideRefreshToken twice is sent one after the '
          'other', () async {
        await _run(locks: locks, (h) async {
          h.rotating = false;
          final results = [
            for (var i = 0; i < 2; i++) _resultOf(_withToken('own')(h.manager)),
          ];
          await wait(_second);
          expect(h.sentRefreshTokens, ['own']);
          await _answerOne(h);
          expect(h.sentRefreshTokens, ['own', 'own']);
          _answer(h);
          expect(await Future.wait(results), ['at-2', 'at-2']);
        });
      });

      for (final (name, call) in [
        ('a call with fields', _withFields),
        ('a call with the refresh token that is being sent', _withToken('rt')),
      ]) {
        for (final refresh in [Refresh.status503, Refresh.invalidClient]) {
          test('$name goes ahead when the running refresh has failed, '
              '${refresh.name}', () async {
            await _run(locks: locks, refresh: refresh, (h) async {
              final running = _resultOf(
                h.manager.getAccessToken(forceRefresh: true),
              );
              final waiting = _resultOf(call(h.manager));
              await wait(_second);
              expect(h.sentRefreshTokens, ['rt']);
              await _answerOne(h);
              expect(await running, isA<OidcException>());
              expect(h.sentRefreshTokens, ['rt', 'rt']);
              h.scenario.refresh = Refresh.ok;
              _answer(h);
              expect(await waiting, 'at-2');
            });
          });
        }

        test('$name waits 30 seconds for a refresh that is never '
            'answered', () async {
          await _run(locks: locks, httpTimeout: null, (h) async {
            h.rotating = false;
            final running = _resultOf(_calls[_refreshToken]!(h.manager));
            final waiting = _resultOf(call(h.manager));
            await wait(const Duration(seconds: 28));
            expect(h.sentRefreshTokens, ['rt']);
            await wait(const Duration(seconds: 4));
            expect(h.sentRefreshTokens, ['rt', 'rt']);
            _answer(h);
            expect(await Future.wait([running, waiting]), ['at-2', 'at-2']);
          });
        });

        test('$name ends without a request at a sign-out', () async {
          await _run(locks: locks, httpTimeout: null, (h) async {
            final running = _resultOf(_calls[_refreshToken]!(h.manager));
            final waiting = _resultOf(call(h.manager));
            await wait(_second);
            // The sign-out takes longer than the call.
            h.manager.inOverride = () => wait(const Duration(seconds: 5));
            final signOut = h.manager.forgetUser();
            // Before the running one is answered.
            expect(await waiting.timeout(const Duration(seconds: 3)), isNull);
            await signOut;
            _answer(h);
            await running;
            await wait(const Duration(minutes: 1));
            expect(h.sentRefreshTokens, ['rt']);
          });
        });

        test('$name ends without a request at dispose()', () async {
          await _run(locks: locks, httpTimeout: null, (h) async {
            final running = _resultOf(_calls[_refreshToken]!(h.manager));
            final waiting = _resultOf(call(h.manager));
            await wait(_second);
            await h.manager.dispose();
            _answer(h);
            final results = await Future.wait([
              running,
              waiting,
            ]).timeout(_second * 3);
            expect(results, [isNull, isNull]);
            expect(h.sentRefreshTokens, ['rt']);
          });
        });
      }

      for (final (name, call) in [
        ..._calls.entries.map((call) => (call.key, call.value)),
        ('a call with fields', _withFields),
      ]) {
        for (final (first, run) in [
          (_getAccessToken, _calls[_getAccessToken]!),
          ('a call with fields', _withFields),
        ]) {
          test('$name returns null when $first before it finds the session of '
              'somebody else', () async {
            await _run(locks: locks, web: true, (h) async {
              await h.saveInAnotherTab(
                subject: 'user-9',
                accessTokenExpired: true,
              );
              h.scenario.refreshClaims['sub'] = 'user-9';
              final sent = _recordRefreshes(h);
              final running = _resultOf(run(h.manager));
              await wait(_second);
              // The session that is stored now has to be refreshed first.
              expect(sent, ['rt-tab']);
              expect(h.manager.currentUser?.uid, 'user-1');
              final waiting = _resultOf(call(h.manager));
              await wait(_second);
              _answer(h);
              expect(await Future.wait([running, waiting]), [isNull, isNull]);
              await wait(_second);
              expect(h.manager.currentUser?.uid, 'user-9');
              expect(sent, ['rt-tab']);
            });
          });
        }
      }

      for (final (name, call) in [
        ('a call with fields', _withFields),
        ('a call with the refresh token that is being sent', _withToken('rt')),
      ]) {
        test('$name returns null when somebody else is signed in by the time '
            'it goes on', () async {
          await _run(locks: locks, refresh: Refresh.status503, (h) async {
            final running = _resultOf(_calls[_refreshToken]!(h.manager));
            final waiting = _resultOf(call(h.manager));
            await wait(_second);
            h.manager.publish(await _somebodyElse(h));
            _answer(h);
            expect(await running, isA<OidcException>());
            expect(await waiting, isNull);
            expect(h.sentRefreshTokens, ['rt']);
            expect(h.manager.currentUser?.token.refreshToken, 'rt-9');
          });
        });
      }

      for (final (name, call, sent) in [
        (
          'fields',
          _withFields,
          ['rt', 'rt-2 a'],
        ),
        (
          'another token endpoint of the provider',
          (TestManager m) async => (await m.refreshToken(
            discoveryDocumentOverride: OidcProviderMetadata.fromJson({
              ...m.discoveryDocument.src,
              'token_endpoint': '${m.discoveryDocument.tokenEndpoint}?via=app',
            }),
          ))?.token.accessToken,
          ['rt', 'rt-2 app'],
        ),
      ]) {
        for (final storesIdToken in [true, false]) {
          for (final (first, run) in [
            (_refreshToken, _calls[_refreshToken]!),
            ('the same refresh token given by the app', _withToken('rt')),
          ]) {
            test('a call with $name is sent after $first, with ID tokens: '
                '$storesIdToken', () async {
              await _run(locks: locks, storesIdToken: storesIdToken, (h) async {
                if (!storesIdToken) h.scenario.refreshOmits = {'id_token'};
                final refreshes = _recordRefreshes(h);
                final running = _resultOf(run(h.manager));
                await wait(_second);
                final waiting = _resultOf(call(h.manager));
                await wait(_second);
                expect(refreshes, ['rt']);
                await _answerOne(h);
                expect(await running, 'at-2');
                expect(refreshes, sent);
                h.refreshAnswer = const {'access_token': 'at-3'};
                _answer(h);
                expect(await waiting, 'at-3');
                expect(h.manager.currentUser?.token.accessToken, 'at-3');
                expect(await h.storedRefreshToken(), 'rt-3');
              });
            });
          }
        }
      }

      for (final isSamePerson in [true, false]) {
        test('a call with fields does not wait for the refresh of the session '
            'before, same person: $isSamePerson', () async {
          await _run(locks: locks, httpTimeout: null, (h) async {
            final old = [
              _resultOf(_calls[_refreshToken]!(h.manager)),
              _resultOf(_withFields(h.manager)),
            ];
            await wait(_second);
            if (!isSamePerson) await h.manager.forgetUser();
            final uid = isSamePerson ? 'user-1' : 'user-2';
            h.signInSubject = uid;
            await h.signInAsOther();
            h.scenario.refreshClaims['sub'] = uid;
            final call = _resultOf(_withFields(h.manager));
            await wait(_second);
            expect(h.sentRefreshTokens, ['rt', 'rt-pw']);
            _answer(h);
            final results = await Future.wait(old);
            if (!isSamePerson) expect(results, [isNull, isNull]);
            expect(await call, 'at-2');
            expect(h.manager.currentUser?.uid, uid);
            expect(h.manager.currentUser?.token.accessToken, 'at-2');
          });
        });
      }

      test('a call with fields waits for the end of a refresh that has signed '
          'in the new user', () async {
        await _run(locks: locks, (h) async {
          h.manager.afterValidateAndSave = () {
            h.manager.afterValidateAndSave = null;
            return wait(const Duration(seconds: 5));
          };
          final running = _resultOf(_calls[_refreshToken]!(h.manager));
          await wait(_second);
          _answer(h);
          await wait(_second);
          expect(h.manager.currentUser?.token.accessToken, 'at-2');
          h.refreshAnswer = const {'access_token': 'at-3'};
          final call = _resultOf(_withFields(h.manager));
          await wait(_second * 2);
          expect(h.sentRefreshTokens, ['rt']);
          expect(await running, 'at-2');
          expect(await call, 'at-3');
          expect(h.sentRefreshTokens, ['rt', 'rt-2']);
        });
      });
    });
  }

  for (final locks in [false, true]) {
    group('a refused refresh token is not sent again, locks $locks:', () {
      for (final first in [_getAccessToken, _refreshToken]) {
        for (final waiting in [1, 2, 3, 6]) {
          for (final slowStore in [false, true]) {
            test(
              '$waiting waiting for $first, slow store: $slowStore',
              () async {
                await _run(
                  locks: locks,
                  refresh: Refresh.invalidGrant,
                  store: slowStore ? SlowStore() : null,
                  (h) async {
                    final calls = [
                      _resultOf(_calls[first]!(h.manager)),
                      for (var i = 0; i < waiting; i++)
                        _resultOf(_withFields(h.manager)),
                    ];
                    await wait(_second);
                    _answer(h);
                    final results = await Future.wait(calls);
                    await wait(const Duration(minutes: 1));
                    expect(results, everyElement(_isRefusal));
                    expect(h.sentRefreshTokens, ['rt']);
                    expect(_failures(h), hasLength(1));
                    expect(h.users, [isNull]);
                  },
                );
              },
            );
          }
        }
      }

      for (final (name, call) in [
        (_getAccessToken, _calls[_getAccessToken]!),
        (_refreshToken, _calls[_refreshToken]!),
        ('a call with fields', _withFields),
      ]) {
        test('$name after the same token was given by the app', () async {
          await _run(locks: locks, refresh: Refresh.invalidGrant, (h) async {
            final calls = [
              _resultOf(_withToken('rt')(h.manager)),
              _resultOf(call(h.manager)),
            ];
            await wait(_second);
            _answer(h);
            // No other tab can have a newer session to wait for.
            expect(
              await Future.wait(calls).timeout(_second * 3),
              everyElement(_isRefusal),
            );
            expect(h.sentRefreshTokens, ['rt']);
            expect(_failures(h), hasLength(1));
            expect(h.signedIn, isFalse);
          });
        });
      }

      test('also when a waiting call got it from the refresh before', () async {
        await _run(locks: locks, (h) async {
          final calls = [
            for (var i = 0; i < 4; i++) _resultOf(_withFields(h.manager)),
          ];
          await wait(_second);
          await _answerOne(h);
          expect(h.sentRefreshTokens, ['rt', 'rt-2']);
          h.scenario.refresh = Refresh.invalidGrant;
          _answer(h);
          expect(await Future.wait(calls), [
            'at-2',
            _isRefusal,
            _isRefusal,
            _isRefusal,
          ]);
          expect(h.sentRefreshTokens, ['rt', 'rt-2']);
          expect(_failures(h), hasLength(1));
          expect(h.signedIn, isFalse);
        });
      });

      test('but the app can give it, and it is sent as given', () async {
        await _run(locks: locks, refresh: Refresh.invalidGrant, (h) async {
          final calls = [
            _resultOf(_calls[_getAccessToken]!(h.manager)),
            _resultOf(_withToken('rt')(h.manager)),
          ];
          await wait(_second);
          _answer(h);
          expect(await Future.wait(calls), everyElement(_isRefusal));
          expect(h.sentRefreshTokens, ['rt', 'rt']);
          expect(h.signedIn, isFalse);
        });
      });
    });
  }

  group('while it is decided what a refusal means for the user:', () {
    /// Another tab may have used the refresh token, so this looks for its
    /// session for 10 seconds. Calls begin before the refusal, 1, 2 and 3
    /// seconds after it, and as soon as [anotherTab] has saved its session.
    Future<void> run(
      Future<void> Function(
        Harness h,
        List<String> sent,
        Map<String, List<Object?>> results,
      )
      check, {
      required bool fieldsFirst,
      Future<void> Function(Harness h)? anotherTab,
    }) =>
        _run(web: true, locks: true, refresh: Refresh.invalidGrant, (h) async {
          h.manager.locks!.exist = false;
          final sent = _recordRefreshes(h);
          final calls = <String, List<Future<Object?>>>{};
          void callAll() {
            for (final MapEntry(key: name, value: call) in {
              if (fieldsFirst) 'fields': _withFields,
              ..._calls,
              if (!fieldsFirst) 'fields': _withFields,
            }.entries) {
              (calls[name] ??= []).add(_resultOf(call(h.manager)));
            }
          }

          callAll();
          await wait(_second);
          _answer(h);
          for (var i = 0; i < 3; i++) {
            await wait(_second);
            callAll();
          }
          await wait(_second);
          expect(sent, hasLength(1));
          expect(h.signedIn, isTrue);
          if (anotherTab != null) {
            await anotherTab(h);
            callAll();
          }
          final results = {
            for (final MapEntry(:key, :value) in calls.entries)
              key: await Future.wait(value),
          };
          await wait(_second);
          await check(h, sent, results);
        });

    for (final fieldsFirst in [false, true]) {
      final order = fieldsFirst ? 'calls with fields first' : 'others first';
      test('without another session every call fails, with one event, '
          '$order', () async {
        await run(fieldsFirst: fieldsFirst, (h, sent, results) async {
          expect(results.values, everyElement(everyElement(_isRefusal)));
          await wait(const Duration(minutes: 1));
          expect(sent, fieldsFirst ? ['rt a'] : ['rt']);
          expect(_failures(h), hasLength(1));
          expect(h.users, [isNull]);
        });
      });

      test('a newer session of the same person is used, and refreshed only for '
          'calls with fields, $order', () async {
        await run(
          fieldsFirst: fieldsFirst,
          anotherTab: (h) {
            h
              ..scenario.refresh = Refresh.ok
              ..refreshAnswer = const {'access_token': 'at-new'};
            return h.saveInAnotherTab();
          },
          (h, sent, results) async {
            for (final name in _calls.keys) {
              expect(results[name], everyElement(anyOf('at-tab', 'at-new')));
            }
            // The call that was refused itself doesn't send another request. Each
            // of the others sends the refresh token that the last one got.
            final sending = fieldsFirst ? 4 : 5;
            expect(results['fields'], [
              if (fieldsFirst) 'at-tab',
              for (var i = 0; i < sending; i++) 'at-new',
            ]);
            expect(sent.skip(1), [
              'rt-tab a',
              for (var i = 1; i < sending; i++) 'rt-${i + 2} a',
            ]);
            expect(_failures(h), hasLength(1));
            expect(h.users.map((user) => user?.token.accessToken), [
              'at-tab',
              for (var i = 0; i < sending; i++) 'at-new',
            ]);
          },
        );
      });

      test('calls get null when the newer session is of somebody else, '
          '$order', () async {
        await run(
          fieldsFirst: fieldsFirst,
          anotherTab: (h) => h.saveInAnotherTab(subject: 'user-9'),
          (h, sent, results) async {
            expect(results.values, everyElement(everyElement(isNull)));
            expect(sent, hasLength(1));
            expect(_failures(h), hasLength(1));
            expect(h.users.map((user) => user?.uid), ['user-9']);
          },
        );
      });
    }
  });

  test('a call with fields returns null when nobody is signed in by the time '
      'it goes on', () async {
    await _run(refresh: Refresh.status503, (h) async {
      final running = _resultOf(_calls[_refreshToken]!(h.manager));
      final waiting = _resultOf(_withFields(h.manager));
      await wait(_second);
      h.manager.dropUser();
      _answer(h);
      expect(await running, isA<OidcException>());
      expect(await waiting, isNull);
      expect(h.sentRefreshTokens, ['rt']);
    });
  });

  test('a call made while nobody is signed in returns null when it fails in '
      'offline mode, also when somebody is signed in by then', () async {
    await _run(offlineAuth: true, refresh: Refresh.status503, (h) async {
      await h.manager.forgetUser();
      final call = _resultOf(_withToken('own')(h.manager));
      await wait(_second);
      await h.saveInAnotherTab(subject: 'user-9');
      expect((await h.manager.restoreSession())?.uid, 'user-9');
      _answer(h);
      expect(await call, isNull);
      expect(h.sentRefreshTokens, ['own']);
      expect(h.manager.currentUser?.uid, 'user-9');
    });
  });

  for (final MapEntry(key: name, value: call) in {
    ..._calls,
    'a call with fields': _withFields,
  }.entries) {
    test('$name that fails in offline mode returns null when somebody else is '
        'signed in by then', () async {
      await _run(offlineAuth: true, refresh: Refresh.status503, (h) async {
        final result = _resultOf(call(h.manager));
        await wait(_second);
        h.manager.publish(await _somebodyElse(h));
        _answer(h);
        expect(await result, isNull);
      });
    });

    test('offline mode ends when the refresh token of the session is refused, '
        'given by the app while $name waits', () async {
      await _run(offlineAuth: true, refresh: Refresh.status503, (h) async {
        final failing = _resultOf(_calls[_getAccessToken]!(h.manager));
        await wait(_second);
        _answer(h);
        expect(await failing, 'at');
        expect(h.manager.isInOfflineMode, isTrue);

        h
          ..events.clear()
          ..scenario.refresh = Refresh.invalidGrant
          ..refreshGate = Completer<void>();
        final calls = [
          _resultOf(_withToken('rt')(h.manager)),
          _resultOf(call(h.manager)),
        ];
        await wait(_second);
        _answer(h);
        expect(await Future.wait(calls), everyElement(_isRefusal));
        await wait(_second);
        expect(h.signedIn, isFalse);
        expect(h.manager.isInOfflineMode, isFalse);
        expect(
          h.events.whereType<OidcOfflineModeExitedEvent>().single.newToken,
          isNull,
        );
      });
    });
  }

  for (final answerAfter in [null, _second]) {
    for (final given in [false, true]) {
      test('after a take-over the session that the other tab saves is still '
          'waited for, with calls that wait, locks after $answerAfter, the app '
          'gives the token too: $given', () async {
        await _run(
          web: true,
          locks: true,
          httpTimeout: null,
          refresh: Refresh.status503,
          (h) async {
            final other = await _refreshInAnotherTab(h);
            final locks = h.manager.locks!..answerAfter = answerAfter;
            final calls = [
              _resultOf(_calls[_getAccessToken]!(h.manager)),
              for (var i = 0; i < 3; i++) _resultOf(_withFields(h.manager)),
            ];
            await wait(const Duration(seconds: 35));
            expect(h.sentRefreshTokens, ['rt']);
            expect(locks.takeOvers, 1);
            // The app's request is answered later, and the decision about the
            // user begins only then.
            final gate = h.refreshGate!;
            h.refreshGate = Completer<void>();
            if (given) {
              calls.add(_resultOf(_withToken('rt')(h.manager)));
              await wait(_second);
            }
            gate.complete();
            await wait(_second * 3);
            _answer(h);
            await wait(_second * 2);
            expect(h.signedIn, isTrue);

            await h.saveInAnotherTab();
            other.complete();
            h.scenario.refresh = Refresh.ok;
            expect(
              (await Future.wait(calls)).take(4),
              ['at-tab', 'at-2', 'at-2', 'at-2'],
            );
            expect(h.users, isNot(contains(isNull)));
          },
        );
      });
    }

    test('so it is when only the app sent the refresh token, before the '
        'take-over, locks after $answerAfter', () async {
      await _run(
        web: true,
        locks: true,
        httpTimeout: null,
        refresh: Refresh.status503,
        (h) async {
          final other = await _refreshInAnotherTab(h);
          final locks = h.manager.locks!..answerAfter = answerAfter;
          final waiting = [
            for (var i = 0; i < 3; i++) _resultOf(_withFields(h.manager)),
          ];
          await wait(_second * 20);
          final given = _resultOf(_withToken('rt')(h.manager));
          await wait(_second);
          _answer(h);
          expect(await given, _isRefusal);
          // Still without an answer after the take-over, and the decision about
          // the user begins only after it.
          h.refreshGate = Completer<void>();
          unawaited(_resultOf(_withToken('rt')(h.manager)));
          await wait(_second * 14);
          expect(locks.takeOvers, 1);
          expect(h.sentRefreshTokens, ['rt', 'rt']);
          _answer(h);
          await wait(_second * 2);
          expect(h.signedIn, isTrue);

          await h.saveInAnotherTab();
          other.complete();
          h.scenario.refresh = Refresh.ok;
          expect(await Future.wait(waiting), everyElement('at-2'));
          expect(h.users, isNot(contains(isNull)));
        },
      );
    });
  }

  test('a refusal by another provider says nothing about the refresh token of '
      'the session', () async {
    await _run(refresh: Refresh.status503, (h) async {
      final running = _resultOf(_calls[_refreshToken]!(h.manager));
      final waiting = _resultOf(_withFields(h.manager));
      await wait(_second);
      final gate = h.refreshGate!;
      h
        ..refreshGate = null
        ..scenario.refresh = Refresh.invalidGrant;
      expect(
        await _resultOf(
          h.manager
              .refreshToken(
                overrideRefreshToken: 'rt',
                discoveryDocumentOverride: OidcProviderMetadata.fromJson({
                  ...h.manager.discoveryDocument.src,
                  'issuer': 'https://other.example.com',
                  'token_endpoint': 'https://other.example.com/token',
                }),
              )
              .then((user) => user?.token.accessToken),
        ),
        _isRefusal,
      );
      h.scenario.refresh = Refresh.status503;
      gate.complete();
      expect(await running, isA<OidcException>());
      h.scenario.refresh = Refresh.ok;
      expect(await waiting, isNot(_isRefusal));
      expect(h.sentRefreshTokens, ['rt', 'rt', 'rt']);
      expect(h.signedIn, isTrue);
    });
  });

  test('a waiting call does not end with the refusal of a refresh token that '
      'is not from the session', () async {
    await _run(refresh: Refresh.status503, (h) async {
      final running = _resultOf(_calls[_refreshToken]!(h.manager));
      final waiting = _resultOf(_withFields(h.manager));
      await wait(_second);
      final gate = h.refreshGate!;
      h
        ..refreshGate = null
        ..scenario.refresh = Refresh.invalidGrant;
      expect(await _resultOf(_withToken('rt-x')(h.manager)), _isRefusal);
      h
        ..scenario.refresh = Refresh.status503
        ..manager.dropUser();
      gate.complete();
      expect(await running, isA<OidcException>());
      expect(await waiting, isNull);
      expect(h.sentRefreshTokens, ['rt', 'rt-x']);
    });
  });

  test('a user who stays because the newer session can not be read is not '
      'decided about again for each waiting call', () async {
    final store = SlowStore();
    await _run(
      web: true,
      locks: true,
      store: store,
      refresh: Refresh.invalidGrant,
      (h) async {
        // Another tab may be about to save in a browser that has no locks.
        h.manager.locks!.exist = false;
        final calls = [
          _resultOf(_calls[_getAccessToken]!(h.manager)),
          for (var i = 0; i < 3; i++) _resultOf(_withFields(h.manager)),
        ];
        await wait(_second);
        _answer(h);
        await wait(_second * 2);
        expect(h.signedIn, isTrue);

        // It is seen once, and can't be read from then on.
        await h.saveInAnotherTab();
        var isSeen = false;
        store.afterRead = () async {
          if (isSeen) throw StateError('The store is broken.');
          isSeen = true;
        };
        expect(await Future.wait(calls), everyElement(_isRefusal));
        await wait(_second * 20);
        expect(h.sentRefreshTokens, ['rt']);
        expect(_failures(h), hasLength(1));
        expect(h.users, isEmpty);

        store.afterRead = null;
        h.scenario.refresh = Refresh.ok;
        expect(await h.manager.getAccessToken(forceRefresh: true), 'at-tab');
        expect(h.sentRefreshTokens, ['rt']);
      },
    );
  });

  test('no retry is announced for a token that another refresh has renewed '
      'meanwhile', () async {
    await _run(
      offlineAuth: true,
      httpTimeout: null,
      refresh: Refresh.status503,
      (h) async {
        final failing = _resultOf(_calls[_getAccessToken]!(h.manager));
        await wait(_second);
        final gate = h.refreshGate!;
        h.refreshGate = Completer<void>();
        final other = _resultOf(_withFields(h.manager));
        await wait(const Duration(seconds: 32));
        expect(h.sentRefreshTokens, ['rt', 'rt']);
        h.scenario.refresh = Refresh.ok;
        _answer(h);
        expect(await other, 'at-2');
        h.scenario.refresh = Refresh.status503;
        gate.complete();
        expect(await failing, 'at-2');
        await wait(_second);
        expect(_failures(h).single.willRetry, isFalse);
      },
    );
  });

  for (final locks in [false, true]) {
    for (final first in [_getAccessToken, _refreshToken]) {
      test('$first that waited and then fails is tried again in offline mode, '
          'locks $locks', () async {
        await _run(locks: locks, offlineAuth: true, (h) async {
          // The new token has expired when the waiting calls go on.
          h
            ..refreshAnswer = const {'expires_in': 1}
            ..manager.afterValidateAndSave = () {
              h.manager.afterValidateAndSave = null;
              return wait(const Duration(seconds: 3));
            };
          final calls = [
            _resultOf(_withFields(h.manager)),
            _resultOf(_calls[first]!(h.manager)),
            _resultOf(_calls[_getAccessToken]!(h.manager)),
          ];
          await wait(_second);
          await _answerOne(h);
          h.scenario.refresh = Refresh.status503;
          await wait(const Duration(seconds: 4));
          expect(h.sentRefreshTokens, ['rt', 'rt-2']);
          _answer(h);
          expect(await Future.wait(calls), everyElement('at-2'));
          await wait(_second);
          final token = h.manager.currentUser?.token;
          expect(_failures(h).single.willRetry, isTrue);
          expect(
            h.events
                .whereType<OidcOfflineModeEnteredEvent>()
                .single
                .currentToken,
            same(token),
          );

          h
            ..scenario.refresh = Refresh.ok
            ..refreshAnswer = const {'access_token': 'at-3'};
          await wait(const Duration(seconds: 5));
          expect(await h.manager.getAccessToken(), 'at-2');
          expect(h.sentRefreshTokens, ['rt', 'rt-2']);
          await wait(const Duration(minutes: 1));
          expect(h.sentRefreshTokens, ['rt', 'rt-2', 'rt-2']);
          expect(h.manager.currentUser?.token.accessToken, 'at-3');
          expect(h.manager.isInOfflineMode, isFalse);
        });
      });
    }

    for (final first in _calls.keys) {
      for (final second in _calls.keys) {
        test('$first and $second, which joined it, return null after '
            'dispose(), locks $locks', () async {
          await _run(locks: locks, (h) async {
            final calls = [
              _resultOf(_calls[first]!(h.manager)),
              _resultOf(_calls[second]!(h.manager)),
            ];
            await wait(_second);
            await h.manager.dispose();
            _answer(h);
            expect(await Future.wait(calls), [isNull, isNull]);
            expect(h.sentRefreshTokens, ['rt']);
          });
        });
      }
    }
  }

  test('a call with fields that gets its turn after somebody else has signed '
      'in returns null and sends nothing', () async {
    await _run(locks: true, (h) async {
      final locks = h.manager.locks!..answerAfter = const Duration(seconds: 10);
      final call = _resultOf(_withFields(h.manager));
      await wait(_second);
      locks.answerAfter = null;
      await h.manager.forgetUser();
      await h.signInAsOther();
      expect(h.manager.currentUser?.uid, 'user-2');
      expect(await call, isNull);
      expect(h.sentRefreshTokens, isEmpty);
    });
  });

  group('nobody shares', () {
    for (final (what, call, sent)
        in <(String, Future<Object?> Function(TestManager), String)>[
          (
            'a refresh token of the app',
            (m) => m.refreshToken(overrideRefreshToken: 'own'),
            'own',
          ),
          (
            'another provider',
            (m) => m.refreshToken(
              discoveryDocumentOverride: OidcProviderMetadata.fromJson({
                ...m.discoveryDocument.src,
                'issuer': 'https://other.example.com',
              }),
            ),
            'rt',
          ),
        ]) {
      for (final isFirst in [true, false]) {
        test('$what, first: $isFirst', () async {
          await _run((h) async {
            final calls = [
              if (isFirst) call(h.manager),
              h.manager.refreshToken(),
              if (!isFirst) call(h.manager),
            ];
            for (final call in calls) {
              call.ignore();
            }
            await wait(_second);
            expect(h.sentRefreshTokens, unorderedEquals(['rt', sent]));
            _answer(h);
            await wait(_second);
          });
        });
      }
    }

    for (final first in [_refreshToken, _getAccessToken]) {
      test('the refresh of $first with the next session', () async {
        await _run((h) async {
          final old = _resultOf(_calls[first]!(h.manager));
          await wait(_second);
          h.signInSubject = 'user-1';
          await h.signInAsOther();
          final call = _resultOf(_calls[_refreshToken]!(h.manager));
          await wait(_second);
          expect(h.sentRefreshTokens, ['rt', 'rt-pw']);
          _answer(h);
          await old;
          expect(await call, 'at-2');
          expect(h.manager.currentUser?.token.accessToken, 'at-2');
          expect(await h.storedRefreshToken(), 'rt-3');
        });
      });

      test('the refresh of $first with the next session, also when that has '
          'the same refresh token', () async {
        await _run((h) async {
          h
            ..rotating = false
            ..signInSubject = 'user-1';
          await h.signInAsOther();
          final old = _resultOf(_calls[first]!(h.manager));
          await wait(_second);
          await h.signInAsOther();
          final call = _resultOf(_calls[_refreshToken]!(h.manager));
          await wait(_second);
          expect(h.sentRefreshTokens, ['rt-pw', 'rt-pw']);
          _answer(h);
          await old;
          expect(await call, 'at-2');
        });
      });
    }
  });
}
