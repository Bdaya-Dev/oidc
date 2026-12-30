## 2.0.0

> Note: This release has breaking changes.

 - **FIX**: require window_to_front 1.0.0 and asn1lib 1.5.0 (oidc_desktop now needs Flutter 3.41) ([#603](https://github.com/Bdaya-Dev/oidc/issues/603)). ([e2ef4f43](https://github.com/Bdaya-Dev/oidc/commit/e2ef4f43886cbbeecd1fe6a120f8dbe2dffba63c))
 - **FIX**(oidc_loopback_listener): sign-in tokens no longer end up in the browser's URL, Referer or cache ([#570](https://github.com/Bdaya-Dev/oidc/issues/570)). ([26123318](https://github.com/Bdaya-Dev/oidc/commit/26123318cc078bc73fc19e1d1c2903737a173a2d))
 - **FIX**(oidc_darwin): on iOS, wait for the sheet before cancelling a flow that has not shown it yet ([#648](https://github.com/Bdaya-Dev/oidc/issues/648)). ([6c6b98f9](https://github.com/Bdaya-Dev/oidc/commit/6c6b98f95c203db5bff999b3d618434dd1939e9c))
 - **FIX**(oidc_desktop,oidc_darwin,oidc_loopback_listener): a failed browser launch closes only its own flow. ([6efb465e](https://github.com/Bdaya-Dev/oidc/commit/6efb465e6077c87be68fa762ab3d58d31e81398c))
 - **FIX**(oidc_desktop,oidc_darwin,oidc_core): sign-in fails right away and frees the port when the browser can't be opened. ([a5d271bc](https://github.com/Bdaya-Dev/oidc/commit/a5d271bcda28a8dc812c1a270dc48c83addcd0f8))
 - **FIX**(oidc_loopback_listener): serve localhost redirects on both 127.0.0.1 and ::1 ([#534](https://github.com/Bdaya-Dev/oidc/issues/534)). ([5d06f9f7](https://github.com/Bdaya-Dev/oidc/commit/5d06f9f7ca4228fdc61558a4169128b6581a8ba8))
 - **FIX**(oidc,oidc_android,oidc_darwin,oidc_desktop,oidc_cli,oidc_web_core,oidc_web): return the raw redirect so JARM responses verify. ([b8466533](https://github.com/Bdaya-Dev/oidc/commit/b8466533fa0bf09e87857ce35745b5d41af86d8b))
 - **FIX**(oidc_darwin): capture fragment responses in the macOS loopback mode. ([786cd325](https://github.com/Bdaya-Dev/oidc/commit/786cd3259ea5a9b36761f8bd37d3341dff997652))
 - **FIX**(oidc_loopback_listener): a redirect with a wrong or missing state goes to the sole waiting flow. ([7e3eef32](https://github.com/Bdaya-Dev/oidc/commit/7e3eef32277634d10ce1dccb09a30063ad3464f5))
 - **FIX**(oidc_loopback_listener): the port is released before a settled flow returns; format and lint touch-ups. ([87fb9f7a](https://github.com/Bdaya-Dev/oidc/commit/87fb9f7a88cdf1dac99247d8a2f6fa2a92781023))
 - **FIX**(oidc_darwin): iOS: resolve a flow only after its sheet is dismissed, and start the next only once it is gone ([#503](https://github.com/Bdaya-Dev/oidc/issues/503)) ([#504](https://github.com/Bdaya-Dev/oidc/issues/504)). ([52033987](https://github.com/Bdaya-Dev/oidc/commit/52033987c6499e198cbf5cf156f0e04dfb6bd3d0))
 - **FIX**(oidc_loopback_listener): fail serverCompleter when the loopback bind fails. ([adcd1045](https://github.com/Bdaya-Dev/oidc/commit/adcd1045941e3bc20564ffc830b9c63bcbfce0f9))
 - **FIX**(oidc_darwin): share one native-events stream across managers. ([6e55d480](https://github.com/Bdaya-Dev/oidc/commit/6e55d4800c97041294fa88942fabfe724150b382))
 - **FIX**(oidc_android): share one native-events stream across managers. ([ce9adae5](https://github.com/Bdaya-Dev/oidc/commit/ce9adae510dd91bd5258d0bc956655e2c7c52c55))
 - **FEAT**(oidc_android,oidc_core): a sign-in that Android interrupts is finished on the next start ([#726](https://github.com/Bdaya-Dev/oidc/issues/726)). ([3fe9f032](https://github.com/Bdaya-Dev/oidc/commit/3fe9f0325c1b019c7f00b7ba1a9842dd13938787))
 - **FEAT**(oidc_loopback_listener): a same-owner flow replaces the owner's earlier flow on port 0 too. ([d622b0a1](https://github.com/Bdaya-Dev/oidc/commit/d622b0a18e62b5689d56c73db79ba4c06f231eb0))
 - **FEAT**(oidc_desktop,oidc_darwin,oidc_cli): flow timeout throws OidcFlowTimeoutException; loopback flows are owner-aware and cancellable. ([471ac283](https://github.com/Bdaya-Dev/oidc/commit/471ac28320e1ef5d2d2107aa450cc7336e835068))
 - **FEAT**(oidc_loopback_listener): route redirects on a shared port by state. ([06d2d6c7](https://github.com/Bdaya-Dev/oidc/commit/06d2d6c719d678176d40bc9a3981194be7514d16))
 - **DOCS**: add migration guides, package examples and the conformance comparison ([#530](https://github.com/Bdaya-Dev/oidc/issues/530)). ([573e1326](https://github.com/Bdaya-Dev/oidc/commit/573e1326e24b13d982d368249a007ff6ef5ed98d))
 - **DOCS**(oidc_android,oidc_darwin,oidc_desktop): Behaviour change: OidcUserManager calls getAuthorizationRedirect, so a subclass's getAuthorizationResponse override no longer runs; override getAuthorizationRedirect instead. ([2072e406](https://github.com/Bdaya-Dev/oidc/commit/2072e4062a1151874abfe9d24b024c1d130313c2))
 - **DOCS**: fix final-review findings (WASM claims, popup mode, fork metadata). ([824943de](https://github.com/Bdaya-Dev/oidc/commit/824943de353e22b3864367bd2133f5112c66f431))
 - **DOCS**: fix front-channel logout, web core id, loopback page and Android description. ([51143037](https://github.com/Bdaya-Dev/oidc/commit/511430373c46585c5d965f250f428b1fb3857f40))
 - **DOCS**: rewrite federated implementation READMEs for pub.dev readers. ([3c475164](https://github.com/Bdaya-Dev/oidc/commit/3c4751642424fe6fe9888599e75526efe1b3ce36))
 - **DOCS**: lengthen short pubspec descriptions for pub.dev. ([b37ff60d](https://github.com/Bdaya-Dev/oidc/commit/b37ff60d7bfd2211d10cd2a043fcd93a0e52c242))
 - **BREAKING** **REFACTOR**(oidc_core,crypto_keys_plus,oidc_default_store): clean up the public API for 6.0 ([#708](https://github.com/Bdaya-Dev/oidc/issues/708)). ([adfcdeae](https://github.com/Bdaya-Dev/oidc/commit/adfcdeae70227e17371de6e74f233a98bd83939c))
 - **BREAKING** **FIX**(oidc_desktop,oidc_darwin,oidc_web_core,oidc_core,oidc_android,oidc_platform_interface,oidc_cli,oidc_default_store,jose_plus): log lines and error messages keep less detail ([#694](https://github.com/Bdaya-Dev/oidc/issues/694)). ([52e0346b](https://github.com/Bdaya-Dev/oidc/commit/52e0346b1828180780eec7e3fc65c8f0ad16f360))
 - **BREAKING** **FIX**(oidc_desktop,oidc_darwin,oidc_core,oidc_loopback_listener): a browser that can't be opened fails sign-in at once. ([e0086bcd](https://github.com/Bdaya-Dev/oidc/commit/e0086bcdc57025507ecd25e344903a6d258f1a37))
 - **BREAKING** **FEAT**(oidc_desktop,oidc_windows,oidc_linux,oidc_darwin): bring the app to the front without window_to_front ([#765](https://github.com/Bdaya-Dev/oidc/issues/765)). ([b412affc](https://github.com/Bdaya-Dev/oidc/commit/b412affc754735f12ac089238810d8bfca3483ef))
 - **BREAKING** **FEAT**(oidc_default_store): keep tokens in secure storage by default, encrypted on web, and add OidcDefaultStore.insecure() ([#524](https://github.com/Bdaya-Dev/oidc/issues/524)). ([b44e61c3](https://github.com/Bdaya-Dev/oidc/commit/b44e61c341b3d8e66a0cae2884a3786647952e12))
 - **BREAKING** **FEAT**(oidc,oidc_android,oidc_darwin,oidc_desktop,oidc_cli,oidc_web_core,oidc_web): sign-in goes through getAuthorizationRedirect, so JARM responses are verified. ([a6d0d47b](https://github.com/Bdaya-Dev/oidc/commit/a6d0d47b51c64c33ee3e73aaa0d0dd158302ff7a))
 - **BREAKING** **FEAT**(oidc_darwin): queue ASWebAuthenticationSession flows across managers; distinct TIMEOUT and SUPERSEDED results. ([0eff6fff](https://github.com/Bdaya-Dev/oidc/commit/0eff6fff6ee02ae1a6ea9e55804f9e9346e29ce3))

## 1.1.3

 - Update a dependency to the latest release.

## 1.1.2

 - Update a dependency to the latest release.

## 1.1.1

 - Update a dependency to the latest release.

## 1.1.0

 - **FEAT**(oidc_darwin): add macOS loopback system-browser navigation mode ([#124](https://github.com/Bdaya-Dev/oidc/issues/124)) ([#398](https://github.com/Bdaya-Dev/oidc/issues/398)). ([a8d758f7](https://github.com/Bdaya-Dev/oidc/commit/a8d758f74fd86b93e74fabe6c561235ca4ee3343))

## 1.0.0

> Upgrading? See [Upgrading to oidc 1.0](https://bdaya-dev.github.io/oidc/migration/oidc-1/).

> Note: This release has breaking changes.

 - **FIX**: resolve all four library bugs; drive honest unit coverage to ~95% ([#368](https://github.com/Bdaya-Dev/oidc/issues/368)). ([c86bee17](https://github.com/Bdaya-Dev/oidc/commit/c86bee17189a0a70fee947c685e91a55062b1d35))
 - **FIX**(oidc_darwin): implement flowTimeoutSeconds for the Apple ASWebAuthenticationSession flow. ([482f0186](https://github.com/Bdaya-Dev/oidc/commit/482f0186b8cdb37d309118de187e1c8496555d9a))
 - **DOCS**(oidc_darwin): add the on-device verification checklist. ([b22a1c06](https://github.com/Bdaya-Dev/oidc/commit/b22a1c06316a33198dbcd2826bee4fe4f9c608c8))
 - **BREAKING** **FEAT**: merge oidc_ios + oidc_macos into a unified oidc_darwin plugin. ([db73858e](https://github.com/Bdaya-Dev/oidc/commit/db73858e71b3b869326867b05b9d1ead3629acb9))
 - **FEAT**: initial release of `oidc_darwin`, the unified iOS + macOS
   implementation of the `oidc` plugin. It merges and supersedes `oidc_ios` and
   `oidc_macos` into a single Flutter `sharedDarwinSource` plugin (one Swift
   target, one `Package.swift`, one podspec), driving the
   `ASWebAuthenticationSession` browser primitive via the Pigeon-generated
   `OidcAppleHostApi`.
 - **BREAKING**: replaces `oidc_ios` and `oidc_macos`. Apps that depend on the
   `oidc` umbrella package need no changes; anyone depending on `oidc_ios` or
   `oidc_macos` directly should switch to `oidc_darwin`.
