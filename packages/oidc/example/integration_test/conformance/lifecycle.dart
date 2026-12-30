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
/// `canGenerateSessionState` in shared_e2e.dart). The lifecycle suite
/// registers `getPlatformRedirectUri(needsSessionState: true)`, which has a
/// host on every platform the harness runs on, so this falls back to the
/// Basic plan's happy-path module (logins only) only for a platform that
/// still has none.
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

/// The lifecycle scenarios' names, shared by the suite and its expected lists.
abstract final class LifecycleScenario {
  static const backToBack = 'two managers back to back';
  static const concurrent = 'two managers concurrently';
  static const logoutThree = 'Future.wait logout of three managers';
  static const flowTimeout = 'flowTimeoutSeconds is a distinct error';
  static const silentNoRefresh = 'signInSilent without a refresh token';
  static const cancelMidFlow = 'cancelInteraction() mid-flow';
  static const disposeMidFlow =
      'dispose() mid-flow, then another manager signs in';
  static const refusedKeyUrl = 'a start-up with a refused key URL';
  static const handOver = 'cancelInteraction() hands over to a queued flow';
  static const cancelBeforeSheet = 'cancel before the sheet waits for it';
  static const unseenSheet = 'a flow that ends with its sheet unseen';

  /// Only the web runs this one, where the store converts the tokens in place.
  static const updateSignedIn = 'an update of the app keeps the user signed in';

  /// Only Android runs these three: nowhere else does a redirect outlive the
  /// app. The web's counterpart of [interruptedFailed], a failed return in the
  /// same tab, needs a page load, which ends the test; tool/web_same_tab has it.
  static const interruptedInit = 'an interrupted sign-in is finished by init()';
  static const interruptedAfterInit =
      'an interrupted sign-in is finished when its redirect comes after init()';
  static const interruptedFailed =
      'an interrupted sign-in that fails leaves the earlier session';

  /// Only Android has a tab that ends without telling the app.
  static const closeRestartedTab =
      'closing the tab of a sign-in started right after a cancel returns null';

  /// Only Android has a tab that covers part of the app.
  static const closePartialTab = 'closing a partial Custom Tab ends the call';

  /// Only the web runs these two: the app itself serves their sign-in page.
  static const cancelledAtProvider =
      'a Cancel at the provider leaves nothing for the next start';
  static const newerSignIn =
      'a sign-in that works ends an older one that is open in a popup';

  /// Only the web has a page that the provider can load to sign the user out.
  static const loggedOutWhileClosed =
      'a logout by the provider while the app is closed ends the session';

  /// Only [accountSwitchPlatforms] run this one.
  static const accountSwitch = 'signing in to another account';

  /// The web runs [cancelMidFlow], [disposeMidFlow] and [cancelledAtProvider]
  /// again in a popup.
  static String popup(String name) => '$name (popup)';
}

/// The platforms that run [LifecycleScenario.accountSwitch]: one for each way
/// to sign in and to store the session. The switch itself is in oidc_core.
const accountSwitchPlatforms = {'android', 'linux', 'Web'};

/// The platforms that run the lifecycle test, as `getPlatformName` names
/// them.
const lifecyclePlatforms = [
  'ios',
  'android',
  'macos',
  'linux',
  'windows',
  'Web',
];

/// The scenarios the lifecycle test runs on a platform with [browser], and
/// the ones it may skip there, with why. Null for a platform with no list.
///
/// This is the policy, written out rather than derived from the scenarios'
/// own skip conditions: a scenario that starts skipping where it should run,
/// or one that is deleted, fails the test instead of passing quietly. macOS
/// with the CI-owned browser signs in through the loopback listener, so it
/// gets the linux and windows list.
({List<String> scenarios, Map<String, String> allowedSkips})?
lifecycleExpectedFor(
  String platform, {
  ConformanceBrowser browser = ConformanceBrowser.native,
}) {
  const sheetsOnlyIos = 'only iOS observes sheets';
  const noQueue =
      'only the native browser queue has a flow waiting behind '
      'another';
  const common = [
    LifecycleScenario.backToBack,
    LifecycleScenario.concurrent,
    LifecycleScenario.logoutThree,
    LifecycleScenario.flowTimeout,
    LifecycleScenario.silentNoRefresh,
    LifecycleScenario.cancelMidFlow,
    LifecycleScenario.disposeMidFlow,
    LifecycleScenario.refusedKeyUrl,
  ];
  const tail = [
    LifecycleScenario.handOver,
    LifecycleScenario.cancelBeforeSheet,
    LifecycleScenario.unseenSheet,
  ];
  if (usesLoopbackRedirect(platform, browser: browser)) {
    return (
      scenarios: [
        ...common,
        ...tail,
        if (accountSwitchPlatforms.contains(platform))
          LifecycleScenario.accountSwitch,
      ],
      allowedSkips: const {
        LifecycleScenario.handOver: noQueue,
        LifecycleScenario.cancelBeforeSheet: sheetsOnlyIos,
        LifecycleScenario.unseenSheet: sheetsOnlyIos,
      },
    );
  }
  switch (platform) {
    case 'ios':
      return (scenarios: const [...common, ...tail], allowedSkips: const {});
    case 'android' || 'macos':
      return (
        scenarios: [
          ...common,
          ...tail,
          if (platform == 'android') ...[
            LifecycleScenario.interruptedInit,
            LifecycleScenario.interruptedAfterInit,
            LifecycleScenario.closeRestartedTab,
            LifecycleScenario.closePartialTab,
            LifecycleScenario.interruptedFailed,
            LifecycleScenario.accountSwitch,
          ],
        ],
        allowedSkips: const {
          LifecycleScenario.cancelBeforeSheet: sheetsOnlyIos,
          LifecycleScenario.unseenSheet: sheetsOnlyIos,
        },
      );
    case 'Web':
      return (
        scenarios: [
          ...common,
          LifecycleScenario.updateSignedIn,
          LifecycleScenario.popup(LifecycleScenario.cancelMidFlow),
          LifecycleScenario.popup(LifecycleScenario.disposeMidFlow),
          ...tail,
          LifecycleScenario.cancelledAtProvider,
          LifecycleScenario.popup(LifecycleScenario.cancelledAtProvider),
          LifecycleScenario.newerSignIn,
          LifecycleScenario.loggedOutWhileClosed,
          LifecycleScenario.accountSwitch,
        ],
        allowedSkips: const {
          LifecycleScenario.silentNoRefresh:
              'the web renews with a hidden iframe instead',
          LifecycleScenario.handOver: noQueue,
          LifecycleScenario.cancelBeforeSheet: sheetsOnlyIos,
          LifecycleScenario.unseenSheet: sheetsOnlyIos,
        },
      );
  }
  return null;
}

/// What is wrong with [outcomes] against [lifecycleExpectedFor]: a scenario
/// that did not run, ran more than once, is not in the list, or skipped
/// where it must run. A failed scenario is left to the failure check. An
/// empty list means the run matches.
List<String> lifecycleOutcomeProblems(
  String platform,
  List<LifecycleOutcome> outcomes, {
  ConformanceBrowser browser = ConformanceBrowser.native,
}) {
  final expected = lifecycleExpectedFor(platform, browser: browser);
  if (expected == null) {
    return ['no lifecycle scenario list for $platform'];
  }
  final problems = <String>[];
  final counts = <String, int>{};
  for (final o in outcomes) {
    counts[o.name] = (counts[o.name] ?? 0) + 1;
  }
  for (final MapEntry(key: name, value: n) in counts.entries) {
    if (n > 1) {
      problems.add('"$name" ran $n times on $platform');
    }
  }
  for (final name in expected.scenarios) {
    if (!counts.containsKey(name)) {
      problems.add('"$name" did not run on $platform');
    }
  }
  for (final name in counts.keys) {
    if (!expected.scenarios.contains(name)) {
      problems.add('"$name" ran on $platform but is not in its list');
    }
  }
  for (final o in outcomes) {
    if (o.skipped && !expected.allowedSkips.containsKey(o.name)) {
      problems.add(
        '"${o.name}" skipped on $platform, where it must run: ${o.detail}',
      );
    }
  }
  return problems;
}

/// The oidc.e2e_event/1 records for one lifecycle run: one
/// `lifecycle_outcomes` record per scenario that ran (its name, status and
/// the first line of its detail, at most [maxDetail] characters), then one
/// `lifecycle_check` record with the verdict of [lifecycleOutcomeProblems].
/// The problem texts stay out of the records, so each printed line stays
/// short: platform logs cut long lines, and a cut marker line fails the job.
/// The check record names [browser] as `native` or `devtools`, and says how
/// many scenarios ran again after a stalled sign-out ([signOutRepeats]);
/// tool/conformance_reruns.dart holds that against the records of the repeats.
List<Map<String, Object?>> lifecycleRecords(
  String platform,
  List<LifecycleOutcome> outcomes, {
  int signOutRepeats = 0,
  ConformanceBrowser browser = ConformanceBrowser.native,
}) {
  final expected = lifecycleExpectedFor(platform, browser: browser);
  Map<String, Object?> record(String type, Map<String, Object?> fields) => {
    'schema': 'oidc.e2e_event/1',
    'type': type,
    'platform': platform,
    ...fields,
  };
  String firstLine(String text) {
    final line = text.split('\n').first;
    return line.length <= maxDetail ? line : line.substring(0, maxDetail);
  }

  return [
    for (final o in outcomes)
      record('lifecycle_outcomes', {
        'name': o.name,
        'status': o.skipped ? 'skipped' : (o.passed ? 'passed' : 'failed'),
        'detail': firstLine(o.detail),
      }),
    record('lifecycle_check', {
      'browser': browser.usesDevtools ? 'devtools' : 'native',
      'expected': expected?.scenarios.length ?? 0,
      'ran': outcomes.length,
      'problems': lifecycleOutcomeProblems(
        platform,
        outcomes,
        browser: browser,
      ).length,
      'sign_out_repeats': signOutRepeats,
      'stale_allowed_skips': [
        for (final o in outcomes)
          if (!o.skipped &&
              (expected?.allowedSkips.containsKey(o.name) ?? false))
            o.name,
      ],
    }),
  ];
}

/// The longest detail a `lifecycle_outcomes` record carries.
const maxDetail = 200;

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

/// The structured line for one native browser event. The lifecycle suite
/// prints them for a scenario that failed or left a run open, so its log
/// shows what the platform's flow queue did. One short line: the iOS unified log keeps a message only up to about
/// 1 KB.
String lifecycleNativeEventLine(
  OidcNativeBrowserEvent e, {
  required String scenario,
}) {
  final detail = _nativeEventDetail(e);
  return '$lifecycleEventMarker ${jsonEncode({'schema': 'oidc.e2e_event/1', 'type': 'native_browser_event', 'scenario': scenario, 'event': _nativeEventName(e), 'flow_id': e.flowId, 'owner_id': e.ownerId, 'at_ms': e.at.millisecondsSinceEpoch, if (e is OidcBrowserNativeWarningEvent) 'code': detail, if (e is OidcBrowserFlowFailedEvent) 'error': detail, if (e is OidcBrowserOpenedEvent) 'session_type': e.sessionType.name})}';
}

/// The structured line for a failed sign-in: whether its authorization
/// request reached the conformance instance, null when that could not be
/// read.
Map<String, Object?> lifecycleSuiteRequestRecord({
  required String scenario,
  required bool? reached,
}) => {
  'schema': 'oidc.e2e_event/1',
  'type': 'sign_in_reached_suite',
  'scenario': scenario,
  'reached_suite': reached,
};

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

/// A failed scenario's message: the first line of [detail], which says why it
/// failed and is what its `lifecycle_outcomes` record keeps, then its native
/// event trace, then the rest. The detail can end in a long stack trace, and a
/// truncated log or xcresult message must not lose the trace behind it.
String lifecycleFailureDetail(
  String detail,
  List<OidcNativeBrowserEvent> events,
) {
  final [reason, ...rest] = detail.split('\n');
  return [
    reason,
    'native events: ${lifecycleNativeEventTrace(events)}',
    ...rest,
  ].join('\n');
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

/// How B's sign-in ended in one run of L9 or L10. [bReachedSuite] is whether
/// B's authorization request reached the suite, null when that wasn't read.
///
/// `b_needs_launch_proof` is true when B timed out although the plugin did its
/// part: A's sheet was gone before B opened, no late sheet showed, B's own
/// sheet was up before B's flow timeout, and the page in it never sent its
/// request. The app can't see whether the simulator had a web process for that
/// page, so the run is left to tool/ios_sheet_runs.dart, which reads it from
/// the simulator's log and fails the job when a missing web process isn't the
/// reason.
Map<String, Object?> _bOutcome(
  List<Map<String, Object?>> trace, {
  required String? aFlow,
  required String? bFlow,
  required bool bSignedIn,
  required bool? bReachedSuite,
}) {
  int indexOf(String type, String? flow) =>
      trace.indexWhere((e) => e['type'] == type && e['flowId'] == flow);
  final settled = _warnings(trace, 'settled', flow: aFlow).firstOrNull;
  final openedAt = bFlow == null ? -1 : indexOf('opened', bFlow);
  final timeoutAt = bFlow == null ? -1 : indexOf('timeout', bFlow);
  final seen = bFlow == null
      ? null
      : _warnings(trace, 'sheetSeen', flow: bFlow).firstOrNull;
  return {
    'b_opened_at_ms': openedAt == -1 ? null : _ms(trace[openedAt]),
    'b_timed_out_at_ms': timeoutAt == -1 ? null : _ms(trace[timeoutAt]),
    'b_reached_suite': bReachedSuite,
    'b_needs_launch_proof':
        !bSignedIn &&
        bReachedSuite == false &&
        timeoutAt != -1 &&
        settled != null &&
        settled['capped'] == false &&
        trace.indexOf(settled) < openedAt &&
        _warnings(trace, 'staleSheetSeen').isEmpty &&
        seen != null &&
        trace.indexOf(seen) < timeoutAt,
  };
}

/// What L9 or L10 requires across its runs, given their summaries: at most one
/// is left to the simulator's launch log. More would leave the scenario with
/// too few sign-ins of B to show anything.
List<String> launchProofProblems(List<Map<String, Object?>> summaries) {
  final open = summaries.where((s) => s['b_needs_launch_proof'] == true).length;
  if (open <= 1) return const [];
  final problem =
      "B's page never loaded in $open of ${summaries.length} runs, more than "
      'the 1 a stalled simulator may cost';
  return [problem];
}

/// The `OIDC_E2E_EVENT` record of run [run] of [of] of L9 or L10, which
/// tool/ios_sheet_runs.dart reads. [recordedAt] is when the record is printed:
/// the tool compares it with the log line's own time to learn the log's zone.
Map<String, Object?> sheetRunRecord({
  required String type,
  required int run,
  required int of,
  required DateTime recordedAt,
  required Map<String, Object?> summary,
}) => {
  'schema': 'oidc.e2e_event/1',
  'type': type,
  'run': 'run $run',
  'of': of,
  'recorded_at_ms': recordedAt.millisecondsSinceEpoch,
  ...summary,
};

/// One run of L9 (#518), from its ordered native event records: manager A
/// is cancelled right after its browser opened, before its sheet is on
/// screen, and manager B signs in straight after. Times are milliseconds after
/// A's cancel request (`cancelDeferred`), except `b_wait_ms`, which runs from
/// B's `opening` to B's `opened`. [presentedAfter] is how many controllers
/// were still presented once B finished.
Map<String, Object?> cancelBeforeSheetSummary(
  List<Map<String, Object?>> trace, {
  required bool bSignedIn,
  required int bMs,
  required int presentedAfter,
  String? bError,
  bool? bReachedSuite,
}) {
  Map<String, Object?>? first(String type, String? flow) =>
      trace.where((e) => e['type'] == type && e['flowId'] == flow).firstOrNull;
  int indexOf(String type, String? flow, [String? code]) => trace.indexWhere(
    (e) =>
        e['type'] == type &&
        e['flowId'] == flow &&
        (code == null || e['code'] == code),
  );
  final aFlow = trace
      .where((e) => e['type'] == 'opened')
      .map((e) => e['flowId'] as String?)
      .firstOrNull;
  final requested = _warnings(trace, 'cancelDeferred', flow: aFlow).firstOrNull;
  final t0 = _ms(requested);
  int? rel(Map<String, Object?>? e) {
    final t = _ms(e);
    return t == null || t0 == null ? null : t - t0;
  }

  final settled = _warnings(trace, 'settled', flow: aFlow).firstOrNull;
  final bOpened = trace
      .where((e) => e['type'] == 'opened' && e['flowId'] != aFlow)
      .firstOrNull;
  final bFlow = bOpened?['flowId'] as String?;
  final bOpenedMs = _ms(bOpened);
  final bOpeningMs = _ms(first('opening', bFlow));
  final settledAt = indexOf('warning', aFlow, 'settled');
  final bOpenedAt = indexOf('opened', bFlow);
  return {
    'a_flow': aFlow,
    'b_flow': bFlow,
    'cancel_deferred': requested != null,
    'a_sheet_seen_ms': rel(
      _warnings(trace, 'sheetSeen', flow: aFlow).firstOrNull,
    ),
    'a_cancelled_ms': rel(first('cancelled', aFlow)),
    'a_wait_timed_out': _warnings(
      trace,
      'deferredCancelTimedOut',
      flow: aFlow,
    ).isNotEmpty,
    'a_settle_ms': settled?['waitedMs'],
    'a_settle_capped': settled?['capped'],
    'stale_sheets': _warnings(trace, 'staleSheetSeen').length,
    'b_started_after_a_settled': bFlow == null
        ? null
        : settledAt != -1 && settledAt < bOpenedAt,
    'b_wait_ms': bOpenedMs == null || bOpeningMs == null
        ? null
        : bOpenedMs - bOpeningMs,
    'b_signed_in': bSignedIn,
    'b_ms': bMs,
    'b_error': bError,
    ..._bOutcome(
      trace,
      aFlow: aFlow,
      bFlow: bFlow,
      bSignedIn: bSignedIn,
      bReachedSuite: bReachedSuite,
    ),
    'presented_after': presentedAfter,
  };
}

/// What L9 requires of one run, given its [cancelBeforeSheetSummary]: a
/// cancel that came before A's sheet waited for the sheet and then cancelled
/// it, A's flow settled before B started, B signed in (or timed out under its
/// own sheet, see [launchProofProblems]), and nothing was left on screen. An
/// empty list means the run passed.
List<String> cancelBeforeSheetProblems(Map<String, Object?> s) {
  final problems = <String>[];
  if (s['a_flow'] == null) {
    problems.add("A's browser never opened");
    return problems;
  }
  if (s['cancel_deferred'] == true) {
    final seen = s['a_sheet_seen_ms'] as int?;
    final cancelled = s['a_cancelled_ms'] as int?;
    if (seen == null) {
      problems.add("A's sheet never showed after the cancel request");
    } else if (cancelled == null || cancelled < seen) {
      problems.add("A's session was cancelled before its sheet showed");
    }
  }
  if (s['a_wait_timed_out'] == true) {
    problems.add("the cancel gave up waiting for A's sheet");
  }
  if (s['a_settle_ms'] == null) problems.add('A never settled');
  if ((s['stale_sheets'] as int? ?? 0) > 0) {
    problems.add('a late sheet showed after its flow had ended');
  }
  if (s['b_flow'] == null) {
    problems.add("B's browser never opened");
  } else if (s['b_started_after_a_settled'] != true) {
    problems.add('B started before A settled');
  }
  if (s['b_signed_in'] != true && s['b_needs_launch_proof'] != true) {
    problems.add('B did not sign in (${s['b_error']})');
  }
  final left = s['presented_after'] as int? ?? 0;
  if (left != 0) {
    problems.add('$left controllers were still presented after B finished');
  }
  return problems;
}

/// One run of L10, from its ordered native event records: manager A's
/// sheet is hidden from the presence poll (a debug-only hook), so A's short
/// flow timeout fires while the sheet is up but unseen; then manager B signs
/// in. [presentedAfter] is how many controllers were still presented once B
/// finished.
Map<String, Object?> sheetSeenAtRetireSummary(
  List<Map<String, Object?>> trace, {
  required bool aTimedOut,
  required bool bSignedIn,
  required int presentedAfter,
  String? bError,
  bool? bReachedSuite,
}) {
  final aFlow = trace
      .where((e) => e['type'] == 'opened')
      .map((e) => e['flowId'] as String?)
      .firstOrNull;
  final bFlow = trace
      .where((e) => e['type'] == 'opened' && e['flowId'] != aFlow)
      .map((e) => e['flowId'] as String?)
      .firstOrNull;
  final timeoutAt = trace.indexWhere(
    (e) => e['type'] == 'timeout' && e['flowId'] == aFlow,
  );
  final aSeen = _warnings(trace, 'sheetSeen', flow: aFlow).toList();
  final atRetire = aSeen.where((e) => e['via'] == 'retire').firstOrNull;
  final bSeen = bFlow == null
      ? const <Map<String, Object?>>[]
      : _warnings(trace, 'sheetSeen', flow: bFlow).toList();
  return {
    'a_sheet_class': (atRetire ?? aSeen.firstOrNull)?['class'],
    'b_sheet_class': bSeen.firstOrNull?['class'],
    'a_flow': aFlow,
    'b_flow': bFlow,
    'a_flow_timeout_event': timeoutAt != -1,
    // Before the timeout only the presence poll can report A's sheet.
    'a_seen_by_poll': aSeen.any(
      (e) => timeoutAt == -1 || trace.indexOf(e) < timeoutAt,
    ),
    'a_seen_at_retire': atRetire != null,
    'a_seen_at_retire_after_timeout':
        atRetire != null &&
        timeoutAt != -1 &&
        trace.indexOf(atRetire) > timeoutAt,
    'stale_sheets': _warnings(trace, 'staleSheetSeen').length,
    'b_sheet_seen': bSeen.isNotEmpty,
    'a_timed_out': aTimedOut,
    'b_signed_in': bSignedIn,
    'b_error': bError,
    ..._bOutcome(
      trace,
      aFlow: aFlow,
      bFlow: bFlow,
      bSignedIn: bSignedIn,
      bReachedSuite: bReachedSuite,
    ),
    'presented_after': presentedAfter,
  };
}

/// What L10 requires of one run, given its [sheetSeenAtRetireSummary]: the
/// poll never saw A's sheet, A's flow timeout fired, the extra look when A
/// retired saw the sheet, no sheet was taken for a stale one, B's sheet
/// counted as B's, B signed in (or timed out under its own sheet, see
/// [launchProofProblems]), and nothing was left on screen. An empty list means
/// the run passed.
List<String> sheetSeenAtRetireProblems(Map<String, Object?> s) {
  final problems = <String>[];
  if (s['a_flow'] == null) {
    problems.add("A's browser never opened");
    return problems;
  }
  if (s['a_seen_by_poll'] == true) {
    problems.add("the poll saw A's sheet: the hook did not hide it");
  }
  if (s['a_flow_timeout_event'] != true || s['a_timed_out'] != true) {
    problems.add("A's flow timeout did not end A");
  }
  if (s['a_seen_at_retire_after_timeout'] != true) {
    problems.add("the extra look when A retired did not see A's sheet");
  }
  if ((s['stale_sheets'] as int? ?? 0) > 0) {
    problems.add('a sheet was taken for a stale one');
  }
  if (s['b_flow'] == null) {
    problems.add("B's browser never opened");
  } else if (s['b_sheet_seen'] != true) {
    problems.add("B's sheet was not counted as B's");
  } else if (s['a_sheet_class'] == null) {
    problems.add(
      "the class of A's sheet is unknown, so B's can't be compared with it",
    );
  } else if (s['b_sheet_class'] != s['a_sheet_class']) {
    // Both flows show the same kind of sheet. A different class means B's
    // poll took a child controller, because B's own sheet was claimed.
    problems.add(
      "B's sheet was a ${s['b_sheet_class']}, not the "
      '${s['a_sheet_class']} A showed',
    );
  }
  if (s['b_signed_in'] != true && s['b_needs_launch_proof'] != true) {
    problems.add('B did not sign in (${s['b_error']})');
  }
  final left = s['presented_after'] as int? ?? 0;
  if (left != 0) {
    problems.add('$left controllers were still presented after B finished');
  }
  return problems;
}

/// One ordered, human-readable line per native event record, with times
/// relative to the first record.
List<String> coordinatorTraceText(List<Map<String, Object?>> trace) {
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
      'class',
      'via',
      'activeFlowId',
      'waitedMs',
      'capped',
      'afterSeconds',
    ])
      if (e[key] != null) '$key=${e[key]}',
  ];
  return parts.isEmpty ? '' : '(${parts.join(' ')})';
}
