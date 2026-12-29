import 'dart:async';

import 'package:oidc/oidc.dart';

/// The real platform, except that a sign-in never hears back from it: the
/// redirect is kept as a pending one, the way the Android plugin keeps it when
/// the app was ended while the browser was open.
///
/// No test can end the process it runs in. This stands in for that part only.
/// The browser, the provider and the store are the real ones.
class InterruptedPlatform extends OidcPlatform {
  InterruptedPlatform(this._real);

  final OidcPlatform _real;
  final _arrivals = StreamController<void>.broadcast();
  final _captured = Completer<(String, Uri)>();
  final _pending = <String, Uri>{};

  /// Completes when the browser has returned a redirect.
  Future<void> get captured => _captured.future;

  /// How many redirects are still kept.
  int get kept => _pending.length;

  /// Hands the [captured] redirect over to the managers. If [cancelled], it
  /// says that the user cancelled: it has an error instead of the code.
  Future<void> release({bool cancelled = false}) async {
    final (state, redirect) = await _captured.future;
    _pending[state] = cancelled
        ? redirect.replace(
            queryParameters: {
              ...redirect.queryParameters,
              'error': 'access_denied',
            }..remove('code'),
          )
        : redirect;
    _arrivals.add(null);
  }

  Future<void> close() => _arrivals.close();

  @override
  Future<OidcAuthorizeRedirect?> getAuthorizationRedirect(
    OidcProviderMetadata metadata,
    OidcAuthorizeRequest request,
    OidcPlatformSpecificOptions options,
    Map<String, dynamic> preparationResult,
  ) async {
    try {
      final redirect = await _real.getAuthorizationRedirect(
        metadata,
        request,
        options,
        preparationResult,
      );
      if (redirect is! OidcAuthorizeRedirectUri) {
        throw StateError('expected a redirect, got $redirect');
      }
      _captured.complete((request.state!, redirect.responseUri));
    } on Object catch (e, st) {
      _captured.completeError(e, st);
    }
    return Completer<OidcAuthorizeRedirect?>().future;
  }

  @override
  Future<Map<String, Uri>> pendingRedirects() async => {..._pending};

  @override
  Future<Set<String>> forgetSignIns(Set<String> states) async => {
    for (final state in states)
      if (_pending.remove(state) != null) state,
  };

  @override
  Stream<void> pendingRedirectArrivals() => _arrivals.stream;

  @override
  Map<String, dynamic> prepareForRedirectFlow(
    OidcPlatformSpecificOptions options,
  ) => _real.prepareForRedirectFlow(options);

  @override
  Future<OidcAuthorizeResponse?> getAuthorizationResponse(
    OidcProviderMetadata metadata,
    OidcAuthorizeRequest request,
    OidcPlatformSpecificOptions options,
    Map<String, dynamic> preparationResult,
  ) => _real.getAuthorizationResponse(
    metadata,
    request,
    options,
    preparationResult,
  );

  @override
  Future<OidcEndSessionResponse?> getEndSessionResponse(
    OidcProviderMetadata metadata,
    OidcEndSessionRequest request,
    OidcPlatformSpecificOptions options,
    Map<String, dynamic> preparationResult,
  ) => _real.getEndSessionResponse(
    metadata,
    request,
    options,
    preparationResult,
  );

  @override
  Stream<OidcFrontChannelLogoutIncomingRequest>
  listenToFrontChannelLogoutRequests(
    Uri listenOn,
    OidcFrontChannelRequestListeningOptions options,
  ) => _real.listenToFrontChannelLogoutRequests(listenOn, options);

  @override
  Stream<OidcMonitorSessionResult> monitorSessionStatus({
    required Uri checkSessionIframe,
    required OidcMonitorSessionStatusRequest request,
  }) => _real.monitorSessionStatus(
    checkSessionIframe: checkSessionIframe,
    request: request,
  );

  @override
  Stream<OidcNativeBrowserEvent> nativeBrowserEvents() =>
      _real.nativeBrowserEvents();

  @override
  Future<void> cancelInteraction(String ownerId) =>
      _real.cancelInteraction(ownerId);

  @override
  Future<void> cancelAllInteractions() => _real.cancelAllInteractions();
}
