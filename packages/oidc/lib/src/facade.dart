import 'package:oidc_core/oidc_core.dart';
import 'package:oidc_platform_interface/oidc_platform_interface.dart';

/// Helper class for flutter-based openid connect clients.
class OidcFlutter {
  static OidcPlatform get _platform => OidcPlatform.instance;

  /// A stream of native browser-layer observability events
  /// (`OidcNativeBrowserEvent` subtypes). Surfaced through
  /// `OidcUserManager.events()`; empty on web/desktop.
  static Stream<OidcNativeBrowserEvent> nativeBrowserEvents() =>
      _platform.nativeBrowserEvents();

  /// Cancels the running and queued interactive browser flows of [ownerId]
  /// (an [OidcUserManagerBase.interactionOwnerId]); their calls return `null`.
  /// Prefer [OidcUserManagerBase.cancelInteraction] on the manager itself.
  static Future<void> cancelInteraction(String ownerId) =>
      _platform.cancelInteraction(ownerId);

  /// Cancels every running and queued interactive browser flow, whichever
  /// manager started it, and closes the native browser session. Their calls
  /// return `null`.
  static Future<void> cancelAllInteractions() =>
      _platform.cancelAllInteractions();

  /// Returns a stream that creates a hidden iframe every time you listen to it.
  ///
  /// The hidden iframe starts listening to session status if it's supported.
  static Stream<OidcMonitorSessionResult> monitorSessionStatus({
    required Uri checkSessionIframe,
    required OidcMonitorSessionStatusRequest request,
  }) => _platform.monitorSessionStatus(
    checkSessionIframe: checkSessionIframe,
    request: request,
  );

  /// Prepares the platform to handle a redirect flow.
  static Map<String, dynamic> prepareForRedirectFlow(
    OidcPlatformSpecificOptions options,
  ) {
    return _platform.prepareForRedirectFlow(options);
  }

  /// starts the authorization flow, and returns the response.
  ///
  /// on android/ios/macos, if the `request.responseType` is set to anything other than `code`, it returns null.
  ///
  /// NOTE: this DOES NOT do token exchange.
  ///
  /// consider using [OidcEndpoints.getProviderMetadata] to get the [metadata] parameter if you don't have it.
  static Future<OidcAuthorizeResponse?> getPlatformAuthorizationResponse({
    required OidcProviderMetadata metadata,
    required OidcAuthorizeRequest request,
    OidcPlatformSpecificOptions options = const OidcPlatformSpecificOptions(),
    Map<String, dynamic> preparationResult = const {},
  }) async {
    try {
      return await _platform.getAuthorizationResponse(
        metadata,
        request,
        options,
        preparationResult,
      );
    } on OidcException {
      rethrow;
    } catch (e, st) {
      throw OidcException(
        'Failed to authorize user',
        internalException: e,
        internalStackTrace: st,
      );
    }
  }

  /// starts the authorization flow, and returns the raw redirect the browser
  /// came back with (see [OidcAuthorizeRedirect]), or `null` if it was
  /// cancelled.
  ///
  /// Unlike [getPlatformAuthorizationResponse] this does not parse the
  /// response, so a JARM `response` JWT stays intact for the caller to verify
  /// (`OidcUserManager` does, with the provider keys).
  ///
  /// NOTE: this DOES NOT do token exchange.
  static Future<OidcAuthorizeRedirect?> getPlatformAuthorizationRedirect({
    required OidcProviderMetadata metadata,
    required OidcAuthorizeRequest request,
    OidcPlatformSpecificOptions options = const OidcPlatformSpecificOptions(),
    Map<String, dynamic> preparationResult = const {},
  }) async {
    try {
      return await _platform.getAuthorizationRedirect(
        metadata,
        request,
        options,
        preparationResult,
      );
    } on OidcException {
      rethrow;
    } catch (e, st) {
      throw OidcException(
        'Failed to authorize user',
        internalException: e,
        internalStackTrace: st,
      );
    }
  }

  /// starts the end session flow, and returns the response.
  ///
  /// consider using [OidcEndpoints.getProviderMetadata] to get the [metadata] parameter if you don't have it.
  static Future<OidcEndSessionResponse?> getPlatformEndSessionResponse({
    required OidcProviderMetadata metadata,
    required OidcEndSessionRequest request,
    required Map<String, dynamic> preparationResult,
    OidcPlatformSpecificOptions options = const OidcPlatformSpecificOptions(),
  }) async {
    try {
      return await _platform.getEndSessionResponse(
        metadata,
        request,
        options,
        preparationResult,
      );
    } on OidcException {
      rethrow;
    } catch (e, st) {
      throw OidcException(
        'Failed to end user session',
        internalException: e,
        internalStackTrace: st,
      );
    }
  }

  /// Listens to incoming front channel logout requests.
  ///
  /// [listenTo] parameter determines which path should be listened for to receive
  /// the request.
  ///
  /// on windows/linux/macosx this starts a server on the same prt
  static Stream<OidcFrontChannelLogoutIncomingRequest>
  listenToFrontChannelLogoutRequests({
    required Uri listenTo,
    OidcFrontChannelRequestListeningOptions options =
        const OidcFrontChannelRequestListeningOptions(),
  }) {
    return _platform.listenToFrontChannelLogoutRequests(listenTo, options);
  }
}
