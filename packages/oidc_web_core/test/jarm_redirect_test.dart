@TestOn('browser')
library;

import 'dart:async';
import 'dart:convert';
import 'dart:js_interop';

import 'package:jose_plus/jose.dart';
import 'package:oidc_core/oidc_core.dart';
import 'package:oidc_web_core/oidc_web_core.dart';
import 'package:test/test.dart';
import 'package:web/web.dart' as web;

// JARM (response_mode=jwt) on web: the redirect comes back raw with the
// `response` JWT intact, it verifies against the provider keys the way the
// user manager does it, and the redirect page is acknowledged only after that
// verification (ok, or error for a tampered JWT).
//
// The requests here carry no `state`, so no flow lookup happens;
// jarm_web_flow_test.dart covers matching by the JWT's `state`.

const _issuer = 'https://op.example.com';
const _clientId = 'client-1';

// An HMAC key keeps signing fast under dart2js.
final _opKey = JsonWebKey.fromJson({
  'kty': 'oct',
  'k': base64Url
      .encode(utf8.encode('jarm-web-test-secret-0123456789abcdef'))
      .replaceAll('=', ''),
})!;

String _jarm({String code = 'jarm-code'}) =>
    (JsonWebSignatureBuilder()
          ..jsonContent = {
            'iss': _issuer,
            'aud': _clientId,
            'exp':
                DateTime.now()
                    .add(const Duration(minutes: 5))
                    .millisecondsSinceEpoch ~/
                1000,
            'code': code,
          }
          ..addRecipient(_opKey, algorithm: 'HS256'))
        .build()
        .toCompactSerialization();

/// The header and signature of [jwt] around a payload with another code.
String _tampered(String jwt) {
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

Future<OidcAuthorizeResponse> _verify(OidcAuthorizeRedirect redirect) =>
    redirect.resolve(
      keyStore: JsonWebKeyStore()..addKey(_opKey),
      allowedAlgorithms: const ['HS256'],
      expectedAudience: _clientId,
    );

/// Records the `ack` envelopes posted on [channelName].
({List<String> statuses, web.BroadcastChannel channel}) _ackSink(
  String channelName,
) {
  final statuses = <String>[];
  final channel = web.BroadcastChannel(channelName)
    ..onmessage = ((web.MessageEvent event) {
      final data = event.data;
      if (!data.isA<JSString>()) {
        return;
      }
      try {
        final decoded = jsonDecode((data! as JSString).toDart);
        if (decoded is Map && decoded['type'] == 'ack') {
          statuses.add(decoded['status'] as String);
        }
      } on FormatException {
        return;
      }
    }).toJS;
  return (statuses: statuses, channel: channel);
}

void main() {
  const core = OidcWebCore();
  final metadata = OidcProviderMetadata.fromJson(const {
    'issuer': _issuer,
    'authorization_endpoint': '$_issuer/authorize',
  });
  final request = OidcAuthorizeRequest(
    responseType: const ['code'],
    clientId: _clientId,
    redirectUri: Uri.parse('https://app.example.com/cb'),
    scope: const ['openid'],
    prompt: const ['none'],
  );

  /// Runs a hidden-iframe flow on [channelName] and delivers [jwt] as the
  /// redirect's JARM `response`.
  Future<OidcAuthorizeRedirect?> redirectFor(
    String channelName,
    String jwt,
  ) async {
    final future = core.getAuthorizationRedirect(
      metadata,
      request,
      OidcPlatformSpecificOptions_Web(
        navigationMode:
            OidcPlatformSpecificOptions_Web_NavigationMode.hiddenIFrame,
        broadcastChannel: channelName,
      ),
      const {},
    );
    await Future<void>.delayed(Duration.zero);
    final poster = web.BroadcastChannel(channelName);
    // ignore: unnecessary_lambdas
    addTearDown(() => poster.close());
    poster.postMessage(
      jsonEncode({
        'v': 2,
        'type': 'redirect',
        'uri': 'https://app.example.com/cb?response=$jwt',
      }).toJS,
    );
    return future.timeout(const Duration(seconds: 8));
  }

  test('returns the raw redirect with the response JWT intact, and does not '
      'acknowledge it before it is processed', () async {
    const channelName = 'jarm-raw';
    final sink = _ackSink(channelName);
    // ignore: unnecessary_lambdas
    addTearDown(() => sink.channel.close());

    final jwt = _jarm();
    final redirect = await redirectFor(channelName, jwt);
    expect(
      redirect,
      isA<OidcAuthorizeRedirectUri>().having(
        (r) => r.responseUri.queryParameters['response'],
        'response',
        jwt,
      ),
    );
    await Future<void>.delayed(const Duration(milliseconds: 200));
    expect(sink.statuses, isEmpty);
  });

  test('a JARM response verifies, then the page gets an ok ack', () async {
    const channelName = 'jarm-ok';
    final sink = _ackSink(channelName);
    // ignore: unnecessary_lambdas
    addTearDown(() => sink.channel.close());

    final redirect = await redirectFor(channelName, _jarm());
    final response = await _verify(redirect!);
    expect(response.code, 'jarm-code');
    await Future<void>.delayed(const Duration(milliseconds: 200));
    expect(sink.statuses, ['ok']);
  });

  test('a tampered JARM response is rejected, then the page gets an error '
      'ack', () async {
    const channelName = 'jarm-tampered';
    final sink = _ackSink(channelName);
    // ignore: unnecessary_lambdas
    addTearDown(() => sink.channel.close());

    final redirect = await redirectFor(channelName, _tampered(_jarm()));
    await expectLater(_verify(redirect!), throwsA(isA<OidcException>()));
    await Future<void>.delayed(const Duration(milliseconds: 200));
    expect(sink.statuses, ['error']);
  });

  test('getAuthorizationResponse (no key store) refuses a JARM response and '
      'sends an error ack', () async {
    const channelName = 'jarm-legacy';
    final sink = _ackSink(channelName);
    // ignore: unnecessary_lambdas
    addTearDown(() => sink.channel.close());

    final future = core.getAuthorizationResponse(
      metadata,
      request,
      const OidcPlatformSpecificOptions_Web(
        navigationMode:
            OidcPlatformSpecificOptions_Web_NavigationMode.hiddenIFrame,
        broadcastChannel: channelName,
      ),
      const {},
    );
    await Future<void>.delayed(Duration.zero);
    final poster = web.BroadcastChannel(channelName);
    // ignore: unnecessary_lambdas
    addTearDown(() => poster.close());
    poster.postMessage(
      jsonEncode({
        'v': 2,
        'type': 'redirect',
        'uri': 'https://app.example.com/cb?response=${_jarm()}',
      }).toJS,
    );
    await expectLater(
      future.timeout(const Duration(seconds: 8)),
      throwsA(isA<OidcException>()),
    );
    await Future<void>.delayed(const Duration(milliseconds: 200));
    expect(sink.statuses, ['error']);
  });
}
