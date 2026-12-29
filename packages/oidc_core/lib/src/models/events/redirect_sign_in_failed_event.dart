import 'package:oidc_core/oidc_core.dart';

/// Raised when a sign-in came back by redirect after the page or the run of the
/// app that had started it was gone, and failed.
///
/// That is a sign-in in the same tab on the web, and one during which Android
/// ended the app. No call of the app is waiting for it any more, so the failure
/// is reported here and `init()` doesn't throw. An earlier session is loaded and
/// checked as on any other start, so after a failed switch to another account
/// the earlier user is signed in again.
///
/// The answer is used up, whatever the reason. To try again, start a new
/// sign-in.
///
/// [OidcUserManagerBase.failedRedirectSignIn] holds the same object, which you
/// can read after `init()`:
///
/// ```dart
/// await manager.init();
/// if (manager.failedRedirectSignIn case final failure?) {
///   showMessage(
///     failure.isTemporary
///         ? 'Signing in did not work this time. Please try again.'
///         : 'You were not signed in.',
///   );
/// }
/// ```
///
/// On Android a sign-in can also come back after `init()`, so listen to
/// `events()` there. An event raised by `init()` only reaches those who listened
/// before.
///
/// {@category Events}
class OidcRedirectSignInFailedEvent extends OidcEvent {
  ///
  const OidcRedirectSignInFailedEvent({
    required this.error,
    required this.isTemporary,
    required super.at,
    this.stackTrace,
    super.additionalInfo,
  });

  ///
  OidcRedirectSignInFailedEvent.now({
    required this.error,
    required this.isTemporary,
    this.stackTrace,
    super.additionalInfo,
  }) : super.now();

  /// Why the sign-in failed. For an answer of the provider this is an
  /// [OidcException] whose `errorResponse` has the OAuth error code.
  ///
  /// Its text has no tokens, codes or complete redirect URLs. Fields such as
  /// [OidcException.rawRequest] and [OidcException.internalException] can have
  /// them, so don't send those to a crash report.
  final Object error;

  /// The stack trace captured with [error], if available.
  final StackTrace? stackTrace;

  /// Whether the cause may pass by itself, so that a new sign-in can work a
  /// moment later: the network, a server that is down or busy, signing keys that
  /// couldn't be loaded, or a store that didn't save the session.
  final bool isTemporary;

  /// The OAuth error code, when the provider sent one.
  ///
  /// `access_denied` doesn't say who refused: the user may have cancelled, or
  /// the provider may not let them in.
  String? get oauthErrorCode => switch (error) {
    OidcException(:final errorResponse?) => errorResponse.error,
    _ => null,
  };

  @override
  String toString() =>
      'OidcRedirectSignInFailedEvent('
      'error: ${OidcInternalUtilities.errorForLog(error)}, '
      'isTemporary: $isTemporary)';
}
