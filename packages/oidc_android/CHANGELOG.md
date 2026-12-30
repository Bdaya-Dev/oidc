## 4.0.0

> Note: This release has breaking changes.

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

## 3.0.1

 - Update a dependency to the latest release.

## 3.0.0

> Upgrading? See [Upgrading to oidc 4.0](https://bdaya-dev.github.io/oidc/migration/oidc-4/).

> Note: This release has breaking changes.

 - **FIX**(oidc_web_core): surface the flow timeout as OidcException, not TimeoutException. ([be6a5316](https://github.com/Bdaya-Dev/oidc/commit/be6a5316df6cc83ee90807c4f88f4d37d5cd144d))
 - **FIX**(oidc_android): forward Map-valued raw intent extras instead of dropping them. ([7ffda6a7](https://github.com/Bdaya-Dev/oidc/commit/7ffda6a74f07aeaba3a077a1d879a615b3dfbe77))
 - **FIX**(oidc_android): dismiss the Custom Tab after the intent-filter redirect. ([34a83693](https://github.com/Bdaya-Dev/oidc/commit/34a836933563e3fe37dc7121b87272676554a331))
 - **DOCS**(test): state the wiring guard's single-layer scope. ([e25e04b8](https://github.com/Bdaya-Dev/oidc/commit/e25e04b89711cd526919f73ed7c9a8faf5c386cb))
 - **BREAKING** **FIX**(oidc_android): report the options the Auth Tab path cannot apply. ([8b7226ce](https://github.com/Bdaya-Dev/oidc/commit/8b7226ced748e953e8b3ea95ba3c711d8976dd8d))
 - **BREAKING** **FIX**(oidc_android): apply the documented Custom Tabs options natively. ([9e83a10b](https://github.com/Bdaya-Dev/oidc/commit/9e83a10ba732611ec4ef9d11c8cbe3a68ca8a7b9))

## 2.0.1

 - **DOCS**(oidc_android): state the minSdk 23 requirement, and stop instructing 21 ([#427](https://github.com/Bdaya-Dev/oidc/issues/427)). ([1f210d0a](https://github.com/Bdaya-Dev/oidc/commit/1f210d0a36843dd0aa5080be499ecbafa0347c35))

## 2.0.0

> Upgrading? See [Upgrading to oidc 3.0](https://bdaya-dev.github.io/oidc/migration/oidc-3/).

> Note: This release has breaking changes.

 - **BREAKING** **FIX**(oidc_android): restore the redirect receiver as a fallback capture path ([#418](https://github.com/Bdaya-Dev/oidc/issues/418)) ([#419](https://github.com/Bdaya-Dev/oidc/issues/419)). ([8df8bc61](https://github.com/Bdaya-Dev/oidc/commit/8df8bc617fb91347eac9f32fcffb7ec88f95328a))

## 1.0.1

 - Update a dependency to the latest release.

## 1.0.0

> Upgrading? See [Upgrading to oidc 1.0](https://bdaya-dev.github.io/oidc/migration/oidc-1/).

> Note: This release has breaking changes.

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

## 0.8.0+3

 - **DOCS**: remove logo branding from screenshots. ([2acf65d3](https://github.com/Bdaya-Dev/oidc/commit/2acf65d34fb47c0449653a73373168df3deb1735))

## 0.8.0+2

 - Update a dependency to the latest release.

## 0.8.0+1

 - Update a dependency to the latest release.

## 0.8.0

> Note: This release has breaking changes.

 - **BREAKING** **FIX**: hasInit is set to true too early in init() of OidcUserManagerBase ([#275](https://github.com/Bdaya-Dev/oidc/issues/275)). ([d704aa5f](https://github.com/Bdaya-Dev/oidc/commit/d704aa5fe7449051831fc062919712a1c5075a13))
 - **BREAKING** **FEAT**: Support WASM ([#253](https://github.com/Bdaya-Dev/oidc/issues/253)). ([8b2931ef](https://github.com/Bdaya-Dev/oidc/commit/8b2931ef64c7b25609db563e3d14bf37f5504922))

## 0.7.0+5

 - **DOCS**: Add openid certification mark ([#240](https://github.com/Bdaya-Dev/oidc/issues/240)). ([89313199](https://github.com/Bdaya-Dev/oidc/commit/8931319937b9c263abae9ac873433dd6bd5fa637))

## 0.7.0+4

 - Update a dependency to the latest release.

## 0.7.0+3

 - Update a dependency to the latest release.

## 0.7.0+2

 - Update a dependency to the latest release.

## 0.7.0+1

 - Update a dependency to the latest release.

## 0.7.0

> Note: This release has breaking changes.

 - **BREAKING** **CHORE**(deps): upgrade flutter_appauth to v9.0.0 ([#199](https://github.com/Bdaya-Dev/oidc/issues/199)). ([f027af34](https://github.com/Bdaya-Dev/oidc/commit/f027af3460a833780cc77ed2cce11f692c7a8ce5))

## 0.6.0+3

 - Update a dependency to the latest release.

## 0.6.0+2

 - Update a dependency to the latest release.

## 0.6.0+1

 - Update a dependency to the latest release.

## 0.6.0

> Note: This release has breaking changes.

 - **BREAKING** **FIX**: Opening in new tab not working reliably in Safari for iOS [#31](https://github.com/Bdaya-Dev/oidc/issues/31). ([2e30028b](https://github.com/Bdaya-Dev/oidc/commit/2e30028b79f7ed1e7835d4656278b022a9c0ec62))

## 0.4.0

> Note: This release has breaking changes.

 - Update a dependency to the latest release.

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

## 0.2.1

 - **FEAT**: support logout.

## 0.2.0+2

 - Update a dependency to the latest release.

## 0.2.0+1

 - Update a dependency to the latest release.

## 0.2.0

 - Working authorization code flow, without refresh_token support.

## 0.1.0+2

 - Update a dependency to the latest release.

# 0.1.0+1

- Initial release of this plugin.
