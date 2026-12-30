## 2.0.0

> Note: This release has breaking changes.

 - **FIX**(oidc_core,oidc_web_core): wait only a limited time for the store to delete a session ([#774](https://github.com/Bdaya-Dev/oidc/issues/774)). ([4e051b3b](https://github.com/Bdaya-Dev/oidc/commit/4e051b3b74a02ef74268c0c4ae29e1347bef6f1b))
 - **FIX**(oidc_web_core,oidc): redirect.html prefers a JARM JWT's state, as lookupState does. ([e216fdfc](https://github.com/Bdaya-Dev/oidc/commit/e216fdfcf2816c6716f01e0a1111029e2f4958e2))
 - **FIX**(oidc_web_core,oidc): JARM sign-in works on web. ([dff8e321](https://github.com/Bdaya-Dev/oidc/commit/dff8e321c8e8170cfb99a009f382c388ce484931))
 - **FIX**(oidc,oidc_android,oidc_darwin,oidc_desktop,oidc_cli,oidc_web_core,oidc_web): return the raw redirect so JARM responses verify. ([b8466533](https://github.com/Bdaya-Dev/oidc/commit/b8466533fa0bf09e87857ce35745b5d41af86d8b))
 - **FIX**(oidc_default_store): keep the web session key index in sessionStorage. ([894bcf96](https://github.com/Bdaya-Dev/oidc/commit/894bcf96acadff1bf184324e91459698caa75269))
 - **FIX**(oidc_core): stop deprecating the implicit and hybrid response fields. ([740c260f](https://github.com/Bdaya-Dev/oidc/commit/740c260f53a92487339d51566cd42740e49bb76f))
 - **FIX**(oidc_web_core): isolate popup and silent-renew iframe per flow. ([694cf1f9](https://github.com/Bdaya-Dev/oidc/commit/694cf1f98032b88dc73b58d97359c6bbfab15ea5))
 - **FEAT**(oidc_web_core,oidc_web): the redirect page's script ships with the package ([#735](https://github.com/Bdaya-Dev/oidc/issues/735)). ([78d9c791](https://github.com/Bdaya-Dev/oidc/commit/78d9c7914dab00f7d75cfc16a1fbdad6578dfcd6))
 - **FEAT**(oidc_web_core): cancelInteraction() and dispose() end the manager's open web flow with null. ([3f35c04e](https://github.com/Bdaya-Dev/oidc/commit/3f35c04e8b8fd82bd3e8adf13ecf2fdbadf22b56))
 - **FEAT**(oidc_web_core): a popup flowTimeoutSeconds expiry throws OidcFlowTimeoutException. ([2d1fab59](https://github.com/Bdaya-Dev/oidc/commit/2d1fab59a1e688fca71c6783f4238d35e43d61c2))
 - **DOCS**: add migration guides, package examples and the conformance comparison ([#530](https://github.com/Bdaya-Dev/oidc/issues/530)). ([573e1326](https://github.com/Bdaya-Dev/oidc/commit/573e1326e24b13d982d368249a007ff6ef5ed98d))
 - **DOCS**: fix final-review findings (WASM claims, popup mode, fork metadata). ([824943de](https://github.com/Bdaya-Dev/oidc/commit/824943de353e22b3864367bd2133f5112c66f431))
 - **DOCS**: rewrite library package READMEs and docs pages (batch F). ([9669b240](https://github.com/Bdaya-Dev/oidc/commit/9669b240a9429768e394964dd8e9b5f4845d81c9))
 - **DOCS**: lengthen short pubspec descriptions for pub.dev. ([b37ff60d](https://github.com/Bdaya-Dev/oidc/commit/b37ff60d7bfd2211d10cd2a043fcd93a0e52c242))
 - **BREAKING** **REFACTOR**(oidc_core,crypto_keys_plus,oidc_default_store): clean up the public API for 6.0 ([#708](https://github.com/Bdaya-Dev/oidc/issues/708)). ([adfcdeae](https://github.com/Bdaya-Dev/oidc/commit/adfcdeae70227e17371de6e74f233a98bd83939c))
 - **BREAKING** **FIX**(oidc,oidc_web_core,oidc_core): redirect.html returns only to addresses of the same site ([#718](https://github.com/Bdaya-Dev/oidc/issues/718)). ([19cf8456](https://github.com/Bdaya-Dev/oidc/commit/19cf84563775532a7637610486169d5435e7c1f5))
 - **BREAKING** **FIX**(oidc_desktop,oidc_darwin,oidc_web_core,oidc_core,oidc_android,oidc_platform_interface,oidc_cli,oidc_default_store,jose_plus): log lines and error messages keep less detail ([#694](https://github.com/Bdaya-Dev/oidc/issues/694)). ([52e0346b](https://github.com/Bdaya-Dev/oidc/commit/52e0346b1828180780eec7e3fc65c8f0ad16f360))
 - **BREAKING** **FEAT**(oidc_default_store,oidc_web_core): store web tokens in a new format and let tabs take turns ([#767](https://github.com/Bdaya-Dev/oidc/issues/767)). ([c1777893](https://github.com/Bdaya-Dev/oidc/commit/c1777893540e34294ff6be1fec0bd600d02f5221))
 - **BREAKING** **FEAT**(oidc_core): let another user sign in while one is signed in ([#764](https://github.com/Bdaya-Dev/oidc/issues/764)). ([0fe3dfae](https://github.com/Bdaya-Dev/oidc/commit/0fe3dfaeeac40027d380aa4c8fb173f739c725cd))
 - **BREAKING** **FEAT**(oidc_default_store): keep tokens in secure storage by default, encrypted on web, and add OidcDefaultStore.insecure() ([#524](https://github.com/Bdaya-Dev/oidc/issues/524)). ([b44e61c3](https://github.com/Bdaya-Dev/oidc/commit/b44e61c341b3d8e66a0cae2884a3786647952e12))
 - **BREAKING** **FEAT**(oidc_core): only invalid_grant ends a running session, and one tab refreshes at a time ([#732](https://github.com/Bdaya-Dev/oidc/issues/732)). ([f134d5ff](https://github.com/Bdaya-Dev/oidc/commit/f134d5ff80dab9260bf627c745312982fde6ae3b))
 - **BREAKING** **FEAT**(oidc,oidc_android,oidc_darwin,oidc_desktop,oidc_cli,oidc_web_core,oidc_web): sign-in goes through getAuthorizationRedirect, so JARM responses are verified. ([a6d0d47b](https://github.com/Bdaya-Dev/oidc/commit/a6d0d47b51c64c33ee3e73aaa0d0dd158302ff7a))
 - **BREAKING** **FEAT**(crypto_keys_plus): make the oidc packages WASM-ready ([#516](https://github.com/Bdaya-Dev/oidc/issues/516)). ([dc0ef808](https://github.com/Bdaya-Dev/oidc/commit/dc0ef8088842b8672ea2595bd44d8c553fea8d9b))

## 1.2.2

 - **FIX**(oidc_web_core): compare the session iframe's window by JS identity. ([1dc7598f](https://github.com/Bdaya-Dev/oidc/commit/1dc7598fa5eb74d015d2a0e8dfe7f673711ba41e))

## 1.2.1

 - **FIX**(oidc_web_core): require event.source to match a monitor's own iframe ([#474](https://github.com/Bdaya-Dev/oidc/issues/474)). ([b4346936](https://github.com/Bdaya-Dev/oidc/commit/b4346936cc6df00a6902c471cb8a6eaaf722180e))
 - **FIX**(oidc_web_core): each session monitor owns its own iframe ([#474](https://github.com/Bdaya-Dev/oidc/issues/474)). ([4771e740](https://github.com/Bdaya-Dev/oidc/commit/4771e74092858963581a7d571a6d9a2075a6bb73))

## 1.2.0

 - **FIX**(oidc_web_core): say what the auth window did when a flow times out. ([63532065](https://github.com/Bdaya-Dev/oidc/commit/635320654250d2338fde2cade4ea93b88f7fbb5a))
 - **FIX**(example): web loses Hybrid/Implicit to a timeout budget, not a fragment bug. ([624a502e](https://github.com/Bdaya-Dev/oidc/commit/624a502e04ceae7ac26ec05f3d523fe1a870bd7a))
 - **FIX**(oidc_web_core): surface the flow timeout as OidcException, not TimeoutException. ([be6a5316](https://github.com/Bdaya-Dev/oidc/commit/be6a5316df6cc83ee90807c4f88f4d37d5cd144d))
 - **FEAT**(oidc_core,oidc_web_core): bound the interactive web flow with flowTimeoutSeconds. ([7282efa0](https://github.com/Bdaya-Dev/oidc/commit/7282efa09d406fa3eb012688fbbc091836d8ba2e))

## 1.1.1

 - Update a dependency to the latest release.

## 1.1.0

 - **FIX**(oidc_core): protect the PKCE code_verifier at rest ([#324](https://github.com/Bdaya-Dev/oidc/issues/324) item 20) ([#402](https://github.com/Bdaya-Dev/oidc/issues/402)). ([32f4cbb3](https://github.com/Bdaya-Dev/oidc/commit/32f4cbb341e154d12ae687c6b2a8b23565779a20))
 - **FEAT**(oidc_web_core): status-driven redirect.html + app-ack wire ([#116](https://github.com/Bdaya-Dev/oidc/issues/116), [#227](https://github.com/Bdaya-Dev/oidc/issues/227), [#256](https://github.com/Bdaya-Dev/oidc/issues/256)) ([#397](https://github.com/Bdaya-Dev/oidc/issues/397)). ([3ea11929](https://github.com/Bdaya-Dev/oidc/commit/3ea119290f1007d62b9ecb8ffcaeb3a771f7df9f))

## 1.0.0

> Upgrading? See [Upgrading to oidc 1.0](https://bdaya-dev.github.io/oidc/migration/oidc-1/).

> Note: This release has breaking changes.

 - **FIX**(oidc_web_core): stop the samePage end-session test from navigating the suite away ([#382](https://github.com/Bdaya-Dev/oidc/issues/382)). ([d1cd114e](https://github.com/Bdaya-Dev/oidc/commit/d1cd114e4ec505a5ace75fd28512ff16ff1f474e))
 - **FIX**: resolve all four library bugs; drive honest unit coverage to ~95% ([#368](https://github.com/Bdaya-Dev/oidc/issues/368)). ([c86bee17](https://github.com/Bdaya-Dev/oidc/commit/c86bee17189a0a70fee947c685e91a55062b1d35))
 - **FIX**(oidc_web_core): secureTokens silently persisted as plaintext on Firefox ([#360](https://github.com/Bdaya-Dev/oidc/issues/360)). ([656025d8](https://github.com/Bdaya-Dev/oidc/commit/656025d8175c1c4e27c827622e0433be336dd245))
 - **FIX**(oidc_core): close 7 P0 spec-audit findings ([#324](https://github.com/Bdaya-Dev/oidc/issues/324)). ([60907e96](https://github.com/Bdaya-Dev/oidc/commit/60907e96f33dce8bf961b26ed43cec20f56e595e))
 - **FIX**(oidc_web_core): avoid COOP closed-window false positives. ([5b24209b](https://github.com/Bdaya-Dev/oidc/commit/5b24209bafc99d21f3d6f85e320e0a110feebe43))
 - **FIX**(oidc_web_core): detect closed auth window ([#303](https://github.com/Bdaya-Dev/oidc/issues/303)). ([36f7a340](https://github.com/Bdaya-Dev/oidc/commit/36f7a34010fe1e8d62834592cd1084f4c4e5e0e9))
 - **FEAT**(oidc_web_core): encrypt secureTokens at rest (AES-GCM via WebCrypto) ([#324](https://github.com/Bdaya-Dev/oidc/issues/324) item 15). ([cf504300](https://github.com/Bdaya-Dev/oidc/commit/cf504300b1922a7f68a82c39ab8dfb42aafe487d))
 - **BREAKING** **REFACTOR**: remove rxdart; adopt bdaya_shared_value ^5.0.0. ([0d65d7fd](https://github.com/Bdaya-Dev/oidc/commit/0d65d7fde062e2db7ffbdd31a47735c59954045a))

## 0.5.0

- **FEAT**: encrypt the `secureTokens` namespace (access/refresh/id tokens,
  the OIDC nonce) at rest in `OidcWebStore`. AES-GCM via WebCrypto, with a
  non-extractable 256-bit key persisted (as a structured-clone `CryptoKey`
  object, never its raw bytes) in IndexedDB and a fresh random IV per write.
  Values are stored as a versioned `oidcenc.v1.<iv>.<ciphertext>` envelope.
  This is **defense-in-depth against disk/backup scraping and casual
  inspection -- it is NOT protection against XSS**: same-origin script can
  still call `crypto.subtle.decrypt` or simply read decrypted tokens back
  out through the `OidcStore` API. Harden against XSS itself (CSP, trusted
  types, dependency hygiene) and prefer a BFF for high-value applications.
  (audit #324 item 15)
  - No new required settings: `const OidcWebStore()` still works, and
    encryption is on by default (`OidcWebStoreEncryption.preferred`).
  - Values written before this feature (or written by the `preferred`
    fallback) are read through transparently and re-encrypted on next write
    -- no forced re-login. This migration is **forward-only**: downgrading
    to a version predating this feature will see encrypted values as opaque
    strings.
  - If WebCrypto/IndexedDB are unavailable (a non-secure-context origin, or
    IndexedDB disabled/ephemeral in some private-browsing modes), the
    default `preferred` mode falls back to the previous plaintext behavior
    with a one-shot warning; pass `encryption: OidcWebStoreEncryption.required`
    to throw an `OidcException` instead of ever writing plaintext.
  - No new dependencies: WebCrypto and IndexedDB are both already exposed by
    `package:web`.

## 0.4.0+3

 - **DOCS**: remove logo branding from screenshots. ([2acf65d3](https://github.com/Bdaya-Dev/oidc/commit/2acf65d34fb47c0449653a73373168df3deb1735))

## 0.4.0+2

 - Update a dependency to the latest release.

## 0.4.0+1

 - **FIX**(oidc_web_core): use isA() for JS interop checks. ([724c9a2a](https://github.com/Bdaya-Dev/oidc/commit/724c9a2a0ce9792653c58d17ec5f4122750278f3))

## 0.4.0

> Note: This release has breaking changes.

 - **BREAKING** **FEAT**: Support WASM ([#253](https://github.com/Bdaya-Dev/oidc/issues/253)). ([8b2931ef](https://github.com/Bdaya-Dev/oidc/commit/8b2931ef64c7b25609db563e3d14bf37f5504922))

## 0.3.1+3

 - **DOCS**: Add openid certification mark ([#240](https://github.com/Bdaya-Dev/oidc/issues/240)). ([89313199](https://github.com/Bdaya-Dev/oidc/commit/8931319937b9c263abae9ac873433dd6bd5fa637))

## 0.3.1+2

 - Update a dependency to the latest release.

## 0.3.1+1

 - Update a dependency to the latest release.

## 0.3.1

 - **FEAT**: Enhance OIDC store with manager ID support. ([56f42f2d](https://github.com/Bdaya-Dev/oidc/commit/56f42f2d67fd97c587611870e412de8cb357c4e4))

## 0.3.0+5

 - Update a dependency to the latest release.

## 0.3.0+4

 - **REFACTOR**: minor lints and refactors. ([5ab9af70](https://github.com/Bdaya-Dev/oidc/commit/5ab9af70140be2a11f54d62a9d93c9c6edc9e554))

## 0.3.0+3

 - Update a dependency to the latest release.

## 0.3.0+2

 - Update a dependency to the latest release.

## 0.3.0+1

 - Update a dependency to the latest release.

## 0.3.0

> Note: This release has breaking changes.

 - **REVERT**: local version. ([e948477a](https://github.com/Bdaya-Dev/oidc/commit/e948477a7134b36f2cd7f80186632c0a57516afd))
 - **FIX**: [#68](https://github.com/Bdaya-Dev/oidc/issues/68). ([1b30c879](https://github.com/Bdaya-Dev/oidc/commit/1b30c879560bac4bdd02ee8d7771d1ce1764a074))
 - **FIX**: update oidc_web_core version. ([2717b23c](https://github.com/Bdaya-Dev/oidc/commit/2717b23c6808502f8121d0ee195edaeec26a5ab5))
 - **DOCS**: update oidc_web_core readme. ([7a2a3f12](https://github.com/Bdaya-Dev/oidc/commit/7a2a3f123102316c81bfe702351bea01ec925e61))
 - **BREAKING** **FIX**: Opening in new tab not working reliably in Safari for iOS [#31](https://github.com/Bdaya-Dev/oidc/issues/31). ([2e30028b](https://github.com/Bdaya-Dev/oidc/commit/2e30028b79f7ed1e7835d4656278b022a9c0ec62))

## 0.2.0

> Note: This release has breaking changes.

 - **FIX**: [#68](https://github.com/Bdaya-Dev/oidc/issues/68). ([1b30c879](https://github.com/Bdaya-Dev/oidc/commit/1b30c879560bac4bdd02ee8d7771d1ce1764a074))
 - **FIX**: update oidc_web_core version. ([2717b23c](https://github.com/Bdaya-Dev/oidc/commit/2717b23c6808502f8121d0ee195edaeec26a5ab5))
 - **DOCS**: update oidc_web_core readme. ([7a2a3f12](https://github.com/Bdaya-Dev/oidc/commit/7a2a3f123102316c81bfe702351bea01ec925e61))
 - **BREAKING** **FIX**: Opening in new tab not working reliably in Safari for iOS [#31](https://github.com/Bdaya-Dev/oidc/issues/31). ([2e30028b](https://github.com/Bdaya-Dev/oidc/commit/2e30028b79f7ed1e7835d4656278b022a9c0ec62))

## 0.1.0+1

- feat: initial release
