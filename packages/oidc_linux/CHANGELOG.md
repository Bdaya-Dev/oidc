## 2.0.0

> Note: This release has breaking changes.

 - **FIX**(oidc_linux): keep the app running when a plugin throws in C++ ([#756](https://github.com/Bdaya-Dev/oidc/issues/756)). ([e58d4759](https://github.com/Bdaya-Dev/oidc/commit/e58d4759dce7562b9552e350a17f2c177cfa90c4))
 - **FIX**(oidc_loopback_listener): serve localhost redirects on both 127.0.0.1 and ::1 ([#534](https://github.com/Bdaya-Dev/oidc/issues/534)). ([5d06f9f7](https://github.com/Bdaya-Dev/oidc/commit/5d06f9f7ca4228fdc61558a4169128b6581a8ba8))
 - **DOCS**: add migration guides, package examples and the conformance comparison ([#530](https://github.com/Bdaya-Dev/oidc/issues/530)). ([573e1326](https://github.com/Bdaya-Dev/oidc/commit/573e1326e24b13d982d368249a007ff6ef5ed98d))
 - **DOCS**: rewrite federated implementation READMEs for pub.dev readers. ([3c475164](https://github.com/Bdaya-Dev/oidc/commit/3c4751642424fe6fe9888599e75526efe1b3ce36))
 - **DOCS**: lengthen short pubspec descriptions for pub.dev. ([b37ff60d](https://github.com/Bdaya-Dev/oidc/commit/b37ff60d7bfd2211d10cd2a043fcd93a0e52c242))
 - **BREAKING** **FEAT**(oidc_desktop,oidc_windows,oidc_linux,oidc_darwin): bring the app to the front without window_to_front ([#765](https://github.com/Bdaya-Dev/oidc/issues/765)). ([b412affc](https://github.com/Bdaya-Dev/oidc/commit/b412affc754735f12ac089238810d8bfca3483ef))
 - **BREAKING** **FEAT**(oidc_linux,oidc_windows): sign-in goes through getAuthorizationRedirect. ([a5bfe0d0](https://github.com/Bdaya-Dev/oidc/commit/a5bfe0d0748e292a798023d47a1928059210b245))

## 1.0.4

 - Update a dependency to the latest release.

## 1.0.3

 - Update a dependency to the latest release.

## 1.0.2

 - Update a dependency to the latest release.

## 1.0.1

 - Update a dependency to the latest release.

## 1.0.0

> Upgrading? See [Upgrading to oidc 1.0](https://bdaya-dev.github.io/oidc/migration/oidc-1/).

 - **FIX**: resolve all four library bugs; drive honest unit coverage to ~95% ([#368](https://github.com/Bdaya-Dev/oidc/issues/368)). ([c86bee17](https://github.com/Bdaya-Dev/oidc/commit/c86bee17189a0a70fee947c685e91a55062b1d35))
 - **FIX**(spm,native): SwiftPM layout migration + conformance fixes; fix Android build. ([47f7bd25](https://github.com/Bdaya-Dev/oidc/commit/47f7bd25feb5d4b7a2e3db67165a44ecdf4dae29))

## 0.5.0+3

 - **DOCS**: remove logo branding from screenshots. ([2acf65d3](https://github.com/Bdaya-Dev/oidc/commit/2acf65d34fb47c0449653a73373168df3deb1735))

## 0.5.0+2

 - Update a dependency to the latest release.

## 0.5.0+1

 - Update a dependency to the latest release.

## 0.5.0

> Note: This release has breaking changes.

 - **BREAKING** **FEAT**: Support WASM ([#253](https://github.com/Bdaya-Dev/oidc/issues/253)). ([8b2931ef](https://github.com/Bdaya-Dev/oidc/commit/8b2931ef64c7b25609db563e3d14bf37f5504922))

## 0.4.1+2

 - **DOCS**: Add openid certification mark ([#240](https://github.com/Bdaya-Dev/oidc/issues/240)). ([89313199](https://github.com/Bdaya-Dev/oidc/commit/8931319937b9c263abae9ac873433dd6bd5fa637))

## 0.4.1+1

 - Update a dependency to the latest release.

## 0.4.1

 - **FEAT**: update changelogs to reflect breaking changes and new features for multiple OIDC platforms. ([4caca121](https://github.com/Bdaya-Dev/oidc/commit/4caca121f63fd21d71aaffa2730b092fc26a7da5))

## 0.4.0

> Note: This release has breaking changes.

- **BREAKING** **FEAT**: Added `launchAuthUrl` method to `OidcDesktop` mixin and added `launchUrl` parameter to `OidcPlatformSpecificOptions_Native`, to simplify modifying the url launching logic without overriding the manager.

## 0.3.0+16

 - Update a dependency to the latest release.

## 0.3.0+15

 - Update a dependency to the latest release.

## 0.3.0+14

 - Update a dependency to the latest release.

## 0.3.0+13

 - Update a dependency to the latest release.

## 0.3.0+12

 - Update a dependency to the latest release.

## 0.3.0+11

 - Update a dependency to the latest release.

## 0.3.0+10

 - Update a dependency to the latest release.

## 0.3.0+9

 - Update a dependency to the latest release.

## 0.3.0+8

 - Update a dependency to the latest release.

## 0.3.0+7

 - Update a dependency to the latest release.

## 0.3.0+6

 - Update a dependency to the latest release.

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

## 0.2.2

 - **FEAT**: support logout.

## 0.2.1

 - **FEAT**: initial version.

## 0.2.0+1

 - Update a dependency to the latest release.

## 0.2.0

 - Working authorization code flow, without refresh_token support.

## 0.1.0+2

 - Update a dependency to the latest release.

# 0.1.0+1

- Initial release of this plugin.