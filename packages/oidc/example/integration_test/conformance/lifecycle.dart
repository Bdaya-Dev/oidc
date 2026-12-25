// Pure decisions for the multi-manager lifecycle suite
// (../shared_lifecycle_e2e.dart), kept apart from the suite itself so they
// can be unit tested on the VM (test/conformance_lifecycle_test.dart).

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

/// Native event records (the debug hook's `takeCoordinatorTrace`) whose
/// warning code is [code], optionally for [flow].
Iterable<Map<String, Object?>> _warnings(
  List<Map<String, Object?>> trace,
  String code, {
  String? flow,
}) => trace.where(
  (e) =>
      e['type'] == 'warning' &&
      e['code'] == code &&
      (flow == null || e['flowId'] == flow),
);

int? _ms(Map<String, Object?>? e) => (e?['timestampMs'] as num?)?.toInt();

/// The #518 late-sheet measurement of one run, from the ordered native event
/// records. Times are milliseconds after A's `cancelled` event. [bSignedIn]
/// is null when the run started no second flow.
Map<String, Object?> lateSheetRunSummary(
  List<Map<String, Object?>> trace, {
  bool? bSignedIn,
  int? bMs,
  String? bError,
}) {
  final aFlow = _warnings(
    trace,
    'deferredCancelExpired',
  ).map((e) => e['flowId'] as String?).firstOrNull;
  final cancelledAt = trace.indexWhere(
    (e) => e['type'] == 'cancelled' && e['flowId'] == aFlow,
  );
  final t0 = cancelledAt == -1 ? null : _ms(trace[cancelledAt]);
  int? rel(Map<String, Object?>? e) {
    final t = _ms(e);
    return t == null || t0 == null ? null : t - t0;
  }

  final settledAt = trace.indexWhere(
    (e) =>
        e['type'] == 'warning' &&
        e['code'] == 'settled' &&
        e['flowId'] == aFlow,
  );
  final bOpenedAt = trace.indexWhere(
    (e) => e['type'] == 'opened' && e['flowId'] != aFlow,
  );
  final bFlow = bOpenedAt == -1 ? null : trace[bOpenedAt]['flowId'] as String?;
  final aDone = _warnings(trace, 'sessionCompleted', flow: aFlow).firstOrNull;
  final late = _warnings(trace, 'lateSheetSeen', flow: aFlow).firstOrNull;
  final gone = _warnings(trace, 'lateSheetGone', flow: aFlow).firstOrNull;
  final still = _warnings(
    trace,
    'lateSheetStillPresent',
    flow: aFlow,
  ).firstOrNull;
  final none = _warnings(trace, 'noLateSheet', flow: aFlow).firstOrNull;
  final bSheet = bFlow == null
      ? null
      : _warnings(trace, 'sheetSeen', flow: bFlow).firstOrNull;
  final bDone = bFlow == null
      ? null
      : _warnings(trace, 'sessionCompleted', flow: bFlow).firstOrNull;
  final cleanup = trace
      .where((e) => e['type'] == 'cleanup' && e['flowId'] == aFlow)
      .firstOrNull;
  final aDoneMs = rel(aDone);
  final lateMs = rel(late);
  final cleanupMs = rel(cleanup);
  return {
    'a_flow': aFlow,
    'b_flow': bFlow,
    'b_started_after_a_settled': bFlow == null
        ? null
        : settledAt != -1 && settledAt < bOpenedAt,
    'a_completion_ms': aDoneMs,
    'a_completion_state': aDone?['flowState'],
    'a_completion_outcome': aDone?['outcome'],
    'a_completion_code': aDone?['nativeCode'],
    'late_sheet_ms': lateMs,
    'late_sheet_id': late?['sheet'],
    'late_sheet_active_flow': late?['activeFlowId'],
    'completion_before_late_sheet': aDoneMs == null || lateMs == null
        ? null
        : aDoneMs < lateMs,
    'completion_after_cleanup': aDoneMs == null || cleanupMs == null
        ? null
        : aDoneMs >= cleanupMs,
    'cleanup_ms': cleanupMs,
    'recancelled': _warnings(trace, 'recancelled', flow: aFlow).isNotEmpty,
    'sheet_result': gone != null
        ? 'gone'
        : still != null
        ? 'stillPresent'
        : none != null
        ? 'none'
        : 'unresolved',
    'gone_after_recancel_ms': gone?['sinceRecancelMs'],
    'gone_after_seen_ms': gone?['sinceSeenMs'],
    'still_present_after_ms':
        still?['sinceRecancelMs'] ?? still?['sinceSeenMs'],
    'b_sheet_seen_ms': rel(bSheet),
    'b_completion_ms': rel(bDone),
    'b_completion_outcome': bDone?['outcome'],
    'b_signed_in': bSignedIn,
    'b_ms': bMs,
    'b_error': bError,
  };
}

/// Option (c) of #518, as it would ship, for one run: A's cancel waits with
/// no cap until A's sheet is seen, then cancel() runs on the presented sheet.
/// Times are milliseconds after the cancel was requested (`cancelDeferred`),
/// except `b_wait_ms`, which runs from B's request to B's `opened`.
Map<String, Object?> deferredCancelRunSummary(
  List<Map<String, Object?>> trace, {
  bool? bSignedIn,
  int? bMs,
  String? bError,
}) {
  final requested = _warnings(trace, 'cancelDeferred').firstOrNull;
  final aFlow = requested?['flowId'] as String?;
  final t0 = _ms(requested);
  int? rel(Map<String, Object?>? e) {
    final t = _ms(e);
    return t == null || t0 == null ? null : t - t0;
  }

  Map<String, Object?>? first(String type, String? flow) =>
      trace.where((e) => e['type'] == type && e['flowId'] == flow).firstOrNull;
  final settled = _warnings(trace, 'settled', flow: aFlow).firstOrNull;
  final bOpened = trace
      .where((e) => e['type'] == 'opened' && e['flowId'] != aFlow)
      .firstOrNull;
  final bFlow = bOpened?['flowId'] as String?;
  final bOpening = first('opening', bFlow);
  final bOpenedMs = _ms(bOpened);
  final bOpeningMs = _ms(bOpening);
  final cleanup = first('cleanup', aFlow);
  return {
    'a_flow': aFlow,
    'b_flow': bFlow,
    'a_sheet_seen_ms': rel(
      _warnings(trace, 'sheetSeen', flow: aFlow).firstOrNull,
    ),
    'a_cancelled_ms': rel(first('cancelled', aFlow)),
    'a_timed_out': first('timeout', aFlow) != null,
    'a_settle_ms': settled?['waitedMs'],
    'a_settle_capped': settled?['capped'],
    'a_settled_ms': rel(settled),
    'a_completion_ms': rel(
      _warnings(trace, 'sessionCompleted', flow: aFlow).firstOrNull,
    ),
    'b_wait_ms': bOpenedMs == null || bOpeningMs == null
        ? null
        : bOpenedMs - bOpeningMs,
    'b_sheet_seen_ms': rel(
      bFlow == null
          ? null
          : _warnings(trace, 'sheetSeen', flow: bFlow).firstOrNull,
    ),
    'presented_at_cleanup': cleanup?['before'],
    'b_signed_in': bSignedIn,
    'b_ms': bMs,
    'b_error': bError,
  };
}

/// One ordered, human-readable line per native event record, with times
/// relative to the first record.
List<String> lateSheetTraceText(List<Map<String, Object?>> trace) {
  final start = trace.isEmpty ? 0 : _ms(trace.first) ?? 0;
  return [for (final e in trace) _traceLine(e, start)];
}

String _traceLine(Map<String, Object?> e, int start) {
  final what = e['type'] == 'warning' ? e['code'] : e['type'];
  return '+${(_ms(e) ?? start) - start}ms ${e['flowId']}:$what'
      '${_traceDetail(e)}';
}

String _traceDetail(Map<String, Object?> e) {
  final parts = <String>[
    for (final key in const [
      'sheets',
      'sheet',
      'flowState',
      'outcome',
      'nativeCode',
      'activeFlowId',
      'sinceRecancelMs',
      'sinceSeenMs',
      'afterMs',
      'waitedMs',
      'before',
      'after',
      'ms',
    ])
      if (e[key] != null) '$key=${e[key]}',
  ];
  return parts.isEmpty ? '' : '(${parts.join(' ')})';
}
