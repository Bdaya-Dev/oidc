// Reads the conformance managers' HTTP attempts back from a job's logs, makes
// each recovered stall visible, and fails the job when it had more than its
// budget.
//
// A manager's GET that fails in transport is sent again for minutes
// (ConformanceHttpClient, integration_test/conformance/http_client.dart). A
// request that gets through in the end leaves the job green, so without a
// count a network that keeps getting worse would hide behind the retries. The
// client prints one line per attempt,
//
//   OIDC_E2E_EVENT {"schema":"oidc.e2e_event/1","type":"conformance_http_attempt",...}
//
// and this tool finds those lines in the simulator's unified log (iOS) or
// package:test's JSON reporter (macOS). A log with no attempt at all fails as
// no_app_output: every conformance plan fetches a discovery document, so such
// a log does not hold the app's output.
//
// Usage (CI):
//   dart run tool/conformance_http.dart \
//     --policy tool/conformance_http_policy.json \
//     --json-out <file> <log>...
// A log may be gzipped (*.gz). Writes the JSON report (schema
// oidc.conformance_http/1). Exit status: 0 within budget; 1 over budget
// (stall_budget_exceeded), no attempts (no_app_output), a missing log
// (no_log) or an unreadable event (parse_error); 64 on a usage or policy
// error.

import 'dart:convert';
import 'dart:io';

const reportSchema = 'oidc.conformance_http/1';
const policySchema = 'oidc.conformance_http_policy/1';
const eventSchema = 'oidc.e2e_event/1';
const eventMarker = 'OIDC_E2E_EVENT';
const attemptType = 'conformance_http_attempt';

final _ansi = RegExp(r'\x1B\[[0-9;]*[A-Za-z]');

/// The budget in [json] (tool/conformance_http_policy.json). Throws
/// [FormatException] when it doesn't fit.
int parsePolicy(Object? json) {
  if (json is! Map<String, dynamic> || json['schema'] != policySchema) {
    throw const FormatException('not an $policySchema document');
  }
  final max = json['max_recovered_stalls_per_job'];
  if (max is! int || max < 0) {
    throw const FormatException(
      '"max_recovered_stalls_per_job" must be a whole number, 0 or more',
    );
  }
  return max;
}

/// The attempt events in [logs], in order, each distinct one once. A line from
/// package:test's JSON reporter is read through its `print` message. Events of
/// other types are left to their own tools. Throws [FormatException] for a
/// marker line whose event can't be read.
List<Map<String, dynamic>> extractAttempts(Iterable<String> logs) {
  final attempts = <Map<String, dynamic>>[];
  final seen = <String>{};
  for (final rawLine in logs.expand((log) => log.split('\n'))) {
    var line = rawLine.replaceAll(_ansi, '').trim();
    if (!line.contains(eventMarker)) {
      continue;
    }
    if (line.startsWith('{')) {
      Object? record;
      try {
        record = jsonDecode(line);
      } on FormatException {
        // Not a reporter line; read it as text.
      }
      if (record is Map<String, dynamic> && record['type'] == 'print') {
        line = '${record['message']}'.trim();
      }
    }
    final at = line.indexOf('$eventMarker ');
    if (at == -1) {
      throw FormatException('an $eventMarker line without an event', line);
    }
    final event = jsonDecode(line.substring(at + eventMarker.length + 1));
    if (event is! Map<String, dynamic> || event['schema'] != eventSchema) {
      throw FormatException('not an $eventSchema event', line);
    }
    if (event['type'] == attemptType && seen.add(jsonEncode(event))) {
      attempts.add(event);
    }
  }
  return attempts;
}

/// The JSON report for the [attempts] of one job held to [maxRecovered].
Map<String, dynamic> checkConformanceHttp(
  List<Map<String, dynamic>> attempts,
  int maxRecovered,
) {
  final requests = <Object?, List<Map<String, dynamic>>>{};
  for (final attempt in attempts) {
    requests.putIfAbsent(attempt['request'], () => []).add(attempt);
  }
  final recovered = [
    for (final tries in requests.values)
      if (tries.length > 1 && tries.last['outcome'] == 'response')
        {
          'url': tries.last['url'],
          'attempts': tries.length,
          'failed': [
            for (final t in tries.take(tries.length - 1))
              {
                'outcome': t['outcome'],
                'phase': t['phase'],
                'elapsed_ms': t['elapsed_ms'],
              },
          ],
        },
  ];
  return {
    'schema': reportSchema,
    'result': attempts.isEmpty
        ? 'no_app_output'
        : recovered.length > maxRecovered
        ? 'stall_budget_exceeded'
        : 'passed',
    'requests': requests.length,
    'attempts': attempts.length,
    'recovered_stalls': recovered.length,
    'max_recovered_stalls_per_job': maxRecovered,
    'recovered': recovered,
  };
}

String _stallWarning(Map<String, dynamic> stall, Iterable<String> failed) =>
    '::warning title=conformance-http-stall::${stall['url']} got through on '
    'attempt ${stall['attempts']}; failed: ${failed.join(', ')}';

/// One `::warning` annotation per recovered stall.
List<String> stallAnnotations(Map<String, dynamic> report) {
  String failure(Map<dynamic, dynamic> f) =>
      '${f['outcome']} while ${f['phase']} after ${f['elapsed_ms']}ms';
  return [
    for (final stall
        in (report['recovered'] as List).cast<Map<String, dynamic>>())
      _stallWarning(
        stall,
        (stall['failed'] as List).cast<Map<dynamic, dynamic>>().map(failure),
      ),
  ];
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

  Never stop(int code, Map<String, dynamic> report, String message) {
    stdout.writeln('::error::$message');
    if (jsonOut != null) {
      File(jsonOut).writeAsStringSync(jsonEncode(report));
    }
    exit(code);
  }

  Map<String, dynamic> failed(String result) => {
    'schema': reportSchema,
    'result': result,
  };

  if (policyPath == null ||
      logs.isEmpty ||
      logs.any((l) => l.startsWith('--'))) {
    stop(
      64,
      failed('usage_error'),
      'usage: dart run tool/conformance_http.dart --policy <json> '
      '[--json-out <file>] <log>...',
    );
  }
  final int max;
  try {
    max = parsePolicy(jsonDecode(File(policyPath).readAsStringSync()));
  } on Object catch (e) {
    stop(64, failed('bad_policy'), 'cannot read the policy $policyPath: $e');
  }
  final texts = <String>[];
  for (final path in logs) {
    final file = File(path);
    if (!file.existsSync()) {
      stop(1, failed('no_log'), 'no log at $path');
    }
    final bytes = file.readAsBytesSync();
    texts.add(
      utf8.decode(
        path.endsWith('.gz') ? gzip.decode(bytes) : bytes,
        allowMalformed: true,
      ),
    );
  }
  final Map<String, dynamic> report;
  try {
    report = checkConformanceHttp(extractAttempts(texts), max);
  } on FormatException catch (e) {
    stop(
      1,
      failed('parse_error'),
      'unreadable $eventMarker line: ${e.message}',
    );
  }

  stallAnnotations(report).forEach(stdout.writeln);
  final line =
      'conformance HTTP: ${report['recovered_stalls']} recovered stalls '
      '(budget $max per job), ${report['attempts']} attempts for '
      '${report['requests']} requests: ${report['result']}';
  stdout.writeln(line);
  final summary = Platform.environment['GITHUB_STEP_SUMMARY'];
  if (summary != null && summary.isNotEmpty) {
    File(summary).writeAsStringSync('$line\n', mode: FileMode.append);
  }
  switch (report['result']) {
    case 'no_app_output':
      stop(
        1,
        report,
        "no conformance HTTP attempt in ${logs.join(', ')}: these logs do not "
        "hold the app's output, or no plan reached its discovery fetch.",
      );
    case 'stall_budget_exceeded':
      stop(
        1,
        report,
        '${report['recovered_stalls']} requests stalled and were recovered; '
        'the budget is $max (tool/conformance_http_policy.json).',
      );
  }
  if (jsonOut != null) {
    File(jsonOut).writeAsStringSync(jsonEncode(report));
  }
}
