/// The input for monitoring the end-user's session through the OP's
/// `check_session_iframe`.
///
/// Used by the user manager to start polling the iframe for session changes
/// (OpenID Connect Session Management 1.0).
///
/// {@category Protocol endpoints}
class OidcMonitorSessionStatusRequest {
  /// Creates a session monitoring request.
  const OidcMonitorSessionStatusRequest({
    required this.clientId,
    required this.sessionState,
    required this.interval,
  });

  /// The client identifier posted to the check session iframe.
  final String clientId;

  /// The `session_state` value posted to the check session iframe.
  ///
  /// The user manager takes it from the signed-in user's token, or from the saved
  /// end session state while confirming a logout.
  final String sessionState;

  /// How often the check session iframe is polled.
  ///
  /// The user manager passes the interval from its session management settings.
  final Duration interval;
}
