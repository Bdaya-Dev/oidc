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
  Future<OidcAuthorizeRedirect?> getAuthorizationRedirect(
    OidcProviderMetadata metadata,
    OidcAuthorizeRequest request,
    OidcPlatformSpecificOptions options,
    Map<String, dynamic> preparationResult,
  ) async {
    // Send the user to metadata.authorizationEndpoint and capture the
    // redirect. Return it raw (null if the user cancelled); the user manager
    // parses it.
    throw UnimplementedError();
  }

  @override
  Future<OidcAuthorizeResponse?> getAuthorizationResponse(
    OidcProviderMetadata metadata,
    OidcAuthorizeRequest request,
    OidcPlatformSpecificOptions options,
    Map<String, dynamic> preparationResult,
  ) async {
    final redirect = await getAuthorizationRedirect(
      metadata,
      request,
      options,
      preparationResult,
    );
    return redirect?.resolve();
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

If the system can end the app while the browser is open, also override `pendingRedirects()`, `forgetSignIns()` and `pendingRedirectArrivals()`. They hand over the redirects that came back while no call was waiting, by the `state` of the sign-in each one answers, so `OidcUserManager` can finish those sign-ins. Leave out the redirect of a sign-in that the app cancelled or that timed out: the manager can't tell those apart and would sign the user in. Keep each redirect until `forgetSignIns()` names its `state`, and don't log it: it can carry an authorization code. That call can also name a sign-in whose redirect hasn't come yet. Don't keep that one when it comes. Return the states whose redirect you still had, and each of them to one caller only: the manager uses a redirect only when it gets its `state` back. By default there are no such redirects.

`getAuthorizationRedirect` returns the redirect as the browser delivered it, wrapped in `OidcAuthorizeRedirect.uri`. Put anything only your platform knows in `overrides`, such as the `redirect_uri` a loopback listener actually bound. `OidcUserManager` parses the redirect itself, so it can verify a JARM (`response_mode=jwt`) `response` JWT with the provider's keys; a platform has no key store to do that with. `getAuthorizationResponse` is the older entry point. An implementation that only overrides `getAuthorizationResponse` still works, because the default `getAuthorizationRedirect` calls it, but it can't support JARM.

The existing implementations are good references: [`oidc_desktop`](https://github.com/Bdaya-Dev/oidc/tree/main/packages/oidc_desktop) for a Dart-only one, [`oidc_web`](https://github.com/Bdaya-Dev/oidc/tree/main/packages/oidc_web) for a thin wrapper.
