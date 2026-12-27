# Upgrading to oidc 3.0

Version 3.0 fixes Android sign-in on browsers without Auth Tab support. The Android build needs one manifest placeholder again. Nothing changes for other platforms.

| Package | From | To |
| --- | --- | --- |
| oidc | 2.0.0 | 3.0.0 |
| oidc_android | 1.0.1 | 2.0.0 |
| oidc_core | 2.0.0 | 2.1.0 |
| oidc_web_core | 1.1.0 | 1.1.1 |
| oidc_default_store, oidc_darwin | 1.1.0 | 1.1.1 |
| oidc_platform_interface, oidc_web, oidc_linux, oidc_windows | 1.0.1 | 1.0.2 |

## Before you start

```yaml
dependencies:
  oidc: ^3.0.0
```

Pure Dart apps are not affected by anything on this page. `oidc_core` 2.1.0 only adds API.

## Android needs the redirect scheme placeholder

This applies to Flutter apps on Android only. In oidc 1.0 and 2.0 the redirect was captured only by Auth Tab (Chrome 137 or newer). Any other browser opened the page as a plain Custom Tab, which does not intercept the redirect, and the user ended on a blank tab. `oidc_android` 2.0 brings back a redirect receiver that catches the redirect on those browsers. Auth Tab is still used where it is available, and whichever path fires first wins.

The receiver needs to know your redirect scheme. Add the `oidcRedirectScheme` placeholder to `android/app/build.gradle`:

```gradle
android {
    defaultConfig {
        minSdkVersion 23
        manifestPlaceholders += ['oidcRedirectScheme': 'com.example.app']
    }
}
```

In `android/app/build.gradle.kts`:

```kotlin
android {
    defaultConfig {
        minSdk = 23
        manifestPlaceholders["oidcRedirectScheme"] = "com.example.app"
    }
}
```

Use the scheme of your `redirect_uri`, for example `com.example.app` for `com.example.app://oauth2redirect`. A scheme cannot contain `_`, so replace underscores in your application id with dots.

The library ships no default for the placeholder on purpose. If you leave it out, the build fails at the manifest merge and names `oidcRedirectScheme`. You do not edit `AndroidManifest.xml` yourself.

Who has to act:

- Apps that already set `oidcRedirectScheme`, as the 1.0 docs said, have nothing to do. The placeholder was ignored in 1.0 and 2.0 and is used again now.
- Apps that followed the Auth Tab setup and removed the placeholder must add it back.
- Apps still carrying the old `appAuthRedirectScheme` placeholder can delete it. Nothing reads it.

An `https` redirect still needs a verified Android App Link.

## The minimum SDK is 23

`oidc_android` now declares `minSdkVersion 23`, because `androidx.browser` 1.10 needs it. Version 1.x declared 21, so an app below 23 failed the manifest merge anyway. Set 23 or higher. The secure storage in [oidc 5](oidc-5.md) raises this to 24.

## The host activity can be a plain FlutterActivity again

A plain `FlutterActivity` works in 3.0. The plugin opens a Custom Tab and the receiver catches the redirect. `FlutterFragmentActivity` is still better, because Auth Tab's result survives the process being killed while the browser is open. On the receiver path, if Android kills your process during sign-in, the user has to start again.

## Other changes worth knowing

`oidc_core` 2.1.0 adds `getAccessToken({minValidity, forceRefresh})`, which refreshes only when needed and shares one refresh between concurrent callers. It also adds `OidcInteractionRequiredException` for failures that need an interactive login, and `createDPoPProof` for apps that use DPoP. See the [usage guide](../oidc-usage.md).
