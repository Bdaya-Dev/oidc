// Pure decisions for the multi-manager lifecycle suite
// (../shared_lifecycle_e2e.dart), kept apart from the suite itself so they
// can be unit tested on the VM (test/conformance_lifecycle_test.dart).

import 'dart:convert';

import 'package:oidc/oidc.dart';

import 'browser.dart';

/// The plan and module the lifecycle suite runs its scenarios against.
typedef LifecyclePlan = ({
  String planName,
  String moduleName,
  String? clientAuthType,
  bool logsOut,
});

/// Which conformance plan the lifecycle suite uses on a platform.
///
/// Logging out needs the RP-initiated logout plan, whose modules wait for
/// the end-session request. That plan runs GenerateSessionState on the
/// authorization request, which throws for a redirect URI with no host (see
/// `canGenerateSessionState` in shared_e2e.dart), so on Android, iOS and
/// macOS (private-use scheme redirect, RFC 8252 section 7.1) the suite falls
/// back to the Basic plan's happy-path module and drives logins only. The
/// native logout queue is covered there by the oidc_android/oidc_darwin unit
/// tests instead.
LifecyclePlan lifecyclePlanFor({required bool canGenerateSessionState}) =>
    canGenerateSessionState
    ? (
        planName: 'oidcc-client-rp-initiated-logout-rp-basic',
        moduleName: 'oidcc-client-test-rp-init-logout',
        clientAuthType: 'client_secret_basic',
        logsOut: true,
      )
    : (
        planName: 'oidcc-client-basic-certification-test-plan',
        moduleName: 'oidcc-client-test',
        clientAuthType: null,
        logsOut: false,
      );

/// Platforms whose interactive flows go through the native browser queue
/// (`OidcInteractiveFlowCoordinator`): Custom Tabs on Android and
/// `ASWebAuthenticationSession` on iOS and macOS. Only these emit native
/// browser events and support `cancelInteraction()` / `dispose()` ending a
/// running flow.
const nativeQueuePlatforms = {'android', 'ios', 'macos'};

/// Whether [platform]'s flows go through the native browser queue with
/// [browser] (this run's [conformanceBrowser] by default). macOS leaves the
/// queue when it uses the loopback flow; see [usesLoopbackRedirect].
bool platformHasNativeFlowQueue(
  String platform, {
  ConformanceBrowser? browser,
}) =>
    nativeQueuePlatforms.contains(platform) &&
    !usesLoopbackRedirect(platform, browser: browser ?? conformanceBrowser);

/// Platforms whose interactive flow always waits on a Dart loopback listener
/// (`oidc_desktop`). They end a running flow with `cancelInteraction()` /
/// `dispose()` too, but emit no native browser events. macOS joins them only
/// in the loopback mode; see [usesLoopbackRedirect].
const desktopLoopbackPlatforms = {'linux', 'windows'};

/// Whether `cancelInteraction()` / `dispose()` end a running interactive flow
/// with `null` on [platform]: the native browser queue, the loopback listener
/// and the web (which closes the popup, tab or iframe) all do.
bool platformCancelsRunningFlow(
  String platform, {
  ConformanceBrowser? browser,
}) =>
    platformHasNativeFlowQueue(platform, browser: browser) ||
    usesLoopbackRedirect(platform, browser: browser ?? conformanceBrowser) ||
    platform == 'Web';

/// Whether [error] is the distinct timeout `flowTimeoutSeconds` must produce:
/// an [OidcFlowTimeoutException], never a `null` result (which means the user
/// closed the browser) and never some other exception.
bool isDistinctFlowTimeout(Object? error) => error is OidcFlowTimeoutException;

/// Whether `signInSilent()` must fail without opening a browser on this
/// platform when there is no refresh token. The web probes the OP with a
/// hidden iframe instead.
bool silentSignInMustOpenNoBrowser({required bool isWeb}) => !isWeb;

/// Whether two managers' native browser events stayed apart: each manager saw
/// events of at least one flow, and no flow id reached both.
bool nativeEventsStayedPerManager(Set<String> a, Set<String> b) =>
    a.isNotEmpty && b.isNotEmpty && a.intersection(b).isEmpty;

/// One scenario's outcome, for the summary the suite prints and asserts.
final class LifecycleOutcome {
  ///
  const LifecycleOutcome.passed(this.name, [this.detail = ''])
    : passed = true,
      skipped = false;

  ///
  const LifecycleOutcome.failed(this.name, this.detail)
    : passed = false,
      skipped = false;

  ///
  const LifecycleOutcome.skipped(this.name, this.detail)
    : passed = true,
      skipped = true;

  /// The scenario.
  final String name;

  /// Why it failed or was skipped, or what it observed.
  final String detail;

  /// Whether it passed (a skipped scenario counts as passed).
  final bool passed;

  /// Whether it did not run on this platform.
  final bool skipped;

  @override
  String toString() =>
      '${skipped ? 'SKIP' : (passed ? 'PASS' : 'FAIL')} $name'
      '${detail.isEmpty ? '' : ': $detail'}';
}

/// The prefix of a structured harness event line, `<marker> <json>`, one
/// event per line. The schema is `oidc.e2e_event/1`.
const lifecycleEventMarker = 'OIDC_E2E_EVENT';

String _nativeEventName(OidcNativeBrowserEvent e) => switch (e) {
  OidcBrowserOpeningEvent() => 'opening',
  OidcBrowserOpenedEvent() => 'opened',
  OidcBrowserRedirectReceivedEvent() => 'redirectReceived',
  OidcBrowserFlowCancelledEvent() => 'cancelled',
  OidcBrowserFlowFailedEvent() => 'failed',
  OidcBrowserNativeWarningEvent() => 'warning',
};

/// What distinguishes one event of a kind from another: a warning's code
/// (for example `deferredCancelExpired` or `settleCapReached` from the iOS
/// coordinator) or a failure's native error code.
String? _nativeEventDetail(OidcNativeBrowserEvent e) => switch (e) {
  OidcBrowserNativeWarningEvent(:final code) => code,
  OidcBrowserFlowFailedEvent(:final error) =>
    error.raw['code']?.toString() ?? error.kind.name,
  _ => null,
};

/// The structured line the lifecycle suite prints for every native browser
/// event, so a failed scenario's log shows what the platform's flow queue
/// did. One short line: the iOS unified log keeps a message only up to about
/// 1 KB.
String lifecycleNativeEventLine(
  OidcNativeBrowserEvent e, {
  required String scenario,
}) {
  final detail = _nativeEventDetail(e);
  return '$lifecycleEventMarker ${jsonEncode({'schema': 'oidc.e2e_event/1', 'type': 'native_browser_event', 'scenario': scenario, 'event': _nativeEventName(e), 'flow_id': e.flowId, 'owner_id': e.ownerId, 'at_ms': e.at.millisecondsSinceEpoch, if (e is OidcBrowserNativeWarningEvent) 'code': detail, if (e is OidcBrowserFlowFailedEvent) 'error': detail, if (e is OidcBrowserOpenedEvent) 'session_type': e.sessionType.name})}';
}

/// The native events of one scenario in order, for its failure message:
/// `+<ms since the scenario's first event> <event>[:<code>]#<flow>`. Only the
/// last [keep] events are listed, after a note of how many earlier ones were
/// dropped.
String lifecycleNativeEventTrace(
  List<OidcNativeBrowserEvent> events, {
  int keep = 50,
}) {
  if (events.isEmpty) return 'no native browser events';
  final dropped = events.length > keep ? events.length - keep : 0;
  final kept = events.sublist(dropped);
  final start = events.first.at;
  final trace = kept
      .map((e) {
        final ms = e.at.difference(start).inMilliseconds;
        final detail = _nativeEventDetail(e);
        return '+${ms}ms ${_nativeEventName(e)}'
            '${detail == null ? '' : ':$detail'}#${e.flowId ?? '?'}';
      })
      .join(', ');
  return dropped == 0 ? trace : '($dropped earlier events dropped) $trace';
}

/// A failed scenario's message: its native event trace first, then [detail].
/// The detail can end in a long stack trace, and a truncated log or xcresult
/// message must not lose the trace behind it.
String lifecycleFailureDetail(
  String detail,
  List<OidcNativeBrowserEvent> events,
) => 'native events: ${lifecycleNativeEventTrace(events)}\n$detail';
