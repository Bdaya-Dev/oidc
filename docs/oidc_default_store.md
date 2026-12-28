---
description: "OidcDefaultStore is the OidcStore for Flutter apps: secure storage for tokens, shared_preferences and web storage for the rest."
---

# [![package:oidc_default_store][package_image]][package_link]

`OidcDefaultStore` is the `OidcStore` to use in Flutter apps. It works on every platform `package:oidc` supports.

## Where data goes

| Namespace | Mobile and desktop | Web |
| --- | --- | --- |
| `secureTokens` (access, refresh and ID tokens, PKCE verifier) | [flutter_secure_storage][flutter_secure_storage_link], if you pass a `FlutterSecureStorage` | flutter_secure_storage (WebCrypto-encrypted values in `localStorage`) if you pass a `FlutterSecureStorage`; otherwise `shared_preferences` (`localStorage`) |
| `session` | `shared_preferences` | `sessionStorage` by default, or `localStorage` |
| `state` | `shared_preferences` | `localStorage` (required for `samePage` navigation) |
| everything else | `shared_preferences` | `shared_preferences` (`localStorage`) |

!!! warning "Tokens are encrypted only if you ask for it"
    Without a `FlutterSecureStorage` instance, `secureTokens` falls back to `shared_preferences`, which is not encrypted at rest. The store logs a warning once when this happens. On web, tokens always live in `localStorage`: encrypted by flutter_secure_storage's experimental WebCrypto implementation if you pass an instance, plaintext otherwise. Neither protects against XSS, so consider a backend-for-frontend.

## Use it

```dart
import 'package:oidc_default_store/oidc_default_store.dart';

final store = OidcDefaultStore(
  secureStorageInstance: OidcDefaultStore.createHardenedSecureStorage(),
);
```

`createHardenedSecureStorage()` returns a `FlutterSecureStorage` with the recommended iOS and macOS keychain options (`first_unlock_this_device`: available after a reboot, never synced to iCloud). Use `const FlutterSecureStorage()` (import `package:flutter_secure_storage/flutter_secure_storage.dart`) if you want the plugin defaults.

Constructor options:

- `secureStorageInstance`: the `FlutterSecureStorage` used for tokens.
- `sharedPreferencesAsync`: share a `SharedPreferencesAsync` with the rest of your app. By default the store creates one and migrates its own keys once from the legacy `SharedPreferences`.
- `storagePrefix`: prefix for every key, `oidc` by default.
- `webSessionManagementLocation`: where the `session` namespace lives on web, `sessionStorage` by default.

### Migrating from 2.x

The `sharedPreferences` parameter, which took the legacy synchronous `SharedPreferences`, is gone. Remove the argument, or
pass a `SharedPreferencesAsync` as `sharedPreferencesAsync` if the rest of your app shares one:

```dart
// before
OidcDefaultStore(sharedPreferences: await SharedPreferences.getInstance());
// after
OidcDefaultStore();
// or
OidcDefaultStore(sharedPreferencesAsync: SharedPreferencesAsync());
```

Without `sharedPreferencesAsync`, signed-in users stay signed in: the first `init()` copies this store's keys (the ones under
`storagePrefix`) from the legacy `SharedPreferences`, where the removed parameter had written them, into
`SharedPreferencesAsync`. Three setups skip that copy, so copy the keys yourself before the first `init()` or users have to
sign in again:

- A default `OidcDefaultStore()` already ran once on this install, before your app started passing `sharedPreferences` or
  next to it. The copy happens only once, so what was written to the legacy store afterwards stays there.
- You pass your own `SharedPreferencesAsync`. The store leaves its contents to you.
- You set `storagePrefix` to `null` or `''`. Without a prefix the store can't tell its keys from the rest of your app's,
  so it doesn't copy anything. With `null` its keys look like `<namespace>.<key>` and `keys.<namespace>`, with the manager
  id in front when you give the manager one. With `''` they also start with a dot.

The copy is a few lines. `isOidcStoreKey` stands for your own check of the key format above:

```dart
final legacy = await SharedPreferences.getInstance();
final prefs = SharedPreferencesAsync();
for (final key in legacy.getKeys().where(isOidcStoreKey)) {
  final value = legacy.get(key);
  if (value is String) await prefs.setString(key, value);
  if (value is List) await prefs.setStringList(key, value.cast<String>());
}
```

Values in platform secure storage (tokens, when you pass a `FlutterSecureStorage`) aren't affected. On web nothing moves: the store reads and writes
`window.localStorage` itself there, and never used the instance you passed.

Platform setup for `flutter_secure_storage` is in the [getting started guide](oidc-getting-started.md). For a store that doesn't need Flutter, see [OidcWebStore](oidc_web_store.md) (web) and [OidcMemoryStore](oidc_memory_store.md) (tests and CLIs).

[package_link]: https://pub.dev/packages/oidc_default_store
[package_image]: https://img.shields.io/badge/package-oidc__default__store-0175C2?logo=dart&logoColor=white

[flutter_secure_storage_link]: https://pub.dev/packages/flutter_secure_storage
