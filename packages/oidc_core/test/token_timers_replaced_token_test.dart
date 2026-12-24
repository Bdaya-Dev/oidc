// ignore_for_file: cascade_invocations
@TestOn('vm')
library;

// The token expiry timers must belong to the current token only.
//
// `listenToTokenRefreshIfSupported` returned early for a token without
// `expires_in` and never touched the timers, so the previous token's
// `expiring` / `expired` timers kept running. They then refreshed, emitted
// expiry events and could forget the user on behalf of a token that had
// already been replaced.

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

Future<OidcUser> _user(String accessToken, {Duration? expiresIn}) =>
    OidcUser.fromIdToken(
      token: OidcToken(
        creationTime: clock.now(),
        idToken: _signIdToken(),
        accessToken: accessToken,
        refreshToken: 'rt-$accessToken',
        tokenType: 'Bearer',
        expiresIn: expiresIn,
      ),
    );

class _Harness {
  _Harness(FakeAsync async) {
    final client = MockClient((req) async {
      if (req.url.path.endsWith('/token')) {
        refreshRequests.add(req.bodyFields['refresh_token'] ?? '<none>');
        return http.Response(
          jsonEncode({
            'access_token': 'at-refreshed',
            'token_type': 'Bearer',
            'expires_in': 3600,
            'refresh_token': 'rt-refreshed',
          }),
          200,
          headers: const {'content-type': 'application/json'},
        );
      }
      return http.Response('{}', 404);
    });
    manager = _TestManager(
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
        userInfoSettings: const OidcUserInfoSettings(
          sendUserInfoRequest: false,
        ),
      ),
    );
    var ready = false;
    unawaited(manager.init().then((_) => ready = true));
    async.flushMicrotasks();
    expect(ready, isTrue, reason: 'init() settles in microtasks');
    manager.events().listen(events.add);
  }

  late final _TestManager manager;
  final events = <OidcEvent>[];

  /// The refresh token of every request the token endpoint received.
  final refreshRequests = <String>[];

  /// The access token each expiring or expired event was emitted for.
  List<String> get expiryEvents => [
    for (final e in events)
      if (e is OidcTokenExpiringEvent)
        'expiring:${e.currentToken.accessToken}'
      else if (e is OidcTokenExpiredEvent)
        'expired:${e.currentToken.accessToken}',
  ];
}

void main() {
  test('a refreshed token without expires_in cancels the old token timers', () {
    fakeAsync((async) {
      final h = _Harness(async);
      late OidcUser a;
      late OidcUser b;
      unawaited(
        _user('at-A', expiresIn: const Duration(seconds: 60)).then(
          (u) => a = u,
        ),
      );
      unawaited(_user('at-B').then((u) => b = u));
      async.flushMicrotasks();

      h.manager.seed(a);
      async.flushMicrotasks();
      h.manager.seed(b);
      async.flushMicrotasks();

      async.elapse(const Duration(minutes: 2));
      async.flushMicrotasks();

      expect(
        h.expiryEvents,
        isEmpty,
        reason: 'no expiry event may be emitted for the replaced token A',
      );
      expect(
        h.refreshRequests,
        isEmpty,
        reason: 'the replaced token A must not be refreshed',
      );
      expect(h.manager.currentUser?.token.accessToken, 'at-B');
      expect(h.manager.currentUser?.token.refreshToken, 'rt-at-B');
    });
  });

  test(
    'a token without expires_in followed by one with it arms the timers',
    () {
      fakeAsync((async) {
        final h = _Harness(async);
        late OidcUser b;
        unawaited(_user('at-B').then((u) => b = u));
        async.flushMicrotasks();

        h.manager.seed(b);
        async.flushMicrotasks();
        async.elapse(const Duration(minutes: 2));
        async.flushMicrotasks();
        expect(h.expiryEvents, isEmpty, reason: 'B has no expiry');
        expect(h.refreshRequests, isEmpty);

        // Issued only now, so its 60 s lifetime starts at this point.
        late OidcUser a;
        unawaited(
          _user('at-A', expiresIn: const Duration(seconds: 60)).then(
            (u) => a = u,
          ),
        );
        async.flushMicrotasks();
        h.manager.seed(a);
        async.flushMicrotasks();
        async.elapse(const Duration(seconds: 29));
        async.flushMicrotasks();
        expect(h.expiryEvents, isEmpty, reason: 'not yet at the expiring time');

        async.elapse(const Duration(seconds: 2));
        async.flushMicrotasks();
        expect(
          h.expiryEvents.first,
          'expiring:at-A',
          reason: 'the new token A arms its own expiring timer',
        );
        expect(h.refreshRequests, ['rt-at-A']);
      });
    },
  );
}
