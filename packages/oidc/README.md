# oidc <!-- omit from toc -->

[![Pub Version][pub_badge]][pub_link]
[![last commit][github_last_commit_image]][github_link]
[![codecov][coverage_badge]][coverage_link]
[![style: very good analysis][very_good_analysis_badge]][very_good_analysis_link]
[![License: MIT][license_badge]][license_link]
[![Test and Code Coverage](https://github.com/Bdaya-Dev/oidc/actions/workflows/tests.yaml/badge.svg?branch=main)](https://github.com/Bdaya-Dev/oidc/actions/workflows/tests.yaml?query=branch%3Amain)

An [OpenID Connect relying party][spec_link] for Flutter: sign users in with the system browser, keep their session, and refresh tokens for you. Version 0.12.0 is OpenID Certified™ by Ahmed Fwela to the Basic RP profile of the OpenID Connect™ protocol ([listing](https://openid.net/developers/certified-openid-connect-implementations/)). Newer versions aren't certified, but CI tests them against the OpenID conformance suite.

<p>
  <img src="https://raw.githubusercontent.com/Bdaya-Dev/oidc/main/packages/oidc/screenshots/ios-sign-in.png" width="200" alt="Example app on iOS with a Sign in button">
  <img src="https://raw.githubusercontent.com/Bdaya-Dev/oidc/main/packages/oidc/screenshots/ios-provider.png" width="200" alt="Identity provider sign-in page in the iOS browser sheet">
  <img src="https://raw.githubusercontent.com/Bdaya-Dev/oidc/main/packages/oidc/screenshots/ios-signed-in.png" width="200" alt="Example app on iOS after sign-in, showing the demo user">
</p>

## Install

You need the [Flutter SDK][flutter_install_link]. Then run:

```sh
flutter pub add oidc oidc_default_store
```

`oidc` is the package you code against. `oidc_default_store` saves the session between launches. It uses browser storage on web, and it encrypts tokens when you pass it a `FlutterSecureStorage` instance (the example below does). Without one, tokens are stored unencrypted. The platform packages come in automatically.

## Example

```dart
import 'package:oidc/oidc.dart';
import 'package:oidc_default_store/oidc_default_store.dart';

Future<void> signInDemo() async {
  final manager = OidcUserManager.lazy(
    discoveryDocumentUri: OidcUtils.getOpenIdConfigWellKnownUri(
      Uri.parse('https://idp.example.com'),
    ),
    clientCredentials: const OidcClientAuthentication.none(
      clientId: 'my_client_id',
    ),
    store: OidcDefaultStore(
      secureStorageInstance: OidcDefaultStore.createHardenedSecureStorage(),
    ),
    settings: OidcUserManagerSettings(
      // Must match a redirect URI registered with your provider.
      redirectUri: Uri.parse('com.my.app://oauth2redirect'),
      scope: const ['openid', 'profile', 'email', 'offline_access'],
    ),
    // Optional. Set a stable id only if you run several managers.
    // id: 'main',
  );

  // Call init() once, before anything else.
  await manager.init();

  // Fires on sign-in, sign-out and every token refresh.
  manager.userChanges().listen((user) {
    print('current user: ${user?.uid}');
  });

  // Opens the system browser. Returns null if the user closes it.
  final user = await manager.loginAuthorizationCodeFlow();
  print('signed in as ${user?.uid}');

  // Ends the session and forgets the user locally. It also signs out at the
  // provider when you set a postLogoutRedirectUri.
  await manager.logout();
}
```

The redirect URI is the one value that changes per platform, and each platform needs a one-time setup step (for example an Android manifest placeholder, or a `redirect.html` page on web). [Getting started](https://bdaya-dev.github.io/oidc/oidc-getting-started/) walks through it. `OidcClientAuthentication.none` is for public clients, which is what most apps are. [Usage](https://bdaya-dev.github.io/oidc/oidc-usage/) covers the other client authentication methods.

## Platform support

| Platform | Sign-in opens | Minimum |
| --- | --- | --- |
| Android | Auth Tab, falling back to Custom Tabs | minSdk 24 |
| iOS | `ASWebAuthenticationSession` | iOS 13 |
| macOS | `ASWebAuthenticationSession` | macOS 10.15 |
| Web | A tab or popup landing on a `redirect.html` you serve | Modern browsers |
| Windows, Linux | The default browser, with a loopback listener for the redirect | n/a |

## Features

- Authorization code flow with PKCE, plus hybrid and implicit flows, the resource owner password grant, and the device authorization grant.
- Automatic refresh token rotation.
- RP-initiated logout, and front-channel logout (web only).
- Discovery, including RFC 8414 metadata and WebFinger through `OidcEndpoints.getIssuerViaWebFinger`.
- [Offline authentication](https://bdaya-dev.github.io/oidc/oidc-offline-auth/) for apps that must work without a network.
- Pluggable storage and HTTP client.
- [Dynamic client registration](https://bdaya-dev.github.io/oidc/oidc-dynamic-client-registration/) (RFC 7591 and 7592).
- [Session management](https://bdaya-dev.github.io/oidc/oidc-session-management/) (`check_session_iframe`, web only).
- [Several managers in one app](https://bdaya-dev.github.io/oidc/oidc-multiple-managers/), for multiple identity providers or accounts.

## Not supported

- Acting as an identity provider. This is a client (relying party) only.
- Showing the provider's sign-in page in an embedded WebView. Redirect-based sign-in uses the system browser.
- Client-initiated backchannel authentication (CIBA).
- Receiving back-channel logout calls in the app, since a provider can't reach a phone or a browser tab. If you run a backend, [`oidc_core`](https://pub.dev/packages/oidc_core) can validate the logout token there.
- Front-channel logout and session management outside the web.
- Fuchsia.

## Certification and conformance

| Profile | Certified (0.12.0) | Conformance suite in CI |
| --- | --- | --- |
| Basic RP | Yes | 12 passed, 1 warning, 1 skipped |
| Config RP | Not listed | 5 passed, 1 skipped |
| Implicit RP | Not listed | 27 passed |
| Hybrid RP | Not listed | 45 passed, 3 warnings |

The [full comparison](https://bdaya-dev.github.io/oidc/oidc-conformance/) covers every profile, the platforms that ran each one, and the plans that don't run in CI. A warning is a result the suite flags, and a review needs a person to read the log.

## Specs

- [OpenID Connect Core 1.0][oidc_core_spec_link]
- [OpenID Connect Discovery][discovery_spec_link]
- [RP-Initiated Logout][rp_logout_link]
- [Front-Channel Logout][frontchannel_logout_link] (web only)
- [Authorization code grant][auth_code_link] with [PKCE][pkce_link]
- [Resource Owner Password Credentials Grant](https://www.rfc-editor.org/rfc/rfc6749#section-1.3.3)
- [Refresh tokens](https://oauth.net/2/grant-types/refresh-token/)
- [OAuth 2.0 for Native Apps](https://datatracker.ietf.org/doc/html/rfc8252)
- [OAuth 2.0 Device Authorization Grant](https://datatracker.ietf.org/doc/html/rfc8628)
- [Session Management](https://openid.net/specs/openid-connect-session-1_0.html) (web only)
- [Dynamic Client Registration](https://openid.net/specs/openid-connect-registration-1_0.html)

## Documentation

The [documentation site](https://bdaya-dev.github.io/oidc/) has the guides. To upgrade from an earlier major version, follow the [migration guides](https://bdaya-dev.github.io/oidc/migration/). `oidc` builds on [![oidc_core][oidc_core_image]][oidc_core_link], which holds the platform-independent logic.

## Help and contributing

- Questions and ideas go to [GitHub Discussions](https://github.com/Bdaya-Dev/oidc/discussions).
- Bugs go to the [issue tracker](https://github.com/Bdaya-Dev/oidc/issues). Include the platform, the package versions and the steps to reproduce, and leave tokens and secrets out of logs.
- To change the code, read [CONTRIBUTING.md](https://github.com/Bdaya-Dev/oidc/blob/main/CONTRIBUTING.md), which covers setting up the workspace and running the tests.
- Report vulnerabilities privately, as [SECURITY.md](https://github.com/Bdaya-Dev/oidc/blob/main/SECURITY.md) describes, not in a public issue.

[flutter_install_link]: https://docs.flutter.dev/get-started/install

[github_link]: https://github.com/Bdaya-Dev/oidc
[github_last_commit_image]: https://img.shields.io/github/last-commit/bdaya-dev/oidc/main
[oidc_core_link]: https://pub.dev/packages/oidc_core
[oidc_core_image]: https://img.shields.io/badge/package-oidc__core-0175C2?logo=dart&logoColor=white

[spec_link]: https://openid.net/wg/connect/specifications/
[oidc_core_spec_link]: https://openid.net/specs/openid-connect-core-1_0.html
[auth_code_link]: https://oauth.net/2/grant-types/authorization-code/
[pkce_link]: https://datatracker.ietf.org/doc/html/rfc7636
[discovery_spec_link]: https://openid.net/specs/openid-connect-discovery-1_0.html
[rp_logout_link]: https://openid.net/specs/openid-connect-rpinitiated-1_0.html
[frontchannel_logout_link]: https://openid.net/specs/openid-connect-frontchannel-1_0.html

[coverage_link]: https://codecov.io/github/Bdaya-Dev/oidc
[coverage_badge]: https://codecov.io/github/Bdaya-Dev/oidc/graph/badge.svg?token=HSEDM6I7TH

[pub_badge]: https://img.shields.io/pub/v/oidc
[pub_link]: https://pub.dev/packages/oidc

[license_badge]: https://img.shields.io/badge/license-MIT-blue.svg
[license_link]: https://opensource.org/licenses/MIT

[very_good_analysis_badge]: https://img.shields.io/badge/style-very_good_analysis-B22C89.svg
[very_good_analysis_link]: https://pub.dev/packages/very_good_analysis
