## 6.0.0

> Note: This release has breaking changes.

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

## 5.0.2

 - **FIX**(ci): respect GitHub's 5-concurrent-macOS-jobs cap, un-shard macos. ([79e50312](https://github.com/Bdaya-Dev/oidc/commit/79e50312fe385d5cf27f1c304c2bf0ee989d2254))

## 5.0.1

 - Update a dependency to the latest release.

## 5.0.0

> Upgrading? See [Upgrading to oidc 5.0](https://bdaya-dev.github.io/oidc/migration/oidc-5/).

> Note: This release has breaking changes.

 - **FIX**(example): stop corrupting the web conformance POST through cors-proxy. ([4eea7cd8](https://github.com/Bdaya-Dev/oidc/commit/4eea7cd840c208582eaf873a0d34ce54e7e2a95e))
 - **FIX**(oidc): rethrow platform OidcException from getPlatformEndSessionResponse unwrapped. ([ab422b70](https://github.com/Bdaya-Dev/oidc/commit/ab422b70d38093ab4e85a56176df78908780ba71))
 - **FIX**: await futures returned inside try blocks (unawaited_return_in_try_block). ([452d6ee1](https://github.com/Bdaya-Dev/oidc/commit/452d6ee121674dee760f2d698f2a7d5565ad6600))
 - **FIX**(example): register the RP's true application_type with the test plan. ([1253d9be](https://github.com/Bdaya-Dev/oidc/commit/1253d9be404bd36ed5d8f83521ce74efb3ca73f1))
 - **FEAT**(oidc_core): mTLS transport, end-to-end alias routing and web guard ([#386](https://github.com/Bdaya-Dev/oidc/issues/386)). ([d3bd7213](https://github.com/Bdaya-Dev/oidc/commit/d3bd721399ddf579067791f12c536b2fb4022ad5))
 - **FEAT**(oidc_core): adopt and persist RFC 7592 credential rotation through the manager ([#385](https://github.com/Bdaya-Dev/oidc/issues/385)). ([0b6f57c1](https://github.com/Bdaya-Dev/oidc/commit/0b6f57c199bc3d8b76bf05845b5a0b13c1d9bcd8))
 - **BREAKING** **FIX**(oidc_core): reject a discovery document whose issuer does not match. ([fab65a06](https://github.com/Bdaya-Dev/oidc/commit/fab65a069d2b4bd4ac8d41fc78e6c194702f32b4))
 - **BREAKING** **FEAT**(oidc_default_store): bump flutter_secure_storage to ^11 ([#451](https://github.com/Bdaya-Dev/oidc/issues/451)). ([166f394e](https://github.com/Bdaya-Dev/oidc/commit/166f394ed7d937f1098a558b92f325fc52043700))

## 4.0.0

> Upgrading? See [Upgrading to oidc 4.0](https://bdaya-dev.github.io/oidc/migration/oidc-4/).

> Note: This release has breaking changes.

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

## 3.0.1

 - Update a dependency to the latest release.

## 3.0.0

> Upgrading? See [Upgrading to oidc 3.0](https://bdaya-dev.github.io/oidc/migration/oidc-3/).

> Note: This release has breaking changes.

 - **BREAKING** **FIX**(oidc_android): restore the redirect receiver as a fallback capture path ([#418](https://github.com/Bdaya-Dev/oidc/issues/418)) ([#419](https://github.com/Bdaya-Dev/oidc/issues/419)). ([8df8bc61](https://github.com/Bdaya-Dev/oidc/commit/8df8bc617fb91347eac9f32fcffb7ec88f95328a))

## 2.0.0

> Upgrading? See [Upgrading to oidc 2.0](https://bdaya-dev.github.io/oidc/migration/oidc-2/).

> Note: This release has breaking changes.

 - **FEAT**(oidc_web_core): status-driven redirect.html + app-ack wire ([#116](https://github.com/Bdaya-Dev/oidc/issues/116), [#227](https://github.com/Bdaya-Dev/oidc/issues/227), [#256](https://github.com/Bdaya-Dev/oidc/issues/256)) ([#397](https://github.com/Bdaya-Dev/oidc/issues/397)). ([3ea11929](https://github.com/Bdaya-Dev/oidc/commit/3ea119290f1007d62b9ecb8ffcaeb3a771f7df9f))
 - **FEAT**(oidc_core): emit OidcTokenRefreshFailedEvent on refresh failures; clamp the expiring-refire loop ([#392](https://github.com/Bdaya-Dev/oidc/issues/392)). ([0b581dff](https://github.com/Bdaya-Dev/oidc/commit/0b581dffcc9761d9ee112aa0df6856a610c10ac5))
 - **BREAKING** **FEAT**(oidc_core): cache-first init as the new default, discovery TTL cache, loaded-token validity controls ([#399](https://github.com/Bdaya-Dev/oidc/issues/399)). ([de3e2287](https://github.com/Bdaya-Dev/oidc/commit/de3e2287ec0649562e3df426f42a628168417378))

## 1.0.0

> Upgrading? See [Upgrading to oidc 1.0](https://bdaya-dev.github.io/oidc/migration/oidc-1/).

> Note: This release has breaking changes.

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

## 0.14.0+2

 - **DOCS**: remove logo branding from screenshots. ([2acf65d3](https://github.com/Bdaya-Dev/oidc/commit/2acf65d34fb47c0449653a73373168df3deb1735))

## 0.14.0+1

 - Update a dependency to the latest release.

## 0.14.0

> Note: This release has breaking changes.

 - **FEAT**: improve offline mode integration tests with app startup handling. ([18a586c9](https://github.com/Bdaya-Dev/oidc/commit/18a586c933ddfdbf416510e95c63281d3401bedc))
 - **FEAT**: update dependencies and enhance offline mode test handling. ([a57d6490](https://github.com/Bdaya-Dev/oidc/commit/a57d64906bef50ac362bea16045ea6ba98f7b3f0))
 - **FEAT**: enhance offline mode handling in tests and user manager. ([e0cae79a](https://github.com/Bdaya-Dev/oidc/commit/e0cae79adf3fa8ccf18a530dbdda7cc339a75c0d))
 - **BREAKING** **FEAT**(oidc_default_store): use flutter_secure_storage. ([a9441511](https://github.com/Bdaya-Dev/oidc/commit/a9441511a9f27aa742cde2459b0654541b0aa356))
 - **BREAKING** **FEAT**: Add offline mode events and error handling. ([7479fd15](https://github.com/Bdaya-Dev/oidc/commit/7479fd15cf0029e9b865333709a98363b5119d64))

## 0.13.0

> Note: This release has breaking changes.

 - **FEAT**: add OIDC conformance test suite with API client and test runner. ([a651a7d8](https://github.com/Bdaya-Dev/oidc/commit/a651a7d814a424683d141fcc66156e5d17112baa))
 - **BREAKING** **FIX**: hasInit is set to true too early in init() of OidcUserManagerBase ([#275](https://github.com/Bdaya-Dev/oidc/issues/275)). ([d704aa5f](https://github.com/Bdaya-Dev/oidc/commit/d704aa5fe7449051831fc062919712a1c5075a13))
 - **BREAKING** **FIX**: migrate to simple_secure_storage ([#270](https://github.com/Bdaya-Dev/oidc/issues/270)). ([723560a7](https://github.com/Bdaya-Dev/oidc/commit/723560a7e7d212290205724d7af6799f217ab778))
 - **BREAKING** **FEAT**: Support WASM ([#253](https://github.com/Bdaya-Dev/oidc/issues/253)). ([8b2931ef](https://github.com/Bdaya-Dev/oidc/commit/8b2931ef64c7b25609db563e3d14bf37f5504922))

## 0.12.1+2

 - **DOCS**: Add openid certification mark ([#240](https://github.com/Bdaya-Dev/oidc/issues/240)). ([89313199](https://github.com/Bdaya-Dev/oidc/commit/8931319937b9c263abae9ac873433dd6bd5fa637))

## 0.12.1+1

 - Update a dependency to the latest release.

## 0.12.1

 - **FEAT**: update changelogs to reflect breaking changes and new features for multiple OIDC platforms. ([4caca121](https://github.com/Bdaya-Dev/oidc/commit/4caca121f63fd21d71aaffa2730b092fc26a7da5))

## 0.12.0
  - **TESTS**: Added integration tests to run the official oidc conformance suite, this pumps our test coverage from 22% to almost 45%, effectively doubling it!
    - Tests are run on ALL platforms (linux, macos, windows, android, ios, web).
    - Tests check the authorization code flow only for now.
  - **BREAKING** **FEAT**: Support for multiple `OidcUserManager` instances, by adding the `id` field to differentiate them.
    - [See docs entry](https://bdaya-dev.github.io/oidc/oidc-usage/#constructing-multiple-user-managers)
  - **FEAT**: Updated the example app to use the new `OidcUserManager.id`, with the ability to add your own custom managers in the UI.
  
  > [!IMPORTANT]
  > We have also officially submitted our package to the openid foundation for [certification](https://github.com/Bdaya-Dev/oidc/issues/11).
  
## 0.11.0

> Note: This release has breaking changes.

 - **BREAKING** **FEAT**: support hooks ([#228](https://github.com/Bdaya-Dev/oidc/issues/228)). ([f2d9d9c6](https://github.com/Bdaya-Dev/oidc/commit/f2d9d9c692e0cf0baac36f186be337ff62e142df))

## 0.10.0

> Note: This release has breaking changes.

 - **REFACTOR**: minor lints and refactors. ([5ab9af70](https://github.com/Bdaya-Dev/oidc/commit/5ab9af70140be2a11f54d62a9d93c9c6edc9e554))
 - **BREAKING** **CHORE**(deps): upgrade flutter_appauth to v9.0.0 ([#199](https://github.com/Bdaya-Dev/oidc/issues/199)). ([f027af34](https://github.com/Bdaya-Dev/oidc/commit/f027af3460a833780cc77ed2cce11f692c7a8ce5))

## 0.9.0+3

 - Update a dependency to the latest release.

## 0.9.0+2

 - Update a dependency to the latest release.

## 0.9.0+1

 - Update a dependency to the latest release.

## 0.9.0

> Note: This release has breaking changes.

 - **FIX**: oidc not passing options properly. ([b2fdf5fe](https://github.com/Bdaya-Dev/oidc/commit/b2fdf5fe38787e0b1d89c192545accefa99f9a7d))
 - **FEAT**: support offline auth. ([cced6013](https://github.com/Bdaya-Dev/oidc/commit/cced601362d32ce3b4ac402f78fcc48da10225c6))
 - **DOCS**: update changelogs. ([b0ffeb43](https://github.com/Bdaya-Dev/oidc/commit/b0ffeb43744db5a794b948958d8ec935c8eaef32))
 - **BREAKING** **FIX**: Opening in new tab not working reliably in Safari for iOS [#31](https://github.com/Bdaya-Dev/oidc/issues/31). ([2e30028b](https://github.com/Bdaya-Dev/oidc/commit/2e30028b79f7ed1e7835d4656278b022a9c0ec62))

## 0.7.0

> Note: This release has breaking changes.

 - **BREAKING** **DEPS**: update min flutter version to 3.22.0 and min dart version to 3.4.0
 - **FEAT**: [WASM](https://docs.flutter.dev/platform-integration/web/wasm) support
 - **BREAKING** **REFACTOR**: moved all the non-flutter code in `OidcUserManager` to the `oidc_core` package as `OidcUserManagerBase`.
   - This means that you will have to add `import 'package:oidc_core/oidc_core.dart'` in addition to the usual `package:oidc` import.
 - **FIX**: improve `OidcEndpoints` error handling.
 - **FIX**: options passed in `OidcUserManagerSettings` were not getting used in implicit auth and logout.
 - **FEAT**: support offline auth via the setting `OidcUserManagerSettings.supportOfflineAuth` (`false` by default). 
   - This will keep the user logged in even if the app can't contact the server.
    > Note: While offline auth is convenient for users with unstable internet, it has a security risk, due to not being able to contact the IdP to refresh the token or get user info.
 - **FEAT**: add `getIdToken` to `OidcUserManagerSettings`.
   - This is useful for OAuth IdPs, As it allows the developer to make `OidcUserManager` use the access token as an id token for example.
 - **FEAT**: fixed some UI logic in the example.

 - **FIX**: Opening in new tab not working reliably in Safari for iOS [#31](https://github.com/Bdaya-Dev/oidc/issues/31).   
 - **FEAT**: introduced a new dart package [oidc_web_core](https://pub.dev/packages/oidc_web_core) which exposes `OidcUserManagerWeb` and `OidcWebStore`. They can be used in dart web apps (like [ngdart](https://pub.dev/packages/ngdart)). And also support WASM.
 - **DOCS**: updated the [docs website](https://bdaya-dev.github.io/oidc/) with new entries to the added features.

## 0.5.2

 - **FEAT**: Use [package:clock](https://pub.dev/packages/clock) to get the current time instead of `DateTime.now()` to simplify testing.
 - **FIX**: Attempt to refresh expired tokens on initialization instead of throwing them away.
   - Now your users will have to login less.
   - This works only when there is a refresh token available.
   - Doesn't work with silent authorization (e.g. implicit auth and `prompt: none`).
 - **DOCS**: Updated docs and example.
 - **DEPS**: Use `jose_plus: ^0.4.4` which uses [package:clock](https://pub.dev/packages/clock) as well for JWT validation.

## 0.5.1

 - **FEAT**: Support overriding the discovery document.
 - **FEAT**: added `events` stream to `OidcUserManager`.

## 0.5.0+1

 - **DOCS**: added `sessionManagementSettings` to the wiki.
 - **DOCS**: add how to use accesstoken to the wiki.

## 0.5.0

 - **BREAKING CHANGE**: separated session management settings into its own class, in `OidcUserManagerSettings.sessionManagementSettings` and disabled it by default.

### Migration Guide

before:
```dart
OidcUserManagerSettings(
    sessionStatusCheckInterval: //...
    sessionStatusCheckStopIfErrorReceived: //...
)
```
after:
```dart
OidcUserManagerSettings(
    sessionManagementSettings: OidcSessionManagementSettings(
        enabled: true, // false by default.
        interval: //...
        stopIfErrorReceived: //...
    )
)
```

## 0.4.3

 - **FEAT**: add `refreshToken()` to `OidcUserManager`.

## 0.4.2

 - **FIX**: incorrect state handling.
 - **FEAT**: improve userInfo handling by adding `userInfoSettings` to `OidcUserManagerSettings`.

## 0.4.1

 - **FIX**: mac os and ios.
 - **FEAT**: added device authorization endpoint.

## 0.4.0+2

 - **DOCS**: fix PKCE link.

## 0.4.0+1

 - Update a dependency to the latest release.

## 0.4.0

## 0.3.1

 - **FEAT**: add response form userInfo endpoint to the user object.

## 0.3.0+1

 - Update a dependency to the latest release.

## 0.3.0

> Note: This release has breaking changes.

 - **BREAKING** **CHANGE**: all packages.

## 0.2.2

 - **FEAT**: support logout.

## 0.2.1

 - **FEAT**: initial version.

## 0.2.0+1

 - Update a dependency to the latest release.

## 0.2.0

 - Working authorization code flow, without refresh_token support.

## 0.1.1+1

 - Update a dependency to the latest release.


## 0.1.1

 - **FEAT**: added more helpers.

## 0.1.0+1

- Initial release of this plugin.
