import 'dart:async';

import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';
import 'package:oidc_core/oidc_core.dart';
import 'package:oidc_platform_interface/oidc_platform_interface.dart';

Stream<Map<Object?, Object?>>? _sharedNativeEvents;

/// The native event channel is process-wide and a Flutter [EventChannel] keeps
/// a single handler (the last listener wins, and any cancel tears it down for
/// everyone), so every manager shares one broadcast stream.
Stream<Map<Object?, Object?>> _nativeEvents() =>
    _sharedNativeEvents ??= streamNativeEvents();

/// The type of the native event that announces a new pending redirect. It is a
/// signal to this package, so [OidcNativeBrowserEvent.fromMap] does not know it
/// and apps never see it. `OidcPlugin.kt` has the same value.
@visibleForTesting
const pendingRedirectEventType = 'pendingRedirect';

/// The entry of a native call's options that holds the `state` of the request.
/// By it the native side tells the answer to the request from other links, also
/// after Android ended the app. `OidcPlugin.kt` has the same value.
@visibleForTesting
const stateOption = 'state';

/// One Custom Tab / Auth Tab at a time, process-wide: the native plugin has a
/// single pending flow, so every [OidcAndroid] shares one coordinator.
final OidcInteractiveFlowCoordinator _sharedCoordinator =
    OidcInteractiveFlowCoordinator(
      beforeQueuedStart: OidcAndroid.waitUntilResumed,
    );

/// The Android implementation of [OidcPlatform].
///
/// Performs the authorization / end-session browser flow using Android Chrome
/// Custom Tabs through the Pigeon-generated [OidcAndroidHostApi]. All OIDC logic
/// (URL building, PKCE, `state`, `nonce`, and response parsing) stays in
/// pure-Dart `oidc_core`; the native side only opens a URL and returns the
/// redirect URI.
///
/// Flows run one at a time through an [OidcInteractiveFlowCoordinator]: a
/// flow of another manager waits for the running one (or is rejected, or
/// pre-empts it, per [OidcUserManagerSettings.interactiveFlowMode]), a new
/// flow of the same manager replaces its previous one, and a `prompt=none`
/// flow fails with [OidcInteractionInProgressException] instead of waiting.
/// A flow that waited starts only once the app is back in the foreground.
class OidcAndroid extends OidcPlatform {
  /// Creates the Android platform implementation.
  ///
  /// [hostApi] and [coordinator] are injectable for testing; production uses
  /// the default Pigeon-generated host API bound to the standard binary
  /// messenger, and one coordinator shared by every instance.
  OidcAndroid({
    OidcAndroidHostApi? hostApi,
    OidcInteractiveFlowCoordinator? coordinator,
  }) : _hostApi = hostApi ?? OidcAndroidHostApi(),
       _coordinator = coordinator ?? _sharedCoordinator;

  /// Registers this class as the default instance of [OidcPlatform].
  static void registerWith() {
    OidcPlatform.instance = OidcAndroid();
  }

  /// The Pigeon host API that talks to the native Android plugin.
  final OidcAndroidHostApi _hostApi;

  final OidcInteractiveFlowCoordinator _coordinator;

  /// Completes once the app is in the [AppLifecycleState.resumed] state (at
  /// once when it already is, or when there is no lifecycle to observe).
  ///
  /// A queued flow waits for this before it opens its browser. When the
  /// previous flow's redirect arrives, the host activity is still being
  /// brought back to the front; its resume would otherwise land after the
  /// next flow started and could be taken for a closed browser.
  @visibleForTesting
  static Future<void> waitUntilResumed() async {
    final WidgetsBinding binding;
    try {
      binding = WidgetsBinding.instance;
    } on Object {
      return;
    }
    final state = binding.lifecycleState;
    if (state == null || state == AppLifecycleState.resumed) return;
    final resumed = Completer<void>();
    final listener = AppLifecycleListener(
      binding: binding,
      onResume: () {
        if (!resumed.isCompleted) resumed.complete();
      },
    );
    try {
      await resumed.future;
    } finally {
      listener.dispose();
    }
  }

  @override
  Stream<OidcNativeBrowserEvent> nativeBrowserEvents() => _nativeEvents()
      .map(OidcNativeBrowserEvent.fromMap)
      .where((e) => e != null)
      .cast<OidcNativeBrowserEvent>()
      .map((e) => e.withOwner(_coordinator.ownerOfNativeFlow(e.flowId)));

  @override
  Future<List<Uri>> pendingRedirects() async {
    final redirects = <Uri>[];
    for (final stored in await _hostApi.listPendingRedirects()) {
      final redirect = Uri.tryParse(stored);
      if (redirect == null) {
        // Nobody could ever acknowledge it.
        await _hostApi.ackPendingRedirect(stored);
      } else {
        redirects.add(redirect);
      }
    }
    return redirects;
  }

  @override
  Future<void> ackPendingRedirect(Uri redirect) async {
    // Parsing can change the text (case, escapes), and the native side only
    // knows the text it stored.
    for (final stored in await _hostApi.listPendingRedirects()) {
      if (Uri.tryParse(stored) == redirect) {
        await _hostApi.ackPendingRedirect(stored);
      }
    }
  }

  @override
  Stream<void> pendingRedirectArrivals() =>
      _nativeEvents().where((e) => e['type'] == pendingRedirectEventType);

  @override
  Future<void> cancelInteraction(String ownerId) =>
      _coordinator.cancelOwner(ownerId);

  @override
  Future<void> cancelAllInteractions() async {
    await _coordinator.cancelAll();
    // Also end a native flow this isolate does not know about.
    await _cancelNative();
  }

  /// The host `cancel()`, which ends the pending native flow as
  /// `USER_CANCELLED`. Failures are ignored: nothing is open, or no plugin.
  Future<void> _cancelNative() async {
    try {
      await _hostApi.cancel();
    } on Object {
      // Nothing to cancel.
    }
  }

  /// Runs [call] through the coordinator on behalf of the manager that sent
  /// [preparationResult].
  Future<String?> _coordinated(
    Map<String, dynamic> preparationResult,
    Future<String?> Function() call, {
    bool isSilent = false,
  }) {
    final context = OidcInteractiveFlowContext.of(preparationResult);
    return _coordinator.run<String>(
      ownerId: context?.ownerId,
      mode: context?.mode ?? OidcInteractiveFlowMode.queue,
      maxWait: context?.maxWait,
      isSilent: isSilent,
      start: call,
      cancelNative: _cancelNative,
    );
  }

  @override
  Map<String, dynamic> prepareForRedirectFlow(
    OidcPlatformSpecificOptions options,
  ) => const {};

  /// Runs [getAuthorizationRedirect] and parses the redirect without a key
  /// store, so a JARM response is refused here.
  ///
  /// `OidcUserManager` does not call this method: it calls
  /// [getAuthorizationRedirect] and verifies JARM itself. A subclass that
  /// overrides this method to customise sign-in must override
  /// [getAuthorizationRedirect] instead; an override of this method is no
  /// longer called during sign-in.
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
  Future<OidcAuthorizeRedirect?> getAuthorizationRedirect(
    OidcProviderMetadata metadata,
    OidcAuthorizeRequest request,
    OidcPlatformSpecificOptions options,
    Map<String, dynamic> preparationResult,
  ) async {
    final authorizationEndpoint = metadata.authorizationEndpoint;
    if (authorizationEndpoint == null) {
      throw const OidcException(
        "The OpenId Provider doesn't provide an `authorization_endpoint`.",
      );
    }
    final url = request.generateUri(authorizationEndpoint);
    final isSilent =
        request.prompt?.contains(OidcConstants_AuthorizeRequest_Prompt.none) ??
        false;
    final responseUrl = await _coordinated(
      preparationResult,
      isSilent: isSilent,
      () => _guard(
        OidcNativeMethods.authorize,
        () => _hostApi.authorize(
          url.toString(),
          request.redirectUri.toString(),
          request.redirectUri.scheme,
          // Serialized Custom Tabs options. PATH-DEPENDENT: the Custom Tabs path
          // applies all of them, but the Auth Tab path -- the DEFAULT on a
          // ComponentActivity host such as FlutterFragmentActivity -- supports
          // only ephemeralBrowsing and flowTimeoutSeconds. AuthTabIntent.Builder
          // has no equivalent for title visibility, URL-bar hiding, share state,
          // close-button position, colour schemes, partial heights or raw
          // extras; those are reported as `optionIgnoredOnAuthTab` events rather
          // than dropped in silence.
          //
          // `native_option_wiring_test.dart` checks only that an option is
          // REFERENCED in OidcPlugin.kt, not which launch path reaches it, so it
          // cannot catch this.
          {
            ...options.android.toJson(),
            // Sent apart, because the URL of a PAR or JAR request does not
            // show it.
            stateOption: ?request.state,
          },
        ),
      ),
    );
    if (responseUrl == null) {
      return null;
    }
    return OidcAuthorizeRedirect.uri(
      Uri.parse(responseUrl),
      overrides: {
        OidcConstants_AuthParameters.redirectUri: request.redirectUri
            .toString(),
      },
    );
  }

  @override
  Future<OidcEndSessionResponse?> getEndSessionResponse(
    OidcProviderMetadata metadata,
    OidcEndSessionRequest request,
    OidcPlatformSpecificOptions options,
    Map<String, dynamic> preparationResult,
  ) async {
    final endSessionEndpoint = metadata.endSessionEndpoint;
    if (endSessionEndpoint == null) {
      throw const OidcException(
        "The OpenId Provider doesn't provide an `end_session_endpoint`.",
      );
    }
    final url = request.generateUri(endSessionEndpoint);
    final postLogout = request.postLogoutRedirectUri;
    final responseUrl = await _coordinated(
      preparationResult,
      () => _guard(
        OidcNativeMethods.endSession,
        () => _hostApi.endSession(
          url.toString(),
          postLogout?.toString(),
          postLogout?.scheme,
          {...options.android.toJson(), stateOption: ?request.state},
        ),
      ),
    );
    if (responseUrl == null) {
      return null;
    }
    return OidcEndSessionResponse.fromJson(
      Uri.parse(responseUrl).queryParameters,
    );
  }

  // A native error message can quote the URL that could not be opened.
  static String? _redacted(String? text) => text == null
      ? null
      // ignore: invalid_use_of_internal_member
      : OidcInternalUtilities.redactUrlsInText(text);

  /// Invokes a native [OidcAndroidHostApi] call and normalizes its failure
  /// modes: a `USER_CANCELLED` error becomes `null` (the null-means-cancelled
  /// contract shared by all platforms), `TIMEOUT` becomes an
  /// [OidcFlowTimeoutException], `SUPERSEDED` an
  /// [OidcInteractionSupersededException], `START_FAILED` (no browser could be
  /// started) an [OidcBrowserLaunchException], a missing native plugin (Pigeon's
  /// `channel-error`, or a [MissingPluginException]) becomes a clear
  /// [OidcException], and any other [PlatformException] is rethrown wrapped.
  Future<String?> _guard(String method, Future<String?> Function() call) async {
    try {
      return await call();
    } on MissingPluginException catch (e, st) {
      throw OidcException(
        'The native oidc_android plugin is not available. Ensure the app '
        'runs on Android with the plugin registered.',
        internalException: e,
        internalStackTrace: st,
      );
    } on PlatformException catch (e, st) {
      // A cancelled flow is benign and maps to `null`.
      if (e.code == OidcNativeErrorCodes.userCancelled) {
        return null;
      }
      if (e.code == OidcNativeErrorCodes.timeout) {
        throw OidcFlowTimeoutException(
          message: 'Native $method timed out: ${_redacted(e.message)}',
          internalException: e,
          internalStackTrace: st,
        );
      }
      if (e.code == OidcNativeErrorCodes.superseded) {
        throw OidcInteractionSupersededException(
          message:
              'Native $method was replaced by another native call: '
              '${_redacted(e.message)}',
          internalException: e,
          internalStackTrace: st,
        );
      }
      // The same type as on desktop when no browser can be started.
      if (e.code == 'START_FAILED') {
        throw OidcBrowserLaunchException(
          message: 'Native $method failed (${e.code}): ${_redacted(e.message)}',
          internalException: e,
          internalStackTrace: st,
        );
      }
      // Pigeon surfaces an unregistered host API as a `channel-error`.
      if (e.code == 'channel-error') {
        throw OidcException(
          'The native oidc_android plugin is not available. Ensure the app '
          'runs on Android with the plugin registered.',
          internalException: e,
          internalStackTrace: st,
        );
      }
      throw OidcException(
        'Native $method failed (${e.code}): ${_redacted(e.message)}',
        internalException: e,
        internalStackTrace: st,
      );
    }
  }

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
