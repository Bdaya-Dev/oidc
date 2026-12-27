# Migrating to 6.0

## A stored session is no longer deleted because it couldn't be checked

This applies with `supportOfflineAuth` off, the default. A start-up that can't use the stored session now deletes it only
on a definite answer. Otherwise nobody is signed in, the session stays in the store and the manager raises an
`OidcStoredSessionKeptEvent`.

| At start-up | Stored session | `reason` | Can a later try succeed? |
|---|---|---|---|
| The provider's keys can't be loaded | kept | `keysUnavailable` | yes |
| The keys at hand may be out of date | kept | `keysNotCurrent` | yes |
| The refresh fails on the network, times out, gets a 5xx or an answer that isn't a token response | kept | `refreshUnavailable` | yes |
| The refresh is refused with something other than `invalid_grant` | kept | `refreshRefused` | no |
| The refresh is refused with `invalid_grant` | deleted | | |
| With the cache-first start, the check itself ends with an error, because the store itself throws (a read fails) or `shouldRemoveInvalidToken` does | kept | `checkFailed` | yes |
| The ID token's signature is wrong | deleted | | |
| A claim such as `iss` or `aud` is wrong, or the stored data is malformed | deleted | | |
| The ID token has expired and there is no refresh token | deleted | | |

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

With `supportOfflineAuth` on, start-up keeps and signs in as before. When it keeps a session without signing anybody in,
it now raises the same event. The reason is `rejectedByPolicy` when the session was refused for good, for example with
`invalid_grant`.

`logout()` now works on a kept session: it deletes it, revokes its tokens and ends the session at the provider. It also
clears the store after an `init()` that failed, for example without a discovery document.

## A UserInfo 401 at start-up follows the refresh

With `supportOfflineAuth` off, when UserInfo rejects the stored access token and the refresh that follows fails, the
user is no longer signed in with the old token. `invalid_grant` deletes the session. Any other failure keeps it with
nobody signed in. No `OidcUserInfoFailedEvent` is raised in either case.

Nothing changes when there is no refresh token, or when the refresh works: you stay signed in.

If you subclass the manager and call `validateAndSaveUser` with `reactToUserInfoUnauthorized: true`, it now throws the
refresh error in these cases.

## A failed key fetch has its own exception type

A key fetch that fails during sign-in or a refresh now throws `OidcKeySetUnavailableException` (kind `transient`)
instead of the fetch's own error, such as `OidcHttpTimeoutException` or `http.ClientException`. Catch
`OidcKeySetUnavailableException` and read `internalException` where you caught those types before. The `error` of the
refresh-failed event changes type the same way.

## `shouldRemoveInvalidToken` is not asked about keys

At start-up it isn't asked any more when the keys couldn't be loaded or aren't current, so returning `true` there no
longer deletes the session. Before 6.0 this happened when the keys failed during the refresh of a stored session.

It is still asked when a user was built from the stored session and then:

- the refresh failed, including the refresh after a UserInfo 401;
- validation found a problem, such as an expired ID token or a wrong claim;
- `isLoadedTokenAcceptable` returned `false`.

Returning `true` deletes the session. Returning `false` keeps it, with the reason `rejectedByPolicy`. `null` keeps the
default, which now keeps the session after a temporary failure.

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
    final issuer = currentUser?.claims.issuer?.toString() ?? unverifiedIssuer;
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

A string or other value that isn't an error object, thrown from a refresh hook, now reaches the caller wrapped in an
`OidcException`, in `internalException`.

A refresh of a user restored from the store now needs the provider's keys, also when the answer has no new ID token.

## A sign-in during the start-up check starts afresh

With the cache-first start, a sign-in made while the stored session is still being checked no longer builds on the
restored user. Their refresh token, attributes and UserInfo aren't taken over, and somebody else can sign in.

## Signing out wins over work that is still running

A sign-in that is still running when you call `logout()` or `forgetUser()` now returns `null` and stores nothing. A
refresh or a start-up check that finishes after a sign-in or a sign-out no longer overwrites it.

## New API

- `OidcUserManagerBase.restoreSession()` and `keptSession`.
- `OidcStoredSessionKeptEvent`, with `OidcStoredSessionKeptReason` and `retryMayHelp`.
- `OidcKeySetUnavailableException`.
- `OidcPreLogoutEvent.unverifiedSubject` and `unverifiedIssuer`; `currentUser` is nullable.
