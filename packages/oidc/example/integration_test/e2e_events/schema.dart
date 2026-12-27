// The OIDC E2E harness's structured event stream, version 1.
//
// The harness writes one JSON object per line (JSONL) for each thing CI needs
// to decide or show: a plan started or was skipped, a module's login ended, the
// conformance suite's verdict on a module, and so on. CI reads these files
// instead of grepping the harness's log text.
//
// This file is pure Dart (no Flutter imports) so the CI tool that validates and
// gates on the stream (tool/e2e_events.dart) uses the same definitions as the
// writer (recorder.dart).
//
// Every event has the envelope fields in [envelopeFields] and the fields its
// type lists in [eventFields]. Fields marked optional may be absent; no other
// field is allowed, so a new field means a new schema version.

import 'dart:convert';

/// The value of every event's `schema` field.
const e2eEventSchema = 'oidc.e2e_event/1';

/// Prefix of the stdout mirror of each event: `OIDC_E2E_EVENT <json>`. The
/// mirror is for people reading a job log; CI decides from the files.
const e2eEventFramePrefix = 'OIDC_E2E_EVENT ';

/// Longest string the writer stores in any field; longer values are cut and
/// end with [clipMarker].
const maxFieldLength = 2000;

/// Appended to a string the writer had to cut.
const clipMarker = '...[clipped]';

/// The JSON type a field must have.
enum FieldKind {
  string,
  integer,
  boolean,
  stringList,
  object,
  nullableString,
  nullableInteger,
  nullableBoolean;

  /// Whether null is a value of this kind, written as such.
  bool get isNullable =>
      this == nullableString ||
      this == nullableInteger ||
      this == nullableBoolean;
}

/// A field of an event: its kind, and whether it may be absent.
class FieldSpec {
  const FieldSpec(this.kind, {this.optional = false, this.allowed});

  final FieldKind kind;
  final bool optional;

  /// For string fields with a fixed set of values.
  final Set<String>? allowed;
}

const _s = FieldSpec(FieldKind.string);
const _sOpt = FieldSpec(FieldKind.string, optional: true);
const _i = FieldSpec(FieldKind.integer);
const _b = FieldSpec(FieldKind.boolean);
const _list = FieldSpec(FieldKind.stringList);
const _listOpt = FieldSpec(FieldKind.stringList, optional: true);
const _nullable = FieldSpec(FieldKind.nullableString);
const _iNull = FieldSpec(FieldKind.nullableInteger);
const _bNull = FieldSpec(FieldKind.nullableBoolean);

/// Fields every event carries.
const envelopeFields = <String, FieldSpec>{
  'schema': _s,
  // 0 for the first event of a process, then +1 per event.
  'seq': _i,
  // Random id of the app process that wrote the event.
  'proc': _s,
  // UTC wall-clock time, ISO 8601.
  'ts': _s,
  // Milliseconds since this process's first event, from a monotonic clock.
  'mono_ms': _i,
  'platform': FieldSpec(
    FieldKind.string,
    allowed: {'android', 'ios', 'web', 'macos', 'linux', 'windows'},
  ),
  // The CONFORMANCE_SHARD value, 'all' when unsharded.
  'shard': _s,
  'type': _s,
};

/// Why a plan registered for this platform was not run.
const planSkipReasons = {
  'third_party_init',
  'hosted_request_uri',
  'backchannel_logout',
  'session_management_unsupported',
  'session_state_unavailable',
  'form_post_unsupported',
};

/// How a login attempt ended, from the client's side.
const loginOutcomes = {'ok', 'null_user', 'threw', 'forced_stall'};

/// How a logout ended, compared with what the module expects: `tolerated` is a
/// failure in a module that expects nothing in particular.
const logoutOutcomes = {'ok', 'expected_failure', 'tolerated', 'unexpected'};

/// The fields `describeError` (recorder.dart) writes: the error and, for an
/// OidcException that wraps one, its cause. Every event that carries an error
/// spreads these, so a wrapped error can never make `emit` throw.
const errorFields = <String, FieldSpec>{
  'error_class': _sOpt,
  'error': _sOpt,
  'cause_class': _sOpt,
  'cause': _sOpt,
};

/// One native event of a lifecycle run's trace: `index` counts from 1 to
/// `of`. `seq` is the envelope's, so the position has its own name.
const _traceFields = <String, FieldSpec>{
  'run': _s,
  'index': _i,
  'of': _i,
  'event': FieldSpec(FieldKind.object),
};

/// The per-type fields, on top of [envelopeFields].
const eventFields = <String, Map<String, FieldSpec>>{
  'proc_start': {
    'harness': FieldSpec(FieldKind.string, allowed: {'patrol', 'flutter_test'}),
    'ci': _b,
    'token_present': _b,
  },
  'plan_skipped': {
    'plan': _s,
    'reason_code': FieldSpec(FieldKind.string, allowed: planSkipReasons),
    'reason': _s,
  },
  'plan_start': {'plan': _s, 'plan_id': _s, 'modules': _list},
  'module_start': {'plan': _s, 'module': _s, 'instance_id': _s, 'attempt': _i},
  'discovery_check': {
    'plan': _s,
    'module': _s,
    'instance_id': _s,
    'rejected': _b,
  },
  'login_start': {
    'plan': _s,
    'module': _s,
    'instance_id': _s,
    'flow': FieldSpec(
      FieldKind.string,
      allowed: {'authorization code', 'hybrid', 'implicit'},
    ),
    'response_types': _list,
  },
  'login_end': {
    'plan': _s,
    'module': _s,
    'instance_id': _s,
    'outcome': FieldSpec(FieldKind.string, allowed: loginOutcomes),
    'duration_ms': _i,
    ...errorFields,
    'browser_events': _listOpt,
  },
  'module_rerun': {'plan': _s, 'module': _s, 'instance_id': _s, 'reason': _s},
  'logout_end': {
    'plan': _s,
    'module': _s,
    'instance_id': _s,
    'outcome': FieldSpec(FieldKind.string, allowed: logoutOutcomes),
    'expected': _s,
    ...errorFields,
  },
  'module_verdict': {
    'plan': _s,
    'module': _s,
    'instance_id': _s,
    'status': _nullable,
    'result': _nullable,
    'accepted': _b,
    'client': _s,
    'poll_error': _sOpt,
  },
  'plan_end': {
    'plan': _s,
    'plan_id': _s,
    'module_count': _i,
    'successful_logins': _i,
    'successful_logouts': _i,
    'rejected_modules': _i,
  },
  // One attempt of a conformance manager's GET (conformance/http_client.dart),
  // read back by tool/conformance_http.dart.
  'conformance_http_attempt': {
    'request': _s,
    'method': _s,
    'url': _s,
    'attempt': _i,
    'outcome': FieldSpec(
      FieldKind.string,
      allowed: {'response', 'timeout', 'connection_error', 'error'},
    ),
    'phase': _s,
    'elapsed_ms': _i,
    'status': FieldSpec(FieldKind.integer, optional: true),
    'error': _sOpt,
  },
  // The lifecycle scenarios (shared_lifecycle_e2e.dart); the run summaries
  // mirror the maps in conformance/lifecycle.dart.
  'cancel_before_sheet_trace': _traceFields,
  'cancel_before_sheet_run': {
    'run': _s,
    'a_flow': _nullable,
    'b_flow': _nullable,
    'cancel_deferred': _b,
    'a_sheet_seen_ms': _iNull,
    'a_cancelled_ms': _iNull,
    'a_wait_timed_out': _b,
    'a_settle_ms': _iNull,
    'a_settle_capped': _bNull,
    'stale_sheets': _i,
    'b_started_after_a_settled': _bNull,
    'b_wait_ms': _iNull,
    'b_signed_in': _b,
    'b_ms': _i,
    'b_error': _nullable,
    'presented_after': _i,
  },
  // One per scenario that ran, and one verdict per lifecycle run.
  'lifecycle_outcomes': {
    'name': _s,
    'status': FieldSpec(
      FieldKind.string,
      allowed: {'passed', 'failed', 'skipped'},
    ),
    'detail': _s,
  },
  'lifecycle_check': {
    'checked': _b,
    'expected': _i,
    'ran': _i,
    'problems': _i,
    'stale_allowed_skips': _list,
  },
  'unseen_sheet_trace': _traceFields,
  'unseen_sheet_run': {
    'run': _s,
    'a_flow': _nullable,
    'b_flow': _nullable,
    'a_flow_timeout_event': _b,
    'a_seen_by_poll': _b,
    'a_seen_at_retire': _b,
    'a_seen_at_retire_after_timeout': _b,
    'stale_sheets': _i,
    'b_sheet_seen': _b,
    'a_timed_out': _b,
    'b_signed_in': _b,
    'b_error': _nullable,
    'presented_after': _i,
  },
};

/// Problems with one decoded event; empty when it is valid.
List<String> validateEvent(Object? decoded) {
  if (decoded is! Map<String, Object?>) {
    return ['not a JSON object'];
  }
  final errors = <String>[];
  final type = decoded['type'];
  final typeFields = type is String ? eventFields[type] : null;
  if (type is String && typeFields == null) {
    errors.add('unknown event type "$type"');
  }
  final specs = {...envelopeFields, ...?typeFields};
  for (final MapEntry(key: name, value: spec) in specs.entries) {
    if (!decoded.containsKey(name)) {
      if (!spec.optional) {
        errors.add('missing field "$name"');
      }
      continue;
    }
    final problem = _checkValue(decoded[name], spec);
    if (problem != null) {
      errors.add('field "$name" $problem');
    }
  }
  if (typeFields != null) {
    for (final name in decoded.keys) {
      if (!specs.containsKey(name)) {
        errors.add('unexpected field "$name"');
      }
    }
  }
  if (decoded['schema'] is String && decoded['schema'] != e2eEventSchema) {
    errors.add('schema is "${decoded['schema']}", expected "$e2eEventSchema"');
  }
  final seq = decoded['seq'];
  if (seq is int && seq < 0) {
    errors.add('field "seq" is negative');
  }
  return errors;
}

String? _checkValue(Object? value, FieldSpec spec) {
  switch (spec.kind) {
    case FieldKind.string:
      if (value is! String) {
        return 'must be a string';
      }
      if (spec.allowed != null && !spec.allowed!.contains(value)) {
        return 'is "$value", expected one of ${spec.allowed!.join(', ')}';
      }
    case FieldKind.nullableString:
      if (value != null && value is! String) {
        return 'must be a string or null';
      }
    case FieldKind.integer:
      if (value is! int) {
        return 'must be an integer';
      }
    case FieldKind.boolean:
      if (value is! bool) {
        return 'must be true or false';
      }
    case FieldKind.nullableInteger:
      if (value != null && value is! int) {
        return 'must be an integer or null';
      }
    case FieldKind.nullableBoolean:
      if (value != null && value is! bool) {
        return 'must be true, false or null';
      }
    case FieldKind.object:
      if (value is! Map) {
        return 'must be an object';
      }
    case FieldKind.stringList:
      if (value is! List || value.any((e) => e is! String)) {
        return 'must be a list of strings';
      }
  }
  return null;
}

/// Cuts [value] to [maxFieldLength] characters.
String clip(String value) => value.length <= maxFieldLength
    ? value
    : '${value.substring(0, maxFieldLength - clipMarker.length)}$clipMarker';

/// One line of a JSONL file, parsed and checked.
class ParsedEventLine {
  ParsedEventLine(this.lineNumber, this.event, this.errors);

  final int lineNumber;

  /// The decoded object, or null when the line is not JSON.
  final Map<String, Object?>? event;
  final List<String> errors;
}

/// Parses and validates every line of [content].
///
/// Beyond each event's own fields, this checks the file as a whole: each
/// process's `seq` starts at 0 and goes up by exactly 1, and the file ends
/// with a newline. A missing final newline means the writer was cut off in the
/// middle of a line.
({List<ParsedEventLine> lines, List<String> fileErrors}) parseEventFile(
  String content,
) {
  final fileErrors = <String>[];
  final lines = <ParsedEventLine>[];
  if (content.isNotEmpty && !content.endsWith('\n')) {
    fileErrors.add('the last line has no newline: the file was cut off');
  }
  final nextSeq = <String, int>{};
  final raw = const LineSplitter().convert(content);
  for (var i = 0; i < raw.length; i++) {
    final text = raw[i];
    if (text.trim().isEmpty) {
      lines.add(ParsedEventLine(i + 1, null, ['empty line']));
      continue;
    }
    Object? decoded;
    try {
      decoded = jsonDecode(text);
    } on FormatException catch (e) {
      lines.add(ParsedEventLine(i + 1, null, ['not JSON: ${e.message}']));
      continue;
    }
    final errors = validateEvent(decoded);
    final event = decoded is Map<String, Object?> ? decoded : null;
    final proc = event?['proc'];
    final seq = event?['seq'];
    if (proc is String && seq is int) {
      final expected = nextSeq[proc] ?? 0;
      if (seq != expected) {
        errors.add(
          'process $proc: seq $seq, expected $expected '
          '(${seq > expected ? 'events are missing' : 'an event repeats'})',
        );
      }
      nextSeq[proc] = seq + 1;
    }
    lines.add(ParsedEventLine(i + 1, event, errors));
  }
  return (lines: lines, fileErrors: fileErrors);
}
