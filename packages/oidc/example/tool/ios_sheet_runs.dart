// Checks the iOS sheet scenarios' timeouts against the simulator's own log.
//
// Two lifecycle scenarios end sign-in A in an unusual way and then start
// sign-in B (integration_test/shared_lifecycle_e2e.dart). B can time out
// although the plugin did everything right: the simulator sometimes needs
// longer than B's whole flow timeout to launch the web process that loads the
// page in B's sheet. The app can't see that process, so the scenario marks
// such a run `b_needs_launch_proof` instead of passing or failing it, and
// prints one line per run:
//
//   OIDC_E2E_EVENT {"schema":"oidc.e2e_event/1","type":"cancel_before_sheet_run",...}
//
// This tool settles the marked runs from runningboardd's log lines about
// com.apple.WebKit.WebContent. A run is the simulator's fault only when, from
// 15 s after B opened until B timed out,
//   - a web process that the sheet's host had asked for had not started, and
//   - no other web process of that host was running.
// Anything else fails the job, and so does a log that shows no process start
// at all or that ends before B timed out.
//
// Usage (CI):
//   dart run tool/ios_sheet_runs.dart --runner-log <file> \
//     --launch-log <file> [--json-out <file>]
// A log may be gzipped (*.gz). Writes the JSON report (schema
// oidc.ios_sheet_runs/1). Exit status: 0 when every marked run is explained;
// 1 when one is not (unexplained_timeout), a run is missing (incomplete), a
// log is missing (no_log) or a line can't be read (parse_error); 64 on a usage
// error.

import 'dart:convert';
import 'dart:io';

import 'conformance_http.dart' show eventMarker, eventSchema;

const reportSchema = 'oidc.ios_sheet_runs/1';

/// The record types of the scenarios, one record per run.
const sheetRunTypes = ['cancel_before_sheet_run', 'unseen_sheet_run'];

/// The app that hosts the web content of an ASWebAuthenticationSession sheet.
const _sheetHost = 'app<com.apple.SafariViewService';

/// How long after B opened the web processes may still be changing hands. A's
/// process outlives A's sheet, and the host asks for B's either ahead of time,
/// while A's sheet is up, or after B opened. In 287 recorded runs on hosted
/// Macs where B's page came back, A's process was gone within 10.2 s of B's
/// opening and B's was asked for within 6.4 s.
const _handOverMs = 15000;

final _logTime = RegExp(r'^(\d{4}-\d{2}-\d{2}) (\d{2}:\d{2}:\d{2}\.\d{3}) ');
final _uuid = RegExp(r'\[uuid:([0-9A-F-]+)\]');
final _pid = RegExp(r'\[uuid:[0-9A-F-]+\]\{[^}]*\}:\d+\]');

/// The time `log show` printed at the start of [line], in ms, read as if it
/// were UTC. It is in the machine's zone; see [_zoneOffsetMs].
int? _printedMs(String line) {
  final m = _logTime.firstMatch(line);
  return m == null
      ? null
      : DateTime.parse('${m[1]}T${m[2]}Z').millisecondsSinceEpoch;
}

/// The run records in the app's [log], in order, each with the time its line
/// carries as `printed_ms`. Throws [FormatException] for one that can't be
/// read.
List<Map<String, Object?>> parseSheetRuns(String log) {
  final runs = <Map<String, Object?>>[];
  for (final line in const LineSplitter().convert(log)) {
    final at = line.indexOf('$eventMarker ');
    if (at == -1 || !sheetRunTypes.any((t) => line.contains('"$t"'))) continue;
    final event = jsonDecode(line.substring(at + eventMarker.length + 1));
    if (event is! Map<String, dynamic> || event['schema'] != eventSchema) {
      throw FormatException('not an $eventSchema event', line);
    }
    if (!sheetRunTypes.contains(event['type'])) continue;
    final printedMs = _printedMs(line);
    if (printedMs == null ||
        event['run'] is! String ||
        event['of'] is! int ||
        event['recorded_at_ms'] is! int ||
        event['b_needs_launch_proof'] is! bool) {
      throw FormatException('an incomplete ${event['type']} record', line);
    }
    if (event['b_needs_launch_proof'] == true &&
        (event['b_opened_at_ms'] is! int ||
            event['b_timed_out_at_ms'] is! int)) {
      throw FormatException('a ${event['type']} without the times of B', line);
    }
    runs.add({...event, 'printed_ms': printedMs});
  }
  return runs;
}

/// How far the zone `log show` printed [run] in is ahead of UTC. A line is
/// printed moments after its record is made, and zones differ from UTC by
/// quarter hours.
int _zoneOffsetMs(Map<String, Object?> run) {
  const quarterHour = 15 * 60 * 1000;
  final ahead = (run['printed_ms']! as int) - (run['recorded_at_ms']! as int);
  return (ahead / quarterHour).round() * quarterHour;
}

/// One web process of the sheet's host. Times are as printed.
final class _WebProcess {
  int? askedMs;
  int? startedMs;
  int? endedMs;
}

Iterable<_WebProcess> _webProcesses(String launchLog) {
  final byUuid = <String, _WebProcess>{};
  for (final line in const LineSplitter().convert(launchLog)) {
    final at = _printedMs(line);
    final uuid = _uuid.firstMatch(line)?[1];
    if (at == null || uuid == null || !line.contains(_sheetHost)) continue;
    final process = byUuid.putIfAbsent(uuid, _WebProcess.new);
    if (line.contains('Executing launch request for ')) {
      process.askedMs ??= at;
    }
    if (_pid.hasMatch(line)) process.startedMs ??= at;
    if (line.contains('termination reported by launchd')) {
      process.endedMs ??= at;
    }
  }
  return byUuid.values;
}

/// Why B's page did not load in [run]: the launch that the simulator did not
/// finish in time, or the reason (`why`) that this is not the explanation.
Map<String, Object?> _explain(
  Map<String, Object?> run,
  Iterable<_WebProcess> processes,
) {
  final name = '${run['type']} ${run['run']}';
  final zone = _zoneOffsetMs(run);
  final timedOut = (run['b_timed_out_at_ms']! as int) + zone;
  final settled = (run['b_opened_at_ms']! as int) + zone + _handOverMs;

  if (timedOut <= settled) {
    return {'run': name, 'why': 'B timed out too soon to tell'};
  }
  bool notBy(int? at, int by) => at == null || at > by;
  final running = processes.where(
    (p) => !notBy(p.startedMs, timedOut) && notBy(p.endedMs, settled),
  );
  if (running.isNotEmpty) {
    return {'run': name, 'why': 'a web process was running while B waited'};
  }
  // A start that the log lacks looks the same as one that never came, so the
  // log has to show that it can be read and that it covers B's whole flow.
  if (processes.every((p) => p.startedMs == null)) {
    return {
      'run': name,
      'why': "the launch log shows no web process start, so it can't be read",
    };
  }
  final times = processes.expand((p) => [p.askedMs, p.startedMs, p.endedMs]);
  if (!times.nonNulls.any((at) => at > timedOut)) {
    return {'run': name, 'why': 'the launch log ends before B timed out'};
  }
  final pending = [
    for (final p in processes)
      if (!notBy(p.askedMs, settled) &&
          notBy(p.startedMs, timedOut) &&
          notBy(p.endedMs, timedOut))
        p,
  ]..sort((a, b) => a.askedMs!.compareTo(b.askedMs!));
  if (pending.isEmpty) {
    return {'run': name, 'why': 'no web process launch was pending'};
  }
  final asked = pending.last.askedMs!;
  final started = pending.last.startedMs;
  return {
    'run': name,
    'web_process_wait_ms': timedOut - asked,
    'web_process_started_ms': started == null ? null : started - asked,
  };
}

/// The JSON report for the [runs] of one job, given the job's [launchLog].
Map<String, Object?> checkSheetRuns(
  List<Map<String, Object?>> runs,
  String launchLog,
) {
  final missing = <String>[];
  for (final type in sheetRunTypes) {
    final ofType = runs.where((r) => r['type'] == type).toList();
    if (ofType.isEmpty) {
      missing.add('$type: no run');
      continue;
    }
    final expected = ofType.first['of']! as int;
    final seen = {for (final r in ofType) r['run']}.length;
    if (seen != expected) missing.add('$type: $seen of $expected runs');
  }
  final processes = _webProcesses(launchLog);
  final verdicts = [
    for (final run in runs)
      if (run['b_needs_launch_proof'] == true) _explain(run, processes),
  ];
  final unexplained = verdicts.where((v) => v.containsKey('why')).toList();
  return {
    'schema': reportSchema,
    'result': unexplained.isNotEmpty
        ? 'unexplained_timeout'
        : missing.isNotEmpty
        ? 'incomplete'
        : 'passed',
    'runs': runs.length,
    'missing': missing,
    'simulator_stalls': verdicts.where((v) => !v.containsKey('why')).toList(),
    'unexplained': unexplained,
  };
}

/// One annotation per run that timed out or is missing: `::warning` for the
/// simulator's stalls, `::error` for the rest.
List<String> sheetRunAnnotations(Map<String, Object?> report) {
  Iterable<Map<String, Object?>> entries(String key) =>
      (report[key]! as List).cast<Map<String, Object?>>();
  String stalled(Map<String, Object?> stall) =>
      '::warning title=ios-sheet-simulator-stall::${stall['run']}: B timed '
      'out because the simulator had not started its web process '
      '${stall['web_process_wait_ms']} ms after the sheet asked for it';
  String unexplained(Map<String, Object?> run) =>
      '::error title=ios-sheet-timeout::${run['run']}: B timed out under its '
      'own sheet and the simulator does not explain it: ${run['why']}';
  return [
    ...entries('simulator_stalls').map(stalled),
    ...entries('unexplained').map(unexplained),
    for (final what in (report['missing']! as List).cast<String>())
      '::error title=ios-sheet-runs-missing::$what in the app log',
  ];
}

void main(List<String> args) {
  final options = <String, String>{};
  var usageError = args.length.isOdd;
  for (var i = 0; i + 1 < args.length; i += 2) {
    if (const {
      '--runner-log',
      '--launch-log',
      '--json-out',
    }.contains(args[i])) {
      options[args[i]] = args[i + 1];
    } else {
      usageError = true;
    }
  }
  final jsonOut = options['--json-out'];

  Never stop(int code, String result, String message) {
    stdout.writeln('::error::$message');
    if (jsonOut != null) {
      File(jsonOut).writeAsStringSync(
        jsonEncode({'schema': reportSchema, 'result': result}),
      );
    }
    exit(code);
  }

  final runnerLog = options['--runner-log'];
  final launchLog = options['--launch-log'];
  if (usageError || runnerLog == null || launchLog == null) {
    stop(
      64,
      'usage_error',
      'usage: dart run tool/ios_sheet_runs.dart --runner-log <file> '
          '--launch-log <file> [--json-out <file>]',
    );
  }
  String read(String path) {
    final file = File(path);
    if (!file.existsSync()) stop(1, 'no_log', 'no log at $path');
    final bytes = file.readAsBytesSync();
    return utf8.decode(
      path.endsWith('.gz') ? gzip.decode(bytes) : bytes,
      allowMalformed: true,
    );
  }

  final Map<String, Object?> report;
  try {
    report = checkSheetRuns(parseSheetRuns(read(runnerLog)), read(launchLog));
  } on FormatException catch (e) {
    stop(1, 'parse_error', 'unreadable $eventMarker line: ${e.message}');
  }

  sheetRunAnnotations(report).forEach(stdout.writeln);
  final line =
      'iOS sheet scenarios: ${report['runs']} runs, '
      '${(report['simulator_stalls']! as List).length} timed out on a '
      'simulator stall: ${report['result']}';
  stdout.writeln(line);
  final summary = Platform.environment['GITHUB_STEP_SUMMARY'];
  if (summary != null && summary.isNotEmpty) {
    File(summary).writeAsStringSync('$line\n', mode: FileMode.append);
  }
  if (jsonOut != null) File(jsonOut).writeAsStringSync(jsonEncode(report));
  if (report['result'] != 'passed') exit(1);
}
