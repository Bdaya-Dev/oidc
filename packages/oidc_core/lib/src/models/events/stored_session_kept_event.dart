import 'package:oidc_core/oidc_core.dart';

/// Why a stored session was kept without anybody being signed in.
///
/// A minor release may add reasons, so give a `switch` over them a default
/// case. [OidcStoredSessionKeptEvent.retryMayHelp] covers them all.
///
/// {@category Events}
enum OidcStoredSessionKeptReason {
  /// The provider's signing keys could not be loaded, or it publishes none.
  keysUnavailable,

  /// The keys at hand may be out of date, so the ID token could not be checked.
  keysNotCurrent,

  /// No key fits the ID token, and a key set URL was refused, because it uses
  /// `http` and isn't loopback: the provider's `jwks_uri` or one in the app's own
  /// key store. That key set has to be served over `https`.
  ///
  /// When the other keys may only be missing for now, the reason is
  /// [keysUnavailable] or [keysNotCurrent] instead.
  keyUrlRefused,

  /// The refresh request failed in a way that may pass.
  refreshUnavailable,

  /// The refresh request was refused with an OAuth error other than
  /// `invalid_grant`, or answered with another 4xx status. A 408, a 429 and
  /// errors such as `temporarily_unavailable` are [refreshUnavailable].
  refreshRefused,

  /// The provider sent a new ID token that isn't accepted, for example because
  /// the device's clock is wrong. The session is stored with its new refresh
  /// token.
  newIdTokenRejected,

  /// The session was refused for good: the provider answered `invalid_grant`, or
  /// what is stored failed a check, for example because of a wrong claim. It was
  /// kept because [OidcUserManagerSettings.shouldRemoveInvalidToken] returned
  /// `false`, or because [OidcUserManagerSettings.supportOfflineAuth] is on.
  /// With that on, only `invalid_grant` removes the session.
  sessionRejected,

  /// The secure store could not be read, for example because of a temporary
  /// Android Keystore error or because its key is gone.
  /// [OidcUserManagerBase.restoreSession] can try again, and a sign-in works in
  /// both cases.
  storeUnavailable,

  /// The secure store could be read, but it reported an error when the session
  /// was saved. A new sign-in fails too while the store takes no writes.
  /// [OidcUserManagerBase.restoreSession] can try again, best in the same run
  /// of the app: a new refresh token that couldn't be saved is only remembered.
  storeWriteFailed,

  /// The check of the stored session ended with an error of its own, for
  /// example because a callback of the app threw, which
  /// [OidcStoredSessionKeptEvent.failedCallback] then names.
  /// Nobody is signed in, and [OidcUserManagerBase.restoreSession] can try
  /// again.
  checkFailed,
}

/// An event raised when a stored session could not be used and was kept.
///
/// Nobody is signed in. It carries no error object, URL or description, because
/// they can hold tokens.
///
/// {@category Events}
class OidcStoredSessionKeptEvent extends OidcEvent {
  ///
  const OidcStoredSessionKeptEvent({
    required this.reason,
    required super.at,
    this.oauthErrorCode,
    this.httpStatusCode,
    this.failedCallback,
    super.additionalInfo,
  });

  ///
  OidcStoredSessionKeptEvent.now({
    required this.reason,
    this.oauthErrorCode,
    this.httpStatusCode,
    this.failedCallback,
    super.additionalInfo,
  }) : super.now();

  /// Why the session was kept.
  final OidcStoredSessionKeptReason reason;

  /// The OAuth error code of a refused refresh, when the provider sent one.
  final String? oauthErrorCode;

  /// The HTTP status of the response that failed, when there was one.
  final int? httpStatusCode;

  /// The name of the app's callback that threw, when one did: `getIdToken`,
  /// `getExpiresIn`, `isLoadedTokenAcceptable` or `shouldRemoveInvalidToken` of
  /// [OidcUserManagerSettings], or `hooks.token` for the token hook.
  final String? failedCallback;

  /// Whether trying again later can succeed without a change to the app or the
  /// provider.
  bool get retryMayHelp => switch (reason) {
    OidcStoredSessionKeptReason.keysUnavailable ||
    OidcStoredSessionKeptReason.keysNotCurrent ||
    OidcStoredSessionKeptReason.refreshUnavailable ||
    OidcStoredSessionKeptReason.newIdTokenRejected ||
    OidcStoredSessionKeptReason.storeUnavailable ||
    OidcStoredSessionKeptReason.storeWriteFailed ||
    OidcStoredSessionKeptReason.checkFailed => true,
    OidcStoredSessionKeptReason.keyUrlRefused ||
    OidcStoredSessionKeptReason.refreshRefused ||
    OidcStoredSessionKeptReason.sessionRejected => false,
  };
}
