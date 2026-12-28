// Types that public signatures in oidc_core refer to must be reachable from
// the public barrel. This file imports only `package:oidc_core/oidc_core.dart`,
// so it stops compiling if one of them is dropped from the exports again.
import 'package:oidc_core/oidc_core.dart';
import 'package:test/test.dart';

// A custom hook written the way an app would write it: with the mixins named
// directly, and no `package:oidc_core/src/...` import.
class _UppercaseHook
    with
        OidcHookMixin<String, String>,
        OidcRequestModifierHookMixin<String, String>,
        OidcResponseModifierHookMixin<String, String> {
  @override
  Future<String> modifyRequest(String request) async => request.toUpperCase();

  @override
  Future<String> modifyResponse(String response) async => '$response!';
}

void main() {
  group('oidc_core library surface: hooks and JSON model bases', () {
    test(
      'a custom hook can use the request and response modifier mixins',
      () async {
        final OidcHookMixin<String, String> hook = _UppercaseHook();
        final result = await hook.execute(
          request: 'abc',
          defaultExecution: (request) async => 'got $request',
        );
        expect(result, 'got ABC!');
      },
    );

    test('the JSON model base classes are public types', () {
      final response = OidcTokenResponse.fromJson(const {
        'access_token': 'at',
        'token_type': 'Bearer',
      });
      expect(response, isA<JsonBasedResponse>());
      expect(response.src['access_token'], 'at');

      final request = OidcRevocationRequest(token: 't');
      expect(request, isA<JsonBasedRequest>());
    });
  });
}
