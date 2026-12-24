# oidc_desktop

[![Test and Code Coverage](https://github.com/Bdaya-Dev/oidc/actions/workflows/tests.yaml/badge.svg?branch=main)](https://github.com/Bdaya-Dev/oidc/actions/workflows/tests.yaml?query=branch%3Amain)

Shared code for the `oidc` desktop implementations. This is an internal package: you don't depend on it. [`oidc_linux`](https://pub.dev/packages/oidc_linux) and [`oidc_windows`](https://pub.dev/packages/oidc_windows) build on it, and [`oidc`](https://pub.dev/packages/oidc) pulls those in for you.

It provides the `OidcDesktop` mixin for `OidcPlatform`. The mixin starts an [`oidc_loopback_listener`](https://pub.dev/packages/oidc_loopback_listener) on `127.0.0.1`, opens the authorization or end-session URL in the default browser with `url_launcher`, waits for the redirect, and brings the app window back to the front.

For redirect URI setup on Windows and Linux, see [`oidc_linux`](https://pub.dev/packages/oidc_linux) or the [getting started guide](https://bdaya-dev.github.io/oidc/oidc-getting-started/).
