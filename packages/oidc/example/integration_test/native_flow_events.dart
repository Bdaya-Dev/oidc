// Checks on the native events of one ASWebAuthenticationSession flow. Not
// implemented yet: test/native_flow_events_test.dart fails against this.
import 'package:oidc_platform_interface/oidc_platform_interface.dart';

/// How one plugin call ended.
enum FlowEnd {
  /// The call returned the redirect URL.
  redirect,

  /// The call failed with SUPERSEDED.
  superseded,

  /// The call failed with USER_CANCELLED.
  cancelled,

  /// The call failed with TIMEOUT.
  timedOut,
}

/// What a flow that ended with a redirect must report about that redirect.
class ExpectedRedirect {
  /// Creates the expectation.
  const ExpectedRedirect({
    required this.scheme,
    required this.hasCode,
    this.hasError = false,
  });

  /// The redirect's scheme.
  final String scheme;

  /// Whether the redirect carries a `code` parameter.
  final bool hasCode;

  /// Whether the redirect carries an `error` parameter.
  final bool hasError;
}

/// Problems with one flow's events.
List<String> flowEventProblems(
  List<OidcNativeBrowserEvent> events, {
  required FlowEnd end,
  required OidcNativeSessionType sessionType,
  ExpectedRedirect? redirect,
  bool? queued,
}) => const [];

/// Whether one flow's events are complete.
bool flowFinished(List<OidcNativeBrowserEvent> events) => true;
