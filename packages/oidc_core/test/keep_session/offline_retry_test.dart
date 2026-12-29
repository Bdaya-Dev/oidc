// Offline mode ends by itself once the provider answers again, whichever
// refresh it began with: its retries send a request, however long the access
// token is still valid.

import 'dart:async';

import 'package:clock/clock.dart';
import 'package:http/http.dart' as http;
import 'package:oidc_core/oidc_core.dart';
import 'package:test/test.dart';

import 'harness.dart';
import 'tabs.dart';

const Map<String, Future<Object?> Function(OidcUserManagerBase manager)>
_calls = {
  'refreshToken()': _refreshToken,
  'refreshToken() with fields': _withFields,
  'refreshToken() with a token of the app': _withOwnToken,
  'getAccessToken(forceRefresh)': _force,
  'getAccessToken() with a large minValidity': _largeMinValidity,
  'signInSilent()': _silent,
};

Future<Object?> _refreshToken(OidcUserManagerBase m) => m.refreshToken();
Future<Object?> _withFields(OidcUserManagerBase m) =>
    m.refreshToken(extraBodyFields: {'tenant': 'a'});
Future<Object?> _withOwnToken(OidcUserManagerBase m) =>
    m.refreshToken(overrideRefreshToken: 'mine');
Future<Object?> _force(OidcUserManagerBase m) =>
    m.getAccessToken(forceRefresh: true);
Future<Object?> _largeMinValidity(OidcUserManagerBase m) =>
    m.getAccessToken(minValidity: const Duration(hours: 2));
Future<Object?> _silent(OidcUserManagerBase m) => m.signInSilent();

/// What is known about the end of the access token when the outage begins.
enum _Lifetime { valid, expired, unknown }

const _second = Duration(seconds: 1);
Future<void> _wait(Duration duration) => Future<void>.delayed(duration);

/// When each refresh was sent, from now on.
List<DateTime> _watchSends(Harness h) {
  final sends = <DateTime>[];
  h.onRequest = (request) async {
    if (request.url.path == '/token') sends.add(clock.now());
  };
  return sends;
}

List<Duration> _pausesOf(List<DateTime> sends) => [
  for (var i = 1; i < sends.length; i++) sends[i].difference(sends[i - 1]),
];

Iterable<OidcTokenRefreshFailedEvent> _failures(Harness h) =>
    h.events.whereType<OidcTokenRefreshFailedEvent>();

/// The provider is down for three attempts, of which [sends] has the first, and
/// the app does nothing.
Future<void> _expectRecovers(
  Harness h,
  List<DateTime> sends, {
  required OidcTokenRefreshSource source,
}) async {
  for (var i = 0; i < 100 && sends.length < 3; i++) {
    await _wait(_second);
  }
  expect(sends, hasLength(3));
  await _wait(_second);
  expect(h.manager.isInOfflineMode, isTrue);
  expect(h.manager.currentUser?.token.accessToken, isNot('at-new'));
  expect(_failures(h).map((e) => (e.source, e.willRetry)), [
    (source, true),
    (OidcTokenRefreshSource.autoExpiry, true),
    (OidcTokenRefreshSource.autoExpiry, true),
  ]);
  expect(h.events.whereType<OidcOfflineModeEnteredEvent>(), hasLength(1));

  h.scenario.refresh = Refresh.ok;
  h.refreshAnswer = const {'access_token': 'at-new'};
  await _wait(const Duration(minutes: 2, seconds: 1));
  expect(_pausesOf(sends), const [
    Duration(seconds: 30),
    Duration(minutes: 1),
    Duration(minutes: 2),
  ]);
  expect(h.manager.currentUser?.token.accessToken, 'at-new');
  expect(h.manager.isInOfflineMode, isFalse);
  final ended = h.events.whereType<OidcOfflineModeExitedEvent>().single;
  expect(ended.newToken, same(h.manager.currentUser?.token));

  // Nothing is left that would send another one.
  await _wait(const Duration(minutes: 10));
  expect(sends, hasLength(4));
}

/// Starts with a valid session and offline auth on, and then breaks the token
/// endpoint.
Future<void> _run(
  Future<void> Function(Harness h, List<DateTime> sends) check, {
  Scenario? scenario,
  OidcInitMode mode = OidcInitMode.blockingValidate,
  Refresh refresh = Refresh.status503,
}) => inFakeTime(seconds: 12000, () async {
  final h = Harness(scenario ?? Scenario(storedKeys: true, offlineAuth: true));
  await h.start(mode);
  h
    ..events.clear()
    ..scenario.refresh = refresh
    ..signInSubject = 'user-1';
  await check(h, _watchSends(h));
  await h.manager.dispose();
});

void main() {
  group('the retries send a request until the provider answers, and then '
      'offline mode ends:', () {
    for (final MapEntry(key: name, value: call) in _calls.entries) {
      for (final lifetime in _Lifetime.values) {
        if (lifetime == _Lifetime.unknown && call == _largeMinValidity) {
          // Such a token counts as valid, so nothing is sent.
          continue;
        }
        test('$name, lifetime ${lifetime.name}', () async {
          await _run(
            scenario: Scenario(
              storedKeys: true,
              offlineAuth: true,
              refresh: lifetime == _Lifetime.expired
                  ? Refresh.status503
                  : Refresh.ok,
            ),
            (h, sends) async {
              switch (lifetime) {
                case _Lifetime.valid:
                  break;
                case _Lifetime.expired:
                  // Nobody knows it but the token.
                  h.manager.currentUser!.token.expiresIn = Duration.zero;
                case _Lifetime.unknown:
                  h.scenario
                    ..refresh = Refresh.ok
                    ..refreshOmits = {'expires_in'};
                  await h.manager.refreshToken();
                  expect(h.manager.currentUser!.token.expiresIn, isNull);
                  h.scenario
                    ..refresh = Refresh.status503
                    ..refreshOmits = {};
                  h.events.clear();
                  sends.clear();
              }
              await call(h.manager);
              await _expectRecovers(
                h,
                sends,
                source: OidcTokenRefreshSource.manual,
              );
            },
          );
        });
      }
    }

    for (final atExpiry in [false, true]) {
      test('the automatic refresh, only at the expiry $atExpiry', () async {
        await _run(
          scenario: Scenario(
            storedKeys: true,
            offlineAuth: true,
            refreshOnlyAtExpiry: atExpiry,
          ),
          (h, sends) async {
            await _wait(const Duration(minutes: 58));
            expect(sends, isEmpty);
            await _wait(const Duration(minutes: 1, seconds: 31));
            await _expectRecovers(
              h,
              sends,
              source: OidcTokenRefreshSource.autoExpiry,
            );
          },
        );
      });
    }

    for (final mode in OidcInitMode.values) {
      for (final (name, scenario) in <(String, Scenario Function())>[
        (
          'access token expired',
          () => Scenario(
            storedKeys: true,
            offlineAuth: true,
            accessTokenExpired: true,
            refresh: Refresh.connectionError,
          ),
        ),
        (
          'access token still valid',
          () => Scenario(
            storedKeys: true,
            offlineAuth: true,
            idTokenExpired: true,
            refresh: Refresh.connectionError,
          ),
        ),
        (
          'access token refused by UserInfo',
          () => Scenario(
            storedKeys: true,
            offlineAuth: true,
            userInfo: UserInfo.rejectsStoredToken,
            refresh: Refresh.connectionError,
          ),
        ),
      ]) {
        test('the refresh at start-up, ${mode.name}, $name', () async {
          await inFakeTime(seconds: 2000, () async {
            final h = Harness(scenario());
            final sends = _watchSends(h);
            await h.start(mode);
            expect(h.signedIn, isTrue);
            await _expectRecovers(
              h,
              sends,
              source: OidcTokenRefreshSource.startupLoad,
            );
          });
        });
      }

      test('the refresh at start-up, ${mode.name}, access token without a '
          'lifetime', () async {
        await inFakeTime(seconds: 9000, () async {
          final h = Harness(Scenario(storedKeys: true, offlineAuth: true));
          await h.start(OidcInitMode.blockingValidate);
          h.scenario.refreshOmits = {'expires_in'};
          await h.manager.refreshToken();
          await _wait(const Duration(minutes: 61));
          h.scenario
            ..refresh = Refresh.connectionError
            ..refreshOmits = {};
          h.events.clear();
          final sends = _watchSends(h);
          await h.restart(mode);
          expect(h.manager.currentUser?.token.expiresIn, isNull);
          await _expectRecovers(
            h,
            sends,
            source: OidcTokenRefreshSource.startupLoad,
          );
          await h.manager.dispose();
        });
      });

      test('the refresh at start-up, ${mode.name}, a delay shorter than the '
          'rest of the start', () async {
        await inFakeTime(() async {
          final h = Harness(
            Scenario(
              storedKeys: true,
              offlineAuth: true,
              accessTokenExpired: true,
              userInfo: UserInfo.hangs,
              refresh: Refresh.status503,
              retryDelay: (_) => _second,
            ),
          );
          final sends = _watchSends(h);
          await h.prepare(mode);
          unawaited(h.manager.init());
          await _wait(_second * 4);
          expect(sends, hasLength(1));
          await _wait(_second * 4);
          expect(h.signedIn, isTrue);
          expect(sends.length, greaterThan(1));
          await h.manager.dispose();
        });
      });
    }
  });

  group('when to retry', () {
    test('not before Retry-After is over, and then at once', () async {
      for (final call in _calls.values) {
        await _run((h, sends) async {
          h.refreshResponse = () =>
              http.Response('', 503, headers: {'retry-after': '600'});
          await call(h.manager);
          h.refreshResponse = null;
          h.scenario.refresh = Refresh.ok;
          await _wait(const Duration(minutes: 11));
          expect(_pausesOf(sends), const [Duration(minutes: 10)]);
          expect(h.manager.isInOfflineMode, isFalse);
        });
      }
    });

    test('a delay of zero waits a second', () async {
      await _run(
        scenario: Scenario(
          storedKeys: true,
          offlineAuth: true,
          retryDelay: (_) => Duration.zero,
        ),
        (h, sends) async {
          await h.manager.refreshToken();
          await _wait(const Duration(minutes: 1));
          expect(_pausesOf(sends).toSet(), {_second});
          expect(sends.length, inInclusiveRange(59, 61));
        },
      );
    });

    test('there is one retry, after the last failure', () async {
      await _run((h, sends) async {
        for (final call in _calls.values) {
          await call(h.manager);
          await _wait(_second * 10);
        }
        final before = sends.length;
        // The sixth failure in a row, 10 seconds ago.
        await _wait(const Duration(minutes: 4, seconds: 48));
        expect(sends, hasLength(before));
        await _wait(_second * 4);
        expect(sends, hasLength(before + 1));
      });
    });

    test('while it waits, getAccessToken() returns the valid token and sends '
        'nothing', () async {
      await _run((h, sends) async {
        await h.manager.refreshToken();
        expect(await _largeMinValidity(h.manager), 'at');
        expect(sends, hasLength(1));
      });
    });

    for (final mode in OidcInitMode.values) {
      test('getAccessToken() right after a start that failed sends nothing, '
          '${mode.name}', () async {
        await inFakeTime(() async {
          final h = Harness(
            Scenario(
              storedKeys: true,
              offlineAuth: true,
              accessTokenExpired: true,
              refresh: Refresh.status503,
            ),
          );
          await h.prepare(mode);
          await h.manager.init();
          expect(await h.manager.getAccessToken(), 'at');
          await _wait(_second);
          expect(await h.manager.getAccessToken(), 'at');
          expect(h.sentRefreshTokens, ['rt']);
          await h.manager.dispose();
        });
      });
    }

    test('once after the device has slept, also past the expiry', () async {
      await _run((h, sends) async {
        await h.manager.refreshToken();
        await _wait(_second * 10);
        sleepDevice(const Duration(hours: 8));
        await _wait(_second * 2);
        expect(sends, hasLength(2));
        expect(h.manager.currentUser?.token.isAccessTokenExpired(), isTrue);
        await _wait(_second * 57);
        expect(sends, hasLength(2));

        h.scenario.refresh = Refresh.ok;
        await _wait(_second * 4);
        expect(sends, hasLength(3));
        expect(h.manager.isInOfflineMode, isFalse);
      });
    });

    for (final mode in OidcInitMode.values) {
      test('30 seconds after a start whose access token UserInfo refuses as '
          'well, with one request and one event, ${mode.name}', () async {
        await inFakeTime(() async {
          final h = Harness(
            Scenario(
              storedKeys: true,
              offlineAuth: true,
              accessTokenExpired: true,
              userInfo: UserInfo.rejectsStoredToken,
              refresh: Refresh.status503,
            ),
          );
          final sends = _watchSends(h);
          await h.prepare(mode);
          await h.manager.init();
          await _wait(_second * 5);
          expect(sends, hasLength(1));
          expect(_failures(h).single.willRetry, isTrue);
          h.scenario.refresh = Refresh.ok;
          await _wait(_second * 27);
          expect(_pausesOf(sends), [_second * 30]);
          expect(h.manager.isInOfflineMode, isFalse);
          await h.manager.dispose();
        });
      });
    }

    test('it joins a refresh that is running', () async {
      await _run((h, sends) async {
        await h.manager.refreshToken();
        await _wait(_second * 28);
        h
          ..scenario.refresh = Refresh.ok
          ..refreshGate = Completer<void>();
        final running = h.manager.refreshToken();
        await _wait(_second * 4);
        expect(sends, hasLength(2));
        h.refreshGate!.complete();
        await running;
        await _wait(const Duration(minutes: 10));
        expect(sends, hasLength(2));
        expect(h.manager.isInOfflineMode, isFalse);
      });
    });

    for (final userInfo in [UserInfo.off, UserInfo.ok]) {
      test('several tabs send one refresh when the provider is back, UserInfo '
          '${userInfo.name}', () async {
        await inFakeTime(seconds: 2000, () async {
          Scenario scenario() => Scenario(
            storedKeys: true,
            offlineAuth: true,
            userInfo: userInfo,
            refresh: Refresh.status503,
          );
          final a = Harness(scenario());
          final b = Harness(scenario(), issuer: a.issuer, store: a.store);
          final locks = FakeLocks();
          await a.prepare(OidcInitMode.blockingValidate);
          await b.prepare(OidcInitMode.blockingValidate);
          await a.prepare(OidcInitMode.blockingValidate);
          for (final tab in [a, b]) {
            tab.manager
              ..web = true
              ..locks = locks;
            await tab.manager.init();
          }
          await Future.wait([
            a.manager.refreshToken(),
            b.manager.refreshToken(),
          ]);
          expect(
            a.manager.isInOfflineMode && b.manager.isInOfflineMode,
            isTrue,
          );
          a.scenario.refresh = b.scenario.refresh = Refresh.ok;
          await _wait(const Duration(minutes: 1));
          expect(
            [...a.sentRefreshTokens, ...b.sentRefreshTokens],
            [
              'rt',
              'rt',
              'rt',
            ],
          );
          for (final tab in [a, b]) {
            expect(tab.manager.isInOfflineMode, isFalse);
            expect(tab.manager.currentUser?.token.accessToken, 'at-2');
            await tab.manager.dispose();
          }
        });
      });
    }

    for (final userInfo in [UserInfo.off, UserInfo.ok]) {
      test('the pauses grow when the new user cannot be saved, UserInfo '
          '${userInfo.name}', () async {
        await _run(
          scenario: Scenario(
            storedKeys: true,
            offlineAuth: true,
            userInfo: userInfo,
          ),
          refresh: Refresh.ok,
          (h, sends) async {
            h.rotating = true;
            void fail() => h.manager.inOverride = () {
              fail();
              throw StateError('no space left');
            };
            fail();
            await h.manager.refreshToken();
            await _wait(const Duration(minutes: 13));
            expect(_pausesOf(sends), const [
              Duration(seconds: 30),
              Duration(minutes: 1),
              Duration(minutes: 2),
              Duration(minutes: 4),
              Duration(minutes: 5),
            ]);
            expect(
              h.events.whereType<OidcOfflineAuthWarningEvent>().map(
                (e) => e.warningType,
              ),
              contains(OfflineAuthWarningType.repeatRefreshFailure),
            );
          },
        );
      });
    }

    test('the pauses start over after a refresh that worked', () async {
      await _run((h, sends) async {
        await h.manager.refreshToken();
        await _wait(_second * 35);
        h.scenario.refresh = Refresh.ok;
        await _wait(_second * 60);
        expect(_pausesOf(sends), [_second * 30, _second * 60]);
        expect(h.manager.isInOfflineMode, isFalse);
        sends.clear();
        h.scenario.refresh = Refresh.status503;
        await h.manager.refreshToken();
        await _wait(_second * 35);
        expect(_pausesOf(sends), [_second * 30]);
      });
    });

    for (final hasHeader in [true, false]) {
      test('not right after a refresh with fields that it waited for, '
          'Retry-After $hasHeader', () async {
        await _run((h, sends) async {
          await h.manager.refreshToken();
          await _wait(_second * 28);
          h
            ..refreshGate = Completer<void>()
            ..refreshResponse = () => http.Response(
              '',
              503,
              headers: {if (hasHeader) 'retry-after': '600'},
            );
          final running = _withFields(h.manager);
          await _wait(_second * 4);
          expect(sends, hasLength(2));
          h.refreshGate!.complete();
          await running;
          h.refreshResponse = null;
          h.scenario.refresh = Refresh.ok;
          final pause = hasHeader ? _second * 600 : _second * 60;
          await _wait(pause - _second * 2);
          expect(sends, hasLength(2));
          await _wait(_second * 4);
          expect(sends, hasLength(3));
          expect(h.manager.isInOfflineMode, isFalse);
        });
      });
    }

    test('as soon as the provider has refused the fields of a refresh that it '
        'waited for', () async {
      await _run((h, sends) async {
        await h.manager.refreshToken();
        await _wait(_second * 28);
        h
          ..refreshGate = Completer<void>()
          ..refreshResponse = () =>
              http.Response('{"error":"invalid_request"}', 400);
        final refused = expectLater(
          _withFields(h.manager),
          throwsA(isA<OidcException>()),
        );
        await _wait(_second * 4);
        expect(sends, hasLength(2));
        h.refreshGate!.complete();
        await refused;
        h.refreshResponse = null;
        h.scenario.refresh = Refresh.ok;
        await _wait(_second);
        expect(sends, hasLength(3));
        expect(h.manager.currentUser?.token.accessToken, 'at-2');
        expect(h.manager.isInOfflineMode, isFalse);
      });
    });

    test('after a refresh with fields that is never answered', () async {
      await _run(
        scenario: Scenario(
          storedKeys: true,
          offlineAuth: true,
          httpTimeout: null,
        ),
        (h, sends) async {
          await h.manager.refreshToken();
          await _wait(_second * 28);
          h.refreshGate = Completer<void>();
          unawaited(_withFields(h.manager));
          await _wait(_second * 20);
          expect(sends, hasLength(2));
          h
            ..refreshGate = null
            ..scenario.refresh = Refresh.ok;
          await _wait(_second * 45);
          expect(sends, hasLength(3));
          expect(h.manager.currentUser?.token.accessToken, 'at-2');
        },
      );
    });
  });

  test(
    'without offline auth the automatic refresh waits 30 seconds at most for '
    'a refresh with fields',
    () async {
      await _run(
        scenario: Scenario(storedKeys: true, httpTimeout: null),
        refresh: Refresh.ok,
        (h, sends) async {
          await h.manager.refreshToken();
          // The next one is due a minute before the end of the hour.
          await _wait(_second * 3537);
          h.refreshGate = Completer<void>();
          unawaited(_withFields(h.manager));
          await _wait(_second * 10);
          expect(sends, hasLength(2));
          h.refreshGate = null;
          await _wait(_second * 25);
          expect(_pausesOf(sends), [_second * 3537, _second * 33]);
          expect(h.manager.currentUser?.token.accessToken, 'at-2');
          await _wait(const Duration(minutes: 5));
          expect(sends, hasLength(3));
          expect(h.events.whereType<OidcTokenExpiringEvent>(), hasLength(1));
          expect(h.events.whereType<OidcTokenExpiredEvent>(), isEmpty);
        },
      );
    },
  );

  group('when offlineRefreshRetryDelay throws, the default is used:', () {
    Scenario scenario({bool accessTokenExpired = false}) => Scenario(
      storedKeys: true,
      offlineAuth: true,
      accessTokenExpired: accessTokenExpired,
      refresh: accessTokenExpired ? Refresh.status503 : Refresh.ok,
      retryDelay: (failures) => const [_second][failures],
    );

    for (final mode in OidcInitMode.values) {
      test('at start-up, ${mode.name}', () async {
        await inFakeTime(() async {
          final h = Harness(scenario(accessTokenExpired: true));
          await h.start(mode);
          expect(h.signedIn, isTrue);
          h.scenario.refresh = Refresh.ok;
          await _wait(const Duration(minutes: 2));
          expect(h.manager.isInOfflineMode, isFalse);
          await h.manager.dispose();
        });
      });
    }

    test('in a running app', () async {
      await _run(scenario: scenario(), (h, sends) async {
        expect(await h.manager.refreshToken(), same(h.manager.currentUser));
        await _expectRecovers(h, sends, source: OidcTokenRefreshSource.manual);
      });
    });
  });

  group('no retry follows', () {
    for (final (name, end) in <(String, Future<void> Function(Harness h))>[
      ('a sign-out', (h) => h.manager.forgetUser()),
      ('a sign-in', (h) => h.signInAsOther()),
      ('dispose()', (h) => h.manager.dispose()),
      (
        'the end of offline mode',
        (h) async => h.manager.leaveOfflineMode(),
      ),
    ]) {
      test('$name while one waits', () async {
        await _run((h, sends) async {
          await h.manager.refreshToken();
          await end(h);
          if (h.signedIn) {
            expect(h.manager.isInOfflineMode, name == 'dispose()');
          }
          sends.clear();
          await _wait(const Duration(minutes: 30));
          expect(sends, isEmpty);
        });
      });

      if (name == 'the end of offline mode') continue;
      test('$name while one is running', () async {
        await _run((h, sends) async {
          await h.manager.refreshToken();
          h.refreshGate = Completer<void>();
          await _wait(_second * 31);
          expect(sends, hasLength(2));
          await end(h);
          sends.clear();
          h.refreshGate!.complete();
          await _wait(const Duration(minutes: 30));
          expect(sends, isEmpty);
        });
      });
    }

    test('invalid_grant, which signs the user out', () async {
      await _run((h, sends) async {
        await h.manager.refreshToken();
        h.scenario.refresh = Refresh.invalidGrant;
        await _wait(const Duration(minutes: 30));
        expect(sends, hasLength(2));
        expect(h.signedIn, isFalse);
        expect(h.manager.isInOfflineMode, isFalse);
        expect(_failures(h).map((e) => e.willRetry), [true, false]);
      });
    });

    test('another refusal', () async {
      await _run((h, sends) async {
        await h.manager.refreshToken();
        h.scenario.refresh = Refresh.invalidClient;
        await _wait(const Duration(minutes: 30));
        expect(sends, hasLength(2));
        expect(h.signedIn, isTrue);
        expect(h.manager.isInOfflineMode, isFalse);
        expect(_failures(h).map((e) => e.willRetry), [true, false]);
      });
    });

    for (final MapEntry(key: name, value: call) in _calls.entries) {
      test(
        '$name with offline auth off, whose caller gets the error',
        () async {
          await _run(scenario: Scenario(storedKeys: true), (h, sends) async {
            await expectLater(call(h.manager), throwsA(isA<OidcException>()));
            await _wait(_second);
            expect(_failures(h).single.willRetry, isFalse);
            await _wait(const Duration(minutes: 30));
            expect(sends, hasLength(1));
          });
        },
      );
    }

    test('a refresh at another provider, and no offline mode', () async {
      await _run((h, sends) async {
        final other = OidcProviderMetadata.fromJson({
          ...h.manager.discoveryDocument.src,
          'issuer': 'https://other.example.com',
        });
        final user = h.manager.currentUser;
        expect(
          await h.manager.refreshToken(discoveryDocumentOverride: other),
          same(user),
        );
        await _wait(_second);
        expect(_failures(h).single.willRetry, isFalse);
        expect(h.manager.isInOfflineMode, isFalse);
        await _wait(const Duration(minutes: 30));
        expect(sends, hasLength(1));
      });
    });

    test('a session without a refresh token', () async {
      await _run(
        scenario: Scenario(
          storedKeys: true,
          offlineAuth: true,
          refreshToken: null,
        ),
        (h, sends) async {
          await _withOwnToken(h.manager);
          await _wait(_second);
          expect(_failures(h).single.willRetry, isFalse);
          expect(h.manager.isInOfflineMode, isFalse);
          await _wait(const Duration(minutes: 30));
          expect(sends, hasLength(1));
        },
      );
    });

    for (final mode in OidcInitMode.values) {
      test('a start that signs nobody in, ${mode.name}', () async {
        await inFakeTime(seconds: 4000, () async {
          final h = Harness(
            Scenario(
              storedKeys: true,
              offlineAuth: true,
              accessTokenExpired: true,
              storedClaims: const {'aud': 'someone-else'},
              refresh: Refresh.status503,
            ),
          );
          await h.start(mode);
          expect(h.signedIn, isFalse);
          expect(_failures(h).single.willRetry, isFalse);
          expect(h.manager.isInOfflineMode, isFalse);
          await _wait(const Duration(minutes: 30));
          expect(h.sentRefreshTokens, ['rt']);
          await h.manager.dispose();
        });
      });
    }
  });

  test('a late failure for a token that was renewed meanwhile starts no '
      'offline mode', () async {
    await _run(
      scenario: Scenario(
        storedKeys: true,
        offlineAuth: true,
        httpTimeout: null,
      ),
      (h, sends) async {
        final gate = h.refreshGate = Completer<void>();
        final late = _force(h.manager);
        await _wait(_second);
        h.refreshGate = null;
        // It waits for the other one for half a minute.
        final other = _withFields(h.manager);
        await _wait(_second * 5);
        h.scenario.refresh = Refresh.ok;
        await other;
        expect(h.manager.currentUser?.token.accessToken, 'at-2');
        h.scenario.refresh = Refresh.status503;
        gate.complete();
        expect(await late, 'at-2');
        await _wait(_second);
        expect(h.manager.isInOfflineMode, isFalse);
        expect(_failures(h).single.willRetry, isFalse);
      },
    );
  });

  test('a retry that a logout stopped comes later when that fails', () async {
    Completer<void>? inHook;
    final hooks = OidcUserManagerHooks(
      token: OidcHook(
        modifyRequest: (request) async {
          await inHook?.future;
          return request;
        },
      ),
    );
    await _run(
      scenario: Scenario(storedKeys: true, offlineAuth: true, hooks: hooks),
      (h, sends) async {
        await h.manager.refreshToken();
        inHook = Completer<void>();
        await _wait(_second * 31);
        h.manager
          ..endSessionGate = Completer<void>()
          ..endSessionError = const OidcException('No browser.');
        final logout = expectLater(
          h.manager.logout(
            postLogoutRedirectUriOverride: Uri.parse('app://out'),
          ),
          throwsA(isA<OidcException>()),
        );
        await _wait(_second);
        inHook!.complete();
        await _wait(_second);
        h.manager.endSessionGate!.complete();
        await logout;
        expect(sends, hasLength(1));
        expect(h.manager.isInOfflineMode, isTrue);

        h.scenario.refresh = Refresh.ok;
        await _wait(const Duration(minutes: 1));
        expect(sends, hasLength(2));
        expect(h.manager.isInOfflineMode, isFalse);
      },
    );
  });

  test('the retries of a long outage are not nested in each other', () async {
    await inFakeTime(seconds: 12000, () async {
      final depths = <int>[];
      late final Harness h;
      h = Harness(
        Scenario(
          storedKeys: true,
          offlineAuth: true,
          refresh: Refresh.status503,
          retryDelay: (_) {
            var depth = 0;
            for (Zone? z = Zone.current; z != null; z = z.parent) {
              depth++;
            }
            depths.add(depth);
            return const Duration(minutes: 1);
          },
        ),
      );
      await h.start(OidcInitMode.blockingValidate);
      await h.manager.refreshToken();
      await _wait(const Duration(minutes: 20));
      expect(depths.length, greaterThan(15));
      expect(depths.last, depths[1]);
      await h.manager.dispose();
    });
  });
}
