// One structured record per conformance sign-in attempt (#469 follow-up).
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

/// The `sign_in_timing` record for one sign-in attempt.
///
/// [marks] are the native browser events, in order, each with its offset in
/// ms from [startedAtMs] (the client's clock when the attempt started).
/// [suiteLog] is the instance's suite log ([fetchTestLogs]) read after the
/// attempt; [fetchTestLogs] gives an empty list when the read fails.
/// `suite_authorize_ms` is when the first authorization request reached the
/// suite, from the same start; it compares the suite's clock with the
/// client's, so expect about a second of skew. It is null when the log shows
/// no authorization request, or when the log is empty (`suite_log` says
/// which).
Map<String, Object?> signInTimingRecord({
  required String platform,
  required String module,
  required int attempt,
  required String outcome,
  required int clientMs,
  required int startedAtMs,
  required List<({String kind, int ms})> marks,
  required List<Map<String, dynamic>> suiteLog,
}) {
  if (!signInTimingOutcomes.contains(outcome)) {
    throw ArgumentError.value(outcome, 'outcome');
  }
  final arrivedAt = suiteAuthorizationArrivedAtMs(suiteLog);
  return {
    'schema': 'oidc.e2e_event/1',
    'type': signInTimingType,
    'platform': platform,
    'module': _cut(module, maxSignInTimingModuleLength),
    'attempt': attempt,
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
    'suite_authorize_ms': arrivedAt == null ? null : arrivedAt - startedAtMs,
  };
}
