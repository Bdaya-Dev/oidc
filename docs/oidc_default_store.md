[![package:oidc_default_store][package_image]][package_link]

The recommended `OidcStore` implementation to use with flutter apps.

this store persists data on the disk (using [![shared_preferences][shared_preferences_image]][shared_preferences_link]) or `localStorage`/`sessionStorage` on web. 

And tries to encrypt it with [![flutter_secure_storage][flutter_secure_storage_image]][flutter_secure_storage_link]

[package_link]: https://pub.dev/packages/oidc_default_store
[package_image]: https://img.shields.io/badge/package-oidc__default__store-0175C2?logo=dart&logoColor=white

[flutter_secure_storage_link]: https://pub.dev/packages/flutter_secure_storage
[flutter_secure_storage_image]: https://img.shields.io/badge/package-flutter__secure__storage-0175C2?logo=dart&logoColor=white

[shared_preferences_link]: https://pub.dev/packages/shared_preferences
[shared_preferences_image]: https://img.shields.io/badge/package-shared__preferences-0175C2?logo=dart&logoColor=white

## Constructors

| Constructor | `secureTokens` (access/refresh/id tokens, PKCE verifier) |
| --- | --- |
| `OidcDefaultStore.secure()` | Platform secure storage (`createHardenedSecureStorage()` by default). Throws an `OidcException` if secure storage fails; never falls back to plaintext. |
| `OidcDefaultStore.insecure()` | Plaintext `shared_preferences` (`localStorage` on web). |
| `OidcDefaultStore()` | **Deprecated.** Plaintext unless you pass `secureStorageInstance`, and silently falls back to plaintext if secure storage throws. The default becomes secure in 3.0.0. |

`.secure()` migrates existing data on read: if a key has no value in secure storage but a plaintext copy exists, the value is written to secure storage and only then is the plaintext copy deleted. If that write fails the plaintext stays and an `OidcException` is thrown, so upgrading does not log users out.

Platform requirements for `.secure()`: macOS needs the Keychain Sharing entitlement; Linux needs `libsecret` and a running keyring daemon.

On web, `.secure()` keeps using browser storage (there is no real secret store in a browser) unless you pass `secureStorageInstance`. For a hardened web setup use `OidcWebStore` from `oidc_web_core`.
