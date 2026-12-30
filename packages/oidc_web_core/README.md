# oidc_web_core

[![Pub Version][pub_badge]][pub_link]
[![License: MIT][license_badge]][license_link]
[![style: very good analysis][very_good_analysis_badge]][very_good_analysis_link]
[![Test and Code Coverage](https://github.com/Bdaya-Dev/oidc/actions/workflows/tests.yaml/badge.svg?branch=main)](https://github.com/Bdaya-Dev/oidc/actions/workflows/tests.yaml?query=branch%3Amain)

OpenID Connect for Dart web apps that don't use Flutter. It has no Flutter dependency and uses [`package:web`](https://pub.dev/packages/web) for browser APIs, so it works with frameworks like [ngdart](https://pub.dev/packages/ngdart). WebAssembly builds need `crypto_keys_plus` 2.0.0 or later.

If you are building a Flutter app, use [`oidc`](https://pub.dev/packages/oidc) instead. It builds on this package for web.

## Install

```sh
dart pub add oidc_web_core oidc_core
```

## Example

```dart
import 'package:oidc_core/oidc_core.dart';
import 'package:oidc_web_core/oidc_web_core.dart';

final manager = OidcUserManagerWeb.lazy(
  discoveryDocumentUri: OidcUtils.getOpenIdConfigWellKnownUri(
    Uri.parse('https://demo.duendesoftware.com'),
  ),
  clientCredentials: const OidcClientAuthentication.none(
    clientId: 'interactive.public.short',
  ),
  store: const OidcWebStore(),
  settings: OidcUserManagerSettings(
    redirectUri: Uri.parse('http://127.0.0.1:22433/redirect.html'),
    postLogoutRedirectUri: Uri.parse('http://127.0.0.1:22433/redirect.html'),
  ),
);

Future<void> main() async {
  await manager.init();
  final user = await manager.loginAuthorizationCodeFlow();
  print(user?.claims.toJson());
}
```

## Web setup

The login redirect lands on a small `redirect.html` page that you serve from your own site. Copy [`redirect.html`](https://github.com/Bdaya-Dev/oidc/blob/main/packages/oidc_web_core/example/web/redirect.html) from the example app, serve it at your `redirect_uri`, and register that URL with your provider. The page holds your texts and style and, from `oidc_web_core` 2.0.0 on, loads its script from `packages/oidc_web_core/redirect.js`, so a package upgrade updates the logic and your page stays as it is.

The [docs page](https://bdaya-dev.github.io/oidc/oidc_web_core/) covers the setup in full, and there is a [working example app](https://github.com/Bdaya-Dev/oidc/tree/main/packages/oidc_web_core/example).

[pub_badge]: https://img.shields.io/pub/v/oidc_web_core
[pub_link]: https://pub.dev/packages/oidc_web_core
[license_badge]: https://img.shields.io/badge/license-MIT-blue.svg
[license_link]: https://opensource.org/licenses/MIT
[very_good_analysis_badge]: https://img.shields.io/badge/style-very_good_analysis-B22C89.svg
[very_good_analysis_link]: https://pub.dev/packages/very_good_analysis
