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

When the user closes the browser without finishing, a sign-in returns `null` and a logout signs the user out. This includes a Custom Tab that covers only part of your app (`partialCustomTabs`). While such a tab is open, the user can resize it, tap your app behind it or switch to another app, and the call keeps waiting. After the tab is closed, the call can take about a second to end.

### Links that aren't the answer

What happens to such a link depends on the path. On both, the plugin compares the address with your redirect URI, or for a logout with your post-logout redirect URI. It ignores one slash at the end of the path, and upper and lower case in the scheme and host.

On the intent-filter path the browser is still open, so the plugin ignores a link that isn't the answer, and the user can still finish. If the user comes back to your app without a result, the call ends the same way as when the user closes the browser: a sign-in returns `null`, and a logout signs the user out. These links are the answer:

- For a sign-in, a link to the redirect URI with the `state` of that request, or with an error and no `state`. Some providers leave the `state` out of an error.
- For a logout, a link to the post-logout redirect URI, unless it is the answer to a sign-in: one with a code, a token or a signed response, or an error with another `state`. So both URIs can be the same.

Each ignored link is reported as an `OidcBrowserNativeWarningEvent` with the code `redirectIgnored`, in `OidcUserManager.events()` and `OidcFlutter.nativeBrowserEvents()`. The event says why the link was ignored and holds no part of the link.

An Auth Tab closes with the one link it hands over, so there is nothing left to wait for. The manager gets every link to the right address, and the call throws an `OidcException` if the link isn't the answer. It also throws if the link goes to another address. A logout that throws doesn't sign the user out.

On both paths, `logout()` accepts only the answer to a logout of the same manager, or one without a `state`, because some providers don't send it back. After any other answer it throws an `OidcException`, and the user stays signed in.

If your provider leaves the `state` out of a successful sign-in, the call throws after an Auth Tab. On the intent-filter path the link is ignored, and the call returns `null` once the user closes the browser. OAuth 2.0 requires the provider to return the `state` it was sent, so this has to be fixed at the provider.

### If Android closes your app during the sign-in

Android can end your app's process to free memory while the user is in the browser. On both paths, the sign-in is finished when the app runs again: the plugin keeps the redirect in a private file that backups leave out, and `OidcUserManager.init()` picks it up. The user is signed in when `init()` returns. If the redirect arrives after `init()`, the manager finishes the sign-in then, and `userChanges()` emits the user.

Only a sign-in that was still open when the process ended is finished this way. If your app had cancelled it, or its `flowTimeoutSeconds` has passed, a redirect from a tab that is still open is ignored. So is any link that doesn't match the `redirect_uri` and `state` of an open sign-in. The plugin writes each sign-in to the same file before it opens the browser, so it knows which ones are open. Without `flowTimeoutSeconds`, a sign-in counts as open for 24 hours at most.

The `loginAuthorizationCodeFlow()` call that opened the browser ended with the old process and never returns. Read the user from `currentUser` after `init()`, or listen to `userChanges()`.

Two things end the sign-in without an event, and the user has to sign in again:

- Your app calls `logout()` or `forgetUser()` before the sign-in is finished. The user stays signed out, also after the next start of the app. `revokeAccessToken()` and `revokeRefreshToken()` do the same once they succeed, unless you set `forgetUser` to `false`.
- Android ends the process again while the manager exchanges the authorization code for tokens. The plugin deletes the redirect right before that, because a code can be used only once.

This needs a store that survives the process, such as `OidcDefaultStore`, and a manager with the same `id` as before. The plugin keeps a redirect for 24 hours at most, but the provider's authorization code usually expires much sooner. When the sign-in can't be finished, `init()` still succeeds, `events()` emits an `OidcRedirectSignInFailedEvent` and `failedRedirectSignIn` holds the same value.

If several managers with that `id` are running, for example in two Flutter engines, only one of them finishes the sign-in. The others stay as they are and emit no event. So dispose a manager before you make another one with the same `id`.

On the intent-filter path the browser stays open after such a sign-in, and the user has to close it to get back to your app.

## Limits

- A Custom Tab that the user minimizes into Chrome's floating window and then closes from there is detected only when the user allows Chrome usage reporting. Otherwise the flow keeps waiting. Set `flowTimeoutSeconds` on `OidcNativeOptionsAndroid` to bound the wait; the next sign-in from the same manager also replaces it.
- If a Flutter engine detaches while a sign-in is pending, the pending call ends as cancelled. A redirect that arrives afterwards is kept for the next engine, as if Android had closed the app.
- An Auth Tab hands its result to your activity. If the process dies in the moment before the tab covers that activity, Android drops the activity, and the user has to sign in again. The intent-filter path doesn't have this limit.
- A logout that Android interrupts isn't resumed. If you use a `postLogoutRedirectUri`, the user is still signed in when the app runs again, even though the session at the provider may have ended. Call `logout()` or `forgetUser()` again.
- If you embed Flutter in an activity that is neither a `FlutterActivity` nor a `ComponentActivity`, forward its `onNewIntent` to Flutter. Otherwise the plugin can miss that the user closed the browser within five seconds after your app cancelled an earlier sign-in.

## Documentation

See the [getting started guide](https://bdaya-dev.github.io/oidc/oidc-getting-started/) for the full Android setup, including secure storage.
