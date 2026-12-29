---
description: "OidcWebStore is an OidcStore for Dart web apps without Flutter, backed by localStorage and sessionStorage."
---

# OidcWebStore

Part of [![package:oidc_web_core][package_image]][package_link].

`OidcWebStore` stores sessions in the browser's `localStorage` and `sessionStorage` through [package:web](https://dart.dev/interop/js-interop/package-web). Unlike [OidcDefaultStore](oidc_default_store.md), it doesn't depend on Flutter, so you can use it in Dart web apps.

```dart
final manager = OidcUserManagerWeb.lazy(
  // ...
  store: const OidcWebStore(),
);
```

Constructor options:

- `storagePrefix`: prefix for every key, `oidc` by default.
- `webSessionManagementLocation`: where the `session` namespace lives, `sessionStorage` by default or `localStorage`.
- `encryption`: how to protect the `secureTokens` namespace, see below.

## Token encryption

Tokens are encrypted with AES-GCM through WebCrypto. The key is non-extractable and kept in IndexedDB. The `encryption` option decides what happens when WebCrypto or IndexedDB isn't available, for example on a page that isn't a secure context:

- `OidcWebStoreEncryption.preferred` (default): fall back to plaintext in `localStorage` and log one warning. A token that is already encrypted reads as missing.
- `OidcWebStoreEncryption.required`: throw an `OidcException` instead of writing plaintext, and when reading a token that is already encrypted.

Every call tries to load the key again, so a browser that recovers doesn't need a page reload.

!!! warning "This does not protect against XSS"
    Encryption guards against someone reading a disk, a backup or DevTools. A script running on your page can still read tokens through the store. Defend against XSS itself, and consider a backend-for-frontend for high-value apps.

Tokens written before encryption existed are still read, and are rewritten encrypted on the next save. Downgrading to a version without encryption leaves those values unreadable.

[package_link]: https://pub.dev/packages/oidc_web_core
[package_image]: https://img.shields.io/badge/package-oidc__web__core-0175C2?logo=dart&logoColor=white
