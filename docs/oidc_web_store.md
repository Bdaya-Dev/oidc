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

Each encrypted value belongs to the name it is stored under. A copy of it under the name of another key or another manager doesn't decrypt and reads as missing.

The first read converts tokens that an earlier version stored, plaintext or encrypted. If a value can't be converted, it stays as it is and is still used, except plaintext with `OidcWebStoreEncryption.required`, which throws. Earlier versions can't read the converted values, so users have to sign in again after a downgrade.

## Several tabs

Tabs take turns to write, remove and convert tokens, with a [lock of the browser](https://developer.mozilla.org/en-US/docs/Web/API/Web_Locks_API). If a tab hangs while it has the lock, the others go on after about a second. Browsers have no locks on an origin that isn't secure (plain `http` outside `localhost`), so two tabs can overwrite each other's changes there.

While you roll out an update, some tabs may still run the old version of your app. See [Web: tokens are stored in a new format](oidc-migrating-to-6.md#web-tokens-are-stored-in-a-new-format).

[package_link]: https://pub.dev/packages/oidc_web_core
[package_image]: https://img.shields.io/badge/package-oidc__web__core-0175C2?logo=dart&logoColor=white
