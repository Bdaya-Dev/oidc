# Upgrading to oidc 1.0

Version 1.0 is the largest release so far. Every platform now opens the browser through first-party code, the native options API was redesigned, and several security checks that used to warn now reject. This page covers the jump from `oidc` 0.14.x.

| Package | From | To |
| --- | --- | --- |
| oidc | 0.14.0+2 | 1.0.0 |
| oidc_core | 0.16.1+1 | 1.0.0 |
| oidc_platform_interface | 0.7.0+3 | 1.0.0 |
| oidc_android | 0.8.0+3 | 1.0.0 |
| oidc_darwin (replaces oidc_ios and oidc_macos) | 0.8.0+3 | 1.0.0 |
| oidc_web, oidc_web_core | 0.7.0+3, 0.4.0+3 | 1.0.0 |
| oidc_linux, oidc_windows | 0.5.0+3, 0.4.0+3 | 1.0.0 |
| oidc_default_store | 0.6.0+2 | 1.0.0 |
| jose_plus | 0.4.x | 1.0.0 |

Pure Dart apps use `oidc_core` (and `oidc_web_core` on the web) at the same versions. Sections that only apply to Flutter apps say so.

## Before you start

```yaml
dependencies:
  oidc: ^1.0.0
  oidc_core: ^1.0.0
  oidc_default_store: ^1.0.0
```

`oidc` now needs Flutter 3.41 and Dart 3.11 (it was Flutter 3.22 and Dart 3.5). `oidc_core` needs Dart 3.9. If your app depends directly on `oidc_ios`, `oidc_macos`, `oidc_android` or another platform package, see the sections below.

## id_token verification is always strict

`OidcUserManagerSettings.strictJwtVerification` is removed. Before 1.0 the default let a login continue with an id_token whose signature could not be verified. Now an id_token that fails verification is always rejected, and so is a `signed_metadata` document when the new `verifySignedMetadata` setting is on.

Affected: everyone whose provider's tokens were not actually verifiable, and code that passes `strictJwtVerification` to the settings or `strictVerification` to `OidcUser.fromIdToken` or `OidcUser.replaceToken`. Both parameters are removed, so that code no longer compiles.

```dart
// before
OidcUserManagerSettings(
  strictJwtVerification: false,
  // ...
)

// after
OidcUserManagerSettings(
  // ...
)
```

If a login now fails on verification:

- Key rotation needs no setting. An unknown `kid` triggers one rate-limited JWKS refetch before the token is rejected.
- Providers that sign id_tokens with `HS256` (Auth0 does for confidential clients by default) need the client secret so the manager can register it as the verification key. Pass it through `OidcClientAuthentication`, for example `OidcClientAuthentication.clientSecretBasic(clientId: ..., clientSecret: ...)`. This is for confidential clients such as a CLI or a server. A mobile, desktop or web app can't keep a secret, so for those have the provider sign with `RS256` or `ES256` and register the app as a public client.
- A provider with a missing or wrong `jwks_uri`, or an unsupported algorithm, has to be fixed on the provider side.

## Other validation is stricter

These checks now reject responses that were accepted before. Most apps see no difference with a conformant provider.

- An id_token that carries an `nbf` in the future, or an `azp` that is not your client id, is rejected. A multi-audience id_token requires `azp` to equal your client id.
- An id_token whose `aud` lists audiences other than your client id is rejected unless you list them in `OidcUserManagerSettings.allowedAudiences`. [oidc 4](oidc-4.md) relaxes this again.
- When an id_token has an `at_hash` next to an access token, the two must match.
- When a refresh returns a new id_token, it must have the same `sub` and `iss` as the one it replaces.
- A UserInfo response without `sub` is rejected.
- When the provider advertises `authorization_response_iss_parameter_supported`, an authorization response without `iss` is rejected, and `iss` on an error response is checked too.

## PKCE is always sent

Authorization code requests always carry `code_challenge`. Before, PKCE was skipped when the provider's metadata did not list `code_challenge_methods_supported`. The method is `S256`, or `plain` only when the provider lists `plain` and not `S256`. There is no setting to turn it off. This only matters for a provider that rejects unknown parameters.

## Logout revokes tokens

`logout()` now revokes the refresh token and the access token at the provider's `revocation_endpoint` before it ends the session. A failed revocation is logged and never blocks the logout. A provider without a revocation endpoint is unaffected.

To get the old behaviour:

```dart
OidcUserManagerSettings(
  revokeTokensOnLogout: false,
  // ...
)
```

`id_token_hint` is also sent on every RP-initiated logout now. Before, it was only sent when a `postLogoutRedirectUri` was set.

## Pushed authorization requests follow the provider

With the new `pushedAuthorizationRequestsMode` (default `OidcPushedAuthorizationRequestsMode.auto`), a provider that advertises `require_pushed_authorization_requests` now gets the authorization request pushed to its PAR endpoint automatically. Providers that do not require PAR are unaffected.

Under PAR the request is fixed when it is pushed, so an authorization hook can no longer change its parameters. Put extra parameters in `extraAuthenticationParameters` instead. `OidcPushedAuthorizationRequestsMode.never` turns it off, and fails against a provider that requires PAR.

## Native options were redesigned

Flutter apps that pass `OidcPlatformSpecificOptions` for Android, iOS or macOS need to change the types. The old AppAuth-based classes are gone.

| Before | After |
| --- | --- |
| `OidcPlatformSpecificOptions_AppAuth_Android` | `OidcNativeOptionsAndroid` |
| `OidcPlatformSpecificOptions_AppAuth_IosMacos` | `OidcNativeOptionsApple` |
| `externalUserAgent: asWebAuthenticationSession` | the default |
| `externalUserAgent: ephemeralAsWebAuthenticationSession` | `prefersEphemeralWebBrowserSession: true` |
| `externalUserAgent: sfSafariViewController` | removed, no replacement |

```dart
// before
OidcPlatformSpecificOptions(
  ios: OidcPlatformSpecificOptions_AppAuth_IosMacos(
    externalUserAgent:
        OidcAppAuthExternalUserAgent.ephemeralAsWebAuthenticationSession,
  ),
  android: OidcPlatformSpecificOptions_AppAuth_Android(
    allowInsecureConnections: true,
  ),
)

// after
OidcPlatformSpecificOptions(
  ios: OidcNativeOptionsApple(prefersEphemeralWebBrowserSession: true),
  macos: OidcNativeOptionsApple(prefersEphemeralWebBrowserSession: true),
  // allowInsecureConnections has no effect in 1.0, so there is nothing to carry over.
  android: OidcNativeOptionsAndroid(),
)
```

`OidcNativeOptionsAndroid` also has Custom Tabs settings such as `showTitle`, `colorSchemes` and `partialCustomTabs`. `OidcNativeOptionsApple` also has `additionalHeaderFields` and `callbackMode`. Both have `flowTimeoutSeconds`, and `OidcPlatformSpecificOptions_Native` (Linux and Windows) has it too. The [getting started guide](../oidc-getting-started.md) covers the per-platform setup.

`flowTimeoutSeconds` is `null` by default, which waits until the user finishes or cancels. Set it for unattended environments such as CI emulators, where nobody can complete the browser step.

## Android opens an Auth Tab and needs a new setup

This applies to Flutter apps only. `oidc_android` no longer uses `flutter_appauth`. It opens the Auth Tab API, which falls back to a Custom Tab on browsers without it.

1. Remove the `appAuthRedirectScheme` placeholder from `android/app/build.gradle`, and any redirect `<intent-filter>` you added to `MainActivity` for the old SDK.
2. Set `minSdkVersion` to 23 or higher. `oidc_android` 1.x declares 21 but depends on `androidx.browser` 1.10, which needs 23, so a lower value fails the manifest merge.
3. Make `MainActivity` extend `FlutterFragmentActivity`, because Auth Tab returns its result through the Activity Result API:

```kotlin
import io.flutter.embedding.android.FlutterFragmentActivity

class MainActivity : FlutterFragmentActivity()
```

A plain `FlutterActivity` fails with a `NO_COMPONENT_ACTIVITY` error in 1.0.

!!! warning
    Version 1.0 captures the redirect only through Auth Tab, which needs a recent Chrome. On other browsers the user is left on a blank tab. [oidc 3](oidc-3.md) restores a fallback receiver and changes the Android setup again, so if you are upgrading past 1.0, follow that page for the final setup.

## iOS and macOS use one package

This applies to Flutter apps only. `oidc_ios` and `oidc_macos` are replaced by `oidc_darwin`, which serves both platforms. Apps that depend on `oidc` need no change. If your `pubspec.yaml` lists `oidc_ios` or `oidc_macos` directly, replace them with `oidc_darwin: ^1.0.0`.

macOS no longer uses `flutter_appauth` either, and neither platform needs the `CFBundleURLTypes` entry in `Info.plist` that the old setup asked for. The system browser session registers the scheme at runtime, so you can remove that entry. The deployment targets are iOS 13 and macOS 10.15, and the plugin builds with Swift Package Manager, which is why `oidc` needs Flutter 3.41. macOS still needs the network client entitlement in both entitlements files.

## rxdart is gone

`oidc_core`, `oidc_web_core` and `oidc` no longer depend on `rxdart`. The public API did not change: `userChanges()` still returns `Stream<OidcUser?>` and `currentUser` still works. If your own code imports `package:rxdart`, add it to your `pubspec.yaml`.

Only code that subclasses `OidcUserManagerBase` notices more. The protected `userSubject` is now an `OidcValueStream<OidcUser?>`, so `userSubject.valueOrNull` becomes `userSubject.value`. `OidcValueStream` is not itself a `Stream`: code that listened to `userSubject` directly listens to `userSubject.stream`.

## Other changes worth knowing

- `jose_plus`, `crypto_keys_plus` and `x509_plus` now live in this repository and are versioned 1.0.0. `oidc` and `oidc_core` depend on `jose_plus: ^1.0.0`. This only matters if your app imports `jose_plus` directly, in which case raise its constraint. They require Dart 3.5 or newer.
- `OidcWebStore` from `oidc_web_core` encrypts the `secureTokens` namespace with WebCrypto. Existing plaintext values are read and re-encrypted on their next write, so nobody is logged out. `OidcDefaultStore`, which Flutter web apps use, is not covered: without a `secureStorageInstance` it keeps tokens in `localStorage` in plaintext.
- Native browser events (opened, redirect received, cancelled, failed) reach the app through `manager.events()`.
- Newly supported: DPoP, pushed authorization requests, JAR and JARM, token introspection, token exchange and dynamic client registration helpers in `oidc_core`.
