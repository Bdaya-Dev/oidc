# Migrating to 6.0

## A stored session is no longer deleted because it couldn't be checked

This applies with `supportOfflineAuth` off, the default. When start-up can't use the stored session, the table says
whether it is deleted. If it is kept, nobody is signed in, the session stays in the store and the manager raises an
`OidcStoredSessionKeptEvent`.

| At start-up | Stored session | `reason` | Can a later try succeed? |
|---|---|---|---|
| The provider's keys can't be loaded, its discovery document has no `jwks_uri`, or its key set is empty | kept | `keysUnavailable` | yes |
| The keys at hand may be out of date | kept | `keysNotCurrent` | yes |
| The refresh fails on the network, times out, gets a 5xx, 408 or 429, an OAuth error such as `temporarily_unavailable`, or a 2xx answer that isn't a token response | kept | `refreshUnavailable` | yes |
| The refresh is refused with an OAuth error other than `invalid_grant`, or gets any other 4xx answer, such as a 403 with an HTML page | kept | `refreshRefused` | no |
| The store can't save the checked session, or `getIdToken`, `getExpiresIn` or `isLoadedTokenAcceptable` throws | kept | `checkFailed` | yes |
| With the cache-first start, the check that follows `init()` can't read the store, or `shouldRemoveInvalidToken` throws | kept | `checkFailed` | yes |
| The refresh is refused with `invalid_grant` | deleted | | |
| The refresh works, but its new ID token has a wrong signature or claim | deleted | | |
| The stored ID token's signature is wrong | deleted | | |
| The provider no longer publishes the key that signed the stored ID token, and there is no refresh token or the refresh brings no new ID token | deleted | | |
| A claim such as `iss` or `aud` is wrong, or the stored data is malformed | deleted | | |
| The ID token has expired and there is no refresh token | deleted | | |
| `isLoadedTokenAcceptable` returns `false` | deleted | | |

Providers replace their signing keys from time to time. When the `kid` of the stored ID token isn't among the published
keys any more, start-up now uses the refresh token. A new ID token for the same user signs the user in. If the refresh
fails, the session is kept or deleted as in the table.

Without a refresh token, an access token that has expired no longer deletes the session at start-up. If the ID token is
still valid, the user is signed in, and `getAccessToken()` throws an `OidcInteractionRequiredException`. When the access
token expires while the app is running and there is no refresh token, the user is signed out, as before.

A refresh that is answered with a 408, a 429 or a 5xx is now always a `transient` failure, whatever OAuth error the body
holds. This also applies while the app is running, so such an answer doesn't sign the user out.

When `init()` itself can't read the store, it throws, and with the blocking start also when `shouldRemoveInvalidToken`
throws. `restoreSession()` throws in both cases. The session stays stored.

`OidcStoredSessionKeptEvent` carries the reason, and the OAuth error code and HTTP status when there are any.
`retryMayHelp` says whether a later try can succeed. The event is easy to miss when it is raised during `init()`, so
`keptSession` holds the same value until the session is signed in or removed.

Call `restoreSession()` to try again, for example when the network is back, when the app is resumed or from a button.
Nothing calls it by itself.

```dart
await manager.init();
if (manager.currentUser == null && (manager.keptSession?.retryMayHelp ?? false)) {
  // Offer "Try again", which calls manager.restoreSession().
}
```

When the discovery document can't be loaded and no copy of it is stored, `init()` throws, as before. The session stays
stored, but no event is raised, `keptSession` is null and `restoreSession()` throws the same error. Build a new manager
to try again.

With `supportOfflineAuth` on, start-up keeps and signs in as before, except that it also uses the refresh token when the
signing key is no longer published. If that refresh fails or brings no new ID token, nobody is signed in and the session
is kept. When start-up keeps a session without signing anybody in, it now raises the same event. The reason is
`sessionRejected` when the session was refused for good, for example with `invalid_grant`.

`logout()` now works on a kept session: it deletes it, revokes its tokens and ends the session at the provider. The
session is deleted first, so it is gone even if the user cancels the provider's page. `logout()` also clears the store
after an `init()` that failed, for example without a discovery document.

## A UserInfo 401 at start-up follows the refresh

With `supportOfflineAuth` off, when UserInfo rejects the stored access token and the refresh that follows fails, the
user is no longer signed in with the old token. The table above decides what happens to the session: `invalid_grant` or
a new ID token that is refused deletes it, and a refresh that fails on the network keeps it. No
`OidcUserInfoFailedEvent` is raised in these cases.

Nothing changes when there is no refresh token, or when the refresh works: the user stays signed in. With
`supportOfflineAuth` on, the user also stays signed in when the refresh fails, and `OidcUserInfoFailedEvent` is raised.

If you subclass the manager and call `validateAndSaveUser` with `reactToUserInfoUnauthorized: true`, it now throws the
refresh error in these cases.

## A failed key fetch has its own exception type

A key fetch that fails during sign-in or a refresh now throws `OidcKeySetUnavailableException` (kind `transient`)
instead of the fetch's own error, such as `OidcHttpTimeoutException` or `http.ClientException`. Catch
`OidcKeySetUnavailableException` and read `internalException` where you caught those types before. The `error` of the
refresh-failed event changes type the same way.

## `shouldRemoveInvalidToken` is not asked about keys

At start-up it isn't asked any more when the keys couldn't be loaded or aren't current, so returning `true` there no
longer deletes the session. Before 6.0 this happened when the keys failed during the refresh of a stored session. It
isn't asked either when the store or another callback threw. As before, it isn't asked when the stored ID token can't be
verified. That includes a refresh that fails after the signing key was found to be gone.

It is still asked when a user was built from the stored session and then:

- the refresh failed, including the refresh after a UserInfo 401;
- validation found a problem, such as an expired ID token or a wrong claim;
- `isLoadedTokenAcceptable` returned `false`.

Returning `true` deletes the session. Returning `false` keeps it, and the event has the reason of the failure:
`sessionRejected` when the session was refused for good, or for example `refreshUnavailable` after a network error.
`null` keeps the default, which now keeps the session after a temporary failure.

## `OidcPreLogoutEvent` means the session is being deleted

It is raised right before a stored session is deleted, and never when the session is kept. `forgetUser()` raises it
before deleting, and also for a session that never signed anybody in. That is why `currentUser` is now nullable.

To know whose local data to remove, record the id of the last user you saw on `userChanges()`. For a session stored
before your app started recording it, the event has `unverifiedSubject` and `unverifiedIssuer` when `currentUser` is
null. They are read from the stored ID token without verifying it. Use them only to choose which local data to remove,
never to show, grant or unlock anything, and match both, because a subject is only unique within one issuer. They are
null when the stored token can't be read. After a wrong signature they are the values of the token that failed.

```dart
manager.events().listen((event) {
  if (event case OidcPreLogoutEvent(:final currentUser, :final unverifiedSubject, :final unverifiedIssuer)) {
    final subject = currentUser?.claims.subject ?? unverifiedSubject;
    final issuer = currentUser?.claims.issuer ?? unverifiedIssuer;
    // Remove the local data of this subject at this issuer.
  }
});
```

## `refreshToken()` waits for the start-up check

With the cache-first start, `refreshToken()` now waits for the check of the stored session that is still running, as
`getAccessToken()` and `signInSilent()` already did. It returns `null` when nobody is signed in once the check is over.
The wait lasts as long as the check's requests, so set `httpTimeout` to bound it.

`init()`, the start-up check and `restoreSession()` run your hooks and settings callbacks. While one of them is running,
`refreshToken()`, `signInSilent()` and `getAccessToken()` called from such a hook or callback, or from a timer or
unawaited call it started, return `null` without sending a request. `getAccessToken()` still returns a token that is
fresh, and `refreshToken()` still sends an `overrideRefreshToken` other than the stored one. `restoreSession()` called
from there returns the current user at once.

A string or other value that isn't an error object now reaches the caller wrapped in an `OidcException`, in
`internalException`, when it is thrown from a refresh hook, from `getIdToken`, from `getExpiresIn` during
`refreshToken()`, or by the store while a session is saved.

A refresh of a user restored from the store needs the provider's keys, also when the answer has no new ID token.

## A sign-in during the start-up check starts afresh

With the cache-first start, a sign-in made while the stored session is still being checked doesn't build on the
restored user. Their refresh token, attributes and UserInfo aren't taken over, and somebody else can sign in.

## Signing out wins over work that is still running

A sign-in that is still running when you call `logout()` or `forgetUser()` returns `null` and stores nothing. A refresh
or a start-up check that finishes after a sign-in or a sign-out doesn't overwrite it.

When a `logout()` fails, for example because the user cancels it, a refresh or start-up check goes on and the user stays
signed in. A sign-in that was still running ends all the same, unless its session was already being saved.

## Replace `redirect.html` one last time

On the web, the page's logic now ships with the package, so later fixes arrive with a package upgrade. Replace your `web/redirect.html` with [the new one](https://github.com/Bdaya-Dev/oidc/blob/main/packages/oidc/example/web/redirect.html) (without Flutter, [this one](https://github.com/Bdaya-Dev/oidc/blob/main/packages/oidc_web_core/example/web/redirect.html)), and move your own texts and style into it. If you changed a channel name in the old script, set `data-redirect-channel` or `data-request-channel`; see [Web](oidc-getting-started.md#web).

If a rewrite rule serves your page at another path, such as `/auth/callback`, give the script tag an address from the root; see [where the script comes from](oidc-getting-started.md#where-the-script-comes-from). To use JARM with the `samePage` launch mode, use the new page.

A page you copied earlier keeps working with 6.0, so you can replace it at any time after the upgrade. `oidc_web` now requires Flutter 3.41 or newer, as `oidc` already does.

## New API

- `OidcUserManagerBase.restoreSession()` and `keptSession`.
- `OidcStoredSessionKeptEvent`, with `OidcStoredSessionKeptReason` and `retryMayHelp`.
- `OidcKeySetUnavailableException`.
- `OidcPreLogoutEvent.unverifiedSubject` and `unverifiedIssuer`; `currentUser` is nullable.
