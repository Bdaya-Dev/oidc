import 'dart:convert';

import 'package:jose_plus/jose.dart';
import 'package:oidc_core/oidc_core.dart';

// Shared by the JARM tests: a provider key, a signed JARM `response` JWT, a
// tampered copy of one, and the verification the user manager runs.

const jarmIssuer = 'https://op.example.com';
const jarmClientId = 'client-1';

final _opKey = JsonWebKey.generate('RS256');

String signedJarm({required String state, String code = 'jarm-code'}) =>
    (JsonWebSignatureBuilder()
          ..jsonContent = {
            'iss': jarmIssuer,
            'aud': jarmClientId,
            'exp':
                DateTime.now()
                    .add(const Duration(minutes: 5))
                    .millisecondsSinceEpoch ~/
                1000,
            'code': code,
            'state': state,
          }
          ..addRecipient(_opKey, algorithm: 'RS256'))
        .build()
        .toCompactSerialization();

/// The header and signature of [jwt] around a payload with another code.
String tamperedJarm(String jwt) {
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

/// What the user manager does with a raw redirect.
Future<OidcAuthorizeResponse> verifyJarm(OidcAuthorizeRedirect redirect) =>
    redirect.resolve(
      keyStore: JsonWebKeyStore()..addKey(_opKey),
      allowedAlgorithms: const ['RS256'],
      expectedAudience: jarmClientId,
    );
