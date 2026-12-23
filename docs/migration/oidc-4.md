# Upgrading to oidc 4.0

Version 4.0 is a set of correctness fixes that change behaviour for a few groups of apps: Android apps that set Custom Tabs options, apps that use dynamic client registration, and code that touches the PKCE `code_verifier` directly. Most apps upgrade without changes.

| Package | From | To |
| --- | --- | --- |
| oidc | 3.0.1 | 4.0.0 |
| oidc_core | 2.1.0 | 3.0.0 |
| oidc_android | 2.0.1 | 3.0.0 |
| oidc_web_core | 1.1.1 | 1.2.0 |
| oidc_loopback_listener | 1.0.0 | 1.1.0 |
| oidc_desktop | 1.0.2 | 1.1.0 |
| oidc_darwin | 1.1.1 | 1.1.2 |
| oidc_default_store | 1.1.1 | 1.1.2 |
| oidc_platform_interface, oidc_web, oidc_linux, oidc_windows | 1.0.2 | 1.0.3 |

## Before you start

```yaml
dependencies:
  oidc: ^4.0.0
  oidc_core: ^3.0.0
```

Pure Dart apps upgrade `oidc_core` to `^3.0.0` and `oidc_web_core` to `^1.2.0`. The Android section does not apply to them.

## Android Custom Tabs options now take effect

This affects Flutter apps on Android that set options on `OidcNativeOptionsAndroid`. Before 4.0, most of its options were accepted and then dropped on the way to the browser. Now they are applied:

`showTitle`, `urlBarHidingEnabled`, `shareState`, `closeButtonPosition`, `colorSchemes`, `partialCustomTabs` and `rawIntentExtras`.

If you set any of these, expect the browser to change the first time you run 4.0. `showTitle` defaults to `true` and `urlBarHidingEnabled` to `false`, and both are always sent, so on the Custom Tabs path the toolbar now shows the page title even if you set nothing. Pass `showTitle: false` to keep the old look. Options with no default, such as `colorSchemes`, `partialCustomTabs` and `closeButtonPosition`, keep the browser default.

These seven are Custom Tabs settings. Auth Tab has no equivalent, and Auth Tab is the path taken whenever the host activity is a `ComponentActivity` such as `FlutterFragmentActivity`, which is the recommended setup. On that path they are still ignored. Only `ephemeralBrowsing` and `flowTimeoutSeconds` apply on both paths. The result looks inconsistent: the same options work with a plain `FlutterActivity` and do nothing with `FlutterFragmentActivity`.

To make the options apply everywhere, pin the Custom Tabs path:

```dart
OidcPlatformSpecificOptions(
  android: OidcNativeOptionsAndroid(
    useAuthTab: OidcAuthTabMode.never,
    showTitle: false,
  ),
)
```

`useAuthTab` is honoured for the first time too. `OidcAuthTabMode.force` on a host that is not a `ComponentActivity` now fails with `NO_COMPONENT_ACTIVITY` instead of opening a Custom Tab. `never` uses the redirect receiver from [oidc 3](oidc-3.md), so the `oidcRedirectScheme` placeholder has to be set.

## The registered token_endpoint_auth_method wins

This affects apps and Dart programs that register a client dynamically. `OidcClientAuthentication.fromRegistrationResponse` used to prefer your `preferredMethod` over the `token_endpoint_auth_method` the provider returned. Now the provider's value wins, as OpenID Connect Core requires. Your preference is only used when the provider's response does not state a method.

The manager-level dynamic registration setting, new in 4.0, works the same way:

```dart
OidcUserManagerSettings(
  dynamicClientRegistration: OidcDynamicClientRegistrationSettings(
    buildRequest: buildRequest,
    // Only used when the provider's response has no token_endpoint_auth_method.
    preferredTokenEndpointAuthMethod: 'client_secret_post',
  ),
)
```

If you set the preference to override the provider, the client now authenticates with the registered method. The old behaviour only worked against a provider lax enough to accept a method it had not registered.

## The PKCE code_verifier only comes from secure storage

This affects code that subclasses `OidcUserManagerBase`, custom hooks that build an authorization response, and anything reading these fields.

- `OidcAuthorizeResponse.codeVerifier` is removed. A `code_verifier` in a redirect is ignored, because it is attacker-controlled input.
- `OidcAuthorizeState.codeVerifier` is removed. A `code_verifier` inside a stored `state` payload is no longer used.

If you synthesize a response that needs a verifier, store it with `setStateCodeVerifier` on the store. Apps that never touch these classes have nothing to do. The only visible effect is for a sign-in started on an `oidc` version before 2.0 and still pending when the app upgrades, inside the 24-hour stale-state window. That attempt now fails with `invalid_grant` and the user signs in again.

## Multi-audience id_tokens are accepted by default

This relaxes a check added in [oidc 1](oidc-1.md). An id_token whose `aud` contains your client id is accepted even when it lists other audiences, as long as `azp` is present and equals your client id. A token without `azp`, or with another client's `azp`, is still rejected. `allowedAudiences` stays available as a strict allowlist if you want to restrict the audiences.

## Other changes worth knowing

- `loginHybridFlow` and manager-level dynamic client registration are new in `oidc_core`. Hybrid logins reject a response type that is only `code`, because that would not be a hybrid flow.
- Issuer discovery by WebFinger is new.
- On the web, the new `flowTimeoutSeconds` bounds the interactive flow. A timeout throws an `OidcException` whose `extra['reason']` is `flow_timeout`, not a `TimeoutException`.
- `oidc_loopback_listener` captures `form_post` bodies and fragments, which desktop hybrid and implicit flows use.
