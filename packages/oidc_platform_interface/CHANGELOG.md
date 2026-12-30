## 2.0.0

> Note: This release has breaking changes.

 - **FEAT**(oidc_android,oidc_core): a sign-in that Android interrupts is finished on the next start ([#726](https://github.com/Bdaya-Dev/oidc/issues/726)). ([3fe9f032](https://github.com/Bdaya-Dev/oidc/commit/3fe9f0325c1b019c7f00b7ba1a9842dd13938787))
 - **FEAT**(oidc_platform_interface,oidc_android): ignored Auth Tab options reach apps as warnings with a details map ([#612](https://github.com/Bdaya-Dev/oidc/issues/612)). ([9ca4a93c](https://github.com/Bdaya-Dev/oidc/commit/9ca4a93cb992a1e6ece80f18cb97790ef80bfa18))
 - **FEAT**(oidc_platform_interface): add getAuthorizationRedirect, defaulting to getAuthorizationResponse. ([8e133a67](https://github.com/Bdaya-Dev/oidc/commit/8e133a6763d50290f4687b4bb22d3cf101554036))
 - **FEAT**(oidc_platform_interface): OidcInteractiveFlowCoordinator, owner-tagged native events, TIMEOUT/SUPERSEDED codes. ([46e1f8cd](https://github.com/Bdaya-Dev/oidc/commit/46e1f8cdcd85485aa91411bf1d00cf46abfcd09a))
 - **DOCS**(oidc_core): document the public API and require API docs ([#594](https://github.com/Bdaya-Dev/oidc/issues/594)). ([4d93aac2](https://github.com/Bdaya-Dev/oidc/commit/4d93aac23543c24029c0de9946e2c522b50f90eb))
 - **DOCS**: add migration guides, package examples and the conformance comparison ([#530](https://github.com/Bdaya-Dev/oidc/issues/530)). ([573e1326](https://github.com/Bdaya-Dev/oidc/commit/573e1326e24b13d982d368249a007ff6ef5ed98d))
 - **DOCS**: rewrite federated implementation READMEs for pub.dev readers. ([3c475164](https://github.com/Bdaya-Dev/oidc/commit/3c4751642424fe6fe9888599e75526efe1b3ce36))
 - **DOCS**: lengthen short pubspec descriptions for pub.dev. ([b37ff60d](https://github.com/Bdaya-Dev/oidc/commit/b37ff60d7bfd2211d10cd2a043fcd93a0e52c242))
 - **BREAKING** **REFACTOR**(oidc_core,crypto_keys_plus,oidc_default_store): clean up the public API for 6.0 ([#708](https://github.com/Bdaya-Dev/oidc/issues/708)). ([adfcdeae](https://github.com/Bdaya-Dev/oidc/commit/adfcdeae70227e17371de6e74f233a98bd83939c))
 - **BREAKING** **FIX**(oidc_desktop,oidc_darwin,oidc_web_core,oidc_core,oidc_android,oidc_platform_interface,oidc_cli,oidc_default_store,jose_plus): log lines and error messages keep less detail ([#694](https://github.com/Bdaya-Dev/oidc/issues/694)). ([52e0346b](https://github.com/Bdaya-Dev/oidc/commit/52e0346b1828180780eec7e3fc65c8f0ad16f360))
 - **BREAKING** **FEAT**(oidc_desktop,oidc_windows,oidc_linux,oidc_darwin): bring the app to the front without window_to_front ([#765](https://github.com/Bdaya-Dev/oidc/issues/765)). ([b412affc](https://github.com/Bdaya-Dev/oidc/commit/b412affc754735f12ac089238810d8bfca3483ef))
 - **BREAKING** **FEAT**(oidc_platform_interface): remove OidcNativeChannels and check lowest dependency versions in CI ([#747](https://github.com/Bdaya-Dev/oidc/issues/747)). ([04f02d46](https://github.com/Bdaya-Dev/oidc/commit/04f02d46e07844256906cc9441ff019237096eb3))
 - **BREAKING** **FEAT**(oidc_core): only invalid_grant ends a running session, and one tab refreshes at a time ([#732](https://github.com/Bdaya-Dev/oidc/issues/732)). ([f134d5ff](https://github.com/Bdaya-Dev/oidc/commit/f134d5ff80dab9260bf627c745312982fde6ae3b))

## 1.0.4

 - Update a dependency to the latest release.

## 1.0.3

 - Update a dependency to the latest release.

## 1.0.2

 - Update a dependency to the latest release.

## 1.0.1

 - Update a dependency to the latest release.

## 1.0.0

> Upgrading? See [Upgrading to oidc 1.0](https://bdaya-dev.github.io/oidc/migration/oidc-1/).

> Note: This release has breaking changes.

 - **FIX**: resolve all four library bugs; drive honest unit coverage to ~95% ([#368](https://github.com/Bdaya-Dev/oidc/issues/368)). ([c86bee17](https://github.com/Bdaya-Dev/oidc/commit/c86bee17189a0a70fee947c685e91a55062b1d35))
 - **FIX**(oidc_platform_interface): declare meta as a direct dependency. ([21b79a43](https://github.com/Bdaya-Dev/oidc/commit/21b79a436649435c97221a4adf29321c9873d2bd))
 - **FIX**(native): harden iOS threading, simplify Android redirect to one-line setup. ([a7553f32](https://github.com/Bdaya-Dev/oidc/commit/a7553f326c1d67ac2bd057b0864688d73df24661))
 - **FEAT**(observability): native browser events via the existing OidcEvent stream (Phase 3). ([91d1f5bd](https://github.com/Bdaya-Dev/oidc/commit/91d1f5bdfa1526aec170474181ec71ad1bf38c59))
 - **BREAKING** **FEAT**: merge oidc_ios + oidc_macos into a unified oidc_darwin plugin. ([db73858e](https://github.com/Bdaya-Dev/oidc/commit/db73858e71b3b869326867b05b9d1ead3629acb9))
 - **BREAKING** **FEAT**(native): migrate native transport to Pigeon + automate codegen. ([fc7606f3](https://github.com/Bdaya-Dev/oidc/commit/fc7606f3329cc493281a438ff76482436b018709))
 - **BREAKING** **FEAT**(oidc_macos): first-party ASWebAuthenticationSession; drop flutter_appauth. ([dc13f411](https://github.com/Bdaya-Dev/oidc/commit/dc13f411a3bfca4572a0f0e8fea2705365314d3c))
 - **BREAKING** **CHORE**: v1 dependency upgrade + drop the pigeon global-tool wrapper. ([45b62a3e](https://github.com/Bdaya-Dev/oidc/commit/45b62a3ef3f5b42cfb590111c9e37e144bbc11b0))

## 0.7.0+3

 - **DOCS**: remove logo branding from screenshots. ([2acf65d3](https://github.com/Bdaya-Dev/oidc/commit/2acf65d34fb47c0449653a73373168df3deb1735))

## 0.7.0+2

 - Update a dependency to the latest release.

## 0.7.0+1

 - Update a dependency to the latest release.

## 0.7.0

> Note: This release has breaking changes.

 - **BREAKING** **FEAT**: Support WASM ([#253](https://github.com/Bdaya-Dev/oidc/issues/253)). ([8b2931ef](https://github.com/Bdaya-Dev/oidc/commit/8b2931ef64c7b25609db563e3d14bf37f5504922))

## 0.6.0+9

 - **DOCS**: Add openid certification mark ([#240](https://github.com/Bdaya-Dev/oidc/issues/240)). ([89313199](https://github.com/Bdaya-Dev/oidc/commit/8931319937b9c263abae9ac873433dd6bd5fa637))

## 0.6.0+8

 - Update a dependency to the latest release.

## 0.6.0+7

 - Update a dependency to the latest release.

## 0.6.0+6

 - Update a dependency to the latest release.

## 0.6.0+5

 - Update a dependency to the latest release.

## 0.6.0+4

 - **REFACTOR**: minor lints and refactors. ([5ab9af70](https://github.com/Bdaya-Dev/oidc/commit/5ab9af70140be2a11f54d62a9d93c9c6edc9e554))

## 0.6.0+3

 - Update a dependency to the latest release.

## 0.6.0+2

 - Update a dependency to the latest release.

## 0.6.0+1

 - Update a dependency to the latest release.

## 0.6.0

> Note: This release has breaking changes.

 - **BREAKING** **FIX**: Opening in new tab not working reliably in Safari for iOS [#31](https://github.com/Bdaya-Dev/oidc/issues/31). ([2e30028b](https://github.com/Bdaya-Dev/oidc/commit/2e30028b79f7ed1e7835d4656278b022a9c0ec62))

## 0.5.0

> Note: This release has breaking changes.

 - **BREAKING** **FIX**: Opening in new tab not working reliably in Safari for iOS [#31](https://github.com/Bdaya-Dev/oidc/issues/31). ([2e30028b](https://github.com/Bdaya-Dev/oidc/commit/2e30028b79f7ed1e7835d4656278b022a9c0ec62))

## 0.4.0

> Note: This release has breaking changes.

 - Update a dependency to the latest release.
 - **BREAKING** **FEAT**: added `Map<String, dynamic> prepareForRedirectFlow(OidcPlatformSpecificOptions options)` to `OidcPlatform` to solve [issue #31](https://github.com/Bdaya-Dev/oidc/issues/31).

## 0.3.1+2

 - Update a dependency to the latest release.

## 0.3.1+1

 - Update a dependency to the latest release.

## 0.3.1

 - **FEAT**: implement the session management spec.

## 0.3.0+5

 - Update a dependency to the latest release.

## 0.3.0+4

 - Update a dependency to the latest release.

## 0.3.0+3

 - Update a dependency to the latest release.

## 0.3.0+2

 - Update a dependency to the latest release.

## 0.3.0+1

 - Update a dependency to the latest release.

## 0.3.0

> Note: This release has breaking changes.

 - **BREAKING** **CHANGE**: all packages.
 - **BREAKING** **CHANGE**: new platform interface.

## 0.2.1

 - **FEAT**: support logout.

## 0.2.0+1

 - Update a dependency to the latest release.

## 0.2.0

 - Working authorization code flow, without refresh_token support.

## 0.1.0+2

 - Update a dependency to the latest release.

# 0.1.0+1

* Initial release.
