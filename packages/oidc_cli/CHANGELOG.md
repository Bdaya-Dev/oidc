## 2.0.0

> Note: This release has breaking changes.

 - **FIX**(oidc_cli): output for scripts, one-line errors with exit codes, current dependencies ([#707](https://github.com/Bdaya-Dev/oidc/issues/707)). ([35cd6261](https://github.com/Bdaya-Dev/oidc/commit/35cd6261dc5c9fbd275d03dfcb61b882e2203715))
 - **FIX**(oidc_cli): hide un-upgraded named entries from the default listing. ([90378d45](https://github.com/Bdaya-Dev/oidc/commit/90378d45cd2372f255511d7f7790fb317a156aee))
 - **FIX**(oidc_cli): upgrade a named manager's old entries only by its own id. ([d591e335](https://github.com/Bdaya-Dev/oidc/commit/d591e3356079bbe9f6951c5008ee867574eebc77))
 - **FIX**(oidc_cli): the default manager no longer sees other managers' stored keys. ([d51b45f9](https://github.com/Bdaya-Dev/oidc/commit/d51b45f9f03d27718045bd25ba20f6b6e599332b))
 - **FIX**(oidc_loopback_listener): serve localhost redirects on both 127.0.0.1 and ::1 ([#534](https://github.com/Bdaya-Dev/oidc/issues/534)). ([5d06f9f7](https://github.com/Bdaya-Dev/oidc/commit/5d06f9f7ca4228fdc61558a4169128b6581a8ba8))
 - **FIX**(oidc,oidc_android,oidc_darwin,oidc_desktop,oidc_cli,oidc_web_core,oidc_web): return the raw redirect so JARM responses verify. ([b8466533](https://github.com/Bdaya-Dev/oidc/commit/b8466533fa0bf09e87857ce35745b5d41af86d8b))
 - **FEAT**(oidc_desktop,oidc_darwin,oidc_cli): flow timeout throws OidcFlowTimeoutException; loopback flows are owner-aware and cancellable. ([471ac283](https://github.com/Bdaya-Dev/oidc/commit/471ac28320e1ef5d2d2107aa450cc7336e835068))
 - **DOCS**: add migration guides, package examples and the conformance comparison ([#530](https://github.com/Bdaya-Dev/oidc/issues/530)). ([573e1326](https://github.com/Bdaya-Dev/oidc/commit/573e1326e24b13d982d368249a007ff6ef5ed98d))
 - **DOCS**: rewrite library package READMEs and docs pages (batch F). ([9669b240](https://github.com/Bdaya-Dev/oidc/commit/9669b240a9429768e394964dd8e9b5f4845d81c9))
 - **BREAKING** **REFACTOR**(oidc_core,crypto_keys_plus,oidc_default_store): clean up the public API for 6.0 ([#708](https://github.com/Bdaya-Dev/oidc/issues/708)). ([adfcdeae](https://github.com/Bdaya-Dev/oidc/commit/adfcdeae70227e17371de6e74f233a98bd83939c))
 - **BREAKING** **FIX**(oidc_desktop,oidc_darwin,oidc_web_core,oidc_core,oidc_android,oidc_platform_interface,oidc_cli,oidc_default_store,jose_plus): log lines and error messages keep less detail ([#694](https://github.com/Bdaya-Dev/oidc/issues/694)). ([52e0346b](https://github.com/Bdaya-Dev/oidc/commit/52e0346b1828180780eec7e3fc65c8f0ad16f360))
 - **BREAKING** **FEAT**(jose_plus,oidc_cli): depend on fewer outside packages ([#761](https://github.com/Bdaya-Dev/oidc/issues/761)). ([63a146e9](https://github.com/Bdaya-Dev/oidc/commit/63a146e9c328e98c02551e9a836548f6d06b7e9f))
 - **BREAKING** **FEAT**(oidc_default_store): keep tokens in secure storage by default, encrypted on web, and add OidcDefaultStore.insecure() ([#524](https://github.com/Bdaya-Dev/oidc/issues/524)). ([b44e61c3](https://github.com/Bdaya-Dev/oidc/commit/b44e61c341b3d8e66a0cae2884a3786647952e12))
 - **BREAKING** **FEAT**(oidc,oidc_android,oidc_darwin,oidc_desktop,oidc_cli,oidc_web_core,oidc_web): sign-in goes through getAuthorizationRedirect, so JARM responses are verified. ([a6d0d47b](https://github.com/Bdaya-Dev/oidc/commit/a6d0d47b51c64c33ee3e73aaa0d0dd158302ff7a))

## 1.0.4

 - Update a dependency to the latest release.

## 1.0.3

 - Update a dependency to the latest release.

## 1.0.2

 - Update a dependency to the latest release.

## 1.0.1

 - **FIX**(oidc_cli): bound the interactive loopback wait with flowTimeoutSeconds ([#369](https://github.com/Bdaya-Dev/oidc/issues/369)) ([#388](https://github.com/Bdaya-Dev/oidc/issues/388)). ([5e9cf93a](https://github.com/Bdaya-Dev/oidc/commit/5e9cf93a5062cd875096ff232eb64c4d3a42ac05))

## 1.0.0

> Note: This release has breaking changes.

 - **FIX**: resolve all four library bugs; drive honest unit coverage to ~95% ([#368](https://github.com/Bdaya-Dev/oidc/issues/368)). ([c86bee17](https://github.com/Bdaya-Dev/oidc/commit/c86bee17189a0a70fee947c685e91a55062b1d35))
 - **FEAT**(storage): harden token storage at rest (RFC 9700 §4.9.3). ([76111b4a](https://github.com/Bdaya-Dev/oidc/commit/76111b4a1022a140c0b510e088becaed54835c0f))
 - **BREAKING** **CHORE**: v1 dependency upgrade + drop the pigeon global-tool wrapper. ([45b62a3e](https://github.com/Bdaya-Dev/oidc/commit/45b62a3ef3f5b42cfb590111c9e37e144bbc11b0))

## 0.0.2+2

 - **DOCS**: remove logo branding from screenshots. ([2acf65d3](https://github.com/Bdaya-Dev/oidc/commit/2acf65d34fb47c0449653a73373168df3deb1735))

## 0.0.2+1

 - Update a dependency to the latest release.

## 0.0.2

 - **FIX**(oidc_cli): relax build_runner to avoid Flutter SDK pin conflicts. ([b8697530](https://github.com/Bdaya-Dev/oidc/commit/b86975307bde79bd00ba4b0ddacc558a875ed2f8))
 - **FEAT**(oidc_cli): add provider-agnostic CLI package. ([2598ba4f](https://github.com/Bdaya-Dev/oidc/commit/2598ba4ffa0882fed971b7ecd44c1516bf7bef55))

## 0.0.1

- Initial release.
