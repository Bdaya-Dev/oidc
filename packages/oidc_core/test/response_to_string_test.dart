import 'package:oidc_core/oidc_core.dart';
import 'package:test/test.dart';

const _marker = 'secret-marker-90bd';

void main() {
  group('toString of a response', () {
    test('names the type and the fields, never a value', () {
      final response = OidcTokenResponse.fromJson({
        'access_token': _marker,
        'expires_in': 3600,
        'provider_field': _marker,
        'nested': {'refresh_token': _marker},
      });

      expect(
        '$response',
        'OidcTokenResponse(fields: access_token, expires_in, provider_field, '
            'nested)',
      );
    });

    test('says so when there is no field', () {
      expect(
        '${const OidcRevocationResponse(src: {})}',
        'OidcRevocationResponse(no fields)',
      );
    });

    test('hides the values of every kind of response', () {
      final json = <String, dynamic>{
        'code': _marker,
        'state': _marker,
        'sub': _marker,
        'error': _marker,
        'client_secret': _marker,
        'JWT': _marker,
        'unknown': _marker,
      };
      final responses = <Object>[
        OidcAuthorizeResponse.fromJson(json),
        OidcEndSessionResponse.fromJson(json),
        OidcErrorResponse.fromJson(json),
        OidcUserInfoResponse.fromJson(json),
        OidcIntrospectionResponse.fromJson({...json, 'active': true}),
        OidcTokenResponse.fromJson(json),
        OidcFrontChannelLogoutIncomingRequest.fromJson(json),
        OidcClaimSource.fromJson(json),
      ];

      for (final response in responses) {
        expect('$response', isNot(contains(_marker)));
        expect('$response', contains('unknown'));
      }
    });
  });
}
