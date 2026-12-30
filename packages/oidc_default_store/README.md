# oidc_default_store

[![Pub Version][pub_badge]][pub_link]
[![License: MIT][license_badge]][license_link]
[![style: very good analysis][very_good_analysis_badge]][very_good_analysis_link]
[![Test and Code Coverage](https://github.com/Bdaya-Dev/oidc/actions/workflows/tests.yaml/badge.svg?branch=main)](https://github.com/Bdaya-Dev/oidc/actions/workflows/tests.yaml?query=branch%3Amain)

The `OidcStore` that [`package:oidc`](https://pub.dev/packages/oidc) uses to persist sessions in a Flutter app. It keeps its data in [shared_preferences](https://pub.dev/packages/shared_preferences) (`localStorage` and `sessionStorage` on web), and keeps tokens in the secure storage of the platform: on Android in a file encrypted with a Keystore key, on iOS and macOS in the keychain, on Linux in the keyring, on Windows in an encrypted file, on web in AES-GCM encrypted `localStorage`.

## Install

```sh
flutter pub add oidc oidc_default_store
```

## Use it

```dart
import 'package:oidc_default_store/oidc_default_store.dart';

// Tokens in platform secure storage; throws an OidcException if it is unavailable.
final store = OidcDefaultStore();

// Tokens in plaintext shared_preferences (localStorage on web).
final plain = OidcDefaultStore.insecure();
```

Pass `store` to `OidcUserManager`. `OidcDefaultStore.secure()` is the same as `OidcDefaultStore()`, under an explicit name.

The default store never falls back to plaintext. It moves existing plaintext tokens into secure storage the first time it reads them, and deletes the plaintext copy only after the secure write succeeds.

On iOS and macOS the tokens survive a reboot but are never synced to iCloud or moved to another device. On macOS they are in the data protection keychain, which needs the Keychain Sharing entitlement and a provisioning profile. For an unsigned build, use `OidcDefaultStore(macOsDataProtectionKeychain: false)`.

To keep the tokens in another place, pass an `OidcSecureStorage` as `secureStorageInstance`. It is a small interface with `read`, `write` and `delete`.

`flutter test` has no secure storage, so in unit and widget tests the default store keeps the tokens in memory. `OidcMemoryStore` from `oidc_core` does that for all values.

On web, the default store encrypts `secureTokens` with AES-GCM through `OidcWebStore` from `oidc_web_core`, with a non-extractable key held in IndexedDB, and throws instead of writing plaintext (for example on plain `http` outside `localhost`). That protects against disk, profile and backup scraping, not against XSS, so prefer a backend-for-frontend for high-value apps.

## Upgrading from 2.x

In 2.x, `OidcDefaultStore()` wrote tokens in plaintext unless you passed `secureStorageInstance`. In 3.0.0 it keeps them in secure storage, and it moves existing plaintext tokens over on the first read, so users stay signed in. If you passed a `FlutterSecureStorage` as `secureStorageInstance`, [Migrating to 6.0](https://bdaya-dev.github.io/oidc/oidc-migrating-to-6/#securestorageinstance-takes-an-oidcsecurestorage) says whether to remove it or how to keep it. Where secure storage isn't available, it throws instead of writing plaintext: use `OidcDefaultStore.insecure()` there to keep the old behavior. The deprecated `sharedPreferences` parameter is gone. The [docs page](https://bdaya-dev.github.io/oidc/oidc_default_store/#migrating-from-2x) has the details.

## Platform setup

Secure storage needs a little native setup (Android `minSdk`, the macOS Keychain Sharing entitlement or `macOsDataProtectionKeychain: false`, a keyring on Linux, and so on). The steps are in the [getting started guide](https://bdaya-dev.github.io/oidc/oidc-getting-started/).

## A damaged preferences file

On Windows and Linux, `shared_preferences` keeps the whole app's settings in one
file. If that file is damaged (not valid JSON, or holding a `null`):

- the store's values in it count as missing, and one warning is logged;
- the file is never deleted or overwritten by this package;
- what the store would write there is kept in memory and lasts only until the
  app closes. By default tokens are in secure storage, so they survive a
  restart and only an unfinished sign-in is lost. With
  `OidcDefaultStore.insecure()` the whole session is in this file, so it lasts
  only until the app closes;
- signing out still signs the person out in the app, and then throws an
  `OidcException`: a token may still be on disk, because it cannot be removed
  from the file.

Three cases are not covered. A file with invalid UTF-8 still throws, as a locked
file does. A file that is valid JSON but not an object reads as empty, and the
next write replaces it. A file that another process takes longer than 100 ms to
write is taken for damaged while that lasts.

## Learn more

See the [docs page](https://bdaya-dev.github.io/oidc/oidc_default_store/) for the constructor options. To upgrade from an earlier major version, follow the [migration guides](https://bdaya-dev.github.io/oidc/migration/).

[pub_badge]: https://img.shields.io/pub/v/oidc_default_store
[pub_link]: https://pub.dev/packages/oidc_default_store
[license_badge]: https://img.shields.io/badge/license-MIT-blue.svg
[license_link]: https://opensource.org/licenses/MIT
[very_good_analysis_badge]: https://img.shields.io/badge/style-very_good_analysis-B22C89.svg
[very_good_analysis_link]: https://pub.dev/packages/very_good_analysis
