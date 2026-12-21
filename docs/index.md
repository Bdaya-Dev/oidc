---
description: "oidc is an OpenID Connect and OAuth 2.0 client for Dart and Flutter. Pick the right package for Flutter apps, Dart web apps and CLIs."
---

`oidc` is an OpenID Connect and OAuth 2.0 client for Dart and Flutter. It is a federated plugin: you depend on `oidc`, and it pulls in the implementation for each platform.

If you are building a Flutter app, start with [Getting started](oidc-getting-started.md).

## Certification and conformance

[![OpenID Certified](https://openid.net/wordpress-content/uploads/2016/05/oid-l-certification-mark-l-cmyk-150dpi-90mm.jpg)](https://openid.net/certification/)

oidc 0.12.0 is OpenID Certified™ by Ahmed Fwela to the Basic RP profile of the OpenID Connect™ protocol ([listing](https://openid.net/developers/certified-openid-connect-implementations/)). Later versions are not certified. The `main` branch, at commit `ef245dfa` (unreleased, 21 December 2026), runs the OpenID conformance suite in CI and finishes Basic, Config, Implicit and Hybrid RP on every platform with no failures. The [full comparison](oidc-conformance.md) lists every profile and the platforms that ran it.

## Which package do I need?

| You are building | Depend on |
| --- | --- |
| A Flutter app (Android, iOS, macOS, Windows, Linux, web) | `oidc` and a store, usually `oidc_default_store` |
| A Dart web app without Flutter | `oidc_web_core` and `oidc_core` |
| A Dart server or command-line app | `oidc_core`, plus `oidc_loopback_listener` if you need to receive a redirect |
| A one-off sign-in from a terminal | `oidc_cli` |

## Packages you use directly

- [oidc](oidc-getting-started.md): the Flutter plugin, with `OidcUserManager` for login, logout, token refresh and session restore. ([pub.dev](https://pub.dev/packages/oidc))
- [oidc_core](oidc_core.md): pure Dart models, endpoint helpers and `OidcUserManagerBase`. ([pub.dev](https://pub.dev/packages/oidc_core))
- [oidc_web_core](oidc_web_core.md): a Flutter-free alternative to `oidc` for Dart web apps, built on [package:web](https://pub.dev/packages/web). ([pub.dev](https://pub.dev/packages/oidc_web_core))
- [oidc_default_store](oidc_default_store.md): an `OidcStore` that uses [flutter_secure_storage](https://pub.dev/packages/flutter_secure_storage) and [shared_preferences](https://pub.dev/packages/shared_preferences). ([pub.dev](https://pub.dev/packages/oidc_default_store))
- [oidc_loopback_listener](oidc_loopback_listener.md): a small HTTP server on the loopback address that receives an authorization response. ([pub.dev](https://pub.dev/packages/oidc_loopback_listener))
- [oidc_cli](oidc_cli.md): a provider-agnostic CLI for signing in to an OIDC provider, useful for local development and scripting. ([pub.dev](https://pub.dev/packages/oidc_cli))

## Platform implementation packages

`oidc` already depends on these, so you don't add them to your `pubspec.yaml`.

- [oidc_platform_interface](https://pub.dev/packages/oidc_platform_interface): the interface each platform implements.
- [oidc_android](https://pub.dev/packages/oidc_android): Android, using Auth Tab with a Custom Tabs fallback.
- [oidc_darwin](https://pub.dev/packages/oidc_darwin): iOS 13+ and macOS 10.15+, using `ASWebAuthenticationSession`. It replaces the former `oidc_ios` and `oidc_macos`.
- [oidc_web](https://pub.dev/packages/oidc_web): the web implementation.
- [oidc_desktop](https://pub.dev/packages/oidc_desktop): the shared base for Windows and Linux. It uses `oidc_loopback_listener` to receive the redirect on a local port.
- [oidc_windows](https://pub.dev/packages/oidc_windows): Windows.
- [oidc_linux](https://pub.dev/packages/oidc_linux): Linux.

## Forked packages

`oidc_core` validates tokens with `jose_plus`. `jose_plus` builds on `crypto_keys_plus` and `x509_plus`, and `crypto_keys_plus` builds on `pointycastle_plus`. All four are maintained forks of [jose](https://pub.dev/packages/jose), [crypto_keys](https://pub.dev/packages/crypto_keys), [x509](https://pub.dev/packages/x509) and [pointycastle](https://pub.dev/packages/pointycastle).

The crypto stack is ready for WebAssembly: CI runs the `pointycastle_plus`, `crypto_keys_plus`, `x509_plus`, `jose_plus`, `oidc_core` and `oidc_web_core` tests under `dart2wasm`. WebAssembly builds need `crypto_keys_plus` 2.0.0 or later. `oidc` releases that depend on an earlier version use the older, non-WASM crypto.
