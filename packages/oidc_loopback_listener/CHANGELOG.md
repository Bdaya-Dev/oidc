## 2.0.0

> Note: This release has breaking changes.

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

## 1.1.1

 - **FIX**(oidc_loopback_listener): never relay a POST; its body is the response. ([db4381a7](https://github.com/Bdaya-Dev/oidc/commit/db4381a70c2063ffacad25b49531ca894b8981f1))

## 1.1.0

 - **FEAT**(oidc_loopback_listener): capture form_post bodies and fragments. ([3bc512c3](https://github.com/Bdaya-Dev/oidc/commit/3bc512c3b0fa9377635083707ecc5d7f7886fdea))

## 1.0.0

 - **FIX**: resolve all four library bugs; drive honest unit coverage to ~95% ([#368](https://github.com/Bdaya-Dev/oidc/issues/368)). ([c86bee17](https://github.com/Bdaya-Dev/oidc/commit/c86bee17189a0a70fee947c685e91a55062b1d35))
 - **FEAT**(oidc): batch-2 audit hardening (loopback timeout, auth_time/max_age, resilient discovery parse, unverified-userinfo guard). ([d7f5965a](https://github.com/Bdaya-Dev/oidc/commit/d7f5965ac4ecbad0d7a79849e0e89d729a736169))

## 0.3.0+1

 - **DOCS**: remove logo branding from screenshots. ([2acf65d3](https://github.com/Bdaya-Dev/oidc/commit/2acf65d34fb47c0449653a73373168df3deb1735))

## 0.3.0

> Note: This release has breaking changes.

 - **BREAKING** **FEAT**: Support WASM ([#253](https://github.com/Bdaya-Dev/oidc/issues/253)). ([8b2931ef](https://github.com/Bdaya-Dev/oidc/commit/8b2931ef64c7b25609db563e3d14bf37f5504922))

## 0.2.0+1

 - **DOCS**: Add openid certification mark ([#240](https://github.com/Bdaya-Dev/oidc/issues/240)). ([89313199](https://github.com/Bdaya-Dev/oidc/commit/8931319937b9c263abae9ac873433dd6bd5fa637))

## 0.2.0

> Note: This release has breaking changes.

 - **BREAKING** **CHANGE**: all packages.

## 0.1.2

 - **FEAT**: support logout.

## 0.1.1

 - **FEAT**: initial version.

# 0.1.0+1

- feat: initial commit 🎉
