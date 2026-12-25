# oidc_default_store

[![Pub Version][pub_badge]][pub_link]
[![License: MIT][license_badge]][license_link]
[![style: very good analysis][very_good_analysis_badge]][very_good_analysis_link]
[![Test and Code Coverage](https://github.com/Bdaya-Dev/oidc/actions/workflows/tests.yaml/badge.svg?branch=main)](https://github.com/Bdaya-Dev/oidc/actions/workflows/tests.yaml?query=branch%3Amain)

The `OidcStore` that [`package:oidc`](https://pub.dev/packages/oidc) uses to persist sessions in a Flutter app. It keeps its data in [shared_preferences](https://pub.dev/packages/shared_preferences) (`localStorage` and `sessionStorage` on web), and keeps tokens in [flutter_secure_storage](https://pub.dev/packages/flutter_secure_storage) when you pass it a `FlutterSecureStorage` instance.

## Install

```sh
flutter pub add oidc oidc_default_store flutter_secure_storage
```

## Use it

```dart
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:oidc_default_store/oidc_default_store.dart';

final store = OidcDefaultStore(
  // Without this, tokens go to shared_preferences, which is not encrypted.
  secureStorageInstance: const FlutterSecureStorage(),
);
```

Pass `store` to `OidcUserManager`. If you leave out `secureStorageInstance`, the `secureTokens` namespace (access, refresh and ID tokens, and the PKCE code verifier) is written to `shared_preferences` unencrypted, and the store logs a warning once.

`OidcDefaultStore.createHardenedSecureStorage()` returns a `FlutterSecureStorage` with stricter iOS and macOS keychain settings: items survive a reboot but are never synced to iCloud or moved to another device.

On web, the browser has no secure place for secrets, so tokens end up in `localStorage`. Treat web persistence as best effort.

## Platform setup

`flutter_secure_storage` needs a little native setup (Android `minSdk`, the macOS Keychain Sharing entitlement, and so on). The steps are in the [getting started guide](https://bdaya-dev.github.io/oidc/oidc-getting-started/).

## Learn more

See the [docs page](https://bdaya-dev.github.io/oidc/oidc_default_store/) for the constructor options. To upgrade from an earlier major version, follow the [migration guides](https://bdaya-dev.github.io/oidc/migration/).

[pub_badge]: https://img.shields.io/pub/v/oidc_default_store
[pub_link]: https://pub.dev/packages/oidc_default_store
[license_badge]: https://img.shields.io/badge/license-MIT-blue.svg
[license_link]: https://opensource.org/licenses/MIT
[very_good_analysis_badge]: https://img.shields.io/badge/style-very_good_analysis-B22C89.svg
[very_good_analysis_link]: https://pub.dev/packages/very_good_analysis
