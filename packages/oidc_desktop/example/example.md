# oidc_desktop example

`oidc_desktop` is the shared loopback implementation behind [`oidc_windows`](https://pub.dev/packages/oidc_windows) and [`oidc_linux`](https://pub.dev/packages/oidc_linux). Apps don't depend on it. Add [`oidc`](https://pub.dev/packages/oidc), and Flutter brings in the Windows and Linux packages, which bring in this one:

```sh
flutter pub add oidc oidc_default_store
```

On both desktops it opens the sign-in in the user's default browser and catches the redirect on a listener bound to the loopback interface ([RFC 8252 section 7.3](https://datatracker.ietf.org/doc/html/rfc8252#section-7.3)). The settings it reads are the `redirectUri` and the `windows` and `linux` options. This example signs in against the public [Duende demo provider](https://demo.duendesoftware.com) (log in as `bob` / `bob`):

```dart
import 'package:oidc/oidc.dart';
import 'package:oidc_default_store/oidc_default_store.dart';

const desktopOptions = OidcPlatformSpecificOptions_Native(
  // Stop listening if the user abandons the browser tab.
  flowTimeoutSeconds: 300,
  // Shown in the browser tab once the redirect arrives.
  successfulPageResponse:
      '<html><body>Signed in. You can close this tab.</body></html>',
);

final manager = OidcUserManager.lazy(
  discoveryDocumentUri: OidcUtils.getOpenIdConfigWellKnownUri(
    Uri.parse('https://demo.duendesoftware.com'),
  ),
  clientCredentials: const OidcClientAuthentication.none(
    clientId: 'interactive.public',
  ),
  store: OidcDefaultStore(),
  settings: OidcUserManagerSettings(
    // Port 0 binds a free port and writes it into the request.
    redirectUri: Uri.parse('http://127.0.0.1:0/callback'),
    scope: const ['openid', 'profile', 'email', 'offline_access'],
    options: const OidcPlatformSpecificOptions(
      windows: desktopOptions,
      linux: desktopOptions,
    ),
  ),
);

Future<void> signIn() async {
  await manager.init();
  final user = await manager.loginAuthorizationCodeFlow();
  print('signed in as ${user?.uid}');
}
```

Writing your own desktop implementation of `OidcPlatform`? Mix in `OidcDesktop` and say which options it reads. Override `bringAppToFront` too, or the app stays behind the browser after a sign-in. This is `oidc_windows`, without its `registerWith`:

```dart
import 'package:flutter/services.dart';
import 'package:logging/logging.dart';
import 'package:oidc_core/oidc_core.dart';
import 'package:oidc_desktop/oidc_desktop.dart';
import 'package:oidc_platform_interface/oidc_platform_interface.dart';

class OidcWindows extends OidcPlatform with OidcDesktop {
  @override
  OidcPlatformSpecificOptions_Native getNativeOptions(
    OidcPlatformSpecificOptions options,
  ) => options.windows;

  @override
  Logger get logger => Logger('Oidc.Windows');

  // Answered by the plugin's native code.
  @override
  Future<void> bringAppToFront() => const MethodChannel(
    'com.bdayadev.oidc/windows',
  ).invokeMethod<bool>('bringAppToFront');

  // No check_session_iframe outside a browser.
  @override
  Stream<OidcMonitorSessionResult> monitorSessionStatus({
    required Uri checkSessionIframe,
    required OidcMonitorSessionStatusRequest request,
  }) => const Stream.empty();
}
```

The full demo app is [packages/oidc/example](https://github.com/Bdaya-Dev/oidc/tree/main/packages/oidc/example) in the repository.
