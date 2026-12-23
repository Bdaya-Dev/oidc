@TestOn('vm')
library;

// Offline-mode refresh retries during a long token-endpoint outage.
//
// Two defects combined into a request flood against the token endpoint:
// * `defaultOfflineRefreshRetryDelay` computed `30s * (1 << (n - 1))` before
//   applying its 5 minute cap, so the shift overflowed: negative at 40
//   failures, zero at 58. A negative or zero delay retries immediately.
// * every failed automatic refresh started a new, unowned retry `Timer`, and
//   `getAccessToken()` shares that refresh, so each call made during the
//   outage added another retry chain that never stopped.

import 'dart:async';
import 'dart:convert';

import 'package:clock/clock.dart';
import 'package:fake_async/fake_async.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:jose_plus/jose.dart';
import 'package:oidc_core/oidc_core.dart';
import 'package:test/test.dart';

const _issuer = 'https://op.example.com';
final JsonWebKey _signingKey = JsonWebKey.generate('RS256');

/// Stops a runaway retry loop so a regression fails instead of hanging: past
/// this many token requests the endpoint answers `invalid_grant`, a terminal
/// error that ends every retry chain.
const _breaker = 20000;

/// With an expired cached token, `getAccessToken()` may reach the server once
/// every 30 seconds: 120 an hour, plus the first attempt.
const _expiredTokenHourlyBound = 121;

class _TestManager extends OidcUserManagerBase {
  _TestManager({
    required super.discoveryDocument,
    required super.clientCredentials,
    required super.store,
    required super.settings,
    super.httpClient,
  });

  void seed(OidcUser user) => userSubject.add(user);

  @override
  bool get isWeb => false;
  @override
  Future<OidcAuthorizeResponse?> getAuthorizationResponse(
    OidcProviderMetadata metadata,
    OidcAuthorizeRequest request,
    OidcPlatformSpecificOptions options,
    Map<String, dynamic> preparationResult,
  ) async => null;
  @override
  Future<OidcEndSessionResponse?> getEndSessionResponse(
    OidcProviderMetadata metadata,
    OidcEndSessionRequest request,
    OidcPlatformSpecificOptions options,
    Map<String, dynamic> preparationResult,
  ) async => null;
  @override
  Map<String, dynamic> prepareForRedirectFlow(
    OidcPlatformSpecificOptions options,
  ) => const {};
  @override
  Stream<OidcFrontChannelLogoutIncomingRequest>
  listenToFrontChannelLogoutRequests(
    Uri listenOn,
    OidcFrontChannelRequestListeningOptions options,
  ) => const Stream.empty();
  @override
  Stream<OidcMonitorSessionResult> monitorSessionStatus({
    required Uri checkSessionIframe,
    required OidcMonitorSessionStatusRequest request,
  }) => const Stream.empty();
}

String _signIdToken() {
  final now = clock.now().millisecondsSinceEpoch ~/ 1000;
  return (JsonWebSignatureBuilder()
        ..jsonContent = {
          'iss': _issuer,
          'sub': 'user-1',
          'aud': 'client-1',
          'exp': now + 3600,
          'iat': now,
        }
        ..addRecipient(_signingKey, algorithm: 'RS256'))
      .build()
      .toCompactSerialization();
}

/// A refreshable token that is already inside both the `refreshBefore` window
/// and `getAccessToken()`'s default 30 second freshness margin.
Future<OidcUser> _aboutToExpireUser() => OidcUser.fromIdToken(
  token: OidcToken(
    creationTime: clock.now(),
    idToken: _signIdToken(),
    accessToken: 'at-cached',
    refreshToken: 'rt-1',
    tokenType: 'Bearer',
    expiresIn: const Duration(seconds: 20),
  ),
);

/// When the seeded token's `expiring` event fires: `refreshBefore` (1 minute)
/// is clamped to half the 20 second lifetime.
const _expiringAt = Duration(seconds: 10);

http.Response _json(Object body, int status) => http.Response(
  jsonEncode(body),
  status,
  headers: const {'content-type': 'application/json'},
);

/// A token endpoint that is down (503) until [up] returns true.
class _TokenEndpoint {
  _TokenEndpoint({this.up});

  final bool Function()? up;
  int requests = 0;

  /// When set, token requests wait for it before answering.
  Completer<void>? hold;

  late final http.Client client = MockClient((req) async {
    if (!req.url.path.endsWith('/token')) {
      return http.Response('{}', 404);
    }
    requests++;
    await hold?.future;
    if (requests > _breaker) {
      return _json({'error': 'invalid_grant'}, 400);
    }
    if (up?.call() ?? false) {
      return _json({
        'access_token': 'at-new-$requests',
        'token_type': 'Bearer',
        'expires_in': 3600,
        'refresh_token': 'rt-new',
      }, 200);
    }
    return _json({'error': 'temporarily_unavailable'}, 503);
  });
}

_TestManager _build(
  FakeAsync async,
  http.Client client, {
  OidcOfflineRefreshRetryDelayCallback retryDelay =
      defaultOfflineRefreshRetryDelay,
}) {
  final manager = _TestManager(
    discoveryDocument: OidcProviderMetadata.fromJson({
      'issuer': _issuer,
      'authorization_endpoint': '$_issuer/authorize',
      'token_endpoint': '$_issuer/token',
    }),
    clientCredentials: const OidcClientAuthentication.none(
      clientId: 'client-1',
    ),
    store: OidcMemoryStore(),
    httpClient: client,
    settings: OidcUserManagerSettings(
      redirectUri: Uri.parse('com.example.app://cb'),
      supportOfflineAuth: true,
      offlineRefreshRetryDelay: retryDelay,
      userInfoSettings: const OidcUserInfoSettings(
        sendUserInfoRequest: false,
      ),
    ),
  );
  var ready = false;
  unawaited(
    manager.init().then((_) async {
      manager.seed(await _aboutToExpireUser());
      ready = true;
    }),
  );
  async.flushMicrotasks();
  expect(ready, isTrue, reason: 'init() and seeding settle in microtasks');
  return manager;
}

/// Pending timers created by the user manager itself. The token-expiry timers
/// live in `token_events.dart`, so what is left is the offline retry timer.
int _retryTimers(FakeAsync async) => async.pendingTimers.where((timer) {
  final frames = timer.creationStackTrace.toString().split('\n');
  final firstPackageFrame = frames.firstWhere(
    (f) => f.contains('package:oidc_core/'),
    orElse: () => '',
  );
  return firstPackageFrame.contains('user_manager_base.dart');
}).length;

/// The most token requests the backoff schedule allows in [window] when the
/// first failure happens at its start: attempt k + 1 happens once the first k
/// delays have elapsed.
int _scheduleBound(
  OidcOfflineRefreshRetryDelayCallback delay,
  Duration window,
) {
  var elapsed = Duration.zero;
  var attempts = 1;
  while (true) {
    elapsed += delay(attempts);
    if (elapsed > window) {
      return attempts;
    }
    attempts++;
  }
}

/// Signs in, takes the token endpoint down, and calls `getAccessToken()` every
/// [every] for an hour (the reporter's scenario uses 30 seconds). Returns the
/// token request count and the largest number of retry timers seen alive at
/// once.
({int requests, int maxRetryTimers, int calls, List<String?> tokens})
_simulateOutageHour(
  FakeAsync async, {
  Duration every = const Duration(seconds: 30),
  OidcOfflineRefreshRetryDelayCallback retryDelay =
      defaultOfflineRefreshRetryDelay,
}) {
  final endpoint = _TokenEndpoint();
  final manager = _build(async, endpoint.client, retryDelay: retryDelay);
  var maxRetryTimers = 0;
  var calls = 0;
  final tokens = <String?>[];
  final steps = const Duration(hours: 1).inSeconds ~/ every.inSeconds;
  for (var i = 0; i < steps; i++) {
    calls++;
    unawaited(
      manager.getAccessToken().then(tokens.add, onError: (Object _) {}),
    );
    async.elapse(every);
    final alive = _retryTimers(async);
    if (alive > maxRetryTimers) {
      maxRetryTimers = alive;
    }
    if (endpoint.requests > _breaker) {
      break;
    }
  }
  final requests = endpoint.requests;
  unawaited(manager.dispose());
  async.flushMicrotasks();
  return (
    requests: requests,
    maxRetryTimers: maxRetryTimers,
    calls: calls,
    tokens: tokens,
  );
}

void main() {
  group('offline refresh retries during a token endpoint outage', () {
    test(
      'getAccessToken() every 30s for an hour sends at most one request per '
      '30s once the token has expired, with one retry timer at a time',
      () {
        fakeAsync((async) {
          final result = _simulateOutageHour(async);
          expect(
            result.requests,
            inInclusiveRange(110, _expiredTokenHourlyBound),
            reason:
                'one retry chain, at most one request per 30s; '
                '${result.calls} calls simulated',
          );
          expect(result.maxRetryTimers, 1);
          // Offline mode hands back the cached token instead of throwing.
          expect(result.tokens, hasLength(120));
          expect(result.tokens.toSet(), {'at-cached'});
        }, initialTime: DateTime.utc(2024));
      },
    );

    test(
      'the hourly bound holds however often the app calls getAccessToken()',
      () {
        fakeAsync((async) {
          final result = _simulateOutageHour(
            async,
            every: const Duration(seconds: 1),
          );
          expect(result.calls, 3600);
          expect(result.requests, lessThanOrEqualTo(_expiredTokenHourlyBound));
          expect(result.maxRetryTimers, 1);
        }, initialTime: DateTime.utc(2024));
      },
    );

    test(
      'with no getAccessToken() calls, a constant 5 minute delay gives one '
      'request per 5 minutes',
      () {
        Duration constant(int _) => const Duration(minutes: 5);
        fakeAsync((async) {
          final endpoint = _TokenEndpoint();
          final manager = _build(async, endpoint.client, retryDelay: constant);
          async.elapse(_expiringAt + const Duration(hours: 1));
          expect(
            endpoint.requests,
            _scheduleBound(constant, const Duration(hours: 1)),
          );
          expect(_retryTimers(async), 1);
          unawaited(manager.dispose());
          async.flushMicrotasks();
        }, initialTime: DateTime.utc(2024));
      },
    );

    test(
      'a fresh token arrives within 30s of the server coming back, even '
      'while a long retry delay is pending',
      () {
        fakeAsync((async) {
          final upAt = clock.now().add(const Duration(minutes: 9));
          final endpoint = _TokenEndpoint(
            up: () => !clock.now().isBefore(upAt),
          );
          final manager = _build(async, endpoint.client);
          DateTime? freshAt;
          var expiredReturnsAfterUp = 0;
          for (var i = 0; i < 90 && freshAt == null; i++) {
            unawaited(
              manager.getAccessToken().then((t) {
                if (t != 'at-cached') {
                  freshAt ??= clock.now();
                } else if (!clock.now().isBefore(upAt)) {
                  expiredReturnsAfterUp++;
                }
              }, onError: (Object _) {}),
            );
            async.elapse(const Duration(seconds: 10));
          }
          expect(freshAt, isNotNull);
          expect(
            freshAt!.difference(upAt),
            lessThanOrEqualTo(const Duration(seconds: 30)),
          );
          expect(expiredReturnsAfterUp, lessThanOrEqualTo(3));
          expect(manager.isInOfflineMode, isFalse);
          expect(_retryTimers(async), 0);
          unawaited(manager.dispose());
          async.flushMicrotasks();
        }, initialTime: DateTime.utc(2024));
      },
    );

    test(
      'a wall clock that jumps backwards does not keep an expired token from '
      'refreshing',
      () {
        fakeAsync((async) {
          var up = false;
          final endpoint = _TokenEndpoint(up: () => up);
          final manager = _build(async, endpoint.client);
          // Ten minutes of outage with calls every 10 s: the token has long
          // expired and the pending retry is about 5 minutes out.
          for (var i = 0; i < 60; i++) {
            unawaited(manager.getAccessToken().then((_) {}));
            async.elapse(const Duration(seconds: 10));
          }
          final before = endpoint.requests;

          // The device clock is set back 5 minutes and the server comes back.
          // The token still counts as expired, but `now - lastAttempt` is now
          // negative.
          final fake = clock;
          final setBack = Clock(
            () => fake.now().subtract(const Duration(minutes: 5)),
          );
          up = true;
          String? token;
          withClock(setBack, () {
            unawaited(manager.getAccessToken().then((t) => token = t));
          });
          async.flushMicrotasks();
          expect(endpoint.requests, before + 1);
          expect(token, isNot('at-cached'));

          unawaited(manager.dispose());
          async.flushMicrotasks();
        }, initialTime: DateTime.utc(2024));
      },
    );

    test('a custom retry delay of zero or less is floored at 1 second', () {
      for (final custom in [Duration.zero, const Duration(seconds: -5)]) {
        fakeAsync((async) {
          final endpoint = _TokenEndpoint();
          final manager = _build(
            async,
            endpoint.client,
            retryDelay: (_) => custom,
          );
          async.elapse(_expiringAt + const Duration(minutes: 1));
          expect(
            endpoint.requests,
            inInclusiveRange(55, 61),
            reason: 'about one retry per second with a $custom delay',
          );
          expect(_retryTimers(async), 1);
          unawaited(manager.dispose());
          async.flushMicrotasks();
        }, initialTime: DateTime.utc(2024));
      }
    });

    test(
      'a refresh that fails after another session signed in arms no retry',
      () {
        fakeAsync((async) {
          final endpoint = _TokenEndpoint();
          final manager = _build(async, endpoint.client);
          endpoint.hold = Completer<void>();
          unawaited(
            manager
                .getAccessToken(forceRefresh: true)
                .then((_) {}, onError: (Object _) {}),
          );
          async.flushMicrotasks();
          expect(endpoint.requests, 1);

          unawaited(
            OidcUser.fromIdToken(
              token: OidcToken(
                creationTime: clock.now(),
                idToken: _signIdToken(),
                accessToken: 'at-other',
                refreshToken: 'rt-other',
                tokenType: 'Bearer',
                expiresIn: const Duration(hours: 1),
              ),
            ).then(manager.seed),
          );
          async.flushMicrotasks();

          endpoint.hold!.complete();
          async.flushMicrotasks();
          expect(_retryTimers(async), 0);

          unawaited(manager.dispose());
          async.flushMicrotasks();
        }, initialTime: DateTime.utc(2024));
      },
    );

    test(
      'the automatic retry alone survives 40+ failures without retrying '
      'immediately',
      () {
        fakeAsync((async) {
          final endpoint = _TokenEndpoint();
          final manager = _build(async, endpoint.client);
          // No getAccessToken() calls: only the timer-driven refresh runs.
          // 4 hours covers more than 40 failures of the default schedule.
          async.elapse(const Duration(hours: 4));
          final bound = _scheduleBound(
            defaultOfflineRefreshRetryDelay,
            const Duration(hours: 4),
          );
          expect(endpoint.requests, lessThanOrEqualTo(bound));
          expect(endpoint.requests, greaterThan(40));
          expect(_retryTimers(async), 1);
          unawaited(manager.dispose());
          async.flushMicrotasks();
        }, initialTime: DateTime.utc(2024));
      },
    );

    test(
      'getAccessToken() during backoff returns the cached token without a '
      'request; forceRefresh still asks the server and keeps one timer',
      () {
        fakeAsync((async) {
          final endpoint = _TokenEndpoint();
          final manager = _build(async, endpoint.client);
          // The `expiring` timer runs the first refresh.
          async.elapse(_expiringAt);
          expect(endpoint.requests, 1);
          expect(manager.isInOfflineMode, isTrue);
          expect(_retryTimers(async), 1);

          String? token;
          unawaited(manager.getAccessToken().then((t) => token = t));
          async.flushMicrotasks();
          expect(token, 'at-cached');
          expect(endpoint.requests, 1, reason: 'backoff is respected');

          token = null;
          unawaited(
            manager.getAccessToken(forceRefresh: true).then((t) => token = t),
          );
          async.flushMicrotasks();
          expect(token, 'at-cached');
          expect(endpoint.requests, 2, reason: 'forceRefresh asks the server');
          expect(_retryTimers(async), 1, reason: 'the timer was replaced');

          unawaited(manager.dispose());
          async.flushMicrotasks();
        }, initialTime: DateTime.utc(2024));
      },
    );

    test(
      're-arming the token timers during backoff does not refresh before the '
      'retry is due',
      () {
        fakeAsync((async) {
          final endpoint = _TokenEndpoint();
          final manager = _build(async, endpoint.client);
          async.elapse(_expiringAt);
          expect(endpoint.requests, 1);

          // Publishing the same session again re-arms the expiry timers, and
          // the token is past its `expiring` point, so the event fires at once.
          manager.seed(manager.currentUser!);
          async.elapse(const Duration(seconds: 1));
          expect(endpoint.requests, 1, reason: 'the retry owns the next try');
          expect(_retryTimers(async), 1);

          // The retry itself still runs when its 30 second delay is up.
          async.elapse(const Duration(seconds: 30));
          expect(endpoint.requests, 2);
          expect(_retryTimers(async), 1);

          unawaited(manager.dispose());
          async.flushMicrotasks();
        }, initialTime: DateTime.utc(2024));
      },
    );

    test('a successful refresh cancels the pending retry', () {
      fakeAsync((async) {
        var up = false;
        final endpoint = _TokenEndpoint(up: () => up);
        final manager = _build(async, endpoint.client);
        async.elapse(_expiringAt);
        expect(endpoint.requests, 1);
        expect(_retryTimers(async), 1);

        up = true;
        String? token;
        unawaited(
          manager.getAccessToken(forceRefresh: true).then((t) => token = t),
        );
        async.flushMicrotasks();
        expect(token, 'at-new-2');
        expect(manager.isInOfflineMode, isFalse);
        expect(_retryTimers(async), 0);

        // The cancelled retry must not fire later and refresh again.
        async.elapse(const Duration(minutes: 10));
        expect(endpoint.requests, 2);

        unawaited(manager.dispose());
        async.flushMicrotasks();
      }, initialTime: DateTime.utc(2024));
    });

    test('forgetting the user cancels the pending retry', () {
      fakeAsync((async) {
        final endpoint = _TokenEndpoint();
        final manager = _build(async, endpoint.client);
        async.elapse(_expiringAt);
        expect(_retryTimers(async), 1);

        unawaited(manager.forgetUser());
        async.flushMicrotasks();
        expect(_retryTimers(async), 0);
        async.elapse(const Duration(hours: 1));
        expect(endpoint.requests, 1);

        unawaited(manager.dispose());
        async.flushMicrotasks();
      }, initialTime: DateTime.utc(2024));
    });

    test('dispose cancels the pending retry', () {
      fakeAsync((async) {
        final endpoint = _TokenEndpoint();
        final manager = _build(async, endpoint.client);
        async.elapse(_expiringAt);
        expect(_retryTimers(async), 1);

        unawaited(manager.dispose());
        async.flushMicrotasks();
        expect(_retryTimers(async), 0);
        async.elapse(const Duration(hours: 1));
        expect(endpoint.requests, 1);
      }, initialTime: DateTime.utc(2024));
    });

    test(
      'a retry scheduled for a previous session does not touch a new one',
      () {
        fakeAsync((async) {
          final endpoint = _TokenEndpoint();
          final manager = _build(async, endpoint.client);
          async.elapse(_expiringAt);
          expect(endpoint.requests, 1);
          expect(_retryTimers(async), 1);

          // A different session replaces the user without a forget, for example
          // a new sign-in. Its token is long-lived, so nothing should refresh.
          unawaited(
            OidcUser.fromIdToken(
              token: OidcToken(
                creationTime: clock.now(),
                idToken: _signIdToken(),
                accessToken: 'at-other',
                refreshToken: 'rt-other',
                tokenType: 'Bearer',
                expiresIn: const Duration(hours: 1),
              ),
            ).then(manager.seed),
          );
          async.flushMicrotasks();
          expect(_retryTimers(async), 0);

          String? token;
          unawaited(manager.getAccessToken().then((t) => token = t));
          async
            ..flushMicrotasks()
            ..elapse(const Duration(minutes: 10));
          expect(token, 'at-other');
          expect(endpoint.requests, 1);

          unawaited(manager.dispose());
          async.flushMicrotasks();
        }, initialTime: DateTime.utc(2024));
      },
    );
  });
}
