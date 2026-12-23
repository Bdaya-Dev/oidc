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
| Token still valid for `minValidity` | returns it unchanged, no network call |
| Token stale, refresh succeeds | returns the NEW access token |
| Token stale, no refresh token / `invalid_grant` | throws `OidcInteractionRequiredException` |
| Refresh failed for a recoverable reason (network, 5xx), `supportOfflineAuth` off | throws `OidcException` with `kind == OidcTokenRefreshFailureKind.transient` |
| Refresh failed for a recoverable reason, `supportOfflineAuth` on | returns the cached token, even if it has expired |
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

It tries the refresh-token grant first when there is a refresh token, and shares the in-flight exchange with `getAccessToken()`. It throws `OidcInteractionRequiredException` when the provider answers `login_required`, `interaction_required`, `consent_required` or `account_selection_required`.

The `prompt=none` half is **web-only**. Android, iOS, macOS and desktop have no hidden equivalent: the request would open a Custom Tab, an authentication sheet or a browser window. There, `signInSilent()` is refresh-token renewal only. With no refresh token it opens nothing and throws `OidcSilentSignInUnavailableException`, a subclass of `OidcInteractionRequiredException`, so an existing `on OidcInteractionRequiredException` handler still starts an interactive login. Check for the subclass if you need to tell "this platform can't renew silently" apart from a real `login_required` from the provider. To send the visible `prompt=none` request anyway (for example to pick up an existing desktop browser session on first launch), set `allowVisiblePromptNoneOnNative: true` in `OidcUserManagerSettings`. On Android, iOS and macOS in the default mode, that request never waits for another sign-in in progress: it throws `OidcInteractionInProgressException` instead. Desktop has no sign-in queue, so there the request opens its browser even while another flow is open.

Even on web, the hidden iframe depends on the provider session cookie being readable in a third-party context, which Safari's ITP blocks and Chrome restricts. Prefer a refresh token where your provider can issue one.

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
