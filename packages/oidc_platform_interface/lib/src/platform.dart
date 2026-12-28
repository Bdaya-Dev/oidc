import 'package:meta/meta.dart';
import 'package:oidc_core/oidc_core.dart';
import 'package:oidc_platform_interface/src/native_events.dart';
import 'package:plugin_platform_interface/plugin_platform_interface.dart';

/// The interface that implementations of oidc must implement.
///
/// Platform implementations should extend this class
/// rather than implement it as `Oidc`.
/// Extending this class (using `extends`) ensures that the subclass will get
/// the default implementation, while platform implementations that `implements`
///  this interface will be broken by newly added [OidcPlatform] methods.
abstract class OidcPlatform extends PlatformInterface {
  /// Constructs a OidcPlatform.
  OidcPlatform() : super(token: _token);

  static final Object _token = Object();

  static OidcPlatform _instance = NoOpOidcPlatform();

  /// The default instance of [OidcPlatform] to use.
  ///
  /// Defaults to [NoOpOidcPlatform] which throws an exception on each operation.
  static OidcPlatform get instance => _instance;

  /// Platform-specific plugins should set this with their own platform-specific
  /// class that extends [OidcPlatform] when they register themselves.
  static set instance(OidcPlatform instance) {
    PlatformInterface.verify(instance, _token);
    _instance = instance;
  }

  /// prepares the platform to handle a redirect flow
  ///
  /// Mainly used in web to launch the page before any other async code is executed
  ///
  /// see https://github.com/Bdaya-Dev/oidc/issues/31
  Map<String, dynamic> prepareForRedirectFlow(
    OidcPlatformSpecificOptions options,
  );

  /// Returns the authorization response.
  /// may throw an [OidcException].
  ///
  /// The user manager calls [getAuthorizationRedirect] instead. A response
  /// parsed here cannot be JARM-verified, since a platform has no key store;
  /// override [getAuthorizationRedirect] to support JARM.
  Future<OidcAuthorizeResponse?> getAuthorizationResponse(
    OidcProviderMetadata metadata,
    OidcAuthorizeRequest request,
    OidcPlatformSpecificOptions options,
    Map<String, dynamic> preparationResult,
  );

  /// Runs the interactive authorization request and returns what the browser
  /// came back with, or `null` when the user cancelled it.
  /// may throw an [OidcException].
  ///
  /// Implementations return [OidcAuthorizeRedirect.uri] with the raw redirect,
  /// leaving a JARM `response` JWT intact: the user manager parses it and
  /// verifies the JWT with the provider keys.
  ///
  /// The default implementation calls [getAuthorizationResponse] and wraps its
  /// result in [OidcAuthorizeRedirect.parsed], so a platform written before
  /// this method existed keeps working as it did (without JARM support).
  Future<OidcAuthorizeRedirect?> getAuthorizationRedirect(
    OidcProviderMetadata metadata,
    OidcAuthorizeRequest request,
    OidcPlatformSpecificOptions options,
    Map<String, dynamic> preparationResult,
  ) async {
    final response = await getAuthorizationResponse(
      metadata,
      request,
      options,
      preparationResult,
    );
    return response == null ? null : OidcAuthorizeRedirect.parsed(response);
  }

  /// Returns the end session response for an RP initiated logout request.
  /// may throw an [OidcException].
  Future<OidcEndSessionResponse?> getEndSessionResponse(
    OidcProviderMetadata metadata,
    OidcEndSessionRequest request,
    OidcPlatformSpecificOptions options,
    Map<String, dynamic> preparationResult,
  );

  /// Listens to incoming front channel logout requests.
  /// returns an empty stream on non-supported platforms.
  Stream<OidcFrontChannelLogoutIncomingRequest>
      listenToFrontChannelLogoutRequests(
    Uri listenOn,
    OidcFrontChannelRequestListeningOptions options,
  );

  /// starts monitoring the session status.
  Stream<OidcMonitorSessionResult> monitorSessionStatus({
    required Uri checkSessionIframe,
    required OidcMonitorSessionStatusRequest request,
  });

  /// A broadcast stream of native browser-layer events (Custom Tabs /
  /// `ASWebAuthenticationSession`) for observability — which browser/session
  /// was used, when the redirect arrived (redacted), and granular failures.
  ///
  /// Returns an empty stream on platforms without first-party native browser
  /// support (web/desktop). Correlate events to a specific call via
  /// [OidcNativeBrowserEvent.flowId].
  Stream<OidcNativeBrowserEvent> nativeBrowserEvents() => const Stream.empty();

  /// Cancels the running and queued interactive browser flows of [ownerId]
  /// (an `OidcUserManager.interactionOwnerId`). Their calls complete with
  /// `null`. Flows of other owners are not touched.
  ///
  /// A no-op on platforms without a native browser queue.
  Future<void> cancelInteraction(String ownerId) async {}

  /// Cancels every running and queued interactive browser flow, whoever
  /// started it, and asks the native layer to close its browser session.
  ///
  /// A no-op on platforms without a native browser queue.
  Future<void> cancelAllInteractions() async {}

  /// The redirects that came back from the browser when no flow was waiting for
  /// them, because the system had ended the app during the sign-in. Each is
  /// listed under the `state` of the [OidcAuthorizeRequest] that it answers,
  /// oldest first.
  ///
  /// Only the redirects of sign-ins that were still open belong here. When the
  /// app cancelled a sign-in, or it timed out, its browser tab can still send a
  /// redirect; the platform has to leave that one out, because the caller can't
  /// tell and would sign the user in.
  ///
  /// Their content is not verified. The platform keeps each of them until
  /// [forgetSignIns], or until it is too old to be of use.
  ///
  /// Empty on platforms where a sign-in can't outlive the app.
  Future<Map<String, Uri>> pendingRedirects() async => const {};

  /// Forgets the sign-ins with these [states]: none of them is in
  /// [pendingRedirects] any more, also when its redirect arrives later.
  ///
  /// Returns the ones whose redirect the platform still had. When several calls
  /// name the same sign-in, also from different Flutter engines, only one of
  /// them gets it in its answer. That caller may use the redirect, so an
  /// authorization code is used once. Throws when a redirect can't be deleted.
  ///
  /// A call that still waits for one of them gets its answer all the same.
  ///
  /// Returns nothing on platforms without pending redirects.
  Future<Set<String>> forgetSignIns(Set<String> states) async => const {};

  /// Fires when [pendingRedirects] got a new entry while the app is running.
  ///
  /// Never fires on platforms without pending redirects.
  Stream<void> pendingRedirectArrivals() => const Stream.empty();

  /// Runs [action] while no other running copy of the app runs one with the same
  /// [name], such as the app in another browser tab. If one copy keeps its turn
  /// for [takeOverAfter], another one takes over.
  ///
  /// `isExclusive` tells [action] whether it is really alone at that moment.
  ///
  /// The default implementation takes this copy for the only one and runs
  /// [action] at once.
  @experimental
  Future<T> runExclusively<T>(
    String name,
    Future<T> Function(bool Function() isExclusive) action, {
    required Duration takeOverAfter,
  }) =>
      action(() => true);
}

/// an implementation of [OidcPlatform] that throws [UnimplementedError].
class NoOpOidcPlatform extends OidcPlatform {
  @override
  Future<OidcAuthorizeResponse?> getAuthorizationResponse(
    OidcProviderMetadata metadata,
    OidcAuthorizeRequest request,
    OidcPlatformSpecificOptions options,
    Map<String, dynamic> preparationResult,
  ) {
    throw UnimplementedError();
  }

  @override
  Future<OidcEndSessionResponse?> getEndSessionResponse(
    OidcProviderMetadata metadata,
    OidcEndSessionRequest request,
    OidcPlatformSpecificOptions options,
    Map<String, dynamic> preparationResult,
  ) {
    throw UnimplementedError();
  }

  @override
  Stream<OidcFrontChannelLogoutIncomingRequest>
      listenToFrontChannelLogoutRequests(
    Uri listenOn,
    OidcFrontChannelRequestListeningOptions options,
  ) {
    throw UnimplementedError();
  }

  @override
  Stream<OidcMonitorSessionResult> monitorSessionStatus({
    required Uri checkSessionIframe,
    required OidcMonitorSessionStatusRequest request,
  }) {
    throw UnimplementedError();
  }

  @override
  Map<String, dynamic> prepareForRedirectFlow(
    OidcPlatformSpecificOptions options,
  ) {
    throw UnimplementedError();
  }
}
