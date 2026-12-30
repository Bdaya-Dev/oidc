// Checks on the native events of one ASWebAuthenticationSession flow, as the
// public nativeBrowserEvents() stream delivers them on iOS. Pure Dart, so
// test/native_flow_events_test.dart covers the checks on the host; the iOS
// chain tests (shared_chain_503.dart) apply them to real flows.
import 'package:oidc_platform_interface/oidc_platform_interface.dart';

/// How one plugin call ended.
enum FlowEnd {
  /// The call returned the redirect URL.
  redirect,

  /// The call failed with SUPERSEDED: a newer flow replaced it.
  superseded,

  /// The call failed with USER_CANCELLED.
  cancelled,

  /// The call failed with TIMEOUT (flowTimeoutSeconds ran out).
  timedOut,
}

/// A failure when a call of [what] ended as [outcome], which is not in
/// [allowed]; null otherwise. Events that agree with an outcome do not make it
/// the right one, so a step judges both. [outcome] is "ok", "cancelled",
/// "error:<code>", "null" or "HUNG".
String? outcomeProblem(
  String what,
  String outcome, {
  Set<String> allowed = const {'ok'},
}) => allowed.contains(outcome)
    ? null
    : '$what ended $outcome, expected ${allowed.join(' or ')}';

/// What a flow that ended with a redirect must report about that redirect.
class ExpectedRedirect {
  /// Creates the expectation. Every chain-test call sends a state, so the
  /// redirect always carries one.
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

/// The view controller ASWebAuthenticationSession presents on iOS, as the
/// coordinator's `sheetSeen` warning names it.
const iosSheetClass = 'SFAuthenticationViewController';

String _kind(OidcNativeBrowserEvent e) => switch (e) {
  OidcBrowserOpeningEvent() => 'opening',
  OidcBrowserOpenedEvent() => 'opened',
  OidcBrowserRedirectReceivedEvent() => 'redirectReceived',
  OidcBrowserFlowCancelledEvent() => 'cancelled',
  OidcBrowserFlowFailedEvent() => 'failed',
  OidcBrowserNativeWarningEvent(:final code) => code,
};

bool _isTerminal(OidcNativeBrowserEvent e) =>
    e is OidcBrowserRedirectReceivedEvent ||
    e is OidcBrowserFlowCancelledEvent ||
    e is OidcBrowserFlowFailedEvent;

bool _isTimeout(OidcBrowserFlowFailedEvent e) =>
    e.error.raw['code'] == OidcNativeErrorCodes.timeout;

bool _isWarning(OidcNativeBrowserEvent e, String code) =>
    e is OidcBrowserNativeWarningEvent && e.code == code;

/// Problems with [events], the events of one flow in arrival order, for a
/// call that ended as [end]. Empty when the events agree with the outcome.
///
/// The lifecycle events (everything but warnings) must be exactly:
/// opening, opened, redirectReceived for a redirect; opening, opened, and a
/// failed event with the TIMEOUT code for a timeout; and for a cancel or a
/// supersede either opening, opened, cancelled or, for a flow that was
/// queued and never presented, opening and cancelled after a
/// `waitingForDismissal` warning.
///
/// A flow that opened settles: exactly one `settled` warning, after its
/// terminal event. An ephemeral flow that opened and ended by redirect or
/// timeout reports its sheet: exactly one `sheetSeen`, naming
/// [iosSheetClass]. Any `sheetSeen` must name it. With [observesSheets]
/// false (macOS, where the coordinator has no presentation probe), a flow
/// reports neither `sheetSeen` nor `settled`. [queued] true or false
/// requires or forbids the `waitingForDismissal` warning; null leaves it
/// open. [opens] false forbids an `opened` event: a queued flow that must be
/// replaced before its sheet shows. [redirect] is required when [end] is
/// [FlowEnd.redirect].
List<String> flowEventProblems(
  List<OidcNativeBrowserEvent> events, {
  required FlowEnd end,
  required OidcNativeSessionType sessionType,
  ExpectedRedirect? redirect,
  bool? queued,
  bool? opens,
  bool observesSheets = true,
}) {
  if (events.isEmpty) return const ['no events for the flow'];
  final problems = <String>[];
  final id = events.first.flowId;
  for (final e in events) {
    if (e.flowId != id) {
      problems.add('event ${_kind(e)} of flow ${e.flowId} among flow $id');
    }
  }
  final lifecycle = events
      .where((e) => e is! OidcBrowserNativeWarningEvent)
      .toList();
  final kinds = [for (final e in lifecycle) _kind(e)];
  final opened = lifecycle.whereType<OidcBrowserOpenedEvent>().firstOrNull;
  final waited = events.any((e) => _isWarning(e, 'waitingForDismissal'));

  final allowed = switch (end) {
    FlowEnd.redirect => [
      ['opening', 'opened', 'redirectReceived'],
    ],
    FlowEnd.timedOut => [
      ['opening', 'opened', 'failed'],
    ],
    FlowEnd.superseded || FlowEnd.cancelled => [
      ['opening', 'opened', 'cancelled'],
      ['opening', 'cancelled'],
    ],
  };
  final shape = kinds.join(', ');
  final shapeOk = allowed.any((a) => a.join(', ') == shape);
  if (!shapeOk) {
    problems.add(
      'lifecycle events [$shape], expected '
      '${allowed.map((a) => '[${a.join(', ')}]').join(' or ')} '
      'for a call that ended ${end.name}',
    );
  }
  if (kinds.isNotEmpty && kinds.first != 'opening') {
    problems.add('the first event is ${kinds.first}, not opening');
  }

  if (opened == null && kinds.contains('cancelled') && !waited) {
    problems.add(
      'cancelled before it opened without a waitingForDismissal warning: '
      'only a queued flow ends without opening',
    );
  }
  if (queued != null && queued != waited) {
    problems.add(
      queued
          ? 'no waitingForDismissal warning: the flow did not queue'
          : 'a waitingForDismissal warning: the flow had to queue',
    );
  }

  if (opens == false && opened != null) {
    problems.add('the flow opened, expected it never to present');
  }

  if (opened != null) {
    if (opened.sessionType != sessionType) {
      problems.add(
        'opened with sessionType ${opened.sessionType.name}, '
        'expected ${sessionType.name}',
      );
    }
    if (opened.captureMode !=
        OidcRedirectCaptureMode.asWebAuthenticationSession) {
      problems.add('opened with captureMode ${opened.captureMode.name}');
    }
  }

  for (final e in lifecycle.whereType<OidcBrowserFlowFailedEvent>()) {
    if (!_isTimeout(e)) {
      problems.add(
        'failed with ${e.error.kind.name} ${e.error.raw}, '
        'not the TIMEOUT code',
      );
    } else if (end != FlowEnd.timedOut) {
      problems.add('a TIMEOUT event for a call that ended ${end.name}');
    }
  }

  final r = lifecycle.whereType<OidcBrowserRedirectReceivedEvent>().firstOrNull;
  if (r != null && redirect != null) {
    if (r.scheme != redirect.scheme) {
      problems.add('redirect scheme ${r.scheme}, expected ${redirect.scheme}');
    }
    if (r.hasCode != redirect.hasCode) {
      problems.add(
        'redirect hasCode ${r.hasCode}, expected ${redirect.hasCode}',
      );
    }
    if (!r.hasState) problems.add('redirect hasState false, expected true');
    if (r.hasError != redirect.hasError) {
      problems.add(
        'redirect hasError ${r.hasError}, expected ${redirect.hasError}',
      );
    }
  }

  final sheets = events
      .whereType<OidcBrowserNativeWarningEvent>()
      .where((e) => e.code == 'sheetSeen')
      .toList();
  for (final s in sheets) {
    if (s.details['class'] != iosSheetClass) {
      problems.add('sheetSeen names ${s.details['class']}, not $iosSheetClass');
    }
  }
  if (!observesSheets && sheets.isNotEmpty) {
    problems.add('a sheetSeen warning where no sheets are observed');
  }
  final sheetExpected =
      observesSheets &&
      opened != null &&
      sessionType == OidcNativeSessionType.ephemeral &&
      (end == FlowEnd.redirect || end == FlowEnd.timedOut);
  if (sheets.length > 1) {
    problems.add('${sheets.length} sheetSeen warnings, expected at most one');
  } else if (sheetExpected && sheets.isEmpty) {
    problems.add('no sheetSeen warning for an ephemeral sheet that showed');
  }

  final settledAt = [
    for (final (i, e) in events.indexed)
      if (_isWarning(e, 'settled')) i,
  ];
  final terminalAt = events.indexWhere(_isTerminal);
  if (!observesSheets) {
    if (settledAt.isNotEmpty) {
      problems.add('a settled warning where no sheets are observed');
    }
  } else if (opened == null) {
    if (settledAt.isNotEmpty) {
      problems.add('a settled warning for a flow that never opened');
    }
  } else if (settledAt.length != 1) {
    problems.add('${settledAt.length} settled warnings, expected one');
  } else if (terminalAt < 0 || settledAt.single < terminalAt) {
    problems.add('settled came before the terminal event');
  }
  return problems;
}

/// Problems with the order in which the flows [ids] (in call order) presented,
/// judged on [events], every flow's events in arrival order. One sheet at a
/// time: a flow may open only after the last flow ahead of it that opened has
/// settled. With [observesSheets] false (macOS, which reports no `settled`)
/// that flow must have ended instead. Flows that never opened hold nothing up.
List<String> presentationOrderProblems(
  List<OidcNativeBrowserEvent> events,
  List<String> ids, {
  bool observesSheets = true,
}) {
  bool isOver(OidcNativeBrowserEvent e) =>
      observesSheets ? _isWarning(e, 'settled') : _isTerminal(e);
  final problems = <String>[];
  String? ahead;
  for (final id in ids) {
    final openedAt = events.indexWhere(
      (e) => e is OidcBrowserOpenedEvent && e.flowId == id,
    );
    if (openedAt < 0) continue;
    if (ahead != null &&
        !events.take(openedAt).any((e) => e.flowId == ahead && isOver(e))) {
      problems.add(
        'flow $id opened before flow $ahead had '
        '${observesSheets ? 'settled' : 'ended'}',
      );
    }
    ahead = id;
  }
  return problems;
}

/// A failure when [url], which a call of [what] returned, is not exactly
/// [expected]; null otherwise.
String? redirectUrlProblem(String what, String? url, Uri expected) {
  if (url == null) return '$what returned null, expected $expected';
  return Uri.parse(url) == expected
      ? null
      : '$what returned $url, expected $expected';
}

/// Whether [events] (one flow's, in arrival order) hold everything the flow
/// will report: its terminal event and, once it opened, its `settled`
/// warning (with [observesSheets]). Later stale-sheet warnings are not
/// waited for.
bool flowFinished(
  List<OidcNativeBrowserEvent> events, {
  bool observesSheets = true,
}) {
  final terminal = events.indexWhere(_isTerminal);
  if (terminal < 0) return false;
  if (!observesSheets || !events.any((e) => e is OidcBrowserOpenedEvent)) {
    return true;
  }
  return events.skip(terminal + 1).any((e) => _isWarning(e, 'settled'));
}
