# oidc quick start

A complete Flutter app that signs in with OpenID Connect, shows who is signed in, and signs out. It runs against the public [Duende demo provider](https://demo.duendesoftware.com), so you need no account and no provider setup. Log in as `bob` / `bob` or `alice` / `alice`.

## 1. Create the app

```sh
flutter create oidc_demo
cd oidc_demo
flutter pub add oidc oidc_default_store
```

## 2. Replace `lib/main.dart`

Also delete `test/widget_test.dart`, which tests the counter app this replaces. On Flutter before 3.47, import `package:flutter/material.dart` instead of `package:material_ui/material_ui.dart`, as your `flutter create` template does.

```dart
import 'dart:io' show Platform;

import 'package:flutter/foundation.dart' show kIsWeb;
import 'package:material_ui/material_ui.dart';
import 'package:oidc/oidc.dart';
import 'package:oidc_default_store/oidc_default_store.dart';

/// Where the provider sends the browser back to. The demo provider accepts
/// any redirect URI. A real provider only accepts the ones you register.
Uri get redirectUri {
  if (kIsWeb) {
    // A page you serve, see step 3.
    return Uri.parse('http://localhost:22433/redirect.html');
  }
  if (Platform.isWindows || Platform.isLinux) {
    // A loopback listener on a free port (RFC 8252 section 7.3).
    return Uri.parse('http://127.0.0.1:0/callback');
  }
  // Android, iOS and macOS: a custom scheme you own.
  return Uri.parse('com.example.oidcdemo:/oauth2redirect');
}

final manager = OidcUserManager.lazy(
  discoveryDocumentUri: OidcUtils.getOpenIdConfigWellKnownUri(
    Uri.parse('https://demo.duendesoftware.com'),
  ),
  // A public client: no secret, PKCE only.
  clientCredentials: const OidcClientAuthentication.none(
    clientId: 'interactive.public',
  ),
  store: OidcDefaultStore(
    secureStorageInstance: OidcDefaultStore.createHardenedSecureStorage(),
  ),
  settings: OidcUserManagerSettings(
    redirectUri: redirectUri,
    // Setting this makes logout() end the session at the provider too.
    postLogoutRedirectUri: redirectUri,
    scope: const ['openid', 'profile', 'email', 'offline_access'],
  ),
);

Future<void> signIn(BuildContext context) async {
  try {
    // Opens the system browser. Completes with null if the user closes it.
    await manager.loginAuthorizationCodeFlow();
  } on OidcException catch (e) {
    if (context.mounted) {
      ScaffoldMessenger.of(
        context,
      ).showSnackBar(SnackBar(content: Text('Sign-in failed: ${e.message}')));
    }
  }
}

Future<void> main() async {
  WidgetsFlutterBinding.ensureInitialized();
  // Once, before anything else. It restores a saved session if there is one.
  await manager.init();
  runApp(const DemoApp());
}

class DemoApp extends StatelessWidget {
  const DemoApp({super.key});

  @override
  Widget build(BuildContext context) {
    return MaterialApp(
      home: Scaffold(
        appBar: AppBar(title: const Text('oidc demo')),
        body: Center(
          // userChanges() fires on sign-in, sign-out and every token refresh.
          child: StreamBuilder<OidcUser?>(
            stream: manager.userChanges(),
            initialData: manager.currentUser,
            builder: (context, snapshot) {
              final user = snapshot.data;
              if (user == null) {
                return FilledButton(
                  onPressed: () => signIn(context),
                  child: const Text('Sign in'),
                );
              }
              return Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Text('Signed in as ${user.aggregatedClaims['name'] ?? user.uid}'),
                  const SizedBox(height: 16),
                  FilledButton(
                    onPressed: manager.logout,
                    child: const Text('Sign out'),
                  ),
                ],
              );
            },
          ),
        ),
      ),
    );
  }
}
```

## 3. Set up the platforms you run on

- **Android**: in `android/app/build.gradle.kts`, add the redirect scheme under `defaultConfig`:

  ```kotlin
  manifestPlaceholders["oidcRedirectScheme"] = "com.example.oidcdemo"
  ```

  (In a Groovy `build.gradle`: `manifestPlaceholders += ['oidcRedirectScheme': 'com.example.oidcdemo']`.)
- **iOS**: nothing to add. `ASWebAuthenticationSession` registers the scheme at runtime. The minimum is iOS 13, and `flutter create` already targets a newer version.
- **macOS**: add `com.apple.security.network.client` to both `macos/Runner/*.entitlements` files, and the Keychain Sharing capability for the secure store.
- **Web**: copy [redirect.html](https://github.com/Bdaya-Dev/oidc/blob/main/packages/oidc/example/web/redirect.html) into `web/`, then run on the port the redirect URI uses: `flutter run -d chrome --web-port 22433`.
- **Windows and Linux**: nothing to add for sign-in. On Linux the secure store needs `libsecret-1-dev` and `libjsoncpp-dev` to build, and a running keyring.

The [getting started guide](https://bdaya-dev.github.io/oidc/oidc-getting-started/) explains each step, and how to point the app at your own provider.

## 4. Run it

```sh
flutter run
```

## The full demo app

[packages/oidc/example](https://github.com/Bdaya-Dev/oidc/tree/main/packages/oidc/example) in the repository is a larger app built on the same API: several managers, offline auth, hooks, token details and every flow. It doubles as the conformance and end-to-end test harness, so it also contains CI-only switches you don't need in your own app.
