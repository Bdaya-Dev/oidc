/// A browser timer holds at most 2^31-1 ms (about 24.8 days). Tokens that live
/// longer must not have their events raised early. The tests with real timers
/// only fail in a browser, so run this file with `-p chrome` as well.
library;

import 'dart:async';
import 'dart:convert';

import 'package:clock/clock.dart';
import 'package:fake_async/fake_async.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:jose_plus/jose.dart';
import 'package:oidc_core/oidc_core.dart';
import 'package:test/test.dart';

const _browserTimerLimit = Duration(milliseconds: 0x7fffffff);
const _lead = Duration(minutes: 1);
const _day = Duration(days: 1);

/// 25 and 45 days overflow to a negative delay. The last one is just past
/// 2^32 ms, which wraps round to a delay of under a second.
const _longLifetimes = [
  Duration(days: 25),
  Duration(days: 45),
  Duration(seconds: 4294968),
];

final _start = DateTime.utc(2030);

OidcToken _token(Duration lifetime, {DateTime? created, String at = 'at'}) =>
    OidcToken(
      creationTime: created ?? _start,
      accessToken: at,
      tokenType: 'Bearer',
      expiresIn: lifetime,
    );

OidcTokenEventsManager _manager() =>
    OidcTokenEventsManager(getExpiringNotificationTime: (_) => _lead);

/// Records what [manager] raises.
({List<OidcToken> expiring, List<OidcToken> expired}) _record(
  OidcTokenEventsManager manager,
) {
  final events = (expiring: <OidcToken>[], expired: <OidcToken>[]);
  manager.expiring.listen(events.expiring.add);
  manager.expired.listen(events.expired.add);
  return events;
}

List<Duration> _timerDurations(void Function() body) {
  final durations = <Duration>[];
  runZoned(
    body,
    zoneSpecification: ZoneSpecification(
      createTimer: (self, parent, zone, duration, callback) {
        durations.add(duration);
        return parent.createTimer(zone, duration, callback);
      },
    ),
  );
  return durations;
}

void main() {
  group('real timers', () {
    for (final lifetime in _longLifetimes) {
      test(
        '${lifetime.inHours} h raises nothing in the first seconds',
        () async {
          final manager = _manager();
          addTearDown(manager.dispose);
          final events = _record(manager);

          manager.load(_token(lifetime, created: clock.now().toUtc()));
          await Future<void>.delayed(const Duration(seconds: 2));

          expect(events.expiring, isEmpty, reason: 'expiring');
          expect(events.expired, isEmpty, reason: 'expired');
        },
      );
    }
  });

  group('timer lengths', () {
    for (final lifetime in [..._longLifetimes, const Duration(days: 50)]) {
      test(
        '${lifetime.inHours} h never asks for more than a browser can hold',
        () {
          final manager = _manager();
          addTearDown(manager.dispose);

          final durations = _timerDurations(
            () => manager.load(
              _token(lifetime, created: clock.now().toUtc()),
            ),
          );

          expect(durations, hasLength(2));
          expect(
            durations,
            everyElement(lessThanOrEqualTo(_browserTimerLimit)),
          );
        },
      );
    }

    for (final lifetime in const [Duration(days: 10), Duration(days: 24)]) {
      test(
        '${lifetime.inHours} h uses one timer for each event, as before',
        () {
          fakeAsync((async) {
            final manager = _manager();
            final durations = _timerDurations(
              () => manager.load(_token(lifetime)),
            );

            expect(durations, [lifetime - _lead, lifetime]);
            unawaited(manager.dispose());
          }, initialTime: _start);
        },
      );
    }
  });

  group('long waits', () {
    for (final lifetime in [..._longLifetimes, const Duration(days: 120)]) {
      test('${lifetime.inHours} h raises each event once, on time', () {
        fakeAsync((async) {
          final manager = _manager();
          final events = _record(manager);
          final token = _token(lifetime);
          const second = Duration(seconds: 1);

          manager.load(token);
          async.elapse(lifetime - _lead - second);
          expect(events.expiring, isEmpty);

          async.elapse(second);
          expect(events.expiring, [token]);

          async.elapse(_lead - second);
          expect(events.expired, isEmpty);

          async.elapse(second);
          expect(events.expired, [token]);

          async.elapse(lifetime);
          expect(events.expiring, hasLength(1));
          expect(events.expired, hasLength(1));
          expect(async.pendingTimers, isEmpty);
          unawaited(manager.dispose());
        }, initialTime: _start);
      });
    }

    for (final (name, stop) in [
      ('unload', (OidcTokenEventsManager m) => m.unload()),
      ('dispose', (OidcTokenEventsManager m) => unawaited(m.dispose())),
    ]) {
      // 0: before the first step ends. 30: between two steps.
      for (final after in const [0, 30]) {
        test('$name after $after days cancels the wait', () {
          fakeAsync((async) {
            final manager = _manager();
            final events = _record(manager);

            manager.load(_token(_day * 100));
            async.elapse(_day * after);
            stop(manager);
            async.flushMicrotasks();

            expect(async.pendingTimers, isEmpty);
            async.elapse(_day * 200);
            expect(events.expiring, isEmpty);
            expect(events.expired, isEmpty);
          }, initialTime: _start);
        });
      }
    }

    test('a second load between two steps replaces the first wait', () {
      fakeAsync((async) {
        final manager = _manager();
        final events = _record(manager);
        final second = _token(
          _day * 40,
          created: _start.add(_day * 30),
          at: 'second',
        );

        manager.load(_token(_day * 100, at: 'first'));
        async.elapse(_day * 30);
        manager.load(second);
        async.elapse(_day * 200);

        expect(events.expiring, [second]);
        expect(events.expired, [second]);
        unawaited(manager.dispose());
      }, initialTime: _start);
    });
  });

  group('the device clock moves during a wait', () {
    /// Runs [body] with a clock that [moveClock] shifts, while the timers keep
    /// counting only the time that `elapse` passes.
    void withMovingClock(
      void Function(
        FakeAsync async,
        void Function(Duration) moveClock,
        List<OidcToken> expired,
      )
      body,
    ) {
      fakeAsync((async) {
        final elapsed = async.getClock(_start);
        var offset = Duration.zero;
        withClock(Clock(() => elapsed.now().add(offset)), () {
          final manager = _manager();
          final events = _record(manager);
          manager.load(_token(_day * 60));
          body(async, (by) => offset += by, events.expired);
          unawaited(manager.dispose());
        });
      }, initialTime: _start);
    }

    test('forward, as after sleep: the next step ends the wait', () {
      withMovingClock((async, moveClock, expired) {
        moveClock(_day * 59);
        async.elapse(_day * 24);

        expect(expired, hasLength(1));
      });
    });

    test('back: the wait grows by the same amount', () {
      withMovingClock((async, moveClock, expired) {
        moveClock(_day * -10);
        async.elapse(_day * 69);
        expect(expired, isEmpty);

        async.elapse(_day);
        expect(expired, hasLength(1));
      });
    });
  });

  group('a user manager with a 45 day token on start', () {
    for (final refreshToken in ['rt', null]) {
      final kind = refreshToken == null ? 'without' : 'with';
      test(
        '$kind a refresh token keeps the user and asks for no token',
        () async {
          var tokenRequests = 0;
          final signingKey = JsonWebKey.generate('ES256');
          final now = clock.now();
          final seconds = now.millisecondsSinceEpoch ~/ 1000;
          final idToken =
              (JsonWebSignatureBuilder()
                    ..jsonContent = {
                      'iss': 'https://op.example.com',
                      'sub': 'user-1',
                      'aud': 'client-1',
                      'iat': seconds,
                      'exp': seconds + (_day * 60).inSeconds,
                    }
                    ..addRecipient(signingKey, algorithm: 'ES256'))
                  .build()
                  .toCompactSerialization();
          final store = OidcMemoryStore();
          await store.init();
          await store.set(
            OidcStoreNamespace.secureTokens,
            key: OidcConstants_Store.currentToken,
            value: jsonEncode(
              OidcToken(
                creationTime: now.toUtc(),
                idToken: idToken,
                accessToken: 'at',
                refreshToken: refreshToken,
                tokenType: 'Bearer',
                expiresIn: _day * 45,
              ).toJson(),
            ),
          );
          final manager = _Manager(
            discoveryDocument: OidcProviderMetadata.fromJson({
              'issuer': 'https://op.example.com',
              'authorization_endpoint': 'https://op.example.com/authorize',
              'token_endpoint': 'https://op.example.com/token',
            }),
            clientCredentials: const OidcClientAuthentication.none(
              clientId: 'client-1',
            ),
            store: store,
            httpClient: MockClient((request) async {
              tokenRequests++;
              return http.Response('{"error":"invalid_grant"}', 400);
            }),
            keyStore: JsonWebKeyStore()..addKey(signingKey),
            settings: OidcUserManagerSettings(
              redirectUri: Uri.parse('https://app.example.com/redirect.html'),
              userInfoSettings: const OidcUserInfoSettings(
                sendUserInfoRequest: false,
              ),
            ),
          );
          addTearDown(manager.dispose);

          await manager.init();
          await Future<void>.delayed(const Duration(seconds: 2));

          expect(tokenRequests, 0);
          expect(manager.currentUser, isNotNull);
        },
      );
    }
  });
}

class _Manager extends OidcUserManagerBase {
  _Manager({
    required super.discoveryDocument,
    required super.clientCredentials,
    required super.store,
    required super.settings,
    super.httpClient,
    super.keyStore,
  });

  @override
  bool get isWeb => true;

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
