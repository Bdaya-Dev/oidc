# Upgrading to oidc 2.0

Version 2.0 changes what `init()` does at startup. Apps compile unchanged. The only signature change is for subclasses of `OidcUserManagerBase`: the protected `loadCachedTokens()` is now `loadCachedTokens({bool forceRebuild = false})`, so an override needs the new parameter.

| Package | From | To |
| --- | --- | --- |
| oidc | 1.0.0 | 2.0.0 |
| oidc_core | 1.0.0 | 2.0.0 |
| oidc_web_core | 1.0.0 | 1.1.0 |
| oidc_default_store | 1.0.0 | 1.1.0 |
| oidc_darwin | 1.0.0 | 1.1.0 |
| oidc_platform_interface, oidc_android, oidc_web, oidc_linux, oidc_windows | 1.0.0 | 1.0.1 |

## Before you start

```yaml
dependencies:
  oidc: ^2.0.0
  oidc_core: ^2.0.0
```

Pure Dart apps upgrade `oidc_core` (and `oidc_web_core` to `^1.1.0` on the web).

## init() restores the cached user without waiting for the network

Before 2.0, `init()` fetched the discovery document, re-verified the cached token, refreshed it if it had expired and called UserInfo, and only then completed. Now `init()` restores the cached user from the store without any network call and completes. It revalidates in the background.

What your app will notice:

- `init()` returns faster, because it no longer waits for the network when there is a cached session.
- `userChanges()` emits twice on a cold start. The first value is the restored user, whose id_token is not yet verified. The second is the user rebuilt after revalidation, with a verified id_token (`parsedIdToken.isVerified`) or a refreshed token. On an offline cold start the verified value never comes. If you need `init()` to finish with a verified user, use `OidcInitMode.blockingValidate` (below).
- Background failures arrive on `events()`, and a restored session that fails revalidation is signed out again. This includes being offline: with the default settings, if the background check needs the provider (to refresh an expired access token, or to fetch keys from `jwks_uri`) and can't reach it, `userChanges()` emits `null` and the stored tokens are deleted. Set `supportOfflineAuth: true` to keep the stored tokens. Even then, if the signing keys have to come from `jwks_uri`, `userChanges()` still emits `null` while offline.
- When there is no cached user or no cached discovery document, `init()` still takes the blocking network path.

To keep `init()` blocking until the cached session is fully verified:

```dart
OidcUserManagerSettings(
  initMode: OidcInitMode.blockingValidate,
  // ...
)
```

`blockingValidate` is close to the old behaviour but not identical, because the discovery document now comes from a cache (next section). Add `discoveryDocumentMaxAge: Duration.zero` as well to fetch the document on every `init()` like before.

## The discovery document is cached

The manager stores the discovery document and reuses it for `discoveryDocumentMaxAge`, one day by default. Within that window it skips the `.well-known` request. After it, the document is refreshed, in the background under `cacheFirst`. If the refresh fails, for example offline, the stale copy is still used.

Set `discoveryDocumentMaxAge: Duration.zero` to refetch on every `init()`. If you rely on endpoint changes at the provider showing up on the next launch, lower the value.

## New controls over cached tokens

Two optional callbacks decide what happens to tokens restored from the store. Both default to `null`, which keeps the default policy.

- `isLoadedTokenAcceptable(user, validationErrors)` returns `true` to accept the restored token as it is, `false` to reject it, or `null` for the default.
- `shouldRemoveInvalidToken(user, validationErrors)` returns whether a rejected token is deleted from the store. The default deletes it unless `supportOfflineAuth` is on.

`metadataSeed` supplies endpoints that a provider leaves out of its discovery document.

## Web: redirect.html does not have to change

The web `redirect.html` page now posts a structured message to the app and shows its final state from the app's answer. Before, it always said "Operation Successful".

You do not have to update the file. The app still understands the older message that a copy of the previous page sends, so your existing `redirect.html` keeps working after the upgrade. It keeps its old wording.

Copy the new page from the example project if you want the accurate messages. The page is part of your project, so `pub upgrade` does not replace it. The new page needs the new package version, so update the package first and the page second. See the Web section of the [getting started guide](../oidc-getting-started.md).

## Other changes worth knowing

- `oidc_default_store` stores its non-secret values with `SharedPreferencesAsync`. On first run it copies its own keys from the legacy store, so existing data carries over. The `sharedPreferences` constructor parameter still works and is deprecated in favour of `sharedPreferencesAsync`.
- The PKCE `code_verifier` is kept in the encrypted token namespace instead of the plaintext state namespace. A login that was already in flight during the upgrade still completes.
- A refresh that fails emits `OidcTokenRefreshFailedEvent`, and a UserInfo 401 while resuming a session tries one refresh and then emits `OidcUserInfoFailedEvent`.
- When `expectedIssuer` is set, id_tokens are now checked against it, which pins the issuer for multi-tenant Microsoft Entra ID.
