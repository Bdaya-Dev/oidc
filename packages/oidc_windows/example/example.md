# oidc_windows example

Apps don't depend on `oidc_windows` directly. Add [`oidc`](https://pub.dev/packages/oidc) to your app, and Flutter includes `oidc_windows` in your Windows build, because `oidc` endorses it:

```sh
flutter pub add oidc oidc_default_store
```

On Windows the sign-in opens in the user's default browser, and the redirect comes back to a listener on the loopback interface. So the `redirectUri` is a loopback URL, and the options for this package go under `windows`. This example signs in against the public [Duende demo provider](https://demo.duendesoftware.com) (log in as `bob` / `bob`):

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
    // Port 0 binds a free port and writes it into the request
    // (RFC 8252 section 7.3). Use a fixed port if your provider needs the
    // exact URI registered.
    redirectUri: Uri.parse('http://127.0.0.1:0/callback'),
    scope: const ['openid', 'profile', 'email', 'offline_access'],
    options: const OidcPlatformSpecificOptions(
      windows: OidcPlatformSpecificOptions_Native(
        // Stop listening if the user abandons the browser tab.
        flowTimeoutSeconds: 300,
        // Shown in the browser tab once the redirect arrives.
        successfulPageResponse:
            '<html><body>Signed in. You can close this tab.</body></html>',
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

The full demo app is [packages/oidc/example](https://github.com/Bdaya-Dev/oidc/tree/main/packages/oidc/example) in the repository. It runs on Windows as well as the other platforms.
