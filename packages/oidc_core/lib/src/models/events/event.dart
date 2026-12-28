import 'package:clock/clock.dart';

/// Represents an arbitrary event.
///
/// A user manager raises events for things that happen outside a method call,
/// such as a token about to expire or a failed refresh. Listen to them with
/// `events()` and switch on the subclass:
///
/// ```dart
/// manager.events().listen((event) {
///   switch (event) {
///     case OidcTokenExpiringEvent(:final currentToken):
///       print('token expires at ${currentToken.calculateExpiresAt()}');
///     case OidcTokenExpiredEvent():
///       print('token expired');
///     case OidcTokenRefreshFailedEvent(:final kind, :final willRetry):
///       print('refresh failed ($kind), will retry: $willRetry');
///     case OidcPreLogoutEvent(:final currentUser, :final unverifiedSubject):
///       print('removing the session of ${currentUser?.uid ?? unverifiedSubject}');
///     default:
///       print('${event.runtimeType} at ${event.at}');
///   }
/// });
/// ```
///
/// The `default` case is needed because this class is not sealed.
///
/// {@category Events}
abstract class OidcEvent {
  ///
  const OidcEvent({
    required this.at,
    this.additionalInfo,
  });

  /// Creates an event whose [at] is now.
  OidcEvent.now({Map<String, dynamic>? additionalInfo})
    : at = clock.now(),
      additionalInfo = additionalInfo ?? {};

  /// when the event occurred.
  final DateTime at;

  /// Extra data attached to the event, or null when there is none.
  ///
  /// [OidcEvent.now] turns a missing value into an empty map.
  final Map<String, dynamic>? additionalInfo;
}
