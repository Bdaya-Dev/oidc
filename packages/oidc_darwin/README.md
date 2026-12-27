# oidc_darwin

[![Test and Code Coverage](https://github.com/Bdaya-Dev/oidc/actions/workflows/tests.yaml/badge.svg?branch=main)](https://github.com/Bdaya-Dev/oidc/actions/workflows/tests.yaml?query=branch%3Amain)

The iOS and macOS implementation of [`oidc`](https://pub.dev/packages/oidc). You normally depend on `oidc`, not on this package. It is endorsed, so Flutter adds it to your iOS and macOS builds automatically.

It opens the authorization and end-session URLs in an [`ASWebAuthenticationSession`](https://developer.apple.com/documentation/authenticationservices/aswebauthenticationsession) and returns the captured redirect to Dart. The OIDC logic (PKCE, `state`, `nonce`, response parsing) lives in `oidc_core`. One Swift source, one `Package.swift`, and one podspec serve both platforms, and both Swift Package Manager and CocoaPods work.

Requires iOS 13+ or macOS 10.15+.

## Setup

### Callback scheme

`ASWebAuthenticationSession` registers your `redirect_uri` scheme at runtime. You don't add a `CFBundleURLTypes` entry to `Info.plist`. Use any custom scheme you own, for example `com.example.app://oauth2redirect`.

### HTTPS redirects

On iOS 17.4+ and macOS 14.4+ you can use an `https` redirect (a Universal Link). Your app must declare an [Associated Domains](https://developer.apple.com/documentation/xcode/supporting-associated-domains) entitlement for the redirect's host. Custom schemes need no entitlement and are simpler. `OidcNativeOptionsApple.callbackMode` controls the choice; the default (`auto`) picks from the scheme of your `redirect_uri`. The same OS versions are required for `additionalHeaderFields`.

### macOS network entitlement

The macOS App Sandbox blocks outbound connections by default. Add this to both `macos/Runner/DebugProfile.entitlements` and `macos/Runner/Release.entitlements`:

```xml
<key>com.apple.security.network.client</key>
<true/>
```

## macOS: use the default browser instead

By default the flow runs in an in-app `ASWebAuthenticationSession`. On macOS you can run it in the user's default browser instead, which brings their cookies, password manager, and extensions. The redirect is then caught on a loopback listener, the same way `oidc_linux` and `oidc_windows` do it ([RFC 8252 section 7.3](https://datatracker.ietf.org/doc/html/rfc8252#section-7.3)). iOS ignores this setting.

```dart
const OidcPlatformSpecificOptions(
  macos: OidcNativeOptionsApple(
    navigationMode: OidcAppleNavigationMode.loopbackSystemBrowser,
    // Stop waiting after five minutes instead of hanging on an abandoned flow.
    flowTimeoutSeconds: 300,
    // HTML shown in the browser tab after the redirect arrives.
    successfulPageResponse: '<html><body>You may return to the app.</body></html>',
  ),
)
```

In this mode:

- Use a loopback `redirect_uri` such as `http://127.0.0.1:0/callback` and register it with your OpenID Provider. Port `0` binds a free port at runtime and writes it into the request. Providers that follow RFC 8252 usually accept any port on a registered `127.0.0.1` redirect. A fixed port, such as `http://127.0.0.1:8080/callback`, binds exactly that port.
- Prefer `127.0.0.1` over `localhost`. RFC 8252 section 8.3 recommends the literal address because it does not depend on name resolution. A `localhost` redirect also works, because the listener serves both `127.0.0.1` and `::1`.
- A timeout from `flowTimeoutSeconds` surfaces as an `OidcFlowTimeoutException`. A browser that can't be opened fails at once with an `OidcBrowserLaunchException` instead of waiting for the timeout.
- When the redirect arrives, the app asks macOS to bring it back to the front, as `oidc_linux` and `oidc_windows` do. macOS doesn't always grant that to an app in the background, so keep the success page's "return to the app" message.
- A sandboxed app also needs the server entitlement, so it can accept the redirect, next to the client entitlement above:

```xml
<key>com.apple.security.network.server</key>
<true/>
```

The exact entitlement requirement for binding a `127.0.0.1` listener under the macOS App Sandbox hasn't been re-verified on-device for this release. If you ship a sandboxed build, confirm it against your target macOS version.

## Several flows in a row (iOS)

On iOS the plugin finishes a flow only after its sign-in sheet is gone, and starts the next one once that happens. It waits at most about 2 seconds for the sheet to go, so a flow can finish that much late. If two managers start a login at the same moment, the first resolves with `null` (superseded) and the second shows its sheet. Apart from that, the plugin never cancels a flow because its sheet is slow; `flowTimeoutSeconds` is the only bound. This hasn't been checked on iOS 27 hardware yet; see the verification checklist below.

On iOS, a cancel that arrives before the sheet is on screen, from `cancelInteraction()`, `dispose()` or a new login, waits for the sheet to appear and then closes it. Cancelling the session earlier doesn't stop its sheet from appearing a moment later, and once it has appeared, cancelling again doesn't close it. The cancelled call still returns `null` at once; it's the next flow that waits, a little over a second on the iOS simulator. The wait lasts at most 60 seconds, or until the flow's `flowTimeoutSeconds` runs out if that comes first. A sheet that only appears after that bound has run out can stay on screen.

## Migrating from oidc_ios and oidc_macos

This package replaces `oidc_ios` and `oidc_macos`. If you depend on `oidc`, nothing changes. If you depended on either package directly, switch to `oidc_darwin` (or just `oidc`). The `ios` and `macos` fields of `OidcPlatformSpecificOptions` are unchanged.

## Documentation

See the [getting started guide](https://bdaya-dev.github.io/oidc/oidc-getting-started/) for iOS and macOS setup. Maintainers: the [on-device verification checklist](https://github.com/Bdaya-Dev/oidc/blob/main/docs/maintainers/oidc_darwin_device_verification.md) lists what to check on real hardware before a release.
