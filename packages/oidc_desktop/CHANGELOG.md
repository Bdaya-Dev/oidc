## 2.0.0

> Note: This release has breaking changes.

 - **FIX**(oidc_loopback_listener): signed (JARM) sign-ins finish when several wait on one port ([#725](https://github.com/Bdaya-Dev/oidc/issues/725)). ([7b2d380e](https://github.com/Bdaya-Dev/oidc/commit/7b2d380ebad1b327ac119f837cd314e72a0e7132))
 - **FIX**: require window_to_front 1.0.0 and asn1lib 1.5.0 (oidc_desktop now needs Flutter 3.41) ([#603](https://github.com/Bdaya-Dev/oidc/issues/603)). ([e2ef4f43](https://github.com/Bdaya-Dev/oidc/commit/e2ef4f43886cbbeecd1fe6a120f8dbe2dffba63c))
 - **FIX**(oidc_loopback_listener): sign-in tokens no longer end up in the browser's URL, Referer or cache ([#570](https://github.com/Bdaya-Dev/oidc/issues/570)). ([26123318](https://github.com/Bdaya-Dev/oidc/commit/26123318cc078bc73fc19e1d1c2903737a173a2d))
 - **FIX**(oidc_desktop,oidc_darwin,oidc_loopback_listener): a failed browser launch closes only its own flow. ([6efb465e](https://github.com/Bdaya-Dev/oidc/commit/6efb465e6077c87be68fa762ab3d58d31e81398c))
 - **FIX**(oidc_desktop,oidc_darwin,oidc_core): sign-in fails right away and frees the port when the browser can't be opened. ([a5d271bc](https://github.com/Bdaya-Dev/oidc/commit/a5d271bcda28a8dc812c1a270dc48c83addcd0f8))
 - **FIX**(oidc_loopback_listener): serve localhost redirects on both 127.0.0.1 and ::1 ([#534](https://github.com/Bdaya-Dev/oidc/issues/534)). ([5d06f9f7](https://github.com/Bdaya-Dev/oidc/commit/5d06f9f7ca4228fdc61558a4169128b6581a8ba8))
 - **FIX**(oidc,oidc_android,oidc_darwin,oidc_desktop,oidc_cli,oidc_web_core,oidc_web): return the raw redirect so JARM responses verify. ([b8466533](https://github.com/Bdaya-Dev/oidc/commit/b8466533fa0bf09e87857ce35745b5d41af86d8b))
 - **FIX**(oidc_loopback_listener): a redirect with a wrong or missing state goes to the sole waiting flow. ([7e3eef32](https://github.com/Bdaya-Dev/oidc/commit/7e3eef32277634d10ce1dccb09a30063ad3464f5))
 - **FIX**(oidc_loopback_listener): the port is released before a settled flow returns; format and lint touch-ups. ([87fb9f7a](https://github.com/Bdaya-Dev/oidc/commit/87fb9f7a88cdf1dac99247d8a2f6fa2a92781023))
 - **FIX**(oidc_loopback_listener): fail serverCompleter when the loopback bind fails. ([adcd1045](https://github.com/Bdaya-Dev/oidc/commit/adcd1045941e3bc20564ffc830b9c63bcbfce0f9))
 - **FEAT**(oidc_loopback_listener): a same-owner flow replaces the owner's earlier flow on port 0 too. ([d622b0a1](https://github.com/Bdaya-Dev/oidc/commit/d622b0a18e62b5689d56c73db79ba4c06f231eb0))
 - **FEAT**(oidc_desktop,oidc_darwin,oidc_cli): flow timeout throws OidcFlowTimeoutException; loopback flows are owner-aware and cancellable. ([471ac283](https://github.com/Bdaya-Dev/oidc/commit/471ac28320e1ef5d2d2107aa450cc7336e835068))
 - **FEAT**(oidc_loopback_listener): route redirects on a shared port by state. ([06d2d6c7](https://github.com/Bdaya-Dev/oidc/commit/06d2d6c719d678176d40bc9a3981194be7514d16))
 - **DOCS**: add migration guides, package examples and the conformance comparison ([#530](https://github.com/Bdaya-Dev/oidc/issues/530)). ([573e1326](https://github.com/Bdaya-Dev/oidc/commit/573e1326e24b13d982d368249a007ff6ef5ed98d))
 - **DOCS**: add the changelogs of the 1.0.1, 4.0.1 and 1.1.2 releases ([#695](https://github.com/Bdaya-Dev/oidc/issues/695)). ([e06fe7d8](https://github.com/Bdaya-Dev/oidc/commit/e06fe7d8aff6da40320241d4b0aef3e3322d0518))
 - **DOCS**(oidc_android,oidc_darwin,oidc_desktop): Behaviour change: OidcUserManager calls getAuthorizationRedirect, so a subclass's getAuthorizationResponse override no longer runs; override getAuthorizationRedirect instead. ([2072e406](https://github.com/Bdaya-Dev/oidc/commit/2072e4062a1151874abfe9d24b024c1d130313c2))
 - **DOCS**: rewrite federated implementation READMEs for pub.dev readers. ([3c475164](https://github.com/Bdaya-Dev/oidc/commit/3c4751642424fe6fe9888599e75526efe1b3ce36))
 - **BREAKING** **REFACTOR**(oidc_core,crypto_keys_plus,oidc_default_store): clean up the public API for 6.0 ([#708](https://github.com/Bdaya-Dev/oidc/issues/708)). ([adfcdeae](https://github.com/Bdaya-Dev/oidc/commit/adfcdeae70227e17371de6e74f233a98bd83939c))
 - **BREAKING** **FIX**(oidc_desktop,oidc_darwin,oidc_web_core,oidc_core,oidc_android,oidc_platform_interface,oidc_cli,oidc_default_store,jose_plus): log lines and error messages keep less detail ([#694](https://github.com/Bdaya-Dev/oidc/issues/694)). ([52e0346b](https://github.com/Bdaya-Dev/oidc/commit/52e0346b1828180780eec7e3fc65c8f0ad16f360))
 - **BREAKING** **FIX**(oidc_desktop,oidc_darwin,oidc_core,oidc_loopback_listener): a browser that can't be opened fails sign-in at once. ([e0086bcd](https://github.com/Bdaya-Dev/oidc/commit/e0086bcdc57025507ecd25e344903a6d258f1a37))
 - **BREAKING** **FEAT**(oidc_desktop,oidc_windows,oidc_linux,oidc_darwin): bring the app to the front without window_to_front ([#765](https://github.com/Bdaya-Dev/oidc/issues/765)). ([b412affc](https://github.com/Bdaya-Dev/oidc/commit/b412affc754735f12ac089238810d8bfca3483ef))
 - **BREAKING** **FEAT**(oidc_default_store): keep tokens in secure storage by default, encrypted on web, and add OidcDefaultStore.insecure() ([#524](https://github.com/Bdaya-Dev/oidc/issues/524)). ([b44e61c3](https://github.com/Bdaya-Dev/oidc/commit/b44e61c341b3d8e66a0cae2884a3786647952e12))
 - **BREAKING** **FEAT**(oidc,oidc_android,oidc_darwin,oidc_desktop,oidc_cli,oidc_web_core,oidc_web): sign-in goes through getAuthorizationRedirect, so JARM responses are verified. ([a6d0d47b](https://github.com/Bdaya-Dev/oidc/commit/a6d0d47b51c64c33ee3e73aaa0d0dd158302ff7a))

## 1.1.2

 - **FIX**(oidc_desktop): the log lines about opening the browser no longer include the sign-out link's ID token or other query values. ([ae483683](https://github.com/Bdaya-Dev/oidc/commit/ae48368308f43666c0dfbc2eddffec41adae2a43))

## 1.1.1

 - Update a dependency to the latest release.

## 1.1.0

 - **FEAT**(oidc_loopback_listener): capture form_post bodies and fragments. ([3bc512c3](https://github.com/Bdaya-Dev/oidc/commit/3bc512c3b0fa9377635083707ecc5d7f7886fdea))

## 1.0.2

 - Update a dependency to the latest release.

## 1.0.1

 - Update a dependency to the latest release.

## 1.0.0

> Note: This release has breaking changes.

 - **FIX**: resolve all four library bugs; drive honest unit coverage to ~95% ([#368](https://github.com/Bdaya-Dev/oidc/issues/368)). ([c86bee17](https://github.com/Bdaya-Dev/oidc/commit/c86bee17189a0a70fee947c685e91a55062b1d35))
 - **FEAT**(oidc): batch-2 audit hardening (loopback timeout, auth_time/max_age, resilient discovery parse, unverified-userinfo guard). ([d7f5965a](https://github.com/Bdaya-Dev/oidc/commit/d7f5965ac4ecbad0d7a79849e0e89d729a736169))
 - **BREAKING** **CHORE**: retire oidc_flutter_appauth (flutter_appauth fully removed). ([4805b1b4](https://github.com/Bdaya-Dev/oidc/commit/4805b1b4eff7c292a5cf826f2595f2ddd8b82944))

## 0.7.0+3

 - **DOCS**: remove logo branding from screenshots. ([2acf65d3](https://github.com/Bdaya-Dev/oidc/commit/2acf65d34fb47c0449653a73373168df3deb1735))

## 0.7.0+2

 - Update a dependency to the latest release.

## 0.7.0+1

 - Update a dependency to the latest release.

## 0.7.0

> Note: This release has breaking changes.

 - **BREAKING** **FEAT**: Support WASM ([#253](https://github.com/Bdaya-Dev/oidc/issues/253)). ([8b2931ef](https://github.com/Bdaya-Dev/oidc/commit/8b2931ef64c7b25609db563e3d14bf37f5504922))

## 0.6.1+2

 - **DOCS**: Add openid certification mark ([#240](https://github.com/Bdaya-Dev/oidc/issues/240)). ([89313199](https://github.com/Bdaya-Dev/oidc/commit/8931319937b9c263abae9ac873433dd6bd5fa637))

## 0.6.1+1

 - Update a dependency to the latest release.

## 0.6.1

 - **FEAT**: update changelogs to reflect breaking changes and new features for multiple OIDC platforms. ([4caca121](https://github.com/Bdaya-Dev/oidc/commit/4caca121f63fd21d71aaffa2730b092fc26a7da5))

## 0.6.0

> Note: This release has breaking changes.

- **BREAKING** **FEAT**: Added `launchAuthUrl` method to `OidcDesktop` mixin and added `launchUrl` parameter to `OidcPlatformSpecificOptions_Native`, to simplify modifying the url launching logic without overriding the manager.

## 0.5.0+5

 - Update a dependency to the latest release.

## 0.5.0+4

 - Update a dependency to the latest release.

## 0.5.0+3

 - Update a dependency to the latest release.

## 0.5.0+2

 - Update a dependency to the latest release.

## 0.5.0+1

 - Update a dependency to the latest release.

## 0.5.0

> Note: This release has breaking changes.

 - **FIX**: typo in oidc_desktop. ([a6f67bd8](https://github.com/Bdaya-Dev/oidc/commit/a6f67bd8dd514bfa397649624272df550737e23e))
 - **BREAKING** **FIX**: Opening in new tab not working reliably in Safari for iOS [#31](https://github.com/Bdaya-Dev/oidc/issues/31). ([2e30028b](https://github.com/Bdaya-Dev/oidc/commit/2e30028b79f7ed1e7835d4656278b022a9c0ec62))

## 0.3.0

> Note: This release has breaking changes.

 - **FIX**: typo in oidc_desktop.
 - - Update a dependency to the latest release.

## 0.2.0+8

 - **FIX**: false positive warning when launching urls removed.

## 0.2.0+7

 - Update a dependency to the latest release.

## 0.2.0+6

 - Update a dependency to the latest release.

## 0.2.0+5

 - Update a dependency to the latest release.

## 0.2.0+4

 - Update a dependency to the latest release.

## 0.2.0+3

 - Update a dependency to the latest release.

## 0.2.0+2

 - Update a dependency to the latest release.

## 0.2.0+1

 - Update a dependency to the latest release.

## 0.2.0

> Note: This release has breaking changes.

 - **BREAKING** **CHANGE**: all packages.

## 0.1.1

 - **FEAT**: support logout.

# 0.1.0+1

- feat: initial commit 🎉
