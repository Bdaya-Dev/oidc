// Reads the conformance module reruns a job made back from its logs, makes
// each one visible, and fails the job when it made more than its budget.
//
// The harness reruns a module on a fresh instance when the suite shows its
// browser never got through (conformanceRerunReason in
// integration_test/conformance/api.dart). A rerun that passes leaves the job
// green, so without a record an intermittent bug would hide behind it. The
// harness prints one structured event line per rerun,
//
//   OIDC_E2E_EVENT {"schema":"oidc.e2e_event/1","type":"conformance_rerun",...}
//
// and this tool finds those lines in whatever log the platform gives the host:
// patrol's output (Android, linux, windows, web), the simulator's unified log
// (iOS), or package:test's JSON reporter (macOS). For each rerun it prints a
// `::warning` annotation and adds a row to the step summary. Then it checks
// the job's total against max_reruns_per_job in the policy file: many late
// or missing requests in one job mean the runner is broken, not that one
// module was unlucky.
//
// Usage (CI):
//   dart run tool/conformance_reruns.dart \
//     --policy tool/conformance_rerun_policy.json \
//     --json-out <file> <log>...
// A log may be gzipped (*.gz). Writes the JSON report (schema
// oidc.conformance_reruns/1) on every outcome. Exit status: 0 when the job is
// within budget, 1 when it is over budget (rerun_budget_exceeded), a log is
// missing (no_log) or an event line can't be read (parse_error), 64 on a
// usage error or a policy file that doesn't fit.

import 'dart:convert';
import 'dart:io';

const reportSchema = 'oidc.conformance_reruns/1';
const policySchema = 'oidc.conformance_rerun_policy/1';
const eventSchema = 'oidc.e2e_event/1';
const eventMarker = 'OIDC_E2E_EVENT';

final _ansi = RegExp(r'\x1B\[[0-9;]*[A-Za-z]');

/// The rerun budget (tool/conformance_rerun_policy.json).
class RerunPolicy {
  RerunPolicy({required this.maxRerunsPerJob});

  /// Reads [json]. Throws [FormatException] when it doesn't fit.
  factory RerunPolicy.parse(Object? json) {
    if (json is! Map<String, dynamic> || json['schema'] != policySchema) {
      throw const FormatException('not an $policySchema document');
    }
    final max = json['max_reruns_per_job'];
    if (max is! int || max < 0) {
      throw const FormatException(
        '"max_reruns_per_job" must be a whole number, 0 or more',
      );
    }
    return RerunPolicy(maxRerunsPerJob: max);
  }

  /// The most module reruns one job may make and still pass.
  final int maxRerunsPerJob;
}

/// The rerun events in [log], in order. A line from package:test's JSON
/// reporter is read through its `print` message. Throws [FormatException]
/// for a marker line whose event can't be read, since a rerun that can't be
/// counted can't be held to the budget either.
List<Map<String, dynamic>> extractConformanceReruns(String log) {
  final events = <Map<String, dynamic>>[];
  for (final rawLine in log.split('\n')) {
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
    if (event['type'] == 'conformance_rerun') {
      events.add(event);
    }
  }
  return events;
}

/// The JSON report for [reruns] held to [policy].
Map<String, dynamic> checkConformanceReruns(
  List<Map<String, dynamic>> reruns,
  RerunPolicy policy,
) => {
  'schema': reportSchema,
  'result': reruns.length > policy.maxRerunsPerJob
      ? 'rerun_budget_exceeded'
      : 'passed',
  'reruns': reruns.length,
  'max_reruns_per_job': policy.maxRerunsPerJob,
  'events': reruns,
};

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
  return '::warning title=conformance-rerun (${e['platform']})::'
      '${e['module']} rerun (${e['reason']}) in ${e['plan']}: instance '
      '${e['instance']}, request reached the suite at '
      '${_offset(e['first_request_at_ms'], start)}, client gave up at '
      '${_offset(e['gave_up_at_ms'], start)} (${e['gave_up_source']})';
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

  final reruns = <Map<String, dynamic>>[];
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
    final text = utf8.decode(
      path.endsWith('.gz') ? gzip.decode(bytes) : bytes,
      allowMalformed: true,
    );
    try {
      reruns.addAll(extractConformanceReruns(text));
    } on FormatException catch (e) {
      _stop(jsonOut, 1, {
        'schema': reportSchema,
        'result': 'parse_error',
        'log': path,
      }, 'cannot read a conformance rerun event in $path: ${e.message}');
    }
  }

  final report = checkConformanceReruns(reruns, policy);
  for (final line in rerunAnnotations(reruns)) {
    stdout.writeln(line);
  }
  stdout.writeln(
    'conformance reruns: ${reruns.length} '
    '(budget ${policy.maxRerunsPerJob} per job)',
  );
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
        '### Conformance reruns: ${reruns.length} '
        '(budget ${policy.maxRerunsPerJob})';
    File(summary).writeAsStringSync(
      [
        heading,
        if (rows.isNotEmpty) ...[
          '',
          '| platform | module | reason | request at | client gave up at |',
          '|---|---|---|---|---|',
          ...rows,
        ],
        '',
      ].join('\n'),
      mode: FileMode.append,
    );
  }
  if (report['result'] == 'rerun_budget_exceeded') {
    _stop(
      jsonOut,
      1,
      report,
      'this job reran ${reruns.length} conformance modules; the budget is '
      '${policy.maxRerunsPerJob} (tool/conformance_rerun_policy.json). That '
      'many requests that never arrived or arrived after the client gave up '
      'points at the runner, not one unlucky module.',
    );
  }
  if (jsonOut != null) {
    File(jsonOut).writeAsStringSync(jsonEncode(report));
  }
}
