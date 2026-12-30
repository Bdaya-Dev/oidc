// coverage:ignore-file
import 'dart:async';

import 'package:http/http.dart' as http;
import 'package:oidc_core/oidc_core.dart';

/// The exception the oidc packages throw when an OpenID Connect operation fails.
///
/// It covers errors returned by the identity provider ([errorResponse] is set,
/// see [OidcException.serverError]), transport and parsing failures
/// ([internalException] holds the cause), and validation failures, such as a
/// token response without an id_token. Subclasses such as
/// [OidcInteractionRequiredException] mark failures that need a specific
/// reaction.
///
/// ```dart
/// try {
///   final accessToken = await manager.getAccessToken();
///   // Send accessToken with the API request.
/// } on OidcInteractionRequiredException {
///   // The session can't be renewed silently, so ask the user to sign in.
/// } on OidcException catch (e) {
///   print('${e.message} (OAuth error: ${e.errorResponse?.error})');
/// }
/// ```
///
/// {@category Errors}
class OidcException implements Exception {
  /// Creates an exception for a failure that is not an error response from
  /// the server.
  ///
  /// [errorResponse] is always null. Use [OidcException.serverError] when the
  /// server returned an OAuth `error`.
  const OidcException(
    this.message, {
    this.extra = const {},
    this.internalException,
    this.internalStackTrace,
    this.rawRequest,
    this.rawResponse,
    this.kind,
  }) : errorResponse = null;

  /// Creates an exception for an OAuth error response from the server, such as
  /// `invalid_grant` from the token endpoint.
  ///
  /// [message] defaults to `'Server sent an error response'`.
  /// [internalException] and [internalStackTrace] are always null.
  const OidcException.serverError({
    required OidcErrorResponse this.errorResponse,
    this.extra = const {},
    this.rawRequest,
    this.rawResponse,
    String? message,
    this.kind,
  }) : message = message ?? 'Server sent an error response',
       internalException = null,
       internalStackTrace = null;

  /// Creates an exception with every field supplied explicitly.
  ///
  /// Unlike the default constructor (which forces `errorResponse` to null) and
  /// [OidcException.serverError] (which forces the internal error fields to
  /// null), this lets a caller carry BOTH an [errorResponse] and an
  /// [internalException]/[internalStackTrace] at once, which is what re-throwing
  /// an already-classified failure needs in order to preserve the original
  /// diagnostics. Used by [OidcInteractionRequiredException].
  const OidcException.raw({
    required this.message,
    this.extra = const {},
    this.errorResponse,
    this.internalException,
    this.internalStackTrace,
    this.rawRequest,
    this.rawResponse,
    this.kind,
  });

  /// A description of what failed.
  final String message;

  /// Additional details about the failure.
  ///
  /// The keys depend on where the exception was thrown. It is empty when
  /// there are none.
  final Map<String, dynamic> extra;

  /// The parsed OAuth error response (RFC 6749, section 5.2) when the server
  /// returned one, otherwise null.
  final OidcErrorResponse? errorResponse;

  /// The error that caused this exception, such as a network or parsing
  /// error, or null when there is none.
  final Object? internalException;

  /// The stack trace of [internalException], when one was captured.
  final StackTrace? internalStackTrace;

  /// The HTTP request that failed, when the failure came from an HTTP call.
  final http.Request? rawRequest;

  /// The HTTP response that was received, when the failure came from an HTTP
  /// call that got a response.
  final http.Response? rawResponse;

  /// The classification of this failure, when the library could derive one.
  ///
  /// Mirrors the classification already carried by
  /// [OidcTokenRefreshFailedEvent.kind] (derived from
  /// [OidcOfflineAuthErrorHandler.categorizeError]), so an awaiting caller can
  /// decide "re-authenticate now" vs. "retry later" WITHOUT string-comparing
  /// RFC 6749 §5.2 error codes:
  ///
  /// * [OidcTokenRefreshFailureKind.terminal] — the provider refused
  ///   (`invalid_grant` or another OAuth error, or a `prompt=none` attempt that
  ///   came back `login_required` / `interaction_required` /
  ///   `consent_required`). Such failures are thrown as
  ///   [OidcInteractionRequiredException]. Only `invalid_grant` signs the user
  ///   out.
  /// * [OidcTokenRefreshFailureKind.transient] — the liveness of the grant is
  ///   unknown (network / timeout / TLS / 408 / 429 / 5xx), or the new ID token
  ///   wasn't accepted. Retrying can succeed.
  ///
  /// `null` on the many paths that raise an [OidcException] without any
  /// refresh-failure classification (validation errors, misconfiguration, …),
  /// which is every path that existed before this field was added.
  final OidcTokenRefreshFailureKind? kind;

  /// `, cause: <internalException>`, or empty when there is none.
  ///
  /// Without it a transport failure (a dropped connection, a TLS error) prints
  /// as `error: null`, because [errorResponse] only holds a server's OAuth
  /// error, and the reader of a log or crash report never learns what failed.
  ///
  /// Some causes are printed without the input they quote:
  ///
  /// * a [FormatException] prints its message only. Its own `toString()`
  ///   quotes the input around the failure, and for a token response cut off
  ///   mid-body that input is part of a token.
  /// * an [ArgumentError] or [RangeError] prints its name and message only.
  ///   Its own `toString()` ends with the invalid value, which can be a token.
  /// * an [OidcException] that carries the same [extra] as this one (what
  ///   [OidcInteractionRequiredException.from] builds) prints without it, so
  ///   the map is not printed twice.
  String get _causeSuffix {
    final cause = internalException;
    return switch (cause) {
      null => '',
      FormatException(:final message) => ', cause: FormatException: $message',
      ArgumentError(:final name, :final message) =>
        ', cause: ${cause is RangeError ? 'RangeError' : 'ArgumentError'}'
            '${name == null ? '' : ' ($name)'}'
            '${message == null ? '' : ': $message'}',
      final OidcException inner => ', cause: ${inner._describeAsCauseOf(this)}',
      _ => ', cause: $cause',
    };
  }

  /// The type name the standard [toString] format starts with.
  String get _label => 'OidcException';

  // Messages, `extra` values and causes can all carry a URL, so the printed
  // form is cleaned as a whole. [internalException] keeps the original.
  String _format({required bool withExtra}) =>
      OidcInternalUtilities.redactUrlsInText(
        '$_label: $message, '
        '${withExtra ? 'extra: $extra, ' : ''}'
        'error: ${errorResponse?.error}'
        '$_causeSuffix',
      );

  /// This exception as the cause of [outer]: its own [toString], minus the
  /// [extra] map when it is the standard format and [outer] already printed
  /// an equal map.
  String _describeAsCauseOf(OidcException outer) {
    final own = toString();
    if (own != _format(withExtra: true) || !_sameEntries(extra, outer.extra)) {
      return own;
    }
    return _format(withExtra: false);
  }

  static bool _sameEntries(Map<String, dynamic> a, Map<String, dynamic> b) =>
      identical(a, b) ||
      (a.length == b.length &&
          a.entries.every((e) => b.containsKey(e.key) && b[e.key] == e.value));

  @override
  String toString() => _format(withExtra: true);
}

/// Thrown when the session cannot be renewed without user interaction.
///
/// This is the typed counterpart of MSAL.NET's `MsalUiRequiredException`: it
/// marks exactly the failures whose recommended handling is "start an
/// interactive login", so consumers never have to string-match OAuth error
/// codes:
///
/// ```dart
/// try {
///   final accessToken = await manager.getAccessToken();
///   // ... use it
/// } on OidcInteractionRequiredException {
///   await manager.loginAuthorizationCodeFlow();
/// }
/// ```
///
/// It is raised when:
///
/// * the refresh-token grant failed terminally — the refresh token was revoked,
///   expired, or already rotated (`invalid_grant`, RFC 6749 §5.2), or the
///   authorization server returned another non-recoverable client error;
/// * there is no refresh token at all to renew a stale access token with; or
/// * a `prompt=none` attempt (see [OidcUserManagerBase.signInSilent]) came back
///   with `login_required`, `interaction_required`, `consent_required` or
///   `account_selection_required` (OpenID Connect Core 1.0 §3.1.2.6).
///
/// Being a subclass, every existing `on OidcException` catch keeps matching it.
/// [kind] is always [OidcTokenRefreshFailureKind.terminal].
///
/// {@category Errors}
class OidcInteractionRequiredException extends OidcException {
  ///
  const OidcInteractionRequiredException({
    required super.message,
    super.extra,
    super.errorResponse,
    super.internalException,
    super.internalStackTrace,
    super.rawRequest,
    super.rawResponse,
  }) : super.raw(kind: OidcTokenRefreshFailureKind.terminal);

  /// Wraps an already-caught [error] while preserving its diagnostics.
  ///
  /// When [error] is an [OidcException], its `errorResponse`, `extra` and raw
  /// HTTP exchange are carried over and the ORIGINAL exception is kept as
  /// [internalException] so nothing is lost; otherwise [error] itself becomes
  /// [internalException].
  factory OidcInteractionRequiredException.from(
    Object error, {
    required String message,
    StackTrace? stackTrace,
  }) {
    if (error is OidcException) {
      return OidcInteractionRequiredException(
        message: message,
        extra: error.extra,
        errorResponse: error.errorResponse,
        internalException: error,
        internalStackTrace: stackTrace ?? error.internalStackTrace,
        rawRequest: error.rawRequest,
        rawResponse: error.rawResponse,
      );
    }
    return OidcInteractionRequiredException(
      message: message,
      internalException: error,
      internalStackTrace: stackTrace,
    );
  }

  @override
  String get _label => 'OidcInteractionRequiredException';
}

/// Thrown by `signInSilent()` on a non-web platform when the session has no
/// refresh token to renew with.
///
/// Only the web can probe the OP session invisibly (a hidden iframe with
/// `prompt=none`). On Android, iOS, macOS and desktop the same request opens a
/// Custom Tab, an authentication sheet or a browser window, so a "silent" call
/// would show the user a browser at an arbitrary moment. By default the
/// manager therefore opens nothing and throws this instead. Set
/// [OidcUserManagerSettings.allowVisiblePromptNoneOnNative] to run the visible
/// `prompt=none` probe anyway.
///
/// It subclasses [OidcInteractionRequiredException], so an existing
/// `on OidcInteractionRequiredException` handler keeps starting an interactive
/// login. Unlike a real `login_required` answer it never carries an
/// [errorResponse]: the OP was not asked. Check for this type, or for [code],
/// to tell "this platform cannot renew silently" apart from "the OP says the
/// user must sign in again".
///
/// {@category Errors}
class OidcSilentSignInUnavailableException
    extends OidcInteractionRequiredException {
  ///
  const OidcSilentSignInUnavailableException({
    super.message =
        'Silent sign-in is not available on this platform without a refresh '
        'token; an interactive login is required.',
    super.extra,
  });

  /// The stable [code] of this exception.
  static const String errorCode = 'silent_sign_in_unavailable';

  /// Always [errorCode].
  String get code => errorCode;

  @override
  String toString() => 'OidcSilentSignInUnavailableException: $message';
}

/// Thrown when an interactive browser flow cannot start because another one
/// holds the platform's single browser surface.
///
/// A native platform can show only one authentication browser at a time
/// (Custom Tab, `ASWebAuthenticationSession`). Flows from different managers
/// wait for each other in a queue; this exception is raised instead when
///
/// * the flow is a `prompt=none` request, which never waits behind or
///   interrupts an interactive one;
/// * the manager runs in [OidcInteractiveFlowMode.reject] mode; or
/// * the flow waited longer than
///   [OidcUserManagerSettings.interactiveFlowMaxWait].
///
/// It is not an [OidcInteractionRequiredException]: the user does not need to
/// sign in again, the call can simply be retried once the other flow ends.
///
/// {@category Errors}
class OidcInteractionInProgressException extends OidcException {
  ///
  const OidcInteractionInProgressException({
    String message =
        'Another interactive browser flow is in progress; this one could not '
        'start.',
    this.blockingOwnerId,
    super.extra,
  }) : super(message);

  /// The stable [code] of this exception.
  static const String errorCode = 'interaction_in_progress';

  /// Always [errorCode].
  String get code => errorCode;

  /// The owner (usually the [OidcUserManagerBase.interactionOwnerId]) of the
  /// flow that held the browser, when known. `null` for a flow started without
  /// an owner, or when the platform could not tell.
  final String? blockingOwnerId;

  @override
  String toString() =>
      'OidcInteractionInProgressException: $message '
      '(blocking owner: $blockingOwnerId)';
}

/// Thrown to a flow that another owner's flow pre-empted.
///
/// Only a manager running in [OidcInteractiveFlowMode.supersede] mode
/// pre-empts other managers' flows. A manager that starts a new flow while its
/// own previous one is still open replaces that flow, and the old call returns
/// `null` instead (the caller asked for it).
///
/// The native plugins also report this (`SUPERSEDED`) if a second native call
/// ever reaches them while one is still in flight.
///
/// {@category Errors}
class OidcInteractionSupersededException extends OidcException {
  ///
  const OidcInteractionSupersededException({
    String message =
        'This interactive browser flow was ended because another flow took '
        'over the browser.',
    this.supersedingOwnerId,
    super.extra,
    super.internalException,
    super.internalStackTrace,
  }) : super(message);

  /// The stable [code] of this exception.
  static const String errorCode = 'interaction_superseded';

  /// Always [errorCode].
  String get code => errorCode;

  /// The owner of the flow that took over, when known.
  final String? supersedingOwnerId;

  @override
  String toString() =>
      'OidcInteractionSupersededException: $message '
      '(superseded by: $supersedingOwnerId)';
}

/// Thrown when an interactive browser flow hit its configured timeout (for
/// example `flowTimeoutSeconds` on Android, iOS and macOS) before the browser
/// returned a redirect.
///
/// A user who closes the browser ends the flow in another way, so that a timeout
/// is not mistaken for that: with a `null` result, or on the web with an
/// [OidcException] whose `extra['reason']` is `window_closed`.
///
/// {@category Errors}
class OidcFlowTimeoutException extends OidcException {
  ///
  const OidcFlowTimeoutException({
    String message =
        'The interactive browser flow timed out before a redirect arrived.',
    this.timeout,
    super.extra,
    super.internalException,
    super.internalStackTrace,
  }) : super(message);

  /// The stable [code] of this exception.
  static const String errorCode = 'flow_timeout';

  /// Always [errorCode].
  String get code => errorCode;

  /// The timeout that expired, when known.
  final Duration? timeout;

  @override
  String toString() =>
      'OidcFlowTimeoutException: $message'
      '${timeout == null ? '' : ' (after $timeout)'}';
}

/// Thrown when an interactive flow could not open the browser.
///
/// The loopback flows of `oidc_desktop` and `oidc_darwin` raise it as soon as
/// the configured `launchUrl` (or `url_launcher`) throws or reports that it did
/// not open the authorization or end-session URL, instead of waiting for a
/// redirect that can no longer arrive. The loopback listener is closed first,
/// so the redirect port is free again. An error the launcher threw is in
/// [internalException].
///
/// `oidc_android` and `oidc_darwin` raise it too when the system cannot start
/// the browser.
///
/// {@category Errors}
class OidcBrowserLaunchException extends OidcException {
  ///
  const OidcBrowserLaunchException({
    String message = 'The browser could not be opened.',
    super.extra,
    super.internalException,
    super.internalStackTrace,
  }) : super(message);

  /// The stable [code] of this exception.
  static const String errorCode = 'browser_launch_failed';

  /// Always [errorCode].
  String get code => errorCode;

  @override
  String toString() => OidcInternalUtilities.redactUrlsInText(
    'OidcBrowserLaunchException: $message$_causeSuffix',
  );
}

/// Thrown when a request the manager sent got no complete response within
/// [OidcUserManagerSettings.httpTimeout].
///
/// [method] and [uri] name the request. [internalException] is a
/// [TimeoutException] with the same details, so code that logs or inspects
/// the cause sees which endpoint stalled. The message and the cause show the
/// URL without its query, fragment or user info, since a query can carry
/// tokens; [uri] keeps the full URL. [kind] is
/// [OidcTokenRefreshFailureKind.transient]: a timeout says nothing about
/// whether the grant is still valid, so a retry can succeed.
///
/// {@category Errors}
class OidcHttpTimeoutException extends OidcException {
  /// Creates the exception for a [method] request to [uri] that exceeded
  /// [timeout].
  OidcHttpTimeoutException({
    required this.method,
    required this.uri,
    required this.timeout,
  }) : super(
         'The $method request to ${OidcInternalUtilities.redactUriForLog(uri)} got no complete response '
         'within $timeout.',
         internalException: TimeoutException(
           '$method ${OidcInternalUtilities.redactUriForLog(uri)} timed out',
           timeout,
         ),
         kind: OidcTokenRefreshFailureKind.transient,
       );

  /// The stable [code] of this exception.
  static const String errorCode = 'http_timeout';

  /// Always [errorCode].
  String get code => errorCode;

  /// The HTTP method of the request that timed out.
  final String method;

  /// The URL of the request that timed out.
  final Uri uri;

  /// The timeout that expired.
  final Duration timeout;

  @override
  String toString() => 'OidcHttpTimeoutException: $message';
}

/// Thrown when the authorization request asked for a JARM response
/// (`response_mode` of `jwt`, `query.jwt`, `fragment.jwt` or `form_post.jwt`)
/// but the redirect carried no `response` JWT.
///
/// Accepting the plain parameters instead would let anyone who can reach the
/// redirect URI strip the signed response and substitute their own, which is
/// what JARM exists to prevent, so the redirect is refused. A plain error
/// response is refused the same way: under JARM errors come back inside the
/// JWT too.
///
/// {@category Errors}
class OidcJarmResponseMissingException extends OidcException {
  ///
  const OidcJarmResponseMissingException({
    required this.requestedResponseMode,
    String message =
        'The authorization request asked for a JARM response but the '
        'redirect carried no `response` JWT; refusing the unsigned '
        'parameters.',
    super.extra,
  }) : super(message);

  /// The stable [code] of this exception.
  static const String errorCode = 'jarm_response_missing';

  /// Always [errorCode].
  String get code => errorCode;

  /// The `response_mode` the authorization request asked for.
  final String requestedResponseMode;

  @override
  String toString() =>
      'OidcJarmResponseMissingException: $message '
      '(requested response_mode: $requestedResponseMode)';
}

/// Thrown when the provider's key set could not be loaded, so a signature was
/// not checked either way.
///
/// The fetch failed (a timeout, a connection error, an error status or a body
/// that is not a key set) and no stored copy could be used. It says nothing
/// about the token, so a session restored during `init()` is kept in the store.
///
/// It needs a store for the key sets, which the user manager always has.
/// Without a `cacheStore`, [OidcUser.fromIdToken] throws the error the fetch
/// failed with, and [OidcEndpoints.validateLogoutToken] throws an
/// [OidcException] with that error as its [internalException]. The same goes for
/// [OidcKeySetUrlRefusedException].
///
/// The message shows the URL without its query, fragment or user info; [uri]
/// keeps the full URL. [internalException] is the error the fetch failed with.
/// [kind] is [OidcTokenRefreshFailureKind.transient].
///
/// {@category Errors}
class OidcKeySetUnavailableException extends OidcException {
  /// Wraps [cause], the error that stopped the key set at [uri] from loading.
  OidcKeySetUnavailableException({
    required this.uri,
    required Object cause,
    StackTrace? causeStackTrace,
  }) : super(
         "Couldn't load the key set from "
         '${OidcInternalUtilities.redactUriForLog(uri)}',
         internalException: cause,
         internalStackTrace: causeStackTrace,
         // Says nothing about a token; a refresh then rethrows this unchanged.
         kind: OidcTokenRefreshFailureKind.transient,
       );

  /// The key set URL that was requested.
  final Uri uri;
}

/// Thrown when a key set URL is not requested at all, because it uses `http`
/// and its host is not loopback (`localhost`, `127.0.0.0/8` or `::1`).
///
/// Trying again doesn't help: the key set has to be served over `https`. A
/// redirect to such a URL is a failed fetch instead, which is reported as an
/// [OidcKeySetUnavailableException]. So is a failed fetch of another key set
/// that was needed as well.
///
/// {@category Errors}
class OidcKeySetUrlRefusedException extends OidcKeySetUnavailableException {
  /// Wraps [cause], which says why [uri] was refused.
  OidcKeySetUrlRefusedException({
    required super.uri,
    required super.cause,
    super.causeStackTrace,
  });

  @override
  String get _label => 'OidcKeySetUrlRefusedException';
}
