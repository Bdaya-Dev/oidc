@TestOn('browser')
library;

import 'dart:async';
import 'dart:convert';
import 'dart:js_interop';

import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:jose_plus/jose.dart';
import 'package:oidc_core/oidc_core.dart';
import 'package:oidc_web_core/oidc_web_core.dart';
import 'package:test/test.dart';
import 'package:web/web.dart' as web;

// JARM on web with a `state`: a JARM redirect carries `state` only inside the
// `response` JWT, so the web layer matches the redirect to its flow by that
// claim, read unverified. It is a lookup key only: the redirect carries it as
// `expectedState`, and the verified `state` must equal it.

const _issuer = 'https://op.example.com';
const _clientId = 'client-1';

// An HMAC key keeps signing fast under dart2js.
final _opKey = JsonWebKey.fromJson({
  'kty': 'oct',
  'k': base64Url
      .encode(utf8.encode('jarm-web-flow-test-secret-0123456789abcdef'))
      .replaceAll('=', ''),
})!;

int _epoch(Duration fromNow) =>
    DateTime.now().add(fromNow).millisecondsSinceEpoch ~/ 1000;

String _sign(Map<String, dynamic> claims) =>
    (JsonWebSignatureBuilder()
          ..jsonContent = claims
          ..addRecipient(_opKey, algorithm: 'HS256'))
        .build()
        .toCompactSerialization();

Map<String, dynamic> _jarmClaims(String? state, {String code = 'jarm-code'}) =>
    {
      'iss': _issuer,
      'aud': _clientId,
      'exp': _epoch(const Duration(minutes: 5)),
      'code': code,
      'state': ?state,
    };

/// [jwt] with its payload replaced by [claims], keeping header and signature.
String _withPayload(String jwt, Map<String, dynamic> claims) {
  final parts = jwt.split('.');
  final payload = base64Url
      .encode(utf8.encode(json.encode(claims)))
      .replaceAll('=', '');
  return '${parts[0]}.$payload.${parts[2]}';
}

Future<OidcAuthorizeResponse> _verify(
  OidcAuthorizeRedirect redirect, {
  String? requestedResponseMode,
}) => redirect.resolve(
  keyStore: JsonWebKeyStore()..addKey(_opKey),
  allowedAlgorithms: const ['HS256'],
  expectedAudience: _clientId,
  requestedResponseMode: requestedResponseMode,
);

OidcPlatformSpecificOptions_Web _hidden(
  String channel, {
  Duration timeout = const Duration(seconds: 8),
}) => OidcPlatformSpecificOptions_Web(
  navigationMode: OidcPlatformSpecificOptions_Web_NavigationMode.hiddenIFrame,
  broadcastChannel: channel,
  hiddenIframeTimeout: timeout,
);

void _post(String channel, String uri) {
  final poster = web.BroadcastChannel(channel);
  try {
    poster.postMessage(
      jsonEncode({'v': 2, 'type': 'redirect', 'uri': uri}).toJS,
    );
  } finally {
    poster.close();
  }
}

void main() {
  const core = OidcWebCore();
  final metadata = OidcProviderMetadata.fromJson(const {
    'issuer': _issuer,
    'authorization_endpoint': '$_issuer/authorize',
  });

  OidcAuthorizeRequest request(String state, {String? responseMode}) =>
      OidcAuthorizeRequest(
        responseType: const ['code'],
        clientId: _clientId,
        redirectUri: Uri.parse('https://app.example.com/cb'),
        scope: const ['openid'],
        state: state,
        prompt: const ['none'],
        responseMode: responseMode,
      );

  group('OidcWebCore matches a JARM redirect by the JWT state', () {
    for (final (mode, location) in [
      (null, 'query'),
      ('jwt', 'query'),
      ('query.jwt', 'query'),
      ('fragment.jwt', 'fragment'),
    ]) {
      test('response_mode=$mode: the flow gets it and it verifies', () async {
        final channel = 'jarm-flow-${mode ?? 'none'}';
        final future = core.getAuthorizationRedirect(
          metadata,
          request('st-$mode', responseMode: mode),
          _hidden(channel),
          const {},
        );
        await Future<void>.delayed(Duration.zero);
        final jwt = _sign(_jarmClaims('st-$mode'));
        _post(
          channel,
          location == 'query'
              ? 'https://app.example.com/cb?response=$jwt'
              : 'https://app.example.com/cb#response=$jwt',
        );
        final redirect = await future.timeout(const Duration(seconds: 8));
        expect(
          redirect,
          isA<OidcAuthorizeRedirectUri>().having(
            (r) => r.expectedState,
            'expectedState',
            'st-$mode',
          ),
        );
        final response = await _verify(redirect!, requestedResponseMode: mode);
        expect(response.code, 'jarm-code');
        expect(response.state, 'st-$mode');
      });
    }

    test('a JWT for another flow is not delivered to this one', () async {
      const channel = 'jarm-other-flow';
      final future = core.getAuthorizationRedirect(
        metadata,
        request('st-mine'),
        _hidden(channel, timeout: const Duration(milliseconds: 600)),
        const {},
      );
      await Future<void>.delayed(Duration.zero);
      _post(
        channel,
        'https://app.example.com/cb?response=${_sign(_jarmClaims('st-other'))}',
      );
      // Ignored: the hidden iframe times out with no response.
      expect(await future, isNull);
    });

    test('a forged state that points at this flow is routed here, then '
        'refused when the signature is checked', () async {
      const channel = 'jarm-forged-state';
      final future = core.getAuthorizationRedirect(
        metadata,
        request('st-victim'),
        _hidden(channel),
        const {},
      );
      await Future<void>.delayed(Duration.zero);
      // A JWT the OP really signed for another flow, with its payload
      // rewritten to claim this flow's state.
      final forged = _withPayload(
        _sign(_jarmClaims('st-attacker', code: 'attacker-code')),
        _jarmClaims('st-victim', code: 'attacker-code'),
      );
      _post(channel, 'https://app.example.com/cb?response=$forged');
      final redirect = await future.timeout(const Duration(seconds: 8));
      expect(
        (redirect! as OidcAuthorizeRedirectUri).expectedState,
        'st-victim',
      );
      await expectLater(_verify(redirect), throwsA(isA<OidcException>()));
    });

    // A forged JWT claiming the victim's state in the query, next to a JWT
    // the OP signed for another flow in the fragment. The listener routes it
    // to the victim; whichever location the mode reads, it is refused.
    for (final mode in ['fragment.jwt', 'jwt', 'query.jwt']) {
      test('response_mode=$mode: a forged query JWT next to a signed fragment '
          'JWT of another flow is refused', () async {
        final channel = 'jarm-decoy-$mode';
        final future = core.getAuthorizationRedirect(
          metadata,
          request('st-victim', responseMode: mode),
          _hidden(channel),
          const {},
        );
        await Future<void>.delayed(Duration.zero);
        final forged = _withPayload(
          _sign(_jarmClaims('st-a', code: 'forged-code')),
          _jarmClaims('st-victim', code: 'forged-code'),
        );
        final signedForA = _sign(_jarmClaims('st-a', code: 'a-code'));
        _post(
          channel,
          'https://app.example.com/cb?response=$forged#response=$signedForA',
        );
        final redirect = await future.timeout(const Duration(seconds: 8));
        expect(redirect, isNotNull, reason: 'routed by the forged state');
        await expectLater(
          _verify(redirect!, requestedResponseMode: mode),
          throwsA(isA<OidcException>()),
        );
      });
    }

    test('a verified state that differs from the lookup key is refused', () {
      // Signed for st-b, but matched to the flow of st-a.
      final redirect = OidcAuthorizeRedirect.uri(
        Uri.parse(
          'https://app.example.com/cb?response=${_sign(_jarmClaims('st-b'))}',
        ),
        expectedState: 'st-a',
      );
      expect(
        _verify(redirect),
        throwsA(
          isA<OidcException>().having(
            (e) => e.message,
            'message',
            contains('does not match'),
          ),
        ),
      );
    });
  });

  group('OidcUserManagerWeb', () {
    test('a JARM sign-in with response_mode=jwt completes', () async {
      String? nonce;
      final tokenRequests = <http.Request>[];
      final op = MockClient((req) async {
        if (req.url.path != '/token') {
          return http.Response('not found', 404);
        }
        tokenRequests.add(req);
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
              'nonce': ?nonce,
            }),
          }),
          200,
          headers: {'content-type': 'application/json'},
        );
      });
      final manager = OidcUserManagerWeb(
        discoveryDocument: OidcProviderMetadata.fromJson({
          'issuer': _issuer,
          'authorization_endpoint': '$_issuer/authorize',
          'token_endpoint': '$_issuer/token',
          'id_token_signing_alg_values_supported': ['HS256'],
        }),
        clientCredentials: const OidcClientAuthentication.none(
          clientId: _clientId,
        ),
        store: OidcMemoryStore(),
        settings: OidcUserManagerSettings(
          redirectUri: Uri.parse('https://app.example.com/cb'),
          userInfoSettings: const OidcUserInfoSettings(
            sendUserInfoRequest: false,
          ),
        ),
        httpClient: op,
        keyStore: JsonWebKeyStore()..addKey(_opKey),
      );
      await manager.init();
      addTearDown(manager.dispose);

      const channel = 'jarm-manager';
      final login = manager.loginAuthorizationCodeFlow(
        promptOverride: const ['none'],
        extraParameters: const {'response_mode': 'jwt'},
        options: const OidcPlatformSpecificOptions(
          web: OidcPlatformSpecificOptions_Web(
            navigationMode:
                OidcPlatformSpecificOptions_Web_NavigationMode.hiddenIFrame,
            broadcastChannel: channel,
            hiddenIframeTimeout: Duration(seconds: 8),
          ),
        ),
      );

      // The authorization request is in the hidden iframe's src.
      web.HTMLIFrameElement? iframe;
      for (var i = 0; i < 100 && iframe == null; i++) {
        await Future<void>.delayed(const Duration(milliseconds: 20));
        iframe =
            web.document.querySelector('iframe[id^="oidc-redirect-iframe-"]')
                as web.HTMLIFrameElement?;
      }
      final authorize = Uri.parse(iframe!.src);
      expect(authorize.queryParameters['response_mode'], 'jwt');
      final state = authorize.queryParameters['state']!;
      nonce = authorize.queryParameters['nonce'];

      _post(
        channel,
        'https://app.example.com/cb?response=${_sign(_jarmClaims(state))}',
      );
      final user = await login.timeout(const Duration(seconds: 10));
      expect(user, isNotNull);
      expect(user!.claims.subject, 'user-1');
      expect(tokenRequests.single.bodyFields['code'], 'jarm-code');
    });
  });
}
