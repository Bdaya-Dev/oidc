# Upgrading to oidc 6.0

oidc 6.0 changes how sign-in browsers behave on native platforms (several managers now share one browser in turn, and timeouts and launch failures have their own exceptions) and removes three deprecated members. Most apps need no code change. The sections are ordered by how many apps they touch.

| Package | Version |
| --- | --- |
| oidc | 6.0.0 |
| oidc_core | 5.0.0 |
| oidc_platform_interface | 1.1.0 |
| oidc_android | 4.0.0 |
| oidc_darwin | 2.0.0 |
| oidc_web_core | 2.0.0 |
| oidc_default_store | 3.0.0 |
| crypto_keys_plus | 2.0.0 |

## Before you start

```yaml
dependencies:
  oidc: ^6.0.0
  # only if your app depends on them directly:
  oidc_core: ^5.0.0
  oidc_default_store: ^3.0.0
  oidc_web_core: ^2.0.0
```

`oidc_core` now needs `package:http` 1.5.0 or newer. If you pin an older `http`, raise it.

## signInSilent() no longer opens a browser on native platforms

Only the web can send `prompt=none` without showing anything. Until now, on Android, iOS, macOS, Windows and Linux, `signInSilent()` with no refresh token opened a Custom Tab, an authentication sheet or a browser window. It now opens nothing and throws `OidcSilentSignInUnavailableException`. That exception extends `OidcInteractionRequiredException`, so an existing handler for that type keeps working.

Who is affected: apps that call `signInSilent()` on a native platform and rely on the visible `prompt=none` fallback, for example to pick up an existing browser session at launch. Apps whose provider issues refresh tokens never reach that fallback. The web is unchanged.

```dart
try {
  await manager.signInSilent();
} on OidcInteractionRequiredException {
  // Also catches OidcSilentSignInUnavailableException.
  await manager.loginAuthorizationCodeFlow();
}
```

To get the old visible probe back:

```dart
OidcUserManagerSettings(
  allowVisiblePromptNoneOnNative: true,
)
```

See [Silent re-authentication](../oidc-usage-accesstoken.md#silent-re-authentication).

## Several managers share the native browser in turns

On Android, iOS and macOS only one sign-in browser can be open. Before, a flow from a second manager cancelled the running one. Now the second flow waits until the first ends, then opens its own browser, so `Future.wait([a.logout(), b.logout()])` ends both provider sessions.

Who is affected: apps with more than one `OidcUserManager`. A manager that starts a new flow while its own earlier flow is open still replaces it, and the earlier call still returns `null`.

Two things to check:

- A call can now wait behind another manager's flow. Set `interactiveFlowMaxWait` to bound the wait, or call `cancelInteraction()` on the waiting manager.
- To keep the old "newest wins" behaviour, set `interactiveFlowMode: OidcInteractiveFlowMode.supersede`. The interrupted call then throws `OidcInteractionSupersededException`. With `OidcInteractiveFlowMode.reject`, a flow that finds the browser busy throws `OidcInteractionInProgressException` at once.

```dart
OidcUserManagerSettings(
  interactiveFlowMode: OidcInteractiveFlowMode.queue, // default
  interactiveFlowMaxWait: const Duration(seconds: 60),
)
```

`manager.cancelInteraction()` and `dispose()` now end the manager's open flow on every platform, including the web popup and the desktop loopback listener. The call that started the flow returns `null`. See [Multiple managers](../oidc-multiple-managers.md).

## A flow timeout throws instead of returning null

When `flowTimeoutSeconds` expires, Android, iOS and macOS used to return `null`, the same result as a user closing the browser. They now throw `OidcFlowTimeoutException`. The web popup, Windows, Linux and the CLI already threw an `OidcException` on timeout, and now throw this subclass of it.

Who is affected: apps that set `flowTimeoutSeconds` on Android, iOS or macOS and treat `null` as "give up quietly". Closing the browser still returns `null`.

```dart
try {
  final user = await manager.loginAuthorizationCodeFlow();
  if (user == null) {
    // The user closed the browser.
  }
} on OidcFlowTimeoutException {
  // No redirect arrived within flowTimeoutSeconds.
}
```

## manager.events() only carries your own manager's browser events

`OidcUserManager.events()` used to deliver the native browser events of every flow in the app. It now delivers only the events of flows this manager started. Events of other managers, and of flows started without a manager, are left out.

Who is affected: apps that read browser events from `manager.events()` while running several managers or calling `OidcFlutter` directly. `OidcFlutter.nativeBrowserEvents()` still carries all of them, and each `OidcNativeBrowserEvent` has an `ownerId`.

## A browser that can't be opened fails sign-in at once

On Windows, Linux and macOS in `loopbackSystemBrowser` mode, the app listens on a loopback port and opens the system browser. If the launcher (`launchUrl`, or `url_launcher` by default) returned `false`, the flow logged a warning and waited for a redirect that could not arrive, until `flowTimeoutSeconds` or for ever. It now frees the port and throws `OidcBrowserLaunchException` (code `browser_launch_failed`). If the launcher throws, that error is rethrown after the port is freed.

Who is affected: apps that caught `OidcFlowTimeoutException` to detect a missing browser. Catch the new exception too. If a custom `launchUrl` returns `false` even though the browser opened, make it return `true`.

```dart
try {
  await manager.loginAuthorizationCodeFlow();
} on OidcBrowserLaunchException {
  // Offer a link the user can open by hand.
} on OidcFlowTimeoutException {
  // The browser opened but no redirect arrived in time.
}
```

## JARM responses are verified on every sign-in

JARM (`response_mode` of `jwt`, `query.jwt`, `fragment.jwt` or `form_post.jwt`) used to fail on interactive sign-in, because the platform parsed the redirect without the provider's keys. The manager now receives the raw redirect, verifies the `response` JWT against the provider's keys, and exchanges the code inside it. This works on every platform, including the web.

Two behaviour changes come with it:

- A request that asked for a JARM mode accepts only a JARM response. A redirect with plain `code` and `state` parameters, or a plain error redirect, throws `OidcJarmResponseMissingException` (code `jarm_response_missing`).
- A failed JARM signature check is an `OidcException` instead of a raw `JoseException`.

On the web, a same-page JARM sign-in needs the current `redirect.html`. Copy it again if you vendored or customised it. Popup and new-tab flows work with any copy.

Apps that don't use JARM see one difference: on the web and in the CLI, a non-`OidcException` raised while parsing a malformed redirect is now wrapped in `OidcException('Failed to authorize user')`, as the Flutter facade already did.

### Subclasses that override getAuthorizationResponse

Who is affected: apps that subclass `OidcUserManager`, `CliUserManager`, `OidcUserManagerWeb` or a platform class (`OidcAndroid`, `OidcDarwin`, `OidcWeb`, `OidcLinux`, `OidcWindows`, or a class using the `OidcDesktop` mixin) and override `getAuthorizationResponse`. Sign-in no longer calls that method. Your code still compiles, and the override is silently skipped. Override `getAuthorizationRedirect` and return the raw redirect:

```dart
// Before
@override
Future<OidcAuthorizeResponse?> getAuthorizationResponse(
  OidcProviderMetadata metadata,
  OidcAuthorizeRequest request,
  OidcPlatformSpecificOptions options,
  Map<String, dynamic> preparationResult,
) async {
  final redirect = await myCustomBrowserFlow(request);
  return redirect == null
      ? null
      : OidcEndpoints.parseAuthorizeResponse(responseUri: redirect);
}

// After
@override
Future<OidcAuthorizeRedirect?> getAuthorizationRedirect(
  OidcProviderMetadata metadata,
  OidcAuthorizeRequest request,
  OidcPlatformSpecificOptions options,
  Map<String, dynamic> preparationResult,
) async {
  final redirect = await myCustomBrowserFlow(request);
  return redirect == null ? null : OidcAuthorizeRedirect.uri(redirect);
}
```

A direct subclass of `OidcUserManagerBase`, or a platform that extends `OidcPlatform` and implements only `getAuthorizationResponse`, keeps working, without JARM. See [Customising the sign-in browser step](../oidc-usage.md#customising-the-sign-in-browser-step).

## redirect.html returns only to addresses of the same site

Who is affected: web apps that use the `samePage` launch mode.

`redirect.html` sends the tab back to the `originalUri` of the sign-in or sign-out only if it is an `http` or `https` address on the page's own origin. For anything else it goes to the app's start page, taken to be the folder the page is in, and writes a console warning that names no address.

Copy `redirect.html` again from the example, or port its `sameSiteAddress` function into your customised copy. If you relied on returning to another site, navigate there from your app after the sign-in has completed.

## Removed deprecated members

| Package | Removed | Use instead |
| --- | --- | --- |
| oidc_core | `OidcUserManagerBase.reAuthorizeUser()` (protected) | `signInSilent()` |
| oidc_default_store | the `sharedPreferences` constructor parameter | omit it, or pass `sharedPreferencesAsync` |
| crypto_keys_plus | `algorithms.encrypting_aes_cbc` | `algorithms.encryption.aes.cbc` |

`reAuthorizeUser()` only matters to apps that subclass the manager and call it. `signInSilent()` tries the refresh token first and throws `OidcInteractionRequiredException` where `reAuthorizeUser()` returned `null`.

Removing `sharedPreferences` does not sign anyone out. On the first `init()`, the store copies its own prefixed keys from the legacy `SharedPreferences` into `SharedPreferencesAsync`, which is where the removed parameter wrote.

```dart
// Before
OidcDefaultStore(sharedPreferences: await SharedPreferences.getInstance());

// After
OidcDefaultStore();
```

## Stored sessions survive the upgrade

No storage key or format changed in a way that signs users out. Existing tokens, state and sessions are read as before.

## crypto_keys_plus 2.0 and WebAssembly

`crypto_keys_plus` now builds on `pointycastle_plus` and `pinenacl` instead of `pointycastle` and `ed25519_edwards`, so the oidc packages build and run under `dart2wasm`. This only matters if your app uses `crypto_keys_plus` directly. Its public `AlgorithmIdentifier` types now come from `pointycastle_plus`, so code that mixes them with `pointycastle` types no longer compiles. Import `package:pointycastle_plus/export.dart` instead. Ed25519 verification also rejects non-canonical public key encodings, as RFC 8032 requires.

`oidc_web_core` and `oidc_default_store` have a new major version because they depend on it. Their own APIs did not change in a breaking way.

## Other changes worth knowing

- `OidcUserManagerSettings.httpTimeout` bounds every request the manager sends. A request that runs longer throws `OidcHttpTimeoutException`. The default is no timeout.
- JWKS fetches for JARM and signed UserInfo now go through the manager's `httpClient`.
- Offline refresh retries no longer flood the token endpoint after a long outage, and an expired token refreshes within about 30 seconds once the server is back. See [Offline authentication](../oidc-offline-auth.md).
- On Android, closing a Custom Tab without a redirect now ends the sign-in with `null` on a plain `FlutterActivity`, where it used to hang. A Custom Tab that Chrome minimises into a floating window keeps the flow alive. If the Flutter engine detaches, the pending sign-in ends with `null`.
- On the web, each popup window and silent-renew iframe gets a unique name or id, so two managers no longer take over each other's popup.
- On desktop, the loopback relay no longer puts tokens in the browser's URL, and every listener response sends `Referrer-Policy: no-referrer` and `Cache-Control: no-store`. A custom `successfulPageResponse` should not loosen that policy.
- `OidcDefaultStore` keeps the web session key index in `sessionStorage`, next to the values it describes. Only apps that use the `session` namespace themselves are affected, and each tab rebuilds its list on first use.
- `OidcDefaultStore.secure()` and `OidcDefaultStore.insecure()` make the storage choice explicit. `.secure()` throws instead of falling back to plaintext and encrypts web tokens. See [oidc_default_store](../oidc_default_store.md).
- `OidcAuthorizeResponse.accessToken`, `idToken`, `tokenType`, `expiresIn` and `loginImplicitFlow` are no longer marked deprecated.
