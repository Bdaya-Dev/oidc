## 3.0.0

> Note: This release has breaking changes.

 - **FIX**(oidc_default_store,oidc_core): keep the stored session when older data can't be copied ([#768](https://github.com/Bdaya-Dev/oidc/issues/768)). ([8626e563](https://github.com/Bdaya-Dev/oidc/commit/8626e56364700a0400f0e29549f2fc7ddd3c918e))
 - **FIX**(oidc_linux): keep the app running when a plugin throws in C++ ([#756](https://github.com/Bdaya-Dev/oidc/issues/756)). ([e58d4759](https://github.com/Bdaya-Dev/oidc/commit/e58d4759dce7562b9552e350a17f2c177cfa90c4))
 - **FIX**(oidc_default_store): keep the web session key index in sessionStorage. ([894bcf96](https://github.com/Bdaya-Dev/oidc/commit/894bcf96acadff1bf184324e91459698caa75269))
 - **DOCS**(oidc_core): document the public API and require API docs ([#594](https://github.com/Bdaya-Dev/oidc/issues/594)). ([4d93aac2](https://github.com/Bdaya-Dev/oidc/commit/4d93aac23543c24029c0de9946e2c522b50f90eb))
 - **DOCS**: add migration guides, package examples and the conformance comparison ([#530](https://github.com/Bdaya-Dev/oidc/issues/530)). ([573e1326](https://github.com/Bdaya-Dev/oidc/commit/573e1326e24b13d982d368249a007ff6ef5ed98d))
 - **DOCS**: fix default-store token claims, web redirect snippet and advisories. ([5e1adc2a](https://github.com/Bdaya-Dev/oidc/commit/5e1adc2ab6a6e56e1edcc7f646586843051c5b4b))
 - **DOCS**: rewrite library package READMEs and docs pages (batch F). ([9669b240](https://github.com/Bdaya-Dev/oidc/commit/9669b240a9429768e394964dd8e9b5f4845d81c9))
 - **DOCS**: lengthen short pubspec descriptions for pub.dev. ([b37ff60d](https://github.com/Bdaya-Dev/oidc/commit/b37ff60d7bfd2211d10cd2a043fcd93a0e52c242))
 - **BREAKING** **REFACTOR**(oidc_core,crypto_keys_plus,oidc_default_store): clean up the public API for 6.0 ([#708](https://github.com/Bdaya-Dev/oidc/issues/708)). ([adfcdeae](https://github.com/Bdaya-Dev/oidc/commit/adfcdeae70227e17371de6e74f233a98bd83939c))
 - **BREAKING** **FIX**(oidc_desktop,oidc_darwin,oidc_web_core,oidc_core,oidc_android,oidc_platform_interface,oidc_cli,oidc_default_store,jose_plus): log lines and error messages keep less detail ([#694](https://github.com/Bdaya-Dev/oidc/issues/694)). ([52e0346b](https://github.com/Bdaya-Dev/oidc/commit/52e0346b1828180780eec7e3fc65c8f0ad16f360))
 - **BREAKING** **FEAT**(oidc_default_store,oidc_web_core): store web tokens in a new format and let tabs take turns ([#767](https://github.com/Bdaya-Dev/oidc/issues/767)). ([c1777893](https://github.com/Bdaya-Dev/oidc/commit/c1777893540e34294ff6be1fec0bd600d02f5221))
 - **BREAKING** **FEAT**(oidc_core): let another user sign in while one is signed in ([#764](https://github.com/Bdaya-Dev/oidc/issues/764)). ([0fe3dfae](https://github.com/Bdaya-Dev/oidc/commit/0fe3dfaeeac40027d380aa4c8fb173f739c725cd))
 - **BREAKING** **FEAT**(oidc_core): start the app when a sign-in after a redirect has failed ([#757](https://github.com/Bdaya-Dev/oidc/issues/757)). ([dda3a92f](https://github.com/Bdaya-Dev/oidc/commit/dda3a92fb97d3fdbe9fd600847dc9949f5af9b8a))
 - **BREAKING** **FEAT**(oidc_default_store): keep Windows tokens in the store's own file ([#758](https://github.com/Bdaya-Dev/oidc/issues/758)). ([ee27757f](https://github.com/Bdaya-Dev/oidc/commit/ee27757f47fd884448ac4dacd26b6813551e0c7d))
 - **BREAKING** **FEAT**(oidc_default_store): keep tokens in secure storage by default, encrypted on web, and add OidcDefaultStore.insecure() ([#524](https://github.com/Bdaya-Dev/oidc/issues/524)). ([b44e61c3](https://github.com/Bdaya-Dev/oidc/commit/b44e61c341b3d8e66a0cae2884a3786647952e12))
 - **BREAKING** **FEAT**(crypto_keys_plus): make the oidc packages WASM-ready ([#516](https://github.com/Bdaya-Dev/oidc/issues/516)). ([dc0ef808](https://github.com/Bdaya-Dev/oidc/commit/dc0ef8088842b8672ea2595bd44d8c553fea8d9b))

## 2.0.0

> Upgrading? See [Upgrading to oidc 5.0](https://bdaya-dev.github.io/oidc/migration/oidc-5/).

> Note: This release has breaking changes.

 - **FIX**: await futures returned inside try blocks (unawaited_return_in_try_block). ([452d6ee1](https://github.com/Bdaya-Dev/oidc/commit/452d6ee121674dee760f2d698f2a7d5565ad6600))
 - **BREAKING** **FEAT**(oidc_default_store): bump flutter_secure_storage to ^11 ([#451](https://github.com/Bdaya-Dev/oidc/issues/451)). ([166f394e](https://github.com/Bdaya-Dev/oidc/commit/166f394ed7d937f1098a558b92f325fc52043700))

## 1.1.2

 - Update a dependency to the latest release.

## 1.1.1

 - Update a dependency to the latest release.

## 1.1.0

 - **FEAT**(oidc_default_store): support the new SharedPreferencesAsync API ([#301](https://github.com/Bdaya-Dev/oidc/issues/301)) ([#390](https://github.com/Bdaya-Dev/oidc/issues/390)). ([0045f623](https://github.com/Bdaya-Dev/oidc/commit/0045f6231cd5e5267520c69342f89e420241fffe))

## 1.0.0

> Upgrading? See [Upgrading to oidc 1.0](https://bdaya-dev.github.io/oidc/migration/oidc-1/).

 - **FIX**: resolve all four library bugs; drive honest unit coverage to ~95% ([#368](https://github.com/Bdaya-Dev/oidc/issues/368)). ([c86bee17](https://github.com/Bdaya-Dev/oidc/commit/c86bee17189a0a70fee947c685e91a55062b1d35))
 - **FIX**(oidc_core): close 7 P0 spec-audit findings ([#324](https://github.com/Bdaya-Dev/oidc/issues/324)). ([60907e96](https://github.com/Bdaya-Dev/oidc/commit/60907e96f33dce8bf961b26ed43cec20f56e595e))
 - **FEAT**(storage): harden token storage at rest (RFC 9700 §4.9.3). ([76111b4a](https://github.com/Bdaya-Dev/oidc/commit/76111b4a1022a140c0b510e088becaed54835c0f))

## 0.6.0+2

 - **DOCS**: remove logo branding from screenshots. ([2acf65d3](https://github.com/Bdaya-Dev/oidc/commit/2acf65d34fb47c0449653a73373168df3deb1735))

## 0.6.0+1

 - Update a dependency to the latest release.

## 0.6.0

> Note: This release has breaking changes.

 - **BREAKING** **FEAT**(oidc_default_store): use flutter_secure_storage. ([a9441511](https://github.com/Bdaya-Dev/oidc/commit/a9441511a9f27aa742cde2459b0654541b0aa356))
 - **BREAKING** **FEAT**: Add offline mode events and error handling. ([7479fd15](https://github.com/Bdaya-Dev/oidc/commit/7479fd15cf0029e9b865333709a98363b5119d64))

## 0.5.0

> Note: This release has breaking changes.

 - **BREAKING** **FIX**: hasInit is set to true too early in init() of OidcUserManagerBase ([#275](https://github.com/Bdaya-Dev/oidc/issues/275)). ([d704aa5f](https://github.com/Bdaya-Dev/oidc/commit/d704aa5fe7449051831fc062919712a1c5075a13))
 - **BREAKING** **FIX**: migrate to simple_secure_storage ([#270](https://github.com/Bdaya-Dev/oidc/issues/270)). ([723560a7](https://github.com/Bdaya-Dev/oidc/commit/723560a7e7d212290205724d7af6799f217ab778))
 - **BREAKING** **FEAT**: Support WASM ([#253](https://github.com/Bdaya-Dev/oidc/issues/253)). ([8b2931ef](https://github.com/Bdaya-Dev/oidc/commit/8b2931ef64c7b25609db563e3d14bf37f5504922))

## 0.4.0+3

 - **DOCS**: Add openid certification mark ([#240](https://github.com/Bdaya-Dev/oidc/issues/240)). ([89313199](https://github.com/Bdaya-Dev/oidc/commit/8931319937b9c263abae9ac873433dd6bd5fa637))

## 0.4.0+2

 - Update a dependency to the latest release.

## 0.4.0+1

 - Update a dependency to the latest release.

## 0.4.0

 - **FEAT**: Enhance OIDC store with manager ID support. ([56f42f2d](https://github.com/Bdaya-Dev/oidc/commit/56f42f2d67fd97c587611870e412de8cb357c4e4))

## 0.3.0

> Note: This release has breaking changes.

 - **FIX**: oidc_default_store init() loads the shared preferences again and does not check if already given in ctor [#226](https://github.com/Bdaya-Dev/oidc/issues/226). ([111b0a98](https://github.com/Bdaya-Dev/oidc/commit/111b0a98e2eb57b32ab3c9ace3d9b543a2683f34))
 - **BREAKING** **FEAT**: support hooks ([#228](https://github.com/Bdaya-Dev/oidc/issues/228)). ([f2d9d9c6](https://github.com/Bdaya-Dev/oidc/commit/f2d9d9c692e0cf0baac36f186be337ff62e142df))

## 0.2.0+15

 - **REFACTOR**: minor lints and refactors. ([5ab9af70](https://github.com/Bdaya-Dev/oidc/commit/5ab9af70140be2a11f54d62a9d93c9c6edc9e554))

## 0.2.0+14

 - Update a dependency to the latest release.

## 0.2.0+13

 - Update a dependency to the latest release.

## 0.2.0+12

 - Update a dependency to the latest release.

## 0.2.0+11

 - Update a dependency to the latest release.

## 0.2.0+10

 - Update a dependency to the latest release.

## 0.2.0+9

 - Update a dependency to the latest release.

## 0.2.0+8

 - Update a dependency to the latest release.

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

## 0.1.0+4

 - Update a dependency to the latest release.

## 0.1.0+3

 - Update a dependency to the latest release.

## 0.1.0+2

 - Update a dependency to the latest release.

# 0.1.0+1

- feat: initial commit 🎉
