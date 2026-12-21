---
description: "OidcMemoryStore is an in-memory OidcStore from oidc_core for tests and CLI apps that don't need to persist the session."
---

# OidcMemoryStore

Part of [![package:oidc_core][package_image]][package_link].

`OidcMemoryStore` keeps everything in memory and persists nothing, so the user is signed out when the process ends. Use it in tests and in CLI apps that don't need to remember the session.

```dart
final store = OidcMemoryStore();
// Pass it as the `store` argument of any OidcUserManagerBase subclass.
```

For a store that persists, see [OidcDefaultStore](oidc_default_store.md) (Flutter) or [OidcWebStore](oidc_web_store.md) (Dart web).

[package_link]: https://pub.dev/packages/oidc_core
[package_image]: https://img.shields.io/badge/package-oidc__core-0175C2?logo=dart&logoColor=white
