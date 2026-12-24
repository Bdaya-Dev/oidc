# oidc_darwin example

Apps don't depend on `oidc_darwin` directly. Add [`oidc`](https://pub.dev/packages/oidc) to your app, and Flutter includes `oidc_darwin` in your iOS and macOS builds, because `oidc` endorses it:

```sh
flutter pub add oidc oidc_default_store
```

The part of the `oidc` API that this package reads is `OidcNativeOptionsApple`, under `ios` and `macos`. This example signs in against the public [Duende demo provider](https://demo.duendesoftware.com) (log in as `bob` / `bob`):

```dart
import 'package:oidc/oidc.dart';
import 'package:oidc_default_store/oidc_default_store.dart';

final manager = OidcUserManager.lazy(
  discoveryDocumentUri: OidcUtils.getOpenIdConfigWellKnownUri(
    Uri.parse('https://demo.duendesoftware.com'),
  ),
  clientCredentials: const OidcClientAuthentication.none(
    clientId: 'interactive.public',
  ),
  store: OidcDefaultStore(
    secureStorageInstance: OidcDefaultStore.createHardenedSecureStorage(),
  ),
  settings: OidcUserManagerSettings(
    // Any custom scheme you own. ASWebAuthenticationSession registers it at
    // runtime, so Info.plist needs no CFBundleURLTypes entry.
    redirectUri: Uri.parse('com.example.app:/oauth2redirect'),
    scope: const ['openid', 'profile', 'email', 'offline_access'],
    options: const OidcPlatformSpecificOptions(
      ios: OidcNativeOptionsApple(
        // Don't share cookies with Safari, so every sign-in starts fresh.
        prefersEphemeralWebBrowserSession: true,
      ),
      macos: OidcNativeOptionsApple(
        // Give up on a sign-in sheet the user abandons after five minutes.
        flowTimeoutSeconds: 300,
      ),
    ),
  ),
);

Future<void> signIn() async {
  await manager.init();
  final user = await manager.loginAuthorizationCodeFlow();
  print('signed in as ${user?.uid}');
}
```

On macOS, also add the `com.apple.security.network.client` entitlement (and Keychain Sharing, for the secure store) to both `.entitlements` files in `macos/Runner`. To sign in through the user's default browser instead of the in-app sheet, see "macOS: use the default browser instead" in the [README](https://pub.dev/packages/oidc_darwin).

The full demo app is [packages/oidc/example](https://github.com/Bdaya-Dev/oidc/tree/main/packages/oidc/example) in the repository. It runs on iOS and macOS as well as the other platforms.
