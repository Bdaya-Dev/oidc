// Reads the conformance managers' HTTP attempts back from a job's logs, makes
// each stalled request visible, and fails the job when it had more than its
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
// and this tool finds those lines in whatever log the platform gives the host:
// logcat (Android), patrol's output (linux, windows, web), the simulator's
// unified log (iOS) or package:test's JSON reporter (macOS). A log with no attempt at all fails as
// no_app_output: every conformance plan fetches a discovery document, so
// either the log does not hold the app's output or the run failed before that.
// A hole in the request numbers, or in one request's attempt numbers, fails
// as events_lost.
//
// Usage (CI):
//   dart run tool/conformance_http.dart \
//     --policy tool/conformance_http_policy.json --platform <name> \
//     --json-out <file> <log>...
// A log may be gzipped (*.gz). Writes the JSON report (schema
// oidc.conformance_http/1). Exit status: 0 within budget; 1 over budget
// (stall_budget_exceeded), lines missing (events_lost), no attempts
// (no_app_output), a missing log
// (no_log) or an unreadable event (parse_error); 64 on a usage or policy
// error.

import 'dart:convert';
import 'dart:io';

import '../integration_test/e2e_events/schema.dart';

const reportSchema = 'oidc.conformance_http/1';
const policySchema = 'oidc.conformance_http_policy/1';
const eventSchema = e2eEventSchema;
const eventMarker = 'OIDC_E2E_EVENT';
const attemptType = 'conformance_http_attempt';

final _ansi = RegExp(r'\x1B\[[0-9;]*[A-Za-z]');

/// The budgets per platform in [json] (tool/conformance_http_policy.json).
/// Throws [FormatException] when it doesn't fit.
Map<String, int> parsePolicy(Object? json) {
  if (json is! Map<String, dynamic> || json['schema'] != policySchema) {
    throw const FormatException('not an $policySchema document');
  }
  final max = json['max_stalled_requests_per_job'];
  if (max is! Map<String, dynamic> ||
      max.values.any((v) => v is! int || v < 0)) {
    throw const FormatException(
      '"max_stalled_requests_per_job" must map each platform to a whole '
      'number, 0 or more',
    );
  }
  return max.cast<String, int>();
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

final _requestId = RegExp(r'^(\d+)-(\d+)$');

/// The holes in the request numbers of [requests]. The client numbers its
/// requests `<epoch ms>-<n>`, n counting from 1 in each app run, so in time
/// order every n is 1 or the one before plus 1. Anything else means lines are
/// missing from the logs, and with them possibly a stall. Lines lost after the
/// last request of an app run leave no hole.
List<Map<String, dynamic>> missingRequests(Iterable<Object?> requests) {
  final ids = [
    for (final request in requests)
      if (_requestId.firstMatch('$request') case final match?)
        (int.parse(match[1]!), int.parse(match[2]!)),
  ]..sort((a, b) => a.$1 != b.$1 ? a.$1.compareTo(b.$1) : a.$2.compareTo(b.$2));
  final holes = <Map<String, dynamic>>[];
  (int, int)? last;
  for (final id in ids) {
    final expected = (last?.$2 ?? 0) + 1;
    if (id.$2 != 1 && id.$2 != expected) {
      holes.add({
        'after': last == null ? null : '${last.$1}-${last.$2}',
        'before': '${id.$1}-${id.$2}',
        'count': id.$2 > expected ? id.$2 - expected : id.$2 - 1,
      });
    }
    last = id;
  }
  return holes;
}

/// The attempt numbers missing from [requests]. A request's attempts are
/// numbered 1, 2, and so on. A lost last attempt leaves no hole, but the
/// request then ends in a transport failure and counts as stalled.
List<Map<String, dynamic>> missingAttempts(
  Map<Object?, List<Map<String, dynamic>>> requests,
) {
  final holes = <Map<String, dynamic>>[];
  for (final MapEntry(:key, :value) in requests.entries) {
    final seen = {for (final t in value) t['attempt']};
    final last = seen.whereType<int>().fold(0, (a, b) => a > b ? a : b);
    final missing = [
      for (var n = 1; n < last; n++)
        if (!seen.contains(n)) n,
    ];
    if (missing.isNotEmpty) {
      holes.add({'request': key, 'attempts': missing});
    }
  }
  return holes;
}

/// The JSON report for the [attempts] of one job held to [maxStalled].
Map<String, dynamic> checkConformanceHttp(
  List<Map<String, dynamic>> attempts,
  int maxStalled,
) {
  final requests = <Object?, List<Map<String, dynamic>>>{};
  for (final attempt in attempts) {
    requests.putIfAbsent(attempt['request'], () => []).add(attempt);
  }
  const transportFailures = {'timeout', 'connection_error'};
  // Recovered or not: a request that never got through can leave a job green
  // too, when something swallows its error.
  final stalled = [
    for (final tries in requests.values)
      if (tries.any((t) => transportFailures.contains(t['outcome'])))
        {
          'url': tries.last['url'],
          'attempts': tries.length,
          'recovered': tries.last['outcome'] == 'response',
          'failed': [
            for (final t in tries)
              if (transportFailures.contains(t['outcome']))
                {
                  'outcome': t['outcome'],
                  'phase': t['phase'],
                  'elapsed_ms': t['elapsed_ms'],
                },
          ],
        },
  ];
  final missing = missingRequests(requests.keys);
  final lostAttempts = missingAttempts(requests);
  return {
    'schema': reportSchema,
    'result': attempts.isEmpty
        ? 'no_app_output'
        : missing.isNotEmpty || lostAttempts.isNotEmpty
        ? 'events_lost'
        : stalled.length > maxStalled
        ? 'stall_budget_exceeded'
        : 'passed',
    'requests': requests.length,
    'attempts': attempts.length,
    'stalled_requests': stalled.length,
    'max_stalled_requests_per_job': maxStalled,
    'stalled': stalled,
    'missing_requests': missing,
    'missing_attempts': lostAttempts,
  };
}

String _stallWarning(Map<String, dynamic> stall, Iterable<String> failed) =>
    '::warning title=conformance-http-stall::${stall['url']} '
    '${stall['recovered'] == true ? 'got through on' : 'never got through in'} '
    'attempt ${stall['attempts']}; failed: ${failed.join(', ')}';

/// One `::warning` annotation per stalled request.
List<String> stallAnnotations(Map<String, dynamic> report) {
  String failure(Map<dynamic, dynamic> f) =>
      '${f['outcome']} while ${f['phase']} after ${f['elapsed_ms']}ms';
  return [
    for (final stall
        in (report['stalled'] as List).cast<Map<String, dynamic>>())
      _stallWarning(
        stall,
        (stall['failed'] as List).cast<Map<dynamic, dynamic>>().map(failure),
      ),
  ];
}

void main(List<String> args) {
  String? policyPath;
  String? jsonOut;
  String? platform;
  final logs = <String>[];
  for (var i = 0; i < args.length; i++) {
    switch (args[i]) {
      case '--policy' when i + 1 < args.length:
        policyPath = args[++i];
      case '--platform' when i + 1 < args.length:
        platform = args[++i];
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
      platform == null ||
      logs.isEmpty ||
      logs.any((l) => l.startsWith('--'))) {
    stop(
      64,
      failed('usage_error'),
      'usage: dart run tool/conformance_http.dart --policy <json> '
      '--platform <name> [--json-out <file>] <log>...',
    );
  }
  final int max;
  try {
    final budgets = parsePolicy(
      jsonDecode(File(policyPath).readAsStringSync()),
    );
    max =
        budgets[platform] ??
        (throw FormatException('no budget for platform "$platform"'));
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
      'conformance HTTP: ${report['stalled_requests']} stalled requests '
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
        'no conformance HTTP attempt in ${logs.join(', ')}: either the logs '
        "do not hold the app's output, or the run failed before any plan "
        'fetched its discovery document (for example no network, or a failed '
        'call to the suite). Read the test errors first.',
      );
    case 'events_lost':
      stop(
        1,
        report,
        'the logs are missing attempt lines, so stalls cannot be counted. '
        'Holes in the request numbers: '
        "${jsonEncode(report['missing_requests'])}; in attempt numbers: "
        "${jsonEncode(report['missing_attempts'])}.",
      );
    case 'stall_budget_exceeded':
      stop(
        1,
        report,
        '${report['stalled_requests']} requests failed in transport; '
        'the budget is $max (tool/conformance_http_policy.json).',
      );
  }
  if (jsonOut != null) {
    File(jsonOut).writeAsStringSync(jsonEncode(report));
  }
}
