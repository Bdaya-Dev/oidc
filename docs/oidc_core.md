---
description: "oidc_core is a pure Dart implementation of the OpenID Connect specification: models, requests and OidcUserManagerBase, with no browser or Flutter dependency."
---


# [![package:oidc_core][package_image]][package_link]

`oidc_core` is written in pure Dart and maps the OIDC spec to Dart classes. It runs on every Dart platform, but it can't open a browser or receive a redirect by itself, so on its own it can't complete a login. For a Flutter app, use [package:oidc](oidc-getting-started.md), which builds on it. For a Dart web app, use [package:oidc_web_core](oidc_web_core.md).

The [CLI example](https://github.com/Bdaya-Dev/oidc/blob/main/packages/oidc_core/example/main.dart) shows how to run the authorization code flow in a terminal, using [package:oidc_loopback_listener](oidc_loopback_listener.md) to receive the redirect.

```bash
dart pub add oidc_core
```

## OidcUtils

### getOpenIdConfigWellKnownUri

Appends `.well-known/openid-configuration` to any `Uri`.

## OidcReadOnlyStore + OidcStore

The interface you implement to persist a session. The manager uses it to store state, tokens and similar data.

It is inspired by [oidc-client-ts](https://github.com/authts/oidc-client-ts/blob/main/src/StateStore.ts), with one addition: namespaces. Instead of maintaining several stores, you write one store that decides where to put each value based on its namespace.

### OidcStoreNamespace

An enum with all the namespaces:

- `session`: Stores ephemeral information, such as the current state id and nonce.
- `state`: Stores states, this maps state id to state data.
- `stateResponse`: Stores unprocessed state responses, all the data stored in this namespace are `Uri`s that were the result of a redirect, which the app hasn't processed yet.
- `request`: Stores unprocessed requests from the openid provider (mainly frontchannel logout).
- `discoveryDocument`: caches discovery documents.
- `secureTokens`: stores sensitive tokens, like `access_token` and `id_token`.

!!! info "Web"
    On web, the external `redirect.html` page reads and writes the store directly, so a custom store must use the same keys and locations as that page. [OidcDefaultStore](oidc_default_store.md) and [OidcWebStore](oidc_web_store.md) both do.

### OidcMemoryStore

An `OidcStore` that keeps everything in memory and persists nothing. Use it in CLI apps and tests. See [OidcMemoryStore](oidc_memory_store.md).

## OidcUserManagerBase

An abstract class with the platform-independent logic for running the flows and maintaining a user. A subclass supplies the platform parts, such as opening a browser.

Example implementations:

- CLI: example [here](https://github.com/Bdaya-Dev/oidc/blob/main/packages/oidc_core/example/cli_user_manager.dart)
- Flutter: `OidcUserManager` in [package:oidc](https://github.com/Bdaya-Dev/oidc/blob/main/packages/oidc/lib/src/managers/user_manager.dart)
- Dart Web: `OidcUserManagerWeb` in [package:oidc_web_core](https://github.com/Bdaya-Dev/oidc/blob/main/packages/oidc_web_core/lib/src/user_manager_web.dart)

### Migrating from 4.x

`OidcEndSessionRequest` no longer has a `const` constructor: remove `const` where you create one. Every request now
keeps a copy of the `extra` map you pass, so add parameters to the request, not to the map.

`reAuthorizeUser()` is gone. It was a protected method of `OidcUserManagerBase`, meant for subclasses, and had been
deprecated in favor of `signInSilent()`. Call `signInSilent()` instead:

```dart
// before
final user = await reAuthorizeUser();
// after
try {
  final user = await signInSilent();
} on OidcInteractionRequiredException {
  // The OP answered login_required, interaction_required, consent_required or
  // account_selection_required: sign the user in again, for example with
  // loginAuthorizationCodeFlow().
} on OidcException {
  // Every other error, such as access_denied or server_error.
}
```

If you relied on `reAuthorizeUser()` returning `null` and forgetting the user, catch both kinds together:

```dart
OidcUser? user;
try {
  user = await signInSilent();
} on OidcException catch (e) {
  // No answer from the OP, for example a network failure.
  if (e.errorResponse == null) rethrow;
  // Only an error from the authorization endpoint comes without an HTTP
  // request and response. A token endpoint error doesn't forget the user.
  if (e.rawRequest == null && e.rawResponse == null) {
    await forgetUser();
  }
}
```

The two differ in three ways:

- `signInSilent()` tries the refresh-token grant first. `reAuthorizeUser()` always sent a `prompt=none` request.
- On Android, iOS, macOS and desktop, `signInSilent()` sends `prompt=none` only if you set
  `OidcUserManagerSettings.allowVisiblePromptNoneOnNative`, because there the request opens a browser. Without a refresh
  token and without that setting it throws `OidcSilentSignInUnavailableException`. `reAuthorizeUser()` opened the browser.
- When the OP answers `prompt=none` with an error, `signInSilent()` throws and doesn't forget the user:
  `OidcInteractionRequiredException` for the four codes above, `OidcException` for the rest. `reAuthorizeUser()` returned
  `null` for any of them, and forgot the user on an error from the authorization endpoint unless `supportOfflineAuth` was
  on or a different session had signed in meanwhile. Keep those two conditions around `forgetUser()` if they apply to
  you. Errors from the token endpoint never forgot the user.

Reacting to a changed session from [session management](oidc-session-management.md) is unchanged: the manager still runs
its own `prompt=none` check and forgets the user in the same cases as before.

If your subclass overrode `reAuthorizeUser()`, for example to change what happens when the session changes, that override
is no longer called. With `@override` on it, the analyzer reports `override_on_non_overriding_member`. Without `@override`
nothing warns you, so search your code for the name. To change the reaction to a session change, override
`listenToUserSessionIfSupported(OidcUser? user)` instead. It starts the session monitor for the signed-in user, and its
`monitorSessionStatus` subscription is where the manager handles `OidcValidMonitorSessionResult(changed: true)`.

## OidcEvent

The base class for all events. Its `at` property records when the event occurred.

### OidcPreLogoutEvent

Occurs right before a stored session is deleted, for example by `forgetUser()` or `logout()`. It is not raised when a
session is kept. `currentUser` is null for a session that never signed anybody in; `unverifiedSubject` and
`unverifiedIssuer` then say whose local data to remove.

### OidcStoredSessionKeptEvent

Occurs when a stored session couldn't be used at start-up, or by `restoreSession()`, and was kept with nobody signed in.
`keptSession` holds the same value.

### OidcEndSessionConfirmationEvent

Occurs after an RP-initiated `logout()` when session management is enabled, the OP advertises a `check_session_iframe` and the ended session had a `session_state`. It carries what the OP's `check_session_iframe` answered for the ended session (OpenID Connect Session Management 1.0 §3.1): `outcome` is `changed` (the expected answer after a successful logout, but not proof of it: blocked third-party cookies can make the iframe answer `changed` for every call, §5.1, and unrelated sessions can cause false positives, §3.2), `unchanged` (the OP session is still alive, so the OP-side logout did not take; the only reliable signal), `error`, or `timedOut` (see `OidcSessionManagementSettings.endSessionConfirmationTimeout`). Logout does not wait for it, and the manager does not act on it. On a resumed web `samePage` logout it is emitted during `init()`, so subscribe to `events()` before calling `init()`.

## OidcPkcePair

Generates PKCE key pairs.

## OidcConstants_*

Classes that map OAuth and OpenID Connect constants to compile-time constants.


## OidcToken

A serializable token. It holds the `access_token`, `id_token` and related values received from the token endpoint.

Token properties are:

- `creationTime`: when the token was created.
- `scope`: scopes that this token allows.
- `accessToken`: The issued access token. This is used to request resources from the server.
- `tokenType`: How to use the token. This is almost always `Bearer`, which indicates the use in the authorization header `Authorization: Bearer {accessToken}`.
- `idToken`: the issued id token that contains information about the user.
- `expiresIn`: the duration starting from `creationTime`, in which this token is considered valid.
- `refreshToken`: the issued refresh token. If available, we use this to request new access tokens once they expire.
- `extra`: extra values to extend the token.

Only `creationTime` is required to create a token.

Create a token with one of these:

- `fromJson`: to deserialize a token that was serialized using `toJson`
- `fromResponse`: to create a token from a raw `OidcTokenResponse` that you get from the `/token` endpoint.

Tokens also provide these methods:

- `calculateExpiresAt`: calculates the exact datetime for the token to expire. This is calculated as `creationTime + expiresIn`.
- `calculateExpiresInFromNow`: calculates how much time left from now, for the token to expire, you can also override `now` and `creationTime` if you want. This is calculated as `expiresAt - now`.
- `isAccessTokenAboutToExpire`: determine if the access token is about to expire, with an optional `tolerance` parameter (defaults to 1 minute). you can also override the `now` and `creationTime` parameters.
- `isAccessTokenExpired`: determine if the access token has expired. It calls `isAccessTokenAboutToExpire` with `tolerance: Duration.zero`
- `toJson`: used to serialize the token into json.


## OidcUser

A wrapper around `OidcToken` that requires an `id_token`, so it can describe the user.

Create a user with `fromIdToken`, which takes these parameters:

- `OidcToken token`: the source token, this MUST contain `idToken`.
- `keystore`: the store that contains information about the public json web keys. When provided, signature
  verification is always strict (fail-closed): an id_token whose signature cannot be verified throws,
  and there is no opt-out. When omitted, the id_token is parsed but left unverified.

    !!! Info "Key rotation"
        A `kid` absent from the currently-loaded JWKS triggers one rate-limited, cache-busting JWKS refetch
        before failing (OpenID Connect Core 1.0 §10.1.1), so a routine signing-key rotation at the OP does not
        cause a spurious verification failure.

    !!! Warning "HS256 id_tokens"
        Some OPs (e.g. Auth0, for confidential clients by default) sign id_tokens with the symmetric `HS256`
        algorithm, keyed by the client secret rather than a JWKS-published key. Verifying these requires an
        `oct` key derived from the client secret to be present in `keystore`. `OidcUserManagerBase.init()`
        does this automatically when `clientCredentials` carries a `clientSecret`. Calling `fromIdToken`
        directly (bypassing the manager) must add that key itself.
- `attributes`: extra attributes to put with the user for customization.
- `userInfo`: the response from the `/userinfo` endpoint.

### Changing user properties

`OidcUser` is immutable, so changing a property means creating a new instance. Use these methods:

- `withUserInfo`: changes the response of the `/userinfo` endpoint.
- `replaceToken`: replaces the token that identifies the user with a new token, while leaving everything else.
    Refresh token rotation uses this to swap in the latest token.
- `setAttributes`: merges input attributes with existing attributes.
- `clearAttributes`: removes all attributes.

When a response for a signed-in user has no `id_token` (typically a refresh, which OpenID Connect Core §12.2 allows),
`replaceToken` keeps the previous id_token and records that in the token: `OidcToken.idTokenRetainedFromPriorResponse` is
`true`. The flag is persisted with the token, and `OidcToken.fromResponse` never takes it from a server response.

## ID token validation

`OidcUserManagerBase.validateUser` checks an id_token's claims and returns the list of problems it found. Which checks apply
can depend on the flow that produced the token, so `validateUser`, `validateAndSaveUser` and `createUserFromToken` take an
`OidcIdTokenValidationContext`:

```dart
const OidcIdTokenValidationContext({
  OidcIdTokenSource source = OidcIdTokenSource.tokenEndpoint,
  String? authorizationCode, // the code returned with the id_token, checked against c_hash
  String? accessToken,       // the access_token returned with the id_token, checked against at_hash
  Duration? maxAge,          // the max_age that was requested, checked against auth_time
});
```

The hash rules are judged from the response's own tokens. When a user is already signed in, the user built for a new
response keeps the previous session's access_token if the response returned none, so the access_token to check is passed in
the context. For `authorizationEndpoint`, `accessToken: null` means the response returned no access_token (`id_token`,
`code id_token`). For the other sources, `null` falls back to the user's own access_token. `createUserFromToken` fills
`accessToken` in from the response token it is given.

The `at_hash` and `c_hash` rules per `OidcIdTokenSource`:

| source | `at_hash` | `c_hash` |
|---|---|---|
| `authorizationEndpoint` (implicit, hybrid front channel) | required when the response returned an access_token, and must match it | required when the response returned a code, and must match it |
| `tokenEndpoint` (code exchange, password, device code) | checked when present | checked when present |
| `refresh` | checked when present, only if the refresh returned a new id_token | same |
| `storedSession` (`init()` revalidating the stored session) | checked when present, unless the stored id_token was retained from an earlier response | same |

An id_token retained from an earlier response (`idTokenRetainedFromPriorResponse`) was not issued with the current tokens,
so its hashes are never required. A refresh, and the stored session it produced, do not compare them either (§12.2). Any
other response that kept the previous id_token, such as a password re-login whose response has no id_token, still
compares a hash the kept id_token carries, as before.

### When validation fails

`validateAndSaveUser` returns `null` and clears the pending nonce. It does not touch the stored session or `currentUser`, so
a login or refresh response that fails validation leaves an already signed-in session in place.

A stored session that can't be used during `init()` is handled by the cached-token loader. With
`supportOfflineAuth` off it is deleted only on a definite answer: `invalid_grant`, a wrong signature or claim in the stored
ID token, or an expired ID token without a refresh token. When there are no keys to check it with, the refresh fails for
another reason or its new ID token isn't accepted, or the store or one of your callbacks throws, the session stays in the
store, no user is signed in, and `keptSession` and `OidcStoredSessionKeptEvent` say why. When the provider no longer
publishes the key that signed the ID token, the refresh token is used to get a new one. With `supportOfflineAuth` on, only
`invalid_grant` deletes the session. After `invalid_grant`, a newer session that another tab has saved is used instead.
`OidcUserManagerSettings.shouldRemoveInvalidToken` can override the choice; it isn't asked when the keys couldn't be
checked, or when the store or another callback threw. [Migrating to 6.0](oidc-migrating-to-6.md) lists each case. Either
way, if `init()` had already signed a user in with that session (by refreshing it, or by cache-first restoring it), that
user is signed out again.

A key set that can't be loaded (a timeout, a connection error or an error status, with no usable stored copy) is reported
as an `OidcKeySetUnavailableException`, whose `internalException` is what the fetch failed with.

### Migrating from 3.x

These are the breaking changes for code that subclasses `OidcUserManagerBase`:

- `validateUser({user, metadata, authorizationCode, maxAge})` is now `validateUser({user, metadata, context})`.
- `validateAndSaveUser({user, metadata, authorizationCode, maxAge, reactToUserInfoUnauthorized})` is now
  `validateAndSaveUser({user, metadata, context, reactToUserInfoUnauthorized})`.
- `createUserFromToken({..., authorizationCode, maxAge, ...})` is now `createUserFromToken({..., context, ...})`.
- `OidcIdTokenValidationContext.accessToken` is the access_token returned with the id_token. For the
  `authorizationEndpoint` source, `at_hash` is checked against it and never against the validated user's token.

Pass the old arguments through the context:

```dart
// before
validateUser(user: user, metadata: metadata, authorizationCode: code, maxAge: maxAge);
// after
validateUser(
  user: user,
  metadata: metadata,
  context: OidcIdTokenValidationContext(authorizationCode: code, maxAge: maxAge),
);
```

If you call `validateUser` or `validateAndSaveUser` for an id_token that came from the authorization endpoint, pass
`source: OidcIdTokenSource.authorizationEndpoint` and the access_token of that response as `accessToken` to get the
required-hash checks. Without `accessToken`, that source treats the response as having returned no access_token.

Behavior changes:

- `validateAndSaveUser` no longer deletes the stored token, user info and attributes when validation fails. If your subclass
  relied on that, remove the session yourself (for example with `forgetUser()`).
- `shouldRemoveInvalidToken` returning `false` now really keeps the stored token. Before, it had already been deleted.
- An implicit `id_token token` response whose id_token has no `at_hash` is now rejected (OpenID Connect Core §3.2.2.10).
- A refresh that keeps the old id_token no longer fails the `at_hash` check, either right away or when the app restarts.
- `at_hash` is compared with the access_token of the response that returned the id_token, not with one a signed-in user
  kept from an earlier response.
- When `init()` refreshes the stored session and the revalidation that follows fails, the refreshed user is now signed out
  even if `shouldRemoveInvalidToken` keeps the session in the store.

## Fetching the provider's keys (JWKS)

The keys at `jwks_uri` decide which signatures are trusted, so these limits apply to every fetch `oidc_core` makes:

- The URL must use `https`, as OpenID Connect Discovery 1.0 §3 requires. `http` is accepted only for a loopback host (`localhost`, `127.0.0.0/8` or `::1`), for a test provider on your own machine. A refused URL gets no request, and a copy of its keys already in the store isn't used either.
- Up to 5 redirects are followed (a browser applies its own limit), and each target must use `https`. Only an `http` loopback URL may redirect to an `http` loopback URL. A refused redirect isn't retried. Outside a browser, nothing is sent to a refused target. A browser follows redirects itself, so there only the URL the keys came from is checked, after the requests were made; browsers also block `http` requests from an `https` page as mixed content.
- Each request is given 10 seconds. If you set `OidcUserManagerSettings.httpTimeout`, that value applies instead. With `httpRetry`, every attempt is a request of its own. So is every redirect, except in a browser, where a request and its redirects share the time.
- A response larger than 1 MiB is refused and isn't retried.

The manager takes keys from the `jwks_uri` of the discovery document it is using now. When a provider moves its keys to a new URL, the old URL is no longer read, and its keys are no longer trusted. Keys you add to your own `keyStore` stay. A key URL that can't be loaded, yours or the provider's, doesn't stop the others from being tried. If none of the keys that did load matches, the load error is thrown.

### Upgrading

Earlier versions fetched an `http` `jwks_uri` from any host, and followed a redirect to one. Now a `jwks_uri` with an `http` URL that isn't loopback is refused, and sign-in fails. The fetch also fails when an `https` `jwks_uri` redirects to `http`. Keys stored by an earlier fetch are then used until they are older than `jwksCacheMaxAge`; without them, sign-in fails. Point the redirect at an `https` URL. The first rule mostly affects test setups:

- A provider in a container or on your network, such as `http://keycloak:8080` or `http://192.168.1.10`: serve it over `https`.
- A provider on your computer reached from the Android emulator as `http://10.0.2.2:8080`: run `adb reverse tcp:8080 tcp:8080`, use `http://localhost:8080` and set the provider's issuer to match, or serve it over `https`.

A fetch from a provider that takes more than 10 seconds to answer now fails too, with the same use of stored keys. Set `httpTimeout` to the longer time you need.

The manager also no longer adds the discovery `jwks_uri` to a `keyStore` you pass to it. If your app verifies its own JWTs with that object, use `manager.keyStore`, which reads the current `jwks_uri`, or add the URL to your store yourself.

## Discovery document issuer validation

Per OIDC Discovery 1.0 §4.3 / RFC 8414 §3.3, `OidcUserManagerSettings.strictIssuerValidation` (default `true`) rejects a
discovery document whose `issuer` does not match the issuer it was expected to describe. A rejected document is neither
persisted nor kept: after a failed `init()` every flow (including `getAccessToken()`, which used to return `null`)
throws instead of building a request, and a rejected background (cache-first) refresh keeps the previously validated
document and still re-verifies the restored session against it. Set `OidcUserManagerSettings.expectedIssuer` when a provider's issuer cannot be derived
from the discovery URL; `strictIssuerValidation: false` only warns instead of rejecting, for providers `expectedIssuer`
cannot describe either.

### Azure AD B2C

With B2C's default "Issuer (iss) claim" setting, the discovery `issuer` is not the discovery URL's prefix: the tenant
domain is replaced by the tenant GUID, the policy segment is dropped, and a trailing slash is added. For example,
`https://fabrikamb2c.b2clogin.com/fabrikamb2c.onmicrosoft.com/B2C_1_susi/v2.0/.well-known/openid-configuration` returns
`"issuer": "https://fabrikamb2c.b2clogin.com/775527ff-9a37-4307-8b3d-cc311f58d925/v2.0/"`. See Microsoft's
[token compatibility settings](https://learn.microsoft.com/azure/active-directory-b2c/tokens-overview#compatibility) and,
for custom policies, [`IssuanceClaimPattern`](https://learn.microsoft.com/azure/active-directory-b2c/jwt-issuer-technical-profile).

Options, most to least preferred:

1. Switch the user flow/custom policy's "Issuer (iss) claim" (`IssuanceClaimPattern` in custom policies) to
   `AuthorityWithTfp`, and use the matching `/tfp/.../.well-known/openid-configuration` discovery URL. The resulting
   issuer (`https://<host>/tfp/<tenant-GUID>/<policy>/v2.0/`) is exactly what that URL derives to, so no `expectedIssuer`
   is needed. This is Microsoft's documented option for OpenID Connect Discovery 1.0 compliance. The comparison is
   case-sensitive, so the discovery URL's tenant and policy segments must use the casing B2C emits in the issuer
   (otherwise set `expectedIssuer`).
2. Keep B2C's default issuer format and set `expectedIssuer` to the actual issuer B2C returns (as in the example above).
3. Last resort: set `strictIssuerValidation: false`.

### Microsoft Entra ID multi-tenant (`/common`, `/organizations`)

Entra's multi-tenant discovery `issuer` is a template (`https://login.microsoftonline.com/{tenantid}/v2.0`) rather than a
concrete URL. `OidcUtils.discoveryIssuerMatches` matches that template against an `expectedIssuer` pinned to a concrete
tenant (`https://login.microsoftonline.com/<tenant>/v2.0`), so pinning `expectedIssuer` is all a multi-tenant RP needs; see
[#389](https://github.com/Bdaya-Dev/oidc/issues/389).

### Other Entra authorities

| Authority | Discovery `issuer` | What to set |
| --- | --- | --- |
| Tenant by domain name, e.g. `.../contoso.onmicrosoft.com/v2.0` | `https://login.microsoftonline.com/<tenant-GUID>/v2.0` | Use the GUID authority, or `expectedIssuer` = that issuer |
| `.../consumers/v2.0` | `https://login.microsoftonline.com/9188040d-6c67-4c5b-b112-36a304b66dad/v2.0` (concrete, not a template) | `expectedIssuer` = that issuer |
| v1 `https://login.microsoftonline.com/common` | `https://sts.windows.net/{tenantid}/` | `expectedIssuer` = `https://sts.windows.net/<tenant-GUID>/` |

## OidcException

Most of the errors thrown by this library are of type `OidcException`.

It has these properties:

- `message`: a message that describes the error.
- `errorResponse`: the error response coming from the auth server, if it exists.
- `internalException` and `internalStackTrace`, if this error contains other internal errors. `toString()` ends with `cause: <internalException>` when there is one, so a dropped connection prints as `cause: ClientException: Connection closed before full header was received` instead of a bare `error: null`.
- `extra`: some extra parameters that describe the error, this can contain the raw `Request`/`Response` objects from `package:http`.

## OidcTokenEventsManager

Manages token events.

Load a token, then watch its `expiring` and `expired` streams.

## Issuer discovery with WebFinger

`OidcEndpoints.getIssuerViaWebFinger('joe@example.com')` finds the issuer for an identifier such as an email address or account URI ([OpenID Connect Discovery §2](https://openid.net/specs/openid-connect-discovery-1_0.html#IssuerDiscovery)). It normalizes the identifier first (`OidcUtils.normalizeWebFingerIdentifier`), only talks over HTTPS, and filters the `links` by `rel` on the client.

- Resolve the identifier to an issuer first, then pass that issuer to `OidcUserManager`. The manager doesn't run WebFinger for you.
- Treat the result as a hint. The manager checks that the discovery document's `issuer` matches it.
- Internationalized host names aren't supported. Convert them to their punycode A-label ([RFC 5891](https://www.rfc-editor.org/rfc/rfc5891)) before calling, or normalization throws.

## OidcEndpoints

Static methods for implementing parts of the OIDC spec yourself. These are the most common:

- `prepareAuthorizationCodeFlowRequest`: builds an authorization code request, creating the PKCE pair and the state parameter.
- `prepareImplicitFlowRequest`: builds an implicit flow request, creating the state parameter.
- `getProviderMetadata`: fetches and parses provider metadata from the well-known endpoint.
- `parseAuthorizeResponse`: parses the URI the authorization flow redirected to.
- `token`: calls the token endpoint.
- `userInfo`: calls the userinfo endpoint.
- `deviceAuthorization`: calls the device authorization endpoint.
- `revokeToken`, `introspect`, `pushAuthorizationRequest`: token revocation, introspection and pushed authorization requests.
- `registerClient`, `readClientConfiguration`, `updateClientConfiguration`: dynamic client registration.

[package_link]: https://pub.dev/packages/oidc_core
[package_image]: https://img.shields.io/badge/package-oidc__core-0175C2?logo=dart&logoColor=white