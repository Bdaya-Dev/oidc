// Waits until a test run has actually started running a suite, from the JSON
// events `flutter test` (or `dart test`) writes with
// `--file-reporter json:<path>`.
//
// WHY THIS EXISTS
//
// On a hosted runner, `flutter test --platform chrome` once compiled its suites
// and then waited, with no further output, until the step's 10-minute timeout
// (job 158229948300): Chrome never loaded the test runner's host page, so no
// suite ever started. The runner writes a `group` event for a suite only once
// that suite has loaded and declared its tests, so "no `group` event yet" is
// exactly "no suite has started". tool/run_tallied.sh runs this next to the
// test command and stops the run early when it reports a stall, which makes a
// stall cost minutes instead of the whole step timeout.
//
// Usage (CI, normally through tool/run_tallied.sh):
//   dart run tool/test_json_first_group.dart <json-file> --timeout-seconds <n>
// Exit status: 0 once a `group` event is in the file, 3 when none appeared
// within the timeout, 64 for bad arguments.

import 'dart:convert';
import 'dart:io';

/// Whether [jsonLines], the reporter output so far, already holds a `group`
/// event.
///
/// Only complete lines count: the runner may be part-way through writing the
/// last one. A line that is not valid JSON is skipped.
bool hasGroupEvent(String jsonLines) {
  final lines = jsonLines.split('\n');
  // The last element is either '' (the text ended with a newline) or a line
  // that is still being written.
  for (final line in lines.take(lines.length - 1)) {
    final trimmed = line.trim();
    if (trimmed.isEmpty) continue;
    Object? event;
    try {
      event = jsonDecode(trimmed);
    } on FormatException {
      continue;
    }
    if (event is Map && event['type'] == 'group') return true;
  }
  return false;
}

Future<void> main(List<String> args) async {
  if (args.length != 3 || args[1] != '--timeout-seconds') {
    stderr.writeln(
      'usage: test_json_first_group.dart <json-file> --timeout-seconds <n>',
    );
    exit(64);
  }
  final timeoutSeconds = int.tryParse(args[2]);
  if (timeoutSeconds == null || timeoutSeconds <= 0) {
    stderr.writeln('--timeout-seconds must be a positive integer');
    exit(64);
  }
  final file = File(args[0]);
  final watch = Stopwatch()..start();
  final timeout = Duration(seconds: timeoutSeconds);
  while (watch.elapsed < timeout) {
    if (file.existsSync() && hasGroupEvent(file.readAsStringSync())) {
      stdout.writeln(
        'first suite started after ${watch.elapsed.inSeconds}s '
        '(a group event is in ${file.path})',
      );
      exit(0);
    }
    await Future<void>.delayed(const Duration(seconds: 1));
  }
  stdout.writeln(
    '::error::no test suite started within ${timeoutSeconds}s: '
    '${file.path} has no group event. The browser or the test runner '
    'stalled before running any test.',
  );
  exit(3);
}
