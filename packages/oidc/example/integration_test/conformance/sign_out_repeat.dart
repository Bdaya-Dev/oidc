// When a lifecycle scenario whose sign-out timed out may run once more, kept
// apart from the suite (../shared_lifecycle_e2e.dart) so it can be unit tested
// on the VM (test/conformance_sign_out_repeat_test.dart).
//
// The iOS simulator can lose the page in a sign-out sheet: the page's request
// never leaves the device, or its web process is killed before the page's
// script runs. The client then does all it can, waiting out its flow timeout.
// A timeout is still never accepted as a pass, because the sign-out it stands
// for was not shown to work. The scenario runs again from the start instead,
// and only when the conformance suite's own log proves which of the two
// happened.

import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:oidc/oidc.dart';

import 'api.dart';
import 'lifecycle.dart';

/// The most times a scenario runs again after a sign-out that timed out. The
/// repeats of a whole job are limited too: `max_sign_out_repeats_per_job` in
/// tool/conformance_rerun_policy.json.
const maxSignOutRepeats = 1;

/// The proof that lets a scenario run again. See [signOutRepeatReason].
enum SignOutRepeatReason {
  /// No end-session request reached the suite, although the sheet was up and
  /// iOS had been given the right address.
  noRequest('no-request'),

  /// The browser loaded the suite's logout page a second time by itself.
  pageReloaded('page-reloaded');

  const SignOutRepeatReason(this.id);

  /// The name used in the record.
  final String id;
}

/// The browser flow of a sign-out that timed out, in device-clock epoch ms.
typedef TimedOutSignOut = ({int openedAtMs, int gaveUpAtMs});

/// The flow of [ownerId]'s sign-out in [events], the native browser events
/// since that sign-out began. Null unless the client did its whole part:
///   * it opened one browser, so a request that arrives twice did not come
///     from a second sheet;
///   * that browser's sheet was on screen before the timeout, and no late
///     sheet of an earlier flow could have been taken for it;
///   * it waited for all of [flowTimeout] (a second of tolerance) and got no
///     redirect.
TimedOutSignOut? timedOutSignOut(
  Iterable<OidcNativeBrowserEvent> events, {
  required String? ownerId,
  required Duration? flowTimeout,
}) {
  bool isWarning(OidcNativeBrowserEvent e, String code) =>
      e is OidcBrowserNativeWarningEvent && e.code == code;

  final opened = [
    for (final e in events)
      if (e is OidcBrowserOpenedEvent && e.ownerId == ownerId) e,
  ];
  if (flowTimeout == null ||
      opened.length != 1 ||
      opened.single.flowId == null ||
      events.any((e) => isWarning(e, 'staleSheetSeen'))) {
    return null;
  }
  final flow = events.where((e) => e.flowId == opened.single.flowId);
  final (:receivedRedirect, :timeoutAtMs) = summarizeNativeBrowserEvents(flow);
  final openedAtMs = opened.single.at.millisecondsSinceEpoch;
  if (receivedRedirect ||
      timeoutAtMs == null ||
      timeoutAtMs - openedAtMs < flowTimeout.inMilliseconds - 1000 ||
      !flow.any(
        (e) =>
            isWarning(e, 'sheetSeen') &&
            e.at.millisecondsSinceEpoch < timeoutAtMs,
      )) {
    return null;
  }
  return (openedAtMs: openedAtMs, gaveUpAtMs: timeoutAtMs);
}

/// The entries of [suiteLog] the suite's dispatcher wrote when a request for
/// [endpoint] arrived, before the module handled it.
List<Map<String, dynamic>> _arrivals(
  List<Map<String, dynamic>> suiteLog,
  String endpoint,
) {
  final line = RegExp('^Incoming HTTP request to \\S*/$endpoint(?:[?#\\s]|\$)');
  return suiteLog.where((e) => line.hasMatch('${e['msg']}')).toList();
}

/// The end-session requests that reached the suite, in log order.
List<Map<String, dynamic>> suiteEndSessionRequests(
  List<Map<String, dynamic>> suiteLog,
) => _arrivals(suiteLog, 'end_session_endpoint');

/// Why a scenario whose sign-out ended in [error] may run once more, or null
/// when it must keep its result.
///
/// Only iOS qualifies: the other platforms keep every sign-out timeout, as
/// they did before. It also takes all of:
///   * this is not already a repeat ([attempt] counts from 1);
///   * the sign-out ended in the flow timeout, and nothing the client did
///     explains it ([flow], from [timedOutSignOut]);
///   * nothing else was wrong in the attempt ([otherProblems]), which the
///     repeat would hide;
///   * the suite's log holds this instance's sign-in, so it is the right log
///     and could be read;
///   * the suite's logout page never reported back
///     (`frontchannel_logout_callback`). That page redirects to the client
///     only after its report was answered (oidccFrontChannelLogout.html), so
///     without a report there was no redirect that the client could have lost.
///
/// Then one of two proofs:
///   * [SignOutRepeatReason.noRequest]: no end-session request arrived, and
///     the instance still waits for one ([suiteStatus] WAITING) with no
///     failure in its log. A sheet opened with a wrong address looks the same
///     to the suite, so iOS must have been given this sign-out's own address
///     ([ownAddress], from [handedOverOwnAddress]);
///   * [SignOutRepeatReason.pageReloaded]: the same request arrived twice, and
///     the first failure in the log is the suite refusing the second one
///     because the first had already ended the session. The suite can't show
///     its logout page after that, so the flow could only time out.
///
/// A request that arrived once, or late, or twice with different contents, is
/// the client's to explain and gets no repeat.
SignOutRepeatReason? signOutRepeatReason({
  required String platform,
  required int attempt,
  required Object error,
  required TimedOutSignOut? flow,
  required List<String> otherProblems,
  required bool ownAddress,
  required String? suiteStatus,
  required List<Map<String, dynamic>> suiteLog,
}) {
  if (platform != 'ios' ||
      attempt > maxSignOutRepeats ||
      !isDistinctFlowTimeout(error) ||
      flow == null ||
      otherProblems.isNotEmpty ||
      !suiteLogShowsAuthorizationRequest(suiteLog) ||
      _arrivals(suiteLog, 'frontchannel_logout_callback').isNotEmpty) {
    return null;
  }
  final failure = suiteLog.indexWhere((e) => e['result'] == 'FAILURE');
  switch (suiteEndSessionRequests(suiteLog)) {
    case []:
      return ownAddress && suiteStatus == 'WAITING' && failure == -1
          ? SignOutRepeatReason.noRequest
          : null;
    case [final first, final second]:
      // CreateRPFrontChannelLogoutRequestUrl needs `session_state_data`, which
      // LogoutByRemovingSessionState removed when it handled the first request.
      final refused =
          failure > suiteLog.indexOf(second) &&
          suiteLog[failure]['expected'] == 'session_state_data';
      return suiteStatus == 'INTERRUPTED' &&
              refused &&
              _isSameRequest(first, second)
          ? SignOutRepeatReason.pageReloaded
          : null;
    default:
      return null;
  }
}

bool _isSameRequest(Map<String, dynamic> a, Map<String, dynamic> b) {
  String? contents(Map<String, dynamic> request) {
    final parameters = request['incoming_query_string_params'];
    return parameters is Map && parameters.isNotEmpty
        ? jsonEncode(parameters)
        : null;
  }

  return contents(a) != null && contents(a) == contents(b);
}

/// An instance of the suite's module and the address it answers at.
typedef SuiteInstance = ({String id, String issuer});

/// A sign-out that failed. `user` is who was signed in when it began,
/// `firstEvent` is how many native browser events the
/// scenario had seen when it began; for `otherChecks` see [AttemptSignOuts].
typedef FailedSignOut = ({
  OidcUserManager manager,
  SuiteInstance instance,
  OidcUser? user,
  Object error,
  int firstEvent,
  List<String> Function() otherChecks,
});

/// The sign-outs of one attempt at a scenario, and what else went wrong in it.
///
/// A sign-out that fails ends the scenario before the scenario has reported
/// its own checks. So each sign-out names them, and [otherProblems] asks those
/// of the failed one: a repeat can't hide what they would have found.
class AttemptSignOuts {
  final _signedOut = <({OidcUserManager manager, SuiteInstance instance})>[];
  final _failed = <FailedSignOut>[];
  final _problems = <String>[];

  /// Signs [manager] out at the suite's [instance]. [otherChecks] returns
  /// what the scenario's own checks find wrong if this sign-out is its end.
  Future<void> signOut(
    OidcUserManager manager,
    SuiteInstance instance, {
    required int firstEvent,
    required List<String> Function() otherChecks,
  }) async {
    final user = manager.currentUser;
    if (user == null) {
      _problems.add('${manager.id} had no user to sign out');
    }
    try {
      await manager.logout();
    } on Object catch (error) {
      _failed.add((
        manager: manager,
        instance: instance,
        user: user,
        error: error,
        firstEvent: firstEvent,
        otherChecks: otherChecks,
      ));
      rethrow;
    }
    _signedOut.add((manager: manager, instance: instance));
  }

  /// The sign-out that ended in this very [error], if one did.
  FailedSignOut? endedIn(Object error) =>
      _failed.where((f) => identical(f.error, error)).firstOrNull;

  /// Everything wrong in the attempt apart from its one failed sign-out.
  Future<List<String>> otherProblems({
    required Future<String> Function(String instanceId) verdictOf,
    required bool Function(String verdict) accepted,
  }) async => [
    ..._problems,
    if (_failed.length > 1) '${_failed.length} failed sign-outs',
    for (final f in _failed) ...f.otherChecks(),
    for (final (:manager, :instance) in _signedOut) ...[
      if (manager.currentUser != null) '${manager.id} still signed in',
      if (await verdictOf(instance.id) case final v when !accepted(v))
        'instance ${instance.id} verdict $v',
    ],
  ];
}

/// The channel on which the plugin hands iOS or macOS an end-session address.
const endSessionChannel =
    'dev.flutter.pigeon.oidc_platform_interface.OidcAppleHostApi.'
    'endSessionApple';

/// Calls [onAddress] with the address of every end-session call that goes to
/// iOS or macOS, as the plugin sends it, and lets the call through. Null stops
/// it.
void watchEndSessionAddresses(void Function(Uri address)? onAddress) {
  final messenger =
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
  messenger.setMockMessageHandler(
    endSessionChannel,
    onAddress == null
        ? null
        : (message) {
            final arguments =
                OidcAppleHostApi.pigeonChannelCodec.decodeMessage(message)!
                    as List<Object?>;
            onAddress(Uri.parse(arguments.first! as String));
            return messenger.delegate.send(endSessionChannel, message);
          },
  );
}

/// Whether exactly one of [addresses] is that of the [failed] sign-out: the
/// `end_session_endpoint` of its own instance, with the ID token which that
/// instance issued to its user, and with a `state` that its manager stored for
/// a sign-out.
Future<bool> handedOverOwnAddress(
  FailedSignOut failed,
  Iterable<Uri> addresses,
) async {
  String bare(Object? uri) => '$uri'.replaceFirst(RegExp(r'/$'), '');

  final (:manager, :instance, :user, error: _, firstEvent: _, otherChecks: _) =
      failed;
  final issuer = bare(instance.issuer);
  if (user == null || bare(user.parsedIdToken.claims.issuer) != issuer) {
    return false;
  }
  var own = 0;
  for (final address in addresses) {
    final state = address.queryParameters['state'];
    if ('$address'.split('?').first != '$issuer/end_session_endpoint' ||
        address.queryParameters['id_token_hint'] != user.idToken ||
        state == null) {
      continue;
    }
    final stored = await manager.store.getStateData(state);
    final parsed = stored == null ? null : OidcState.fromStorageString(stored);
    if (parsed is OidcEndSessionState && parsed.managerId == manager.id) own++;
  }
  return own == 1;
}

/// The `OIDC_E2E_EVENT` record of a sign-out that timed out: what the suite
/// saw of it, and with [reason] set, that the scenario runs again because of
/// it. tool/conformance_reruns.dart counts those with a reason. The times of
/// the requests are the suite's clock, the other two the device's.
Map<String, Object?> signOutTimeoutRecord({
  required String scenario,
  required String platform,
  required String instanceId,
  required int attempt,
  required SignOutRepeatReason? reason,
  required TimedOutSignOut? flow,
  required bool ownAddress,
  required String? suiteStatus,
  required List<Map<String, dynamic>> suiteLog,
}) => {
  'schema': 'oidc.e2e_event/1',
  'type': 'sign_out_timeout',
  'scenario': scenario,
  'platform': platform,
  'instance': instanceId,
  'attempt': attempt,
  'repeat_reason': reason?.id,
  'opened_at_ms': flow?.openedAtMs,
  'gave_up_at_ms': flow?.gaveUpAtMs,
  // Never the address: it carries an ID token.
  'own_address': ownAddress,
  'suite_status': suiteStatus,
  'suite_log_read': suiteLog.isNotEmpty,
  // The first few: a platform log cuts a long line.
  'end_session_requests_ms': [
    for (final e in suiteEndSessionRequests(suiteLog).take(5)) e['time'],
  ],
};

/// Runs the scenario [name] and returns its one outcome.
///
/// [body] runs once. When it throws, [repeatReason] says whether it may run
/// again from the start (see [signOutRepeatReason]); the outcome is then the
/// repeat's. A [repeatReason] that throws gives no repeat. [startAttempt]
/// prepares each attempt, and [endAttempt] sees the result of each.
Future<LifecycleOutcome> runLifecycleScenario(
  String name, {
  required Future<LifecycleOutcome> Function() body,
  required Future<void> Function(int attempt) startAttempt,
  required void Function(LifecycleOutcome outcome) endAttempt,
  required Future<SignOutRepeatReason?> Function(Object error, int attempt)
  repeatReason,
}) async {
  SignOutRepeatReason? repeated;
  for (var attempt = 1; ; attempt++) {
    LifecycleOutcome outcome;
    SignOutRepeatReason? reason;
    try {
      await startAttempt(attempt);
      outcome = await body();
    } on Object catch (e, st) {
      var detail = 'threw $e\n$st';
      try {
        reason = await repeatReason(e, attempt);
      } on Object catch (e) {
        detail = 'no repeat, could not look for the proof: $e\n$detail';
      }
      outcome = LifecycleOutcome.failed(name, detail);
    }
    endAttempt(outcome);
    if (reason != null && attempt <= maxSignOutRepeats) {
      repeated = reason;
      continue;
    }
    if (repeated == null) return outcome;
    return outcome.passed && !outcome.skipped
        ? LifecycleOutcome.passed(
            name,
            'passed when repeated (${repeated.id}): ${outcome.detail}',
          )
        : LifecycleOutcome.failed(
            name,
            'failed when repeated (${repeated.id}): ${outcome.detail}',
          );
  }
}
