# oidc

[![melos](https://img.shields.io/badge/maintained%20with-melos-f700ff.svg?style=flat-square)](https://github.com/invertase/melos)
[![codecov](https://codecov.io/github/Bdaya-Dev/oidc/graph/badge.svg?token=HSEDM6I7TH)](https://codecov.io/github/Bdaya-Dev/oidc)
[![style: very good analysis][very_good_analysis_badge]][very_good_analysis_link]
[![License: MIT][license_badge]][license_link]
[![Test and Code Coverage](https://github.com/Bdaya-Dev/oidc/actions/workflows/tests.yaml/badge.svg?branch=main)](https://github.com/Bdaya-Dev/oidc/actions/workflows/tests.yaml?query=branch%3Amain)

This repository holds `oidc`, an OpenID Connect and OAuth 2.0 client for Dart and Flutter, along with the packages it is built from. It runs on Android, iOS, macOS, Windows, Linux and the web.

<p>
  <img src="https://raw.githubusercontent.com/Bdaya-Dev/oidc/main/packages/oidc/screenshots/ios-sign-in.png" width="200" alt="Example app on iOS with a Sign in button">
  <img src="https://raw.githubusercontent.com/Bdaya-Dev/oidc/main/packages/oidc/screenshots/ios-provider.png" width="200" alt="Identity provider sign-in page in the iOS browser sheet">
  <img src="https://raw.githubusercontent.com/Bdaya-Dev/oidc/main/packages/oidc/screenshots/ios-signed-in.png" width="200" alt="Example app on iOS after sign-in, showing the demo user">
</p>

## Certification and conformance

[![OpenID Certified](https://openid.net/wordpress-content/uploads/2016/05/oid-l-certification-mark-l-cmyk-150dpi-90mm.jpg)](https://openid.net/certification/)

oidc 0.12.0 is OpenID Certified™ by Ahmed Fwela to the Basic RP profile of the OpenID Connect™ protocol ([listing](https://openid.net/developers/certified-openid-connect-implementations/)). Newer versions aren't certified, but CI tests them against the OpenID conformance suite, where Basic, Config, Implicit and Hybrid RP pass on every platform. The [full comparison](https://bdaya-dev.github.io/oidc/oidc-conformance/) lists every profile and the platforms that ran it.

## Install

If you are building a Flutter app, add the `oidc` package and the default store:

```sh
flutter pub add oidc oidc_default_store
```

Then follow the [getting started guide](https://bdaya-dev.github.io/oidc/oidc-getting-started/) for platform setup and a first login. The full documentation is at [bdaya-dev.github.io/oidc](https://bdaya-dev.github.io/oidc/). Upgrading from an earlier major version? The [migration guides](https://bdaya-dev.github.io/oidc/migration/) list what to change for each one.

## Packages

You normally depend on `oidc` and one store, and nothing else. The other packages are listed so you can find what a dependency is for.

### Use these in your app

| Package | What it is |
| --- | --- |
| [oidc](packages/oidc) | The Flutter plugin. It contains `OidcUserManager`, which handles login, logout, token refresh and session restore. |
| [oidc_default_store](packages/oidc_default_store) | An `OidcStore` that keeps tokens in the secure storage of each platform, and everything else in `shared_preferences`. |
| [oidc_cli](packages/oidc_cli) | A command-line tool for signing in to an OIDC provider, useful for local development and scripts. |

### Libraries for Dart code

| Package | What it is |
| --- | --- |
| [oidc_core](packages/oidc_core) | Pure Dart models, endpoint helpers and `OidcUserManagerBase`, which `OidcUserManager` extends. It has no Flutter dependency, so you can use it in a server or CLI. |
| [oidc_web_core](packages/oidc_web_core) | An alternative to `oidc` for Dart web apps that don't use Flutter. Built on `package:web`; `oidc_web` uses it too. |
| [oidc_loopback_listener](packages/oidc_loopback_listener) | A small HTTP server on the loopback address that receives an authorization response. Used by the desktop and CLI flows. |

### Platform implementations

These are the federated implementations behind `oidc`. The `oidc` package already depends on them, so you don't add them yourself.

| Package | Platform |
| --- | --- |
| [oidc_platform_interface](packages/oidc_platform_interface) | The interface every implementation fulfills. |
| [oidc_android](packages/oidc_android) | Android, using Auth Tab with a Custom Tabs fallback. |
| [oidc_darwin](packages/oidc_darwin) | iOS and macOS, using `ASWebAuthenticationSession`. |
| [oidc_web](packages/oidc_web) | Web, using redirect, popup and iframe flows. |
| [oidc_desktop](packages/oidc_desktop) | Shared base for the Windows and Linux implementations. |
| [oidc_windows](packages/oidc_windows) | Windows. |
| [oidc_linux](packages/oidc_linux) | Linux. |

### Forks

Maintained forks of four upstream packages. `oidc_core` uses `jose_plus` to validate tokens, and `jose_plus` builds on the other three.

| Package | Forked from |
| --- | --- |
| [jose_plus](packages/jose_plus) | [`jose`](https://pub.dev/packages/jose) |
| [crypto_keys_plus](packages/crypto_keys_plus) | [`crypto_keys`](https://pub.dev/packages/crypto_keys) |
| [x509_plus](packages/x509_plus) | [`x509`](https://pub.dev/packages/x509) |
| [pointycastle_plus](packages/pointycastle_plus) | [`pointycastle`](https://pub.dev/packages/pointycastle) |

## Not supported

- Acting as an identity provider. This is a client (relying party) only.
- Showing the provider's sign-in page in an embedded WebView. Redirect-based sign-in uses the system browser.
- Client-initiated backchannel authentication (CIBA).
- Receiving back-channel logout calls in the app, since a provider can't reach a phone or a browser tab. If you run a backend, [`oidc_core`](https://pub.dev/packages/oidc_core) can validate the logout token there.
- Front-channel logout and session management outside the web.
- Fuchsia.

## Help and contributing

- Questions and ideas go to [GitHub Discussions](https://github.com/Bdaya-Dev/oidc/discussions).
- Bugs go to the [issue tracker](https://github.com/Bdaya-Dev/oidc/issues). Include the platform, the package versions and the steps to reproduce, and leave tokens and secrets out of logs.
- To change the code, read [CONTRIBUTING.md](CONTRIBUTING.md), which covers setting up the workspace and running the tests.
- Report vulnerabilities privately, as [SECURITY.md](SECURITY.md) describes, not in a public issue.

Everyone who takes part in the project follows the [code of conduct](CODE_OF_CONDUCT.md).

## Code coverage

[![coverage_graph][coverage_graph_svg]](https://app.codecov.io/github/Bdaya-Dev/oidc)

[coverage_graph_svg]: https://codecov.io/github/Bdaya-Dev/oidc/graphs/tree.svg?token=HSEDM6I7TH
[license_badge]: https://img.shields.io/badge/license-MIT-blue.svg
[license_link]: https://opensource.org/licenses/MIT
[very_good_analysis_badge]: https://img.shields.io/badge/style-very_good_analysis-B22C89.svg
[very_good_analysis_link]: https://pub.dev/packages/very_good_analysis
