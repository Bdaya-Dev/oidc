## 2.0.0

> Note: This release has breaking changes.

 - **DOCS**: add the changelogs of the 1.0.1, 4.0.1 and 1.1.2 releases ([#695](https://github.com/Bdaya-Dev/oidc/issues/695)). ([e06fe7d8](https://github.com/Bdaya-Dev/oidc/commit/e06fe7d8aff6da40320241d4b0aef3e3322d0518))
 - **DOCS**: fix final-review findings (WASM claims, popup mode, fork metadata). ([824943de](https://github.com/Bdaya-Dev/oidc/commit/824943de353e22b3864367bd2133f5112c66f431))
 - **DOCS**(jose_plus,crypto_keys_plus,x509_plus): rewrite READMEs as maintained forks. ([6de8ca1e](https://github.com/Bdaya-Dev/oidc/commit/6de8ca1ed35e8d3060f0718884b9467acf98a351))
 - **BREAKING** **REFACTOR**(oidc_core,crypto_keys_plus,oidc_default_store): clean up the public API for 6.0 ([#708](https://github.com/Bdaya-Dev/oidc/issues/708)). ([adfcdeae](https://github.com/Bdaya-Dev/oidc/commit/adfcdeae70227e17371de6e74f233a98bd83939c))
 - **BREAKING** **FEAT**(crypto_keys_plus): make the oidc packages WASM-ready ([#516](https://github.com/Bdaya-Dev/oidc/issues/516)). ([dc0ef808](https://github.com/Bdaya-Dev/oidc/commit/dc0ef8088842b8672ea2595bd44d8c553fea8d9b))

## 1.0.1

 - **FIX**(crypto_keys_plus): creating Ed25519 keys, and signing and verifying with them, works again on the web with newer Flutter versions. Keys and signatures you already have stay valid, and the same key and message still give the same signature.
 - **FIX**(crypto_keys_plus): `verify` now returns `false` for the few Ed25519 public keys that are written in a form RFC 8032 doesn't allow. Normally generated keys never have that form.
 - **FIX**(crypto_keys_plus): on the web, `verify` now applies the same Ed25519 signature checks as on the other platforms.

## 1.0.0

> Note: This release has breaking changes.

 - **FIX**: resolve all four library bugs; drive honest unit coverage to ~95% ([#368](https://github.com/Bdaya-Dev/oidc/issues/368)). ([c86bee17](https://github.com/Bdaya-Dev/oidc/commit/c86bee17189a0a70fee947c685e91a55062b1d35))
 - **FIX**(crypto_keys_plus): resolve pub.dev publish dry-run warnings. ([5bee9a89](https://github.com/Bdaya-Dev/oidc/commit/5bee9a8954e4fc5412f20db826aa7fe053eebabb))
 - **FEAT**(crypto): RSASSA-PSS (PS256/384/512) + EdDSA/Ed25519. ([6c5c6741](https://github.com/Bdaya-Dev/oidc/commit/6c5c674149fe0504207c95aefbda7fedfca72ae9))
 - **BREAKING** **FEAT**: consolidate jose_plus, crypto_keys_plus, x509_plus into the workspace. ([3fffc6cd](https://github.com/Bdaya-Dev/oidc/commit/3fffc6cd51f2abb0ead643acc2ec4d5741fac8e5))

## 0.5.0
  -   **UPGRADE**: migrated to pointycastle 4.0.0.

## 0.4.0
  -   **REFACTOR**: remove dependency on quiver.
  -   **FIX**: return null instead of throwning when seeing an uknown curve/key type...  

## 0.3.0+1

 - **REFACTOR**: use OAEPEncoding.withSHA256 implementation from pointycastle. ([00510d2e](https://github.com/appsup-dart/crypto_keys/commit/00510d2e3df5b24541230832c162f06c571cd18c))
 - **REFACTOR**: use ECCurve_secp256k1 implementation of pointycastle. ([fa323419](https://github.com/appsup-dart/crypto_keys/commit/fa323419ee9b8512707b7903a43a86d3dca89e70))
 - **FIX**: A256GCM-encrypted content produced by this package not always decrypted correctly by other tools (pull request [#10](https://github.com/appsup-dart/crypto_keys/issues/10) of tallinn1960). ([45d65b35](https://github.com/appsup-dart/crypto_keys/commit/45d65b357e7bf313b64f25cb80bd23c9d9d682e2))
 - **FIX**: add missing ES256K algorithm to list of supported algorithms (pull request [#11](https://github.com/appsup-dart/crypto_keys/issues/11) from muhammadsaddamnur). ([c7e32c67](https://github.com/appsup-dart/crypto_keys/commit/c7e32c67b92953e30a1b791f4572c5d70567b75a))


## 0.3.0

- It is now a static error to pass a nullable algorithm parameter to `createVerifier` and `createSigner`

## 0.2.0

- Port to null-safety

## 0.1.4

- Upgraded dependency to Pointy Castle's new 2.0.0 release.

## 0.1.3

- Added support for P-256K curve

## 0.1.2

- Added RSAES-OAEP-256
- Generate assymetric key pairs

## 0.1.1

- Fix for running on web
- Added RSAES-OAEP 

## 0.1.0

- Initial version
