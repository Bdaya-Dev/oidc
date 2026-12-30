// One structured record per conformance sign-in (#469 follow-up).
//
// A slow sign-in on the iOS simulator can be slow before the authorization
// request reaches the suite (the sheet, WebKit, the network) or after it (the
// redirect back to the app). The browser marks come from the native layer's
// events; the arrival comes from the suite's own log, so the record splits the
// two without reading any printed text.
import 'package:oidc/oidc.dart';

import 'api.dart';

/// The event type of [signInTimingRecord] (schema `oidc.e2e_event/1`).
const signInTimingType = 'sign_in_timing';

/// How a sign-in attempt ended: the client got a user, it got none, or the
/// attempt was discarded and the module run again on a fresh instance.
const signInTimingOutcomes = {'logged_in', 'no_user', 'rerun'};

/// The most browser marks one record keeps. A sign-in has about six; the rest
/// are counted in `browser_dropped`.
const maxSignInTimingMarks = 10;

/// The longest module name one record keeps.
const maxSignInTimingModuleLength = 80;

/// The longest mark kind one record keeps.
const maxSignInTimingKindLength = 40;

/// The kind of a native browser event in a record's `browser` marks: the
/// event's name, a warning's code, or `failed:<error kind>`.
String signInEventKind(OidcNativeBrowserEvent event) => switch (event) {
  OidcBrowserOpeningEvent() => 'opening',
  OidcBrowserOpenedEvent() => 'opened',
  OidcBrowserRedirectReceivedEvent() => 'redirectReceived',
  OidcBrowserFlowCancelledEvent() => 'cancelled',
  final OidcBrowserFlowFailedEvent e => 'failed:${e.error.kind.name}',
  final OidcBrowserNativeWarningEvent e => e.code,
};

String _cut(String value, int max) =>
    value.length <= max ? value : value.substring(0, max);

/// The `sign_in_timing` record for one sign-in.
///
/// [signIn] numbers the sign-ins of one module attempt from 1 (the
/// signing-key-rotation module signs in twice). [marks] are that sign-in's
/// native browser events, in order, each with its offset in ms from
/// [startedAtMs] (the client's clock when the sign-in started). [suiteLog] is
/// the instance's suite log ([fetchTestLogs]); [fetchTestLogs] gives an empty
/// list when the read fails.
///
/// `suite_authorize_ms` is when the suite received its [signIn]-th
/// authorization request, from the same start. It subtracts a client time
/// from a suite time, and the offset between the two clocks is not measured:
/// it can place a delay of seconds, not read small differences, and a
/// negative value or one above `client_ms` means the clocks disagree. It is
/// null when the log has fewer requests than [signIn], or none with a time;
/// `suite_log` says whether the log was read at all.
Map<String, Object?> signInTimingRecord({
  required String platform,
  required String module,
  required int attempt,
  required int signIn,
  required String outcome,
  required int clientMs,
  required int startedAtMs,
  required List<({String kind, int ms})> marks,
  required List<Map<String, dynamic>> suiteLog,
}) {
  if (!signInTimingOutcomes.contains(outcome)) {
    throw ArgumentError.value(outcome, 'outcome');
  }
  final requests = suiteAuthorizationRequestsMs(suiteLog);
  final arrivedAt = signIn >= 1 && signIn <= requests.length
      ? requests[signIn - 1]
      : null;
  return {
    'schema': 'oidc.e2e_event/1',
    'type': signInTimingType,
    'platform': platform,
    'module': _cut(module, maxSignInTimingModuleLength),
    'attempt': attempt,
    'sign_in': signIn,
    'outcome': outcome,
    'client_ms': clientMs,
    'browser': [
      for (final m in marks.take(maxSignInTimingMarks))
        [_cut(m.kind, maxSignInTimingKindLength), m.ms],
    ],
    'browser_dropped': marks.length > maxSignInTimingMarks
        ? marks.length - maxSignInTimingMarks
        : 0,
    'suite_log': suiteLog.isEmpty ? 'empty_or_unreadable' : 'read',
    'suite_authorize_requests': requests.length,
    'suite_authorize_ms': arrivedAt == null ? null : arrivedAt - startedAtMs,
  };
}

/// The sign-ins of one module attempt, each with its own start, duration and
/// native browser marks, for [signInTimingRecord].
///
/// While a sign-in runs, every event is its own and its flow ids are noted.
/// After it ends, an event counts only when its flow is one of those: the
/// final event of a flow can land just after the sign-in's Future completes,
/// and a later logout opens a flow of its own.
final class SignInTimings {
  final _signIns = <_SignIn>[];

  /// Starts the next sign-in at [at], the client's clock.
  void start(DateTime at) => _signIns.add(_SignIn(at));

  /// Ends the running sign-in after [clientMs], with or without a user.
  void end({required int clientMs, required bool loggedIn}) {
    final current = _signIns.lastOrNull;
    if (current == null || current.clientMs != null) {
      return;
    }
    current
      ..clientMs = clientMs
      ..loggedIn = loggedIn;
  }

  /// Adds [event] to the sign-in it belongs to, or drops it.
  void add(OidcNativeBrowserEvent event) {
    final flowId = event.flowId;
    final owner = flowId == null
        ? null
        : _signIns.where((s) => s.flowIds.contains(flowId)).lastOrNull;
    final current = _signIns.lastOrNull;
    final target =
        owner ?? (current != null && current.clientMs == null ? current : null);
    if (target == null) {
      return;
    }
    if (flowId != null) {
      target.flowIds.add(flowId);
    }
    target.marks.add((
      kind: signInEventKind(event),
      ms: event.at.difference(target.startedAt).inMilliseconds,
    ));
  }

  /// One record per sign-in that ended, numbered from 1. With [rerun], the
  /// attempt was discarded and every record's outcome is `rerun`.
  List<Map<String, Object?>> records({
    required String platform,
    required String module,
    required int attempt,
    required List<Map<String, dynamic>> suiteLog,
    bool rerun = false,
  }) => [
    for (final (i, s) in _signIns.indexed)
      if (s.clientMs case final clientMs?)
        signInTimingRecord(
          platform: platform,
          module: module,
          attempt: attempt,
          signIn: i + 1,
          outcome: rerun ? 'rerun' : (s.loggedIn ? 'logged_in' : 'no_user'),
          clientMs: clientMs,
          startedAtMs: s.startedAt.millisecondsSinceEpoch,
          marks: s.marks,
          suiteLog: suiteLog,
        ),
  ];
}

final class _SignIn {
  _SignIn(this.startedAt);

  final DateTime startedAt;
  final flowIds = <String>{};
  final marks = <({String kind, int ms})>[];
  int? clientMs;
  bool loggedIn = false;
}
