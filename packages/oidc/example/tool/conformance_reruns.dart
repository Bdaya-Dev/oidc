// Reads the conformance module reruns a job made back from its logs, makes
// each one visible, and fails the job when it made more than its budget.
//
// The harness reruns a module on a fresh instance when the suite shows its
// browser or its token request never got through (conformanceRerunReason in
// integration_test/conformance/api.dart). A rerun that passes leaves the job
// green, so without a record an intermittent bug would hide behind it. The
// harness prints one structured event line per rerun,
//
//   OIDC_E2E_EVENT {"schema":"oidc.e2e_event/1","type":"conformance_rerun",...}
//
// and this tool finds those lines in whatever log the platform gives the host:
// logcat (Android), patrol's output (linux, windows, web), the simulator's
// unified log (iOS), or package:test's JSON reporter (macOS). For each rerun
// it prints a `::warning` annotation and adds a row to the step summary. Then
// it checks the job's total against max_reruns_per_job in the policy file:
// many late or missing requests in one job mean the runner is broken, not
// that one module was unlucky.
//
// The lifecycle suite's repeats are read back the same way. On iOS a scenario
// whose sign-out timed out runs once more when the suite proves that the
// simulator lost the page (signOutRepeatReason in
// integration_test/conformance/sign_out_repeat.dart), and prints a
// sign_out_timeout event with a repeat_reason. These repeats have their own
// limit, max_sign_out_repeats_per_job, and are checked against the
// sign_out_repeats of the lifecycle_check event.
//
// Finding no rerun events proves nothing by itself: the log may simply not
// hold the app's output (the wrong file, a dropped logcat stream, a truncated
// log show). So each plan also prints a conformance_plan_done event with its
// own rerun count, and the no-token smoke test prints conformance_smoke_done.
// A log with neither fails as no_app_output, and plan counts that disagree
// with the rerun events found fail as count_mismatch. The same event found in
// two logs (Android's streamed logcat and its end-of-run dump) counts once.
//
// Usage (CI):
//   dart run tool/conformance_reruns.dart \
//     --policy tool/conformance_rerun_policy.json \
//     --json-out <file> <log>...
// A log may be gzipped (*.gz). Writes the JSON report (schema
// oidc.conformance_reruns/1) on every outcome. Exit status: 0 when the job is
// within budget, 1 when it is over budget (rerun_budget_exceeded,
// sign_out_repeat_budget_exceeded), the logs hold no harness output
// (no_app_output), the plans' or the lifecycle suite's counts disagree with the
// events (count_mismatch, sign_out_count_mismatch), a log is missing (no_log)
// or an event line can't be read (parse_error), 64 on a usage error or a policy
// file that doesn't fit.

import 'dart:convert';
import 'dart:io';
import 'dart:math' show max;

const reportSchema = 'oidc.conformance_reruns/1';
const policySchema = 'oidc.conformance_rerun_policy/1';
const eventSchema = 'oidc.e2e_event/1';
const eventMarker = 'OIDC_E2E_EVENT';

final _ansi = RegExp(r'\x1B\[[0-9;]*[A-Za-z]');

/// The rerun budget (tool/conformance_rerun_policy.json).
class RerunPolicy {
  RerunPolicy({
    required this.maxRerunsPerJob,
    required this.maxSignOutRepeatsPerJob,
  });

  /// Reads [json]. Throws [FormatException] when it doesn't fit.
  factory RerunPolicy.parse(Object? json) {
    if (json is! Map<String, dynamic> || json['schema'] != policySchema) {
      throw const FormatException('not an $policySchema document');
    }
    int limit(String name) => switch (json[name]) {
      final int max when max >= 0 => max,
      _ => throw FormatException('"$name" must be a whole number, 0 or more'),
    };
    return RerunPolicy(
      maxRerunsPerJob: limit('max_reruns_per_job'),
      maxSignOutRepeatsPerJob: limit('max_sign_out_repeats_per_job'),
    );
  }

  /// The most module reruns one job may make and still pass.
  final int maxRerunsPerJob;

  /// The most lifecycle scenarios one job may run again after a stalled
  /// sign-out and still pass.
  final int maxSignOutRepeatsPerJob;
}

/// The harness events in [logs], in order, each distinct event once. A line
/// from package:test's JSON reporter is read through its `print` message.
/// Throws [FormatException] for a marker line whose event can't be read,
/// since a rerun that can't be counted can't be held to the budget either.
List<Map<String, dynamic>> extractE2eEvents(Iterable<String> logs) {
  final events = <Map<String, dynamic>>[];
  final seen = <String>{};
  for (final rawLine in logs.expand((log) => log.split('\n'))) {
    var line = rawLine.replaceAll(_ansi, '').trim();
    if (!line.contains(eventMarker)) {
      continue;
    }
    if (line.startsWith('{')) {
      // package:test JSON reporter: the event is inside a print message.
      Object? record;
      try {
        record = jsonDecode(line);
      } on FormatException {
        // Not a reporter line after all; read it as text.
      }
      if (record is Map<String, dynamic> && record['type'] == 'print') {
        line = '${record['message']}'.trim();
      }
    }
    final at = line.indexOf('$eventMarker ');
    if (at == -1) {
      throw FormatException('an $eventMarker line without an event', line);
    }
    final Object? event;
    try {
      event = jsonDecode(line.substring(at + eventMarker.length + 1));
    } on FormatException catch (e) {
      throw FormatException(
        'an unreadable $eventMarker event: ${e.message}',
        line,
      );
    }
    if (event is! Map<String, dynamic> || event['schema'] != eventSchema) {
      throw FormatException(
        'an $eventMarker line that is not $eventSchema',
        line,
      );
    }
    // Events carry no wall-clock time of their own beyond what they report,
    // so two identical lines are the same event seen twice.
    if (seen.add(jsonEncode(event))) {
      events.add(event);
    }
  }
  return events;
}

List<Map<String, dynamic>> _ofType(
  List<Map<String, dynamic>> events,
  String type,
) => events.where((e) => e['type'] == type).toList();

/// The JSON report for the harness [events] of one job held to [policy].
Map<String, dynamic> checkConformanceReruns(
  List<Map<String, dynamic>> events,
  RerunPolicy policy,
) {
  final reruns = _ofType(events, 'conformance_rerun');
  final plans = _ofType(events, 'conformance_plan_done');
  final smokes = _ofType(events, 'conformance_smoke_done');
  int total(List<Map<String, dynamic>> events, String field) =>
      events.fold(0, (sum, e) => sum + ((e[field] as num?)?.toInt() ?? 0));
  final planReruns = total(plans, 'reruns');
  final counted = max(reruns.length, planReruns);
  final signOutTimeouts = _ofType(events, 'sign_out_timeout');
  final signOutRepeats = signOutTimeouts
      .where((e) => e['repeat_reason'] != null)
      .length;
  final suiteRepeats = total(
    _ofType(events, 'lifecycle_check'),
    'sign_out_repeats',
  );
  final countedSignOuts = max(signOutRepeats, suiteRepeats);
  final String result;
  if (plans.isEmpty && smokes.isEmpty) {
    result = 'no_app_output';
  } else if (planReruns != reruns.length) {
    result = 'count_mismatch';
  } else if (counted > policy.maxRerunsPerJob) {
    result = 'rerun_budget_exceeded';
  } else if (suiteRepeats != signOutRepeats) {
    result = 'sign_out_count_mismatch';
  } else if (countedSignOuts > policy.maxSignOutRepeatsPerJob) {
    result = 'sign_out_repeat_budget_exceeded';
  } else {
    result = 'passed';
  }
  return {
    'schema': reportSchema,
    'result': result,
    'reruns': counted,
    'rerun_events': reruns.length,
    'plan_reruns': planReruns,
    'plans': plans.length,
    'smoke_tests': smokes.length,
    'max_reruns_per_job': policy.maxRerunsPerJob,
    'events': reruns,
    'sign_out_repeats': countedSignOuts,
    'sign_out_repeat_events': signOutRepeats,
    'lifecycle_sign_out_repeats': suiteRepeats,
    'max_sign_out_repeats_per_job': policy.maxSignOutRepeatsPerJob,
    'sign_out_timeouts': signOutTimeouts,
  };
}

String _offset(Object? atMs, Object? startMs) {
  if (atMs is! int || startMs is! int) {
    return '?';
  }
  final seconds = (atMs - startMs) / 1000;
  return '${seconds >= 0 ? '+' : ''}${seconds.toStringAsFixed(2)}s';
}

/// One `::warning` annotation per rerun.
List<String> rerunAnnotations(List<Map<String, dynamic>> reruns) =>
    reruns.map(_annotation).toList();

String _annotation(Map<String, dynamic> e) {
  final start = e['login_started_at_ms'];
  // A lost token request is rerun only after the authorization request
  // arrived, so a missing time there is only a missing time.
  final request = e['first_request_at_ms'] == null
      ? e['reason'] == 'lost-token-request'
            ? 'authorization request reached the suite at an unknown time'
            : 'no authorization request reached the suite'
      : 'request reached the suite at '
            '${_offset(e['first_request_at_ms'], start)}';
  final token = e['reason'] == 'lost-token-request'
      ? ', the token request never did (${e['request_phase']})'
      : '';
  return '::warning title=conformance-rerun (${e['platform']})::'
      '${e['module']} rerun (${e['reason']}) in ${e['plan']}: instance '
      '${e['instance']}, $request$token, client gave up at '
      '${_offset(e['gave_up_at_ms'], start)} (${e['gave_up_source']})';
}

/// One `::warning` annotation per scenario that ran again after a sign-out
/// that timed out. A timeout with no repeat fails its test, which says so.
List<String> signOutRepeatAnnotations(
  List<Map<String, dynamic>> signOutTimeouts,
) => signOutTimeouts
    .where((e) => e['repeat_reason'] != null)
    .map(_signOutAnnotation)
    .toList();

String _signOutAnnotation(Map<String, dynamic> e) =>
    '::warning title=sign-out-repeat (${e['platform']})::"${e['scenario']}" '
    'ran again (${e['repeat_reason']}): instance '
    '${e['instance']}, ${_signOutRequests(e)}, client gave up at '
    '${_offset(e['gave_up_at_ms'], e['opened_at_ms'])}';

String _signOutRequests(Map<String, dynamic> e) {
  final requests = [
    for (final at in e['end_session_requests_ms'] as List? ?? const [])
      _offset(at, e['opened_at_ms']),
  ];
  return requests.isEmpty
      ? 'no end-session request reached the suite'
      : 'end-session requests reached the suite at ${requests.join(' and ')}';
}

Never _stop(
  String? jsonOut,
  int code,
  Map<String, dynamic> report,
  String msg,
) {
  stdout.writeln('::error::$msg');
  if (jsonOut != null) {
    File(jsonOut).writeAsStringSync(jsonEncode(report));
  }
  exit(code);
}

void main(List<String> args) {
  String? policyPath;
  String? jsonOut;
  final logs = <String>[];
  for (var i = 0; i < args.length; i++) {
    switch (args[i]) {
      case '--policy' when i + 1 < args.length:
        policyPath = args[++i];
      case '--json-out' when i + 1 < args.length:
        jsonOut = args[++i];
      default:
        logs.add(args[i]);
    }
  }
  if (policyPath == null ||
      logs.isEmpty ||
      logs.any((l) => l.startsWith('--'))) {
    stderr.writeln(
      'usage: dart run tool/conformance_reruns.dart --policy <json> '
      '[--json-out <file>] <log>...',
    );
    if (jsonOut != null) {
      File(jsonOut).writeAsStringSync(
        jsonEncode({'schema': reportSchema, 'result': 'usage_error'}),
      );
    }
    exit(64);
  }

  final RerunPolicy policy;
  try {
    policy = RerunPolicy.parse(jsonDecode(File(policyPath).readAsStringSync()));
  } on Object catch (e) {
    _stop(jsonOut, 64, {
      'schema': reportSchema,
      'result': 'bad_policy',
    }, 'cannot read the rerun policy $policyPath: $e');
  }

  final texts = <String>[];
  for (final path in logs) {
    final file = File(path);
    if (!file.existsSync()) {
      _stop(jsonOut, 1, {
        'schema': reportSchema,
        'result': 'no_log',
        'log': path,
      }, "no log at $path, so the job's conformance reruns cannot be counted.");
    }
    final bytes = file.readAsBytesSync();
    final String text;
    try {
      text = utf8.decode(
        path.endsWith('.gz') ? gzip.decode(bytes) : bytes,
        allowMalformed: true,
      );
    } on FormatException catch (e) {
      _stop(jsonOut, 1, {
        'schema': reportSchema,
        'result': 'parse_error',
        'log': path,
      }, 'cannot unpack $path: ${e.message}');
    }
    try {
      extractE2eEvents([text]);
    } on FormatException catch (e) {
      _stop(jsonOut, 1, {
        'schema': reportSchema,
        'result': 'parse_error',
        'log': path,
      }, 'cannot read a conformance event in $path: ${e.message}');
    }
    texts.add(text);
  }

  final report = checkConformanceReruns(extractE2eEvents(texts), policy);
  final reruns = (report['events'] as List).cast<Map<String, dynamic>>();
  final signOuts = (report['sign_out_timeouts'] as List)
      .cast<Map<String, dynamic>>();
  for (final line in [
    ...rerunAnnotations(reruns),
    ...signOutRepeatAnnotations(signOuts),
  ]) {
    stdout.writeln(line);
  }
  stdout.writeln(
    'conformance reruns: ${report['reruns']} '
    '(budget ${policy.maxRerunsPerJob} per job; ${report['plans']} plans, '
    '${report['smoke_tests']} smoke tests)',
  );
  final signOutCount =
      '${report['sign_out_repeats']} '
      '(budget ${policy.maxSignOutRepeatsPerJob} per job)';
  stdout.writeln('sign-out repeats: $signOutCount');
  final summary = Platform.environment['GITHUB_STEP_SUMMARY'];
  if (summary != null && summary.isNotEmpty) {
    final rows = [
      for (final e in reruns)
        [
          e['platform'],
          e['module'],
          e['reason'],
          _offset(e['first_request_at_ms'], e['login_started_at_ms']),
          _offset(e['gave_up_at_ms'], e['login_started_at_ms']),
        ].join(' | '),
    ].map((row) => '| $row |');
    final heading =
        '### Conformance reruns: ${report['reruns']} '
        '(budget ${policy.maxRerunsPerJob}): ${report['result']}';
    File(summary).writeAsStringSync(
      [
        heading,
        if (rows.isNotEmpty) ...[
          '',
          '| platform | module | reason | request at | client gave up at |',
          '|---|---|---|---|---|',
          ...rows,
        ],
        if (signOuts.isNotEmpty) ...[
          '',
          '### Sign-out repeats: $signOutCount',
          '',
          '| platform | scenario | repeated because | requests | client gave up at |',
          '|---|---|---|---|---|',
          for (final e in signOuts)
            '| ${[e['platform'], e['scenario'], e['repeat_reason'] ?? 'not repeated', _signOutRequests(e), _offset(e['gave_up_at_ms'], e['opened_at_ms'])].join(' | ')} |',
        ],
        '',
      ].join('\n'),
      mode: FileMode.append,
    );
  }
  switch (report['result']) {
    case 'no_app_output':
      _stop(
        jsonOut,
        1,
        report,
        'no conformance_plan_done or conformance_smoke_done event in '
        "${logs.join(', ')}. These logs do not hold the app's output (wrong "
        'file, lost log stream, truncated log), or no plan reached its end; '
        'either way the reruns cannot be counted.',
      );
    case 'count_mismatch':
      _stop(
        jsonOut,
        1,
        report,
        'the plans counted ${report['plan_reruns']} reruns but the logs hold '
        "${report['rerun_events']} rerun events, so part of the app's "
        'output is missing from ${logs.join(', ')}, or a plan ended early.',
      );
    case 'rerun_budget_exceeded':
      _stop(
        jsonOut,
        1,
        report,
        'this job reran ${report['reruns']} conformance modules; the budget is '
        '${policy.maxRerunsPerJob} (tool/conformance_rerun_policy.json). That '
        'many requests that never arrived or arrived after the client gave up '
        'points at the runner, not one unlucky module.',
      );
    case 'sign_out_count_mismatch':
      _stop(
        jsonOut,
        1,
        report,
        'the lifecycle suite counted ${report['lifecycle_sign_out_repeats']} '
        'sign-out repeats but the logs hold '
        "${report['sign_out_repeat_events']} records of them, so part of the "
        "app's output is missing from ${logs.join(', ')}, or the suite ended "
        'early.',
      );
    case 'sign_out_repeat_budget_exceeded':
      _stop(
        jsonOut,
        1,
        report,
        'this job repeated ${report['sign_out_repeats']} scenarios after a '
        'stalled sign-out; the budget is ${policy.maxSignOutRepeatsPerJob} '
        '(tool/conformance_rerun_policy.json).',
      );
  }
  if (jsonOut != null) {
    File(jsonOut).writeAsStringSync(jsonEncode(report));
  }
}
