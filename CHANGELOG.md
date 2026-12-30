# Change Log

All notable changes to this project will be documented in this file.
See [Conventional Commits](https://conventionalcommits.org) for commit guidelines.

## 2026-12-30

### Changes

---

Packages with breaking changes:

 - [`crypto_keys_plus` - `v2.0.0`](#crypto_keys_plus---v200)
 - [`jose_plus` - `v2.0.0`](#jose_plus---v200)
 - [`oidc` - `v6.0.0`](#oidc---v600)
 - [`oidc_android` - `v4.0.0`](#oidc_android---v400)
 - [`oidc_cli` - `v2.0.0`](#oidc_cli---v200)
 - [`oidc_core` - `v5.0.0`](#oidc_core---v500)
 - [`oidc_darwin` - `v2.0.0`](#oidc_darwin---v200)
 - [`oidc_default_store` - `v3.0.0`](#oidc_default_store---v300)
 - [`oidc_desktop` - `v2.0.0`](#oidc_desktop---v200)
 - [`oidc_linux` - `v2.0.0`](#oidc_linux---v200)
 - [`oidc_loopback_listener` - `v2.0.0`](#oidc_loopback_listener---v200)
 - [`oidc_platform_interface` - `v2.0.0`](#oidc_platform_interface---v200)
 - [`oidc_web` - `v2.0.0`](#oidc_web---v200)
 - [`oidc_web_core` - `v2.0.0`](#oidc_web_core---v200)
 - [`oidc_windows` - `v2.0.0`](#oidc_windows---v200)
 - [`pointycastle_plus` - `v5.0.0`](#pointycastle_plus---v500)

Packages with other changes:

 - [`x509_plus` - `v1.0.1`](#x509_plus---v101)

---

#### `crypto_keys_plus` - `v2.0.0`

 - **DOCS**: add the changelogs of the 1.0.1, 4.0.1 and 1.1.2 releases ([#695](https://github.com/Bdaya-Dev/oidc/issues/695)). ([e06fe7d8](https://github.com/Bdaya-Dev/oidc/commit/e06fe7d8aff6da40320241d4b0aef3e3322d0518))
 - **DOCS**: fix final-review findings (WASM claims, popup mode, fork metadata). ([824943de](https://github.com/Bdaya-Dev/oidc/commit/824943de353e22b3864367bd2133f5112c66f431))
 - **DOCS**(jose_plus,crypto_keys_plus,x509_plus): rewrite READMEs as maintained forks. ([6de8ca1e](https://github.com/Bdaya-Dev/oidc/commit/6de8ca1ed35e8d3060f0718884b9467acf98a351))
 - **BREAKING** **REFACTOR**(oidc_core,crypto_keys_plus,oidc_default_store): clean up the public API for 6.0 ([#708](https://github.com/Bdaya-Dev/oidc/issues/708)). ([adfcdeae](https://github.com/Bdaya-Dev/oidc/commit/adfcdeae70227e17371de6e74f233a98bd83939c))
 - **BREAKING** **FEAT**(crypto_keys_plus): make the oidc packages WASM-ready ([#516](https://github.com/Bdaya-Dev/oidc/issues/516)). ([dc0ef808](https://github.com/Bdaya-Dev/oidc/commit/dc0ef8088842b8672ea2595bd44d8c553fea8d9b))

#### `jose_plus` - `v2.0.0`

 - **FIX**(jose_plus,oidc_core): a JWKS fetch that returns an HTTP error no longer replaces the cached keys. ([fac7aefc](https://github.com/Bdaya-Dev/oidc/commit/fac7aefcfe9ed347203820ca488b1bd28273fabe))
 - **DOCS**: fix final-review findings (WASM claims, popup mode, fork metadata). ([824943de](https://github.com/Bdaya-Dev/oidc/commit/824943de353e22b3864367bd2133f5112c66f431))
 - **DOCS**(jose_plus): add a sign, verify and decode example for pub.dev. ([67766262](https://github.com/Bdaya-Dev/oidc/commit/67766262f6e33e279f1de90c9837b14ebd99b824))
 - **DOCS**(jose_plus,crypto_keys_plus,x509_plus): rewrite READMEs as maintained forks. ([6de8ca1e](https://github.com/Bdaya-Dev/oidc/commit/6de8ca1ed35e8d3060f0718884b9467acf98a351))
 - **BREAKING** **FIX**(oidc_core,jose_plus): error messages name a claim without its value ([#712](https://github.com/Bdaya-Dev/oidc/issues/712)). ([cea9a9dd](https://github.com/Bdaya-Dev/oidc/commit/cea9a9ddf938193264920d9dc7a8f13f083b32c1))
 - **BREAKING** **FIX**(oidc_desktop,oidc_darwin,oidc_web_core,oidc_core,oidc_android,oidc_platform_interface,oidc_cli,oidc_default_store,jose_plus): log lines and error messages keep less detail ([#694](https://github.com/Bdaya-Dev/oidc/issues/694)). ([52e0346b](https://github.com/Bdaya-Dev/oidc/commit/52e0346b1828180780eec7e3fc65c8f0ad16f360))
 - **BREAKING** **FEAT**(jose_plus,oidc_cli): depend on fewer outside packages ([#761](https://github.com/Bdaya-Dev/oidc/issues/761)). ([63a146e9](https://github.com/Bdaya-Dev/oidc/commit/63a146e9c328e98c02551e9a836548f6d06b7e9f))
 - **BREAKING** **FEAT**(jose_plus,oidc_core): require https for jwks_uri and limit how long and how large a key set fetch can be ([#635](https://github.com/Bdaya-Dev/oidc/issues/635)). ([5bf56973](https://github.com/Bdaya-Dev/oidc/commit/5bf569738ae965d09a243171a745e5185650842e))

#### `oidc` - `v6.0.0`

 - **FIX**(oidc_loopback_listener): a redirect with a wrong or missing state goes to the sole waiting flow. ([7e3eef32](https://github.com/Bdaya-Dev/oidc/commit/7e3eef32277634d10ce1dccb09a30063ad3464f5))
 - **FIX**(oidc_core,oidc_web_core): wait only a limited time for the store to delete a session ([#774](https://github.com/Bdaya-Dev/oidc/issues/774)). ([4e051b3b](https://github.com/Bdaya-Dev/oidc/commit/4e051b3b74a02ef74268c0c4ae29e1347bef6f1b))
 - **FIX**(oidc_android): end the call when a Custom Tab that opened right after a cancel is closed ([#754](https://github.com/Bdaya-Dev/oidc/issues/754)). ([c013b3c2](https://github.com/Bdaya-Dev/oidc/commit/c013b3c28fea3e059922cb3b4ce75c2cd693e6f2))
 - **FIX**(oidc_linux): keep the app running when a plugin throws in C++ ([#756](https://github.com/Bdaya-Dev/oidc/issues/756)). ([e58d4759](https://github.com/Bdaya-Dev/oidc/commit/e58d4759dce7562b9552e350a17f2c177cfa90c4))
 - **FIX**(oidc_core): stop deprecating the implicit and hybrid response fields. ([740c260f](https://github.com/Bdaya-Dev/oidc/commit/740c260f53a92487339d51566cd42740e49bb76f))
 - **FIX**(oidc_web_core,oidc): JARM sign-in works on web. ([dff8e321](https://github.com/Bdaya-Dev/oidc/commit/dff8e321c8e8170cfb99a009f382c388ce484931))
 - **FIX**(oidc_darwin): iOS: resolve a flow only after its sheet is dismissed, and start the next only once it is gone ([#503](https://github.com/Bdaya-Dev/oidc/issues/503)) ([#504](https://github.com/Bdaya-Dev/oidc/issues/504)). ([52033987](https://github.com/Bdaya-Dev/oidc/commit/52033987c6499e198cbf5cf156f0e04dfb6bd3d0))
 - **FIX**(oidc_android): end the call when a partial Custom Tab is closed ([#749](https://github.com/Bdaya-Dev/oidc/issues/749)). ([fd63f08b](https://github.com/Bdaya-Dev/oidc/commit/fd63f08bd38e48076430ee44bb7be19a930aa3f7))
 - **FIX**(oidc_core): send a refresh request with every retry in offline mode ([#746](https://github.com/Bdaya-Dev/oidc/issues/746)). ([418a3aa5](https://github.com/Bdaya-Dev/oidc/commit/418a3aa5564512ceed0988b1357bd04809421f76))
 - **FIX**(oidc_example): lifecycle dead-flow scenarios init the manager before stopping its instance; desktop shared-port test registers no skipped tests. ([332efa25](https://github.com/Bdaya-Dev/oidc/commit/332efa25f62290ddf85b95d769bc705dfe1e73cd))
 - **FIX**(oidc_example): the lifecycle next-manager logs out so its logout module finishes; web skips the stopped-instance timeout scenario. ([7a9afcb1](https://github.com/Bdaya-Dev/oidc/commit/7a9afcb1314d343e9cb7b4bf1b0dbd1e333fa543))
 - **FIX**(oidc_darwin): on iOS, wait for the sheet before cancelling a flow that has not shown it yet ([#648](https://github.com/Bdaya-Dev/oidc/issues/648)). ([6c6b98f9](https://github.com/Bdaya-Dev/oidc/commit/6c6b98f95c203db5bff999b3d618434dd1939e9c))
 - **FIX**(oidc_web_core,oidc): redirect.html prefers a JARM JWT's state, as lookupState does. ([e216fdfc](https://github.com/Bdaya-Dev/oidc/commit/e216fdfcf2816c6716f01e0a1111029e2f4958e2))
 - **FIX**(oidc,oidc_android,oidc_darwin,oidc_desktop,oidc_cli,oidc_web_core,oidc_web): return the raw redirect so JARM responses verify. ([b8466533](https://github.com/Bdaya-Dev/oidc/commit/b8466533fa0bf09e87857ce35745b5d41af86d8b))
 - **FIX**(oidc): let the poll helper own retries for conformance poll reads. ([cc161138](https://github.com/Bdaya-Dev/oidc/commit/cc16113866b40c8096e046141e6cc91fe8e5155e))
 - **FIX**(oidc): never retry POST or PUT conformance requests on connection errors. ([dff57454](https://github.com/Bdaya-Dev/oidc/commit/dff5745458236b8be0af2a2e95361dcf73ac29f8))
 - **FIX**(oidc_example): keep lifting old pod targets for Flutter 3.41. ([21bbb0ce](https://github.com/Bdaya-Dev/oidc/commit/21bbb0ce8346402fe0870cb7355e0bad6803686a))
 - **FIX**(oidc_example): leave pod targets and MinimumOSVersion to Flutter. ([7545c67a](https://github.com/Bdaya-Dev/oidc/commit/7545c67afe386738fda054e30968ba4f72cf659b))
 - **FIX**(oidc_example): raise the example to macOS 12.0 and iOS 15.0. ([a3f6ba36](https://github.com/Bdaya-Dev/oidc/commit/a3f6ba36a80e72891202fb8f7a7e5f59b93abd53))
 - **FEAT**(oidc_example): multiple managers page. ([32a6a086](https://github.com/Bdaya-Dev/oidc/commit/32a6a0864218ea401384dbfbd9cc553cb13c0184))
 - **FEAT**(oidc_android): cancel() dismisses the Custom Tab or Auth Tab so a queued flow starts. ([8981a539](https://github.com/Bdaya-Dev/oidc/commit/8981a539ae7706426baeccfbce6418f87c106560))
 - **FEAT**(oidc): per-manager native browser events and interactive flow cancel. ([e5199e35](https://github.com/Bdaya-Dev/oidc/commit/e5199e35ff91b7b8041511cdf2435fcf1eb26150))
 - **FEAT**(oidc_android,oidc_core): a sign-in that Android interrupts is finished on the next start ([#726](https://github.com/Bdaya-Dev/oidc/issues/726)). ([3fe9f032](https://github.com/Bdaya-Dev/oidc/commit/3fe9f0325c1b019c7f00b7ba1a9842dd13938787))
 - **FEAT**(oidc_web_core,oidc_web): the redirect page's script ships with the package ([#735](https://github.com/Bdaya-Dev/oidc/issues/735)). ([78d9c791](https://github.com/Bdaya-Dev/oidc/commit/78d9c7914dab00f7d75cfc16a1fbdad6578dfcd6))
 - **FEAT**(oidc_web_core): cancelInteraction() and dispose() end the manager's open web flow with null. ([3f35c04e](https://github.com/Bdaya-Dev/oidc/commit/3f35c04e8b8fd82bd3e8adf13ecf2fdbadf22b56))
 - **FEAT**(oidc_loopback_listener): a same-owner flow replaces the owner's earlier flow on port 0 too. ([d622b0a1](https://github.com/Bdaya-Dev/oidc/commit/d622b0a18e62b5689d56c73db79ba4c06f231eb0))
 - **DOCS**: stop claiming tokens are encrypted without secure storage. ([a5f62910](https://github.com/Bdaya-Dev/oidc/commit/a5f629108fccc4c1cad5b41acbe506143f100074))
 - **DOCS**(oidc,oidc_core): document the user manager and add examples to the main entry points ([#598](https://github.com/Bdaya-Dev/oidc/issues/598)). ([9c087ef2](https://github.com/Bdaya-Dev/oidc/commit/9c087ef2a7e8ec32be5a7a25baa4f2b06b60f999))
 - **DOCS**(oidc): add example/example.md, a copy-paste quick start for the Example tab. ([6e1c05db](https://github.com/Bdaya-Dev/oidc/commit/6e1c05db003b2fa25aa45953a0b965da891e2471))
 - **DOCS**: fix default-store token claims, web redirect snippet and advisories. ([5e1adc2a](https://github.com/Bdaya-Dev/oidc/commit/5e1adc2ab6a6e56e1edcc7f646586843051c5b4b))
 - **DOCS**: fix final-review findings (WASM claims, popup mode, fork metadata). ([824943de](https://github.com/Bdaya-Dev/oidc/commit/824943de353e22b3864367bd2133f5112c66f431))
 - **DOCS**: native flow queue, flow timeouts and native signInSilent. ([0e81dba7](https://github.com/Bdaya-Dev/oidc/commit/0e81dba758435965fe5e43aa4beb1e8b5a18b0f2))
 - **DOCS**(oidc): add screenshots, "Not supported" and "Help and contributing" ([#753](https://github.com/Bdaya-Dev/oidc/issues/753)). ([cd4d8a57](https://github.com/Bdaya-Dev/oidc/commit/cd4d8a57cd83e68469668be17eaf9b5429855fd5))
 - **DOCS**: add migration guides, package examples and the conformance comparison ([#530](https://github.com/Bdaya-Dev/oidc/issues/530)). ([573e1326](https://github.com/Bdaya-Dev/oidc/commit/573e1326e24b13d982d368249a007ff6ef5ed98d))
 - **DOCS**(oidc): rewrite README for pub.dev readers. ([e2cb6db3](https://github.com/Bdaya-Dev/oidc/commit/e2cb6db35e47169da54f1c5252ce7ff0f78488b6))
 - **DOCS**: load the OpenID certification badge over https. ([0fbb2364](https://github.com/Bdaya-Dev/oidc/commit/0fbb2364f30cafb05f5382e808b029c8157f5508))
 - **DOCS**(oidc_core): document the public API and require API docs ([#594](https://github.com/Bdaya-Dev/oidc/issues/594)). ([4d93aac2](https://github.com/Bdaya-Dev/oidc/commit/4d93aac23543c24029c0de9946e2c522b50f90eb))
 - **BREAKING** **FIX**(oidc_desktop,oidc_darwin,oidc_web_core,oidc_core,oidc_android,oidc_platform_interface,oidc_cli,oidc_default_store,jose_plus): log lines and error messages keep less detail ([#694](https://github.com/Bdaya-Dev/oidc/issues/694)). ([52e0346b](https://github.com/Bdaya-Dev/oidc/commit/52e0346b1828180780eec7e3fc65c8f0ad16f360))
 - **BREAKING** **FIX**(oidc,oidc_web_core,oidc_core): redirect.html returns only to addresses of the same site ([#718](https://github.com/Bdaya-Dev/oidc/issues/718)). ([19cf8456](https://github.com/Bdaya-Dev/oidc/commit/19cf84563775532a7637610486169d5435e7c1f5))
 - **BREAKING** **FEAT**(crypto_keys_plus): make the oidc packages WASM-ready ([#516](https://github.com/Bdaya-Dev/oidc/issues/516)). ([dc0ef808](https://github.com/Bdaya-Dev/oidc/commit/dc0ef8088842b8672ea2595bd44d8c553fea8d9b))
 - **BREAKING** **FEAT**(oidc_core): start the app when a sign-in after a redirect has failed ([#757](https://github.com/Bdaya-Dev/oidc/issues/757)). ([dda3a92f](https://github.com/Bdaya-Dev/oidc/commit/dda3a92fb97d3fdbe9fd600847dc9949f5af9b8a))
 - **BREAKING** **FEAT**(oidc_core): only invalid_grant ends a running session, and one tab refreshes at a time ([#732](https://github.com/Bdaya-Dev/oidc/issues/732)). ([f134d5ff](https://github.com/Bdaya-Dev/oidc/commit/f134d5ff80dab9260bf627c745312982fde6ae3b))
 - **BREAKING** **FEAT**(jose_plus,oidc_core): require https for jwks_uri and limit how long and how large a key set fetch can be ([#635](https://github.com/Bdaya-Dev/oidc/issues/635)). ([5bf56973](https://github.com/Bdaya-Dev/oidc/commit/5bf569738ae965d09a243171a745e5185650842e))
 - **BREAKING** **FEAT**(oidc_default_store): keep tokens in secure storage by default, encrypted on web, and add OidcDefaultStore.insecure() ([#524](https://github.com/Bdaya-Dev/oidc/issues/524)). ([b44e61c3](https://github.com/Bdaya-Dev/oidc/commit/b44e61c341b3d8e66a0cae2884a3786647952e12))
 - **BREAKING** **FEAT**(jose_plus,oidc_cli): depend on fewer outside packages ([#761](https://github.com/Bdaya-Dev/oidc/issues/761)). ([63a146e9](https://github.com/Bdaya-Dev/oidc/commit/63a146e9c328e98c02551e9a836548f6d06b7e9f))
 - **BREAKING** **FEAT**(oidc_core): let another user sign in while one is signed in ([#764](https://github.com/Bdaya-Dev/oidc/issues/764)). ([0fe3dfae](https://github.com/Bdaya-Dev/oidc/commit/0fe3dfaeeac40027d380aa4c8fb173f739c725cd))
 - **BREAKING** **FEAT**(oidc_desktop,oidc_windows,oidc_linux,oidc_darwin): bring the app to the front without window_to_front ([#765](https://github.com/Bdaya-Dev/oidc/issues/765)). ([b412affc](https://github.com/Bdaya-Dev/oidc/commit/b412affc754735f12ac089238810d8bfca3483ef))
 - **BREAKING** **FEAT**(oidc_default_store,oidc_web_core): store web tokens in a new format and let tabs take turns ([#767](https://github.com/Bdaya-Dev/oidc/issues/767)). ([c1777893](https://github.com/Bdaya-Dev/oidc/commit/c1777893540e34294ff6be1fec0bd600d02f5221))
 - **BREAKING** **FEAT**(oidc,oidc_android,oidc_darwin,oidc_desktop,oidc_cli,oidc_web_core,oidc_web): sign-in goes through getAuthorizationRedirect, so JARM responses are verified. ([a6d0d47b](https://github.com/Bdaya-Dev/oidc/commit/a6d0d47b51c64c33ee3e73aaa0d0dd158302ff7a))

#### `oidc_android` - `v4.0.0`

 - **FIX**(oidc_android): end the call when a Custom Tab that opened right after a cancel is closed ([#754](https://github.com/Bdaya-Dev/oidc/issues/754)). ([c013b3c2](https://github.com/Bdaya-Dev/oidc/commit/c013b3c28fea3e059922cb3b4ce75c2cd693e6f2))
 - **FIX**(oidc_android): end the call when a partial Custom Tab is closed ([#749](https://github.com/Bdaya-Dev/oidc/issues/749)). ([fd63f08b](https://github.com/Bdaya-Dev/oidc/commit/fd63f08bd38e48076430ee44bb7be19a930aa3f7))
 - **FIX**(oidc_android): Auth Tab results always reach the sign-in that opened them ([#615](https://github.com/Bdaya-Dev/oidc/issues/615)). ([14eae143](https://github.com/Bdaya-Dev/oidc/commit/14eae14310b0189df9b80b3cf7c370524c924de5))
 - **FIX**(oidc_android): end a pending sign-in when the engine detaches, tie Custom Tab reports to their flow. ([b5595720](https://github.com/Bdaya-Dev/oidc/commit/b55957203d85b64648ac49de35351eeb2b3fcbca))
 - **FIX**(oidc,oidc_android,oidc_darwin,oidc_desktop,oidc_cli,oidc_web_core,oidc_web): return the raw redirect so JARM responses verify. ([b8466533](https://github.com/Bdaya-Dev/oidc/commit/b8466533fa0bf09e87857ce35745b5d41af86d8b))
 - **FIX**(oidc_android): tie the minimize grace check and bind hook to their own launch. ([3b04cfc9](https://github.com/Bdaya-Dev/oidc/commit/3b04cfc98bc694ec23545e30b45dc2877408e065))
 - **FIX**(oidc_android): keep the minimize handling on the main thread and fail launches cleanly. ([ed9afb5b](https://github.com/Bdaya-Dev/oidc/commit/ed9afb5b0a6f58dda1eff72fbd4125296de6e9f2))
 - **FIX**(oidc_android): wait for the minimize report after the host resumes. ([379405ce](https://github.com/Bdaya-Dev/oidc/commit/379405ce2d9ee148b9b9f482a5176fa047141478))
 - **FIX**(oidc_android): a minimized Custom Tab keeps the flow alive. ([39af39a3](https://github.com/Bdaya-Dev/oidc/commit/39af39a3ccdd9f329d61e857f6face554c274c57))
 - **FIX**(oidc_android): a failed Auth Tab launch ends the flow with START_FAILED; the relaunch is recognised by onNewIntent, not a clock. ([a3ee0e09](https://github.com/Bdaya-Dev/oidc/commit/a3ee0e09bde5d4dadbb7b577e4e224847ab9c770))
 - **FIX**(oidc_android): ignore a dismissed Auth Tab's late result; keep hostLeft until the relaunch lands. ([37030911](https://github.com/Bdaya-Dev/oidc/commit/370309119d96492407560adecc2052f20ffe1e1c))
 - **FIX**(oidc_android): end a flow whose host resumes without a redirect or result ([#506](https://github.com/Bdaya-Dev/oidc/issues/506)) ([#508](https://github.com/Bdaya-Dev/oidc/issues/508)). ([72ee1f62](https://github.com/Bdaya-Dev/oidc/commit/72ee1f62310381a0477ce9d9785c0e93c1918c0b))
 - **FIX**(oidc_android): share one native-events stream across managers. ([ce9adae5](https://github.com/Bdaya-Dev/oidc/commit/ce9adae510dd91bd5258d0bc956655e2c7c52c55))
 - **FEAT**(oidc_android,oidc_core): a sign-in that Android interrupts is finished on the next start ([#726](https://github.com/Bdaya-Dev/oidc/issues/726)). ([3fe9f032](https://github.com/Bdaya-Dev/oidc/commit/3fe9f0325c1b019c7f00b7ba1a9842dd13938787))
 - **FEAT**(oidc_platform_interface,oidc_android): ignored Auth Tab options reach apps as warnings with a details map ([#612](https://github.com/Bdaya-Dev/oidc/issues/612)). ([9ca4a93c](https://github.com/Bdaya-Dev/oidc/commit/9ca4a93cb992a1e6ece80f18cb97790ef80bfa18))
 - **FEAT**(oidc_android): cancel() dismisses the Custom Tab or Auth Tab so a queued flow starts. ([8981a539](https://github.com/Bdaya-Dev/oidc/commit/8981a539ae7706426baeccfbce6418f87c106560))
 - **DOCS**: add migration guides, package examples and the conformance comparison ([#530](https://github.com/Bdaya-Dev/oidc/issues/530)). ([573e1326](https://github.com/Bdaya-Dev/oidc/commit/573e1326e24b13d982d368249a007ff6ef5ed98d))
 - **DOCS**(oidc_android,oidc_darwin,oidc_desktop): Behaviour change: OidcUserManager calls getAuthorizationRedirect, so a subclass's getAuthorizationResponse override no longer runs; override getAuthorizationRedirect instead. ([2072e406](https://github.com/Bdaya-Dev/oidc/commit/2072e4062a1151874abfe9d24b024c1d130313c2))
 - **DOCS**: fix front-channel logout, web core id, loopback page and Android description. ([51143037](https://github.com/Bdaya-Dev/oidc/commit/511430373c46585c5d965f250f428b1fb3857f40))
 - **DOCS**: rewrite federated implementation READMEs for pub.dev readers. ([3c475164](https://github.com/Bdaya-Dev/oidc/commit/3c4751642424fe6fe9888599e75526efe1b3ce36))
 - **DOCS**: lengthen short pubspec descriptions for pub.dev. ([b37ff60d](https://github.com/Bdaya-Dev/oidc/commit/b37ff60d7bfd2211d10cd2a043fcd93a0e52c242))
 - **BREAKING** **FIX**(oidc_desktop,oidc_darwin,oidc_web_core,oidc_core,oidc_android,oidc_platform_interface,oidc_cli,oidc_default_store,jose_plus): log lines and error messages keep less detail ([#694](https://github.com/Bdaya-Dev/oidc/issues/694)). ([52e0346b](https://github.com/Bdaya-Dev/oidc/commit/52e0346b1828180780eec7e3fc65c8f0ad16f360))
 - **BREAKING** **FEAT**(oidc_desktop,oidc_windows,oidc_linux,oidc_darwin): bring the app to the front without window_to_front ([#765](https://github.com/Bdaya-Dev/oidc/issues/765)). ([b412affc](https://github.com/Bdaya-Dev/oidc/commit/b412affc754735f12ac089238810d8bfca3483ef))
 - **BREAKING** **FEAT**(jose_plus,oidc_cli): depend on fewer outside packages ([#761](https://github.com/Bdaya-Dev/oidc/issues/761)). ([63a146e9](https://github.com/Bdaya-Dev/oidc/commit/63a146e9c328e98c02551e9a836548f6d06b7e9f))
 - **BREAKING** **FEAT**(oidc_core): start the app when a sign-in after a redirect has failed ([#757](https://github.com/Bdaya-Dev/oidc/issues/757)). ([dda3a92f](https://github.com/Bdaya-Dev/oidc/commit/dda3a92fb97d3fdbe9fd600847dc9949f5af9b8a))
 - **BREAKING** **FEAT**(oidc,oidc_android,oidc_darwin,oidc_desktop,oidc_cli,oidc_web_core,oidc_web): sign-in goes through getAuthorizationRedirect, so JARM responses are verified. ([a6d0d47b](https://github.com/Bdaya-Dev/oidc/commit/a6d0d47b51c64c33ee3e73aaa0d0dd158302ff7a))
 - **BREAKING** **FEAT**(oidc_android): queue native browser flows across managers; distinct TIMEOUT and SUPERSEDED results. ([0210de63](https://github.com/Bdaya-Dev/oidc/commit/0210de6372c27c1628d1a9d4f265f6d0c1db3dc5))

#### `oidc_cli` - `v2.0.0`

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

#### `oidc_core` - `v5.0.0`

 - **REFACTOR**(oidc_core): drop the unreachable generation guard from the token events timers. ([7c5b7f69](https://github.com/Bdaya-Dev/oidc/commit/7c5b7f6996bd952529ff2a61b05fd90883d4747f))
 - **REFACTOR**(oidc_core): generate the OIDC nonce in-house and drop package:nonce ([#607](https://github.com/Bdaya-Dev/oidc/issues/607)). ([cb20eebf](https://github.com/Bdaya-Dev/oidc/commit/cb20eebf1a691eaf62bee6a0d17e23cc42b5788f))
 - **FIX**(oidc_core): a corrupt stored state no longer makes init() throw. ([30afc70d](https://github.com/Bdaya-Dev/oidc/commit/30afc70dfd07e3409c77c01bcbd38d2937421163))
 - **FIX**(oidc_core): stop deprecating the implicit and hybrid response fields. ([740c260f](https://github.com/Bdaya-Dev/oidc/commit/740c260f53a92487339d51566cd42740e49bb76f))
 - **FIX**(oidc_example): lifecycle dead-flow scenarios init the manager before stopping its instance; desktop shared-port test registers no skipped tests. ([332efa25](https://github.com/Bdaya-Dev/oidc/commit/332efa25f62290ddf85b95d769bc705dfe1e73cd))
 - **FIX**(oidc_core): consume a stored error authorization response once in init(). ([68325561](https://github.com/Bdaya-Dev/oidc/commit/68325561a6d0ffb8cf717e1cd2fb6a67412da23a))
 - **FIX**(oidc_core): apply the RFC 9207 iss check only to authorization error responses. ([7f906f7a](https://github.com/Bdaya-Dev/oidc/commit/7f906f7a0b6985142096437a8d05630bcd6db680))
 - **FIX**(oidc_android): end the call when a partial Custom Tab is closed ([#749](https://github.com/Bdaya-Dev/oidc/issues/749)). ([fd63f08b](https://github.com/Bdaya-Dev/oidc/commit/fd63f08bd38e48076430ee44bb7be19a930aa3f7))
 - **FIX**(oidc_core): send a refresh request with every retry in offline mode ([#746](https://github.com/Bdaya-Dev/oidc/issues/746)). ([418a3aa5](https://github.com/Bdaya-Dev/oidc/commit/418a3aa5564512ceed0988b1357bd04809421f76))
 - **FIX**(oidc_android): wait for the minimize report after the host resumes. ([379405ce](https://github.com/Bdaya-Dev/oidc/commit/379405ce2d9ee148b9b9f482a5176fa047141478))
 - **FIX**(oidc_core): only forget the user for authorization-endpoint errors in reAuthorizeUser. ([6c8d8e47](https://github.com/Bdaya-Dev/oidc/commit/6c8d8e4702baa7e354adce64848485d5313de876))
 - **FIX**(oidc_core): the signature of a newly received ID token is always checked ([#697](https://github.com/Bdaya-Dev/oidc/issues/697)). ([d92ad9d2](https://github.com/Bdaya-Dev/oidc/commit/d92ad9d27625c9a2da54965013c58fa6dad1ddef))
 - **FIX**(oidc_core): keep the original error when [#507](https://github.com/Bdaya-Dev/oidc/issues/507) redirect cleanup fails. ([4634c460](https://github.com/Bdaya-Dev/oidc/commit/4634c460112b55669cb5a25543ec836a00f0c054))
 - **FIX**(oidc_core): warn about front-channel tokens for space-delimited response types. ([ac324a8b](https://github.com/Bdaya-Dev/oidc/commit/ac324a8b5ee01d2ecdd67ab8e4f8d2de40fa5c31))
 - **FIX**(oidc_core): log cleanup errors after a successful login, match sessions by sub and sid, observe background futures. ([1fcdfe3d](https://github.com/Bdaya-Dev/oidc/commit/1fcdfe3d4fc05496705079fa53d06fd232a54df4))
 - **FIX**(oidc_core): chain stale-state deletes so a failed delete is retried by the next sweep. ([0f8ae7fc](https://github.com/Bdaya-Dev/oidc/commit/0f8ae7fc71687f6c8bd7a744b18fce0625433235))
 - **FIX**(oidc_core): name the cause in OidcException.toString(). ([df12f060](https://github.com/Bdaya-Dev/oidc/commit/df12f0601f465cd834929541dbdae340bb8a358f))
 - **FIX**(oidc_core): start the stale-state sweep without blocking init. ([ef58158d](https://github.com/Bdaya-Dev/oidc/commit/ef58158d6e34efe437afe5bcd8858897245a19eb))
 - **FIX**(oidc_core): keep invalid values and duplicate extra out of the cause. ([743e0747](https://github.com/Bdaya-Dev/oidc/commit/743e0747949af234a02c39387c816183c4e87adb))
 - **FIX**(oidc_core): log UserInfo claim names, not the response body. ([0fb510f5](https://github.com/Bdaya-Dev/oidc/commit/0fb510f57c32714a3c50b74f1cc0a0642432232c))
 - **FIX**(oidc_core): on the web, a token that lasts longer than about 24 days no longer causes a refresh loop or signs the user out ([#701](https://github.com/Bdaya-Dev/oidc/issues/701)). ([f76e0948](https://github.com/Bdaya-Dev/oidc/commit/f76e09489c32317bb288e60220d3b0c61a496b68))
 - **FIX**(oidc_core): fetch JARM and signed UserInfo JWKS through the configured httpClient. ([ac92a8ae](https://github.com/Bdaya-Dev/oidc/commit/ac92a8ae4074cb3fbd58ebcc8f70bc557416a496))
 - **FIX**(oidc_core): hold a JARM request to the parameters the parse actually reads. ([a687a986](https://github.com/Bdaya-Dev/oidc/commit/a687a986e737bd4de711f2196d786109df9be8b3))
 - **FIX**(oidc_loopback_listener): sign-in tokens no longer end up in the browser's URL, Referer or cache ([#570](https://github.com/Bdaya-Dev/oidc/issues/570)). ([26123318](https://github.com/Bdaya-Dev/oidc/commit/26123318cc078bc73fc19e1d1c2903737a173a2d))
 - **FIX**(oidc_core): resolveAuthorizeResponseParameters accepts the JARM response modes. ([eecfeca9](https://github.com/Bdaya-Dev/oidc/commit/eecfeca9f246a6001c5d0458b09c1fe2a399fa79))
 - **FIX**(oidc_core,oidc_web_core): wait only a limited time for the store to delete a session ([#774](https://github.com/Bdaya-Dev/oidc/issues/774)). ([4e051b3b](https://github.com/Bdaya-Dev/oidc/commit/4e051b3b74a02ef74268c0c4ae29e1347bef6f1b))
 - **FIX**(oidc_core): stop offline refresh retries from flooding the token endpoint. ([3e2f467e](https://github.com/Bdaya-Dev/oidc/commit/3e2f467ee4854ac33cfc338676d91cfe7164ebff))
 - **FIX**(oidc_core): check the expected state before surfacing an error response. ([96e2beb3](https://github.com/Bdaya-Dev/oidc/commit/96e2beb37eef5c7db6312f291ab020be547b4c4b))
 - **FIX**(oidc_default_store,oidc_core): keep the stored session when older data can't be copied ([#768](https://github.com/Bdaya-Dev/oidc/issues/768)). ([8626e563](https://github.com/Bdaya-Dev/oidc/commit/8626e56364700a0400f0e29549f2fc7ddd3c918e))
 - **FIX**(jose_plus,oidc_core): a JWKS fetch that returns an HTTP error no longer replaces the cached keys. ([fac7aefc](https://github.com/Bdaya-Dev/oidc/commit/fac7aefcfe9ed347203820ca488b1bd28273fabe))
 - **FIX**(oidc_core): a refreshed token without an expiry no longer leaves the old token's expiry timers running. ([a93694bd](https://github.com/Bdaya-Dev/oidc/commit/a93694bd89686e250a28466e0bd7c9a290533062))
 - **FIX**(oidc_core): refresh an expired token within 30s once the server is back. ([9b97e0a6](https://github.com/Bdaya-Dev/oidc/commit/9b97e0a63d2455e407e932af659589caed4870e3))
 - **FIX**(oidc_core): a hung store delete no longer stalls init() while cleaning old states. ([d4e02e75](https://github.com/Bdaya-Dev/oidc/commit/d4e02e758d3416ccc31ba047b15864c070575536))
 - **FIX**(oidc_core): refuse a non-JARM redirect when the request asked for JARM. ([64dc52a4](https://github.com/Bdaya-Dev/oidc/commit/64dc52a458303f8b46c5a20c2134abfa65c47d02))
 - **FIX**(oidc_desktop,oidc_darwin,oidc_core): sign-in fails right away and frees the port when the browser can't be opened. ([a5d271bc](https://github.com/Bdaya-Dev/oidc/commit/a5d271bcda28a8dc812c1a270dc48c83addcd0f8))
 - **FIX**(oidc_core): an old stored error redirect no longer makes init() throw. ([01881b27](https://github.com/Bdaya-Dev/oidc/commit/01881b27b28efc0b1f370a4e2b3b1b4ed2f45127))
 - **FIX**(oidc_loopback_listener): serve localhost redirects on both 127.0.0.1 and ::1 ([#534](https://github.com/Bdaya-Dev/oidc/issues/534)). ([5d06f9f7](https://github.com/Bdaya-Dev/oidc/commit/5d06f9f7ca4228fdc61558a4169128b6581a8ba8))
 - **FIX**(oidc_core): keep the expired-token throttle open after a clock jump. ([092fa0f2](https://github.com/Bdaya-Dev/oidc/commit/092fa0f29441b42ab91e1798c3d1958f6f893f62))
 - **FIX**(oidc_core): delete the state key last in the authorization-code cleanup. ([10c6cecd](https://github.com/Bdaya-Dev/oidc/commit/10c6cecdeab935b6fd326590f10d1bc93a3a5043))
 - **FEAT**(oidc_core): add an opt-in httpRetry setting that retries the discovery and JWKS GETs after a timeout or a failed connection ([#628](https://github.com/Bdaya-Dev/oidc/issues/628)). ([71839771](https://github.com/Bdaya-Dev/oidc/commit/71839771fe5f89eb7d72a7b4aec6176dae7ac5fa))
 - **FEAT**(oidc_core): match a JARM redirect to its flow by the JWT state, then require the verified state to equal it. ([5fb0dff3](https://github.com/Bdaya-Dev/oidc/commit/5fb0dff3aa6e741474c62db39571281f9356f9c3))
 - **FEAT**(oidc_core): verify JARM responses on interactive sign-ins in the user manager. ([8498428d](https://github.com/Bdaya-Dev/oidc/commit/8498428dadf7976a334a923822df94dfca5f9b99))
 - **FEAT**(oidc_core): add an optional httpTimeout setting for manager requests. ([738484fa](https://github.com/Bdaya-Dev/oidc/commit/738484fa12581a172d4605d87d10fd5e26aac057))
 - **FEAT**(oidc_android,oidc_core): a sign-in that Android interrupts is finished on the next start ([#726](https://github.com/Bdaya-Dev/oidc/issues/726)). ([3fe9f032](https://github.com/Bdaya-Dev/oidc/commit/3fe9f0325c1b019c7f00b7ba1a9842dd13938787))
 - **FEAT**(oidc_core): share a running refresh between all callers ([#743](https://github.com/Bdaya-Dev/oidc/issues/743)). ([2762c5f6](https://github.com/Bdaya-Dev/oidc/commit/2762c5f6638f90aaea33ebb6fe4d26ae752a74b8))
 - **FEAT**(oidc_android): cancel() dismisses the Custom Tab or Auth Tab so a queued flow starts. ([8981a539](https://github.com/Bdaya-Dev/oidc/commit/8981a539ae7706426baeccfbce6418f87c106560))
 - **DOCS**(oidc,oidc_core): document the user manager and add examples to the main entry points ([#598](https://github.com/Bdaya-Dev/oidc/issues/598)). ([9c087ef2](https://github.com/Bdaya-Dev/oidc/commit/9c087ef2a7e8ec32be5a7a25baa4f2b06b60f999))
 - **DOCS**: add the changelogs of the 1.0.1, 4.0.1 and 1.1.2 releases ([#695](https://github.com/Bdaya-Dev/oidc/issues/695)). ([e06fe7d8](https://github.com/Bdaya-Dev/oidc/commit/e06fe7d8aff6da40320241d4b0aef3e3322d0518))
 - **DOCS**: rewrite library package READMEs and docs pages (batch F). ([9669b240](https://github.com/Bdaya-Dev/oidc/commit/9669b240a9429768e394964dd8e9b5f4845d81c9))
 - **DOCS**: add migration guides, package examples and the conformance comparison ([#530](https://github.com/Bdaya-Dev/oidc/issues/530)). ([573e1326](https://github.com/Bdaya-Dev/oidc/commit/573e1326e24b13d982d368249a007ff6ef5ed98d))
 - **DOCS**(oidc_core): document the public API and require API docs ([#594](https://github.com/Bdaya-Dev/oidc/issues/594)). ([4d93aac2](https://github.com/Bdaya-Dev/oidc/commit/4d93aac23543c24029c0de9946e2c522b50f90eb))
 - **DOCS**: native flow queue, flow timeouts and native signInSilent. ([0e81dba7](https://github.com/Bdaya-Dev/oidc/commit/0e81dba758435965fe5e43aa4beb1e8b5a18b0f2))
 - **BREAKING** **REFACTOR**(oidc_core,crypto_keys_plus,oidc_default_store): clean up the public API for 6.0 ([#708](https://github.com/Bdaya-Dev/oidc/issues/708)). ([adfcdeae](https://github.com/Bdaya-Dev/oidc/commit/adfcdeae70227e17371de6e74f233a98bd83939c))
 - **BREAKING** **FIX**(oidc_desktop,oidc_darwin,oidc_web_core,oidc_core,oidc_android,oidc_platform_interface,oidc_cli,oidc_default_store,jose_plus): log lines and error messages keep less detail ([#694](https://github.com/Bdaya-Dev/oidc/issues/694)). ([52e0346b](https://github.com/Bdaya-Dev/oidc/commit/52e0346b1828180780eec7e3fc65c8f0ad16f360))
 - **BREAKING** **FIX**(oidc_core): toString() of a response gives its type and field names ([#709](https://github.com/Bdaya-Dev/oidc/issues/709)). ([bfd10d4c](https://github.com/Bdaya-Dev/oidc/commit/bfd10d4cdb28d8f5b926bdfa70dd1f748cf59630))
 - **BREAKING** **FIX**(oidc_core,jose_plus): error messages name a claim without its value ([#712](https://github.com/Bdaya-Dev/oidc/issues/712)). ([cea9a9dd](https://github.com/Bdaya-Dev/oidc/commit/cea9a9ddf938193264920d9dc7a8f13f083b32c1))
 - **BREAKING** **FIX**(oidc,oidc_web_core,oidc_core): redirect.html returns only to addresses of the same site ([#718](https://github.com/Bdaya-Dev/oidc/issues/718)). ([19cf8456](https://github.com/Bdaya-Dev/oidc/commit/19cf84563775532a7637610486169d5435e7c1f5))
 - **BREAKING** **FIX**(oidc_desktop,oidc_darwin,oidc_core,oidc_loopback_listener): a browser that can't be opened fails sign-in at once. ([e0086bcd](https://github.com/Bdaya-Dev/oidc/commit/e0086bcdc57025507ecd25e344903a6d258f1a37))
 - **BREAKING** **FEAT**(oidc_default_store,oidc_web_core): store web tokens in a new format and let tabs take turns ([#767](https://github.com/Bdaya-Dev/oidc/issues/767)). ([c1777893](https://github.com/Bdaya-Dev/oidc/commit/c1777893540e34294ff6be1fec0bd600d02f5221))
 - **BREAKING** **FEAT**(oidc_core): a stored session is kept when start-up can't check it ([#710](https://github.com/Bdaya-Dev/oidc/issues/710)). ([d0ffa74e](https://github.com/Bdaya-Dev/oidc/commit/d0ffa74e312b2ecd999cd9a515a8dd027054ed71))
 - **BREAKING** **FEAT**(oidc_core): only invalid_grant ends a running session, and one tab refreshes at a time ([#732](https://github.com/Bdaya-Dev/oidc/issues/732)). ([f134d5ff](https://github.com/Bdaya-Dev/oidc/commit/f134d5ff80dab9260bf627c745312982fde6ae3b))
 - **BREAKING** **FEAT**(jose_plus,oidc_core): require https for jwks_uri and limit how long and how large a key set fetch can be ([#635](https://github.com/Bdaya-Dev/oidc/issues/635)). ([5bf56973](https://github.com/Bdaya-Dev/oidc/commit/5bf569738ae965d09a243171a745e5185650842e))
 - **BREAKING** **FEAT**(oidc_default_store): keep tokens in secure storage by default, encrypted on web, and add OidcDefaultStore.insecure() ([#524](https://github.com/Bdaya-Dev/oidc/issues/524)). ([b44e61c3](https://github.com/Bdaya-Dev/oidc/commit/b44e61c341b3d8e66a0cae2884a3786647952e12))
 - **BREAKING** **FEAT**(oidc_core): start the app when a sign-in after a redirect has failed ([#757](https://github.com/Bdaya-Dev/oidc/issues/757)). ([dda3a92f](https://github.com/Bdaya-Dev/oidc/commit/dda3a92fb97d3fdbe9fd600847dc9949f5af9b8a))
 - **BREAKING** **FEAT**(jose_plus,oidc_cli): depend on fewer outside packages ([#761](https://github.com/Bdaya-Dev/oidc/issues/761)). ([63a146e9](https://github.com/Bdaya-Dev/oidc/commit/63a146e9c328e98c02551e9a836548f6d06b7e9f))
 - **BREAKING** **FEAT**(oidc_core): interactive flow owner context, cancelInteraction, typed flow exceptions, no native prompt=none by default. ([fd50e999](https://github.com/Bdaya-Dev/oidc/commit/fd50e999a4fe310105fb0088354f8f588ca47350))
 - **BREAKING** **FEAT**(oidc_core): let another user sign in while one is signed in ([#764](https://github.com/Bdaya-Dev/oidc/issues/764)). ([0fe3dfae](https://github.com/Bdaya-Dev/oidc/commit/0fe3dfaeeac40027d380aa4c8fb173f739c725cd))

#### `oidc_darwin` - `v2.0.0`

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

#### `oidc_default_store` - `v3.0.0`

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

#### `oidc_desktop` - `v2.0.0`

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

#### `oidc_linux` - `v2.0.0`

 - **FIX**(oidc_linux): keep the app running when a plugin throws in C++ ([#756](https://github.com/Bdaya-Dev/oidc/issues/756)). ([e58d4759](https://github.com/Bdaya-Dev/oidc/commit/e58d4759dce7562b9552e350a17f2c177cfa90c4))
 - **FIX**(oidc_loopback_listener): serve localhost redirects on both 127.0.0.1 and ::1 ([#534](https://github.com/Bdaya-Dev/oidc/issues/534)). ([5d06f9f7](https://github.com/Bdaya-Dev/oidc/commit/5d06f9f7ca4228fdc61558a4169128b6581a8ba8))
 - **DOCS**: add migration guides, package examples and the conformance comparison ([#530](https://github.com/Bdaya-Dev/oidc/issues/530)). ([573e1326](https://github.com/Bdaya-Dev/oidc/commit/573e1326e24b13d982d368249a007ff6ef5ed98d))
 - **DOCS**: rewrite federated implementation READMEs for pub.dev readers. ([3c475164](https://github.com/Bdaya-Dev/oidc/commit/3c4751642424fe6fe9888599e75526efe1b3ce36))
 - **DOCS**: lengthen short pubspec descriptions for pub.dev. ([b37ff60d](https://github.com/Bdaya-Dev/oidc/commit/b37ff60d7bfd2211d10cd2a043fcd93a0e52c242))
 - **BREAKING** **FEAT**(oidc_desktop,oidc_windows,oidc_linux,oidc_darwin): bring the app to the front without window_to_front ([#765](https://github.com/Bdaya-Dev/oidc/issues/765)). ([b412affc](https://github.com/Bdaya-Dev/oidc/commit/b412affc754735f12ac089238810d8bfca3483ef))
 - **BREAKING** **FEAT**(oidc_linux,oidc_windows): sign-in goes through getAuthorizationRedirect. ([a5bfe0d0](https://github.com/Bdaya-Dev/oidc/commit/a5bfe0d0748e292a798023d47a1928059210b245))

#### `oidc_loopback_listener` - `v2.0.0`

 - **FIX**(oidc_loopback_listener): signed (JARM) sign-ins finish when several wait on one port ([#725](https://github.com/Bdaya-Dev/oidc/issues/725)). ([7b2d380e](https://github.com/Bdaya-Dev/oidc/commit/7b2d380ebad1b327ac119f837cd314e72a0e7132))
 - **FIX**(oidc_loopback_listener): sign-in tokens no longer end up in the browser's URL, Referer or cache ([#570](https://github.com/Bdaya-Dev/oidc/issues/570)). ([26123318](https://github.com/Bdaya-Dev/oidc/commit/26123318cc078bc73fc19e1d1c2903737a173a2d))
 - **FIX**(oidc_desktop,oidc_darwin,oidc_loopback_listener): a failed browser launch closes only its own flow. ([6efb465e](https://github.com/Bdaya-Dev/oidc/commit/6efb465e6077c87be68fa762ab3d58d31e81398c))
 - **FIX**(oidc_loopback_listener): serve localhost redirects on both 127.0.0.1 and ::1 ([#534](https://github.com/Bdaya-Dev/oidc/issues/534)). ([5d06f9f7](https://github.com/Bdaya-Dev/oidc/commit/5d06f9f7ca4228fdc61558a4169128b6581a8ba8))
 - **FIX**(oidc_loopback_listener): a redirect with a wrong or missing state goes to the sole waiting flow. ([7e3eef32](https://github.com/Bdaya-Dev/oidc/commit/7e3eef32277634d10ce1dccb09a30063ad3464f5))
 - **FIX**(oidc_loopback_listener): the port is released before a settled flow returns; format and lint touch-ups. ([87fb9f7a](https://github.com/Bdaya-Dev/oidc/commit/87fb9f7a88cdf1dac99247d8a2f6fa2a92781023))
 - **FIX**(oidc_loopback_listener): fail serverCompleter when the loopback bind fails. ([adcd1045](https://github.com/Bdaya-Dev/oidc/commit/adcd1045941e3bc20564ffc830b9c63bcbfce0f9))
 - **FIX**(oidc_loopback_listener): queue flows that share a fixed loopback port. ([9858fd90](https://github.com/Bdaya-Dev/oidc/commit/9858fd90534d9b9e98e8c664282ab8bf84c80f22))
 - **FEAT**(oidc_loopback_listener): a same-owner flow replaces the owner's earlier flow on port 0 too. ([d622b0a1](https://github.com/Bdaya-Dev/oidc/commit/d622b0a18e62b5689d56c73db79ba4c06f231eb0))
 - **FEAT**(oidc_desktop,oidc_darwin,oidc_cli): flow timeout throws OidcFlowTimeoutException; loopback flows are owner-aware and cancellable. ([471ac283](https://github.com/Bdaya-Dev/oidc/commit/471ac28320e1ef5d2d2107aa450cc7336e835068))
 - **FEAT**(oidc_loopback_listener): route redirects on a shared port by state. ([06d2d6c7](https://github.com/Bdaya-Dev/oidc/commit/06d2d6c719d678176d40bc9a3981194be7514d16))
 - **DOCS**: rewrite library package READMEs and docs pages (batch F). ([9669b240](https://github.com/Bdaya-Dev/oidc/commit/9669b240a9429768e394964dd8e9b5f4845d81c9))
 - **BREAKING** **FIX**(oidc_desktop,oidc_darwin,oidc_core,oidc_loopback_listener): a browser that can't be opened fails sign-in at once. ([e0086bcd](https://github.com/Bdaya-Dev/oidc/commit/e0086bcdc57025507ecd25e344903a6d258f1a37))

#### `oidc_platform_interface` - `v2.0.0`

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

#### `oidc_web` - `v2.0.0`

 - **FIX**(oidc,oidc_android,oidc_darwin,oidc_desktop,oidc_cli,oidc_web_core,oidc_web): return the raw redirect so JARM responses verify. ([b8466533](https://github.com/Bdaya-Dev/oidc/commit/b8466533fa0bf09e87857ce35745b5d41af86d8b))
 - **FEAT**(oidc_web_core,oidc_web): the redirect page's script ships with the package ([#735](https://github.com/Bdaya-Dev/oidc/issues/735)). ([78d9c791](https://github.com/Bdaya-Dev/oidc/commit/78d9c7914dab00f7d75cfc16a1fbdad6578dfcd6))
 - **FEAT**(oidc_web_core): cancelInteraction() and dispose() end the manager's open web flow with null. ([3f35c04e](https://github.com/Bdaya-Dev/oidc/commit/3f35c04e8b8fd82bd3e8adf13ecf2fdbadf22b56))
 - **DOCS**: add migration guides, package examples and the conformance comparison ([#530](https://github.com/Bdaya-Dev/oidc/issues/530)). ([573e1326](https://github.com/Bdaya-Dev/oidc/commit/573e1326e24b13d982d368249a007ff6ef5ed98d))
 - **DOCS**: rewrite federated implementation READMEs for pub.dev readers. ([3c475164](https://github.com/Bdaya-Dev/oidc/commit/3c4751642424fe6fe9888599e75526efe1b3ce36))
 - **DOCS**: lengthen short pubspec descriptions for pub.dev. ([b37ff60d](https://github.com/Bdaya-Dev/oidc/commit/b37ff60d7bfd2211d10cd2a043fcd93a0e52c242))
 - **BREAKING** **FEAT**(oidc_core): only invalid_grant ends a running session, and one tab refreshes at a time ([#732](https://github.com/Bdaya-Dev/oidc/issues/732)). ([f134d5ff](https://github.com/Bdaya-Dev/oidc/commit/f134d5ff80dab9260bf627c745312982fde6ae3b))
 - **BREAKING** **FEAT**(oidc,oidc_android,oidc_darwin,oidc_desktop,oidc_cli,oidc_web_core,oidc_web): sign-in goes through getAuthorizationRedirect, so JARM responses are verified. ([a6d0d47b](https://github.com/Bdaya-Dev/oidc/commit/a6d0d47b51c64c33ee3e73aaa0d0dd158302ff7a))

#### `oidc_web_core` - `v2.0.0`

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

#### `oidc_windows` - `v2.0.0`

 - **FIX**(oidc_loopback_listener): serve localhost redirects on both 127.0.0.1 and ::1 ([#534](https://github.com/Bdaya-Dev/oidc/issues/534)). ([5d06f9f7](https://github.com/Bdaya-Dev/oidc/commit/5d06f9f7ca4228fdc61558a4169128b6581a8ba8))
 - **DOCS**: add migration guides, package examples and the conformance comparison ([#530](https://github.com/Bdaya-Dev/oidc/issues/530)). ([573e1326](https://github.com/Bdaya-Dev/oidc/commit/573e1326e24b13d982d368249a007ff6ef5ed98d))
 - **DOCS**: rewrite federated implementation READMEs for pub.dev readers. ([3c475164](https://github.com/Bdaya-Dev/oidc/commit/3c4751642424fe6fe9888599e75526efe1b3ce36))
 - **DOCS**: lengthen short pubspec descriptions for pub.dev. ([b37ff60d](https://github.com/Bdaya-Dev/oidc/commit/b37ff60d7bfd2211d10cd2a043fcd93a0e52c242))
 - **BREAKING** **FEAT**(oidc_desktop,oidc_windows,oidc_linux,oidc_darwin): bring the app to the front without window_to_front ([#765](https://github.com/Bdaya-Dev/oidc/issues/765)). ([b412affc](https://github.com/Bdaya-Dev/oidc/commit/b412affc754735f12ac089238810d8bfca3483ef))
 - **BREAKING** **FEAT**(oidc_default_store): keep tokens in secure storage by default, encrypted on web, and add OidcDefaultStore.insecure() ([#524](https://github.com/Bdaya-Dev/oidc/issues/524)). ([b44e61c3](https://github.com/Bdaya-Dev/oidc/commit/b44e61c341b3d8e66a0cae2884a3786647952e12))
 - **BREAKING** **FEAT**(oidc_linux,oidc_windows): sign-in goes through getAuthorizationRedirect. ([a5bfe0d0](https://github.com/Bdaya-Dev/oidc/commit/a5bfe0d0748e292a798023d47a1928059210b245))

#### `pointycastle_plus` - `v5.0.0`

 - **DOCS**: add migration guides, package examples and the conformance comparison ([#530](https://github.com/Bdaya-Dev/oidc/issues/530)). ([573e1326](https://github.com/Bdaya-Dev/oidc/commit/573e1326e24b13d982d368249a007ff6ef5ed98d))
 - **DOCS**: fix final-review findings (WASM claims, popup mode, fork metadata). ([824943de](https://github.com/Bdaya-Dev/oidc/commit/824943de353e22b3864367bd2133f5112c66f431))
 - **BREAKING** **FEAT**(jose_plus,oidc_cli): depend on fewer outside packages ([#761](https://github.com/Bdaya-Dev/oidc/issues/761)). ([63a146e9](https://github.com/Bdaya-Dev/oidc/commit/63a146e9c328e98c02551e9a836548f6d06b7e9f))

#### `x509_plus` - `v1.0.1`

 - **FIX**: require window_to_front 1.0.0 and asn1lib 1.5.0 (oidc_desktop now needs Flutter 3.41) ([#603](https://github.com/Bdaya-Dev/oidc/issues/603)). ([e2ef4f43](https://github.com/Bdaya-Dev/oidc/commit/e2ef4f43886cbbeecd1fe6a120f8dbe2dffba63c))
 - **FIX**(ci): repair the three jobs failing on main ([#505](https://github.com/Bdaya-Dev/oidc/issues/505)). ([f924ad0b](https://github.com/Bdaya-Dev/oidc/commit/f924ad0b50d389f276cbd0719c635cc648c4d891))
 - **DOCS**: fix final-review findings (WASM claims, popup mode, fork metadata). ([824943de](https://github.com/Bdaya-Dev/oidc/commit/824943de353e22b3864367bd2133f5112c66f431))
 - **DOCS**(jose_plus,crypto_keys_plus,x509_plus): rewrite READMEs as maintained forks. ([6de8ca1e](https://github.com/Bdaya-Dev/oidc/commit/6de8ca1ed35e8d3060f0718884b9467acf98a351))


## 2026-12-27

### Changes

---

Packages with breaking changes:

 - There are no breaking changes in this release.

Packages with other changes:

 - [`crypto_keys_plus` - `v1.0.1`](#crypto_keys_plus---v101)
 - [`oidc_core` - `v4.0.1`](#oidc_core---v401)
 - [`oidc_desktop` - `v1.1.2`](#oidc_desktop---v112)

---

#### `crypto_keys_plus` - `v1.0.1`

 - **FIX**(crypto_keys_plus): creating Ed25519 keys, and signing and verifying with them, works again on the web with newer Flutter versions. Keys and signatures you already have stay valid, and the same key and message still give the same signature.
 - **FIX**(crypto_keys_plus): `verify` now returns `false` for the few Ed25519 public keys that are written in a form RFC 8032 doesn't allow. Normally generated keys never have that form.
 - **FIX**(crypto_keys_plus): on the web, `verify` now applies the same Ed25519 signature checks as on the other platforms.

#### `oidc_core` - `v4.0.1`

 - **FIX**(oidc_core): the signature of a newly received ID token is always checked. ([bad54ffc](https://github.com/Bdaya-Dev/oidc/commit/bad54ffcdb5a71f4b315f4cb71748d55ae2de57c))
 - **FIX**(oidc_core): a stored logout request for another manager no longer turns off the offline start. ([594f83c6](https://github.com/Bdaya-Dev/oidc/commit/594f83c6b54b1c6311a53268881a8c02812f93fe))
 - **FIX**(oidc_core): an unreadable stored logout request no longer stops the app from starting. ([a3cce095](https://github.com/Bdaya-Dev/oidc/commit/a3cce095e8f11ff6e28c672f25c28c5dee564c89))
 - **FIX**(oidc_core): the log line for a received UserInfo response lists only the claim names, not their values. ([55a9e39b](https://github.com/Bdaya-Dev/oidc/commit/55a9e39b2938dfa0c2a42dd2532da0db070b7ee6))
 - **FIX**(oidc_core): on the web, a token that lasts longer than about 24 days no longer causes a refresh loop or signs the user out. ([5a3a0daf](https://github.com/Bdaya-Dev/oidc/commit/5a3a0daf466c36fda966f7cfb7d4a7ebbefe9f83))
 - **FIX**(oidc_core): a cancelled same-tab sign-in is reported once by init(), and the next start works. ([aab1fb06](https://github.com/Bdaya-Dev/oidc/commit/aab1fb06e10a824878c0cf1ebd30c90f89d87c32))

#### `oidc_desktop` - `v1.1.2`

 - **FIX**(oidc_desktop): the log lines about opening the browser no longer include the sign-out link's ID token or other query values. ([ae483683](https://github.com/Bdaya-Dev/oidc/commit/ae48368308f43666c0dfbc2eddffec41adae2a43))


## 2026-10-06

### Changes

---

Packages with breaking changes:

 - There are no breaking changes in this release.

Packages with other changes:

 - [`oidc` - `v5.0.2`](#oidc---v502)

---

#### `oidc` - `v5.0.2`

 - **FIX**(ci): respect GitHub's 5-concurrent-macOS-jobs cap, un-shard macos. ([79e50312](https://github.com/Bdaya-Dev/oidc/commit/79e50312fe385d5cf27f1c304c2bf0ee989d2254))


## 2026-10-06

### Changes

---

Packages with breaking changes:

 - There are no breaking changes in this release.

Packages with other changes:

 - [`oidc_web_core` - `v1.2.2`](#oidc_web_core---v122)
 - [`oidc_web` - `v1.0.5`](#oidc_web---v105)
 - [`oidc` - `v5.0.1`](#oidc---v501)

Packages with dependency updates only:

> Packages listed below depend on other packages in this workspace that have had changes. Their versions have been incremented to bump the minimum dependency versions of the packages they depend upon in this project.

 - `oidc_web` - `v1.0.5`
 - `oidc` - `v5.0.1`

---

#### `oidc_web_core` - `v1.2.2`

 - **FIX**(oidc_web_core): compare the session iframe's window by JS identity. ([1dc7598f](https://github.com/Bdaya-Dev/oidc/commit/1dc7598fa5eb74d015d2a0e8dfe7f673711ba41e))


## 2026-10-05

### Changes

---

Packages with breaking changes:

 - [`oidc` - `v5.0.0`](#oidc---v500)
 - [`oidc_core` - `v4.0.0`](#oidc_core---v400)
 - [`oidc_default_store` - `v2.0.0`](#oidc_default_store---v200)

Packages with other changes:

 - [`jose_plus` - `v1.0.1`](#jose_plus---v101)
 - [`oidc_loopback_listener` - `v1.1.1`](#oidc_loopback_listener---v111)
 - [`oidc_web_core` - `v1.2.1`](#oidc_web_core---v121)
 - [`oidc_android` - `v3.0.1`](#oidc_android---v301)
 - [`oidc_cli` - `v1.0.4`](#oidc_cli---v104)
 - [`oidc_desktop` - `v1.1.1`](#oidc_desktop---v111)
 - [`oidc_darwin` - `v1.1.3`](#oidc_darwin---v113)
 - [`oidc_linux` - `v1.0.4`](#oidc_linux---v104)
 - [`oidc_platform_interface` - `v1.0.4`](#oidc_platform_interface---v104)
 - [`oidc_web` - `v1.0.4`](#oidc_web---v104)
 - [`oidc_windows` - `v1.0.4`](#oidc_windows---v104)

Packages with dependency updates only:

> Packages listed below depend on other packages in this workspace that have had changes. Their versions have been incremented to bump the minimum dependency versions of the packages they depend upon in this project.

 - `oidc_android` - `v3.0.1`
 - `oidc_cli` - `v1.0.4`
 - `oidc_desktop` - `v1.1.1`
 - `oidc_darwin` - `v1.1.3`
 - `oidc_linux` - `v1.0.4`
 - `oidc_platform_interface` - `v1.0.4`
 - `oidc_web` - `v1.0.4`
 - `oidc_windows` - `v1.0.4`

---

#### `oidc` - `v5.0.0`

 - **FIX**(example): stop corrupting the web conformance POST through cors-proxy. ([4eea7cd8](https://github.com/Bdaya-Dev/oidc/commit/4eea7cd840c208582eaf873a0d34ce54e7e2a95e))
 - **FIX**(oidc): rethrow platform OidcException from getPlatformEndSessionResponse unwrapped. ([ab422b70](https://github.com/Bdaya-Dev/oidc/commit/ab422b70d38093ab4e85a56176df78908780ba71))
 - **FIX**: await futures returned inside try blocks (unawaited_return_in_try_block). ([452d6ee1](https://github.com/Bdaya-Dev/oidc/commit/452d6ee121674dee760f2d698f2a7d5565ad6600))
 - **FIX**(example): register the RP's true application_type with the test plan. ([1253d9be](https://github.com/Bdaya-Dev/oidc/commit/1253d9be404bd36ed5d8f83521ce74efb3ca73f1))
 - **FEAT**(oidc_core): mTLS transport, end-to-end alias routing and web guard ([#386](https://github.com/Bdaya-Dev/oidc/issues/386)). ([d3bd7213](https://github.com/Bdaya-Dev/oidc/commit/d3bd721399ddf579067791f12c536b2fb4022ad5))
 - **FEAT**(oidc_core): adopt and persist RFC 7592 credential rotation through the manager ([#385](https://github.com/Bdaya-Dev/oidc/issues/385)). ([0b6f57c1](https://github.com/Bdaya-Dev/oidc/commit/0b6f57c199bc3d8b76bf05845b5a0b13c1d9bcd8))
 - **BREAKING** **FIX**(oidc_core): reject a discovery document whose issuer does not match. ([fab65a06](https://github.com/Bdaya-Dev/oidc/commit/fab65a069d2b4bd4ac8d41fc78e6c194702f32b4))
 - **BREAKING** **FEAT**(oidc_default_store): bump flutter_secure_storage to ^11 ([#451](https://github.com/Bdaya-Dev/oidc/issues/451)). ([166f394e](https://github.com/Bdaya-Dev/oidc/commit/166f394ed7d937f1098a558b92f325fc52043700))

#### `oidc_core` - `v4.0.0`

 - **FIX**(oidc_core): probe check_session_iframe once more after RP-initiated logout. ([c3540c22](https://github.com/Bdaya-Dev/oidc/commit/c3540c2242b6aa19589e7ac2996e3b27141e78a1))
 - **FIX**(oidc_core): require at_hash on the implicit id_token token response. ([6cd96cd0](https://github.com/Bdaya-Dev/oidc/commit/6cd96cd0a5d6d629a82f9e473cdfc829a8bc71d0))
 - **FIX**(oidc_core): settle userChangesAfterInit from inside init(), not via initFuture ([#453](https://github.com/Bdaya-Dev/oidc/issues/453)). ([a349ae98](https://github.com/Bdaya-Dev/oidc/commit/a349ae98f337ef013f8e3b3a2d943edd98df97ec))
 - **FIX**(oidc_core): userChangesAfterInit — single init attachment, closed-controller guards ([#453](https://github.com/Bdaya-Dev/oidc/issues/453)). ([e239f8a3](https://github.com/Bdaya-Dev/oidc/commit/e239f8a3e9d1e81e27ec1c51f6398b55f9f5453e))
 - **FIX**: await futures returned inside try blocks (unawaited_return_in_try_block). ([452d6ee1](https://github.com/Bdaya-Dev/oidc/commit/452d6ee121674dee760f2d698f2a7d5565ad6600))
 - **FIX**(oidc_core): close mTLS phase 2 review gaps ([#386](https://github.com/Bdaya-Dev/oidc/issues/386)). ([85bc47c8](https://github.com/Bdaya-Dev/oidc/commit/85bc47c88bf9e294ed6c3f759f2979286b25489c))
 - **FIX**(oidc_core): don't retain userChangesAfterInit listeners until dispose ([#453](https://github.com/Bdaya-Dev/oidc/issues/453)). ([c0d8c48f](https://github.com/Bdaya-Dev/oidc/commit/c0d8c48f6422c2d746ead72db6c9063be30561bc))
 - **FIX**(oidc_core): require c_hash and at_hash on the hybrid front-channel id_token. ([7b3b2ec6](https://github.com/Bdaya-Dev/oidc/commit/7b3b2ec669cf21ef268d79ed55bc786c903e8be0))
 - **FEAT**(oidc_core): report the post-logout session check as OidcEndSessionConfirmationEvent. ([457e32c5](https://github.com/Bdaya-Dev/oidc/commit/457e32c53ea0b59ac293dd57dd5e5ae79016766a))
 - **FEAT**(oidc_core): mTLS transport, end-to-end alias routing and web guard ([#386](https://github.com/Bdaya-Dev/oidc/issues/386)). ([d3bd7213](https://github.com/Bdaya-Dev/oidc/commit/d3bd721399ddf579067791f12c536b2fb4022ad5))
 - **FEAT**(oidc_core): adopt and persist RFC 7592 credential rotation through the manager ([#385](https://github.com/Bdaya-Dev/oidc/issues/385)). ([0b6f57c1](https://github.com/Bdaya-Dev/oidc/commit/0b6f57c199bc3d8b76bf05845b5a0b13c1d9bcd8))
 - **FEAT**(oidc_core): add userChangesAfterInit() to tell "not initialized" from "signed out". ([29b09f77](https://github.com/Bdaya-Dev/oidc/commit/29b09f77f71e249f7de5a4b102014edb65f4f400))
 - **DOCS**(oidc_core): do not present `changed` as proof the OP logout worked. ([333d0a64](https://github.com/Bdaya-Dev/oidc/commit/333d0a645aa3d123b4e37d29cb4687f07a73e6be))
 - **DOCS**(oidc_core): document Azure AD B2C and Entra options for strict issuer validation. ([c9ca9cdd](https://github.com/Bdaya-Dev/oidc/commit/c9ca9cdd8c3cc73dd0b74608a8c2794e71393221))
 - **DOCS**(oidc_core): state the exact DCR carry-over set ([#385](https://github.com/Bdaya-Dev/oidc/issues/385)). ([9282adaa](https://github.com/Bdaya-Dev/oidc/commit/9282adaaf6d6716f24542f69228d8858b3d87b5d))
 - **DOCS**(oidc_core): align DCR dartdoc with manager-driven rotation ([#385](https://github.com/Bdaya-Dev/oidc/issues/385)). ([43b3eeba](https://github.com/Bdaya-Dev/oidc/commit/43b3eeba665e99af6bdf682ec305fe4fddcb5b3a))
 - **BREAKING** **FIX**(oidc_core): re-verify the restored session when a background discovery refresh is rejected. ([80381f47](https://github.com/Bdaya-Dev/oidc/commit/80381f476d6afc6571ece70acc5c249ece02ac22))
 - **BREAKING** **FIX**(oidc_core): never keep or use a rejected discovery document. ([14db08c2](https://github.com/Bdaya-Dev/oidc/commit/14db08c276595973011135b3beced8221c073d07))
 - **BREAKING** **FIX**(oidc_core): reject a discovery document whose issuer does not match. ([fab65a06](https://github.com/Bdaya-Dev/oidc/commit/fab65a069d2b4bd4ac8d41fc78e6c194702f32b4))
 - **BREAKING** **FIX**(oidc_core): judge id_token hash requiredness from the response's own tokens ([#466](https://github.com/Bdaya-Dev/oidc/issues/466)). ([88d922b6](https://github.com/Bdaya-Dev/oidc/commit/88d922b6b079a8327f7c3ae0fdd5040a38d85ad7))
 - **BREAKING** **FEAT**(oidc_core): OidcIdTokenValidationContext for flow-aware id_token validation. ([d5538e50](https://github.com/Bdaya-Dev/oidc/commit/d5538e50423f29fa545c5b8108a6724c069d7576))

#### `oidc_default_store` - `v2.0.0`

 - **FIX**: await futures returned inside try blocks (unawaited_return_in_try_block). ([452d6ee1](https://github.com/Bdaya-Dev/oidc/commit/452d6ee121674dee760f2d698f2a7d5565ad6600))
 - **BREAKING** **FEAT**(oidc_default_store): bump flutter_secure_storage to ^11 ([#451](https://github.com/Bdaya-Dev/oidc/issues/451)). ([166f394e](https://github.com/Bdaya-Dev/oidc/commit/166f394ed7d937f1098a558b92f325fc52043700))

#### `jose_plus` - `v1.0.1`

 - **FIX**(jose_plus): pass apu/apv to the ECDH-ES Concat KDF in build(). ([aa20db62](https://github.com/Bdaya-Dev/oidc/commit/aa20db62140e7a43cf60224f2a163515aa101314))

#### `oidc_loopback_listener` - `v1.1.1`

 - **FIX**(oidc_loopback_listener): never relay a POST; its body is the response. ([db4381a7](https://github.com/Bdaya-Dev/oidc/commit/db4381a70c2063ffacad25b49531ca894b8981f1))

#### `oidc_web_core` - `v1.2.1`

 - **FIX**(oidc_web_core): require event.source to match a monitor's own iframe ([#474](https://github.com/Bdaya-Dev/oidc/issues/474)). ([b4346936](https://github.com/Bdaya-Dev/oidc/commit/b4346936cc6df00a6902c471cb8a6eaaf722180e))
 - **FIX**(oidc_web_core): each session monitor owns its own iframe ([#474](https://github.com/Bdaya-Dev/oidc/issues/474)). ([4771e740](https://github.com/Bdaya-Dev/oidc/commit/4771e74092858963581a7d571a6d9a2075a6bb73))


## 2026-08-01

### Changes

---

Packages with breaking changes:

 - [`oidc` - `v4.0.0`](#oidc---v400)
 - [`oidc_android` - `v3.0.0`](#oidc_android---v300)
 - [`oidc_core` - `v3.0.0`](#oidc_core---v300)

Packages with other changes:

 - [`oidc_desktop` - `v1.1.0`](#oidc_desktop---v110)
 - [`oidc_loopback_listener` - `v1.1.0`](#oidc_loopback_listener---v110)
 - [`oidc_web_core` - `v1.2.0`](#oidc_web_core---v120)
 - [`oidc_cli` - `v1.0.3`](#oidc_cli---v103)
 - [`oidc_default_store` - `v1.1.2`](#oidc_default_store---v112)
 - [`oidc_darwin` - `v1.1.2`](#oidc_darwin---v112)
 - [`oidc_linux` - `v1.0.3`](#oidc_linux---v103)
 - [`oidc_platform_interface` - `v1.0.3`](#oidc_platform_interface---v103)
 - [`oidc_web` - `v1.0.3`](#oidc_web---v103)
 - [`oidc_windows` - `v1.0.3`](#oidc_windows---v103)

Packages with dependency updates only:

> Packages listed below depend on other packages in this workspace that have had changes. Their versions have been incremented to bump the minimum dependency versions of the packages they depend upon in this project.

 - `oidc_cli` - `v1.0.3`
 - `oidc_default_store` - `v1.1.2`
 - `oidc_darwin` - `v1.1.2`
 - `oidc_linux` - `v1.0.3`
 - `oidc_platform_interface` - `v1.0.3`
 - `oidc_web` - `v1.0.3`
 - `oidc_windows` - `v1.0.3`

---

#### `oidc` - `v4.0.0`

 - **FIX**(example): keep the front-channel logout URI off Uri.base on native. ([be8a8968](https://github.com/Bdaya-Dev/oidc/commit/be8a896893bb78efcf7c9929368c2218a8d7e330))
 - **FIX**(example): serve the web RP at a conformant https origin. ([e62500b0](https://github.com/Bdaya-Dev/oidc/commit/e62500b06442ddd2bda20c934d4c1843aedaf3c3))
 - **FIX**(example): size the web per-test cap to the workload, not the reverse. ([932fb6ca](https://github.com/Bdaya-Dev/oidc/commit/932fb6caa9619af24ed37caf3ef31290b7a8eb57))
 - **FIX**(example): web loses Hybrid/Implicit to a timeout budget, not a fragment bug. ([624a502e](https://github.com/Bdaya-Dev/oidc/commit/624a502e04ceae7ac26ec05f3d523fe1a870bd7a))
 - **FIX**(example): gate Dynamic RP, which needs an RP-hosted request_uri. ([dda2caea](https://github.com/Bdaya-Dev/oidc/commit/dda2caea01f3a7e3bf89ac9c97a066aa72759bf1))
 - **FIX**(example): gate the logout profiles the suite cannot run, and count logouts. ([bfa48dbd](https://github.com/Bdaya-Dev/oidc/commit/bfa48dbdfeac73da6ab9a46840fe3ce86761287b))
 - **FIX**(example): let the suite supply Dynamic RP's module variant. ([05b0c847](https://github.com/Bdaya-Dev/oidc/commit/05b0c84730d198fd7795692d4e38165733190a06))
 - **FIX**(example): resolve WebFinger after setup, and dump the plan on a 500. ([3406f070](https://github.com/Bdaya-Dev/oidc/commit/3406f0705e73bc6afe8d4be553d483259d8ab0f8))
 - **FIX**(oidc_android): forward Map-valued raw intent extras instead of dropping them. ([7ffda6a7](https://github.com/Bdaya-Dev/oidc/commit/7ffda6a74f07aeaba3a077a1d879a615b3dfbe77))
 - **FEAT**(oidc_core): manager-level dynamic client registration (RFC 7591). ([fe4b4c4e](https://github.com/Bdaya-Dev/oidc/commit/fe4b4c4e30b1c97db06407dc32f7d4b1106e21ca))
 - **FEAT**(oidc_core): implement WebFinger issuer discovery (OIDC Discovery §2, RFC 7033). ([213657b8](https://github.com/Bdaya-Dev/oidc/commit/213657b8dad13d62a1c58d069c801cf26b995439))
 - **FEAT**(oidc_core,oidc_web_core): bound the interactive web flow with flowTimeoutSeconds. ([7282efa0](https://github.com/Bdaya-Dev/oidc/commit/7282efa09d406fa3eb012688fbbc091836d8ba2e))
 - **BREAKING** **FIX**(oidc_core): the REGISTERED token_endpoint_auth_method wins over the caller's. ([262bdfd4](https://github.com/Bdaya-Dev/oidc/commit/262bdfd4f0c1fac0f29c65be23bb3c061adb8310))
 - **BREAKING** **FIX**(oidc_android): report the options the Auth Tab path cannot apply. ([8b7226ce](https://github.com/Bdaya-Dev/oidc/commit/8b7226ced748e953e8b3ea95ba3c711d8976dd8d))

#### `oidc_android` - `v3.0.0`

 - **FIX**(oidc_web_core): surface the flow timeout as OidcException, not TimeoutException. ([be6a5316](https://github.com/Bdaya-Dev/oidc/commit/be6a5316df6cc83ee90807c4f88f4d37d5cd144d))
 - **FIX**(oidc_android): forward Map-valued raw intent extras instead of dropping them. ([7ffda6a7](https://github.com/Bdaya-Dev/oidc/commit/7ffda6a74f07aeaba3a077a1d879a615b3dfbe77))
 - **FIX**(oidc_android): dismiss the Custom Tab after the intent-filter redirect. ([34a83693](https://github.com/Bdaya-Dev/oidc/commit/34a836933563e3fe37dc7121b87272676554a331))
 - **DOCS**(test): state the wiring guard's single-layer scope. ([e25e04b8](https://github.com/Bdaya-Dev/oidc/commit/e25e04b89711cd526919f73ed7c9a8faf5c386cb))
 - **BREAKING** **FIX**(oidc_android): report the options the Auth Tab path cannot apply. ([8b7226ce](https://github.com/Bdaya-Dev/oidc/commit/8b7226ced748e953e8b3ea95ba3c711d8976dd8d))
 - **BREAKING** **FIX**(oidc_android): apply the documented Custom Tabs options natively. ([9e83a10b](https://github.com/Bdaya-Dev/oidc/commit/9e83a10ba732611ec4ef9d11c8cbe3a68ca8a7b9))

#### `oidc_core` - `v3.0.0`

 - **FIX**(oidc_core): allow valid multi-audience ID tokens by default ([#441](https://github.com/Bdaya-Dev/oidc/issues/441)). ([f50cd755](https://github.com/Bdaya-Dev/oidc/commit/f50cd7551c5827f84368ed59f159d30c217948ec))
 - **FIX**(oidc_core): log offline userinfo failures as WARNING, not SEVERE ([#440](https://github.com/Bdaya-Dev/oidc/issues/440)). ([c3b01b73](https://github.com/Bdaya-Dev/oidc/commit/c3b01b73f78737eaa57e819cb86682dd94133819))
 - **FIX**(oidc_core): reject `code`-only in loginHybridFlow, and stop overclaiming front-channel safety. ([cedaf1af](https://github.com/Bdaya-Dev/oidc/commit/cedaf1af4de3ac496b7286fb791600e500120e62))
 - **FEAT**(oidc_core): manager-level dynamic client registration (RFC 7591). ([fe4b4c4e](https://github.com/Bdaya-Dev/oidc/commit/fe4b4c4e30b1c97db06407dc32f7d4b1106e21ca))
 - **FEAT**(oidc_core): implement WebFinger issuer discovery (OIDC Discovery §2, RFC 7033). ([213657b8](https://github.com/Bdaya-Dev/oidc/commit/213657b8dad13d62a1c58d069c801cf26b995439))
 - **FEAT**(oidc_core): add loginHybridFlow (OIDC Core §3.3). ([9afa3159](https://github.com/Bdaya-Dev/oidc/commit/9afa31591756c97b54527b7edcd2b094e0273c42))
 - **FEAT**(oidc_core,oidc_web_core): bound the interactive web flow with flowTimeoutSeconds. ([7282efa0](https://github.com/Bdaya-Dev/oidc/commit/7282efa09d406fa3eb012688fbbc091836d8ba2e))
 - **BREAKING** **FIX**(oidc_core): never take the PKCE code_verifier from the authorization response ([#404](https://github.com/Bdaya-Dev/oidc/issues/404)). ([9a6006e0](https://github.com/Bdaya-Dev/oidc/commit/9a6006e089d49deaa79e73218a7c757dd2ed1a88))
 - **BREAKING** **FIX**(oidc_core): drop the legacy in-payload code_verifier fallback ([#404](https://github.com/Bdaya-Dev/oidc/issues/404)). ([a0c991c5](https://github.com/Bdaya-Dev/oidc/commit/a0c991c56684fa48469487728516bfad38fbb681))
 - **BREAKING** **FIX**(oidc_core): the REGISTERED token_endpoint_auth_method wins over the caller's. ([262bdfd4](https://github.com/Bdaya-Dev/oidc/commit/262bdfd4f0c1fac0f29c65be23bb3c061adb8310))
 - **BREAKING** **FIX**(oidc_android): report the options the Auth Tab path cannot apply. ([8b7226ce](https://github.com/Bdaya-Dev/oidc/commit/8b7226ced748e953e8b3ea95ba3c711d8976dd8d))

#### `oidc_desktop` - `v1.1.0`

 - **FEAT**(oidc_loopback_listener): capture form_post bodies and fragments. ([3bc512c3](https://github.com/Bdaya-Dev/oidc/commit/3bc512c3b0fa9377635083707ecc5d7f7886fdea))

#### `oidc_loopback_listener` - `v1.1.0`

 - **FEAT**(oidc_loopback_listener): capture form_post bodies and fragments. ([3bc512c3](https://github.com/Bdaya-Dev/oidc/commit/3bc512c3b0fa9377635083707ecc5d7f7886fdea))

#### `oidc_web_core` - `v1.2.0`

 - **FIX**(oidc_web_core): say what the auth window did when a flow times out. ([63532065](https://github.com/Bdaya-Dev/oidc/commit/635320654250d2338fde2cade4ea93b88f7fbb5a))
 - **FIX**(example): web loses Hybrid/Implicit to a timeout budget, not a fragment bug. ([624a502e](https://github.com/Bdaya-Dev/oidc/commit/624a502e04ceae7ac26ec05f3d523fe1a870bd7a))
 - **FIX**(oidc_web_core): surface the flow timeout as OidcException, not TimeoutException. ([be6a5316](https://github.com/Bdaya-Dev/oidc/commit/be6a5316df6cc83ee90807c4f88f4d37d5cd144d))
 - **FEAT**(oidc_core,oidc_web_core): bound the interactive web flow with flowTimeoutSeconds. ([7282efa0](https://github.com/Bdaya-Dev/oidc/commit/7282efa09d406fa3eb012688fbbc091836d8ba2e))


## 2026-07-26

### Changes

---

Packages with breaking changes:

 - There are no breaking changes in this release.

Packages with other changes:

 - [`oidc_android` - `v2.0.1`](#oidc_android---v201)
 - [`oidc` - `v3.0.1`](#oidc---v301)

Packages with dependency updates only:

> Packages listed below depend on other packages in this workspace that have had changes. Their versions have been incremented to bump the minimum dependency versions of the packages they depend upon in this project.

 - `oidc` - `v3.0.1`

---

#### `oidc_android` - `v2.0.1`

 - **DOCS**(oidc_android): state the minSdk 23 requirement, and stop instructing 21 ([#427](https://github.com/Bdaya-Dev/oidc/issues/427)). ([1f210d0a](https://github.com/Bdaya-Dev/oidc/commit/1f210d0a36843dd0aa5080be499ecbafa0347c35))


## 2026-07-25

### Changes

---

Packages with breaking changes:

 - [`oidc` - `v3.0.0`](#oidc---v300)
 - [`oidc_android` - `v2.0.0`](#oidc_android---v200)

Packages with other changes:

 - [`oidc_core` - `v2.1.0`](#oidc_core---v210)
 - [`oidc_cli` - `v1.0.2`](#oidc_cli---v102)
 - [`oidc_default_store` - `v1.1.1`](#oidc_default_store---v111)
 - [`oidc_desktop` - `v1.0.2`](#oidc_desktop---v102)
 - [`oidc_darwin` - `v1.1.1`](#oidc_darwin---v111)
 - [`oidc_linux` - `v1.0.2`](#oidc_linux---v102)
 - [`oidc_platform_interface` - `v1.0.2`](#oidc_platform_interface---v102)
 - [`oidc_web` - `v1.0.2`](#oidc_web---v102)
 - [`oidc_web_core` - `v1.1.1`](#oidc_web_core---v111)
 - [`oidc_windows` - `v1.0.2`](#oidc_windows---v102)

Packages with dependency updates only:

> Packages listed below depend on other packages in this workspace that have had changes. Their versions have been incremented to bump the minimum dependency versions of the packages they depend upon in this project.

 - `oidc_cli` - `v1.0.2`
 - `oidc_default_store` - `v1.1.1`
 - `oidc_desktop` - `v1.0.2`
 - `oidc_darwin` - `v1.1.1`
 - `oidc_linux` - `v1.0.2`
 - `oidc_platform_interface` - `v1.0.2`
 - `oidc_web` - `v1.0.2`
 - `oidc_web_core` - `v1.1.1`
 - `oidc_windows` - `v1.0.2`

---

#### `oidc` - `v3.0.0`

 - **BREAKING** **FIX**(oidc_android): restore the redirect receiver as a fallback capture path ([#418](https://github.com/Bdaya-Dev/oidc/issues/418)) ([#419](https://github.com/Bdaya-Dev/oidc/issues/419)). ([8df8bc61](https://github.com/Bdaya-Dev/oidc/commit/8df8bc617fb91347eac9f32fcffb7ec88f95328a))

#### `oidc_android` - `v2.0.0`

 - **BREAKING** **FIX**(oidc_android): restore the redirect receiver as a fallback capture path ([#418](https://github.com/Bdaya-Dev/oidc/issues/418)) ([#419](https://github.com/Bdaya-Dev/oidc/issues/419)). ([8df8bc61](https://github.com/Bdaya-Dev/oidc/commit/8df8bc617fb91347eac9f32fcffb7ec88f95328a))

#### `oidc_core` - `v2.1.0`

 - **FEAT**(oidc_core): silent-acquisition API at the manager/app boundary ([#421](https://github.com/Bdaya-Dev/oidc/issues/421), [#422](https://github.com/Bdaya-Dev/oidc/issues/422), [#423](https://github.com/Bdaya-Dev/oidc/issues/423), [#424](https://github.com/Bdaya-Dev/oidc/issues/424)) ([#425](https://github.com/Bdaya-Dev/oidc/issues/425)). ([97ac60e6](https://github.com/Bdaya-Dev/oidc/commit/97ac60e697ef3f82dfec32e6d1a3b143440a61b9))


## 2026-07-14

### Changes

---

Packages with breaking changes:

 - [`oidc` - `v2.0.0`](#oidc---v200)
 - [`oidc_core` - `v2.0.0`](#oidc_core---v200)

Packages with other changes:

 - [`oidc_cli` - `v1.0.1`](#oidc_cli---v101)
 - [`oidc_darwin` - `v1.1.0`](#oidc_darwin---v110)
 - [`oidc_default_store` - `v1.1.0`](#oidc_default_store---v110)
 - [`oidc_web_core` - `v1.1.0`](#oidc_web_core---v110)
 - [`oidc_android` - `v1.0.1`](#oidc_android---v101)
 - [`oidc_desktop` - `v1.0.1`](#oidc_desktop---v101)
 - [`oidc_linux` - `v1.0.1`](#oidc_linux---v101)
 - [`oidc_platform_interface` - `v1.0.1`](#oidc_platform_interface---v101)
 - [`oidc_web` - `v1.0.1`](#oidc_web---v101)
 - [`oidc_windows` - `v1.0.1`](#oidc_windows---v101)

Packages with dependency updates only:

> Packages listed below depend on other packages in this workspace that have had changes. Their versions have been incremented to bump the minimum dependency versions of the packages they depend upon in this project.

 - `oidc_android` - `v1.0.1`
 - `oidc_desktop` - `v1.0.1`
 - `oidc_linux` - `v1.0.1`
 - `oidc_platform_interface` - `v1.0.1`
 - `oidc_web` - `v1.0.1`
 - `oidc_windows` - `v1.0.1`

---

#### `oidc` - `v2.0.0`

 - **FEAT**(oidc_web_core): status-driven redirect.html + app-ack wire ([#116](https://github.com/Bdaya-Dev/oidc/issues/116), [#227](https://github.com/Bdaya-Dev/oidc/issues/227), [#256](https://github.com/Bdaya-Dev/oidc/issues/256)) ([#397](https://github.com/Bdaya-Dev/oidc/issues/397)). ([3ea11929](https://github.com/Bdaya-Dev/oidc/commit/3ea119290f1007d62b9ecb8ffcaeb3a771f7df9f))
 - **FEAT**(oidc_core): emit OidcTokenRefreshFailedEvent on refresh failures; clamp the expiring-refire loop ([#392](https://github.com/Bdaya-Dev/oidc/issues/392)). ([0b581dff](https://github.com/Bdaya-Dev/oidc/commit/0b581dffcc9761d9ee112aa0df6856a610c10ac5))
 - **BREAKING** **FEAT**(oidc_core): cache-first init as the new default, discovery TTL cache, loaded-token validity controls ([#399](https://github.com/Bdaya-Dev/oidc/issues/399)). ([de3e2287](https://github.com/Bdaya-Dev/oidc/commit/de3e2287ec0649562e3df426f42a628168417378))

#### `oidc_core` - `v2.0.0`

 - **FIX**(oidc_core): protect the PKCE code_verifier at rest ([#324](https://github.com/Bdaya-Dev/oidc/issues/324) item 20) ([#402](https://github.com/Bdaya-Dev/oidc/issues/402)). ([32f4cbb3](https://github.com/Bdaya-Dev/oidc/commit/32f4cbb341e154d12ae687c6b2a8b23565779a20))
 - **FIX**(oidc_core): route deleteClientConfiguration through typed error parsing ([#400](https://github.com/Bdaya-Dev/oidc/issues/400)). ([bd250ff5](https://github.com/Bdaya-Dev/oidc/commit/bd250ff58c3cd13a5bee5b2377edaf017b60c04a))
 - **FIX**(oidc_core): honor expectedIssuer in validateUser (Entra multi-tenant) ([#389](https://github.com/Bdaya-Dev/oidc/issues/389)). ([4abc4e74](https://github.com/Bdaya-Dev/oidc/commit/4abc4e74282968cdf51ccccedfe99bff8f678e86))
 - **FIX**(oidc_core): send dpop_jkt on the direct authorization request ([#324](https://github.com/Bdaya-Dev/oidc/issues/324)) ([#391](https://github.com/Bdaya-Dev/oidc/issues/391)). ([c5e7420a](https://github.com/Bdaya-Dev/oidc/commit/c5e7420a1db47bd00217e5f9426666cc965c8b4f))
 - **FEAT**(oidc_core): mTLS RFC 8705 phase 1 core surface ([#386](https://github.com/Bdaya-Dev/oidc/issues/386)) ([#412](https://github.com/Bdaya-Dev/oidc/issues/412)). ([f9b1446b](https://github.com/Bdaya-Dev/oidc/commit/f9b1446b693f86666a64c190fe6a0d2ae9b7cf72))
 - **FEAT**(oidc_core): DCR integration helpers ([#385](https://github.com/Bdaya-Dev/oidc/issues/385)) ([#413](https://github.com/Bdaya-Dev/oidc/issues/413)). ([c07e881a](https://github.com/Bdaya-Dev/oidc/commit/c07e881a01a069a927e0cfab2c3ce70c4f0ebd42))
 - **FEAT**(oidc_core): react to a UserInfo 401 during session resume ([#302](https://github.com/Bdaya-Dev/oidc/issues/302)) ([#403](https://github.com/Bdaya-Dev/oidc/issues/403)). ([933e0ed7](https://github.com/Bdaya-Dev/oidc/commit/933e0ed7fd67d341cbf8a5ef43f23ba6de1c206b))
 - **FEAT**(oidc_darwin): add macOS loopback system-browser navigation mode ([#124](https://github.com/Bdaya-Dev/oidc/issues/124)) ([#398](https://github.com/Bdaya-Dev/oidc/issues/398)). ([a8d758f7](https://github.com/Bdaya-Dev/oidc/commit/a8d758f74fd86b93e74fabe6c561235ca4ee3343))
 - **FEAT**(oidc_core): emit OidcTokenRefreshFailedEvent on refresh failures; clamp the expiring-refire loop ([#392](https://github.com/Bdaya-Dev/oidc/issues/392)). ([0b581dff](https://github.com/Bdaya-Dev/oidc/commit/0b581dffcc9761d9ee112aa0df6856a610c10ac5))
 - **BREAKING** **FEAT**(oidc_core): cache-first init as the new default, discovery TTL cache, loaded-token validity controls ([#399](https://github.com/Bdaya-Dev/oidc/issues/399)). ([de3e2287](https://github.com/Bdaya-Dev/oidc/commit/de3e2287ec0649562e3df426f42a628168417378))

#### `oidc_cli` - `v1.0.1`

 - **FIX**(oidc_cli): bound the interactive loopback wait with flowTimeoutSeconds ([#369](https://github.com/Bdaya-Dev/oidc/issues/369)) ([#388](https://github.com/Bdaya-Dev/oidc/issues/388)). ([5e9cf93a](https://github.com/Bdaya-Dev/oidc/commit/5e9cf93a5062cd875096ff232eb64c4d3a42ac05))

#### `oidc_darwin` - `v1.1.0`

 - **FEAT**(oidc_darwin): add macOS loopback system-browser navigation mode ([#124](https://github.com/Bdaya-Dev/oidc/issues/124)) ([#398](https://github.com/Bdaya-Dev/oidc/issues/398)). ([a8d758f7](https://github.com/Bdaya-Dev/oidc/commit/a8d758f74fd86b93e74fabe6c561235ca4ee3343))

#### `oidc_default_store` - `v1.1.0`

 - **FEAT**(oidc_default_store): support the new SharedPreferencesAsync API ([#301](https://github.com/Bdaya-Dev/oidc/issues/301)) ([#390](https://github.com/Bdaya-Dev/oidc/issues/390)). ([0045f623](https://github.com/Bdaya-Dev/oidc/commit/0045f6231cd5e5267520c69342f89e420241fffe))

#### `oidc_web_core` - `v1.1.0`

 - **FIX**(oidc_core): protect the PKCE code_verifier at rest ([#324](https://github.com/Bdaya-Dev/oidc/issues/324) item 20) ([#402](https://github.com/Bdaya-Dev/oidc/issues/402)). ([32f4cbb3](https://github.com/Bdaya-Dev/oidc/commit/32f4cbb341e154d12ae687c6b2a8b23565779a20))
 - **FEAT**(oidc_web_core): status-driven redirect.html + app-ack wire ([#116](https://github.com/Bdaya-Dev/oidc/issues/116), [#227](https://github.com/Bdaya-Dev/oidc/issues/227), [#256](https://github.com/Bdaya-Dev/oidc/issues/256)) ([#397](https://github.com/Bdaya-Dev/oidc/issues/397)). ([3ea11929](https://github.com/Bdaya-Dev/oidc/commit/3ea119290f1007d62b9ecb8ffcaeb3a771f7df9f))


## 2026-07-13

### Changes

---

Packages with breaking changes:

 - [`crypto_keys_plus` - `v1.0.0`](#crypto_keys_plus---v100)
 - [`x509_plus` - `v1.0.0`](#x509_plus---v100)
 - [`jose_plus` - `v1.0.0`](#jose_plus---v100)
 - [`oidc` - `v1.0.0`](#oidc---v100)
 - [`oidc_android` - `v1.0.0`](#oidc_android---v100)
 - [`oidc_cli` - `v1.0.0`](#oidc_cli---v100)
 - [`oidc_core` - `v1.0.0`](#oidc_core---v100)
 - [`oidc_darwin` - `v1.0.0`](#oidc_darwin---v100)
 - [`oidc_desktop` - `v1.0.0`](#oidc_desktop---v100)
 - [`oidc_platform_interface` - `v1.0.0`](#oidc_platform_interface---v100)
 - [`oidc_web_core` - `v1.0.0`](#oidc_web_core---v100)

Packages with other changes:

 - [`oidc_default_store` - `v1.0.0`](#oidc_default_store---v100)
 - [`oidc_linux` - `v1.0.0`](#oidc_linux---v100)
 - [`oidc_loopback_listener` - `v1.0.0`](#oidc_loopback_listener---v100)
 - [`oidc_web` - `v1.0.0`](#oidc_web---v100)
 - [`oidc_windows` - `v1.0.0`](#oidc_windows---v100)

---

#### `crypto_keys_plus` - `v1.0.0`

 - **FIX**: resolve all four library bugs; drive honest unit coverage to ~95% ([#368](https://github.com/Bdaya-Dev/oidc/issues/368)). ([c86bee17](https://github.com/Bdaya-Dev/oidc/commit/c86bee17189a0a70fee947c685e91a55062b1d35))
 - **FIX**(crypto_keys_plus): resolve pub.dev publish dry-run warnings. ([5bee9a89](https://github.com/Bdaya-Dev/oidc/commit/5bee9a8954e4fc5412f20db826aa7fe053eebabb))
 - **FEAT**(crypto): RSASSA-PSS (PS256/384/512) + EdDSA/Ed25519. ([6c5c6741](https://github.com/Bdaya-Dev/oidc/commit/6c5c674149fe0504207c95aefbda7fedfca72ae9))
 - **BREAKING** **FEAT**: consolidate jose_plus, crypto_keys_plus, x509_plus into the workspace. ([3fffc6cd](https://github.com/Bdaya-Dev/oidc/commit/3fffc6cd51f2abb0ead643acc2ec4d5741fac8e5))

#### `x509_plus` - `v1.0.0`

 - **FIX**: resolve all four library bugs; drive honest unit coverage to ~95% ([#368](https://github.com/Bdaya-Dev/oidc/issues/368)). ([c86bee17](https://github.com/Bdaya-Dev/oidc/commit/c86bee17189a0a70fee947c685e91a55062b1d35))
 - **FIX**(ci): stop swallowing web test failures; pin dart:io fixture tests to vm ([#363](https://github.com/Bdaya-Dev/oidc/issues/363)). ([6102d835](https://github.com/Bdaya-Dev/oidc/commit/6102d8353b0d330f888ea8b8e9b4c52937be2236))
 - **FIX**(release): add package-name entrypoints for jose_plus and x509_plus. ([4bbcb7f3](https://github.com/Bdaya-Dev/oidc/commit/4bbcb7f3df69cf393be29bd5997f49c15add7ff4))
 - **BREAKING** **FEAT**: consolidate jose_plus, crypto_keys_plus, x509_plus into the workspace. ([3fffc6cd](https://github.com/Bdaya-Dev/oidc/commit/3fffc6cd51f2abb0ead643acc2ec4d5741fac8e5))

#### `jose_plus` - `v1.0.0`

 - **FIX**: resolve all four library bugs; drive honest unit coverage to ~95% ([#368](https://github.com/Bdaya-Dev/oidc/issues/368)). ([c86bee17](https://github.com/Bdaya-Dev/oidc/commit/c86bee17189a0a70fee947c685e91a55062b1d35))
 - **FIX**(ci): stop swallowing web test failures; pin dart:io fixture tests to vm ([#363](https://github.com/Bdaya-Dev/oidc/issues/363)). ([6102d835](https://github.com/Bdaya-Dev/oidc/commit/6102d8353b0d330f888ea8b8e9b4c52937be2236))
 - **FIX**(release): add package-name entrypoints for jose_plus and x509_plus. ([4bbcb7f3](https://github.com/Bdaya-Dev/oidc/commit/4bbcb7f3df69cf393be29bd5997f49c15add7ff4))
 - **FIX**(jose_plus): normalize crypto_keys_plus/x509_plus constraints to caret syntax. ([d0a1d55d](https://github.com/Bdaya-Dev/oidc/commit/d0a1d55da2507e2f12b1244dcedaa1481fad1aed))
 - **FEAT**(crypto): RSASSA-PSS (PS256/384/512) + EdDSA/Ed25519. ([6c5c6741](https://github.com/Bdaya-Dev/oidc/commit/6c5c674149fe0504207c95aefbda7fedfca72ae9))
 - **BREAKING** **FEAT**: consolidate jose_plus, crypto_keys_plus, x509_plus into the workspace. ([3fffc6cd](https://github.com/Bdaya-Dev/oidc/commit/3fffc6cd51f2abb0ead643acc2ec4d5741fac8e5))

#### `oidc` - `v1.0.0`

 - **FIX**: resolve all four library bugs; drive honest unit coverage to ~95% ([#368](https://github.com/Bdaya-Dev/oidc/issues/368)). ([c86bee17](https://github.com/Bdaya-Dev/oidc/commit/c86bee17189a0a70fee947c685e91a55062b1d35))
 - **FIX**(oidc_darwin): implement flowTimeoutSeconds for the Apple ASWebAuthenticationSession flow. ([482f0186](https://github.com/Bdaya-Dev/oidc/commit/482f0186b8cdb37d309118de187e1c8496555d9a))
 - **FIX**(example): add patrol RunnerUITests UI-testing target for iOS. ([21b740f6](https://github.com/Bdaya-Dev/oidc/commit/21b740f645be41a0792299660d2a96db26fb378a))
 - **FIX**(example): wrap patrol conformance placeholder with SharedValue.wrapApp. ([831df91c](https://github.com/Bdaya-Dev/oidc/commit/831df91c7f041a96af10bf1c80ef92f49d45a2c8))
 - **FIX**(example): use FlutterFragmentActivity for Auth Tab (ComponentActivity). ([e6e9be47](https://github.com/Bdaya-Dev/oidc/commit/e6e9be47683d80897a6dce6f92433408c89155f4))
 - **FIX**: pre-v1 correctness — certification claim, license, Android queries, honest native option docs. ([3b8ef447](https://github.com/Bdaya-Dev/oidc/commit/3b8ef447f2a1c0af68ec6711c77d435531fb827f))
 - **FIX**(spm,native): SwiftPM layout migration + conformance fixes; fix Android build. ([47f7bd25](https://github.com/Bdaya-Dev/oidc/commit/47f7bd25feb5d4b7a2e3db67165a44ecdf4dae29))
 - **FIX**(native): harden iOS threading, simplify Android redirect to one-line setup. ([a7553f32](https://github.com/Bdaya-Dev/oidc/commit/a7553f326c1d67ac2bd057b0864688d73df24661))
 - **FIX**: handle refresh responses without id_token. ([4af363be](https://github.com/Bdaya-Dev/oidc/commit/4af363bed630d18394b28af1664f334aca3df8d9))
 - **FEAT**(observability): native browser events via the existing OidcEvent stream (Phase 3). ([91d1f5bd](https://github.com/Bdaya-Dev/oidc/commit/91d1f5bdfa1526aec170474181ec71ad1bf38c59))
 - **BREAKING** **REFACTOR**: remove rxdart; adopt bdaya_shared_value ^5.0.0. ([0d65d7fd](https://github.com/Bdaya-Dev/oidc/commit/0d65d7fde062e2db7ffbdd31a47735c59954045a))
 - **BREAKING** **FEAT**(oidc_core): remove the strictJwtVerification fail-open opt-out. ([ee2146f9](https://github.com/Bdaya-Dev/oidc/commit/ee2146f9fa966c352a7c751673550bdcb5e7c0a5))
 - **BREAKING** **FEAT**(oidc_android): switch to Auth Tab only, remove Custom Tabs path. ([05bf0181](https://github.com/Bdaya-Dev/oidc/commit/05bf01811e299c472d49efb303fb657c939f0bd4))
 - **BREAKING** **FEAT**(oidc_android): add flowTimeoutSeconds to fix headless CI hang. ([01c844f5](https://github.com/Bdaya-Dev/oidc/commit/01c844f5bd98a3d983b9e50f9fa2192ed7013e50))
 - **BREAKING** **FEAT**: merge oidc_ios + oidc_macos into a unified oidc_darwin plugin. ([db73858e](https://github.com/Bdaya-Dev/oidc/commit/db73858e71b3b869326867b05b9d1ead3629acb9))
 - **BREAKING** **FEAT**(options): redesign native options API (v1 clean break, no AppAuth framing). ([a78954fe](https://github.com/Bdaya-Dev/oidc/commit/a78954feb4c4c6dfb0abc15f7e0a308be74d4e95))
 - **BREAKING** **FEAT**(oidc_macos): first-party ASWebAuthenticationSession; drop flutter_appauth. ([dc13f411](https://github.com/Bdaya-Dev/oidc/commit/dc13f411a3bfca4572a0f0e8fea2705365314d3c))
 - **BREAKING** **FEAT**: consolidate jose_plus, crypto_keys_plus, x509_plus into the workspace. ([3fffc6cd](https://github.com/Bdaya-Dev/oidc/commit/3fffc6cd51f2abb0ead643acc2ec4d5741fac8e5))
 - **BREAKING** **CHORE**: v1 dependency upgrade + drop the pigeon global-tool wrapper. ([45b62a3e](https://github.com/Bdaya-Dev/oidc/commit/45b62a3ef3f5b42cfb590111c9e37e144bbc11b0))

#### `oidc_android` - `v1.0.0`

 - **FIX**: resolve all four library bugs; drive honest unit coverage to ~95% ([#368](https://github.com/Bdaya-Dev/oidc/issues/368)). ([c86bee17](https://github.com/Bdaya-Dev/oidc/commit/c86bee17189a0a70fee947c685e91a55062b1d35))
 - **FIX**(example): use FlutterFragmentActivity for Auth Tab (ComponentActivity). ([e6e9be47](https://github.com/Bdaya-Dev/oidc/commit/e6e9be47683d80897a6dce6f92433408c89155f4))
 - **FIX**(oidc_android): remove duplicate mainHandler declaration. ([ae0f70c2](https://github.com/Bdaya-Dev/oidc/commit/ae0f70c20b4c011f35365be44673713622eeacc9))
 - **FIX**(oidc_android): use flowId self-check instead of Handler.removeCallbacks. ([c8f585a3](https://github.com/Bdaya-Dev/oidc/commit/c8f585a36912af3ef379fdb88eb046035b8d22dd))
 - **FIX**: pre-v1 correctness — certification claim, license, Android queries, honest native option docs. ([3b8ef447](https://github.com/Bdaya-Dev/oidc/commit/3b8ef447f2a1c0af68ec6711c77d435531fb827f))
 - **FIX**(native): harden iOS threading, simplify Android redirect to one-line setup. ([a7553f32](https://github.com/Bdaya-Dev/oidc/commit/a7553f326c1d67ac2bd057b0864688d73df24661))
 - **FEAT**(android): Auth Tab redirect-capture path (Phase 4, opt-in). ([0b80aaf2](https://github.com/Bdaya-Dev/oidc/commit/0b80aaf2a253f31f7b4fee62e91a0f10fdd1fa25))
 - **FEAT**(observability): native browser events via the existing OidcEvent stream (Phase 3). ([91d1f5bd](https://github.com/Bdaya-Dev/oidc/commit/91d1f5bdfa1526aec170474181ec71ad1bf38c59))
 - **FEAT**(android): apply typed Custom Tabs options natively (Phase 1). ([10e903eb](https://github.com/Bdaya-Dev/oidc/commit/10e903ebcbdb7fa8cb33c7f2f4d30b58db26d33e))
 - **BREAKING** **REFACTOR**: remove rxdart; adopt bdaya_shared_value ^5.0.0. ([0d65d7fd](https://github.com/Bdaya-Dev/oidc/commit/0d65d7fde062e2db7ffbdd31a47735c59954045a))
 - **BREAKING** **FEAT**(oidc_android): switch to Auth Tab only, remove Custom Tabs path. ([05bf0181](https://github.com/Bdaya-Dev/oidc/commit/05bf01811e299c472d49efb303fb657c939f0bd4))
 - **BREAKING** **FEAT**(oidc_android): add flowTimeoutSeconds to fix headless CI hang. ([01c844f5](https://github.com/Bdaya-Dev/oidc/commit/01c844f5bd98a3d983b9e50f9fa2192ed7013e50))
 - **BREAKING** **FEAT**: merge oidc_ios + oidc_macos into a unified oidc_darwin plugin. ([db73858e](https://github.com/Bdaya-Dev/oidc/commit/db73858e71b3b869326867b05b9d1ead3629acb9))
 - **BREAKING** **FEAT**(native): migrate native transport to Pigeon + automate codegen. ([fc7606f3](https://github.com/Bdaya-Dev/oidc/commit/fc7606f3329cc493281a438ff76482436b018709))
 - **BREAKING** **FEAT**(oidc_android): replace flutter_appauth with first-party Custom Tabs auth. ([ddd64296](https://github.com/Bdaya-Dev/oidc/commit/ddd642968ca95cc57f0745d3ec59b5d9bc3c290f))

#### `oidc_cli` - `v1.0.0`

 - **FIX**: resolve all four library bugs; drive honest unit coverage to ~95% ([#368](https://github.com/Bdaya-Dev/oidc/issues/368)). ([c86bee17](https://github.com/Bdaya-Dev/oidc/commit/c86bee17189a0a70fee947c685e91a55062b1d35))
 - **FEAT**(storage): harden token storage at rest (RFC 9700 §4.9.3). ([76111b4a](https://github.com/Bdaya-Dev/oidc/commit/76111b4a1022a140c0b510e088becaed54835c0f))
 - **BREAKING** **CHORE**: v1 dependency upgrade + drop the pigeon global-tool wrapper. ([45b62a3e](https://github.com/Bdaya-Dev/oidc/commit/45b62a3ef3f5b42cfb590111c9e37e144bbc11b0))

#### `oidc_core` - `v1.0.0`

 - **FIX**(oidc_core): also ungate AUTO refresh-on-expiry from grant_types_supported ([#324](https://github.com/Bdaya-Dev/oidc/issues/324)). ([7e543b98](https://github.com/Bdaya-Dev/oidc/commit/7e543b98262334b17ebadce8c5761a6170a86025))
 - **FIX**: update packages/oidc_core/lib/src/managers/user_manager_base.dart. ([d62828c0](https://github.com/Bdaya-Dev/oidc/commit/d62828c06efc3fc9257d54a8818f189eb7e99b22))
 - **FIX**(oidc_core): kid-miss refetch on the cacheStore-less verification path. ([8eecbe28](https://github.com/Bdaya-Dev/oidc/commit/8eecbe28a99e5b0b0eba31c034ca8256c894d79f))
 - **FIX**(oidc_core): refetch JWKS on unknown kid with per-issuer cooldown. ([badeba7b](https://github.com/Bdaya-Dev/oidc/commit/badeba7bcfdea7c22f6f5b0707894b5dd5b741dd))
 - **FIX**(oidc_core): single-location client auth on token exchange and introspection (RFC 6749 §2.3). ([36f67e39](https://github.com/Bdaya-Dev/oidc/commit/36f67e39f8b02a614059325254204c047def938e))
 - **FIX**(oidc_core): validate RFC 9207 iss on authorization error responses. ([5916b65e](https://github.com/Bdaya-Dev/oidc/commit/5916b65e4a7ac58dae13ac5990d44e4b2f15b056))
 - **FIX**(oidc_core): always send id_token_hint on RP-initiated logout. ([434af9ab](https://github.com/Bdaya-Dev/oidc/commit/434af9ab0a02e55c189bceacc72767cac7076ede))
 - **FIX**(oidc_core): reject UserInfo responses missing sub (OIDC Core §5.3.2). ([f133c5b2](https://github.com/Bdaya-Dev/oidc/commit/f133c5b2a44dfd684379945244e70293e2663ac9))
 - **FIX**(oidc_core): send client auth in exactly one location on refresh (RFC 6749 §2.3). ([f6bf79a8](https://github.com/Bdaya-Dev/oidc/commit/f6bf79a866793750961d902dbdf87a5e1423e1fa))
 - **FIX**(oidc_core): percent-encode client_secret_basic credentials (RFC 6749 §2.3.1). ([94964778](https://github.com/Bdaya-Dev/oidc/commit/949647783dcb05c7d1658ce47e19c88b4a461e1f))
 - **FIX**(oidc_darwin): implement flowTimeoutSeconds for the Apple ASWebAuthenticationSession flow. ([482f0186](https://github.com/Bdaya-Dev/oidc/commit/482f0186b8cdb37d309118de187e1c8496555d9a))
 - **FIX**: handle whitespace-only payloads. ([2751b841](https://github.com/Bdaya-Dev/oidc/commit/2751b841c8cef1f06c9e4ced7cf6df2dc5a6fd75))
 - **FIX**(oidc_core): strip terminating slash when building well-known URL ([#324](https://github.com/Bdaya-Dev/oidc/issues/324)). ([975d446f](https://github.com/Bdaya-Dev/oidc/commit/975d446f4fa08478e9434463c55c917bbd3a39f8))
 - **FIX**: resolve all four library bugs; drive honest unit coverage to ~95% ([#368](https://github.com/Bdaya-Dev/oidc/issues/368)). ([c86bee17](https://github.com/Bdaya-Dev/oidc/commit/c86bee17189a0a70fee947c685e91a55062b1d35))
 - **FIX**(oidc_core): close 7 P0 spec-audit findings ([#324](https://github.com/Bdaya-Dev/oidc/issues/324)). ([60907e96](https://github.com/Bdaya-Dev/oidc/commit/60907e96f33dce8bf961b26ed43cec20f56e595e))
 - **FIX**: handle refresh responses without id_token. ([4af363be](https://github.com/Bdaya-Dev/oidc/commit/4af363bed630d18394b28af1664f334aca3df8d9))
 - **FIX**(oidc_core): restore web/WASM compatibility for offline error handling. ([0c2e894a](https://github.com/Bdaya-Dev/oidc/commit/0c2e894a232514f0b6bfa1e7c3e8414756f1027d))
 - **FIX**(core): harden DPoP thumbprint + JARM verification (adversarial-review fixes). ([69ac51aa](https://github.com/Bdaya-Dev/oidc/commit/69ac51aa16e602eab00765590fc0f221a0b213dd))
 - **FIX**(core): DPoP — pad short EC coordinates (RFC 7638 jkt correctness). ([bd5568e7](https://github.com/Bdaya-Dev/oidc/commit/bd5568e73650e4ecdd8623141347300cbcef2b93))
 - **FIX**(core): update device-code flow test for the fail-closed JWT default. ([fa333f89](https://github.com/Bdaya-Dev/oidc/commit/fa333f899914ba47fc05bfb312de414cbb1df114))
 - **FIX**: handle empty response. ([03179667](https://github.com/Bdaya-Dev/oidc/commit/031796675c1b27cd8d32a036bd56dfcb9a9fedad))
 - **FIX**(oidc_core): harden ID-token/UserInfo validation (P0 spec-compliance). ([1e7cfee9](https://github.com/Bdaya-Dev/oidc/commit/1e7cfee91f0de9391fea699300cac079f874843e))
 - **FIX**: pre-v1 correctness — certification claim, license, Android queries, honest native option docs. ([3b8ef447](https://github.com/Bdaya-Dev/oidc/commit/3b8ef447f2a1c0af68ec6711c77d435531fb827f))
 - **FEAT**(oidc_core): deferred audit best-practice hardening (alg-pin, signed-userinfo, issuer, back-channel logout). ([7259290d](https://github.com/Bdaya-Dev/oidc/commit/7259290d48db2e5b59299b7c78bb99e97bf325b8))
 - **FEAT**(android): apply typed Custom Tabs options natively (Phase 1). ([10e903eb](https://github.com/Bdaya-Dev/oidc/commit/10e903ebcbdb7fa8cb33c7f2f4d30b58db26d33e))
 - **FEAT**(oidc_core): enforce RFC 9207 iss require-when-advertised + error-path ([#324](https://github.com/Bdaya-Dev/oidc/issues/324)). ([3f324712](https://github.com/Bdaya-Dev/oidc/commit/3f324712f978c0c5af465261f9b9e3f300d6d398))
 - **FEAT**(core): JAR signed request objects + JARM signed responses (RFC 9101 / JARM). ([19480489](https://github.com/Bdaya-Dev/oidc/commit/19480489e61419472ba8642fd75332fda7f1349a))
 - **FEAT**(core): validate the Hybrid-flow front-channel id_token (OIDC Core §3.3.2). ([8dbc582b](https://github.com/Bdaya-Dev/oidc/commit/8dbc582ba4160fdef2e85287449cff7e38ae5f01))
 - **FEAT**(core): Pushed Authorization Requests (PAR, RFC 9126) — endpoint + model. ([6eb09f8a](https://github.com/Bdaya-Dev/oidc/commit/6eb09f8a42e6033606eba6b7cd6805fdc9aeb64a))
 - **FEAT**(core): Token Introspection (RFC 7662) + step-up challenge parsing (RFC 9470). ([ab0cdff0](https://github.com/Bdaya-Dev/oidc/commit/ab0cdff07cda9b0cf54c5d90be5b3fad14bfdfd6))
 - **FEAT**(core): Resource Indicators (RFC 8707) + Token Exchange (RFC 8693). ([43d8d664](https://github.com/Bdaya-Dev/oidc/commit/43d8d664ff2db657319830db73a3cbcc03a50b00))
 - **FEAT**(core): DPoP resource-endpoint nonce retry (RFC 9449 §9). ([1d733790](https://github.com/Bdaya-Dev/oidc/commit/1d733790d2def393b57ebc2b3702ffe9c9c480dc))
 - **FEAT**(core): validate c_hash + auth_time/max_age (OIDC Core §3.3.2.11 / §3.1.2.1). ([93c81845](https://github.com/Bdaya-Dev/oidc/commit/93c8184559b01062b01185870bd59bc5d6eeb576))
 - **FEAT**(core): DPoP phase 3 — dpop_jkt auth-code binding + UserInfo DPoP scheme. ([d28b736f](https://github.com/Bdaya-Dev/oidc/commit/d28b736f0fff30dca43adad9fe43d4a4648faf24))
 - **FEAT**(core): DPoP phase 2 — use_dpop_nonce retry (centralized in the token endpoint). ([bc059b27](https://github.com/Bdaya-Dev/oidc/commit/bc059b2729f4dc81339325b7e9bcf148aeb8ed68))
 - **FEAT**(core): mint private_key_jwt / client_secret_jwt client assertions. ([c7043fcc](https://github.com/Bdaya-Dev/oidc/commit/c7043fccc2a452b3a79db6506d09b0d97f2e0890))
 - **FEAT**(storage): harden token storage at rest (RFC 9700 §4.9.3). ([76111b4a](https://github.com/Bdaya-Dev/oidc/commit/76111b4a1022a140c0b510e088becaed54835c0f))
 - **FEAT**(core): DPoP phase 1b — attach proofs to token-endpoint requests. ([c0207476](https://github.com/Bdaya-Dev/oidc/commit/c0207476c469f1ce14c0b9828af536219325094d))
 - **FEAT**(oidc): batch-2 audit hardening (loopback timeout, auth_time/max_age, resilient discovery parse, unverified-userinfo guard). ([d7f5965a](https://github.com/Bdaya-Dev/oidc/commit/d7f5965ac4ecbad0d7a79849e0e89d729a736169))
 - **FEAT**(core): DPoP (RFC 9449) crypto core — proof builder + key/thumbprint + manager. ([43f566d5](https://github.com/Bdaya-Dev/oidc/commit/43f566d509f6be194ba5f9190f7f8d19dc21ca4d))
 - **FEAT**(oidc_core): batch-3 audit hardening (signed_metadata verify, JWKS cache TTL, implicit/hybrid nonce assert). ([27a7f34d](https://github.com/Bdaya-Dev/oidc/commit/27a7f34d44723489c339b5169a3ad110919a9d6f))
 - **FEAT**(oidc_core): typed logout capability flags on provider metadata. ([74a6613a](https://github.com/Bdaya-Dev/oidc/commit/74a6613af511e1d5ff90e79957d61ed6a62d7ad4))
 - **FEAT**(core): Dynamic Client Registration + management (RFC 7591 / RFC 7592). ([55226655](https://github.com/Bdaya-Dev/oidc/commit/552266557dc0c5a87d3873f92e10240d52c64a4c))
 - **FEAT**(observability): native browser events via the existing OidcEvent stream (Phase 3). ([91d1f5bd](https://github.com/Bdaya-Dev/oidc/commit/91d1f5bdfa1526aec170474181ec71ad1bf38c59))
 - **BREAKING** **REFACTOR**: remove rxdart; adopt bdaya_shared_value ^5.0.0. ([0d65d7fd](https://github.com/Bdaya-Dev/oidc/commit/0d65d7fde062e2db7ffbdd31a47735c59954045a))
 - **BREAKING** **FIX**(core): always send PKCE (default S256), never downgrade (OAuth 2.1 / RFC 9700). ([99d1284a](https://github.com/Bdaya-Dev/oidc/commit/99d1284a274194fdc9cb030bbb240a5d4013f24f))
 - **BREAKING** **FIX**(core): fail-closed id_token verification + stricter validation (security). ([b4d92eaf](https://github.com/Bdaya-Dev/oidc/commit/b4d92eaf468a4405a8fef18602bcf132fcd254cc))
 - **BREAKING** **FEAT**(core): wire PAR (RFC 9126) into the authorization-code login flow. ([d2b44c32](https://github.com/Bdaya-Dev/oidc/commit/d2b44c323d2e0775595609ee619b42f2695d1e39))
 - **BREAKING** **FEAT**(core): id_token aud-strictness + at_hash validation (security). ([747d8a72](https://github.com/Bdaya-Dev/oidc/commit/747d8a72833a06feb5f8398fa26ce6d2cf74069e))
 - **BREAKING** **FEAT**(options): redesign native options API (v1 clean break, no AppAuth framing). ([a78954fe](https://github.com/Bdaya-Dev/oidc/commit/a78954feb4c4c6dfb0abc15f7e0a308be74d4e95))
 - **BREAKING** **FEAT**: consolidate jose_plus, crypto_keys_plus, x509_plus into the workspace. ([3fffc6cd](https://github.com/Bdaya-Dev/oidc/commit/3fffc6cd51f2abb0ead643acc2ec4d5741fac8e5))
 - **BREAKING** **FEAT**(core): revoke tokens on logout by default (RFC 7009). ([90a8cebd](https://github.com/Bdaya-Dev/oidc/commit/90a8cebdaa44359bb44f0f4103d39837780254f7))
 - **BREAKING** **FEAT**(oidc_android): add flowTimeoutSeconds to fix headless CI hang. ([01c844f5](https://github.com/Bdaya-Dev/oidc/commit/01c844f5bd98a3d983b9e50f9fa2192ed7013e50))
 - **BREAKING** **FEAT**(oidc_core): remove the strictJwtVerification fail-open opt-out. ([ee2146f9](https://github.com/Bdaya-Dev/oidc/commit/ee2146f9fa966c352a7c751673550bdcb5e7c0a5))
 - **BREAKING** **CHORE**: v1 dependency upgrade + drop the pigeon global-tool wrapper. ([45b62a3e](https://github.com/Bdaya-Dev/oidc/commit/45b62a3ef3f5b42cfb590111c9e37e144bbc11b0))

#### `oidc_darwin` - `v1.0.0`

 - **FIX**: resolve all four library bugs; drive honest unit coverage to ~95% ([#368](https://github.com/Bdaya-Dev/oidc/issues/368)). ([c86bee17](https://github.com/Bdaya-Dev/oidc/commit/c86bee17189a0a70fee947c685e91a55062b1d35))
 - **FIX**(oidc_darwin): implement flowTimeoutSeconds for the Apple ASWebAuthenticationSession flow. ([482f0186](https://github.com/Bdaya-Dev/oidc/commit/482f0186b8cdb37d309118de187e1c8496555d9a))
 - **DOCS**(oidc_darwin): add the on-device verification checklist. ([b22a1c06](https://github.com/Bdaya-Dev/oidc/commit/b22a1c06316a33198dbcd2826bee4fe4f9c608c8))
 - **BREAKING** **FEAT**: merge oidc_ios + oidc_macos into a unified oidc_darwin plugin. ([db73858e](https://github.com/Bdaya-Dev/oidc/commit/db73858e71b3b869326867b05b9d1ead3629acb9))

#### `oidc_desktop` - `v1.0.0`

 - **FIX**: resolve all four library bugs; drive honest unit coverage to ~95% ([#368](https://github.com/Bdaya-Dev/oidc/issues/368)). ([c86bee17](https://github.com/Bdaya-Dev/oidc/commit/c86bee17189a0a70fee947c685e91a55062b1d35))
 - **FEAT**(oidc): batch-2 audit hardening (loopback timeout, auth_time/max_age, resilient discovery parse, unverified-userinfo guard). ([d7f5965a](https://github.com/Bdaya-Dev/oidc/commit/d7f5965ac4ecbad0d7a79849e0e89d729a736169))
 - **BREAKING** **CHORE**: retire oidc_flutter_appauth (flutter_appauth fully removed). ([4805b1b4](https://github.com/Bdaya-Dev/oidc/commit/4805b1b4eff7c292a5cf826f2595f2ddd8b82944))

#### `oidc_platform_interface` - `v1.0.0`

 - **FIX**: resolve all four library bugs; drive honest unit coverage to ~95% ([#368](https://github.com/Bdaya-Dev/oidc/issues/368)). ([c86bee17](https://github.com/Bdaya-Dev/oidc/commit/c86bee17189a0a70fee947c685e91a55062b1d35))
 - **FIX**(oidc_platform_interface): declare meta as a direct dependency. ([21b79a43](https://github.com/Bdaya-Dev/oidc/commit/21b79a436649435c97221a4adf29321c9873d2bd))
 - **FIX**(native): harden iOS threading, simplify Android redirect to one-line setup. ([a7553f32](https://github.com/Bdaya-Dev/oidc/commit/a7553f326c1d67ac2bd057b0864688d73df24661))
 - **FEAT**(observability): native browser events via the existing OidcEvent stream (Phase 3). ([91d1f5bd](https://github.com/Bdaya-Dev/oidc/commit/91d1f5bdfa1526aec170474181ec71ad1bf38c59))
 - **BREAKING** **FEAT**: merge oidc_ios + oidc_macos into a unified oidc_darwin plugin. ([db73858e](https://github.com/Bdaya-Dev/oidc/commit/db73858e71b3b869326867b05b9d1ead3629acb9))
 - **BREAKING** **FEAT**(native): migrate native transport to Pigeon + automate codegen. ([fc7606f3](https://github.com/Bdaya-Dev/oidc/commit/fc7606f3329cc493281a438ff76482436b018709))
 - **BREAKING** **FEAT**(oidc_macos): first-party ASWebAuthenticationSession; drop flutter_appauth. ([dc13f411](https://github.com/Bdaya-Dev/oidc/commit/dc13f411a3bfca4572a0f0e8fea2705365314d3c))
 - **BREAKING** **CHORE**: v1 dependency upgrade + drop the pigeon global-tool wrapper. ([45b62a3e](https://github.com/Bdaya-Dev/oidc/commit/45b62a3ef3f5b42cfb590111c9e37e144bbc11b0))

#### `oidc_web_core` - `v1.0.0`

 - **FIX**(oidc_web_core): stop the samePage end-session test from navigating the suite away ([#382](https://github.com/Bdaya-Dev/oidc/issues/382)). ([d1cd114e](https://github.com/Bdaya-Dev/oidc/commit/d1cd114e4ec505a5ace75fd28512ff16ff1f474e))
 - **FIX**: resolve all four library bugs; drive honest unit coverage to ~95% ([#368](https://github.com/Bdaya-Dev/oidc/issues/368)). ([c86bee17](https://github.com/Bdaya-Dev/oidc/commit/c86bee17189a0a70fee947c685e91a55062b1d35))
 - **FIX**(oidc_web_core): secureTokens silently persisted as plaintext on Firefox ([#360](https://github.com/Bdaya-Dev/oidc/issues/360)). ([656025d8](https://github.com/Bdaya-Dev/oidc/commit/656025d8175c1c4e27c827622e0433be336dd245))
 - **FIX**(oidc_core): close 7 P0 spec-audit findings ([#324](https://github.com/Bdaya-Dev/oidc/issues/324)). ([60907e96](https://github.com/Bdaya-Dev/oidc/commit/60907e96f33dce8bf961b26ed43cec20f56e595e))
 - **FIX**(oidc_web_core): avoid COOP closed-window false positives. ([5b24209b](https://github.com/Bdaya-Dev/oidc/commit/5b24209bafc99d21f3d6f85e320e0a110feebe43))
 - **FIX**(oidc_web_core): detect closed auth window ([#303](https://github.com/Bdaya-Dev/oidc/issues/303)). ([36f7a340](https://github.com/Bdaya-Dev/oidc/commit/36f7a34010fe1e8d62834592cd1084f4c4e5e0e9))
 - **FEAT**(oidc_web_core): encrypt secureTokens at rest (AES-GCM via WebCrypto) ([#324](https://github.com/Bdaya-Dev/oidc/issues/324) item 15). ([cf504300](https://github.com/Bdaya-Dev/oidc/commit/cf504300b1922a7f68a82c39ab8dfb42aafe487d))
 - **BREAKING** **REFACTOR**: remove rxdart; adopt bdaya_shared_value ^5.0.0. ([0d65d7fd](https://github.com/Bdaya-Dev/oidc/commit/0d65d7fde062e2db7ffbdd31a47735c59954045a))

#### `oidc_default_store` - `v1.0.0`

 - **FIX**: resolve all four library bugs; drive honest unit coverage to ~95% ([#368](https://github.com/Bdaya-Dev/oidc/issues/368)). ([c86bee17](https://github.com/Bdaya-Dev/oidc/commit/c86bee17189a0a70fee947c685e91a55062b1d35))
 - **FIX**(oidc_core): close 7 P0 spec-audit findings ([#324](https://github.com/Bdaya-Dev/oidc/issues/324)). ([60907e96](https://github.com/Bdaya-Dev/oidc/commit/60907e96f33dce8bf961b26ed43cec20f56e595e))
 - **FEAT**(storage): harden token storage at rest (RFC 9700 §4.9.3). ([76111b4a](https://github.com/Bdaya-Dev/oidc/commit/76111b4a1022a140c0b510e088becaed54835c0f))

#### `oidc_linux` - `v1.0.0`

 - **FIX**: resolve all four library bugs; drive honest unit coverage to ~95% ([#368](https://github.com/Bdaya-Dev/oidc/issues/368)). ([c86bee17](https://github.com/Bdaya-Dev/oidc/commit/c86bee17189a0a70fee947c685e91a55062b1d35))
 - **FIX**(spm,native): SwiftPM layout migration + conformance fixes; fix Android build. ([47f7bd25](https://github.com/Bdaya-Dev/oidc/commit/47f7bd25feb5d4b7a2e3db67165a44ecdf4dae29))

#### `oidc_loopback_listener` - `v1.0.0`

 - **FIX**: resolve all four library bugs; drive honest unit coverage to ~95% ([#368](https://github.com/Bdaya-Dev/oidc/issues/368)). ([c86bee17](https://github.com/Bdaya-Dev/oidc/commit/c86bee17189a0a70fee947c685e91a55062b1d35))
 - **FEAT**(oidc): batch-2 audit hardening (loopback timeout, auth_time/max_age, resilient discovery parse, unverified-userinfo guard). ([d7f5965a](https://github.com/Bdaya-Dev/oidc/commit/d7f5965ac4ecbad0d7a79849e0e89d729a736169))

#### `oidc_web` - `v1.0.0`

 - **FIX**: resolve all four library bugs; drive honest unit coverage to ~95% ([#368](https://github.com/Bdaya-Dev/oidc/issues/368)). ([c86bee17](https://github.com/Bdaya-Dev/oidc/commit/c86bee17189a0a70fee947c685e91a55062b1d35))
 - **FEAT**(oidc_web_core): encrypt secureTokens at rest (AES-GCM via WebCrypto) ([#324](https://github.com/Bdaya-Dev/oidc/issues/324) item 15). ([cf504300](https://github.com/Bdaya-Dev/oidc/commit/cf504300b1922a7f68a82c39ab8dfb42aafe487d))

#### `oidc_windows` - `v1.0.0`

 - **FIX**: resolve all four library bugs; drive honest unit coverage to ~95% ([#368](https://github.com/Bdaya-Dev/oidc/issues/368)). ([c86bee17](https://github.com/Bdaya-Dev/oidc/commit/c86bee17189a0a70fee947c685e91a55062b1d35))
 - **FIX**(spm,native): SwiftPM layout migration + conformance fixes; fix Android build. ([47f7bd25](https://github.com/Bdaya-Dev/oidc/commit/47f7bd25feb5d4b7a2e3db67165a44ecdf4dae29))


## 2026-02-10

### Changes

---

Packages with breaking changes:

 - There are no breaking changes in this release.

Packages with other changes:

 - [`oidc` - `v0.14.0+2`](#oidc---v01402)
 - [`oidc_android` - `v0.8.0+3`](#oidc_android---v0803)
 - [`oidc_cli` - `v0.0.2+2`](#oidc_cli---v0022)
 - [`oidc_core` - `v0.16.1+1`](#oidc_core---v01611)
 - [`oidc_default_store` - `v0.6.0+2`](#oidc_default_store---v0602)
 - [`oidc_desktop` - `v0.7.0+3`](#oidc_desktop---v0703)
 - [`oidc_flutter_appauth` - `v0.7.0+3`](#oidc_flutter_appauth---v0703)
 - [`oidc_ios` - `v0.8.0+3`](#oidc_ios---v0803)
 - [`oidc_linux` - `v0.5.0+3`](#oidc_linux---v0503)
 - [`oidc_loopback_listener` - `v0.3.0+1`](#oidc_loopback_listener---v0301)
 - [`oidc_macos` - `v0.8.0+3`](#oidc_macos---v0803)
 - [`oidc_platform_interface` - `v0.7.0+3`](#oidc_platform_interface---v0703)
 - [`oidc_web` - `v0.7.0+3`](#oidc_web---v0703)
 - [`oidc_web_core` - `v0.4.0+3`](#oidc_web_core---v0403)
 - [`oidc_windows` - `v0.4.0+3`](#oidc_windows---v0403)

---

#### `oidc` - `v0.14.0+2`

 - **DOCS**: remove logo branding from screenshots. ([2acf65d3](https://github.com/Bdaya-Dev/oidc/commit/2acf65d34fb47c0449653a73373168df3deb1735))

#### `oidc_android` - `v0.8.0+3`

 - **DOCS**: remove logo branding from screenshots. ([2acf65d3](https://github.com/Bdaya-Dev/oidc/commit/2acf65d34fb47c0449653a73373168df3deb1735))

#### `oidc_cli` - `v0.0.2+2`

 - **DOCS**: remove logo branding from screenshots. ([2acf65d3](https://github.com/Bdaya-Dev/oidc/commit/2acf65d34fb47c0449653a73373168df3deb1735))

#### `oidc_core` - `v0.16.1+1`

 - **DOCS**: remove logo branding from screenshots. ([2acf65d3](https://github.com/Bdaya-Dev/oidc/commit/2acf65d34fb47c0449653a73373168df3deb1735))

#### `oidc_default_store` - `v0.6.0+2`

 - **DOCS**: remove logo branding from screenshots. ([2acf65d3](https://github.com/Bdaya-Dev/oidc/commit/2acf65d34fb47c0449653a73373168df3deb1735))

#### `oidc_desktop` - `v0.7.0+3`

 - **DOCS**: remove logo branding from screenshots. ([2acf65d3](https://github.com/Bdaya-Dev/oidc/commit/2acf65d34fb47c0449653a73373168df3deb1735))

#### `oidc_flutter_appauth` - `v0.7.0+3`

 - **DOCS**: remove logo branding from screenshots. ([2acf65d3](https://github.com/Bdaya-Dev/oidc/commit/2acf65d34fb47c0449653a73373168df3deb1735))

#### `oidc_ios` - `v0.8.0+3`

 - **DOCS**: remove logo branding from screenshots. ([2acf65d3](https://github.com/Bdaya-Dev/oidc/commit/2acf65d34fb47c0449653a73373168df3deb1735))

#### `oidc_linux` - `v0.5.0+3`

 - **DOCS**: remove logo branding from screenshots. ([2acf65d3](https://github.com/Bdaya-Dev/oidc/commit/2acf65d34fb47c0449653a73373168df3deb1735))

#### `oidc_loopback_listener` - `v0.3.0+1`

 - **DOCS**: remove logo branding from screenshots. ([2acf65d3](https://github.com/Bdaya-Dev/oidc/commit/2acf65d34fb47c0449653a73373168df3deb1735))

#### `oidc_macos` - `v0.8.0+3`

 - **DOCS**: remove logo branding from screenshots. ([2acf65d3](https://github.com/Bdaya-Dev/oidc/commit/2acf65d34fb47c0449653a73373168df3deb1735))

#### `oidc_platform_interface` - `v0.7.0+3`

 - **DOCS**: remove logo branding from screenshots. ([2acf65d3](https://github.com/Bdaya-Dev/oidc/commit/2acf65d34fb47c0449653a73373168df3deb1735))

#### `oidc_web` - `v0.7.0+3`

 - **DOCS**: remove logo branding from screenshots. ([2acf65d3](https://github.com/Bdaya-Dev/oidc/commit/2acf65d34fb47c0449653a73373168df3deb1735))

#### `oidc_web_core` - `v0.4.0+3`

 - **DOCS**: remove logo branding from screenshots. ([2acf65d3](https://github.com/Bdaya-Dev/oidc/commit/2acf65d34fb47c0449653a73373168df3deb1735))

#### `oidc_windows` - `v0.4.0+3`

 - **DOCS**: remove logo branding from screenshots. ([2acf65d3](https://github.com/Bdaya-Dev/oidc/commit/2acf65d34fb47c0449653a73373168df3deb1735))


## 2026-02-10

### Changes

---

Packages with breaking changes:

 - There are no breaking changes in this release.

Packages with other changes:

 - [`oidc_core` - `v0.16.1`](#oidc_core---v0161)
 - [`oidc` - `v0.14.0+1`](#oidc---v01401)
 - [`oidc_android` - `v0.8.0+2`](#oidc_android---v0802)
 - [`oidc_cli` - `v0.0.2+1`](#oidc_cli---v0021)
 - [`oidc_default_store` - `v0.6.0+1`](#oidc_default_store---v0601)
 - [`oidc_desktop` - `v0.7.0+2`](#oidc_desktop---v0702)
 - [`oidc_flutter_appauth` - `v0.7.0+2`](#oidc_flutter_appauth---v0702)
 - [`oidc_ios` - `v0.8.0+2`](#oidc_ios---v0802)
 - [`oidc_linux` - `v0.5.0+2`](#oidc_linux---v0502)
 - [`oidc_macos` - `v0.8.0+2`](#oidc_macos---v0802)
 - [`oidc_platform_interface` - `v0.7.0+2`](#oidc_platform_interface---v0702)
 - [`oidc_web` - `v0.7.0+2`](#oidc_web---v0702)
 - [`oidc_web_core` - `v0.4.0+2`](#oidc_web_core---v0402)
 - [`oidc_windows` - `v0.4.0+2`](#oidc_windows---v0402)

Packages with dependency updates only:

> Packages listed below depend on other packages in this workspace that have had changes. Their versions have been incremented to bump the minimum dependency versions of the packages they depend upon in this project.

 - `oidc` - `v0.14.0+1`
 - `oidc_android` - `v0.8.0+2`
 - `oidc_cli` - `v0.0.2+1`
 - `oidc_default_store` - `v0.6.0+1`
 - `oidc_desktop` - `v0.7.0+2`
 - `oidc_flutter_appauth` - `v0.7.0+2`
 - `oidc_ios` - `v0.8.0+2`
 - `oidc_linux` - `v0.5.0+2`
 - `oidc_macos` - `v0.8.0+2`
 - `oidc_platform_interface` - `v0.7.0+2`
 - `oidc_web` - `v0.7.0+2`
 - `oidc_web_core` - `v0.4.0+2`
 - `oidc_windows` - `v0.4.0+2`

---

#### `oidc_core` - `v0.16.1`

 - **FEAT**(oidc_core): add extraTokenHeaders parameter to loginPassword. ([e00c753b](https://github.com/Bdaya-Dev/oidc/commit/e00c753be7f774b23b8a585c590df8936deaaf97))


## 2025-12-31

### Changes

---

Packages with breaking changes:

 - [`oidc` - `v0.14.0`](#oidc---v0140)
 - [`oidc_core` - `v0.16.0`](#oidc_core---v0160)
 - [`oidc_default_store` - `v0.6.0`](#oidc_default_store---v060)

Packages with other changes:

 - [`oidc_cli` - `v0.0.2`](#oidc_cli---v002)
 - [`oidc_web_core` - `v0.4.0+1`](#oidc_web_core---v0401)
 - [`oidc_android` - `v0.8.0+1`](#oidc_android---v0801)
 - [`oidc_desktop` - `v0.7.0+1`](#oidc_desktop---v0701)
 - [`oidc_flutter_appauth` - `v0.7.0+1`](#oidc_flutter_appauth---v0701)
 - [`oidc_ios` - `v0.8.0+1`](#oidc_ios---v0801)
 - [`oidc_linux` - `v0.5.0+1`](#oidc_linux---v0501)
 - [`oidc_macos` - `v0.8.0+1`](#oidc_macos---v0801)
 - [`oidc_platform_interface` - `v0.7.0+1`](#oidc_platform_interface---v0701)
 - [`oidc_web` - `v0.7.0+1`](#oidc_web---v0701)
 - [`oidc_windows` - `v0.4.0+1`](#oidc_windows---v0401)

Packages with dependency updates only:

> Packages listed below depend on other packages in this workspace that have had changes. Their versions have been incremented to bump the minimum dependency versions of the packages they depend upon in this project.

 - `oidc_android` - `v0.8.0+1`
 - `oidc_desktop` - `v0.7.0+1`
 - `oidc_flutter_appauth` - `v0.7.0+1`
 - `oidc_ios` - `v0.8.0+1`
 - `oidc_linux` - `v0.5.0+1`
 - `oidc_macos` - `v0.8.0+1`
 - `oidc_platform_interface` - `v0.7.0+1`
 - `oidc_web` - `v0.7.0+1`
 - `oidc_windows` - `v0.4.0+1`

---

#### `oidc` - `v0.14.0`

 - **FEAT**: improve offline mode integration tests with app startup handling. ([18a586c9](https://github.com/Bdaya-Dev/oidc/commit/18a586c933ddfdbf416510e95c63281d3401bedc))
 - **FEAT**: update dependencies and enhance offline mode test handling. ([a57d6490](https://github.com/Bdaya-Dev/oidc/commit/a57d64906bef50ac362bea16045ea6ba98f7b3f0))
 - **FEAT**: enhance offline mode handling in tests and user manager. ([e0cae79a](https://github.com/Bdaya-Dev/oidc/commit/e0cae79adf3fa8ccf18a530dbdda7cc339a75c0d))
 - **BREAKING** **FEAT**(oidc_default_store): use flutter_secure_storage. ([a9441511](https://github.com/Bdaya-Dev/oidc/commit/a9441511a9f27aa742cde2459b0654541b0aa356))
 - **BREAKING** **FEAT**: Add offline mode events and error handling. ([7479fd15](https://github.com/Bdaya-Dev/oidc/commit/7479fd15cf0029e9b865333709a98363b5119d64))

#### `oidc_core` - `v0.16.0`

 - **REFACTOR**: remove unnecessary @protected annotations from offline mode tracking variables. ([56da9bab](https://github.com/Bdaya-Dev/oidc/commit/56da9bab4d555c8134d68c7e0151e7fe6d3753be))
 - **FEAT**: update copy_with_extension and copy_with_extension_gen dependencies to support version range. ([3569919e](https://github.com/Bdaya-Dev/oidc/commit/3569919ecd6e7575b792d5c3a4e7c503265fc456))
 - **FEAT**: update dependencies and adjust test configurations for improved compatibility. ([18fef073](https://github.com/Bdaya-Dev/oidc/commit/18fef073f4a66e3e9dda7f73e756992ecd47c587))
 - **FEAT**: update dependencies and enhance offline mode test handling. ([a57d6490](https://github.com/Bdaya-Dev/oidc/commit/a57d64906bef50ac362bea16045ea6ba98f7b3f0))
 - **FEAT**: enhance offline mode handling in tests and user manager. ([e0cae79a](https://github.com/Bdaya-Dev/oidc/commit/e0cae79adf3fa8ccf18a530dbdda7cc339a75c0d))
 - **BREAKING** **FEAT**: Add offline mode events and error handling. ([7479fd15](https://github.com/Bdaya-Dev/oidc/commit/7479fd15cf0029e9b865333709a98363b5119d64))

#### `oidc_default_store` - `v0.6.0`

 - **BREAKING** **FEAT**(oidc_default_store): use flutter_secure_storage. ([a9441511](https://github.com/Bdaya-Dev/oidc/commit/a9441511a9f27aa742cde2459b0654541b0aa356))
 - **BREAKING** **FEAT**: Add offline mode events and error handling. ([7479fd15](https://github.com/Bdaya-Dev/oidc/commit/7479fd15cf0029e9b865333709a98363b5119d64))

#### `oidc_cli` - `v0.0.2`

 - **FIX**(oidc_cli): relax build_runner to avoid Flutter SDK pin conflicts. ([b8697530](https://github.com/Bdaya-Dev/oidc/commit/b86975307bde79bd00ba4b0ddacc558a875ed2f8))
 - **FEAT**(oidc_cli): add provider-agnostic CLI package. ([2598ba4f](https://github.com/Bdaya-Dev/oidc/commit/2598ba4ffa0882fed971b7ecd44c1516bf7bef55))

#### `oidc_web_core` - `v0.4.0+1`

 - **FIX**(oidc_web_core): use isA() for JS interop checks. ([724c9a2a](https://github.com/Bdaya-Dev/oidc/commit/724c9a2a0ce9792653c58d17ec5f4122750278f3))


## 2025-10-10

### Changes

---

Packages with breaking changes:

 - [`oidc` - `v0.13.0`](#oidc---v0130)
 - [`oidc_android` - `v0.8.0`](#oidc_android---v080)
 - [`oidc_core` - `v0.15.0`](#oidc_core---v0150)
 - [`oidc_default_store` - `v0.5.0`](#oidc_default_store---v050)
 - [`oidc_desktop` - `v0.7.0`](#oidc_desktop---v070)
 - [`oidc_flutter_appauth` - `v0.7.0`](#oidc_flutter_appauth---v070)
 - [`oidc_ios` - `v0.8.0`](#oidc_ios---v080)
 - [`oidc_linux` - `v0.5.0`](#oidc_linux---v050)
 - [`oidc_loopback_listener` - `v0.3.0`](#oidc_loopback_listener---v030)
 - [`oidc_macos` - `v0.8.0`](#oidc_macos---v080)
 - [`oidc_platform_interface` - `v0.7.0`](#oidc_platform_interface---v070)
 - [`oidc_web` - `v0.7.0`](#oidc_web---v070)
 - [`oidc_web_core` - `v0.4.0`](#oidc_web_core---v040)
 - [`oidc_windows` - `v0.4.0`](#oidc_windows---v040)

Packages with other changes:

 - There are no other changes in this release.

---

#### `oidc` - `v0.13.0`

 - **FEAT**: add OIDC conformance test suite with API client and test runner. ([a651a7d8](https://github.com/Bdaya-Dev/oidc/commit/a651a7d814a424683d141fcc66156e5d17112baa))
 - **BREAKING** **FIX**: hasInit is set to true too early in init() of OidcUserManagerBase ([#275](https://github.com/Bdaya-Dev/oidc/issues/275)). ([d704aa5f](https://github.com/Bdaya-Dev/oidc/commit/d704aa5fe7449051831fc062919712a1c5075a13))
 - **BREAKING** **FIX**: migrate to simple_secure_storage ([#270](https://github.com/Bdaya-Dev/oidc/issues/270)). ([723560a7](https://github.com/Bdaya-Dev/oidc/commit/723560a7e7d212290205724d7af6799f217ab778))
 - **BREAKING** **FEAT**: Support WASM ([#253](https://github.com/Bdaya-Dev/oidc/issues/253)). ([8b2931ef](https://github.com/Bdaya-Dev/oidc/commit/8b2931ef64c7b25609db563e3d14bf37f5504922))

#### `oidc_android` - `v0.8.0`

 - **BREAKING** **FIX**: hasInit is set to true too early in init() of OidcUserManagerBase ([#275](https://github.com/Bdaya-Dev/oidc/issues/275)). ([d704aa5f](https://github.com/Bdaya-Dev/oidc/commit/d704aa5fe7449051831fc062919712a1c5075a13))
 - **BREAKING** **FEAT**: Support WASM ([#253](https://github.com/Bdaya-Dev/oidc/issues/253)). ([8b2931ef](https://github.com/Bdaya-Dev/oidc/commit/8b2931ef64c7b25609db563e3d14bf37f5504922))

#### `oidc_core` - `v0.15.0`

 - **FIX**: refactor oidcExecuteHook to handle request and response modifications. ([806c6411](https://github.com/Bdaya-Dev/oidc/commit/806c641166c0634716fdd58f43f10d187f3defe4))
 - **BREAKING** **FIX**: hasInit is set to true too early in init() of OidcUserManagerBase ([#275](https://github.com/Bdaya-Dev/oidc/issues/275)). ([d704aa5f](https://github.com/Bdaya-Dev/oidc/commit/d704aa5fe7449051831fc062919712a1c5075a13))
 - **BREAKING** **FEAT**: Support WASM ([#253](https://github.com/Bdaya-Dev/oidc/issues/253)). ([8b2931ef](https://github.com/Bdaya-Dev/oidc/commit/8b2931ef64c7b25609db563e3d14bf37f5504922))

#### `oidc_default_store` - `v0.5.0`

 - **BREAKING** **FIX**: hasInit is set to true too early in init() of OidcUserManagerBase ([#275](https://github.com/Bdaya-Dev/oidc/issues/275)). ([d704aa5f](https://github.com/Bdaya-Dev/oidc/commit/d704aa5fe7449051831fc062919712a1c5075a13))
 - **BREAKING** **FIX**: migrate to simple_secure_storage ([#270](https://github.com/Bdaya-Dev/oidc/issues/270)). ([723560a7](https://github.com/Bdaya-Dev/oidc/commit/723560a7e7d212290205724d7af6799f217ab778))
 - **BREAKING** **FEAT**: Support WASM ([#253](https://github.com/Bdaya-Dev/oidc/issues/253)). ([8b2931ef](https://github.com/Bdaya-Dev/oidc/commit/8b2931ef64c7b25609db563e3d14bf37f5504922))

#### `oidc_desktop` - `v0.7.0`

 - **BREAKING** **FEAT**: Support WASM ([#253](https://github.com/Bdaya-Dev/oidc/issues/253)). ([8b2931ef](https://github.com/Bdaya-Dev/oidc/commit/8b2931ef64c7b25609db563e3d14bf37f5504922))

#### `oidc_flutter_appauth` - `v0.7.0`

 - **BREAKING** **FEAT**: Support WASM ([#253](https://github.com/Bdaya-Dev/oidc/issues/253)). ([8b2931ef](https://github.com/Bdaya-Dev/oidc/commit/8b2931ef64c7b25609db563e3d14bf37f5504922))

#### `oidc_ios` - `v0.8.0`

 - **BREAKING** **FEAT**: Support WASM ([#253](https://github.com/Bdaya-Dev/oidc/issues/253)). ([8b2931ef](https://github.com/Bdaya-Dev/oidc/commit/8b2931ef64c7b25609db563e3d14bf37f5504922))

#### `oidc_linux` - `v0.5.0`

 - **BREAKING** **FEAT**: Support WASM ([#253](https://github.com/Bdaya-Dev/oidc/issues/253)). ([8b2931ef](https://github.com/Bdaya-Dev/oidc/commit/8b2931ef64c7b25609db563e3d14bf37f5504922))

#### `oidc_loopback_listener` - `v0.3.0`

 - **BREAKING** **FEAT**: Support WASM ([#253](https://github.com/Bdaya-Dev/oidc/issues/253)). ([8b2931ef](https://github.com/Bdaya-Dev/oidc/commit/8b2931ef64c7b25609db563e3d14bf37f5504922))

#### `oidc_macos` - `v0.8.0`

 - **BREAKING** **FEAT**: Support WASM ([#253](https://github.com/Bdaya-Dev/oidc/issues/253)). ([8b2931ef](https://github.com/Bdaya-Dev/oidc/commit/8b2931ef64c7b25609db563e3d14bf37f5504922))

#### `oidc_platform_interface` - `v0.7.0`

 - **BREAKING** **FEAT**: Support WASM ([#253](https://github.com/Bdaya-Dev/oidc/issues/253)). ([8b2931ef](https://github.com/Bdaya-Dev/oidc/commit/8b2931ef64c7b25609db563e3d14bf37f5504922))

#### `oidc_web` - `v0.7.0`

 - **BREAKING** **FEAT**: Support WASM ([#253](https://github.com/Bdaya-Dev/oidc/issues/253)). ([8b2931ef](https://github.com/Bdaya-Dev/oidc/commit/8b2931ef64c7b25609db563e3d14bf37f5504922))

#### `oidc_web_core` - `v0.4.0`

 - **BREAKING** **FEAT**: Support WASM ([#253](https://github.com/Bdaya-Dev/oidc/issues/253)). ([8b2931ef](https://github.com/Bdaya-Dev/oidc/commit/8b2931ef64c7b25609db563e3d14bf37f5504922))

#### `oidc_windows` - `v0.4.0`

 - **BREAKING** **FEAT**: Support WASM ([#253](https://github.com/Bdaya-Dev/oidc/issues/253)). ([8b2931ef](https://github.com/Bdaya-Dev/oidc/commit/8b2931ef64c7b25609db563e3d14bf37f5504922))


## 2025-06-14

### Changes

---

Packages with breaking changes:

 - There are no breaking changes in this release.

Packages with other changes:

 - [`oidc` - `v0.12.1+2`](#oidc---v01212)
 - [`oidc_android` - `v0.7.0+5`](#oidc_android---v0705)
 - [`oidc_core` - `v0.14.2+1`](#oidc_core---v01421)
 - [`oidc_default_store` - `v0.4.0+3`](#oidc_default_store---v0403)
 - [`oidc_desktop` - `v0.6.1+2`](#oidc_desktop---v0612)
 - [`oidc_flutter_appauth` - `v0.6.0+5`](#oidc_flutter_appauth---v0605)
 - [`oidc_ios` - `v0.7.0+5`](#oidc_ios---v0705)
 - [`oidc_linux` - `v0.4.1+2`](#oidc_linux---v0412)
 - [`oidc_loopback_listener` - `v0.2.0+1`](#oidc_loopback_listener---v0201)
 - [`oidc_macos` - `v0.7.0+5`](#oidc_macos---v0705)
 - [`oidc_platform_interface` - `v0.6.0+9`](#oidc_platform_interface---v0609)
 - [`oidc_web` - `v0.6.0+9`](#oidc_web---v0609)
 - [`oidc_web_core` - `v0.3.1+3`](#oidc_web_core---v0313)
 - [`oidc_windows` - `v0.3.1+14`](#oidc_windows---v03114)

---

#### `oidc` - `v0.12.1+2`

 - **DOCS**: Add openid certification mark ([#240](https://github.com/Bdaya-Dev/oidc/issues/240)). ([89313199](https://github.com/Bdaya-Dev/oidc/commit/8931319937b9c263abae9ac873433dd6bd5fa637))

#### `oidc_android` - `v0.7.0+5`

 - **DOCS**: Add openid certification mark ([#240](https://github.com/Bdaya-Dev/oidc/issues/240)). ([89313199](https://github.com/Bdaya-Dev/oidc/commit/8931319937b9c263abae9ac873433dd6bd5fa637))

#### `oidc_core` - `v0.14.2+1`

 - **DOCS**: Add openid certification mark ([#240](https://github.com/Bdaya-Dev/oidc/issues/240)). ([89313199](https://github.com/Bdaya-Dev/oidc/commit/8931319937b9c263abae9ac873433dd6bd5fa637))

#### `oidc_default_store` - `v0.4.0+3`

 - **DOCS**: Add openid certification mark ([#240](https://github.com/Bdaya-Dev/oidc/issues/240)). ([89313199](https://github.com/Bdaya-Dev/oidc/commit/8931319937b9c263abae9ac873433dd6bd5fa637))

#### `oidc_desktop` - `v0.6.1+2`

 - **DOCS**: Add openid certification mark ([#240](https://github.com/Bdaya-Dev/oidc/issues/240)). ([89313199](https://github.com/Bdaya-Dev/oidc/commit/8931319937b9c263abae9ac873433dd6bd5fa637))

#### `oidc_flutter_appauth` - `v0.6.0+5`

 - **DOCS**: Add openid certification mark ([#240](https://github.com/Bdaya-Dev/oidc/issues/240)). ([89313199](https://github.com/Bdaya-Dev/oidc/commit/8931319937b9c263abae9ac873433dd6bd5fa637))

#### `oidc_ios` - `v0.7.0+5`

 - **DOCS**: Add openid certification mark ([#240](https://github.com/Bdaya-Dev/oidc/issues/240)). ([89313199](https://github.com/Bdaya-Dev/oidc/commit/8931319937b9c263abae9ac873433dd6bd5fa637))

#### `oidc_linux` - `v0.4.1+2`

 - **DOCS**: Add openid certification mark ([#240](https://github.com/Bdaya-Dev/oidc/issues/240)). ([89313199](https://github.com/Bdaya-Dev/oidc/commit/8931319937b9c263abae9ac873433dd6bd5fa637))

#### `oidc_loopback_listener` - `v0.2.0+1`

 - **DOCS**: Add openid certification mark ([#240](https://github.com/Bdaya-Dev/oidc/issues/240)). ([89313199](https://github.com/Bdaya-Dev/oidc/commit/8931319937b9c263abae9ac873433dd6bd5fa637))

#### `oidc_macos` - `v0.7.0+5`

 - **DOCS**: Add openid certification mark ([#240](https://github.com/Bdaya-Dev/oidc/issues/240)). ([89313199](https://github.com/Bdaya-Dev/oidc/commit/8931319937b9c263abae9ac873433dd6bd5fa637))

#### `oidc_platform_interface` - `v0.6.0+9`

 - **DOCS**: Add openid certification mark ([#240](https://github.com/Bdaya-Dev/oidc/issues/240)). ([89313199](https://github.com/Bdaya-Dev/oidc/commit/8931319937b9c263abae9ac873433dd6bd5fa637))

#### `oidc_web` - `v0.6.0+9`

 - **DOCS**: Add openid certification mark ([#240](https://github.com/Bdaya-Dev/oidc/issues/240)). ([89313199](https://github.com/Bdaya-Dev/oidc/commit/8931319937b9c263abae9ac873433dd6bd5fa637))

#### `oidc_web_core` - `v0.3.1+3`

 - **DOCS**: Add openid certification mark ([#240](https://github.com/Bdaya-Dev/oidc/issues/240)). ([89313199](https://github.com/Bdaya-Dev/oidc/commit/8931319937b9c263abae9ac873433dd6bd5fa637))

#### `oidc_windows` - `v0.3.1+14`

 - **DOCS**: Add openid certification mark ([#240](https://github.com/Bdaya-Dev/oidc/issues/240)). ([89313199](https://github.com/Bdaya-Dev/oidc/commit/8931319937b9c263abae9ac873433dd6bd5fa637))


## 2025-06-12

### Changes

---

Packages with breaking changes:

 - There are no breaking changes in this release.

Packages with other changes:

 - [`oidc_core` - `v0.14.2`](#oidc_core---v0142)
 - [`oidc_platform_interface` - `v0.6.0+8`](#oidc_platform_interface---v0608)
 - [`oidc_desktop` - `v0.6.1+1`](#oidc_desktop---v0611)
 - [`oidc_ios` - `v0.7.0+4`](#oidc_ios---v0704)
 - [`oidc_flutter_appauth` - `v0.6.0+4`](#oidc_flutter_appauth---v0604)
 - [`oidc_macos` - `v0.7.0+4`](#oidc_macos---v0704)
 - [`oidc_web` - `v0.6.0+8`](#oidc_web---v0608)
 - [`oidc_android` - `v0.7.0+4`](#oidc_android---v0704)
 - [`oidc_default_store` - `v0.4.0+2`](#oidc_default_store---v0402)
 - [`oidc_linux` - `v0.4.1+1`](#oidc_linux---v0411)
 - [`oidc` - `v0.12.1+1`](#oidc---v01211)
 - [`oidc_windows` - `v0.3.1+13`](#oidc_windows---v03113)
 - [`oidc_web_core` - `v0.3.1+2`](#oidc_web_core---v0312)

Packages with dependency updates only:

> Packages listed below depend on other packages in this workspace that have had changes. Their versions have been incremented to bump the minimum dependency versions of the packages they depend upon in this project.

 - `oidc_platform_interface` - `v0.6.0+8`
 - `oidc_desktop` - `v0.6.1+1`
 - `oidc_ios` - `v0.7.0+4`
 - `oidc_flutter_appauth` - `v0.6.0+4`
 - `oidc_macos` - `v0.7.0+4`
 - `oidc_web` - `v0.6.0+8`
 - `oidc_android` - `v0.7.0+4`
 - `oidc_default_store` - `v0.4.0+2`
 - `oidc_linux` - `v0.4.1+1`
 - `oidc` - `v0.12.1+1`
 - `oidc_windows` - `v0.3.1+13`
 - `oidc_web_core` - `v0.3.1+2`

---

#### `oidc_core` - `v0.14.2`

 - **REFACTOR**: remove unnecessary library declaration and test annotation from device_authorization_test.dart. ([a8886cfe](https://github.com/Bdaya-Dev/oidc/commit/a8886cfe5c431612be2e3b7dd1db98db53dd6356))
 - **FEAT**: add token revocation methods to OidcUserManager. ([4850788f](https://github.com/Bdaya-Dev/oidc/commit/4850788f72f759479c67b16776ff4c43bc3f6b47))
 - **FEAT**: add token revocation support with request and response models. ([a6b635f0](https://github.com/Bdaya-Dev/oidc/commit/a6b635f03659f486bebfe3c53d7df0a26e3a5b4c))


## 2025-06-12

### Changes

---

Packages with breaking changes:

 - There are no breaking changes in this release.

Packages with other changes:

 - [`oidc` - `v0.12.1`](#oidc---v0121)
 - [`oidc_core` - `v0.14.1`](#oidc_core---v0141)
 - [`oidc_desktop` - `v0.6.1`](#oidc_desktop---v061)
 - [`oidc_linux` - `v0.4.1`](#oidc_linux---v041)
 - [`oidc_android` - `v0.7.0+3`](#oidc_android---v0703)
 - [`oidc_default_store` - `v0.4.0+1`](#oidc_default_store---v0401)
 - [`oidc_ios` - `v0.7.0+3`](#oidc_ios---v0703)
 - [`oidc_flutter_appauth` - `v0.6.0+3`](#oidc_flutter_appauth---v0603)
 - [`oidc_macos` - `v0.7.0+3`](#oidc_macos---v0703)
 - [`oidc_platform_interface` - `v0.6.0+7`](#oidc_platform_interface---v0607)
 - [`oidc_web_core` - `v0.3.1+1`](#oidc_web_core---v0311)
 - [`oidc_web` - `v0.6.0+7`](#oidc_web---v0607)
 - [`oidc_windows` - `v0.3.1+12`](#oidc_windows---v03112)

Packages with dependency updates only:

> Packages listed below depend on other packages in this workspace that have had changes. Their versions have been incremented to bump the minimum dependency versions of the packages they depend upon in this project.

 - `oidc_android` - `v0.7.0+3`
 - `oidc_default_store` - `v0.4.0+1`
 - `oidc_ios` - `v0.7.0+3`
 - `oidc_flutter_appauth` - `v0.6.0+3`
 - `oidc_macos` - `v0.7.0+3`
 - `oidc_platform_interface` - `v0.6.0+7`
 - `oidc_web_core` - `v0.3.1+1`
 - `oidc_web` - `v0.6.0+7`
 - `oidc_windows` - `v0.3.1+12`

---

#### `oidc` - `v0.12.1`

 - **FEAT**: update changelogs to reflect breaking changes and new features for multiple OIDC platforms. ([4caca121](https://github.com/Bdaya-Dev/oidc/commit/4caca121f63fd21d71aaffa2730b092fc26a7da5))

#### `oidc_core` - `v0.14.1`

 - **FEAT**: update changelogs to reflect breaking changes and new features for multiple OIDC platforms. ([4caca121](https://github.com/Bdaya-Dev/oidc/commit/4caca121f63fd21d71aaffa2730b092fc26a7da5))

#### `oidc_desktop` - `v0.6.1`

 - **FEAT**: update changelogs to reflect breaking changes and new features for multiple OIDC platforms. ([4caca121](https://github.com/Bdaya-Dev/oidc/commit/4caca121f63fd21d71aaffa2730b092fc26a7da5))

#### `oidc_linux` - `v0.4.1`

 - **FEAT**: update changelogs to reflect breaking changes and new features for multiple OIDC platforms. ([4caca121](https://github.com/Bdaya-Dev/oidc/commit/4caca121f63fd21d71aaffa2730b092fc26a7da5))

# Change Log

All notable changes to this project will be documented in this file.
See [Conventional Commits](https://conventionalcommits.org) for commit guidelines.

## 2025-06-12

### Changes

---

Packages with breaking changes:

 - [`oidc_linux` - `v0.4.0`](#oidc_linux---v040)

Packages with other changes:

 - [`oidc` - `v0.12.0`](#oidc---v0120)
 - [`oidc_core` - `v0.14.0`](#oidc_core---v0140)
 - [`oidc_default_store` - `v0.4.0`](#oidc_default_store---v040)
 - [`oidc_desktop` - `v0.6.0`](#oidc_desktop---v060)
 - [`oidc_web_core` - `v0.3.1`](#oidc_web_core---v031)
 - [`oidc_android` - `v0.7.0+2`](#oidc_android---v0702)
 - [`oidc_flutter_appauth` - `v0.6.0+2`](#oidc_flutter_appauth---v0602)
 - [`oidc_ios` - `v0.7.0+2`](#oidc_ios---v0702)
 - [`oidc_macos` - `v0.7.0+2`](#oidc_macos---v0702)
 - [`oidc_platform_interface` - `v0.6.0+6`](#oidc_platform_interface---v0606)
 - [`oidc_web` - `v0.6.0+6`](#oidc_web---v0606)
 - [`oidc_windows` - `v0.3.1+11`](#oidc_windows---v03111)

Packages with dependency updates only:

> Packages listed below depend on other packages in this workspace that have had changes. Their versions have been incremented to bump the minimum dependency versions of the packages they depend upon in this project.

 - `oidc_android` - `v0.7.0+2`
 - `oidc_flutter_appauth` - `v0.6.0+2`
 - `oidc_ios` - `v0.7.0+2`
 - `oidc_macos` - `v0.7.0+2`
 - `oidc_platform_interface` - `v0.6.0+6`
 - `oidc_web` - `v0.6.0+6`
 - `oidc_windows` - `v0.3.1+11`

---

#### `oidc_linux` - `v0.4.0`

 - **DOCS**: Document multi-manager support. ([0b6090ad](https://github.com/Bdaya-Dev/oidc/commit/0b6090ad266838bd39d139201b68d44351a5ab7c))

#### `oidc` - `v0.12.0`

 - **FEAT**: Enhance OIDC store with manager ID support. ([56f42f2d](https://github.com/Bdaya-Dev/oidc/commit/56f42f2d67fd97c587611870e412de8cb357c4e4))

#### `oidc_core` - `v0.14.0`

 - **FEAT**: implement custom URL launcher for OidcLinux platform. ([11d901fe](https://github.com/Bdaya-Dev/oidc/commit/11d901fede70dd8aaa9cb03df18c392142895ccb))
 - **FEAT**: enhance OIDC conformance token handling in integration tests and user manager. ([1947c29f](https://github.com/Bdaya-Dev/oidc/commit/1947c29fbd9ab20d0bd62065f697dac2fba1f682))
 - **FEAT**: Enhance OIDC store with manager ID support. ([56f42f2d](https://github.com/Bdaya-Dev/oidc/commit/56f42f2d67fd97c587611870e412de8cb357c4e4))

#### `oidc_default_store` - `v0.4.0`

 - **FEAT**: Enhance OIDC store with manager ID support. ([56f42f2d](https://github.com/Bdaya-Dev/oidc/commit/56f42f2d67fd97c587611870e412de8cb357c4e4))

#### `oidc_desktop` - `v0.6.0`

 - **FIX**: enable headless mode for Chrome in default Linux applications setup. ([dda1c2dc](https://github.com/Bdaya-Dev/oidc/commit/dda1c2dc9f43a034d553eb043294b80e000f82f3))
 - **FEAT**: implement custom URL launcher for OidcLinux platform. ([11d901fe](https://github.com/Bdaya-Dev/oidc/commit/11d901fede70dd8aaa9cb03df18c392142895ccb))
 - **FEAT**: improve auth URL launching with enhanced error handling and logging. ([58f3881a](https://github.com/Bdaya-Dev/oidc/commit/58f3881a3e629896acf933862bb1e6a131bb6b4e))

#### `oidc_web_core` - `v0.3.1`

 - **FEAT**: Enhance OIDC store with manager ID support. ([56f42f2d](https://github.com/Bdaya-Dev/oidc/commit/56f42f2d67fd97c587611870e412de8cb357c4e4))

# Change Log

All notable changes to this project will be documented in this file.
See [Conventional Commits](https://conventionalcommits.org) for commit guidelines.

## 2025-06-06

### Changes

---

Packages with breaking changes:

 - [`oidc` - `v0.11.0`](#oidc---v0110)
 - [`oidc_core` - `v0.13.0`](#oidc_core---v0130)
 - [`oidc_default_store` - `v0.3.0`](#oidc_default_store---v030)

Packages with other changes:

 - [`oidc_web_core` - `v0.3.0+5`](#oidc_web_core---v0305)
 - [`oidc_desktop` - `v0.5.0+5`](#oidc_desktop---v0505)
 - [`oidc_ios` - `v0.7.0+1`](#oidc_ios---v0701)
 - [`oidc_platform_interface` - `v0.6.0+5`](#oidc_platform_interface---v0605)
 - [`oidc_macos` - `v0.7.0+1`](#oidc_macos---v0701)
 - [`oidc_android` - `v0.7.0+1`](#oidc_android---v0701)
 - [`oidc_web` - `v0.6.0+5`](#oidc_web---v0605)
 - [`oidc_linux` - `v0.3.0+16`](#oidc_linux---v03016)
 - [`oidc_flutter_appauth` - `v0.6.0+1`](#oidc_flutter_appauth---v0601)
 - [`oidc_windows` - `v0.3.1+10`](#oidc_windows---v03110)

Packages with dependency updates only:

> Packages listed below depend on other packages in this workspace that have had changes. Their versions have been incremented to bump the minimum dependency versions of the packages they depend upon in this project.

 - `oidc_web_core` - `v0.3.0+5`
 - `oidc_desktop` - `v0.5.0+5`
 - `oidc_ios` - `v0.7.0+1`
 - `oidc_platform_interface` - `v0.6.0+5`
 - `oidc_macos` - `v0.7.0+1`
 - `oidc_android` - `v0.7.0+1`
 - `oidc_web` - `v0.6.0+5`
 - `oidc_linux` - `v0.3.0+16`
 - `oidc_flutter_appauth` - `v0.6.0+1`
 - `oidc_windows` - `v0.3.1+10`

---

#### `oidc` - `v0.11.0`

 - **BREAKING** **FEAT**: support hooks ([#228](https://github.com/Bdaya-Dev/oidc/issues/228)). ([f2d9d9c6](https://github.com/Bdaya-Dev/oidc/commit/f2d9d9c692e0cf0baac36f186be337ff62e142df))

#### `oidc_core` - `v0.13.0`

 - **BREAKING** **FEAT**: support hooks ([#228](https://github.com/Bdaya-Dev/oidc/issues/228)). ([f2d9d9c6](https://github.com/Bdaya-Dev/oidc/commit/f2d9d9c692e0cf0baac36f186be337ff62e142df))

#### `oidc_default_store` - `v0.3.0`

 - **FIX**: oidc_default_store init() loads the shared preferences again and does not check if already given in ctor [#226](https://github.com/Bdaya-Dev/oidc/issues/226). ([111b0a98](https://github.com/Bdaya-Dev/oidc/commit/111b0a98e2eb57b32ab3c9ace3d9b543a2683f34))
 - **BREAKING** **FEAT**: support hooks ([#228](https://github.com/Bdaya-Dev/oidc/issues/228)). ([f2d9d9c6](https://github.com/Bdaya-Dev/oidc/commit/f2d9d9c692e0cf0baac36f186be337ff62e142df))


## 2025-04-16

### Changes

---

Packages with breaking changes:

 - [`oidc` - `v0.10.0`](#oidc---v0100)
 - [`oidc_android` - `v0.7.0`](#oidc_android---v070)
 - [`oidc_core` - `v0.12.0`](#oidc_core---v0120)
 - [`oidc_flutter_appauth` - `v0.6.0`](#oidc_flutter_appauth---v060)
 - [`oidc_ios` - `v0.7.0`](#oidc_ios---v070)
 - [`oidc_macos` - `v0.7.0`](#oidc_macos---v070)

Packages with other changes:

 - [`oidc_default_store` - `v0.2.0+15`](#oidc_default_store---v02015)
 - [`oidc_platform_interface` - `v0.6.0+4`](#oidc_platform_interface---v0604)
 - [`oidc_web_core` - `v0.3.0+4`](#oidc_web_core---v0304)
 - [`oidc_linux` - `v0.3.0+15`](#oidc_linux---v03015)
 - [`oidc_windows` - `v0.3.1+9`](#oidc_windows---v0319)
 - [`oidc_desktop` - `v0.5.0+4`](#oidc_desktop---v0504)
 - [`oidc_web` - `v0.6.0+4`](#oidc_web---v0604)

Packages with dependency updates only:

> Packages listed below depend on other packages in this workspace that have had changes. Their versions have been incremented to bump the minimum dependency versions of the packages they depend upon in this project.

 - `oidc_linux` - `v0.3.0+15`
 - `oidc_windows` - `v0.3.1+9`
 - `oidc_desktop` - `v0.5.0+4`
 - `oidc_web` - `v0.6.0+4`

---

#### `oidc` - `v0.10.0`

 - **REFACTOR**: minor lints and refactors. ([5ab9af70](https://github.com/Bdaya-Dev/oidc/commit/5ab9af70140be2a11f54d62a9d93c9c6edc9e554))
 - **BREAKING** **CHORE**(deps): upgrade flutter_appauth to v9.0.0 ([#199](https://github.com/Bdaya-Dev/oidc/issues/199)). ([f027af34](https://github.com/Bdaya-Dev/oidc/commit/f027af3460a833780cc77ed2cce11f692c7a8ce5))

#### `oidc_android` - `v0.7.0`

 - **BREAKING** **CHORE**(deps): upgrade flutter_appauth to v9.0.0 ([#199](https://github.com/Bdaya-Dev/oidc/issues/199)). ([f027af34](https://github.com/Bdaya-Dev/oidc/commit/f027af3460a833780cc77ed2cce11f692c7a8ce5))

#### `oidc_core` - `v0.12.0`

 - **REFACTOR**: minor lints and refactors. ([5ab9af70](https://github.com/Bdaya-Dev/oidc/commit/5ab9af70140be2a11f54d62a9d93c9c6edc9e554))
 - **BREAKING** **CHORE**(deps): upgrade flutter_appauth to v9.0.0 ([#199](https://github.com/Bdaya-Dev/oidc/issues/199)). ([f027af34](https://github.com/Bdaya-Dev/oidc/commit/f027af3460a833780cc77ed2cce11f692c7a8ce5))

#### `oidc_flutter_appauth` - `v0.6.0`

 - **BREAKING** **CHORE**(deps): upgrade flutter_appauth to v9.0.0 ([#199](https://github.com/Bdaya-Dev/oidc/issues/199)). ([f027af34](https://github.com/Bdaya-Dev/oidc/commit/f027af3460a833780cc77ed2cce11f692c7a8ce5))

#### `oidc_ios` - `v0.7.0`

 - **REFACTOR**: minor lints and refactors. ([5ab9af70](https://github.com/Bdaya-Dev/oidc/commit/5ab9af70140be2a11f54d62a9d93c9c6edc9e554))
 - **BREAKING** **CHORE**(deps): upgrade flutter_appauth to v9.0.0 ([#199](https://github.com/Bdaya-Dev/oidc/issues/199)). ([f027af34](https://github.com/Bdaya-Dev/oidc/commit/f027af3460a833780cc77ed2cce11f692c7a8ce5))

#### `oidc_macos` - `v0.7.0`

 - **BREAKING** **CHORE**(deps): upgrade flutter_appauth to v9.0.0 ([#199](https://github.com/Bdaya-Dev/oidc/issues/199)). ([f027af34](https://github.com/Bdaya-Dev/oidc/commit/f027af3460a833780cc77ed2cce11f692c7a8ce5))

#### `oidc_default_store` - `v0.2.0+15`

 - **REFACTOR**: minor lints and refactors. ([5ab9af70](https://github.com/Bdaya-Dev/oidc/commit/5ab9af70140be2a11f54d62a9d93c9c6edc9e554))

#### `oidc_platform_interface` - `v0.6.0+4`

 - **REFACTOR**: minor lints and refactors. ([5ab9af70](https://github.com/Bdaya-Dev/oidc/commit/5ab9af70140be2a11f54d62a9d93c9c6edc9e554))

#### `oidc_web_core` - `v0.3.0+4`

 - **REFACTOR**: minor lints and refactors. ([5ab9af70](https://github.com/Bdaya-Dev/oidc/commit/5ab9af70140be2a11f54d62a9d93c9c6edc9e554))


## 2025-04-13

### Changes

---

Packages with breaking changes:

 - [`oidc_core` - `v0.11.0`](#oidc_core---v0110)

Packages with other changes:

 - [`oidc_platform_interface` - `v0.6.0+3`](#oidc_platform_interface---v0603)
 - [`oidc_android` - `v0.6.0+3`](#oidc_android---v0603)
 - [`oidc_linux` - `v0.3.0+14`](#oidc_linux---v03014)
 - [`oidc_ios` - `v0.6.0+3`](#oidc_ios---v0603)
 - [`oidc_windows` - `v0.3.1+8`](#oidc_windows---v0318)
 - [`oidc_flutter_appauth` - `v0.5.0+3`](#oidc_flutter_appauth---v0503)
 - [`oidc_macos` - `v0.6.0+3`](#oidc_macos---v0603)
 - [`oidc_desktop` - `v0.5.0+3`](#oidc_desktop---v0503)
 - [`oidc_default_store` - `v0.2.0+14`](#oidc_default_store---v02014)
 - [`oidc_web_core` - `v0.3.0+3`](#oidc_web_core---v0303)
 - [`oidc_web` - `v0.6.0+3`](#oidc_web---v0603)
 - [`oidc` - `v0.9.0+3`](#oidc---v0903)

Packages with dependency updates only:

> Packages listed below depend on other packages in this workspace that have had changes. Their versions have been incremented to bump the minimum dependency versions of the packages they depend upon in this project.

 - `oidc_platform_interface` - `v0.6.0+3`
 - `oidc_android` - `v0.6.0+3`
 - `oidc_linux` - `v0.3.0+14`
 - `oidc_ios` - `v0.6.0+3`
 - `oidc_windows` - `v0.3.1+8`
 - `oidc_flutter_appauth` - `v0.5.0+3`
 - `oidc_macos` - `v0.6.0+3`
 - `oidc_desktop` - `v0.5.0+3`
 - `oidc_default_store` - `v0.2.0+14`
 - `oidc_web_core` - `v0.3.0+3`
 - `oidc_web` - `v0.6.0+3`
 - `oidc` - `v0.9.0+3`

---

#### `oidc_core` - `v0.11.0`

 - **FIX**: set idTokenHint null if no postLogoutRedirectUri set ([#192](https://github.com/Bdaya-Dev/oidc/issues/192)). ([bcf47cbd](https://github.com/Bdaya-Dev/oidc/commit/bcf47cbde8c36619ce89055b296fd162eb3c30f9))
 - **BREAKING** **CHORE**: regenerate files with new json serializer. ([35523a61](https://github.com/Bdaya-Dev/oidc/commit/35523a617753d3058e7065be79b2a4cf2f322199))


## 2025-04-12

### Changes

---

Packages with breaking changes:

 - [`oidc_core` - `v0.10.0`](#oidc_core---v0100)

Packages with other changes:

 - [`oidc_platform_interface` - `v0.6.0+2`](#oidc_platform_interface---v0602)
 - [`oidc_linux` - `v0.3.0+13`](#oidc_linux---v03013)
 - [`oidc_android` - `v0.6.0+2`](#oidc_android---v0602)
 - [`oidc_ios` - `v0.6.0+2`](#oidc_ios---v0602)
 - [`oidc_windows` - `v0.3.1+7`](#oidc_windows---v0317)
 - [`oidc_flutter_appauth` - `v0.5.0+2`](#oidc_flutter_appauth---v0502)
 - [`oidc_macos` - `v0.6.0+2`](#oidc_macos---v0602)
 - [`oidc_desktop` - `v0.5.0+2`](#oidc_desktop---v0502)
 - [`oidc_web_core` - `v0.3.0+2`](#oidc_web_core---v0302)
 - [`oidc_default_store` - `v0.2.0+13`](#oidc_default_store---v02013)
 - [`oidc_web` - `v0.6.0+2`](#oidc_web---v0602)
 - [`oidc` - `v0.9.0+2`](#oidc---v0902)

Packages with dependency updates only:

> Packages listed below depend on other packages in this workspace that have had changes. Their versions have been incremented to bump the minimum dependency versions of the packages they depend upon in this project.

 - `oidc_platform_interface` - `v0.6.0+2`
 - `oidc_linux` - `v0.3.0+13`
 - `oidc_android` - `v0.6.0+2`
 - `oidc_ios` - `v0.6.0+2`
 - `oidc_windows` - `v0.3.1+7`
 - `oidc_flutter_appauth` - `v0.5.0+2`
 - `oidc_macos` - `v0.6.0+2`
 - `oidc_desktop` - `v0.5.0+2`
 - `oidc_web_core` - `v0.3.0+2`
 - `oidc_default_store` - `v0.2.0+13`
 - `oidc_web` - `v0.6.0+2`
 - `oidc` - `v0.9.0+2`

---

#### `oidc_core` - `v0.10.0`

 - **BREAKING** **FEAT**: minimal implement nonce hashing  ([#172](https://github.com/Bdaya-Dev/oidc/issues/172)). ([d4daf387](https://github.com/Bdaya-Dev/oidc/commit/d4daf387b660332513fcb13dcd1e855098c566ee))


## 2024-11-27

### Changes

---

Packages with breaking changes:

 - There are no breaking changes in this release.

Packages with other changes:

 - [`oidc_core` - `v0.9.1`](#oidc_core---v091)
 - [`oidc` - `v0.9.0+1`](#oidc---v0901)
 - [`oidc_flutter_appauth` - `v0.5.0+1`](#oidc_flutter_appauth---v0501)
 - [`oidc_desktop` - `v0.5.0+1`](#oidc_desktop---v0501)
 - [`oidc_ios` - `v0.6.0+1`](#oidc_ios---v0601)
 - [`oidc_web` - `v0.6.0+1`](#oidc_web---v0601)
 - [`oidc_android` - `v0.6.0+1`](#oidc_android---v0601)
 - [`oidc_default_store` - `v0.2.0+12`](#oidc_default_store---v02012)
 - [`oidc_platform_interface` - `v0.6.0+1`](#oidc_platform_interface---v0601)
 - [`oidc_windows` - `v0.3.1+6`](#oidc_windows---v0316)
 - [`oidc_linux` - `v0.3.0+12`](#oidc_linux---v03012)
 - [`oidc_web_core` - `v0.3.0+1`](#oidc_web_core---v0301)
 - [`oidc_macos` - `v0.6.0+1`](#oidc_macos---v0601)

Packages with dependency updates only:

> Packages listed below depend on other packages in this workspace that have had changes. Their versions have been incremented to bump the minimum dependency versions of the packages they depend upon in this project.

 - `oidc` - `v0.9.0+1`
 - `oidc_flutter_appauth` - `v0.5.0+1`
 - `oidc_desktop` - `v0.5.0+1`
 - `oidc_ios` - `v0.6.0+1`
 - `oidc_web` - `v0.6.0+1`
 - `oidc_android` - `v0.6.0+1`
 - `oidc_default_store` - `v0.2.0+12`
 - `oidc_platform_interface` - `v0.6.0+1`
 - `oidc_windows` - `v0.3.1+6`
 - `oidc_linux` - `v0.3.0+12`
 - `oidc_web_core` - `v0.3.0+1`
 - `oidc_macos` - `v0.6.0+1`

---

#### `oidc_core` - `v0.9.1`

 - **FEAT**: Added `OidcTokenExpiredEvent` and `OidcTokenExpiringEvent` ([#91](https://github.com/Bdaya-Dev/oidc/issues/91)). ([85ba41ce](https://github.com/Bdaya-Dev/oidc/commit/85ba41cef689b852e102a65ec6550580489fb4bc))


## 2024-11-24

### Changes

---

Packages with breaking changes:

 - [`oidc` - `v0.9.0`](#oidc---v090)
 - [`oidc_android` - `v0.6.0`](#oidc_android---v060)
 - [`oidc_core` - `v0.9.0`](#oidc_core---v090)
 - [`oidc_desktop` - `v0.5.0`](#oidc_desktop---v050)
 - [`oidc_flutter_appauth` - `v0.5.0`](#oidc_flutter_appauth---v050)
 - [`oidc_ios` - `v0.6.0`](#oidc_ios---v060)
 - [`oidc_macos` - `v0.6.0`](#oidc_macos---v060)
 - [`oidc_platform_interface` - `v0.6.0`](#oidc_platform_interface---v060)
 - [`oidc_web` - `v0.6.0`](#oidc_web---v060)
 - [`oidc_web_core` - `v0.3.0`](#oidc_web_core---v030)

Packages with other changes:

 - [`oidc_default_store` - `v0.2.0+11`](#oidc_default_store---v02011)
 - [`oidc_windows` - `v0.3.1+5`](#oidc_windows---v0315)
 - [`oidc_linux` - `v0.3.0+11`](#oidc_linux---v03011)

Packages with dependency updates only:

> Packages listed below depend on other packages in this workspace that have had changes. Their versions have been incremented to bump the minimum dependency versions of the packages they depend upon in this project.

 - `oidc_default_store` - `v0.2.0+11`
 - `oidc_windows` - `v0.3.1+5`
 - `oidc_linux` - `v0.3.0+11`

---

#### `oidc` - `v0.9.0`

 - **FIX**: oidc not passing options properly. ([b2fdf5fe](https://github.com/Bdaya-Dev/oidc/commit/b2fdf5fe38787e0b1d89c192545accefa99f9a7d))
 - **FEAT**: support offline auth. ([cced6013](https://github.com/Bdaya-Dev/oidc/commit/cced601362d32ce3b4ac402f78fcc48da10225c6))
 - **DOCS**: update changelogs. ([b0ffeb43](https://github.com/Bdaya-Dev/oidc/commit/b0ffeb43744db5a794b948958d8ec935c8eaef32))
 - **BREAKING** **FIX**: Opening in new tab not working reliably in Safari for iOS [#31](https://github.com/Bdaya-Dev/oidc/issues/31). ([2e30028b](https://github.com/Bdaya-Dev/oidc/commit/2e30028b79f7ed1e7835d4656278b022a9c0ec62))

#### `oidc_android` - `v0.6.0`

 - **BREAKING** **FIX**: Opening in new tab not working reliably in Safari for iOS [#31](https://github.com/Bdaya-Dev/oidc/issues/31). ([2e30028b](https://github.com/Bdaya-Dev/oidc/commit/2e30028b79f7ed1e7835d4656278b022a9c0ec62))

#### `oidc_core` - `v0.9.0`

 - **FIX**: expand successful status range to include 300-399 status code to allow for 304 , see. ([717d5330](https://github.com/Bdaya-Dev/oidc/commit/717d5330e54f7e96556f69954c8c164c9fac85d8))
 - **FIX**: improve OidcEndpoints error handling. ([5f15c774](https://github.com/Bdaya-Dev/oidc/commit/5f15c7745e9e01264b3b3fe5af27eaef5a4c7738))
 - **FIX**: update oidc_web_core version. ([2717b23c](https://github.com/Bdaya-Dev/oidc/commit/2717b23c6808502f8121d0ee195edaeec26a5ab5))
 - **FEAT**: support offline auth. ([cced6013](https://github.com/Bdaya-Dev/oidc/commit/cced601362d32ce3b4ac402f78fcc48da10225c6))
 - **FEAT**: add keepUnverifiedTokens and keepExpiredTokens to user manager settings. ([117931bd](https://github.com/Bdaya-Dev/oidc/commit/117931bd580ac04be16bc3e3d39c49c6a0077bb1))
 - **FEAT**: add getIdToken to OidcUserManagerSettings. ([dceabc89](https://github.com/Bdaya-Dev/oidc/commit/dceabc89df5ecdc6cafe54b7411b8208b485b370))
 - **FEAT**: updated oidc_core example. ([676657b1](https://github.com/Bdaya-Dev/oidc/commit/676657b1f12f54d034947d8d85ca34da9c316816))
 - **DOCS**: update changelogs. ([b0ffeb43](https://github.com/Bdaya-Dev/oidc/commit/b0ffeb43744db5a794b948958d8ec935c8eaef32))
 - **BREAKING** **FIX**: Opening in new tab not working reliably in Safari for iOS [#31](https://github.com/Bdaya-Dev/oidc/issues/31). ([2e30028b](https://github.com/Bdaya-Dev/oidc/commit/2e30028b79f7ed1e7835d4656278b022a9c0ec62))

#### `oidc_desktop` - `v0.5.0`

 - **FIX**: typo in oidc_desktop. ([a6f67bd8](https://github.com/Bdaya-Dev/oidc/commit/a6f67bd8dd514bfa397649624272df550737e23e))
 - **BREAKING** **FIX**: Opening in new tab not working reliably in Safari for iOS [#31](https://github.com/Bdaya-Dev/oidc/issues/31). ([2e30028b](https://github.com/Bdaya-Dev/oidc/commit/2e30028b79f7ed1e7835d4656278b022a9c0ec62))

#### `oidc_flutter_appauth` - `v0.5.0`

 - **BREAKING** **FIX**: Opening in new tab not working reliably in Safari for iOS [#31](https://github.com/Bdaya-Dev/oidc/issues/31). ([2e30028b](https://github.com/Bdaya-Dev/oidc/commit/2e30028b79f7ed1e7835d4656278b022a9c0ec62))

#### `oidc_ios` - `v0.6.0`

 - **BREAKING** **FIX**: Opening in new tab not working reliably in Safari for iOS [#31](https://github.com/Bdaya-Dev/oidc/issues/31). ([2e30028b](https://github.com/Bdaya-Dev/oidc/commit/2e30028b79f7ed1e7835d4656278b022a9c0ec62))

#### `oidc_macos` - `v0.6.0`

 - **BREAKING** **FIX**: Opening in new tab not working reliably in Safari for iOS [#31](https://github.com/Bdaya-Dev/oidc/issues/31). ([2e30028b](https://github.com/Bdaya-Dev/oidc/commit/2e30028b79f7ed1e7835d4656278b022a9c0ec62))

#### `oidc_platform_interface` - `v0.6.0`

 - **BREAKING** **FIX**: Opening in new tab not working reliably in Safari for iOS [#31](https://github.com/Bdaya-Dev/oidc/issues/31). ([2e30028b](https://github.com/Bdaya-Dev/oidc/commit/2e30028b79f7ed1e7835d4656278b022a9c0ec62))

#### `oidc_web` - `v0.6.0`

 - **FEAT**: depend on oidc_web_core. ([f3331a8e](https://github.com/Bdaya-Dev/oidc/commit/f3331a8e2d3e39c5cb8d7728d104e1bb8d8ece75))
 - **BREAKING** **FIX**: Opening in new tab not working reliably in Safari for iOS [#31](https://github.com/Bdaya-Dev/oidc/issues/31). ([2e30028b](https://github.com/Bdaya-Dev/oidc/commit/2e30028b79f7ed1e7835d4656278b022a9c0ec62))

#### `oidc_web_core` - `v0.3.0`

 - **REVERT**: local version. ([e948477a](https://github.com/Bdaya-Dev/oidc/commit/e948477a7134b36f2cd7f80186632c0a57516afd))
 - **FIX**: [#68](https://github.com/Bdaya-Dev/oidc/issues/68). ([1b30c879](https://github.com/Bdaya-Dev/oidc/commit/1b30c879560bac4bdd02ee8d7771d1ce1764a074))
 - **FIX**: update oidc_web_core version. ([2717b23c](https://github.com/Bdaya-Dev/oidc/commit/2717b23c6808502f8121d0ee195edaeec26a5ab5))
 - **DOCS**: update oidc_web_core readme. ([7a2a3f12](https://github.com/Bdaya-Dev/oidc/commit/7a2a3f123102316c81bfe702351bea01ec925e61))
 - **BREAKING** **FIX**: Opening in new tab not working reliably in Safari for iOS [#31](https://github.com/Bdaya-Dev/oidc/issues/31). ([2e30028b](https://github.com/Bdaya-Dev/oidc/commit/2e30028b79f7ed1e7835d4656278b022a9c0ec62))


## 2024-11-24

### Changes

---

Packages with breaking changes:

 - [`oidc` - `v0.8.0`](#oidc---v080)
 - [`oidc_android` - `v0.5.0`](#oidc_android---v050)
 - [`oidc_core` - `v0.8.0`](#oidc_core---v080)
 - [`oidc_desktop` - `v0.4.0`](#oidc_desktop---v040)
 - [`oidc_flutter_appauth` - `v0.4.0`](#oidc_flutter_appauth---v040)
 - [`oidc_ios` - `v0.5.0`](#oidc_ios---v050)
 - [`oidc_macos` - `v0.5.0`](#oidc_macos---v050)
 - [`oidc_platform_interface` - `v0.5.0`](#oidc_platform_interface---v050)
 - [`oidc_web` - `v0.5.0`](#oidc_web---v050)
 - [`oidc_web_core` - `v0.2.0`](#oidc_web_core---v020)

Packages with other changes:

 - [`oidc_default_store` - `v0.2.0+10`](#oidc_default_store---v02010)
 - [`oidc_windows` - `v0.3.1+4`](#oidc_windows---v0314)
 - [`oidc_linux` - `v0.3.0+10`](#oidc_linux---v03010)

Packages with dependency updates only:

> Packages listed below depend on other packages in this workspace that have had changes. Their versions have been incremented to bump the minimum dependency versions of the packages they depend upon in this project.

 - `oidc_default_store` - `v0.2.0+10`
 - `oidc_windows` - `v0.3.1+4`
 - `oidc_linux` - `v0.3.0+10`

---

#### `oidc` - `v0.8.0`

 - **FIX**: oidc not passing options properly. ([b2fdf5fe](https://github.com/Bdaya-Dev/oidc/commit/b2fdf5fe38787e0b1d89c192545accefa99f9a7d))
 - **FEAT**: support offline auth. ([cced6013](https://github.com/Bdaya-Dev/oidc/commit/cced601362d32ce3b4ac402f78fcc48da10225c6))
 - **DOCS**: update changelogs. ([b0ffeb43](https://github.com/Bdaya-Dev/oidc/commit/b0ffeb43744db5a794b948958d8ec935c8eaef32))
 - **BREAKING** **FIX**: Opening in new tab not working reliably in Safari for iOS [#31](https://github.com/Bdaya-Dev/oidc/issues/31). ([2e30028b](https://github.com/Bdaya-Dev/oidc/commit/2e30028b79f7ed1e7835d4656278b022a9c0ec62))

#### `oidc_android` - `v0.5.0`

 - **BREAKING** **FIX**: Opening in new tab not working reliably in Safari for iOS [#31](https://github.com/Bdaya-Dev/oidc/issues/31). ([2e30028b](https://github.com/Bdaya-Dev/oidc/commit/2e30028b79f7ed1e7835d4656278b022a9c0ec62))

#### `oidc_core` - `v0.8.0`

 - **FIX**: expand successful status range to include 300-399 status code to allow for 304 , see. ([717d5330](https://github.com/Bdaya-Dev/oidc/commit/717d5330e54f7e96556f69954c8c164c9fac85d8))
 - **FIX**: improve OidcEndpoints error handling. ([5f15c774](https://github.com/Bdaya-Dev/oidc/commit/5f15c7745e9e01264b3b3fe5af27eaef5a4c7738))
 - **FIX**: update oidc_web_core version. ([2717b23c](https://github.com/Bdaya-Dev/oidc/commit/2717b23c6808502f8121d0ee195edaeec26a5ab5))
 - **FEAT**: support offline auth. ([cced6013](https://github.com/Bdaya-Dev/oidc/commit/cced601362d32ce3b4ac402f78fcc48da10225c6))
 - **FEAT**: add keepUnverifiedTokens and keepExpiredTokens to user manager settings. ([117931bd](https://github.com/Bdaya-Dev/oidc/commit/117931bd580ac04be16bc3e3d39c49c6a0077bb1))
 - **FEAT**: add getIdToken to OidcUserManagerSettings. ([dceabc89](https://github.com/Bdaya-Dev/oidc/commit/dceabc89df5ecdc6cafe54b7411b8208b485b370))
 - **FEAT**: updated oidc_core example. ([676657b1](https://github.com/Bdaya-Dev/oidc/commit/676657b1f12f54d034947d8d85ca34da9c316816))
 - **DOCS**: update changelogs. ([b0ffeb43](https://github.com/Bdaya-Dev/oidc/commit/b0ffeb43744db5a794b948958d8ec935c8eaef32))
 - **BREAKING** **FIX**: Opening in new tab not working reliably in Safari for iOS [#31](https://github.com/Bdaya-Dev/oidc/issues/31). ([2e30028b](https://github.com/Bdaya-Dev/oidc/commit/2e30028b79f7ed1e7835d4656278b022a9c0ec62))

#### `oidc_desktop` - `v0.4.0`

 - **FIX**: typo in oidc_desktop. ([a6f67bd8](https://github.com/Bdaya-Dev/oidc/commit/a6f67bd8dd514bfa397649624272df550737e23e))
 - **BREAKING** **FIX**: Opening in new tab not working reliably in Safari for iOS [#31](https://github.com/Bdaya-Dev/oidc/issues/31). ([2e30028b](https://github.com/Bdaya-Dev/oidc/commit/2e30028b79f7ed1e7835d4656278b022a9c0ec62))

#### `oidc_flutter_appauth` - `v0.4.0`

 - **BREAKING** **FIX**: Opening in new tab not working reliably in Safari for iOS [#31](https://github.com/Bdaya-Dev/oidc/issues/31). ([2e30028b](https://github.com/Bdaya-Dev/oidc/commit/2e30028b79f7ed1e7835d4656278b022a9c0ec62))

#### `oidc_ios` - `v0.5.0`

 - **BREAKING** **FIX**: Opening in new tab not working reliably in Safari for iOS [#31](https://github.com/Bdaya-Dev/oidc/issues/31). ([2e30028b](https://github.com/Bdaya-Dev/oidc/commit/2e30028b79f7ed1e7835d4656278b022a9c0ec62))

#### `oidc_macos` - `v0.5.0`

 - **BREAKING** **FIX**: Opening in new tab not working reliably in Safari for iOS [#31](https://github.com/Bdaya-Dev/oidc/issues/31). ([2e30028b](https://github.com/Bdaya-Dev/oidc/commit/2e30028b79f7ed1e7835d4656278b022a9c0ec62))

#### `oidc_platform_interface` - `v0.5.0`

 - **BREAKING** **FIX**: Opening in new tab not working reliably in Safari for iOS [#31](https://github.com/Bdaya-Dev/oidc/issues/31). ([2e30028b](https://github.com/Bdaya-Dev/oidc/commit/2e30028b79f7ed1e7835d4656278b022a9c0ec62))

#### `oidc_web` - `v0.5.0`

 - **FEAT**: depend on oidc_web_core. ([f3331a8e](https://github.com/Bdaya-Dev/oidc/commit/f3331a8e2d3e39c5cb8d7728d104e1bb8d8ece75))
 - **BREAKING** **FIX**: Opening in new tab not working reliably in Safari for iOS [#31](https://github.com/Bdaya-Dev/oidc/issues/31). ([2e30028b](https://github.com/Bdaya-Dev/oidc/commit/2e30028b79f7ed1e7835d4656278b022a9c0ec62))

#### `oidc_web_core` - `v0.2.0`

 - **FIX**: [#68](https://github.com/Bdaya-Dev/oidc/issues/68). ([1b30c879](https://github.com/Bdaya-Dev/oidc/commit/1b30c879560bac4bdd02ee8d7771d1ce1764a074))
 - **FIX**: update oidc_web_core version. ([2717b23c](https://github.com/Bdaya-Dev/oidc/commit/2717b23c6808502f8121d0ee195edaeec26a5ab5))
 - **DOCS**: update oidc_web_core readme. ([7a2a3f12](https://github.com/Bdaya-Dev/oidc/commit/7a2a3f123102316c81bfe702351bea01ec925e61))
 - **BREAKING** **FIX**: Opening in new tab not working reliably in Safari for iOS [#31](https://github.com/Bdaya-Dev/oidc/issues/31). ([2e30028b](https://github.com/Bdaya-Dev/oidc/commit/2e30028b79f7ed1e7835d4656278b022a9c0ec62))

