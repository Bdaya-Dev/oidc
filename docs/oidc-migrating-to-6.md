# Migrating to 6.0

## `OidcDefaultStore()` keeps tokens in secure storage

`oidc` 6.0 goes with `oidc_default_store` 3.0.0. There, `OidcDefaultStore()` keeps tokens in the platform's secure
storage, and encrypted on web. Before, it wrote them in plaintext unless you passed a `secureStorageInstance`. Your users
stay signed in: the first read moves their tokens.
[A few have to sign in once more](oidc_default_store.md#who-signs-in-once-more).

Where secure storage isn't available, the store throws an `OidcException` instead of writing plaintext. Check every
platform you ship, or use `OidcDefaultStore.insecure()` to keep plaintext.
[Migrating from 2.x](oidc_default_store.md#migrating-from-2x) has the details, also for tests.

If your app runs on Windows or Linux and calls `SharedPreferences.setPrefix()`, an old plaintext copy of the tokens can
stay in `shared_preferences.json`. The store never uses it again.
[Delete it](oidc_default_store.md#old-tokens-under-a-prefix-of-your-app) in a later release.

If you go back to 2.x of the store, your users have to sign in again, and an app with dynamic client registration
registers a new client.

## `secureStorageInstance` takes an `OidcSecureStorage`

`secureStorageInstance` used to be a `FlutterSecureStorage`. It is now an `OidcSecureStorage`, a small interface with
`read`, `write` and `delete`. `OidcDefaultStore.createHardenedSecureStorage()`, the `secureStorage` field, the
`recommended...Options` and the exported `flutter_secure_storage` types are gone.

`oidc_default_store` doesn't depend on `flutter_secure_storage` any more. If your app uses the plugin, add it to your own
`pubspec.yaml`.

**If you passed `FlutterSecureStorage()` or `createHardenedSecureStorage()`**, remove the argument. The store takes the
tokens over and your users stay signed in. [On web](oidc_default_store.md#web) they have to sign in again. If you had set
`usesDataProtectionKeychain: false` for macOS, use `OidcDefaultStore(macOsDataProtectionKeychain: false)` in the same
release. Without it, your users [on macOS](oidc_default_store.md#macos) have to sign in again, and once more if you add
it later. If several of your apps share a keychain group and the tokens in it, read the notes on
[iOS](oidc_default_store.md#ios) first: the first app that updates takes the tokens for itself.

On Android, the store doesn't find tokens that version 9 of `flutter_secure_storage` stored with
`encryptedSharedPreferences: true`. If you update from there straight to 3.0.0, your users sign in again. To avoid that,
first ship a release of your app with version 10 of the plugin, which moves the values the first time it is used. Take a
version of `oidc_default_store` from 0.6.0 to 1.1.2 for it and pass `FlutterSecureStorage()` as `secureStorageInstance`.
Version 11 of the plugin, which 2.0.0 of the store needs, doesn't move them any more. Users who skip that release sign in
again.

**If you set options that decide where or how values are stored** (another file, prefix, cipher or key on Android; account
name, group, access control or synchronizable on Apple; key or `sessionStorage` on web), keep them in a class of your own.
The same class also keeps users signed in on web:

```dart
class AppSecureStorage implements OidcSecureStorage {
  const AppSecureStorage(this._storage);

  final FlutterSecureStorage _storage; // with the options you use today

  @override
  Future<String?> read(String name) => _storage.read(key: name);

  @override
  Future<void> write(String name, String value) =>
      _storage.write(key: name, value: value);

  @override
  Future<void> delete(String name) => _storage.delete(key: name);
}
```

```dart
final store = OidcDefaultStore(
  secureStorageInstance: const AppSecureStorage(
    FlutterSecureStorage(iOptions: IOSOptions(groupId: 'com.my.app.shared')),
  ),
);
```

Add `flutter_secure_storage` to your own `pubspec.yaml` for that.

The store gives your class the same names and values as 2.x did. If it wraps `flutter_secure_storage`, a Linux keyring
without a password can lose values that contain quotes, and tokens do. The store's own storage doesn't have that limit.
[Values that your app stores itself](oidc_default_store.md#linux) in `flutter_secure_storage` can sign users out on Linux,
or make every read and save fail, if they contain quotes, backslashes or line breaks.

## Web: tokens are stored in a new format

`OidcDefaultStore()` and `OidcWebStore` now bind each encrypted token to the name it is stored under. The first read
converts the tokens that are there, so your users stay signed in. Earlier versions can't read the new format, which
matters in two cases:

- If you go back to an earlier version, your users have to sign in again.
- While you roll out the update, a browser can still load the old version of your app, for example from a cache or a
  service worker. The old version finds nobody signed in. If it uses `OidcDefaultStore`, it can also delete the stored
  session, and then the user has to sign in again in the new version too. With `OidcWebStore` the new version isn't
  affected.

A tab that was already open with the old version keeps its session, and when it refreshes the token, the new version uses
the refreshed one. It still doesn't check whether another tab has refreshed first. With a provider that accepts each
refresh token only once, its refresh can be refused, and then it signs the user out in all tabs, as before.

With [dynamic client registration](oidc-dynamic-client-registration.md), the old version registers a new client when it
is loaded. Tabs with the new version go on working. When they are next loaded, the user has to sign in again once.

To keep this time short, make sure that browsers get the new version soon: don't let them cache `index.html`, and update
the service worker if you have one.

## A stored session is no longer deleted because it couldn't be checked

This applies with `supportOfflineAuth` off, the default. When start-up can't use the stored session, the table says
whether it is deleted. If it is kept, nobody is signed in, the session stays in the store and the manager raises an
`OidcStoredSessionKeptEvent`.

| At start-up | Stored session | `reason` | Can a later try succeed? |
|---|---|---|---|
| The provider's keys can't be loaded, its discovery document has no `jwks_uri`, or its key set is empty | kept | `keysUnavailable` | yes |
| The keys at hand may be out of date | kept | `keysNotCurrent` | yes |
| No key fits the stored ID token, and the provider's `jwks_uri` or a key URL in your own `keyStore` is an `http` URL that [isn't accepted any more](#the-providers-keys-need-https). If the other keys are missing or may be out of date, the reason is one of the two above | kept | `keyUrlRefused` | no |
| The refresh fails on the network, times out, gets a 5xx, 408 or 429, an OAuth error such as `temporarily_unavailable`, or a 2xx answer that isn't a token response | kept | `refreshUnavailable` | yes |
| The refresh is refused with an OAuth error other than `invalid_grant`, or gets any other 4xx answer, such as a 403 with an HTML page | kept | `refreshRefused` | no |
| The refresh brings an ID token that isn't accepted: a wrong signature or claim, or already expired | kept, with the new refresh token | `newIdTokenRejected` | yes |
| The refresh is refused with `invalid_grant` | deleted, unless [another tab has renewed it](#a-session-that-another-tab-renewed-is-used) | | |
| The secure store can't be read | kept | `storeUnavailable` | yes |
| The session can't be saved to the secure store, for example because the browser has no room left | kept | `storeWriteFailed` | yes |
| `getIdToken`, `getExpiresIn`, `isLoadedTokenAcceptable` or `shouldRemoveInvalidToken` throws, or your token hook does after the provider has answered | kept | `checkFailed` | yes |
| With the cache-first start, the check itself ends with another error | kept | `checkFailed` | yes |
| The ID token in the store has a wrong signature | deleted | | |
| The provider no longer publishes the key that signed the ID token in the store, and there is no refresh token or the refresh brings no new ID token | deleted | | |
| A claim such as `iss` or `aud` is wrong, or the stored data is malformed | deleted | | |
| The ID token has expired and there is no refresh token | deleted | | |
| `isLoadedTokenAcceptable` returns `false` | deleted | | |

Your `shouldRemoveInvalidToken` can override the table, as [described below](#shouldremoveinvalidtoken-is-not-asked-about-keys).

Providers replace their signing keys from time to time. When the `kid` of the stored ID token isn't among the published
keys any more, start-up now uses the refresh token. A new ID token for the same user signs the user in. If the refresh
fails, the session is kept or deleted as in the table. `isLoadedTokenAcceptable` can't be asked about the stored user
then, so it is asked about the refreshed one, before that user is signed in.

Without a refresh token, an access token that has expired no longer deletes the session at start-up. If the ID token is
still valid, the user is signed in, and `getAccessToken()` throws an `OidcInteractionRequiredException`. When the access
token expires while the app is running and there is no refresh token, the user is signed out, as before.

With `supportOfflineAuth` on, only `invalid_grant` deletes the session, unless your `shouldRemoveInvalidToken` returns
`true`. When the refresh fails temporarily, the user is
signed in offline, unless the provider no longer publishes the key that signed the stored ID token: then nobody is signed
in. In the other cases the session is kept, and when it would have been deleted without offline authentication the reason
is `sessionRejected`.

A cache-first start shows the stored user before it checks the session. If somebody else has signed in in another tab by
then, that user is signed in here too.

`OidcStoredSessionKeptEvent` carries the reason, the OAuth error code and HTTP status when there are any, and in
`failedCallback` the name of the callback that threw. `init()` no longer throws what `shouldRemoveInvalidToken` threw.
`retryMayHelp` says whether a later try can succeed. `keptSession` holds the same value until the session is signed in or
removed.

`init()` used to throw when the secure store couldn't be read. It now completes, and the user can sign in. Until a read
works again or the user signs in, nothing else writes to the secure store: `signInSilent()`, a sign-in with
`prompt=none`, a refresh with a token you pass yourself and the calls that manage a registered client throw an
`OidcException`. With dynamic client registration, start-up doesn't register a new client either.

If a sign-in has just come back, by a redirect in the same tab or after Android closed the app, it waits as long as the
store can't be read. The next `restoreSession()` or the next start finishes it, and then its user is signed in instead of
the one from the stored session. A sign-in or sign-out in between ends it, also a
[logout by the provider](#a-logout-by-the-provider-always-deletes-the-stored-session). A sign-in that is still waiting
after a day has failed: the next `restoreSession()` reports it in `failedRedirectSignIn`, and a new start removes it
without a report.

Before a refresh at start-up, the manager now writes a key of its own to the secure store and removes it again. If the
write fails, it doesn't send the refresh token: many providers accept each one only once, and the new one couldn't be
saved. This only helps when the store reports the failure. The store's own file on Android reports a full disk, but
`flutter_secure_storage` doesn't. So it doesn't help on Android if you pass a storage of your own that wraps the plugin.

The store can also fail right after that, when the provider has already replaced the refresh token. The manager then
remembers the new one, but only until the app closes. After `storeWriteFailed`, call `restoreSession()` while the app is
still running. Otherwise the next start sends the old refresh token, and the provider may refuse it, which deletes the
session.

Call `restoreSession()` to try again, for example when the network is back, when the app is resumed or from a button.
Nothing calls it by itself. Listen for the event before `init()`: with the cache-first start, the check is still running
when `init()` completes.

```dart
manager.events().listen((event) {
  if (event is OidcStoredSessionKeptEvent && event.retryMayHelp) {
    // Offer "Try again", which calls manager.restoreSession().
  }
});
await manager.init();
```

When the discovery document can't be loaded and no copy of it is stored, `init()` throws, as before. The session stays
stored, but no event is raised, `keptSession` is null and `restoreSession()` throws the same error. Build a new manager
to try again.

`logout()` now works on a kept session: it deletes it, revokes its tokens and ends the session at the provider. The
session is deleted first, so it is gone even if the user cancels the provider's page. `logout()` also clears the store
after an `init()` that failed, for example without a discovery document.

## Only `invalid_grant` ends a running session

This applies with `supportOfflineAuth` on and off. When the provider refuses the refresh token of the session with
`invalid_grant`, the user is signed out at once and the stored session is deleted. That can happen in the automatic
refresh, and also in a call of yours: `getAccessToken()`, `refreshToken()` and `signInSilent()` can now sign the user out.
They still throw as well.

After any other failure the user stays signed in, also when the access token expires:

- After a temporary failure, the manager retries by itself if `supportOfflineAuth` is on. With it off, the next refresh
  comes when your app asks for a token. A timeout, a connection error and the statuses 408, 429 and 5xx are now always a
  `transient` failure, whatever OAuth error the body holds.
- After another refusal, such as `invalid_client`, or a new ID token that isn't accepted, offline mode ends and nothing is
  retried until your app asks for a token.
- `OidcTokenRefreshFailureKind.terminal` and `OidcInteractionRequiredException` therefore no longer mean that the user is
  signed out. Listen to `userChanges()` for that: it reports `null`.

When the provider sends `Retry-After`, the automatic refresh waits at least that long, and `getAccessToken()` sends no
request in that time. See [Retry-After](oidc-offline-auth.md#retry-after).

With `supportOfflineAuth` on and a `refreshBefore` that returns `null`, the token is now refreshed when it expires. It
wasn't refreshed automatically before.

## A UserInfo 401 at start-up follows the refresh

When UserInfo rejects the stored access token at start-up, the manager refreshes it. If that refresh fails, the result is
now the same as for an access token that had expired:

| The refresh | `supportOfflineAuth` off | `supportOfflineAuth` on |
|---|---|---|
| is refused with `invalid_grant` | session deleted | session deleted |
| brings an ID token that fails the check of its signature or claims | session kept, nobody signed in, `newIdTokenRejected` | session kept, nobody signed in, `newIdTokenRejected` |
| is refused with another OAuth error, such as `invalid_client` | session kept, nobody signed in, `refreshRefused` | session kept, nobody signed in, `refreshRefused` |
| fails in any other way, for example without a network | session kept, nobody signed in, with the reason from the table above | the user is signed in offline |

With `supportOfflineAuth` off, a new ID token that has already expired fails that check too. With it on, such a token is
accepted.

When the user is signed in offline, the rejected access token counts as expired: `token.expiresIn` is zero, the manager
keeps trying to refresh it, and `getAccessToken()` asks for a new one. As with any expired token,
`getAccessToken()` returns the old token while the provider can't be reached.

These cases raise an `OidcTokenRefreshFailedEvent` and no `OidcUserInfoFailedEvent`. The refresh event's `source` is now
`startupLoad` instead of `manual`.

Nothing changes when the refresh works, or when there is no refresh token: the user stays signed in, and without a
refresh token an `OidcUserInfoFailedEvent` is raised.

If you subclass the manager and call `validateAndSaveUser` with `reactToUserInfoUnauthorized: true`, it now throws the
refresh error, unless the user is signed in offline.

## A session that another tab renewed is used

The tabs of a web app share the stored session, and many providers accept each refresh token only once. When a refresh is
refused with `invalid_grant`, at start-up or because the access token has expired, the manager now reads the store again
before it deletes the session. If another tab has saved a newer one, the manager checks that session and uses it.
`shouldRemoveInvalidToken` isn't asked about the refused one then.

In a browser without Web Locks the other tab may still be about to save its session. There the manager looks for it for
up to 10 seconds, and the user stays signed in meanwhile. Everywhere else it looks once.

- The refused refresh still raises an `OidcTokenRefreshFailedEvent`. It doesn't mean that the user is signed out:
  `userChanges()` reports `null` when that happens.
- `refreshToken()`, `getAccessToken()` and `signInSilent()` return the session of the other tab then. If it belongs to
  somebody else, `userChanges()` reports that user, and the call returns `null`.
- The newer session may need a refresh that fails for now, for example because the provider can't be reached. The user
  then stays signed in with the newer refresh token, and the call throws. With `supportOfflineAuth` on, the call returns
  the token you have, and the manager tries again by itself. The user is signed out only if that session is refused as
  well, is somebody else's, has an ID token with a wrong signature or claim, holds malformed data, your
  `isLoadedTokenAcceptable` returns `false` for it, or in the case of the next point.
- If your provider sends no ID tokens and you build them in `getIdToken`, the manager can't tell whose the newer session
  is. When it can't be used for now, the user is signed out in this tab and the session stays stored, unless
  `supportOfflineAuth` lets the user go on with it offline. `restoreSession()` signs the user in with it later, and so
  does the next start.
- `isLoadedTokenAcceptable` is also asked while the app runs, before the manager uses the session of another tab. If it
  returns `false`, the user is signed out. Without `supportOfflineAuth` the stored session is deleted as well, for all
  tabs, unless `shouldRemoveInvalidToken` returns `false`. With it on, the session is deleted only if that callback
  returns `true`.

## Only one tab refreshes at a time

Before a tab sends a refresh token, it now waits until no other tab is refreshing, and reads the store. If another tab
has renewed the session in the meantime, this one uses that session and sends nothing. See
[Several tabs or windows](oidc-usage-accesstoken.md#several-tabs-or-windows).

- `refreshToken()`, `getAccessToken()` and `signInSilent()` then return the session of the other tab, also when you ask
  for a new token with `forceRefresh: true`. No refresh hook runs, and no refresh event is raised.
- When this tab finds that somebody signed out in another tab, nobody is signed in here either. When somebody else
  signed in there, `userChanges()` reports that user. A refresh that is under way doesn't save its new tokens then.
- A call that was made for the user before returns `null` in both cases. It never returns the tokens of somebody else.
- On the web, an empty store means that somebody signed out. If you wrote your own `OidcStore`, it has to return what
  was saved to `OidcStoreNamespace.secureTokens`, at least as long as the page is open.
- `refreshToken()` with `extraBodyFields` or a `discoveryDocumentOverride` of the same provider still sends its request,
  with the refresh token of that session.
- `refreshToken(overrideRefreshToken: ...)` waits for no other tab.
- A class that `implements OidcPlatform` needs `runExclusively()`, and so does a mock of it in your tests: without one
  every refresh fails. `=> action(() => true)` is enough there. A class that extends `OidcPlatform` inherits a version
  that runs the code at once.

## The provider's keys need `https`

A `jwks_uri` that uses `http` is now refused, unless its host is `localhost`, `::1` or an address that starts with `127.`.
The manager sends no request to it and doesn't use keys it stored from there earlier. A sign-in throws an
`OidcKeySetUrlRefusedException`. This mostly affects test setups:

- A provider in a container or on your network, such as `http://keycloak:8080` or `http://192.168.1.10`: serve it over
  `https`.
- A provider on your computer that the Android emulator reaches as `http://10.0.2.2:8080`: run
  `adb reverse tcp:8080 tcp:8080`, use `http://localhost:8080` and set the provider's issuer to match, or serve it over
  `https`.

Sessions that users already have with such a provider stay in the store, but nobody is signed in with them. After the
provider names an `https` URL in its discovery document, the first start that fetches the document signs the user in. A
start does that when the stored document is older than `discoveryDocumentMaxAge`, which is one day by default. If your app
passes its own `discoveryDocument` to the manager, change the URL there.

The same rule applies to key URLs that you add to your own `keyStore`. Tokens signed with any other key still work.

Fetching the keys now also fails in these cases:

- The `https` URL redirects to `http`. Point the redirect at an `https` URL.
- The provider takes more than 10 seconds to answer. Set `httpTimeout` if yours needs longer. It then applies to every
  request.
- The key set is larger than 1 MiB. You can't change that limit.

As after any failed fetch, the stored keys are used until they are older than `jwksCacheMaxAge`. Without them, a sign-in
throws an `OidcKeySetUnavailableException`, and a stored session is kept with the reason `keysUnavailable`.

The manager no longer adds the provider's `jwks_uri` to a `keyStore` that you pass to it. If your app checks its own JWTs
with that object, use `manager.keyStore`, or add the URL to your store yourself. When one key URL can't be loaded, the
others are now still tried.

## A failed key fetch has its own exception type

A key fetch that fails during sign-in or a refresh now throws `OidcKeySetUnavailableException` (kind `transient`)
instead of the fetch's own error, such as `OidcHttpTimeoutException` or `http.ClientException`. Catch
`OidcKeySetUnavailableException` and read `internalException` where you caught those types before. The `error` of the
refresh-failed event changes type the same way.

When this happens during a refresh, the provider has already answered, and many providers accept each refresh token only
once. The manager therefore saves the new refresh token, and `currentUser.token.refreshToken` changes to it. Nothing else
about the user changes, and `userChanges()` reports nothing. The same happens when the new ID token isn't accepted, for
example because of a wrong signature or claim.

## A refresh answer without `expires_in`

A provider may leave out how long a new access token lives. `token.expiresIn` is then `null` after the refresh, where it
used to keep the lifetime of the access token before. The manager can't tell when such a token expires: it doesn't
refresh it by itself, and `getAccessToken()` returns it as it is. After a 401 from your API, call
`getAccessToken(forceRefresh: true)`. If you know the lifetime, return it from `getExpiresIn`.

## `OidcUser.fromIdToken` checks the types of claims

If you call `OidcUser.fromIdToken` yourself with a `keystore`, it now throws straight away when `sub`, `iss`, `aud`,
`exp`, `iat` or `nbf` in the ID token has the wrong type. Before, it returned a user, and the error came when you first
read that claim. Without a `keystore` nothing changes.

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
before deleting, and also for a session that never signed anybody in. That is why `currentUser` is now nullable. It also
comes when [somebody else has signed in](#signing-in-to-another-account-replaces-the-user).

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

## Signing in to another account replaces the user

When somebody else signs in while a user is signed in, the new user now replaces the earlier one. Before, the sign-in
failed, and the app had to call `forgetUser()` or `logout()` first. Nothing is carried over: no tokens, no UserInfo and no
attributes.

- The new session is saved first. Then you get an `OidcPreLogoutEvent` for the earlier user, and after that
  `userChanges()` reports the new one, without a `null` in between. If your app clears its data only when `userChanges()`
  reports `null`, compare `uid` as well.
- If the sign-in fails before the new session is saved, the earlier user stays signed in and there is no event. A
  `logout()`, or a logout by the provider, that arrives while the event is delivered can still undo the sign-in, and the
  earlier user can then stay signed in. So delete data you can't get back only once `userChanges()` has reported
  somebody else or `null`.
- With `revokeTokensOnLogout` on, the default, the earlier user's tokens are revoked once the new session is saved.
  Nothing waits for that. Some providers end more than this session: with Google, the earlier user's access ends for all
  apps of your project, on every device. Nothing is revoked if the two users come from different issuers, or if your
  `getIdToken` makes two users out of one account at the provider.
- Refreshes and `signInSilent()` still don't accept another user. With nobody signed in, `signInSilent()` now throws too
  if it brings somebody else than the owner of a stored session that was kept. Start a normal sign-in then.
- A sign-in whose answer has no ID token now fails while a user is signed in, as it already did with nobody signed in.
  Nothing in such an answer says who has signed in. An app that supplies the ID token with `getIdToken` isn't affected,
  and the answer to a refresh may still come without one.
- Signing in again as the user who is signed in works as before: the attributes stay, there is no event, and nothing is
  revoked.
- A sign-in that comes back after the app has started again also replaces the user of the stored session. Nobody is
  signed in yet then, so the event has `unverifiedSubject` and `unverifiedIssuer` instead of `currentUser`. It is raised
  during `init()`, so listen to `events()` before you call that.
- If your own manager class calls `saveUser()` or `validateAndSaveUser()` with a user who is signed in, the call works for
  that user's session. It saves nothing, and `validateAndSaveUser()` returns `null`, once `logout()` or `forgetUser()`
  has signed the user out, or somebody has signed in, before it is done.

To keep users from switching, override `validateUser()` in your own manager class. Compare the new user with the last one
you saw on `userChanges()`, and add an error if they differ. The sign-in then returns `null`, and the earlier user stays
signed in. `currentUser` isn't enough for this: it is still `null` when a sign-in comes back after the app has started
again.

## `refreshToken()` waits for the start-up check

With the cache-first start, `refreshToken()` now waits for the check of the stored session that is still running, as
`getAccessToken()` and `signInSilent()` already did. It returns `null` when nobody is signed in once the check is over.
The wait lasts as long as the check's requests, so set `httpTimeout` to bound it.

## `refreshToken()` joins a refresh that is running

`refreshToken()` used to send a request of its own every time. If a refresh of the same token is already running, whether
it is the automatic one or comes from `refreshToken()`, `getAccessToken()` or `signInSilent()`, it now waits for that one
and returns its user or throws its error. The refresh token is sent once, and `userChanges()` reports the new user once.
A call with `overrideRefreshToken`, `extraBodyFields` or `discoveryDocumentOverride` still sends its own request.

What changes for such a call is when it sends that request:

- With `extraBodyFields`, or a `discoveryDocumentOverride` of the same provider, it does so after the running refresh has
  ended, with the refresh token the session has by then.
- An `overrideRefreshToken` is still sent as you pass it, but waits while a refresh with the same token is running.

The other way round, `refreshToken()`, `getAccessToken()`, `signInSilent()` and the automatic refresh wait for a running
call with `extraBodyFields` and use the token it brings.

A call that waits belongs to the user it was made for. If nobody or somebody else is signed in by the time it goes on, it
returns `null` and sends nothing. If the provider refuses the refresh token with `invalid_grant` in the meantime, the call
throws the same error and doesn't send that token again, and there is one `OidcTokenRefreshFailedEvent` for all of them.
Only an `overrideRefreshToken` is sent even then, because you asked for exactly that token.

Set `httpTimeout`, which has no default. Without it, a call that has joined a refresh waits as long as the provider takes to
answer. A call that sends its own request goes ahead after 30 seconds. If that request is refused, it may wait for the
earlier one for another 30 seconds.

## Retries in offline mode always send a request

With `supportOfflineAuth`, a retry now sends a refresh request even if the access token is still valid or its lifetime is
unknown. The first one that works ends offline mode, so you don't need to call `getAccessToken(forceRefresh: true)` for
that.

A `refreshToken()` call and the refresh at start-up now schedule that retry too when they fail for a temporary reason, and
`willRetry` of the `OidcTokenRefreshFailedEvent` is `true` for them. While the retry waits, `getAccessToken()` returns the
cached token as long as that is valid. When a call throws the error, nothing is retried and `willRetry` is `false`.

The `repeatRefreshFailure` warning now also comes when an automatic refresh or a retry fails. By default that is from the
third failure in a row on. `offlineRepeatFailureWarningThreshold` changes the number.

A failure no longer starts offline mode when there is nothing to retry: nobody is signed in, the session has no refresh
token, or `refreshToken()` was called with the discovery document of another provider. When the UserInfo request at a
sign-in or at start-up fails and offline mode starts, the retry is a refresh, which asks the UserInfo endpoint again.

A UserInfo request that fails after a refresh in a running app no longer starts offline mode either, because the refresh
itself has worked. Only the `staleUserInfo` warning comes then, as it does for a session without a refresh token. That
warning now also comes when the UserInfo endpoint answers with a server error, such as a 503.

Offline mode now also ends when nobody is signed in any more. `networkRestored` of the `OidcOfflineModeExitedEvent` is
`false` then, because nothing is known about the connection. So don't take the event itself for a sign that the network is
back.

See [Tune refresh timing](oidc-offline-auth.md#tune-refresh-timing).

## Offline mode ends once the new user is saved

After a refresh that worked, `OidcOfflineModeExitedEvent` now comes once the new user is saved. `currentUser` has the new
token by then, and `isInOfflineMode` is `false`. If saving the user fails, for example because the store or your own
`saveUser()` throws, the app stays in offline mode, no event is sent, and the refresh is tried again as usual.

Offline mode also ends when the provider refuses the refresh, or when its answer isn't accepted, because the provider was
reached. There is no new user then: the event's `newToken` is `null`, and nothing is tried again until your app asks for a
token.

## Calls from your hooks and callbacks

`init()`, the start-up check, `restoreSession()` and every refresh run your hooks and settings callbacks. While one of
them is running, `refreshToken()`, `signInSilent()` and `getAccessToken()` called from such a hook or callback, or from a
timer or unawaited call it started, return `null` without sending a request. `getAccessToken()` still returns a token
that is fresh, and `refreshToken()` still sends an `overrideRefreshToken`, unless it is the stored one or one that the
work itself has sent or received. `restoreSession()` called from there returns the current user at once.

A timer that fires after the refresh is over refreshes as usual.

The same goes for your own `saveUser()`, if you subclass the manager, while a sign-in or a refresh is being saved.
`currentUser` is still the earlier user there, so take the new token from the `user` that `saveUser()` gets.

The manager only recognises calls that your hook, callback or `saveUser()` starts itself. Don't let one of them wait for a
queue or worker elsewhere in your app that asks for a new token: the two would still wait for each other.

## A refresh answer that isn't accepted

At start-up and in an automatic refresh, a new ID token with a wrong claim, such as `aud`, or one that has already expired
now counts as a failed refresh, so the refresh token is not sent a second time. `getAccessToken()` and `signInSilent()`
throw an `OidcException` then, where they returned `null` before. With `supportOfflineAuth`, an ID token that has expired
is still accepted.

With `supportOfflineAuth`, a refresh answer that fails verification, such as a wrong signature or claim, no longer counts
as an outage. Offline mode does not start. In a running app the user stays signed in. At start-up nobody is signed in,
and the reason is `newIdTokenRejected`.

If you pass a refresh token of your own with `refreshToken(overrideRefreshToken: ...)` and the new ID token isn't accepted,
the call returns `null` and saves nothing. The provider may have replaced your refresh token by then, and you can't get
at the new one, so start a new sign-in when that happens.

## Smaller changes to refreshing

A string or other value that isn't an error object now reaches the caller wrapped in an `OidcException`, in
`internalException`, when a refresh hook, `getIdToken` or `getExpiresIn` throws it during a refresh, or the store while a
session is saved.

A refresh of a user restored from the store needs the provider's keys, also when the answer has no new ID token.

## A sign-in during the start-up check starts afresh

With the cache-first start, a sign-in made while the stored session is still being checked doesn't build on the
restored user. Their refresh token, attributes and UserInfo aren't taken over, and somebody else can sign in.

## Signing out wins over work that is still running

A sign-in that is still running when you call `logout()` or `forgetUser()` returns `null` and stores nothing. A refresh
or a start-up check that finishes after a sign-in or a sign-out doesn't overwrite it. A `signInSilent()` that is waiting
for the start-up check when somebody signs out returns `null` and sends no `prompt=none` request.

A `logout()` signs the user out only when it goes through. Until then, and when it fails, for example because the user
cancels it or no browser can be opened, the user stays signed in and a refresh or start-up check that is still running is
saved as usual. A sign-in that was still running ends all the same. When the logout goes through, the tokens of such a
refresh are revoked as well, unless `revokeTokensOnLogout` is off. So are the tokens of the stored session it deletes,
for example when another tab has saved newer ones.

Without a post-logout redirect address, the browser brings nothing back. `logout()` then waits for up to a second to see
whether the browser opens, and throws if it doesn't. If the provider has no end session endpoint, such a `logout()` still
signs the user out of the app.

`revokeRefreshToken()` and `revokeAccessToken()`, with `forgetUser` left at `true`, sign the user out once the revocation
has succeeded. That also ends every sign-in that began before your call: one that is still running returns `null`, and a
user it has signed in meanwhile is signed out. Whoever begins to sign in after the call stays signed in, and so does
somebody else who signs in in another tab after it. If another tab gets a new session for the same person meanwhile, that
one ends too. A revocation that fails changes nothing: the user stays signed in, and a sign-in or a refresh that is still
running goes on. If a refresh has replaced the token before the revocation succeeds, the new one is revoked too.

This now also holds while `init()` is running, in both init modes. After `forgetUser()` or `logout()` nobody is signed in
and no session is stored, also when the result of a redirect was waiting to be picked up. `logout()` and a sign-in still
throw until `init()` has loaded the discovery document. `forgetUser()` doesn't.

Calling `logout()` or `forgetUser()` from one of your hooks or settings callbacks, or from your own `saveUser()`, is now
a sign-out: work that is still running no longer signs the user back in. The new tokens it gets are revoked, as far as the
provider supports it. With `revokeTokensOnLogout` off, the new access token of a refresh isn't.

A revocation endpoint that doesn't answer no longer holds anything up. `logout()` goes on after ten seconds, and nothing
else waits for it. `logout(discoveryDocumentOverride: ...)` now revokes the tokens at the provider of that document.

Whoever signs in next doesn't wait for a refresh or a start-up check of the session before.

A sign-in that begins after the sign-out wins, also when the store is still deleting the old session, or when the browser
of the `logout()` is still open. That `logout()` then ends without signing anybody out. If the deletion removes the new
session too, the manager saves it again. A `signInSilent()` and the check of the session at the provider don't win,
because the user did nothing. When the `logout()` or the revocation goes through, it also signs out whom they have signed
in.

The manager waits only a few seconds for your store to delete a session. Then the user is signed out all the same, and
the next one can sign in and refresh. `init()` ends as well. `forgetUser()` and `logout()` return only once the store has
answered. An app that awaits one of them before a login should set its own time limit, or the login may never start:

```dart
await manager.forgetUser().timeout(const Duration(seconds: 10), onTimeout: () {});
```

If the store never deletes the old session, the next start may sign that user in again.

A sign-in counts once it is saved. If saving it fails, the sign-in throws, and the earlier session, a refresh or a check
that is still running goes on as if nobody had tried. This now also holds when your own `saveUser()` throws after it has
called the manager's: the manager puts the earlier session back into the store. Before, the new session stayed stored,
and the next start signed that user in.

When somebody else signs in, the manager clears the stored user info and attributes before it writes the new tokens. So
if the app ends in between, nobody gets another user's data. The earlier user may then be signed in without the
attributes you had set.

A user can leave the provider's page and come back to it later. A sign-out, or a newer sign-in that works, now ends every
sign-in the same manager started before it. Finishing the old one afterwards changes nothing. Its call returns `null`
once its page is finished, canceled or closed. If the newer sign-in or the sign-out was in another tab of your app, the
call still throws when the page is canceled or closed.

A sign-in that works also ends every sign-out that the same manager started before it in the same tab of your app and
that never got an answer, for example because the user closed its page. Finishing that page afterwards signs nobody out of
the app. This doesn't hold for a `logout()` that is still waiting in another tab. When the user finishes that one, it
signs them out there and deletes the stored session, also when a sign-in in this tab has saved a newer one.

A `signInSilent()` that works ends no other sign-in and no sign-out. Neither does the check of the session at the
provider.

## `dispose()` keeps the stored session

`dispose()` is not a sign-out. No refresh is sent and no event is raised after it. If a refresh was already sent, its new
refresh token is still saved in the stored session, so that the next manager can use it. A session that was replaced or
removed meanwhile is left alone.

## A sign-in checks the `state` of the answer

A sign-in now throws an `OidcException` instead of returning `null` when the `state` of the answer isn't the one it sent.
If your authorization hook changes the `state` of the request, put the original one back into the response.

## `init()` no longer throws when a sign-in in the same tab fails

On the web with the `samePage` navigation mode, your app starts again when the user comes back from the provider, and
`init()` finishes the sign-in. It used to throw when that failed, for example because the user cancelled or the
authorization code had expired. Now it completes and signs in the user of the stored session, if there is one. The
failure is in `failedRedirectSignIn`, and the manager emits it as an `OidcRedirectSignInFailedEvent`.

If you catch the error of `init()` to tell the user about it, read `failedRedirectSignIn` instead:

```dart
await manager.init();
if (manager.failedRedirectSignIn case final failure?) {
  if (failure.isTemporary) {
    // The network or the provider had a problem. Offer "Try again", which
    // starts a new sign-in.
  } else {
    // `failure.error` says why. `failure.oauthErrorCode` is the error code of
    // the provider, if it sent one.
  }
}
```

- When a user who is signed in starts another sign-in to switch accounts and it fails, the earlier user is signed in
  again. A `currentUser` after `init()` therefore doesn't mean that the new sign-in worked. Check `failedRedirectSignIn`
  first.
- `access_denied` doesn't say who refused. The user may have cancelled, or the provider may not let them in.
- The manager never uses the failed answer again. `failedRedirectSignIn` is null after the next start, and as soon as
  somebody signs in or out.
- When several sign-ins have come back, the manager starts with the newest. The first one that works counts, and the older
  ones are removed. Each one that fails before that raises an event.
- `userChangesAfterInit()` reports the user of the stored session, or `null` if there is none. It used to report the error
  and end.
- If you subclass the manager: `loadStateResult()` returns `false` when a sign-in failed. It used to throw.

A sign-in that your app waits for, in a popup, a new tab or on mobile and desktop, still throws from the call that started
it.

`init()` still throws in these cases, so keep your error handling around it:

- The configuration is wrong.
- The discovery document can't be loaded and no copy of it is stored.
- You use dynamic client registration, no usable registration is stored, and the provider refuses a new one or can't be
  reached.
- The store can't be opened, or it can't read something other than the session or a sign-in, for example its list of the
  answers that came back.

## Canceling and going back on the web

- With the `samePage` navigation mode, a user who cancels can go back to the sign-in page and finish there. Your app finds
  the error in `failedRedirectSignIn` at one start, and the user is signed in at the next. Before, the second answer was
  ignored.
- When a sign-in in a new tab or popup fails, only the call reports it. Before, the next start could report it again.
- When the tab closes before its answer arrives, the app uses the answer that `redirect.html` has stored. The call threw
  `window_closed` in that case.
- When the user closes the tab or popup of a sign-in or `logout()`, the call throws an `OidcException` whose
  `extra['reason']` is `window_closed` only after your app has been visible and focused for 60 seconds. Before, it threw
  at once. It also did so while the user was still signing in, when your app or a page of the provider sent a
  `Cross-Origin-Opener-Policy` header. A tab that is closed before it could go to the provider still ends the call at
  once.

  **What you have to do:** if your app shows a progress indicator until the call ends, offer a button that calls
  `manager.cancelInteraction()`. If neither your app nor any of the sign-in pages sends that header,
  `closedWindowEndsFlow: true` in `OidcPlatformSpecificOptions_Web` brings the old behavior back.
- After a `logout()` that your app has canceled, finishing the sign-out in the browser no longer signs anybody out of the
  app.
- An answer that can't be read ends the sign-in with an `OidcException` whose `extra['reason']` is `unreadable_response`.

The new `redirect.html` also returns to your app when a user finishes the same sign-in a second time, so
[replace your copy](#replace-redirecthtml-one-last-time). An older copy keeps working without that.

[Getting started](oidc-getting-started.md#when-the-user-cancels-goes-back-or-closes-the-tab) has the details.

## Closing a Custom Tab on Android ends the call

In version 5, a sign-in or logout in a Custom Tab kept waiting when the user closed the tab. This affected Android apps
whose activity is a plain `FlutterActivity`, or that set `useAuthTab` to `never`. Now the call ends as it does with an Auth
Tab: a sign-in returns `null`, and a logout signs the user out. The same goes for a tab that covers only part of your app
(`partialCustomTabs`).

If you set `flowTimeoutSeconds` only for this, you can usually remove it. Keep it if the call must always end: when the
user minimizes the tab into Chrome's floating window and closes it there, the call can still wait.

## A logout by the provider always deletes the stored session

On the web, a provider can sign the user out by loading your `frontChannelLogoutUri` (front-channel logout). One rule now
holds for that, whether or not the app is running:

- The stored session is deleted, unless the request names another `iss` or `sid` than the session has. A request that
  names neither deletes it too. That includes a session that
  [is kept](#a-stored-session-is-no-longer-deleted-because-it-couldnt-be-checked) while nobody is signed in.
- A request about another session is ignored, so the user is still signed in at the next start.
- A sign-in that has come back but isn't finished yet when the request arrives is over as well, unless its ID token
  shows that the request is about another session. After a redirect in the same tab, the manager can't tell which of the
  two came first, so the same goes for a sign-in that comes back together with a stored request. A sign-in that is still
  open in the browser goes on, but a `signInSilent()` under way is over too, unless the request is about another
  session.
- A request that is still waiting when somebody signs in is dropped.

Check two things:

- If you have registered the address with your provider, set `frontChannelLogoutUri` to the same one. A request that
  arrived while the app was closed is now ignored unless it has the path and the query parameters of that setting. While
  the app runs, that was already the case.
- With several managers, add the `managerId` parameter to the address of
  [each manager](oidc-multiple-managers.md#web-one-redirecthtml-is-enough). Each one now handles only its own requests.

As before, the tokens are deleted on the device and not revoked. If you subclass the manager, `loadLogoutRequests()` now
returns `true` only when the store failed and the logout has to wait. `init()` calls it before it loads the discovery
document, and `restoreSession()` calls it too.

## A sign-in that Android interrupts is finished

Android can end your app while the user is signing in in the browser. The manager now finishes that sign-in when the app
runs again. You don't have to turn anything on, but check these places in your app:

- Somebody can be signed in without a sign-in call in this run of the app. Usually they are there when `init()` returns.
  If they come back from the browser later, `currentUser` changes then, so listen to `userChanges()` too.
- When the sign-in can't be finished, `init()` still succeeds, and the failure is reported as
  [in the section above](#init-no-longer-throws-when-a-sign-in-in-the-same-tab-fails). A user can also come back after
  `init()`, so listen to `events()` too.
- The Android plugin accepts the answer to a sign-in only at your redirect address and with the `state` that was sent. If
  your provider leaves the `state` out of a successful answer, the call throws, or returns `null` once the user closes the
  browser. This has to be fixed at the provider.
- After a logout in an Auth Tab, your provider has to return to your `postLogoutRedirectUri`. If it returns to another
  address, `logout()` throws and the user stays signed in.
- A class of yours that `implements OidcPlatform`, for example a mock in a test, needs three more methods:
  `pendingRedirects()`, `forgetSignIns()` and `pendingRedirectArrivals()`. A class that extends it needs no change.

The [oidc_android README](https://pub.dev/packages/oidc_android) has the details.

## `OidcNativeChannels` is gone

`oidc_platform_interface` 2.0.0 removes `OidcNativeChannels`, which was
deprecated. It held the `MethodChannel` names of the native transport from
before Pigeon, and no package of this project used them. If your own code
refers to one, copy the string into your app.

## `window_to_front` is gone

`oidc_windows`, `oidc_linux` and `oidc_darwin` now bring the app to the front after a sign-in with their own code. On
Windows, the app comes up in front of the browser, but the user may have to click it before typing.

An app that only signs in needs no change. There are two exceptions:

- A class of yours that mixes in `OidcDesktop` has to override `bringAppToFront()`. Otherwise the app stays behind the
  browser after a sign-in.
- If your own code uses `package:window_to_front`, add it to your `pubspec.yaml`.

## Compressed encrypted tokens are refused

`jose_plus`, which reads the tokens, refuses a JWE that has a `zip` header, and `JsonWebEncryptionBuilder` has no
`compressionAlgorithm` any more. [RFC 8725 section 3.6](https://www.rfc-editor.org/rfc/rfc8725#section-3.6) says that data
SHOULD NOT be compressed before encryption. If your provider compresses the tokens or UserInfo answers that it encrypts
for your app, turn that off there.

## Replace `redirect.html` one last time

On the web, the page's logic now ships with the package, so later fixes arrive with a package upgrade. Replace your `web/redirect.html` with [the new one](https://github.com/Bdaya-Dev/oidc/blob/main/packages/oidc/example/web/redirect.html) (without Flutter, [this one](https://github.com/Bdaya-Dev/oidc/blob/main/packages/oidc_web_core/example/web/redirect.html)), and move your own texts and style into it. If you changed a channel name in the old script, set `data-redirect-channel` or `data-request-channel`; see [Web](oidc-getting-started.md#web).

If a rewrite rule serves your page at another path, such as `/auth/callback`, give the script tag an address from the root; see [where the script comes from](oidc-getting-started.md#where-the-script-comes-from). To use JARM with the `samePage` launch mode, use the new page.

With the `samePage` launch mode, the page returns only to [addresses of your app's own site](oidc-getting-started.md#where-a-samepage-redirect-returns-to). If you relied on returning to another site, navigate there from your app after the sign-in has completed, to an address you trust.

A page you copied earlier keeps working with 6.0, so you can replace it at any time after the upgrade. `oidc_web` now requires Flutter 3.41 or newer, as `oidc` already does.

## New API

- `OidcUserManagerBase.restoreSession()` and `keptSession`.
- `OidcUserManagerBase.failedRedirectSignIn` and `OidcRedirectSignInFailedEvent`, with `isTemporary` and
  `oauthErrorCode`.
- `OidcStoredSessionKeptEvent`, with `OidcStoredSessionKeptReason` and `retryMayHelp`.
- `OidcTokenRefreshFailedEvent.failedCallback`, the name of your callback that threw during a refresh.
- `OidcKeySetUnavailableException` and its subclass `OidcKeySetUrlRefusedException`.
- `runExclusively()` on `OidcUserManagerBase`, `OidcPlatform` and `OidcWebCore` (experimental): runs code in one tab at a
  time.
- `OidcPreLogoutEvent.unverifiedSubject` and `unverifiedIssuer`; `currentUser` is nullable.
