---
description: "Get a valid access token with OidcUserManager.getAccessToken() and attach it to requests made with dio or package:http."
---

# Using the access token

`package:oidc` gives you an `access_token`. What you send it to, and how, is up to your app. This page shows how to get a fresh token and attach it to requests with `dio` and `package:http`.

## Getting the access token

Use `OidcUserManager.getAccessToken()`. It returns an access token that is guaranteed to stay valid for at least `minValidity` (30 seconds by default), refreshing it first only when it would not be:

```dart
final accessToken = await userManager.getAccessToken();
```

It does three things that reading the token yourself doesn't:

* It refreshes only when needed. A token that's still fresh comes back without a network call.
* It shares one refresh between concurrent callers. If ten parallel requests all find a stale token, they wait on a single refresh-token exchange. This matters when the provider rotates refresh tokens: each exchange invalidates the previous refresh token, so a second concurrent exchange would present a dead token, and the provider may then revoke the active one and log the user out (see [RFC 9700 §4.14.2](https://www.rfc-editor.org/rfc/rfc9700.html#section-4.14.2)).
* It tells you when a login is required. You get a typed exception, not an OAuth error string to match on.

```dart
try {
  final accessToken = await userManager.getAccessToken();
  // ... send the request
} on OidcInteractionRequiredException {
  // The session cannot be renewed silently, so start an interactive login.
  await userManager.loginAuthorizationCodeFlow();
}
```

| Situation | Result |
| --- | --- |
| No signed-in user | returns `null` (a state, not an error) |
| Called from one of your hooks or settings callbacks during start-up or a refresh, or from your own `saveUser()` | returns the current token if it is fresh, otherwise `null`, even with a user signed in. Don't show a login page for it |
| Token still valid for `minValidity` | returns it unchanged, no network call |
| Token stale, refresh succeeds | returns the NEW access token |
| Token stale, no refresh token | throws `OidcInteractionRequiredException` |
| Refresh refused with `invalid_grant` | signs the user out and throws `OidcInteractionRequiredException` |
| Refresh refused with another error, such as `invalid_client` | throws `OidcInteractionRequiredException`; the user stays signed in |
| Refresh brings an ID token that isn't accepted | throws `OidcException` with `kind == OidcTokenRefreshFailureKind.transient`; the user stays signed in |
| Refresh failed for a recoverable reason (network, 408, 429, 5xx), `supportOfflineAuth` off | throws `OidcException` with `kind == OidcTokenRefreshFailureKind.transient` |
| Refresh failed for a recoverable reason, `supportOfflineAuth` on | returns the cached token, even if it has expired |
| The provider asked to wait with [`Retry-After`](oidc-offline-auth.md#retry-after) | no network call: returns the cached token while it is valid, and after that does the same as after a recoverable failure |
| Offline, waiting for the next scheduled retry, token not expired | returns the cached token, no network call |
| Offline, waiting for the next scheduled retry, token expired | tries the server if the last attempt was at least 30 seconds ago, otherwise returns the expired cached token |

With offline authentication on, a failed refresh schedules a retry with backoff (see [Offline authentication](oidc-offline-auth.md#tune-refresh-timing)). While that retry waits, `getAccessToken()` sends at most one refresh request every 30 seconds, and none while the cached token is still valid, so calling it before every request can't flood the server during an outage. The token you get back during an outage may already be expired. Once the server is reachable again, you get a fresh one within about 30 seconds. If your app needs to know, check `userManager.isInOfflineMode` or the token's expiry, and on a 401 from your API call `getAccessToken(forceRefresh: true)` before treating the user as signed out.

Pass `forceRefresh: true` to exchange unconditionally (this also skips the offline backoff wait), or a larger `minValidity` when your request may take a while to reach the resource server.

You can also read the raw token from the user object (`userManager.currentUser?.token.accessToken`, or the `userManager.userChanges()` stream). That gives you the current value with no freshness guarantee, which is fine for display or diagnostics, or when you manage renewal yourself.

### Silent re-authentication

When the session has no refresh token (for example, a public web client whose provider doesn't issue one), `signInSilent()` renews from the provider's own session cookie. It sends a `prompt=none` request in a hidden iframe:

```dart
final user = await userManager.signInSilent();
```

It tries the refresh-token grant first when there is a refresh token, and shares the in-flight exchange with `getAccessToken()`, `refreshToken()` and the automatic refresh. It throws `OidcInteractionRequiredException` when the provider answers `login_required`, `interaction_required`, `consent_required` or `account_selection_required`.

The `prompt=none` half is **web-only**. Android, iOS, macOS and desktop have no hidden equivalent: the request would open a Custom Tab, an authentication sheet or a browser window. There, `signInSilent()` is refresh-token renewal only. With no refresh token it opens nothing and throws `OidcSilentSignInUnavailableException`, a subclass of `OidcInteractionRequiredException`, so an existing `on OidcInteractionRequiredException` handler still starts an interactive login. Check for the subclass if you need to tell "this platform can't renew silently" apart from a real `login_required` from the provider. To send the visible `prompt=none` request anyway (for example to pick up an existing desktop browser session on first launch), set `allowVisiblePromptNoneOnNative: true` in `OidcUserManagerSettings`. On Android, iOS and macOS in the default mode, that request never waits for another sign-in in progress: it throws `OidcInteractionInProgressException` instead. Desktop has no sign-in queue, so there the request opens its browser even while another flow is open.

Even on web, the hidden iframe depends on the provider session cookie being readable in a third-party context, which Safari's ITP blocks and Chrome restricts. Prefer a refresh token where your provider can issue one.

### Several tabs or windows

The tabs of a web app share the stored session. Only one of them refreshes it at a time. The others wait, then take the session that tab has saved, so every refresh token is sent once. You don't have to do anything for that, and it covers the automatic refresh, `getAccessToken()`, `refreshToken()` and the start of the app.

- A sign-out in one tab reaches the others when they next refresh, and so does a sign-in with another account. `userChanges()` reports it. A `getAccessToken()` call that finds this out returns `null`, never the token of the other account.
- The tabs also save and delete the stored session one at a time. So a sign-out or a sign-in stays, even if another tab is just saving a refresh. The exception is a tab that hangs in the middle of a write: it still finishes that write when it goes on.
- A closed tab doesn't hold up the others. If one hangs during a refresh, another takes over after 30 seconds, or later if you set a long `httpTimeout`. If one hangs while it saves, the others go on after 3 seconds. A sign-out never waits longer than 6 seconds for them.
- This needs [Web Locks](https://developer.mozilla.org/en-US/docs/Web/API/Web_Locks_API), which browsers offer on `https` and `localhost`. Where they are missing, two tabs may refresh at the same moment. The one whose refresh is refused then looks in the store for up to 10 seconds for the session of the other. And a tab that saves its refresh at the very moment of a sign-out or sign-in in another tab can overwrite it there.
- Tabs count as one app when they have the same issuer, client ID and manager `id`.

On desktop, two running copies of an app don't wait for each other, although they read and write the same store. Allow only one copy to run, or give each copy its own manager `id`, and with it its own session. If they have to share one session, override `runExclusively()` in your own subclass of `OidcUserManager` and lock a file there, a different one for each `name`, for example with [`RandomAccessFile.lock()`](https://api.dart.dev/dart-io/RandomAccessFile/lock.html).

## Sending the token

The general idea is that when you are sending a request, you first get the access token, then add it as an `Authorization` header.

```dart
const kAuthorizationHeader = 'Authorization';

Future<void> tryAppendAccessToken(
  OidcUserManager userManager,
  Map<String, dynamic> headers,
) async {
  if (headers.containsKey(kAuthorizationHeader)) {
    // do nothing if header already exists.
    return;
  }
  final accessToken = await userManager.getAccessToken();
  if (accessToken == null) {
    // do nothing if there is no access token.
    return;
  }
  headers[kAuthorizationHeader] = 'Bearer $accessToken';
}
```

### DPoP-protected resources

When you enabled DPoP (`OidcUserManagerSettings.dpop`), your access token is sender-constrained (RFC 9449) and sending it as a plain `Bearer` throws that guarantee away. Mint a proof for each request with `createDPoPProof` and send the pair: `Authorization: DPoP <token>` plus a `DPoP: <proof>` header:

```dart
Future<void> tryAppendDPoPAccessToken(
  OidcUserManager userManager,
  Uri uri,
  String method,
  Map<String, dynamic> headers,
) async {
  final accessToken = await userManager.getAccessToken();
  if (accessToken == null) {
    return;
  }
  // Pass the same access token you are about to send, so the proof's `ath`
  // claim matches it even if the call above just refreshed.
  final proof = await userManager.createDPoPProof(
    uri: uri,
    method: method,
    accessToken: accessToken,
  );
  headers[kAuthorizationHeader] =
      proof == null ? 'Bearer $accessToken' : 'DPoP $accessToken';
  if (proof != null) {
    headers[oidcDPoPHeaderName] = proof;
  }
}
```

`createDPoPProof` returns `null` when DPoP is not enabled, so the same helper works for both configurations.

A resource server may demand a nonce (RFC 9449 §8): it answers `401` with `error="use_dpop_nonce"` and a `DPoP-Nonce` header. Feed that nonce back and retry once:

```dart
final nonce = response.headers[oidcDPoPNonceHeaderName.toLowerCase()];
if (response.statusCode == 401 && nonce != null) {
  userManager.cacheDPoPNonce(uri, nonce);
  // mint a fresh proof and send the request again, once.
}
```

`userManager.dpopThumbprint` exposes the RFC 7638 thumbprint of the session proof key, the value the provider binds the token to as `cnf.jkt`.

## package:dio

Best practice is to create an [interceptor](https://pub.dev/packages/dio#interceptors) that is aware of the current `OidcUserManager`.

### Interceptor example

```dart
import 'package:dio/dio.dart';
import 'package:oidc/oidc.dart';

class OidcUserManagerInterceptors extends Interceptor {
  const OidcUserManagerInterceptors({
    required this.userManager,
  });

  final OidcUserManager userManager;

  @override
  Future<void> onRequest(
    RequestOptions options,
    RequestInterceptorHandler handler,
  ) async {
    await tryAppendAccessToken(userManager, options.headers);
    handler.next(options);
  }
}
```

### Usage example

```dart
dio.interceptors.add(OidcUserManagerInterceptors(userManager: manager));
```

## package:http

Best practice is to create your own `Client` that wraps around another `Client`.

### Client example
```dart
import 'package:http/http.dart';
import 'package:oidc/oidc.dart';

/// Wraps an http client to automatically add the `Authorization` header.
class OidcHttpClient extends BaseClient {
  OidcHttpClient({
    required this.originalClient,
    required this.userManager,
  });

  final Client originalClient;
  final OidcUserManager userManager;

  @override
  Future<StreamedResponse> send(BaseRequest request) async {
    await tryAppendAccessToken(userManager, request.headers);
    return originalClient.send(request);
  }
}
```

### Usage example

```dart
final client = OidcHttpClient(
  originalClient: Client(),
  userManager: manager,
);
// client.get(...);
// client.post(...);
```
