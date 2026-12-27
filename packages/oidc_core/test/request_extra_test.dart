// Hooks add parameters with `request['k'] = v`, whether or not the request was
// built with `extra`.
import 'package:oidc_core/oidc_core.dart';
import 'package:test/test.dart';

final Uri _redirectUri = Uri.parse('https://app.example.com/cb');

typedef RequestBuilder =
    JsonBasedRequest Function([Map<String, dynamic>? extra]);

/// Every public request class that can be written to, built without `extra`
/// unless one is given.
final Map<String, RequestBuilder> _requests = {
  'authorize': ([extra]) => OidcAuthorizeRequest(
    responseType: ['code'],
    clientId: 'c',
    redirectUri: _redirectUri,
    scope: ['openid'],
    extra: extra,
  ),
  'device authorization': ([extra]) =>
      OidcDeviceAuthorizationRequest(extra: extra),
  'introspection': ([extra]) =>
      OidcIntrospectionRequest(token: 't', extra: extra),
  'registration': ([extra]) => OidcClientRegistrationRequest(extra: extra),
  'revocation': ([extra]) => OidcRevocationRequest(token: 't', extra: extra),
  'token': ([extra]) => OidcTokenRequest(grantType: 'g', extra: extra),
  'token exchange': ([extra]) => OidcTokenRequest.tokenExchange(
    subjectToken: 's',
    subjectTokenType: 't',
    extra: extra,
  ),
  'token by code': ([extra]) =>
      OidcTokenRequest.authorizationCode(code: 'c', extra: extra),
  'token by refresh token': ([extra]) =>
      OidcTokenRequest.refreshToken(refreshToken: 'r', extra: extra),
  'token by password': ([extra]) => OidcTokenRequest.password(
    username: 'u',
    password: 'p',
    scope: ['openid'],
    extra: extra,
  ),
  'token by client credentials': ([extra]) =>
      OidcTokenRequest.clientCredentials(extra: extra),
  'token by device code': ([extra]) =>
      OidcTokenRequest.deviceCode(deviceCode: 'd', extra: extra),
  'token by saml': ([extra]) =>
      OidcTokenRequest.saml2(assertion: 'a', extra: extra),
};

void main() {
  for (final MapEntry(key: name, value: build) in _requests.entries) {
    group('$name request', () {
      test('takes a parameter when built without extra', () {
        final request = build();

        request['k'] = 'v';

        expect(request.toMap(), containsPair('k', 'v'));
        expect(build().toMap(), isNot(contains('k')));
      });

      test('takes a parameter when built with a const extra', () {
        final request = build(const {'a': 'b'});

        request['k'] = 'v';

        expect(request.toMap(), allOf(containsPair('a', 'b'), contains('k')));
      });

      test('does not write into the map it was given', () {
        final given = <String, dynamic>{'a': 'b'};
        final first = build(given);
        final second = build(given);

        first['k'] = 'v';

        expect(given, {'a': 'b'});
        expect(second.toMap(), isNot(contains('k')));
      });
    });
  }

  test('a const end-session request can still be declared', () {
    const request = OidcEndSessionRequest(extra: {'a': 'b'});

    expect(request.toMap(), containsPair('a', 'b'));
  });
}
