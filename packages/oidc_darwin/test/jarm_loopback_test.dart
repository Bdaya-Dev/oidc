import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:oidc_core/oidc_core.dart';
import 'package:oidc_darwin/oidc_darwin.dart';

import 'jarm_helpers.dart';

// JARM through the macOS loopbackSystemBrowser mode: the redirect the loopback
// listener captured comes back raw, with the `response` JWT intact and the
// redirect_uri the listener actually bound. No TestWidgetsFlutterBinding here:
// its HttpOverrides would stop the fake browser reaching the real listener
// (see oidc_darwin_loopback_test.dart).
void main() {
  final metadata = OidcProviderMetadata.fromJson(const {
    'issuer': jarmIssuer,
    'authorization_endpoint': '$jarmIssuer/authorize',
  });
  final request = OidcAuthorizeRequest(
    clientId: jarmClientId,
    redirectUri: Uri(scheme: 'http', host: '127.0.0.1', port: 0, path: '/cb'),
    responseType: const ['code'],
    scope: const ['openid'],
    state: 'state-1',
  );

  setUp(() => debugDefaultTargetPlatformOverride = TargetPlatform.macOS);
  tearDown(() => debugDefaultTargetPlatformOverride = null);

  /// Runs the flow; the fake browser answers the loopback redirect with a
  /// JARM `response` built by [jwt]. Returns the redirect and the bound
  /// redirect_uri.
  Future<(OidcAuthorizeRedirect?, String?)> run(String jwt) async {
    String? boundRedirectUri;
    final redirect = await OidcDarwin().getAuthorizationRedirect(
      metadata,
      request,
      OidcPlatformSpecificOptions(
        macos: OidcNativeOptionsApple(
          navigationMode: OidcAppleNavigationMode.loopbackSystemBrowser,
          launchUrl: (uri) async {
            boundRedirectUri = uri.queryParameters['redirect_uri'];
            final client = HttpClient();
            try {
              final callback = Uri.parse(
                boundRedirectUri!,
              ).replace(queryParameters: {'response': jwt});
              await (await client.getUrl(callback)).close();
            } finally {
              client.close(force: true);
            }
            return true;
          },
        ),
      ),
      const {},
    );
    return (redirect, boundRedirectUri);
  }

  test('returns the raw redirect with the response JWT intact and the bound '
      'redirect_uri', () async {
    final jwt = signedJarm(state: 'state-1');
    final (redirect, bound) = await run(jwt);
    expect(bound, isNotNull);
    expect(Uri.parse(bound!).port, isNot(0));
    expect(
      redirect,
      isA<OidcAuthorizeRedirectUri>()
          .having(
            (r) => r.responseUri.queryParameters['response'],
            'response',
            jwt,
          )
          .having((r) => r.overrides['redirect_uri'], 'redirect_uri', bound),
    );
  });

  test('a JARM response verifies with the provider keys', () async {
    final (redirect, bound) = await run(signedJarm(state: 'state-1'));
    final response = await verifyJarm(redirect!);
    expect(response.code, 'jarm-code');
    expect(response.redirectUri.toString(), bound);
  });

  test('a tampered JARM response is rejected', () async {
    final (redirect, _) = await run(tamperedJarm(signedJarm(state: 'state-1')));
    await expectLater(verifyJarm(redirect!), throwsA(isA<OidcException>()));
  });
}
