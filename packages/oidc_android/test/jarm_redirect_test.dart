import 'dart:convert';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:jose_plus/jose.dart';
import 'package:oidc_android/oidc_android.dart';
import 'package:oidc_core/oidc_core.dart';
import 'package:oidc_platform_interface/oidc_platform_interface.dart';

// JARM (response_mode=jwt): the platform hands back the raw redirect with the
// `response` JWT intact, and it verifies against the provider keys the way
// the user manager does it. A tampered JWT is rejected.

const _hostApiPrefix =
    'dev.flutter.pigeon.oidc_platform_interface.OidcAndroidHostApi';
const _issuer = 'https://op.example.com';
const _clientId = 'client-1';

final _opKey = JsonWebKey.generate('RS256');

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
            'state': 'state-1',
          }
          ..addRecipient(_opKey, algorithm: 'RS256'))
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
      allowedAlgorithms: const ['RS256'],
      expectedAudience: _clientId,
    );

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  final messenger =
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
  const codec = OidcAndroidHostApi.pigeonChannelCodec;

  void nativeRedirectsTo(String url) {
    messenger.setMockMessageHandler('$_hostApiPrefix.authorize', (_) async {
      return codec.encodeMessage(<Object?>[url]);
    });
  }

  tearDown(
    () => messenger.setMockMessageHandler('$_hostApiPrefix.authorize', null),
  );

  final metadata = OidcProviderMetadata.fromJson(const {
    'issuer': _issuer,
    'authorization_endpoint': '$_issuer/authorize',
  });
  final request = OidcAuthorizeRequest(
    clientId: _clientId,
    redirectUri: Uri.parse('com.example.app://callback'),
    responseType: const ['code'],
    scope: const ['openid'],
    state: 'state-1',
  );

  Future<OidcAuthorizeRedirect?> redirectFor(String jwt) {
    nativeRedirectsTo('com.example.app://callback?response=$jwt');
    return OidcAndroid().getAuthorizationRedirect(
      metadata,
      request,
      const OidcPlatformSpecificOptions(),
      const {},
    );
  }

  test('returns the raw redirect with the response JWT intact', () async {
    final jwt = _jarm();
    final redirect = await redirectFor(jwt);
    expect(
      redirect,
      isA<OidcAuthorizeRedirectUri>()
          .having(
            (r) => r.responseUri.queryParameters['response'],
            'response',
            jwt,
          )
          .having(
            (r) => r.overrides['redirect_uri'],
            'redirect_uri override',
            'com.example.app://callback',
          ),
    );
  });

  test('a JARM response verifies with the provider keys', () async {
    final response = await _verify((await redirectFor(_jarm()))!);
    expect(response.code, 'jarm-code');
    expect(response.state, 'state-1');
  });

  test('a tampered JARM response is rejected', () async {
    final redirect = await redirectFor(_tampered(_jarm()));
    await expectLater(_verify(redirect!), throwsA(isA<OidcException>()));
  });

  test(
    'getAuthorizationResponse (no key store) still refuses a JARM response',
    () async {
      nativeRedirectsTo('com.example.app://callback?response=${_jarm()}');
      await expectLater(
        OidcAndroid().getAuthorizationResponse(
          metadata,
          request,
          const OidcPlatformSpecificOptions(),
          const {},
        ),
        throwsA(isA<OidcException>()),
      );
    },
  );
}
