# oidc_platform_interface

[![Test and Code Coverage](https://github.com/Bdaya-Dev/oidc/actions/workflows/tests.yaml/badge.svg?branch=main)](https://github.com/Bdaya-Dev/oidc/actions/workflows/tests.yaml?query=branch%3Amain)

The common platform interface for [`oidc`](https://pub.dev/packages/oidc). App developers don't use this package. It matters if you write or maintain a platform implementation of `oidc`.

It contains:

- `OidcPlatform`, the abstract class every implementation extends.
- `NoOpOidcPlatform`, the default instance, which throws `UnimplementedError`.
- The Pigeon-generated native transport (`OidcAndroidHostApi`, `OidcAppleHostApi`) and the native browser events that `oidc_android` and `oidc_darwin` use.

## Writing an implementation

Extend `OidcPlatform` (don't `implement` it, so new methods don't break you) and register your class in `registerWith`:

```dart
import 'package:oidc_core/oidc_core.dart';
import 'package:oidc_platform_interface/oidc_platform_interface.dart';

class MyOidcPlatform extends OidcPlatform {
  static void registerWith() {
    OidcPlatform.instance = MyOidcPlatform();
  }

  @override
  Map<String, dynamic> prepareForRedirectFlow(
    OidcPlatformSpecificOptions options,
  ) => {};

  @override
  Future<OidcAuthorizeResponse?> getAuthorizationResponse(
    OidcProviderMetadata metadata,
    OidcAuthorizeRequest request,
    OidcPlatformSpecificOptions options,
    Map<String, dynamic> preparationResult,
  ) async {
    // Send the user to metadata.authorizationEndpoint, capture the redirect,
    // then parse it with OidcEndpoints.parseAuthorizeResponse.
    throw UnimplementedError();
  }

  @override
  Future<OidcEndSessionResponse?> getEndSessionResponse(
    OidcProviderMetadata metadata,
    OidcEndSessionRequest request,
    OidcPlatformSpecificOptions options,
    Map<String, dynamic> preparationResult,
  ) async => null;

  @override
  Stream<OidcFrontChannelLogoutIncomingRequest>
      listenToFrontChannelLogoutRequests(
    Uri listenOn,
    OidcFrontChannelRequestListeningOptions options,
  ) => const Stream.empty();

  @override
  Stream<OidcMonitorSessionResult> monitorSessionStatus({
    required Uri checkSessionIframe,
    required OidcMonitorSessionStatusRequest request,
  }) => const Stream.empty();
}
```

Declare the class in your `pubspec.yaml` under `flutter: plugin: implements: oidc`, with `dartPluginClass` for your platform. `nativeBrowserEvents()` is optional and defaults to an empty stream.

The existing implementations are good references: [`oidc_desktop`](https://github.com/Bdaya-Dev/oidc/tree/main/packages/oidc_desktop) for a Dart-only one, [`oidc_web`](https://github.com/Bdaya-Dev/oidc/tree/main/packages/oidc_web) for a thin wrapper.
