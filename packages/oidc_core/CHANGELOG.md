## 5.0.0

> Note: This release has breaking changes.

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

## 4.0.1

 - **FIX**(oidc_core): the signature of a newly received ID token is always checked. ([bad54ffc](https://github.com/Bdaya-Dev/oidc/commit/bad54ffcdb5a71f4b315f4cb71748d55ae2de57c))
 - **FIX**(oidc_core): a stored logout request for another manager no longer turns off the offline start. ([594f83c6](https://github.com/Bdaya-Dev/oidc/commit/594f83c6b54b1c6311a53268881a8c02812f93fe))
 - **FIX**(oidc_core): an unreadable stored logout request no longer stops the app from starting. ([a3cce095](https://github.com/Bdaya-Dev/oidc/commit/a3cce095e8f11ff6e28c672f25c28c5dee564c89))
 - **FIX**(oidc_core): the log line for a received UserInfo response lists only the claim names, not their values. ([55a9e39b](https://github.com/Bdaya-Dev/oidc/commit/55a9e39b2938dfa0c2a42dd2532da0db070b7ee6))
 - **FIX**(oidc_core): on the web, a token that lasts longer than about 24 days no longer causes a refresh loop or signs the user out. ([5a3a0daf](https://github.com/Bdaya-Dev/oidc/commit/5a3a0daf466c36fda966f7cfb7d4a7ebbefe9f83))
 - **FIX**(oidc_core): a cancelled same-tab sign-in is reported once by init(), and the next start works. ([aab1fb06](https://github.com/Bdaya-Dev/oidc/commit/aab1fb06e10a824878c0cf1ebd30c90f89d87c32))

## 4.0.0

> Upgrading? See [Upgrading to oidc 5.0](https://bdaya-dev.github.io/oidc/migration/oidc-5/).

> Note: This release has breaking changes.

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

## 3.0.0

> Upgrading? See [Upgrading to oidc 4.0](https://bdaya-dev.github.io/oidc/migration/oidc-4/).

> Note: This release has breaking changes.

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

## 2.1.0

 - **FEAT**(oidc_core): silent-acquisition API at the manager/app boundary ([#421](https://github.com/Bdaya-Dev/oidc/issues/421), [#422](https://github.com/Bdaya-Dev/oidc/issues/422), [#423](https://github.com/Bdaya-Dev/oidc/issues/423), [#424](https://github.com/Bdaya-Dev/oidc/issues/424)) ([#425](https://github.com/Bdaya-Dev/oidc/issues/425)). ([97ac60e6](https://github.com/Bdaya-Dev/oidc/commit/97ac60e697ef3f82dfec32e6d1a3b143440a61b9))

## 2.0.0

> Upgrading? See [Upgrading to oidc 2.0](https://bdaya-dev.github.io/oidc/migration/oidc-2/).

> Note: This release has breaking changes.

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

## 1.0.0

> Upgrading? See [Upgrading to oidc 1.0](https://bdaya-dev.github.io/oidc/migration/oidc-1/).

> Note: This release has breaking changes.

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

## 0.16.1+1

 - **DOCS**: remove logo branding from screenshots. ([2acf65d3](https://github.com/Bdaya-Dev/oidc/commit/2acf65d34fb47c0449653a73373168df3deb1735))

## 0.16.1

 - **FEAT**(oidc_core): add extraTokenHeaders parameter to loginPassword. ([e00c753b](https://github.com/Bdaya-Dev/oidc/commit/e00c753be7f774b23b8a585c590df8936deaaf97))

## 0.16.0

> Note: This release has breaking changes.

 - **REFACTOR**: remove unnecessary @protected annotations from offline mode tracking variables. ([56da9bab](https://github.com/Bdaya-Dev/oidc/commit/56da9bab4d555c8134d68c7e0151e7fe6d3753be))
 - **FEAT**: update copy_with_extension and copy_with_extension_gen dependencies to support version range. ([3569919e](https://github.com/Bdaya-Dev/oidc/commit/3569919ecd6e7575b792d5c3a4e7c503265fc456))
 - **FEAT**: update dependencies and adjust test configurations for improved compatibility. ([18fef073](https://github.com/Bdaya-Dev/oidc/commit/18fef073f4a66e3e9dda7f73e756992ecd47c587))
 - **FEAT**: update dependencies and enhance offline mode test handling. ([a57d6490](https://github.com/Bdaya-Dev/oidc/commit/a57d64906bef50ac362bea16045ea6ba98f7b3f0))
 - **FEAT**: enhance offline mode handling in tests and user manager. ([e0cae79a](https://github.com/Bdaya-Dev/oidc/commit/e0cae79adf3fa8ccf18a530dbdda7cc339a75c0d))
 - **BREAKING** **FEAT**: Add offline mode events and error handling. ([7479fd15](https://github.com/Bdaya-Dev/oidc/commit/7479fd15cf0029e9b865333709a98363b5119d64))

## 0.15.0

> Note: This release has breaking changes.

 - **FIX**: refactor oidcExecuteHook to handle request and response modifications. ([806c6411](https://github.com/Bdaya-Dev/oidc/commit/806c641166c0634716fdd58f43f10d187f3defe4))
 - **BREAKING** **FIX**: hasInit is set to true too early in init() of OidcUserManagerBase ([#275](https://github.com/Bdaya-Dev/oidc/issues/275)). ([d704aa5f](https://github.com/Bdaya-Dev/oidc/commit/d704aa5fe7449051831fc062919712a1c5075a13))
 - **BREAKING** **FEAT**: Support WASM ([#253](https://github.com/Bdaya-Dev/oidc/issues/253)). ([8b2931ef](https://github.com/Bdaya-Dev/oidc/commit/8b2931ef64c7b25609db563e3d14bf37f5504922))

## 0.14.2+1

 - **DOCS**: Add openid certification mark ([#240](https://github.com/Bdaya-Dev/oidc/issues/240)). ([89313199](https://github.com/Bdaya-Dev/oidc/commit/8931319937b9c263abae9ac873433dd6bd5fa637))

## 0.14.2

 - **REFACTOR**: remove unnecessary library declaration and test annotation from device_authorization_test.dart. ([a8886cfe](https://github.com/Bdaya-Dev/oidc/commit/a8886cfe5c431612be2e3b7dd1db98db53dd6356))
 - **FEAT**: add token revocation methods to OidcUserManager. ([4850788f](https://github.com/Bdaya-Dev/oidc/commit/4850788f72f759479c67b16776ff4c43bc3f6b47))
 - **FEAT**: add token revocation support with request and response models. ([a6b635f0](https://github.com/Bdaya-Dev/oidc/commit/a6b635f03659f486bebfe3c53d7df0a26e3a5b4c))

## 0.14.1

 - **FEAT**: update changelogs to reflect breaking changes and new features for multiple OIDC platforms. ([4caca121](https://github.com/Bdaya-Dev/oidc/commit/4caca121f63fd21d71aaffa2730b092fc26a7da5))

## 0.14.0

  - **BREAKING** **FEAT**: Added `launchUrl` parameter to `OidcPlatformSpecificOptions_Native`, to simplify modifying the url launching logic without overriding the manager.
  - **BREAKING** **FEAT**: Added support for multiple managers by adding the `id` property to `OidcUserManagerBase`.
    - Added the `managerId` parameter to:
      - Multiple methods in `OidcStore`.
      - `OidcState`
    - See [#206](https://github.com/Bdaya-Dev/oidc/issues/206) for motivation.
  - **FIX**: Added some missing fields in json serialization.

## 0.13.0

> Note: This release has breaking changes.

 - **BREAKING** **FEAT**: support hooks ([#228](https://github.com/Bdaya-Dev/oidc/issues/228)). ([f2d9d9c6](https://github.com/Bdaya-Dev/oidc/commit/f2d9d9c692e0cf0baac36f186be337ff62e142df))

## 0.12.0

> Note: This release has breaking changes.

 - **REFACTOR**: minor lints and refactors. ([5ab9af70](https://github.com/Bdaya-Dev/oidc/commit/5ab9af70140be2a11f54d62a9d93c9c6edc9e554))
 - **BREAKING** **CHORE**(deps): upgrade flutter_appauth to v9.0.0 ([#199](https://github.com/Bdaya-Dev/oidc/issues/199)). ([f027af34](https://github.com/Bdaya-Dev/oidc/commit/f027af3460a833780cc77ed2cce11f692c7a8ce5))

## 0.11.0

> Note: This release has breaking changes.

 - **FIX**: set idTokenHint null if no postLogoutRedirectUri set ([#192](https://github.com/Bdaya-Dev/oidc/issues/192)). ([bcf47cbd](https://github.com/Bdaya-Dev/oidc/commit/bcf47cbde8c36619ce89055b296fd162eb3c30f9))
 - **BREAKING** **CHORE**: regenerate files with new json serializer. ([35523a61](https://github.com/Bdaya-Dev/oidc/commit/35523a617753d3058e7065be79b2a4cf2f322199))

## 0.10.0

> Note: This release has breaking changes.

 - **BREAKING** **FEAT**: minimal implement nonce hashing  ([#172](https://github.com/Bdaya-Dev/oidc/issues/172)). ([d4daf387](https://github.com/Bdaya-Dev/oidc/commit/d4daf387b660332513fcb13dcd1e855098c566ee))

## 0.9.1

 - **FEAT**: Added `OidcTokenExpiredEvent` and `OidcTokenExpiringEvent` ([#91](https://github.com/Bdaya-Dev/oidc/issues/91)). ([85ba41ce](https://github.com/Bdaya-Dev/oidc/commit/85ba41cef689b852e102a65ec6550580489fb4bc))

## 0.9.0

> Note: This release has breaking changes.

 - **FIX**: expand successful status range to include 300-399 status code to allow for 304 , see. ([717d5330](https://github.com/Bdaya-Dev/oidc/commit/717d5330e54f7e96556f69954c8c164c9fac85d8))
 - **FIX**: improve OidcEndpoints error handling. ([5f15c774](https://github.com/Bdaya-Dev/oidc/commit/5f15c7745e9e01264b3b3fe5af27eaef5a4c7738))
 - **FIX**: update oidc_web_core version. ([2717b23c](https://github.com/Bdaya-Dev/oidc/commit/2717b23c6808502f8121d0ee195edaeec26a5ab5))
 - **FEAT**: support offline auth. ([cced6013](https://github.com/Bdaya-Dev/oidc/commit/cced601362d32ce3b4ac402f78fcc48da10225c6))
 - **FEAT**: add keepUnverifiedTokens and keepExpiredTokens to user manager settings. ([117931bd](https://github.com/Bdaya-Dev/oidc/commit/117931bd580ac04be16bc3e3d39c49c6a0077bb1))
 - **FEAT**: add getIdToken to OidcUserManagerSettings. ([dceabc89](https://github.com/Bdaya-Dev/oidc/commit/dceabc89df5ecdc6cafe54b7411b8208b485b370))
 - **FEAT**: updated oidc_core example. ([676657b1](https://github.com/Bdaya-Dev/oidc/commit/676657b1f12f54d034947d8d85ca34da9c316816))
 - **DOCS**: update changelogs. ([b0ffeb43](https://github.com/Bdaya-Dev/oidc/commit/b0ffeb43744db5a794b948958d8ec935c8eaef32))
 - **BREAKING** **FIX**: Opening in new tab not working reliably in Safari for iOS [#31](https://github.com/Bdaya-Dev/oidc/issues/31). ([2e30028b](https://github.com/Bdaya-Dev/oidc/commit/2e30028b79f7ed1e7835d4656278b022a9c0ec62))

## 0.7.0

> Note: This release has breaking changes.

  - **BREAKING** **DEPS**: update min dart version to 3.4.0
  - **FEAT**: added `OidcUserManagerBase`.     
  - **FIX**: improve `OidcEndpoints` error handling.
  - **DOCS**: updated the [docs website](https://bdaya-dev.github.io/oidc/) with new entries to the added features.

## 0.6.3

 - **DEPS**: Use `jose_plus: ^0.4.4` which uses [package:clock](https://pub.dev/packages/clock) JWT validation to simplify testing.
 - **FEAT**: Added `OidcDateTime` extension which contains `secondsSinceEpoch` and `fromSecondsSinceEpoch` helper methods

## 0.6.2

 - **FIX**: Serialize query parameters.
 - **FIX**: Removed false positive warnings that came from url_launcher

## 0.6.1

 - **FEAT**: Support overriding the discovery document.

## 0.6.0+1

 - **DOCS**: fixed docs link.

## 0.6.0

> Note: This release has breaking changes.

 - **FEAT**: added claimNames and claimSources to OidcUserInfoResponse.
 - **BREAKING** **CHANGE**: changed nonce to get stored in secureTokens namespace.

## 0.5.1

 - **FEAT**: added device authorization endpoint.

## 0.5.0+1

 - **FIX**: added `userInfo` to `fromIdToken`.
 - **DOCS**: added oidc_core docs and updated example.

## 0.5.0

## 0.4.1

 - **FEAT**: add response form userInfo endpoint to the user object.
 - **FEAT**: use package:clock for better testing.

## 0.4.0+1

 - **FIX**: token date calculations.

## 0.4.0

> Note: This release has breaking changes.

 - **BREAKING** **CHANGE**: all packages.

## 0.3.2

 - **FEAT**: support logout.

## 0.3.1

 - **FEAT**: initial version.

## 0.3.0

 - Working authorization code flow, without refresh_token support.

## 0.2.0

 - **FEAT**: added more helpers.

## 0.1.0+1

- Added topics.

## 0.1.0

- Initial version.
