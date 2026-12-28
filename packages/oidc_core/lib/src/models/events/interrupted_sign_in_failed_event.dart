import 'package:oidc_core/oidc_core.dart';

/// Raised when a sign-in that an earlier run of the app started came back, but
/// could not be finished: the provider answered with an error, or the
/// authorization code was refused (most often because it expired).
///
/// On Android the system can kill the app while the user signs in in the
/// browser. The next `init()` picks that sign-in up again. No call of the app
/// is waiting for it any more, so a failure is reported here and does not make
/// `init()` throw; the user simply is not signed in by it, and a user who was
/// already signed in stays signed in.
///
/// It can be raised while `init()` runs, so listen to `events()` before calling
/// `init()`:
///
/// ```dart
/// manager.events().listen((event) {
///   if (event is OidcInterruptedSignInFailedEvent) {
///     showMessage('Signing in did not finish. Please try again.');
///   }
/// });
/// await manager.init();
/// ```
class OidcInterruptedSignInFailedEvent extends OidcEvent {
  ///
  const OidcInterruptedSignInFailedEvent({
    required this.error,
    required super.at,
    this.stackTrace,
    super.additionalInfo,
  });

  ///
  OidcInterruptedSignInFailedEvent.now({
    required this.error,
    this.stackTrace,
    super.additionalInfo,
  }) : super.now();

  /// Why the sign-in could not be finished. For an answer of the provider this
  /// is an [OidcException] whose `errorResponse` has the OAuth error code.
  final Object error;

  /// The stack trace captured with [error], if available.
  final StackTrace? stackTrace;
}
