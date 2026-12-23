import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:jose_plus/jose.dart';
import 'package:mason_logger/mason_logger.dart';
import 'package:mocktail/mocktail.dart';
import 'package:oidc_cli/src/cli_user_manager.dart';
import 'package:oidc_core/oidc_core.dart';
import 'package:test/test.dart';

// JARM (response_mode=jwt) through CliUserManager: a real sign-in through its
// loopback listener, with the manager verifying the `response` JWT. The
// production printFunction opens the OS browser, so the subclass below swaps
// it for a fake browser (see the note atop cli_user_manager_test.dart).

class _MockLogger extends Mock implements Logger {}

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

/// [CliUserManager] with the browser replaced by [browser].
class _TestCliManager extends CliUserManager {
  _TestCliManager({required this.browser, required super.httpClient})
    : super(
        cliLogger: _MockLogger(),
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
          redirectUri: Uri.parse('http://127.0.0.1:0/cb'),
          userInfoSettings: const OidcUserInfoSettings(
            sendUserInfoRequest: false,
          ),
        ),
        keyStore: JsonWebKeyStore()..addKey(_opKey),
      );

  final Future<void> Function(Uri) browser;

  @override
  Future<Uri?> startListenerAndGetUri({
    required Uri originalRedirectUri,
    required String redirectUriKey,
    required Uri endpoint,
    required Map<String, dynamic> requestParameters,
    required String logRequestDesc,
    required Completer<Uri> actualRedirectUriCompleter,
    required Future<void> Function(Uri) printFunction,
    OidcPlatformSpecificOptions options = const OidcPlatformSpecificOptions(),
  }) => super.startListenerAndGetUri(
    originalRedirectUri: originalRedirectUri,
    redirectUriKey: redirectUriKey,
    endpoint: endpoint,
    requestParameters: requestParameters,
    logRequestDesc: logRequestDesc,
    actualRedirectUriCompleter: actualRedirectUriCompleter,
    printFunction: browser,
    options: options,
  );
}

void main() {
  late List<http.Request> tokenRequests;
  String? nonce;
  String? boundRedirectUri;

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
    boundRedirectUri = null;
  });

  Future<void> Function(Uri) browser({bool tamper = false}) => (url) async {
    nonce = url.queryParameters['nonce'];
    boundRedirectUri = url.queryParameters['redirect_uri'];
    final jwt = _sign({
      'iss': _issuer,
      'aud': _clientId,
      'exp': _epoch(const Duration(minutes: 5)),
      'code': 'jarm-code',
      'state': url.queryParameters['state'],
    });
    // Answer after the listener starts waiting, as a real browser would.
    unawaited(
      Future(() async {
        final client = HttpClient();
        try {
          final callback = Uri.parse(
            boundRedirectUri!,
          ).replace(queryParameters: {'response': tamper ? _tamper(jwt) : jwt});
          await (await client.getUrl(callback)).close();
        } finally {
          client.close(force: true);
        }
      }),
    );
  };

  Future<_TestCliManager> manager(Future<void> Function(Uri) browser) async {
    final m = _TestCliManager(browser: browser, httpClient: op);
    await m.init();
    addTearDown(m.dispose);
    return m;
  }

  test('a JARM sign-in is verified and the inner code exchanged with the '
      'bound redirect_uri', () async {
    final m = await manager(browser());
    final user = await m.loginAuthorizationCodeFlow();
    expect(user, isNotNull);
    expect(user!.claims.subject, 'user-1');
    final body = tokenRequests.single.bodyFields;
    expect(body['code'], 'jarm-code');
    expect(body['redirect_uri'], boundRedirectUri);
  });

  test(
    'a tampered JARM response is rejected and no code is exchanged',
    () async {
      final m = await manager(browser(tamper: true));
      await expectLater(
        m.loginAuthorizationCodeFlow(),
        throwsA(isA<OidcException>()),
      );
      expect(tokenRequests, isEmpty);
      expect(m.currentUser, isNull);
    },
  );

  test('getAuthorizationResponse (no key store) still refuses a JARM '
      'response', () async {
    final m = await manager(browser());
    await expectLater(
      m.getAuthorizationResponse(
        m.discoveryDocument,
        OidcAuthorizeRequest(
          responseType: const ['code'],
          clientId: _clientId,
          redirectUri: Uri.parse('http://127.0.0.1:0/cb'),
          scope: const ['openid'],
          state: 'state-1',
        ),
        const OidcPlatformSpecificOptions(),
        const {},
      ),
      throwsA(isA<OidcException>()),
    );
  });
}
