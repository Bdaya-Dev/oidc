import 'package:oidc_core/oidc_core.dart';

import '../key_verdict.dart';

/// Identifies which code path attempted the refresh that failed.
///
/// {@category Events}
enum OidcTokenRefreshSource {
  /// The automatic refresh: the one before the token expires, or a retry in
  /// offline mode.
  autoExpiry,

  /// An explicit, caller-initiated `refreshToken()` call.
  manual,

  /// The refresh attempted while rehydrating a cached user during
  /// initialization (a persisted token was loaded and needed refreshing).
  startupLoad,
}

/// Classifies a refresh failure as recoverable or not, per RFC 6749 §5.2.
///
/// The classification reuses the same categorization that drives offline-mode
/// handling (see [OidcOfflineAuthErrorHandler.categorizeError]); it is surfaced
/// here so observers can react without re-implementing the mapping.
///
/// {@category Events}
enum OidcTokenRefreshFailureKind {
  /// The failure is potentially recoverable: the liveness of the refresh token
  /// is unknown (network unreachable, timeout, TLS error, or a 408, 429 or 5xx),
  /// or the provider accepted it but sent an ID token that isn't accepted. The
  /// user stays signed in, and a later refresh can work.
  transient,

  /// The provider refused the refresh, and trying again without a change won't
  /// help. Only `invalid_grant` (RFC 6749 §5.2) says that the refresh token is
  /// dead: it was revoked, has expired or was already used. It ends the session.
  /// After anything else, such as `invalid_client`, the user stays signed in.
  /// Tell them apart by [OidcTokenRefreshFailedEvent.oauthErrorCode], or listen
  /// to [OidcUserManagerBase.userChanges], which reports `null` at a sign-out.
  terminal,
}

/// An event raised whenever an OAuth 2.0 refresh-token grant (RFC 6749 §6)
/// fails, from any of the three refresh paths (see [OidcTokenRefreshSource]).
///
/// ## Why this rides [OidcUserManagerBase.events], not
/// [OidcUserManagerBase.userChanges]
///
/// `userChanges()` is backed by an `OidcValueStream`, which carries *values*
/// (the current [OidcUser] or `null`). Pushing an error through it would either
/// break existing `listen(onData)` consumers (they never registered an
/// `onError`) or force every listener to handle errors. Failures are therefore
/// surfaced as first-class events on `events()`, alongside the other
/// observability events, leaving the value stream clean.
///
/// ## Terminal vs. transient (RFC 6749 §5.2)
///
/// * `invalid_grant` means the refresh token is dead — revoked, expired, or
///   already rotated. This is reported as
///   [OidcTokenRefreshFailureKind.terminal], and the user is signed out, unless
///   another tab of the app has saved a newer session.
/// * Another refusal, such as `invalid_client`, is `terminal` too, but the user
///   stays signed in.
/// * A network error or a 408, 429 or 5xx response leaves the refresh token's
///   liveness unknown, so the failure is [OidcTokenRefreshFailureKind.transient]
///   and the cached session is retained (retried when offline support is
///   enabled).
///
/// ## Double-signal for the manual path
///
/// For [OidcTokenRefreshSource.manual] this event is emitted *in addition to*
/// the [OidcException] that `refreshToken()` still throws (the throw is
/// preserved unchanged). This mirrors the MSAL pattern: the awaiting caller
/// gets the exception, while background observers of `events()` get the event.
/// When offline mode absorbs the failure, `refreshToken()` returns the current
/// user, and this event is the only report of it.
///
/// {@category Events}
class OidcTokenRefreshFailedEvent extends OidcEvent {
  ///
  const OidcTokenRefreshFailedEvent({
    required this.error,
    required this.source,
    required this.kind,
    required this.willRetry,
    required super.at,
    this.stackTrace,
    this.oauthErrorCode,
    this.httpStatusCode,
    this.errorDescription,
    this.failedCallback,
    super.additionalInfo,
  });

  ///
  OidcTokenRefreshFailedEvent.now({
    required this.error,
    required this.source,
    required this.kind,
    required this.willRetry,
    this.stackTrace,
    this.oauthErrorCode,
    this.httpStatusCode,
    this.errorDescription,
    this.failedCallback,
    super.additionalInfo,
  }) : super.now();

  /// Builds an event from a caught [error], deriving [kind] from the shared
  /// error categorization and extracting the RFC 6749 §5.2 error fields
  /// (`error`, `error_description`) and HTTP status from an [OidcException]
  /// when present. When [failedCallback] is given, the failure is transient and
  /// those fields stay null.
  factory OidcTokenRefreshFailedEvent.fromError({
    required Object error,
    required OidcTokenRefreshSource source,
    required bool willRetry,
    StackTrace? stackTrace,
    String? failedCallback,
    Map<String, dynamic>? additionalInfo,
  }) {
    String? oauthErrorCode;
    String? errorDescription;
    int? httpStatusCode;
    // What a callback threw is not the provider's answer to the refresh.
    if (failedCallback == null && error is OidcException) {
      final errorResponse = error.errorResponse;
      if (errorResponse != null) {
        oauthErrorCode = errorResponse.error;
        errorDescription = errorResponse.errorDescription;
      }
      httpStatusCode = error.rawResponse?.statusCode;
    }

    final errorType = OidcOfflineAuthErrorHandler.categorizeError(error);
    final kind = switch (errorType) {
      _ when failedCallback != null => OidcTokenRefreshFailureKind.transient,
      // The provider took the refresh token, so a later refresh can work.
      _ when oidcIsMarked(oidcAnswerRejected, error) =>
        OidcTokenRefreshFailureKind.transient,
      OfflineAuthErrorType.authenticationError ||
      OfflineAuthErrorType.clientError => OidcTokenRefreshFailureKind.terminal,
      OfflineAuthErrorType.networkUnavailable ||
      OfflineAuthErrorType.networkTimeout ||
      OfflineAuthErrorType.serverError ||
      OfflineAuthErrorType.sslError ||
      OfflineAuthErrorType.unknown => OidcTokenRefreshFailureKind.transient,
    };

    return OidcTokenRefreshFailedEvent.now(
      error: error,
      source: source,
      kind: kind,
      willRetry: willRetry,
      stackTrace: stackTrace,
      oauthErrorCode: oauthErrorCode,
      errorDescription: errorDescription,
      httpStatusCode: httpStatusCode,
      failedCallback: failedCallback,
      additionalInfo: additionalInfo,
    );
  }

  /// The raw error that caused the refresh to fail.
  final Object error;

  /// The stack trace captured with [error], if available.
  final StackTrace? stackTrace;

  /// Which refresh path failed.
  final OidcTokenRefreshSource source;

  /// Whether the failure is [OidcTokenRefreshFailureKind.terminal] (the refresh
  /// token is dead — re-authentication required) or
  /// [OidcTokenRefreshFailureKind.transient] (recoverable — session kept).
  final OidcTokenRefreshFailureKind kind;

  /// Whether the manager sends the refresh again by itself.
  ///
  /// It does when offline mode absorbs the failure, whichever [source] it has.
  /// The call that asked for the refresh then returns the cached token or user.
  /// The retry comes after [OidcUserManagerSettings.offlineRefreshRetryDelay],
  /// or later if the provider asked for that with `Retry-After`, even if the
  /// access token is still valid by then. For [OidcTokenRefreshSource.startupLoad]
  /// that time starts once the user of the stored session is signed in. If the
  /// start then signs nobody in, for example because the session can't be saved,
  /// no retry comes.
  ///
  /// It is `false` when offline support is disabled or the provider refused the
  /// refresh. A call throws the error then, and its caller decides about another
  /// try. It is also `false` when there is nothing to send again: nobody is
  /// signed in, the session has no refresh token or a newer one, or a
  /// `refreshToken()` call was made for another provider.
  ///
  /// A sign-in, a sign-out and [OidcUserManagerBase.dispose] cancel the retry.
  final bool willRetry;

  /// The RFC 6749 §5.2 `error` code parsed from the token-endpoint response
  /// (e.g. `invalid_grant`), when the failure was an [OidcException] carrying a
  /// server error response. `null` for transport-level failures.
  final String? oauthErrorCode;

  /// The HTTP status code of the token-endpoint response, when available.
  final int? httpStatusCode;

  /// The RFC 6749 §5.2 `error_description`, when the server provided one.
  final String? errorDescription;

  /// The name of the app's callback that threw after the provider had answered,
  /// when one did: `getIdToken` or `getExpiresIn` of [OidcUserManagerSettings],
  /// or `hooks.token` for the token hook.
  ///
  /// The failure is then [OidcTokenRefreshFailureKind.transient] whatever
  /// [error] is.
  final String? failedCallback;
}
