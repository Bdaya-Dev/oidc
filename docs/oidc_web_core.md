---
description: "oidc_web_core adds OpenID Connect to Dart web apps that don't use Flutter, built on package:web."
---

# [![package:oidc_web_core][package_image]][package_link]

`oidc_web_core` is OpenID Connect for Dart web apps that don't use Flutter, such as [ngdart](https://pub.dev/packages/ngdart) apps. It has no Flutter dependency and uses [package:web](https://dart.dev/interop/js-interop/package-web) for browser APIs, so it can compile to WebAssembly. WebAssembly builds need `crypto_keys_plus` 2.0.0 or later; CI runs this package's tests under `dart2wasm`. Learn more about Dart on the web at [dart.dev/web](https://dart.dev/web).

If you are building a Flutter app, use [package:oidc](oidc-getting-started.md) instead.

## Install

```bash
dart pub add oidc_web_core oidc_core
```

## Set up redirect.html

The provider sends the user back to a small HTML page that you serve from your own site, and that page hands the response to your app. The setup is the same as in `package:oidc`, so it is described once in the [web section of the getting started guide](oidc-getting-started.md#web). That section covers where to get the page, how the page and the app talk to each other, what to do when you upgrade, and troubleshooting.

Use the copy in this package's example: [redirect.html](https://github.com/Bdaya-Dev/oidc/blob/main/packages/oidc_web_core/example/web/redirect.html). It needs `oidc_web_core` 2.0.0 or newer, and loads its script from `packages/oidc_web_core/redirect.js`, which `webdev serve` and `webdev build` provide; see [where the script comes from](oidc-getting-started.md#where-the-script-comes-from).

In a pure Dart app there is no `kDebugMode`. The simplest option is to build the URL from the page the app is served from, so the same code works in development and production. If you serve the app from a subpath, put the subpath in the path, for example `Uri.base.resolve('/app/redirect.html')`. Don't use a relative path such as `'redirect.html'`: `Uri.base` is the current page, so on a deep route like `/app/settings/profile` it resolves to `/app/settings/redirect.html`.

```dart
final htmlPageLink = Uri.base.resolve('/redirect.html');

final redirectUri = htmlPageLink;
final postLogoutRedirectUri = htmlPageLink;
final frontChannelLogoutUri = htmlPageLink.replace(
  queryParameters: {
    ...htmlPageLink.queryParameters,
    'requestType': 'front-channel-logout',
  },
);
```

Register both the development and the production URLs with your provider.

## Use the manager

`OidcUserManagerWeb` takes the same arguments as `OidcUserManager` in `package:oidc`, except `id`, so it supports one manager per store. Otherwise the [usage guide](oidc-usage.md) applies. See the [example app](https://github.com/Bdaya-Dev/oidc/tree/main/packages/oidc_web_core/example) for a complete project.

1. Create the manager. This one is a public client, so it uses `OidcClientAuthentication.none`. `OidcWebStore` is the web store that doesn't need Flutter (see [OidcWebStore](oidc_web_store.md)).

    ```dart
    final manager = OidcUserManagerWeb.lazy(
      discoveryDocumentUri: OidcUtils.getOpenIdConfigWellKnownUri(
        Uri.parse('https://demo.duendesoftware.com'),
      ),
      clientCredentials: const OidcClientAuthentication.none(
        clientId: 'interactive.public.short',
      ),
      store: const OidcWebStore(),
      settings: OidcUserManagerSettings(
        redirectUri: redirectUri,
        postLogoutRedirectUri: postLogoutRedirectUri,
        frontChannelLogoutUri: frontChannelLogoutUri,
        // Scopes the provider supports and your client needs.
        scope: ['openid', 'profile', 'email', 'offline_access'],
      ),
    );
    ```

2. Initialize it once at startup.

    ```dart
    await manager.init();
    ```

3. Read the user, either as a stream or as a snapshot.

    ```dart
    manager.userChanges().listen((user) {});
    // or
    final user = manager.currentUser;
    ```

4. Log in.

    ```dart
    final user = await manager.loginAuthorizationCodeFlow();
    ```

5. Log out.

    ```dart
    await manager.logout();
    ```

[package_link]: https://pub.dev/packages/oidc_web_core
[package_image]: https://img.shields.io/badge/package-oidc__web__core-0175C2?logo=dart&logoColor=white
