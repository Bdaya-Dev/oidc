# oidc_core

[![Pub Version][pub_badge]][pub_link]
[![License: MIT][license_badge]][license_link]
[![codecov][coverage_badge]][coverage_link]
[![style: very good analysis][very_good_analysis_badge]][very_good_analysis_link]
[![Test and Code Coverage](https://github.com/Bdaya-Dev/oidc/actions/workflows/tests.yaml/badge.svg?branch=main)](https://github.com/Bdaya-Dev/oidc/actions/workflows/tests.yaml?query=branch%3Amain)
[![openid certification](https://openid.net/wordpress-content/uploads/2016/05/oid-l-certification-mark-l-cmyk-150dpi-90mm.jpg)](https://openid.net/developers/certified-openid-connect-implementations/)

The pure Dart core of an [OpenID Connect relying party][spec_link]. It maps the OIDC and OAuth 2.0 specs to Dart classes and holds the logic that does not depend on a platform.

If you are building a Flutter app, depend on [`oidc`](https://pub.dev/packages/oidc) instead. It builds on this package and adds the browser launching and redirect handling each platform needs. Use `oidc_core` directly when you are writing a CLI, a server, or your own platform integration.

## What is in the package

- `OidcUserManagerBase`: the base class that runs the flows, keeps the current user, and refreshes tokens. Subclass it and implement the platform-specific parts (opening a browser, receiving the redirect).
- `OidcStore` and `OidcMemoryStore`: the storage interface the manager persists state to, and an in-memory implementation.
- `OidcEndpoints`: low-level helpers for discovery, authorization requests, the token, userinfo and device authorization endpoints, and more.
- `OidcToken`, `OidcUser`, `OidcException`, `OidcPkcePair`, and the other models and utilities.

## Install

```sh
dart pub add oidc_core
```

## Example

`OidcUserManagerBase` can't open a browser by itself, so a runnable flow needs a subclass. The [CLI example](https://github.com/Bdaya-Dev/oidc/blob/main/packages/oidc_core/example/main.dart) pairs it with [`oidc_loopback_listener`](https://pub.dev/packages/oidc_loopback_listener) to run the authorization code flow in a terminal.

## Learn more

The [package page in the docs](https://bdaya-dev.github.io/oidc/oidc_core/) describes each class, the id_token validation rules, and issuer validation for providers such as Azure AD B2C and Microsoft Entra ID. To upgrade from an earlier major version, follow the [migration guides](https://bdaya-dev.github.io/oidc/migration/).

[spec_link]: https://openid.net/developers/specs/
[coverage_link]: https://codecov.io/github/Bdaya-Dev/oidc
[coverage_badge]: https://codecov.io/github/Bdaya-Dev/oidc/graph/badge.svg?token=HSEDM6I7TH
[pub_badge]: https://img.shields.io/pub/v/oidc_core
[pub_link]: https://pub.dev/packages/oidc_core
[license_badge]: https://img.shields.io/badge/license-MIT-blue.svg
[license_link]: https://opensource.org/licenses/MIT
[very_good_analysis_badge]: https://img.shields.io/badge/style-very_good_analysis-B22C89.svg
[very_good_analysis_link]: https://pub.dev/packages/very_good_analysis
