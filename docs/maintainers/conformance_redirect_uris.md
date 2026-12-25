# Redirect URIs in the conformance runs

The E2E suite registers a redirect URI with every OpenID Foundation conformance plan it creates. On Android, iOS and macOS (native sheet) the example app receives redirects on the private-use scheme `com.bdayadev.oidc.example`.

## The two forms

| Runs | Redirect URI |
|---|---|
| Every login plan (Basic, Config, Hybrid, Implicit, Form Post, Dynamic) | `com.bdayadev.oidc.example:/oauth2redirect` |
| The logout plans and the multi-manager lifecycle suite | `com.bdayadev.oidc.example://oidc-conformance/oauth2redirect` |

The first form is the one RFC 8252 section 7.1 describes for a private-use scheme: no authority, a single slash after the scheme. It stays the recommendation for real apps.

The second form exists because of how the conformance suite builds `session_state`. Every logout plan computes it on the authorization request from the redirect's origin, `scheme://host` (the suite's `GenerateSessionState` condition). A redirect with no host makes that step throw, so the suite never redirects and the plan cannot run at all. Adding the authority `oidc-conformance` gives the suite an origin.

## Why the app still receives it

Everything that claims redirects for the app matches on the scheme alone:

- iOS: `ASWebAuthenticationSession` is given the scheme as its callback scheme. The app registers no URL scheme in `Info.plist`.
- macOS: the same session API, and `CFBundleURLSchemes` in `macos/Runner/Info.plist` lists the scheme.
- Android: `oidc_android`'s redirect activity filters on `android:scheme` only, supplied by the `oidcRedirectScheme` manifest placeholder. When the flow's redirect URI has a host, the plugin also checks that the incoming redirect has the same host.

`test/redirect_scheme_registration_test.dart` fails if any of these starts matching on a host or path.

## What stays skipped

Front-Channel Logout has the provider load the RP's `frontchannel_logout_uri`, a page the RP serves over http(s), in an iframe during logout. An app that receives redirects on a private-use scheme serves no such page, so that plan is reported as skipped on Android, iOS and macOS (native sheet). The logout itself is covered by the RP-initiated logout plan.

Back-Channel Logout and Session Management are skipped for their own reasons, given in `integration_test/shared_e2e.dart`.
