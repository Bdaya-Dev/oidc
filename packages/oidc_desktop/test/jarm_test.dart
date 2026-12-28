import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:jose_plus/jose.dart';
import 'package:logging/logging.dart';
import 'package:oidc_core/oidc_core.dart';
import 'package:oidc_desktop/oidc_desktop.dart';
import 'package:oidc_platform_interface/oidc_platform_interface.dart';
import 'package:oidc_test_support/oidc_test_support.dart';

// JARM (response_mode=jwt) on Windows/Linux: a real sign-in through the
// loopback listener, with the user manager verifying the `response` JWT. No
// TestWidgetsFlutterBinding: its HttpOverrides would stop the fake browser
// reaching the real listener.

const _issuer = 'https://op.example.com';
const _clientId = 'client-1';
final _opKey = JsonWebKey.generate('RS256');

int _epoch(Duration fromNow) =>
    DateTime.now().add(fromNow).millisecondsSinceEpoch ~/ 1000;

String _sign(Map<String, dynamic> claims) => (JsonWebSignatureBuilder()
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
  final payload =
      base64Url.encode(utf8.encode(json.encode(claims))).replaceAll('=', '');
  return '${parts[0]}.$payload.${parts[2]}';
}

class _Desktop extends OidcPlatform with OidcDesktop {
  _Desktop(this.browser);

  final Future<bool> Function(Uri url) browser;

  @override
  OidcPlatformSpecificOptions_Native getNativeOptions(
    OidcPlatformSpecificOptions options,
  ) =>
      OidcPlatformSpecificOptions_Native(
        launchUrl: browser,
        flowTimeoutSeconds: 10,
      );

  @override
  Logger get logger => Logger('Oidc.JarmTest');
}

/// Calls the platform the way `OidcUserManager` does.
class _Manager extends OidcUserManagerBase {
  _Manager(
    this.platform, {
    required super.httpClient,
    String redirectUri = 'http://127.0.0.1:0/cb',
  }) : super(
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
            redirectUri: Uri.parse(redirectUri),
            userInfoSettings: const OidcUserInfoSettings(
              sendUserInfoRequest: false,
            ),
          ),
          keyStore: JsonWebKeyStore()..addKey(_opKey),
        );

  final OidcPlatform platform;

  @override
  Future<OidcAuthorizeRedirect?> getAuthorizationRedirect(
    OidcProviderMetadata metadata,
    OidcAuthorizeRequest request,
    OidcPlatformSpecificOptions options,
    Map<String, dynamic> preparationResult,
  ) =>
      platform.getAuthorizationRedirect(
        metadata,
        request,
        options,
        preparationResult,
      );

  @override
  Future<OidcAuthorizeResponse?> getAuthorizationResponse(
    OidcProviderMetadata metadata,
    OidcAuthorizeRequest request,
    OidcPlatformSpecificOptions options,
    Map<String, dynamic> preparationResult,
  ) =>
      platform.getAuthorizationResponse(
        metadata,
        request,
        options,
        preparationResult,
      );

  @override
  bool get isWeb => false;

  @override
  Future<OidcEndSessionResponse?> getEndSessionResponse(
    OidcProviderMetadata metadata,
    OidcEndSessionRequest request,
    OidcPlatformSpecificOptions options,
    Map<String, dynamic> preparationResult,
  ) async =>
      null;

  @override
  Map<String, dynamic> prepareForRedirectFlow(
    OidcPlatformSpecificOptions options,
  ) =>
      const {};

  @override
  Stream<OidcFrontChannelLogoutIncomingRequest>
      listenToFrontChannelLogoutRequests(
    Uri listenOn,
    OidcFrontChannelRequestListeningOptions options,
  ) =>
          const Stream.empty();

  @override
  Stream<OidcMonitorSessionResult> monitorSessionStatus({
    required Uri checkSessionIframe,
    required OidcMonitorSessionStatusRequest request,
  }) =>
      const Stream.empty();
}

void main() {
  late List<http.Request> tokenRequests;
  late String? nonce;
  late String? boundRedirectUri;
  // Nonces by code, for tests with more than one sign-in at a time.
  final nonces = <String, String>{};

  final op = MockClient((request) async {
    if (request.url.path != '/token') {
      return http.Response('not found', 404);
    }
    tokenRequests.add(request);
    final sentNonce = nonces[request.bodyFields['code']] ?? nonce;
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
          if (sentNonce != null) 'nonce': sentNonce,
        }),
      }),
      200,
      headers: {'content-type': 'application/json'},
    );
  });

  setUp(() {
    tokenRequests = [];
    nonce = null;
    boundRedirectUri = null;
  });

  /// A browser that comes back to the loopback redirect with a JARM
  /// `response` JWT built from the authorization request.
  Future<bool> Function(Uri) browser({bool tamper = false}) => (url) async {
        nonce = url.queryParameters['nonce'];
        boundRedirectUri = url.queryParameters['redirect_uri'];
        final jwt = _sign({
          'iss': _issuer,
          'aud': _clientId,
          'exp': _epoch(const Duration(minutes: 5)),
          'code': 'jarm-code',
          'state': url.queryParameters['state'],
        });
        final client = HttpClient();
        try {
          final callback = Uri.parse(
            boundRedirectUri!,
          ).replace(queryParameters: {'response': tamper ? _tamper(jwt) : jwt});
          await (await client.getUrl(callback)).close();
        } finally {
          client.close(force: true);
        }
        return true;
      };

  Future<_Manager> manager(Future<bool> Function(Uri) browser) async {
    final m = _Manager(_Desktop(browser), httpClient: op);
    await m.init();
    addTearDown(m.dispose);
    return m;
  }

  test(
      'a JARM sign-in is verified and the inner code exchanged with the '
      'bound redirect_uri', () async {
    final m = await manager(browser());
    final user = await m.loginAuthorizationCodeFlow();
    expect(user, isNotNull);
    expect(user!.claims.subject, 'user-1');
    final body = tokenRequests.single.bodyFields;
    expect(body['code'], 'jarm-code');
    expect(body['redirect_uri'], boundRedirectUri);
  });

  // Both wait on one port, and a JARM response has no `state` outside the
  // signed JWT.
  test('two managers on one fixed port each get their own JARM response',
      () async {
    final port = await freeLoopbackPort();
    Future<(_Manager, Future<OidcUser?>, Uri)> start() async {
      final opened = Completer<Uri>();
      final m = _Manager(
        _Desktop((url) async {
          opened.complete(url);
          return true;
        }),
        httpClient: op,
        redirectUri: 'http://127.0.0.1:$port/cb',
      );
      await m.init();
      addTearDown(m.dispose);
      final login = m.loginAuthorizationCodeFlow();
      unawaited(login.then<void>((_) {}, onError: (_) {}));
      return (m, login, await opened.future);
    }

    Future<void> answer(Uri url) async {
      final state = url.queryParameters['state']!;
      nonces['code-$state'] = url.queryParameters['nonce']!;
      final jwt = _sign({
        'iss': _issuer,
        'aud': _clientId,
        'exp': _epoch(const Duration(minutes: 5)),
        'code': 'code-$state',
        'state': state,
      });
      final client = HttpClient();
      try {
        final callback = Uri.parse(url.queryParameters['redirect_uri']!)
            .replace(queryParameters: {'response': jwt});
        await (await client.getUrl(callback)).close();
      } finally {
        client.close(force: true);
      }
    }

    final (first, firstLogin, firstUrl) = await start();
    final (second, secondLogin, secondUrl) = await start();

    await answer(secondUrl);
    expect(await secondLogin, isNotNull);
    expect(first.currentUser, isNull);
    await answer(firstUrl);
    expect(await firstLogin, isNotNull);
    expect(second.currentUser, isNotNull);
  });

  test('a tampered JARM response is rejected and no code is exchanged',
      () async {
    final m = await manager(browser(tamper: true));
    await expectLater(
      m.loginAuthorizationCodeFlow(),
      throwsA(isA<OidcException>()),
    );
    expect(tokenRequests, isEmpty);
    expect(m.currentUser, isNull);
  });

  test('the raw redirect keeps the response JWT intact', () async {
    final redirect = await _Desktop(browser()).getAuthorizationRedirect(
      OidcProviderMetadata.fromJson(const {
        'issuer': _issuer,
        'authorization_endpoint': '$_issuer/authorize',
      }),
      OidcAuthorizeRequest(
        responseType: const ['code'],
        clientId: _clientId,
        redirectUri: Uri.parse('http://127.0.0.1:0/cb'),
        scope: const ['openid'],
        state: 'state-1',
      ),
      const OidcPlatformSpecificOptions(),
      const {},
    );
    final raw = redirect! as OidcAuthorizeRedirectUri;
    final jwt = raw.responseUri.queryParameters['response']!;
    expect(jwt.split('.'), hasLength(3));
    expect(raw.overrides['redirect_uri'], boundRedirectUri);
  });
}
