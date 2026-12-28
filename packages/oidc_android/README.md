# oidc_android

[![Test and Code Coverage](https://github.com/Bdaya-Dev/oidc/actions/workflows/tests.yaml/badge.svg?branch=main)](https://github.com/Bdaya-Dev/oidc/actions/workflows/tests.yaml?query=branch%3Amain)

The Android implementation of [`oidc`](https://pub.dev/packages/oidc). You normally depend on `oidc`, not on this package. It is endorsed, so Flutter adds it to your Android build automatically.

It opens the authorization and end-session URLs in an Auth Tab (falling back to a Chrome Custom Tab) and returns the captured redirect to Dart. The OIDC logic itself lives in `oidc_core`.

## Setup

### minSdkVersion

Set `minSdkVersion` to 23 or higher in `android/app/build.gradle`. This package depends on `androidx.browser:browser:1.10.0`, which declares `minSdk 23`, and a lower value fails the manifest merge. Upgrading from `oidc_android` 1.0.1 or earlier? Its floor was 21, so this is the one change that can break your build.

### Android Gradle Plugin, Gradle and Kotlin

The plugin takes the build tools from your app, so it has no floor of its own beyond Flutter 3.44 (see the SDK constraint in `pubspec.yaml`). It builds on Android Gradle Plugin 8.x and 9.x. The test suite and example run on AGP 9.3.1, Gradle 9.5.0 and Kotlin 2.4.20, and the example builds with `android.builtInKotlin` set to both `true` and `false`.

Flutter 3.50 itself requires AGP 9.1.1, Gradle 9.3.1 and, when your app applies the Kotlin Gradle Plugin, Kotlin 2.4.10. That is a requirement of your Flutter version, not of this package; see Flutter's [Android build tool minimums](https://docs.flutter.dev/release/breaking-changes/android-build-tool-minimum-versions) guide. On Flutter 3.44 to 3.47 you can stay on AGP 8.11.1 and Gradle 8.14.

### Redirect scheme

The package ships its own redirect receiver, `OidcRedirectActivity`. You don't add an `<intent-filter>` to `MainActivity` or change its `launchMode` or `taskAffinity`. You only tell the receiver which scheme to catch, with a manifest placeholder in `android/app/build.gradle`:

```gradle
android {
    defaultConfig {
        minSdkVersion 23
        manifestPlaceholders += ['oidcRedirectScheme': 'com.example.app']
    }
}
```

Then use a `redirect_uri` with that scheme, for example `com.example.app://oauth2redirect`. Pick a reverse-DNS scheme you own ([RFC 8252 section 7.1](https://datatracker.ietf.org/doc/html/rfc8252#section-7.1)). A scheme can't contain `_`, so replace underscores in your `applicationId` with dots.

The placeholder has no default on purpose. A default declared in the library would be substituted before your app's manifest merge and silently shadow your scheme. If you leave it out, the build fails at the manifest merge and names `oidcRedirectScheme`.

Migrating from `flutter_appauth`? Remove the old `appAuthRedirectScheme` placeholder and any redirect `<intent-filter>` you added to `MainActivity`.

### HTTPS redirects

An `https` redirect needs a verified [Android App Link](https://developer.android.com/training/app-links/verify-android-applinks): host an `assetlinks.json` for your domain. Custom schemes need no verification and are simpler.

### Host activity

Auth Tab returns the redirect through the Activity Result API, which needs a `ComponentActivity` host. Extend `FlutterFragmentActivity` in your `MainActivity`:

```kotlin
import io.flutter.embedding.android.FlutterFragmentActivity

class MainActivity : FlutterFragmentActivity()
```

With a plain `FlutterActivity` login still works. The plugin opens a Custom Tab and the redirect arrives through `OidcRedirectActivity` instead.

## How the redirect is captured

Two paths run side by side, and whichever fires first wins:

| Browser | Capture path |
| --- | --- |
| Chrome 137+ with a `ComponentActivity` host | Auth Tab's Activity Result API, which survives a configuration change such as a rotation |
| Any other browser or host | The `OidcRedirectActivity` intent-filter, delivered in memory |

If Android kills your app's process while the browser is open, the sign-in isn't resumed on either path for now. The result is dropped when the app comes back, and the user has to sign in again.

## Limits

- A Custom Tab that the user minimizes into Chrome's floating window and then closes from there is detected only when the user allows Chrome usage reporting. Otherwise the flow keeps waiting. Set `flowTimeoutSeconds` on `OidcNativeOptionsAndroid` to bound the wait; the next sign-in from the same manager also replaces it.
- If a Flutter engine detaches while a sign-in is pending, the pending call ends as cancelled and a redirect that arrives afterwards is ignored.

## Documentation

See the [getting started guide](https://bdaya-dev.github.io/oidc/oidc-getting-started/) for the full Android setup, including secure storage.
