import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:oidc/oidc.dart';
import 'package:plugin_platform_interface/plugin_platform_interface.dart';

// OidcUserManager is the caller for every Flutter platform (Android, iOS,
// macOS, Windows, Linux, web). It takes the raw redirect from the platform
// and verifies a JARM `response` JWT itself. A platform that implements only
// the older getAuthorizationResponse keeps working unchanged.

const _issuer = 'https://op.example.com';
const _clientId = 'client-1';
final _opKey = JsonWebKey.generate('RS256');

int _epoch(Duration fromNow) =>
    DateTime.now().add(fromNow).millisecondsSinceEpoch ~/ 1000;

String _sign(Map<String, dynamic> claims) =>
    (JsonWebSignatureBuilder()
          ..jsonContent = claims
          ..addRecipient(_opKey, algorithm: 'RS256'))
        .build()
        .toCompactSerialization();

/// The header and signature of [jwt] around a payload with another code.
String _tamper(String jwt) {
  final parts = jwt.split('.');
  final claims =
      json.decode(utf8.decode(base64Url.decode(base64Url.normalize(parts[1]))))
          as Map<String, dynamic>;
  claims['code'] = 'forged';
  final payload = base64Url
      .encode(utf8.encode(json.encode(claims)))
      .replaceAll('=', '');
  return '${parts[0]}.$payload.${parts[2]}';
}

/// Shared by both fakes: the stubs every platform needs.
mixin _Stubs on OidcPlatform {
  @override
  Map<String, dynamic> prepareForRedirectFlow(
    OidcPlatformSpecificOptions options,
  ) => const {};

  @override
  Future<OidcEndSessionResponse?> getEndSessionResponse(
    OidcProviderMetadata metadata,
    OidcEndSessionRequest request,
    OidcPlatformSpecificOptions options,
    Map<String, dynamic> preparationResult,
  ) async => null;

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

/// A platform from this repo: it returns the raw redirect.
class _RawPlatform extends OidcPlatform
    with MockPlatformInterfaceMixin, _Stubs {
  _RawPlatform(this.redirectFor);

  final Uri Function(OidcAuthorizeRequest request) redirectFor;
  int legacyCalls = 0;

  @override
  Future<OidcAuthorizeRedirect?> getAuthorizationRedirect(
    OidcProviderMetadata metadata,
    OidcAuthorizeRequest request,
    OidcPlatformSpecificOptions options,
    Map<String, dynamic> preparationResult,
  ) async => OidcAuthorizeRedirect.uri(redirectFor(request));

  @override
  Future<OidcAuthorizeResponse?> getAuthorizationResponse(
    OidcProviderMetadata metadata,
    OidcAuthorizeRequest request,
    OidcPlatformSpecificOptions options,
    Map<String, dynamic> preparationResult,
  ) async {
    legacyCalls++;
    return null;
  }
}

/// A third-party platform written before getAuthorizationRedirect existed.
class _LegacyPlatform extends OidcPlatform
    with MockPlatformInterfaceMixin, _Stubs {
  _LegacyPlatform(this.redirectFor);

  final Uri Function(OidcAuthorizeRequest request) redirectFor;

  @override
  Future<OidcAuthorizeResponse?> getAuthorizationResponse(
    OidcProviderMetadata metadata,
    OidcAuthorizeRequest request,
    OidcPlatformSpecificOptions options,
    Map<String, dynamic> preparationResult,
  ) => OidcEndpoints.parseAuthorizeResponse(
    responseUri: redirectFor(request),
    overrides: {
      OidcConstants_AuthParameters.redirectUri: request.redirectUri.toString(),
    },
  );
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  late List<http.Request> tokenRequests;
  String? nonce;

  final op = MockClient((request) async {
    if (request.url.path != '/token') {
      return http.Response('not found', 404);
    }
    tokenRequests.add(request);
    return http.Response(
      jsonEncode({
        'access_token': 'at',
        'token_type': 'Bearer',
        'expires_in': 3600,
        'id_token': _sign({
          'iss': _issuer,
          'sub': 'user-1',
          'aud': _clientId,
          'exp': _epoch(const Duration(hours: 1)),
          'iat': _epoch(Duration.zero),
          if (nonce != null) 'nonce': nonce,
        }),
      }),
      200,
      headers: {'content-type': 'application/json'},
    );
  });

  setUp(() {
    tokenRequests = [];
    nonce = null;
  });

  Future<OidcUserManager> managerOn(OidcPlatform platform) async {
    OidcPlatform.instance = platform;
    final m = OidcUserManager(
      discoveryDocument: OidcProviderMetadata.fromJson({
        'issuer': _issuer,
        'authorization_endpoint': '$_issuer/authorize',
        'token_endpoint': '$_issuer/token',
        'id_token_signing_alg_values_supported': ['RS256'],
      }),
      clientCredentials: const OidcClientAuthentication.none(
        clientId: _clientId,
      ),
      store: OidcMemoryStore(),
      settings: OidcUserManagerSettings(
        redirectUri: Uri.parse('com.example.app://cb'),
        userInfoSettings: const OidcUserInfoSettings(
          sendUserInfoRequest: false,
        ),
      ),
      httpClient: op,
      keyStore: JsonWebKeyStore()..addKey(_opKey),
    );
    await m.init();
    addTearDown(m.dispose);
    return m;
  }

  Uri jarmRedirect(OidcAuthorizeRequest request, {bool tamper = false}) {
    nonce = request.nonce;
    final jwt = _sign({
      'iss': _issuer,
      'aud': _clientId,
      'exp': _epoch(const Duration(minutes: 5)),
      'code': 'jarm-code',
      'state': request.state,
    });
    return Uri.parse(
      'com.example.app://cb',
    ).replace(queryParameters: {'response': tamper ? _tamper(jwt) : jwt});
  }

  test('a JARM sign-in is verified and the inner code exchanged', () async {
    final platform = _RawPlatform(jarmRedirect);
    final m = await managerOn(platform);
    final user = await m.loginAuthorizationCodeFlow();
    expect(user, isNotNull);
    expect(user!.claims.subject, 'user-1');
    expect(tokenRequests.single.bodyFields['code'], 'jarm-code');
    expect(platform.legacyCalls, 0);
  });

  test(
    'a tampered JARM response is rejected and no code is exchanged',
    () async {
      final m = await managerOn(
        _RawPlatform((request) => jarmRedirect(request, tamper: true)),
      );
      await expectLater(
        m.loginAuthorizationCodeFlow(),
        throwsA(isA<OidcException>()),
      );
      expect(tokenRequests, isEmpty);
      expect(m.currentUser, isNull);
    },
  );

  group('a platform that implements only getAuthorizationResponse', () {
    test('signs in as before', () async {
      final m = await managerOn(
        _LegacyPlatform((request) {
          nonce = request.nonce;
          return Uri.parse('com.example.app://cb').replace(
            queryParameters: {'code': 'legacy-code', 'state': request.state},
          );
        }),
      );
      final user = await m.loginAuthorizationCodeFlow();
      expect(user, isNotNull);
      final body = tokenRequests.single.bodyFields;
      expect(body['code'], 'legacy-code');
      expect(body['redirect_uri'], 'com.example.app://cb');
    });

    test('still fails closed on a JARM response', () async {
      final m = await managerOn(_LegacyPlatform(jarmRedirect));
      await expectLater(
        m.loginAuthorizationCodeFlow(),
        throwsA(isA<OidcException>()),
      );
      expect(tokenRequests, isEmpty);
    });
  });

  test('getPlatformAuthorizationRedirect wraps a non-Oidc platform error', () {
    OidcPlatform.instance = _ThrowingPlatform();
    expect(
      OidcFlutter.getPlatformAuthorizationRedirect(
        metadata: OidcProviderMetadata.fromJson(const {}),
        request: OidcAuthorizeRequest(
          responseType: const ['code'],
          clientId: _clientId,
          redirectUri: Uri.parse('com.example.app://cb'),
          scope: const ['openid'],
        ),
      ),
      throwsA(
        isA<OidcException>()
            .having((e) => e.message, 'message', 'Failed to authorize user')
            .having((e) => e.internalException, 'cause', isA<StateError>()),
      ),
    );
  });
}

class _ThrowingPlatform extends OidcPlatform
    with MockPlatformInterfaceMixin, _Stubs {
  @override
  Future<OidcAuthorizeResponse?> getAuthorizationResponse(
    OidcProviderMetadata metadata,
    OidcAuthorizeRequest request,
    OidcPlatformSpecificOptions options,
    Map<String, dynamic> preparationResult,
  ) => throw StateError('boom');
}
