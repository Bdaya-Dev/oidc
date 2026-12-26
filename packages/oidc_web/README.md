# oidc_web

[![Test and Code Coverage](https://github.com/Bdaya-Dev/oidc/actions/workflows/tests.yaml/badge.svg?branch=main)](https://github.com/Bdaya-Dev/oidc/actions/workflows/tests.yaml?query=branch%3Amain)

The web implementation of [`oidc`](https://pub.dev/packages/oidc). You normally depend on `oidc`, not on this package. It is endorsed, so Flutter adds it to your web build automatically.

It is a thin wrapper over [`oidc_web_core`](https://pub.dev/packages/oidc_web_core), which does the browser work: opening the login page (new tab by default, or same page, popup, or hidden iframe) and receiving the redirect.

## Setup

Serve a `redirect.html` page from your `redirect_uri`. Copy it from the [example app](https://github.com/Bdaya-Dev/oidc/blob/main/packages/oidc/example/web/redirect.html) and register its URL with your OpenID Provider. The page passes the redirect back to your app over a `BroadcastChannel`. It is part of your project, so re-copy it when you upgrade `oidc`.

Pick the navigation mode through `OidcPlatformSpecificOptions(web: OidcPlatformSpecificOptions_Web(navigationMode: ...))`. The default is `newPage`.

## Documentation

The [getting started guide](https://bdaya-dev.github.io/oidc/oidc-getting-started/) covers the redirect page, its message format, and troubleshooting.
