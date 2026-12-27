/// A message received from the OP's `check_session_iframe` while monitoring a
/// session (OpenID Connect Session Management 1.0).
///
/// The subtypes are [OidcValidMonitorSessionResult] for `changed` and
/// `unchanged`, [OidcErrorMonitorSessionResult] for `error`, and
/// [OidcUnknownMonitorSessionResult] for any other message.
///
/// {@category Protocol endpoints}
final class OidcMonitorSessionResult {
  /// Creates a session monitoring result.
  const OidcMonitorSessionResult();

  /// Returns whether this result is an [OidcErrorMonitorSessionResult].
  bool isError() => this is OidcErrorMonitorSessionResult;

  /// Returns whether this result is an [OidcValidMonitorSessionResult].
  bool isValidResult() => this is OidcValidMonitorSessionResult;

  /// Returns whether this result is an [OidcValidMonitorSessionResult] whose
  /// [OidcValidMonitorSessionResult.changed] is true.
  bool isChanged() =>
      isValidResult() && (this as OidcValidMonitorSessionResult).changed;

  /// Returns the raw message if this is an [OidcUnknownMonitorSessionResult],
  /// otherwise null.
  String? getUnknownResult() {
    final t = this;
    return t is OidcUnknownMonitorSessionResult ? t.data : null;
  }
}

/// The iframe reported `error`.
///
/// {@category Protocol endpoints}
final class OidcErrorMonitorSessionResult extends OidcMonitorSessionResult {
  /// Creates an error result.
  const OidcErrorMonitorSessionResult();
}

/// The iframe reported `changed` or `unchanged`.
///
/// {@category Protocol endpoints}
final class OidcValidMonitorSessionResult extends OidcMonitorSessionResult {
  /// Creates a result with the given [changed] value.
  const OidcValidMonitorSessionResult({
    required this.changed,
  });

  /// Whether the iframe reported that the session state changed.
  ///
  /// `true` for a `changed` message, `false` for `unchanged`.
  final bool changed;
}

/// The iframe sent a message that is neither `changed`, `unchanged` nor `error`.
///
/// {@category Protocol endpoints}
final class OidcUnknownMonitorSessionResult extends OidcMonitorSessionResult {
  /// Creates a result holding the unrecognized message [data].
  const OidcUnknownMonitorSessionResult({
    required this.data,
  });

  /// The raw message string received from the iframe.
  final String data;
}
