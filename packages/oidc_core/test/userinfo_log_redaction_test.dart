@TestOn('vm')
library;

import 'dart:convert';

import 'package:clock/clock.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:jose_plus/jose.dart';
import 'package:logging/logging.dart';
import 'package:oidc_core/oidc_core.dart';
import 'package:test/test.dart';

/// The manager logged the whole UserInfo response at INFO. That response can
/// carry personal data and, under `_claim_sources` (OIDC Core §5.6.2), the
/// access tokens of distributed claim providers, and INFO is a level apps
/// commonly print or ship to a log service.
class _TestManager extends OidcUserManagerBase {
  _TestManager({
    required super.discoveryDocument,
    required super.clientCredentials,
    required super.store,
    required super.settings,
    super.httpClient,
    super.keyStore,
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

final _signingKey = JsonWebKey.generate('RS256');

String _signIdToken() =>
    (JsonWebSignatureBuilder()
          ..jsonContent = {
            'iss': 'https://op.example.com',
            'sub': 'user-1',
            'aud': 'client-1',
            'exp':
                clock
                    .now()
                    .add(const Duration(hours: 1))
                    .millisecondsSinceEpoch ~/
                1000,
            'iat': clock.now().millisecondsSinceEpoch ~/ 1000,
          }
          ..addRecipient(_signingKey, algorithm: 'RS256'))
        .build()
        .toCompactSerialization();

const _distributedToken = 'distributed-claims-secret-token';
const _email = 'pii-person@example.com';

void main() {
  test('the UserInfo response body never reaches the log', () async {
    final client = MockClient((req) async {
      if (req.url.path.endsWith('/token')) {
        return http.Response(
          jsonEncode({
            'access_token': 'new-access',
            'token_type': 'Bearer',
            'expires_in': 3600,
            'refresh_token': 'refresh-token-2',
            'id_token': _signIdToken(),
          }),
          200,
          headers: const {'content-type': 'application/json'},
        );
      }
      if (req.url.path.endsWith('/userinfo')) {
        return http.Response(
          jsonEncode({
            'sub': 'user-1',
            'email': _email,
            '_claim_names': {'credit_score': 'src1'},
            '_claim_sources': {
              'src1': {
                'endpoint': 'https://claims.example.com/claims',
                'access_token': _distributedToken,
              },
            },
          }),
          200,
          headers: const {'content-type': 'application/json'},
        );
      }
      return http.Response('{}', 404);
    });
    final manager = _TestManager(
      discoveryDocument: OidcProviderMetadata.fromJson({
        'issuer': 'https://op.example.com',
        'authorization_endpoint': 'https://op.example.com/authorize',
        'token_endpoint': 'https://op.example.com/token',
        'userinfo_endpoint': 'https://op.example.com/userinfo',
      }),
      clientCredentials: const OidcClientAuthentication.none(
        clientId: 'client-1',
      ),
      store: OidcMemoryStore(),
      httpClient: client,
      settings: OidcUserManagerSettings(
        redirectUri: Uri.parse('com.example.app://cb'),
        // Keeps `_claim_sources` in the response as the OP sent it, without
        // a second request to the claims provider.
        userInfoSettings: const OidcUserInfoSettings(
          followDistributedClaims: false,
        ),
      ),
      keyStore: JsonWebKeyStore()..addKey(_signingKey),
    );
    await manager.init();
    manager.seed(
      await OidcUser.fromIdToken(
        token: OidcToken(
          creationTime: clock.now(),
          idToken: _signIdToken(),
          accessToken: 'access-token-1',
          refreshToken: 'refresh-token-1',
          tokenType: 'Bearer',
        ),
      ),
    );

    final records = <LogRecord>[];
    final prevLevel = Logger.root.level;
    Logger.root.level = Level.ALL;
    final sub = Logger.root.onRecord.listen(records.add);
    try {
      final refreshed = await manager.refreshToken();
      // The refresh must reach and pass the UserInfo step, or this test
      // proves nothing about what that step logs.
      expect(refreshed, isNotNull);
    } finally {
      await sub.cancel();
      Logger.root.level = prevLevel;
    }

    final logged = records
        .map((r) => '${r.message} ${r.error ?? ''} ${r.stackTrace ?? ''}')
        .join('\n');
    expect(logged, isNot(contains(_distributedToken)));
    expect(logged, isNot(contains(_email)));
    expect(logged, isNot(contains('claims.example.com')));
    // The step still says it ran, by claim name only.
    expect(
      records.map((r) => r.message),
      contains(
        allOf(contains('UserInfo'), contains('email'), contains('sub')),
      ),
    );
  });
}
