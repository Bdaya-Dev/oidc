[![package:oidc_default_store][package_image]][package_link]

The recommended `OidcStore` implementation to use with flutter apps.

this store persists data on the disk (using [![shared_preferences][shared_preferences_image]][shared_preferences_link]) or `localStorage`/`sessionStorage` on web. 

With `OidcDefaultStore.secure()` the tokens are encrypted: platform secure storage via [![flutter_secure_storage][flutter_secure_storage_image]][flutter_secure_storage_link] on native, AES-GCM on web. See [Constructors](#constructors).

[package_link]: https://pub.dev/packages/oidc_default_store
[package_image]: https://img.shields.io/badge/package-oidc__default__store-0175C2?logo=dart&logoColor=white

[flutter_secure_storage_link]: https://pub.dev/packages/flutter_secure_storage
[flutter_secure_storage_image]: https://img.shields.io/badge/package-flutter__secure__storage-0175C2?logo=dart&logoColor=white

[shared_preferences_link]: https://pub.dev/packages/shared_preferences
[shared_preferences_image]: https://img.shields.io/badge/package-shared__preferences-0175C2?logo=dart&logoColor=white

## Constructors

| Constructor | `secureTokens` (access/refresh/id tokens, PKCE verifier) |
| --- | --- |
| `OidcDefaultStore.secure()` | Native: platform secure storage (`createHardenedSecureStorage()` by default). Web: AES-GCM encrypted `localStorage`. Throws an `OidcException` if encryption or secure storage fails; never falls back to plaintext. |
| `OidcDefaultStore.insecure()` | Plaintext `shared_preferences` (`localStorage` on web). |
| `OidcDefaultStore()` | **Deprecated.** Plaintext unless you pass `secureStorageInstance`, and silently falls back to plaintext if secure storage throws. The default becomes secure in 3.0.0. |

`.secure()` migrates existing data on read: if a key has no value in secure storage but a plaintext copy exists, the value is written to secure storage and only then is the plaintext copy deleted. If that write fails the plaintext stays and an `OidcException` is thrown, so upgrading does not log users out.

On non-web platforms `.secure()` also deletes leftover plaintext copies of migrated keys from the legacy `SharedPreferences` file (on Android that is a different file from the async store), and every write or removal clears any stale plaintext copy.

Platform requirements for `.secure()`: macOS needs the Keychain Sharing entitlement; Linux needs `libsecret` and a running keyring daemon.

### Web

Unless you pass `secureStorageInstance`, `.secure()` on web delegates `secureTokens` to a private `OidcWebStore(encryption: OidcWebStoreEncryption.required)` from `oidc_web_core`: AES-GCM with a non-extractable key stored in IndexedDB, so `localStorage` only holds `oidcenc.v1.` ciphertext. Plaintext values written earlier are re-written encrypted the first time they are read. If WebCrypto or IndexedDB is unavailable (plain `http` outside `localhost`, some private-browsing modes) it throws an `OidcException`; use `.insecure()` if you accept plaintext there.

This is at-rest protection only (disk, profile and backup scraping). It does not stop XSS: script running in your origin can ask the browser to decrypt. For high-value apps prefer a BFF with tokens in HttpOnly cookies.

An explicitly passed `FlutterSecureStorage` still wins on web, but `flutter_secure_storage_web` only obfuscates: it keeps its AES key in the same `localStorage` as the data. Do not treat it as encryption at rest.
