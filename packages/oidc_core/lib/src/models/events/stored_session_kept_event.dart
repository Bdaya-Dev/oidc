import 'package:oidc_core/oidc_core.dart';

/// Why a stored session was kept without anybody being signed in.
enum OidcStoredSessionKeptReason {
  /// The provider's signing keys could not be loaded.
  keysUnavailable,

  /// The keys at hand may be out of date, so the ID token could not be checked.
  keysNotCurrent,

  /// The refresh request failed in a way that may pass.
  refreshUnavailable,

  /// The provider refused the refresh request with something other than
  /// `invalid_grant`.
  refreshRefused,

  /// The provider's key set URL was refused.
  keyUrlRefused,

  /// `shouldRemoveInvalidToken` returned `false`.
  rejectedByPolicy,

  /// The check of the stored session ended with an error of its own: the store
  /// itself threw, or
  /// [OidcUserManagerSettings.shouldRemoveInvalidToken] did. Nobody is signed
  /// in, and [OidcUserManagerBase.restoreSession] can try again.
  checkFailed,
}

/// An event raised when a stored session could not be used and was kept.
///
/// Nobody is signed in. It carries no error object, URL or description.
class OidcStoredSessionKeptEvent extends OidcEvent {
  ///
  const OidcStoredSessionKeptEvent({
    required this.reason,
    required super.at,
    this.oauthErrorCode,
    this.httpStatusCode,
    super.additionalInfo,
  });

  ///
  OidcStoredSessionKeptEvent.now({
    required this.reason,
    this.oauthErrorCode,
    this.httpStatusCode,
    super.additionalInfo,
  }) : super.now();

  /// Why the session was kept.
  final OidcStoredSessionKeptReason reason;

  /// The OAuth error code of a refused refresh, when the provider sent one.
  final String? oauthErrorCode;

  /// The HTTP status of the response that failed, when there was one.
  final int? httpStatusCode;

  /// Whether trying again later can succeed without a change to the app or the
  /// provider.
  bool get retryMayHelp => switch (reason) {
    OidcStoredSessionKeptReason.keysUnavailable ||
    OidcStoredSessionKeptReason.keysNotCurrent ||
    OidcStoredSessionKeptReason.refreshUnavailable ||
    OidcStoredSessionKeptReason.checkFailed => true,
    OidcStoredSessionKeptReason.refreshRefused ||
    OidcStoredSessionKeptReason.keyUrlRefused ||
    OidcStoredSessionKeptReason.rejectedByPolicy => false,
  };
}
