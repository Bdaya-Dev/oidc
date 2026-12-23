# oidc_windows

[![Test and Code Coverage](https://github.com/Bdaya-Dev/oidc/actions/workflows/tests.yaml/badge.svg?branch=main)](https://github.com/Bdaya-Dev/oidc/actions/workflows/tests.yaml?query=branch%3Amain)

The Windows implementation of [`oidc`](https://pub.dev/packages/oidc). You normally depend on `oidc`, not on this package. It is endorsed, so Flutter adds it to your Windows build automatically.

It opens the authorization URL in the user's default browser and catches the redirect on a local HTTP listener bound to the loopback interface. The shared loopback logic lives in the internal `oidc_desktop` package, which this package pulls in for you. Linux works the same way through `oidc_linux`.

## Setup

Use a loopback `redirect_uri` and register it with your OpenID Provider ([RFC 8252 section 7.3](https://datatracker.ietf.org/doc/html/rfc8252#section-7.3)):

- `http://127.0.0.1:0/callback` binds a free port at runtime and writes the real port into the request. Most providers that follow RFC 8252 accept any port on a registered `127.0.0.1` redirect.
- `http://127.0.0.1:8080/callback` binds that exact port. Pick this if your provider needs the full URI registered. The flow fails if the port is already taken.

Prefer `127.0.0.1` over `localhost`: RFC 8252 section 8.3 recommends the literal address because it does not depend on name resolution. A `localhost` redirect also works, because the listener serves both `127.0.0.1` and `::1`.

Desktop-specific options (`flowTimeoutSeconds`, `successfulPageResponse`, and others) go in `OidcPlatformSpecificOptions(windows: OidcPlatformSpecificOptions_Native(...))`.

## Documentation

See the [getting started guide](https://bdaya-dev.github.io/oidc/oidc-getting-started/) and the [`oidc` package](https://pub.dev/packages/oidc).
