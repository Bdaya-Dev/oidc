import 'package:oidc/oidc.dart';

/// A one-line, human-readable result of an interactive flow, as the managers
/// page shows it. Each typed failure of the native browser queue gets its own
/// wording so they can be told apart at a glance.
String describeFlowOutcome({
  required String action,
  Object? result,
  Object? error,
}) {
  if (error != null) {
    return switch (error) {
      OidcFlowTimeoutException(:final timeout) =>
        '$action: timed out (OidcFlowTimeoutException'
            '${timeout == null ? '' : ', after ${timeout.inSeconds}s'})',
      OidcInteractionInProgressException(:final blockingOwnerId) =>
        '$action: another flow holds the browser '
            '(OidcInteractionInProgressException, blocked by '
            '${blockingOwnerId ?? 'an anonymous flow'})',
      OidcInteractionSupersededException(:final supersedingOwnerId) =>
        '$action: taken over by ${supersedingOwnerId ?? 'another flow'} '
            '(OidcInteractionSupersededException)',
      OidcSilentSignInUnavailableException() =>
        '$action: no silent sign-in on this platform without a refresh token '
            '(OidcSilentSignInUnavailableException)',
      OidcInteractionRequiredException() =>
        '$action: the provider requires an interactive login '
            '(OidcInteractionRequiredException)',
      final OidcException e => '$action failed: ${e.message}',
      _ => '$action failed: $error',
    };
  }
  return switch (result) {
    final OidcUser user => '$action: signed in as ${user.claims.subject}',
    null when action == 'logout' => '$action: done',
    null => '$action: no result (cancelled or replaced)',
    _ => '$action: $result',
  };
}

/// A short label for a native browser event in the managers page log.
String describeNativeEventForLog(OidcNativeBrowserEvent event) {
  final kind = switch (event) {
    OidcBrowserOpeningEvent() => 'opening',
    OidcBrowserOpenedEvent() => 'opened',
    OidcBrowserRedirectReceivedEvent() => 'redirect',
    OidcBrowserFlowCancelledEvent() => 'cancelled',
    final OidcBrowserFlowFailedEvent e =>
      'failed(${e.error.raw['code'] ?? e.error.kind.name})',
    final OidcBrowserNativeWarningEvent e => 'warning(${e.code})',
  };
  return 'flow ${event.flowId ?? '?'} $kind';
}
