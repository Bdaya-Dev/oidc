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

Each place that routes a redirect to the app matches on the scheme alone:

- iOS: `ASWebAuthenticationSession` is given the scheme as its callback scheme. The app registers no URL scheme in `Info.plist`.
- macOS: the same session API, and `CFBundleURLSchemes` in `macos/Runner/Info.plist` lists the scheme.
- Android: `oidc_android`'s redirect activity filters on `android:scheme` only, supplied by the `oidcRedirectScheme` manifest placeholder. When the flow's redirect URI has a host, the plugin also checks that the incoming redirect has the same host.

`test/redirect_scheme_registration_test.dart` reads the declared registrations (the macOS `Info.plist`, the Android Gradle placeholder and `oidc_android`'s manifest) and fails if one of them starts naming a host or path, or if the iOS app starts registering a URL scheme. It does not check what each platform does at run time; the conformance runs do.

## What stays skipped

Front-Channel Logout has the provider load the RP's `frontchannel_logout_uri` in an iframe during logout. package:oidc handles that request on the web only: on every other platform the plugin's front-channel request stream is empty, because the session lives in the app rather than in the browser. So the plan is reported as skipped everywhere except the web, linux and windows included. The suite's own verdict for these modules is REVIEW, since an iframe's load event fires even when the page failed, so a run where nothing served the page still came back as accepted. The RP-initiated logout plan covers the logout itself.

The RP-initiated logout modules still need a front- or back-channel logout URI registered. Off the web the harness registers the suite's own login page as a placeholder `frontchannel_logout_uri`. With a front-channel URI registered, the suite answers the end-session request with an https page that loads that URI in an iframe, and it redirects to `post_logout_redirect_uri` only after the iframe's load event. WebKit, which runs the sign-in sheet on iOS and macOS, blocks an http iframe inside an https page as mixed content and never fires that event, so an http placeholder left every logout waiting for a redirect that never came. Chromium treats `http://localhost` as secure, which is why Android and the desktop browsers were not affected. The login page is https and same-origin with the suite page that frames it, so it loads everywhere, and loading it does nothing for the client.

Back-Channel Logout and Session Management are skipped for their own reasons, given in `integration_test/shared_e2e.dart`.
