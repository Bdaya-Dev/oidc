import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:oidc_core/oidc_core.dart';
import 'package:oidc_darwin/oidc_darwin.dart';
import 'package:oidc_platform_interface/oidc_platform_interface.dart';

import 'jarm_helpers.dart';

// JARM through ASWebAuthenticationSession: the platform hands back the raw
// redirect with the `response` JWT intact, and it verifies against the
// provider keys the way the user manager does it. A tampered JWT is rejected.

const _hostApiPrefix =
    'dev.flutter.pigeon.oidc_platform_interface.OidcAppleHostApi';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  final messenger =
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
  const codec = OidcAppleHostApi.pigeonChannelCodec;

  void nativeRedirectsTo(String url) {
    messenger.setMockMessageHandler(
      '$_hostApiPrefix.authorizeApple',
      (_) async => codec.encodeMessage(<Object?>[url]),
    );
  }

  tearDown(
    () =>
        messenger.setMockMessageHandler('$_hostApiPrefix.authorizeApple', null),
  );

  final metadata = OidcProviderMetadata.fromJson(const {
    'issuer': jarmIssuer,
    'authorization_endpoint': '$jarmIssuer/authorize',
  });
  final request = OidcAuthorizeRequest(
    clientId: jarmClientId,
    redirectUri: Uri.parse('com.example.app://callback'),
    responseType: const ['code'],
    scope: const ['openid'],
    state: 'state-1',
  );

  Future<OidcAuthorizeRedirect?> redirectFor(String jwt) {
    nativeRedirectsTo('com.example.app://callback?response=$jwt');
    return OidcDarwin().getAuthorizationRedirect(
      metadata,
      request,
      const OidcPlatformSpecificOptions(),
      const {},
    );
  }

  test('returns the raw redirect with the response JWT intact', () async {
    final jwt = signedJarm(state: 'state-1');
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
    final redirect = await redirectFor(signedJarm(state: 'state-1'));
    final response = await verifyJarm(redirect!);
    expect(response.code, 'jarm-code');
    expect(response.state, 'state-1');
  });

  test('a tampered JARM response is rejected', () async {
    final redirect = await redirectFor(
      tamperedJarm(signedJarm(state: 'state-1')),
    );
    await expectLater(verifyJarm(redirect!), throwsA(isA<OidcException>()));
  });

  test(
    'getAuthorizationResponse (no key store) still refuses a JARM response',
    () async {
      nativeRedirectsTo(
        'com.example.app://callback?response=${signedJarm(state: 'state-1')}',
      );
      await expectLater(
        OidcDarwin().getAuthorizationResponse(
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
