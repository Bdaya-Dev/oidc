import 'package:oidc_core/oidc_core.dart';
import 'package:test/test.dart';

// Where the authorization response arrives decides whether a loopback
// listener has to run its fragment relay: a fragment never reaches a server.
//
// - OAuth 2.0 Multiple Response Type Encoding Practices, sections 2.1, 4 and
//   5: `code` and `none` default to the query; `token`, `id_token` and every
//   multi-valued type default to the fragment.
// - JARM, section 2.3: `query.jwt`, `fragment.jwt` and `form_post.jwt` name
//   their encoding; `jwt` means the type's default encoding.
// - An explicit `response_mode` otherwise overrides the type's default.
void main() {
  const types = <String, bool>{
    // response_type -> does its default encoding use the fragment?
    'code': false,
    'none': false,
    'token': true,
    'id_token': true,
    'id_token token': true,
    'code id_token': true,
    'code token': true,
    'code id_token token': true,
  };

  // response_mode -> fragment? (null: follow the type's default)
  const modes = <String?, bool?>{
    null: null,
    '': null,
    'query': false,
    'fragment': true,
    'form_post': false,
    'web_message': false,
    'jwt': null,
    'query.jwt': false,
    'fragment.jwt': true,
    'form_post.jwt': false,
    'unknown_mode': false,
  };

  group('OidcUtils.responseArrivesInFragment', () {
    for (final MapEntry(key: type, value: typeDefault) in types.entries) {
      for (final MapEntry(key: mode, value: modeAnswer) in modes.entries) {
        final expected = modeAnswer ?? typeDefault;
        test('response_type=$type, response_mode=$mode -> $expected', () {
          expect(
            OidcUtils.responseArrivesInFragment({
              OidcConstants_AuthParameters.responseType: type,
              OidcConstants_AuthParameters.responseMode: ?mode,
            }),
            expected,
          );
        });
      }
    }

    test('response_type is a set: order, whitespace and list form do not '
        'matter', () {
      for (final type in [
        'id_token code',
        '  code   id_token  ',
        ['code', 'id_token'],
        ['id_token', 'code'],
      ]) {
        expect(
          OidcUtils.responseArrivesInFragment({
            OidcConstants_AuthParameters.responseType: type,
          }),
          isTrue,
          reason: '$type',
        );
      }
      expect(
        OidcUtils.responseArrivesInFragment({
          OidcConstants_AuthParameters.responseType: ['code'],
        }),
        isFalse,
      );
    });

    test('a missing or empty response_type does not use the fragment', () {
      for (final params in <Map<String, dynamic>>[
        {},
        {OidcConstants_AuthParameters.responseType: ''},
        {OidcConstants_AuthParameters.responseMode: 'jwt'},
      ]) {
        expect(
          OidcUtils.responseArrivesInFragment(params),
          isFalse,
          reason: '$params',
        );
      }
    });

    test('the JARM response modes have constants', () {
      expect(OidcConstants_AuthorizeRequest_ResponseMode.jwt, 'jwt');
      expect(OidcConstants_AuthorizeRequest_ResponseMode.queryJwt, 'query.jwt');
      expect(
        OidcConstants_AuthorizeRequest_ResponseMode.fragmentJwt,
        'fragment.jwt',
      );
      expect(
        OidcConstants_AuthorizeRequest_ResponseMode.formPostJwt,
        'form_post.jwt',
      );
    });
  });
}
