# oidc_default_store

[![Pub Version][pub_badge]][pub_link]
[![License: MIT][license_badge]][license_link]
[![style: very good analysis][very_good_analysis_badge]][very_good_analysis_link]

The `OidcStore` that [`package:oidc`](https://pub.dev/packages/oidc) uses to persist sessions in a Flutter app. It keeps its data in [shared_preferences](https://pub.dev/packages/shared_preferences) (`localStorage` and `sessionStorage` on web), and with `OidcDefaultStore.secure()` keeps tokens in [flutter_secure_storage](https://pub.dev/packages/flutter_secure_storage) (AES-GCM encrypted `localStorage` on web).

## Install

```sh
flutter pub add oidc oidc_default_store
```

## Use it

```dart
import 'package:oidc_default_store/oidc_default_store.dart';

// Tokens in platform secure storage; throws an OidcException if it is unavailable.
final store = OidcDefaultStore.secure();

// Tokens in plaintext shared_preferences (localStorage on web).
final plain = OidcDefaultStore.insecure();
```

Pass `store` to `OidcUserManager`. `OidcDefaultStore()` still works but is deprecated: it writes tokens unencrypted unless you pass `secureStorageInstance`, and falls back to plaintext if secure storage throws. Its default becomes secure in 3.0.0.

`.secure()` never falls back to plaintext. It moves existing plaintext tokens into secure storage the first time it reads them, and deletes the plaintext copy only after the secure write succeeds.

`OidcDefaultStore.createHardenedSecureStorage()` builds the `FlutterSecureStorage` that `.secure()` uses by default, with stricter iOS and macOS keychain settings: items survive a reboot but are never synced to iCloud or moved to another device. On macOS the hardened default uses the data protection keychain, which needs the Keychain Sharing entitlement and a provisioning profile. For an unsigned build, pass `createHardenedSecureStorage(mOptions: const MacOsOptions(usesDataProtectionKeychain: false))` as `secureStorageInstance`.

On web, `.secure()` encrypts `secureTokens` with AES-GCM through `OidcWebStore` from `oidc_web_core`, with a non-extractable key held in IndexedDB, and throws instead of writing plaintext (for example on plain `http` outside `localhost`). That protects against disk, profile and backup scraping, not against XSS, so prefer a backend-for-frontend for high-value apps.

## Platform setup

`flutter_secure_storage` needs a little native setup (Android `minSdk`, the macOS Keychain Sharing entitlement or the legacy-keychain opt-out, a keyring on Linux, and so on). The steps are in the [getting started guide](https://bdaya-dev.github.io/oidc/oidc-getting-started/).

## Learn more

See the [docs page](https://bdaya-dev.github.io/oidc/oidc_default_store/) for the constructor options.

[pub_badge]: https://img.shields.io/pub/v/oidc_default_store
[pub_link]: https://pub.dev/packages/oidc_default_store
[license_badge]: https://img.shields.io/badge/license-MIT-blue.svg
[license_link]: https://opensource.org/licenses/MIT
[very_good_analysis_badge]: https://img.shields.io/badge/style-very_good_analysis-B22C89.svg
[very_good_analysis_link]: https://pub.dev/packages/very_good_analysis
