import 'dart:async';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:oidc_core/oidc_core.dart';
import 'package:oidc_loopback_listener/oidc_loopback_listener.dart';
import 'package:oidc_platform_interface/oidc_platform_interface.dart';
import 'package:url_launcher/url_launcher.dart';

Stream<OidcNativeBrowserEvent>? _sharedNativeEvents;

/// The native event channel is process-wide and a Flutter [EventChannel] keeps
/// a single handler (the last listener wins, and any cancel tears it down for
/// everyone), so every manager shares one broadcast stream.
Stream<OidcNativeBrowserEvent> _nativeEvents() =>
    _sharedNativeEvents ??= streamNativeEvents()
        .map(OidcNativeBrowserEvent.fromMap)
        .where((e) => e != null)
        .cast<OidcNativeBrowserEvent>();

/// One `ASWebAuthenticationSession` at a time, process-wide: every
/// [OidcDarwin] shares one coordinator.
final OidcInteractiveFlowCoordinator _sharedCoordinator =
    OidcInteractiveFlowCoordinator();

/// The iOS + macOS ("darwin") implementation of [OidcPlatform].
///
/// Performs the authorization / end-session browser flow using the system
/// `ASWebAuthenticationSession` through the Pigeon-generated
/// [OidcAppleHostApi]. All OIDC logic (URL building, PKCE, `state`, `nonce`,
/// and response parsing) stays in pure-Dart `oidc_core`; the native side only
/// opens a URL and returns the redirect URI. This replaces the previous
/// `flutter_appauth`-based path and merges the former `oidc_ios` + `oidc_macos`
/// packages.
///
/// On **macOS**, when
/// [OidcNativeOptionsApple.navigationMode] is
/// [OidcAppleNavigationMode.loopbackSystemBrowser], the flow instead skips
/// `ASWebAuthenticationSession` entirely: it opens the authorization URL in the
/// user's default system browser (`url_launcher`) and captures the redirect on
/// an [RFC 8252 §7.3](https://datatracker.ietf.org/doc/html/rfc8252#section-7.3)
/// loopback listener (`http://127.0.0.1:{port}`), reusing the same
/// `oidc_loopback_listener` transport as `oidc_desktop`. iOS ignores the mode.
///
/// `ASWebAuthenticationSession` flows run one at a time through an
/// [OidcInteractiveFlowCoordinator]: a flow of another manager waits for the
/// running one (or is rejected, or pre-empts it, per
/// [OidcUserManagerSettings.interactiveFlowMode]), a new flow of the same
/// manager replaces its previous one, and a `prompt=none` flow fails with
/// [OidcInteractionInProgressException] instead of waiting. The macOS
/// loopback flow is not coordinated here.
class OidcDarwin extends OidcPlatform {
  /// Creates the darwin platform implementation.
  ///
  /// [hostApi] and [coordinator] are injectable for testing; production uses
  /// the default Pigeon-generated host API bound to the standard binary
  /// messenger, and one coordinator shared by every instance.
  OidcDarwin({
    OidcAppleHostApi? hostApi,
    OidcInteractiveFlowCoordinator? coordinator,
  }) : _hostApi = hostApi ?? OidcAppleHostApi(),
       _coordinator = coordinator ?? _sharedCoordinator;

  /// Registers this class as the default instance of [OidcPlatform] on both
  /// iOS and macOS.
  static void registerWith() {
    OidcPlatform.instance = OidcDarwin();
  }

  /// The Pigeon host API that talks to the native iOS/macOS plugin.
  final OidcAppleHostApi _hostApi;

  final OidcInteractiveFlowCoordinator _coordinator;

  @override
  Future<void> cancelInteraction(String ownerId) async {
    OidcLoopbackListener.cancelOwner(ownerId);
    await _coordinator.cancelOwner(ownerId);
  }

  @override
  Future<void> cancelAllInteractions() async {
    OidcLoopbackListener.cancelAll();
    await _coordinator.cancelAll();
    // Also end a native flow this isolate does not know about.
    await _cancelNative();
  }

  /// The host `cancelApple()`, which ends the active or queued native flow as
  /// `USER_CANCELLED`. Failures are ignored: nothing is open, or no plugin.
  Future<void> _cancelNative() async {
    try {
      await _hostApi.cancelApple();
    } on Object {
      // Nothing to cancel.
    }
  }

  /// Runs the native [call] through the coordinator on behalf of the manager
  /// that sent [preparationResult].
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

  /// Selects the Apple options for the platform the app is currently running
  /// on. The cross-platform options surface keeps `.ios` and `.macos` separate
  /// (they can differ legitimately), so each platform reads its own field.
  OidcNativeOptionsApple _appleOptions(OidcPlatformSpecificOptions options) =>
      defaultTargetPlatform == TargetPlatform.macOS
      ? options.macos
      : options.ios;

  @override
  Stream<OidcNativeBrowserEvent> nativeBrowserEvents() => _nativeEvents().map(
    (e) => e.withOwner(_coordinator.ownerOfNativeFlow(e.flowId)),
  );

  /// Whether to use an ephemeral `ASWebAuthenticationSession` (no shared
  /// cookies/cache), derived from the active platform's external-user-agent
  /// option.
  @visibleForTesting
  bool preferEphemeral(OidcPlatformSpecificOptions options) =>
      _appleOptions(options).prefersEphemeralWebBrowserSession;

  /// Whether the current flow should run through the default system browser +
  /// loopback listener instead of `ASWebAuthenticationSession`.
  ///
  /// Only honored on macOS; iOS always uses `ASWebAuthenticationSession`
  /// (there is no iOS equivalent of opening the default system browser and
  /// binding a loopback interface).
  @visibleForTesting
  bool useLoopbackSystemBrowser(OidcPlatformSpecificOptions options) =>
      defaultTargetPlatform == TargetPlatform.macOS &&
      _appleOptions(options).navigationMode ==
          OidcAppleNavigationMode.loopbackSystemBrowser;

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
    if (useLoopbackSystemBrowser(options)) {
      final redirectUriCompleter = Completer<Uri>();
      final responseUri = await _startLoopbackListenerAndGetUri(
        originalRedirectUri: request.redirectUri,
        redirectUriKey: OidcConstants_AuthParameters.redirectUri,
        appleOptions: _appleOptions(options),
        endpoint: authorizationEndpoint,
        requestParameters: request.toMap(),
        logRequestDesc: 'authorization',
        actualRedirectUriCompleter: redirectUriCompleter,
        ownerId: OidcInteractiveFlowContext.of(preparationResult)?.ownerId,
      );
      if (responseUri == null) {
        return null;
      }
      return OidcAuthorizeRedirect.uri(
        responseUri,
        overrides: {
          OidcConstants_AuthParameters.redirectUri:
              (await redirectUriCompleter.future).toString(),
        },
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
        () => _hostApi.authorizeApple(
          url.toString(),
          request.redirectUri.toString(),
          request.redirectUri.scheme,
          preferEphemeral(options),
          // Serialized ASWebAuthenticationSession options
          // (additionalHeaderFields, callbackMode, rawSessionOptions); the
          // native side applies what it supports.
          _appleOptions(options).toJson(),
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
    final postLogout = request.postLogoutRedirectUri;
    if (useLoopbackSystemBrowser(options)) {
      // With no post-logout redirect there is nothing to capture on the
      // loopback listener, so there is no browser round-trip to await
      // (mirrors `oidc_desktop`).
      if (postLogout == null) {
        return null;
      }
      final redirectUriCompleter = Completer<Uri>();
      final responseUri = await _startLoopbackListenerAndGetUri(
        originalRedirectUri: postLogout,
        redirectUriKey: OidcConstants_AuthParameters.postLogoutRedirectUri,
        appleOptions: _appleOptions(options),
        endpoint: endSessionEndpoint,
        requestParameters: request.toMap(),
        logRequestDesc: 'end session',
        actualRedirectUriCompleter: redirectUriCompleter,
        ownerId: OidcInteractiveFlowContext.of(preparationResult)?.ownerId,
      );
      if (responseUri == null) {
        return null;
      }
      return OidcEndSessionResponse.fromJson(responseUri.queryParameters);
    }
    final url = request.generateUri(endSessionEndpoint);
    final responseUrl = await _coordinated(
      preparationResult,
      () => _guard(
        OidcNativeMethods.endSession,
        () => _hostApi.endSessionApple(
          url.toString(),
          postLogout?.toString(),
          postLogout?.scheme,
          preferEphemeral(options),
          _appleOptions(options).toJson(),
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

  /// Runs the macOS default-system-browser + loopback flow and returns the
  /// captured redirect [Uri] (or `null` when the flow ends without one).
  ///
  /// Mirrors `oidc_desktop`'s loopback orchestration: bind an
  /// [OidcLoopbackListener] on the redirect's host/port (port `0` binds an
  /// ephemeral port), rewrite `[originalRedirectUri]`'s port to the bound one,
  /// build the provider URL with that redirect, open it in the default browser,
  /// then await the single loopback redirect bounded by
  /// [OidcNativeOptionsApple.flowTimeoutSeconds].
  ///
  /// The actual (port-rewritten) redirect URI is published through
  /// [actualRedirectUriCompleter] so the caller can pass it as the
  /// `redirect_uri` override when parsing the response.
  Future<Uri?> _startLoopbackListenerAndGetUri({
    required Uri originalRedirectUri,
    required String redirectUriKey,
    required OidcNativeOptionsApple appleOptions,
    required Uri endpoint,
    required Map<String, dynamic> requestParameters,
    required String logRequestDesc,
    required Completer<Uri> actualRedirectUriCompleter,
    String? ownerId,
  }) async {
    final listener = OidcLoopbackListener(
      path: originalRedirectUri.path,
      port: originalRedirectUri.port,
      // `localhost` is served on both IPv4 and IPv6; an IP literal on itself.
      host: originalRedirectUri.host,
      successfulPageResponse: appleOptions.successfulPageResponse,
      methodMismatchResponse: appleOptions.methodMismatchResponse,
      notFoundResponse: appleOptions.notFoundResponse,
      // A fragment never reaches the loopback server (the browser strips it),
      // so hybrid and implicit responses need the listener's relay. Only those
      // flows pay for it; a code flow answers on the first request.
      captureFragment: responseArrivesInFragment(requestParameters),
      // Route redirects sharing a fixed port by the flow's own `state`.
      state: requestParameters['state']?.toString(),
      // A retry from the same manager replaces its own abandoned flow, on a
      // fixed port and on port 0 alike.
      ownerId: ownerId,
    );
    final serverCompleter = Completer<HttpServer>();
    final ts = appleOptions.flowTimeoutSeconds;
    final timeout = (ts != null && ts > 0) ? Duration(seconds: ts) : null;
    // Don't await the response future until after the url is launched.
    final responseUriFuture = listener.listenForSingleResponse(
      serverCompleter: serverCompleter,
      timeout: timeout,
    );
    // A failed bind fails this future too, before anyone awaits it. Observe it
    // here so that is not reported as unhandled; later awaits still see it.
    unawaited(responseUriFuture.then<void>((_) {}, onError: (_) {}));
    // Wait until the server starts listening and we get a (possibly ephemeral)
    // port.
    final HttpServer server;
    try {
      server = await serverCompleter.future;
    } on SocketException catch (e, st) {
      // The listener only ever binds loopback, so for a redirect host such as
      // `[::]` the failed address is the SocketException's, not the host's.
      final h = e.address?.address ?? originalRedirectUri.host;
      final failedPort = (e.port != null && e.port! > 0)
          ? e.port!
          : originalRedirectUri.port;
      throw OidcException(
        'Could not bind the loopback redirect listener on '
        '${h.contains(':') ? '[$h]' : h}:'
        '$failedPort; is another app using that port?',
        internalException: e,
        internalStackTrace: st,
      );
    }
    var redirectUri = originalRedirectUri;
    if (server.port != redirectUri.port) {
      // Replace the port in the redirectUri with the actual bound port.
      redirectUri = redirectUri.replace(port: server.port);
    }
    actualRedirectUriCompleter.complete(redirectUri);
    final uri = endpoint.replace(
      queryParameters: {
        ...endpoint.queryParameters,
        // ignore: invalid_use_of_internal_member
        ...OidcInternalUtilities.serializeQueryParameters(requestParameters),
        // Override the redirect uri with the port-rewritten loopback address.
        redirectUriKey: redirectUri.toString(),
      },
    );

    final bool didLaunch;
    try {
      didLaunch = await _launchLoopbackUrl(uri, appleOptions: appleOptions);
    } on Object catch (e, st) {
      // Free the port first.
      await _abandonLoopbackFlow(listener, responseUriFuture, logRequestDesc);
      // `url_launcher` errors can quote the URL they were given.
      throw OidcBrowserLaunchException(
        message:
            'The browser could not be opened for the $logRequestDesc '
            'request.',
        internalException: e,
        internalStackTrace: st,
      );
    }
    if (!didLaunch) {
      debugPrint(
        'oidc_darwin: failed to launch the $logRequestDesc request url: '
        '${_forLog(uri)}',
      );
      // Some launchers report false after the browser did open, so a redirect
      // or a cancel that already ended the flow keeps its result.
      if (listener.cancel()) {
        await _awaitReleased(responseUriFuture, logRequestDesc);
        throw OidcBrowserLaunchException(
          message:
              'The browser could not be opened for the $logRequestDesc '
              'request.',
        );
      }
    }
    // Wait for a response from the loopback listener.
    final Uri? responseUri;
    try {
      responseUri = await responseUriFuture;
    } on TimeoutException catch (e, st) {
      throw OidcFlowTimeoutException(
        message:
            'The $logRequestDesc flow timed out after $ts seconds without '
            'receiving a redirect on the loopback listener.',
        timeout: timeout,
        internalException: e,
        internalStackTrace: st,
      );
    }
    return responseUri;
  }

  /// Stops the flow [listener] started and waits until its socket is
  /// released. Only that flow is touched, never a newer one from the same
  /// owner.
  Future<void> _abandonLoopbackFlow(
    OidcLoopbackListener listener,
    Future<Uri?> responseUriFuture,
    String logRequestDesc,
  ) async {
    listener.cancel();
    await _awaitReleased(responseUriFuture, logRequestDesc);
  }

  /// Waits until the flow's listener is released. The flow's own error (such
  /// as a timeout that fired during a slow launch) is logged, never thrown, so
  /// it can't replace the error the caller is about to raise.
  Future<void> _awaitReleased(
    Future<Uri?> responseUriFuture,
    String logRequestDesc,
  ) async {
    try {
      await responseUriFuture;
    } on Object catch (e) {
      debugPrint(
        'oidc_darwin: the $logRequestDesc flow had already ended with an '
        'error when its browser launch failed: ${e.runtimeType}',
      );
    }
  }

  /// Whether the authorization response for [requestParameters] arrives in the
  /// URI fragment rather than the query string.
  ///
  /// OAuth 2.0 Multiple Response Type Encoding Practices, section 2: `code`
  /// alone defaults to the query encoding; every other response type defaults
  /// to the fragment encoding. An explicit `response_mode` overrides that
  /// default. Same rule as `oidc_desktop`'s loopback flow.
  @visibleForTesting
  static bool responseArrivesInFragment(
    Map<String, dynamic> requestParameters,
  ) {
    final mode = requestParameters[OidcConstants_AuthParameters.responseMode];
    if (mode is String && mode.isNotEmpty) {
      return mode == OidcConstants_AuthorizeRequest_ResponseMode.fragment;
    }
    final rawType =
        requestParameters[OidcConstants_AuthParameters.responseType];
    final types = switch (rawType) {
      final String s => s.split(RegExp(r'\s+')),
      final List<dynamic> l => l.map((e) => e.toString()),
      _ => const <String>[],
    }.where((e) => e.isNotEmpty).toSet();
    if (types.isEmpty) {
      return false;
    }
    // `code` alone -> query. `none` alone -> nothing to capture either way.
    return !(types.length == 1 &&
        (types.contains('code') || types.contains('none')));
  }

  static String _forLog(Uri url) =>
      // ignore: invalid_use_of_internal_member
      OidcInternalUtilities.redactUriForLog(url);

  /// Opens [uri] for the loopback flow.
  ///
  /// When [OidcNativeOptionsApple.launchUrl] is set (a test seam) it is used
  /// verbatim; otherwise the default system browser is opened through
  /// `package:url_launcher`.
  Future<bool> _launchLoopbackUrl(
    Uri uri, {
    required OidcNativeOptionsApple appleOptions,
  }) async {
    if (appleOptions.launchUrl case final urlLauncher?) {
      return urlLauncher(uri);
    }
    if (!await canLaunchUrl(uri)) {
      debugPrint(
        'oidc_darwin: might not be able to launch the url: ${_forLog(uri)}',
      );
    }
    return launchUrl(uri);
  }

  // A native error message can quote the URL that could not be opened.
  static String? _redacted(String? text) => text == null
      ? null
      // ignore: invalid_use_of_internal_member
      : OidcInternalUtilities.redactUrlsInText(text);

  /// Invokes a native [OidcAppleHostApi] call and normalizes its failure modes:
  /// a `USER_CANCELLED` error becomes `null` (the shared null-means-cancelled
  /// contract); `TIMEOUT` becomes an [OidcFlowTimeoutException] and
  /// `SUPERSEDED` an [OidcInteractionSupersededException]; on end-session a
  /// `PRESENTATION_CONTEXT_INVALID` (the iOS+Azure "-3" case) also becomes
  /// `null` (the session simply ended); `START_FAILED` (no browser could be
  /// started) becomes an [OidcBrowserLaunchException]; a missing
  /// native plugin (Pigeon's `channel-error`, or [MissingPluginException])
  /// becomes a clear [OidcException]; any other [PlatformException] is rethrown
  /// wrapped.
  Future<String?> _guard(String method, Future<String?> Function() call) async {
    try {
      return await call();
    } on MissingPluginException catch (e, st) {
      throw OidcException(
        'The native oidc_darwin plugin is not available on this platform. '
        'Ensure the app runs on iOS 13+ / macOS 10.15+ with the plugin '
        'registered.',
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
      // On end-session, a closed presentation context (the iOS+Azure "-3"
      // case) simply means the session ended; treat it as a successful logout
      // with no response payload.
      if (method == OidcNativeMethods.endSession &&
          e.code == OidcNativeErrorCodes.presentationContextInvalid) {
        return null;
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
          'The native oidc_darwin plugin is not available on this platform. '
          'Ensure the app runs on iOS 13+ / macOS 10.15+ with the plugin '
          'registered.',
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
