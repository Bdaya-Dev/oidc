# Oidc Default Store

[![openid certification](http://openid.net/wordpress-content/uploads/2016/05/oid-l-certification-mark-l-cmyk-150dpi-90mm.jpg)](https://openid.net/developers/certified-openid-connect-implementations/)

[![style: very good analysis][very_good_analysis_badge]][very_good_analysis_link]
[![Powered by Mason](https://img.shields.io/endpoint?url=https%3A%2F%2Ftinyurl.com%2Fmason-badge)](https://github.com/felangel/mason)
[![License: MIT][license_badge]][license_link]

The default `OidcStore` implementation for `package:oidc`, using [flutter_secure_storage](https://github.com/mogol/flutter_secure_storage) and [shared_preferences](https://pub.dev/packages/shared_preferences)

Make sure you read the [![Wiki](https://img.shields.io/badge/wiki-purple)](https://bdaya-dev.github.io/oidc/oidc_default_store/) for extra information.

## Installation 💻

**❗ In order to start using Oidc Default Store you must have the [Flutter SDK][flutter_install_link] installed on your machine.**

Add `oidc_default_store` to your `pubspec.yaml`:

```yaml
dependencies:
  oidc_default_store:
```

Install it:

```sh
flutter packages get
```



## Usage

```dart
// Tokens in platform secure storage; throws OidcException if it is unavailable.
final store = OidcDefaultStore.secure();

// Tokens in plaintext shared_preferences (localStorage on web).
final plain = OidcDefaultStore.insecure();
```

`OidcDefaultStore()` is deprecated and becomes secure in 3.0.0. `.secure()` migrates existing plaintext tokens into secure storage on first read (the plaintext copy is deleted only after the secure write succeeds). On macOS enable the Keychain Sharing entitlement; on Linux install `libsecret` with a running keyring. 

On web, `.secure()` encrypts `secureTokens` with AES-GCM (through `OidcWebStore` from `oidc_web_core`, with a non-extractable key held in IndexedDB), migrates existing plaintext values on first read, and throws an `OidcException` instead of writing plaintext (for example on plain `http` outside `localhost`). This protects against disk, profile and backup scraping only. It does not protect against XSS, because script in your origin can ask the browser to decrypt, so prefer a BFF for high-value apps. Passing a `FlutterSecureStorage` on web instead only obfuscates the data: `flutter_secure_storage_web` stores its key in the same `localStorage`.

---

## Running Tests 🧪

For first time users, install the [very_good_cli][very_good_cli_link]:

```sh
dart pub global activate very_good_cli
```

To run all unit tests:

```sh
very_good test --coverage
```

To view the generated coverage report you can use [lcov](https://github.com/linux-test-project/lcov).

```sh
# Generate Coverage Report
genhtml coverage/lcov.info -o coverage/

# Open Coverage Report
open coverage/index.html
```

[flutter_install_link]: https://docs.flutter.dev/get-started/install
[github_actions_link]: https://docs.github.com/en/actions/learn-github-actions
[license_badge]: https://img.shields.io/badge/license-MIT-blue.svg
[license_link]: https://opensource.org/licenses/MIT
[logo_black]: https://raw.githubusercontent.com/VGVentures/very_good_brand/main/styles/README/vgv_logo_black.png#gh-light-mode-only
[logo_white]: https://raw.githubusercontent.com/VGVentures/very_good_brand/main/styles/README/vgv_logo_white.png#gh-dark-mode-only
[mason_link]: https://github.com/felangel/mason
[very_good_analysis_badge]: https://img.shields.io/badge/style-very_good_analysis-B22C89.svg
[very_good_analysis_link]: https://pub.dev/packages/very_good_analysis
[very_good_cli_link]: https://pub.dev/packages/very_good_cli
[very_good_coverage_link]: https://github.com/marketplace/actions/very-good-coverage
[very_good_ventures_link]: https://verygood.ventures
[very_good_ventures_link_light]: https://verygood.ventures#gh-light-mode-only
[very_good_ventures_link_dark]: https://verygood.ventures#gh-dark-mode-only
[very_good_workflows_link]: https://github.com/VeryGoodOpenSource/very_good_workflows
