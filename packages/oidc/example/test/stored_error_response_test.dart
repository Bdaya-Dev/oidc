// A stored error authorization response is consumed by the first init() that
// reads it: that one starts the app and reports the error, and the next init()
// has nothing to report.
// The conformance suite cannot be asked to redirect a stored same-page flow
// with `error=`, so this seeds the store the way a web same-page redirect
// leaves it.

import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:oidc/oidc.dart';

const _issuer = 'https://test.example.com';
final _redirect = Uri.parse('com.example.test:/callback');

const _managerId = 'm507';

OidcUserManager _manager(OidcMemoryStore store) {
  return OidcUserManager(
    discoveryDocument: OidcProviderMetadata.fromJson({
      'issuer': _issuer,
      'authorization_endpoint': '$_issuer/authorize',
      'token_endpoint': '$_issuer/token',
      'jwks_uri': '$_issuer/jwks',
      'response_types_supported': ['code'],
      'subject_types_supported': ['public'],
      'id_token_signing_alg_values_supported': ['RS256'],
    }),
    clientCredentials: const OidcClientAuthentication.none(
      clientId: 'test-client',
    ),
    id: _managerId,
    store: store,
    httpClient: MockClient((_) async => http.Response('{}', 404)),
    keyStore: JsonWebKeyStore(),
    settings: OidcUserManagerSettings(
      redirectUri: _redirect,
      userInfoSettings: const OidcUserInfoSettings(sendUserInfoRequest: false),
    ),
  );
}

void main() {
  test(
    'a stored error response is reported by one start, and init() succeeds',
    () async {
      final store = OidcMemoryStore();
      const state = 'state-507';
      // What a started same-page flow plus the redirect back leave behind.
      await store.setStateData(
        state: state,
        stateData: OidcAuthorizeState(
          redirectUri: _redirect,
          codeChallenge: null,
          originalUri: null,
          nonce: 'n',
          clientId: 'test-client',
          extraTokenParams: null,
          extraTokenHeaders: null,
          options: null,
          id: state,
          managerId: _managerId,
        ).toStorageString(),
      );
      await store.setStateResponseData(
        state: state,
        stateData: _redirect
            .replace(
              queryParameters: {
                'error': 'temporarily_unavailable',
                'state': state,
                'iss': _issuer,
              },
            )
            .toString(),
      );

      final reloaded = _manager(store);
      await reloaded.init();
      expect(reloaded.currentUser, isNull);
      final failure = reloaded.failedRedirectSignIn;
      expect(failure?.oauthErrorCode, 'temporarily_unavailable');
      expect(failure?.isTemporary, isTrue);
      await reloaded.dispose();

      final next = _manager(store);
      await next.init();
      expect(next.currentUser, isNull);
      expect(next.failedRedirectSignIn, isNull);
      await next.dispose();
    },
  );
}
