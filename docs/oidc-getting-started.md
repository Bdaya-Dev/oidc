---
description: "Add OidcUserManager from package:oidc to a Flutter app, then set up Android, iOS, macOS, web, Windows and Linux redirects for sign-in."
---

# Getting started <!-- omit from toc -->

[![package:oidc][package_image]][package_link]

This page takes a Flutter app from zero to a working sign-in: install the packages, create an `OidcUserManager`, then do the one-time setup for each platform you ship to. The [example project](https://github.com/Bdaya-Dev/oidc/tree/main/packages/oidc/example) shows the finished result.

When you're done, continue with the [usage guide](oidc-usage.md).

## Install

```sh
flutter pub add oidc oidc_default_store
```

`oidc` is the package you code against. `oidc_default_store` persists the session on disk (or in browser storage on web) and, by default, encrypts tokens through [![flutter_secure_storage][flutter_secure_storage_image]][flutter_secure_storage_link] on native, DPAPI on Windows and AES-GCM on web. The platform-specific packages (`oidc_android`, `oidc_darwin`, `oidc_desktop`, `oidc_web`) come in automatically; you don't add them yourself.

Sign-in uses the system browser on every platform:

| Platform | How the browser is opened | Minimum version |
| --- | --- | --- |
| Android | Auth Tab, falling back to Custom Tabs | minSdk 24 |
| iOS | `ASWebAuthenticationSession` | iOS 13 |
| macOS | `ASWebAuthenticationSession` | macOS 10.15 |
| Web | A tab or popup landing on a `redirect.html` you serve | Modern browsers |
| Windows, Linux | The default browser, with a loopback listener for the redirect | n/a |

## A minimal example

This creates a manager, signs a user in, and signs them out. The only value that differs per platform is the redirect URI, which the sections below explain.

```dart
import 'dart:io' show Platform;

import 'package:flutter/foundation.dart' show kIsWeb;
import 'package:flutter/widgets.dart';
import 'package:oidc/oidc.dart';
import 'package:oidc_default_store/oidc_default_store.dart';

/// The redirect URI you registered with your provider, per platform.
Uri get redirectUri {
  if (kIsWeb) {
    // A page you serve; see "Web" below.
    return Uri.parse('http://localhost:22433/redirect.html');
  }
  if (Platform.isWindows || Platform.isLinux) {
    // Loopback redirect; port 0 means "pick a free port". See "Windows and Linux".
    return Uri.parse('http://127.0.0.1:0/callback');
  }
  // Android, iOS, macOS: a custom scheme you own.
  return Uri.parse('com.my.app://oauth2redirect');
}

Future<void> main() async {
  WidgetsFlutterBinding.ensureInitialized();

  final manager = OidcUserManager.lazy(
    discoveryDocumentUri: OidcUtils.getOpenIdConfigWellKnownUri(
      Uri.parse('https://idp.example.com'),
    ),
    clientCredentials: const OidcClientAuthentication.none(
      clientId: 'my_client_id',
    ),
    store: OidcDefaultStore(),
    settings: OidcUserManagerSettings(
      redirectUri: redirectUri,
      scope: const ['openid', 'profile', 'email', 'offline_access'],
    ),
  );

  // Call init() once, before anything else.
  await manager.init();

  // Fires on sign-in, sign-out and every token refresh.
  manager.userChanges().listen((user) {
    debugPrint('current user: ${user?.uid}');
  });

  // Opens the system browser. Returns null if the user closes it.
  final user = await manager.loginAuthorizationCodeFlow();
  debugPrint('signed in as ${user?.uid}');

  // Ends the session and forgets the user locally. It also signs out at the
  // provider when you set a postLogoutRedirectUri.
  await manager.logout();
}
```

`clientCredentials`, `store` and `settings` are required. `OidcClientAuthentication.none` is for public clients, which is what a mobile, desktop or web app normally is; see [Usage](oidc-usage.md#clientcredentials) for the other methods.

## Android

### Redirect handling

`oidc_android` ships its own transparent redirect receiver, so you only declare the scheme of your `redirect_uri` through a manifest placeholder. In `android/app/build.gradle`, under `defaultConfig`:

```diff
defaultConfig {
    applicationId "com.my.app"
    minSdkVersion flutter.minSdkVersion
    targetSdkVersion flutter.targetSdkVersion
    versionCode flutterVersionCode.toInteger()
    versionName flutterVersionName
+   manifestPlaceholders += [
+       'oidcRedirectScheme': 'com.my.app'
+   ]
}
```

- Set `oidcRedirectScheme` to the scheme of your `redirect_uri`: a reverse-DNS string you own, per [RFC 8252 §7.1](https://datatracker.ietf.org/doc/html/rfc8252#section-7.1). With `com.my.app`, the redirect URI is `com.my.app://oauth2redirect`.
- If the scheme would contain an underscore, use a dot instead. Schemes can't contain underscores.
- Keep `minSdkVersion` at `flutter.minSdkVersion`, which is 24 on the Flutter versions this package supports. `oidc_android` needs 23 or higher (it depends on `androidx.browser:browser:1.10.0`), and `flutter_secure_storage` 11, which `oidc_default_store` uses, needs 24. If you're upgrading from `oidc_android` 1.0.1 or earlier, whose floor was 21, check that you haven't pinned a lower value.
- Don't add an `<intent-filter>`, `launchMode` or `taskAffinity` to `MainActivity`. The plugin delivers the redirect itself.

Auth Tab returns the redirect through the Activity Result API, which needs Chrome 137 or newer and a host activity that extends `ComponentActivity` (`FlutterFragmentActivity`, not the default `FlutterActivity`). Without both, sign-in falls back to a plain Custom Tab and the plugin's receiver catches the redirect instead. Either way, the placeholder above is what makes login work.

Android can close your app while the user is in the browser. The login call is then gone, but the manager finishes the sign-in when the app runs again. If the redirect is already there, `init()` does it and `currentUser` is set afterwards. If the user returns from the browser later, `currentUser` is still `null` after `init()`, and `userChanges()` emits the user, so listen to it. See [If Android closes your app during the sign-in](https://pub.dev/packages/oidc_android#if-android-closes-your-app-during-the-sign-in) for what this needs.

An `https://` redirect URI additionally needs a verified [Android App Link](https://developer.android.com/training/app-links/verify-android-applinks) (you host an `assetlinks.json`). Custom schemes need no verification and are simpler for most apps.

If you're upgrading from a `flutter_appauth`-based setup, delete the old `appAuthRedirectScheme` placeholder and any redirect `<intent-filter>` you added to `MainActivity`. `package:oidc` no longer depends on `flutter_appauth`.

### Secure storage: disable backup

[Source](https://pub.dev/packages/flutter_secure_storage#configure-android-version)

Android can back up app data, and restoring it on another device leaves you with encrypted tokens that can't be decrypted. Exclude the secure-storage preferences from backup. The files with `oidc_default_store` in their name belong to `OidcDefaultStore()`, the other two to any storage that uses the defaults of `flutter_secure_storage`:

1. Create `android/app/src/main/res/xml/backup_rules.xml`:

    ```xml
    <?xml version="1.0" encoding="utf-8"?>
    <full-backup-content>
        <exclude domain="sharedpref" path="FlutterSecureStorage.xml"/>
        <exclude domain="sharedpref" path="FlutterSecureKeyStorage.xml"/>
        <exclude domain="sharedpref" path="oidc_default_store.xml"/>
        <exclude domain="sharedpref" path="FlutterSecureKeyStorage:oidc_default_store.xml"/>
    </full-backup-content>
    ```

2. Create `android/app/src/main/res/xml/data_extraction_rules.xml`:

    ```xml
    <?xml version="1.0" encoding="utf-8"?>
    <data-extraction-rules>
        <cloud-backup>
            <exclude domain="sharedpref" path="FlutterSecureStorage.xml"/>
            <exclude domain="sharedpref" path="FlutterSecureKeyStorage.xml"/>
            <exclude domain="sharedpref" path="oidc_default_store.xml"/>
            <exclude domain="sharedpref" path="FlutterSecureKeyStorage:oidc_default_store.xml"/>
        </cloud-backup>
        <device-transfer>
            <exclude domain="sharedpref" path="FlutterSecureStorage.xml"/>
            <exclude domain="sharedpref" path="FlutterSecureKeyStorage.xml"/>
            <exclude domain="sharedpref" path="oidc_default_store.xml"/>
            <exclude domain="sharedpref" path="FlutterSecureKeyStorage:oidc_default_store.xml"/>
        </device-transfer>
    </data-extraction-rules>
    ```

3. Reference both files from the `application` tag in `android/app/src/main/AndroidManifest.xml`:

    ```diff
    <application
        android:label="example"
        android:name="${applicationName}"
        android:icon="@mipmap/ic_launcher"
    +   android:fullBackupContent="@xml/backup_rules"
    +   android:dataExtractionRules="@xml/data_extraction_rules"
        >
    ```

### MultiDex

[Source](https://docs.flutter.dev/deployment/android#enabling-multidex-support)

If your build complains about the 64K method limit, run `flutter run` once from a terminal (not an IDE). It offers to enable MultiDex; answer `y`.

## iOS

`oidc_darwin` uses the system `ASWebAuthenticationSession`, which registers your redirect scheme at runtime. You don't add `CFBundleURLTypes` or `CFBundleURLSchemes` to `ios/Info.plist`.

- Set the deployment target to iOS 13.0 or higher, in Xcode and in `ios/Podfile` (`platform :ios, '13.0'`).
- Use a custom-scheme redirect such as `com.my.app://oauth2redirect`. An `https` (Universal Link) redirect also works on iOS 17.4 and later, but your app then needs an [Associated Domains](https://developer.apple.com/documentation/xcode/supporting-associated-domains) entitlement.

## macOS

macOS uses `ASWebAuthenticationSession` too, with the same runtime scheme registration and no `Info.plist` entry.

- Set the deployment target to macOS 10.15 or higher, in Xcode and in `macos/Podfile` (`platform :osx, '10.15'`).
- Use a custom-scheme redirect such as `com.my.app://oauth2redirect`.

### Network entitlement

macOS apps run in the App Sandbox, which blocks outbound network by default. Add the network-client entitlement to both `macos/Runner/DebugProfile.entitlements` and `macos/Runner/Release.entitlements`:

```xml
<key>com.apple.security.network.client</key>
<true/>
```

Signed and notarized builds also need the [Hardened Runtime](https://docs.flutter.dev/platform-integration/macos/building#hardened-runtime), which works with this entitlement.

### Secure storage: keychain sharing

[Source](https://pub.dev/packages/flutter_secure_storage#configure-macos-version)

`OidcDefaultStore` uses the data protection keychain on macOS, which needs Keychain Sharing and a provisioning profile. Add it to both entitlements files:

```xml
<key>keychain-access-groups</key>
<array/>
```

If you can't sign with that entitlement (an unsigned build, or a free developer account), use the legacy keychain instead. Per the `flutter_secure_storage` README it needs neither the entitlement nor a profile:

```dart
final store = OidcDefaultStore(
  secureStorageInstance: OidcDefaultStore.createHardenedSecureStorage(
    mOptions: const MacOsOptions(usesDataProtectionKeychain: false),
  ),
);
```

## Web

On web, the sign-in happens in a separate tab or popup that lands on a page you serve, `redirect.html`. That page hands the response to your app and closes itself.

1. Copy [redirect.html](https://github.com/Bdaya-Dev/oidc/blob/main/packages/oidc/example/web/redirect.html) from the example project into your app's `web/` folder. It is a small page with your texts and style; the logic is a script that ships with the package. The name and location don't matter, but your `redirect_uri` must point at it. This page needs `oidc` 6.0 or newer; on 5.x, use [the self-contained page](https://github.com/Bdaya-Dev/oidc/blob/main/packages/oidc_web_core/example/web/redirect_5x.html).
2. Register the URLs with your provider, then pass them to the manager:

    ```dart
    final htmlPageLinkDevelopment = Uri.parse('http://localhost:22433/redirect.html');
    final htmlPageLinkProduction = Uri.parse('https://mywebsite.com/redirect.html');

    final htmlPageLink = kDebugMode ? htmlPageLinkDevelopment : htmlPageLinkProduction;

    final redirectUri = htmlPageLink;
    final postLogoutRedirectUri = htmlPageLink;
    final frontChannelLogoutUri = htmlPageLink.replace(
      queryParameters: {
        ...htmlPageLink.queryParameters,
        'requestType': 'front-channel-logout',
      },
    );
    ```

    The `requestType=front-channel-logout` parameter is how the page tells a logout request from a login redirect.

You can restyle the page. Keep the `id`s and the script tag. To translate it, change the heading, the sentence under it and the `data-` attributes of the `oidc-card` element. The sentence under the heading is only read when the script didn't load. If you run several managers on one page, they can all use this same file; see [Multiple managers](oidc-multiple-managers.md).

### Where the script comes from

The page loads `redirect.js` from the package, from the same build as your app:

| App | `src` of the script tag |
|---|---|
| Flutter web | `assets/packages/oidc_web_core/redirect.js` |
| Dart web (`webdev`) | `packages/oidc_web_core/redirect.js` |

The address is relative to your `redirect_uri`, the address the page is served at, so it works under any base href. Change it in these cases:

- **The page is in a subfolder**, such as `web/auth/redirect.html`: start the address with `../`.
- **A rewrite rule serves the page at another path**, such as `/auth/callback`: write the address from the root, such as `/assets/packages/oidc_web_core/redirect.js`.
- **You serve assets from another host**: write the full address there. Serving it from your app's own host, where the build puts it anyway, also works.

The page has no inline script, so it works with `script-src 'self'` in a Content Security Policy (add the other host if the script comes from one). The `<style>` block is inline: if your `style-src` doesn't allow that, move it into a CSS file.

Don't let your host cache the script for longer than your app's own files.

### How the page talks to the app

The page and the app exchange messages over a `BroadcastChannel`:

- On load, the page posts the redirect to the app as `{"v":2,"type":"redirect","uri":"<full redirect url>"}`.
- When the app has finished (the token exchange succeeded or failed), it posts back `{"v":2,"type":"ack","status":"ok"|"error","message":"<short message>"}`.

The page shows a success state only after an `ok` ack. It shows an error state after an `error` ack, or when the provider put an error in the redirect itself (`error`, `error_description`, `error_uri`; see [RFC 6749 §4.1.2.1](https://datatracker.ietf.org/doc/html/rfc6749#section-4.1.2.1)). If no ack arrives within about 10 seconds, or the browser won't let the script close the tab, the page falls back to a neutral "you can now close this tab" message.

Before it sends the message, the page stores the answer in `localStorage`. The app uses that copy when the browser reports the tab as closed and no message has come.

The app and the script stay compatible in both directions, so a browser that still has an older script cached keeps working.

### When the user cancels, goes back or closes the tab

When the user cancels at the provider, the call throws an `OidcException` with the provider's error.

When the user closes the tab or popup without finishing, the call throws an `OidcException` whose `extra['reason']` is `window_closed`. It does so once your app has been visible and focused for 60 seconds without a break. Only a tab that is closed before it could go to the provider ends the call at once.

The call waits because your app can't always tell a closed tab from an open one. When a page is sent with a `Cross-Origin-Opener-Policy` header, the browser can report the tab as closed while the user is still signing in. Some sign-in pages send this header. Your own app may need it too: Flutter's [multi-threaded WebAssembly rendering](https://docs.flutter.dev/platform-integration/web/wasm) requires it with the value `same-origin`.

With such a header, the call also ends when the user is back in your app for that long and the tab is still open, for example to confirm the sign-in on their phone. If they confirm after that, your app signs them in the next time it starts.

You can end the call sooner:

- Offer a button that calls `manager.cancelInteraction()`. The call then returns `null`.
- Set `flowTimeoutSeconds` in `OidcPlatformSpecificOptions_Web`. The call then throws an `OidcFlowTimeoutException` when the time is up, whether or not the tab is open.
- Set `closedWindowEndsFlow` to `true` there. The call then throws the `window_closed` exception as soon as the browser reports the tab as closed. Use it only if neither your app nor any sign-in page sends that header. Otherwise the call fails while the user is still signing in. Check the pages of every provider that yours sends the user on to as well.

The same goes for a `logout()` that waits for the provider to send the user back. After `cancelInteraction()` the user is signed out of your app. After one of the exceptions they are still signed in.

A sign-in can still be finished after its call has ended this way, for example with a link in an email from the provider. The app then signs the user in the next time it starts.

With the `samePage` launch mode, the app starts again after a Cancel and finds the provider's error in [`failedRedirectSignIn`](oidc-usage.md#sign-ins-that-failed-after-a-redirect). The browser's Back button leads to the sign-in page again, and a user who finishes there is signed in.

In both cases a sign-in can be finished for up to 24 hours. A sign-out in the app, or a newer sign-in that works, ends it earlier: whoever finishes it after that isn't signed in. A newer sign-in that works also ends a `logout()` that never got its answer, so finishing that one later signs nobody out of the app. This holds within one tab. A `logout()` that is still waiting in another tab of your app signs the user out there when they finish it, and deletes the stored session, also when it is newer.

A user can also go back after a sign-in that worked and finish it once more, or finish one that has ended. The page then finds no open request and goes to your app's start page, taken to be the folder `redirect.html` is in.

### Upgrading

`flutter pub upgrade` brings the new script with the package. The page itself is yours and stays as it is.

A page copied from an earlier version has the script inside it. It keeps working, but it doesn't change when you upgrade. For example, it stays open when a user finishes the same sign-in twice, and tells them to return to the app. [Replace it once](oidc-migrating-to-6.md#replace-redirecthtml-one-last-time) to get the changes.

### Where a samePage redirect returns to

With the `samePage` launch mode, the page sends the tab back to the `originalUri` you passed to the login or logout call. The page returns only to addresses of your own site: an `http` or `https` address with the same scheme, host and port as `redirect.html`, written in full or relative to it. For anything else it goes to your app's start page, taken to be the folder `redirect.html` is in, and writes a warning to the browser console that names no address. The sign-in or sign-out still completes there.

`originalUri` is stored as you pass it, so check an address from outside your app before you navigate to it in your own code.

### Troubleshooting

If the page stays on "If this page does not change, close it and return to the app.", its script didn't load. Open the address in the script tag in your browser: it has to answer with the JavaScript, not with a `404` or with your `index.html` (a rewrite rule of a single-page app). See [Where the script comes from](#where-the-script-comes-from). `oidc` 5.x has no such script: use [the self-contained page](https://github.com/Bdaya-Dev/oidc/blob/main/packages/oidc_web_core/example/web/redirect_5x.html).

If the tab stays blank, or your host or proxy shows a `502` or `504`, the `redirect_uri` isn't serving the page, and the app never hears back. Check that your host or reverse proxy serves `redirect.html` at the exact `redirect_uri` path in every environment. Meanwhile, the pending login stays unresolved; return to the app to cancel it, or let it time out, and retry once the page loads.

### Secure storage on web

[Source](https://pub.dev/packages/flutter_secure_storage#configure-web-version)

`flutter_secure_storage` on web is an experimental implementation built on WebCrypto. The browser creates the key, so the encrypted values in `localStorage` only work in the same browser on the same domain. Serve your site with HTTP Strict Transport Security and the usual security headers, or an attacker who can inject JavaScript can read what's stored. See [MDN on Strict-Transport-Security](https://developer.mozilla.org/en-US/docs/Web/HTTP/Headers/Strict-Transport-Security).

## Windows and Linux

Desktop sign-in opens the default browser and catches the redirect on a small HTTP server the app starts on the loopback interface ([RFC 8252 §7.3](https://datatracker.ietf.org/doc/html/rfc8252#section-7.3)). There's nothing to configure in the project, but you do have to choose and register the redirect URI.

Prefer the literal address `127.0.0.1` over `localhost` ([RFC 8252 §8.3](https://datatracker.ietf.org/doc/html/rfc8252#section-8.3)), because it does not depend on name resolution. A `localhost` redirect also works: the listener then serves both `127.0.0.1` and `::1`.


```dart
redirectUri: Uri.parse('http://127.0.0.1:0/callback'),
```

The port has two options:

- Port `0` picks a free port every time the flow starts, and the real port is written into the `redirect_uri` before the browser opens. This avoids clashes with other software. It requires a provider that lets a loopback redirect use any port, which RFC 8252 §7.3 says it should. With such a provider you register `http://127.0.0.1/callback` and any port matches. If yours doesn't accept that, use a fixed port.
- A fixed port, such as `http://127.0.0.1:44444/callback`, works with providers that match redirect URIs exactly. You register that exact URI. If another program already holds the port, the sign-in can't start, so pick one that's unlikely to be taken.

The path (`/callback` here) is optional. The server answers only on that path and returns a "not found" page for everything else.

If you set a `postLogoutRedirectUri`, it works the same way and needs registering too. You can change the pages the browser shows after sign-in through `OidcPlatformSpecificOptions_Native`, described in [Usage](oidc-usage.md#settings).

After the sign-in, the app asks the system to show its window in front of the browser again. The system has the last word. On Windows the user may have to click the window before typing, and on Linux some desktops only show a notification. So let the success page say that the user can return to the app.

On Linux, secure storage needs extra system packages; see below.

### Secure storage on Linux

[Source](https://pub.dev/packages/flutter_secure_storage#configure-linux-version). See also [flutter_secure_storage#545](https://github.com/mogol/flutter_secure_storage/issues/545).

You need `libsecret-1-dev` and `libjsoncpp-dev` to build, and `libsecret-1-0` and `libjsoncpp1` to run (add them as dependencies when you package the app). With snapcraft:

```yaml
parts:
  uet-lms:
    source: .
    plugin: flutter
    flutter-target: lib/main.dart
    build-packages:
      - libsecret-1-dev
      - libjsoncpp-dev
    stage-packages:
      - libsecret-1-0
      - libjsoncpp-dev
```

You also need a keyring service: `gnome-keyring` on GNOME, `ksecretsservice` on KDE, or a lightweight provider such as [secret-service](https://github.com/yousefvand/secret-service). On a headless machine the keyring also has to exist before the app starts; the [store page](oidc_default_store.md) has a recipe that seeds one.

Windows needs no extra setup.

## If the store throws

`OidcDefaultStore` never falls back to plaintext. If secure storage can't be read or written, it throws an `OidcException` that names the likely platform cause: an unsigned macOS build using the data protection keychain, a Linux machine without an unlocked keyring, or an Android device below `minSdk` 24. Fix the setup above, or use `OidcDefaultStore.insecure()` if you accept plaintext tokens at rest.

[package_link]: https://pub.dev/packages/oidc
[package_image]: https://img.shields.io/badge/package-oidc-0175C2?logo=dart&logoColor=white

[flutter_secure_storage_link]: https://pub.dev/packages/flutter_secure_storage
[flutter_secure_storage_image]: https://img.shields.io/badge/package-flutter__secure__storage-0175C2?logo=dart&logoColor=white
