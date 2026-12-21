---
description: "Detect that a user ended their session at the identity provider with OpenID Connect Session Management in package:oidc (web) and alternatives on native platforms."
---

# Session management

A user can end their session at the identity provider (the OP) while your app still holds valid-looking tokens: they sign out in another tab, an admin revokes them, or the session expires. [OpenID Connect Session Management 1.0](https://openid.net/specs/openid-connect-session-1_0.html) gives the app a way to notice.

`package:oidc` supports it on web only. This is deliberate, and it won't change on native platforms. On Android, iOS, macOS, Windows and Linux, use the signals listed [below](#detecting-an-ended-session-on-native-platforms).

## How it works on web

The provider publishes a `check_session_iframe` in its discovery document. The app embeds that page in a hidden iframe it controls, posts `"$clientId $sessionState"` into it, and reads back the provider's answer: `unchanged`, `changed` or `error`. The provider computes the answer from its own session cookie in the browser that loads the iframe.

Turn it on through `sessionManagementSettings`:

```dart
settings: OidcUserManagerSettings(
  redirectUri: redirectUri,
  sessionManagementSettings: const OidcSessionManagementSettings(
    enabled: true,
    interval: Duration(seconds: 5),
  ),
),
```

| Setting | Default | Meaning |
| --- | --- | --- |
| `enabled` | `false` | Whether to monitor the session. |
| `interval` | 5 seconds | How often to ask the provider. |
| `stopIfErrorReceived` | `true` | Stop polling if the provider answers `error`. |
| `endSessionConfirmationTimeout` | 10 seconds | How long the post-logout check waits for an answer; see [Confirming logout](#confirming-logout-at-the-provider). |

Monitoring starts for a signed-in user only when all three hold: it's enabled, the discovery document has a `check_session_iframe`, and the user's token response carried a `session_state`. Otherwise the manager logs a message and doesn't monitor.

When the provider answers `changed`, the manager stops polling and runs a `prompt=none` re-authorization. If the provider still has a session, the user is renewed without interaction. If it answers with an error, the manager forgets the user (unless `supportOfflineAuth` is on), so `userChanges()` emits `null`.

## Why it's web-only

The check depends on the cookie held by the browser that loads the iframe. Native apps can't provide that:

- [RFC 8252 §8.12](https://datatracker.ietf.org/doc/html/rfc8252#section-8.12) requires native apps to sign in through an external user-agent, the system browser, not an embedded WebView. The app therefore has no browser surface of its own to host `check_session_iframe`.
- A separate WebView created only to poll the session doesn't fix that. [Session Management §3.2](https://openid.net/specs/openid-connect-session-1_0.html#RPiframe) ties the answer to the cookie in the user-agent that did the sign-in, which is the external browser. A fresh WebView has no such cookie and could only ever answer `changed`.

## Detecting an ended session on native platforms

Use these instead. None is instant like iframe polling; they fire the next time the app uses a token, not the moment the provider's session ends.

- `OidcTokenRefreshFailedEvent` on `manager.events()`: a terminal automatic-refresh failure such as `invalid_grant`, delivered the next time the token refreshes.
- `OidcUserInfoFailedEvent` on `manager.events()`: a `401` from the userinfo endpoint, delivered the next time it's called.
- Back-channel logout, if your provider supports it and you run your own backend that receives it and tells the app. Front-channel logout is web-only in this package: the native implementations don't listen for it.
- [OpenID Connect Native SSO for Mobile Apps](https://openid.net/specs/openid-connect-native-sso-1_0.html), if several apps from one vendor need to share a signed-out state.

```dart
manager.events().listen((event) {
  if (event is OidcTokenRefreshFailedEvent || event is OidcUserInfoFailedEvent) {
    // The session may have ended at the provider; ask the user to sign in again.
  }
});
```

## Confirming logout at the provider

With session management enabled, the provider advertising a `check_session_iframe`, and a `session_state` on the signed-in session, `logout()` asks the iframe once more about the session it just ended. It does this after the provider's end-session response arrives, including a web `samePage` logout resumed on the reloaded page. The answer comes as an `OidcEndSessionConfirmationEvent`.

| `outcome` | Meaning |
| --- | --- |
| `changed` | The answer you'd expect after a successful logout, but not proof of it. |
| `unchanged` | The provider still considers the session alive, so the provider-side logout didn't take. For example, the user declined to sign out of the provider ([RP-Initiated Logout §2](https://openid.net/specs/openid-connect-rpinitiated-1_0.html#RPLogout) lets the provider ask). The app is still logged out locally. |
| `error` | The iframe answered `error` or something unknown, or the probe failed. |
| `timedOut` | No answer within `endSessionConfirmationTimeout`. |

Only `unchanged` is reliable. `changed` also appears when the logout didn't happen: browsers that block or partition third-party cookies (Safari and Firefox do by default) can make a cookie-based provider answer `changed` to every call ([Session Management §5.1](https://openid.net/specs/openid-connect-session-1_0.html#ThirdPartyContent)), and changes to unrelated sessions can produce false positives ([§3.2](https://openid.net/specs/openid-connect-session-1_0.html#OPiframe)).

The check runs in the background. The user is forgotten and `userChanges()` emits `null` without waiting for it, so the event usually arrives afterward. The manager takes no action on the outcome. It doesn't re-authenticate with `prompt=none`, which would sign the user back in. What to do, such as telling the user they're still signed in at the provider, is up to your app. No event is emitted on platforms without session monitoring (everything except web), or if the manager is disposed or a new session starts before the provider answers.

With the web `samePage` navigation mode, the end-session response is handled during `init()` on the reloaded page, so subscribe to `events()` before calling `init()`:

```dart
manager.events().listen((event) {
  if (event case OidcEndSessionConfirmationEvent(
    outcome: OidcEndSessionConfirmationOutcome.unchanged,
  )) {
    // Logged out of this app, but still signed in at the provider.
  }
});
await manager.init();
```

## See also

- [Usage](oidc-usage.md) for the other settings and events.
