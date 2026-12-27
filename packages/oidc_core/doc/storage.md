# Storage

A manager persists its state, the session and the tokens through an `OidcStore`, split into namespaces (`OidcStoreNamespace`). `OidcMemoryStore` keeps everything in memory. Flutter apps usually use `OidcDefaultStore` from [`oidc_default_store`](https://pub.dev/packages/oidc_default_store), and Dart web apps `OidcWebStore` from [`oidc_web_core`](https://pub.dev/packages/oidc_web_core).

More: [OidcStore](https://bdaya-dev.github.io/oidc/oidc_core/#oidcreadonlystore-oidcstore).
