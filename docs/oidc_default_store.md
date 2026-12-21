---
description: "OidcDefaultStore is the OidcStore for Flutter apps: secure storage for tokens, shared_preferences and web storage for the rest."
---

# [![package:oidc_default_store][package_image]][package_link]

`OidcDefaultStore` is the `OidcStore` to use in Flutter apps. It works on every platform `package:oidc` supports.

## Where data goes

| Namespace | Mobile and desktop | Web |
| --- | --- | --- |
| `secureTokens` (access, refresh and ID tokens, PKCE verifier) | [flutter_secure_storage][flutter_secure_storage_link] with `.secure()`; `shared_preferences` with `.insecure()` | `.secure()`: AES-GCM encrypted `localStorage`; `.insecure()`: plaintext `localStorage` |
| `session` | `shared_preferences` | `sessionStorage` by default, or `localStorage` |
| `state` | `shared_preferences` | `localStorage` (required for `samePage` navigation) |
| everything else | `shared_preferences` | `shared_preferences` (`localStorage`) |

## Pick a constructor

```dart
import 'package:oidc_default_store/oidc_default_store.dart';

// Tokens in platform secure storage; throws an OidcException if it is unavailable.
final store = OidcDefaultStore.secure();

// Tokens in plaintext shared_preferences (localStorage on web).
final plain = OidcDefaultStore.insecure();
```

| Constructor | `secureTokens` |
| --- | --- |
| `OidcDefaultStore.secure()` | Native: platform secure storage, built by `createHardenedSecureStorage()` unless you pass `secureStorageInstance`. Web: AES-GCM encrypted `localStorage`. If encryption or secure storage fails it throws an `OidcException`; it never falls back to plaintext. |
| `OidcDefaultStore.insecure()` | Plaintext `shared_preferences` (`localStorage` on web). |
| `OidcDefaultStore()` | **Deprecated.** Plaintext unless you pass `secureStorageInstance`, and it silently falls back to plaintext if secure storage throws. The default becomes secure in 3.0.0. |

Other constructor options (all three constructors):

- `sharedPreferencesAsync`: share a `SharedPreferencesAsync` with the rest of your app. By default the store creates one and migrates its own keys once from the legacy `SharedPreferences`. The `sharedPreferences` parameter on the deprecated constructor is itself deprecated.
- `storagePrefix`: prefix for every key, `oidc` by default.
- `webSessionManagementLocation`: where the `session` namespace lives on web, `sessionStorage` by default.

### Migrating existing plaintext tokens

`.secure()` migrates on read. If a key has no value in secure storage but a plaintext copy exists, the value is written to secure storage first, and the plaintext copy is deleted only after that write succeeds. If the write fails the plaintext stays and an `OidcException` is thrown, so an upgrade does not log users out. Every write or removal also clears a stale plaintext copy, including the one the pre-async `shared_preferences` API left under a `flutter.` prefix.

### Platform notes for `.secure()`

- **Android**: needs `minSdk` 24 and a working Keystore.
- **iOS**: the hardened options use `first_unlock_this_device`: the item survives a reboot but is never synced to iCloud or moved to another device.
- **macOS**: the hardened options keep the data protection keychain, which binds items to the app's signature. It needs the Keychain Sharing entitlement and a provisioning profile. An unsigned build (CI, `flutter run` without a team) or an app that can't ship the entitlement can use the legacy keychain instead, which needs neither:

    ```dart
    final store = OidcDefaultStore.secure(
      secureStorageInstance: OidcDefaultStore.createHardenedSecureStorage(
        mOptions: const MacOsOptions(usesDataProtectionKeychain: false),
      ),
    );
    ```

    The legacy keychain is still encrypted and per-app, but it doesn't give you the data protection class guarantees. Prefer the default for a signed release build.
- **Linux**: needs `libsecret` and a running, unlocked keyring daemon such as `gnome-keyring`. A headless machine has neither, so start a D-Bus session and unlock the keyring first (the example's CI job does exactly this).
- **Windows**: no extra setup.

### Web

Unless you pass `secureStorageInstance`, `.secure()` on web hands `secureTokens` to a private `OidcWebStore(encryption: OidcWebStoreEncryption.required)` from `oidc_web_core`. It encrypts with AES-GCM using a non-extractable key stored in IndexedDB, so `localStorage` only holds `oidcenc.v1.` ciphertext. Plaintext written earlier is re-written encrypted the first time it is read. If WebCrypto or IndexedDB is unavailable (plain `http` outside `localhost`, some private-browsing modes) it throws an `OidcException`; use `.insecure()` if you accept plaintext there.

This protects against disk, profile and backup scraping only. Script running in your origin can still ask the browser to decrypt, so for high-value apps prefer a backend-for-frontend with tokens in HttpOnly cookies.

An explicitly passed `FlutterSecureStorage` still wins on web, but `flutter_secure_storage_web` only obfuscates: it keeps its AES key in the same `localStorage` as the data. Don't treat it as encryption at rest.

Native setup for `flutter_secure_storage` is in the [getting started guide](oidc-getting-started.md). For a store that doesn't need Flutter, see [OidcWebStore](oidc_web_store.md) (web) and [OidcMemoryStore](oidc_memory_store.md) (tests and CLIs).

[package_link]: https://pub.dev/packages/oidc_default_store
[package_image]: https://img.shields.io/badge/package-oidc__default__store-0175C2?logo=dart&logoColor=white

[flutter_secure_storage_link]: https://pub.dev/packages/flutter_secure_storage
