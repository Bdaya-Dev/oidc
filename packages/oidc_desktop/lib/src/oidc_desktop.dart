import 'dart:async';
import 'dart:io';

import 'package:flutter/cupertino.dart';
import 'package:logging/logging.dart';
import 'package:oidc_core/oidc_core.dart';
import 'package:oidc_loopback_listener/oidc_loopback_listener.dart';
import 'package:oidc_platform_interface/oidc_platform_interface.dart';
import 'package:url_launcher/url_launcher.dart';
import 'package:window_to_front/window_to_front.dart';

/// {@template oidc_desktop}
/// Base Implementation for oidc_* desktop plugins (mainly windows/linux)
/// {@endtemplate}
mixin OidcDesktop on OidcPlatform {
  /// the logger.
  @protected
  Logger get logger;

  /// gets the platform options from the options object.
  OidcPlatformSpecificOptions_Native getNativeOptions(
    OidcPlatformSpecificOptions options,
  );

  @override
  Map<String, dynamic> prepareForRedirectFlow(
    OidcPlatformSpecificOptions options,
  ) =>
      {};

  /// starts a listener and gets a response Uri.
  ///
  /// override this in mock implementations.
  @protected
  Future<Uri?> startListenerAndGetUri({
    required Uri originalRedirectUri,
    required String redirectUriKey,
    required OidcPlatformSpecificOptions options,
    required Uri endpoint,
    required Map<String, dynamic> requestParameters,
    required String logRequestDesc,
    required Completer<Uri> actualRedirectUriCompleter,
    String? ownerId,
  }) async {
    final platformOpts = getNativeOptions(options);
    final listener = OidcLoopbackListener(
      path: originalRedirectUri.path,
      port: originalRedirectUri.port,
      // `localhost` is served on both IPv4 and IPv6; an IP literal on itself.
      host: originalRedirectUri.host,
      successfulPageResponse: platformOpts.successfulPageResponse,
      methodMismatchResponse: platformOpts.methodMismatchResponse,
      notFoundResponse: platformOpts.notFoundResponse,
      // Only pay for the fragment relay when the response actually arrives in
      // one. A code flow answers on the first request as it always has.
      captureFragment: responseArrivesInFragment(requestParameters),
      // Route redirects sharing a fixed port by the flow's own `state`.
      state: requestParameters['state']?.toString(),
      // A retry from the same manager replaces its own abandoned flow, on a
      // fixed port and on port 0 alike.
      ownerId: ownerId,
    );
    final serverCompleter = Completer<HttpServer>();
    final ts = platformOpts.flowTimeoutSeconds;
    final timeout = (ts != null && ts > 0) ? Duration(seconds: ts) : null;
    //don't await the responseUriFuture until we launch the url.
    final responseUriFuture = listener.listenForSingleResponse(
      serverCompleter: serverCompleter,
      timeout: timeout,
    );
    // A failed bind fails this future too, before anyone awaits it. Observe it
    // here so that is not reported as unhandled; later awaits still see it.
    unawaited(responseUriFuture.then<void>((_) {}, onError: (_) {}));
    // wait until the server starts listening and we get a port.
    final HttpServer server;
    try {
      server = await serverCompleter.future;
    } on SocketException catch (e, st) {
      // The listener only ever binds loopback, so for a redirect host such as
      // `[::]` the failed address is the SocketException's, not the host's.
      final h = e.address?.address ?? originalRedirectUri.host;
      final failedPort =
          (e.port != null && e.port! > 0) ? e.port! : originalRedirectUri.port;
      throw OidcException(
        'Could not bind the loopback redirect listener on '
        '${h.contains(':') ? '[$h]' : h}:'
        '$failedPort; is another app using that port?',
        internalException: e,
        internalStackTrace: st,
      );
    }
    if (server.port != originalRedirectUri.port) {
      //replace the port in the redirectUri with the actual port.
      originalRedirectUri = originalRedirectUri.replace(port: server.port);
    }
    actualRedirectUriCompleter.complete(originalRedirectUri);
    final uri = endpoint.replace(
      queryParameters: {
        ...endpoint.queryParameters,
        // ignore: invalid_use_of_internal_member
        ...OidcInternalUtilities.serializeQueryParameters(requestParameters),
        // override the redirect uri.
        redirectUriKey: originalRedirectUri.toString(),
      },
    );

    final bool didLaunch;
    try {
      didLaunch = await launchAuthUrl(
        uri,
        logRequestDesc: logRequestDesc,
        platformOpts: platformOpts,
      );
    } on Object catch (e, st) {
      // Free the port first.
      await _abandonFlow(listener, responseUriFuture, logRequestDesc);
      // `url_launcher` errors can quote the URL they were given.
      throw OidcBrowserLaunchException(
        message: 'The browser could not be opened for the $logRequestDesc '
            'request.',
        internalException: e,
        internalStackTrace: st,
      );
    }
    if (!didLaunch) {
      logger.warning(
        'Failed to launch the $logRequestDesc request url: ${_forLog(uri)}',
      );
      // Some launchers report false after the browser did open, so a redirect
      // or a cancel that already ended the flow keeps its result.
      if (listener.cancel()) {
        await _awaitReleased(responseUriFuture, logRequestDesc);
        throw OidcBrowserLaunchException(
          message: 'The browser could not be opened for the $logRequestDesc '
              'request.',
        );
      }
    }
    // wait for a response from the server listener.
    final Uri? responseUri;
    try {
      responseUri = await responseUriFuture;
    } on TimeoutException catch (e, st) {
      logger.warning(
        'The $logRequestDesc flow timed out after $ts seconds without '
        'receiving a redirect on the loopback listener.',
        // ignore: invalid_use_of_internal_member
        OidcInternalUtilities.errorForLog(e),
        st,
      );
      throw OidcFlowTimeoutException(
        message: 'The $logRequestDesc flow timed out after $ts seconds without '
            'receiving a redirect on the loopback listener.',
        timeout: timeout,
        internalException: e,
        internalStackTrace: st,
      );
    }
    if (responseUri == null) {
      return null;
    }
    try {
      await WindowToFront.activate();
    } catch (e) {
      //try bringing the window to front, swallow errors if it fails.
    }
    return responseUri;
  }

  /// Stops the flow [listener] started and waits until its socket is released.
  /// Only that flow is touched, never a newer one from the same owner. A failure here is logged, so it can never replace the error
  /// the caller is about to raise.
  Future<void> _abandonFlow(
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
    } on Object catch (e, st) {
      logger.info(
        'The $logRequestDesc flow had already ended with an error when its '
        'browser launch failed.',
        // ignore: invalid_use_of_internal_member
        OidcInternalUtilities.errorForLog(e),
        st,
      );
    }
  }

  @override
  Future<void> cancelInteraction(String ownerId) async {
    OidcLoopbackListener.cancelOwner(ownerId);
  }

  @override
  Future<void> cancelAllInteractions() async {
    OidcLoopbackListener.cancelAll();
  }

  String _forLog(Uri url) =>
      // ignore: invalid_use_of_internal_member
      OidcInternalUtilities.redactUriForLog(url);

  /// launches the auth url.
  Future<bool> launchAuthUrl(
    Uri uri, {
    required String logRequestDesc,
    required OidcPlatformSpecificOptions_Native platformOpts,
  }) async {
    if (platformOpts.launchUrl case final urlLauncher?) {
      return urlLauncher(uri);
    }
    if (!await canLaunchUrl(uri)) {
      logger.warning(
        'Might not be able to launch the $logRequestDesc request url: ${_forLog(uri)}',
      );
    }
    // launch the uri
    final launchRes = await launchUrl(
      uri,
    );
    if (!launchRes) {
      logger.severe(
        'Failed to launch the $logRequestDesc request url: ${_forLog(uri)}',
      );
    } else {
      logger.info('Launched the $logRequestDesc request url: ${_forLog(uri)}');
    }
    return launchRes;
  }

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
    final authEndpoint = metadata.authorizationEndpoint;
    if (authEndpoint == null) {
      throw const OidcException(
        "The OpenId Provider doesn't provide '${OidcConstants_ProviderMetadata.authorizationEndpoint}'",
      );
    }
    final redirectUriCompleter = Completer<Uri>();
    final responseUri = await startListenerAndGetUri(
      originalRedirectUri: request.redirectUri,
      redirectUriKey: OidcConstants_AuthParameters.redirectUri,
      endpoint: authEndpoint,
      logRequestDesc: 'authorization',
      options: options,
      requestParameters: request.toMap(),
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
        "The OpenId Provider doesn't provide '${OidcConstants_ProviderMetadata.endSessionEndpoint}'",
      );
    }

    final postLogoutRedirectUri = request.postLogoutRedirectUri;
    if (postLogoutRedirectUri == null) {
      return null;
    }

    final redirectUriCompleter = Completer<Uri>();
    final responseUri = await startListenerAndGetUri(
      originalRedirectUri: postLogoutRedirectUri,
      redirectUriKey: OidcConstants_AuthParameters.postLogoutRedirectUri,
      endpoint: endSessionEndpoint,
      logRequestDesc: 'end session',
      options: options,
      requestParameters: request.toMap(),
      actualRedirectUriCompleter: redirectUriCompleter,
      ownerId: OidcInteractiveFlowContext.of(preparationResult)?.ownerId,
    );

    if (responseUri == null) {
      return null;
    }

    // wait for a response from the server listener.
    return OidcEndSessionResponse.fromJson(responseUri.queryParameters);
  }

  @override
  Stream<OidcFrontChannelLogoutIncomingRequest>
      listenToFrontChannelLogoutRequests(
    Uri listenOn,
    OidcFrontChannelRequestListeningOptions options,
  ) {
    // TODO(ahmednfwela): listen to loopback
    return const Stream.empty();
  }

  @override
  Stream<OidcMonitorSessionResult> monitorSessionStatus({
    required Uri checkSessionIframe,
    required OidcMonitorSessionStatusRequest request,
  }) {
    return const Stream.empty();
  }
}

/// Whether the authorization response for [requestParameters] will be
/// delivered in the URI fragment rather than the query string.
///
/// OAuth 2.0 Multiple Response Type Encoding Practices, section 2: `code`
/// alone defaults to the query encoding; every other response type defaults to
/// the fragment encoding. An explicit `response_mode` overrides that default.
///
/// This matters on desktop because a fragment never reaches the loopback
/// server -- the browser strips it before sending -- so hybrid and implicit
/// responses are lost unless the listener runs its relay. The relay costs an
/// extra round trip and needs JavaScript, so it is enabled only for the flows
/// that cannot work without it.
@visibleForTesting
bool responseArrivesInFragment(Map<String, dynamic> requestParameters) {
  final mode = requestParameters[OidcConstants_AuthParameters.responseMode];
  if (mode is String && mode.isNotEmpty) {
    return mode == OidcConstants_AuthorizeRequest_ResponseMode.fragment;
  }
  final rawType = requestParameters[OidcConstants_AuthParameters.responseType];
  final types = switch (rawType) {
    final String s => s.split(RegExp(r'\s+')),
    final List<dynamic> l => l.map((e) => e.toString()),
    _ => const <String>[],
  }
      .where((e) => e.isNotEmpty)
      .toSet();

  if (types.isEmpty) {
    return false;
  }
  // `code` alone -> query. `none` alone -> nothing to capture either way.
  return !(types.length == 1 &&
      (types.contains('code') || types.contains('none')));
}
