// The library's own refreshes wait at least as long as the provider asked for
// with `Retry-After`.

import 'dart:async';

import 'package:clock/clock.dart';
import 'package:http/http.dart' as http;
import 'package:oidc_core/oidc_core.dart';
import 'package:oidc_core/src/utils/retry_after.dart';
import 'package:test/test.dart';

import 'harness.dart';

http.Response Function() _busy(String? retryAfter, [int status = 503]) =>
    () => http.Response(
      '',
      status,
      headers: {'retry-after': ?retryAfter},
    );

Future<void> _wait({int minutes = 0, int seconds = 0}) =>
    Future<void>.delayed(Duration(minutes: minutes, seconds: seconds));

/// Starts with a valid session and offline auth on.
Future<void> _run(
  Future<void> Function(Harness h) check, {
  bool accessTokenExpired = false,
  bool refreshOnlyAtExpiry = false,
  OidcInitMode mode = OidcInitMode.blockingValidate,
  http.Response Function()? answer,
}) => inFakeTime(seconds: 12000, () async {
  final h = Harness(
    Scenario(
      storedKeys: true,
      offlineAuth: true,
      accessTokenExpired: accessTokenExpired,
      refreshOnlyAtExpiry: refreshOnlyAtExpiry,
    ),
  )..refreshResponse = answer;
  await h.start(mode);
  expect(h.signedIn, isTrue);
  await check(h);
  await h.manager.dispose();
});

void main() {
  group('oidcRetryAfter', () {
    Duration? parse(String? value, {String? date}) => withClock(
      Clock.fixed(DateTime.utc(2026, 12, 28, 12)),
      () => oidcRetryAfter(
        http.Response('', 503, headers: {'retry-after': ?value, 'date': ?date}),
      ),
    );

    test('reads seconds', () {
      expect(parse('120'), const Duration(minutes: 2));
      expect(parse(' 120 '), const Duration(minutes: 2));
      expect(parse('0'), Duration.zero);
    });

    test('reads a date', () {
      expect(
        parse('Mon, 28 Dec 2026 12:05:00 GMT'),
        const Duration(minutes: 5),
      );
      expect(parse('Mon, 28 Dec 2026 11:00:00 GMT'), Duration.zero);
    });

    test("compares a date with the provider's clock when it is sent", () {
      expect(
        parse(
          'Mon, 28 Dec 2026 15:05:00 GMT',
          date: 'Mon, 28 Dec 2026 15:00:00 GMT',
        ),
        const Duration(minutes: 5),
      );
      expect(
        parse('Mon, 28 Dec 2026 12:05:00 GMT', date: 'soon'),
        const Duration(minutes: 5),
      );
    });

    test('ignores anything else', () {
      for (final value in [null, '', 'soon', '-5', '1.5', '0x10']) {
        expect(parse(value), isNull, reason: '$value');
      }
    });

    test('caps a wait that is out of reason', () {
      for (final value in [
        '99999999999',
        '9' * 40,
        'Fri, 31 Dec 9999 23:59:59 GMT',
      ]) {
        expect(parse(value), const Duration(days: 365), reason: value);
      }
    });
  });

  for (final status in [429, 503]) {
    test('the retry after a $status waits as long as the provider asked, also '
        'when the token expires meanwhile', () async {
      await _run((h) async {
        h.refreshResponse = _busy('600', status);
        await _wait(minutes: 59);
        expect(h.sentRefreshTokens, ['rt']);
        h.refreshResponse = null;

        await _wait(minutes: 9);
        expect(h.manager.currentUser!.token.isAccessTokenExpired(), isTrue);
        expect(await h.manager.getAccessToken(), 'at');
        expect(h.sentRefreshTokens, ['rt']);
        expect(h.manager.isInOfflineMode, isTrue);
        // Nothing woke up in between.
        expect(h.events.whereType<OidcTokenExpiringEvent>(), hasLength(1));

        await _wait(minutes: 1);
        expect(h.sentRefreshTokens, ['rt', 'rt']);
        expect(h.manager.currentUser?.token.accessToken, 'at-2');
        expect(h.manager.isInOfflineMode, isFalse);
      });
    });
  }

  test('a shorter Retry-After changes nothing', () async {
    await _run((h) async {
      h.refreshResponse = _busy('5');
      await _wait(minutes: 58, seconds: 40);
      expect(h.sentRefreshTokens, ['rt']);
      await _wait(seconds: 15);
      expect(h.sentRefreshTokens, ['rt']);
      await _wait(seconds: 20);
      expect(h.sentRefreshTokens, ['rt', 'rt']);
    });
  });

  for (final mode in OidcInitMode.values) {
    for (final atExpiry in [false, true]) {
      test('${mode.name}: after a failed start the timers wait too, '
          'refreshOnlyAtExpiry $atExpiry', () async {
        await _run(
          mode: mode,
          accessTokenExpired: true,
          refreshOnlyAtExpiry: atExpiry,
          answer: _busy('600', 429),
          (h) async {
            h.refreshResponse = null;
            await _wait(minutes: 9);
            expect(await h.manager.getAccessToken(), 'at');
            expect(h.sentRefreshTokens, ['rt']);

            await _wait(minutes: 1);
            expect(h.sentRefreshTokens, ['rt', 'rt']);
            expect(h.manager.currentUser?.token.accessToken, 'at-2');
          },
        );
      });
    }
  }

  for (final atExpiry in [false, true]) {
    test('after a failed refreshToken() the timers wait too, '
        'refreshOnlyAtExpiry $atExpiry', () async {
      await _run(refreshOnlyAtExpiry: atExpiry, (h) async {
        await _wait(minutes: 57);
        h.refreshResponse = _busy('600');
        await h.manager.refreshToken();
        h.refreshResponse = null;
        expect(h.sentRefreshTokens, ['rt']);

        await _wait(minutes: 9, seconds: 50);
        expect(h.sentRefreshTokens, ['rt']);
        await _wait(seconds: 20);
        expect(h.sentRefreshTokens, ['rt', 'rt']);
        expect(h.manager.currentUser?.token.accessToken, 'at-2');
      });
    });
  }

  test('forceRefresh asks the provider at once, and a success ends the '
      'wait', () async {
    await _run(accessTokenExpired: true, answer: _busy('3600'), (h) async {
      h.refreshResponse = null;
      expect(await h.manager.getAccessToken(forceRefresh: true), 'at-2');
      expect(h.sentRefreshTokens, ['rt', 'rt']);

      // Within the hour of the first answer.
      h.refreshResponse = _busy(null);
      await h.manager.refreshToken();
      h.refreshResponse = null;
      final token = await h.manager.getAccessToken(
        minValidity: const Duration(minutes: 61),
      );
      expect(token, 'at-2');
      expect(h.sentRefreshTokens, ['rt', 'rt', 'rt-2', 'rt-2']);
    });
  });

  test(
    'another failure without the header does not shorten the wait',
    () async {
      await _run(accessTokenExpired: true, answer: _busy('600'), (h) async {
        h.refreshResponse = _busy(null);
        await h.manager.getAccessToken(forceRefresh: true);
        expect(h.sentRefreshTokens, hasLength(2));
        await _wait(minutes: 9);
        expect(h.sentRefreshTokens, hasLength(2));
        await _wait(minutes: 1);
        expect(h.sentRefreshTokens, hasLength(3));
      });
    },
  );

  test('a sign-in ends the wait', () async {
    await _run(accessTokenExpired: true, answer: _busy('7200'), (h) async {
      h
        ..refreshResponse = null
        ..signInSubject = 'user-1';
      await h.signInAsOther();
      expect(h.sentRefreshTokens, ['rt']);
      await _wait(minutes: 60);
      expect(h.sentRefreshTokens, ['rt', 'rt-pw']);
    });
  });

  test('a clock that is set back does not extend the wait', () async {
    await _run(accessTokenExpired: true, answer: _busy('600'), (h) async {
      h.refreshResponse = null;
      final now = clock.now();
      final token = await withClock(
        Clock(() => now.subtract(const Duration(minutes: 1))),
        () => h.manager.getAccessToken(minValidity: const Duration(hours: 2)),
      );
      expect(token, 'at-2');
    });
  });

  test('another provider says nothing about this one', () async {
    await _run((h) async {
      final other = OidcProviderMetadata.fromJson({
        ...h.manager.discoveryDocument.src,
        'issuer': 'https://other.example.com',
      });
      h.refreshResponse = _busy('600');
      await h.manager.refreshToken(discoveryDocumentOverride: other);
      h.refreshResponse = null;
      final token = await h.manager.getAccessToken(
        minValidity: const Duration(hours: 2),
      );
      expect(token, 'at-2');
    });
  });

  test("an error of the app's own token hook says nothing about the "
      'provider', () async {
    var fails = true;
    final hooks = OidcUserManagerHooks(
      token: OidcHook(
        modifyResponse: (response) {
          if (!fails) return Future.value(response);
          throw OidcException(
            "a request of the app's own",
            rawResponse: _busy('600')(),
          );
        },
      ),
    );
    await withStarted(
      Scenario(storedKeys: true, offlineAuth: true, hooks: hooks),
      OidcInitMode.blockingValidate,
      (h) async {
        await h.manager.refreshToken();
        expect(h.manager.isInOfflineMode, isTrue);
        fails = false;
        final token = await h.manager.getAccessToken(
          minValidity: const Duration(hours: 2),
        );
        expect(token, 'at-2');
      },
    );
  });

  for (final atExpiry in [false, true]) {
    test('with offline auth off the automatic refresh comes at the end of the '
        'wait, refreshOnlyAtExpiry $atExpiry', () async {
      await inFakeTime(seconds: 9000, () async {
        final h = Harness(
          Scenario(storedKeys: true, refreshOnlyAtExpiry: atExpiry),
        );
        await h.start(OidcInitMode.blockingValidate);
        await _wait(minutes: 57);
        h.refreshResponse = _busy('600');
        await expectLater(h.manager.refreshToken(), throwsA(anything));
        h.refreshResponse = null;

        await _wait(minutes: 9, seconds: 50);
        expect(h.sentRefreshTokens, ['rt']);
        expect(h.signedIn, isTrue);
        await _wait(seconds: 20);
        expect(h.sentRefreshTokens, ['rt', 'rt']);
        expect(h.manager.currentUser?.token.accessToken, 'at-2');
        await h.manager.dispose();
      });
    });
  }

  for (final retryAfter in [null, '600']) {
    test(
      'with offline auth off another failed refreshToken() during the wait '
      'does not stop the automatic refresh, Retry-After $retryAfter',
      () async {
        await inFakeTime(seconds: 9000, () async {
          final h = Harness(Scenario(storedKeys: true));
          await h.start(OidcInitMode.blockingValidate);
          await _wait(minutes: 57);
          h.refreshResponse = _busy('600');
          await expectLater(h.manager.refreshToken(), throwsA(anything));
          await _wait(minutes: 5);
          h.refreshResponse = _busy(retryAfter);
          await expectLater(h.manager.refreshToken(), throwsA(anything));
          h.refreshResponse = null;
          expect(h.sentRefreshTokens, hasLength(2));

          await _wait(minutes: retryAfter == null ? 4 : 9, seconds: 50);
          expect(h.sentRefreshTokens, hasLength(2));
          await _wait(seconds: 20);
          expect(h.sentRefreshTokens, hasLength(3));
          expect(h.manager.currentUser?.token.accessToken, 'at-2');
          await h.manager.dispose();
        });
      },
    );
  }

  test('with offline auth off getAccessToken() refreshes when the clock is set '
      'back during the wait', () async {
    await inFakeTime(seconds: 9000, () async {
      final h = Harness(Scenario(storedKeys: true));
      await h.start(OidcInitMode.blockingValidate);
      h.refreshResponse = _busy('9000');
      await expectLater(h.manager.refreshToken(), throwsA(anything));
      h.refreshResponse = null;
      await _wait(minutes: 61);
      final now = clock.now();
      final token = await withClock(
        Clock(() => now.subtract(const Duration(minutes: 62))),
        () => h.manager.getAccessToken(minValidity: const Duration(hours: 2)),
      );
      expect(token, 'at-2');
      await h.manager.dispose();
    });
  });

  test('with offline auth off, getAccessToken() returns the token while it is '
      'valid and then fails without a request', () async {
    await inFakeTime(seconds: 9000, () async {
      final h = Harness(Scenario(storedKeys: true, refreshOnlyAtExpiry: true));
      await h.start(OidcInitMode.blockingValidate);
      h.refreshResponse = _busy('600');
      await expectLater(
        h.manager.refreshToken(),
        throwsA(isA<OidcException>()),
      );
      expect(
        await h.manager.getAccessToken(minValidity: const Duration(hours: 2)),
        'at',
      );
      expect(h.sentRefreshTokens, hasLength(1));

      // The timer has made its request at the expiry, a minute ago.
      await Future<void>.delayed(const Duration(seconds: 3630));
      expect(h.sentRefreshTokens, hasLength(2));
      await expectLater(
        h.manager.getAccessToken(),
        throwsA(
          isA<OidcException>()
              .having(
                (e) => e.kind,
                'kind',
                OidcTokenRefreshFailureKind.transient,
              )
              .having((e) => e.rawResponse?.statusCode, 'status', 503)
              .having(
                (e) => e.message,
                'message',
                contains(
                  'Retry after ${clock.now().toUtc().add(const Duration(minutes: 9)).toIso8601String().substring(0, 16)}',
                ),
              ),
        ),
      );
      expect(h.sentRefreshTokens, hasLength(2));
      expect(h.signedIn, isTrue);

      h.refreshResponse = null;
      await Future<void>.delayed(const Duration(minutes: 9));
      expect(await h.manager.getAccessToken(), 'at-2');
      await h.manager.dispose();
    });
  });

  // A browser fires a timer of 25 days or more at once.
  test('a long wait is made of short timers', () async {
    final delays = <int>[];
    await inFakeTime(seconds: 12000, () async {
      await runZoned(
        zoneSpecification: ZoneSpecification(
          createTimer: (self, parent, zone, delay, run) {
            if (delay.inDays == 0) return parent.createTimer(zone, delay, run);
            delays.add(delay.inDays);
            return parent.createTimer(zone, const Duration(seconds: 1), run);
          },
        ),
        () async {
          final h =
              Harness(
                  Scenario(
                    storedKeys: true,
                    offlineAuth: true,
                    accessTokenExpired: true,
                  ),
                )
                ..refreshResponse = _busy(
                  '${const Duration(days: 60, hours: 1).inSeconds}',
                );
          await h.start(OidcInitMode.blockingValidate);
          await h.manager.dispose();
        },
      );
    });
    expect(delays.take(3), [24, 24, 12]);
  });
}
