# Migration guides

Each major release of `oidc` has a page that lists its breaking changes and what to change in your app. The other packages (`oidc_core`, `oidc_android`, `oidc_default_store` and the rest) release their majors at the same time as `oidc`, so each page also covers the versions that shipped with it. Apps that use `oidc_core` or `oidc_web_core` without Flutter can follow the same pages; sections that only apply to Flutter apps say so.

| Upgrading to | Main changes |
| --- | --- |
| [oidc 6.0](../oidc-migrating-to-6.md) | A stored session stays when start-up can't check it, and `restoreSession()` tries again; signing in to another account replaces the user; `OidcPreLogoutEvent.currentUser` can be null; the provider's keys have to be served over `https`. |
| [oidc 5.0](oidc-5.md) | Discovery documents with a mismatched issuer are rejected; `oidc_default_store` moves to `flutter_secure_storage` 11 (Android `minSdkVersion` 24); id_token validation methods take a context object. |
| [oidc 4.0](oidc-4.md) | Android Custom Tabs options take effect; the registered `token_endpoint_auth_method` wins; the PKCE verifier only comes from secure storage. |
| [oidc 3.0](oidc-3.md) | Android needs the `oidcRedirectScheme` placeholder again and `minSdkVersion` 23. |
| [oidc 2.0](oidc-2.md) | `init()` restores the cached user first and revalidates in the background; the discovery document is cached. |
| [oidc 1.0](oidc-1.md) | From 0.14: strict id_token verification, the native options redesign, Auth Tab on Android, `oidc_darwin` for iOS and macOS. |

If you skip several majors, apply the pages in order, oldest first. Later pages sometimes change something an earlier one set up (the Android setup changes in 1.0 and again in 3.0, for example).

Each package's `CHANGELOG.md` lists every change in a release, and its major entries link back here.
